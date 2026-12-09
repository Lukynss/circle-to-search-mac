import Foundation

/// Factory that creates the right `AISession` for the chosen provider & model.
enum AISessionFactory {
    static func make(provider: AIProvider, model: String, effort: String) -> AISession {
        switch provider {
        case .claudeCLI:
            return ClaudeSession(model: model, effort: effort)
        case .codexCLI:
            return CodexCLISession(model: model, effort: effort)
        case .geminiCLI:
            return GeminiCLISession(model: model)
        case .anthropicAPI:
            return AnthropicAPISession(model: model)
        case .openaiAPI:
            return OpenAICompatibleSession(provider: .openaiAPI, model: model,
                                           baseURL: "https://api.openai.com/v1")
        case .geminiAPI:
            return GeminiAPISession(model: model)
        case .ollama:
            return OpenAICompatibleSession(provider: .ollama, model: model,
                                           baseURL: AppSettings.shared.customBaseURL)
        }
    }
}

// MARK: - Codex CLI Session

/// Uses the local `codex exec` CLI with `-i <image.png> --json` and streams JSONL events.
final class CodexCLISession: AISession {
    let provider: AIProvider = .codexCLI
    let model: String
    let effort: String

    var onDelta: ((String) -> Void)?
    var onStatus: ((String?) -> Void)?
    var onTurnEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    private(set) var isStarted = false
    var isRunning: Bool { process?.isRunning == true }

    private var process: Process?
    private var tempImageURL: URL?
    private var imageData: Data?
    private var transcript: [(isUser: Bool, text: String)] = []
    private var currentAnswer = ""
    private var buffer = Data()
    private var stderrTail = ""
    private var turnOpen = false
    private var terminated = false

    init(model: String, effort: String) {
        self.model = model
        self.effort = effort
    }

    static func locateCLI() -> String? { CLILocator.locate("codex") }

    func start(image: Data, prompt: String) {
        isStarted = true
        terminated = false
        imageData = image
        transcript = [(true, prompt)]
        runTurn(prompt: prompt)
    }

    func ask(_ question: String) {
        let full = AIPrompts.resumePrompt(for: transcript, question: question)
        transcript.append((true, question))
        runTurn(prompt: full)
    }

    func cancelCurrentTurn() {
        guard turnOpen else { return }
        turnOpen = false
        onStatus?(nil)
        if let process, process.isRunning { process.terminate() }
        process = nil
        if !currentAnswer.isEmpty {
            transcript.append((false, currentAnswer))
            currentAnswer = ""
        }
        onTurnEnd?()
    }

    func terminate() {
        terminated = true
        turnOpen = false
        onDelta = nil; onStatus = nil; onTurnEnd = nil; onError = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        if let url = tempImageURL { try? FileManager.default.removeItem(at: url) }
        tempImageURL = nil
    }

    private func ensureTempImage() throws -> URL {
        if let existing = tempImageURL, FileManager.default.fileExists(atPath: existing.path) { return existing }
        guard let imageData else { throw CaptureError.encodingFailed }
        let url = try ScreenCapture.writeTempPNG(data: imageData)
        tempImageURL = url
        return url
    }

    private func runTurn(prompt: String) {
        guard let cli = Self.locateCLI() else {
            onError?("The `codex` CLI was not found. Install Codex CLI or switch providers in the model menu.")
            return
        }
        let imageURL: URL
        do {
            imageURL = try ensureTempImage()
        } catch {
            onError?("Could not prepare screenshot for Codex: \(error.localizedDescription)")
            return
        }

        buffer.removeAll()
        stderrTail = ""
        currentAnswer = ""
        turnOpen = true

        let fullPrompt = """
        \(AIPrompts.systemPrompt)

        User request:
        \(prompt)
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = [
            "exec",
            "-i", imageURL.path,
            "--json",
            "--ephemeral",
            "--skip-git-repo-check",
            "--sandbox", "read-only",
            "--color", "never",
            "-m", model,
            "-c", "model_reasoning_effort=\"\(effort)\"",
            "-",
        ]
        process.environment = CLILocator.shellEnvironment()
        process.currentDirectoryURL = ScreenCapture.tempDirectory

        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.stderrTail = String((self.stderrTail + text).suffix(600))
            }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self?.finished(status: status) }
        }

        do {
            try FileManager.default.createDirectory(at: ScreenCapture.tempDirectory, withIntermediateDirectories: true)
            try process.run()
            if let promptData = fullPrompt.data(using: .utf8) {
                try? input.fileHandleForWriting.write(contentsOf: promptData)
            }
            try? input.fileHandleForWriting.close()
        } catch {
            turnOpen = false
            onError?("Could not start codex: \(error.localizedDescription)")
            return
        }
        self.process = process
    }

    private func consume(_ data: Data) {
        guard !terminated, turnOpen else { return }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard !line.isEmpty, let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            handleCodexEvent(obj)
        }
    }

    private func handleCodexEvent(_ event: [String: Any]) {
        guard let type = event["type"] as? String else { return }
        switch type {
        case "item.started":
            if let item = event["item"] as? [String: Any], item["type"] as? String == "reasoning" {
                onStatus?("Thinking…")
            } else if let item = event["item"] as? [String: Any], item["type"] as? String == "web_search" {
                onStatus?("Searching the web…")
            }
        case "item.updated", "item.completed":
            guard let item = event["item"] as? [String: Any] else { return }
            if item["type"] as? String == "agent_message", let text = item["text"] as? String {
                if text.hasPrefix(currentAnswer) {
                    let delta = String(text.dropFirst(currentAnswer.count))
                    if !delta.isEmpty {
                        onStatus?(nil)
                        currentAnswer = text
                        onDelta?(delta)
                    }
                } else if !text.isEmpty && currentAnswer.isEmpty {
                    onStatus?(nil)
                    currentAnswer = text
                    onDelta?(text)
                }
            }
        case "turn.failed", "error":
            turnOpen = false
            onStatus?(nil)
            let msg = (event["error"] as? [String: Any])?["message"] as? String
                ?? event["message"] as? String
                ?? "Codex returned an error."
            onError?(msg)
        default:
            break
        }
    }

    private func finished(status: Int32) {
        guard !terminated, turnOpen else { return }
        turnOpen = false
        onStatus?(nil)
        if !currentAnswer.isEmpty {
            transcript.append((false, currentAnswer))
            onTurnEnd?()
        } else if status != 0 {
            let detail = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
            onError?(detail.isEmpty ? "codex exited with code \(status)." : detail)
        } else {
            onTurnEnd?()
        }
    }
}

// MARK: - Gemini CLI Session

/// Uses the local `gemini` CLI in headless `-o stream-json` mode.
final class GeminiCLISession: AISession {
    let provider: AIProvider = .geminiCLI
    let model: String

    var onDelta: ((String) -> Void)?
    var onStatus: ((String?) -> Void)?
    var onTurnEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    private(set) var isStarted = false
    var isRunning: Bool { process?.isRunning == true }

    private var process: Process?
    private var tempImageURL: URL?
    private var imageData: Data?
    private var transcript: [(isUser: Bool, text: String)] = []
    private var currentAnswer = ""
    private var buffer = Data()
    private var stderrTail = ""
    private var turnOpen = false
    private var terminated = false

    init(model: String) {
        self.model = model
    }

    static func locateCLI() -> String? { CLILocator.locate("gemini") }

    func start(image: Data, prompt: String) {
        isStarted = true
        terminated = false
        imageData = image
        transcript = [(true, prompt)]
        runTurn(prompt: prompt)
    }

    func ask(_ question: String) {
        let full = AIPrompts.resumePrompt(for: transcript, question: question)
        transcript.append((true, question))
        runTurn(prompt: full)
    }

    func cancelCurrentTurn() {
        guard turnOpen else { return }
        turnOpen = false
        onStatus?(nil)
        if let process, process.isRunning { process.terminate() }
        process = nil
        if !currentAnswer.isEmpty {
            transcript.append((false, currentAnswer))
            currentAnswer = ""
        }
        onTurnEnd?()
    }

    func terminate() {
        terminated = true
        turnOpen = false
        onDelta = nil; onStatus = nil; onTurnEnd = nil; onError = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        if let url = tempImageURL { try? FileManager.default.removeItem(at: url) }
        tempImageURL = nil
    }

    private func ensureTempImage() throws -> URL {
        if let existing = tempImageURL, FileManager.default.fileExists(atPath: existing.path) { return existing }
        guard let imageData else { throw CaptureError.encodingFailed }
        let url = try ScreenCapture.writeTempPNG(data: imageData)
        tempImageURL = url
        return url
    }

    private func runTurn(prompt: String) {
        guard let cli = Self.locateCLI() else {
            onError?("The `gemini` CLI was not found. Install Gemini CLI or switch providers in the model menu.")
            return
        }
        let imageURL: URL
        do {
            imageURL = try ensureTempImage()
        } catch {
            onError?("Could not prepare screenshot for Gemini: \(error.localizedDescription)")
            return
        }

        buffer.removeAll()
        stderrTail = ""
        currentAnswer = ""
        turnOpen = true

        let fullPrompt = """
        @\(imageURL.lastPathComponent)
        \(AIPrompts.systemPrompt)

        \(prompt)
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = [
            "-m", model,
            "-o", "stream-json",
            "--approval-mode", "plan",
            "-p", fullPrompt,
        ]
        process.environment = CLILocator.shellEnvironment()
        process.currentDirectoryURL = ScreenCapture.tempDirectory

        let output = Pipe(), errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.stderrTail = String((self.stderrTail + text).suffix(600))
            }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self?.finished(status: status) }
        }

        do {
            try FileManager.default.createDirectory(at: ScreenCapture.tempDirectory, withIntermediateDirectories: true)
            try process.run()
        } catch {
            turnOpen = false
            onError?("Could not start gemini: \(error.localizedDescription)")
            return
        }
        self.process = process
    }

    private func consume(_ data: Data) {
        guard !terminated, turnOpen else { return }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard !line.isEmpty else { continue }
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                handleGeminiEvent(obj)
            }
        }
    }

    private func handleGeminiEvent(_ event: [String: Any]) {
        let type = event["type"] as? String ?? ""
        if type == "message", event["role"] as? String == "assistant", let content = event["content"] as? String, !content.isEmpty {
            onStatus?(nil)
            if event["delta"] as? Bool == true {
                currentAnswer += content
                onDelta?(content)
            } else if content.hasPrefix(currentAnswer) {
                let delta = String(content.dropFirst(currentAnswer.count))
                if !delta.isEmpty { currentAnswer = content; onDelta?(delta) }
            } else if currentAnswer.isEmpty {
                currentAnswer = content
                onDelta?(content)
            }
        } else if type == "tool_use" {
            onStatus?("Working…")
        } else if type == "error", let msg = event["message"] as? String {
            turnOpen = false
            onStatus?(nil)
            onError?(msg)
        }
    }

    private func finished(status: Int32) {
        guard !terminated, turnOpen else { return }
        turnOpen = false
        onStatus?(nil)
        if !currentAnswer.isEmpty {
            transcript.append((false, currentAnswer))
            onTurnEnd?()
        } else if status != 0 {
            let detail = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
            onError?(detail.isEmpty ? "gemini exited with code \(status)." : detail)
        } else {
            onTurnEnd?()
        }
    }
}

// MARK: - Direct Streaming HTTP Sessions (Anthropic, OpenAI, Ollama/Custom, Gemini API)

/// Shared SSE line reader for `URLSession.bytes(for:)`.
private enum SSEStream {
    static func run(
        request: URLRequest,
        onEvent: @escaping @MainActor (String) -> Void
    ) async throws {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 500 { break }
            }
            throw NSError(domain: "AISession", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode): \(body)"])
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.hasPrefix("data: ") {
                let payload = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" || payload.isEmpty { continue }
                await onEvent(payload)
            }
        }
    }
}

/// Direct Anthropic Messages API (fast, no CLI startup).
final class AnthropicAPISession: AISession {
    let provider: AIProvider = .anthropicAPI
    let model: String

    var onDelta: ((String) -> Void)?
    var onStatus: ((String?) -> Void)?
    var onTurnEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    private(set) var isStarted = false
    var isRunning: Bool { currentTask != nil }

    private var imageBase64 = ""
    private var history: [[String: Any]] = []
    private var currentTask: Task<Void, Never>?

    init(model: String) { self.model = model }

    func start(image: Data, prompt: String) {
        isStarted = true
        imageBase64 = image.base64EncodedString()
        history = [[
            "role": "user",
            "content": [
                ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": imageBase64]],
                ["type": "text", "text": prompt],
            ],
        ]]
        sendCurrentHistory()
    }

    func ask(_ question: String) {
        history.append(["role": "user", "content": question])
        sendCurrentHistory()
    }

    func cancelCurrentTurn() {
        currentTask?.cancel()
        currentTask = nil
        onStatus?(nil)
        onTurnEnd?()
    }

    func terminate() {
        currentTask?.cancel()
        currentTask = nil
        onDelta = nil; onStatus = nil; onTurnEnd = nil; onError = nil
    }

    private func sendCurrentHistory() {
        let key = AppSettings.shared.resolvedAPIKey(for: .anthropicAPI)
        guard !key.isEmpty else {
            onError?("Anthropic API key is missing. Add it in Settings → AI Providers or set ANTHROPIC_API_KEY.")
            return
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 2048,
            "stream": true,
            "system": AIPrompts.systemPrompt,
            "messages": history,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        currentTask?.cancel()
        currentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var reply = ""
            do {
                try await SSEStream.run(request: req) { [weak self] payload in
                    guard let self,
                          let data = payload.data(using: .utf8),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                    if json["type"] as? String == "content_block_delta",
                       let delta = json["delta"] as? [String: Any],
                       let text = delta["text"] as? String, !text.isEmpty {
                        reply += text
                        self.onDelta?(text)
                    }
                }
                if !reply.isEmpty { self.history.append(["role": "assistant", "content": reply]) }
                self.currentTask = nil
                self.onStatus?(nil)
                self.onTurnEnd?()
            } catch is CancellationError {
                if !reply.isEmpty { self.history.append(["role": "assistant", "content": reply]) }
            } catch {
                self.currentTask = nil
                self.onStatus?(nil)
                self.onError?(error.localizedDescription)
            }
        }
    }
}

/// Direct OpenAI Chat Completions API (works with OpenAI, Ollama, LM Studio, OpenRouter, etc.).
final class OpenAICompatibleSession: AISession {
    let provider: AIProvider
    let model: String
    private let baseURL: String

    var onDelta: ((String) -> Void)?
    var onStatus: ((String?) -> Void)?
    var onTurnEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    private(set) var isStarted = false
    var isRunning: Bool { currentTask != nil }

    private var messages: [[String: Any]] = []
    private var currentTask: Task<Void, Never>?

    init(provider: AIProvider, model: String, baseURL: String) {
        self.provider = provider
        self.model = model
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    func start(image: Data, prompt: String) {
        isStarted = true
        let dataURI = "data:image/png;base64,\(image.base64EncodedString())"
        messages = [
            ["role": "system", "content": AIPrompts.systemPrompt],
            ["role": "user", "content": [
                ["type": "image_url", "image_url": ["url": dataURI]],
                ["type": "text", "text": prompt],
            ]],
        ]
        sendCurrentMessages()
    }

    func ask(_ question: String) {
        messages.append(["role": "user", "content": question])
        sendCurrentMessages()
    }

    func cancelCurrentTurn() {
        currentTask?.cancel()
        currentTask = nil
        onStatus?(nil)
        onTurnEnd?()
    }

    func terminate() {
        currentTask?.cancel()
        currentTask = nil
        onDelta = nil; onStatus = nil; onTurnEnd = nil; onError = nil
    }

    private func sendCurrentMessages() {
        let key = AppSettings.shared.resolvedAPIKey(for: provider)
        if provider == .openaiAPI && key.isEmpty {
            onError?("OpenAI API key is missing. Add it in Settings → AI Providers or set OPENAI_API_KEY.")
            return
        }
        let endpoint = baseURL.hasSuffix("/chat/completions") ? baseURL : "\(baseURL)/chat/completions"
        guard let url = URL(string: endpoint) else {
            onError?("Invalid endpoint URL: \(endpoint)")
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }

        let body: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": messages,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        currentTask?.cancel()
        currentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var reply = ""
            do {
                try await SSEStream.run(request: req) { [weak self] payload in
                    guard let self,
                          let data = payload.data(using: .utf8),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let choices = json["choices"] as? [[String: Any]],
                          let delta = choices.first?["delta"] as? [String: Any],
                          let content = delta["content"] as? String, !content.isEmpty else { return }
                    reply += content
                    self.onDelta?(content)
                }
                if !reply.isEmpty { self.messages.append(["role": "assistant", "content": reply]) }
                self.currentTask = nil
                self.onStatus?(nil)
                self.onTurnEnd?()
            } catch is CancellationError {
                if !reply.isEmpty { self.messages.append(["role": "assistant", "content": reply]) }
            } catch {
                self.currentTask = nil
                self.onStatus?(nil)
                self.onError?(error.localizedDescription)
            }
        }
    }
}

/// Direct Google Gemini REST SSE API.
final class GeminiAPISession: AISession {
    let provider: AIProvider = .geminiAPI
    let model: String

    var onDelta: ((String) -> Void)?
    var onStatus: ((String?) -> Void)?
    var onTurnEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    private(set) var isStarted = false
    var isRunning: Bool { currentTask != nil }

    private var contents: [[String: Any]] = []
    private var currentTask: Task<Void, Never>?

    init(model: String) { self.model = model }

    func start(image: Data, prompt: String) {
        isStarted = true
        contents = [[
            "role": "user",
            "parts": [
                ["inline_data": ["mime_type": "image/png", "data": image.base64EncodedString()]],
                ["text": prompt],
            ],
        ]]
        sendCurrentContents()
    }

    func ask(_ question: String) {
        contents.append(["role": "user", "parts": [["text": question]]])
        sendCurrentContents()
    }

    func cancelCurrentTurn() {
        currentTask?.cancel()
        currentTask = nil
        onStatus?(nil)
        onTurnEnd?()
    }

    func terminate() {
        currentTask?.cancel()
        currentTask = nil
        onDelta = nil; onStatus = nil; onTurnEnd = nil; onError = nil
    }

    private func sendCurrentContents() {
        let key = AppSettings.shared.resolvedAPIKey(for: .geminiAPI)
        guard !key.isEmpty else {
            onError?("Gemini API key is missing. Add it in Settings → AI Providers or set GEMINI_API_KEY.")
            return
        }
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(model):streamGenerateContent?alt=sse&key=\(key)"
        guard let url = URL(string: urlString) else {
            onError?("Invalid Gemini model name: \(model)")
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "system_instruction": ["parts": [["text": AIPrompts.systemPrompt]]],
            "contents": contents,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        currentTask?.cancel()
        currentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var reply = ""
            do {
                try await SSEStream.run(request: req) { [weak self] payload in
                    guard let self,
                          let data = payload.data(using: .utf8),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let candidates = json["candidates"] as? [[String: Any]],
                          let content = candidates.first?["content"] as? [String: Any],
                          let parts = content["parts"] as? [[String: Any]] else { return }
                    for part in parts {
                        if let text = part["text"] as? String, !text.isEmpty {
                            reply += text
                            self.onDelta?(text)
                        }
                    }
                }
                if !reply.isEmpty { self.contents.append(["role": "model", "parts": [["text": reply]]]) }
                self.currentTask = nil
                self.onStatus?(nil)
                self.onTurnEnd?()
            } catch is CancellationError {
                if !reply.isEmpty { self.contents.append(["role": "model", "parts": [["text": reply]]]) }
            } catch {
                self.currentTask = nil
                self.onStatus?(nil)
                self.onError?(error.localizedDescription)
            }
        }
    }
}

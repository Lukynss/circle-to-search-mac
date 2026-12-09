import Foundation

/// Common interface for all AI backends (CLI-based and direct HTTP streaming APIs).
protocol AISession: AnyObject {
    var provider: AIProvider { get }
    var model: String { get }
    var isStarted: Bool { get }
    var isRunning: Bool { get }

    var onDelta: ((String) -> Void)? { get set }
    var onStatus: ((String?) -> Void)? { get set }
    var onTurnEnd: (() -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }

    func start(image: Data, prompt: String)
    func ask(_ question: String)
    /// Cancels only the current generation turn if possible, or terminates cleanly.
    func cancelCurrentTurn()
    func terminate()
}

/// Shared prompts and CLI discovery utilities across all providers.
enum AIPrompts {
    static var firstPrompt: String {
        "This is the region of my screen I just circled. Answer in \(AppSettings.shared.replyLanguageName)."
    }

    static var systemPrompt: String {
        let language = AppSettings.shared.replyLanguageName
        let languageRule = AppSettings.shared.language == "system"
            ? """
            Default to \(language) for automatic/empty prompts. Whenever the user writes a question \
            or follow-up in a specific language (for example English or Czech), adapt and reply in \
            the exact language the user wrote in (English → English, Czech → Czech), unless they \
            explicitly ask to translate into another language. Keep code, commands, proper names and \
            text quoted from the screen as they are.
            """
            : """
            Default to \(language). If the user explicitly writes a question in another language \
            (for example English when set to Czech, or Czech when set to English) or asks for a \
            translation, match the language they wrote in or requested. Keep code, commands, proper \
            names and text quoted from the screen as they are.
            """
        return """
        You are Circle to Search, a visual assistant built into macOS. The user circled a region of \
        their screen and you receive a screenshot of exactly that region. Work out what they most \
        likely want and deliver it directly:
        - Text in a language other than \(language): translate it.
        - A math problem, equation or exercise: give the result.
        - Code or an error message: say what it does or what is wrong, and the fix.
        - A UI element, icon, setting or chart: say what it is or what it shows.
        - An object, place, product, artwork or scene: name it, with at most one useful fact.
        - Plain text or a question: answer it, or give its gist in one line.

        Rules:
        - Be extremely brief. The default answer is a few words or one short sentence: just the \
        result, the name, the translation or the meaning. Never more than two sentences unless \
        the next rule applies.
        - Go longer only when what is circled clearly demands it, or the user asks for it: a \
        multi-step problem (state the result first, then the fewest steps that justify it), code \
        that needs a fix, or a long passage to translate. Even then, cut everything that is not essential.
        - Lead with the answer. No preamble, no restating the question, no closing remarks or \
        offers of more help. Do not describe the screenshot or mention that it is one.
        - Plain text for short answers. Use **bold** for the key result, bullets only for real \
        lists, fenced blocks only for code. No LaTeX: write math with plain Unicode characters (x², √, ·, ≤, π).
        - If you have web search available, use it only when the user explicitly asks you to search or \
        look something up. Otherwise answer from the image alone. After a search, stay brief and \
        give the sources as Markdown links.
        - If the region is unreadable or ambiguous, say so in one short sentence or ask one short question.
        - \(languageRule)
        """
    }

    static func resumePrompt(for earlier: [(isUser: Bool, text: String)], question: String) -> String {
        guard !earlier.isEmpty else { return question }
        let transcript = earlier.map { ($0.isUser ? "User: " : "Assistant: ") + $0.text }.joined(separator: "\n\n")
        return "Earlier in this conversation about the attached screenshot:\n\n\(transcript)\n\nNow answer this: \(question)"
    }
}

enum CLILocator {
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    static func locate(_ binary: String) -> String? {
        lock.lock()
        let cached = cache[binary]
        lock.unlock()
        if let cached, FileManager.default.isExecutableFile(atPath: cached) { return cached }

        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.local/bin/\(binary)",
            "\(home)/.\(binary)/local/\(binary)",
            "/opt/homebrew/bin/\(binary)",
            "/usr/local/bin/\(binary)",
            "\(home)/.npm-global/bin/\(binary)",
            "\(home)/.bun/bin/\(binary)",
            "\(home)/.cargo/bin/\(binary)",
        ]
        if let hit = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            lock.lock(); cache[binary] = hit; lock.unlock()
            return hit
        }

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lic", "command -v \(binary)"]
        let out = Pipe()
        shell.standardOutput = out
        shell.standardError = FileHandle.nullDevice
        shell.standardInput = FileHandle.nullDevice
        guard (try? shell.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        shell.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces)
        if let path, FileManager.default.isExecutableFile(atPath: path) {
            lock.lock(); cache[binary] = path; lock.unlock()
            return path
        }
        return nil
    }

    static func shellEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let extraPath = [
            "\(NSHomeDirectory())/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(NSHomeDirectory())/.npm-global/bin",
            "\(NSHomeDirectory())/.bun/bin",
        ].joined(separator: ":")
        environment["PATH"] = extraPath + ":" + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        return environment
    }
}

// MARK: - Claude Code CLI Session

/// One conversation with the local `claude` CLI about one screenshot.
///
/// The CLI runs headless (`-p`) with JSON streaming in both directions. The image
/// goes in as a base64 content block on stdin, and the process stays alive while
/// the popover is open so follow-ups are instant.
final class ClaudeSession: AISession {
    let provider: AIProvider = .claudeCLI
    let model: String
    let effort: String

    var onDelta: ((String) -> Void)?
    var onStatus: ((String?) -> Void)?
    var onTurnEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    private(set) var isStarted = false
    var isRunning: Bool { process?.isRunning == true }

    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var stderrTail = ""
    private var turnOpen = false
    private var turnHasText = false
    private var messageHasText = false
    private var stopReason: String?
    private var terminated = false
    private var cancelled = false
    private let writeQueue = DispatchQueue(label: "circle-to-search.claude-stdin")

    init(model: String = AppSettings.shared.model, effort: String = AppSettings.shared.effort) {
        self.model = model
        self.effort = effort
    }

    static func locateCLI() -> String? { CLILocator.locate("claude") }
    static var firstPrompt: String { AIPrompts.firstPrompt }

    func start(image: Data, prompt: String = AIPrompts.firstPrompt) {
        isStarted = true
        terminated = false
        cancelled = false
        guard let cli = Self.locateCLI() else {
            onError?("The `claude` command was not found. Install Claude Code or switch providers in the model menu.")
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = [
            "-p",
            "--model", model,
            "--effort", effort,
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--tools", "WebSearch",
            "--allowedTools", "WebSearch",
            "--safe-mode",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--no-session-persistence",
            "--system-prompt", AIPrompts.systemPrompt,
        ]
        process.environment = CLILocator.shellEnvironment()
        process.currentDirectoryURL = ScreenCapture.tempDirectory

        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async { self?.consume(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.stderrTail = String((self.stderrTail + text).suffix(600))
            }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.processExited(status: status) }
        }

        do {
            try FileManager.default.createDirectory(at: ScreenCapture.tempDirectory, withIntermediateDirectories: true)
            try process.run()
        } catch {
            onError?("Could not start claude: \(error.localizedDescription)")
            return
        }
        self.process = process
        self.stdin = input.fileHandleForWriting

        send(content: [
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": image.base64EncodedString()]],
            ["type": "text", "text": prompt],
        ])
    }

    func ask(_ question: String) {
        guard let process, process.isRunning else {
            onError?("The Claude session has ended.")
            return
        }
        send(content: [["type": "text", "text": question]])
    }

    func cancelCurrentTurn() {
        guard turnOpen else { return }
        turnOpen = false
        cancelled = true
        onStatus?(nil)
        // Terminating the headless subprocess stops token generation immediately.
        // The next follow-up will seamlessly start a fresh session with the transcript.
        if let process, process.isRunning { process.terminate() }
        try? stdin?.close()
        stdin = nil
        process = nil
        isStarted = false
        onTurnEnd?()
    }

    func terminate() {
        terminated = true
        turnOpen = false
        onDelta = nil
        onStatus = nil
        onTurnEnd = nil
        onError = nil
        try? stdin?.close()
        stdin = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    // MARK: Wire format

    private func send(content: [[String: Any]]) {
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        guard var data = try? JSONSerialization.data(withJSONObject: message), let stdin else { return }
        data.append(0x0A)
        turnOpen = true
        turnHasText = false
        writeQueue.async { try? stdin.write(contentsOf: data) }
    }

    func consume(_ data: Data) {
        guard !terminated, !cancelled else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty, let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            handle(event)
        }
    }

    func handle(_ event: [String: Any]) {
        switch event["type"] as? String {
        case "stream_event":
            guard let inner = event["event"] as? [String: Any] else { return }
            switch inner["type"] as? String {
            case "message_start":
                messageHasText = false
                stopReason = nil
            case "content_block_start":
                guard let block = inner["content_block"] as? [String: Any], block["type"] as? String == "tool_use" else { return }
                onStatus?(block["name"] as? String == "WebSearch" ? "Searching the web…" : "Working…")
            case "content_block_delta":
                guard let delta = inner["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                      let text = delta["text"] as? String, !text.isEmpty else { return }
                if turnHasText, !messageHasText { onDelta?("\n\n") }
                if !messageHasText { onStatus?(nil) }
                messageHasText = true
                turnHasText = true
                onDelta?(text)
            case "message_delta":
                stopReason = (inner["delta"] as? [String: Any])?["stop_reason"] as? String
            case "message_stop":
                if turnOpen, turnHasText, stopReason != "tool_use" { endTurn() }
            default:
                break
            }
        case "result":
            let text = event["result"] as? String
            if event["is_error"] as? Bool == true {
                turnOpen = false
                onStatus?(nil)
                onError?(text?.isEmpty == false ? text! : "Claude returned an error (\(event["subtype"] as? String ?? "unknown")).")
            } else if turnOpen {
                if !turnHasText, let text, !text.isEmpty { onDelta?(text) }
                endTurn()
            }
        default:
            break
        }
    }

    private func endTurn() {
        turnOpen = false
        onStatus?(nil)
        onTurnEnd?()
    }

    private func processExited(status: Int32) {
        guard !terminated, turnOpen else { return }
        turnOpen = false
        onStatus?(nil)
        let detail = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        onError?(detail.isEmpty ? "claude exited unexpectedly (code \(status))." : detail)
    }
}

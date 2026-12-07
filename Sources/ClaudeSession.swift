import Foundation

/// One conversation with the local `claude` CLI about one screenshot.
///
/// The CLI runs headless (`-p`) with JSON streaming in both directions. The image
/// goes in as a base64 content block on stdin, so no tools are needed and the first
/// token arrives in about a second. The process stays alive while the popover is
/// open, which makes follow-up questions instant and keeps the image in context.
final class ClaudeSession {
    static let model = "claude-sonnet-5-5"
    static let effort = "medium"
    static let modelLabel = "Sonnet 5.5 · medium"

    var onDelta: ((String) -> Void)?
    var onTurnEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var stderrTail = ""
    private var turnOpen = false
    private var turnHasText = false
    private var terminated = false
    private let writeQueue = DispatchQueue(label: "circle-to-search.claude-stdin")

    // MARK: Locating the CLI

    private static var cachedPath: String?

    static func locateCLI() -> String? {
        if let cachedPath, FileManager.default.isExecutableFile(atPath: cachedPath) { return cachedPath }
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.npm-global/bin/claude",
            "\(home)/.bun/bin/claude",
        ]
        if let hit = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            cachedPath = hit
            return hit
        }
        // Last resort: ask the user's login shell, which knows their real PATH.
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lic", "command -v claude"]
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
            cachedPath = path
            return path
        }
        return nil
    }

    // MARK: Prompts

    private static var replyLanguage: String {
        let code = Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier } ?? "en"
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }

    private static var systemPrompt: String {
        let language = replyLanguage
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
        - Go longer only when what is circled clearly demands it: a multi-step problem (state the \
        result first, then the fewest steps that justify it), code that needs a fix, or a long \
        passage to translate. Even then, cut everything that is not essential.
        - Lead with the answer. No preamble, no restating the question, no closing remarks or \
        offers of more help. Do not describe the screenshot or mention that it is one.
        - Plain text for short answers. Use **bold** for the key result, bullets only for real \
        lists, fenced blocks only for code. No headings, no tables, no LaTeX: write math with \
        plain Unicode characters (x², √, ·, ≤, π).
        - If the region is unreadable or ambiguous, say so in one short sentence or ask one short question.
        - Reply in \(language), unless the user writes a follow-up in another language.
        """
    }

    private static let firstPrompt = "This is the region of my screen I just circled."

    // MARK: Lifecycle

    func start(imageURL: URL) {
        guard let cli = Self.locateCLI() else {
            onError?("The `claude` command was not found. Install Claude Code, then try again.")
            return
        }
        guard let image = try? Data(contentsOf: imageURL) else {
            onError?("Could not read the screenshot at \(imageURL.path).")
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = [
            "-p",
            "--model", Self.model,
            "--effort", Self.effort,
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--tools", "",                  // pure vision + text; nothing on this Mac can be touched
            "--safe-mode",                  // skip plugins, hooks, MCP servers and CLAUDE.md for a fast start
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--no-session-persistence",     // keep these one-off chats out of `claude --resume`
            "--system-prompt", Self.systemPrompt,
        ]

        var environment = ProcessInfo.processInfo.environment
        let extraPath = ["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"].joined(separator: ":")
        environment["PATH"] = extraPath + ":" + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        process.environment = environment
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
            // Let any output still in the pipe drain before deciding this was a failure.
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
            ["type": "text", "text": Self.firstPrompt],
        ])
    }

    func ask(_ question: String) {
        guard let process, process.isRunning else {
            onError?("The Claude session has ended. Circle the area again to start a new one.")
            return
        }
        send(content: [["type": "text", "text": question]])
    }

    func terminate() {
        terminated = true
        onDelta = nil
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
        // A screenshot is a few megabytes of base64; never block the main thread on the pipe.
        writeQueue.async { try? stdin.write(contentsOf: data) }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty, let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            handle(event)
        }
    }

    private func handle(_ event: [String: Any]) {
        switch event["type"] as? String {
        case "stream_event":
            guard let inner = event["event"] as? [String: Any] else { return }
            switch inner["type"] as? String {
            case "content_block_delta":
                guard let delta = inner["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                      let text = delta["text"] as? String, !text.isEmpty else { return }
                turnHasText = true
                onDelta?(text)
            case "message_stop":
                // The final `result` event trails by a second or two; the answer is already complete here.
                if turnOpen, turnHasText { endTurn() }
            default:
                break
            }
        case "result":
            let text = event["result"] as? String
            if event["is_error"] as? Bool == true {
                turnOpen = false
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
        onTurnEnd?()
    }

    private func processExited(status: Int32) {
        guard !terminated, turnOpen else { return }
        turnOpen = false
        let detail = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        onError?(detail.isEmpty ? "claude exited unexpectedly (code \(status))." : detail)
    }
}

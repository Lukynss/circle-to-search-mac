import Foundation

/// One conversation with the local `claude` CLI about one screenshot.
///
/// The CLI runs headless (`-p`) with JSON streaming in both directions. The image
/// goes in as a base64 content block on stdin, so the first token arrives in about
/// a second. The process stays alive while the popover is open, which makes
/// follow-up questions instant and keeps the image in context.
///
/// The only tool Claude gets is web search, and it is told to use it only on request.
final class ClaudeSession {
    var onDelta: ((String) -> Void)?
    /// A short note about what Claude is doing between pieces of text ("Searching the web…"), or nil.
    var onStatus: ((String?) -> Void)?
    var onTurnEnd: (() -> Void)?
    var onError: ((String) -> Void)?

    private(set) var isStarted = false
    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var stderrTail = ""
    private var turnOpen = false
    private var turnHasText = false
    private var messageHasText = false
    private var stopReason: String?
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

    /// The language is repeated in the request itself: a smaller model otherwise tends
    /// to answer in the language of the message it was just sent.
    static var firstPrompt: String {
        "This is the region of my screen I just circled. Answer in \(AppSettings.shared.replyLanguageName)."
    }

    private static var systemPrompt: String {
        let language = AppSettings.shared.replyLanguageName
        // A language picked in Settings is a firm choice; the system language is only a default.
        let languageRule = AppSettings.shared.language == "system"
            ? "Reply in \(language), unless the user writes a follow-up in another language."
            : """
            Always reply in \(language), whatever language the screenshot, the user's messages or \
            any search results are in. Switch only when the user explicitly asks for another language, \
            for example a translation into it. Keep code, commands, proper names and text quoted from \
            the screen as they are.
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
        lists, fenced blocks only for code. No headings, no tables, no LaTeX: write math with \
        plain Unicode characters (x², √, ·, ≤, π).
        - You can search the web, but do it only when the user explicitly asks you to search or \
        look something up. Otherwise answer from the image alone. After a search, stay brief and \
        give the sources as Markdown links.
        - If the region is unreadable or ambiguous, say so in one short sentence or ask one short question.
        - \(languageRule)
        """
    }

    // MARK: Lifecycle

    /// Launches `claude` and sends the screenshot with `prompt` as the first message.
    func start(image: Data, prompt: String = ClaudeSession.firstPrompt) {
        isStarted = true
        guard let cli = Self.locateCLI() else {
            onError?("The `claude` command was not found. Install Claude Code, then try again.")
            return
        }

        let settings = AppSettings.shared
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = [
            "-p",
            "--model", settings.model,
            "--effort", settings.effort,
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--tools", "WebSearch",         // nothing that can read or change this Mac
            "--allowedTools", "WebSearch",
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
            ["type": "text", "text": prompt],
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
            case "message_start":
                messageHasText = false
                stopReason = nil
            case "content_block_start":
                // A tool call means the answer is not finished: say what is happening meanwhile.
                guard let block = inner["content_block"] as? [String: Any], block["type"] as? String == "tool_use" else { return }
                onStatus?(block["name"] as? String == "WebSearch" ? "Searching the web…" : "Working…")
            case "content_block_delta":
                guard let delta = inner["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                      let text = delta["text"] as? String, !text.isEmpty else { return }
                // Text written before and after a search arrives as separate messages; keep them apart.
                if turnHasText, !messageHasText { onDelta?("\n\n") }
                if !messageHasText { onStatus?(nil) }
                messageHasText = true
                turnHasText = true
                onDelta?(text)
            case "message_delta":
                stopReason = (inner["delta"] as? [String: Any])?["stop_reason"] as? String
            case "message_stop":
                // The final `result` event trails by a second or two; once Claude stops for any
                // reason other than a tool call, the answer is already complete.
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

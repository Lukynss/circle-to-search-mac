import AppKit

/// Everything that belongs to one circled region: its popover and its Claude process.
private final class Query {
    let id: UUID
    let panel: ResultPanelController
    let session = ClaudeSession()
    var imageURL: URL?
    var imageData: Data?

    init(selection: Selection, id: UUID = UUID()) {
        self.id = id
        panel = ResultPanelController(selection: selection)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let overlay = OverlayController()
    private let tap = EventTap()
    private let permissions = PermissionsWindowController()
    private let settingsWindow = SettingsWindowController()
    private let updateWindow = UpdateWindowController()
    private let updater = Updater.shared
    private var query: Query?
    private var tapTimer: Timer?
    private var updateTimer: Timer?
    private var statusLine: NSMenuItem!
    private var modelLine: NSMenuItem!
    private var recentMenu: NSMenu!
    private var demoBackdrop: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Writing to a claude process that has already exited must not kill the app.
        signal(SIGPIPE, SIG_IGN)
        ScreenCapture.removeTemporaryFiles()

        setUpStatusItem()
        setUpEditMenu()
        wireGesture()
        TextRecognizer.warmUp()

        if let demo = DemoOptions(arguments: CommandLine.arguments) {
            runDemo(demo)
            return
        }

        tap.start()
        if !Permissions.accessibility || !Permissions.screenRecording || ClaudeSession.locateCLI() == nil {
            permissions.show()
        }
        // Accessibility can be granted while we are running; pick it up without a restart.
        tapTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.tap.isRunning, Permissions.accessibility, !self.updater.isUpdateRequired { self.tap.start() }
            self.updateStatusLine()
        }
        updateStatusLine()

        // Stay on the newest version: check now and every few hours.
        updater.onStateChange = { [weak self] state in self?.updateStateChanged(state) }
        updater.check()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 4 * 60 * 60, repeats: true) { [weak self] _ in self?.updater.check() }
        if CommandLine.arguments.contains("--update-now") { updater.updateNow() }
        if CommandLine.arguments.contains("--settings") { settingsWindow.show() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        query?.session.terminate()
        ScreenCapture.removeTemporaryFiles()
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let symbol = ["lasso.badge.sparkles", "lasso", "circle.dashed"].lazy
            .compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: "Circle to Search") }.first
        symbol?.isTemplate = true
        statusItem.button?.image = symbol

        let menu = NSMenu()
        menu.delegate = self
        statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        modelLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        modelLine.isEnabled = false
        menu.addItem(modelLine)
        menu.addItem(.separator())

        let recent = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
        recentMenu = NSMenu()
        recent.submenu = recentMenu
        menu.addItem(recent)
        menu.addItem(.separator())

        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Permissions…", action: #selector(showPermissions), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Circle to Search", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateStatusLine()
        modelLine.title = "Claude \(AppSettings.shared.modelLabel)"

        recentMenu.removeAllItems()
        let entries = HistoryStore.shared.entries
        if entries.isEmpty {
            let empty = NSMenuItem(title: "Nothing yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
            return
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        for entry in entries {
            let item = NSMenuItem(title: entry.title, action: #selector(reopen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id
            item.toolTip = formatter.localizedString(for: entry.date, relativeTo: Date())
            if let image = NSImage(data: entry.image) {
                image.size = NSSize(width: 26, height: 26 * image.size.height / max(image.size.width, 1)).clamped(maxHeight: 20)
                item.image = image
            }
            recentMenu.addItem(item)
        }
        recentMenu.addItem(.separator())
        recentMenu.addItem(withTitle: "Clear Recent", action: #selector(clearHistory), keyEquivalent: "").target = self
    }

    private func updateStatusLine() {
        if updater.isUpdateRequired {
            statusLine.title = "Update required"
        } else if !Permissions.accessibility {
            statusLine.title = "Needs Accessibility permission"
        } else if !Permissions.screenRecording {
            statusLine.title = "Needs Screen Recording permission"
        } else if !tap.isRunning {
            statusLine.title = "Starting…"
        } else {
            statusLine.title = "Hold \(AppSettings.shared.triggerLabel) and circle anything"
        }
    }

    /// An accessory app has no visible menu bar, but ⌘C/⌘V/⌘A in the follow-up field
    /// are still routed through the main menu's key equivalents.
    private func setUpEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    @objc private func showPermissions() { permissions.show() }
    @objc private func showSettings() { settingsWindow.show() }
    @objc private func clearHistory() { HistoryStore.shared.clear() }

    @objc private func checkForUpdates() {
        if updater.isUpdateRequired {
            updateWindow.show()
        } else {
            settingsWindow.show()
            updater.check(userInitiated: true)
        }
    }

    // MARK: Updates

    /// An out-of-date copy does nothing but ask to be updated.
    private func updateStateChanged(_ state: Updater.State) {
        if case .required = state {
            closeQuery()
            overlay.cancel()
            tap.stop()
            updateWindow.show()
        } else {
            updateWindow.close()
            if Permissions.accessibility { tap.start() }
        }
        updateStatusLine()
    }

    // MARK: Gesture

    private func wireGesture() {
        tap.onArm = { [weak self] point in self?.overlay.arm(at: point) }
        tap.onPointerMove = { [weak self] point in self?.overlay.pointerMoved(to: point) }
        tap.onBegin = { [weak self] point in
            guard let self else { return }
            self.closeQuery()
            self.overlay.begin(at: point)
        }
        tap.onDrag = { [weak self] point in self?.overlay.addPoint(point) }
        tap.onCancel = { [weak self] in self?.overlay.cancel() }
        tap.onFinish = { [weak self] in
            guard let self, let selection = self.overlay.finish() else { return }
            self.haptic()
            self.startQuery(selection, image: nil)
        }
        tap.onDoubleTap = { [weak self] point in self?.captureWindow(at: point) }
        tap.onIdleMouseDown = { [weak self] point in
            guard let self, let query = self.query, !query.panel.model.isPinned, !query.panel.contains(point) else { return }
            self.closeQuery()
        }
        tap.onEscape = { [weak self] in
            // A pinned popover only reacts to Esc while it has the keyboard.
            guard let self, let query = self.query, !query.panel.model.isPinned || query.panel.isKey else { return false }
            self.closeQuery()
            return true
        }
    }

    /// Double-tap: frame the whole window under the pointer (or the screen, if there is none).
    private func captureWindow(at point: CGPoint) {
        guard let screen = Geo.screen(containing: point) else { return }
        closeQuery()
        let frame = (WindowFinder.windowFrame(at: point) ?? screen.frame).intersection(screen.frame)
        guard let selection = overlay.select(rect: frame, from: point) else { return }
        haptic()
        startQuery(selection, image: nil)
    }

    private func haptic() {
        guard AppSettings.shared.haptics else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    // MARK: Query

    /// Hooks a query's popover and Claude session together.
    private func wire(_ query: Query) {
        let model = query.panel.model
        query.panel.onClose = { [weak self, weak query] in
            guard let self, let query, self.query === query else { return }
            self.closeQuery()
        }
        model.onSend = { [weak query, weak model] prompt in
            guard let query, let model else { return }
            if query.session.isStarted {
                query.session.ask(prompt)
            } else if let image = query.imageData {
                // Reopened from history: the old process is gone, so start a new one and
                // give it the conversation so far.
                query.session.start(image: image, prompt: Self.resumePrompt(for: model.messages.dropLast(), question: prompt))
            } else {
                model.isLoading = false
                model.errorText = "The screenshot for this answer is no longer available."
            }
        }
        model.onCopyText = { [weak query, weak model] in
            guard let query, let data = query.imageData,
                  let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  model?.copyTextFeedback != ResultModel.readingText else { return }
            model?.copyTextFeedback = ResultModel.readingText
            TextRecognizer.recognize(image) { text in
                guard !text.isEmpty else {
                    model?.flashCopyTextFeedback("No text found")
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                model?.flashCopyTextFeedback("Copied")
            }
        }
        query.session.onDelta = { [weak model] delta in model?.appendToAnswer(delta) }
        query.session.onStatus = { [weak model] status in model?.statusText = status }
        query.session.onTurnEnd = { [weak self, weak query, weak model] in
            model?.isLoading = false
            if self?.query === query { self?.overlay.setProcessing(false) }
        }
        query.session.onError = { [weak self, weak query, weak model] message in
            model?.isLoading = false
            model?.errorText = message
            if self?.query === query { self?.overlay.setProcessing(false) }
        }
    }

    private static func resumePrompt(for earlier: ArraySlice<ResultModel.Message>, question: String) -> String {
        let transcript = earlier.map { ($0.isUser ? "User: " : "You: ") + $0.text }.joined(separator: "\n\n")
        return "Earlier in this conversation about the attached screenshot:\n\n\(transcript)\n\nNow answer this: \(question)"
    }

    /// `image` is only supplied by the scripted demo; normally the selection is captured live.
    private func startQuery(_ selection: Selection, image providedImage: CGImage?) {
        closeQuery(keepSelection: true)
        let query = Query(selection: selection)
        self.query = query
        wire(query)
        query.panel.show()

        Task { @MainActor [weak self, weak query] in
            do {
                let image: CGImage
                if let providedImage {
                    image = providedImage
                } else {
                    image = try await ScreenCapture.capture(selection)
                }
                guard let self, let query, self.query === query else { return }
                let url = try ScreenCapture.writePNG(image)
                let data = try Data(contentsOf: url)
                query.imageURL = url
                query.imageData = data
                query.session.start(image: data)
            } catch {
                guard let self, let query, self.query === query else { return }
                query.panel.model.isLoading = false
                self.overlay.setProcessing(false)
                if Permissions.screenRecording {
                    query.panel.model.errorText = "Screen capture failed: \(error.localizedDescription)"
                } else {
                    query.panel.model.errorText = "Circle to Search needs Screen Recording permission to see what you circled."
                    self.permissions.show()
                }
            }
        }
    }

    /// Brings a past conversation back in a popover near the middle of the screen.
    @objc private func reopen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let entry = HistoryStore.shared.entries.first(where: { $0.id == id }),
              let screen = NSScreen.main else { return }
        closeQuery()
        let visible = screen.visibleFrame
        let anchor = CGRect(x: visible.midX - 224, y: visible.midY + 170, width: 0, height: 0)
        let query = Query(selection: Selection(rect: anchor, screen: screen), id: entry.id)
        query.imageData = entry.image
        query.panel.model.messages = entry.messages
        query.panel.model.isLoading = false
        self.query = query
        wire(query)
        query.panel.show()
    }

    private func closeQuery(keepSelection: Bool = false) {
        guard let query else {
            if !keepSelection { overlay.dismissSelection() }
            return
        }
        self.query = nil
        if let image = query.imageData {
            HistoryStore.shared.save(id: query.id, messages: query.panel.model.messages, image: image)
        }
        query.session.terminate()
        query.panel.onClose = nil
        query.panel.close()
        if let url = query.imageURL { try? FileManager.default.removeItem(at: url) }
        if !keepSelection { overlay.dismissSelection() }
    }

    // MARK: Scripted demo

    /// `--demo [--image file.png] [--snapshot out-prefix] [--ask question] [--backdrop] [--bottom]` draws a lasso
    /// by itself and runs the full pipeline, without the event tap or a live screen
    /// capture. Useful for trying the look and the Claude round-trip before any
    /// permission has been granted.
    private struct DemoOptions {
        var imagePath: String?
        var snapshotPrefix: String?
        var followUp: String?
        /// Puts a plain half-dark, half-light card behind the overlay and draws slowly.
        var backdrop = false
        /// Draws the lasso against the bottom edge of the screen.
        var atBottom = false

        init?(arguments: [String]) {
            guard arguments.contains("--demo") else { return nil }
            func value(after flag: String) -> String? {
                guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
                return arguments[index + 1]
            }
            imagePath = value(after: "--image")
            snapshotPrefix = value(after: "--snapshot")
            followUp = value(after: "--ask")
            backdrop = arguments.contains("--backdrop")
            atBottom = arguments.contains("--bottom")
        }
    }

    private func runDemo(_ options: DemoOptions) {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let center = CGPoint(x: visible.midX - 160, y: options.atBottom ? visible.minY + 70 : visible.midY + 40)
        let steps = options.backdrop ? 260 : 110
        var step = 0

        if options.backdrop {
            let card = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            card.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
            card.backgroundColor = NSColor(white: 0.11, alpha: 1)
            card.ignoresMouseEvents = true
            let light = NSView(frame: NSRect(x: center.x - screen.frame.minX, y: 0, width: screen.frame.width, height: screen.frame.height))
            light.wantsLayer = true
            light.layer?.backgroundColor = NSColor(white: 0.97, alpha: 1).cgColor
            if !CommandLine.arguments.contains("--dark") { card.contentView?.addSubview(light) }
            card.orderFrontRegardless()
            demoBackdrop = card
        }

        overlay.arm(at: CGPoint(x: center.x + 170, y: center.y))
        Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            // A slightly wobbly, overshooting ellipse, the way a hand draws one.
            let t = Double(step) / Double(steps)
            let angle = t * 2.15 * .pi
            let wobble = 1 + 0.05 * sin(angle * 3)
            let point = CGPoint(x: center.x + 170 * wobble * cos(angle), y: center.y + 100 * wobble * sin(angle))
            if step == 0 { self.overlay.begin(at: point) } else { self.overlay.addPoint(point) }
            if step == steps * 3 / 4, let prefix = options.snapshotPrefix {
                self.snapshot(self.overlay.debugDrawingView, to: prefix + "-stroke.png")
            }
            step += 1
            guard step > steps else { return }
            timer.invalidate()
            guard let selection = self.overlay.finish() else { return }
            let image = options.imagePath.flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            self.startQuery(selection, image: image)
            self.finishDemo(options)
        }
    }

    /// With `--snapshot`, the demo also exercises the follow-up, text recognition and
    /// history, writes what happened next to the snapshot prefix, and quits.
    private func finishDemo(_ options: DemoOptions) {
        guard let prefix = options.snapshotPrefix else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            self?.snapshot(self?.overlay.debugSelectedView, to: prefix + "-frame.png")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.report(to: prefix + "-answer.txt")
            // Same recognizer as "Copy text", but written to a file so the demo leaves the clipboard alone.
            if let data = self?.query?.imageData,
               let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                TextRecognizer.recognize(image) { text in
                    try? text.write(toFile: prefix + "-ocr.txt", atomically: true, encoding: .utf8)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            if let question = options.followUp { self?.query?.panel.model.ask(question) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 32) { [weak self] in
            guard let self else { return }
            if options.followUp != nil { self.report(to: prefix + "-followup.txt") }
            // Close, then reopen from history and ask once more to prove the conversation survives.
            self.closeQuery()
            self.menuNeedsUpdate(self.recentMenu)
            if let item = self.recentMenu.items.first(where: { $0.representedObject is UUID }) {
                self.reopen(item)
                self.query?.panel.model.ask("Repeat your very first answer in exactly three words.")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 42) { [weak self] in
            self?.report(to: prefix + "-history.txt")
            NSApp.terminate(nil)
        }
    }

    private func report(to path: String) {
        guard let query else { return }
        let model = query.panel.model
        let lines = model.messages.map { ($0.isUser ? "USER: " : "CLAUDE: ") + $0.text }
            + ["loading=\(model.isLoading) error=\(model.errorText ?? "none") frame=\(query.panel.frame) "
                + "visible=\(NSScreen.main?.visibleFrame ?? .zero) history=\(HistoryStore.shared.entries.count)"]
        try? lines.joined(separator: "\n\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func snapshot(_ view: NSView?, to path: String) {
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

private extension NSSize {
    /// Scales the size down, keeping its proportions, so it is at most `maxHeight` tall.
    func clamped(maxHeight: CGFloat) -> NSSize {
        guard height > maxHeight, height > 0 else { return self }
        return NSSize(width: width * maxHeight / height, height: maxHeight)
    }
}

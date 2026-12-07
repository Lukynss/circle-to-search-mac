import AppKit

/// Everything that belongs to one circled region: its popover and its Claude process.
private final class Query {
    let panel: ResultPanelController
    let session = ClaudeSession()
    var imageURL: URL?

    init(selection: Selection) {
        panel = ResultPanelController(selection: selection)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let overlay = OverlayController()
    private let tap = EventTap()
    private let permissions = PermissionsWindowController()
    private var query: Query?
    private var tapTimer: Timer?
    private var statusLine: NSMenuItem!
    private var demoBackdrop: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Writing to a claude process that has already exited must not kill the app.
        signal(SIGPIPE, SIG_IGN)
        ScreenCapture.removeTemporaryFiles()

        setUpStatusItem()
        setUpEditMenu()
        wireGesture()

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
            if !self.tap.isRunning, Permissions.accessibility { self.tap.start() }
            self.updateStatusLine()
        }
        updateStatusLine()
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
        statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        let model = NSMenuItem(title: "Claude \(ClaudeSession.modelLabel)", action: nil, keyEquivalent: "")
        model.isEnabled = false
        menu.addItem(model)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Permissions…", action: #selector(showPermissions), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Circle to Search", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    private func updateStatusLine() {
        if !Permissions.accessibility {
            statusLine.title = "Needs Accessibility permission"
        } else if !Permissions.screenRecording {
            statusLine.title = "Needs Screen Recording permission"
        } else if !tap.isRunning {
            statusLine.title = "Starting…"
        } else {
            statusLine.title = "Hold § and circle anything"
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

    @objc private func showPermissions() {
        permissions.show()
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
            self.startQuery(selection, image: nil)
        }
        tap.onIdleMouseDown = { [weak self] point in
            guard let self, let query = self.query, !query.panel.contains(point) else { return }
            self.closeQuery()
        }
        tap.onEscape = { [weak self] in
            guard let self, self.query != nil else { return false }
            self.closeQuery()
            return true
        }
    }

    // MARK: Query

    /// `image` is only supplied by the scripted demo; normally the selection is captured live.
    private func startQuery(_ selection: Selection, image providedImage: CGImage?) {
        closeQuery(keepSelection: true)
        let query = Query(selection: selection)
        self.query = query

        query.panel.onClose = { [weak self, weak query] in
            guard let self, let query, self.query === query else { return }
            self.closeQuery()
        }
        query.panel.model.onSend = { [weak query] question in query?.session.ask(question) }
        query.session.onDelta = { [weak query] delta in query?.panel.model.appendToAnswer(delta) }
        query.session.onTurnEnd = { [weak self, weak query] in
            query?.panel.model.isLoading = false
            if self?.query === query { self?.overlay.setProcessing(false) }
        }
        query.session.onError = { [weak self, weak query] message in
            query?.panel.model.isLoading = false
            query?.panel.model.errorText = message
            if self?.query === query { self?.overlay.setProcessing(false) }
        }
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
                query.imageURL = url
                query.session.start(imageURL: url)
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

    private func closeQuery(keepSelection: Bool = false) {
        guard let query else {
            if !keepSelection { overlay.dismissSelection() }
            return
        }
        self.query = nil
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

    private func finishDemo(_ options: DemoOptions) {
        guard let prefix = options.snapshotPrefix else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            self?.snapshot(self?.overlay.debugSelectedView, to: prefix + "-frame.png")
            self?.snapshot(self?.query?.panel.contentView, to: prefix + "-loading.png")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.snapshot(self?.query?.panel.contentView, to: prefix + "-answer.png")
            self?.report(to: prefix + "-answer.txt")
            if let question = options.followUp { self?.query?.panel.model.ask(question) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            if options.followUp != nil {
                self?.snapshot(self?.query?.panel.contentView, to: prefix + "-followup.png")
                self?.report(to: prefix + "-followup.txt")
            }
            NSApp.terminate(nil)
        }
    }

    private func report(to path: String) {
        guard let query else { return }
        let model = query.panel.model
        let lines = model.messages.map { ($0.isUser ? "USER: " : "CLAUDE: ") + $0.text }
            + ["loading=\(model.isLoading) error=\(model.errorText ?? "none") frame=\(query.panel.frame) "
                + "visible=\(NSScreen.main?.visibleFrame ?? .zero)"]
        try? lines.joined(separator: "\n\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func snapshot(_ view: NSView?, to path: String) {
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

import AppKit
import UniformTypeIdentifiers

/// Everything that belongs to one circled region: its popover and its active AI session.
private final class Query {
    let id: UUID
    let panel: ResultPanelController
    var session: AISession?
    var sessionProvider: AIProvider?
    var sessionModel: String?
    var sessionEffort: String?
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
    private let onboarding = OnboardingWindowController()
    private let settingsWindow = SettingsWindowController()
    private let updateWindow = UpdateWindowController()
    private let updater = Updater.shared

    private var activeQuery: Query?
    private var pinnedQueries: [Query] = []
    private var pendingOCROnly = false

    private var tapTimer: Timer?
    private var updateTimer: Timer?
    private var statusLine: NSMenuItem!
    private var modelLine: NSMenuItem!
    private var captureRectItem: NSMenuItem!
    private var captureLassoItem: NSMenuItem!
    private var captureOCRItem: NSMenuItem!
    private var recentItem: NSMenuItem!
    private var settingsMenuItem: NSMenuItem!
    private var permissionsMenuItem: NSMenuItem!
    private var onboardingMenuItem: NSMenuItem!
    private var updateMenuItem: NSMenuItem!
    private var quitMenuItem: NSMenuItem!
    private var recentMenu: NSMenu!
    private var demoBackdrop: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Writing to a CLI subprocess that has already exited must not kill the app.
        signal(SIGPIPE, SIG_IGN)
        ScreenCapture.removeTemporaryFiles()
        ResultPanel.installGlobalMenuObservers()

        onboarding.onOpenSettings = { [weak self] in self?.settingsWindow.show() }

        setUpStatusItem()
        setUpEditMenu()
        wireGesture()
        TextRecognizer.warmUp()

        if let demo = DemoOptions(arguments: CommandLine.arguments) {
            runDemo(demo)
            return
        }

        tap.start()
        let hasAnyCLI = ClaudeSession.locateCLI() != nil || CodexCLISession.locateCLI() != nil || GeminiCLISession.locateCLI() != nil
        if CommandLine.arguments.contains("--onboarding") || !AppSettings.shared.hasCompletedOnboarding {
            onboarding.show()
        } else if !Permissions.accessibility || !Permissions.screenRecording || !hasAnyCLI {
            permissions.show()
        }

        tapTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.tap.isRunning, Permissions.accessibility { self.tap.start() }
            self.updateStatusLine()
        }
        updateStatusLine()

        updater.onStateChange = { [weak self] _ in self?.updateStatusLine() }
        updater.check()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 4 * 60 * 60, repeats: true) { [weak self] _ in self?.updater.check() }
        if CommandLine.arguments.contains("--update-now") { updater.updateNow() }
        if CommandLine.arguments.contains("--settings") { settingsWindow.show() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        activeQuery?.session?.terminate()
        for q in pinnedQueries { q.session?.terminate() }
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

        captureRectItem = menu.addItem(withTitle: "", action: #selector(captureRectangle), keyEquivalent: "")
        captureRectItem.target = self
        captureLassoItem = menu.addItem(withTitle: "", action: #selector(captureLasso), keyEquivalent: "")
        captureLassoItem.target = self
        captureOCRItem = menu.addItem(withTitle: "", action: #selector(captureOCROnly), keyEquivalent: "")
        captureOCRItem.target = self
        menu.addItem(.separator())

        recentItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        recentMenu = NSMenu()
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)
        menu.addItem(.separator())

        settingsMenuItem = menu.addItem(withTitle: "", action: #selector(showSettings), keyEquivalent: ",")
        settingsMenuItem.target = self
        permissionsMenuItem = menu.addItem(withTitle: "", action: #selector(showPermissions), keyEquivalent: "")
        permissionsMenuItem.target = self
        onboardingMenuItem = menu.addItem(withTitle: "", action: #selector(showOnboarding), keyEquivalent: "")
        onboardingMenuItem.target = self
        updateMenuItem = NSMenuItem(title: "", action: #selector(checkForUpdates), keyEquivalent: "")
        updateMenuItem.target = self
        menu.addItem(updateMenuItem)
        menu.addItem(.separator())
        quitMenuItem = menu.addItem(withTitle: "", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        localizeMenuItems()
    }

    private func localizeMenuItems() {
        captureRectItem.title = L10n.t("Capture Region (Rectangle)…", cs: "Vybrat oblast (obdélník)…")
        captureLassoItem.title = L10n.t("Capture Lasso…", cs: "Vybrat lasem…")
        captureOCRItem.title = L10n.t("Quick OCR Region (Copy Text)…", cs: "Rychlé OCR (zkopírovat text)…")
        recentItem.title = L10n.t("Recent", cs: "Poslední")
        settingsMenuItem.title = L10n.t("Settings…", cs: "Nastavení…")
        permissionsMenuItem.title = L10n.t("Permissions…", cs: "Oprávnění…")
        onboardingMenuItem.title = L10n.t("Show Onboarding…", cs: "Průvodce (Onboarding)…")
        quitMenuItem.title = L10n.t("Quit Circle to Search", cs: "Ukončit Circle to Search")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        localizeMenuItems()
        updateStatusLine()
        modelLine.title = AppSettings.shared.providerAndModelLabel
        updateMenuItem.title = updater.hasUpdate
            ? L10n.t("Update Available (\(updater.behindCount) newer)…", cs: "Aktualizace k dispozici (\(updater.behindCount) novějších)…")
            : L10n.t("Check for Updates…", cs: "Zkontrolovat aktualizace…")

        recentMenu.removeAllItems()
        let entries = HistoryStore.shared.entries
        if entries.isEmpty {
            let empty = NSMenuItem(title: L10n.t("Nothing yet", cs: "Zatím nic"), action: nil, keyEquivalent: "")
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
        recentMenu.addItem(withTitle: L10n.t("Clear Recent", cs: "Vymazat historii"), action: #selector(clearHistory), keyEquivalent: "").target = self
    }

    private func updateStatusLine() {
        if !Permissions.accessibility {
            statusLine.title = L10n.t("Needs Accessibility permission", cs: "Vyžaduje oprávnění Zpřístupnění")
        } else if !Permissions.screenRecording {
            statusLine.title = L10n.t("Needs Screen Recording permission", cs: "Vyžaduje oprávnění Záznam obrazovky")
        } else if !tap.isRunning {
            statusLine.title = L10n.t("Starting…", cs: "Spouštění…")
        } else {
            statusLine.title = L10n.t(
                "Hold \(AppSettings.shared.triggerLabel) and circle anything",
                cs: "Podrž \(AppSettings.shared.triggerLabel) a zakroužkuj cokoliv"
            )
        }
    }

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
    @objc private func showOnboarding() { onboarding.show() }
    @objc private func showSettings() { settingsWindow.show() }
    @objc private func clearHistory() { HistoryStore.shared.clear() }

    @objc private func captureRectangle() {
        guard tap.isRunning else { permissions.show(); return }
        pendingOCROnly = false
        tap.startManualCapture(rectangle: true)
    }

    @objc private func captureLasso() {
        guard tap.isRunning else { permissions.show(); return }
        pendingOCROnly = false
        tap.startManualCapture(rectangle: false)
    }

    @objc private func captureOCROnly() {
        guard tap.isRunning else { permissions.show(); return }
        pendingOCROnly = true
        tap.startManualCapture(rectangle: true)
    }

    @objc private func checkForUpdates() {
        if updater.hasUpdate {
            updateWindow.show()
        } else {
            settingsWindow.show()
            updater.check(userInitiated: true)
        }
    }

    // MARK: Gesture

    private func wireGesture() {
        tap.onArm = { [weak self] point in self?.overlay.arm(at: point) }
        tap.onPointerMove = { [weak self] point in self?.overlay.pointerMoved(to: point) }
        tap.onBegin = { [weak self] point, isRectangle in
            guard let self else { return }
            self.releaseActiveQueryForNewCapture()
            self.overlay.begin(at: point, rectangle: isRectangle)
        }
        tap.onDrag = { [weak self] point, isRectangle in
            self?.overlay.addPoint(point, rectangle: isRectangle)
        }
        tap.onCancel = { [weak self] in
            self?.pendingOCROnly = false
            self?.overlay.cancel()
        }
        tap.onFinish = { [weak self] in
            guard let self else { return }
            let autoSend = !AppSettings.shared.waitForPrompt && !self.pendingOCROnly
            guard let selection = self.overlay.finish(processing: autoSend) else {
                self.pendingOCROnly = false
                return
            }
            self.haptic()
            let ocrOnly = self.pendingOCROnly
            self.pendingOCROnly = false
            self.startQuery(selection, image: nil, ocrOnly: ocrOnly)
        }
        tap.onDoubleTap = { [weak self] point in self?.captureWindow(at: point) }
        tap.onIdleMouseDown = { [weak self] point in
            guard let self else { return }
            // Never dismiss while any NSMenu (model/effort, context menu) or modal panel (Save) is active.
            if ResultPanel.shouldIgnoreDismissEvents { return }
            // Clicking inside any open panel (active or pinned) should never dismiss anything.
            if let active = self.activeQuery, active.panel.contains(point) { return }
            if self.pinnedQueries.contains(where: { $0.panel.contains(point) }) { return }
            if let active = self.activeQuery, !active.panel.model.isPinned {
                self.closeQuery(active)
            }
            // Also dismiss any previously-pinned query whose pin was toggled back off.
            for unpinned in self.pinnedQueries where !unpinned.panel.model.isPinned {
                self.closeQuery(unpinned)
            }
        }
        tap.onEscape = { [weak self] in
            guard let self else { return false }
            // Let Esc dismiss an open NSMenu or modal panel (e.g. NSSavePanel) first.
            if ResultPanel.shouldIgnoreEscapeEvents { return false }
            // If another window of our app (Settings, Onboarding, Permissions, Update) has key focus,
            // let that window handle Esc instead of closing a background popover.
            if let keyWindow = NSApp.keyWindow, !(keyWindow is ResultPanel) { return false }
            // First check if any pinned panel has key focus.
            if let keyPinned = self.pinnedQueries.first(where: { $0.panel.isKey }) {
                if keyPinned.panel.model.isLoading {
                    keyPinned.panel.model.onStop?()
                } else {
                    self.closeQuery(keyPinned)
                }
                return true
            }
            // Otherwise handle the active query if it's unpinned or has key focus.
            if let active = self.activeQuery,
               !active.panel.model.isPinned || active.panel.isKey {
                if active.panel.model.isLoading {
                    active.panel.model.onStop?()
                } else {
                    self.closeQuery(active)
                }
                return true
            }
            // Finally handle any previously-pinned query that was unpinned.
            if let unpinned = self.pinnedQueries.last(where: { !$0.panel.model.isPinned }) {
                if unpinned.panel.model.isLoading {
                    unpinned.panel.model.onStop?()
                } else {
                    self.closeQuery(unpinned)
                }
                return true
            }
            return false
        }
    }

    private func captureWindow(at point: CGPoint) {
        guard let screen = Geo.screen(containing: point) else { return }
        releaseActiveQueryForNewCapture()
        let frame = (WindowFinder.windowFrame(at: point) ?? screen.frame).intersection(screen.frame)
        let autoSend = !AppSettings.shared.waitForPrompt
        guard let selection = overlay.select(rect: frame, from: point, processing: autoSend) else { return }
        haptic()
        startQuery(selection, image: nil, ocrOnly: false)
    }

    private func haptic() {
        guard AppSettings.shared.haptics else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    // MARK: Query Wiring & Lifecycle

    /// Keeps pinned active query alive in `pinnedQueries`; otherwise closes it cleanly.
    private func releaseActiveQueryForNewCapture(keepSelection: Bool = false) {
        guard let active = activeQuery else {
            if !keepSelection { overlay.dismissSelection() }
            return
        }
        if active.panel.model.isPinned {
            activeQuery = nil
            if !pinnedQueries.contains(where: { $0 === active }) {
                pinnedQueries.append(active)
            }
            if !keepSelection { overlay.dismissSelection() }
        } else {
            closeQuery(active, keepSelection: keepSelection)
        }
    }

    private func wire(_ query: Query) {
        let model = query.panel.model
        query.panel.onClose = { [weak self, weak query] in
            guard let self, let query else { return }
            self.closeQuery(query)
        }
        model.onOpenSettings = { [weak self] in
            self?.settingsWindow.show(tab: 1)
        }
        model.onSend = { [weak self, weak query] prompt in
            guard let self, let query else { return }
            self.sendPrompt(prompt, on: query)
        }
        model.onStop = { [weak self, weak query] in
            guard let self, let query else { return }
            query.session?.cancelCurrentTurn()
            query.panel.model.isLoading = false
            query.panel.model.statusText = nil
            if self.activeQuery === query { self.overlay.setProcessing(false) }
        }
        model.onRetry = { [weak self, weak query] in
            guard let self, let query else { return }
            let retryPrompt = query.panel.model.lastPromptSent ?? AIPrompts.firstPrompt
            query.panel.model.errorText = nil
            query.panel.model.isLoading = true
            // Force a fresh session on retry.
            query.session?.terminate()
            query.session = nil
            self.sendPrompt(retryPrompt, on: query)
        }
        model.onCopyText = { [weak query, weak model] in
            guard let query, let data = query.imageData,
                  let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  model?.isReadingText != true else { return }
            model?.isReadingText = true
            model?.copyTextFeedback = ResultModel.readingText
            TextRecognizer.recognize(image) { text in
                guard !text.isEmpty else {
                    model?.flashCopyTextFeedback(L10n.t("No text found", cs: "Text nenalezen"))
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                model?.flashCopyTextFeedback(L10n.t("Copied", cs: "Zkopírováno"))
            }
        }
        model.onCopyImage = { [weak query, weak model] in
            guard let query, let data = query.imageData, let nsImage = NSImage(data: data) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([nsImage])
            NSPasteboard.general.setData(data, forType: .png)
            model?.flashImageFeedback(L10n.t("Copied", cs: "Zkopírováno"))
        }
        model.onSaveImage = { [weak query, weak model] in
            guard let query, let data = query.imageData else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "circle-to-search.png"
            // Float above the popover so ResultPanel never covers the Save dialog.
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
            ResultPanel.isPresentingModal = true
            defer {
                ResultPanel.isPresentingModal = false
                ResultPanel.lastMenuCloseTime = CACurrentMediaTime()
            }
            NSApp.activate(ignoringOtherApps: true)
            if panel.runModal() == .OK, let url = panel.url {
                try? data.write(to: url, options: .atomic)
                model?.flashImageFeedback(L10n.t("Saved", cs: "Uloženo"))
            }
        }
    }

    private func sendPrompt(_ prompt: String, on query: Query) {
        let model = query.panel.model
        guard let imageData = query.imageData else {
            model.isLoading = false
            model.errorText = L10n.t(
                "The screenshot for this answer is no longer available.",
                cs: "Snímek obrazovky pro tuto odpověď již není k dispozici."
            )
            return
        }

        if activeQuery === query {
            overlay.setProcessing(true)
        }

        let sameConfig = query.sessionProvider == model.selectedProvider
            && query.sessionModel == model.selectedModel
            && query.sessionEffort == model.selectedEffort

        // Reuse existing live session if same provider/model and still alive.
        if let existing = query.session, sameConfig, existing.isStarted,
           (existing.isRunning || !existing.provider.isCLI) {
            existing.ask(prompt)
            return
        }

        // Start a fresh session (first turn, switched provider/model, dead CLI, or reopened from history).
        query.session?.terminate()
        let session = AISessionFactory.make(
            provider: model.selectedProvider,
            model: model.selectedModel,
            effort: model.selectedEffort
        )
        session.onDelta = { [weak model] delta in model?.appendToAnswer(delta) }
        session.onStatus = { [weak model] status in model?.statusText = status }
        session.onTurnEnd = { [weak self, weak query, weak model] in
            model?.isLoading = false
            model?.statusText = nil
            if self?.activeQuery === query { self?.overlay.setProcessing(false) }
        }
        session.onError = { [weak self, weak query, weak model] message in
            model?.isLoading = false
            model?.statusText = nil
            model?.errorText = message
            if self?.activeQuery === query { self?.overlay.setProcessing(false) }
        }

        query.session = session
        query.sessionProvider = model.selectedProvider
        query.sessionModel = model.selectedModel
        query.sessionEffort = model.selectedEffort

        // Include earlier turns if continuing a conversation after switching models or reopening history.
        let earlierMessages = model.messages.dropLast(model.messages.last?.isUser == true ? 1 : 0)
            .map { (isUser: $0.isUser, text: $0.text) }
        let startPrompt = earlierMessages.isEmpty
            ? prompt
            : AIPrompts.resumePrompt(for: earlierMessages, question: prompt)

        session.start(image: imageData, prompt: startPrompt)
    }

    private func startQuery(_ selection: Selection, image providedImage: CGImage?, ocrOnly: Bool = false) {
        releaseActiveQueryForNewCapture(keepSelection: true)
        let query = Query(selection: selection)
        activeQuery = query
        wire(query)
        query.panel.model.isCapturing = true
        query.panel.model.isLoading = false
        query.panel.show()
        // Keep the selection overlay anchored visibly right beneath the popover.
        overlay.keepSelectionVisible(below: query.panel.windowNumber)

        Task { @MainActor [weak self, weak query] in
            do {
                let image: CGImage
                if let providedImage {
                    image = providedImage
                } else {
                    image = try await ScreenCapture.capture(selection)
                }
                guard let self, let query, self.activeQuery === query else { return }
                let data = try ScreenCapture.encodePNG(image)
                query.imageData = data
                query.panel.model.previewImage = NSImage(data: data)
                query.panel.model.previewPixelSize = CGSize(width: image.width, height: image.height)
                query.panel.model.isCapturing = false

                if ocrOnly {
                    query.panel.model.onCopyText?()
                    self.overlay.setProcessing(false)
                } else if !AppSettings.shared.waitForPrompt {
                    query.panel.model.ask(nil)
                }
            } catch {
                guard let self, let query, self.activeQuery === query else { return }
                query.panel.model.isCapturing = false
                query.panel.model.isLoading = false
                self.overlay.setProcessing(false)
                if Permissions.screenRecording {
                    query.panel.model.errorText = L10n.t(
                        "Screen capture failed: \(error.localizedDescription)",
                        cs: "Snímání obrazovky selhalo: \(error.localizedDescription)"
                    )
                } else {
                    query.panel.model.errorText = L10n.t(
                        "Circle to Search needs Screen Recording permission to see what you circled.",
                        cs: "Circle to Search potřebuje oprávnění Záznam obrazovky, aby vidělo tvůj výběr."
                    )
                    self.permissions.show()
                }
            }
        }
    }

    @objc private func reopen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let entry = HistoryStore.shared.entries.first(where: { $0.id == id }),
              let screen = NSScreen.main else { return }
        releaseActiveQueryForNewCapture()
        let visible = screen.visibleFrame
        let anchor = CGRect(x: visible.midX - 224, y: visible.midY + 170, width: 0, height: 0)
        let query = Query(selection: Selection(rect: anchor, screen: screen), id: entry.id)
        query.imageData = entry.image
        query.panel.model.previewImage = NSImage(data: entry.image)
        if let nsImg = query.panel.model.previewImage {
            if let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                query.panel.model.previewPixelSize = CGSize(width: cg.width, height: cg.height)
            } else {
                query.panel.model.previewPixelSize = nsImg.size
            }
        }
        if let provider = AIProvider(rawValue: entry.providerRaw) {
            query.panel.model.selectedProvider = provider
            query.panel.model.selectedModel = entry.model
        }
        query.panel.model.messages = entry.messages
        query.panel.model.isLoading = false
        activeQuery = query
        wire(query)
        query.panel.show()
    }

    private func closeQuery(_ query: Query, keepSelection: Bool = false) {
        let wasActive = (activeQuery === query)
        if wasActive {
            activeQuery = nil
        } else {
            pinnedQueries.removeAll { $0 === query }
        }
        if let image = query.imageData {
            HistoryStore.shared.save(
                id: query.id,
                messages: query.panel.model.messages,
                image: image,
                provider: query.panel.model.selectedProvider,
                model: query.panel.model.selectedModel
            )
        }
        query.session?.terminate()
        query.session = nil
        query.panel.onClose = nil
        query.panel.close()
        if wasActive && !keepSelection { overlay.dismissSelection() }
    }

    // MARK: Scripted demo

    private struct DemoOptions {
        var imagePath: String?
        var snapshotPrefix: String?
        var followUp: String?
        var backdrop = false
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
            guard let selection = self.overlay.finish(processing: true) else { return }
            let image = options.imagePath.flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            self.startQuery(selection, image: image)
            self.finishDemo(options)
        }
    }

    private func finishDemo(_ options: DemoOptions) {
        guard let prefix = options.snapshotPrefix else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            self?.snapshot(self?.overlay.debugSelectedView, to: prefix + "-frame.png")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.report(to: prefix + "-answer.txt")
            if let data = self?.activeQuery?.imageData,
               let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                TextRecognizer.recognize(image) { text in
                    try? text.write(toFile: prefix + "-ocr.txt", atomically: true, encoding: .utf8)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            if let question = options.followUp { self?.activeQuery?.panel.model.ask(question) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 32) { [weak self] in
            guard let self else { return }
            if options.followUp != nil { self.report(to: prefix + "-followup.txt") }
            if let q = self.activeQuery { self.closeQuery(q) }
            self.menuNeedsUpdate(self.recentMenu)
            if let item = self.recentMenu.items.first(where: { $0.representedObject is UUID }) {
                self.reopen(item)
                self.activeQuery?.panel.model.ask("Repeat your very first answer in exactly three words.")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 42) { [weak self] in
            self?.report(to: prefix + "-history.txt")
            NSApp.terminate(nil)
        }
    }

    private func report(to path: String) {
        guard let query = activeQuery else { return }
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
    func clamped(maxHeight: CGFloat) -> NSSize {
        guard height > maxHeight, height > 0 else { return self }
        return NSSize(width: width * maxHeight / height, height: maxHeight)
    }
}

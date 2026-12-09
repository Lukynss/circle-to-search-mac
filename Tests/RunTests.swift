import AppKit
import Foundation

@main
struct TestRunner {
    static var passed = 0
    static var failed = 0

    static func expect(_ condition: Bool, _ message: String, line: Int = #line) {
        if condition {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL [line \(line)]: \(message)\n", stderr)
        }
    }

    static func main() {
        testMarkdownParser()
        testClaudeStreamParsing()
        testHistoryPersistenceAndSearch()
        testProvidersAndPrompts()
        testTrailViewLayerHostingAndSelection()
        testLocalization()
        testMenuAndModalDismissGuards()

        print("Unit tests: \(passed) passed, \(failed) failed.")
        exit(failed == 0 ? 0 : 1)
    }

    static func testMarkdownParser() {
        let md = """
        # Title

        Intro line one
        Intro line two

        > Quote line 1
        > Quote line 2

        - Bullet A
          - Nested B
        1. Numbered

        | Name | Value |
        | --- | --- |
        | Foo | 42 |
        | Bar | 99 |

        ```swift
        let x = 1
        ```

        ---
        """
        let blocks = MarkdownParser.parse(md)
        expect(blocks.count == 9, "Expected 9 markdown blocks, got \(blocks.count)")
        expect(blocks[0] == .heading(level: 1, text: "Title"), "Heading parsed")
        expect(blocks[1] == .paragraph("Intro line one\nIntro line two"), "Paragraph merged")
        expect(blocks[2] == .quote("Quote line 1\nQuote line 2"), "Multi-line quote merged")
        expect(blocks[3] == .item(marker: "•", indent: 0, text: "Bullet A"), "Top bullet")
        expect(blocks[4] == .item(marker: "•", indent: 1, text: "Nested B"), "Nested bullet")
        expect(blocks[5] == .item(marker: "1.", indent: 0, text: "Numbered"), "Numbered item")
        expect(blocks[6] == .table(headers: ["Name", "Value"], rows: [["Foo", "42"], ["Bar", "99"]]), "Table parsed")
        expect(blocks[7] == .code(language: "swift", content: "let x = 1"), "Code block with language")
        expect(blocks[8] == .rule, "Horizontal rule")

        // Unterminated fence while streaming
        let partial = MarkdownParser.parse("```python\nprint(1)")
        expect(partial == [.code(language: "python", content: "print(1)")], "Unterminated code fence handled")
    }

    static func testClaudeStreamParsing() {
        let session = ClaudeSession(model: "haiku", effort: "low")
        var chunks: [String] = []
        var statuses: [String?] = []
        var ended = 0
        var errorMsg: String?

        session.onDelta = { chunks.append($0) }
        session.onStatus = { statuses.append($0) }
        session.onTurnEnd = { ended += 1 }
        session.onError = { errorMsg = $0 }

        let events: [[String: Any]] = [
            ["type": "stream_event", "event": ["type": "message_start"]],
            ["type": "stream_event", "event": ["type": "content_block_start", "content_block": ["type": "tool_use", "name": "WebSearch"]]],
            ["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": "Hello "]]],
            ["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": "world"]]],
            ["type": "result", "is_error": false, "result": "Hello world"],
        ]
        var payload = Data()
        for e in events {
            let line = try! JSONSerialization.data(withJSONObject: e)
            payload.append(line)
            payload.append(0x0A)
        }
        session.consume(payload)

        expect(chunks.joined() == "Hello world", "Streamed deltas assembled")
        expect(statuses.contains("Searching the web…"), "WebSearch status emitted")
        expect(errorMsg == nil, "No error on success")
        _ = ended
    }

    static func testHistoryPersistenceAndSearch() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CTS-HistoryTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let oldPersist = AppSettings.shared.persistHistory
        AppSettings.shared.persistHistory = true
        defer { AppSettings.shared.persistHistory = oldPersist }

        let store = HistoryStore(storageDirectory: tempDir)
        let id = UUID()
        let img = Data([0x89, 0x50, 0x4E, 0x47])
        store.save(
            id: id,
            messages: [
                ResultModel.Message(isUser: true, text: "What is Swift?"),
                ResultModel.Message(isUser: false, text: "Swift is Apple's programming language."),
            ],
            image: img,
            provider: .claudeCLI,
            model: "claude-haiku-5-5"
        )
        expect(store.entries.count == 1, "Saved 1 history entry")
        expect(store.search("apple").count == 1, "Search matches answer")
        expect(store.search("rust").isEmpty, "Search filters non-matching")

        // Reload from disk in a fresh store instance
        let reloaded = HistoryStore(storageDirectory: tempDir)
        expect(reloaded.entries.count == 1, "Reloaded 1 entry from disk")
        expect(reloaded.entries.first?.id == id, "Reloaded matching UUID")
        expect(reloaded.entries.first?.image == img, "Reloaded image bytes")

        reloaded.clear()
        expect(reloaded.entries.isEmpty, "Cleared history")
    }

    static func testProvidersAndPrompts() {
        expect(AIProvider.allCases.count == 7, "All 7 AI providers registered")
        for p in AIProvider.allCases {
            expect(!p.presetModels.isEmpty, "\(p.displayName) has preset models")
        }
        let resumed = AIPrompts.resumePrompt(for: [(true, "Q1"), (false, "A1")], question: "Q2")
        expect(resumed.contains("User: Q1") && resumed.contains("Assistant: A1") && resumed.contains("Q2"), "Resume prompt builds transcript")

        let expanded = AppSettings.shared.expandedPrompt("Translate into {language}")
        expect(!expanded.contains("{language}"), "Template expands {language}")
    }

    static func testTrailViewLayerHostingAndSelection() {
        let view = TrailView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        expect(view.wantsLayer, "TrailView wantsLayer is true")
        expect(view.layer != nil, "TrailView has explicit root CALayer")
        expect((view.layer?.sublayers?.count ?? 0) >= 6, "TrailView sublayers attached to root layer")

        // Test rectangle selection mode
        view.beginStroke(at: CGPoint(x: 100, y: 100), rectangle: true)
        view.addPoint(CGPoint(x: 320, y: 260), rectangle: true)
        let rectResult = view.endStroke(padding: 16)
        expect(rectResult != nil, "Rectangle selection produces valid box")
        expect(rectResult?.box == CGRect(x: 100, y: 100, width: 220, height: 160), "Rectangle bounds exact")

        // Test freehand lasso selection
        view.beginStroke(at: CGPoint(x: 200, y: 200), rectangle: false)
        for i in 1...24 {
            let a = CGFloat(i) / 24 * 2 * .pi
            view.addPoint(CGPoint(x: 200 + 60 * cos(a), y: 200 + 50 * sin(a)), rectangle: false)
        }
        let lassoResult = view.endStroke(padding: 16)
        expect(lassoResult != nil, "Lasso selection produces valid box")
        if let res = lassoResult {
            view.showSelection(res.box, morphingFrom: res.lasso, processing: false)
            expect(view.hasSelection, "showSelection marks hasSelection = true")
        }

        // Smooth continuous rounded rect geometry check
        let path = TrailView.continuousRoundedRect(in: CGRect(x: 0, y: 0, width: 200, height: 120), radius: 18)
        expect(!path.isEmpty, "continuousRoundedRect produces non-empty path")
        let bb = path.boundingBoxOfPath
        expect(abs(bb.width - 200) < 1 && abs(bb.height - 120) < 1, "continuousRoundedRect preserves exact dimensions")

        // Smooth cubic Bézier morph check on tall narrow rect
        let tallRect = CGRect(x: 100, y: 50, width: 416, height: 678)
        let sampleLasso = [
            CGPoint(x: 110, y: 60), CGPoint(x: 500, y: 70),
            CGPoint(x: 510, y: 710), CGPoint(x: 105, y: 720),
        ]
        let morph = TrailView.smoothMorphPaths(lasso: sampleLasso, rect: tallRect, radius: 18)
        expect(!morph.from.isEmpty && !morph.to.isEmpty, "smoothMorphPaths produces valid cubic Bézier paths")
        let morphBB = morph.to.boundingBoxOfPath
        expect(abs(morphBB.width - 416) < 2 && abs(morphBB.height - 678) < 2, "smoothMorphPaths target matches rect dimensions")
    }

    static func testLocalization() {
        expect(L10n.uiLanguage(for: "cs", preferredLanguages: ["en-US"]) == .czech, "Explicit cs selects Czech")
        expect(L10n.uiLanguage(for: "en", preferredLanguages: ["cs-CZ"]) == .english, "Explicit en selects English")
        expect(L10n.uiLanguage(for: "system", preferredLanguages: ["cs-CZ", "en-US"]) == .czech, "System cs-CZ selects Czech")
        expect(L10n.uiLanguage(for: "system", preferredLanguages: ["en-US"]) == .english, "System en-US selects English")
    }

    static func testMenuAndModalDismissGuards() {
        ResultPanel.installGlobalMenuObservers()
        ResultPanel.lastMenuCloseTime = 0
        expect(!ResultPanel.isTrackingMenu, "Not tracking menu initially")
        expect(!ResultPanel.shouldIgnoreEscapeEvents, "Does not ignore Escape initially")
        expect(!ResultPanel.shouldIgnoreDismissEvents, "Does not ignore dismiss initially")

        // Explicit selector menu tracking (Model / Effort pills)
        ResultPanel.beginExplicitMenuTracking()
        expect(ResultPanel.isTrackingMenu, "Tracks explicit selector menu")
        expect(ResultPanel.shouldIgnoreEscapeEvents, "Ignores Escape during selector menu")
        expect(ResultPanel.shouldIgnoreDismissEvents, "Ignores click-outside during selector menu")
        ResultPanel.endExplicitMenuTracking()
        expect(!ResultPanel.isTrackingMenu, "Stops tracking after explicit menu closes")
        expect(ResultPanel.shouldIgnoreDismissEvents, "Maintains short grace window right after menu closes")

        // Global AppKit menu notifications (right-click Copy/Paste context menus, etc.)
        ResultPanel.lastMenuCloseTime = 0
        let dummyMenu = NSMenu()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: dummyMenu)
        expect(ResultPanel.isTrackingMenu, "Tracks AppKit-initiated context menus")
        expect(ResultPanel.shouldIgnoreEscapeEvents, "Ignores Escape during context menu")
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: dummyMenu)
        expect(!ResultPanel.isTrackingMenu, "Clears AppKit menu tracking on end notification")

        // Modal dialog tracking (NSSavePanel)
        ResultPanel.lastMenuCloseTime = 0
        ResultPanel.isPresentingModal = true
        expect(ResultPanel.shouldIgnoreEscapeEvents, "Ignores Escape while NSSavePanel is open")
        expect(ResultPanel.shouldIgnoreDismissEvents, "Ignores click-outside while NSSavePanel is open")
        ResultPanel.isPresentingModal = false
        expect(!ResultPanel.shouldIgnoreEscapeEvents, "Resumes Escape handling after modal closes")
    }
}

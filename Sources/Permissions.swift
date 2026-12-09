import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        open(pane: "Privacy_Accessibility")
    }

    static func requestScreenRecording() {
        let key = "askedScreenRecording"
        let askedBefore = UserDefaults.standard.bool(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        if CGRequestScreenCaptureAccess() { return }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { _, _ in }
        if askedBefore { open(pane: "Privacy_ScreenCapture") }
    }

    static func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    private static func open(pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
}

final class PermissionsModel: ObservableObject {
    @Published var accessibility = Permissions.accessibility
    @Published var screenRecording = Permissions.screenRecording
    @Published var detectedCLIs: [String] = []
    @Published var hasAnyBackend = false
    @Published var needsRelaunch = false

    private let screenRecordingAtLaunch = Permissions.screenRecording
    private var timer: Timer?

    var allGranted: Bool { accessibility && screenRecording && hasAnyBackend }

    func startPolling() {
        refresh()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found: [String] = []
            if ClaudeSession.locateCLI() != nil { found.append("claude") }
            if CodexCLISession.locateCLI() != nil { found.append("codex") }
            if GeminiCLISession.locateCLI() != nil { found.append("gemini") }
            DispatchQueue.main.async {
                guard let self else { return }
                self.detectedCLIs = found
                let settings = AppSettings.shared
                let hasAPI = !settings.resolvedAPIKey(for: .anthropicAPI).isEmpty
                    || !settings.resolvedAPIKey(for: .openaiAPI).isEmpty
                    || !settings.resolvedAPIKey(for: .geminiAPI).isEmpty
                    || settings.provider == .ollama
                self.hasAnyBackend = !found.isEmpty || hasAPI
            }
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        let ax = Permissions.accessibility, screen = Permissions.screenRecording
        if ax != accessibility { accessibility = ax }
        if screen != screenRecording { screenRecording = screen }
        let relaunch = screen && !screenRecordingAtLaunch
        if relaunch != needsRelaunch { needsRelaunch = relaunch }
    }
}

struct PermissionsView: View {
    @ObservedObject var model: PermissionsModel
    @ObservedObject var settings = AppSettings.shared
    var onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Circle to Search").font(.system(size: 20, weight: .semibold))
                Text(L10n.t(
                    "Hold \(settings.triggerLabel), move the pointer around anything on screen, let go, preview the crop, and ask any AI model right next to it.",
                    cs: "Podrž \(settings.triggerLabel), zakroužkuj cokoliv na obrazovce, pusť, prohlédni si náhled a zeptej se libovolné AI hned vedle."
                ))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                row(granted: model.accessibility,
                    title: L10n.t("Accessibility", cs: "Zpřístupnění (Accessibility)"),
                    detail: L10n.t(
                        "Detects the \(settings.triggerLabel) trigger key and follows the pointer while you hold it.",
                        cs: "Sleduje klávesu \(settings.triggerLabel) a pohyb kurzoru při jejím podržení."
                    ),
                    action: model.accessibility ? nil : (L10n.t("Grant…", cs: "Povolit…"), Permissions.requestAccessibility))
                Divider().padding(.leading, 44)
                row(granted: model.screenRecording,
                    title: L10n.t("Screen & System Audio Recording", cs: "Záznam obrazovky"),
                    detail: L10n.t(
                        "Captures only the region you circle, at the moment you release.",
                        cs: "Zachytí pouze oblast, kterou zakroužkuješ, ve chvíli kdy klávesu pustíš."
                    ),
                    action: model.screenRecording ? nil : (L10n.t("Grant…", cs: "Povolit…"), Permissions.requestScreenRecording))
                Divider().padding(.leading, 44)
                row(granted: model.hasAnyBackend,
                    title: L10n.t("AI Providers", cs: "AI Provideři"),
                    detail: model.detectedCLIs.isEmpty
                        ? L10n.t(
                            "No CLI found (`claude`, `codex`, `gemini`). Install one or add an API key / Ollama URL in Settings.",
                            cs: "Žádné CLI nenalezeno (`claude`, `codex`, `gemini`). Nainstaluj jedno nebo přidej API klíč / Ollama URL v Nastavení."
                        )
                        : L10n.t(
                            "Detected CLIs: \(model.detectedCLIs.joined(separator: ", ")) (+ direct APIs & Ollama in Settings)",
                            cs: "Nalezená CLI: \(model.detectedCLIs.joined(separator: ", ")) (+ přímá API & Ollama v Nastavení)"
                        ),
                    action: nil)
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))

            HStack {
                if model.needsRelaunch {
                    Text(L10n.t("Screen Recording takes effect after a restart.", cs: "Záznam obrazovky se aktivuje po restartu aplikace."))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else if !model.accessibility || !model.screenRecording {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("Turn on Circle to Search in System Settings.", cs: "Zapni Circle to Search v Nastavení systému."))
                        HStack(spacing: 3) {
                            Text(L10n.t("Not in the list?", cs: "Není v seznamu?"))
                            Button(L10n.t("Show the app", cs: "Zobrazit aplikaci"), action: Permissions.revealApp).buttonStyle(.link)
                            Text(L10n.t("and drag it in.", cs: "a přetáhni ji tam."))
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if model.needsRelaunch {
                    Button(L10n.t("Relaunch", cs: "Restartovat"), action: Permissions.relaunch).keyboardShortcut(.defaultAction)
                } else {
                    Button(model.allGranted ? L10n.t("Done", cs: "Hotovo") : L10n.t("Later", cs: "Později"), action: onDone).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private func row(granted: Bool, title: String, detail: String, action: (String, () -> Void)?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 18))
                .foregroundStyle(granted ? Color.green : Color.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let action {
                Button(action.0, action: action.1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

final class PermissionsWindowController: NSObject, NSWindowDelegate {
    let model = PermissionsModel()
    private var window: NSWindow?

    func show() {
        model.startPolling()
        if window == nil {
            let host = NSHostingController(rootView: PermissionsView(model: model) { [weak self] in self?.window?.close() })
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.title = ""
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.stopPolling()
    }
}

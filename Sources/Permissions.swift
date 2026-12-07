import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt (first time only) and opens the matching Settings pane.
    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        open(pane: "Privacy_Accessibility")
    }

    /// The first call makes macOS show its own prompt and add the app to the
    /// "Screen & System Audio Recording" list. Later calls are silent, so from the
    /// second click on we take the user to that list ourselves.
    static func requestScreenRecording() {
        let key = "askedScreenRecording"
        let askedBefore = UserDefaults.standard.bool(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        if CGRequestScreenCaptureAccess() { return }
        // Touching ScreenCaptureKit registers the app with the privacy database even
        // when the prompt above was suppressed.
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { _, _ in }
        if askedBefore { open(pane: "Privacy_ScreenCapture") }
    }

    /// Lets the user drag the app straight into a privacy list if it is not there yet.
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
    @Published var cliPath: String?
    /// Screen Recording was missing at launch and only takes effect after a restart.
    @Published var needsRelaunch = false

    private let screenRecordingAtLaunch = Permissions.screenRecording
    private var timer: Timer?

    var allGranted: Bool { accessibility && screenRecording && cliPath != nil }

    func startPolling() {
        refresh()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let path = ClaudeSession.locateCLI()
            DispatchQueue.main.async { self?.cliPath = path }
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
    var onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Circle to Search").font(.system(size: 20, weight: .semibold))
                Text("Hold \(AppSettings.shared.triggerLabel), move the pointer around anything on screen, let go, and Claude answers right next to it.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                row(granted: model.accessibility,
                    title: "Accessibility",
                    detail: "Detects the \(AppSettings.shared.triggerLabel) key and follows the pointer while you hold it.",
                    action: model.accessibility ? nil : ("Grant…", Permissions.requestAccessibility))
                Divider().padding(.leading, 44)
                row(granted: model.screenRecording,
                    title: "Screen & System Audio Recording",
                    detail: "Captures only the region you circle, at the moment you release.",
                    action: model.screenRecording ? nil : ("Grant…", Permissions.requestScreenRecording))
                Divider().padding(.leading, 44)
                row(granted: model.cliPath != nil,
                    title: "Claude Code",
                    detail: model.cliPath ?? "The `claude` command was not found. Install Claude Code and sign in.",
                    action: nil)
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))

            HStack {
                if model.needsRelaunch {
                    Text("Screen Recording takes effect after a restart.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else if !model.accessibility || !model.screenRecording {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Turn on Circle to Search in System Settings.")
                        HStack(spacing: 3) {
                            Text("Not in the list?")
                            Button("Show the app", action: Permissions.revealApp).buttonStyle(.link)
                            Text("and drag it in.")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if model.needsRelaunch {
                    Button("Relaunch", action: Permissions.relaunch).keyboardShortcut(.defaultAction)
                } else {
                    Button(model.allGranted ? "Done" : "Later", action: onDone).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 460)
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

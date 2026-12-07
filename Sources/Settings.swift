import AppKit
import ServiceManagement
import SwiftUI

extension Notification.Name {
    static let settingsChanged = Notification.Name("CircleToSearch.settingsChanged")
}

/// User preferences, stored in UserDefaults.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    struct Choice: Identifiable, Hashable {
        let id: String
        let name: String
    }

    static let languages: [Choice] = [
        Choice(id: "system", name: "System language"),
        Choice(id: "cs", name: "Čeština"), Choice(id: "en", name: "English"),
        Choice(id: "sk", name: "Slovenčina"), Choice(id: "de", name: "Deutsch"),
        Choice(id: "es", name: "Español"), Choice(id: "fr", name: "Français"),
        Choice(id: "it", name: "Italiano"), Choice(id: "pl", name: "Polski"),
        Choice(id: "pt", name: "Português"), Choice(id: "uk", name: "Українська"),
        Choice(id: "ja", name: "日本語"),
    ]
    static let models: [Choice] = [
        Choice(id: "claude-haiku-5-5", name: "Haiku 5.5"),
        Choice(id: "claude-sonnet-5-5", name: "Sonnet 5.5"),
        Choice(id: "claude-opus-5-5", name: "Opus 5.5"),
    ]
    static let efforts = ["low", "medium", "high"]

    private let defaults = UserDefaults.standard
    private var loading = true

    @Published var language: String { didSet { save(language, "language") } }
    @Published var model: String { didSet { save(model, "model") } }
    @Published var effort: String { didSet { save(effort, "effort") } }
    /// -1 means "whichever key types § in the current keyboard layout".
    @Published var triggerKeycode: Int { didSet { save(triggerKeycode, "triggerKeycode") } }
    @Published var triggerLabel: String { didSet { save(triggerLabel, "triggerLabel") } }
    @Published var doubleTapCapturesWindow: Bool { didSet { save(doubleTapCapturesWindow, "doubleTapCapturesWindow") } }
    @Published var haptics: Bool { didSet { save(haptics, "haptics") } }
    @Published var launchAtLogin: Bool { didSet { applyLaunchAtLogin() } }
    @Published var launchAtLoginError: String?

    private init() {
        language = defaults.string(forKey: "language") ?? "system"
        model = defaults.string(forKey: "model") ?? "claude-haiku-5-5"
        effort = defaults.string(forKey: "effort") ?? "medium"
        triggerKeycode = defaults.object(forKey: "triggerKeycode") as? Int ?? -1
        triggerLabel = defaults.string(forKey: "triggerLabel") ?? TriggerKey.character
        doubleTapCapturesWindow = defaults.object(forKey: "doubleTapCapturesWindow") as? Bool ?? true
        haptics = defaults.object(forKey: "haptics") as? Bool ?? true
        launchAtLogin = SMAppService.mainApp.status == .enabled
        loading = false
    }

    private func save(_ value: Any, _ key: String) {
        guard !loading else { return }
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    private func applyLaunchAtLogin() {
        guard !loading else { return }
        let service = SMAppService.mainApp
        let enabled = service.status == .enabled
        guard enabled != launchAtLogin else { return }
        do {
            if launchAtLogin { try service.register() } else { try service.unregister() }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
            loading = true
            launchAtLogin = enabled
            loading = false
        }
    }

    func resetTrigger() {
        triggerKeycode = -1
        triggerLabel = TriggerKey.character
    }

    var modelName: String { Self.models.first { $0.id == model }?.name ?? model }
    var modelLabel: String { "\(modelName) · \(effort)" }

    /// English name of the language Claude should answer in.
    var replyLanguageName: String {
        let code: String
        if language == "system" {
            code = Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier } ?? "en"
        } else {
            code = language
        }
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }
}

// MARK: - Window

private struct KeyRecorder: View {
    @ObservedObject var settings: AppSettings
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 8) {
            Text(recording ? "Press a key…" : settings.triggerLabel)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .frame(minWidth: 34)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(recording ? 0.14 : 0.08)))
            Button(recording ? "Cancel" : "Change…") { recording ? stop() : start() }
            if settings.triggerKeycode != -1, !recording {
                Button("Reset to \(TriggerKey.character)") { settings.resetTrigger() }
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode != 53 {   // Esc cancels
                settings.triggerLabel = Self.label(for: event)
                settings.triggerKeycode = Int(event.keyCode)
            }
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }

    private static func label(for event: NSEvent) -> String {
        let named: [UInt16: String] = [
            49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 117: "Forward Delete", 122: "F1", 120: "F2", 99: "F3",
            118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
            105: "F13", 107: "F14", 113: "F15", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        if let name = named[event.keyCode] { return name }
        let characters = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return characters.isEmpty ? "Key \(event.keyCode)" : characters.uppercased()
    }
}

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var updater = Updater.shared

    var body: some View {
        Form {
            Section("Answers") {
                Picker("Language", selection: $settings.language) {
                    ForEach(AppSettings.languages) { Text($0.name).tag($0.id) }
                }
                Picker("Model", selection: $settings.model) {
                    ForEach(AppSettings.models) { Text($0.name).tag($0.id) }
                }
                Picker("Effort", selection: $settings.effort) {
                    ForEach(AppSettings.efforts, id: \.self) { Text($0.capitalized).tag($0) }
                }
            }
            Section("Gesture") {
                LabeledContent("Hold to draw") { KeyRecorder(settings: settings) }
                Toggle("Double-tap to capture the window under the pointer", isOn: $settings.doubleTapCapturesWindow)
                Toggle("Haptic feedback", isOn: $settings.haptics)
                if settings.doubleTapCapturesWindow {
                    Text("With double-tap on, a single tap types its character a moment after you release the key.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("General") {
                Toggle("Launch at login", isOn: $settings.launchAtLogin)
                if let error = settings.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                LabeledContent("Version") {
                    HStack(spacing: 8) {
                        Text(updater.versionDescription).foregroundStyle(.secondary)
                        Button("Check for Updates") { updater.check(userInitiated: true) }
                            .disabled(updater.isChecking)
                    }
                }
                if let note = updater.statusNote {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 470)
        .fixedSize(horizontal: false, vertical: true)
    }
}

final class SettingsWindowController {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView())
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.title = "Circle to Search Settings"
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

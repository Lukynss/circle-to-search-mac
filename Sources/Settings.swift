import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

extension Notification.Name {
    static let settingsChanged = Notification.Name("CircleToSearch.settingsChanged")
    static let keyRecordingStateChanged = Notification.Name("CircleToSearch.keyRecordingStateChanged")
}

// MARK: - Providers & Models

enum AIProvider: String, CaseIterable, Identifiable, Codable {
    case claudeCLI = "claude-cli"
    case codexCLI = "codex-cli"
    case geminiCLI = "gemini-cli"
    case anthropicAPI = "anthropic-api"
    case openaiAPI = "openai-api"
    case geminiAPI = "gemini-api"
    case ollama = "ollama"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCLI: return "Claude Code"
        case .codexCLI: return "Codex CLI"
        case .geminiCLI: return "Gemini CLI"
        case .anthropicAPI: return "Anthropic API"
        case .openaiAPI: return "OpenAI API"
        case .geminiAPI: return "Gemini API"
        case .ollama: return "Ollama / Custom"
        }
    }

    var shortName: String {
        switch self {
        case .claudeCLI: return "Claude"
        case .codexCLI: return "Codex"
        case .geminiCLI: return "Gemini"
        case .anthropicAPI: return "Anthropic"
        case .openaiAPI: return "OpenAI"
        case .geminiAPI: return "Gemini API"
        case .ollama: return "Local / Custom"
        }
    }

    var symbolName: String {
        switch self {
        case .claudeCLI, .anthropicAPI: return "sparkle"
        case .codexCLI, .openaiAPI: return "cpu"
        case .geminiCLI, .geminiAPI: return "sparkles"
        case .ollama: return "server.rack"
        }
    }

    var accentColor: Color {
        switch self {
        case .claudeCLI, .anthropicAPI: return Color(red: 0.851, green: 0.467, blue: 0.341)
        case .codexCLI, .openaiAPI: return Color(red: 0.16, green: 0.68, blue: 0.56)
        case .geminiCLI, .geminiAPI: return Color(red: 0.32, green: 0.55, blue: 1.0)
        case .ollama: return Color(red: 0.62, green: 0.44, blue: 1.0)
        }
    }

    var supportsEffort: Bool {
        self == .claudeCLI || self == .codexCLI
    }

    var isCLI: Bool {
        self == .claudeCLI || self == .codexCLI || self == .geminiCLI
    }

    var defaultModel: String {
        presetModels.first?.id ?? ""
    }

    var presetModels: [AppSettings.Choice] {
        switch self {
        case .claudeCLI:
            return [
                .init(id: "claude-haiku-5-5", name: "Haiku 5.5"),
                .init(id: "claude-sonnet-5-5", name: "Sonnet 5.5"),
                .init(id: "claude-opus-5-5", name: "Opus 5.5"),
                .init(id: "haiku", name: "Haiku (alias)"),
                .init(id: "sonnet", name: "Sonnet (alias)"),
                .init(id: "opus", name: "Opus (alias)"),
            ]
        case .codexCLI:
            return [
                .init(id: "gpt-5.4-mini", name: "GPT-5.4 Mini"),
                .init(id: "gpt-5.4", name: "GPT-5.4"),
                .init(id: "o3", name: "o3"),
                .init(id: "gpt-4.1", name: "GPT-4.1"),
            ]
        case .geminiCLI:
            return [
                .init(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash"),
                .init(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro"),
                .init(id: "gemini-3-flash-preview", name: "Gemini 3 Flash"),
            ]
        case .anthropicAPI:
            return [
                .init(id: "claude-haiku-4-5-20251001", name: "Claude Haiku 4.5"),
                .init(id: "claude-sonnet-4-5-20250929", name: "Claude Sonnet 4.5"),
                .init(id: "claude-opus-4-1-20250805", name: "Claude Opus 4.1"),
            ]
        case .openaiAPI:
            return [
                .init(id: "gpt-4.1-mini", name: "GPT-4.1 Mini"),
                .init(id: "gpt-4.1", name: "GPT-4.1"),
                .init(id: "gpt-4o", name: "GPT-4o"),
                .init(id: "o4-mini", name: "o4-mini"),
            ]
        case .geminiAPI:
            return [
                .init(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash"),
                .init(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro"),
                .init(id: "gemini-2.0-flash", name: "Gemini 2.0 Flash"),
            ]
        case .ollama:
            return [
                .init(id: "qwen2.5vl:7b", name: "Qwen 2.5 VL 7B"),
                .init(id: "gemma3:12b", name: "Gemma 3 12B"),
                .init(id: "llama3.2-vision", name: "Llama 3.2 Vision"),
            ]
        }
    }

    func modelDisplayName(for modelID: String) -> String {
        presetModels.first(where: { $0.id == modelID })?.name ?? modelID
    }
}

struct QuickAction: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var symbol: String
    var prompt: String

    init(id: UUID = UUID(), title: String, symbol: String = "sparkle", prompt: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.prompt = prompt
    }

    static let defaults: [QuickAction] = [
        QuickAction(title: "Translate", symbol: "character.bubble",
                    prompt: "Translate the text in the image into {language}. Give only the translation."),
        QuickAction(title: "Explain", symbol: "lightbulb",
                    prompt: "Explain what this is and what it means, in a few short sentences."),
        QuickAction(title: "Summarize", symbol: "text.alignleft",
                    prompt: "Summarize the content of the image in a few short bullet points."),
        QuickAction(title: "Search web", symbol: "globe",
                    prompt: "Search the web for what is shown in the image and tell me the most useful current facts about it, briefly, with the sources as links."),
    ]
}

// MARK: - AppSettings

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
    static let efforts = ["low", "medium", "high"]
    static let availableSymbols = [
        "sparkle", "character.bubble", "lightbulb", "text.alignleft", "globe",
        "chevron.left.forwardslash.chevron.right", "checkmark.seal", "function",
        "magnifyingglass", "pencil", "doc.text", "bolt",
    ]

    private let defaults = UserDefaults.standard
    private var loading = true

    @Published var provider: AIProvider {
        didSet {
            save(provider.rawValue, "provider")
            if !loading {
                // Restore last model used for this provider (or its default).
                let remembered = defaults.string(forKey: "model.\(provider.rawValue)")
                model = (remembered?.isEmpty == false ? remembered! : provider.defaultModel)
            }
        }
    }
    @Published var language: String { didSet { save(language, "language") } }
    @Published var model: String {
        didSet {
            save(model, "model")
            if !loading { defaults.set(model, forKey: "model.\(provider.rawValue)") }
        }
    }
    @Published var effort: String { didSet { save(effort, "effort") } }

    // API credentials & custom endpoint
    @Published var anthropicAPIKey: String { didSet { save(anthropicAPIKey, "anthropicAPIKey") } }
    @Published var openaiAPIKey: String { didSet { save(openaiAPIKey, "openaiAPIKey") } }
    @Published var geminiAPIKey: String { didSet { save(geminiAPIKey, "geminiAPIKey") } }
    @Published var customBaseURL: String { didSet { save(customBaseURL, "customBaseURL") } }
    @Published var customAPIKey: String { didSet { save(customAPIKey, "customAPIKey") } }

    /// When true (default), circling shows the captured screenshot in the popover first and
    /// waits for Enter / Quick Action before sending to AI.
    @Published var waitForPrompt: Bool { didSet { save(waitForPrompt, "waitForPrompt") } }
    @Published var persistHistory: Bool { didSet { save(persistHistory, "persistHistory") } }
    @Published var hasCompletedOnboarding: Bool { didSet { save(hasCompletedOnboarding, "hasCompletedOnboarding") } }
    @Published var quickActions: [QuickAction] { didSet { saveQuickActions() } }

    /// -1 means "whichever key types § in the current keyboard layout".
    @Published var triggerKeycode: Int { didSet { save(triggerKeycode, "triggerKeycode") } }
    /// Raw CGEventFlags mask for optional trigger modifiers (0 = plain key, no modifiers).
    @Published var triggerModifiers: UInt64 { didSet { save(Int64(bitPattern: triggerModifiers), "triggerModifiers") } }
    @Published var triggerLabel: String { didSet { save(triggerLabel, "triggerLabel") } }
    @Published var doubleTapCapturesWindow: Bool { didSet { save(doubleTapCapturesWindow, "doubleTapCapturesWindow") } }
    @Published var haptics: Bool { didSet { save(haptics, "haptics") } }
    @Published var launchAtLogin: Bool { didSet { applyLaunchAtLogin() } }
    @Published var launchAtLoginError: String?

    /// True while KeyRecorder is actively listening; EventTap pauses interception.
    var isRecordingTriggerKey = false {
        didSet {
            NotificationCenter.default.post(name: .keyRecordingStateChanged, object: isRecordingTriggerKey)
        }
    }

    private init() {
        let storedProvider = defaults.string(forKey: "provider").flatMap(AIProvider.init(rawValue:)) ?? .claudeCLI
        provider = storedProvider
        language = defaults.string(forKey: "language") ?? "system"
        model = defaults.string(forKey: "model") ?? storedProvider.defaultModel
        effort = defaults.string(forKey: "effort") ?? "medium"

        anthropicAPIKey = defaults.string(forKey: "anthropicAPIKey") ?? ""
        openaiAPIKey = defaults.string(forKey: "openaiAPIKey") ?? ""
        geminiAPIKey = defaults.string(forKey: "geminiAPIKey") ?? ""
        customBaseURL = defaults.string(forKey: "customBaseURL") ?? "http://localhost:11434/v1"
        customAPIKey = defaults.string(forKey: "customAPIKey") ?? ""

        waitForPrompt = defaults.object(forKey: "waitForPrompt") as? Bool ?? true
        persistHistory = defaults.object(forKey: "persistHistory") as? Bool ?? true
        hasCompletedOnboarding = defaults.object(forKey: "hasCompletedOnboarding") as? Bool ?? false

        if let data = defaults.data(forKey: "quickActions"),
           let decoded = try? JSONDecoder().decode([QuickAction].self, from: data),
           !decoded.isEmpty {
            quickActions = decoded
        } else {
            quickActions = QuickAction.defaults
        }

        triggerKeycode = defaults.object(forKey: "triggerKeycode") as? Int ?? -1
        if let rawMods = defaults.object(forKey: "triggerModifiers") as? Int64 {
            triggerModifiers = UInt64(bitPattern: rawMods)
        } else {
            triggerModifiers = 0
        }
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

    private func saveQuickActions() {
        guard !loading else { return }
        if let data = try? JSONEncoder().encode(quickActions) {
            defaults.set(data, forKey: "quickActions")
        }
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
        triggerModifiers = 0
        triggerLabel = TriggerKey.character
    }

    func resetQuickActions() {
        quickActions = QuickAction.defaults
    }

    func resolvedAPIKey(for provider: AIProvider) -> String {
        let env = ProcessInfo.processInfo.environment
        switch provider {
        case .anthropicAPI:
            return anthropicAPIKey.isEmpty ? (env["ANTHROPIC_API_KEY"] ?? "") : anthropicAPIKey
        case .openaiAPI:
            return openaiAPIKey.isEmpty ? (env["OPENAI_API_KEY"] ?? "") : openaiAPIKey
        case .geminiAPI:
            return geminiAPIKey.isEmpty ? (env["GEMINI_API_KEY"] ?? env["GOOGLE_API_KEY"] ?? "") : geminiAPIKey
        case .ollama:
            return customAPIKey
        default:
            return ""
        }
    }

    var modelName: String { provider.modelDisplayName(for: model) }
    var modelLabel: String {
        provider.supportsEffort ? "\(modelName) · \(effort)" : modelName
    }
    var providerAndModelLabel: String {
        "\(provider.shortName) · \(modelLabel)"
    }

    /// English name of the language the AI should answer in.
    var replyLanguageName: String {
        let code: String
        if language == "system" {
            code = Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier } ?? "en"
        } else {
            code = language
        }
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }

    func expandedPrompt(_ template: String) -> String {
        template.replacingOccurrences(of: "{language}", with: replyLanguageName)
    }
}

// MARK: - Key Recorder

private struct KeyRecorder: View {
    @ObservedObject var settings: AppSettings
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 8) {
            Text(recording ? L10n.t("Press a key or combo…", cs: "Stiskni klávesu nebo zkratku…") : settings.triggerLabel)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(recording ? Color.accentColor : .primary)
                .frame(minWidth: 34)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(recording ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(recording ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12), lineWidth: recording ? 1.2 : 0.8)
                )
                .animation(.spring(response: 0.24, dampingFraction: 0.82), value: recording)
            Button(recording ? L10n.t("Cancel", cs: "Zrušit") : L10n.t("Change…", cs: "Změnit…")) { recording ? stop() : start() }
            if (settings.triggerKeycode != -1 || settings.triggerModifiers != 0), !recording {
                Button(L10n.t("Reset to \(TriggerKey.character)", cs: "Obnovit \(TriggerKey.character)")) { settings.resetTrigger() }
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        settings.isRecordingTriggerKey = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode != 53 {   // Esc cancels
                let mods = Self.cgModifierMask(from: event.modifierFlags)
                settings.triggerModifiers = mods.rawValue
                settings.triggerLabel = Self.label(for: event, modifiers: mods)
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
        settings.isRecordingTriggerKey = false
    }

    private static func cgModifierMask(from flags: NSEvent.ModifierFlags) -> CGEventFlags {
        var mask: CGEventFlags = []
        if flags.contains(.control) { mask.insert(.maskControl) }
        if flags.contains(.option) { mask.insert(.maskAlternate) }
        if flags.contains(.shift) { mask.insert(.maskShift) }
        if flags.contains(.command) { mask.insert(.maskCommand) }
        return mask
    }

    private static func label(for event: NSEvent, modifiers: CGEventFlags) -> String {
        var prefix = ""
        if modifiers.contains(.maskControl) { prefix += "⌃" }
        if modifiers.contains(.maskAlternate) { prefix += "⌥" }
        if modifiers.contains(.maskShift) { prefix += "⇧" }
        if modifiers.contains(.maskCommand) { prefix += "⌘" }

        let named: [UInt16: String] = [
            49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 117: "Forward Delete",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
            100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
            123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        let keyPart: String
        if let name = named[event.keyCode] {
            keyPart = name
        } else {
            let characters = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            keyPart = characters.isEmpty ? "Key \(event.keyCode)" : characters.uppercased()
        }
        return prefix + keyPart
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var updater = Updater.shared
    @ObservedObject var nav: SettingsNavigation
    @State private var customModelDraft = ""
    @State private var newActionTitle = ""
    @State private var newActionPrompt = ""
    @State private var newActionSymbol = "sparkle"
    @State private var cliStatus: [AIProvider: Bool] = [:]

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $nav.selectedTab) {
                Text(L10n.t("General", cs: "Obecné")).tag(0)
                Text(L10n.t("AI Providers", cs: "AI Provideři")).tag(1)
                Text(L10n.t("Quick Actions", cs: "Rychlé akce")).tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().opacity(0.5)

            Group {
                switch nav.selectedTab {
                case 1: providersTab
                case 2: quickActionsTab
                default: generalTab
                }
            }
            .animation(.easeOut(duration: 0.16), value: nav.selectedTab)
        }
        .frame(width: 550, height: 560)
        .onAppear(perform: refreshCLIStatus)
    }

    private func refreshCLIStatus() {
        DispatchQueue.global(qos: .userInitiated).async {
            let status: [AIProvider: Bool] = [
                .claudeCLI: ClaudeSession.locateCLI() != nil,
                .codexCLI: CodexCLISession.locateCLI() != nil,
                .geminiCLI: GeminiCLISession.locateCLI() != nil,
            ]
            DispatchQueue.main.async { cliStatus = status }
        }
    }

    private func providerStatusText(_ provider: AIProvider) -> String {
        switch provider {
        case .claudeCLI, .codexCLI, .geminiCLI:
            return (cliStatus[provider] ?? false)
                ? L10n.t("CLI detected", cs: "CLI připraveno")
                : L10n.t("CLI not found", cs: "CLI nenalezeno")
        case .anthropicAPI, .openaiAPI, .geminiAPI:
            return settings.resolvedAPIKey(for: provider).isEmpty
                ? L10n.t("API key needed", cs: "Chybí API klíč")
                : L10n.t("API key set", cs: "API klíč nastaven")
        case .ollama:
            return settings.customBaseURL
        }
    }

    private func providerIsReady(_ provider: AIProvider) -> Bool {
        switch provider {
        case .claudeCLI, .codexCLI, .geminiCLI:
            return cliStatus[provider] ?? false
        case .anthropicAPI, .openaiAPI, .geminiAPI:
            return !settings.resolvedAPIKey(for: provider).isEmpty
        case .ollama:
            return !settings.customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var generalTab: some View {
        Form {
            Section(L10n.t("AI Provider & Model", cs: "AI Provider & Model")) {
                Picker(L10n.t("Provider", cs: "Provider"), selection: $settings.provider) {
                    ForEach(AIProvider.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                Picker(L10n.t("Model", cs: "Model"), selection: $settings.model) {
                    ForEach(settings.provider.presetModels) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                    if !settings.provider.presetModels.contains(where: { $0.id == settings.model }) {
                        Text("\(settings.model) (\(L10n.t("custom", cs: "vlastní")))").tag(settings.model)
                    }
                }
                if settings.provider.supportsEffort {
                    Picker(L10n.t("Effort", cs: "Úroveň přemýšlení"), selection: $settings.effort) {
                        ForEach(AppSettings.efforts, id: \.self) { Text(L10n.effortLabel($0)).tag($0) }
                    }
                }
                HStack(spacing: 8) {
                    let ready = providerIsReady(settings.provider)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(ready ? Color.green : Color.orange)
                            .frame(width: 6.5, height: 6.5)
                        Text(providerStatusText(settings.provider))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(ready ? .secondary : Color.orange)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill((ready ? Color.green : Color.orange).opacity(0.11)))

                    Spacer()
                    Button(L10n.t("API Keys & Custom Model…", cs: "API klíče & vlastní model…")) {
                        withAnimation(.easeOut(duration: 0.16)) { nav.selectedTab = 1 }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
            Section(L10n.t("Workflow & Language", cs: "Workflow & Jazyk")) {
                Toggle(L10n.t("Show screenshot preview and wait for Enter before sending", cs: "Ukázat náhled fotky a počkat na Enter před odesláním"), isOn: $settings.waitForPrompt)
                Text(L10n.t(
                    "Lets you inspect the crop, switch models, copy text/image, or type a custom question before using AI. Press Enter on an empty box for a quick answer.",
                    cs: "Umožní zkontrolovat výřez, přepnout model, zkopírovat text/obrázek nebo napsat vlastní dotaz. Stiskem Enter na prázdném poli získáš rychlou odpověď."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker(L10n.t("App & Answer language", cs: "Jazyk aplikace a odpovědí"), selection: $settings.language) {
                    ForEach(AppSettings.languages) { choice in
                        Text(choice.id == "system" ? L10n.t("System language (Auto)", cs: "Systémový jazyk (Auto)") : choice.name)
                            .tag(choice.id)
                    }
                }
                Text(L10n.t(
                    "Adapts the UI (Czech / English) and default AI replies to your language. Questions typed in English get English replies, Czech gets Czech.",
                    cs: "Přizpůsobí prostředí (Čeština / Angličtina) i výchozí odpovědi AI tvému jazyku. Dotazy napsané anglicky odpoví anglicky, česky odpoví česky."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section(L10n.t("Gesture", cs: "Gesto")) {
                LabeledContent(L10n.t("Hold to draw", cs: "Podrž pro kreslení")) { KeyRecorder(settings: settings) }
                Text(L10n.t(
                    "Hold Shift while drawing to select a crisp rectangle instead of freehand lasso.",
                    cs: "Podržením Shift při kreslení vybereš přesný obdélník místo volného lasa."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle(L10n.t("Double-tap to capture the window under the pointer", cs: "Dvojklikem zachytit celé okno pod kurzorem"), isOn: $settings.doubleTapCapturesWindow)
                Toggle(L10n.t("Haptic feedback", cs: "Haptická odezva"), isOn: $settings.haptics)
            }
            Section(L10n.t("App", cs: "Aplikace")) {
                Toggle(L10n.t("Save recent history across restarts", cs: "Ukládat historii mezi restarty"), isOn: $settings.persistHistory)
                Toggle(L10n.t("Launch at login", cs: "Spustit při přihlášení"), isOn: $settings.launchAtLogin)
                if let error = settings.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                LabeledContent(L10n.t("Version", cs: "Verze")) {
                    HStack(spacing: 8) {
                        Text(updater.versionDescription).foregroundStyle(.secondary)
                        Button(L10n.t("Check for Updates", cs: "Zkontrolovat aktualizace")) { updater.check(userInitiated: true) }
                            .disabled(updater.isChecking)
                    }
                }
                if let note = updater.statusNote {
                    HStack {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                        if updater.hasUpdate && updater.canUpdateAutomatically {
                            Spacer()
                            Button(L10n.t("Update Now", cs: "Aktualizovat")) { updater.updateNow() }
                                .controlSize(.small)
                                .disabled(updater.isUpdating)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var providersTab: some View {
        Form {
            Section(L10n.t("Active Provider & Model", cs: "Aktivní Provider & Model")) {
                Picker(L10n.t("Provider", cs: "Provider"), selection: $settings.provider) {
                    ForEach(AIProvider.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                Picker(L10n.t("Preset model", cs: "Přednastavený model"), selection: $settings.model) {
                    ForEach(settings.provider.presetModels) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                    if !settings.provider.presetModels.contains(where: { $0.id == settings.model }) {
                        Text("\(settings.model) (\(L10n.t("custom", cs: "vlastní")))").tag(settings.model)
                    }
                }
                HStack {
                    TextField(L10n.t("Custom model ID (optional)", cs: "Vlastní ID modelu (volitelné)"), text: $customModelDraft)
                        .textFieldStyle(.roundedBorder)
                    Button(L10n.t("Use", cs: "Použít")) {
                        let trimmed = customModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        settings.model = trimmed
                        customModelDraft = ""
                    }
                    .disabled(customModelDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if settings.provider.supportsEffort {
                    Picker(L10n.t("Reasoning effort", cs: "Úroveň přemýšlení"), selection: $settings.effort) {
                        ForEach(AppSettings.efforts, id: \.self) { Text(L10n.effortLabel($0)).tag($0) }
                    }
                }
            }

            Section(L10n.t("Direct API Keys (Optional — CLI providers use your local login)", cs: "Přímé API klíče (Volitelné — CLI provideři používají lokální přihlášení)")) {
                SecureField("Anthropic API Key (or ANTHROPIC_API_KEY)", text: $settings.anthropicAPIKey)
                SecureField("OpenAI API Key (or OPENAI_API_KEY)", text: $settings.openaiAPIKey)
                SecureField("Gemini API Key (or GEMINI_API_KEY)", text: $settings.geminiAPIKey)
            }

            Section(L10n.t("Ollama / OpenAI-Compatible Endpoint", cs: "Ollama / OpenAI-kompatibilní endpoint")) {
                TextField("Base URL (e.g. http://localhost:11434/v1)", text: $settings.customBaseURL)
                SecureField(L10n.t("API Key (optional)", cs: "API klíč (volitelný)"), text: $settings.customAPIKey)
            }
        }
        .formStyle(.grouped)
    }

    private var quickActionsTab: some View {
        Form {
            Section(L10n.t("Configured Chips (use {language} for target language)", cs: "Nastavené rychlé akce ({language} vloží cílový jazyk)")) {
                ForEach($settings.quickActions) { $action in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: action.symbol)
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            TextField(L10n.t("Label", cs: "Název"), text: $action.title)
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Button(role: .destructive) {
                                settings.quickActions.removeAll { $0.id == action.id }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        TextField("Prompt", text: $action.prompt)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(L10n.t("Add Quick Action", cs: "Přidat rychlou akci")) {
                HStack {
                    Picker(L10n.t("Icon", cs: "Ikona"), selection: $newActionSymbol) {
                        ForEach(AppSettings.availableSymbols, id: \.self) { sym in
                            Image(systemName: sym).tag(sym)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 60)
                    TextField(L10n.t("Title (e.g. Fix grammar)", cs: "Název (např. Opravit gramatiku)"), text: $newActionTitle)
                }
                TextField(L10n.t("Prompt (e.g. Fix grammar and spelling in this text.)", cs: "Prompt (např. Oprav gramatiku a překlepy v tomto textu.)"), text: $newActionPrompt)
                HStack {
                    Button(L10n.t("Reset Defaults", cs: "Obnovit výchozí")) { settings.resetQuickActions() }
                    Spacer()
                    Button(L10n.t("Add", cs: "Přidat")) {
                        let t = newActionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let p = newActionPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty, !p.isEmpty else { return }
                        settings.quickActions.append(QuickAction(title: t, symbol: newActionSymbol, prompt: p))
                        newActionTitle = ""
                        newActionPrompt = ""
                    }
                    .disabled(newActionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              newActionPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }
}

final class SettingsNavigation: ObservableObject {
    @Published var selectedTab = 0
}

final class SettingsWindowController {
    private var window: NSWindow?
    private let nav = SettingsNavigation()

    func show(tab: Int? = nil) {
        if let tab { nav.selectedTab = tab }
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(nav: nav))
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

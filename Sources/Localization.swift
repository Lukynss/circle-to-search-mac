import Foundation

enum AppUILanguage: Equatable {
    case english
    case czech
}

/// Lightweight, reactive English ↔ Czech localization driven by `AppSettings.shared.language`
/// (which defaults to `"system"` and follows macOS's preferred language automatically).
enum L10n {
    static var uiLanguage: AppUILanguage {
        uiLanguage(for: AppSettings.shared.language, preferredLanguages: Locale.preferredLanguages)
    }

    static func uiLanguage(for setting: String, preferredLanguages: [String]) -> AppUILanguage {
        switch setting {
        case "cs":
            return .czech
        case "en":
            return .english
        case "system":
            let code = preferredLanguages.first
                .flatMap { Locale(identifier: $0).language.languageCode?.identifier }?
                .lowercased() ?? "en"
            return (code == "cs" || code == "sk") ? .czech : .english
        default:
            return .english
        }
    }

    static var isCzech: Bool { uiLanguage == .czech }

    static func t(_ en: String, cs: String) -> String {
        isCzech ? cs : en
    }

    /// Maps built-in default quick action names to Czech when Czech UI is active,
    /// while preserving any user-customized titles untouched.
    static func quickActionTitle(_ title: String) -> String {
        guard isCzech else { return title }
        switch title {
        case "Translate": return "Přeložit"
        case "Explain": return "Vysvětlit"
        case "Summarize": return "Shrnout"
        case "Search web": return "Vyhledat na webu"
        default: return title
        }
    }

    static func effortLabel(_ level: String) -> String {
        switch level {
        case "low": return t("Low", cs: "Nízký")
        case "high": return t("High", cs: "Vysoký")
        default: return t("Medium", cs: "Střední")
        }
    }

    static func effortMenuTitle(_ level: String) -> String {
        switch level {
        case "low": return t("Low · Fastest", cs: "Nízký · Nejrychlejší")
        case "high": return t("High · Deepest", cs: "Vysoký · Nejhlubší")
        default: return t("Medium · Balanced", cs: "Střední · Vyvážený")
        }
    }
}

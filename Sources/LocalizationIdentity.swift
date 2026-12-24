import Foundation

/// Stable identity of the active interface language and regional format.
/// Used to refresh pending notifications after the user changes language or region in Settings.
enum AppLocalizationIdentity {
    /// Use the app's resolved localization, which can differ from the device language.
    static var partnerAlertLanguage: String {
        partnerAlertLanguage(for: Bundle.main.preferredLocalizations.first)
    }

    static func partnerAlertLanguage(for localization: String?) -> String {
        switch localization.flatMap({ Locale.Language(identifier: $0).languageCode?.identifier }) {
        case "en": "en-US"
        case "kk": "kk-Cyrl"
        default: "ru"
        }
    }

    static var current: String {
        let language = Bundle.main.preferredLocalizations.first
            ?? Locale.current.language.languageCode?.identifier ?? ""
        return "\(language)|\(Locale.current.identifier)"
    }
}

import Foundation

/// Stable identity of the active interface language and regional format.
/// Used to refresh pending notifications after the user changes language or region in Settings.
enum AppLocalizationIdentity {
    static var current: String {
        let language = Bundle.main.preferredLocalizations.first
            ?? Locale.current.language.languageCode?.identifier ?? ""
        return "\(language)|\(Locale.current.identifier)"
    }
}

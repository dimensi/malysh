import Foundation

/// Resolves package-owned strings from the SwiftPM resource bundle using an explicit
/// locale, so standalone package tests and the host app use the same String Catalog.
enum CelebrationLocalization {
    static func string(_ resource: LocalizedStringResource) -> String {
        String(localized: resource)
    }

    static func attributed(_ resource: LocalizedStringResource) -> AttributedString {
        var options = AttributedString.LocalizationOptions()
        options.applyReplacementIndexAttribute = true
        return AttributedString(localized: resource, options: options)
    }
}

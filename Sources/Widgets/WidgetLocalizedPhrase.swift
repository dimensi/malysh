import Foundation
import SwiftUI

/// Renders a whole localized phrase while keeping the typography of its interpolated
/// number distinct from the surrounding unit. Uses Foundation's replacement index
/// attribute instead of matching localized text prefixes.
enum WidgetLocalizedPhrase {
    static func styled(
        _ phrase: AttributedString,
        numberFont: Font,
        unitFont: Font,
        numberColor: Color? = nil,
        unitColor: Color? = nil
    ) -> AttributedString {
        var result = phrase
        let runs = result.runs.map { ($0.range, $0.replacementIndex != nil) }
        for (range, isNumber) in runs {
            result[range].font = isNumber ? numberFont : unitFont
            if isNumber, let numberColor {
                result[range].foregroundColor = numberColor
            }
            if !isNumber, let unitColor {
                result[range].foregroundColor = unitColor
            }
        }
        return result
    }

    /// Splits a styled phrase by the localized replacement index when a layout needs
    /// the number and unit on separate lines. Does not inspect or alter translated text.
    static func components(_ phrase: AttributedString) -> (number: String, unit: String) {
        var number = ""
        var unit = ""
        for run in phrase.runs {
            let text = String(phrase.characters[run.range])
            if run.replacementIndex != nil {
                number += text
            } else {
                unit += text
            }
        }
        return (number, unit.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

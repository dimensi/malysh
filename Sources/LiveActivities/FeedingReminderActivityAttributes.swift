import ActivityKit
import Foundation

struct FeedingReminderActivityAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        let babyName: String
        let elapsedLabel: String
        /// Semantic elapsed interval for rendering in the current device language;
        /// absent on states delivered by older app versions.
        let elapsedMinutes: Int?

        init(babyName: String, elapsedLabel: String, elapsedMinutes: Int? = nil) {
            self.babyName = babyName
            self.elapsedLabel = elapsedLabel
            self.elapsedMinutes = elapsedMinutes
        }
    }

    let token: String
    let babyID: UUID
}

extension FeedingReminderActivityAttributes.ContentState {
    /// Formats elapsed minutes in the current device language. Older cards keep their stored label.
    var localizedElapsedLabel: String {
        guard let minutes = elapsedMinutes else { return elapsedLabel }
        return Duration.seconds(max(0, minutes) * 60).formatted(
            .units(allowed: [.hours, .minutes], width: .wide)
        )
    }

    /// Short form used in the compact Live Activity and Dynamic Island.
    var localizedCompactElapsedLabel: String {
        guard let minutes = elapsedMinutes else {
            // Compatibility only for states created before elapsedMinutes was stored.
            return elapsedLabel.split(separator: " ").map { component in
                switch component {
                case "час", "часа", "часов": "ч"
                case "минута", "минуты", "минут": "мин"
                default: String(component)
                }
            }.joined(separator: " ")
        }
        return Duration.seconds(max(0, minutes) * 60).formatted(
            .units(allowed: [.hours, .minutes], width: .narrow)
        )
    }
}

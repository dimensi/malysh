import ActivityKit
import Foundation

struct FeedingReminderActivityAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        let babyName: String
        let elapsedLabel: String
        /// Semantic elapsed interval for rendering in the current device language;
        /// absent on states delivered by older app versions.
        let elapsedMinutes: Int?
    }

    let token: String
    let babyID: UUID
}

extension FeedingReminderActivityAttributes.ContentState {
    /// Formats elapsed minutes in the current device language. Older cards keep their stored label.
    var localizedElapsedLabel: String {
        guard let minutes = elapsedMinutes else { return elapsedLabel }
        let parts = Self.parts(minutes)
        var values: [String] = []
        if parts.hours > 0 {
            values.append(String(localized: "\(parts.hours) часа"))
        }
        if parts.minutes > 0 || values.isEmpty {
            values.append(String(localized: "\(parts.minutes) минуты"))
        }
        return values.joined(separator: " ")
    }

    /// Short form used in the compact Live Activity and Dynamic Island.
    var localizedCompactElapsedLabel: String {
        guard let minutes = elapsedMinutes else {
            return elapsedLabel.split(separator: " ").map { component in
                switch component {
                case "час", "часа", "часов": "ч"
                case "минута", "минуты", "минут": "мин"
                default: String(component)
                }
            }.joined(separator: " ")
        }
        let parts = Self.parts(minutes)
        var values: [String] = []
        if parts.hours > 0 {
            values.append(String(localized: "\(parts.hours) ч"))
        }
        if parts.minutes > 0 || values.isEmpty {
            values.append(String(localized: "\(parts.minutes) мин"))
        }
        return values.joined(separator: " ")
    }

    private static func parts(_ minutes: Int) -> (hours: Int, minutes: Int) {
        (minutes / 60, minutes % 60)
    }
}

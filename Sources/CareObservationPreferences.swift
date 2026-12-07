import Foundation

enum CareObservationCoverage: String, Codable {
    case all, some
}

struct CareObservationPreferences: Codable {
    struct CategorySettings: Codable {
        var coverage: CareObservationCoverage?
        var baselineReset: Date?
        var missingDays: [CivilDay] = []
        var hiddenEpisodes: [ClosedRange<Date>] = []
    }

    var isEnabled = false
    var timeZoneIdentifier: String?
    var categories: [CareObservationCategory: CategorySettings] = [:]

    func coverage(for category: CareObservationCategory) -> CareObservationCoverage? {
        categories[category]?.coverage
    }

    func isMissing(_ day: CivilDay, category: CareObservationCategory) -> Bool {
        categories[category]?.missingDays.contains(day) ?? false
    }

    func missingDays(for category: CareObservationCategory) -> [CivilDay] {
        (categories[category]?.missingDays ?? []).sorted {
            ($0.year, $0.month, $0.day) > ($1.year, $1.month, $1.day)
        }
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current
        return calendar
    }
}

struct CareObservationSnapshot {
    var babyID: UUID?
    var evaluatedAt: Date = .now
    var active: [CareObservation] = []
    var history: [CareObservation] = []
    var eligibleCategories: Set<CareObservationCategory> = []
}

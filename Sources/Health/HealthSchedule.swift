import Foundation

public struct HealthSchedule: Decodable, Sendable {
    public struct Source: Decodable, Identifiable, Equatable, Sendable {
        public let id: String
        public let version: String
        public let checked: String
        public let from: String?
        public let until: String?
        public let url: URL
        public let title: String
        public let limitations: String?
    }

    private struct Item: Decodable, Sendable {
        let key: String
        let title: String
        let kind: HealthKind
        let source: String
        let age: String
        let months: Int
        let days: Int?
        let endMonths: Int?
        let endDays: Int?
        let condition: String?
        let infections: [String]?
        let dose: String?
        let approximate: Bool?
        let yearWindow: Bool?
        let annual: Bool?
        let guidance: String?
    }

    public let schemaVersion: Int
    public let country: String
    public let sources: [Source]
    private let items: [Item]

    /// Canonical Russian schedule rows used as the reference for localizing saved snapshots.
    var referenceItems: [HealthPlanItem] {
        items.map { item in
            HealthPlanItem(
                key: item.key, title: item.title, kind: item.kind, infections: item.infections ?? [],
                dose: item.dose, source: item.source, age: item.age, condition: item.condition,
                approximate: item.approximate, yearWindow: item.yearWindow, annual: item.annual,
                guidance: item.guidance
            )
        }
    }

    public static let russian: HealthSchedule? = {
        guard let url = Bundle.main.url(forResource: "health-ru", withExtension: "json"),
              let data = try? Data(contentsOf: url)
        else { return nil }

        return try? JSONDecoder().decode(HealthSchedule.self, from: data)
    }()

    public func plan(for baby: Baby, today: CivilDay, allAges: Bool = false) -> [HealthPlanItem] {
        guard schemaVersion == 1, country == "RU",
              baby.birthDateConfirmed, let birthDay = baby.birthDay,
              let birth = birthDay.healthDate, let todayDate = today.healthDate, birth <= todayDate
        else { return [] }

        let maxAgeMonths: Int?
        if allAges {
            maxAgeMonths = nil
        } else {
            let anniversaryMonths = (today.year - birthDay.year) * 12
            let anniversary = Self.offset(birth, months: anniversaryMonths, days: 0)?.healthDate
            let nextBirthdayMonths = anniversary.map { $0 > todayDate } == true
                ? anniversaryMonths : anniversaryMonths + 12
            maxAgeMonths = max(36, nextBirthdayMonths)
        }

        return items.compactMap { item in
            if let maxAgeMonths, item.months > maxAgeMonths {
                return nil
            }
            let reference = Self.offset(birth, months: item.months, days: item.days ?? 0)
            let isAnnual = item.annual == true
            if isAnnual {
                guard let minimumAgeDate = reference?.healthDate, minimumAgeDate <= todayDate else { return nil }
            }
            let start = isAnnual ? nil : reference
            let end: CivilDay?
            if item.yearWindow == true, let start {
                let calendar = CivilDay.healthCalendar
                end = calendar.date(from: DateComponents(year: start.year, month: 12, day: 31))
                    .map { CivilDay(date: $0, timeZone: calendar.timeZone) }
            } else if !isAnnual, item.endMonths != nil || item.endDays != nil {
                end = Self.offset(birth, months: item.endMonths ?? item.months, days: item.endDays ?? 0)
            } else {
                end = nil
            }

            return HealthPlanItem(
                key: item.key,
                title: item.title, kind: item.kind, recommended: start, recommendedUntil: end,
                infections: item.infections ?? [], dose: item.dose, source: item.source, age: item.age,
                condition: item.condition, approximate: item.approximate, yearWindow: item.yearWindow,
                annual: item.annual, guidance: item.guidance
            )
        }
    }

    private static func offset(_ birth: Date, months: Int, days: Int) -> CivilDay? {
        let calendar = CivilDay.healthCalendar
        guard let monthDate = calendar.date(byAdding: .month, value: months, to: birth),
              let date = calendar.date(byAdding: .day, value: days, to: monthDate)
        else { return nil }

        return CivilDay(date: date, timeZone: calendar.timeZone)
    }
}

extension CivilDay {
    static var healthCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    var healthDate: Date? {
        let calendar = Self.healthCalendar
        guard year > 0, let date = date(calendar: calendar),
              CivilDay(date: date, timeZone: calendar.timeZone) == self
        else { return nil }

        return date
    }
}

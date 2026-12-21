import Foundation

enum MilestoneKind: String, Codable, CaseIterable, Hashable, Sendable {
    case week01, month01, month02, month03, month04, month05, month06
    case month07, month08, month09, month10, month11, month12

    private static let monthKinds: [MilestoneKind] = [
        .month01, .month02, .month03, .month04, .month05, .month06,
        .month07, .month08, .month09, .month10, .month11, .month12,
    ]

    init?(month: Int) {
        guard (1 ... 12).contains(month) else { return nil }
        self = Self.monthKinds[month - 1]
    }

    var monthNumber: Int? {
        Self.monthKinds.firstIndex(of: self).map { $0 + 1 }
    }
}

struct MilestoneID: Codable, Hashable, Sendable {
    let babyID: UUID
    let kind: MilestoneKind
}

struct MilestonePeriod: Codable, Equatable, Sendable {
    let startDay: CivilDay
    let endDayExclusive: CivilDay
    let start: Date
    let endExclusive: Date
}

struct MilestoneWindow: Codable, Equatable, Sendable, Identifiable {
    let id: MilestoneID
    let timeZoneIdentifier: String
    let birthDay: CivilDay
    let period: MilestonePeriod
    let monthPeriods: [MilestonePeriod]
}

enum MilestoneCalendar {
    static func windows(for baby: Baby) -> [MilestoneWindow] {
        guard baby.birthDateConfirmed else { return [] }

        let zone = baby.birthTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let birthday = baby.birthDay ?? CivilDay(date: baby.birthDate, timeZone: zone)
        let firstDayOfBirthMonth = DateComponents(year: birthday.year, month: birthday.month, day: 1)
        guard let birthMonth = calendar.date(from: firstDayOfBirthMonth),
              let birth = birthday.date(calendar: calendar),
              let weekEnd = calendar.date(byAdding: .day, value: 7, to: birth)
        else { return [] }

        func period(from start: Date, to end: Date) -> MilestonePeriod {
            MilestonePeriod(
                startDay: CivilDay(date: start, timeZone: zone),
                endDayExclusive: CivilDay(date: end, timeZone: zone),
                start: calendar.startOfDay(for: start),
                endExclusive: calendar.startOfDay(for: end)
            )
        }

        var months: [MilestonePeriod] = []
        var previous = birth
        for offset in 1 ... 12 {
            guard let month = calendar.date(byAdding: .month, value: offset, to: birthMonth),
                  let days = calendar.range(of: .day, in: .month, for: month)
            else { return [] }

            var anniversary = calendar.dateComponents([.year, .month], from: month)
            // Clamp against the birthday, not against the preceding anniversary.
            anniversary.day = min(birthday.day, days.upperBound - 1)
            guard let end = calendar.date(from: anniversary) else { return [] }

            months.append(period(from: previous, to: end))
            previous = end
        }

        let periods = [period(from: birth, to: weekEnd)] + months
        return zip(MilestoneKind.allCases, periods).map { kind, period in
            MilestoneWindow(
                id: MilestoneID(babyID: baby.id, kind: kind),
                timeZoneIdentifier: zone.identifier,
                birthDay: birthday,
                period: period,
                monthPeriods: kind == .month12 ? months : []
            )
        }
    }
}

enum MilestoneStatus: String, Codable, Sendable, Equatable {
    case preliminary, complete
}

struct MilestonePayload: Codable, Equatable, Sendable, Identifiable {
    let schemaVersion: Int
    let window: MilestoneWindow
    let babyName: String
    let asOf: Date
    let status: MilestoneStatus
    let illustrationID: String
    let totalDays: Int
    let livedDays: Int
    let coverage: MilestoneCoverage
    let totals: MilestoneMetrics
    let daily: [MilestoneDaySummary]
    let months: [MilestoneMonthSummary]
    let yearlyStatistics: MilestoneMetrics?

    var id: MilestoneID {
        window.id
    }
}

struct MilestoneSnapshot: Codable, Equatable, Sendable, Identifiable {
    let payload: MilestonePayload
    let generatedAt: Date
    let revision: Int

    var id: MilestoneID {
        payload.id
    }
}

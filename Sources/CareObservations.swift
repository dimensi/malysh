import Foundation

enum CareObservationCategory: String, CaseIterable, Codable, Sendable {
    case breast, bottle

    fileprivate static func category(for event: CareEvent, now: Date) -> Self? {
        switch event.kind {
        case .breast:
            event.end.map { $0 <= now } == true ? .breast : nil
        case .bottle:
            .bottle
        case .diaper, .sleep:
            nil
        }
    }
}

struct CareObservation: Identifiable, Hashable, Sendable {
    let id: String
    let babyID: UUID
    let category: CareObservationCategory
    let baselineMedian: Double
    let baselineDayCount: Int
    let recentCounts: [Int]
    let recentInterval: DateInterval
    let firstDay: Date
    let lastDay: Date
    let isActive: Bool

    var episodeDays: ClosedRange<Date> {
        firstDay ... lastDay
    }

    func includes(_ event: CareEvent, now: Date) -> Bool {
        event.babyID == babyID
            && event.start >= recentInterval.start
            && event.start < recentInterval.end
            && CareObservationCategory.category(for: event, now: now) == category
    }

    func matchingEvents(in events: [CareEvent], now: Date) -> [CareEvent] {
        CareObservationDetector.uniqueEvents(events, babyID: babyID)
            .filter { includes($0, now: now) }
            .sorted { lhs, rhs in
                lhs.start == rhs.start ? lhs.id.uuidString < rhs.id.uuidString : lhs.start > rhs.start
            }
    }
}

struct CareObservationEvaluation: Equatable, Sendable {
    var observations: [CareObservation] = []
    var eligibleCategories: Set<CareObservationCategory> = []
}

enum CareObservationDetector {
    private static let baselineLength = 14
    private static let minimumBaselineDays = 10
    private static let minimumRecordsPerDay = 2
    private static let historyLength = 90
    private static let minimumIncrease = 2.0
    private static let relativeIncrease = 0.35
    private static let madMultiplier = 3.0
    private static let quartileMultiplier = 2.0
    private static let driftMultiplier = 2.0

    private struct Match {
        let baselineMedian: Double
        let baselineDayCount: Int
        let counts: [Int]
        let interval: DateInterval
        let requiredCount: Double
    }

    private struct Episode {
        let latest: Match
        let lastDay: Date
        var firstDay: Date

        func observation(babyID: UUID, category: CareObservationCategory, yesterday: Date,
                         timeZone: TimeZone) -> CareObservation
        {
            let day = CivilDay(date: firstDay, timeZone: timeZone)
            let id = "\(babyID.uuidString)/\(category.rawValue)/\(day.year)-\(day.month)-\(day.day)"
            return CareObservation(
                id: id, babyID: babyID, category: category,
                baselineMedian: latest.baselineMedian, baselineDayCount: latest.baselineDayCount,
                recentCounts: latest.counts, recentInterval: latest.interval, firstDay: firstDay,
                lastDay: lastDay, isActive: lastDay == yesterday
            )
        }
    }

    static func evaluate(
        events: [CareEvent], babyID: UUID, now: Date, calendar: Calendar = .current,
        baselineReset: Date? = nil, incompleteDays: [CivilDay] = [],
        categories: Set<CareObservationCategory> = Set(CareObservationCategory.allCases)
    ) -> CareObservationEvaluation {
        let today = calendar.startOfDay(for: now)
        guard let yesterday = shift(today, by: -1, calendar: calendar),
              let oldest = shift(today, by: -historyLength, calendar: calendar)
        else { return CareObservationEvaluation() }

        var dayCalendar = Calendar(identifier: .gregorian)
        dayCalendar.timeZone = calendar.timeZone
        let excluded = Set(incompleteDays.compactMap { $0.date(calendar: dayCalendar) }
            .map { calendar.startOfDay(for: $0) })
        let resetDay = baselineReset.map { calendar.startOfDay(for: $0) }
        let counts = dailyCounts(events: events, babyID: babyID, now: now, calendar: calendar) { day in
            !excluded.contains(day) && (resetDay.map { day > $0 } ?? true)
        }

        var result = CareObservationEvaluation()
        for category in CareObservationCategory.allCases where categories.contains(category) {
            let dailyCounts = counts[category, default: [:]]
            var lastDay = yesterday
            var end = today
            var episode: Episode?
            while lastDay >= oldest || episode != nil {
                guard let firstDay = shift(lastDay, by: -1, calendar: calendar) else { break }
                let pair = comparison(
                    firstDay: firstDay,
                    lastDay: lastDay,
                    end: end,
                    counts: dailyCounts,
                    calendar: calendar
                )
                if lastDay == yesterday, pair != nil {
                    result.eligibleCategories.insert(category)
                }
                if let pair, exceedsThreshold(pair) {
                    if episode == nil {
                        episode = Episode(latest: pair, lastDay: lastDay, firstDay: firstDay)
                    }
                    episode?.firstDay = firstDay
                } else if let current = episode {
                    result.observations.append(current.observation(
                        babyID: babyID, category: category, yesterday: yesterday, timeZone: calendar.timeZone
                    ))
                    episode = nil
                }
                end = lastDay
                lastDay = firstDay
            }
        }
        result.observations.sort {
            if $0.lastDay != $1.lastDay {
                return $0.lastDay > $1.lastDay
            }
            return $0.category.rawValue < $1.category.rawValue
        }
        return result
    }

    private static func dailyCounts(
        events: [CareEvent], babyID: UUID, now: Date, calendar: Calendar, acceptsDay: (Date) -> Bool
    ) -> [CareObservationCategory: [Date: Int]] {
        let today = calendar.startOfDay(for: now)
        var counts: [CareObservationCategory: [Date: Int]] = [:]
        for event in uniqueEvents(events, babyID: babyID) where event.start < today {
            guard let category = CareObservationCategory.category(for: event, now: now) else { continue }
            let day = calendar.startOfDay(for: event.start)
            guard acceptsDay(day) else { continue }
            counts[category, default: [:]][day, default: 0] += 1
        }
        return counts
    }

    /// Imports may expose multiple copies of one logical record. Never merge distinct UUIDs.
    fileprivate static func uniqueEvents(_ events: [CareEvent], babyID: UUID) -> [CareEvent] {
        var records: [UUID: CareEvent] = [:]
        for event in events where event.babyID == babyID {
            if let previous = records[event.id], !supersedes(event, previous) {
                continue
            }
            records[event.id] = event
        }
        return Array(records.values)
    }

    private static func supersedes(_ event: CareEvent, _ previous: CareEvent) -> Bool {
        if event.modifiedAt != previous.modifiedAt {
            return event.modifiedAt > previous.modifiedAt
        }
        if event.start != previous.start {
            return event.start > previous.start
        }
        if event.end != previous.end {
            return (event.end ?? .distantFuture) > (previous.end ?? .distantFuture)
        }
        return event.kind.rawValue > previous.kind.rawValue
    }

    private static func comparison(
        firstDay: Date, lastDay: Date, end: Date, counts: [Date: Int], calendar: Calendar
    ) -> Match? {
        // A missing or single-entry day is too sparse to establish a daily pattern.
        guard let first = counts[firstDay], first >= minimumRecordsPerDay,
              let last = counts[lastDay], last >= minimumRecordsPerDay else { return nil }
        let baseline = (1 ... baselineLength).reversed().compactMap { offset in
            shift(firstDay, by: -offset, calendar: calendar).flatMap { counts[$0] }
                .flatMap { $0 >= minimumRecordsPerDay ? Double($0) : nil }
        }
        guard baseline.count >= minimumBaselineDays else { return nil }
        let center = median(baseline)
        let deviation = median(baseline.map { abs($0 - center) })
        // A bimodal baseline can have zero MAD when just over half the days share one count.
        let upperQuartile = baseline.sorted()[3 * baseline.count / 4]
        let half = baseline.count / 2
        let upwardDrift = median(Array(baseline.suffix(half))) - median(Array(baseline.prefix(half)))
        // Require a practical change as well as a change beyond ordinary variance and recent drift.
        let delta = max(
            minimumIncrease, center * relativeIncrease, deviation * madMultiplier,
            (upperQuartile - center) * quartileMultiplier, upwardDrift * driftMultiplier
        )
        return Match(
            baselineMedian: center, baselineDayCount: baseline.count, counts: [first, last],
            interval: DateInterval(start: firstDay, end: end), requiredCount: center + delta
        )
    }

    private static func exceedsThreshold(_ match: Match) -> Bool {
        match.counts.allSatisfy { Double($0) >= match.requiredCount }
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    private static func shift(_ day: Date, by days: Int, calendar: Calendar) -> Date? {
        calendar.date(byAdding: .day, value: days, to: day).map { calendar.startOfDay(for: $0) }
    }
}

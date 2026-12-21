import Foundation

enum MilestoneAggregation {
    // swiftlint:disable:next function_parameter_count
    static func makePayload(
        window: MilestoneWindow, babyName: String, events: [CareEvent],
        measurements: [ChildMeasurement], asOf: Date, status: MilestoneStatus
    ) -> MilestonePayload {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: window.timeZoneIdentifier) ?? .gmt

        let period = window.period
        let range = period.start ..< period.endExclusive
        var dayRanges: [Range<Date>] = []
        var dayStart = range.lowerBound
        while dayStart < range.upperBound, let day = calendar.dateInterval(of: .day, for: dayStart) {
            let dayEnd = min(day.end, range.upperBound)
            dayRanges.append(dayStart ..< dayEnd)
            dayStart = dayEnd
        }

        var totals = MilestoneBuckets(ranges: [range])
        var daily = MilestoneBuckets(ranges: dayRanges)
        var months = MilestoneBuckets(ranges: window.monthPeriods.map { $0.start ..< $0.endExclusive })
        let yearRange = window.monthPeriods.first.map { $0.start ..< period.endExclusive }
        var year = MilestoneBuckets(ranges: yearRange.map { [$0] } ?? [])

        let babyID = window.id.babyID
        let inputRange = yearRange ?? range
        let orderedEvents = events.filter { event in
            guard event.babyID == babyID, event.start <= asOf, event.start < inputRange.upperBound else { return false }
            switch event.kind {
            case .sleep:
                return event.sleepIntervals(asOf: asOf).contains {
                    $0.upperBound > inputRange.lowerBound && $0.lowerBound < inputRange.upperBound
                }
            case .breast:
                return event.start >= inputRange.lowerBound && event.end.map { $0 <= asOf } == true
            case .bottle, .diaper:
                return event.start >= inputRange.lowerBound
            }
        }.sorted {
            if $0.start == $1.start {
                return $0.id.uuidString < $1.id.uuidString
            }

            return $0.start < $1.start
        }
        for event in orderedEvents where event.kind != .sleep {
            totals.addEvent(event)
            daily.addEvent(event)
            months.addEvent(event)
            year.addEvent(event)
        }
        let sleepSegments = orderedEvents.flatMap { event -> [(Range<Date>, UUID)] in
            event.sleepIntervals(asOf: asOf).map { ($0, event.sleepSessionID ?? event.id) }
        }.sorted { $0.0.lowerBound < $1.0.lowerBound }
        for (sleep, sessionID) in sleepSegments {
            totals.addSleep(sleep, sessionID: sessionID)
            daily.addSleep(sleep, sessionID: sessionID)
            months.addSleep(sleep, sessionID: sessionID)
            year.addSleep(sleep, sessionID: sessionID)
        }

        let orderedMeasurements = measurements.filter {
            $0.babyID == babyID && $0.measuredAt <= asOf && inputRange.contains($0.measuredAt)
        }.sorted {
            if $0.measuredAt == $1.measuredAt {
                return $0.id.uuidString < $1.id.uuidString
            }

            return $0.measuredAt < $1.measuredAt
        }
        for measurement in orderedMeasurements {
            totals.addMeasurement(measurement)
            daily.addMeasurement(measurement)
            months.addMeasurement(measurement)
            year.addMeasurement(measurement)
        }

        let total = totals.values[0]
        let coverage = MilestoneCoverage(
            daysWithEvents: daily.values.count { $0.eventCount > 0 },
            daysWithMeasurements: daily.values.count { $0.measurementCount > 0 },
            daysWithAnyData: daily.values.count { $0.eventCount > 0 || $0.measurementCount > 0 },
            eventCount: total.eventCount,
            measurementCount: total.measurementCount
        )

        return MilestonePayload(
            schemaVersion: 1,
            window: window,
            babyName: babyName,
            asOf: asOf,
            status: status,
            illustrationID: window.id.kind.rawValue,
            totalDays: dayRanges.count,
            livedDays: livedDays(in: window),
            coverage: coverage,
            totals: total.metrics,
            daily: dayRanges.enumerated().map { index, day in
                MilestoneDaySummary(
                    dayIndex: index,
                    day: CivilDay(date: day.lowerBound, timeZone: calendar.timeZone),
                    metrics: daily.values[index].metrics
                )
            },
            months: window.monthPeriods.enumerated().map { index, month in
                MilestoneMonthSummary(ageMonth: index + 1, period: month, metrics: months.values[index].metrics)
            },
            yearlyStatistics: year.values.first?.metrics
        )
    }

    private static func livedDays(in window: MilestoneWindow) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let birth = window.birthDay.date(calendar: calendar)!
        let end = window.period.endDayExclusive.date(calendar: calendar)!

        return calendar.dateComponents([.day], from: birth, to: end).day!
    }
}

import Foundation

struct MilestoneBuckets {
    private let ranges: [Range<Date>]
    private(set) var values: [MilestoneAccumulator]

    init(ranges: [Range<Date>]) {
        self.ranges = ranges
        values = Array(repeating: MilestoneAccumulator(), count: ranges.count)
    }

    mutating func addEvent(_ event: CareEvent) {
        let index = firstEnding(after: event.start)
        if index < ranges.count, ranges[index].contains(event.start) {
            values[index].addEvent(event)
        }
    }

    mutating func addMeasurement(_ measurement: ChildMeasurement) {
        let index = firstEnding(after: measurement.measuredAt)
        if index < ranges.count, ranges[index].contains(measurement.measuredAt) {
            values[index].addMeasurement(measurement)
        }
    }

    mutating func addSleep(_ sleep: Range<Date>, sessionID: UUID) {
        var index = firstEnding(after: sleep.lowerBound)
        while index < ranges.count, ranges[index].lowerBound < sleep.upperBound {
            values[index].addSleep(sleep.clamped(to: ranges[index]), sessionID: sessionID)
            index += 1
        }
    }

    private func firstEnding(after date: Date) -> Int {
        var lower = 0
        var upper = ranges.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if ranges[middle].upperBound <= date {
                lower = middle + 1
            } else {
                upper = middle
            }
        }

        return lower
    }
}

struct MilestoneAccumulator {
    private var breastCount = 0
    private var breastLeftSeconds = 0.0
    private var breastRightSeconds = 0.0
    private var formulaCount = 0
    private var formulaML = 0
    private var expressedCount = 0
    private var expressedML = 0
    private var wetOnlyCount = 0
    private var dirtyOnlyCount = 0
    private var mixedCount = 0
    private var stoolColors: [String: Int] = [:]
    private var stoolConsistencies: [String: Int] = [:]
    private var bloodReportedCount = 0
    private var mucusReportedCount = 0
    private var sleepSessions: Set<UUID> = []
    private var sleepCount: Int { sleepSessions.count }
    private var closedSleepSeconds = 0.0
    private var longestClosedSleep = 0.0
    private var openSleep: Range<Date>?
    private var growth: [MeasurementType: Growth] = [:]

    var eventCount: Int {
        breastCount + formulaCount + expressedCount + wetOnlyCount + dirtyOnlyCount + mixedCount + sleepCount
    }

    var measurementCount: Int {
        growth.values.reduce(0) { $0 + $1.count }
    }

    var metrics: MilestoneMetrics {
        let openSleepSeconds = openSleep.map { $0.upperBound.timeIntervalSince($0.lowerBound) } ?? 0

        return MilestoneMetrics(
            feeding: MilestoneFeedingMetrics(
                breastCount: breastCount,
                breastLeftSeconds: breastLeftSeconds,
                breastRightSeconds: breastRightSeconds,
                formulaCount: formulaCount,
                formulaML: formulaML,
                expressedCount: expressedCount,
                expressedML: expressedML
            ),
            diapers: MilestoneDiaperMetrics(
                wetOnlyCount: wetOnlyCount,
                dirtyOnlyCount: dirtyOnlyCount,
                mixedCount: mixedCount,
                stoolColors: stoolColors,
                stoolConsistencies: stoolConsistencies,
                bloodReportedCount: bloodReportedCount,
                mucusReportedCount: mucusReportedCount
            ),
            sleep: MilestoneSleepMetrics(
                count: sleepCount,
                totalSeconds: closedSleepSeconds + openSleepSeconds,
                longestSeconds: max(longestClosedSleep, openSleepSeconds)
            ),
            growth: MilestoneGrowthMetrics(
                weight: (growth[.weight] ?? Growth()).summary,
                height: (growth[.height] ?? Growth()).summary,
                headCircumference: (growth[.headCircumference] ?? Growth()).summary
            )
        )
    }

    mutating func addEvent(_ event: CareEvent) {
        switch event.kind {
        case .breast:
            breastCount += 1
            breastLeftSeconds += event.leftSeconds
            breastRightSeconds += event.rightSeconds
        case .bottle:
            switch event.bottleType {
            case .formula:
                formulaCount += 1
                formulaML += event.volumeML
            case .expressed:
                expressedCount += 1
                expressedML += event.volumeML
            }
        case .diaper:
            addDiaper(event)
        case .sleep:
            break
        }
    }

    private mutating func addDiaper(_ event: CareEvent) {
        switch event.diaperType {
        case .wet: wetOnlyCount += 1
        case .dirty: dirtyOnlyCount += 1
        case .mixed: mixedCount += 1
        }
        if let color = event.stoolDetails?.color {
            stoolColors[color.code, default: 0] += 1
        }
        if let consistency = event.stoolDetails?.consistency {
            stoolConsistencies[consistency.code, default: 0] += 1
        }
        if event.stoolDetails?.containsBlood == true {
            bloodReportedCount += 1
        }
        if event.stoolDetails?.containsMucus == true {
            mucusReportedCount += 1
        }
    }

    /// Starts arrive in ascending order, so only the last union can overlap the new interval.
    mutating func addSleep(_ sleep: Range<Date>, sessionID: UUID) {
        sleepSessions.insert(sessionID)
        if let openSleep {
            if sleep.lowerBound < openSleep.upperBound {
                self.openSleep = openSleep.lowerBound ..< max(openSleep.upperBound, sleep.upperBound)
                return
            }
            let duration = openSleep.upperBound.timeIntervalSince(openSleep.lowerBound)
            closedSleepSeconds += duration
            longestClosedSleep = max(longestClosedSleep, duration)
        }
        openSleep = sleep
    }

    mutating func addMeasurement(_ measurement: ChildMeasurement) {
        let point = MilestoneMeasurementPoint(measuredAt: measurement.measuredAt, value: measurement.value)
        growth[measurement.type, default: Growth()].add(point)
    }

    private struct Growth {
        var count = 0
        var first: MilestoneMeasurementPoint?
        var last: MilestoneMeasurementPoint?

        var summary: MilestoneMeasurementSummary {
            MilestoneMeasurementSummary(count: count, first: first, last: last)
        }

        mutating func add(_ point: MilestoneMeasurementPoint) {
            count += 1
            if first == nil {
                first = point
            }
            last = point
        }
    }
}

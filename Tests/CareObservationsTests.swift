import Foundation
@testable import Malysh
import XCTest

final class CareObservationsTests: XCTestCase {
    private let babyID = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    // CO: A single high day or an unfinished today must not produce an observation.
    func testStableSingleDayAndConsecutiveIncrease() throws {
        let baseline = feeds(days: -16 ... -3)
        let today = feeds(days: 0 ... 0, count: 10)
        for (first, second, expected) in [(4, 4, false), (6, 4, false), (4, 6, false), (6, 7, true)] {
            let recent = feeds(days: -2 ... -2, count: first) + feeds(days: -1 ... -1, count: second)
            let result = evaluate(baseline + recent + today)
            XCTAssertEqual(result.eligibleCategories, [.breast])
            XCTAssertEqual(result.observations.count, expected ? 1 : 0)
            if expected {
                let observation = try XCTUnwrap(result.observations.first)
                XCTAssertEqual(observation.baselineMedian, 4)
                XCTAssertEqual(observation.recentCounts, [6, 7])
                XCTAssertEqual(observation.recentInterval, DateInterval(start: day(-2), end: day(0)))
                XCTAssertTrue(observation.isActive)
            }
        }
    }

    // CO: Sparse or skipped days cannot serve as evidence, and the baseline needs ten suitable days.
    func testCoverageAndIncompleteDays() throws {
        let recent = feeds(days: -2 ... -1, count: 7)
        let baseline = feeds(days: -12 ... -3)
        let sparse = feeds(days: -16 ... -13, count: 1)
        let observation = try XCTUnwrap(evaluate(baseline + recent + sparse).observations.first)
        XCTAssertEqual(observation.baselineDayCount, 10)
        let excludedBaseline = evaluate(
            baseline + recent + sparse,
            incompleteDays: [CivilDay(date: day(-3), timeZone: calendar.timeZone)]
        )
        XCTAssertTrue(excludedBaseline.observations.isEmpty)
        XCTAssertTrue(excludedBaseline.eligibleCategories.isEmpty)

        let excludedRecent = evaluate(
            baseline + recent,
            incompleteDays: [CivilDay(date: day(-2), timeZone: calendar.timeZone)]
        )
        XCTAssertTrue(excludedRecent.observations.isEmpty)
        XCTAssertTrue(excludedRecent.eligibleCategories.isEmpty)

        let occasionalBottle = feeds(days: -12 ... -12, count: 2, kind: .bottle) + feeds(
            days: -2 ... -1,
            count: 6,
            kind: .bottle
        )
        XCTAssertTrue(evaluate(baseline + occasionalBottle).observations.isEmpty)
        XCTAssertFalse(evaluate(baseline + occasionalBottle).eligibleCategories.contains(.bottle))
    }

    // CO: The local day containing a reset is partial even when it has many records.
    func testResetExcludesItsDayAndEarlierDays() throws {
        let events = feeds(days: -16 ... -3) + feeds(days: -2 ... -1, count: 7)
        let notReady = evaluate(events, baselineReset: day(-12).addingTimeInterval(1800))
        XCTAssertTrue(notReady.eligibleCategories.isEmpty)
        XCTAssertTrue(notReady.observations.isEmpty)
        let ready = evaluate(events, baselineReset: day(-13).addingTimeInterval(1800))
        XCTAssertEqual(try XCTUnwrap(ready.observations.first).baselineDayCount, 10)
    }

    // CO: A broad or steadily rising baseline must not turn ordinary variation into a finding.
    func testVariableAndGraduallyRisingBaseline() {
        let variable = (-16 ... -3).flatMap { offset in
            feeds(days: offset ... offset, count: offset.isMultiple(of: 2) ? 2 : 8)
        }
        let drift = (-16 ... -3).flatMap { offset in
            feeds(days: offset ... offset, count: 2 + (offset + 16) / 2)
        }
        for baseline in [variable, drift] {
            let result = evaluate(baseline + feeds(days: -2 ... -1, count: 9))
            XCTAssertEqual(result.eligibleCategories, [.breast])
            XCTAssertTrue(result.observations.isEmpty)
        }
    }

    // CO: Bottle subtypes and volume do not influence the count or the breast category.
    func testBottleMixAndCategoriesRemainIndependent() throws {
        let breast = feeds(days: -16 ... -1)
        let bottles = feeds(days: -16 ... -3, kind: .bottle)
        let changedMix = feeds(days: -2 ... -1, kind: .bottle).map {
            var event = $0
            event.bottleType = .expressed
            event.volumeML = 150
            return event
        }
        XCTAssertEqual(evaluate(breast + bottles + changedMix).eligibleCategories, [.breast, .bottle])
        XCTAssertTrue(evaluate(breast + bottles + changedMix).observations.isEmpty)
        let moreBottles = feeds(days: -2 ... -1, count: 2, kind: .bottle)
        let observation = try XCTUnwrap(evaluate(breast + bottles + changedMix + moreBottles).observations.first)
        XCTAssertEqual(observation.category, .bottle)
        XCTAssertEqual(observation.recentCounts, [6, 6])
        XCTAssertTrue(evaluate(breast + bottles + changedMix + moreBottles, categories: [.breast]).observations.isEmpty)
    }

    // CO: A switched breast timer is one record, adjacent records count separately, and an open timer does not count.
    func testBreastSwitchAndAdjacentRecords() throws {
        let baseline = feeds(days: -16 ... -3)
        let recent = feeds(days: -2 ... -1, count: 5)
        let switched = [-2, -1].map { offset in
            let start = day(offset).addingTimeInterval(65)
            var event = CareEvent(babyID: babyID, kind: .breast, start: start)
            event.switchSide(at: start.addingTimeInterval(30))
            event.finish(at: start.addingTimeInterval(60))
            return event
        }
        XCTAssertTrue(evaluate(baseline + recent).observations.isEmpty)
        XCTAssertEqual(try XCTUnwrap(evaluate(baseline + recent + switched).observations.first).recentCounts, [6, 6])
        let openTimers = switched.map { CareEvent(babyID: babyID, kind: .breast, start: $0.start) }
        XCTAssertTrue(evaluate(baseline + recent + openTimers).observations.isEmpty)
    }

    // CO: Late sync, edits and deletions re-evaluate both live findings and history from current records.
    func testLateRecordEditsAndDeletionRecomputeFindings() throws {
        let baseline = feeds(days: -16 ... -3)
        let firstDay = feeds(days: -2 ... -2, count: 6)
        let secondDay = feeds(days: -1 ... -1, count: 5)
        let late = try XCTUnwrap(feeds(days: -1 ... -1, count: 1).first)
        let original = baseline + firstDay + secondDay
        XCTAssertTrue(evaluate(original).observations.isEmpty)
        let importedCopy = try XCTUnwrap(secondDay.first)
        XCTAssertTrue(evaluate(original + [importedCopy]).observations.isEmpty)
        let detected = evaluate(original + [late])
        let observation = try XCTUnwrap(detected.observations.first)
        XCTAssertEqual(evaluate(original + [late, late]), detected)
        XCTAssertEqual(observation.matchingEvents(in: original + [late, late], now: now).count, 12)
        XCTAssertEqual(evaluate((original + [late]).reversed()), detected)
        var edited = late
        edited.start = day(0)
        edited.end = day(0)
        edited.modifiedAt = late.modifiedAt.addingTimeInterval(1)
        XCTAssertTrue(evaluate(original + [edited]).observations.isEmpty)
        XCTAssertTrue(evaluate(original + [edited, late]).observations.isEmpty)
        let later = day(1)
        XCTAssertEqual(evaluate(original + [late], now: later).observations.count, 1)
        XCTAssertTrue(evaluate(original, now: later).observations.isEmpty)
    }

    // CO: An ongoing increase keeps its identity; expiry ends active status and later drops history.
    func testContinuingEpisodeAndExpiry() throws {
        let initial = feeds(days: -16 ... -3) + feeds(days: -2 ... -1, count: 6)
        let first = try XCTUnwrap(evaluate(initial).observations.first)
        let continued = initial + feeds(days: 0 ... 0, count: 7)
        let result = evaluate(continued, now: day(1))
        XCTAssertEqual(result.observations.map(\.id), [first.id])
        XCTAssertEqual(result.observations.first?.recentCounts, [6, 7])
        XCTAssertEqual(result.observations.first?.lastDay, day(0))
        let historical = evaluate(continued + feeds(days: 1 ... 1), now: day(2))
        XCTAssertEqual(historical.observations.map(\.id), [first.id])
        XCTAssertEqual(historical.observations.first?.isActive, false)
        XCTAssertTrue(evaluate(continued, now: day(91)).observations.isEmpty)
    }

    // CO: A second diary supplies neither missing baseline records nor a recent increase.
    func testChildIsolation() {
        let baseline = feeds(days: -16 ... -3)
        let recent = feeds(days: -2 ... -1)
        let otherID = UUID()
        let other = feeds(days: -16 ... -1, count: 8).map {
            var event = $0
            event.babyID = otherID
            return event
        }
        XCTAssertEqual(evaluate(baseline + recent + other), evaluate(baseline + recent))
        XCTAssertTrue(evaluate(other + recent).eligibleCategories.isEmpty)
    }

    // CO: The two recent completed calendar days cover 47 or 49 real hours across DST.
    func testLocalCalendarBoundariesDuringDaylightSavingChanges() throws {
        let transitions = [
            ("America/New_York", 2026, 3, 9, 47),
            ("America/New_York", 2026, 11, 2, 49),
            ("America/Sao_Paulo", 2018, 11, 5, 47),
        ]
        for (zone, year, month, date, hours) in transitions {
            var local = calendar
            local.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let today = try XCTUnwrap(local.date(from: DateComponents(year: year, month: month, day: date)))
            let origin = today.addingTimeInterval(900)
            let events = feeds(days: -16 ... -3, now: origin, calendar: local)
                + feeds(days: -2 ... -1, count: 7, now: origin, calendar: local)
                + feeds(days: 0 ... 0, count: 20, now: origin, calendar: local)
            let result = CareObservationDetector.evaluate(events: events, babyID: babyID, now: origin, calendar: local)
            let observation = try XCTUnwrap(result.observations.first)
            XCTAssertEqual(observation.recentInterval.duration, Double(hours * 3600))
            XCTAssertEqual(observation.recentInterval.end, today)
            XCTAssertEqual(observation.recentCounts, [7, 7])
            XCTAssertEqual(events.filter { observation.includes($0, now: origin) }.count, 14)
            let incomplete = CivilDay(date: observation.lastDay, timeZone: local.timeZone)
            let excluded = CareObservationDetector.evaluate(
                events: events, babyID: babyID, now: origin, calendar: local, incompleteDays: [incomplete]
            )
            XCTAssertTrue(excluded.observations.isEmpty)
        }
    }

    private func evaluate(
        _ events: [CareEvent], now: Date? = nil, baselineReset: Date? = nil, incompleteDays: [CivilDay] = [],
        categories: Set<CareObservationCategory> = Set(CareObservationCategory.allCases)
    ) -> CareObservationEvaluation {
        CareObservationDetector.evaluate(
            events: events, babyID: babyID, now: now ?? self.now, calendar: calendar,
            baselineReset: baselineReset, incompleteDays: incompleteDays, categories: categories
        )
    }

    private func day(_ offset: Int, now: Date? = nil, calendar: Calendar? = nil) -> Date {
        let calendar = calendar ?? self.calendar
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now ?? self.now))!
    }

    private func feeds(
        days: ClosedRange<Int>, count: Int = 4, kind: EventKind = .breast, now: Date? = nil, calendar: Calendar? = nil
    ) -> [CareEvent] {
        days.flatMap { offset in
            let startOfDay = day(offset, now: now, calendar: calendar)
            return (0 ..< count).map { index in
                let start = startOfDay.addingTimeInterval(Double(index * 60))
                return CareEvent(babyID: babyID, kind: kind, start: start, end: start.addingTimeInterval(30))
            }
        }
    }
}

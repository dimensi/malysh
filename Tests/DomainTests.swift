import Foundation
@testable import Malysh
import XCTest

final class DomainTests: XCTestCase {
    private let babyID = UUID()
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)

    func testSwitchingSidesAndFinishingAccumulatesOnce() throws {
        var event = CareEvent(babyID: babyID, kind: .breast, start: origin)
        event.switchSide(at: origin.addingTimeInterval(60))
        event.switchSide(at: origin.addingTimeInterval(90))
        event.finish(at: origin.addingTimeInterval(120))
        event.finish(at: origin.addingTimeInterval(200))
        let durations = event.breastDurations(now: origin.addingTimeInterval(300))
        XCTAssertEqual(durations.left, 90)
        XCTAssertEqual(durations.right, 30)
        XCTAssertEqual(event.elapsed(now: origin.addingTimeInterval(300)), 120)
        try event.validate(now: origin.addingTimeInterval(300))

        // An editor save that leaves the start and both minute fields alone keeps the end of a
        // legacy feed without per-side seconds; a new duration or start recomputes it as before.
        let legacy = CareEvent(babyID: babyID, kind: .breast, start: origin, end: origin.addingTimeInterval(1200))
        var edited = legacy
        edited.excludedFromReminders = true
        edited.applyBreastEditorTiming(openedStart: legacy.start, left: legacy.leftSeconds, right: legacy.rightSeconds)
        XCTAssertEqual(edited.end, legacy.end)

        edited.applyBreastEditorTiming(openedStart: legacy.start, left: 300, right: 0)
        XCTAssertEqual(edited.end, origin.addingTimeInterval(300))
        edited.start = origin.addingTimeInterval(60)
        edited.applyBreastEditorTiming(openedStart: legacy.start, left: 0, right: 0)
        XCTAssertEqual(edited.end, edited.start)
    }

    func testMidnightClippingOverlapAndFutureEvents() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let midnight = calendar.startOfDay(for: origin)
        let now = midnight.addingTimeInterval(3600)
        let yesterday = midnight.addingTimeInterval(-60)
        let today = StatisticsDaySelection(day: yesterday, now: yesterday, calendar: calendar)
        XCTAssertEqual(today.day(at: now, calendar: calendar), now)
        let past = calendar.startOfDay(for: yesterday.addingTimeInterval(-86400))
        let historical = StatisticsDaySelection(day: past, now: yesterday, calendar: calendar)
        XCTAssertEqual(historical.day(at: yesterday, calendar: calendar), past)
        XCTAssertEqual(historical.day(at: now, calendar: calendar), now)
        var east = calendar
        east.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        XCTAssertEqual(historical.day(at: yesterday, calendar: east), yesterday)
        let midday = yesterday.addingTimeInterval(-43200)
        let earlier = StatisticsDaySelection(day: past, now: midday, calendar: calendar)
        XCTAssertEqual(earlier.day(at: midday, calendar: east), past.addingTimeInterval(-3600))
        let withBlood = CareEvent(
            babyID: babyID, kind: .diaper, start: midnight.addingTimeInterval(1200),
            diaperType: .dirty, stoolDetails: .init(color: .brown, consistency: .soft, containsBlood: true)
        )
        let withoutBlood = CareEvent(
            babyID: babyID, kind: .diaper, start: midnight.addingTimeInterval(900),
            diaperType: .dirty, stoolDetails: .init(containsBlood: false)
        )
        let withMucus = CareEvent(
            babyID: babyID, kind: .diaper, start: midnight.addingTimeInterval(600),
            diaperType: .dirty, stoolDetails: .init(color: .brown, containsMucus: true)
        )
        let events = [
            CareEvent(
                babyID: babyID,
                kind: .sleep,
                start: midnight.addingTimeInterval(-600),
                end: midnight.addingTimeInterval(600)
            ),
            CareEvent(
                babyID: babyID,
                kind: .sleep,
                start: midnight.addingTimeInterval(300),
                end: midnight.addingTimeInterval(1200)
            ),
            CareEvent(babyID: babyID, kind: .sleep, start: midnight.addingTimeInterval(1800)),
            CareEvent(babyID: babyID, kind: .bottle, start: midnight.addingTimeInterval(1800), volumeML: 80),
            CareEvent(babyID: babyID, kind: .bottle, start: midnight, volumeML: 150),
            CareEvent(
                babyID: babyID, kind: .breast, start: midnight.addingTimeInterval(2400),
                end: midnight.addingTimeInterval(3000)
            ),
            CareEvent(babyID: babyID, kind: .bottle, start: yesterday, volumeML: 120),
            CareEvent(babyID: babyID, kind: .diaper, start: midnight, diaperType: .mixed),
            CareEvent(babyID: babyID, kind: .diaper, start: midnight),
            CareEvent(babyID: babyID, kind: .diaper, start: yesterday, diaperType: .dirty),
            CareEvent(babyID: babyID, kind: .bottle, start: now.addingTimeInterval(1)),
            CareEvent(babyID: babyID, kind: .diaper, start: now.addingTimeInterval(1), diaperType: .dirty),
            withBlood, withoutBlood, withMucus,
        ]
        let stats = DailyStatistics(events: events, day: today.day(at: now, calendar: calendar), calendar: calendar,
                                    now: now)
        XCTAssertEqual(stats.sleepSeconds, 3000)
        XCTAssertEqual(stats.feeds, 3)
        XCTAssertEqual(stats.bottleML, 230)
        XCTAssertEqual(stats.latestBottleML, 80)
        XCTAssertEqual(stats.wetDiapers, 2)
        XCTAssertEqual(stats.dirtyDiapers, 4)

        // SO: day boundaries and missing details must not hide or invent observations.
        let interval = try XCTUnwrap(calendar.dateInterval(of: .day, for: now))
        let dayEvents = events.compactMap { RhythmEvent(event: $0, day: interval, now: now) }
            .sorted { $0.start < $1.start }
        let stool = StoolDaySummary(dayEvents: dayEvents)
        XCTAssertEqual(stool.total, stats.dirtyDiapers)
        XCTAssertEqual(stool.characterized, 3)
        XCTAssertEqual(stool.withConsistency, 1)
        XCTAssertEqual(stool.colors.map(\.color), [.brown])
        XCTAssertEqual(stool.colors.map(\.count), [2])
        XCTAssertEqual(stool.observations.map(\.id), [withMucus.id, withBlood.id])
        XCTAssertEqual(stool.observations.first?.facts, [StoolColor.brown.label, "Заметна слизь"])
    }

    func testSleepDisplayMatchesTimesShownWithoutSeconds() throws {
        let minute = try XCTUnwrap(Calendar.current.dateInterval(of: .minute, for: origin)?.start)
        let fortyMinutes: TimeInterval = 40 * 60
        func check(start: TimeInterval, end: TimeInterval, elapsed: TimeInterval, detail: String,
                   line: UInt = #line)
        {
            let event = CareEvent(babyID: babyID, kind: .sleep, start: minute.addingTimeInterval(start),
                                  end: minute.addingTimeInterval(end))
            XCTAssertEqual(event.elapsed(), elapsed, line: line)
            XCTAssertEqual(event.detail, detail, line: line)
        }

        check(start: 48, end: fortyMinutes + 3, elapsed: fortyMinutes - 45, detail: "≈40 мин")
        check(start: 3, end: fortyMinutes + 48, elapsed: fortyMinutes + 45, detail: "40 мин")
        check(start: 0, end: fortyMinutes, elapsed: fortyMinutes, detail: "40 мин")
        check(start: 0, end: 3600, elapsed: 3600, detail: "1 ч 0 мин")
    }

    func testDaylightSavingDaysUseCalendarBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
            let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            let interval = try XCTUnwrap(calendar.dateInterval(of: .day, for: date))
            let event = CareEvent(
                babyID: babyID,
                kind: .sleep,
                start: interval.start.addingTimeInterval(-60),
                end: interval.end.addingTimeInterval(60)
            )
            let stats = DailyStatistics(
                events: [event],
                day: date,
                calendar: calendar,
                now: interval.end.addingTimeInterval(120)
            )
            XCTAssertEqual(stats.sleepSeconds, Double(hours * 3600))
        }
        let dstNow = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 5)))
        let dstStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 3)))
        let dstNewStart = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 30))
        )
        let dstSleep = CareEvent(babyID: babyID, kind: .sleep, start: dstStart)
        let dstAdjusted = try dstSleep.adjustingActiveStart(to: dstNewStart, now: dstNow)
        XCTAssertEqual(dstAdjusted.start, dstNewStart)
        XCTAssertEqual(dstAdjusted.elapsed(now: dstNow), 2.5 * 3600)
    }

    // AT: without a switch the running side itself moves its start in either
    // direction; a finished timer cannot be adjusted through this operation.
    func testActiveStartAdjustmentWithoutSwitchMovesTheRunningSide() throws {
        let now = origin.addingTimeInterval(3600)
        let start = origin.addingTimeInterval(600)
        let event = CareEvent(babyID: babyID, kind: .breast, start: start, side: .right)

        let earlier = try event.adjustingActiveStart(to: start.addingTimeInterval(-300), now: now)
        XCTAssertEqual(earlier.start, start.addingTimeInterval(-300))
        XCTAssertEqual(earlier.sideStartedAt, earlier.start)
        XCTAssertNil(earlier.breastSwitchTimes)
        let earlierSides = earlier.breastDurations(now: now)
        XCTAssertEqual(earlierSides.left, 0)
        XCTAssertEqual(earlierSides.right, now.timeIntervalSince(earlier.start))

        let later = try event.adjustingActiveStart(to: start.addingTimeInterval(600), now: now)
        XCTAssertEqual(later.sideStartedAt, later.start)
        let laterSides = later.breastDurations(now: now)
        XCTAssertEqual(laterSides.left, 0)
        XCTAssertEqual(laterSides.right, now.timeIntervalSince(later.start))
        XCTAssertThrowsError(try event.adjustingActiveStart(to: now.addingTimeInterval(1), now: now)) {
            XCTAssertEqual($0 as? ActiveTimerStartAdjustmentError, .futureStart)
        }

        var finished = event
        finished.finish(at: now)
        XCTAssertThrowsError(try finished.adjustingActiveStart(to: start, now: now)) {
            XCTAssertEqual($0 as? ActiveTimerStartAdjustmentError, .notActiveTimer)
        }
    }

    func testValidationRejectsInvalidInputs() {
        var event = CareEvent(babyID: babyID, kind: .bottle, start: origin)
        XCTAssertThrowsError(try event.validate(now: origin.addingTimeInterval(-1)))
        event.volumeML = 0
        XCTAssertThrowsError(try event.validate(now: origin))
        event.volumeML = 60
        event.end = origin.addingTimeInterval(-1)
        XCTAssertThrowsError(try event.validate(now: origin))
        event.end = nil
        event.leftSeconds = .infinity
        XCTAssertThrowsError(try event.validate(now: origin))
        event.leftSeconds = 0
        event.sideStartedAt = origin.addingTimeInterval(-1)
        XCTAssertThrowsError(try event.validate(now: origin))

        var invalidHistory = CareEvent(babyID: babyID, kind: .breast, start: origin, side: .left,
                                       sideStartedAt: origin.addingTimeInterval(60), leftSeconds: 60)
        invalidHistory.breastSwitchTimes = [origin.addingTimeInterval(120)]
        XCTAssertThrowsError(try invalidHistory.validate(now: origin.addingTimeInterval(3600)))
    }
}

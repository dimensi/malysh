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
            CareEvent(babyID: babyID, kind: .bottle, start: now.addingTimeInterval(1)),
        ]
        let stats = DailyStatistics(events: events, day: today.day(at: now, calendar: calendar), calendar: calendar,
                                    now: now)
        XCTAssertEqual(stats.sleepSeconds, 3000)
        XCTAssertEqual(stats.feeds, 3)
        XCTAssertEqual(stats.bottleML, 230)
        XCTAssertEqual(stats.latestBottleML, 80)
        XCTAssertEqual(stats.wetDiapers, 1)
        XCTAssertEqual(stats.dirtyDiapers, 1)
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
    }
}

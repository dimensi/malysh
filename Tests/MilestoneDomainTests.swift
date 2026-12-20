import Foundation
@testable import Malysh
import XCTest

struct MilestoneFixture: Sendable {
    let baby: Baby
    let asOf: Date
    let events: [CareEvent]
    let measurements: [ChildMeasurement]

    static func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    static func uuid(_ value: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", value))!
    }

    static func baby(born value: String, zone: String = "America/New_York", key: Int = 1) -> Baby {
        let birthDate = date(value)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        var baby = Baby(id: uuid(key), name: "Лёва", birthDate: birthDate, birthDateConfirmed: true)
        baby.birthDay = CivilDay(date: birthDate, timeZone: calendar.timeZone)
        baby.birthTime = CivilTime(date: birthDate, calendar: calendar)
        baby.birthTimeZoneIdentifier = zone

        return baby
    }

    static func edgeCases() -> Self {
        let baby = baby(born: "2024-01-31T16:00:00Z")
        let start = date("2024-01-31T05:00:00Z")
        let end = date("2024-02-07T05:00:00Z")
        let asOf = end + 86400
        let midnight = start + 86400
        let events = [
            CareEvent(id: uuid(10), babyID: baby.id, kind: .sleep, start: start - 3600,
                      end: start + 1800, createdAt: start),
            CareEvent(id: uuid(11), babyID: baby.id, kind: .sleep, start: midnight - 3600,
                      end: midnight + 3600, createdAt: start),
            CareEvent(id: uuid(12), babyID: baby.id, kind: .sleep, start: midnight - 1800,
                      end: midnight + 7200, createdAt: start),
            CareEvent(id: uuid(13), babyID: baby.id, kind: .sleep, start: midnight + 7200,
                      end: midnight + 10800, createdAt: start),
            CareEvent(id: uuid(14), babyID: baby.id, kind: .sleep, start: end - 3600, createdAt: start),
            CareEvent(id: uuid(15), babyID: baby.id, kind: .bottle, start: start, createdAt: start,
                      volumeML: 85, excludedFromReminders: true),
            CareEvent(id: uuid(16), babyID: baby.id, kind: .bottle, start: end, createdAt: start, volumeML: 700),
            CareEvent(id: uuid(17), babyID: uuid(2), kind: .bottle, start: start, createdAt: start, volumeML: 700),
            CareEvent(id: uuid(18), babyID: baby.id, kind: .diaper, start: start, createdAt: start,
                      diaperType: .mixed, stoolDetails: StoolDetails(color: .unknown("legacy"), containsBlood: true)),
            CareEvent(id: uuid(19), babyID: baby.id, kind: .breast, start: end - 600,
                      end: asOf + 1, createdAt: start, leftSeconds: 120, rightSeconds: 75),
            CareEvent(id: uuid(20), babyID: baby.id, kind: .breast, start: end - 500, createdAt: start),
        ]
        let measurements = [
            ChildMeasurement(
                id: uuid(22),
                babyID: baby.id,
                type: .weight,
                measuredAt: start,
                value: 3200,
                modifiedAt: start
            ),
            ChildMeasurement(
                id: uuid(21),
                babyID: baby.id,
                type: .weight,
                measuredAt: start,
                value: 3100,
                modifiedAt: start
            ),
            ChildMeasurement(
                id: uuid(23),
                babyID: baby.id,
                type: .height,
                measuredAt: midnight,
                value: 52,
                modifiedAt: start
            ),
            ChildMeasurement(id: uuid(24), babyID: baby.id, type: .headCircumference, measuredAt: end,
                             value: 35, modifiedAt: start),
        ]

        return Self(baby: baby, asOf: asOf, events: events, measurements: measurements)
    }
}

final class MilestoneDomainTests: XCTestCase {
    // MI-D: month boundaries must not drift after a February clamp.
    func testCivilCalendarClampsIndependentlyAcrossLeapYearsAndDST() throws {
        for (birthday, february, march) in [
            ("2023-01-29T16:00:00Z", 28, 29),
            ("2023-01-30T16:00:00Z", 28, 30),
            ("2023-01-31T16:00:00Z", 28, 31),
            ("2024-01-31T16:00:00Z", 29, 31),
        ] {
            let baby = MilestoneFixture.baby(born: birthday)
            let windows = MilestoneCalendar.windows(for: baby)
            XCTAssertEqual(windows.map(\.id.kind), MilestoneKind.allCases)
            let first = try XCTUnwrap(windows.first { $0.id.kind == .month01 })
            let second = try XCTUnwrap(windows.first { $0.id.kind == .month02 })
            XCTAssertEqual(first.period.endDayExclusive.day, february, birthday)
            XCTAssertEqual(second.period.start, first.period.endExclusive, birthday)
            XCTAssertEqual(second.period.endDayExclusive.day, march, birthday)
            XCTAssertEqual(
                second.period.endExclusive.timeIntervalSince(second.period.start),
                Double(march * 86400 - 3600)
            )
        }

        var baby = MilestoneFixture.baby(born: "2024-02-29T16:00:00Z")
        let original = try XCTUnwrap(MilestoneCalendar.windows(for: baby).last)
        XCTAssertEqual(original.period.endExclusive, MilestoneFixture.date("2025-02-28T05:00:00Z"))
        XCTAssertEqual(original.monthPeriods.count, 12)
        baby.birthDay = try CivilDay(
            date: MilestoneFixture.date("2024-03-02T12:00:00Z"),
            timeZone: XCTUnwrap(TimeZone(secondsFromGMT: 0))
        )
        let corrected = try XCTUnwrap(MilestoneCalendar.windows(for: baby).last)
        XCTAssertEqual(corrected.id, original.id)
        XCTAssertNotEqual(corrected.period, original.period)
        let other = MilestoneFixture.baby(born: "2024-02-29T16:00:00Z", key: 2)
        XCTAssertNotEqual(MilestoneCalendar.windows(for: other).last?.id, original.id)

        baby.birthDay = nil
        baby.birthTimeZoneIdentifier = "invalid"
        baby.birthDate = MilestoneFixture.date("2024-03-01T00:30:00Z")
        XCTAssertEqual(
            MilestoneCalendar.windows(for: baby).first?.period.start,
            MilestoneFixture.date("2024-03-01T00:00:00Z")
        )
        baby.birthDateConfirmed = false
        XCTAssertTrue(MilestoneCalendar.windows(for: baby).isEmpty)
    }

    // MI-D: do not sum daily sleep counts or use the current state of a timer in a historical snapshot.
    func testAggregationCountsBoundariesOverlapAndTimerCompletion() throws {
        let fixture = MilestoneFixture.edgeCases()
        let window = try XCTUnwrap(MilestoneCalendar.windows(for: fixture.baby).first)
        func aggregate(_ events: [CareEvent], status: MilestoneStatus) -> MilestonePayload {
            MilestoneAggregation.makePayload(
                window: window, babyName: fixture.baby.name, events: events,
                measurements: fixture.measurements, asOf: fixture.asOf, status: status
            )
        }
        let payload = aggregate(fixture.events, status: .preliminary)
        XCTAssertEqual(payload.daily.map(\.dayIndex), Array(0 ..< 7))
        XCTAssertEqual(payload.coverage, MilestoneCoverage(
            daysWithEvents: 3, daysWithMeasurements: 2, daysWithAnyData: 3, eventCount: 7, measurementCount: 3
        ))
        XCTAssertEqual(payload.daily[3].metrics.sleep.count, 0)
        XCTAssertNil(payload.daily[3].metrics.growth.weight.first)
        XCTAssertEqual(
            payload.totals.sleep,
            MilestoneSleepMetrics(count: 5, totalSeconds: 19800, longestSeconds: 10800)
        )
        XCTAssertEqual(payload.daily.map(\.metrics.sleep.count).reduce(0, +), 7)
        XCTAssertEqual(payload.totals.feeding.formulaML, 85)
        XCTAssertEqual(payload.totals.feeding.formulaCount, 1)
        XCTAssertEqual(payload.totals.feeding.breastCount, 0)
        XCTAssertEqual(payload.totals.diapers.mixedCount, 1)
        XCTAssertEqual(payload.totals.diapers.stoolColors, ["legacy": 1])
        XCTAssertEqual(payload.totals.diapers.bloodReportedCount, 1)
        XCTAssertEqual(payload.totals.diapers.mucusReportedCount, 0)
        XCTAssertEqual(payload.totals.growth.weight.first?.value, 3100)
        XCTAssertEqual(payload.totals.growth.weight.last?.value, 3200)
        XCTAssertEqual(payload.totals.growth.height.last?.value, 52)
        XCTAssertEqual(payload.totals.growth.headCircumference.count, 0)

        var events = fixture.events
        events[4].end = window.period.endExclusive - 1800
        events[9].end = fixture.asOf
        let updated = aggregate(events, status: .complete)
        XCTAssertEqual(updated.status, .complete)
        XCTAssertEqual(updated.totals.sleep.totalSeconds, 18000)
        XCTAssertEqual(updated.totals.feeding.breastCount, 1)
        XCTAssertEqual(updated.totals.feeding.breastLeftSeconds, 120)
        XCTAssertEqual(updated.totals.feeding.breastRightSeconds, 75)
        XCTAssertEqual(updated.daily.last?.metrics.feeding.breastCount, 1)
    }

    // MI-D: only month12 includes both twelve monthly slices and a separately aggregated whole year.
    func testTwelfthMonthKeepsMonthAndYearMetricsSeparate() throws {
        let baby = MilestoneFixture.edgeCases().baby
        let window = try XCTUnwrap(MilestoneCalendar.windows(for: baby).last)
        let first = try XCTUnwrap(window.monthPeriods.first)
        let last = try XCTUnwrap(window.monthPeriods.last)
        let events = [
            CareEvent(id: MilestoneFixture.uuid(10), babyID: baby.id, kind: .bottle, start: first.start, volumeML: 60),
            CareEvent(id: MilestoneFixture.uuid(11), babyID: baby.id, kind: .bottle, start: last.start, volumeML: 120),
            CareEvent(
                id: MilestoneFixture.uuid(12),
                babyID: baby.id,
                kind: .bottle,
                start: last.endExclusive,
                volumeML: 700
            ),
            CareEvent(id: MilestoneFixture.uuid(13), babyID: baby.id, kind: .sleep, start: first.endExclusive - 1800,
                      end: first.endExclusive + 1800),
        ]
        let payload = MilestoneAggregation.makePayload(
            window: window, babyName: baby.name, events: events,
            measurements: [], asOf: last.endExclusive, status: .complete
        )
        XCTAssertEqual(window.period, last)
        XCTAssertEqual(payload.months.map(\.ageMonth), Array(1 ... 12))
        XCTAssertEqual(payload.months.map(\.period), window.monthPeriods)
        XCTAssertEqual(payload.months.map(\.metrics.feeding.formulaML), [60] + Array(repeating: 0, count: 10) + [120])
        XCTAssertEqual(payload.totals.feeding.formulaML, 120)
        XCTAssertEqual(payload.yearlyStatistics?.feeding.formulaML, 180)
        XCTAssertEqual(payload.yearlyStatistics?.sleep.count, 1)
        XCTAssertEqual(payload.months.prefix(2).map(\.metrics.sleep.count), [1, 1])
        XCTAssertEqual(payload.livedDays, 366)
        XCTAssertEqual(payload.totalDays, 31)
    }

    // MI-D: demo files deserialize directly into the production payload and preserve the known scenarios.
    func testAllTenWireFixturesMatchCalendarAndRoundTrip() throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/milestones/fixtures", isDirectory: true)
        let cases: [(String, MilestoneKind)] = [
            ("empty", .week01),
            ("week01", .week01),
            ("partial", .week01),
            ("month-28", .month01),
            ("month-29", .month01),
            ("month01-31", .month01),
            ("long-name", .month01),
            ("month06", .month06),
            ("month12", .month12),
            ("large", .month12),
        ]
        let days = ["empty": 7, "week01": 7, "partial": 7, "month-28": 28, "month-29": 29]
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(Set(files), Set(cases.map { "\($0.0).json" }))

        for (name, kind) in cases {
            let expectedDays = days[name] ?? 31
            let status: MilestoneStatus = name == "partial" ? .preliminary : .complete
            let data = try Data(contentsOf: directory.appendingPathComponent("\(name).json"))
            let payload = try MilestoneJSON.decodePayload(data)
            XCTAssertEqual(payload.id.kind, kind, name)
            XCTAssertEqual(payload.illustrationID, kind.rawValue, name)
            XCTAssertEqual(payload.status, status, name)
            XCTAssertEqual(payload.totalDays, expectedDays, name)
            XCTAssertEqual(payload.daily.map(\.dayIndex), Array(0 ..< expectedDays), name)
            XCTAssertEqual(payload.daily.first?.day, payload.window.period.startDay, name)
            XCTAssertEqual(payload.months.map(\.period), payload.window.monthPeriods, name)
            XCTAssertEqual(payload.months.map(\.ageMonth), kind == .month12 ? Array(1 ... 12) : [], name)
            XCTAssertEqual(payload.yearlyStatistics != nil, kind == .month12, name)
            let zone = try XCTUnwrap(TimeZone(identifier: payload.window.timeZoneIdentifier))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let birthDate = try XCTUnwrap(payload.window.birthDay.date(calendar: calendar))
            var baby = Baby(
                id: payload.id.babyID,
                name: payload.babyName,
                birthDate: birthDate,
                birthDateConfirmed: true
            )
            baby.birthDay = payload.window.birthDay
            baby.birthTimeZoneIdentifier = payload.window.timeZoneIdentifier
            let window = try XCTUnwrap(MilestoneCalendar.windows(for: baby).first { $0.id == payload.id })
            // Foundation may normalize the equivalent UTC and GMT identifiers.
            XCTAssertEqual(TimeZone(identifier: window.timeZoneIdentifier), zone, name)
            XCTAssertEqual(payload.window.birthDay, window.birthDay, name)
            XCTAssertEqual(payload.window.period, window.period, name)
            XCTAssertEqual(payload.window.monthPeriods, window.monthPeriods, name)
            XCTAssertEqual(payload.daily.map(\.day), (0 ..< expectedDays).compactMap { offset in
                calendar.date(byAdding: .day, value: offset, to: window.period.start)
                    .map { CivilDay(date: $0, timeZone: zone) }
            }, name)
            XCTAssertEqual(payload.coverage.daysWithEvents, payload.daily.count { day in
                let metrics = day.metrics
                return metrics.feeding.formulaCount + metrics.feeding.expressedCount + metrics.feeding.breastCount
                    + metrics.diapers.wetOnlyCount + metrics.diapers.dirtyOnlyCount + metrics.diapers.mixedCount
                    + metrics.sleep.count > 0
            }, name)
            if name == "empty" {
                XCTAssertEqual(payload.coverage.eventCount, 0)
                XCTAssertEqual(payload.coverage.measurementCount, 0)
                XCTAssertTrue(payload.daily.allSatisfy { $0.metrics == payload.totals })
            }
            let encoded = try MilestoneJSON.encodePayload(payload)
            XCTAssertEqual(try MilestoneJSON.decodePayload(encoded), payload, name)
            let snapshot = MilestoneSnapshot(payload: payload, generatedAt: payload.asOf, revision: 1)
            XCTAssertEqual(try MilestoneJSON.decode(MilestoneJSON.encode(snapshot)), snapshot, name)
        }
    }
}

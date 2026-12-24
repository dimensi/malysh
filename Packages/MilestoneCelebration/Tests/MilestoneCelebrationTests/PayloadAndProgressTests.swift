import Foundation
@testable import MilestoneCelebration
import XCTest

final class PayloadAndProgressTests: XCTestCase {
    func testDecodesRawV1PayloadAndProjectsMetrics() throws {
        let data = Data(Self.payloadV1.utf8)
        let payload = try MilestoneCelebrationPayload.decode(data, locale: Locale(identifier: "ru_RU"))
        let english = try MilestoneCelebrationPayload.decode(data, locale: Locale(identifier: "en_US"))

        XCTAssertEqual(payload.kind, "month12")
        XCTAssertEqual(payload.babyName, "Мира")
        XCTAssertEqual(payload.period, "31.12.2024 – 31.01.2025")
        XCTAssertEqual(english.period, "12/31/2024 – 1/31/2025")
        XCTAssertEqual(payload.totalDays, 31)
        XCTAssertEqual(payload.livedDays, 366)
        XCTAssertEqual(payload.daily.count, 31)
        XCTAssertEqual(payload.daily.first, CelebrationMetrics(feedings: 6, sleepSeconds: 42.5, diapers: 8))
        XCTAssertEqual(payload.daily.last, CelebrationMetrics())
        XCTAssertEqual(payload.totals, CelebrationMetrics(feedings: 6, sleepSeconds: 42.5, diapers: 8))
        XCTAssertEqual(
            payload.yearlyStatistics,
            CelebrationMetrics(feedings: 24, sleepSeconds: 800, diapers: 8, weightGrams: 4900, heightCM: 21.5)
        )

        let futureVersion = Self.payloadV1.replacingOccurrences(of: #""schemaVersion":1"#, with: #""schemaVersion":2"#)
        XCTAssertThrowsError(try MilestoneCelebrationPayload.decode(Data(futureVersion.utf8))) { error in
            guard case let DecodingError.dataCorrupted(context) = error else {
                return XCTFail("Expected an unsupported schema version, got \(error)")
            }
            XCTAssertEqual(context.codingPath.last?.stringValue, "schemaVersion")
        }
    }

    func testCalendarLengthsAndSparseDayInterpolation() {
        for days in [7, 28, 29, 30, 31] {
            let first = CelebrationMetrics(feedings: 2, sleepSeconds: 100, diapers: 1)
            let third = CelebrationMetrics(feedings: 6, sleepSeconds: 60, diapers: 4)
            let totals = CelebrationMetrics(feedings: 8, sleepSeconds: 160, diapers: 5)
            let payload = MilestoneCelebrationPayload(
                kind: days == 7 ? "week01" : "month01", babyName: "Мира", period: "",
                totalDays: days, livedDays: days, daily: [first, CelebrationMetrics(), third], totals: totals
            )
            XCTAssertEqual(ExperienceProgress.days(at: 0, total: days), 0)
            XCTAssertEqual(ExperienceProgress.days(at: 3.3, total: days), Double(days) / 2, accuracy: 1e-9)
            XCTAssertEqual(ExperienceProgress.days(at: 8, total: days), Double(days))

            let firstDay = ExperienceProgress.arrival(after: 1, total: days)
            let secondDay = ExperienceProgress.arrival(after: 2, total: days)
            let thirdDay = ExperienceProgress.arrival(after: 3, total: days)
            assertMetrics(ExperienceProgress.metrics(payload, at: firstDay), 2, 100, 1)
            assertMetrics(ExperienceProgress.metrics(payload, at: secondDay), 2, 100, 1)

            let between = (secondDay + thirdDay) / 2
            let fraction = ExperienceProgress.days(at: between, total: days) - 2
            XCTAssertGreaterThan(fraction, 0)
            XCTAssertLessThan(fraction, 1)
            assertMetrics(
                ExperienceProgress.metrics(payload, at: between),
                2 + 6 * fraction, 100 + 60 * fraction, 1 + 4 * fraction
            )
            assertMetrics(ExperienceProgress.metrics(payload, at: Double(8).nextDown), 8, 160, 5)
            assertMetrics(ExperienceProgress.metrics(payload, at: 8), 8, 160, 5)
            assertMetrics(ExperienceProgress.metrics(payload, at: 11), 8, 160, 5)

            let empty = MilestoneCelebrationPayload(
                kind: payload.kind, babyName: payload.babyName, period: "",
                totalDays: days, livedDays: days, daily: [], totals: CelebrationMetrics()
            )
            assertMetrics(ExperienceProgress.metrics(empty, at: between), 0, 0, 0)
            assertMetrics(ExperienceProgress.metrics(empty, at: 8), 0, 0, 0)
        }
    }

    private func assertMetrics(
        _ values: ExperienceValues, _ feedings: Double, _ sleep: Double, _ diapers: Double,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(values.feedings, feedings, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(values.sleepSeconds, sleep, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(values.diapers, diapers, accuracy: 1e-9, file: file, line: line)
    }

    /// The raw v1 field names and nested shapes follow month12.json. Unprojected data is omitted.
    private static var payloadV1: String {
        let nonempty = """
        {"feeding":{"breastCount":1,"formulaCount":2,"expressedCount":3},
         "sleep":{"count":2,"totalSeconds":42.5},
         "diapers":{"wetOnlyCount":4,"dirtyOnlyCount":3,"mixedCount":1},
         "growth":{"weight":{"count":1,"first":{"value":8200},"last":{"value":8200}},"height":{"count":0}}}
        """
        let empty = """
        {"feeding":{"breastCount":0,"formulaCount":0,"expressedCount":0},
         "sleep":{"totalSeconds":0},"diapers":{"wetOnlyCount":0,"dirtyOnlyCount":0,"mixedCount":0},
         "growth":{"weight":{"count":0},"height":{"count":0}}}
        """
        let daily = (0 ..< 31).map { index in
            let day = index == 0 ? #"{"year":2024,"month":12,"day":31}"# : #"{"year":2025,"month":1,"day":\#(index)}"#
            return #"{"dayIndex":\#(index),"day":\#(day),"metrics":\#(index == 0 ? nonempty : empty)}"#
        }.joined(separator: ",")

        return """
        {"schemaVersion":1,"babyName":"Мира","totalDays":31,"livedDays":366,"status":"complete",
         "window":{"id":{"babyID":"97347E0F-AB14-5407-9C64-72F41E953C77","kind":"month12"},
                   "timeZoneIdentifier":"UTC",
                   "period":{"startDay":{"year":2024,"month":12,"day":31},
                             "endDayExclusive":{"year":2025,"month":1,"day":31}}},
         "daily":[\(daily)],"totals":\(nonempty),
         "yearlyStatistics":{
           "feeding":{"breastCount":14,"formulaCount":6,"expressedCount":4},
           "sleep":{"totalSeconds":800},"diapers":{"wetOnlyCount":4,"dirtyOnlyCount":3,"mixedCount":1},
           "growth":{"weight":{"count":2,"first":{"value":3300},"last":{"value":8200}},
                     "height":{"count":2,"first":{"value":50},"last":{"value":71.5}}}}}
        """
    }
}

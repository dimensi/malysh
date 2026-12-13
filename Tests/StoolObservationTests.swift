import Foundation
@testable import Malysh
import XCTest

final class StoolObservationTests: XCTestCase {
    private let babyID = UUID()
    private let origin = Date(timeIntervalSince1970: 1_700_080_000)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    // SO: Unrecorded and unknown details must not trigger a rule or a marker.
    func testColorConsistencyAndPresenceRules() {
        struct Case {
            let details: StoolDetails
            let rule: StoolObservation.Rule?
            let level: StoolObservation.Level?
            let marker: Bool

            init(
                _ details: StoolDetails,
                _ rule: StoolObservation.Rule?,
                _ level: StoolObservation.Level?,
                marker: Bool = false
            ) {
                self.details = details
                self.rule = rule
                self.level = level
                self.marker = marker
            }
        }
        let cases: [Case] = [
            .init(.init(), nil, nil),
            .init(.init(containsBlood: false, containsMucus: false), nil, nil),
            .init(.init(color: .unknown("violet"), consistency: .unknown("sticky")), nil, nil),
            .init(.init(color: .black), .black, .urgent, marker: true),
            .init(.init(color: .darkGreen), .usualColor, .information),
            .init(.init(color: .green), .usualColor, .information),
            .init(.init(color: .yellow), .usualColor, .information),
            .init(.init(color: .mustard), .usualColor, .information),
            .init(.init(color: .brown), .usualColor, .information),
            .init(.init(color: .gray), .pale, .contact, marker: true),
            .init(.init(color: .pale), .pale, .contact, marker: true),
            .init(.init(color: .red), .blood, .urgent, marker: true),
            .init(.init(consistency: .watery), .wateryStool, .information, marker: true),
            .init(.init(consistency: .loose), .looseStool, .information),
            .init(.init(consistency: .mushy), nil, nil),
            .init(.init(consistency: .soft), nil, nil),
            .init(.init(consistency: .firm), .firmStool, .information, marker: true),
            .init(.init(consistency: .hardDry), .firmStool, .information, marker: true),
            .init(.init(containsBlood: true), .blood, .urgent, marker: true),
            .init(.init(containsMucus: true), .mucus, .information, marker: true),
            .init(.init(consistency: .loose, containsMucus: true), .mucusWithLooseStool, .contact, marker: true),
            .init(.init(consistency: .watery, containsMucus: true), .mucusWithLooseStool, .contact, marker: true),
        ]
        for item in cases {
            let result = evaluate(event(item.details))
            XCTAssertEqual(result?.rule, item.rule, "\(item.details)")
            XCTAssertEqual(result?.level, item.level, "\(item.details)")
            XCTAssertEqual(StoolObservationEngine.needsAttention(item.details), item.marker, "\(item.details)")
            if item.details.consistency == .watery || item.details.consistency == .loose {
                XCTAssertEqual(result?.message.components(separatedBy: "3 месяца или меньше").count, 2)
            }
        }

        var edited = event(.init(containsBlood: true))
        edited.diaperType = .mixed
        XCTAssertEqual(evaluate(edited)?.rule, .blood)
        edited.diaperType = .wet
        XCTAssertNil(evaluate(edited))
    }

    // SO: Meconium wording depends on confirmed age at observation, not on today's age.
    func testAgeAtObservationAndHistoricalAdvice() throws {
        var baby = Baby(id: babyID, name: "Малыш", birthDateConfirmed: true)
        for (age, rule): (Int, StoolObservation.Rule) in [
            (-1, .black), (0, .possibleMeconium), (2, .possibleMeconium), (3, .black), (30, .black),
        ] {
            baby.birthDay = CivilDay(date: origin.addingTimeInterval(-Double(age) * 86400), timeZone: .gmt)
            let black = event(.init(color: .black))
            let observation = try XCTUnwrap(evaluate(
                black,
                baby: baby,
                now: origin.addingTimeInterval(86400)
            ))
            XCTAssertEqual(observation.rule, rule)
            XCTAssertTrue(observation.isHistorical)
            XCTAssertEqual(
                StoolObservationEngine.needsColorHistory(for: black, baby: baby, calendar: calendar),
                rule == .possibleMeconium
            )
        }

        baby.birthDay = nil
        XCTAssertEqual(evaluate(event(.init(color: .black)), baby: baby)?.rule, .black)
        baby.birthDay = CivilDay(date: origin, timeZone: .gmt)
        XCTAssertEqual(evaluate(event(.init(color: .pale)), baby: baby)?.level, .contact)
        baby.birthDateConfirmed = false
        XCTAssertEqual(evaluate(event(.init(color: .black)), baby: baby)?.rule, .black)
        baby.birthDateConfirmed = true
        baby.id = UUID()
        XCTAssertEqual(evaluate(event(.init(color: .black)), baby: baby)?.rule, .black)

        let pale = event(.init(color: .pale))
        XCTAssertTrue(evaluate(pale)?.message.contains("сегодня") == true)
        XCTAssertFalse(try XCTUnwrap(evaluate(pale, now: origin.addingTimeInterval(86400))).message.contains("сегодня"))
        for color: StoolColor in [.red, .black] {
            let past = try XCTUnwrap(evaluate(event(.init(color: color)), now: origin.addingTimeInterval(86400)))
            XCTAssertEqual(past.level, .urgent)
            XCTAssertTrue(past.message.contains("не дожидаясь повтора"))
            XCTAssertFalse(past.message.contains("Прошлая запись"))
        }
    }

    // SO: Highest urgency wins without dropping a second clinically relevant finding.
    func testCombinedFindingsRetainAdviceAndSources() throws {
        let bloodAndPale = try XCTUnwrap(evaluate(event(.init(color: .pale, containsBlood: true))))
        XCTAssertEqual(bloodAndPale.rule, .blood)
        XCTAssertEqual(bloodAndPale.level, .urgent)
        let pale = try XCTUnwrap(evaluate(event(.init(color: .pale))))
        XCTAssertTrue(bloodAndPale.message.contains(pale.message))
        XCTAssertTrue(bloodAndPale.sources.contains { $0.url.host == "doi.org" })
        XCTAssertEqual(Set(bloodAndPale.sources).count, bloodAndPale.sources.count)

        let blackAndMucus = try XCTUnwrap(evaluate(event(.init(
            color: .black,
            consistency: .loose,
            containsMucus: true
        ))))
        XCTAssertEqual(blackAndMucus.rule, .black)
        XCTAssertTrue(blackAndMucus.message.contains("слизи"))
        XCTAssertFalse(blackAndMucus.message.contains("грудном вскармливании"))
    }

    // SO: Editing and incomplete, unsorted history must not manufacture recurrence or progression.
    func testHistoryFiltersAndCombinesUnsortedEvents() {
        let current = event(.init(color: .black, containsMucus: true))
        let mucus = StoolDetails(containsMucus: true)
        let excluded = [
            event(mucus, offset: -60, id: current.id),
            event(mucus, offset: -60, babyID: UUID()),
            event(mucus, offset: -60, kind: .bottle),
            event(mucus, offset: -60, diaper: .wet),
            event(mucus),
            event(mucus, offset: 60),
            event(mucus, offset: -91801),
            event(.init(containsMucus: false), offset: -60),
        ]
        XCTAssertEqual(StoolObservationEngine.history(for: current, events: excluded), StoolHistory())

        let black = event(.init(color: .black), offset: -7200)
        let yellow = event(.init(color: .yellow), offset: -3600)
        let recentMucus = event(mucus, offset: -1800, diaper: .mixed)
        let events = Array(repeating: excluded, count: 624).flatMap(\.self) + [
            yellow, recentMucus, event(.init(), offset: -1), black,
            event(.init(color: .unknown("future")), offset: -120), event(.init(color: .black), offset: -60),
            event(.init(color: .pale), offset: -180), event(.init(color: .red), offset: -240),
        ]
        var baby = Baby(id: babyID, name: "Малыш", birthDateConfirmed: true)
        baby.birthDay = CivilDay(date: origin, timeZone: .gmt)
        let history = StoolObservationEngine.history(for: current, events: events)
        XCTAssertTrue(history.hasColorTransition)
        XCTAssertEqual(evaluate(current, baby: baby, history: history)?.rule, .black)
        XCTAssertTrue(evaluate(current, baby: baby, history: history)?.message.contains("Повторное") == true)

        for color: StoolColor in [.yellow, .mustard, .brown, .green] {
            let clearlyDifferent = event(.init(color: color), offset: -3600)
            let withoutTransition = StoolObservationEngine.history(for: current, events: [clearlyDifferent])
            XCTAssertFalse(withoutTransition.hasColorTransition)
            XCTAssertEqual(evaluate(current, baby: baby, history: withoutTransition)?.rule, .black)
        }

        let green = event(.init(color: .darkGreen), offset: -3600)
        let greenTransition = StoolObservationEngine.history(for: current, events: [green, black])
        XCTAssertTrue(greenTransition.hasColorTransition)
        XCTAssertEqual(evaluate(current, baby: baby, history: greenTransition)?.rule, .black)

        let reverseTime = [green, event(.init(color: .black), offset: -1800)]
        let withoutTransition = StoolObservationEngine.history(for: current, events: reverseTime)
        XCTAssertFalse(withoutTransition.hasColorTransition)
        XCTAssertEqual(evaluate(current, baby: baby, history: withoutTransition)?.rule, .possibleMeconium)

        let backdated = event(mucus, offset: -5400, id: current.id)
        let earlierHistory = StoolObservationEngine.history(for: backdated, events: events)
        XCTAssertEqual(evaluate(backdated, history: earlierHistory)?.rule, .mucus)
        XCTAssertTrue(StoolObservationEngine.needsHistory(for: current, baby: nil, calendar: calendar))
        XCTAssertFalse(StoolObservationEngine.needsColorHistory(for: current, baby: nil, calendar: calendar))
    }

    // SO: Only another recent watery observation and confirmed age activate the newborn recurrence advice.
    func testWateryRecurrenceRequiresBothHistoryAndConfirmedAge() {
        let current = event(.init(consistency: .watery))
        var baby = Baby(id: babyID, name: "Малыш", birthDateConfirmed: true)
        baby.birthDay = CivilDay(date: origin.addingTimeInterval(-86400), timeZone: .gmt)
        let excluded = [
            event(.init(consistency: .loose), offset: -60),
            event(.init(consistency: .watery), offset: -86401),
            event(.init(consistency: .watery), offset: -60, id: current.id),
        ]
        let noRepeat = StoolObservationEngine.history(for: current, events: excluded)
        let history = StoolObservationEngine.history(for: current, events: excluded + [
            event(.init(consistency: .watery), offset: -86400),
        ])
        XCTAssertEqual(evaluate(current, baby: baby, history: noRepeat)?.rule, .wateryStool)
        XCTAssertEqual(evaluate(current, history: history)?.rule, .wateryStool)
        XCTAssertEqual(evaluate(current, baby: baby, history: history)?.rule, .repeatedWateryStoolUnderOneMonth)
        XCTAssertTrue(StoolObservationEngine.needsHistory(for: current, baby: baby, calendar: calendar))
        XCTAssertEqual(
            evaluate(current, baby: baby, history: history)?.message.components(separatedBy: "3 месяца или меньше")
                .count,
            2
        )
        baby.birthDay = CivilDay(date: origin.addingTimeInterval(-32 * 86400), timeZone: .gmt)
        XCTAssertEqual(evaluate(current, baby: baby, history: history)?.rule, .wateryStool)
        XCTAssertFalse(StoolObservationEngine.needsHistory(for: current, baby: baby, calendar: calendar))
    }

    private func event(
        _ details: StoolDetails, offset: TimeInterval = 0, id: UUID = UUID(),
        babyID: UUID? = nil, kind: EventKind = .diaper, diaper: DiaperType = .dirty
    ) -> CareEvent {
        CareEvent(id: id, babyID: babyID ?? self.babyID, kind: kind, start: origin.addingTimeInterval(offset),
                  diaperType: diaper, stoolDetails: details)
    }

    private func evaluate(
        _ event: CareEvent, baby: Baby? = nil, history: StoolHistory = .init(), now: Date? = nil
    ) -> StoolObservation? {
        StoolObservationEngine.evaluate(
            event: event,
            baby: baby,
            history: history,
            now: now ?? origin,
            calendar: calendar
        )
    }
}

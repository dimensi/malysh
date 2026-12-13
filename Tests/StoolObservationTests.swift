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

    // SO: Unrecorded, unknown and usual details must not trigger a rule or a marker.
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
            .init(.init(color: .darkGreen), nil, nil),
            .init(.init(color: .green), nil, nil),
            .init(.init(color: .yellow), nil, nil),
            .init(.init(color: .mustard, consistency: .loose), nil, nil),
            .init(.init(color: .brown), nil, nil),
            .init(.init(color: .gray), .pale, .contact, marker: true),
            .init(.init(color: .pale), .pale, .contact, marker: true),
            .init(.init(color: .red), .blood, .urgent, marker: true),
            .init(.init(consistency: .watery), .wateryStool, .information, marker: true),
            .init(.init(consistency: .loose), nil, nil),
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
            XCTAssertEqual(result.first?.rule, item.rule, "\(item.details)")
            XCTAssertEqual(result.first?.level, item.level, "\(item.details)")
            XCTAssertEqual(result.isEmpty, item.rule == nil, "\(item.details)")
            XCTAssertEqual(StoolObservationEngine.needsAttention(item.details), item.marker, "\(item.details)")
            if item.details.consistency == .watery || item.details.consistency == .loose {
                XCTAssertEqual(
                    result.flatMap { $0.message.components(separatedBy: "3 месяца или меньше").dropFirst() }.count,
                    item.rule == nil ? 0 : 1
                )
            }
        }

        var edited = event(.init(containsBlood: true))
        edited.diaperType = .mixed
        XCTAssertEqual(evaluate(edited).first?.rule, .blood)
        edited.diaperType = .wet
        XCTAssertTrue(evaluate(edited).isEmpty)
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
            ).first)
            XCTAssertEqual(observation.rule, rule)
            XCTAssertTrue(observation.isHistorical)
            let blackAndLoose = evaluate(event(.init(color: .black, consistency: .loose)), baby: baby)
            XCTAssertEqual(blackAndLoose.map(\.rule), rule == .possibleMeconium ? [rule] : [rule, .looseStool])
            XCTAssertEqual(
                StoolObservationEngine.needsColorHistory(for: black, baby: baby, calendar: calendar),
                rule == .possibleMeconium
            )
        }

        baby.birthDay = nil
        let unknownAge = try XCTUnwrap(evaluate(event(.init(color: .black)), baby: baby).first)
        XCTAssertEqual(unknownAge.rule, .black)
        XCTAssertEqual(unknownAge.level, .urgent)
        XCTAssertTrue(unknownAge.message.contains("может быть меконием"))
        XCTAssertTrue(unknownAge.message.contains("меконий уже отошёл"))
        XCTAssertTrue(unknownAge.message.contains("срочно"))
        baby.birthDay = CivilDay(date: origin, timeZone: .gmt)
        XCTAssertEqual(evaluate(event(.init(color: .pale)), baby: baby).first?.level, .contact)
        baby.birthDateConfirmed = false
        XCTAssertEqual(evaluate(event(.init(color: .black)), baby: baby).first?.rule, .black)
        baby.birthDateConfirmed = true
        baby.id = UUID()
        XCTAssertEqual(evaluate(event(.init(color: .black)), baby: baby).first?.rule, .black)

        let pale = event(.init(color: .pale))
        XCTAssertTrue(evaluate(pale).first?.message.contains("сегодня") == true)
        XCTAssertFalse(try XCTUnwrap(evaluate(pale, now: origin.addingTimeInterval(86400)).first).message
            .contains("сегодня"))
        for color: StoolColor in [.red, .black] {
            let past = try XCTUnwrap(evaluate(event(.init(color: color)), now: origin.addingTimeInterval(86400)).first)
            XCTAssertEqual(past.level, .urgent)
            XCTAssertTrue(past.message.contains("не дожидаясь повтора"))
            XCTAssertFalse(past.message.contains("Прошлая запись"))
        }
    }

    // SO: Prioritization must not hide independent fields, duplicate red/blood or mix their sources.
    func testCombinedFindingsRetainAdviceAndSources() throws {
        let bloodAndPale = evaluate(event(.init(color: .pale, containsBlood: true)))
        XCTAssertEqual(bloodAndPale.map(\.field), [.blood, .color])
        XCTAssertEqual(bloodAndPale.map(\.rule), [.blood, .pale])
        XCTAssertEqual(bloodAndPale.map(\.level), [.urgent, .contact])
        let blood = try XCTUnwrap(bloodAndPale.first)
        let pale = try XCTUnwrap(bloodAndPale.last)
        XCTAssertEqual(evaluate(event(.init(color: .pale))), [pale])
        XCTAssertTrue(pale.sources.contains { $0.url.host == "doi.org" })
        XCTAssertTrue(Set(blood.sources).isDisjoint(with: pale.sources))

        let blackAndMucus = evaluate(event(.init(
            color: .black,
            consistency: .loose,
            containsMucus: true
        )))
        XCTAssertEqual(blackAndMucus.map(\.field), [.color, .mucus, .consistency])
        XCTAssertEqual(blackAndMucus.map(\.rule), [.black, .mucusWithLooseStool, .looseStool])
        XCTAssertTrue(blackAndMucus.first { $0.field == .mucus }?.message.contains("слизи") == true)
        XCTAssertFalse(blackAndMucus.contains { $0.message.contains("грудном вскармливании") })
        XCTAssertEqual(blackAndMucus.filter { $0.message.contains("3 месяца или меньше") }.map(\.field), [.consistency])
        XCTAssertTrue(blackAndMucus.first?.sources.contains { $0.url.path.contains("stools---blood-in") } == true)

        let redAndFirm = evaluate(event(.init(color: .red, consistency: .hardDry, containsBlood: true)))
        XCTAssertEqual(redAndFirm.map(\.field), [.color, .consistency])
        XCTAssertEqual(redAndFirm.map(\.rule), [.blood, .firmStool])
        let usualAndBlood = evaluate(event(.init(color: .yellow, containsBlood: true)))
        XCTAssertEqual(usualAndBlood.map(\.rule), [.blood])

        for observation in bloodAndPale + blackAndMucus + redAndFirm + usualAndBlood {
            XCTAssertEqual(Set(observation.sources).count, observation.sources.count)
            XCTAssertFalse(observation.message.contains("\n\n"))
            XCTAssertFalse(observation.explanation.isEmpty)
            XCTAssertNotEqual(observation.message, observation.explanation)
            XCTAssertFalse(observation.sources.contains { $0.url.path.contains("fever-in-children") })
        }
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
        let observations = evaluate(current, baby: baby, history: history)
        XCTAssertEqual(observations.map(\.rule), [.black, .recurrentMucus])
        XCTAssertTrue(observations.first { $0.field == .mucus }?.message.contains("Повторное") == true)

        for color: StoolColor in [.yellow, .mustard, .brown, .green] {
            let clearlyDifferent = event(.init(color: color), offset: -3600)
            let withoutTransition = StoolObservationEngine.history(for: current, events: [clearlyDifferent])
            XCTAssertFalse(withoutTransition.hasColorTransition)
            XCTAssertEqual(evaluate(current, baby: baby, history: withoutTransition).first?.rule, .black)
        }

        let green = event(.init(color: .darkGreen), offset: -3600)
        let greenTransition = StoolObservationEngine.history(for: current, events: [green, black])
        XCTAssertTrue(greenTransition.hasColorTransition)
        XCTAssertEqual(evaluate(current, baby: baby, history: greenTransition).first?.rule, .black)

        let reverseTime = [green, event(.init(color: .black), offset: -1800)]
        let withoutTransition = StoolObservationEngine.history(for: current, events: reverseTime)
        XCTAssertFalse(withoutTransition.hasColorTransition)
        XCTAssertEqual(evaluate(current, baby: baby, history: withoutTransition).first?.rule, .possibleMeconium)

        let backdated = event(mucus, offset: -5400, id: current.id)
        let earlierHistory = StoolObservationEngine.history(for: backdated, events: events)
        XCTAssertEqual(evaluate(backdated, history: earlierHistory).map(\.rule), [.mucus])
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
        XCTAssertEqual(evaluate(current, baby: baby, history: noRepeat).map(\.rule), [.wateryStool])
        XCTAssertEqual(evaluate(current, history: history).map(\.rule), [.wateryStool])
        XCTAssertEqual(evaluate(current, baby: baby, history: history).map(\.rule), [.repeatedWateryStoolUnderOneMonth])
        XCTAssertTrue(StoolObservationEngine.needsHistory(for: current, baby: baby, calendar: calendar))
        let advice = evaluate(current, baby: baby, history: history).first?.message
        XCTAssertTrue(advice?.contains("уже отмечали водянистый стул") == true)
        XCTAssertTrue(advice?.contains("сразу обратитесь к врачу") == true)
        baby.birthDay = CivilDay(date: origin.addingTimeInterval(-32 * 86400), timeZone: .gmt)
        XCTAssertEqual(evaluate(current, baby: baby, history: history).map(\.rule), [.wateryStool])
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
    ) -> [StoolObservation] {
        StoolObservationEngine.evaluate(
            event: event,
            baby: baby,
            history: history,
            now: now ?? origin,
            calendar: calendar
        )
    }
}

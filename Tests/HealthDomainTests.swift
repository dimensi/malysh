import CryptoKit
import Foundation
@testable import Malysh
import XCTest

final class HealthDomainTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!

    // HE-D: unknown and disabled optional courses never generate bookings or remove actual history.
    func testOptionalCoursesStayOutOfDefaultPlanAndKeepHistoricalFact() throws {
        let child = baby(2024, 1, 1)
        let birthday = day(2024, 1, 1)
        let today = date(2024, 3, 1)
        let standard = try XCTUnwrap(HealthSchedule.russian)
        let historical = HealthRecord(babyID: child.id, body: .fact(HealthFact(
            title: "Ротавирус", kind: .vaccine, day: birthday, vaccine: "Ручная запись"
        )))
        let baseline = HealthProjection(
            baby: child,
            records: [historical],
            now: today,
            timeZone: utc,
            schedule: standard
        )
        let stale = HealthRecord(babyID: child.id, body: .plan(HealthPlanItem(
            key: "optional-vaccine:rotavirus:rota-v-aid:old:1", title: "Старый автоплан",
            kind: .vaccine, recommended: CivilDay(date: today, timeZone: utc)
        )))
        for (owner, direction, enabled) in [
            (child.id, HealthVaccineDirection.rotavirus, false),
            (child.id, HealthVaccineDirection.rotavirus, true),
            (UUID(), HealthVaccineDirection.menB, true),
        ] {
            let record = HealthRecord(
                babyID: owner, body: .vaccinationCourse(HealthVaccinationCourse(direction: direction, enabled: enabled))
            )
            let projected = HealthProjection(
                baby: child, records: [historical, record, stale], now: today, timeZone: utc, schedule: standard
            )
            XCTAssertEqual(projected.planItems, baseline.planItems)
            XCTAssertEqual(projected.facts, [historical])
            XCTAssertEqual(projected.attention, baseline.attention)
        }
    }

    // HE-D: catch shifted civil dates, crowded infant plans, and missing next stages in sparse plans.
    func testRussianCalendarUsesConfirmedCivilBirthDay() throws {
        let birth = baby(2024, 1, 31)
        let now = date(2024, 7, 1)
        let schedule = try XCTUnwrap(HealthSchedule.russian)
        let west = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let east = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        let first = HealthProjection(baby: birth, records: [], now: now, timeZone: west, schedule: schedule)
        let second = HealthProjection(baby: birth, records: [], now: now, timeZone: east, schedule: schedule)
        XCTAssertEqual(first.planItems, second.planItems)
        XCTAssertEqual(Set(first.planItems.map(\.key)).count, first.planItems.count)
        XCTAssertEqual(first.planItems.first { $0.key == "doctor-pediatrician-1m" }?.recommended, day(2024, 2, 29))
        let estimated = try XCTUnwrap(first.planItems.first { $0.key == "vaccine-dtp-d2" })
        XCTAssertEqual(estimated.recommended, day(2024, 6, 15))
        XCTAssertEqual(estimated.approximate, true)

        let boundary = date(2024, 7, 31)
        let boundaryWest = HealthProjection(baby: birth, records: [], now: boundary, timeZone: west, schedule: schedule)
        let boundaryEast = HealthProjection(baby: birth, records: [], now: boundary, timeZone: east, schedule: schedule)
        XCTAssertFalse(boundaryWest.visiblePlanItems.contains { $0.key == "doctor-pediatrician-9m" })
        XCTAssertTrue(boundaryEast.visiblePlanItems.contains { $0.key == "doctor-pediatrician-9m" })

        let fullSetting = HealthRecord(babyID: birth.id, body: .calendar("RU-all"))
        let full = HealthProjection(baby: birth, records: [fullSetting], now: now, timeZone: west, schedule: schedule)
        XCTAssertEqual(first.scheduleSources, full.scheduleSources)
        XCTAssertTrue(first.planItems.contains { $0.key == "doctor-pediatrician-36m" })
        XCTAssertFalse(first.planItems.contains { $0.key == "doctor-pediatrician-48m" })
        XCTAssertTrue(full.planItems.contains { $0.key == "doctor-pediatrician-48m" })
        XCTAssertTrue(full.planItems.contains { $0.key == "doctor-pediatrician-204m" })
        XCTAssertEqual(full.visiblePlanItems, full.planItems)

        let infant = HealthProjection(
            baby: birth, records: [], now: date(2024, 2, 10), timeZone: utc, schedule: schedule
        )
        let visibleInfantKeys = Set(infant.visiblePlanItems.map(\.key))
        XCTAssertTrue(visibleInfantKeys.isSuperset(of: [
            "doctor-pediatrician-0m", "doctor-pediatrician-1m", "doctor-pediatrician-3m",
        ]))
        XCTAssertFalse(visibleInfantKeys.contains("doctor-pediatrician-4m"))
        XCTAssertFalse(visibleInfantKeys.contains("doctor-pediatrician-12m"))
        XCTAssertTrue(infant.planItems.contains { $0.key == "doctor-pediatrician-12m" })

        let saved = try XCTUnwrap(infant.planItems.first { $0.key == "doctor-pediatrician-12m" })
        let linked = try XCTUnwrap(infant.planItems.first { $0.key == "doctor-pediatrician-36m" })
        let recorded = try XCTUnwrap(infant.planItems.first { $0.key == "doctor-pediatrician-24m" })
        let visit = HealthRecord(babyID: birth.id, body: .visit(.init(title: "Осмотр", start: now, items: [linked])))
        let fact = HealthRecord(
            babyID: birth.id,
            body: .fact(.init(title: "Осмотр", kind: .doctor, day: day(2024, 2, 10), items: [recorded]))
        )
        let retained = HealthProjection(
            baby: birth, records: [.init(babyID: birth.id, body: .plan(saved)), visit, fact],
            now: date(2024, 2, 10), timeZone: utc, schedule: schedule
        )
        XCTAssertTrue(retained.visiblePlanItems.contains(saved))
        XCTAssertTrue(retained.visiblePlanItems.contains(linked))
        XCTAssertTrue(retained.visiblePlanItems.contains(recorded))

        let sparseJSON = """
        {"schemaVersion":1,"country":"RU","sources":[],"items":[
            {"key":"risk","title":"Risk","kind":"exam","source":"test","age":"6m","months":6,"condition":"At risk"},
            {"key":"doctor","title":"Doctor","kind":"doctor","source":"test","age":"9m","months":9},
            {"key":"exam","title":"Exam","kind":"exam","source":"test","age":"9m","months":9},
            {"key":"vaccine","title":"Vaccine","kind":"vaccine","source":"test","age":"12m","months":12}
        ]}
        """
        let sparseSchedule = try JSONDecoder().decode(HealthSchedule.self, from: Data(sparseJSON.utf8))
        let sparse = HealthProjection(
            baby: birth, records: [], now: date(2024, 2, 10), timeZone: utc, schedule: sparseSchedule
        )
        XCTAssertEqual(sparse.visiblePlanItems.map(\.key), ["doctor", "exam"])

        let leapChild = baby(2024, 2, 29)
        let leapPlan = schedule.plan(for: leapChild, today: day(2025, 3, 1))
        XCTAssertEqual(leapPlan.first { $0.key == "doctor-pediatrician-12m" }?.recommended, day(2025, 2, 28))
        let beforeBirthday = HealthProjection(
            baby: leapChild, records: [], now: date(2027, 2, 27), timeZone: utc, schedule: schedule
        )
        XCTAssertFalse(beforeBirthday.planItems.contains { $0.key == "doctor-pediatrician-48m" })
        let birthday = HealthProjection(
            baby: leapChild, records: [], now: date(2027, 2, 28), timeZone: utc, schedule: schedule
        )
        XCTAssertEqual(birthday.planItems.first { $0.key == "doctor-pediatrician-48m" }?.recommended, day(2028, 2, 29))
        XCTAssertFalse(birthday.planItems.contains { $0.key == "doctor-pediatrician-60m" })

        let pastCatalog = date(2042, 3, 1)
        let limitedOlder = HealthProjection(
            baby: birth,
            records: [],
            now: pastCatalog,
            timeZone: utc,
            schedule: schedule
        )
        let fullOlder = HealthProjection(
            baby: birth, records: [fullSetting], now: pastCatalog, timeZone: utc, schedule: schedule
        )
        XCTAssertEqual(limitedOlder.planItems, fullOlder.planItems)

        var unconfirmed = birth
        unconfirmed.birthDateConfirmed = false
        XCTAssertTrue(HealthProjection(baby: unconfirmed, records: [], now: now, schedule: schedule).planItems.isEmpty)
        unconfirmed.birthDateConfirmed = true
        unconfirmed.birthDay = nil
        XCTAssertTrue(HealthProjection(baby: unconfirmed, records: [], now: now, schedule: schedule).planItems.isEmpty)
    }

    // HE-D: a catalog update must not discard a parent's override or their individual plan.
    @MainActor
    func testScheduleUpdateKeepsOverrideByKeyAndIndividualPlan() async throws {
        let original = try fixtureSchedule(version: "v1", routineMonths: 36)
        let updated = try fixtureSchedule(version: "v2", routineMonths: 37)
        let child = baby(2024, 1, 31)
        let now = date(2024, 4, 1)
        let before = HealthProjection(baby: child, records: [], now: now, timeZone: utc, schedule: original)
        var override = try XCTUnwrap(before.planItems.first { $0.key == "routine" })
        XCTAssertEqual(override.recommended, day(2027, 1, 31))
        XCTAssertEqual(override.recommendedUntil, day(2027, 3, 31))
        override.disposition = .deferred
        override.recommended = day(2024, 4, 12)
        let individual = HealthPlanItem(key: "individual", title: "Личный план", kind: .exam)
        let records = [override, individual].map { HealthRecord(babyID: child.id, body: .plan($0)) }

        let newDefaults = HealthProjection(baby: child, records: [], now: now, timeZone: utc, schedule: updated)
        XCTAssertFalse(newDefaults.planItems.contains { $0.key == "routine" })
        let merged = HealthProjection(baby: child, records: records, now: now, timeZone: utc, schedule: updated)
        XCTAssertEqual(merged.scheduleSources.map(\.version), ["v2"])
        XCTAssertEqual(merged.planItems.filter { $0.key == "routine" }, [override])
        XCTAssertEqual(merged.legacyCalendarKeys, ["routine"])
        XCTAssertTrue(merged.planItems.contains(individual))
        XCTAssertTrue(merged.visiblePlanItems.contains(individual))

        let noRU = HealthRecord(babyID: child.id, body: .calendar("off"))
        let individualOnly = HealthProjection(baby: child, records: records + [noRU], now: now, schedule: updated)
        XCTAssertEqual(Set(individualOnly.planItems.map(\.key)), ["routine", "individual"])
        XCTAssertEqual(individualOnly.visiblePlanItems, individualOnly.planItems)
        let virtual = try XCTUnwrap(before.linkablePlanItems.first { $0.key == "routine" })
        let calendarOff = HealthProjection(baby: child, records: [noRU], now: now, timeZone: utc, schedule: original)
        XCTAssertFalse(before.hasUnavailableNewPlanLinks([virtual], existing: []))
        XCTAssertTrue(calendarOff.hasUnavailableNewPlanLinks([virtual], existing: []))
        XCTAssertFalse(calendarOff.hasUnavailableNewPlanLinks([virtual], existing: [virtual]))
        XCTAssertFalse(calendarOff.hasUnavailableNewPlanLinks([virtual], existing: [], contextual: [virtual]))
        XCTAssertFalse(individualOnly.hasUnavailableNewPlanLinks([individual], existing: []))
        var reference = virtual
        reference.annual = true
        XCTAssertFalse(calendarOff.hasUnavailableNewPlanLinks([reference], existing: []))
        var optional = virtual
        optional.vaccineDose = HealthVaccineDose(direction: .acwy, productID: "product", schemeID: "manual",
                                                 ordinal: 1, rulesVersion: 1)
        XCTAssertFalse(calendarOff.hasUnavailableNewPlanLinks([optional], existing: []))
        optional.vaccineDose = nil
        optional.key = "optional-vaccine:legacy"
        XCTAssertFalse(calendarOff.hasUnavailableNewPlanLinks([optional], existing: []))
        XCTAssertFalse(calendarOff.hasUnavailableNewPlanLinks([], existing: []))
        let store = HealthStore(inMemory: true)
        store.bind(babyID: child.id, scope: "local")
        await store.waitForLoad()
        try await store.create([noRU], epoch: store.epoch)
        let newFact = HealthRecord(babyID: child.id, body: .fact(.init(
            title: "Осмотр", kind: .exam, day: day(2024, 4, 1), items: [virtual]
        )))
        let zone = utc
        do {
            try await store.commit(creating: [newFact], updating: [], epoch: store.epoch) {
                let fresh = HealthProjection(baby: child, records: store.records, now: now,
                                             timeZone: zone, schedule: original)
                return !fresh.hasUnavailableNewPlanLinks([virtual], existing: [])
            }
            XCTFail("A disabled calendar item must not be newly linked")
        } catch let error as HealthStorageError {
            XCTAssertEqual(error, .conflict)
        }
        XCTAssertEqual(store.records.map(\.id), [noRU.id])

        let fullSetting = HealthRecord(babyID: child.id, body: .calendar("RU-all"))
        let full = HealthProjection(baby: child, records: [fullSetting], now: now, timeZone: utc, schedule: updated)
        let older = try XCTUnwrap(full.planItem(for: "routine"))
        XCTAssertEqual(older.recommended, day(2027, 2, 28))
        let visit = HealthRecord(babyID: child.id, body: .visit(.init(title: "Осмотр", start: now, items: [older])))
        let limited = HealthProjection(baby: child, records: [visit], now: now, timeZone: utc, schedule: updated)
        XCTAssertEqual(limited.planItem(for: older.key), older)
        XCTAssertFalse(limited.planItems.contains(older))
    }

    // HE-D: an older child gets no infant backlog, and reference dates do not trigger booking prompts.
    func testClinicalGuardsKeepPastAndUncertainItemsOutOfAttention() throws {
        let schedule = try fixtureSchedule(version: "v1", routineMonths: 4)
        let child = baby(2024, 1, 31)
        let current = HealthProjection(
            baby: child, records: [], now: date(2024, 5, 30), timeZone: utc, schedule: schedule
        )
        XCTAssertEqual(Set(current.planItems.map(\.key)), ["routine", "estimate", "conditional"])
        let prior = try XCTUnwrap(current.planItems.first { $0.key == "routine" })
        XCTAssertEqual(current.attention, [.booking(prior)])
        XCTAssertTrue(current.completedKeys.isEmpty)

        let savedPrior = HealthRecord(babyID: child.id, body: .plan(prior))
        let older = HealthProjection(
            baby: child, records: [savedPrior], now: date(2030, 2, 1), timeZone: utc, schedule: schedule
        )
        XCTAssertTrue(older.planItems.contains(prior))
        XCTAssertTrue(older.completedKeys.isEmpty)
        XCTAssertTrue(older.attention.isEmpty)
        XCTAssertNil(older.today)

        let newbornNow = date(2024, 2, 1)
        let newborn = HealthProjection(baby: child, records: [], now: newbornNow, timeZone: utc)
        var checkup = try XCTUnwrap(newborn.planItem(for: "doctor-pediatrician-0m"))
        XCTAssertEqual(checkup.recommended, day(2024, 1, 31))
        XCTAssertEqual(checkup.recommendedUntil, day(2024, 2, 27))
        XCTAssertTrue(newborn.visiblePlanItems.contains(checkup))
        XCTAssertFalse(newborn.attention.contains(.booking(checkup)))

        let keyHash = SHA256.hash(data: Data(checkup.key.utf8)).description
        let oldDeadline = "\(HealthReminderNotification.prefix)\(child.id.uuidString).deadline.\(keyHash).2024-1-31"
        let preferences = HealthReminderPreferences(
            enabled: true, booking: true, bookingDays: 1, deadline: true,
            dayBefore: false, hourBefore: false, afterVisit: false
        )
        let automatic = HealthReminderService.changes(
            for: .init(baby: child, records: [], preferences: preferences, timeZone: utc),
            authorized: true, pending: [oldDeadline], delivered: [], now: newbornNow
        )
        XCTAssertEqual(automatic.removePending, [oldDeadline])
        XCTAssertFalse(automatic.add.contains { $0.identifier.contains(keyHash) })

        checkup.disposition = .deferred
        checkup.recommended = day(2024, 2, 15)
        checkup.recommendedUntil = nil
        let records = [HealthRecord(babyID: child.id, body: .plan(checkup))]
        let moved = HealthProjection(baby: child, records: records, now: newbornNow, timeZone: utc)
        XCTAssertTrue(moved.attention.contains(.booking(checkup)))
        let manual = HealthReminderService.changes(
            for: .init(baby: child, records: records, preferences: preferences, timeZone: utc),
            authorized: true, pending: [], delivered: [], now: newbornNow
        )
        XCTAssertEqual(manual.add.filter { $0.identifier.contains(keyHash) }.count, 2)
    }

    /// HE-D / HE-T: a year-wide checkup stays in the plan but appears in Today only near its reference date.
    func testYearlyCheckupKeepsCalendarWindowButLimitsAttention() throws {
        let schedule = try recurringSchedule()
        let child = baby(2024, 7, 16)
        let birthday = HealthProjection(
            baby: child, records: [], now: date(2026, 7, 16), timeZone: utc, schedule: schedule
        )
        let item = try XCTUnwrap(birthday.planItems.first { $0.key == "checkup-2y" })
        XCTAssertEqual(item.recommended, day(2026, 7, 16))
        XCTAssertEqual(item.recommendedUntil, day(2026, 12, 31))
        XCTAssertEqual(item.yearWindow, true)
        XCTAssertEqual(item.guidance, "Reference, not a deadline")
        XCTAssertEqual(birthday.today, .booking(item))

        let previousYear = HealthProjection(
            baby: child, records: [], now: date(2025, 12, 31), timeZone: utc, schedule: schedule
        )
        XCTAssertNil(previousYear.today)
        let january = HealthProjection(
            baby: child, records: [], now: date(2026, 1, 1), timeZone: utc, schedule: schedule
        )
        XCTAssertTrue(january.planItems.contains(item))
        XCTAssertNil(january.today)
        let nearBirthday = HealthProjection(
            baby: child, records: [], now: date(2026, 6, 16), timeZone: utc, schedule: schedule
        )
        XCTAssertEqual(nearBirthday.today, .booking(item))
        let afterBirthday = HealthProjection(
            baby: child, records: [], now: date(2026, 12, 31), timeZone: utc, schedule: schedule
        )
        XCTAssertEqual(afterBirthday.today, .booking(item))
        let nextYear = HealthProjection(
            baby: child, records: [], now: date(2027, 1, 1), timeZone: utc, schedule: schedule
        )
        XCTAssertTrue(nextYear.planItems.contains(item))
        XCTAssertNil(nextYear.today)
    }

    // HE-D: postponing with no new date must not bring the original recommendation back into Today.
    func testOnlyExplicitNewDeferralDateEntersAttention() throws {
        let child = baby(2024, 1, 31)
        let now = date(2024, 5, 25)
        let schedule = try fixtureSchedule(version: "v1", routineMonths: 4)
        let original = HealthProjection(baby: child, records: [], now: now, timeZone: utc, schedule: schedule)
        var item = try XCTUnwrap(original.planItems.first { $0.key == "routine" })
        item.disposition = .deferred
        var override = HealthRecord(babyID: child.id, body: .plan(item))
        let unchanged = HealthProjection(baby: child, records: [override], now: now, timeZone: utc, schedule: schedule)
        XCTAssertNil(unchanged.today)

        item.recommended = day(2024, 6, 10)
        override.body = .plan(item)
        let moved = HealthProjection(baby: child, records: [override], now: now, timeZone: utc, schedule: schedule)
        XCTAssertEqual(moved.today, .booking(item))
    }

    /// HE-D / HE-V: flu is one reference without a completion state, even across a year boundary.
    func testSeasonalFluHasStableReferenceAndIndependentHistory() throws {
        let schedule = try recurringSchedule()
        let child = baby(2026, 6, 30)
        let tooYoung = HealthProjection(
            baby: child, records: [], now: date(2026, 12, 29), timeZone: utc, schedule: schedule
        )
        XCTAssertFalse(tooYoung.planItems.contains { $0.annual == true })
        let eligible = HealthProjection(
            baby: child, records: [], now: date(2026, 12, 30), timeZone: utc, schedule: schedule
        )
        let flu = try XCTUnwrap(eligible.planItems.first { $0.annual == true })
        XCTAssertEqual(flu.key, "flu")
        XCTAssertNil(flu.recommended)
        XCTAssertNil(flu.recommendedUntil)
        XCTAssertNil(eligible.today)

        var legacyFlu = flu
        legacyFlu.key = "flu-2026"
        XCTAssertEqual(legacyFlu.referenceKey, flu.referenceKey)
        let decemberFact = HealthRecord(babyID: child.id, body: .fact(.init(
            title: "Грипп", kind: .vaccine, day: day(2026, 12, 31), items: [legacyFlu]
        )))
        let now = date(2027, 1, 1)
        let west = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let december = HealthProjection(
            baby: child, records: [decemberFact], now: now, timeZone: west, schedule: schedule
        )
        let manual = HealthPlanItem(key: "manual-flu", title: "Личный пункт", kind: .vaccine)
        let manualPlan = HealthRecord(babyID: child.id, body: .plan(manual))
        let januaryFact = HealthRecord(babyID: child.id, body: .fact(.init(
            title: "Грипп", kind: .vaccine, day: day(2027, 1, 1), items: [flu, manual]
        )))
        let anotherFact = HealthRecord(babyID: child.id, body: .fact(.init(
            title: "Грипп", kind: .vaccine, day: day(2027, 1, 2), items: [flu]
        )))
        let january = HealthProjection(
            baby: child, records: [decemberFact, januaryFact, anotherFact, manualPlan],
            now: date(2027, 1, 2), timeZone: utc, schedule: schedule
        )
        XCTAssertEqual(december.planItems.filter { $0.annual == true }, [flu])
        XCTAssertEqual(january.planItems.filter { $0.annual == true }, [flu])
        XCTAssertEqual(january.completedKeys, [manual.key])
        XCTAssertEqual(january.facts, [anotherFact, januaryFact, decemberFact])
        XCTAssertFalse(january.conflict)
        XCTAssertNil(january.today)
    }

    // HE-V: a combined fact completes only the selected items; multiple facts may conflict.
    @MainActor
    func testPartialVisitCompletesSelectedItemsAndDetectsConflictingFacts() async throws {
        let child = baby(2024, 1, 31)
        let now = date(2024, 5, 30)
        let a = HealthPlanItem(key: "a", title: "Компонент А", kind: .vaccine)
        let b = HealthPlanItem(key: "b", title: "Компонент Б", kind: .vaccine)
        let c = HealthPlanItem(key: "c", title: "Компонент В", kind: .vaccine)
        let visit = HealthRecord(
            babyID: child.id, body: .visit(.init(title: "Приём", start: now, items: [a, b, c], status: .partial))
        )
        let combo = HealthRecord(babyID: child.id, body: .fact(.init(
            title: "Комбинированная вакцина", kind: .vaccine, day: day(2024, 5, 29), items: [a, b], visitID: visit.id
        )))
        let partial = HealthProjection(baby: child, records: [combo, visit], now: now, schedule: nil)
        XCTAssertEqual(partial.facts, [combo])
        XCTAssertEqual(partial.completedItemKeys(for: visit.id), ["a", "b"])
        XCTAssertEqual(partial.completedKeys, ["a", "b"])
        XCTAssertFalse(partial.conflict)
        let route = UUID()
        XCTAssertEqual(
            HealthDraftContext.fact(kind: .vaccine, recordID: nil, items: [a], visitID: route, manualDose: nil),
            HealthDraftContext.fact(kind: .vaccine, recordID: nil, items: [], visitID: route, manualDose: nil)
        )
        XCTAssertNotEqual(
            HealthDraftContext.fact(kind: .vaccine, recordID: nil, items: [a], visitID: route, manualDose: nil),
            HealthDraftContext.fact(kind: .vaccine, recordID: nil, items: [a], visitID: nil, manualDose: nil)
        )
        XCTAssertTrue(partial.hasStaleNewPlanLinks([a, c], existing: []))
        XCTAssertFalse(partial.hasStaleNewPlanLinks([c], existing: []))
        XCTAssertFalse(partial.hasUnavailableNewPlanLinks([c], existing: [], contextual: [c]))
        XCTAssertFalse(partial.hasStaleNewPlanLinks([a], existing: [a]))
        XCTAssertFalse(partial.hasStaleNewPlanLinks([a], existing: [], excluding: combo.id))
        var reference = a
        reference.annual = true
        XCTAssertFalse(partial.hasStaleNewPlanLinks([reference], existing: []))
        var optional = a
        optional.vaccineDose = HealthVaccineDose(direction: .acwy, productID: "product", schemeID: "course",
                                                 ordinal: 1, rulesVersion: 1)
        XCTAssertFalse(partial.hasStaleNewPlanLinks([optional], existing: []))
        let fromVisit = HealthDraftContext.fact(
            kind: .vaccine,
            recordID: nil,
            items: [],
            visitID: route,
            manualDose: nil
        )
        XCTAssertNotEqual(fromVisit, HealthDraftContext.fact(
            kind: .vaccine, recordID: nil, items: [], visitID: nil, manualDose: optional.vaccineDose
        ))
        XCTAssertNotEqual(fromVisit, HealthDraftContext.fact(
            kind: .vaccine, recordID: combo.id, items: [a], visitID: route, manualDose: nil
        ))
        XCTAssertNotEqual(fromVisit, HealthDraftContext.fact(
            kind: .doctor, recordID: nil, items: [], visitID: route, manualDose: nil
        ))

        let followUp = HealthRecord(babyID: child.id, body: .fact(.init(
            title: "Отдельная запись", kind: .vaccine, day: day(2024, 5, 30), items: [b, c], visitID: visit.id
        )))
        let merged = HealthProjection(baby: child, records: [combo, followUp, visit], now: now, schedule: nil)
        XCTAssertEqual(merged.facts, [followUp, combo])
        XCTAssertEqual(merged.completedItemKeys(for: visit.id), ["a", "b", "c"])
        XCTAssertEqual(merged.conflicts, [combo.id, followUp.id])
        guard case let .visit(completed)? = merged.visits.first?.body else { return XCTFail("Expected visit") }
        XCTAssertEqual(completed.status, .completed)

        var savedCompleted = visit
        savedCompleted.body = .visit(completed)
        let afterDeletion = HealthProjection(baby: child, records: [combo, savedCompleted], now: now, schedule: nil)
        guard case let .visit(restored)? = afterDeletion.visits.first?.body else { return XCTFail("Expected visit") }
        XCTAssertEqual(restored.status, .partial)
        XCTAssertEqual(afterDeletion.visits.first?.revision, savedCompleted.revision)

        let store = HealthStore(inMemory: true)
        store.bind(babyID: child.id, scope: "local")
        await store.waitForLoad()
        try await store.create([combo], epoch: store.epoch)
        let duplicate = HealthRecord(babyID: child.id, body: .fact(.init(
            title: "Другая вакцина", kind: .vaccine, day: day(2024, 5, 30), items: [a]
        )))
        do {
            try await store.commit(creating: [duplicate], updating: [], epoch: store.epoch) {
                let current = HealthProjection(baby: child, records: store.records, now: now, schedule: nil)
                return !current.hasStaleNewPlanLinks([a], existing: [])
            }
            XCTFail("A newly completed plan item must not be committed twice")
        } catch let error as HealthStorageError {
            XCTAssertEqual(error, .conflict)
        }
        XCTAssertEqual(store.records.map(\.id), [combo.id])
    }

    // HE-V: editing the visit or facility must not rewrite the history fact after a round trip.
    func testFactDayAndFacilitySnapshotStayFrozen() throws {
        let child = baby(2024, 1, 31)
        let actual = day(2024, 5, 29)
        let oldFacility = MedicalFacility(name: "Клиника", address: "Первый адрес")
        var facility = HealthRecord(babyID: child.id, body: .facility(oldFacility))
        let snapshot = HealthFacilitySnapshot(id: facility.id, facility: oldFacility)
        var visit = HealthRecord(babyID: child.id, body: .visit(.init(
            title: "Приём", start: date(2024, 5, 28), facility: snapshot, status: .completed, actualDay: actual
        )))
        let fact = HealthRecord(babyID: child.id, body: .fact(.init(
            title: "Приём", kind: .doctor, day: actual, visitID: visit.id, facility: snapshot
        )))
        let newFacility = MedicalFacility(name: "Клиника", address: "Новый адрес")
        facility.body = .facility(newFacility)
        guard case var .visit(editedVisit) = visit.body else { return XCTFail("Expected a visit") }
        editedVisit.start = date(2024, 5, 30)
        editedVisit.facility = .init(id: facility.id, facility: newFacility)
        visit.body = .visit(editedVisit)
        let data = try JSONEncoder().encode([facility, visit, fact])
        let records = try JSONDecoder().decode([HealthRecord].self, from: data)
        let read = HealthProjection(baby: child, records: records, now: date(2024, 6, 1), schedule: nil)
        XCTAssertEqual(read.facts, [fact])
        guard case let .visit(restoredVisit)? = read.visits.first?.body else { return XCTFail("Expected a visit") }
        XCTAssertEqual(restoredVisit.actualDay, actual)
    }

    /// HE-V / HE-T: a moved visit stays actionable, while cancelled, partial and snoozed visits never mask it.
    func testPostVisitSnoozeAndMovedVisitKeepTodayPriority() {
        let child = baby(2024, 1, 31)
        let now = date(2024, 5, 30)
        func visit(_ title: String, offset: TimeInterval, status: HealthVisitStatus = .planned) -> HealthRecord {
            HealthRecord(babyID: child.id, body: .visit(.init(
                title: title, start: now.addingTimeInterval(offset), status: status
            )))
        }
        let move = visit("Перенос", offset: 3600, status: .rescheduled)
        let cancelled = visit("Отмена", offset: -3600, status: .cancelled)
        let partial = visit("Частично", offset: -3600, status: .partial)
        let due = visit("Заполнить результат", offset: -3600)
        var snoozed = due
        snoozed.body = .visit(.init(
            title: "Заполнить результат", start: now.addingTimeInterval(-3600),
            snoozeUntil: now.addingTimeInterval(1800)
        ))
        let upcoming = visit("Позже", offset: 30 * 86400 + 23 * 3600)
        let beyondHorizon = visit("Дальше 30 дней", offset: 31 * 86400)
        let item = HealthPlanItem(key: "book", title: "Записаться", kind: .doctor, recommended: day(2024, 5, 30))
        let booking = HealthRecord(babyID: child.id, body: .plan(item))
        let common = [cancelled, partial, booking, upcoming, beyondHorizon, move]
        let projected = HealthProjection(baby: child, records: common + [due], now: now, timeZone: utc, schedule: nil)
        XCTAssertEqual(projected.attention, [.postVisit(due), .imminent(move), .booking(item), .upcoming(upcoming)])
        XCTAssertEqual(projected.today, .postVisit(due))
        XCTAssertTrue(projected.visits.contains(beyondHorizon))

        let postponed = HealthProjection(
            baby: child,
            records: common + [snoozed],
            now: now,
            timeZone: utc,
            schedule: nil
        )
        XCTAssertEqual(postponed.attention, [.imminent(move), .booking(item), .upcoming(upcoming)])
        let elapsed = HealthProjection(
            baby: child, records: common, now: now.addingTimeInterval(7200), timeZone: utc, schedule: nil
        )
        XCTAssertEqual(elapsed.today, .postVisit(move))
    }

    // HE-V: a short nested visit must not hide a later conflict with the enclosing visit.
    func testOverlappingVisitsKeepEnclosingVisitAndExcludeTouchingBoundary() {
        let child = baby(2024, 1, 31)
        let now = date(2024, 5, 30)
        func visit(offset: Int, duration: Int) -> HealthRecord {
            HealthRecord(babyID: child.id, body: .visit(.init(
                title: "Приём", start: now.addingTimeInterval(Double(offset) * 60), durationMinutes: duration
            )))
        }
        let enclosing = visit(offset: 10, duration: 90)
        let nested = visit(offset: 20, duration: 10)
        let later = visit(offset: 80, duration: 20)
        let touching = visit(offset: 100, duration: 10)
        let projected = HealthProjection(
            baby: child, records: [later, touching, nested, enclosing], now: now, schedule: nil
        )

        XCTAssertEqual(projected.conflicts, [enclosing.id, nested.id, later.id])
    }

    // HE-D: personal changes overlay the live calendar; a note must not freeze dates, and schedule,
    // birth date and calendar-mode changes keep personal fields, manual items and history intact.
    func testPersonalizationOverlaysDynamicCalendarAndSurvivesContextChanges() throws {
        let original = try fixtureSchedule(version: "v1", routineMonths: 36)
        let updated = try fixtureSchedule(version: "v2", routineMonths: 37)
        let child = baby(2024, 1, 31)
        let now = date(2024, 4, 1)
        let defaults = HealthProjection(baby: child, records: [], now: now, timeZone: utc, schedule: original)
        var item = try XCTUnwrap(defaults.planItems.first { $0.key == "routine" })
        XCTAssertEqual(item.recommended, day(2027, 1, 31))

        item.personalization = HealthPlanPersonalization(note: "Спросить врача")
        let noteRecord = HealthRecord(babyID: child.id, body: .plan(item))
        let noted = HealthProjection(baby: child, records: [noteRecord], now: now, timeZone: utc, schedule: original)
        let notedItem = try XCTUnwrap(noted.planItems.first { $0.key == "routine" })
        XCTAssertEqual(notedItem.note, "Спросить врача")
        XCTAssertEqual(notedItem.recommended, day(2027, 1, 31))
        XCTAssertNil(notedItem.personalization)
        XCTAssertEqual(noted.personalizedKeys, ["routine"])
        XCTAssertTrue(noted.legacyCalendarKeys.isEmpty)

        let afterUpdate = HealthProjection(
            baby: child,
            records: [noteRecord],
            now: now,
            timeZone: utc,
            schedule: updated
        )
        let updatedItem = try XCTUnwrap(afterUpdate.planItems.first { $0.key == "routine" })
        XCTAssertEqual(updatedItem.note, "Спросить врача")
        XCTAssertEqual(updatedItem.recommended, day(2027, 2, 28))
        XCTAssertNil(updatedItem.recommendedUntil)

        item.personalization = HealthPlanPersonalization(
            disposition: .deferred, date: day(2024, 4, 20), reason: "Болезнь"
        )
        let deferredRecord = HealthRecord(babyID: child.id, body: .plan(item))
        let deferredProjection = HealthProjection(
            baby: child, records: [deferredRecord], now: now, timeZone: utc, schedule: original
        )
        let deferredItem = try XCTUnwrap(deferredProjection.planItems.first { $0.key == "routine" })
        XCTAssertEqual(deferredItem.disposition, .deferred)
        XCTAssertEqual(deferredItem.reason, "Болезнь")
        XCTAssertEqual(deferredItem.recommended, day(2024, 4, 20))
        XCTAssertNil(deferredItem.recommendedUntil)
        XCTAssertEqual(deferredProjection.explicitlyDeferredKeys, ["routine"])
        XCTAssertEqual(deferredProjection.attention, [.booking(deferredItem)])

        var movedBirth = child
        movedBirth.birthDay = day(2024, 2, 5)
        let reanchored = HealthProjection(
            baby: movedBirth, records: [deferredRecord], now: now, timeZone: utc, schedule: original
        )
        XCTAssertEqual(reanchored.planItems.first { $0.key == "routine" }?.recommended, day(2024, 4, 20))
        XCTAssertEqual(reanchored.calendarBaseline(for: "routine")?.recommended, day(2027, 2, 5))

        item.personalization = HealthPlanPersonalization(disposition: .exempt, reason: "Медотвод")
        let exempt = HealthProjection(
            baby: child, records: [HealthRecord(babyID: child.id, body: .plan(item))],
            now: now, timeZone: utc, schedule: original
        )
        let exemptItem = try XCTUnwrap(exempt.planItems.first { $0.key == "routine" })
        XCTAssertEqual(exemptItem.disposition, .exempt)
        XCTAssertEqual(exemptItem.reason, "Медотвод")
        XCTAssertEqual(exemptItem.recommended, day(2027, 1, 31))
        XCTAssertTrue(exempt.explicitlyDeferredKeys.isEmpty)
        XCTAssertTrue(exempt.attention.isEmpty)

        let off = HealthRecord(babyID: child.id, body: .calendar("off"))
        XCTAssertEqual(HealthProjection(
            baby: child, records: [deferredRecord, off], now: now, timeZone: utc, schedule: original
        ).planItems.filter { $0.key == "routine" }, [deferredItem])
        XCTAssertEqual(HealthProjection(
            baby: child, records: [deferredRecord], now: now, timeZone: utc, schedule: original
        ).planItems.filter { $0.key == "routine" }, [deferredItem])

        let manual = HealthPlanItem(key: "individual", title: "Личный план", kind: .exam)
        let manualRecord = HealthRecord(babyID: child.id, body: .plan(manual))
        let visit = HealthRecord(babyID: child.id, body: .visit(.init(
            title: "Приём", start: now.addingTimeInterval(-3600), items: [manual],
            status: .completed, actualDay: day(2024, 4, 1)
        )))
        let fact = HealthRecord(babyID: child.id, body: .fact(.init(
            title: "Осмотр", kind: .doctor, day: day(2024, 4, 1), items: [manual]
        )))
        let mixed = HealthProjection(
            baby: child, records: [deferredRecord, manualRecord, visit, fact],
            now: now, timeZone: utc, schedule: original
        )
        XCTAssertEqual(mixed.planItems.filter { $0.key == "routine" }.count, 1)
        XCTAssertEqual(mixed.planItems.filter { $0.key == "individual" }.count, 1)
        XCTAssertEqual(mixed.personalizedKeys, ["routine"]) // Manual assignments stay out of personal keys.
        XCTAssertEqual(mixed.facts.count, 1)
        XCTAssertTrue(mixed.visits.contains { $0.id == visit.id })
        XCTAssertEqual(mixed.attention, [.booking(deferredItem)])

        var unconfirmed = child
        unconfirmed.birthDateConfirmed = false
        let hidden = HealthProjection(
            baby: unconfirmed, records: [deferredRecord, manualRecord, visit, fact],
            now: now, timeZone: utc, schedule: original
        )
        XCTAssertEqual(Set(hidden.planItems.map(\.key)), ["individual"])
        XCTAssertEqual(hidden.facts.count, 1)
        XCTAssertTrue(hidden.visits.contains { $0.id == visit.id })
        var withoutBirthDay = child
        withoutBirthDay.birthDay = nil
        XCTAssertEqual(Set(HealthProjection(
            baby: withoutBirthDay, records: [deferredRecord, manualRecord], now: now, timeZone: utc, schedule: original
        ).planItems.map(\.key)), ["individual"])

        let restored = HealthProjection(
            baby: child, records: [deferredRecord, manualRecord], now: now, timeZone: utc, schedule: original
        )
        XCTAssertEqual(restored.planItems.filter { $0.key == "routine" }, [deferredItem])
        XCTAssertTrue(restored.planItems.contains { $0.key == "individual" })
    }

    // HE-D: legacy full copies resolve against the fresh baseline; ambiguous or orphaned copies stay
    // verbatim and are flagged, so a note-only copy never freezes the calendar.
    func testLegacyCopiesOverlayCleanChangesAndPreserveAmbiguousOnes() throws {
        let schedule = try fixtureSchedule(version: "v1", routineMonths: 36)
        let child = baby(2024, 1, 31)
        let now = date(2024, 4, 1)
        let defaults = HealthProjection(baby: child, records: [], now: now, timeZone: utc, schedule: schedule)
        var plain = try XCTUnwrap(defaults.planItems.first { $0.key == "routine" })
        XCTAssertEqual(plain.recommended, day(2027, 1, 31))

        plain.note = "Позвонить в клинику"
        let noteRecord = HealthRecord(babyID: child.id, body: .plan(plain))
        let clean = HealthProjection(baby: child, records: [noteRecord], now: now, timeZone: utc, schedule: schedule)
        let cleanItem = try XCTUnwrap(clean.planItems.first { $0.key == "routine" })
        XCTAssertEqual(cleanItem.note, "Позвонить в клинику")
        XCTAssertEqual(cleanItem.recommended, day(2027, 1, 31))
        XCTAssertEqual(cleanItem.title, "Routine")
        XCTAssertEqual(clean.personalizedKeys, ["routine"])
        XCTAssertTrue(clean.legacyCalendarKeys.isEmpty)
        // Once the schedule moves, the same legacy copy no longer matches the fresh baseline: it is
        // preserved verbatim and flagged instead of silently rewriting or freezing dates.
        let cleanUpdated = try HealthProjection(
            baby: child, records: [noteRecord], now: now, timeZone: utc,
            schedule: fixtureSchedule(version: "v2", routineMonths: 37)
        )
        XCTAssertEqual(cleanUpdated.planItems.filter { $0.key == "routine" }, [plain])
        XCTAssertEqual(cleanUpdated.legacyCalendarKeys, ["routine"])

        var redundantItem = try XCTUnwrap(defaults.planItems.first { $0.key == "routine" })
        let redundantRecord = HealthRecord(babyID: child.id, body: .plan(redundantItem))
        let redundant = HealthProjection(
            baby: child,
            records: [redundantRecord],
            now: now,
            timeZone: utc,
            schedule: schedule
        )
        XCTAssertEqual(redundant.planItems.filter { $0.key == "routine" }.count, 1)
        XCTAssertTrue(redundant.personalizedKeys.isEmpty)
        XCTAssertEqual(redundant.calendarBaseline(for: "routine")?.recommended, day(2027, 1, 31))
        XCTAssertTrue(redundant.visiblePlanItems.contains { $0.key == "routine" })

        redundantItem.title = "Своё название"
        let editedRecord = HealthRecord(babyID: child.id, body: .plan(redundantItem))
        let ambiguous = HealthProjection(
            baby: child,
            records: [editedRecord],
            now: now,
            timeZone: utc,
            schedule: schedule
        )
        XCTAssertEqual(ambiguous.planItems.filter { $0.key == "routine" }, [redundantItem])
        XCTAssertEqual(ambiguous.legacyCalendarKeys, ["routine"])
        XCTAssertTrue(ambiguous.personalizedKeys.contains("routine"))

        var moved = try XCTUnwrap(defaults.planItems.first { $0.key == "routine" })
        moved.disposition = .deferred
        moved.recommended = day(2024, 4, 20)
        let movedRecord = HealthRecord(babyID: child.id, body: .plan(moved))
        let deferral = HealthProjection(
            baby: child,
            records: [movedRecord],
            now: now,
            timeZone: utc,
            schedule: schedule
        )
        XCTAssertEqual(deferral.planItems.filter { $0.key == "routine" }, [moved])
        XCTAssertEqual(deferral.explicitlyDeferredKeys, ["routine"])
        XCTAssertTrue(deferral.attention.contains(.booking(moved)))
        var stalled = moved
        stalled.recommended = day(2027, 1, 31)
        let stalledProjection = HealthProjection(
            baby: child, records: [HealthRecord(babyID: child.id, body: .plan(stalled))],
            now: now, timeZone: utc, schedule: schedule
        )
        XCTAssertEqual(stalledProjection.planItems.first { $0.key == "routine" }?.disposition, .deferred)
        XCTAssertTrue(stalledProjection.explicitlyDeferredKeys.isEmpty)
        XCTAssertTrue(stalledProjection.attention.isEmpty)

        let orphan = try HealthProjection(
            baby: child, records: [noteRecord], now: now, timeZone: utc, schedule: recurringSchedule()
        )
        XCTAssertEqual(orphan.planItems.filter { $0.key == "routine" }, [plain])
        XCTAssertTrue(orphan.legacyCalendarKeys.contains("routine"))
    }

    /// HE-D / HE-V: payloads without the new fields keep decoding; legacy dose stays untouched.
    func testCodableBackwardCompatibilityForPersonalizationAndVaccineDetails() throws {
        let decoder = JSONDecoder()
        let oldFactJSON = """
        {"title":"Корь","kind":"vaccine","day":{"year":2024,"month":5,"day":29},
         "items":[],"infections":[],"dose":"Первая"}
        """
        let oldFact = try decoder.decode(HealthFact.self, from: Data(oldFactJSON.utf8))
        XCTAssertEqual(oldFact.dose, "Первая")
        XCTAssertNil(oldFact.vaccinationStage)
        XCTAssertNil(oldFact.administeredDose)
        XCTAssertNil(oldFact.doseUnit)

        var fact = HealthFact(title: "Корь", kind: .vaccine, day: day(2024, 5, 29), dose: "Первая")
        fact.vaccinationStage = "Первая"
        fact.administeredDose = "0,5"
        fact.doseUnit = "мл"
        XCTAssertEqual(try decoder.decode(HealthFact.self, from: JSONEncoder().encode(fact)), fact)

        let oldItemJSON = """
        {"key":"routine","title":"Routine","kind":"doctor","disposition":"normal","infections":[]}
        """
        let oldItem = try decoder.decode(HealthPlanItem.self, from: Data(oldItemJSON.utf8))
        XCTAssertEqual(oldItem.key, "routine")
        XCTAssertNil(oldItem.personalization)

        var item = HealthPlanItem(key: "routine", title: "Routine", kind: .doctor)
        item.personalization = HealthPlanPersonalization(
            disposition: .deferred, date: day(2024, 6, 10), reason: "Причина", note: "Заметка"
        )
        XCTAssertEqual(try decoder.decode(HealthPlanItem.self, from: JSONEncoder().encode(item)), item)
        XCTAssertNil(oldItem.exemptionUntil)
        XCTAssertTrue(HealthPlanPersonalization().isEmpty)
        XCTAssertFalse(item.personalization?.isEmpty ?? true)

        let oldPersonalization = try decoder.decode(
            HealthPlanPersonalization.self,
            from: Data(#"{"disposition":"exempt","reason":"Причина"}"#.utf8)
        )
        XCTAssertNil(oldPersonalization.exemptionUntil)
        var exempt = item
        exempt.disposition = .exempt
        exempt.exemptionUntil = day(2025, 1, 15)
        XCTAssertEqual(try decoder.decode(HealthPlanItem.self, from: JSONEncoder().encode(exempt)), exempt)
    }

    // HE-D: medical exemption may end on a date without closing the item or interpreting expiry as permission.
    func testExemptionEndDateOverlaysWithoutAutoCompletion() throws {
        let schedule = try fixtureSchedule(version: "v1", routineMonths: 36)
        let child = baby(2024, 1, 31)
        let now = date(2024, 4, 1)
        let until = day(2027, 6, 30)
        var item = HealthPlanItem(
            key: "routine", title: "Routine", kind: .doctor, source: "test",
            personalization: HealthPlanPersonalization(disposition: .exempt, reason: "Причина", exemptionUntil: until)
        )
        let projection = HealthProjection(
            baby: child, records: [HealthRecord(babyID: child.id, body: .plan(item))],
            now: now, timeZone: utc, schedule: schedule
        )
        let exempt = try XCTUnwrap(projection.planItems.first { $0.key == "routine" })
        XCTAssertEqual(exempt.disposition, .exempt)
        XCTAssertEqual(exempt.exemptionUntil, until)
        XCTAssertEqual(exempt.recommended, day(2027, 1, 31))
        XCTAssertNil(exempt.personalization)
        XCTAssertTrue(projection.attention.isEmpty)
        XCTAssertFalse(HealthExemptionPolicy.isExpired(until, today: day(2027, 6, 30)))
        XCTAssertTrue(HealthExemptionPolicy.isExpired(until, today: day(2027, 7, 1)))
        XCTAssertEqual(HealthExemptionPolicy.defaultEnd(from: day(2026, 12, 20)), day(2027, 1, 20))

        item.personalization = HealthPlanPersonalization(disposition: .exempt, reason: "Причина")
        let indefinite = HealthProjection(
            baby: child, records: [HealthRecord(babyID: child.id, body: .plan(item))],
            now: now, timeZone: utc, schedule: schedule
        )
        let legacy = try XCTUnwrap(indefinite.planItems.first { $0.key == "routine" })
        XCTAssertNil(legacy.exemptionUntil)
        XCTAssertEqual(legacy.disposition, .exempt)

        var invalidDay = day(2027, 1, 1)
        invalidDay.month = 13
        var invalid = HealthPlanPersonalization(disposition: .exempt, exemptionUntil: invalidDay)
        invalid.reason = "Причина"
        let invalidItem = HealthPlanItem(
            key: "routine", title: "Routine", kind: .doctor, source: "test", personalization: invalid
        )
        XCTAssertFalse(HealthBackupValidation.isValid(HealthRecord(babyID: child.id, body: .plan(invalidItem))))
    }

    // HE-V: a standalone vaccination title follows automatic choices, while a user title stays intact.
    func testVaccinationTitlePolicySyncsAutomaticValuesAndPreservesUserTitles() throws {
        let tb = HealthPlanItem(key: "tb", title: "Вакцинация против туберкулёза", kind: .vaccine,
                                infections: ["Туберкулёз"])
        XCTAssertEqual(
            HealthFactTitlePolicy.automaticTitle(kind: .vaccine, items: [], infections: [], vaccine: "Пентаксим"),
            "Прививка: Пентаксим"
        )
        XCTAssertEqual(
            HealthFactTitlePolicy.automaticTitle(kind: .vaccine, items: [tb], infections: ["Туберкулёз"], vaccine: nil),
            "Туберкулёз"
        )
        var drugFact = HealthFact(title: "Прививка: Пентаксим", kind: .vaccine, day: day(2024, 5, 1),
                                  vaccine: "Пентаксим")
        XCTAssertTrue(HealthFactTitlePolicy.isAutomatic(drugFact))
        drugFact.title = "Моя прививка"
        XCTAssertFalse(HealthFactTitlePolicy.isAutomatic(drugFact))

        let legacyLinked = HealthFact(title: "Вакцинация против туберкулёза", kind: .vaccine, day: day(2024, 5, 1),
                                      items: [tb], infections: ["Туберкулёз"])
        XCTAssertTrue(HealthFactTitlePolicy.isAutomatic(legacyLinked))
        let changed = HealthFact(title: "Другое название", kind: .vaccine, day: day(2024, 5, 1), items: [tb])
        XCTAssertFalse(HealthFactTitlePolicy.isAutomatic(changed))

        // A user title equal to the drug name stays manual when the mode is stored explicitly,
        // while legacy records without the flag keep the heuristic resolution.
        let userTitle = HealthFact(title: "Пентаксим", kind: .vaccine, day: day(2024, 5, 1),
                                   vaccine: "Пентаксим", titleIsAutomatic: false)
        XCTAssertFalse(HealthFactTitlePolicy.isAutomatic(userTitle))
        let roundtrip = try JSONDecoder().decode(HealthFact.self, from: JSONEncoder().encode(userTitle))
        XCTAssertEqual(roundtrip.titleIsAutomatic, false)
        XCTAssertFalse(HealthFactTitlePolicy.isAutomatic(roundtrip))
        var legacySameName = HealthFact(title: "Пентаксим", kind: .vaccine, day: day(2024, 5, 1), vaccine: "Пентаксим")
        XCTAssertNil(legacySameName.titleIsAutomatic)
        XCTAssertTrue(HealthFactTitlePolicy.isAutomatic(legacySameName))
        legacySameName.titleIsAutomatic = true
        XCTAssertTrue(HealthFactTitlePolicy.isAutomatic(legacySameName))
    }

    func testVisitPlanSelectionPreservesLegacyManualTitle() throws {
        let linked = try XCTUnwrap(HealthLocalization.scheduleItems.first)
        let legacy = MedicalVisit(title: linked.title, start: Date(), items: [linked])
        let unlinked = HealthVisitEditor.applyingPlanSelection([], to: legacy)
        XCTAssertEqual(unlinked.title, linked.title)
        XCTAssertNil(unlinked.titleIsAutomatic)
        XCTAssertTrue(unlinked.items.isEmpty)

        var automatic = legacy
        automatic.titleIsAutomatic = true
        let automaticUnlinked = HealthVisitEditor.applyingPlanSelection([], to: automatic)
        XCTAssertEqual(automaticUnlinked.title, "Визит")
        XCTAssertEqual(automaticUnlinked.titleIsAutomatic, true)

        let selected = HealthVisitEditor.applyingPlanSelection(
            [linked], to: MedicalVisit(title: "", start: Date())
        )
        XCTAssertEqual(selected.title, linked.title)
        XCTAssertEqual(selected.titleIsAutomatic, linked.title != "Визит")
    }

    // HE-V: new visits default to daytime slots; historical visits inherit their civil day's noon.
    func testVisitStartDefaultsRespectDaytimeAndCivilDays() throws {
        func stamp(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int,
                   zone: TimeZone? = nil) -> Date
        {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone ?? TimeZone(identifier: "UTC") ?? .current
            return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                      hour: hour, minute: minute)) ?? Date.distantPast
        }
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertEqual(HealthVisitEditor.defaultStart(for: [], now: stamp(2026, 12, 20, 3, 51), timeZone: utc),
                       stamp(2026, 12, 20, 9, 0))
        XCTAssertEqual(HealthVisitEditor.defaultStart(for: [], now: stamp(2026, 12, 20, 7, 45), timeZone: utc),
                       stamp(2026, 12, 20, 9, 0))
        XCTAssertEqual(HealthVisitEditor.defaultStart(for: [], now: stamp(2026, 12, 20, 8, 40), timeZone: utc),
                       stamp(2026, 12, 20, 9, 0))
        XCTAssertEqual(HealthVisitEditor.defaultStart(for: [], now: stamp(2026, 12, 20, 14, 10), timeZone: utc),
                       stamp(2026, 12, 20, 14, 30))
        XCTAssertEqual(HealthVisitEditor.defaultStart(for: [], now: stamp(2026, 12, 20, 20, 15), timeZone: utc),
                       stamp(2026, 12, 21, 9, 0))
        let future = HealthPlanItem(key: "future", title: "Прививка", kind: .vaccine, recommended: day(2026, 12, 25))
        XCTAssertEqual(HealthVisitEditor.defaultStart(for: [future], now: stamp(2026, 12, 20, 14, 10), timeZone: utc),
                       stamp(2026, 12, 25, 10, 0))

        XCTAssertEqual(
            HealthPastVisitDraft.start(for: day(2026, 12, 8), now: stamp(2026, 12, 20, 0, 0), timeZone: utc),
            stamp(2026, 12, 8, 12, 0)
        )
        XCTAssertEqual(
            HealthPastVisitDraft.start(for: day(2026, 12, 20), now: stamp(2026, 12, 20, 3, 51), timeZone: utc),
            stamp(2026, 12, 20, 3, 51)
        )
        XCTAssertEqual(
            HealthPastVisitDraft.start(for: day(2026, 12, 20), now: stamp(2026, 12, 20, 0, 0), timeZone: utc),
            stamp(2026, 12, 20, 0, 0)
        )
        let yekat = try XCTUnwrap(TimeZone(identifier: "Asia/Yekaterinburg"))
        XCTAssertEqual(HealthVisitEditor.defaultStart(for: [], now: stamp(2026, 12, 21, 4, 30, zone: yekat),
                                                      timeZone: yekat),
                       stamp(2026, 12, 21, 9, 0, zone: yekat))
    }

    // HE-V: a draft staged against a stored record stays an update when the record vanishes,
    // so the whole package fails on the missing row instead of resurrecting a deleted fact.
    func testOutcomeDraftSavePlanKeepsVanishedUpdateIntent() {
        let child = baby(2024, 1, 31)
        func fact(_ id: UUID, title: String) -> HealthRecord {
            HealthRecord(id: id, babyID: child.id, body: .fact(HealthFact(
                title: title, kind: .vaccine, day: day(2026, 12, 20)
            )))
        }

        let editedID = UUID()
        let edited = fact(editedID, title: "Изменённая прививка")
        let fresh = fact(UUID(), title: "Новая прививка")
        let vanished = HealthVisitOutcomeEditor.draftSavePlan(
            drafts: [edited, fresh], stagedAsUpdates: [editedID], storedIDs: []
        )
        XCTAssertEqual(vanished.creating.map(\.id), [fresh.id])
        XCTAssertEqual(vanished.updating.map(\.id), [editedID])

        let stored = HealthVisitOutcomeEditor.draftSavePlan(
            drafts: [fresh], stagedAsUpdates: [], storedIDs: [fresh.id]
        )
        XCTAssertTrue(stored.creating.isEmpty)
        XCTAssertEqual(stored.updating.map(\.id), [fresh.id])
    }

    // HE-V: a saved vaccination whose infections mirror its plan items resyncs them when the
    // link changes; diverged custom infections stay manual, and non-linked facts never follow.
    func testSavedFactFollowsPlanInfectionsOnlyWhileMirrored() {
        let tb = HealthPlanItem(key: "tb", title: "Вакцинация против туберкулёза", kind: .vaccine,
                                infections: ["Туберкулёз"])
        let hb = HealthPlanItem(key: "hb", title: "Вакцинация против вирусного гепатита B", kind: .vaccine,
                                infections: ["Вирусный гепатит B"])

        func fact(_ items: [HealthPlanItem], infections: [String], kind: HealthKind = .vaccine) -> HealthFact {
            HealthFact(title: "Запись", kind: kind, day: day(2026, 12, 20), items: items, infections: infections)
        }

        XCTAssertTrue(HealthFactEditor.followsPlanInfections(fact: fact([hb], infections: ["Вирусный гепатит B"])))
        XCTAssertTrue(HealthFactEditor.followsPlanInfections(fact: fact([tb, hb],
                                                                        infections: [
                                                                            "Туберкулёз",
                                                                            "Вирусный гепатит B",
                                                                        ])))
        XCTAssertFalse(HealthFactEditor.followsPlanInfections(fact: fact([hb], infections: ["Туберкулёз"])))
        XCTAssertFalse(HealthFactEditor.followsPlanInfections(fact: fact([hb], infections: [])))
        XCTAssertFalse(HealthFactEditor.followsPlanInfections(fact: fact([], infections: ["Вирусный гепатит B"])))
        XCTAssertFalse(HealthFactEditor.followsPlanInfections(
            fact: fact([hb], infections: ["Вирусный гепатит B"], kind: .exam)
        ))
    }

    // HE-V: the editor of a saved record can offer its own completed item for re-linking before
    // the unlink is saved, while items closed by other records stay hidden.
    func testCompletedKeysExcludeEditingRecord() {
        let child = baby(2024, 1, 31)
        let own = HealthRecord(babyID: child.id, body: .fact(HealthFact(
            title: "Гепатит B", kind: .vaccine, day: day(2026, 12, 20),
            items: [HealthPlanItem(key: "vaccine-hb-d1", title: "Вакцинация против вирусного гепатита B",
                                   kind: .vaccine, infections: ["Вирусный гепатит B"])]
        )))
        let other = HealthRecord(babyID: child.id, body: .fact(HealthFact(
            title: "Туберкулёз", kind: .vaccine, day: day(2026, 12, 19),
            items: [HealthPlanItem(key: "vaccine-tb-d1", title: "Вакцинация против туберкулёза",
                                   kind: .vaccine, infections: ["Туберкулёз"])]
        )))
        let projection = HealthProjection(baby: child, records: [own, other])

        XCTAssertEqual(projection.completedKeys, ["vaccine-hb-d1", "vaccine-tb-d1"])
        XCTAssertEqual(projection.completedKeys(excluding: nil), projection.completedKeys)
        XCTAssertEqual(projection.completedKeys(excluding: own.id), ["vaccine-tb-d1"])
        XCTAssertEqual(projection.completedKeys(excluding: other.id), ["vaccine-hb-d1"])
    }

    // HE-V: linking helpers pick the single occurred visit, keep manual fact fields, and save
    // outcomes without duplicates while vaccines and reference items stay out of the exam flow.
    func testVisitLinkingHelpersAndOutcomeSave() throws {
        let child = baby(2024, 1, 31)
        let now = date(2024, 5, 30)
        let vaccine = HealthPlanItem(key: "v", title: "Прививка", kind: .vaccine)
        let flu = HealthPlanItem(key: "flu-2026", title: "Грипп", kind: .vaccine, annual: true)
        let exam = HealthPlanItem(key: "e", title: "Обследование", kind: .exam)
        let doctorItem = HealthPlanItem(key: "d", title: "Врач", kind: .doctor)
        let facility = HealthFacilitySnapshot(id: UUID(), facility: MedicalFacility(name: "Клиника"))

        func linkedVisit(
            id: UUID = UUID(), offset: TimeInterval, status: HealthVisitStatus, actualDay: CivilDay? = nil
        ) -> HealthRecord {
            HealthRecord(id: id, babyID: child.id, body: .visit(.init(
                title: "Приём", start: now.addingTimeInterval(offset), items: [vaccine, exam],
                status: status, actualDay: actualDay
            )))
        }
        let future = linkedVisit(offset: 7 * 86400, status: .planned)
        let cancelled = linkedVisit(offset: -86400, status: .cancelled)
        let needsPlanning = linkedVisit(offset: -86400, status: .needsPlanning)
        let past = linkedVisit(offset: -3600, status: .planned)
        let awaiting = linkedVisit(offset: -7200, status: .awaiting)
        let confirmed = linkedVisit(offset: 3 * 86400, status: .planned, actualDay: day(2024, 5, 30))
        let many = HealthProjection(
            baby: child, records: [future, cancelled, needsPlanning, past, awaiting, confirmed],
            now: now, timeZone: utc, schedule: nil
        )
        XCTAssertEqual(
            HealthVisitLinking.eligibleVisits(for: vaccine, in: many, now: now).map(\.id),
            [confirmed.id, past.id, awaiting.id]
        )
        XCTAssertNil(HealthVisitLinking.uniqueEligibleVisit(for: vaccine, in: many, now: now))
        let single = HealthProjection(
            baby: child, records: [future, cancelled, needsPlanning, past], now: now, timeZone: utc, schedule: nil
        )
        XCTAssertEqual(HealthVisitLinking.uniqueEligibleVisit(for: vaccine, in: single, now: now)?.id, past.id)

        let actualVisit = HealthRecord(babyID: child.id, body: .visit(.init(
            title: "Приём", start: date(2024, 5, 28), facility: facility,
            status: .completed, actualDay: day(2024, 5, 28)
        )))
        let visitDefaults = try XCTUnwrap(HealthVisitLinking.defaults(for: actualVisit))
        XCTAssertEqual(visitDefaults.day, day(2024, 5, 28))
        XCTAssertEqual(visitDefaults.facility, facility)
        XCTAssertNil(visitDefaults.doctor)

        var lateComponents = DateComponents(year: 2024, month: 5, day: 30, hour: 20)
        lateComponents.timeZone = utc
        let lateStart = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: lateComponents))
        let late = HealthRecord(babyID: child.id, body: .visit(.init(
            title: "Поздний", start: lateStart, timeZoneID: "Asia/Yekaterinburg", items: [exam]
        )))
        XCTAssertEqual(HealthVisitLinking.defaults(for: late)?.day, day(2024, 5, 31))

        var fact = HealthFact(title: "Обследование", kind: .exam, day: day(2024, 5, 1), doctor: "Старый врач")
        HealthVisitLinking.applyVisit(
            visitDefaults,
            to: &fact,
            dateIsManual: false,
            facilityIsManual: true,
            doctorIsManual: false
        )
        XCTAssertEqual(fact.day, day(2024, 5, 28))
        XCTAssertNil(fact.facility)
        XCTAssertNil(fact.doctor) // A nil visit doctor still clears a non-manual value.

        var manualFact = HealthFact(title: "Обследование", kind: .exam, day: day(2024, 5, 1), doctor: "Мой врач")
        HealthVisitLinking.applyVisit(
            visitDefaults,
            to: &manualFact,
            dateIsManual: true,
            facilityIsManual: false,
            doctorIsManual: true
        )
        XCTAssertEqual(manualFact.day, day(2024, 5, 1))
        XCTAssertEqual(manualFact.facility, facility)
        XCTAssertEqual(manualFact.doctor, "Мой врач")

        let outcomeVisit = HealthRecord(babyID: child.id, body: .visit(.init(
            title: "Приём", start: now.addingTimeInterval(-3600), facility: facility,
            items: [vaccine, flu, exam, doctorItem], status: .awaiting, snoozeUntil: now.addingTimeInterval(1800)
        )))
        guard case let .visit(outcomeMedical) = outcomeVisit.body else { return XCTFail("Expected a visit") }
        func factKeys(_ records: [HealthRecord]) -> [String] {
            records.compactMap { record in
                guard case let .fact(savedFact) = record.body, let item = savedFact.items.first else { return nil }
                return item.key
            }
        }
        let created = HealthVisitOutcome.facts(
            visitRecord: outcomeVisit, babyID: child.id,
            day: day(2024, 5, 29), selectedKeys: [exam.key, doctorItem.key], alreadyCompleted: []
        )
        XCTAssertEqual(factKeys(created), [exam.key, doctorItem.key])
        guard case let .fact(firstFact)? = created.first?.body else { return XCTFail("Expected a fact") }
        XCTAssertEqual(firstFact.title, exam.title)
        XCTAssertEqual(firstFact.visitID, outcomeVisit.id)
        XCTAssertEqual(firstFact.facility, facility)
        XCTAssertEqual(firstFact.day, day(2024, 5, 29))

        let repeated = HealthVisitOutcome.facts(
            visitRecord: outcomeVisit, babyID: child.id,
            day: day(2024, 5, 29), selectedKeys: [exam.key, doctorItem.key], alreadyCompleted: [exam.key]
        )
        XCTAssertEqual(factKeys(repeated), [doctorItem.key])

        let updated = HealthVisitOutcome.updatedVisit(
            outcomeMedical, day: day(2024, 5, 29), selectedKeys: [exam.key, doctorItem.key],
            alreadyCompleted: [vaccine.key]
        )
        XCTAssertEqual(updated.status, .completed) // vaccine, flu reference, exam and doctor are all accounted for
        XCTAssertEqual(updated.actualDay, day(2024, 5, 29))
        XCTAssertNil(updated.snoozeUntil)
        let partialUpdate = HealthVisitOutcome.updatedVisit(
            outcomeMedical, day: day(2024, 5, 29), selectedKeys: [exam.key], alreadyCompleted: [vaccine.key]
        )
        XCTAssertEqual(partialUpdate.status, .partial)
        XCTAssertEqual(
            HealthVisitLinking.uncompletedItems(of: .vaccine, in: outcomeMedical, completedKeys: []).map(\.key),
            [vaccine.key]
        )
        XCTAssertTrue(HealthVisitLinking.uncompletedItems(of: .exam, in: outcomeMedical, completedKeys: [exam.key])
            .isEmpty)
    }

    private func recurringSchedule() throws -> HealthSchedule {
        let json = """
        {
            "schemaVersion":1,"country":"RU","sources":[],
            "items":[
                {"key":"checkup-2y","title":"Checkup","kind":"doctor","source":"checkups","age":"2 years",
                    "months":24,"yearWindow":true,"guidance":"Reference, not a deadline"},
                {"key":"flu","title":"Flu","kind":"vaccine","source":"vaccines","age":"6 months and older",
                    "months":6,"annual":true,"condition":"When indicated"}
            ]
        }
        """
        return try JSONDecoder().decode(HealthSchedule.self, from: Data(json.utf8))
    }

    private func fixtureSchedule(version: String, routineMonths: Int) throws -> HealthSchedule {
        let json = """
        {
            "schemaVersion": 1, "country": "RU",
            "sources": [
                {"id":"test","version":"\(version)","checked":"2024-01-01","url":"https://example.com","title":"Test"}
            ],
            "items": [
                {"key":"routine","title":"Routine","kind":"doctor","source":"test","age":"Routine",
                    "months":\(routineMonths),"endMonths":\(routineMonths == 36 ? "38" : "null")},
                {"key":"estimate","title":"Estimate","kind":"vaccine","source":"test","age":"4.5","months":4,
                    "days":15,"approximate":true},
                {"key":"conditional","title":"Conditional","kind":"exam","source":"test","age":"4",
                    "months":4,"condition":"At risk"}
            ]
        }
        """
        return try JSONDecoder().decode(HealthSchedule.self, from: Data(json.utf8))
    }

    private func baby(_ year: Int, _ month: Int, _ day: Int) -> Baby {
        let birthday = date(year, month, day)
        var child = Baby(name: "Малыш", birthDate: birthday, birthDateConfirmed: true)
        child.birthDay = CivilDay(date: birthday, timeZone: utc)
        return child
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> CivilDay {
        CivilDay(date: date(year, month, day), timeZone: utc)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

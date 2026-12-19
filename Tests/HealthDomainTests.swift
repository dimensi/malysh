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
    func testScheduleUpdateKeepsOverrideByKeyAndIndividualPlan() throws {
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
        XCTAssertTrue(merged.planItems.contains(individual))
        XCTAssertTrue(merged.visiblePlanItems.contains(individual))

        let noRU = HealthRecord(babyID: child.id, body: .calendar("off"))
        let individualOnly = HealthProjection(baby: child, records: records + [noRU], now: now, schedule: updated)
        XCTAssertEqual(Set(individualOnly.planItems.map(\.key)), ["routine", "individual"])
        XCTAssertEqual(individualOnly.visiblePlanItems, individualOnly.planItems)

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
    func testPartialVisitCompletesSelectedItemsAndDetectsConflictingFacts() {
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

import Foundation
@testable import Malysh
import XCTest

final class HealthVaccinationScheduleTests: XCTestCase {
    private struct DoseCountSample {
        let productID: String
        let direction: HealthVaccineDirection
        let start: CivilDay
        let totalCount: Int?
    }

    // HE-V: the composition check warns only on a real mismatch of a known drug; unknown drugs,
    // empty selections and full or partial coverage never block the manual save.
    func testUncoveredInfectionsWarnOnKnownDrugCompositionMismatch() {
        XCTAssertEqual(HealthVaccineReference.uncoveredInfections(["Вирусный гепатит B"], ofDrug: "БЦЖ-М"),
                       ["Вирусный гепатит B"])
        XCTAssertTrue(HealthVaccineReference.uncoveredInfections(["Туберкулёз"], ofDrug: "БЦЖ-М").isEmpty)
        // An alias resolves to the same product and warns the same way.
        XCTAssertEqual(HealthVaccineReference.uncoveredInfections(
            ["Вирусный гепатит B", "Туберкулёз"], ofDrug: "Вакцина БЦЖ"
        ), ["Вирусный гепатит B"])

        // Partial coverage still warns about the uncovered infection only.
        XCTAssertEqual(HealthVaccineReference.uncoveredInfections(
            ["Вирусный гепатит B", "Дифтерия"], ofDrug: "Пентаксим"
        ), ["Вирусный гепатит B"])

        // Unknown drugs and empty selections never warn; duplicates collapse.
        XCTAssertTrue(HealthVaccineReference.uncoveredInfections(["Что угодно"], ofDrug: "Неизвестный препарат")
            .isEmpty)
        XCTAssertTrue(HealthVaccineReference.uncoveredInfections(["Вирусный гепатит B"], ofDrug: nil).isEmpty)
        XCTAssertTrue(HealthVaccineReference.uncoveredInfections([], ofDrug: "БЦЖ-М").isEmpty)
        XCTAssertEqual(HealthVaccineReference.uncoveredInfections(
            ["Вирусный гепатит B", " Вирусный гепатит B "], ofDrug: "БЦЖ-М"
        ), ["Вирусный гепатит B"])
    }

    func testAgeBoundariesUseCivilDaysAndCalendarMonths() throws {
        let catalog = try XCTUnwrap(HealthOptionalVaccineCatalog.russian)
        let baby = child(day(2026, 1, 1))
        let samples: [DoseCountSample] = [
            .init(productID: "rota-v-aid", direction: .rotavirus, start: day(2026, 2, 11), totalCount: nil),
            .init(productID: "rota-v-aid", direction: .rotavirus, start: day(2026, 2, 12), totalCount: 3),
            .init(productID: "menquadfi", direction: .acwy, start: day(2026, 6, 30), totalCount: 4),
            .init(productID: "menquadfi", direction: .acwy, start: day(2026, 7, 1), totalCount: 2),
            .init(productID: "menquadfi", direction: .acwy, start: day(2027, 1, 1), totalCount: 1),
            .init(productID: "menactra", direction: .acwy, start: day(2026, 9, 30), totalCount: nil),
            .init(productID: "menactra", direction: .acwy, start: day(2026, 10, 1), totalCount: 2),
            .init(productID: "menactra", direction: .acwy, start: day(2027, 12, 31), totalCount: 2),
            .init(productID: "menactra", direction: .acwy, start: day(2028, 1, 1), totalCount: 1),
            .init(productID: "rotateq", direction: .rotavirus, start: day(2026, 2, 12), totalCount: nil),
        ]
        for sample in samples {
            let plan = HealthVaccinationScheduleEngine.evaluate(
                course: .init(direction: sample.direction, enabled: true, productID: sample.productID,
                              plannedStart: sample.start),
                baby: baby, facts: [], today: day(2026, 1, 1), catalog: catalog
            )
            XCTAssertEqual(plan.totalCount, sample.totalCount, "\(sample.productID), \(sample.start)")
            XCTAssertEqual(plan.items.first?.approximate, sample.totalCount == nil ? nil : false)
            XCTAssertTrue(plan.items.dropFirst().allSatisfy { $0.approximate == true })
        }
    }

    func testActualFirstDoseLocksAgeBandAndConflictingMetadataStopsForecast() throws {
        let catalog = try XCTUnwrap(HealthOptionalVaccineCatalog.russian)
        let baby = child(day(2026, 1, 31))
        let planned = day(2026, 7, 30)
        let today = day(2026, 8, 1)
        let course = HealthVaccinationCourse(direction: .acwy, enabled: true, productID: "menquadfi",
                                             plannedStart: planned)
        let initial = HealthVaccinationScheduleEngine.evaluate(
            course: course, baby: baby, facts: [], today: planned, catalog: catalog
        )
        let item = try XCTUnwrap(initial.items.first)
        var fact = HealthFact(title: item.title, kind: .vaccine, day: planned, items: [item])
        fact.vaccineDose = try XCTUnwrap(item.vaccineDose)
        let plan = HealthVaccinationScheduleEngine.evaluate(
            course: course, baby: baby, facts: [fact], today: today, catalog: catalog
        )
        XCTAssertEqual(plan.completedCount, 1)
        XCTAssertEqual(plan.totalCount, 4)
        XCTAssertEqual(plan.items.first?.recommended, day(2026, 9, 30))

        let duplicate = HealthVaccinationScheduleEngine.evaluate(
            course: course, baby: baby, facts: [fact, fact], today: today, catalog: catalog
        )
        XCTAssertTrue(duplicate.items.isEmpty)
        XCTAssertNil(duplicate.totalCount)

        var tooEarly = HealthFact(title: item.title, kind: .vaccine, day: today)
        tooEarly.vaccineDose = plan.items.first?.vaccineDose
        let conflict = HealthVaccinationScheduleEngine.evaluate(
            course: course, baby: baby, facts: [fact, tooEarly], today: today, catalog: catalog
        )
        XCTAssertTrue(conflict.items.isEmpty)
        XCTAssertNil(conflict.totalCount)
    }

    func testWindowCannotFinishAndInvalidInputsStayUnscheduled() throws {
        let catalog = try XCTUnwrap(HealthOptionalVaccineCatalog.russian)
        let baby = child(day(2024, 2, 29))
        let start = day(2026, 1, 31)
        var course = HealthVaccinationCourse(direction: .rotavirus, enabled: true,
                                             productID: "rota-v-aid", plannedStart: start)
        func plan(_ baby: Baby, _ today: CivilDay,
                  _ catalog: HealthOptionalVaccineCatalog?) -> HealthVaccinationEvaluation
        {
            HealthVaccinationScheduleEngine.evaluate(
                course: course, baby: baby, facts: [], today: today, catalog: catalog
            )
        }
        XCTAssertTrue(plan(baby, start, catalog).items.isEmpty)
        course.plannedStart = day(2026, 1, 3)
        let boundary = plan(baby, day(2026, 1, 3), catalog)
        XCTAssertEqual(boundary.items.map(\.recommendedUntil), [day(2026, 1, 3), day(2026, 1, 31), day(2026, 2, 28)])
        XCTAssertTrue(plan(baby, day(2026, 1, 4), catalog).items.isEmpty)
        course.plannedStart = day(2024, 4, 11)
        XCTAssertEqual(plan(baby, day(2024, 4, 11), catalog).totalCount, 3)
        XCTAssertTrue(plan(child(day(2024, 2, 29), confirmed: false), start, catalog).items.isEmpty)
        XCTAssertTrue(plan(baby, day(2024, 2, 28), catalog).items.isEmpty)
        XCTAssertTrue(plan(baby, day(2024, 4, 11), nil).items.isEmpty)
        course.enabled = false
        XCTAssertTrue(plan(baby, day(2024, 4, 11), catalog).items.isEmpty)
    }

    func testLegacyMarketedNamesBlockOnlyTheMatchingDirection() throws {
        let catalog = try XCTUnwrap(HealthOptionalVaccineCatalog.russian)
        let baby = child(day(2026, 1, 1))
        let today = day(2026, 4, 1)
        let course = HealthVaccinationCourse(direction: .rotavirus, enabled: true,
                                             productID: "rota-v-aid", plannedStart: today)
        for name in ["Рота–V–Эйд®", "RotaTeq", "Рота-В-Эйд"] {
            let legacy = HealthFact(title: "Прививка", kind: .vaccine, day: day(2026, 3, 1), vaccine: name)
            let plan = HealthVaccinationScheduleEngine.evaluate(
                course: course, baby: baby, facts: [legacy], today: today, catalog: catalog
            )
            XCTAssertTrue(plan.items.isEmpty)
            XCTAssertEqual(plan.completedCount, 0)
        }
        let unrelated = HealthFact(title: "Бексеро", kind: .vaccine, day: day(2026, 3, 1), note: "РотаТек")
        let plan = HealthVaccinationScheduleEngine.evaluate(
            course: course, baby: baby, facts: [unrelated], today: today, catalog: catalog
        )
        XCTAssertEqual(plan.totalCount, 3)
    }

    func testOnlyNextDoseAppearsAndActualEditsRecalculateAndPreserveVeto() throws {
        let baby = child(day(2026, 1, 1))
        let start = day(2026, 2, 12)
        let today = day(2026, 3, 1)
        let course = HealthVaccinationCourse(
            direction: .rotavirus,
            enabled: true,
            productID: "rota-v-aid",
            plannedStart: start
        )
        let setting = HealthRecord(babyID: baby.id, body: .vaccinationCourse(course))
        func project(_ records: [HealthRecord]) -> HealthProjection {
            HealthProjection(baby: baby, records: records, now: today.healthDate!,
                             timeZone: CivilDay.healthCalendar.timeZone, schedule: nil)
        }
        let first = try XCTUnwrap(project([setting]).planItems.first)
        XCTAssertEqual(project([setting]).planItems.count, 1)
        var actual = HealthFact(title: first.title, kind: .vaccine, day: start, items: [first])
        actual.vaccineDose = first.vaccineDose
        var fact = HealthRecord(babyID: baby.id, body: .fact(actual))
        let next = try XCTUnwrap(project([setting, fact]).planItems.first)
        XCTAssertEqual(next.recommended, day(2026, 3, 12))
        actual.day = day(2026, 2, 14)
        fact.body = .fact(actual)
        let moved = try XCTUnwrap(project([setting, fact]).planItems.first)
        XCTAssertEqual(moved.key, next.key)
        XCTAssertEqual(moved.recommended, day(2026, 3, 14))
        XCTAssertEqual(project([setting]).planItems.first?.key, first.key)
        var veto = moved
        veto.recommended = nil
        veto.disposition = .exempt
        let override = HealthRecord(babyID: baby.id, body: .plan(veto))
        XCTAssertEqual(project([setting, fact, override]).planItems.first?.disposition, .exempt)
        XCTAssertTrue(project([fact, override]).planItems.isEmpty)
        XCTAssertEqual(project([fact, override]).facts, [fact])
        XCTAssertEqual(project([setting, fact, override]).planItems.first?.key, moved.key)
    }

    func testUnknownRulesAndManualOnlyProductsDoNotSuggestDates() {
        let baby = child(day(2025, 1, 1))
        let today = day(2026, 1, 1)
        for (id, direction) in [("bexsero", HealthVaccineDirection.menB), ("nimenrix", .acwy),
                                ("rotateq", .rotavirus), ("unrecognized", .rotavirus), ("menquadfi", .acwy)]
        {
            let course = HealthVaccinationCourse(direction: direction, enabled: true, productID: id,
                                                 plannedStart: today, rulesVersion: id == "menquadfi" ? 999 : 1)
            XCTAssertTrue(HealthVaccinationScheduleEngine.evaluate(
                course: course, baby: baby, facts: [], today: today
            ).items.isEmpty)
        }
    }

    func testUnifiedReferenceAndCombinationMatcherRespectCompositionAndStructuredCourses() throws {
        XCTAssertNotNil(HealthVaccineReference.drug(named: "Рота-V-Эйд"))
        XCTAssertNotNil(HealthVaccineReference.drug(named: "RotaTeq"))
        XCTAssertEqual(HealthVaccineReference.drugs.filter { $0.name == "БЦЖ" }.count, 1)
        let penta = try XCTUnwrap(HealthVaccineReference.drug(named: "Пентаксим"))
        let buboM = try XCTUnwrap(HealthVaccineReference.drug(named: "Бубо-М"))
        let schedule = try XCTUnwrap(HealthSchedule.russian)
        let baby = child(day(2026, 1, 1))
        let referenceDay = day(2026, 4, 1)
        let candidates = schedule.plan(for: baby, today: referenceDay, allAges: true)
            .filter { $0.kind == .vaccine }
        let pentaKeys = HealthVaccinePlanMatcher.suggestedKeys(
            drug: penta, candidates: candidates, referenceDay: referenceDay, completedKeys: []
        )
        XCTAssertEqual(pentaKeys, ["vaccine-dtp-d1", "vaccine-polio-d1", "vaccine-hib-d1"])
        let buboKeys = HealthVaccinePlanMatcher.suggestedKeys(
            drug: buboM, candidates: candidates, referenceDay: referenceDay, completedKeys: []
        )
        // Бубо-М adds diphtheria and tetanus on top of hepatitis B; the calendar has no separate
        // items for those infections, so full composition coverage is impossible and the picker
        // must stay manual instead of preselecting the hepatitis B item.
        XCTAssertTrue(buboKeys.isEmpty)
        let withoutDTP = HealthVaccinePlanMatcher.suggestedKeys(
            drug: penta, candidates: candidates, referenceDay: referenceDay, completedKeys: ["vaccine-dtp-d1"]
        )
        XCTAssertTrue(withoutDTP.isEmpty)
        let completedOtherStage = HealthVaccinePlanMatcher.suggestedKeys(
            drug: penta, candidates: candidates, referenceDay: referenceDay, completedKeys: ["vaccine-pcv-d1"]
        )
        XCTAssertEqual(completedOtherStage, pentaKeys)

        // A partial composition is never suggested: an infection without a candidate keeps the
        // picker manual even when other infections match.
        let hbvOnly = HealthPlanItem(key: "manual-hbv", title: "Гепатит B", kind: .vaccine,
                                     recommended: day(2026, 4, 1), infections: ["Вирусный гепатит B"])
        let partialBubo = HealthVaccinePlanMatcher.suggestedKeys(
            drug: buboM, candidates: [hbvOnly], referenceDay: referenceDay, completedKeys: []
        )
        XCTAssertTrue(partialBubo.isEmpty)

        // Distance to a future period counts to its start, not to its end.
        let bcg = try XCTUnwrap(HealthVaccineReference.drug(named: "БЦЖ"))
        let earlyPoint = HealthPlanItem(key: "tb-early", title: "БЦЖ рано", kind: .vaccine,
                                        recommended: day(2026, 6, 7), infections: ["Туберкулёз"])
        let period = HealthPlanItem(key: "tb-period", title: "БЦЖ период", kind: .vaccine,
                                    recommended: day(2026, 6, 10), recommendedUntil: day(2026, 6, 30),
                                    infections: ["Туберкулёз"])
        XCTAssertEqual(
            HealthVaccinePlanMatcher.suggestedKeys(
                drug: bcg, candidates: [earlyPoint, period], referenceDay: day(2026, 6, 9), completedKeys: []
            ),
            ["tb-period"]
        )

        let dose = HealthVaccineDose(direction: .rotavirus, productID: "rota-v-aid", schemeID: "primary",
                                     ordinal: 1, rulesVersion: 1)
        let optionalItem = HealthPlanItem(
            key: "optional-vaccine:rotavirus:rota-v-aid:primary:1", title: "Рота-V-Эйд", kind: .vaccine,
            infections: ["Ротавирусная инфекция"], vaccineDose: dose
        )
        func canConfirm(
            items: [HealthPlanItem] = [optionalItem], hasRecord: Bool = false,
            originalItems: [HealthPlanItem] = [], vaccine: String? = "Рота-V-Эйд",
            itemIsActionable: Bool = true
        ) -> Bool {
            HealthOptionalDosePolicy.canConfirm(HealthOptionalDoseConfirmation(
                dose: dose, items: items, hasRecord: hasRecord, originalItems: originalItems,
                vaccine: vaccine, itemIsActionable: itemIsActionable, productTitle: "Рота-V-Эйд"
            ))
        }
        XCTAssertFalse(canConfirm(itemIsActionable: false))
        XCTAssertFalse(canConfirm(vaccine: "Другой препарат"))
        XCTAssertTrue(canConfirm())
        XCTAssertTrue(canConfirm(hasRecord: true, originalItems: [optionalItem], itemIsActionable: false))
        XCTAssertFalse(canConfirm(items: [optionalItem, HealthPlanItem(key: "extra", title: "Другое", kind: .vaccine)]))
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> CivilDay {
        let calendar = CivilDay.healthCalendar
        let date = calendar.date(from: DateComponents(year: year, month: month, day: day))!
        return CivilDay(date: date, timeZone: calendar.timeZone)
    }

    private func child(_ birthday: CivilDay, confirmed: Bool = true) -> Baby {
        var baby = Baby(name: "Малыш", birthDate: birthday.healthDate!, birthDateConfirmed: confirmed)
        baby.birthDay = birthday
        return baby
    }
}

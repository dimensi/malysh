@testable import Malysh
import XCTest

@MainActor
final class LocalizationTests: XCTestCase {
    private func localizationBundle(_ code: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: code, ofType: "lproj"))
        return try XCTUnwrap(Bundle(path: path))
    }

    private func localized(_ key: String, in bundle: Bundle) -> String {
        bundle.localizedString(forKey: key, value: nil, table: nil)
    }

    private func assertBundleHasThreeLocalizations(_ bundle: Bundle, _ label: String) {
        XCTAssertEqual(Set(bundle.localizations), ["ru", "kk", "en-US"], label)
    }

    func testBuiltProductsExposeThreeLocalizationsAndResolvePreferences() throws {
        assertBundleHasThreeLocalizations(Bundle.main, "app")
        let root = Bundle.main.bundleURL
        let embedded: [(path: String, names: [String: String])] = [
            ("PlugIns/MalyshWidgets.appex",
             ["ru": "Малыш · виджеты", "kk": "Malysh · виджеттер", "en-US": "Malysh · Widgets"]),
            ("PlugIns/MalyshPartnerNotifications.appex",
             ["ru": "Малыш · уведомления", "kk": "Malysh · хабарламалар", "en-US": "Malysh · Notifications"]),
            ("Watch/MalyshWatch.app", ["ru": "Малыш", "kk": "Malysh", "en-US": "Malysh"]),
            ("Watch/MalyshWatch.app/PlugIns/MalyshWatchWidgets.appex",
             ["ru": "Малыш · виджеты", "kk": "Malysh · виджеттер", "en-US": "Malysh · Widgets"]),
        ]
        let weightNames = ["ru": "Вес", "kk": "Салмақ", "en-US": "Weight"]
        for item in embedded {
            let url = root.appendingPathComponent(item.path)
            let bundle = try XCTUnwrap(Bundle(url: url), "Missing embedded bundle \(item.path)")
            assertBundleHasThreeLocalizations(bundle, item.path)
            for code in ["ru", "kk", "en-US"] {
                let lprojURL = try XCTUnwrap(bundle.url(forResource: code, withExtension: "lproj"))
                let lproj = try XCTUnwrap(Bundle(url: lprojURL))
                XCTAssertEqual(lproj.localizedString(forKey: "Вес", value: nil, table: nil), weightNames[code],
                               "\(item.path) \(code) Localizable.strings")
                XCTAssertEqual(lproj.localizedString(forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist"),
                               item.names[code], "\(item.path) \(code) InfoPlist.strings")
            }
        }

        let available = ["ru", "kk", "en-US"]
        let cases: [([String], String)] = [
            (["kk"], "kk"),
            (["kk-KZ"], "kk"),
            (["kk-Cyrl-KZ"], "kk"),
            (["en"], "en-US"),
            (["en-US"], "en-US"),
            (["en-GB"], "en-US"),
            (["en-AU"], "en-US"),
            (["ru-RU"], "ru"),
        ]
        for (preferences, expected) in cases {
            let preferred = Bundle.preferredLocalizations(from: available, forPreferences: preferences)
            XCTAssertEqual(preferred.first, expected, "\(preferences) resolved to \(preferred)")
        }
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDevelopmentRegion") as? String, "ru")

        let en = try localizationBundle("en-US")
        let kk = try localizationBundle("kk")
        XCTAssertEqual(localized("app.name", in: en), "Malysh")
        XCTAssertEqual(localized("app.name", in: kk), "Malysh")
        XCTAssertEqual(en.localizedString(forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist"), "Malysh")
        XCTAssertEqual(kk.localizedString(forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist"), "Malysh")
        XCTAssertEqual(en.localizedString(forKey: "NSCameraUsageDescription", value: nil, table: "InfoPlist"),
                       "Scan medical documents and take photos of your baby for the family diary.")
        XCTAssertEqual(
            en.localizedString(forKey: "NSCalendarsFullAccessUsageDescription", value: nil, table: "InfoPlist"),
            "Choose an existing calendar event to link to a visit in the Health section."
        )
        XCTAssertEqual(en.localizedString(forKey: "NSPhotoLibraryAddUsageDescription", value: nil, table: "InfoPlist"),
                       "Save photos and videos to Photos on this iPhone.")
        XCTAssertEqual(kk.localizedString(forKey: "NSCameraUsageDescription", value: nil, table: "InfoPlist"),
                       "Медициналық құжаттарды сканерлеу және отбасылық күнделік үшін сәбиді суретке түсіру үшін.")
        XCTAssertEqual(localized("Дневник Малыша.json", in: en), "Malysh Diary.json")
        XCTAssertEqual(localized("Отчёт для педиатра.pdf", in: en), "Pediatrician Report.pdf")
        let draftKeys = [
            "Незаконченная форма",
            "Продолжить заполнение",
            "Удалить черновик",
            "Закрыть форму",
            "Есть незаконченные изменения этой формы. В медицинскую карту они ещё не записаны.",
            "Исходная запись изменилась. Этот черновик нельзя применить без риска перезаписи.",
            "Черновик недоступен",
            "Черновик недоступен. Повторите попытку или удалите его.",
            "Не удалось удалить черновик. Повторите попытку или закройте форму.",
            "Не удалось удалить черновик",
            "Попробуйте снова. Изменения не удалены.",
            "Восстановление черновика",
            "Связанный визит или доза больше недоступны. Проверьте данные перед сохранением.",
            "Некоторые связанные пункты уже выполнены. Отвяжите их перед сохранением.",
            "Некоторые связанные пункты недоступны или уже выполнены. Отвяжите их перед сохранением.",
            "Продолжить без восстановления",
            " При продолжении без восстановления черновик в этом сеансе не сохраняется.",
            "Закрыть без удаления",
            "Можно остаться или закрыть форму. Несохранённые данные могут остаться в черновике.",
        ]
        for key in draftKeys {
            XCTAssertNotEqual(localized(key, in: en), key)
            XCTAssertNotEqual(localized(key, in: kk), key)
        }
        // LOC / HE-ARCH: archive entry points and failure recovery must not fall back to Russian.
        for key in [
            "Медицинский архив", "Входящие · На проверке", "Сканировать документ",
            "Камера недоступна", "Можно выбрать документ из Фото или Файлов.",
            "Подтвердить и сохранить", "Не удалось создать копию в выбранной папке.",
            "Отбросить несохранённый скан?", "Отменить импорт",
            "Если сохранение уже началось, документ может появиться в архиве.",
            "При отмене проверьте папку: незавершённая копия с пометкой INCOMPLETE может остаться, если Файлы не позволят её удалить.",
        ] {
            XCTAssertNotEqual(localized(key, in: en), key)
            XCTAssertNotEqual(localized(key, in: kk), key)
        }
        // LOC / DP: the recovery destination, confirmation and interruption
        // guidance must be understandable before either archive is committed.
        for key in [
            "Восстановить дневник и здоровье", "Восстановление",
            "Восстановление было прервано. Выберите те же два файла и введите ключ ещё раз.",
            "Выбрать файл дневника", "Выбрать копию здоровья", "Ключ копии здоровья",
            "Проверить копии", "Два файла и ключ",
            "Выберите полный JSON дневника и зашифрованную копию здоровья этого же ребёнка.",
            "Получатель",
            "Будет создана личная копия. Семейный доступ и ключ синхронизации не переносятся. "
                + "Фото и документы, которых нет в файлах, не восстанавливаются.",
            "Восстановление личной копии будет продолжено. Семейный доступ и ключ синхронизации не переносятся. "
                + "Фото и документы, которых нет в файлах, не восстанавливаются.",
            "Продолжить восстановление", "Восстановить личную копию", "Восстановить личную копию?",
            "Продолжить восстановление?",
            "Восстановление личной копии продолжится. Данные здоровья сохраняются на этом устройстве.",
            "Прекратить восстановление", "Прекратить восстановление?", "Прекратить",
            "Чтобы повторить восстановление iCloud, продолжите или прекратите парное восстановление.",
            "Уже записанные данные сохранятся, но копия может быть неполной. Новый импорт создаст ещё одну копию.",
            "Восстановление прекращено. Уже записанные данные сохранены.",
            "Восстановить",
            "Будет создан личный дневник в iCloud текущей учётной записи. Данные здоровья останутся на этом устройстве.",
            "Будет создан личный дневник на этом устройстве. Данные здоровья останутся на этом устройстве.",
            "Обрабатываем копии…", "Не удалось восстановить копии", "Личный дневник на этом устройстве",
            "На этом устройстве",
            "Личный дневник в iCloud текущей учётной записи", "Личная копия дневника и здоровья восстановлена.",
            "Выберите те же два файла, с которых начиналось восстановление.",
            "Для продолжения откройте тот же аккаунт и хранилище, что и при начале восстановления.",
            "Восстанавливаемый дневник изменился. Данные не были перезаписаны.",
            "Не удалось открыть данные здоровья для восстанавливаемого дневника.",
            "Не удалось продолжить восстановление. Сохранённые данные не удалены.",
        ] {
            XCTAssertNotEqual(localized(key, in: en), key, key)
            XCTAssertNotEqual(localized(key, in: kk), key, key)
        }
    }

    func testDefaultDiaryNameIsLocalizedOnceAndLegacyStarterStaysRecognized() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try await store.refresh()
        try store.createFirstDiary(name: "", birthDate: nil)
        let created = try XCTUnwrap(store.baby)
        XCTAssertEqual(created.name, String(localized: "app.name"))
        XCTAssertEqual(created.explicitlyCreated, true)
        XCTAssertFalse(AppStore.isPreSharedDefault(created, isShared: false, hasSharedDiary: true, family: nil))

        let legacy = Baby(name: Baby.legacyStarterName)
        XCTAssertNil(legacy.explicitlyCreated)
        XCTAssertTrue(AppStore.isPreSharedDefault(legacy, isShared: false, hasSharedDiary: true, family: nil))

        let en = try localizationBundle("en-US")
        XCTAssertEqual(localized("app.name", in: en), "Malysh")

        try persistence.saveBaby(legacy)
        XCTAssertNoThrow(try persistence.deleteBabyAndEvents(ids: [legacy.id]))
        var explicit = Baby(name: Baby.legacyStarterName)
        explicit.explicitlyCreated = true
        try persistence.saveBaby(explicit)
        XCTAssertThrowsError(try persistence.deleteBabyAndEvents(ids: [explicit.id]))
    }

    func testHealthReferenceTranslationRequiresCanonicalMatchAndPreservesUserEdits() throws {
        let schedule = try XCTUnwrap(HealthSchedule.russian)
        let canonical = try XCTUnwrap(schedule.referenceItems.first(where: {
            $0.key == "exam-newborn-screening-0m"
        }))
        let en = try localizationBundle("en-US")
        let kk = try localizationBundle("kk")
        let english = localized(canonical.title, in: en)
        let kazakh = localized(canonical.title, in: kk)
        XCTAssertNotEqual(english, canonical.title)
        XCTAssertEqual(HealthLocalization.planTitle(canonical, bundle: en), english)
        XCTAssertEqual(HealthLocalization.planTitle(canonical, bundle: kk), kazakh)

        var edited = canonical
        edited.title = "Моё название"
        XCTAssertEqual(HealthLocalization.planTitle(edited, bundle: en), "Моё название")

        var unknownSource = canonical
        unknownSource.source = "legacy-unknown"
        XCTAssertEqual(HealthLocalization.planTitle(unknownSource, bundle: en), canonical.title)

        var unknownReference = canonical
        unknownReference.key = "legacy-key"
        XCTAssertEqual(HealthLocalization.planTitle(unknownReference, bundle: en), canonical.title)

        var editedGuidance = canonical
        editedGuidance.guidance = "Пользовательская правка"
        XCTAssertEqual(HealthLocalization.planGuidance(editedGuidance, bundle: en), "Пользовательская правка")

        let vaccine = try XCTUnwrap(schedule.referenceItems.first(where: { $0.key == "vaccine-hb-d1" }))
        var editedDose = vaccine
        editedDose.dose = "2-я доза"
        XCTAssertEqual(HealthLocalization.planDose(editedDose, bundle: en), "2-я доза")
        var unknownPlan = vaccine
        unknownPlan.source = nil
        unknownPlan.infections = ["Грипп"]
        XCTAssertEqual(HealthLocalization.planInfections(unknownPlan, bundle: en), ["Грипп"])

        var deferredCalendar = Calendar(identifier: .gregorian)
        deferredCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let deferredDay = try CivilDay(
            date: XCTUnwrap(deferredCalendar.date(from: DateComponents(year: 2027, month: 1, day: 15))),
            timeZone: deferredCalendar.timeZone
        )
        let deferred = HealthPlanPersonalization(disposition: .deferred, date: deferredDay)
        let item = HealthPlanPersonalizationWriter.item(deferred, base: canonical)
        XCTAssertEqual(item.title, canonical.title)
        XCTAssertEqual(HealthLocalization.planTitle(item, bundle: en), english)

        let visit = MedicalVisit(title: canonical.title, start: Date(), items: [canonical])
        XCTAssertEqual(visit.displayTitle(in: en), english)
        var editedVisit = visit
        editedVisit.title = "Мой визит"
        XCTAssertEqual(editedVisit.displayTitle(in: en), "Мой визит")

        let fluSource = try XCTUnwrap(schedule.sources.first(where: { $0.id == "ru-flu-season" }))
        XCTAssertEqual(HealthLocalization.localizedScheduleVersion(fluSource, bundle: en),
                       "Material from Rospotrebnadzor's Central State Sanitary and Epidemiological Service")
        let checkupSource = try XCTUnwrap(schedule.sources.first(where: { $0.id == "ru-checkups" }))
        XCTAssertEqual(HealthLocalization.localizedScheduleVersion(checkupSource, bundle: en), "211n")
        let vaccineSource = try XCTUnwrap(schedule.sources.first(where: { $0.id == "ru-vaccines" }))
        XCTAssertEqual(
            HealthLocalization.localizedScheduleVersion(vaccineSource, bundle: en),
            "1122n (as amended by 677n)"
        )
        XCTAssertEqual(HealthLocalization.localizedDoseUnit("Ед.", bundle: en), "units")
        XCTAssertEqual(HealthLocalization.localizedDoseUnit("Ед.", bundle: kk), "бірл.")

        let optionalProduct = try XCTUnwrap(HealthOptionalVaccineCatalog.russian?.product(id: "rota-v-aid"))
        var optionalItem = HealthPlanItem(
            key: "optional-vaccine:rotavirus:rota-v-aid:primary:1", title: optionalProduct.title, kind: .vaccine,
            infections: [optionalProduct.direction.title], dose: "Доза 1", source: optionalProduct.source
        )
        optionalItem.vaccineDose = HealthVaccineDose(
            direction: optionalProduct.direction, productID: "rota-v-aid", schemeID: "primary",
            ordinal: 1, rulesVersion: 1
        )
        XCTAssertEqual(HealthLocalization.planTitle(optionalItem, bundle: en), "Rota-V-Aid")
        XCTAssertEqual(HealthLocalization.planInfections(optionalItem, bundle: en), ["Rotavirus infection"])
        XCTAssertEqual(HealthLocalization.planDose(optionalItem, bundle: en), "Dose 1")
        XCTAssertEqual(MedicalVisit(title: optionalItem.title, start: Date(), items: [optionalItem])
            .displayTitle(in: en), "Rota-V-Aid")
        let manualFact = HealthFact(
            title: optionalProduct.title, kind: .vaccine, day: deferredDay,
            infections: [optionalProduct.direction.title], vaccine: optionalProduct.title,
            dose: "Доза 1", titleIsAutomatic: true
        )
        XCTAssertEqual(HealthLocalization.factTitle(manualFact, bundle: en), "Rota-V-Aid")
        var structuredManualFact = manualFact
        structuredManualFact.vaccineDose = HealthVaccineDose(
            direction: optionalProduct.direction, productID: "rota-v-aid", schemeID: "manual",
            ordinal: 1, rulesVersion: 1
        )
        XCTAssertEqual(HealthLocalization.factDose(structuredManualFact, bundle: en), "Dose 1")
        XCTAssertEqual(HealthLocalization.factInfections(structuredManualFact, bundle: en),
                       ["Rotavirus infection"])
        var unknownOptional = optionalItem
        unknownOptional.source = "legacy-unknown"
        XCTAssertEqual(HealthLocalization.planTitle(unknownOptional, bundle: en), optionalItem.title)
        XCTAssertEqual(HealthLocalization.planInfections(unknownOptional, bundle: en), optionalItem.infections)
        XCTAssertEqual(HealthLocalization.localizedStage("Доза 03", bundle: en), "Доза 03")

        // An optional-reference key must name a real product, direction, scheme and dose ordinal.
        let menquadfi = try XCTUnwrap(HealthOptionalVaccineCatalog.russian?.product(id: "menquadfi"))
        var boosterItem = HealthPlanItem(
            key: "optional-vaccine:acwy:menquadfi:under12:2", title: menquadfi.title, kind: .vaccine,
            infections: [menquadfi.direction.title], dose: "Ревакцинация", source: menquadfi.source
        )
        XCTAssertEqual(HealthLocalization.planDose(boosterItem, bundle: en), "Revaccination")
        boosterItem.dose = "Доза 2"
        XCTAssertEqual(HealthLocalization.planDose(boosterItem, bundle: en), "Доза 2",
                       "A booster dose must not be presented as a numbered dose")
        var garbage = optionalItem
        garbage.key = "optional-vaccine:garbage"
        garbage.dose = "Ревакцинация"
        XCTAssertFalse(HealthLocalization.confirmsReference(garbage))
        XCTAssertEqual(HealthLocalization.planTitle(garbage, bundle: en), garbage.title)
        XCTAssertEqual(HealthLocalization.planDose(garbage, bundle: en), garbage.dose)
        var wrongDirection = optionalItem
        wrongDirection.key = "optional-vaccine:acwy:rota-v-aid:primary:1"
        XCTAssertFalse(HealthLocalization.confirmsReference(wrongDirection))
        var wrongOrdinal = optionalItem
        wrongOrdinal.key = "optional-vaccine:rotavirus:rota-v-aid:primary:9"
        XCTAssertFalse(HealthLocalization.confirmsReference(wrongOrdinal))
        var mismatchedDose = boosterItem
        mismatchedDose.dose = "Ревакцинация"
        mismatchedDose.vaccineDose = HealthVaccineDose(
            direction: menquadfi.direction, productID: "menquadfi", schemeID: "under12",
            ordinal: 2, rulesVersion: 1
        )
        XCTAssertEqual(HealthLocalization.planDose(mismatchedDose, bundle: en), "Revaccination")
        var manualLabelConflict = optionalItem
        manualLabelConflict.dose = "Ревакцинация"
        XCTAssertEqual(HealthLocalization.planDose(manualLabelConflict, bundle: en), "Ревакцинация",
                       "A non-booster dose cannot reuse the booster label")

        // Free-text manufacturer input is never translated, even when it matches a catalog name.
        var manualManufacturer = manualFact
        manualManufacturer.manufacturer = "ГлаксоСмитКляйн"
        XCTAssertEqual(HealthLocalization.factManufacturer(manualManufacturer),
                       "ГлаксоСмитКляйн")
        let freeTextRecentDrug = HealthFactEditor.recentDrugItem(
            HealthValueItem(value: "Свободный препарат", detail: "ГлаксоСмитКляйн"), bundle: en
        )
        XCTAssertEqual(freeTextRecentDrug.detail, "ГлаксоСмитКляйн")
        XCTAssertEqual(freeTextRecentDrug.displayText, "Свободный препарат")
        let catalogDrug = try XCTUnwrap(HealthVaccineReference.drugs.first {
            $0.manufacturer == "ГлаксоСмитКляйн"
        })
        let catalogRecentDrug = HealthFactEditor.recentDrugItem(
            HealthValueItem(value: catalogDrug.name, detail: "ГлаксоСмитКляйн"), bundle: en
        )
        XCTAssertEqual(catalogRecentDrug.detail, "GlaxoSmithKline")

        let unconfirmedFact = HealthFact(
            title: "Грипп", kind: .vaccine, day: deferredDay,
            items: [HealthPlanItem(key: "manual", title: "Грипп", kind: .vaccine, infections: ["Грипп"])],
            infections: ["Грипп"], titleIsAutomatic: true
        )
        XCTAssertEqual(HealthLocalization.factTitle(unconfirmedFact, bundle: en), "Грипп")
        XCTAssertEqual(HealthLocalization.factInfections(unconfirmedFact, bundle: en), ["Грипп"])
        XCTAssertEqual(HealthLocalization.displayedInfections(["Грипп"], for: unconfirmedFact, bundle: en),
                       ["Грипп"])
        let standaloneFact = HealthFact(title: "Грипп", kind: .vaccine, day: deferredDay, infections: ["Грипп"])
        XCTAssertEqual(HealthLocalization.factInfections(standaloneFact, bundle: en), ["Influenza"])
        let autoVisit = MedicalVisit(title: "Визит", start: Date(), titleIsAutomatic: true)
        XCTAssertEqual(autoVisit.displayTitle(in: en), "Visit")
        let legacyVisit = MedicalVisit(title: "Визит", start: Date())
        XCTAssertEqual(legacyVisit.displayTitle(in: en), "Визит")
        let userVisit = MedicalVisit(title: "Визит", start: Date(), titleIsAutomatic: false)
        XCTAssertEqual(userVisit.displayTitle(in: en), "Визит")
        var manualLinkedVisit = visit
        manualLinkedVisit.titleIsAutomatic = false
        XCTAssertEqual(manualLinkedVisit.displayTitle(in: en), canonical.title)

        // Reference dates use ISO8601FormatStyle and keep malformed metadata verbatim.
        XCTAssertNotNil(HealthLocalization.referenceDate("2026-01-01"))
        XCTAssertEqual(HealthLocalization.referenceDate("2026-x-01-01"), "2026-x-01-01")
        let range = try HealthDateFormatting.range(
            CivilDay(date: XCTUnwrap(deferredCalendar.date(from: DateComponents(year: 2026, month: 12, day: 6))),
                     timeZone: deferredCalendar.timeZone),
            CivilDay(date: XCTUnwrap(deferredCalendar.date(from: DateComponents(year: 2026, month: 12, day: 10))),
                     timeZone: deferredCalendar.timeZone)
        )
        XCTAssertTrue(range.contains("6") && range.contains("10") && range.contains("2026"), range)
        let reversedRange = try HealthDateFormatting.range(
            CivilDay(date: XCTUnwrap(deferredCalendar.date(from: DateComponents(year: 2026, month: 12, day: 10))),
                     timeZone: deferredCalendar.timeZone),
            CivilDay(date: XCTUnwrap(deferredCalendar.date(from: DateComponents(year: 2026, month: 12, day: 6))),
                     timeZone: deferredCalendar.timeZone)
        )
        XCTAssertTrue(reversedRange.contains("10") && reversedRange.contains("6"), reversedRange)

        var unconfirmedBoosterFact = manualFact
        unconfirmedBoosterFact.dose = "Ревакцинация"
        unconfirmedBoosterFact.vaccineDose = nil
        unconfirmedBoosterFact.items = []
        XCTAssertEqual(HealthLocalization.factDose(unconfirmedBoosterFact, bundle: en), "Ревакцинация")
        var mismatchedVaccineFact = manualFact
        mismatchedVaccineFact.vaccine = optionalProduct.title
        mismatchedVaccineFact.vaccineDose = HealthVaccineDose(
            direction: menquadfi.direction, productID: "menquadfi", schemeID: "under12",
            ordinal: 2, rulesVersion: 1
        )
        XCTAssertEqual(HealthLocalization.factVaccine(mismatchedVaccineFact, bundle: en), optionalProduct.title)

        var confirmedVaccineFact = manualFact
        confirmedVaccineFact.vaccine = optionalProduct.title
        confirmedVaccineFact.vaccineDose = HealthVaccineDose(
            direction: optionalProduct.direction, productID: "rota-v-aid", schemeID: "manual",
            ordinal: 1, rulesVersion: 1
        )
        XCTAssertEqual(HealthLocalization.factVaccine(confirmedVaccineFact, bundle: en), "Rota-V-Aid")
        for dose in [
            HealthVaccineDose(direction: optionalProduct.direction, productID: "unknown",
                              schemeID: "manual", ordinal: 1, rulesVersion: 1),
            HealthVaccineDose(direction: menquadfi.direction, productID: "rota-v-aid",
                              schemeID: "manual", ordinal: 1, rulesVersion: 1),
            HealthVaccineDose(direction: optionalProduct.direction, productID: "rota-v-aid",
                              schemeID: "unknown", ordinal: 1, rulesVersion: 1),
            HealthVaccineDose(direction: optionalProduct.direction, productID: "rota-v-aid",
                              schemeID: "manual", ordinal: 9, rulesVersion: 1),
            HealthVaccineDose(direction: optionalProduct.direction, productID: "rota-v-aid",
                              schemeID: "manual", ordinal: 1, rulesVersion: 2),
        ] {
            var unconfirmed = confirmedVaccineFact
            unconfirmed.vaccineDose = dose
            XCTAssertEqual(HealthLocalization.factVaccine(unconfirmed, bundle: en), optionalProduct.title)
        }

        let manualCatalogPlan = HealthPlanItem(
            title: "Личная прививка", kind: .vaccine,
            infections: ["Грипп"], dose: "Ревакцинация",
            doseIsCatalogSelection: true, infectionsAreCatalogSelections: true
        )
        XCTAssertEqual(HealthLocalization.planInfections(manualCatalogPlan, bundle: en), ["Influenza"])
        XCTAssertEqual(HealthLocalization.planDose(manualCatalogPlan, bundle: en), "Revaccination")
        let manualCatalogFact = HealthFact(
            title: "Грипп", kind: .vaccine, day: deferredDay, items: [manualCatalogPlan],
            infections: ["Грипп"], dose: "Ревакцинация", titleIsAutomatic: true
        )
        XCTAssertEqual(HealthLocalization.factTitle(manualCatalogFact, bundle: en), "Influenza")
        XCTAssertEqual(HealthLocalization.factInfections(manualCatalogFact, bundle: en), ["Influenza"])
        XCTAssertEqual(HealthLocalization.factDose(manualCatalogFact, bundle: en), "Revaccination")
        var manualFreeInput = manualCatalogPlan
        manualFreeInput.infections = ["Грипп"]
        manualFreeInput.dose = "Ревакцинация"
        manualFreeInput.infectionsAreCatalogSelections = false
        manualFreeInput.doseIsCatalogSelection = false
        XCTAssertEqual(HealthLocalization.planInfections(manualFreeInput, bundle: en), ["Грипп"])
        XCTAssertEqual(HealthLocalization.planDose(manualFreeInput, bundle: en), "Ревакцинация")
        let manualFreeInputFact = HealthFact(
            title: "Грипп", kind: .vaccine, day: deferredDay, items: [manualFreeInput],
            infections: ["Грипп"], dose: "Ревакцинация", titleIsAutomatic: true
        )
        XCTAssertEqual(HealthLocalization.factTitle(manualFreeInputFact, bundle: en), "Грипп")
        XCTAssertEqual(HealthLocalization.factInfections(manualFreeInputFact, bundle: en), ["Грипп"])
        XCTAssertEqual(HealthLocalization.factDose(manualFreeInputFact, bundle: en), "Ревакцинация")
        let canonicalFlu = try XCTUnwrap(HealthLocalization.scheduleItems.first {
            $0.key == "vaccine-flu-seasonal"
        })
        let manualMeasles = HealthPlanItem(key: "manual", title: "Личная", kind: .vaccine, infections: ["Корь"])
        let mixedFact = HealthFact(
            title: "Грипп, Корь", kind: .vaccine, day: deferredDay,
            items: [canonicalFlu, manualMeasles], infections: ["Грипп", "Корь"], titleIsAutomatic: true
        )
        XCTAssertEqual(HealthLocalization.factInfections(mixedFact, bundle: en), ["Influenza", "Корь"])
        let mixedTitle = HealthLocalization.factTitle(mixedFact, bundle: en)
        XCTAssertTrue(mixedTitle.contains("Influenza") && mixedTitle.contains("Корь"), mixedTitle)
        var legacyManualPlan = manualCatalogPlan
        legacyManualPlan.infectionsAreCatalogSelections = nil
        legacyManualPlan.doseIsCatalogSelection = nil
        XCTAssertEqual(HealthLocalization.planInfections(legacyManualPlan, bundle: en), ["Грипп"])
        XCTAssertEqual(HealthLocalization.planDose(legacyManualPlan, bundle: en), "Ревакцинация")

        var unknownOptionalFact = manualFact
        unknownOptionalFact.vaccine = optionalProduct.title
        unknownOptionalFact.dose = "Доза 1"
        unknownOptionalFact.vaccineDose = nil
        unknownOptionalFact.items = [unknownOptional]
        XCTAssertEqual(HealthLocalization.factVaccine(unknownOptionalFact, bundle: en), optionalProduct.title)
        XCTAssertEqual(HealthLocalization.factDose(unknownOptionalFact, bundle: en), "Доза 1")
    }

    func testLegacyFamilyRosterStatusTextDecodesAsTypedAcceptance() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let diaryID = UUID()
        let legacy = """
        {
          "account": "dad",
          "diaryID": "\(diaryID.uuidString)",
          "sharedStore": false,
          "rows": [
            {"name": "Анна", "role": "Мама", "status": "В семье", "isCurrentUser": true},
            {"name": "Иван", "role": "Папа", "status": "Приглашение отправлено", "isCurrentUser": false}
          ]
        }
        """
        try Data(legacy.utf8).write(to: directory.appendingPathComponent("roster.json"))
        let cache = FamilyRosterCache(directory: directory)
        XCTAssertEqual(cache.entry?.rows.map(\.acceptance), [.accepted, .pending])
        let partialLive = FamilySnapshot(isOwner: true, members: [
            FamilyMember(id: "owner", name: "Анна", role: "Мама", acceptance: .accepted, isCurrentUser: true),
        ])
        XCTAssertEqual(cache.fallback(account: "dad", diaryID: diaryID, live: partialLive)?.count, 2)

        let pendingLive = FamilySnapshot(isOwner: true, members: [
            FamilyMember(id: "owner", name: "Анна", role: "Мама", acceptance: .accepted, isCurrentUser: true),
            FamilyMember(id: "pending", name: "", role: "Родитель", acceptance: .pending, isCurrentUser: false),
        ])
        // Pending rows cannot stand in for accepted participants.
        XCTAssertNil(cache.fallback(account: "dad", diaryID: diaryID, live: pendingLive))
        XCTAssertEqual(ParentRole(displayLabel: "Mom")?.label, "Мама")
        XCTAssertEqual(ParentRole(displayLabel: "Әке")?.label, "Папа")

        XCTAssertFalse(FamilyMember(id: "legacy", name: "Вы", role: "Родитель",
                                    isCurrentUser: true).hasCustomName)
        XCTAssertFalse(FamilyMember(id: "legacy", name: "Другой родитель", role: "Родитель",
                                    isCurrentUser: false).hasCustomName)
        XCTAssertTrue(FamilyMember(id: "role-name", name: "Mom", role: "Mom",
                                   isCurrentUser: true).hasCustomName)
        XCTAssertTrue(FamilyMember(id: "english-name", name: "You", role: "Родитель",
                                   isCurrentUser: true).hasCustomName)

        let roleNamed = """
        {
          "account": "dad",
          "diaryID": "\(diaryID.uuidString)",
          "sharedStore": false,
          "rows": [
            {"name": "Mom", "role": "Mom", "acceptance": "accepted", "isCurrentUser": true}
          ]
        }
        """
        try Data(roleNamed.utf8).write(to: directory.appendingPathComponent("roster.json"))
        let roleCache = FamilyRosterCache(directory: directory)
        XCTAssertEqual(roleCache.entry?.members.first?.name, "Mom")
        XCTAssertEqual(roleCache.entry?.members.first?.role, "Мама")
        XCTAssertEqual(roleCache.entry?.members.first?.hasCustomName, true)

        // Unknown additive enum values fall back per row instead of invalidating the roster.
        let futureTyped = """
        {
          "account": "dad",
          "diaryID": "\(diaryID.uuidString)",
          "sharedStore": false,
          "rows": [
            {"name": "Анна", "role": "Мама", "parentRole": "grandparent",
             "acceptance": "futureStatus", "status": "В семье", "isCurrentUser": true}
          ]
        }
        """
        try Data(futureTyped.utf8).write(to: directory.appendingPathComponent("roster.json"))
        let tolerantCache = FamilyRosterCache(directory: directory)
        XCTAssertEqual(tolerantCache.entry?.members.first?.role, "Мама")
        XCTAssertEqual(tolerantCache.entry?.rows.first?.acceptance, .accepted)

        // New cache writes retain the typed role rather than re-parsing translated text.
        let typedMember = FamilyMember(id: "owner", name: "Анна", role: "Mom",
                                       parentRole: .mother, acceptance: .accepted, isCurrentUser: true)
        let typedSnapshot = FamilySnapshot(isOwner: true, members: [typedMember])
        var typedCache = FamilyRosterCache(directory: directory)
        typedCache.reconcile(account: "dad", diaryID: diaryID, sharedStore: false,
                             read: .success(typedSnapshot), imported: true)
        let reopenedTyped = FamilyRosterCache(directory: directory)
        XCTAssertEqual(reopenedTyped.entry?.rows.first?.parentRole, .mother)
        XCTAssertEqual(reopenedTyped.entry?.rows.first?.roleLabel, "Мама")
        let encodedTyped = try String(contentsOf: directory.appendingPathComponent("roster.json"), encoding: .utf8)
        XCTAssertTrue(encodedTyped.contains("Мама"))
        XCTAssertFalse(encodedTyped.contains("Mom"))
    }

    func testHoldingGuideResourcesAreLocalized() throws {
        let ru = try localizationBundle("ru")
        let en = try localizationBundle("en-US")
        let kk = try localizationBundle("kk")
        for (bundle, locale) in [(ru, "ru-RU"), (en, "en-US"), (kk, "kk-Cyrl")] {
            let url = try XCTUnwrap(bundle.url(forResource: "poses", withExtension: "json"))
            let data = try Data(contentsOf: url)
            let catalog = try JSONDecoder().decode(HoldingGuideCatalog.self, from: data)
            XCTAssertEqual(catalog.locale, locale)
            XCTAssertEqual(catalog.schemaVersion, 2)
            XCTAssertFalse(catalog.poses.isEmpty)
        }
        let ruCatalog = try JSONDecoder().decode(
            HoldingGuideCatalog.self, from: Data(contentsOf: XCTUnwrap(ru.url(
                forResource: "poses",
                withExtension: "json"
            )))
        )
        let enCatalog = try JSONDecoder().decode(
            HoldingGuideCatalog.self, from: Data(contentsOf: XCTUnwrap(en.url(
                forResource: "poses",
                withExtension: "json"
            )))
        )
        XCTAssertEqual(ruCatalog.title, "Как держать малыша")
        XCTAssertNotEqual(enCatalog.title, ruCatalog.title)
        XCTAssertEqual(ruCatalog.poses.map(\.id), enCatalog.poses.map(\.id))
        var westCalendar = Calendar(identifier: .gregorian)
        westCalendar.timeZone = TimeZone(secondsFromGMT: -8 * 3600) ?? .gmt
        let dateLabel = HoldingGuideDateFormat.label(
            from: "2026-01-01", locale: Locale(identifier: "en_US"), calendar: westCalendar
        )
        XCTAssertTrue(dateLabel.contains("2026") && dateLabel.contains("1"), dateLabel)
        XCTAssertEqual(
            HoldingGuideDateFormat.label(
                from: "2026-x-01-01",
                locale: Locale(identifier: "en_US"),
                calendar: westCalendar
            ),
            "2026-x-01-01"
        )
    }

    func testPluralCatalogAndFractionalWeightInput() throws {
        let en = try localizationBundle("en-US")
        let ru = try localizationBundle("ru")
        let enHours = String(localized: "\(1) часа", bundle: en)
        let enCombined = String(localized: "\(enHours) \(1) минуты", bundle: en)
        XCTAssertEqual(enHours, "1 hour")
        XCTAssertEqual(enCombined, "1 hour 1 minute")
        XCTAssertEqual(String(localized: "Через \(enCombined)", bundle: en), "In 1 hour 1 minute")
        let ruHours = String(localized: "\(1) часа", bundle: ru)
        let ruCombined = String(localized: "\(ruHours) \(1) минуты", bundle: ru)
        XCTAssertEqual(ruCombined, "1 час 1 минуту")
        XCTAssertEqual(String(localized: "Через \(ruCombined)", bundle: ru), "Через 1 час 1 минуту")
        XCTAssertEqual(FeedingReminderService.intervalLabel(60), "1 час")
        XCTAssertEqual(FeedingReminderService.intervalLabel(120), "2 часа")
        XCTAssertEqual(FeedingReminderService.intervalLabel(180), "3 часа")
        XCTAssertEqual(FeedingReminderService.intervalLabel(300), "5 часов")
        XCTAssertEqual(FeedingReminderService.intervalLabel(125), "2 часа 5 минут")
        let feedingBody = FeedingReminderNotification.bodyText(minutes: 125)
        XCTAssertEqual(feedingBody.key, "notification.feeding.elapsed.hoursMinutes")
        XCTAssertEqual(feedingBody.arguments as? [String], ["2", "5"])
        XCTAssertEqual(localized(feedingBody.key, in: en), "It has been %@ hr %@ min since the last feeding.")
        XCTAssertEqual(
            String(localized: FeedingReminderNotification.alertBody(minutes: 125)),
            "После последнего кормления прошло 2 ч 5 мин."
        )
        let deLocale = Locale(identifier: "en_DE")
        var fixedCalendar = Calendar(identifier: .gregorian)
        fixedCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let afternoon = try XCTUnwrap(fixedCalendar.date(
            from: DateComponents(year: 2026, month: 12, day: 21, hour: 14, minute: 5)
        ))
        let time = afternoon.formatted(Date.FormatStyle(
            date: .omitted, time: .shortened, locale: deLocale,
            calendar: fixedCalendar, timeZone: fixedCalendar.timeZone
        ))
        XCTAssertTrue(time.contains("14:05"), time)
        XCTAssertFalse(time.contains("AM") || time.contains("PM"), time)
        let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0 ... 2))
        let weight = Measurement(value: 4250.5, unit: UnitMass.grams)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: number)
                .locale(deLocale))
        XCTAssertTrue(weight.contains("4.250,5"), weight)
        XCTAssertEqual(
            ChildMeasurement.editorText(value: 4250.5, locale: deLocale),
            "4250,5"
        )
        XCTAssertEqual(ChildMeasurement.editorValue("4.25", locale: deLocale), 4.25)
        XCTAssertEqual(ChildMeasurement.editorValue("4250,5", locale: deLocale), 4250.5)
        XCTAssertNil(ChildMeasurement.editorValue("4.2.5", locale: deLocale))
        XCTAssertNil(ChildMeasurement.editorValue("12abc", locale: deLocale))
        let englishLocale = Locale(identifier: "en_US")
        XCTAssertEqual(ChildMeasurement.editorValue("4,25", locale: englishLocale), 4.25)
        for invalid in ["4.2.5", "12abc", "4..25", "1e", "1e+", "4-2", "4.250,5", "12²"] {
            XCTAssertNil(ChildMeasurement.editorValue(invalid, locale: englishLocale), invalid)
        }
        let arabicLocale = Locale(identifier: "ar_SA")
        let arabicText = ChildMeasurement.editorText(value: 4250.5, locale: arabicLocale)
        XCTAssertEqual(ChildMeasurement.editorValue(arabicText, locale: arabicLocale), 4250.5)
        XCTAssertEqual(
            ChildMeasurement.convertedWeightText("4,25", toKilograms: true),
            ChildMeasurement.editorText(value: 0.00425)
        )
        XCTAssertEqual(
            ChildMeasurement.convertedWeightText("4.25", toKilograms: false),
            ChildMeasurement.editorText(value: 4250)
        )
        XCTAssertEqual(HealthPlanCount.label(1), "1 пункт")
        XCTAssertEqual(HealthPlanCount.label(2), "2 пункта")
        XCTAssertEqual(HealthPlanCount.label(5), "5 пунктов")
    }
}

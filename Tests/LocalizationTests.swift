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
                       "Take a photo of your baby and add it to the shared family diary.")
        XCTAssertEqual(
            en.localizedString(forKey: "NSCalendarsFullAccessUsageDescription", value: nil, table: "InfoPlist"),
            "Choose an existing calendar event to link to a visit in the Health section."
        )
        XCTAssertEqual(en.localizedString(forKey: "NSPhotoLibraryAddUsageDescription", value: nil, table: "InfoPlist"),
                       "Save photos and videos to Photos on this iPhone.")
        XCTAssertEqual(kk.localizedString(forKey: "NSCameraUsageDescription", value: nil, table: "InfoPlist"),
                       "Сәбиді суретке түсіріп, отбасылық күнделікке қосу үшін.")
        XCTAssertEqual(localized("Дневник Малыша.json", in: en), "Malysh Diary.json")
        XCTAssertEqual(localized("Дневник за период.json", in: en), "Period Diary.json")
        XCTAssertEqual(localized("Отчёт для педиатра.pdf", in: en), "Pediatrician Report.pdf")
        XCTAssertEqual(localized("Фото достижения", in: en), "Milestone photo")
        XCTAssertEqual(localized("Целый год твоих улыбок, открытий и наших первых разов.", in: kk),
                       "Сенің күлкіңнің, жаңалықтарыңның және біздің алғашқы сәттеріміздің бүтін бір жылы.")
        XCTAssertEqual(localized("Желание загадано\u{00a0}✨", in: en), "Wish made\u{00a0}✨")

        XCTAssertEqual(localized("Язык", in: en), "Language")
        XCTAssertEqual(localized("Язык", in: kk), "Тіл")
        XCTAssertEqual(localized("Язык интерфейса выбирается в настройках iOS.", in: en),
                       "The interface language is selected in iOS Settings.")
        XCTAssertEqual(localized("Ед.", in: en), "units")
        XCTAssertEqual(localized("%@ %lld сек", in: en), "%@ %lld sec")
        XCTAssertEqual(localized("Введите положительное конечное значение.", in: en),
                       "Enter a positive finite value.")
        XCTAssertEqual(localized("Введите положительное конечное значение.", in: kk),
                       "Оң ақырлы мән енгізіңіз.")
        XCTAssertEqual(localized("notification.partner.title", in: en), "Malysh")
        XCTAssertEqual(localized("notification.partner.generic.sleep.started", in: en), "Sleep started")
        XCTAssertEqual(localized("notification.partner.generic.sleep.started", in: kk), "Ұйқы басталды")
        XCTAssertEqual(localized("Вес", in: en), "Weight")
        XCTAssertEqual(localized("Вес", in: kk), "Салмақ")
        XCTAssertEqual(localized("Не удалось включить iCloud. Повторите попытку.", in: en),
                       "Couldn't turn on iCloud. Try again.")
        XCTAssertEqual(localized("Включите «Синхронизация через iCloud» в настройках «Малыша».", in: en),
                       "Turn on “iCloud sync” in Malysh settings.")
        XCTAssertEqual(localized("Отправить ${profile} на сервер (период: ${period})", in: en),
                       "Send ${profile} to the server (period: ${period})")
        XCTAssertEqual(localized("Первый день рождения! 🎉", in: kk), "Тұңғыш туған күн! 🎉")

        let bottle = CareEvent(babyID: UUID(), kind: .bottle, volumeML: 120)
        let bottleChange = PartnerEventChange(event: bottle, transition: .created, role: .mother)
        XCTAssertEqual(bottleChange.notificationText.key,
                       "notification.partner.local.mother.bottle.recordedWithVolume")
        XCTAssertEqual(bottleChange.notificationText.arguments as? [String], ["120"])
        let sleep = CareEvent(babyID: UUID(), kind: .sleep)
        let sleepChange = PartnerEventChange(event: sleep, transition: .created, role: .father)
        XCTAssertEqual(sleepChange.notificationText.key, "notification.partner.father.sleep.started")
        XCTAssertEqual(localized(sleepChange.notificationText.key, in: en), "Dad started sleep")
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

        let optionalProduct = try XCTUnwrap(HealthOptionalVaccineCatalog.russian?.product(id: "rotateq"))
        var optionalItem = HealthPlanItem(
            key: "optional-vaccine:rotavirus:rotateq:primary:1", title: optionalProduct.title, kind: .vaccine,
            infections: [optionalProduct.direction.title], dose: "Доза 1", source: optionalProduct.source
        )
        optionalItem.vaccineDose = HealthVaccineDose(
            direction: optionalProduct.direction, productID: "rotateq", schemeID: "primary",
            ordinal: 1, rulesVersion: 1
        )
        XCTAssertEqual(HealthLocalization.planTitle(optionalItem, bundle: en), "RotaTeq")
        XCTAssertEqual(HealthLocalization.planInfections(optionalItem, bundle: en), ["Rotavirus infection"])
        XCTAssertEqual(MedicalVisit(title: optionalItem.title, start: Date(), items: [optionalItem])
            .displayTitle(in: en), "RotaTeq")
        let manualFact = HealthFact(
            title: optionalProduct.title, kind: .vaccine, day: deferredDay,
            infections: [optionalProduct.direction.title], vaccine: optionalProduct.title,
            dose: "Доза 1", titleIsAutomatic: true
        )
        XCTAssertEqual(HealthLocalization.factTitle(manualFact, bundle: en), "RotaTeq")
        var structuredManualFact = manualFact
        structuredManualFact.vaccineDose = HealthVaccineDose(
            direction: optionalProduct.direction, productID: "rotateq", schemeID: "manual",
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
        let userVisit = MedicalVisit(title: "Визит", start: Date(), titleIsAutomatic: false)
        XCTAssertEqual(userVisit.displayTitle(in: en), "Визит")
        var manualLinkedVisit = visit
        manualLinkedVisit.titleIsAutomatic = false
        XCTAssertEqual(manualLinkedVisit.displayTitle(in: en), canonical.title)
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
        XCTAssertEqual(ChildMeasurement.convertedWeightText("4,25", toKilograms: true), "0.00425")
        XCTAssertEqual(ChildMeasurement.convertedWeightText("4.25", toKilograms: false), "4250.0")
        XCTAssertEqual(HealthPlanCount.label(1), "1 пункт")
        XCTAssertEqual(HealthPlanCount.label(2), "2 пункта")
        XCTAssertEqual(HealthPlanCount.label(5), "5 пунктов")
    }
}

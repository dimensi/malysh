import XCTest

@MainActor
final class HealthNavigationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // HE-ARCH: archive remains reachable and offers alternatives without a simulator camera.
    func testMedicalArchiveShowsInboxAndCameraFallback() {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)
        let archive = app.descendants(matching: .any).matching(identifier: "health.home.archive").firstMatch
        scrollToAndTap(archive, in: app)
        XCTAssertTrue(app.navigationBars["Медицинский архив"].waitUntilExists())
        XCTAssertTrue(app.staticTexts["В архиве пока нет документов."].waitUntilExists())
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "medical-archive-empty"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["health.archive.add"].tap()
        let scan = app.buttons["health.archive.scan"]
        XCTAssertTrue(scan.waitUntilHittable())
        scan.tap()
        XCTAssertTrue(app.alerts["Камера недоступна"].waitUntilExists())
        XCTAssertTrue(app.staticTexts["Можно выбрать документ из Фото или Файлов."].exists)
    }

    // HE-ARCH: a synthetic original remains in the inbox until explicit review and survives relaunch.
    func testMedicalArchiveReviewsSyntheticDocumentAndReopens() {
        let app = launch(["--health-navigation-fixture", "--medical-archive-fixture"])
        openHealthHome(app)
        scrollToAndTap(app.descendants(matching: .any).matching(identifier: "health.home.archive").firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Входящие · На проверке"].waitUntilExists())
        let inbox = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        inbox.name = "medical-archive-synthetic-inbox"
        inbox.lifetime = .keepAlways
        add(inbox)
        scrollToAndTap(app.staticTexts["Скан документа"], in: app)
        XCTAssertTrue(app.navigationBars["Документ"].waitUntilExists())
        let save = app.buttons["Подтвердить и сохранить"]
        XCTAssertTrue(save.waitUntilHittable(timeout: 20))
        let detail = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        detail.name = "medical-archive-synthetic-review"
        detail.lifetime = .keepAlways
        add(detail)
        save.tap()
        XCTAssertTrue(app.navigationBars["Медицинский архив"].waitUntilExists())
        XCTAssertFalse(app.staticTexts["Входящие · На проверке"].exists)
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing"])
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))
        openHealthHome(app)
        scrollToAndTap(app.descendants(matching: .any).matching(identifier: "health.home.archive").firstMatch, in: app)
        scrollToAndTap(app.staticTexts["Другое"], in: app)
        XCTAssertTrue(app.staticTexts["Скан документа"].waitUntilExists())
        let filed = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        filed.name = "medical-archive-synthetic-filed"
        filed.lifetime = .keepAlways
        add(filed)
    }

    // HE-ARCH: a failed import can be discarded only after confirmation, without deleting healthy originals.
    func testMedicalArchiveUnavailableEntryRequiresConfirmation() {
        let app = launch(["--health-navigation-fixture", "--medical-archive-fixture",
                          "--medical-archive-damaged-fixture"])
        openHealthHome(app)
        scrollToAndTap(app.descendants(matching: .any).matching(identifier: "health.home.archive").firstMatch, in: app)
        let unavailable = app.buttons.containing(.staticText, identifier: "Недоступный документ").firstMatch
        XCTAssertTrue(unavailable.waitUntilHittable())
        unavailable.tap()
        let alert = app.alerts["Удалить недоступный документ?"]
        XCTAssertTrue(alert.waitUntilExists())
        alert.buttons["Отмена"].tap()
        XCTAssertTrue(unavailable.exists)
        unavailable.tap()
        XCTAssertTrue(alert.waitUntilExists())
        alert.buttons["Удалить"].tap()
        XCTAssertTrue(app.staticTexts["Скан документа"].waitUntilExists())
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: unavailable)
        waitForExpectations(timeout: 10)
    }

    /// HE-ARCH / DR: an ambiguous removal stays available after relaunch without the old diary.
    func testMedicalArchiveDeferredEraseRequiresConfirmationAfterRelaunch() {
        let app = launch(["--health-navigation-fixture", "--medical-archive-fixture",
                          "--medical-archive-deletion-fixture"])
        openDiaryManagement(app)
        let button = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "diary.archive.erase."))
            .firstMatch
        XCTAssertTrue(button.waitUntilHittable(timeout: 10))
        button.tap()
        let alert = app.alerts["Удалить отмеченные файлы?"]
        XCTAssertTrue(alert.waitUntilExists())
        alert.buttons["Отмена"].tap()
        XCTAssertTrue(button.exists)
        app.buttons["diary.reset"].tap()
        let reset = app.alerts["Начать заново?"]
        XCTAssertTrue(reset.waitUntilExists())
        reset.buttons["diary.reset.confirm"].firstMatch.tap()
        let welcomeCleanup = app.buttons["onboarding.archive.erase"]
        XCTAssertTrue(welcomeCleanup.waitUntilHittable(timeout: 15))
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing"])
        app.launch()
        XCTAssertTrue(welcomeCleanup.waitUntilHittable(timeout: 15))
        welcomeCleanup.tap()
        XCTAssertTrue(button.waitUntilHittable(timeout: 10))
        XCTAssertTrue(app.staticTexts["Скан документа"].waitUntilExists())
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "medical-archive-deferred-erase"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        button.tap()
        XCTAssertTrue(alert.waitUntilExists())
        alert.buttons["Удалить"].tap()
        XCTAssertTrue(button.waitUntilGone(timeout: 10))
    }

    private func openDiaryManagement(_ app: XCUIApplication) {
        app.buttons["settings.open"].tap()
        let manage = app.buttons["diary.manage"]
        scrollToAndTap(manage, in: app)
        XCTAssertTrue(app.navigationBars["Дневники"].waitUntilExists())
    }

    // HE-N: placement changes only after settings dismiss; general settings keeps the current tab.
    func testHealthTabPlacementAppliesAfterDismissal() throws {
        let app = launch(["--health-navigation-fixture"])
        let tabs = app.tabBars.buttons
        XCTAssertEqual(tabs.count, 4)

        app.tabBars.buttons["Малыш"].tap()
        let profile = app.buttons["health.profile"]
        XCTAssertTrue(profile.waitUntilHittable())
        profile.tap()
        let home = app.descendants(matching: .any).matching(identifier: "health.home").firstMatch
        XCTAssertTrue(home.waitUntilExists())
        XCTAssertTrue(tabs["Малыш"].isSelected)

        tabs["Сегодня"].tap()
        XCTAssertTrue(tabs["Сегодня"].isSelected)
        app.buttons["settings.open"].tap()
        let settings = app.navigationBars["Настройки"]
        XCTAssertTrue(settings.waitUntilExists())
        scrollToAndTap(app.buttons["health.settings"], in: app)

        let separateTab = app.switches["health.separateTab"]
        XCTAssertTrue(separateTab.waitUntilExists())
        toggle(separateTab).tap()
        XCTAssertTrue(waitForValue(separateTab, "1"))
        XCTAssertEqual(tabs.count, 4)
        XCTAssertFalse(tabs["Здоровье"].exists)

        app.buttons["settings.done"].firstMatch.tap()
        XCTAssertTrue(settings.waitUntilGone())
        XCTAssertTrue(tabs["Здоровье"].waitUntilHittable())
        XCTAssertEqual(tabs.count, 5)
        XCTAssertTrue(tabs["Сегодня"].isSelected)

        tabs["Здоровье"].tap()
        XCTAssertTrue(home.waitUntilExists(timeout: 5))
        XCTAssertTrue(tabs["Здоровье"].isSelected)

        let more = app.navigationBars["Здоровье"].buttons["health.home.more"]
        XCTAssertTrue(more.waitUntilHittable())
        more.tap()
        let healthSettingsLink = app.buttons["Настройки здоровья"]
        XCTAssertTrue(healthSettingsLink.waitUntilHittable(timeout: 5))
        healthSettingsLink.tap()
        let healthSettings = app.navigationBars["Настройки здоровья"]
        XCTAssertTrue(healthSettings.waitUntilExists())
        let separateSwitch = app.switches["health.separateTab"]
        XCTAssertTrue(separateSwitch.waitUntilExists())
        XCTAssertEqual(separateSwitch.value as? String, "1")
        toggle(separateSwitch).tap()
        XCTAssertTrue(waitForValue(separateSwitch, "0"))
        XCTAssertEqual(tabs.count, 5)

        let done = app.buttons["health.settings.done"]
        XCTAssertTrue(done.waitUntilHittable())
        done.tap()
        XCTAssertTrue(healthSettings.waitUntilGone())
        XCTAssertEqual(tabs.count, 4)
        XCTAssertTrue(tabs["Малыш"].isSelected)
        XCTAssertTrue(home.waitUntilExists())

        let visitURL = try XCTUnwrap(URL(
            string: "malysh://health/visits/11111111-1111-4111-8111-111111111111"
                + "?baby=22222222-2222-4222-8222-222222222222"
        ))
        XCUIDevice.shared.system.open(visitURL)
        XCTAssertTrue(app.navigationBars["Визит"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Контрольный визит"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(
            identifier: "health.visit.detail.22222222-2222-4222-8222-222222222222."
                + "11111111-1111-4111-8111-111111111111"
        ).firstMatch.waitUntilExists(timeout: 5))
        XCTAssertTrue(tabs["Малыш"].isSelected)
    }

    // PL: a locked cold visit link shows only the paywall, and dismissing it does not open the visit.
    func testLockedHealthRejectsColdVisitLink() throws {
        let app = testApplication()
        let visitURL = try XCTUnwrap(URL(
            string: "malysh://health/visits/11111111-1111-4111-8111-111111111111"
                + "?baby=22222222-2222-4222-8222-222222222222"
        ))
        app.launchArguments = testLaunchArguments([
            "--ui-testing",
            "--reset-data",
            "--health-navigation-fixture",
            "--pro-locked",
        ])
        try app.open(visitURL)

        let dismiss = app.buttons["diary.pro.dismiss"]
        XCTAssertTrue(dismiss.waitUntilHittable(timeout: 10))
        let visitTitle = app.staticTexts["Контрольный визит"]
        let visitBar = app.navigationBars["Визит"]
        let namedVisitBar = app.navigationBars["Контрольный визит"]
        let healthHome = app.descendants(matching: .any).matching(identifier: "health.home").firstMatch
        XCTAssertFalse(visitBar.exists)
        XCTAssertFalse(namedVisitBar.exists)
        XCTAssertFalse(visitTitle.exists)
        XCTAssertFalse(healthHome.exists)
        XCTAssertFalse(app.navigationBars["Здоровье"].exists)

        dismiss.tap()
        XCTAssertTrue(dismiss.waitUntilGone())
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists())
        XCTAssertFalse(visitBar.exists)
        XCTAssertFalse(namedVisitBar.exists)
        XCTAssertFalse(visitTitle.exists)
        XCTAssertFalse(healthHome.exists)
        XCTAssertTrue(app.tabBars.buttons["Сегодня"].isSelected)

        let delayedVisit = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true"), object: visitBar
        )
        let delayedHealth = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true"), object: healthHome
        )
        delayedVisit.isInverted = true
        delayedHealth.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [delayedVisit, delayedHealth], timeout: 1), .completed)
        XCTAssertFalse(visitBar.exists)
        XCTAssertFalse(healthHome.exists)
    }

    /// HE-V / HE-DRAFT: recover the last input after background and relaunch, then save exactly once.
    func testVaccinationCreateAndDeleteFromHistory() {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)

        let add = app.navigationBars["Здоровье"].buttons["Добавить"]
        XCTAssertTrue(add.waitUntilHittable())
        add.tap()
        let vaccination = app.buttons["Прививка"]
        XCTAssertTrue(vaccination.waitUntilHittable())
        vaccination.tap()
        let choiceBar = app.navigationBars["Прививка"]
        XCTAssertTrue(choiceBar.waitUntilExists())

        let otherVaccine = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Ввести своё название")
        ).firstMatch
        scrollToAndTap(otherVaccine, in: app)

        let title = "UI Test Vaccine"
        let name = app.textFields["Название прививки"]
        XCTAssertTrue(name.waitUntilHittable())
        name.tap()
        name.typeText(title)
        XCUIDevice.shared.press(.home)
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--health-navigation-fixture"])
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))
        openHealthHome(app)
        XCTAssertTrue(add.waitUntilHittable())
        add.tap()
        XCTAssertTrue(vaccination.waitUntilHittable())
        vaccination.tap()
        let recovery = app.alerts["Незаконченная форма"]
        XCTAssertTrue(recovery.waitUntilExists())
        recovery.buttons["Продолжить заполнение"].tap()
        XCTAssertTrue(name.waitUntilExists())
        XCTAssertEqual(name.value as? String, title)
        let save = app.buttons["health.fact.save"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(save.waitUntilGone())

        scrollToAndTap(app.buttons["health.home.history"], in: app)
        let historyBar = app.navigationBars["История"]
        XCTAssertTrue(historyBar.waitUntilExists())
        let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(row.waitUntilHittable())
        XCTAssertEqual(app.collectionViews.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", title)
        ).count, 1)

        row.tap()
        let details = app.navigationBars["Прививка"]
        XCTAssertTrue(details.waitUntilExists())
        XCTAssertTrue(app.staticTexts[title].exists)
        details.buttons["Удалить"].tap()
        let confirmation = app.alerts["Удалить запись?"]
        XCTAssertTrue(confirmation.waitUntilExists())
        confirmation.buttons["Удалить"].tap()
        XCTAssertTrue(historyBar.waitUntilExists())
        XCTAssertTrue(row.waitUntilGone())
    }

    // HE-V: a calendar vaccination records paper-certificate fields, note and reaction.
    func testVaccinationFromCalendarRecordsPaperCertificateFields() throws {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)

        scrollToAndTap(app.buttons["health.home.vaccine"], in: app)
        XCTAssertTrue(app.navigationBars["Прививки"].waitUntilExists())
        let vaccineRow = app.buttons.matching(
            NSPredicate(format: "label == %@", "Вакцинация против вирусного гепатита B")
        ).firstMatch
        XCTAssertTrue(vaccineRow.waitUntilHittable())
        vaccineRow.tap()

        // HE-F: an inline draft must not disappear when leaving the plan.
        let planNote = app.textFields["health.plan.note"]
        scrollToAndTap(planNote, in: app)
        planNote.typeText("Черновик плана")
        let leaveNote = app.buttons["health.plan.note.back"]
        XCTAssertTrue(leaveNote.waitUntilHittable())
        leaveNote.tap()
        let discardNote = app.buttons["Закрыть без сохранения"]
        XCTAssertTrue(discardNote.waitUntilHittable())
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.8)).tap()
        XCTAssertTrue(discardNote.waitUntilGone())
        XCTAssertEqual(planNote.value as? String, "Черновик плана")

        let healthURL = try XCTUnwrap(URL(
            string: "malysh://health?baby=22222222-2222-4222-8222-222222222222"
        ))
        XCUIDevice.shared.system.open(healthURL)
        XCTAssertTrue(leaveNote.waitUntilHittable())
        XCTAssertEqual(planNote.value as? String, "Черновик плана")
        leaveNote.tap()
        XCTAssertTrue(discardNote.waitUntilHittable())
        discardNote.tap()
        XCTAssertTrue(app.navigationBars["Здоровье"].waitUntilExists())
        scrollToAndTap(app.buttons["health.home.vaccine"], in: app)
        XCTAssertTrue(app.navigationBars["Прививки"].waitUntilExists())

        XCTAssertTrue(vaccineRow.waitUntilHittable())
        vaccineRow.tap()
        XCTAssertTrue(planNote.waitUntilExists())
        let emptyNote = planNote.value as? String ?? ""
        XCTAssertTrue(emptyNote.isEmpty || emptyNote == planNote.placeholderValue)
        scrollToAndTap(planNote, in: app)
        planNote.typeText("Заметка плана")
        let savePlanNote = app.buttons["Сохранить заметку"]
        scrollToAndTap(savePlanNote, in: app)
        XCTAssertTrue(savePlanNote.waitUntilGone())
        let planBar = app.navigationBars["Прививка"]
        let backToVaccines = planBar.buttons["Прививки"]
        XCTAssertTrue(backToVaccines.waitUntilHittable())
        backToVaccines.tap()
        XCTAssertTrue(vaccineRow.waitUntilHittable())
        vaccineRow.tap()
        XCTAssertEqual(planNote.value as? String, "Заметка плана")
        scrollToAndTap(app.buttons["Очистить заметку"], in: app)
        scrollToAndTap(savePlanNote, in: app)
        XCTAssertTrue(savePlanNote.waitUntilGone())

        let primary = app.buttons["health.plan.primary"]
        XCTAssertTrue(primary.waitUntilHittable())
        XCTAssertTrue(primary.label.contains("Отметить прививку"), "Календарный пункт не должен быть привязан к визиту")
        primary.tap()

        let formBar = app.navigationBars["Прививка"]
        XCTAssertTrue(formBar.waitUntilExists())
        XCTAssertTrue(app.staticTexts["Вирусный гепатит B"].waitUntilExists())
        XCTAssertFalse(app.textFields["Название прививки"].exists)

        openFormPicker(app, labelContains: "Препарат", title: "Препарат", searchPrompt: "БЦЖ-М", result: "БЦЖ-М")
        XCTAssertTrue(row(app, labelContains: "БЦЖ-М").waitUntilExists())

        // БЦЖ-М does not cover hepatitis B: a non-blocking composition warning appears,
        // while saving stays available.
        let mismatch = identifierRow(app, "health.fact.vaccineMismatch")
        scrollToVisible(mismatch, in: app)
        XCTAssertTrue(mismatch.exists, "Ожидалось предупреждение о несовпадении состава препарата")
        XCTAssertTrue(mismatch.label.contains("не защищает"), mismatch.label)

        let lot = app.textFields["health.fact.lot"]
        scrollToAndTap(lot, in: app)
        lot.typeText("A123")
        dismissKeyboard(app)

        let dose = app.textFields["health.fact.administeredDose"]
        scrollToAndTap(dose, in: app)
        dose.typeText("0.5")
        dismissKeyboard(app)

        let doseUnit = app.buttons["health.fact.doseUnit"]
        scrollToAndTap(doseUnit, in: app)
        let milliliter = app.buttons["мл"]
        XCTAssertTrue(milliliter.waitUntilHittable())
        milliliter.tap()
        XCTAssertTrue(formBar.waitUntilExists())
        let doseUnitButton = app.buttons["health.fact.doseUnit"]
        XCTAssertTrue(doseUnitButton.waitUntilExists())
        XCTAssertEqual(doseUnitButton.value as? String, "мл")

        openFormPicker(app, labelContains: "Клиника", title: "Клиника", result: "Северный сад")
        XCTAssertTrue(row(app, labelContains: "Северный сад").waitUntilExists())

        openFormPicker(app, labelContains: "Врач", title: "Врач", searchPrompt: "Иванова", result: "Иванова")
        XCTAssertTrue(row(app, labelContains: "Иванова").waitUntilExists())

        let manufacturer = app.textFields["health.fact.manufacturer"]
        scrollToAndTap(manufacturer, in: app)
        manufacturer.typeText("Производитель из сертификата")
        dismissKeyboard(app)
        let reaction = app.textFields["health.fact.reaction"]
        scrollToAndTap(reaction, in: app)
        reaction.typeText("Покраснение")
        dismissKeyboard(app)
        XCTAssertFalse(app.buttons["Указать производителя"].exists)
        XCTAssertFalse(app.buttons["Указать реакцию"].exists)
        XCTAssertFalse(app.buttons["Добавить заметку"].exists)
        let note = app.textFields["health.fact.note"]
        scrollToAndTap(note, in: app)
        note.typeText("Заметка из сертификата")
        dismissKeyboard(app)

        let save = app.buttons["health.fact.save"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(save.waitUntilGone())
        let viewRecord = app.buttons["health.plan.primary"]
        XCTAssertTrue(viewRecord.waitUntilHittable())
        XCTAssertEqual(viewRecord.label, "Посмотреть запись")
        viewRecord.tap()

        // The plan card and the record details share the navigation title "Прививка"; wait for a detail-only action.
        let detailsBar = app.navigationBars["Прививка"]
        XCTAssertTrue(detailsBar.buttons["Изменить"].waitUntilHittable())
        for value in [
            "БЦЖ-М", "A123", "0.5 мл", "Северный сад", "Иванова",
            "Производитель из сертификата", "Покраснение", "Заметка из сертификата",
        ] {
            scrollToVisible(row(app, labelContains: value), in: app)
            XCTAssertTrue(row(app, labelContains: value).exists, "Ожидалась строка: \(value)")
        }

        let editReaction = row(app, labelContains: "Изменить реакцию")
        scrollToAndTap(editReaction, in: app)
        let reactionBar = app.navigationBars["Реакция"]
        XCTAssertTrue(reactionBar.waitUntilExists())
        let reactionField = app.textFields["health.fact.reaction"]
        XCTAssertTrue(reactionField.waitUntilHittable())
        reactionField.tap()
        reactionField.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).press(forDuration: 1)
        let selectAll = app.menuItems.matching(
            NSPredicate(format: "label IN %@", ["Выбрать всё", "Выбрать все", "Select All"])
        ).firstMatch
        XCTAssertTrue(selectAll.waitUntilHittable(), app.debugDescription)
        selectAll.tap()
        reactionField.typeText(XCUIKeyboardKey.delete.rawValue)
        let clearedValue = reactionField.value as? String
        XCTAssertTrue(
            clearedValue == "" || (clearedValue != nil && clearedValue == reactionField.placeholderValue),
            "Поле реакции не очищено: \(reactionField.debugDescription)"
        )
        let reactionSave = reactionBar.buttons["Сохранить"]
        XCTAssertTrue(reactionSave.waitUntilEnabled())
        reactionSave.tap()
        XCTAssertTrue(reactionBar.waitUntilGone())
        let addReaction = row(app, labelContains: "Добавить реакцию")
        scrollToAndTap(addReaction, in: app)
        XCTAssertTrue(reactionBar.waitUntilExists())
        XCTAssertTrue(reactionField.waitUntilHittable())
        reactionField.tap()
        reactionField.typeText("Покраснение")
        XCTAssertTrue(reactionSave.waitUntilEnabled())
        reactionSave.tap()
        XCTAssertTrue(reactionBar.waitUntilGone())
        XCTAssertTrue(row(app, labelContains: "Покраснение").waitUntilExists())

        // HE-V: unlinking a plan item of a saved record keeps it re-linkable before saving,
        // and the recorded infections follow the new link instead of keeping the old value.
        XCTAssertTrue(detailsBar.buttons["Изменить"].waitUntilHittable())
        detailsBar.buttons["Изменить"].tap()
        let planRow = app.buttons["health.fact.planLink"]
        XCTAssertTrue(planRow.waitUntilHittable())
        planRow.tap()
        let linkBar = app.navigationBars["Связанные пункты"]
        XCTAssertTrue(linkBar.waitUntilExists())
        let selected = app.descendants(matching: .any).matching(
            NSPredicate(format: "value == %@", "Выбрано")
        ).firstMatch
        XCTAssertTrue(selected.waitUntilExists())
        let ownRowID = selected.identifier
        // The row is addressed by its identifier: the value-based query stops resolving
        // once the selection is removed.
        let ownRow = app.descendants(matching: .any).matching(identifier: ownRowID).firstMatch
        scrollToAndTap(ownRow, in: app)
        XCTAssertTrue(waitForValue(ownRow, "Не выбрано"))
        let unlink = app.buttons["health.planLink.confirm"]
        XCTAssertTrue(unlink.waitUntilHittable())
        XCTAssertTrue(unlink.label.contains("Убрать связь"), unlink.label)
        unlink.tap()
        XCTAssertTrue(app.navigationBars["Прививка"].waitUntilExists())

        // The unlinked item stays offered for re-linking until the record is saved.
        let relink = app.buttons["health.fact.planLink"]
        XCTAssertTrue(relink.waitUntilHittable())
        relink.tap()
        XCTAssertTrue(app.navigationBars["Связать с планом"].waitUntilExists())
        let offeredRow = app.descendants(matching: .any).matching(identifier: ownRowID).firstMatch
        XCTAssertTrue(offeredRow.waitUntilExists(), "Отвязанный пункт должен оставаться доступным до сохранения")
        XCTAssertTrue(waitForValue(offeredRow, "Не выбрано"))

        // Linking tuberculosis instead: БЦЖ-М covers it, so the warning disappears.
        let tbRow = identifierRow(app, "health.planLink.row.vaccine-tb-d1")
        XCTAssertTrue(tbRow.waitUntilExists(), "Пункт туберкулёза должен быть доступен в выборе")
        scrollToAndTap(tbRow, in: app)
        XCTAssertTrue(waitForValue(tbRow, "Выбрано"))
        let relinkConfirm = app.buttons["health.planLink.confirm"]
        XCTAssertTrue(relinkConfirm.waitUntilHittable())
        XCTAssertTrue(relinkConfirm.label.contains("Связать 1 пункт"), relinkConfirm.label)
        relinkConfirm.tap()
        XCTAssertTrue(app.navigationBars["Прививка"].waitUntilExists())
        XCTAssertFalse(identifierRow(app, "health.fact.vaccineMismatch").exists)
        XCTAssertTrue(app.staticTexts["Туберкулёз"].waitUntilExists())

        let saveAgain = app.buttons["health.fact.save"]
        XCTAssertTrue(saveAgain.waitUntilEnabled())
        saveAgain.tap()
        XCTAssertTrue(saveAgain.waitUntilGone())
        XCTAssertTrue(detailsBar.buttons["Изменить"].waitUntilHittable())
        scrollToVisible(row(app, labelContains: "Туберкулёз"), in: app)
        XCTAssertTrue(row(app, labelContains: "Туберкулёз").exists, "Инфекции записи должны обновиться на туберкулёз")
    }

    // HE-V: outcome records the visit vaccination and keeps the visit partially completed.
    func testVisitOutcomeRecordsVaccinationAndKeepsPartialCompletion() {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)

        let more = app.navigationBars["Здоровье"].buttons["health.home.more"]
        XCTAssertTrue(more.waitUntilHittable())
        more.tap()
        let visitsLink = app.buttons["Мои визиты"]
        XCTAssertTrue(visitsLink.waitUntilHittable())
        visitsLink.tap()
        XCTAssertTrue(app.navigationBars["Мои визиты"].waitUntilExists())

        let visitRow = row(app, labelContains: "Прививочный приём")
        scrollToAndTap(visitRow, in: app)
        let visitBar = app.navigationBars["Визит"]
        XCTAssertTrue(visitBar.waitUntilExists())

        let outcome = app.buttons["Записать результат"]
        XCTAssertTrue(outcome.waitUntilHittable())
        outcome.tap()
        let outcomeBar = app.navigationBars["Результат визита"]
        XCTAssertTrue(outcomeBar.waitUntilExists())

        let pediatrician = identifierRow(app, "health.outcome.item.doctor-pediatrician-1m")
        XCTAssertTrue(pediatrician.waitUntilHittable())
        pediatrician.tap()
        XCTAssertTrue(waitForValue(pediatrician, "Выбрано"))
        XCTAssertTrue(identifierRow(app, "health.outcome.item.doctor-neurologist-3m").waitUntilExists())

        let vaccineRow = identifierRow(app, "health.outcome.vaccine.fixture-vaccine-hb-d2")
        scrollToAndTap(vaccineRow, in: app)
        let vaccineFormBar = app.navigationBars["Прививка"]
        XCTAssertTrue(vaccineFormBar.waitUntilExists())
        XCTAssertTrue(app.staticTexts["Вирусный гепатит B"].waitUntilExists())
        scrollToVisible(row(app, labelContains: "Северный сад"), in: app)
        XCTAssertTrue(row(app, labelContains: "Северный сад").exists)
        scrollToVisible(row(app, labelContains: "Петрова"), in: app)
        XCTAssertTrue(row(app, labelContains: "Петрова").exists)

        let save = app.buttons["health.fact.save"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(vaccineFormBar.waitUntilGone())
        XCTAssertTrue(outcomeBar.waitUntilExists())
        XCTAssertTrue(row(app, labelContains: "Записано").waitUntilExists())

        let outcomeSave = outcomeBar.buttons["Сохранить"]
        XCTAssertTrue(outcomeSave.waitUntilEnabled())
        outcomeSave.tap()
        XCTAssertTrue(outcomeBar.waitUntilGone())
        XCTAssertTrue(visitBar.waitUntilExists())

        scrollToVisible(row(app, labelContains: "Осмотр"), in: app)
        XCTAssertTrue(row(app, labelContains: "Осмотр").exists, "Ожидался записанный осмотр в «Что сделали»")
        scrollToVisible(row(app, labelContains: "Частично выполнен"), in: app)
        XCTAssertTrue(row(app, labelContains: "Частично выполнен").exists)

        let refine = row(app, labelContains: "Уточнить результат")
        scrollToAndTap(refine, in: app)
        XCTAssertTrue(outcomeBar.waitUntilExists())
        XCTAssertTrue(row(app, labelContains: "Вирусный гепатит B").waitUntilExists())
        XCTAssertTrue(row(app, labelContains: "Записано").exists)
        XCTAssertTrue(identifierRow(app, "health.outcome.item.doctor-pediatrician-1m").exists)
        XCTAssertTrue(identifierRow(app, "health.outcome.item.doctor-neurologist-3m").exists)
        outcomeBar.buttons["Отмена"].tap()
        XCTAssertTrue(outcomeBar.waitUntilGone())
        XCTAssertTrue(visitBar.waitUntilExists())
    }

    // HE-N: a missing birth date offers the action, and saving it recalculates the calendar.
    func testBirthDateMissingShowsActionAndRecalculatesCalendar() {
        let app = launch(["--health-no-birthday-fixture"])
        openHealthHome(app)

        let setBirthDate = app.buttons["health.birthdate.set"]
        XCTAssertTrue(setBirthDate.waitUntilExists())
        scrollToAndTap(setBirthDate, in: app)
        let birthBar = app.navigationBars["Дата рождения"]
        XCTAssertTrue(birthBar.waitUntilExists())
        XCTAssertTrue(app.datePickers.firstMatch.waitUntilExists() || app.staticTexts["Дата рождения"]
            .waitUntilExists())
        let save = app.buttons["health.birthdate.save"]
        XCTAssertTrue(save.waitUntilHittable())
        save.tap()
        XCTAssertTrue(birthBar.waitUntilGone())
        XCTAssertTrue(setBirthDate.waitUntilGone(timeout: 10))

        scrollToAndTap(app.buttons["health.home.vaccine"], in: app)
        XCTAssertTrue(app.navigationBars["Прививки"].waitUntilExists())
        XCTAssertFalse(app.buttons["health.birthdate.set"].exists)
        let hepatitis = app.buttons.matching(
            NSPredicate(format: "label == %@", "Вакцинация против вирусного гепатита B")
        ).firstMatch
        scrollToVisible(hepatitis, in: app)
        XCTAssertTrue(hepatitis.waitUntilExists())

        // This fixture has a clinic but no facts or visits with saved doctors.
        scrollToAndTap(hepatitis, in: app)
        XCTAssertTrue(app.navigationBars["Прививка"].waitUntilExists())
        scrollToAndTap(app.buttons["health.plan.primary"], in: app)
        XCTAssertTrue(app.navigationBars["Прививка"].waitUntilExists())
        openFormPicker(app, labelContains: "Врач", title: "Врач", searchPrompt: "Иванова",
                       result: "Иванова", expectsEmptyDoctorSearch: true)
        XCTAssertTrue(row(app, labelContains: "Иванова").waitUntilExists())
    }

    // HE-V: a standalone vaccination keeps its automatically generated title in sync with the drug.
    func testStandaloneVaccineDrugChangeUpdatesAutomaticTitle() {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)

        let add = app.navigationBars["Здоровье"].buttons["Добавить"]
        XCTAssertTrue(add.waitUntilHittable())
        add.tap()
        let vaccination = app.buttons["Прививка"]
        XCTAssertTrue(vaccination.waitUntilHittable())
        vaccination.tap()

        let search = app.textFields["health.vaccine.search"]
        XCTAssertTrue(search.waitUntilHittable())
        search.tap()
        search.typeText("Пентаксим")
        let pentaxim = app.buttons["health.vaccine.drug.pentaxim"]
        XCTAssertTrue(pentaxim.waitUntilHittable())
        pentaxim.tap()

        let formBar = app.navigationBars["Прививка"]
        XCTAssertTrue(formBar.waitUntilExists())
        let title = app.textFields["health.fact.title"]
        XCTAssertTrue(title.waitUntilHittable())
        XCTAssertEqual(title.value as? String, "Прививка: Пентаксим")

        openFormPicker(app, labelContains: "Препарат", title: "Препарат",
                       searchPrompt: "БЦЖ-М", result: "БЦЖ-М")
        XCTAssertTrue(formBar.waitUntilExists())
        XCTAssertTrue(title.waitUntilHittable())
        XCTAssertEqual(title.value as? String, "Прививка: БЦЖ-М")

        let save = app.buttons["health.fact.save"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(save.waitUntilGone())
        scrollToAndTap(app.buttons["health.home.history"], in: app)
        XCTAssertTrue(app.navigationBars["История"].waitUntilExists())
        let historyRow = app.collectionViews.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Прививка: БЦЖ-М")
        ).firstMatch
        XCTAssertTrue(historyRow.waitUntilHittable())
        historyRow.tap()
        XCTAssertTrue(row(app, labelContains: "БЦЖ-М").waitUntilExists())
    }

    // HE-V: plan picker edits a local draft, confirms multiple links and preserves the form draft on back.
    func testPlanPickerDraftConfirmAndCombinedVaccineSuggestions() {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)

        app.navigationBars["Здоровье"].buttons["Добавить"].tap()
        let vaccination = app.buttons["Прививка"]
        XCTAssertTrue(vaccination.waitUntilHittable())
        vaccination.tap()
        XCTAssertTrue(app.staticTexts["От чего прививка?"].waitUntilExists())

        let search = app.textFields["health.vaccine.search"]
        XCTAssertTrue(search.waitUntilHittable())
        search.tap()
        search.typeText("Пентаксим")
        let pentaxim = app.buttons["health.vaccine.drug.pentaxim"]
        XCTAssertTrue(pentaxim.waitUntilHittable())
        pentaxim.tap()
        let formBar = app.navigationBars["Прививка"]
        XCTAssertTrue(formBar.waitUntilExists())

        let suggestions = app.buttons["health.fact.planSuggestions"]
        scrollToVisible(suggestions, in: app)
        XCTAssertTrue(suggestions.isHittable)
        XCTAssertTrue(suggestions.label.contains("Подходящие пункты плана · 3"), suggestions.label)
        suggestions.tap()

        let pickerBar = app.navigationBars["Подходящие пункты плана"]
        XCTAssertTrue(pickerBar.waitUntilExists())
        XCTAssertTrue(app.staticTexts["Пентаксим · выбрано 3"].waitUntilExists())
        let confirm = app.buttons["health.planLink.confirm"]
        XCTAssertTrue(confirm.label.contains("Связать 3 пункта"), confirm.label)

        let dtp = identifierRow(app, "health.planLink.row.vaccine-dtp-d1")
        XCTAssertTrue(dtp.waitUntilHittable())
        XCTAssertTrue(waitForValue(dtp, "Выбрано"))
        dtp.tap()
        XCTAssertTrue(waitForValue(dtp, "Не выбрано"))
        XCTAssertTrue(app.staticTexts["Пентаксим · выбрано 2"].waitUntilExists())
        XCTAssertTrue(confirm.label.contains("Связать 2 пункта"), confirm.label)

        pickerBar.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(formBar.waitUntilExists())
        let planLink = app.buttons["health.fact.planLink"]
        scrollToVisible(planLink, in: app)
        XCTAssertTrue(planLink.isHittable)
        XCTAssertFalse(row(app, labelContains: "2 пункта").exists)

        scrollToVisible(suggestions, in: app)
        XCTAssertTrue(suggestions.isHittable)
        suggestions.tap()
        XCTAssertTrue(pickerBar.waitUntilExists())
        XCTAssertTrue(app.staticTexts["Пентаксим · выбрано 3"].waitUntilExists())
        XCTAssertTrue(confirm.waitUntilHittable())
        confirm.tap()
        XCTAssertTrue(formBar.waitUntilExists())
        scrollToVisible(row(app, labelContains: "3 пункта"), in: app)
        XCTAssertTrue(row(app, labelContains: "3 пункта").exists)

        formBar.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["От чего прививка?"].waitUntilExists())
        let continueDraft = app.buttons["health.vaccine.continueDraft"]
        XCTAssertTrue(continueDraft.waitUntilHittable())
        XCTAssertTrue(continueDraft.label.contains("Пентаксим"))
        continueDraft.tap()
        XCTAssertTrue(formBar.waitUntilExists())
        scrollToVisible(row(app, labelContains: "3 пункта"), in: app)
        XCTAssertTrue(row(app, labelContains: "3 пункта").exists)
    }

    // HE-V: cancelling outcomes discards drafts; standalone vaccinations are shown once without closing visit items.
    func testOutcomeCancelDiscardsDraftAndShowsOtherVaccination() {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)
        openPastVisitOutcome(app)

        let outcomeBar = app.navigationBars["Результат визита"]
        let pediatrician = identifierRow(app, "health.outcome.item.doctor-pediatrician-1m")
        XCTAssertTrue(pediatrician.waitUntilHittable())
        pediatrician.tap()
        XCTAssertTrue(waitForValue(pediatrician, "Выбрано"))

        let vaccineRow = identifierRow(app, "health.outcome.vaccine.fixture-vaccine-hb-d2")
        scrollToAndTap(vaccineRow, in: app)
        XCTAssertTrue(app.navigationBars["Прививка"].waitUntilExists())
        let vaccineSave = app.buttons["health.fact.save"]
        XCTAssertTrue(vaccineSave.waitUntilEnabled())
        vaccineSave.tap()
        XCTAssertTrue(app.navigationBars["Прививка"].waitUntilGone())
        XCTAssertTrue(outcomeBar.waitUntilExists())
        XCTAssertTrue(row(app, labelContains: "Записано").waitUntilExists())

        outcomeBar.buttons["Отмена"].tap()
        let discard = app.buttons["Закрыть без сохранения"]
        XCTAssertTrue(discard.waitUntilHittable())
        discard.tap()
        XCTAssertTrue(outcomeBar.waitUntilGone())
        let visitBar = app.navigationBars["Визит"]
        XCTAssertTrue(visitBar.waitUntilExists())
        XCTAssertTrue(app.buttons["Записать результат"].waitUntilHittable())
        XCTAssertFalse(app.staticTexts["Что сделали"].exists)

        app.buttons["Записать результат"].tap()
        XCTAssertTrue(outcomeBar.waitUntilExists())
        let pediatricianAgain = identifierRow(app, "health.outcome.item.doctor-pediatrician-1m")
        XCTAssertTrue(pediatricianAgain.waitUntilHittable())
        XCTAssertTrue(waitForValue(pediatricianAgain, "Не выбрано"))

        let other = app.buttons["health.outcome.vaccine.other"]
        scrollToAndTap(other, in: app)
        let choiceBar = app.navigationBars["Прививка"]
        XCTAssertTrue(choiceBar.waitUntilExists())
        let custom = app.buttons["health.vaccine.custom"]
        XCTAssertTrue(custom.waitUntilHittable())
        custom.tap()
        let name = app.textFields["Название прививки"]
        XCTAssertTrue(name.waitUntilHittable())
        name.tap()
        name.typeText("Своя прививка\n")
        let save = app.buttons["health.fact.save"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(save.waitUntilGone())
        XCTAssertTrue(outcomeBar.waitUntilExists())
        XCTAssertTrue(row(app, labelContains: "Своя прививка").waitUntilExists())

        let outcomeSave = outcomeBar.buttons["Сохранить"]
        XCTAssertTrue(outcomeSave.waitUntilEnabled())
        outcomeSave.tap()
        XCTAssertTrue(outcomeBar.waitUntilGone())
        XCTAssertTrue(visitBar.waitUntilExists())
        scrollToVisible(row(app, labelContains: "Своя прививка"), in: app)
        XCTAssertTrue(row(app, labelContains: "Своя прививка").exists)
        scrollToVisible(row(app, labelContains: "Частично выполнен"), in: app)
        XCTAssertTrue(row(app, labelContains: "Частично выполнен").exists)

        scrollToAndTap(row(app, labelContains: "Уточнить результат"), in: app)
        XCTAssertTrue(outcomeBar.waitUntilExists())
        XCTAssertTrue(row(app, labelContains: "Своя прививка").waitUntilExists())
        XCTAssertEqual(app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Своя прививка")
        ).count, 1)
        outcomeBar.buttons["Отмена"].tap()
        XCTAssertTrue(outcomeBar.waitUntilGone())
        XCTAssertTrue(visitBar.waitUntilExists())
    }

    // HE-V: a past visit created from a historical vaccination inherits the procedure date.
    func testHistoricalVaccinationPastVisitInheritsDate() {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)
        scrollToAndTap(app.buttons["health.home.history"], in: app)
        XCTAssertTrue(app.navigationBars["История"].waitUntilExists())
        scrollToAndTap(row(app, labelContains: "Демонстрационная прививка"), in: app)
        let edit = app.navigationBars["Прививка"].buttons["Изменить"]
        XCTAssertTrue(edit.waitUntilHittable())
        edit.tap()
        let addPast = row(app, labelContains: "Добавить прошедший визит")
        scrollToAndTap(addPast, in: app)
        XCTAssertTrue(app.navigationBars["Прошедший визит"].waitUntilExists())
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "d MMM"
        let historical = Calendar.current.date(
            byAdding: .day, value: -12, to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        let expected = formatter.string(from: historical)
        let datePicker = app.datePickers["health.pastVisit.date"]
        XCTAssertTrue(datePicker.waitUntilExists(), app.debugDescription)
        let presented = datePicker.buttons.firstMatch.value as? String ?? ""
        XCTAssertTrue(presented.contains(expected), "Ожидалась дата \(expected) в \(presented)")
    }

    // HE-V: clearing the doctor in the fact form after staging a past visit keeps it cleared
    // for the saved visit; the draft must not resurrect the removed value.
    func testPastVisitDoctorClearIsNotResurrected() {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)
        scrollToAndTap(app.buttons["health.home.history"], in: app)
        XCTAssertTrue(app.navigationBars["История"].waitUntilExists())
        scrollToAndTap(row(app, labelContains: "Демонстрационная прививка"), in: app)
        let detailsBar = app.navigationBars["Прививка"]
        XCTAssertTrue(detailsBar.buttons["Изменить"].waitUntilHittable())
        detailsBar.buttons["Изменить"].tap()

        openFormPicker(app, labelContains: "Врач", title: "Врач", searchPrompt: "Петрова", result: "Петрова")
        XCTAssertTrue(row(app, labelContains: "Петрова").waitUntilExists())

        let addPast = row(app, labelContains: "Добавить прошедший визит")
        scrollToAndTap(addPast, in: app)
        XCTAssertTrue(app.navigationBars["Прошедший визит"].waitUntilExists())
        let draftSave = app.navigationBars["Прошедший визит"].buttons["Сохранить"]
        XCTAssertTrue(draftSave.waitUntilEnabled())
        draftSave.tap()
        XCTAssertTrue(row(app, labelContains: "Сохранится вместе с прививкой").waitUntilExists())

        // Clearing the doctor in the fact form must clear it for the visit too.
        scrollToAndTap(row(app, labelContains: "Врач"), in: app)
        let doctorBar = app.navigationBars["Врач"]
        XCTAssertTrue(doctorBar.waitUntilExists())
        let clear = app.buttons["Очистить выбор"]
        XCTAssertTrue(clear.waitUntilHittable())
        clear.tap()
        XCTAssertTrue(doctorBar.waitUntilGone())
        XCTAssertTrue(row(app, labelContains: "Выбрать или ввести").waitUntilExists())

        let save = app.buttons["health.fact.save"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(save.waitUntilGone())

        XCTAssertTrue(detailsBar.buttons["Изменить"].waitUntilHittable())
        scrollToAndTap(row(app, labelContains: "Визит"), in: app)
        XCTAssertTrue(app.navigationBars["Визит"].waitUntilExists())
        XCTAssertFalse(row(app, labelContains: "Петрова").exists, "Очищенный врач не должен вернуться в визит")
    }

    private func openPastVisitOutcome(_ app: XCUIApplication) {
        let more = app.navigationBars["Здоровье"].buttons["health.home.more"]
        XCTAssertTrue(more.waitUntilHittable())
        more.tap()
        let visitsLink = app.buttons["Мои визиты"]
        XCTAssertTrue(visitsLink.waitUntilHittable())
        visitsLink.tap()
        XCTAssertTrue(app.navigationBars["Мои визиты"].waitUntilExists())
        scrollToAndTap(row(app, labelContains: "Прививочный приём"), in: app)
        let visitBar = app.navigationBars["Визит"]
        XCTAssertTrue(visitBar.waitUntilExists())
        scrollToAndTap(app.buttons["Записать результат"], in: app)
        XCTAssertTrue(app.navigationBars["Результат визита"].waitUntilExists())
    }

    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = testApplication()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--reset-data"] + extra)
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))
        return app
    }

    private func openHealthHome(_ app: XCUIApplication) {
        app.tabBars.buttons["Малыш"].tap()
        let profile = app.buttons["health.profile"]
        XCTAssertTrue(profile.waitUntilHittable())
        profile.tap()
        XCTAssertTrue(app.navigationBars["Здоровье"].waitUntilExists())
    }

    private func toggle(_ toggle: XCUIElement) -> XCUIElement {
        let nested = toggle.switches.firstMatch

        return nested.exists ? nested : toggle
    }

    private func waitForValue(_ element: XCUIElement, _ value: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", value), object: element
        )

        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    private func scrollToVisible(_ element: XCUIElement, in app: XCUIApplication) {
        // A blind swipe-up can overshoot a row sitting just below the fold; recover by
        // scrolling back down when the element already slid above the viewport.
        for _ in 0 ..< 8 where !element.exists || !element.isHittable {
            if element.exists, element.frame.minY < 0 {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
        }
    }

    /// Taps the fact-form keyboard Done button; a no-op when the keyboard is not shown.
    private func dismissKeyboard(_ app: XCUIApplication) {
        let done = app.buttons["health.keyboard.done"]
        if done.waitUntilHittable(timeout: 2) {
            done.tap()

            return
        }
        let fallback = app.buttons["Готово"]
        if fallback.waitUntilHittable(timeout: 2) {
            fallback.tap()
        }
    }

    private func scrollToAndTap(_ element: XCUIElement, in app: XCUIApplication) {
        scrollToVisible(element, in: app)
        XCTAssertTrue(element.isHittable)
        element.tap()
    }

    /// First element with a label containing the fragment; works for rows exposed as buttons or cells.
    private func row(_ app: XCUIApplication, labelContains: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", labelContains)
        ).firstMatch
    }

    private func identifierRow(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Opens a form selection row, optionally types into the pushed search field and picks the result.
    private func openFormPicker(
        _ app: XCUIApplication, labelContains: String, title: String, searchPrompt: String? = nil,
        result: String? = nil, expectsEmptyDoctorSearch: Bool = false
    ) {
        scrollToAndTap(row(app, labelContains: labelContains), in: app)
        let pickerBar = app.navigationBars[title]
        XCTAssertTrue(pickerBar.waitUntilExists())
        if let searchPrompt {
            let search = app.searchFields.firstMatch
            XCTAssertTrue(search.waitUntilHittable())
            if expectsEmptyDoctorSearch {
                XCTAssertTrue(app.staticTexts["Врачей пока нет"].waitUntilExists())
                XCTAssertEqual(search.placeholderValue, "Поиск врача")
                let displayedValue = search.value as? String ?? ""
                XCTAssertTrue(displayedValue.isEmpty || displayedValue == search.placeholderValue)
            }
            search.tap()
            search.typeText(searchPrompt)
            if expectsEmptyDoctorSearch {
                XCTAssertTrue(app.buttons["Использовать «\(searchPrompt)»"].waitUntilHittable())
            }
        }
        // Buttons only: a bare label match can hit ContentUnavailableView's "Нет результатов…" text.
        let fragment = result ?? labelContains
        let pick = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
        XCTAssertTrue(pick.waitUntilHittable())
        pick.tap()
        XCTAssertTrue(pickerBar.waitUntilGone())
    }
}

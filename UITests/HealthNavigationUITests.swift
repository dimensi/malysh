import XCTest

@MainActor
final class HealthNavigationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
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
        let app = XCUIApplication()
        let visitURL = try XCTUnwrap(URL(
            string: "malysh://health/visits/11111111-1111-4111-8111-111111111111"
                + "?baby=22222222-2222-4222-8222-222222222222"
        ))
        app.launchArguments = ["--ui-testing", "--reset-data", "--health-navigation-fixture", "--pro-locked"]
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

    // HE-V: create a vaccination, find it in History, open it and delete it with confirmation.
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
            NSPredicate(format: "label CONTAINS %@", "Добавить другую прививку")
        ).firstMatch
        scrollToAndTap(otherVaccine, in: app)

        let title = "UI Test Vaccine"
        let name = app.textFields["Название прививки"]
        XCTAssertTrue(name.waitUntilHittable())
        name.tap()
        name.typeText("\(title)\n")
        let save = app.buttons["health.fact.save"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(save.waitUntilGone())

        scrollToAndTap(app.buttons["health.home.history"], in: app)
        let historyBar = app.navigationBars["История"]
        XCTAssertTrue(historyBar.waitUntilExists())
        let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(row.waitUntilHittable())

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
    func testVaccinationFromCalendarRecordsPaperCertificateFields() {
        let app = launch(["--health-navigation-fixture"])
        openHealthHome(app)

        scrollToAndTap(app.buttons["health.home.vaccine"], in: app)
        XCTAssertTrue(app.navigationBars["Прививки"].waitUntilExists())
        let vaccineRow = app.buttons.matching(
            NSPredicate(format: "label == %@", "Вакцинация против вирусного гепатита B")
        ).firstMatch
        XCTAssertTrue(vaccineRow.waitUntilHittable())
        vaccineRow.tap()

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

        let lot = app.textFields["health.fact.lot"]
        scrollToAndTap(lot, in: app)
        lot.typeText("A123")
        dismissKeyboard(app)

        let dose = app.textFields["health.fact.administeredDose"]
        scrollToAndTap(dose, in: app)
        dose.typeText("0.5")
        dismissKeyboard(app)

        openFormPicker(app, labelContains: "Единица измерения", title: "Единица измерения", result: "мл")
        XCTAssertTrue(formBar.waitUntilExists())
        let unitRow = row(app, labelContains: "Единица измерения")
        XCTAssertTrue(unitRow.waitUntilExists())
        XCTAssertTrue(unitRow.label.contains("мл"))

        openFormPicker(app, labelContains: "Клиника", title: "Клиника", result: "Северный сад")
        XCTAssertTrue(row(app, labelContains: "Северный сад").waitUntilExists())

        openFormPicker(app, labelContains: "Врач", title: "Врач", searchPrompt: "Иванова", result: "Иванова")
        XCTAssertTrue(row(app, labelContains: "Иванова").waitUntilExists())

        let addNote = row(app, labelContains: "Добавить заметку")
        scrollToAndTap(addNote, in: app)
        let note = app.textFields["health.fact.note"]
        XCTAssertTrue(note.waitUntilHittable())
        note.tap()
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
        for value in ["БЦЖ-М", "A123", "0.5 мл", "Северный сад", "Иванова", "Заметка из сертификата"] {
            scrollToVisible(row(app, labelContains: value), in: app)
            XCTAssertTrue(row(app, labelContains: value).exists, "Ожидалась строка: \(value)")
        }

        let addReaction = row(app, labelContains: "Добавить реакцию")
        scrollToAndTap(addReaction, in: app)
        let reactionBar = app.navigationBars["Реакция"]
        XCTAssertTrue(reactionBar.waitUntilExists())
        let reaction = app.textFields["health.fact.reaction"]
        XCTAssertTrue(reaction.waitUntilHittable())
        reaction.tap()
        reaction.typeText("Покраснение")
        let reactionSave = reactionBar.buttons["Сохранить"]
        XCTAssertTrue(reactionSave.waitUntilEnabled())
        reactionSave.tap()
        XCTAssertTrue(reactionBar.waitUntilGone())
        XCTAssertTrue(row(app, labelContains: "Покраснение").waitUntilExists())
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
        XCTAssertTrue(setBirthDate.waitUntilHittable())
        setBirthDate.tap()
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
        XCTAssertTrue(row(app, labelContains: "Вакцинация против вирусного гепатита B").waitUntilExists())
    }

    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data"] + extra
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
        for _ in 0 ..< 8 where !element.exists || !element.isHittable {
            app.swipeUp()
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
        result: String? = nil
    ) {
        scrollToAndTap(row(app, labelContains: labelContains), in: app)
        let pickerBar = app.navigationBars[title]
        XCTAssertTrue(pickerBar.waitUntilExists())
        if let searchPrompt {
            let search = app.searchFields.firstMatch
            XCTAssertTrue(search.waitUntilHittable())
            search.tap()
            search.typeText(searchPrompt)
        }
        // Buttons only: a bare label match can hit ContentUnavailableView's "Нет результатов…" text.
        let fragment = result ?? labelContains
        let pick = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
        XCTAssertTrue(pick.waitUntilHittable())
        pick.tap()
        XCTAssertTrue(pickerBar.waitUntilGone())
    }
}

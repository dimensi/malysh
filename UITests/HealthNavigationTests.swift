import XCTest

@MainActor
final class HealthNavigationTests: XCTestCase {
    func testProfileAndSeparateTabRejectVisitLinkForUnavailableDiary() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", "--health-navigation-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))

        let tabs = app.tabBars.buttons
        let healthTab = tabs.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                  "health.tab", "Здоровье")).firstMatch
        let home = app.descendants(matching: .any).matching(identifier: "health.home").firstMatch
        let nextHealthStep = app.staticTexts["Следующий шаг"].firstMatch
        let profile = app.buttons["health.profile"]
        XCTAssertEqual(tabs.count, 4)
        tabs["Малыш"].tap()
        XCTAssertTrue(profile.waitUntilHittable())
        capture(app, name: "01 — Профиль «Малыш»")
        profile.tap()
        XCTAssertTrue(home.waitUntilExists())
        XCTAssertTrue(tabs["Малыш"].isSelected)
        XCTAssertTrue(nextHealthStep.waitUntilExists())
        capture(app, name: "02 — Заполненный раздел «Здоровье»")
        verifyAgeCalendarSettings(in: app)
        verifyExamCompletion(in: app)

        tabs["Сегодня"].tap()
        app.buttons["settings.open"].tap()
        let settings = app.navigationBars["Настройки"]
        XCTAssertTrue(settings.waitUntilExists())
        #if targetEnvironment(simulator)
            let sync = app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH %@", "Семейная синхронизация")
            ).firstMatch
            scrollToAndTap(sync, in: app)
            let syncScreen = app.navigationBars["Семейная синхронизация"]
            XCTAssertTrue(syncScreen.waitUntilExists())
            let reason = app.staticTexts[
                "Семейная синхронизация здоровья недоступна в симуляторе. Откройте приложение на iPhone."
            ]
            XCTAssertTrue(reason.waitUntilHittable())
            XCTAssertFalse(app.buttons["Продолжить"].exists)
            XCTAssertFalse(app.buttons["Включить синхронизацию"].exists)
            capture(app, name: "HE-N — Семейная синхронизация недоступна")
            syncScreen.buttons.firstMatch.tap()
            XCTAssertTrue(settings.waitUntilExists())
        #endif
        let separateTab = app.switches["health.separateTab"]
        let nestedControl = separateTab.switches.firstMatch
        for _ in 0 ..< 12 {
            let control = nestedControl.exists ? nestedControl : separateTab
            if control.isHittable, control.frame.minY >= settings.frame.maxY, control.frame.maxY <= app.frame.maxY {
                break
            }
            app.swipeUp()
        }
        let control = nestedControl.exists ? nestedControl : separateTab
        XCTAssertTrue(control.waitUntilHittable())
        XCTAssertGreaterThanOrEqual(control.frame.minY, settings.frame.maxY)
        XCTAssertLessThanOrEqual(control.frame.maxY, app.frame.maxY)
        control.tap()
        let switchedOn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"),
                                                   object: separateTab)
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOn], timeout: 5), .completed)
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        )
        XCTAssertTrue(settings.waitUntilGone())

        XCTAssertTrue(healthTab.waitUntilHittable())
        XCTAssertEqual(tabs.count, 5)
        healthTab.tap()
        XCTAssertTrue(home.waitUntilExists())
        XCTAssertTrue(healthTab.isSelected)
        XCTAssertTrue(nextHealthStep.waitUntilExists())
        capture(app, name: "03 — Пятая вкладка «Здоровье»")
        tabs["Малыш"].tap()
        XCTAssertTrue(app.navigationBars["Малыш"].waitUntilExists())

        let visit = "11111111-1111-4111-8111-111111111111"
        let diary = "22222222-2222-4222-8222-222222222222"
        let unavailableDiary = "33333333-3333-4333-8333-333333333333"
        let visitURL = "malysh://health/visits/\(visit)?baby="
        let visitName = "Контрольный визит"
        let visitTitle = app.navigationBars[visitName]
        let compactVisitTitle = app.navigationBars["Визит"]
        let fullVisitName = app.staticTexts.matching(NSPredicate(format: "label == %@", visitName)).firstMatch
        let visitScreen = app.navigationBars.matching(
            NSPredicate(format: "identifier IN %@ OR label IN %@", [visitName, "Визит"], [visitName, "Визит"])
        ).firstMatch
        app.launchArguments = ["--ui-testing"]
        try app.open(XCTUnwrap(URL(string: visitURL + diary)))
        XCTAssertTrue(visitScreen.waitUntilExists())
        XCTAssertTrue(visitTitle.exists || (compactVisitTitle.exists && fullVisitName.waitUntilExists()))
        XCTAssertTrue(healthTab.isSelected)
        capture(app, name: "04 — Детали контрольного визита")

        let calendarCopy = app.buttons["Добавить нейтральную копию"]
        for _ in 0 ..< 4 where !calendarCopy.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(calendarCopy.waitUntilHittable())
        capture(app, name: "05 — Календарь в деталях визита")
        verifyClinicSelection(in: app, visitScreen: visitScreen)

        app.terminate()
        try app.open(XCTUnwrap(URL(string: visitURL + unavailableDiary)))
        let alert = app.alerts["Не удалось выполнить действие"]
        XCTAssertTrue(alert.staticTexts["Эта запись о здоровье недоступна в текущем дневнике."].waitUntilExists())
        alert.buttons["Понятно"].tap()
        XCTAssertTrue(alert.waitUntilGone())
        XCTAssertTrue(tabs["Сегодня"].isSelected)
        XCTAssertFalse(visitTitle.exists || (compactVisitTitle.exists && fullVisitName.exists))
        XCTAssertTrue(healthTab.exists)

        let todayHealth = app.staticTexts["Здоровье"].firstMatch
        XCTAssertTrue(todayHealth.waitUntilExists())
        for _ in 0 ..< 4 where !todayHealth.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(todayHealth.isHittable)
        capture(app, name: "06 — Здоровье на экране «Сегодня»")
    }

    func testAddVaccinationFromHealthMenuAndDeleteItFromHistoryAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", "--health-navigation-fixture"]
        app.launch()
        openHealthFromProfile(in: app)

        scrollToAndTap(app.buttons["health.home.vaccine"], in: app)
        let vaccinations = app.navigationBars["Прививки"]
        XCTAssertTrue(vaccinations.waitUntilExists())
        let upcomingVaccination = app.collectionViews.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Вакцинация против пневмококковой инфекции")
        ).firstMatch
        for _ in 0 ..< 8 where !upcomingVaccination.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(upcomingVaccination.isHittable)
        capture(app, name: "HE-N — Таймлайн прививок")
        vaccinations.buttons.firstMatch.tap()

        let add = app.navigationBars["Здоровье"].buttons["Добавить"]
        XCTAssertTrue(add.waitUntilHittable())
        add.tap()
        let vaccination = app.buttons["Прививка"]
        XCTAssertTrue(vaccination.waitUntilHittable())
        vaccination.tap()

        let title = "UI Test Infection"
        let form = app.navigationBars["Новая прививка"]
        let infections = app.textFields["Инфекции через запятую"]
        XCTAssertTrue(infections.waitUntilHittable())
        capture(app, name: "HE-V — Форма добавления прививки")
        let plan = app.buttons["Связать с пунктами плана"]
        let stages = app.collectionViews.descendants(matching: .any)
        let oneMonth = ageStage("1 месяц", in: stages)
        let twoMonths = ageStage("2 месяца", in: stages)
        scrollToAndTap(plan, in: app)
        XCTAssertTrue(oneMonth.waitUntilExists())
        for _ in 0 ..< 4 where !twoMonths.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(twoMonths.isHittable)
        XCTAssertFalse(ageStage("12 месяцев", in: stages).exists)
        capture(app, name: "HE-V — Возрастные группы в плане прививок")
        for _ in 0 ..< 4 where !plan.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(plan.isHittable)
        plan.tap()
        XCTAssertTrue(oneMonth.waitUntilGone())
        for _ in 0 ..< 4 where !infections.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(infections.isHittable)
        infections.tap()
        infections.typeText(title)
        let save = form.buttons["Сохранить"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(form.waitUntilGone())

        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        openHealthFromProfile(in: app)

        scrollToAndTap(app.buttons["health.home.history"], in: app)
        let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(row.waitUntilHittable())
        capture(app, name: "HE-V — Прививка в истории после перезапуска")
        row.tap()

        let details = app.navigationBars["Факт выполнения"]
        XCTAssertTrue(details.waitUntilExists())
        XCTAssertTrue(app.staticTexts[title].exists)
        details.buttons["Удалить"].tap()
        let confirmation = app.alerts["Удалить факт?"]
        XCTAssertTrue(confirmation.waitUntilExists())
        confirmation.buttons["Удалить"].tap()
        XCTAssertTrue(app.navigationBars["История"].waitUntilExists())
        XCTAssertTrue(row.waitUntilGone())
    }

    private func verifyClinicSelection(in app: XCUIApplication, visitScreen: XCUIElement) {
        // HE-V: a clinic added from a visit must become selectable again, not just fill the current draft.
        let clinic = "UI Test Clinic"
        visitScreen.buttons["Изменить"].tap()
        let visitEditor = app.navigationBars["Изменить визит"]
        XCTAssertTrue(visitEditor.waitUntilExists())
        let clinicField = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Клиника")).firstMatch
        let selectedClinic = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@ AND (label CONTAINS %@ OR value == %@)", "Клиника", clinic, clinic)
        ).firstMatch
        let picker = app.navigationBars["Выбрать клинику"]
        scrollToAndTap(clinicField, in: app)
        XCTAssertTrue(picker.waitUntilExists())
        capture(app, name: "HE-V — Выбор клиники из визита")
        scrollToAndTap(app.buttons["Добавить клинику"], in: app)
        let clinicEditor = app.navigationBars["Новая клиника"]
        let name = app.textFields["health.facility.name"]
        XCTAssertTrue(clinicEditor.waitUntilExists())
        XCTAssertTrue(name.waitUntilHittable())
        capture(app, name: "HE-V — Новая клиника")
        name.tap()
        name.typeText(clinic)
        clinicEditor.buttons["Сохранить"].tap()
        XCTAssertTrue(picker.waitUntilGone())
        XCTAssertTrue(selectedClinic.waitUntilHittable())

        clinicField.tap()
        XCTAssertTrue(picker.waitUntilExists())
        app.buttons["Без клиники"].tap()
        XCTAssertTrue(picker.waitUntilGone())
        XCTAssertTrue(selectedClinic.waitUntilGone())
        clinicField.tap()
        XCTAssertTrue(picker.waitUntilExists())
        scrollToAndTap(app.buttons[clinic], in: app)
        XCTAssertTrue(picker.waitUntilGone())
        XCTAssertTrue(selectedClinic.waitUntilHittable())
        visitEditor.buttons["Сохранить"].tap()
        XCTAssertTrue(visitEditor.waitUntilGone())
        XCTAssertTrue(visitScreen.waitUntilExists())
    }

    private func verifyAgeCalendarSettings(in app: XCUIApplication) {
        let homeBar = app.navigationBars["Здоровье"]
        let doctors = app.buttons["health.home.doctor"]
        let checklistBar = app.navigationBars["Врачи"]
        let stages = app.collectionViews.descendants(matching: .any)

        let lastDefaultAge = ageStage("4 месяца", in: stages)
        let nextAge = ageStage("5 месяцев", in: stages)
        let oneYear = ageStage("12 месяцев", in: stages)
        let sourcesBar = app.navigationBars["Календарь и источники"]
        let allAges = app.switches["Показывать все возрасты"]
        let nestedSwitch = allAges.switches.firstMatch

        func openSources() {
            openMorePage("Возрастной календарь и источники", in: app)
            XCTAssertTrue(sourcesBar.waitUntilExists())
            for _ in 0 ..< 4 where !allAges.exists {
                app.swipeUp()
            }
            XCTAssertTrue(allAges.waitUntilEnabled())
        }

        // HE-N: opening the checklist must reflect the setting, not just the switch state.
        scrollToAndTap(doctors, in: app)
        XCTAssertTrue(checklistBar.waitUntilExists())
        capture(app, name: "HE-N — Чеклист врачей")
        for _ in 0 ..< 15 where !lastDefaultAge.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(lastDefaultAge.isHittable)
        app.swipeUp()
        XCTAssertFalse(nextAge.exists)
        XCTAssertFalse(oneYear.exists)
        checklistBar.buttons.firstMatch.tap()
        XCTAssertTrue(homeBar.waitUntilExists())

        openSources()
        XCTAssertEqual(allAges.value as? String, "0")
        scrollToAndTap(nestedSwitch.exists ? nestedSwitch : allAges, in: app)
        let switchedOn = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@ AND enabled == YES", "1"), object: allAges
        )
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOn], timeout: 5), .completed)
        sourcesBar.buttons.firstMatch.tap()
        XCTAssertTrue(homeBar.waitUntilExists())

        scrollToAndTap(doctors, in: app)
        XCTAssertTrue(checklistBar.waitUntilExists())
        for _ in 0 ..< 15 where !oneYear.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(oneYear.isHittable)
        checklistBar.buttons.firstMatch.tap()
        XCTAssertTrue(homeBar.waitUntilExists())

        openSources()
        XCTAssertEqual(allAges.value as? String, "1")
        scrollToAndTap(nestedSwitch.exists ? nestedSwitch : allAges, in: app)
        let switchedOff = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@ AND enabled == YES", "0"), object: allAges
        )
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOff], timeout: 5), .completed)
        sourcesBar.buttons.firstMatch.tap()
        XCTAssertTrue(homeBar.waitUntilExists())
    }

    private func ageStage(_ age: String, in stages: XCUIElementQuery) -> XCUIElement {
        stages.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", age, "\(age),")).firstMatch
    }

    private func verifyExamCompletion(in app: XCUIApplication) {
        scrollToAndTap(app.buttons["health.home.exam"], in: app)
        let exams = app.navigationBars["Обследования"]
        XCTAssertTrue(exams.waitUntilExists())

        // HE-N / HE-V: the fixture opens the current one-month stage with an incomplete ultrasound exam.
        let title = "Комплексное УЗИ органов брюшной полости"
        let mark = app.buttons["Отметить выполнение: \(title)"]
        for _ in 0 ..< 8 where !mark.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(mark.isHittable)
        capture(app, name: "HE-N — Чеклист обследований")
        mark.tap()

        let confirmation = app.navigationBars["Отметить выполнение"]
        XCTAssertTrue(confirmation.waitUntilExists())
        XCTAssertTrue(app.staticTexts[title].waitUntilExists())
        let date = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Дата выполнения")
        ).firstMatch
        XCTAssertTrue(date.waitUntilExists())
        confirmation.buttons["Сохранить"].tap()
        XCTAssertTrue(confirmation.waitUntilGone())
        XCTAssertTrue(mark.waitUntilGone())
        let completed = app.collectionViews.buttons.matching(
            NSPredicate(format: "label == %@ AND value CONTAINS %@", title, "Выполнено")
        ).firstMatch
        XCTAssertTrue(completed.waitUntilExists())

        exams.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Здоровье"].waitUntilExists())
    }

    private func openMorePage(_ title: String, in app: XCUIApplication) {
        let more = app.navigationBars["Здоровье"].buttons["health.home.more"]
        XCTAssertTrue(more.waitUntilHittable())
        more.tap()
        let item = app.buttons[title]
        XCTAssertTrue(item.waitUntilHittable())
        // HE-N: the Health overflow menu must not offer a second entry to family sync.
        XCTAssertFalse(app.buttons["Семейная синхронизация"].exists)
        item.tap()
    }

    private func scrollToAndTap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0 ..< 8 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
        element.tap()
    }

    private func openHealthFromProfile(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))
        app.tabBars.buttons["Малыш"].tap()
        let profile = app.buttons["health.profile"]
        XCTAssertTrue(profile.waitUntilHittable())
        profile.tap()
        XCTAssertTrue(app.navigationBars["Здоровье"].waitUntilExists())
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

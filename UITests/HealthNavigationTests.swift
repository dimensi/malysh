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

        tabs["Сегодня"].tap()
        app.buttons["settings.open"].tap()
        let settings = app.navigationBars["Настройки"]
        XCTAssertTrue(settings.waitUntilExists())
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

        let add = app.navigationBars["Здоровье"].buttons["Добавить"]
        XCTAssertTrue(add.waitUntilHittable())
        add.tap()
        let vaccination = app.buttons["Прививка"]
        XCTAssertTrue(vaccination.waitUntilHittable())
        vaccination.tap()

        let title = "UI Test Vaccination"
        let form = app.navigationBars["Добавить факт"]
        let name = app.textFields["Название"]
        XCTAssertTrue(name.waitUntilHittable())
        capture(app, name: "HE-V — Форма добавления прививки")
        name.tap()
        name.typeText(title)
        let save = form.buttons["Сохранить"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(form.waitUntilGone())

        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        openHealthFromProfile(in: app)

        let historyLink = app.collectionViews.buttons["История"].firstMatch
        for _ in 0 ..< 4 where !historyLink.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(historyLink.isHittable)
        historyLink.tap()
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

    private func verifyAgeCalendarSettings(in app: XCUIApplication) {
        let homeBar = app.navigationBars["Здоровье"]
        let checklistLink = app.collectionViews.buttons.matching(
            NSPredicate(format: "label IN %@", ["Профилактические осмотры", "Осмотры по возрасту"])
        ).firstMatch
        let checklistBar = app.navigationBars["Осмотры по возрасту"]
        let stages = app.collectionViews.descendants(matching: .any)
        let lastDefaultAge = stages.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@",
                                                         "3 года", "3 года,")).firstMatch
        let olderAge = stages.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@",
                                                   "4 года", "4 года,")).firstMatch
        let sourcesLink = app.collectionViews.buttons["Возрастной календарь и источники"].firstMatch
        let sourcesBar = app.navigationBars["Календарь и источники"]
        let allAges = app.switches["Показывать все возрасты"]
        let nestedSwitch = allAges.switches.firstMatch

        func openSources() {
            scrollToAndTap(sourcesLink, in: app)
            XCTAssertTrue(sourcesBar.waitUntilExists())
            for _ in 0 ..< 4 where !allAges.exists {
                app.swipeUp()
            }
            XCTAssertTrue(allAges.waitUntilEnabled())
        }

        // HE-N: opening the checklist must reflect the setting, not just the switch state.
        scrollToAndTap(checklistLink, in: app)
        XCTAssertTrue(checklistBar.waitUntilExists())
        for _ in 0 ..< 15 where !lastDefaultAge.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(lastDefaultAge.isHittable)
        app.swipeUp()
        XCTAssertFalse(olderAge.exists)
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

        openSources()
        XCTAssertEqual(allAges.value as? String, "1")
        sourcesBar.buttons.firstMatch.tap()
        XCTAssertTrue(homeBar.waitUntilExists())

        for _ in 0 ..< 8 where !checklistLink.isHittable {
            app.swipeDown()
        }
        scrollToAndTap(checklistLink, in: app)
        XCTAssertTrue(checklistBar.waitUntilExists())
        for _ in 0 ..< 15 where !olderAge.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(olderAge.isHittable)
        checklistBar.buttons.firstMatch.tap()
        XCTAssertTrue(homeBar.waitUntilExists())

        openSources()
        scrollToAndTap(nestedSwitch.exists ? nestedSwitch : allAges, in: app)
        let switchedOff = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@ AND enabled == YES", "0"), object: allAges
        )
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOff], timeout: 5), .completed)
        sourcesBar.buttons.firstMatch.tap()
        XCTAssertTrue(homeBar.waitUntilExists())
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

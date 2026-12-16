import XCTest

@MainActor
final class HealthNavigationTests: XCTestCase {
    func testProfileAndSeparateTabRejectVisitLinkForUnavailableDiary() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let visit = "11111111-1111-4111-8111-111111111111"
        let diary = "22222222-2222-4222-8222-222222222222"
        let visitURL = "malysh://health/visits/\(visit)?baby="
        let visitName = "Контрольный визит"
        let fixture = ["--ui-testing", "--reset-data", "--health-navigation-fixture"]
        app.launchArguments = fixture
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))

        let tabs = app.tabBars.buttons
        let healthTab = tabs.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                  "health.tab", "Здоровье")).firstMatch
        let home = app.descendants(matching: .any).matching(identifier: "health.home").firstMatch
        let upcomingEvents = app.staticTexts["Предстоящие события"].firstMatch
        let profile = app.buttons["health.profile"]
        XCTAssertEqual(tabs.count, 4)
        tabs["Малыш"].tap()
        XCTAssertTrue(profile.waitUntilHittable())
        capture(app, name: "01 — Профиль «Малыш»")
        profile.tap()
        completeHealthIntro(in: app)
        XCTAssertTrue(home.waitUntilExists())
        XCTAssertFalse(app.buttons["diary.pro.dismiss"].exists)
        XCTAssertTrue(tabs["Малыш"].isSelected)
        verifyUpcomingEvents(upcomingEvents, in: app)
        XCTAssertFalse(app.staticTexts["Следующий шаг"].exists)
        capture(app, name: "02 — Заполненный раздел «Здоровье»")
        let showMore = app.buttons["Показать больше"]
        let collapse = app.buttons["Свернуть"]
        scrollToAndTap(showMore, in: app)
        for _ in 0 ..< 8 where !collapse.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(collapse.waitUntilHittable())
        capture(app, name: "HE-N — Развёрнутые предстоящие события")
        collapse.tap()
        XCTAssertTrue(showMore.waitUntilExists())
        verifyManualPlanCreation(in: app)
        let vaccines = app.buttons["health.home.vaccine"]
        let homeBar = app.navigationBars["Здоровье"]
        func isAtStartOfHealth() -> Bool {
            vaccines.isHittable && vaccines.frame.minY >= homeBar.frame.maxY
                && vaccines.frame.maxY <= app.frame.maxY
        }
        for _ in 0 ..< 8 where !isAtStartOfHealth() {
            app.swipeDown()
        }
        XCTAssertTrue(isAtStartOfHealth())
        verifyAgeCalendarSettings(in: app)
        verifyExamCompletion(in: app)

        tabs["Сегодня"].tap()
        app.buttons["settings.open"].tap()
        let settings = app.navigationBars["Настройки"]
        XCTAssertTrue(settings.waitUntilExists())
        scrollToAndTap(app.buttons["health.settings"], in: app)
        let healthSettings = app.navigationBars["Здоровье"]
        XCTAssertTrue(healthSettings.waitUntilExists())
        XCTAssertFalse(app.buttons["diary.pro.dismiss"].exists)
        XCTAssertFalse(app.buttons["health.intro.close"].exists)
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
            for _ in 0 ..< 8 where !reason.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(reason.waitUntilHittable())
            XCTAssertFalse(app.buttons["Продолжить"].exists)
            XCTAssertFalse(app.buttons["Включить синхронизацию"].exists)
            capture(app, name: "HE-N — Семейная синхронизация недоступна")
            syncScreen.buttons.firstMatch.tap()
            XCTAssertTrue(healthSettings.waitUntilExists())
        #endif
        let separateTab = app.switches["health.separateTab"]
        let showToday = app.switches["Показывать здоровье на экране «Сегодня»"]
        let nestedControl = separateTab.switches.firstMatch
        for _ in 0 ..< 12 {
            let control = nestedControl.exists ? nestedControl : separateTab
            if control.isHittable, control.frame.minY >= healthSettings.frame.maxY,
               control.frame.maxY <= app.frame.maxY
            {
                break
            }
            app.swipeDown()
        }
        let control = nestedControl.exists ? nestedControl : separateTab
        XCTAssertTrue(control.waitUntilHittable())
        XCTAssertGreaterThanOrEqual(control.frame.minY, healthSettings.frame.maxY)
        XCTAssertLessThanOrEqual(control.frame.maxY, app.frame.maxY)
        XCTAssertEqual(showToday.value as? String, "1")
        capture(app, name: "HE-N — Переключатели в настройках здоровья")
        control.tap()
        let switchedOn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"),
                                                   object: separateTab)
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOn], timeout: 5), .completed)
        healthSettings.buttons.firstMatch.tap()
        XCTAssertTrue(settings.waitUntilExists())
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        )
        XCTAssertTrue(settings.waitUntilGone())

        XCTAssertTrue(healthTab.waitUntilHittable())
        XCTAssertEqual(tabs.count, 5)
        healthTab.tap()
        XCTAssertTrue(home.waitUntilExists())
        XCTAssertTrue(healthTab.isSelected)
        verifyUpcomingEvents(upcomingEvents, in: app)
        XCTAssertFalse(app.staticTexts["Следующий шаг"].exists)
        capture(app, name: "03 — Пятая вкладка «Здоровье»")
        tabs["Малыш"].tap()
        XCTAssertTrue(app.navigationBars["Малыш"].waitUntilExists())

        let unavailableDiary = "33333333-3333-4333-8333-333333333333"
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

        let addToCalendar = app.buttons.matching(
            NSPredicate(format: "label == %@", "Добавить в Календарь")
        ).firstMatch
        scrollToAndTap(addToCalendar, in: app)
        let calendarTitle = app.descendants(matching: .any).matching(
            NSPredicate(format: "value == %@ AND elementType IN %@", visitName,
                        [XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.textField.rawValue])
        ).firstMatch
        let calendarTitleIsHittable = calendarTitle.waitUntilHittable(timeout: 12)
        if !calendarTitleIsHittable {
            capture(app, name: "EventKitFailure")
        }
        XCTAssertTrue(calendarTitleIsHittable)
        let calendarEditor = app.descendants(matching: .any).matching(
            NSPredicate(format: "(identifier IN %@ OR label IN %@) AND elementType IN %@",
                        ["Новое событие", "New Event"], ["Новое событие", "New Event"],
                        [XCUIElement.ElementType.navigationBar.rawValue, XCUIElement.ElementType.staticText.rawValue])
        ).firstMatch
        XCTAssertTrue(calendarEditor.waitUntilExists())
        capture(app, name: "05 — Системный редактор Календаря")
        let cancel = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["Отменить", "Отмена", "Cancel"])
        ).firstMatch
        XCTAssertTrue(cancel.waitUntilHittable())
        cancel.tap()
        XCTAssertTrue(calendarTitle.waitUntilGone())
        XCTAssertTrue(calendarEditor.waitUntilGone())
        XCTAssertTrue(visitScreen.waitUntilExists())
        XCTAssertTrue(addToCalendar.waitUntilHittable())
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

        let todayHealth = app.descendants(matching: .any).matching(identifier: "health.today.card").firstMatch
        XCTAssertTrue(todayHealth.waitUntilExists())
        for _ in 0 ..< 4 where !todayHealth.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(todayHealth.isHittable)
        capture(app, name: "06 — Здоровье на экране «Сегодня»")

        app.buttons["settings.open"].tap()
        XCTAssertTrue(settings.waitUntilExists())
        scrollToAndTap(app.buttons["health.settings"], in: app)
        XCTAssertTrue(healthSettings.waitUntilExists())
        let todayControl = showToday.switches.firstMatch
        scrollToAndTap(todayControl.exists ? todayControl : showToday, in: app)
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: showToday)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        healthSettings.buttons.firstMatch.tap()
        let done = settings.buttons["settings.done"]
        XCTAssertTrue(done.waitUntilHittable())
        done.tap()
        XCTAssertTrue(settings.waitUntilGone())
        XCTAssertTrue(tabs["Сегодня"].isSelected)
        XCTAssertTrue(todayHealth.waitUntilGone())
        for _ in 0 ..< 4 {
            app.swipeUp()
            XCTAssertFalse(todayHealth.exists)
        }

        healthTab.tap()
        XCTAssertTrue(home.waitUntilExists())
        verifyVisitCreation(in: app, addToCalendar: addToCalendar)
    }

    func testExplicitLockedHealthEntryShowsPaywallAndBlocksColdVisitLink() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let visitName = "Контрольный визит"
        let visit = "11111111-1111-4111-8111-111111111111"
        let diary = "22222222-2222-4222-8222-222222222222"
        let visitURL = "malysh://health/visits/\(visit)?baby=\(diary)"
        app.launchArguments = ["--ui-testing", "--reset-data", "--health-navigation-fixture", "--pro-locked"]
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))
        let tabs = app.tabBars.buttons
        tabs["Малыш"].tap()
        let profile = app.buttons["health.profile"]
        for _ in 0 ..< 8 where !profile.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(profile.waitUntilHittable())
        capture(app, name: "PL — Закрытый вход в здоровье из профиля")
        profile.tap()

        let dismiss = app.buttons["diary.pro.dismiss"]
        let close = app.buttons["health.intro.close"]
        XCTAssertTrue(close.waitUntilHittable())
        close.tap()
        XCTAssertTrue(close.waitUntilGone())
        XCTAssertFalse(dismiss.exists)
        XCTAssertTrue(profile.waitUntilHittable())

        tabs["Сегодня"].tap()
        app.buttons["settings.open"].tap()
        let settings = app.navigationBars["Настройки"]
        XCTAssertTrue(settings.waitUntilExists())
        scrollToAndTap(app.buttons["health.settings"], in: app)

        XCTAssertTrue(close.waitUntilHittable())
        scrollToAndTap(app.buttons["health.intro.skip"], in: app)
        XCTAssertTrue(dismiss.waitUntilHittable())
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "health.home").firstMatch.exists)
        capture(app, name: "PL — Экран Malysh Pro для здоровья")
        dismiss.tap()
        XCTAssertTrue(dismiss.waitUntilGone())

        let done = settings.buttons["settings.done"]
        XCTAssertTrue(done.waitUntilHittable())
        done.tap()
        XCTAssertTrue(settings.waitUntilGone())

        tabs["Малыш"].tap()
        scrollToAndTap(profile, in: app)
        XCTAssertTrue(dismiss.waitUntilHittable())
        XCTAssertFalse(close.exists)
        XCTAssertFalse(app.navigationBars["Здоровье"].exists)
        dismiss.tap()
        XCTAssertTrue(dismiss.waitUntilGone())

        app.terminate()
        app.launchArguments = ["--ui-testing", "--pro-locked"]
        try app.open(XCTUnwrap(URL(string: visitURL)))
        XCTAssertTrue(dismiss.waitUntilHittable())
        XCTAssertFalse(app.navigationBars["Визит"].exists)
        XCTAssertFalse(app.navigationBars[visitName].exists)
        XCTAssertFalse(app.staticTexts[visitName].firstMatch.exists)
        app.terminate()
    }

    private func completeHealthIntro(in app: XCUIApplication) {
        let mark = app.buttons["health.intro.mark"]
        XCTAssertTrue(mark.waitUntilExists())
        XCTAssertEqual(mark.value as? String, "Не выполнено")
        scrollToAndTap(mark, in: app)
        let marked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Выполнено"),
                                               object: mark)
        XCTAssertEqual(XCTWaiter.wait(for: [marked], timeout: 5), .completed)
        capture(app, name: "HE-N — Знакомство: отметка выполнения")

        app.swipeLeft()
        let reminder = app.switches["health.intro.reminder"]
        XCTAssertTrue(reminder.waitUntilExists())
        XCTAssertEqual(reminder.label, "Напомнить за час")
        let preview = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "Откройте приложение, чтобы посмотреть подробности."
        )).firstMatch
        for _ in 0 ..< 8 where !preview.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(preview.waitUntilHittable())
        capture(app, name: "HE-N — Знакомство: напоминание о визите")
        let reminderControl = reminder.switches.firstMatch.exists ? reminder.switches.firstMatch : reminder
        for _ in 0 ..< 8 where !reminderControl.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(reminderControl.waitUntilHittable())
        reminderControl.tap()
        let reminderOff = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"),
                                                    object: reminder)
        XCTAssertEqual(XCTWaiter.wait(for: [reminderOff], timeout: 5), .completed)

        scrollToAndTap(app.buttons["health.intro.next"], in: app)
        let result = app.buttons["health.intro.result"]
        scrollToAndTap(result, in: app)
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Развёрнуто"),
                                                 object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed)
        capture(app, name: "HE-N — Знакомство: результат визита")
        scrollToAndTap(app.buttons["health.intro.finish"], in: app)
    }

    private func verifyUpcomingEvents(_ heading: XCUIElement, in app: XCUIApplication) {
        for _ in 0 ..< 8 where !heading.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(heading.waitUntilHittable())
    }

    private func verifyVisitCreation(in app: XCUIApplication, addToCalendar: XCUIElement) {
        // HE-V: saving a visit from the one-month plan item opens the newly created visit.
        scrollToAndTap(app.buttons["health.home.doctor"], in: app)
        XCTAssertTrue(app.navigationBars["Врачи"].waitUntilExists())
        let pediatrician = "Педиатр"
        scrollToAndTap(app.collectionViews.buttons[pediatrician].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Пункт плана"].waitUntilExists())
        let age = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@ OR (label BEGINSWITH %@ AND (value == %@ OR label CONTAINS %@))",
                        "1 месяц", "Возраст", "1 месяц", "1 месяц")
        ).firstMatch
        for _ in 0 ..< 8 where !age.exists {
            app.swipeUp()
        }
        XCTAssertTrue(age.waitUntilExists())
        scrollToAndTap(app.buttons["Запланировать визит"], in: app)

        let editor = app.navigationBars["Новый визит"]
        XCTAssertTrue(editor.waitUntilExists())
        XCTAssertEqual(app.textFields["Название"].value as? String, pediatrician)
        for label in ["Начало", "Конец"] {
            let time = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            for _ in 0 ..< 8 where !time.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(time.waitUntilHittable())
        }
        capture(app, name: "HE-V — Начало и конец нового визита")
        let save = editor.buttons["Сохранить"]
        XCTAssertTrue(save.waitUntilEnabled())
        save.tap()
        XCTAssertTrue(editor.waitUntilGone())

        let visit = app.navigationBars[pediatrician]
        let compact = app.navigationBars["Визит"]
        XCTAssertTrue(visit.waitUntilExists() || (compact.exists && app.staticTexts[pediatrician].firstMatch.exists))
        for _ in 0 ..< 8 where !addToCalendar.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(addToCalendar.waitUntilHittable())
        capture(app, name: "HE-V — Карточка нового визита с кнопкой Календаря")

        let linkedItem = app.staticTexts.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "health.visit.plan.", pediatrician)
        ).firstMatch
        for _ in 0 ..< 8 where !linkedItem.exists {
            app.swipeUp()
        }
        capture(app, name: "HE-V — Пункты плана в новом визите")
        XCTAssertTrue(linkedItem.waitUntilExists())
        XCTAssertFalse(app.collectionViews.buttons[pediatrician].exists)

        let visitBar = compact.exists ? compact : visit
        visitBar.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Пункт плана"].waitUntilExists())
        for _ in 0 ..< 8 where !age.exists {
            app.swipeUp()
        }
        XCTAssertTrue(age.waitUntilExists())
    }

    func testOptionalVaccinationCourseIsOffByDefaultAndPersistsOptIn() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", "--health-navigation-fixture"]
        app.launch()
        openHealthFromProfile(in: app, skipIntro: true)
        scrollToAndTap(app.buttons["health.home.vaccine"], in: app)
        scrollToAndTap(app.buttons["health.optionalVaccines"], in: app)
        scrollToAndTap(app.buttons["health.optionalVaccines.rotavirus"], in: app)
        let enabled = app.switches["health.optionalVaccines.enabled"]
        XCTAssertTrue(enabled.waitUntilHittable())
        XCTAssertEqual(enabled.value as? String, "0")
        enabled.tap()
        let preview = app.staticTexts["health.optionalVaccines.preview"]
        for _ in 0 ..< 3 where !preview.exists {
            app.swipeUp()
        }
        XCTAssertTrue(preview.waitUntilExists())
        XCTAssertFalse(app.descendants(matching: .any)["health.optionalVaccines.nextDose"].exists)
        let save = app.buttons["health.optionalVaccines.save"]
        XCTAssertTrue(save.waitUntilHittable())
        save.tap()
        XCTAssertTrue(app.navigationBars["Дополнительные прививки"].waitUntilExists())

        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        openHealthFromProfile(in: app)
        scrollToAndTap(app.buttons["health.home.vaccine"], in: app)
        scrollToAndTap(app.buttons["health.optionalVaccines"], in: app)
        scrollToAndTap(app.buttons["health.optionalVaccines.rotavirus"], in: app)
        XCTAssertTrue(enabled.waitUntilHittable())
        XCTAssertEqual(enabled.value as? String, "1")
        enabled.tap()
        XCTAssertFalse(preview.exists)
        XCTAssertTrue(save.waitUntilHittable())
        save.tap()
        XCTAssertTrue(app.navigationBars["Дополнительные прививки"].waitUntilExists())

        scrollToAndTap(app.buttons["health.optionalVaccines.manualEntry"], in: app)
        XCTAssertTrue(app.navigationBars["Новая прививка"].waitUntilExists())
        XCTAssertTrue(app.textFields["Препарат"].exists)
        app.navigationBars["Новая прививка"].buttons["Отмена"].tap()
        scrollToAndTap(app.buttons["health.optionalVaccines.rotavirus"], in: app)
        XCTAssertEqual(enabled.value as? String, "0")
    }

    func testOptionalManualBexseroDoseRemainsVisibleWithCourseOff() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", "--health-navigation-fixture"]
        app.launch()
        openHealthFromProfile(in: app, skipIntro: true)
        scrollToAndTap(app.buttons["health.home.vaccine"], in: app)
        scrollToAndTap(app.buttons["health.optionalVaccines"], in: app)
        scrollToAndTap(app.buttons["health.optionalVaccines.manual.menB"], in: app)
        let product = app.buttons["health.optionalVaccines.manualProduct"]
        XCTAssertTrue(product.waitUntilHittable())
        product.tap()
        scrollToAndTap(app.buttons["Бексеро"], in: app)
        scrollToAndTap(app.buttons["health.optionalVaccines.manualContinue"], in: app)
        let fact = app.navigationBars["Новая прививка"]
        XCTAssertTrue(fact.waitUntilExists())
        XCTAssertFalse(app.textFields["Препарат"].exists)
        fact.buttons["Сохранить"].tap()
        let picker = app.navigationBars["Менингококк B"]
        XCTAssertTrue(picker.waitUntilExists())
        picker.buttons["Отмена"].tap()
        scrollToAndTap(app.buttons["health.optionalVaccines.history.menB"], in: app)
        XCTAssertTrue(app.buttons["health.optionalVaccines.recordedDose.menB"].firstMatch.waitUntilExists())
    }

    func testAddVaccinationFromHealthMenuAndDeleteItFromHistoryAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", "--health-navigation-fixture"]
        app.launch()
        openHealthFromProfile(in: app, skipIntro: true)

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
        capture(app, name: "HE-V — Меню добавления записи о здоровье")
        vaccination.tap()

        let title = "UI Test Infection"
        let form = app.navigationBars["Новая прививка"]
        let infections = app.textFields["Инфекции через запятую"]
        XCTAssertTrue(infections.waitUntilHittable())
        capture(app, name: "HE-V — Форма добавления прививки")
        infections.tap()
        infections.typeText("\(title)\n")
        let plan = app.buttons["Связать с пунктами плана"]
        let stages = app.collectionViews.descendants(matching: .any)
        let oneMonth = ageStage("1 месяц", in: stages)
        let twoMonths = ageStage("2 месяца", in: stages)
        scrollToAndTap(plan, in: app)
        for _ in 0 ..< 8 where !oneMonth.exists {
            app.swipeUp()
        }
        XCTAssertTrue(oneMonth.waitUntilExists())
        for _ in 0 ..< 4 where !twoMonths.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(twoMonths.isHittable)
        XCTAssertFalse(ageStage("12 месяцев", in: stages).exists)
        capture(app, name: "HE-V — Возрастные группы в плане прививок")
        let collapseLimit = app.frame.minY + app.frame.height * 0.75
        for _ in 0 ..< 8 {
            let above = !plan.exists || plan.frame.minY <= form.frame.maxY + 6
            let below = !above && plan.frame.midY > collapseLimit
            if !above, !below, plan.isHittable {
                break
            }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.56 : 0.44)).press(
                forDuration: 0.05,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.44 : 0.56))
            )
        }
        XCTAssertTrue(plan.isHittable)
        XCTAssertGreaterThan(plan.frame.minY, form.frame.maxY + 6)
        XCTAssertLessThanOrEqual(plan.frame.midY, collapseLimit)
        plan.tap()
        XCTAssertTrue(oneMonth.waitUntilGone())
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

        let details = app.navigationBars["Прививка"]
        XCTAssertTrue(details.waitUntilExists())
        XCTAssertTrue(app.staticTexts[title].exists)
        details.buttons["Удалить"].tap()
        let confirmation = app.alerts["Удалить запись?"]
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
        let healthSettings = app.navigationBars["Настройки здоровья"]
        let done = healthSettings.buttons["health.settings.done"]
        let tabs = app.tabBars.buttons
        let healthTab = tabs.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                  "health.tab", "Здоровье")).firstMatch
        let separateTab = app.switches["health.separateTab"]
        let tabControl = separateTab.switches.firstMatch
        let allAges = app.switches["Показывать все возрасты"]
        let nestedSwitch = allAges.switches.firstMatch

        func revealAllAges() {
            for _ in 0 ..< 8 where !allAges.isHittable && !nestedSwitch.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(allAges.waitUntilEnabled())
        }

        func closeSettings() {
            XCTAssertTrue(done.waitUntilHittable())
            done.tap()
            XCTAssertTrue(healthSettings.waitUntilGone())
            XCTAssertTrue(homeBar.buttons["health.home.more"].waitUntilHittable())
        }

        func switchSeparateTab(to value: String) {
            scrollToAndTap(tabControl.exists ? tabControl : separateTab, in: app)
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value),
                                                    object: separateTab)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
            XCTAssertTrue(done.isHittable)
            XCTAssertTrue((tabControl.exists ? tabControl : separateTab).isHittable)
        }

        // HE-N: opening the checklist must reflect the setting, not just the switch state.
        scrollToAndTap(doctors, in: app)
        XCTAssertTrue(checklistBar.waitUntilExists())
        XCTAssertTrue(app.collectionViews.buttons["Педиатр"].firstMatch.waitUntilExists())
        XCTAssertFalse(app.collectionViews.buttons["Комплексное УЗИ органов брюшной полости"].exists)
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

        openMorePage("Настройки здоровья", in: app)
        XCTAssertTrue(done.waitUntilHittable())
        XCTAssertTrue(separateTab.waitUntilExists())
        XCTAssertEqual(separateTab.value as? String, "0")
        capture(app, name: "HE-N — Настройки здоровья: верх")

        // HE-N: repeated toggles leave the sheet interactive. The underlying tab bar is only checked after dismissal.
        switchSeparateTab(to: "1")
        switchSeparateTab(to: "0")
        switchSeparateTab(to: "1")

        revealAllAges()
        XCTAssertEqual(allAges.value as? String, "0")
        capture(app, name: "HE-N — Возрастной календарь из меню «Ещё»")
        scrollToAndTap(nestedSwitch.exists ? nestedSwitch : allAges, in: app)
        let switchedOn = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@ AND enabled == YES", "1"), object: allAges
        )
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOn], timeout: 5), .completed)
        capture(app, name: "HE-N — Пояснение календаря при включённых всех возрастах")

        let replay = app.buttons["health.intro.replay"]
        let closeIntro = app.buttons["health.intro.close"]
        scrollToAndTap(replay, in: app)
        XCTAssertTrue(closeIntro.waitUntilHittable())
        XCTAssertTrue(app.staticTexts["Всё по возрасту"].waitUntilHittable())
        closeIntro.tap()
        XCTAssertTrue(closeIntro.waitUntilGone())
        XCTAssertTrue(done.waitUntilHittable())
        XCTAssertTrue(replay.waitUntilHittable())
        closeSettings()
        XCTAssertTrue(healthTab.waitUntilHittable())
        XCTAssertTrue(healthTab.isSelected)

        scrollToAndTap(doctors, in: app)
        XCTAssertTrue(checklistBar.waitUntilExists())
        for _ in 0 ..< 15 where !oneYear.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(oneYear.isHittable)
        checklistBar.buttons.firstMatch.tap()
        XCTAssertTrue(homeBar.waitUntilExists())

        openMorePage("Настройки здоровья", in: app)
        XCTAssertTrue(done.waitUntilHittable())
        XCTAssertTrue(separateTab.waitUntilExists())
        XCTAssertEqual(separateTab.value as? String, "1")
        switchSeparateTab(to: "0")
        revealAllAges()
        XCTAssertEqual(allAges.value as? String, "1")
        scrollToAndTap(nestedSwitch.exists ? nestedSwitch : allAges, in: app)
        let switchedOff = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@ AND enabled == YES", "0"), object: allAges
        )
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOff], timeout: 5), .completed)

        scrollToAndTap(app.buttons["О календаре России"], in: app)
        let calendarSources = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Источники календаря России")
        ).firstMatch
        for _ in 0 ..< 8 where !calendarSources.exists {
            app.swipeUp()
        }
        XCTAssertTrue(calendarSources.waitUntilExists())
        app.navigationBars["О календаре России"].buttons.firstMatch.tap()
        XCTAssertTrue(done.waitUntilHittable())

        let reminders = app.switches["Напоминания на этом iPhone"]
        for _ in 0 ..< 8 where !reminders.isHittable && !reminders.switches.firstMatch.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(reminders.isHittable || reminders.switches.firstMatch.isHittable)
        let importBackup = app.buttons["Выбрать зашифрованную копию"]
        scrollToAndTap(importBackup, in: app)
        let cancelImport = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label IN %@",
            "DOCPicker.cancelButton",
            ["Cancel", "Close", "Отменить", "Отмена", "Закрыть"]
        )).firstMatch
        XCTAssertTrue(cancelImport.waitUntilHittable(timeout: 25), app.debugDescription)
        cancelImport.tap()
        XCTAssertTrue(importBackup.waitUntilHittable(timeout: 5))
        XCTAssertTrue(healthSettings.exists)
        capture(app, name: "HE-N — Настройки здоровья: низ")
        closeSettings()
        XCTAssertFalse(healthTab.exists)
        XCTAssertTrue(tabs["Малыш"].isSelected)
    }

    private func ageStage(_ age: String, in stages: XCUIElementQuery) -> XCUIElement {
        stages.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", age, "\(age),")).firstMatch
    }

    private func verifyManualPlanCreation(in app: XCUIApplication) {
        // HE-V: an empty manual plan still offers creation, and cancel leaves it empty.
        openMorePage("Назначения врача", in: app)
        let manualPlans = app.navigationBars["Назначения врача"]
        let empty = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Назначений пока нет")
        ).firstMatch
        let add = app.buttons["Добавить назначение"]
        XCTAssertTrue(manualPlans.waitUntilExists())
        XCTAssertTrue(empty.waitUntilExists())
        capture(app, name: "HE-V — Пустые назначения врача")

        scrollToAndTap(add, in: app)
        let exam = app.buttons["Обследование"]
        XCTAssertTrue(exam.waitUntilHittable())
        exam.tap()

        let editor = app.navigationBars["Новое назначение"]
        XCTAssertTrue(editor.waitUntilExists())
        XCTAssertTrue(app.textFields["Название"].waitUntilExists())
        XCTAssertFalse(app.textFields["Инфекции через запятую"].exists)
        editor.buttons["Отмена"].tap()
        XCTAssertTrue(editor.waitUntilGone())
        XCTAssertTrue(manualPlans.waitUntilExists())
        XCTAssertTrue(empty.waitUntilExists())
        XCTAssertTrue(add.waitUntilHittable())
        manualPlans.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Здоровье"].waitUntilExists())
    }

    private func verifyExamCompletion(in app: XCUIApplication) {
        scrollToAndTap(app.buttons["health.home.exam"], in: app)
        let exams = app.navigationBars["Обследования"]
        XCTAssertTrue(exams.waitUntilExists())

        // HE-N / HE-V: only exams appear here, and their full names remain available to accessibility.
        let title = "Комплексное УЗИ органов брюшной полости"
        let mark = app.buttons["Отметить выполнение: \(title)"]
        let unmark = app.buttons["Снять отметку о выполнении: \(title)"]
        let row = app.collectionViews.buttons[title].firstMatch
        XCTAssertFalse(app.collectionViews.buttons["Педиатр"].exists)
        for _ in 0 ..< 8 where !mark.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(mark.isHittable)
        capture(app, name: "HE-N — Чеклист обследований")
        mark.tap()
        XCTAssertTrue(unmark.waitUntilHittable())
        XCTAssertTrue(exams.exists)
        XCTAssertFalse(app.navigationBars["Отметить выполнение"].exists)
        XCTAssertTrue(mark.waitUntilGone())
        capture(app, name: "HE-V — Быстрая отметка обследования")
        unmark.tap()
        XCTAssertTrue(mark.waitUntilHittable())
        XCTAssertTrue(unmark.waitUntilGone())

        // HE-V: the detailed editor still allows recording the exam with a date.
        scrollToAndTap(row, in: app)
        let plan = app.navigationBars["Пункт плана"]
        XCTAssertTrue(plan.waitUntilExists())
        scrollToAndTap(app.buttons["Записать выполнение"], in: app)
        let fact = app.navigationBars["Добавить запись"]
        XCTAssertTrue(fact.waitUntilExists())
        XCTAssertEqual(app.textFields["Название"].value as? String, title)
        let date = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Дата выполнения")
        ).firstMatch
        XCTAssertTrue(date.waitUntilExists())
        fact.buttons["Сохранить"].tap()
        XCTAssertTrue(fact.waitUntilGone())
        plan.buttons.firstMatch.tap()
        XCTAssertTrue(exams.waitUntilExists())
        let completed = app.collectionViews.buttons.matching(
            NSPredicate(format: "label == %@ AND value CONTAINS %@", title, "Выполнено")
        ).firstMatch
        XCTAssertTrue(completed.waitUntilExists())

        // HE-V: opening the completion must not offer a recursive link to the same plan item.
        scrollToAndTap(completed, in: app)
        XCTAssertTrue(plan.waitUntilExists())
        let completion = app.collectionViews.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Выполнено")
        ).firstMatch
        for _ in 0 ..< 8 where !completion.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(completion.isHittable)
        capture(app, name: "HE-V — Выполненный пункт плана")
        completion.tap()
        let details = app.navigationBars["Обследование"]
        XCTAssertTrue(details.waitUntilExists())
        let closedItem = app.staticTexts.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "health.fact.plan.", title)
        ).firstMatch
        for _ in 0 ..< 8 where !closedItem.exists {
            app.swipeUp()
        }
        XCTAssertTrue(closedItem.waitUntilExists())
        XCTAssertFalse(app.collectionViews.buttons[title].exists)

        details.buttons.firstMatch.tap()
        XCTAssertTrue(plan.waitUntilExists())
        plan.buttons.firstMatch.tap()
        XCTAssertTrue(exams.waitUntilExists())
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

    private func openHealthFromProfile(in app: XCUIApplication, skipIntro: Bool = false) {
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))
        app.tabBars.buttons["Малыш"].tap()
        let profile = app.buttons["health.profile"]
        XCTAssertTrue(profile.waitUntilHittable())
        profile.tap()
        if skipIntro {
            scrollToAndTap(app.buttons["health.intro.skip"], in: app)
        }
        XCTAssertTrue(app.navigationBars["Здоровье"].waitUntilExists())
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

import XCTest

@MainActor
final class MalyshUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(reset: Bool = true, appearance: [String] = []) -> XCUIApplication {
        let app = testApplication()
        app.launchArguments = testLaunchArguments(["--ui-testing"] + (reset ? ["--reset-data"] : []) + appearance)
        app.launch()
        XCTAssertTrue(app.buttons["action.feed"].waitUntilExists(timeout: 10))
        return app
    }

    /// Strips the trailing relative age ("30 мин назад") from an event label so a
    /// relaunch comparison is not flaky on a minute boundary.
    private func eventLabelWithoutAge(_ label: String) -> String {
        let parts = label.components(separatedBy: ", ")
        guard let last = parts.last, last.contains("назад") else { return label }
        return parts.dropLast().joined(separator: ", ")
    }

    private func tap(_ app: XCUIApplication, id: String, label: String? = nil) {
        if id.hasPrefix("feed.") || id.hasPrefix("diaper.") {
            // A button-scoped query avoids an expensive whole-hierarchy scan.
            let action = app.buttons.matching(identifier: id).firstMatch
            if action.waitUntilExists(timeout: 2) {
                action.tap()
                return
            }
            guard let label else { XCTFail("Не найдена кнопка \(id)"); return }
            let sheetAction = app.sheets.buttons[label].firstMatch
            if sheetAction.waitUntilExists(timeout: 2) {
                sheetAction.tap()
                return
            }
            let fallback = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(fallback.waitUntilExists(timeout: 5))
            fallback.tap()
            return
        }
        let identified = app.buttons[id]
        if identified.waitUntilExists(timeout: 2) {
            reveal(identified, in: app); identified.tap(); return
        }
        guard let label else { XCTFail("Не найдена кнопка \(id)"); return }
        let fallback = app.buttons[label]
        XCTAssertTrue(fallback.waitUntilExists(timeout: 5))
        fallback.tap()
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0 ..< 6 {
            if element.exists, element.isHittable {
                return
            }
            // Swipe the app window directly. A firstMatch ScrollView can be
            // replaced during navigation between exists and swipeUp, which
            // fails the test on an otherwise healthy screen.
            app.swipeUp()
        }
    }

    /// Scrolls the editor form to `element` with drags that start in the part of the form left
    /// visible above the keyboard. A swipe from the screen centre lands on the number pad at
    /// accessibility sizes and never reaches the form.
    private func revealEditorRow(_ element: XCUIElement, in app: XCUIApplication) {
        let form = app.collectionViews.containing(.datePicker, identifier: "editor.start").firstMatch
        XCTAssertTrue(form.waitUntilExists(timeout: 5), "Не найдена прокручиваемая форма редактора")
        for _ in 0 ..< 8 where !element.isHittable {
            let frame = form.frame
            let keyboardTop = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame.minY : frame.maxY
            let visible = min(frame.maxY, keyboardTop) - frame.minY
            guard visible > 80 else {
                XCTFail("Над клавиатурой не осталось видимой части формы редактора")
                return
            }
            // The drag runs in the gutter of the form, clear of its controls.
            let start = form.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: (visible * 0.85) / frame.height))
            let end = form.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: (visible * 0.15) / frame.height))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }

    private func openTab(_ app: XCUIApplication, _ label: String) {
        let tabBarItem = app.tabBars.buttons[label]
        if tabBarItem.exists {
            tabBarItem.tap()
            return
        }

        // iPhone Duo exposes the tab strip as plain buttons without a tab bar container.
        let item = app.buttons[label].firstMatch
        XCTAssertTrue(item.waitUntilExists(timeout: 5), "Не найдена вкладка «\(label)»")
        item.tap()
    }

    private func goBack(in app: XCUIApplication) {
        let barButton = app.navigationBars.buttons.firstMatch
        if barButton.waitUntilExists(timeout: 2) {
            barButton.tap()
            return
        }

        // iPhone Duo shows the system back button in the side gutter, not in the navigation bar.
        let back = app.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.waitUntilExists(timeout: 5), "Не найдена кнопка «Назад»")
        back.tap()
    }

    private func scrollEditorFormBackToTop(_ app: XCUIApplication) {
        let save = app.buttons["editor.save"]
        guard !save.exists else { return }

        // iPhone Duo auto-hides the sheet chrome while the form is scrolled;
        // a user scrolls the editor form back up before saving.
        let form = app.collectionViews.allElementsBoundByIndex.first { $0.isHittable }
        guard let form else {
            XCTFail("Не найдена прокручиваемая форма редактора")
            return
        }
        for _ in 0 ..< 4 {
            if save.exists {
                break
            }
            form.swipeDown()
        }
    }

    private func button(_ app: XCUIApplication, prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Full-screen capture for editor states: includes the system keyboard that app screenshots can miss.
    private func captureScreen(name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func replace(_ field: XCUIElement, with text: String) {
        field.tap()
        if let old = field.value as? String, old != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
    }

    func testDiaperPersistsCanBeEditedAndDeleted() {
        let app = launch()
        tap(app, id: "action.diaper")
        tap(app, id: "diaper.wet", label: "Мокрый")
        XCTAssertTrue(button(app, prefix: "event.").waitUntilExists(timeout: 5))
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing"])
        app.launch()
        let row = button(app, prefix: "event.")
        XCTAssertTrue(row.waitUntilExists(timeout: 10))
        reveal(row, in: app)
        row.tap()
        let note = app.textFields["Заметка о событии"]
        XCTAssertTrue(note.waitUntilExists(timeout: 5))
        reveal(note, in: app)
        note.tap()
        note.typeText("Проверено")
        tap(app, id: "editor.save")
        XCTAssertTrue(row.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Проверено"].waitUntilExists(timeout: 5))
        reveal(row, in: app)
        row.tap()
        let delete = app.buttons["editor.toolbar.delete"]
        XCTAssertTrue(delete.waitUntilExists(timeout: 5))
        delete.tap()
        let confirmDelete = app.alerts.buttons["Удалить"].firstMatch
        XCTAssertTrue(confirmDelete.waitUntilExists(timeout: 5))
        confirmDelete.tap()
        XCTAssertTrue(button(app, prefix: "event.").waitUntilGone(timeout: 5))

        // SO: usual colors must not offer sources, and opening sources for
        // black must preserve the selection. Changing to wet clears observations.
        tap(app, id: "action.diaper")
        tap(app, id: "diaper.details", label: "Указать подробности")
        let type = app.buttons["editor.diaper.type"]
        XCTAssertTrue(type.waitUntilExists(timeout: 5))
        XCTAssertTrue(type.label.contains("Стул") || (type.value as? String) == "Стул")

        let mustard = app.buttons["stool.color.mustard"]
        reveal(mustard, in: app)
        mustard.tap()

        let colorSources = app.descendants(matching: .any).matching(identifier: "stool.sources.color").firstMatch
        XCTAssertFalse(colorSources.exists)
        let black = app.buttons["stool.color.black"]
        for _ in 0 ..< 4 where !black.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(black.isHittable)
        black.tap()
        reveal(colorSources, in: app)
        colorSources.tap()
        let source = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "stool.source.")).firstMatch
        reveal(source, in: app)
        XCTAssertTrue(source.waitUntilExists(timeout: 5))
        XCTAssertTrue(source.isHittable)
        goBack(in: app)
        for _ in 0 ..< 4 where !mustard.isHittable || !black.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(black.isSelected)
        XCTAssertTrue(mustard.isHittable)
        mustard.tap()

        let stoolOptionIDs = ["stool.consistency.loose", "stool.blood"]
        for id in stoolOptionIDs {
            let option = app.buttons[id]
            reveal(option, in: app)
            XCTAssertTrue(option.isHittable, "Не найден параметр \(id)")
            option.tap()
        }
        scrollEditorFormBackToTop(app)
        tap(app, id: "editor.save")
        XCTAssertTrue(app.buttons["editor.save"].waitUntilGone(timeout: 5))

        openTab(app, "История")
        let stoolRow = button(app, prefix: "event.")
        XCTAssertTrue(stoolRow.waitUntilExists(timeout: 5))
        let savedStoolRow = app.buttons[stoolRow.identifier]
        let stoolLabels = ["Горчичный", "Жидкий", "Заметна кровь"]
        for label in stoolLabels {
            XCTAssertTrue(savedStoolRow.label.contains(label), "В истории нет характеристики «\(label)»")
        }

        openTab(app, "Статистика")
        let stoolStatistics = app.staticTexts["statistics.stool"]
        reveal(stoolStatistics, in: app)
        XCTAssertTrue(stoolStatistics.exists)

        openTab(app, "История")
        XCTAssertTrue(savedStoolRow.waitUntilExists(timeout: 5))
        reveal(savedStoolRow, in: app)
        savedStoolRow.tap()
        if app.buttons["event.detail.edit"].exists {
            tap(app, id: "event.detail.edit")
        }
        XCTAssertTrue(type.waitUntilExists(timeout: 5))
        type.tap()
        let wetButton = app.buttons["Мокрый"].firstMatch
        let wet = wetButton.waitUntilExists(timeout: 2) ? wetButton : app.menuItems["Мокрый"].firstMatch
        XCTAssertTrue(wet.waitUntilExists(timeout: 5))
        wet.tap()
        scrollEditorFormBackToTop(app)
        tap(app, id: "editor.save")
        XCTAssertTrue(app.buttons["editor.save"].waitUntilGone(timeout: 5))
        XCTAssertTrue(savedStoolRow.waitUntilExists(timeout: 5))
        XCTAssertTrue(savedStoolRow.label.contains("Мокрый"))
        for label in stoolLabels {
            XCTAssertFalse(savedStoolRow.label.contains(label), "После сохранения мокрого осталась «\(label)»")
        }
    }

    func testBottleCancelKeepsTodayActionsAvailable() {
        let app = launch()
        tap(app, id: "action.feed")
        tap(app, id: "feed.bottle")

        let cancel = app.buttons["editor.cancel"]
        XCTAssertTrue(cancel.waitUntilExists(timeout: 5))
        cancel.tap()

        XCTAssertTrue(app.buttons["action.diaper"].waitUntilExists(timeout: 5))
        tap(app, id: "action.diaper")
        tap(app, id: "diaper.wet", label: "Мокрый")

        let confirmation = app.descendants(matching: .any)
            .matching(identifier: "today.event.saved").firstMatch
        XCTAssertTrue(confirmation.waitUntilExists(timeout: 3))

        tap(app, id: "action.feed")
        XCTAssertTrue(app.buttons["feed.left"].waitUntilExists(timeout: 5))
    }

    /// FR: a lone snack excluded from reminders is still the last feed on «Сегодня» but leaves
    /// no countdown; the saved switch survives a relaunch, and clearing it brings the countdown back.
    func testSnackExcludedFromRemindersKeepsLastFeedWithoutCountdown() {
        func snackRow(in app: XCUIApplication) -> XCUIElement {
            app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "event.", "30 мл"
            )).firstMatch
        }
        func todaySummary(_ id: String, in app: XCUIApplication) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        let lastFeed = "today.feeding.last"
        let countdown = "today.feeding.countdown"

        // The countdown follows only the feeds that count for reminders.
        let app = launch(appearance: ["--light-mode"])
        tap(app, id: "settings.open")
        tapSettingsRow(app, id: "settings.feeding")
        let showsInterval = app.switches["feeding-reminder.shows-interval"]
        revealReminderRow(showsInterval, in: app)
        XCTAssertTrue(showsInterval.waitUntilExists(timeout: 5))
        XCTAssertEqual(showsInterval.value as? String, "0")
        tapReminderToggle(showsInterval)
        XCTAssertEqual(showsInterval.value as? String, "1")
        returnToSettingsRoot(app, from: "Кормление")
        dismissSettings(app)

        tap(app, id: "action.feed")
        tap(app, id: "feed.bottle", label: "Бутылочка: смесь")
        let volume = app.textFields["editor.volume"]
        XCTAssertTrue(volume.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitUntilExists(timeout: 5))
        volume.typeText("30")
        let excluded = app.switches["editor.reminder.excluded"]
        revealEditorRow(excluded, in: app)
        XCTAssertTrue(excluded.waitUntilHittable(timeout: 5))
        XCTAssertEqual(excluded.value as? String, "0")
        tapReminderToggle(excluded)
        XCTAssertEqual(excluded.value as? String, "1")
        captureScreen(name: "Бутылочка — не учитывать для напоминаний, светлая тема")
        tap(app, id: "editor.save")

        let lastFeedSummary = todaySummary(lastFeed, in: app)
        if !lastFeedSummary.exists {
            app.swipeDown()
        }
        XCTAssertTrue(lastFeedSummary.waitUntilExists(timeout: 5))
        XCTAssertFalse(todaySummary(countdown, in: app).exists)
        let todaySnack = snackRow(in: app)
        reveal(todaySnack, in: app)
        XCTAssertTrue(todaySnack.waitUntilHittable(timeout: 5))

        let restored = launch(reset: false, appearance: ["--dark-mode"])
        openTab(restored, "История")
        let savedSnack = snackRow(in: restored)
        reveal(savedSnack, in: restored)
        XCTAssertTrue(savedSnack.waitUntilHittable(timeout: 5))
        savedSnack.tap()
        if restored.buttons["event.detail.edit"].exists {
            tap(restored, id: "event.detail.edit")
        }
        let savedExcluded = restored.switches["editor.reminder.excluded"]
        revealEditorRow(savedExcluded, in: restored)
        XCTAssertTrue(savedExcluded.waitUntilHittable(timeout: 5))
        XCTAssertEqual(savedExcluded.value as? String, "1")
        captureScreen(name: "Бутылочка — не учитывать для напоминаний, тёмная тема")
        tapReminderToggle(savedExcluded)
        XCTAssertEqual(savedExcluded.value as? String, "0")
        tap(restored, id: "editor.save")
        XCTAssertTrue(restored.buttons["editor.save"].waitUntilGone(timeout: 5))

        openTab(restored, "Сегодня")
        let restoredCountdown = todaySummary(countdown, in: restored)
        if !restoredCountdown.exists {
            restored.swipeDown()
        }
        XCTAssertTrue(restoredCountdown.waitUntilExists(timeout: 5))
    }

    func testCareObservationsOptInInspectAndHide() throws {
        let app = launch(appearance: ["--observations-fixture", "--light-mode"])
        XCTAssertFalse(app.buttons["observations.home"].exists)
        openTab(app, "Статистика")
        tap(app, id: "observations.settings")
        let enabled = app.switches["observations.enabled"]
        XCTAssertTrue(enabled.waitUntilExists(timeout: 5))
        let control = enabled.switches.firstMatch
        if control.exists {
            control.tap()
        } else {
            enabled.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        XCTAssertEqual(enabled.value as? String, "1")
        tap(app, id: "observations.coverage.breast")
        let allFeedings = app.sheets.buttons["observations.coverage.all"].firstMatch
        XCTAssertTrue(allFeedings.waitUntilExists(timeout: 5))
        allFeedings.tap()
        goBack(in: app)
        tap(app, id: "observations.active.breast")
        XCTAssertTrue(app.navigationBars["Наблюдение"].waitUntilExists(timeout: 5))
        capture(app, name: "Подробности наблюдения · светлая тема")
        tap(app, id: "observations.events")
        XCTAssertTrue(app.navigationBars["Записи кормлений"].waitUntilExists(timeout: 5))
        XCTAssertTrue(button(app, prefix: "event.").waitUntilExists(timeout: 5))
        XCTAssertTrue(button(app, prefix: "event.").label.contains("Грудь"))
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Бутылочка")).firstMatch.exists)
        capture(app, name: "Записи кормлений наблюдения")

        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--dark-mode", "--large-text"])
        app.launch()
        tap(app, id: "observations.home")
        XCTAssertTrue(app.navigationBars["Наблюдение"].waitUntilExists(timeout: 5))
        capture(app, name: "Подробности наблюдения · тёмная тема и крупный текст")
        try app.open(XCTUnwrap(URL(string: "malysh://widget/today")))
        XCTAssertTrue(app.navigationBars["Сегодня"].waitUntilExists(timeout: 5))
        tap(app, id: "observations.home")
        reveal(app.buttons["observations.missing.breast"], in: app)
        tap(app, id: "observations.missing.breast")
        tap(app, id: "observations.missing.toggle", label: "Отметить пропуски")
        XCTAssertTrue(app.buttons["Вернуть день в сравнение"].waitUntilExists(timeout: 5))
        tap(app, id: "observations.missing.toggle", label: "Вернуть день в сравнение")
        goBack(in: app)
        reveal(app.buttons["observations.hide"], in: app)
        tap(app, id: "observations.hide")
        XCTAssertTrue(app.navigationBars["Сегодня"].waitUntilExists(timeout: 5))
        XCTAssertFalse(app.buttons["observations.home"].exists)
        openTab(app, "Статистика")
        XCTAssertFalse(app.buttons["observations.active.breast"].exists)
    }

    func testBreastAndSleepTimersSurviveRestart() {
        let app = launch()
        tap(app, id: "action.feed")
        tap(app, id: "feed.left", label: "Левая грудь")
        let switchSide = button(app, prefix: "timer.switch.")
        XCTAssertTrue(switchSide.waitUntilExists(timeout: 5))
        reveal(switchSide, in: app)
        switchSide.tap()
        let finishBreast = button(app, prefix: "timer.finish.")
        XCTAssertTrue(finishBreast.waitUntilExists(timeout: 5))
        reveal(finishBreast, in: app)
        finishBreast.tap()
        let lastFeed = app.descendants(matching: .any).matching(identifier: "today.feeding.last").firstMatch
        XCTAssertTrue(lastFeed.waitUntilExists(timeout: 5))

        // U: manual breast entry edits whole minutes directly: fields prefill 10/0,
        // the typed value saves without touching the date picker.
        let manualAdd = app.descendants(matching: .any).matching(identifier: "manual.add").firstMatch
        XCTAssertTrue(manualAdd.waitUntilExists(timeout: 5))
        manualAdd.tap()
        let manualBreast = app.buttons["Грудь вручную"].firstMatch
        XCTAssertTrue(manualBreast.waitUntilExists(timeout: 5))
        manualBreast.tap()
        let leftMinutes = app.textFields["editor.breast.left"]
        let rightMinutes = app.textFields["editor.breast.right"]
        XCTAssertTrue(leftMinutes.waitUntilExists(timeout: 5))
        XCTAssertTrue(rightMinutes.waitUntilExists(timeout: 5))
        XCTAssertEqual(leftMinutes.value as? String, "10")
        XCTAssertEqual(rightMinutes.value as? String, "0")
        reveal(leftMinutes, in: app)
        replace(leftMinutes, with: "5")
        captureScreen(name: "Грудь — ввод минут кормления")
        tap(app, id: "editor.save")
        XCTAssertTrue(app.staticTexts["Л 5 мин · П 0 мин"].waitUntilExists(timeout: 5))

        tap(app, id: "action.sleep")
        XCTAssertTrue(button(app, prefix: "timer.finish.").waitUntilExists(timeout: 5))
        // U: starting sleep must not hide elapsed feeding time with the interval off.
        XCTAssertTrue(lastFeed.exists)
        XCTAssertFalse(app.buttons["action.sleep"].isEnabled)
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing"])
        app.launch()
        let finishSleep = button(app, prefix: "timer.finish.")
        XCTAssertTrue(finishSleep.waitUntilExists(timeout: 10))
        let sleepID = finishSleep.identifier.dropFirst("timer.finish.".count)
        let sleepRow = app.buttons["event.\(sleepID)"]
        XCTAssertTrue(sleepRow.waitUntilExists(timeout: 5))
        reveal(sleepRow, in: app)
        sleepRow.tap()
        XCTAssertTrue(finishSleep.isHittable)
        openTab(app, "История")
        XCTAssertTrue(sleepRow.waitUntilExists(timeout: 5))
        sleepRow.tap()
        XCTAssertTrue(app.navigationBars["Сегодня"].waitUntilExists(timeout: 5))
        XCTAssertTrue(finishSleep.isHittable)
        finishSleep.tap()
        let savedSleep = app.descendants(matching: .any).matching(identifier: "today.sleep.saved").firstMatch
        XCTAssertTrue(savedSleep.waitUntilExists(timeout: 3))
        XCTAssertTrue(app.staticTexts["После пробуждения"].waitUntilExists(timeout: 5))
        XCTAssertTrue(lastFeed.exists)
        capture(app, name: "Сегодня после завершения сна")
        openTab(app, "История")
        XCTAssertTrue(sleepRow.waitUntilExists(timeout: 5))
        capture(app, name: "История кормления и сна")

        openTab(app, "Сегодня")
        tap(app, id: "action.sleep")
        let nextFinishSleep = button(app, prefix: "timer.finish.")
        XCTAssertTrue(nextFinishSleep.waitUntilExists(timeout: 5))
        let nextTimerIdentifier = nextFinishSleep.identifier
        XCTAssertNotEqual(nextTimerIdentifier, "timer.finish.\(sleepID)")

        openTab(app, "История")
        XCTAssertTrue(sleepRow.waitUntilExists(timeout: 5))
        reveal(sleepRow, in: app)
        sleepRow.tap()
        let note = app.textFields["Заметка о событии"]
        XCTAssertTrue(note.waitUntilExists(timeout: 5))
        reveal(note, in: app)
        note.tap()
        note.typeText("Дневной сон")
        scrollEditorFormBackToTop(app)
        tap(app, id: "editor.save")
        XCTAssertTrue(app.staticTexts["Дневной сон"].waitUntilExists(timeout: 5))
        openTab(app, "Сегодня")
        XCTAssertTrue(app.buttons[nextTimerIdentifier].waitUntilExists(timeout: 5))

        tap(app, id: "action.feed")
        tap(app, id: "feed.left", label: "Левая грудь")
        XCTAssertTrue(button(app, prefix: "timer.switch.").waitUntilExists(timeout: 5))
        if !app.buttons[nextTimerIdentifier].isHittable {
            app.scrollViews.firstMatch.swipeDown()
        }
        tap(app, id: nextTimerIdentifier)
        XCTAssertTrue(savedSleep.waitUntilExists(timeout: 3))
        XCTAssertTrue(button(app, prefix: "timer.switch.").exists)

        openTab(app, "Статистика")
        XCTAssertTrue(app.navigationBars["Статистика"].waitUntilExists(timeout: 5))
        capture(app, name: "Статистика кормления и сна")
        verifyStatisticsReturnToToday(in: app)
    }

    private func verifyStatisticsReturnToToday(in app: XCUIApplication) {
        let picker = app.datePickers["statistics.date"]
        XCTAssertTrue(picker.waitUntilExists(timeout: 5))
        let todayButton = app.buttons["statistics.today"]
        XCTAssertFalse(todayButton.exists)
        guard let today = picker.buttons.firstMatch.value as? String else {
            XCTFail("У текущей даты отсутствует значение")
            return
        }
        chooseYesterday(in: picker, app: app, title: "Статистика")
        XCTAssertTrue(todayButton.waitUntilExists(timeout: 5))
        XCTAssertNotEqual(picker.buttons.firstMatch.value as? String, today)
        todayButton.tap()
        XCTAssertTrue(todayButton.waitUntilGone(timeout: 5))
        XCTAssertEqual(picker.buttons.firstMatch.value as? String, today)
    }

    private func chooseYesterday(in picker: XCUIElement, app: XCUIApplication, title: String) {
        picker.buttons.firstMatch.tap()
        let calendar = Calendar.current
        let now = Date()
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else {
            XCTFail("Не удалось вычислить вчерашний день")
            return
        }
        if !calendar.isDate(now, equalTo: yesterday, toGranularity: .month) {
            app.buttons["DatePicker.PreviousMonth"].tap()
        }
        let dayNumber = String(calendar.component(.day, from: yesterday))
        let calendarGrid = app.datePickers.containing(.button, identifier: "DatePicker.NextMonth")
            .firstMatch.collectionViews.firstMatch
        let previousDay = calendarGrid.buttons.containing(.staticText, identifier: dayNumber).firstMatch
        XCTAssertTrue(previousDay.waitUntilExists(timeout: 5))
        previousDay.tap()
        if calendarGrid.exists {
            app.navigationBars[title].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(calendarGrid.waitUntilGone(timeout: 5))
        }
    }

    func testRedundantProfileCleanupRequiresConfirmationAndPreservesFamily() {
        let app = launch(appearance: [
            "--family-fixture",
            "--cached-family-fixture",
            "--redundant-fixture",
            "--light-mode",
        ])
        let familyEvents = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "event."))
            .allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(familyEvents.contains { $0.contains("Семейная запись") })
        let familyStatus = app.descendants(matching: .any).matching(identifier: "family.status").firstMatch
        let sharedDiaryLabel = app.staticTexts.matching(NSPredicate(format: "label == %@", "Общий дневник")).firstMatch
        tap(app, id: "settings.open")
        assertNoDiaryPickerInDiaryManagement(app)
        tapSettingsRow(app, id: "settings.family")
        XCTAssertTrue(familyStatus.waitUntilExists(timeout: 5))
        XCTAssertTrue(sharedDiaryLabel.waitUntilExists(timeout: 5))
        capture(app, name: "Семья — светлая тема")
        let cleanup = app.buttons["family.cleanup"]
        reveal(cleanup, in: app)
        XCTAssertTrue(cleanup.waitUntilExists(timeout: 5))
        cleanup.tap()
        let dialog = app.alerts["Удалить лишний «Малыш»?"].firstMatch
        XCTAssertTrue(dialog.waitUntilExists(timeout: 5))
        XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Записей для удаления: 1"))
            .firstMatch.waitUntilExists(timeout: 5))
        capture(app, name: "Подтверждение удаления лишнего дневника")
        let cancel = dialog.buttons["Отмена"].firstMatch
        XCTAssertTrue(cancel.waitUntilExists(timeout: 5))
        cancel.tap()
        XCTAssertTrue(dialog.waitUntilGone(timeout: 5))
        XCTAssertTrue(cleanup.exists)
        reveal(cleanup, in: app)
        cleanup.tap()
        XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Записей для удаления: 1"))
            .firstMatch.waitUntilExists(timeout: 5))
        let confirm = dialog.buttons["Удалить лишний «Малыш»"].firstMatch
        XCTAssertTrue(confirm.waitUntilExists(timeout: 5))
        confirm.tap()
        XCTAssertTrue(cleanup.waitUntilGone(timeout: 5))
        for _ in 0 ..< 4 where !familyStatus.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(familyStatus.waitUntilExists(timeout: 5))
        XCTAssertTrue(sharedDiaryLabel.waitUntilExists(timeout: 5))
        app.terminate()
        app.launchArguments = testLaunchArguments([
            "--ui-testing",
            "--cached-family-fixture",
            "--dark-mode",
            "--large-text",
        ])
        app.launch()
        XCTAssertTrue(app.buttons["settings.open"].waitUntilExists(timeout: 10))
        let restoredEvents = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "event."))
            .allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(restoredEvents.map(eventLabelWithoutAge), familyEvents.map(eventLabelWithoutAge))
        tap(app, id: "settings.open")
        tapSettingsRow(app, id: "settings.family")
        XCTAssertTrue(familyStatus.waitUntilExists(timeout: 5))
        XCTAssertTrue(sharedDiaryLabel.waitUntilExists(timeout: 5))
        let cachedPartner = app.descendants(matching: .any).matching(identifier: "family.member.cached-1").firstMatch
        reveal(cachedPartner, in: app)
        XCTAssertTrue(cachedPartner.waitUntilExists(timeout: 5))
        XCTAssertTrue(cachedPartner.label.contains("Анна"))
        XCTAssertFalse(app.buttons["family.member.cached-1"].exists)
        capture(app, name: "Семья из кэша — тёмная тема")
        let manage = app.buttons["invite-family"]
        for _ in 0 ..< 4 where !manage.exists {
            app.swipeUp()
        }
        XCTAssertTrue(manage.waitUntilExists(timeout: 5))
        XCTAssertTrue(manage.label.contains("Управлять доступом"))
        XCTAssertFalse(manage.isEnabled)
        XCTAssertFalse(app.buttons["family.cleanup"].exists)
        returnToSettingsRoot(app, from: "Семья и доступ")
        assertNoDiaryPickerInDiaryManagement(app)
    }

    private func assertNoDiaryPickerInDiaryManagement(_ app: XCUIApplication) {
        tapSettingsRow(app, id: "diary.manage")
        XCTAssertTrue(app.navigationBars["Дневники"].waitUntilExists())
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "diary-picker").firstMatch.exists)
        returnToSettingsRoot(app, from: "Дневники")
    }

    private func tapSettingsRow(_ app: XCUIApplication, id: String) {
        XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists())
        let row = app.buttons[id]
        reveal(row, in: app)
        XCTAssertTrue(row.waitUntilHittable())
        row.tap()
    }

    func testDiaryResetRequiresConfirmationAndStaysEmptyAfterRelaunch() {
        let app = launch(appearance: ["--dark-mode", "--large-text"])
        tap(app, id: "action.diaper")
        tap(app, id: "diaper.wet", label: "Мокрый")
        let event = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "event.")).firstMatch
        XCTAssertTrue(event.waitUntilExists(timeout: 5))
        tap(app, id: "settings.open")
        tapSettingsRow(app, id: "diary.manage")
        tap(app, id: "diary.reset")
        let alert = app.alerts["Начать заново?"].firstMatch
        XCTAssertTrue(alert.waitUntilExists(timeout: 5))
        alert.buttons["Отмена"].firstMatch.tap()
        app.terminate()
        _ = launch(reset: false, appearance: ["--dark-mode", "--large-text"])
        XCTAssertTrue(event.waitUntilExists(timeout: 5))

        tap(app, id: "settings.open")
        tapSettingsRow(app, id: "diary.manage")
        tap(app, id: "diary.reset")
        XCTAssertTrue(alert.waitUntilExists(timeout: 5))
        alert.buttons["diary.reset.confirm"].firstMatch.tap()
        XCTAssertTrue(app.buttons["onboarding.create"].waitUntilExists(timeout: 5))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing"])
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.create"].waitUntilExists(timeout: 10))
        XCTAssertFalse(event.exists)
    }

    // DR: the missing-key warning is a second, cancellable decision. This UI
    // fixture uses synthetic values; it does not simulate CloudKit.
    func testMissingHealthKeyWarningCanBeCancelledWithoutDeletion() {
        for (name, appearance) in [("light", ["--light-mode"]), ("dark-large", ["--dark-mode", "--large-text"])] {
            let fixture = ["--diary-health-risk-fixture"] + appearance
            let app = launch(appearance: fixture)
            tap(app, id: "action.diaper")
            tap(app, id: "diaper.wet", label: "Мокрый")
            let event = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "event.")).firstMatch
            XCTAssertTrue(event.waitUntilExists(timeout: 5))
            tap(app, id: "settings.open")
            tapSettingsRow(app, id: "diary.manage")
            tap(app, id: "diary.reset")
            let initial = app.alerts["Начать заново?"].firstMatch
            XCTAssertTrue(initial.waitUntilExists(timeout: 5))
            initial.buttons["diary.reset.confirm"].firstMatch.tap()
            let warning = app.alerts["Ключ семейной копии здоровья не найден"].firstMatch
            XCTAssertTrue(warning.waitUntilExists(timeout: 5))
            XCTAssertTrue(warning.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "зашифрованная копия останется на сервере")
            ).firstMatch.exists)
            XCTAssertTrue(warning.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "на устройстве с ключом")
            ).firstMatch.exists)
            XCTAssertTrue(warning.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "партнёр может временно сохранить")
            ).firstMatch.exists)
            XCTAssertTrue(warning.buttons["diary.healthRisk.confirm"].exists)
            XCTAssertEqual(warning.buttons["diary.healthRisk.confirm"].firstMatch.label, "Удалить и начать заново")
            let frame = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            frame.name = "missing-health-key-risk-warning-\(name)"
            frame.lifetime = .keepAlways
            add(frame)
            warning.buttons["diary.healthRisk.cancel"].firstMatch.tap()
            app.terminate()
            _ = launch(reset: false, appearance: fixture)
            XCTAssertTrue(event.waitUntilExists(timeout: 5))
            app.terminate()
        }
    }

    func testFeedingReminderSettingsPersistAndShowNextReminder() {
        let fixture = ["--feeding-reminders-authorized", "--light-mode"]
        let app = launch(appearance: fixture)
        tap(app, id: "settings.open")
        tapSettingsRow(app, id: "settings.feeding")

        // FR: bottle-only elapsed time can be selected with the interval and notifications off.
        let countsBreastfeeding = app.switches["feeding-reminder.includes-breastfeeding"]
        revealReminderRow(countsBreastfeeding, in: app)
        XCTAssertEqual(countsBreastfeeding.value as? String, "1")
        tapReminderToggle(countsBreastfeeding)
        XCTAssertEqual(countsBreastfeeding.value as? String, "0")
        capture(app, name: "Интервал от бутылочки — светлая тема")

        // FR: a separately enabled interval can be edited and survives relaunch without enabling notifications.
        let showsInterval = app.switches["feeding-reminder.shows-interval"]
        revealReminderRow(showsInterval, in: app)
        XCTAssertTrue(showsInterval.waitUntilExists(timeout: 5))
        XCTAssertEqual(showsInterval.value as? String, "0")
        tapReminderToggle(showsInterval)
        XCTAssertEqual(showsInterval.value as? String, "1")

        let interval = app.descendants(matching: .any).matching(identifier: "feeding-reminder.interval").firstMatch
        revealReminderRow(interval, in: app)
        XCTAssertTrue(interval.waitUntilExists(timeout: 5))
        interval.tap()
        let custom = app.buttons["Свой интервал"].firstMatch
        XCTAssertTrue(custom.waitUntilExists(timeout: 5))
        custom.tap()
        // FR: Wheel changes stay a draft until Done and reopen at the saved duration.
        let hours = app.pickerWheels["Часы"]
        let minutes = app.pickerWheels["Минуты"]
        let done = app.buttons["feeding-reminder.apply-interval"]
        revealReminderRow(done, in: app)
        XCTAssertTrue(done.isHittable)
        XCTAssertTrue(hours.waitUntilExists(timeout: 5))
        XCTAssertTrue(minutes.waitUntilExists(timeout: 5))
        XCTAssertEqual(hours.value as? String, "3 ч")
        XCTAssertEqual(minutes.value as? String, "0 мин")
        hours.adjust(toPickerWheelValue: "0 ч")
        XCTAssertEqual(minutes.value as? String, "15 мин")
        hours.adjust(toPickerWheelValue: "24 ч")
        XCTAssertEqual(minutes.value as? String, "0 мин")
        hours.adjust(toPickerWheelValue: "2 ч")
        minutes.adjust(toPickerWheelValue: "45 мин")
        XCTAssertEqual(interval.value as? String, "3 часа")

        capture(app, name: "Напоминания — колёса интервала")
        done.tap()
        XCTAssertEqual(interval.value as? String, "2 часа 45 минут")
        XCTAssertFalse(minutes.exists)

        // FR: the first new bottle still asks for the volume explicitly.
        returnToSettingsRoot(app, from: "Кормление")
        dismissSettings(app)
        tap(app, id: "action.feed")
        tap(app, id: "feed.bottle.expressed", label: "Бутылочка: молоко")
        let first = app.textFields["editor.volume"]
        XCTAssertTrue(first.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitUntilExists(timeout: 5))
        first.typeText("30")
        tap(app, id: "editor.save")
        XCTAssertTrue(button(app, prefix: "event.").waitUntilExists(timeout: 5))

        app.terminate()
        let restored = launch(
            reset: false,
            appearance: ["--feeding-reminders-authorized", "--dark-mode", "--large-text"]
        )
        tap(restored, id: "action.feed")
        tap(restored, id: "feed.bottle.expressed", label: "Бутылочка: молоко")
        // FR: after the relaunch a new bottle opens with the saved volume and without
        // autofocus; cancelling keeps the diary unchanged.
        let volume = restored.textFields["editor.volume"]
        XCTAssertTrue(volume.waitUntilExists(timeout: 5))
        XCTAssertEqual(volume.value as? String, "30")
        XCTAssertFalse(restored.keyboards.firstMatch.exists)
        volume.tap()
        XCTAssertTrue(restored.keyboards.firstMatch.waitUntilExists(timeout: 5))
        captureScreen(name: "Бутылочка — запомненный объём, тёмная тема и крупный текст")
        tap(restored, id: "editor.cancel")
        let savedBottle = button(restored, prefix: "event.")
        XCTAssertTrue(savedBottle.waitUntilExists(timeout: 5))
        XCTAssertTrue(savedBottle.label.contains("Сцеженное молоко"))
        XCTAssertTrue(savedBottle.label.contains("30 мл"))
        let countdown = restored.descendants(matching: .any).matching(identifier: "today.feeding.countdown").firstMatch
        if !countdown.exists {
            restored.swipeDown()
        }
        XCTAssertTrue(countdown.waitUntilExists(timeout: 5))
        tap(restored, id: "settings.open")
        tapSettingsRow(restored, id: "settings.feeding")

        let restoredFeedingSource = restored.switches["feeding-reminder.includes-breastfeeding"]
        revealReminderRow(restoredFeedingSource, in: restored)
        XCTAssertEqual(restoredFeedingSource.value as? String, "0")
        capture(restored, name: "Интервал от бутылочки — тёмная тема и крупный текст")
        tapReminderToggle(restoredFeedingSource)
        XCTAssertEqual(restoredFeedingSource.value as? String, "1")

        revealReminderRow(interval, in: restored)
        XCTAssertTrue(interval.waitUntilExists(timeout: 5))
        XCTAssertEqual(interval.value as? String, "2 часа 45 минут")
        XCTAssertFalse(minutes.exists)
        interval.tap()
        XCTAssertTrue(custom.waitUntilExists(timeout: 5))
        custom.tap()
        revealReminderRow(done, in: restored)
        XCTAssertTrue(done.isHittable)
        XCTAssertEqual(hours.value as? String, "2 ч")
        XCTAssertEqual(minutes.value as? String, "45 мин")
        capture(restored, name: "Напоминания — колёса после перезапуска")
        done.tap()

        interval.tap()
        let preset = restored.buttons["4 часа"].firstMatch
        XCTAssertTrue(preset.waitUntilExists(timeout: 5))
        preset.tap()
        XCTAssertEqual(interval.value as? String, "4 часа")
        XCTAssertFalse(minutes.exists)
        let toggle = restored.switches["feeding-reminder.enabled"]
        revealReminderRow(toggle, in: restored)
        XCTAssertEqual(toggle.value as? String, "0")
        tapReminderToggle(toggle)
        let status = restored.staticTexts["feeding-reminder.status"]
        revealReminderRow(status, in: restored)
        let scheduled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label BEGINSWITH %@", "Следующее напоминание"),
            object: status
        )
        XCTAssertEqual(XCTWaiter.wait(for: [scheduled], timeout: 5), .completed)
        capture(restored, name: "Напоминания — запланировано")
        verifyTodayReminder(in: restored)
    }

    private func verifyTodayReminder(in app: XCUIApplication) {
        returnToSettingsRoot(app, from: "Кормление")
        dismissSettings(app)
        openTab(app, "История")
        let bottle = button(app, prefix: "event.")
        XCTAssertTrue(bottle.waitUntilExists(timeout: 5))
        bottle.tap()
        // U: an existing bottle prefills the stored volume without autofocus.
        let volume = app.textFields["editor.volume"]
        XCTAssertTrue(volume.waitUntilExists(timeout: 5))
        XCTAssertEqual(volume.value as? String, "30")
        let start = app.datePickers["editor.start"]
        XCTAssertTrue(start.waitUntilExists(timeout: 5))
        chooseYesterday(in: start, app: app, title: "Бутылочка")
        scrollEditorFormBackToTop(app)
        tap(app, id: "editor.save")

        openTab(app, "Сегодня")
        tap(app, id: "action.sleep")
        let finishSleep = button(app, prefix: "timer.finish.")
        XCTAssertTrue(finishSleep.waitUntilExists(timeout: 5))
        let sleepTimerID = finishSleep.identifier
        let reminder = app.buttons["today.reminder.feed"]
        XCTAssertTrue(reminder.waitUntilExists(timeout: 5))
        reveal(reminder, in: app)
        capture(app, name: "Напоминание на «Сегодня» с крупным текстом")
        reminder.tap()
        tap(app, id: "feed.left", label: "Левая грудь")
        XCTAssertTrue(button(app, prefix: "timer.switch.").waitUntilExists(timeout: 5))
        XCTAssertTrue(app.buttons[sleepTimerID].exists)
        XCTAssertFalse(reminder.exists)
    }

    private func dismissSettings(_ app: XCUIApplication) {
        let settings = app.navigationBars["Настройки"]
        let done = settings.buttons["settings.done"]
        XCTAssertTrue(done.waitUntilHittable())
        done.tap()
        XCTAssertTrue(settings.waitUntilGone(timeout: 5))
    }

    func testFeedingReminderSettingsOfferSystemSettingsWhenDenied() {
        let app = launch(appearance: ["--feeding-reminders-denied", "--light-mode"])
        tap(app, id: "action.feed")
        captureScreen(name: "Кормление — бутылочка: смесь или молоко")
        tap(app, id: "feed.bottle", label: "Бутылочка: смесь")
        // FR: the menu choice preselects the type before any volume is typed.
        let formula = app.buttons["Смесь"].firstMatch
        XCTAssertTrue(formula.waitUntilExists(timeout: 5))
        XCTAssertTrue(formula.isSelected)
        // FR: an empty volume blocks saving with a visible alert, and the draft survives it.
        let volume = app.textFields["editor.volume"]
        XCTAssertTrue(volume.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitUntilExists(timeout: 5))
        tap(app, id: "editor.save")
        let alert = app.alerts["Не удалось выполнить действие"]
        XCTAssertTrue(alert.waitUntilExists(timeout: 5))
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(
            format: "label BEGINSWITH %@",
            "Объём должен быть от 1 до 2000 мл."
        ))
        .firstMatch.waitUntilExists(timeout: 5))
        alert.buttons["Понятно"].tap()
        volume.tap()
        volume.typeText("30")
        // FR: a type chosen while the volume is being edited survives saving.
        let expressed = app.buttons["Сцеженное молоко"].firstMatch
        XCTAssertTrue(expressed.waitUntilExists(timeout: 5))
        expressed.tap()
        captureScreen(name: "Бутылочка — ввод объёма, светлая тема")
        tap(app, id: "editor.save")
        let savedBottle = button(app, prefix: "event.")
        XCTAssertTrue(savedBottle.waitUntilExists(timeout: 5))
        XCTAssertTrue(savedBottle.label.contains("Сцеженное молоко"))
        XCTAssertTrue(savedBottle.label.contains("30 мл"))
        tap(app, id: "settings.open")
        tapSettingsRow(app, id: "settings.feeding")

        let toggle = app.switches["feeding-reminder.enabled"]
        revealReminderRow(toggle, in: app)
        XCTAssertTrue(toggle.waitUntilExists(timeout: 5))
        let control = toggle.switches.firstMatch
        if control.exists {
            control.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }

        let settings = app.buttons["feeding-reminder.notification-settings"]
        revealReminderRow(settings, in: app)
        XCTAssertTrue(settings.waitUntilExists(timeout: 5))
        let channel = app.staticTexts["feeding-reminder.channel"]
        revealReminderRow(channel, in: app)
        let liveActivity = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Напоминание появится на экране блокировки."),
            object: channel
        )
        XCTAssertEqual(XCTWaiter.wait(for: [liveActivity], timeout: 5), .completed)
        let permission = app.staticTexts["feeding-reminder.notification-status"]
        revealReminderRow(permission, in: app)
        XCTAssertTrue(permission.waitUntilExists(timeout: 5))
        XCTAssertEqual(permission.label, "Резервные уведомления выключены в настройках iPhone.")
        capture(app, name: "Напоминания — уведомления запрещены")
    }

    private func revealReminderRow(_ element: XCUIElement, in app: XCUIApplication) {
        guard !element.isHittable else { return }
        guard let form = app.collectionViews.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
            XCTFail("Не найдена прокручиваемая форма настроек")
            return
        }
        // Drag in the form's gutter, outside the interval picker wheels.
        for _ in 0 ..< 6 where !element.isHittable {
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.82)).press(
                forDuration: 0.05,
                thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.56))
            )
        }
    }

    private func tapReminderToggle(_ toggle: XCUIElement) {
        let control = toggle.switches.firstMatch
        if control.exists {
            control.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
    }

    func testCloudModeChangesInSettingsWithoutClosingDiary() {
        let app = launch(appearance: ["--dark-mode", "--large-text"])
        tap(app, id: "action.diaper")
        tap(app, id: "diaper.wet", label: "Мокрый")
        let savedEvent = button(app, prefix: "event.")
        XCTAssertTrue(savedEvent.waitUntilExists(timeout: 5))
        let eventID = savedEvent.identifier
        tap(app, id: "action.sleep")
        let activeTimer = button(app, prefix: "timer.finish.")
        XCTAssertTrue(activeTimer.waitUntilExists(timeout: 5))
        let timerID = activeTimer.identifier

        tap(app, id: "settings.open")
        tapSettingsRow(app, id: "settings.icloud")
        let toggle = app.switches["cloud-toggle"]
        reveal(toggle, in: app)
        XCTAssertTrue(toggle.waitUntilExists(timeout: 5))
        let localStatus = app.staticTexts["Записи сохраняются на этом iPhone"]
        let cloudStatus = app.staticTexts["Войдите в iCloud в настройках iPhone."]
        for enabled in [true, false, true] {
            reveal(toggle, in: app)
            XCTAssertTrue(toggle.isEnabled)
            let control = toggle.switches.firstMatch
            if control.exists {
                control.tap()
            } else {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            }
            reveal(toggle, in: app)
            XCTAssertEqual(toggle.value as? String, enabled ? "1" : "0")
            XCTAssertTrue((enabled ? cloudStatus : localStatus).waitUntilExists(timeout: 5))
            XCTAssertTrue(app.navigationBars["iCloud"].exists)
        }

        returnToSettingsRoot(app, from: "iCloud")
        dismissSettings(app)
        XCTAssertTrue(app.buttons[timerID].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.buttons[eventID].exists)
    }

    func testFirstLaunchCanReturnFromFamilyAndCreateBeforeBirthOffline() {
        let app = testApplication()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--test-onboarding", "--reset-data", "--light-mode"])
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.create"].waitUntilExists(timeout: 10))
        capture(app, name: "onboarding-welcome")
        tap(app, id: "onboarding.join")
        capture(app, name: "onboarding-family")
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Ожидаем приглашение"].exists)
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--test-onboarding", "--light-mode", "--large-text"])
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.create"].waitUntilExists(timeout: 10))
        capture(app, name: "onboarding-welcome-large-text")
        tap(app, id: "onboarding.restore")
        XCTAssertTrue(app.staticTexts["Войдите в iCloud в настройках iPhone."].waitUntilExists(timeout: 5))
        tap(app, id: "onboarding.restore.local")
        tap(app, id: "onboarding.join")
        tap(app, id: "onboarding.join.create")
        XCTAssertFalse(app.datePickers["onboarding.birthday"].exists)
        capture(app, name: "onboarding-create-before-birth")
        tap(app, id: "onboarding.save")
        XCTAssertTrue(app.buttons["action.feed"].waitUntilExists(timeout: 10))
        XCTAssertTrue(app.staticTexts["Ведите дневник вместе"].exists)
        tap(app, id: "onboarding.invite.later")
        XCTAssertFalse(app.staticTexts["Ведите дневник вместе"].exists)
        app.terminate()
        _ = launch(reset: false)
        XCTAssertFalse(app.buttons["onboarding.create"].exists)
    }

    func testInterfaceResolvesEnglishAndKazakhPreferences() {
        struct Expectation {
            let language: String
            let region: String
            let today: String
            let history: String
            let statistics: String
            let settings: String
            let largeText: Bool
            let languageSettingsLabel: String
        }
        let cases = [
            Expectation(language: "en-US", region: "US", today: "Today", history: "History",
                        statistics: "Statistics", settings: "Settings", largeText: false,
                        languageSettingsLabel: "Language"),
            Expectation(language: "en", region: "DE", today: "Today", history: "History",
                        statistics: "Statistics", settings: "Settings", largeText: true,
                        languageSettingsLabel: "Language"),
            Expectation(language: "kk-KZ", region: "KZ", today: "Бүгін", history: "Тарих",
                        statistics: "Статистика", settings: "Параметрлер", largeText: false,
                        languageSettingsLabel: "Тіл"),
        ]
        for item in cases {
            let app = testApplication(language: item.language, region: item.region)
            let localizationFixture = item.region == "DE" ? ["--localization-fixture"] : []
            app.launchArguments = testLaunchArguments(
                ["--ui-testing", "--reset-data", "--light-mode"] + localizationFixture
                    + (item.largeText ? ["--large-text"] : []),
                language: item.language, region: item.region
            )
            app.launch()
            XCTAssertTrue(app.buttons["action.feed"].waitUntilExists(timeout: 15))
            for title in [item.today, item.history, item.statistics] {
                let tabBarItem = app.tabBars.buttons[title]
                let tab = tabBarItem.exists ? tabBarItem : app.buttons[title].firstMatch
                XCTAssertTrue(tab.waitUntilExists(timeout: 5),
                              "\(item.language): missing tab \(title)")
            }
            let settings = app.buttons["settings.open"]
            XCTAssertTrue(settings.waitUntilExists(timeout: 5))
            XCTAssertEqual(settings.label, item.settings)
            settings.tap()
            XCTAssertTrue(app.navigationBars[item.settings].waitUntilExists(timeout: 5),
                          "\(item.language): settings title is not localized")
            let language = app.buttons["settings.language"]
            reveal(language, in: app)
            XCTAssertTrue(language.waitUntilHittable(timeout: 5),
                          "\(item.language): language row is not reachable")
            XCTAssertEqual(language.label, item.languageSettingsLabel)
            if !item.largeText {
                let recovery = app.buttons["pairedRecovery.open"]
                for _ in 0 ..< 6 where !recovery.isHittable {
                    app.swipeDown()
                }
                XCTAssertTrue(recovery.waitUntilHittable(timeout: 5))
                recovery.tap()
                let diary = app.buttons["pairedRecovery.chooseDiary"]
                let health = app.buttons["pairedRecovery.chooseHealth"]
                XCTAssertTrue(diary.waitUntilHittable(timeout: 5))
                XCTAssertEqual(diary.label, item.language == "kk-KZ" ? "Күнделік файлын таңдау" : "Choose diary file")
                XCTAssertEqual(health.label, item.language == "kk-KZ" ? "Денсаулық көшірмесін таңдау"
                    : "Choose health backup")
                capture(app, name: "paired-recovery-\(item.language)")
                app.buttons["settings.done"].tap()
            }
            if item.language == "en", item.region == "DE" {
                let done = app.buttons["settings.done"].firstMatch
                XCTAssertTrue(done.waitUntilHittable(timeout: 5))
                done.tap()
                openTab(app, "History")
                XCTAssertTrue(app.navigationBars["History"].waitUntilExists(timeout: 5))
                let event = app.buttons.matching(
                    NSPredicate(format: "identifier BEGINSWITH %@", "event.")
                ).firstMatch
                XCTAssertTrue(event.waitUntilExists(timeout: 5))
                reveal(event, in: app)
                event.tap()
                let start = app.datePickers["editor.start"]
                XCTAssertTrue(start.waitUntilExists(timeout: 5), app.debugDescription)
                let timeValue = app.staticTexts.matching(
                    NSPredicate(format: "label CONTAINS %@", "14:05")
                ).firstMatch
                XCTAssertTrue(timeValue.waitUntilExists(timeout: 5), app.debugDescription)
                XCTAssertFalse(timeValue.label.contains("AM") || timeValue.label.contains("PM"),
                               "English/DE must keep 24-hour regional time: \(timeValue.label)")
                let cancel = app.buttons["editor.cancel"]
                XCTAssertTrue(cancel.waitUntilHittable(timeout: 5))
                cancel.tap()

                openTab(app, "Baby")
                let addMeasurement = app.buttons["child.measurement.add"]
                reveal(addMeasurement, in: app)
                XCTAssertTrue(addMeasurement.waitUntilHittable(timeout: 5))
                addMeasurement.tap()
                let weight = app.buttons["Weight"].firstMatch
                XCTAssertTrue(weight.waitUntilExists(timeout: 5))
                weight.tap()
                let value = app.textFields["measurement.editor.value"]
                XCTAssertTrue(value.waitUntilExists(timeout: 5))
                value.tap()
                value.typeText("4250,5")
                let save = app.buttons["measurement.editor.save"]
                XCTAssertTrue(save.waitUntilEnabled(timeout: 5))
                save.tap()
                let weightHistory = app.buttons["measurement.history.weight"]
                app.swipeDown()
                XCTAssertTrue(weightHistory.waitUntilHittable(timeout: 5))
                XCTAssertTrue(weightHistory.label.contains("4.250,5"), weightHistory.label)
                weightHistory.tap()
                let row = app.buttons.matching(
                    NSPredicate(format: "identifier BEGINSWITH %@", "measurement.row.")
                ).firstMatch
                reveal(row, in: app)
                XCTAssertTrue(row.waitUntilExists(timeout: 5))
                XCTAssertTrue(row.label.contains("4.250,5"), row.label)
                row.tap()
                XCTAssertTrue(value.waitUntilExists(timeout: 5))
                XCTAssertEqual(value.value as? String, "4250,5")
            }
            app.terminate()
        }
    }

    func testFirstLaunchSavesConfirmedBirthdayAndOffersExistingProfile() {
        let app = testApplication()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--test-onboarding", "--reset-data", "--dark-mode"])
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.create"].waitUntilExists(timeout: 10))
        capture(app, name: "onboarding-welcome-dark")
        tap(app, id: "onboarding.create")
        let born = app.switches["onboarding.born"]
        XCTAssertTrue(born.waitUntilExists(timeout: 5))
        born.tap()
        XCTAssertTrue(app.datePickers["onboarding.birthday"].waitUntilExists(timeout: 5))
        capture(app, name: "onboarding-create-birthday-dark")
        let name = app.textFields["onboarding.name"]
        name.tap()
        capture(app, name: "onboarding-name-focused-dark")
        name.typeText("Nika\n")
        tap(app, id: "onboarding.save")
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))
        XCTAssertTrue(app.staticTexts["Ведите дневник вместе"].exists)
        tap(app, id: "onboarding.invite.later")
        tap(app, id: "child.profile.open")
        XCTAssertTrue(app.staticTexts["child.profile.age"].waitUntilExists(timeout: 5))
        XCTAssertEqual(app.staticTexts["child.profile.name"].label, "Nika")
        tap(app, id: "child.profile.edit")
        XCTAssertTrue(app.textFields["child.editor.birth.weight"].waitUntilExists(timeout: 5))
    }
}

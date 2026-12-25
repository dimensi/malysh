import XCTest

@MainActor
final class ProfileUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(_ appearance: [String] = []) -> XCUIApplication {
        let app = testApplication()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--reset-data"] + appearance)
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))
        return app
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0 ..< 6 {
            if element.isHittable {
                break
            }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    private func readyReport(_ app: XCUIApplication, parameters: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "diary.pdf.ready.\(parameters)."
        )).firstMatch
    }

    private func replace(_ field: XCUIElement, with text: String) {
        field.tap()
        if let old = field.value as? String, old != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
    }

    // UI/E/PL: the free pediatrician PDF regenerates for the applied report settings.
    func testFreePDFReportRegeneratesAfterSettingsChange() {
        let app = launch(["--pro-locked"])
        app.buttons["action.diaper"].tap()
        let wet = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "diaper.wet", "Мокрый"))
            .firstMatch
        XCTAssertTrue(wet.waitUntilExists(timeout: 5))
        wet.tap()

        app.tabBars.buttons["Малыш"].tap()
        let report = app.buttons["child.profile.report"]
        reveal(report, in: app)
        report.tap()
        XCTAssertFalse(app.buttons["diary.pro.dismiss"].exists)
        let settings = app.buttons["diary.pdf.settings"]
        let share = app.buttons["diary.pdf.share"]
        let brief = readyReport(app, parameters: "7.brief")
        XCTAssertTrue(brief.waitUntilExists(timeout: 10), app.debugDescription)
        let briefIdentifier = brief.identifier

        settings.tap()
        let format = app.buttons["diary.pdf.format"]
        XCTAssertTrue(format.waitUntilExists(timeout: 5))
        format.tap()
        let detailed = app.buttons["Подробный"].firstMatch
        XCTAssertTrue(detailed.waitUntilExists(timeout: 5))
        detailed.tap()
        XCTAssertTrue(app.switches["diary.pdf.notes"].waitUntilExists(timeout: 5))
        app.buttons["diary.pdf.settings.done"].tap()
        let detailedReport = readyReport(app, parameters: "7.detailed")
        XCTAssertTrue(detailedReport.waitUntilExists(timeout: 10), app.debugDescription)
        let detailedIdentifier = detailedReport.identifier
        XCTAssertNotEqual(detailedIdentifier, briefIdentifier)
        XCTAssertTrue(share.waitUntilHittable(timeout: 5))

        settings.tap()
        XCTAssertTrue(app.switches["diary.pdf.notes"].waitUntilExists(timeout: 5))
        let period = app.buttons["diary.pdf.period"]
        XCTAssertTrue(period.waitUntilExists(timeout: 5))
        period.tap()
        let threeDays = app.buttons["3 дня"].firstMatch
        XCTAssertTrue(threeDays.waitUntilExists(timeout: 5))
        threeDays.tap()
        let periodSelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "3 дня", "3 дня"),
            object: period
        )
        XCTAssertEqual(XCTWaiter.wait(for: [periodSelected], timeout: 5), .completed)
        app.buttons["diary.pdf.settings.done"].tap()
        let periodReport = readyReport(app, parameters: "3.detailed")
        XCTAssertTrue(periodReport.waitUntilExists(timeout: 10), app.debugDescription)
        XCTAssertNotEqual(periodReport.identifier, detailedIdentifier)
        XCTAssertTrue(share.waitUntilHittable(timeout: 5))

        settings.tap()
        let savedPeriod = app.buttons["diary.pdf.period"]
        let savedFormat = app.buttons["diary.pdf.format"]
        XCTAssertTrue(savedPeriod.waitUntilExists(timeout: 5))
        XCTAssertTrue(savedPeriod.label.contains("3 дня") || (savedPeriod.value as? String)?.contains("3 дня") == true,
                      app.debugDescription)
        XCTAssertTrue(savedFormat.label.contains("Подробный")
            || (savedFormat.value as? String)?.contains("Подробный") == true, app.debugDescription)
    }

    func testMeasurementAddEditAndImmediateDelete() {
        let app = launch(["--dark-mode", "--large-text"])
        app.tabBars.buttons["Малыш"].tap()
        let addMeasurement = app.buttons["child.measurement.add"]
        reveal(addMeasurement, in: app)
        addMeasurement.tap()
        let type = app.buttons["Вес"].firstMatch
        XCTAssertTrue(type.waitUntilExists(timeout: 5))
        type.tap()
        let value = app.textFields["measurement.editor.value"]
        XCTAssertTrue(value.waitUntilExists(timeout: 5))
        value.tap()
        value.typeText("4200")
        app.buttons["measurement.editor.save"].tap()
        let weight = app.buttons["measurement.history.weight"]
        app.swipeDown()
        XCTAssertTrue(weight.isHittable)
        XCTAssertTrue(weight.label.contains("200"))
        weight.tap()
        XCTAssertTrue(app.navigationBars["Вес"].waitUntilExists(timeout: 5))
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "measurement.row.")).firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("200"))
        row.tap()
        XCTAssertTrue(value.waitUntilExists(timeout: 5))
        replace(value, with: "4300")
        app.buttons["measurement.editor.save"].tap()
        XCTAssertTrue(row.waitUntilExists(timeout: 5))
        XCTAssertTrue(row.label.contains("300"))
        row.tap()
        let delete = app.buttons["measurement.editor.delete"]
        reveal(delete, in: app)
        delete.tap()
        XCTAssertTrue(row.waitUntilGone(timeout: 5))
        XCTAssertTrue(app.staticTexts["Пока нет измерений"].exists)

        let addFromHistory = app.navigationBars["Вес"].buttons["measurement.add"]
        XCTAssertTrue(addFromHistory.isHittable)
        addFromHistory.tap()
        XCTAssertTrue(app.navigationBars["Новое измерение"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["measurement.editor.unit"].exists)
    }

    func testProfileTabAndPrivateParentSettings() {
        let app = launch(["--pro-locked"])
        let tabs = app.tabBars.buttons
        XCTAssertEqual(tabs.count, 4)
        for title in ["История", "Статистика", "Малыш", "Сегодня"] {
            tabs[title].tap()
            XCTAssertTrue(app.navigationBars[title].waitUntilExists(timeout: 5))
        }
        app.buttons["child.profile.open"].tap()
        XCTAssertTrue(tabs["Малыш"].isSelected)
        app.navigationBars["Малыш"].buttons["child.profile.edit"].tap()
        XCTAssertTrue(app.navigationBars["Изменить профиль"].waitUntilExists(timeout: 5))
        XCTAssertTrue(tabs["Малыш"].exists)
        tabs["Сегодня"].tap()
        app.buttons["settings.open"].tap()
        let settings = app.navigationBars["Настройки"]
        XCTAssertTrue(settings.waitUntilExists(timeout: 5))

        let importDiary = app.buttons["diary.import"]
        reveal(importDiary, in: app)
        importDiary.tap()
        let cancelImport = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label IN %@",
            "DOCPicker.cancelButton",
            ["Cancel", "Close", "Отменить", "Отмена", "Закрыть"]
        )).firstMatch
        XCTAssertTrue(cancelImport.waitUntilHittable(timeout: 25), app.debugDescription)
        cancelImport.tap()
        XCTAssertTrue(importDiary.waitUntilHittable(timeout: 5))
        XCTAssertTrue(importDiary.isEnabled)
        reveal(app.buttons["diary.export"], in: app)
        XCTAssertTrue(app.buttons["diary.export"].isEnabled)
        XCTAssertTrue(settings.exists)

        let gift = app.descendants(matching: .any)["settings.authorGift"].firstMatch
        for _ in 0 ..< 4 where !gift.exists || !gift.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(gift.waitUntilHittable())
        XCTAssertTrue(gift.isEnabled)

        XCTAssertFalse(app.buttons["settings.child.open"].exists)
        XCTAssertFalse(app.textFields["baby-name"].exists)
        let family = app.buttons["settings.family"]
        for _ in 0 ..< 6 where !family.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(family.waitUntilHittable())
        family.tap()
        // A local diary without iCloud shows the owner's profile but not the invite action.
        let parent = app.buttons["family.member.owner"]
        reveal(parent, in: app)
        XCTAssertFalse(app.buttons["invite-family"].exists)
        parent.tap()
        let name = app.textFields["family.profile.name"]
        XCTAssertTrue(name.waitUntilExists(timeout: 5))
        name.tap()
        name.typeText("Nikita")
        let role = app.descendants(matching: .any).matching(identifier: "family.profile.role").firstMatch
        role.tap()
        app.buttons["Папа"].firstMatch.tap()
        app.buttons["family.profile.save"].tap()
        XCTAssertTrue(parent.waitUntilExists(timeout: 5))
        XCTAssertTrue(parent.label.contains("Nikita"))
        XCTAssertTrue(parent.label.contains("Папа"))
        returnToSettingsRoot(app, from: "Семья и доступ")
        setCloudSync(app, enabled: true)
        returnToSettingsRoot(app, from: "iCloud")
        XCTAssertTrue(family.waitUntilHittable())
        family.tap()
        // Requesting iCloud makes the full family section available.
        let familyStatus = app.descendants(matching: .any).matching(identifier: "family.status").firstMatch
        XCTAssertTrue(familyStatus.waitUntilExists(timeout: 5))
        reveal(app.buttons["invite-family"], in: app)
        // DA: the committed cloud request survives relaunch. Explicitly
        // return to local mode before checking the private profile offline.
        returnToSettingsRoot(app, from: "Семья и доступ")
        setCloudSync(app, enabled: false)
        XCTAssertTrue(app.staticTexts["Записи сохраняются на этом iPhone"].waitUntilExists(timeout: 5))
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--pro-locked"])
        app.launch()
        XCTAssertTrue(app.buttons["settings.open"].waitUntilExists(timeout: 10))
        app.buttons["settings.open"].tap()
        XCTAssertTrue(family.waitUntilHittable())
        family.tap()
        // The saved name and role persist across relaunch in local mode.
        XCTAssertTrue(parent.waitUntilExists(timeout: 5))
        XCTAssertFalse(app.buttons["invite-family"].exists)
        XCTAssertTrue(parent.label.contains("Nikita"))
        XCTAssertTrue(parent.label.contains("Папа"))
    }

    private func setCloudSync(_ app: XCUIApplication, enabled: Bool) {
        let cloud = app.buttons["settings.icloud"]
        reveal(cloud, in: app)
        cloud.tap()
        let toggle = app.switches["cloud-toggle"]
        reveal(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, enabled ? "0" : "1")
        let control = toggle.switches.firstMatch
        if control.exists {
            control.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        reveal(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, enabled ? "1" : "0")
    }

    func testLanguageSettingsEntryOpensSystemSettings() {
        let app = launch()
        app.buttons["settings.open"].tap()
        XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists(timeout: 5))
        let language = app.buttons["settings.language"]
        reveal(language, in: app)
        XCTAssertTrue(language.waitUntilHittable())
        language.tap()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 5))
        app.activate()
        XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists(timeout: 5))
    }

    func testReviewSettingsFollowDebugDistribution() {
        let app = launch()
        app.buttons["settings.open"].tap()
        XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists(timeout: 5))

        let review = app.buttons["settings.review"]
        reveal(review, in: app)
        XCTAssertTrue(review.exists)

        let debugReview = app.buttons["review.debug.open"]
        reveal(debugReview, in: app)
        debugReview.tap()
        XCTAssertTrue(app.navigationBars["Оценка приложения"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Открыт экран, диалог или системное окно."].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Создано меньше 30 записей."].waitUntilExists(timeout: 5))

        let environment = app.descendants(matching: .any)["review.debug.environment"].firstMatch
        XCTAssertTrue(environment.waitUntilHittable(timeout: 5))
        environment.tap()
        let testFlight = app.buttons["TestFlight"].firstMatch
        XCTAssertTrue(testFlight.waitUntilExists(timeout: 5), app.debugDescription)
        testFlight.tap()
        XCTAssertTrue(app.staticTexts["В TestFlight механизм оценки отключён."].waitUntilExists(timeout: 5))

        let forceReview = app.buttons["review.debug.force"]
        reveal(forceReview, in: app)
        XCTAssertTrue(forceReview.exists)
        let resetReview = app.buttons["review.debug.reset"]
        reveal(resetReview, in: app)
        XCTAssertTrue(resetReview.exists)

        returnToSettingsRoot(app, from: "Оценка приложения")
        XCTAssertFalse(app.buttons["settings.review"].exists)

        let debugReviewAgain = app.buttons["review.debug.open"]
        reveal(debugReviewAgain, in: app)
        debugReviewAgain.tap()
        XCTAssertTrue(app.navigationBars["Оценка приложения"].waitUntilExists(timeout: 5))
        let environmentAgain = app.descendants(matching: .any)["review.debug.environment"].firstMatch
        XCTAssertTrue(environmentAgain.waitUntilHittable(timeout: 5))
        environmentAgain.tap()
        let appStore = app.buttons["App Store"].firstMatch
        XCTAssertTrue(appStore.waitUntilExists(timeout: 5), app.debugDescription)
        appStore.tap()
        XCTAssertFalse(app.staticTexts["В TestFlight механизм оценки отключён."].exists)

        returnToSettingsRoot(app, from: "Оценка приложения")
        let reviewAgain = app.buttons["settings.review"]
        reveal(reviewAgain, in: app)
        XCTAssertTrue(reviewAgain.exists)
    }

    func testBirthMeasurementRequiresBirthdayAndCanBeEditedInHistory() {
        let app = launch()
        app.tabBars.buttons["Малыш"].tap()
        app.buttons["child.profile.edit"].tap()
        let birthWeight = app.textFields["child.editor.birth.weight"]
        reveal(birthWeight, in: app)
        birthWeight.tap()
        birthWeight.typeText("3200")
        app.buttons["child.editor.save"].tap()
        let error = app.alerts["Не удалось изменить профиль"]
        XCTAssertTrue(error.staticTexts.containing(NSPredicate(
            format: "label BEGINSWITH %@",
            "Укажите дату рождения"
        ))
        .firstMatch.waitUntilExists(timeout: 5))
        error.buttons["Понятно"].tap()
        let setBirthDate = app.buttons["child.editor.setBirthDate"]
        XCTAssertTrue(setBirthDate.exists)
        setBirthDate.tap()
        app.buttons["child.editor.save"].tap()
        XCTAssertTrue(app.navigationBars["Малыш"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["child.profile.age"].exists)
        app.buttons["child.profile.edit"].tap()
        XCTAssertTrue(app.navigationBars["Изменить профиль"].waitUntilExists(timeout: 5))
        XCTAssertFalse(birthWeight.exists)
        app.navigationBars["Изменить профиль"].buttons.firstMatch.tap()
        let weight = app.buttons["measurement.history.weight"]
        reveal(weight, in: app)
        weight.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "measurement.row.")).firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("200"))
        row.tap()
        replace(app.textFields["measurement.editor.value"], with: "3300")
        app.buttons["measurement.editor.save"].tap()
        XCTAssertTrue(row.waitUntilExists(timeout: 5))
        XCTAssertTrue(row.label.contains("300"))
    }

    func testOptionalBirthTimePersistsAcrossLaunchAndCanBeRemoved() {
        let app = launch()
        app.tabBars.buttons["Малыш"].tap()
        let edit = app.buttons["child.profile.edit"]
        edit.tap()
        let addTime = app.buttons["child.editor.setBirthTime"]
        let removeTime = app.buttons["child.editor.removeBirthTime"]
        let save = app.buttons["child.editor.save"]
        XCTAssertFalse(addTime.exists)
        app.buttons["child.editor.setBirthDate"].tap()
        XCTAssertTrue(addTime.exists)
        XCTAssertFalse(removeTime.exists)
        addTime.tap()
        XCTAssertTrue(removeTime.exists)
        save.tap()
        XCTAssertTrue(edit.waitUntilExists(timeout: 5))
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing"])
        app.launch()
        app.tabBars.buttons["Малыш"].tap()
        XCTAssertTrue(edit.waitUntilExists(timeout: 5))
        edit.tap()
        XCTAssertTrue(removeTime.waitUntilExists(timeout: 5))
        removeTime.tap()
        save.tap()
        XCTAssertTrue(edit.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.navigationBars["Изменить профиль"].waitUntilGone(timeout: 5))
        XCTAssertTrue(edit.waitUntilHittable(timeout: 5))
        edit.tap()
        XCTAssertTrue(addTime.waitUntilExists(timeout: 5))
        XCTAssertFalse(removeTime.exists)
    }

    func testHoldingGuideFuturePoseDetailsDebugPoseAndSafety() {
        let app = launch()
        app.buttons["child.profile.open"].tap()
        XCTAssertTrue(app.navigationBars["Малыш"].waitUntilExists(timeout: 5))
        app.buttons["child.profile.edit"].tap()
        app.buttons["child.editor.setBirthDate"].tap()
        app.buttons["child.editor.save"].tap()
        XCTAssertTrue(app.navigationBars["Малыш"].waitUntilExists(timeout: 5))

        let guide = app.buttons["child.profile.holdingGuide"]
        reveal(guide, in: app)
        guide.tap()
        XCTAssertTrue(app.navigationBars["Справочник"].waitUntilExists(timeout: 5))
        XCTAssertFalse(app.staticTexts["holdingGuide.draft"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(
            format: "label CONTAINS[c] %@",
            "Черновик для проверки врачом"
        )).firstMatch.exists)

        let safety = app.buttons["holdingGuide.generalSafety"]
        XCTAssertTrue(safety.waitUntilHittable(timeout: 5))
        safety.tap()
        XCTAssertTrue(app.navigationBars["Безопасность"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Лицо всегда на виду"].exists)
        backToCatalog(app)

        let sixth = app.buttons["holdingGuide.pose.chest-to-chest-bent-legs"]
        revealMore(sixth, in: app)
        sixth.tap()
        XCTAssertTrue(app.navigationBars["Животом к груди с согнутыми ногами"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["holdingGuide.image"].exists)
        let source = app.descendants(matching: .any)["holdingGuide.source.uw-activities-at-home"]
        revealMore(source, in: app)
        XCTAssertTrue(source.isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["holdingGuide.disclaimer"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(
            format: "label CONTAINS[c] %@",
            "Черновик для проверки врачом"
        )).firstMatch.exists)
        backToCatalog(app)

        let futurePose = app.buttons["holdingGuide.pose.hip"]
        revealMore(futurePose, in: app)
        XCTAssertTrue(app.staticTexts["На будущее"].exists)
        futurePose.tap()
        XCTAssertTrue(app.navigationBars["На бедре"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Ориентир — около 9 месяцев"].exists)
        backToCatalog(app)
    }

    private func backToCatalog(_ app: XCUIApplication) {
        let back = app.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.waitUntilHittable(timeout: 5), app.debugDescription)
        back.tap()
        XCTAssertTrue(app.navigationBars["Справочник"].waitUntilExists(timeout: 5))
    }

    private func revealMore(_ element: XCUIElement, in app: XCUIApplication, swipes: Int = 14) {
        for _ in 0 ..< swipes where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }
}

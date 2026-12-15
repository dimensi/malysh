import XCTest

@MainActor
final class DiaryExportUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // UI/E: switching the preset must replace the preview and hand off the selected report to Files.
    func testPeriodPreviewOpensNativeFilesExporter() {
        let app = launch("--pro-unlocked")
        app.buttons["action.diaper"].tap()
        let wet = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "diaper.wet", "Мокрый"))
            .firstMatch
        XCTAssertTrue(wet.waitUntilExists(timeout: 5))
        wet.tap()

        openAdvancedExport(app)
        let report = app.buttons["diary.export.periods"]
        XCTAssertTrue(report.waitUntilHittable())
        report.tap()
        let preview = app.staticTexts["diary.periods.summary"]
        XCTAssertTrue(preview.waitUntilExists(timeout: 10))
        XCTAssertTrue(preview.label.contains("Записей ухода: 1."))
        let period = app.buttons["diary.periods.period"]
        period.tap()
        let yesterday = app.buttons["Вчера"].firstMatch
        XCTAssertTrue(yesterday.waitUntilExists(timeout: 5))
        yesterday.tap()
        let empty = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label BEGINSWITH %@", "Записей ухода: 0."),
            object: preview
        )
        XCTAssertEqual(XCTWaiter.wait(for: [empty], timeout: 5), .completed)
        XCTAssertTrue(app.staticTexts["Файл будет без записей, но его всё равно можно сохранить."].exists)

        let save = app.buttons["diary.periods.save"]
        XCTAssertTrue(save.waitUntilEnabled())
        if !save.isHittable {
            app.swipeUp()
        }
        save.tap()
        let filesSave = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label IN %@",
            "DOCPicker.actionButton", ["Save", "Сохранить"]
        )).firstMatch
        if !filesSave.waitUntilEnabled(timeout: 10) {
            let localStorage = app.descendants(matching: .any).matching(NSPredicate(
                format: "label IN %@", ["On My iPhone", "На iPhone", "На моём iPhone"]
            )).firstMatch
            XCTAssertTrue(localStorage.waitUntilHittable(timeout: 10), app.debugDescription)
            localStorage.tap()
        }
        XCTAssertTrue(filesSave.waitUntilEnabled(timeout: 15), app.debugDescription)
        filesSave.tap()
        XCTAssertTrue(save.waitUntilFilesSaveFinishes(in: app, pickerSave: filesSave), app.debugDescription)
        XCTAssertFalse(app.alerts["Не удалось экспортировать дневник"].exists, app.debugDescription)
    }

    // UI: a locked report opens a dismissible paywall, not the report or recipient editor.
    func testLockedAdvancedExportPresentsDismissibleProPaywall() {
        let app = launch("--pro-locked")
        openAdvancedExport(app)

        let report = app.buttons["diary.export.periods"]
        XCTAssertTrue(report.waitUntilHittable())
        XCTAssertTrue(app.buttons["diary.auto.locked.server"].exists)
        XCTAssertFalse(app.buttons["diary.auto.save"].exists)
        report.tap()

        let dismiss = app.buttons["diary.pro.dismiss"]
        XCTAssertTrue(dismiss.waitUntilHittable())
        XCTAssertFalse(app.staticTexts["diary.periods.summary"].exists)
        dismiss.tap()
        XCTAssertTrue(dismiss.waitUntilGone())
        XCTAssertTrue(report.waitUntilHittable())

        let guide = app.buttons["diary.auto.guide"]
        for _ in 0 ..< 6 where !guide.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(guide.isHittable)
        guide.tap()
        XCTAssertTrue(app.staticTexts["Отправка по расписанию"].waitUntilExists())
    }

    private func launch(_ proAccess: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", proAccess]
        app.launch()
        XCTAssertTrue(app.buttons["action.diaper"].waitUntilExists(timeout: 10))

        return app
    }

    private func openAdvancedExport(_ app: XCUIApplication) {
        let settings = app.buttons["settings.open"]
        XCTAssertTrue(settings.waitUntilHittable())
        settings.tap()
        XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists())
        let advanced = app.buttons["diary.export.auto"]
        for _ in 0 ..< 6 where !advanced.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(advanced.isHittable)
        advanced.tap()
    }
}

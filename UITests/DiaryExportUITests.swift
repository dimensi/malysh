import XCTest

@MainActor
final class DiaryExportUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // UI/E: switching the preset must replace the preview and hand off the selected report to Files.
    func testPeriodPreviewOpensNativeFilesExporter() {
        let app = launch()
        app.buttons["action.diaper"].tap()
        let wet = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "diaper.wet", "Мокрый"))
            .firstMatch
        XCTAssertTrue(wet.waitUntilExists(timeout: 5))
        wet.tap()

        openSettings(app)
        XCTAssertTrue(app.buttons["diary.export"].exists)
        app.buttons["diary.export.periods"].tap()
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
        let replace = app.buttons.matching(NSPredicate(format: "label IN %@", ["Replace", "Заменить"])).firstMatch
        if replace.waitUntilHittable(timeout: 3) {
            replace.tap()
        }
        XCTAssertTrue(filesSave.waitUntilGone(timeout: 15), app.debugDescription)
        XCTAssertTrue(save.waitUntilHittable(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.alerts["Не удалось экспортировать дневник"].exists, app.debugDescription)
    }

    // UI: the route presents the gate without requiring a purchasable product.
    func testAutomaticExportOpensProGateOrEligibleSettings() {
        let app = launch()
        openSettings(app)
        app.buttons["diary.export.auto"].tap()

        let paywall = app.navigationBars["Малыш Про"]
        let settings = app.navigationBars["Автоэкспорт"]
        let address = app.buttons["diary.auto.save"]
        let destination = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in paywall.exists || address.exists },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [destination], timeout: 20), .completed)
        if paywall.exists {
            XCTAssertFalse(paywall.buttons["diary.pro.dismiss"].exists)
        } else {
            XCTAssertTrue(settings.exists)
            XCTAssertFalse(address.isEnabled)
        }
        (paywall.exists ? paywall : settings).buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists())
        XCTAssertTrue(app.buttons["diary.export.periods"].exists)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data"]
        app.launch()
        XCTAssertTrue(app.buttons["action.diaper"].waitUntilExists(timeout: 10))

        return app
    }

    private func openSettings(_ app: XCUIApplication) {
        let settings = app.buttons["settings.open"]
        XCTAssertTrue(settings.waitUntilHittable())
        settings.tap()
        XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists())
    }
}

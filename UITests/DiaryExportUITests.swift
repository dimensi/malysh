import XCTest

@MainActor
final class DiaryExportUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // UI: a locked report opens a dismissible paywall, not the report or recipient editor.
    func testLockedAdvancedExportPresentsDismissibleProPaywall() {
        let app = launch(locked: true)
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

    private func launch(locked: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data"]
        if locked {
            app.launchArguments.append("--pro-locked")
        }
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
        XCTAssertTrue(app.navigationBars["Расширенный экспорт"].waitUntilExists())
    }
}

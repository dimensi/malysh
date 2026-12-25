import XCTest

@MainActor
final class DiaryExportUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // UI/E: changing the preset replaces the preview and re-enables saving for that request.
    func testPeriodPreviewRefreshesAfterPresetChange() {
        let app = launch()
        app.buttons["action.diaper"].tap()
        let wet = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "diaper.wet", "Мокрый"))
            .firstMatch
        XCTAssertTrue(wet.waitUntilExists(timeout: 5))
        wet.tap()

        openAdvancedExport(app)
        let preview = app.staticTexts["diary.periods.summary"]
        XCTAssertTrue(preview.waitUntilExists(timeout: 10))
        XCTAssertTrue(preview.label.contains("Записей ухода: 1."))
        let save = app.buttons["diary.periods.save"]
        XCTAssertTrue(save.waitUntilEnabled())

        let period = app.buttons["diary.periods.period"]
        XCTAssertTrue(period.waitUntilHittable())
        period.tap()
        let yesterday = app.buttons["Вчера"].firstMatch
        XCTAssertTrue(yesterday.waitUntilExists(timeout: 5))
        yesterday.tap()
        XCTAssertTrue(waitForLabel(preview, hasPrefix: "Записей ухода: 0."))
        XCTAssertTrue(save.waitUntilEnabled())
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

    // DP: the user can cancel confirmation, then restore the same two
    // synthetic files as a personal copy through the real settings UI.
    func testPairedRecoveryConfirmsAndRestoresPersonalCopy() {
        let app = testApplication()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--reset-data", "--paired-recovery-fixture"])
        app.launch()
        XCTAssertTrue(app.buttons["settings.open"].waitUntilHittable())
        app.buttons["settings.open"].tap()
        XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists())
        let entry = app.buttons["pairedRecovery.open"]
        for _ in 0 ..< 6 where !entry.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(entry.waitUntilHittable())
        entry.tap()
        XCTAssertTrue(app.navigationBars["Восстановление"].waitUntilExists())
        let check = app.buttons["pairedRecovery.check"]
        XCTAssertTrue(check.waitUntilEnabled())
        check.tap()
        let restore = app.buttons["pairedRecovery.restore"]
        XCTAssertTrue(restore.waitUntilHittable(timeout: 10))
        attachFrame("paired-recovery-preview")
        restore.tap()
        let confirmation = app.alerts["Восстановить личную копию?"]
        XCTAssertTrue(confirmation.waitUntilExists())
        confirmation.buttons["Отмена"].tap()
        XCTAssertTrue(restore.waitUntilHittable())
        restore.tap()
        XCTAssertTrue(confirmation.waitUntilExists())
        confirmation.buttons["Восстановить"].tap()
        XCTAssertTrue(app.staticTexts["Личная копия дневника и здоровья восстановлена."].waitUntilExists(timeout: 15))
        attachFrame("paired-recovery-success")
        app.buttons["settings.done"].tap()
    }

    // DP: the recovery entry must be usable before the first diary exists.
    func testPairedRecoveryOpensFromFirstLaunch() {
        for appearance in [["--light-mode"], ["--light-mode", "--large-text"], ["--dark-mode"]] {
            let app = testApplication()
            app.launchArguments = testLaunchArguments(
                ["--ui-testing", "--test-onboarding", "--reset-data"] + appearance
            )
            app.launch()
            let entry = app.buttons["onboarding.pairedRecovery"]
            XCTAssertTrue(entry.waitUntilExists(timeout: 10))
            for _ in 0 ..< 6 where !entry.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(entry.waitUntilHittable())
            entry.tap()
            XCTAssertTrue(app.navigationBars["Восстановление"].waitUntilExists(timeout: 5))
            XCTAssertTrue(app.buttons["pairedRecovery.chooseDiary"].exists)
            XCTAssertTrue(app.buttons["pairedRecovery.chooseHealth"].exists)
            attachFrame("onboarding-paired-recovery-" + appearance.joined(separator: "-"))
            app.buttons["Готово"].tap()
            XCTAssertTrue(entry.waitUntilExists(timeout: 5))
            app.terminate()
        }
    }

    // DP: after interruption and relaunch the user can cancel the warning or
    // stop recovery without selecting either file or entering the key again.
    func testInterruptedPairedRecoveryCanBeAbandonedAfterRelaunch() {
        let app = testApplication()
        app.launchArguments = testLaunchArguments(
            ["--ui-testing", "--reset-data", "--paired-recovery-fixture", "--paired-recovery-interrupt"]
        )
        app.launch()
        openPairedRecovery(app)
        let check = app.buttons["pairedRecovery.check"]
        XCTAssertTrue(check.waitUntilEnabled())
        check.tap()
        let restore = app.buttons["pairedRecovery.restore"]
        XCTAssertTrue(restore.waitUntilHittable(timeout: 10))
        restore.tap()
        let confirmation = app.alerts["Восстановить личную копию?"]
        XCTAssertTrue(confirmation.waitUntilExists())
        confirmation.buttons["Восстановить"].tap()
        XCTAssertTrue(app.alerts["Не удалось восстановить копии"].waitUntilExists(timeout: 15))
        app.terminate()

        app.launchArguments = testLaunchArguments(["--ui-testing"])
        app.launch()
        openPairedRecovery(app)
        let stop = app.buttons["pairedRecovery.discard"]
        XCTAssertTrue(stop.waitUntilHittable(timeout: 10))
        stop.tap()
        let warning = app.alerts["Прекратить восстановление?"]
        XCTAssertTrue(warning.waitUntilExists())
        attachFrame("paired-recovery-discard-warning")
        warning.buttons["Отмена"].tap()
        XCTAssertTrue(stop.waitUntilHittable())
        stop.tap()
        XCTAssertTrue(warning.waitUntilExists())
        warning.buttons["Прекратить"].tap()
        XCTAssertTrue(
            app.staticTexts["Восстановление прекращено. Уже записанные данные сохранены."].waitUntilExists(timeout: 10)
        )
        XCTAssertFalse(stop.exists)
        attachFrame("paired-recovery-discarded")
    }

    private func openPairedRecovery(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["settings.open"].waitUntilHittable(timeout: 10))
        app.buttons["settings.open"].tap()
        let entry = app.buttons["pairedRecovery.open"]
        for _ in 0 ..< 6 where !entry.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(entry.waitUntilHittable())
        entry.tap()
        XCTAssertTrue(app.navigationBars["Восстановление"].waitUntilExists())
    }

    private func attachFrame(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch(locked: Bool = false) -> XCUIApplication {
        let app = testApplication()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--reset-data"])
        if locked {
            app.launchArguments.append("--pro-locked")
        }
        app.launch()
        XCTAssertTrue(app.buttons["action.diaper"].waitUntilExists(timeout: 10))

        return app
    }

    /// Polls a dynamic label faster than XCTest's one-second expectation cadence.
    private func waitForLabel(_ element: XCUIElement, hasPrefix prefix: String, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if element.label.hasPrefix(prefix) {
                return true
            }
            if Date() >= deadline {
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func openAdvancedExport(_ app: XCUIApplication) {
        let settings = app.buttons["settings.open"]
        XCTAssertTrue(settings.waitUntilHittable())
        settings.tap()
        XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists())
        let advanced = app.buttons["diary.export.auto"]
        for _ in 0 ..< 6 {
            if advanced.isHittable {
                break
            }
            app.swipeUp()
        }
        XCTAssertTrue(advanced.isHittable)
        advanced.tap()
        XCTAssertTrue(app.navigationBars["Расширенный экспорт"].waitUntilExists())
    }
}

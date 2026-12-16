
import StoreKitTest

/// Screenshot driver included only in a temporary source checkout.
@MainActor
final class StorefrontScenes: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testDiaryScreens() {
        let app = launch()
        let tabs = app.tabBars.buttons
        tap(app.buttons["child.profile.open"], open: false)
        shot("01-today")

        tap(tabs["История"])
        tap(app.navigationBars["История"], open: false)
        shot("04-history")
        shot("01-family-parent")

        tap(tabs["Статистика"])
        tap(app.navigationBars["Статистика"], open: false)
        shot("05-statistics")

        tap(tabs["Малыш"])
        tap(app.staticTexts["child.profile.name"], open: false)
        shot("06-profile")
        tap(app.buttons["measurement.history.weight"])
        tap(app.navigationBars["Вес"], open: false)
        shot("06a-weight")

        tap(tabs["Сегодня"])
        tap(app.buttons["photo.gallery.open"])
        tap(app.navigationBars["Фотографии малыша"], open: false)
        shot("08-gallery")
        tap(app.buttons["photo.gallery.close"])

        tap(app.buttons["settings.open"])
        tap(app.buttons["settings.family"].firstMatch)
        tap(app.staticTexts["Миша"].firstMatch, open: false)
        shot("07-family")
    }

    func testPartnerTimer() {
        let app = launch(appearance: ["--light-mode", "--storefront-partner-timer"])
        tap(timer(in: app), open: false)
        shot("17-partner-timer")
    }

    func testSiri() {
        let app = launch()
        tap(app.buttons["settings.open"])
        let shortcuts = app.buttons["diary.shortcuts"].firstMatch
        for _ in 0 ..< 6 where !shortcuts.isHittable {
            app.swipeUp()
        }
        tap(shortcuts)
        tap(app.navigationBars["Команды Siri"], open: false)
        XCTAssertFalse(app.staticTexts["Малыш Про"].firstMatch.exists)
        shot("18-siri")
    }

    // Private App Review capture for a paid release.
    func testPrivatePaywall() throws {
        let configuration = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Malysh.storekit")
        let session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        defer { session.resetToDefaultState() }

        let app = launch()
        tap(app.buttons["settings.open"])
        let advanced = app.buttons["diary.export.auto"].firstMatch
        for _ in 0 ..< 6 where !advanced.isHittable {
            app.swipeUp()
        }
        tap(advanced)
        tap(app.buttons["diary.export.periods"])
        tap(app.buttons["diary.pro.dismiss"], open: false)
        XCTAssertTrue(app.buttons["diary.pro.buy"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.buttons["diary.pro.restore"].exists, app.debugDescription)
        shot("19-pro-paywall")
    }

    func testSupportLinksAtAccessibilitySize() {
        let app = launch(appearance: ["--dark-mode", "--large-text"])
        tap(app.buttons["settings.open"])
        verifySupportLinks(in: app)
    }

    private func verifySupportLinks(in app: XCUIApplication) {
        let support = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Поддержка"))
            .firstMatch
        let privacy = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Политика конфиденциальности")
        ).firstMatch
        for _ in 0 ..< 8 where !privacy.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(support.isHittable)
        XCTAssertTrue(privacy.isHittable)
    }

    func testFeedingAndIsland() {
        let app = launch(appearance: ["--light-mode", "--widget-testing"])
        tap(app.buttons["action.feed"])
        tap(app.buttons.matching(identifier: "feed.left").firstMatch)
        tap(timer(in: app), open: false)
        shot("02-feeding")

        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        allowActivities(in: springboard)
        // A second Home press returns to the first Home page.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.031)).press(forDuration: 1.2)
        let finish = springboard.buttons["Завершить кормление"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 5) && finish.isHittable)
        shot("12a-dynamic-island-expanded")
    }

    func testSleepAndLockScreen() {
        let app = launch()
        tap(app.buttons["action.sleep"])
        tap(timer(in: app), open: false)
        shot("03-sleep")

        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        allowActivities(in: springboard)
        let cover = springboard.windows["SBCoverSheetWindow"]
        for _ in 0 ..< 3 where !cover.isHittable {
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.005))
                .press(forDuration: 0.05, thenDragTo: springboard.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.12, dy: 0.71)
                ))
        }
        XCTAssertTrue(cover.isHittable)
        let finish = cover.buttons["Завершить сон"]
        for _ in 0 ..< 3 {
            allowActivities(in: springboard)
            if finish.waitForExistence(timeout: 9), finish.isHittable {
                Thread.sleep(forTimeInterval: 1)
                allowActivities(in: springboard)
                let prompt = springboard.buttons["Разрешать всегда"].firstMatch
                XCTAssertFalse(prompt.exists && prompt.isHittable)
                shot("10-lock-screen")
                return
            }
            cover.scrollViews.firstMatch.swipeUp()
        }
        XCTFail("Карточка сна не появилась на экране блокировки")
    }

    func testPDFReport() {
        let app = launch()
        tap(app.tabBars.buttons["Малыш"])
        let pdf = app.buttons["child.profile.report"]
        for _ in 0 ..< 5 where !pdf.isHittable { app.swipeUp() }
        tap(pdf)
        tap(app.buttons["diary.pdf.share"], open: false)
        shot("15-pediatrician-pdf")
    }

    func testDuoScreens() {
        let app = launch()
        tap(app.buttons["child.profile.open"], open: false)
        shot("01-today")
        Thread.sleep(forTimeInterval: 5) // Host captures the active Duo display explicitly.

        let expanded = app.windows.firstMatch.frame.width > 700
        tap(app.buttons["История"].firstMatch)
        if expanded {
            tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'event.'")).firstMatch)
        }
        shot("04-history")
        Thread.sleep(forTimeInterval: 5)

        tap(app.buttons["Статистика"].firstMatch)
        if expanded {
            let statisticsEvent = app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH 'statistics.event.'")
            ).firstMatch
            for _ in 0 ..< 5 where !statisticsEvent.isHittable {
                app.swipeUp()
            }
            tap(statisticsEvent)
        }
        shot("05-statistics")
        Thread.sleep(forTimeInterval: 5)

        tap(app.buttons["Малыш"].firstMatch)
        shot("06-profile")
        Thread.sleep(forTimeInterval: 5)

        tap(app.buttons["Сегодня"].firstMatch)
        tap(app.buttons["photo.gallery.open"])
        let photo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'photo.grid.'")).firstMatch
        for _ in 0 ..< 5 where !photo.isHittable {
            app.swipeUp()
        }
        tap(photo)
        shot("08-gallery")
        Thread.sleep(forTimeInterval: 5)
    }

    func testToday() {
        let app = launch()
        tap(app.buttons["child.profile.open"], open: false)
        shot("01-today")
    }

    func testWelcome() {
        let app = launch(onboarding: true)
        tap(app.buttons["onboarding.create"], open: false)
        shot("09-onboarding")
    }

    private func launch(onboarding: Bool = false, appearance: [String] = ["--light-mode"]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing", "--reset-data",
            onboarding ? "--test-onboarding" : "--storefront-fixture",
            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
        ] + appearance
        app.launch()
        return app
    }

    private func timer(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "timer.finish.")).firstMatch
    }

    private func allowActivities(in springboard: XCUIApplication) {
        for title in ["Always Allow", "Allow", "Разрешать всегда", "Всегда разрешать", "Разрешить"] {
            let button = springboard.buttons[title].firstMatch
            if button.exists, button.isHittable {
                button.tap()
                return
            }
        }
    }

    private func tap(_ element: XCUIElement, open: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element)", file: file, line: line)
        if open {
            XCTAssertTrue(element.isHittable, "\(element)", file: file, line: line)
            element.tap()
        }
    }

    private func shot(_ name: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

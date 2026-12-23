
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

        tap(tabs[StorefrontLocale.label("История", "History", "Тарих")])
        tap(app.navigationBars[StorefrontLocale.label("История", "History", "Тарих")], open: false)
        shot("04-history")
        shot("01-family-parent")

        tap(tabs[StorefrontLocale.label("Статистика", "Statistics", "Статистика")])
        tap(app.navigationBars[StorefrontLocale.label("Статистика", "Statistics", "Статистика")], open: false)
        shot("05-statistics")

        tap(tabs[StorefrontLocale.label("Малыш", "Baby", "Сәби")])
        tap(app.staticTexts["child.profile.name"], open: false)
        shot("06-profile")
        tap(app.buttons["measurement.history.weight"])
        tap(app.navigationBars[StorefrontLocale.label("Вес", "Weight", "Салмақ")], open: false)
        shot("06a-weight")

        tap(tabs[StorefrontLocale.label("Сегодня", "Today", "Бүгін")])
        tap(app.buttons["photo.gallery.open"])
        tap(app.staticTexts["photo.gallery.title"], open: false)
        shot("08-gallery")
        tap(app.buttons["photo.gallery.close"])

        tap(app.buttons["settings.open"])
        tap(app.buttons["settings.family"].firstMatch)
        tap(app.staticTexts[StorefrontLocale.father].firstMatch, open: false)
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
        tap(app.navigationBars[StorefrontLocale.label("Команды Siri", "Siri Shortcuts", "Siri командалары")], open: false)
        XCTAssertFalse(app.staticTexts[StorefrontLocale.label("Малыш Про", "Malysh Pro", "Malysh Pro")].firstMatch.exists)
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
        let support = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", StorefrontLocale.label("Поддержка", "Support", "Қолдау")))
            .firstMatch
        let privacy = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", StorefrontLocale.label("Политика конфиденциальности", "Privacy Policy", "Құпиялылық саясаты"))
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
        let activeTimer = timer(in: app)
        tap(activeTimer, open: false)
        let readyID = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = activeTimer.value as? String else { return false }
            return UUID(uuidString: value) != nil
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [readyID], timeout: 40), .completed,
                       "The app did not expose a unique ActivityKit identity")
        let activityID = activeTimer.value as? String ?? ""
        XCTAssertNotNil(UUID(uuidString: activityID))
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        checkedShot("02-feeding", system: springboard, cover: springboard.windows["SBCoverSheetWindow"])

        XCUIDevice.shared.press(.home)
        let cover = openCover(in: springboard)
        let finish = StorefrontLocale.label("Завершить кормление", "End feeding", "Тамақтандыруды аяқтау")
        XCTAssertTrue(cover.buttons[finish].firstMatch.waitForExistence(timeout: 40))
        StorefrontActivityPermission.resolve(in: springboard, cover: cover)
        // A second Home press returns to the first Home page.
        XCUIDevice.shared.press(.home)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.031)).press(forDuration: 1.2)
        let island = springboard.otherElements.matching(NSPredicate(
            format: "identifier CONTAINS[cd] %@", "element-identifier:activity:\(activityID):"
        )).containing(.other, identifier: "regular.view").containing(.button, identifier: finish)
        XCTAssertTrue(island.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(island.count, 1, "Expanded Dynamic Island must have a unique host")
        XCTAssertFalse(cover.isHittable, "Cover Sheet is still visible instead of Dynamic Island")
        let islandFinish = island.element.buttons.matching(identifier: finish).element
        XCTAssertTrue(islandFinish.isHittable)
        checkedShot("12a-dynamic-island-expanded", system: springboard, cover: cover)
    }

    func testSleepAndLockScreen() {
        let app = launch()
        tap(app.buttons["action.sleep"])
        tap(timer(in: app), open: false)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        checkedShot("03-sleep", system: springboard, cover: springboard.windows["SBCoverSheetWindow"])

        XCUIDevice.shared.press(.home)
        let cover = openCover(in: springboard)
        let finish = cover.buttons[StorefrontLocale.label("Завершить сон", "End sleep", "Ұйқыны аяқтау")]
        for _ in 0 ..< 3 {
            if finish.waitForExistence(timeout: 9) {
                StorefrontActivityPermission.resolve(in: springboard, cover: cover)
            }
            if finish.exists, finish.isHittable {
                Thread.sleep(forTimeInterval: 1)
                checkedShot("10-lock-screen", system: springboard, cover: cover)
                return
            }
            cover.scrollViews.firstMatch.swipeUp()
        }
        XCTFail("Карточка сна не появилась на экране блокировки")
    }

    func testPDFReport() {
        let app = launch()
        tap(app.tabBars.buttons[StorefrontLocale.label("Малыш", "Baby", "Сәби")])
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
        tap(app.buttons[StorefrontLocale.label("История", "History", "Тарих")].firstMatch)
        if expanded {
            tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'event.'")).firstMatch)
        }
        shot("04-history")
        Thread.sleep(forTimeInterval: 5)

        tap(app.buttons[StorefrontLocale.label("Статистика", "Statistics", "Статистика")].firstMatch)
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
        if expanded {
            let done = app.buttons["statistics.event.done"].firstMatch
            if done.exists { tap(done) }
        }

        tap(app.buttons[StorefrontLocale.label("Малыш", "Baby", "Сәби")].firstMatch)
        shot("06-profile")
        Thread.sleep(forTimeInterval: 5)

        tap(app.buttons[StorefrontLocale.label("Сегодня", "Today", "Бүгін")].firstMatch)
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
        ] + StorefrontLocale.launchArguments + appearance
        app.launch()
        if !onboarding, StorefrontLocale.language != "ru" {
            let expected = StorefrontLocale.label("История", "History", "Тарих")
            XCTAssertTrue(app.buttons[expected].firstMatch.waitForExistence(timeout: 15),
                          "App did not launch in the requested storefront language.")
        }
        return app
    }

    private func timer(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "timer.finish.")).firstMatch
    }

    private func openCover(in springboard: XCUIApplication) -> XCUIElement {
        let cover = springboard.windows["SBCoverSheetWindow"]
        for _ in 0 ..< 3 where !cover.isHittable {
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.005))
                .press(forDuration: 0.05, thenDragTo: springboard.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.12, dy: 0.71)
                ))
        }
        XCTAssertTrue(cover.isHittable)
        return cover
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

    private func checkedShot(_ name: String, system: XCUIApplication, cover: XCUIElement) {
        StorefrontActivityPermission.assertClear(in: system, cover: cover)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        StorefrontActivityPermission.assertClear(in: system, cover: cover)
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

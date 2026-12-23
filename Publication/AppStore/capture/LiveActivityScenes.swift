
/// Uses the existing real widget extension and lets SpringBoard choose the layout.
@MainActor
final class StorefrontLiveActivityScenes: XCTestCase {
    func testNativeLockScreenStates() {
        continueAfterFailure = false
        // Previous manual capture may have physically locked this test-only device.
        XCUIDevice.shared.press(.home)
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let cover = system.windows["SBCoverSheetWindow"]
        if cover.exists && cover.isHittable {
            system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
                .press(forDuration: 0.05, thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        }
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", "--storefront-fixture",
                               "--storefront-live-states", "--light-mode",
        ] + StorefrontLocale.launchArguments
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 3)
        XCUIDevice.shared.press(.home)
        for _ in 0 ..< 3 where !cover.isHittable {
            system.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.005))
                .press(forDuration: 0.05, thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.71)))
        }
        XCTAssertTrue(cover.isHittable)
        let controls = [StorefrontLocale.label("Завершить кормление", "End feeding", "Тамақтандыруды аяқтау"), StorefrontLocale.label("Завершить сон", "End sleep", "Ұйқыны аяқтау"), StorefrontLocale.label("Начать кормление левой грудью", "Start feeding on the left breast", "Сол емшекпен тамақтандыруды бастау")]
        let less = cover.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", StorefrontLocale.label("Показать меньше", "Show less", "Жасыру"))).firstMatch
        let cells = cover.buttons.matching(identifier: "ListCell").containing(.other, identifier: "activity-content-view")
        let childTitle = NSPredicate(format: "label BEGINSWITH %@", "\(StorefrontLocale.child) · ")
        let title = cover.staticTexts.matching(childTitle).firstMatch
        let collapsed = cover.scrollViews.matching(identifier: "ListCell").containing(.other, identifier: "activity-content-view")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard title.exists else { return false }
            return less.exists || collapsed.containing(.staticText, identifier: title.label).firstMatch.exists
        }, object: nil)
        let appeared = XCTWaiter.wait(for: [ready], timeout: 40) == .completed
        func diagnostic() {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "live-activity-permission-diagnostic"
            screenshot.lifetime = .deleteOnSuccess
            add(screenshot)
            let hierarchy = XCTAttachment(string: system.debugDescription)
            hierarchy.name = "live-activity-permission-hierarchy"
            hierarchy.lifetime = .deleteOnSuccess
            add(hierarchy)
        }
        guard appeared else {
            diagnostic()
            XCTFail("Native activity group did not appear")
            return
        }
        if !less.exists && collapsed.containing(.staticText, identifier: title.label).firstMatch.exists {
            // The collapsed group is exposed as a ScrollView ListCell on Simulator 27.2.
            system.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.77)).tap()
        }
        diagnostic()
        let question = cover.staticTexts.matching(NSPredicate(
            format: "(label CONTAINS[c] %@ OR label CONTAINS[c] %@) AND label CONTAINS %@",
            "Malysh", "Малыш", "?"
        )).firstMatch
        let allowTitles = StorefrontLocale.allow + ["Рұқсат беру"]
        for _ in 0 ..< 3 {
            guard question.exists else { break }
            let cell = cells.containing(.staticText, identifier: question.label).firstMatch
            let allow = cell.buttons.matching(identifier: "swipe-action-button-identifier")
                .matching(NSPredicate(format: "label IN %@", allowTitles)).firstMatch
            if allow.exists && allow.isHittable {
                allow.tap()
            } else if allow.exists {
                cover.scrollViews.containing(.staticText, identifier: question.label).firstMatch.swipeUp()
            } else {
                break
            }
        }
        diagnostic()
        for title in controls {
            XCTAssertTrue(cover.buttons[title].firstMatch.isHittable,
                          "Native activity is not visibly expanded: \(title)")
        }
        XCTAssertFalse(question.exists, "A Live Activity permission question remains")
        XCTAssertFalse(cover.buttons.matching(identifier: "swipe-action-button-identifier").firstMatch.exists,
                       "A system permission action remains")
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = "16-live-activities-lock-screen"
        screen.lifetime = .keepAlways
        add(screen)
        let hierarchy = XCTAttachment(string: system.debugDescription)
        hierarchy.name = "16-live-activities-system-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }
}

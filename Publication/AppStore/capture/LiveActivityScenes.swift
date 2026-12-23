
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
        addTeardownBlock { self.clearDemonstrationActivities() }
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
        StorefrontActivityPermission.resolve(in: system, cover: cover)
        diagnostic()
        for title in controls {
            XCTAssertTrue(cover.buttons[title].firstMatch.isHittable,
                          "Native activity is not visibly expanded: \(title)")
        }
        StorefrontActivityPermission.assertClear(in: system, cover: cover)
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        StorefrontActivityPermission.assertClear(in: system, cover: cover)
        screen.name = "16-live-activities-lock-screen"
        screen.lifetime = .keepAlways
        add(screen)
        let hierarchy = XCTAttachment(string: system.debugDescription)
        hierarchy.name = "16-live-activities-system-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    private func clearDemonstrationActivities() {
        // Leave the shared simulator clean for subsequent capture scenes.
        let app = XCUIApplication()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let cover = system.windows["SBCoverSheetWindow"]
        app.terminate()
        app.launchArguments = ["--ui-testing", "--reset-data", "--storefront-fixture",
                               "--storefront-clear-activities", "--light-mode",
        ] + StorefrontLocale.launchArguments
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitForExistence(timeout: 15))
        XCUIDevice.shared.press(.home)
        for _ in 0 ..< 3 where !cover.isHittable {
            system.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.005))
                .press(forDuration: 0.05, thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.71)))
        }
        XCTAssertTrue(cover.isHittable)
        let remaining = cover.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "\(StorefrontLocale.child) · "
        ))
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in remaining.count == 0 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 15), .completed,
                       "Demonstration activities remained after cleanup")
    }
}

/// Only the activity cell containing Malysh's own question may be tapped.
@MainActor
private enum StorefrontActivityPermission {
    private static let exactQuestions = [
        "Allow Live Activities from Malysh?",
        "Allow Live Activities from Малыш?",
        "Do you want to continue to allow Live Activities from Malysh?",
        "Malysh нақты уақыттағы әрекеттеріне рұқсат беру қажет пе?",
        "Malysh нақты уақыттағы әрекеттеріне рұқсат беру үшін жалғастыру қажет пе?",
        "Разрешить Эфир активности для\u{00a0}приложения «Малыш»?",
        "Разрешить Эфир активности для приложения «Малыш»?",
        "Продолжить использование Эфира активности для\u{00a0}приложения «Малыш»?",
        "Продолжить использование Эфира активности для приложения «Малыш»?",
    ]

    static func recognizedQuestion(_ labels: [String]) -> String? {
        guard labels.count == 1, exactQuestions.contains(labels[0]) else { return nil }
        return labels[0]
    }

    static func canTap(cellCount: Int, hasOwnTitle: Bool, allowCount: Int) -> Bool {
        cellCount == 1 && hasOwnTitle && allowCount == 1
    }

    private static func questions(in system: XCUIElement) -> XCUIElementQuery {
        system.staticTexts.matching(NSPredicate(
            format: "(label CONTAINS[c] %@ OR label CONTAINS[c] %@) AND label CONTAINS %@",
            "Malysh", "Малыш", "?"
        ))
    }

    static func resolve(in system: XCUIApplication, cover: XCUIElement) {
        let cells = cover.buttons.matching(identifier: "ListCell").containing(.other, identifier: "activity-content-view")
        for _ in 0 ..< 3 {
            let prompts = questions(in: system)
            let labels = prompts.allElementsBoundByIndex.map(\.label)
            guard let label = recognizedQuestion(labels) else { break }
            let matchingCells = cells.containing(.staticText, identifier: label)
            guard matchingCells.count == 1 else { break }
            let cell = matchingCells.element
            let ownTitle = cell.staticTexts.matching(NSPredicate(
                format: "label BEGINSWITH %@", "\(StorefrontLocale.child) · "
            )).firstMatch
            let matches = cell.buttons.matching(identifier: "swipe-action-button-identifier")
                .matching(NSPredicate(format: "label IN %@", StorefrontLocale.activityAllow))
            guard canTap(cellCount: matchingCells.count, hasOwnTitle: ownTitle.exists, allowCount: matches.count) else { break }
            let allow = matches.element
            if allow.exists && allow.isHittable {
                guard recognizedQuestion(questions(in: system).allElementsBoundByIndex.map(\.label)) == label else { break }
                allow.tap()
            } else if allow.exists {
                cover.scrollViews.containing(.staticText, identifier: label).firstMatch.swipeUp()
            } else {
                break
            }
        }
        assertClear(in: system, cover: cover)
    }

    static func assertClear(in system: XCUIApplication, cover: XCUIElement) {
        XCTAssertEqual(questions(in: system).count, 0, "A Live Activity permission question remains")
        XCTAssertEqual(system.alerts.count, 0, "A system alert remains")
        XCTAssertEqual(cover.buttons.matching(identifier: "swipe-action-button-identifier").count, 0,
                       "A system permission action remains")
        let buttons = system.buttons.matching(NSPredicate(format: "label IN %@", StorefrontLocale.activityAllow))
        XCTAssertFalse(buttons.allElementsBoundByIndex.contains { $0.exists && $0.isHittable },
                       "An unresolved system permission is visible")
    }
}

@MainActor
final class StorefrontPermissionPolicyTests: XCTestCase {
    func testForeignOrAmbiguousPermissionIsNeverSelected() {
        let own = "Allow Live Activities from Malysh?"
        for (labels, accepted) in [
            ([own], true),
            (["Allow Live Activities from Малыш?"], true),
            (["Do you want to continue to allow Live Activities from Malysh?"], true),
            (["Malysh нақты уақыттағы әрекеттеріне рұқсат беру қажет пе?"], true),
            (["Malysh нақты уақыттағы әрекеттеріне рұқсат беру үшін жалғастыру қажет пе?"], true),
            (["Разрешить Эфир активности для\u{00a0}приложения «Малыш»?"], true),
            (["Продолжить использование Эфира активности для\u{00a0}приложения «Малыш»?"], true),
            (["Allow Live Activities from Malysh Dev?"], false),
            (["Allow Live Activities from another app?"], false),
            ([own, own], false),
            ([], false),
        ] {
            XCTAssertEqual(StorefrontActivityPermission.recognizedQuestion(labels) != nil, accepted)
        }
        for (cells, title, buttons, accepted) in [
            (1, true, 1, true), (0, true, 1, false), (2, true, 1, false),
            (1, false, 1, false), (1, true, 0, false), (1, true, 2, false),
        ] {
            XCTAssertEqual(StorefrontActivityPermission.canTap(cellCount: cells, hasOwnTitle: title, allowCount: buttons), accepted)
        }
    }
}

import XCTest

/// Existing UI scenarios exercise the source Russian localization explicitly.
@MainActor
func testLaunchArguments(_ extra: [String] = [], language: String = "ru", region: String = "RU") -> [String] {
    let localeLanguage = language.split(separator: "-").first.map(String.init) ?? language
    return ["-AppleLanguages", "(\(language))", "-AppleLocale", "\(localeLanguage)_\(region)"] + extra
}

@MainActor
func testApplication(language: String = "ru", region: String = "RU") -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = testLaunchArguments(language: language, region: region)
    return app
}

@MainActor
func returnToSettingsRoot(_ app: XCUIApplication, from title: String) {
    // The native back button can be untitled; exclude the explicit close action.
    let back = app.navigationBars[title].buttons
        .matching(NSPredicate(format: "identifier != %@", "settings.done")).firstMatch
    XCTAssertTrue(back.waitUntilHittable())
    back.tap()
    XCTAssertTrue(app.navigationBars["Настройки"].waitUntilExists())
}

extension XCUIElement {
    /// Polls the accessibility tree faster than XCTest's one-second expectation cadence.
    @discardableResult
    func waitUntilExists(timeout: TimeInterval = 5) -> Bool {
        waitUntil(timeout: timeout) { $0.exists }
    }

    @discardableResult
    func waitUntilGone(timeout: TimeInterval = 5) -> Bool {
        waitUntil(timeout: timeout) { !$0.exists }
    }

    @discardableResult
    func waitUntilHittable(timeout: TimeInterval = 5) -> Bool {
        waitUntil(timeout: timeout) { $0.exists && $0.isHittable }
    }

    @discardableResult
    func waitUntilEnabled(timeout: TimeInterval = 5) -> Bool {
        waitUntil(timeout: timeout) { $0.exists && $0.isEnabled }
    }

    func waitUntilFilesSaveFinishes(in app: XCUIApplication, pickerSave: XCUIElement) -> Bool {
        let replace = app.alerts.buttons.matching(
            NSPredicate(format: "label IN %@", ["Replace", "Заменить"])
        ).firstMatch
        var replacementTaps = 0
        var retryAfter = Date.distantPast

        return waitUntil(timeout: 20) { action in
            if replace.exists {
                if replacementTaps < 2, Date() >= retryAfter, replace.isHittable {
                    replace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    replacementTaps += 1
                    retryAfter = Date().addingTimeInterval(2)
                }
                return false
            }

            return !pickerSave.exists && action.exists && action.isHittable
        }
    }

    private func waitUntil(timeout: TimeInterval, condition: (XCUIElement) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if condition(self) {
                return true
            }
            if Date() >= deadline {
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }
}

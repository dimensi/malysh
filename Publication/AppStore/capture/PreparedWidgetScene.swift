
/// Runs against a real widget already placed by the operator on the dedicated simulator.
@MainActor
final class StorefrontWidgetScenes: XCTestCase {
    func testStorefrontWidget() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing", "--reset-data", "--widget-testing", "--storefront-fixture", "--light-mode",
        ] + StorefrontLocale.launchArguments
        app.launch()
        XCTAssertTrue(app.buttons["action.feed"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let label = StorefrontLocale.label("Начать сон", "Start sleep", "Ұйқыны бастау")
        // UI text is intentional here: checking only the action ID would accept a Russian widget.
        let control = springboard.buttons[label].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 30),
                      "Place the real Sleep widget on the first Home Screen in the selected simulator language.")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "11-home-widget"
        shot.lifetime = .keepAlways
        add(shot)
    }
}

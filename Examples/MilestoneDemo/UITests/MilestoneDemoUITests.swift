import XCTest

final class MilestoneDemoUITests: XCTestCase {
    @MainActor
    func testTodayCelebrationOpensExternalPostcardAndReplays() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let invitation = app.buttons["demo.today.celebrate"]
        XCTAssertTrue(invitation.waitForExistence(timeout: 5))
        invitation.tap()

        let outcomes = app.buttons["celebration.viewResults"]
        XCTAssertTrue(outcomes.waitForExistence(timeout: 6))
        outcomes.tap()

        let skip = app.buttons["Пропустить"]
        XCTAssertTrue(skip.waitForExistence(timeout: 3))
        skip.tap()

        let postcard = app.buttons["celebration.postcard"]
        XCTAssertTrue(postcard.waitForExistence(timeout: 5))
        postcard.tap()
        XCTAssertTrue(app.staticTexts["demo.postcard"].waitForExistence(timeout: 5))

        app.buttons["demo.postcard.replay"].tap()
        XCTAssertTrue(outcomes.waitForExistence(timeout: 6))
        app.buttons["celebration.close"].tap()
        XCTAssertTrue(invitation.waitForExistence(timeout: 5))
    }
}

import XCTest

@MainActor
final class MilestoneUITests: XCTestCase {
    // MI-U: viewing the Today card removes it without losing its saved profile detail or postcard.
    func testTodayCelebrationCollectionDetailAndPostcard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", "--milestone-fixture"]
        app.launch()

        let today = app.buttons["milestone.today.open"]
        XCTAssertTrue(app.tabBars.buttons["Сегодня"].waitUntilHittable(timeout: 10))
        reveal(today, in: app)
        today.tap()
        let closeCelebration = app.buttons["milestone.celebration.close"]
        XCTAssertTrue(closeCelebration.waitUntilHittable())
        closeCelebration.tap()
        XCTAssertTrue(closeCelebration.waitUntilGone())
        XCTAssertFalse(today.exists)

        let profile = app.tabBars.buttons["Малыш"]
        XCTAssertTrue(profile.waitUntilHittable())
        profile.tap()
        let openCollection = app.buttons["child.profile.milestones"]
        reveal(openCollection, in: app)
        openCollection.tap()
        let week = app.buttons["milestone.collection.week01"]
        XCTAssertTrue(week.waitUntilHittable())
        week.tap()
        let postcard = app.buttons["milestone.detail.postcard"]
        XCTAssertTrue(app.navigationBars["Первая неделя"].waitUntilExists())
        reveal(postcard, in: app)
        postcard.tap()
        XCTAssertTrue(app.navigationBars["Открытка"].waitUntilExists())
        XCTAssertTrue(app.staticTexts["Предпросмотр"].waitUntilExists())
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0 ..< 6 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.waitUntilHittable(), element.identifier)
    }
}

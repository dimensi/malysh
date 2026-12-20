import XCTest

@MainActor
final class MilestoneUITests: XCTestCase {
    // MI-U: viewing the Today card removes it without losing its saved profile detail or postcard.
    func testTodayCelebrationCollectionDetailAndPostcard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", "--milestone-fixture", "--enable-milestones"]
        app.launch()

        let today = app.buttons["milestone.today.open"]
        let todayTab = app.tabBars.buttons["Сегодня"]
        XCTAssertTrue(todayTab.waitUntilHittable(timeout: 10))
        reveal(today, in: app)
        today.tap()
        let closeCelebration = app.buttons["milestone.celebration.close"]
        XCTAssertTrue(closeCelebration.waitUntilHittable())

        let celebrationPostcard = app.buttons["milestone.celebration.postcard"]
        reveal(celebrationPostcard, in: app)
        celebrationPostcard.tap()
        let postcardEditor = app.navigationBars["Открытка"]
        let preview = app.descendants(matching: .any)["milestone.postcard.preview"]
        let share = postcardEditor.buttons["milestone.postcard.share"]
        XCTAssertTrue(postcardEditor.waitUntilExists())
        XCTAssertTrue(preview.waitUntilExists())
        XCTAssertTrue(share.waitUntilHittable())
        let closePostcard = postcardEditor.buttons["milestone.postcard.close"]
        XCTAssertTrue(closePostcard.waitUntilHittable())
        closePostcard.tap()
        XCTAssertTrue(postcardEditor.waitUntilGone())
        XCTAssertTrue(closeCelebration.waitUntilGone())
        XCTAssertTrue(todayTab.waitUntilHittable())
        XCTAssertTrue(todayTab.isSelected)
        XCTAssertTrue(app.buttons["settings.open"].waitUntilHittable())
        XCTAssertFalse(today.exists)

        // Closing the postcard dismisses the whole sheet and consumes the Today card.
        // Reset to exercise the celebration close button separately.
        app.terminate()
        app.launch()
        XCTAssertTrue(todayTab.waitUntilHittable(timeout: 10))
        reveal(today, in: app)
        today.tap()
        XCTAssertTrue(closeCelebration.waitUntilHittable())
        closeCelebration.tap()
        XCTAssertTrue(closeCelebration.waitUntilGone())
        XCTAssertTrue(todayTab.waitUntilHittable())
        XCTAssertFalse(today.exists)

        let profile = app.tabBars.buttons["Малыш"]
        XCTAssertTrue(profile.waitUntilHittable())
        profile.tap()
        let openCollection = app.buttons["child.profile.milestones"]
        reveal(openCollection, in: app)
        openCollection.tap()
        let week = app.buttons["milestone.collection.week01"]
        reveal(week, in: app)
        week.tap()
        let postcard = app.buttons["milestone.detail.postcard"]
        let detailTitle = app.staticTexts["milestone.detail.title"]
        XCTAssertTrue(detailTitle.waitUntilExists())
        XCTAssertEqual(detailTitle.label, "Первая неделя")
        reveal(postcard, in: app)
        postcard.tap()
        XCTAssertTrue(postcardEditor.waitUntilExists())
        XCTAssertTrue(preview.waitUntilExists())
        XCTAssertTrue(share.waitUntilHittable())
    }

    // MI-U: the same confirmed-child fixture remains navigable without exposing milestone entry points.
    func testWithoutFlagHidesMilestonesAndKeepsDiaryNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data", "--milestone-fixture"]
        app.launch()

        let openProfile = app.buttons["child.profile.open"]
        XCTAssertTrue(openProfile.waitUntilHittable(timeout: 10))
        XCTAssertFalse(app.buttons["milestone.today.open"].exists)

        openProfile.tap()
        XCTAssertTrue(app.staticTexts["child.profile.age"].waitUntilExists())
        reveal(app.buttons["child.profile.report"], in: app)
        XCTAssertFalse(app.buttons["child.profile.milestones"].exists)

        let today = app.tabBars.buttons["Сегодня"]
        XCTAssertTrue(today.waitUntilHittable())
        today.tap()
        let settings = app.buttons["settings.open"]
        XCTAssertTrue(settings.waitUntilHittable())
        settings.tap()
        reveal(app.buttons["settings.feeding"], in: app)
        XCTAssertFalse(app.switches["settings.milestones.notifications"].exists)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0 ..< 6 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.waitUntilHittable(), element.identifier)
    }
}

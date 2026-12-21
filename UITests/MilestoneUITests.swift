import XCTest

@MainActor
final class MilestoneUITests: XCTestCase {
    // MI-U: viewing consumes the Today card without losing its detail, replay, or postcard.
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
        let viewResults = app.buttons["celebration.viewResults"]
        let skip = app.buttons["Пропустить"]
        let sound = app.buttons["milestone.celebration.sound"]
        openResults(viewResults)
        XCTAssertTrue(skip.waitUntilHittable(timeout: 15))
        skip.tap()
        XCTAssertTrue(celebrationPostcard.waitUntilHittable())
        let celebrationReplay = app.buttons["milestone.celebration.replay"]
        XCTAssertTrue(celebrationReplay.waitUntilHittable())
        celebrationReplay.tap()
        XCTAssertTrue(celebrationPostcard.waitUntilGone())
        openResults(viewResults)
        XCTAssertTrue(skip.waitUntilHittable(timeout: 15))
        skip.tap()
        XCTAssertTrue(celebrationPostcard.waitUntilHittable())
        celebrationPostcard.tap()
        let preview = app.descendants(matching: .any)["milestone.postcard.preview"]
        let share = app.buttons["milestone.postcard.share"]
        XCTAssertTrue(preview.waitUntilExists())
        XCTAssertTrue(share.waitUntilHittable())
        let closePostcard = app.buttons["milestone.postcard.close"]
        XCTAssertTrue(closePostcard.waitUntilHittable())
        closePostcard.tap()
        XCTAssertTrue(preview.waitUntilGone())
        XCTAssertTrue(closeCelebration.waitUntilGone())
        XCTAssertTrue(todayTab.waitUntilHittable())
        XCTAssertTrue(todayTab.isSelected)
        XCTAssertTrue(app.buttons["settings.open"].waitUntilHittable())
        XCTAssertFalse(today.exists)

        // Closing the postcard returns to Today with the card consumed.
        // Reset to exercise the celebration close button separately.
        app.terminate()
        app.launch()
        XCTAssertTrue(todayTab.waitUntilHittable(timeout: 10))
        reveal(today, in: app)
        today.tap()
        XCTAssertTrue(sound.waitUntilHittable(timeout: 15))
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

        let replay = app.buttons["milestone.detail.replay"]
        reveal(replay, in: app)
        replay.tap()
        XCTAssertTrue(closeCelebration.waitUntilHittable())
        XCTAssertTrue(sound.waitUntilHittable())
        let initialSound = sound.label
        XCTAssertTrue(["Включить звук", "Выключить звук"].contains(initialSound))
        let changedSound = initialSound == "Включить звук" ? "Выключить звук" : "Включить звук"
        sound.tap()
        XCTAssertTrue(sound.wait(for: \.label, toEqual: changedSound, timeout: 5))
        closeCelebration.tap()
        XCTAssertTrue(closeCelebration.waitUntilGone())
        XCTAssertTrue(replay.waitUntilHittable())

        replay.tap()
        XCTAssertTrue(sound.waitUntilHittable())
        XCTAssertEqual(sound.label, changedSound)
        sound.tap()
        XCTAssertTrue(sound.wait(for: \.label, toEqual: initialSound, timeout: 5))
        XCTAssertTrue(closeCelebration.waitUntilHittable())
        closeCelebration.tap()
        XCTAssertTrue(closeCelebration.waitUntilGone())

        reveal(postcard, in: app)
        postcard.tap()
        XCTAssertTrue(preview.waitUntilExists())
        XCTAssertTrue(share.waitUntilHittable())

        // MI-U: selecting the photo template must offer sources without a second tap on the Photo tool.
        let photoTemplate = app.buttons["milestone.postcard.template.photo"]
        XCTAssertTrue(photoTemplate.waitUntilHittable())
        photoTemplate.tap()
        XCTAssertTrue(app.buttons["milestone.postcard.photo.library"].waitUntilHittable())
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

    private func openResults(_ viewResults: XCUIElement) {
        XCTAssertTrue(viewResults.waitUntilExists(timeout: 15))
        // MI-U: the old automatic transition removed this button after four seconds.
        XCTAssertFalse(viewResults.waitUntilGone(timeout: 5), "Greeting advanced without a tap")
        XCTAssertTrue(viewResults.waitUntilHittable())
        viewResults.tap()
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0 ..< 6 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.waitUntilHittable(), element.identifier)
    }
}

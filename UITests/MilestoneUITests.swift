import XCTest

@MainActor
final class MilestoneUITests: XCTestCase {
    /// MI-U / MA-A: cancelling leaves Today unconsumed; fresh openings always ask about sound.
    func testTodayCelebrationCollectionDetailAndPostcard() {
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = testLaunchArguments([
            "--ui-testing",
            "--reset-data",
            "--milestone-fixture",
            "--enable-milestones",
        ])
        app.launch()

        let today = app.buttons["milestone.today.open"]
        let todayTab = app.tabBars.buttons["Сегодня"]
        XCTAssertTrue(todayTab.waitUntilHittable(timeout: 10))
        reveal(today, in: app)
        let closeCelebration = app.buttons["milestone.celebration.close"]
        let opening = app.alerts["Открыть поздравление?"]
        today.tap()
        chooseSound("Отмена", in: opening)
        XCTAssertTrue(today.waitUntilHittable())
        XCTAssertFalse(closeCelebration.exists)
        today.tap()
        chooseSound("Без звука", in: opening)
        XCTAssertTrue(closeCelebration.waitUntilHittable())

        let celebrationPostcard = app.buttons["milestone.celebration.postcard"]
        let viewResults = app.buttons["celebration.viewResults"]
        let skip = app.buttons["Пропустить"]
        let sound = app.buttons["milestone.celebration.sound"]
        let enableSound = "Включить звук"
        let disableSound = "Выключить звук"
        XCTAssertTrue(sound.waitUntilHittable())
        XCTAssertEqual(sound.label, enableSound)
        sound.tap()
        XCTAssertTrue(sound.wait(for: \.label, toEqual: disableSound, timeout: 5))
        openResults(viewResults)
        XCTAssertTrue(skip.waitUntilHittable(timeout: 15))
        skip.tap()
        XCTAssertTrue(celebrationPostcard.waitUntilHittable())
        let celebrationReplay = app.buttons["milestone.celebration.replay"]
        XCTAssertTrue(celebrationReplay.waitUntilHittable())
        celebrationReplay.tap()
        XCTAssertTrue(celebrationPostcard.waitUntilGone())
        XCTAssertTrue(sound.waitUntilHittable())
        XCTAssertFalse(opening.exists)
        XCTAssertEqual(sound.label, disableSound)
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
        chooseSound("Со звуком", in: opening)
        XCTAssertTrue(sound.waitUntilHittable(timeout: 15))
        XCTAssertEqual(sound.label, disableSound)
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
        chooseSound("Отмена", in: opening)
        XCTAssertTrue(replay.waitUntilHittable())
        XCTAssertFalse(closeCelebration.exists)

        replay.tap()
        chooseSound("Со звуком", in: opening)
        XCTAssertTrue(closeCelebration.waitUntilHittable())
        XCTAssertTrue(sound.waitUntilHittable())
        XCTAssertEqual(sound.label, disableSound)
        sound.tap()
        XCTAssertTrue(sound.wait(for: \.label, toEqual: enableSound, timeout: 5))
        sound.tap()
        XCTAssertTrue(sound.wait(for: \.label, toEqual: disableSound, timeout: 5))
        closeCelebration.tap()
        XCTAssertTrue(closeCelebration.waitUntilGone())
        XCTAssertTrue(replay.waitUntilHittable())

        replay.tap()
        chooseSound("Без звука", in: opening)
        XCTAssertTrue(sound.waitUntilHittable())
        XCTAssertEqual(sound.label, enableSound)
        sound.tap()
        XCTAssertTrue(sound.wait(for: \.label, toEqual: disableSound, timeout: 5))
        XCTAssertTrue(closeCelebration.waitUntilHittable())
        closeCelebration.tap()
        XCTAssertTrue(closeCelebration.waitUntilGone())

        // MI-PHOTO: an album without a photo still offers diary/library choices for the achievement.
        let choosePhoto = app.buttons["milestone.detail.photo"]
        reveal(choosePhoto, in: app)
        XCTAssertTrue(choosePhoto.waitUntilHittable())
        choosePhoto.tap()
        XCTAssertTrue(app.buttons["milestone.detail.photo.library"].waitUntilHittable())
        let chooseFromDiary = app.buttons["milestone.detail.photo.diary"]
        XCTAssertTrue(chooseFromDiary.waitUntilHittable())
        chooseFromDiary.tap()
        XCTAssertTrue(app.staticTexts["В дневнике нет снимков за этот период."].waitForExistence(timeout: 5))
        let cancelPhotoPicker = app.buttons["Отмена"]
        XCTAssertTrue(cancelPhotoPicker.waitUntilHittable())
        cancelPhotoPicker.tap()
        XCTAssertTrue(choosePhoto.waitUntilHittable())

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
        let app = testApplication()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--reset-data", "--milestone-fixture"])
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

    /// MA (MI-U): year fixture reaches the wish, cancels one export, then saves and shares.
    func testYearVideoExportCancelAndShare() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing", "--reset-data", "--milestone-fixture", "--milestone-year-fixture", "--enable-milestones",
        ]
        app.launch()
        let today = app.buttons["milestone.today.open"]
        XCTAssertTrue(app.tabBars.buttons["Сегодня"].waitUntilHittable(timeout: 10))
        reveal(today, in: app)
        today.tap()
        chooseSound("Без звука", in: app.alerts["Открыть поздравление?"])

        let wish = app.buttons["milestone.celebration.wish"]
        XCTAssertTrue(wish.waitUntilHittable(timeout: 45))
        wish.tap()

        let saveVideo = app.buttons["milestone.celebration.saveVideo"]
        XCTAssertTrue(saveVideo.waitUntilHittable(timeout: 25))
        saveVideo.tap()
        let cancel = app.buttons["milestone.video.cancel"]
        XCTAssertTrue(waitForHittable(cancel, timeout: 10))
        let progressLabel = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Готовим видео"))
            .firstMatch
        XCTAssertTrue(progressLabel.waitForExistence(timeout: 2))
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
        cancel.tap()
        XCTAssertTrue(waitForDisappearance(cancel, timeout: 10))
        XCTAssertTrue(saveVideo.waitUntilHittable(timeout: 10))

        saveVideo.tap()
        XCTAssertTrue(waitForHittable(cancel, timeout: 10))
        let savedAlert = app.alerts["Видео сохранено в «Фото»"]
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let promptText = NSPredicate(format: "label IN %@", addOnlyUsageDescriptions)
        let addOnlyPrompt = springboard.staticTexts.matching(promptText).firstMatch
        XCTAssertTrue(waitForEither(savedAlert, addOnlyPrompt, timeout: 120))
        if addOnlyPrompt.exists {
            let alert = springboard.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            XCTAssertTrue(alert.staticTexts.matching(promptText).firstMatch.exists)
            let allow = alert.buttons.matching(
                NSPredicate(format: "label IN %@", ["Allow", "Разрешить"])
            ).firstMatch
            XCTAssertTrue(waitForHittable(allow, timeout: 10))
            allow.tap()
        }
        XCTAssertTrue(savedAlert.waitForExistence(timeout: 30))
        XCTAssertFalse(cancel.exists)
        let shareButton = savedAlert.buttons["Поделиться"]
        XCTAssertTrue(waitForHittable(shareButton, timeout: 10))
        shareButton.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15))
    }

    private let addOnlyUsageDescriptions = [
        "Сохранять фото и видео в «Фото» на этом iPhone.",
        "Save photos and videos to Photos on this iPhone.",
    ]

    private func waitForEither(_ first: XCUIElement, _ second: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate { _, _ in first.exists || second.exists }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitForHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitForDisappearance(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func chooseSound(_ choice: String, in alert: XCUIElement) {
        XCTAssertTrue(alert.waitUntilExists())
        let button = alert.buttons[choice]
        XCTAssertTrue(button.waitUntilHittable())
        button.tap()
        XCTAssertTrue(alert.waitUntilGone())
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

import XCTest

final class MilestoneDemoUITests: XCTestCase {
    @MainActor
    func testLauncherPlaysMilestonesAndCyclesPlayback() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let firstMonth = app.buttons["demo.item.month01"]
        XCTAssertTrue(firstMonth.waitForExistence(timeout: 5))

        app.buttons["demo.audioLab"].tap()
        let closeAudioLab = app.buttons["demo.audio.close"]
        XCTAssertTrue(closeAudioLab.waitForExistence(timeout: 5))
        closeAudioLab.tap()
        XCTAssertTrue(firstMonth.wait(for: \.isHittable, toEqual: true, timeout: 5))
        firstMonth.tap()

        let sound = app.buttons["celebration.sound"]
        XCTAssertTrue(sound.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(sound.label, "Включить звук")
        sound.tap()
        XCTAssertEqual(sound.label, "Выключить звук")

        let skip = app.buttons["Пропустить"]
        XCTAssertTrue(skip.wait(for: \.isHittable, toEqual: true, timeout: 7))
        skip.tap()

        let postcard = app.buttons["celebration.postcard"]
        XCTAssertTrue(postcard.wait(for: \.isHittable, toEqual: true, timeout: 5))
        postcard.tap()
        XCTAssertTrue(firstMonth.waitForExistence(timeout: 5))

        let secondMonth = app.buttons["demo.item.month02"]
        XCTAssertTrue(secondMonth.wait(for: \.isHittable, toEqual: true, timeout: 5))
        secondMonth.tap()
        let title = app.staticTexts["demo.playback.title"]
        XCTAssertEqual(title.label, "2 месяца")

        XCTAssertTrue(sound.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(sound.label, "Включить звук")
        sound.tap()
        XCTAssertEqual(sound.label, "Выключить звук")
        sound.tap()
        XCTAssertEqual(sound.label, "Включить звук")
        sound.tap()
        XCTAssertEqual(sound.label, "Выключить звук")

        app.buttons["demo.playback.next"].tap()
        XCTAssertEqual(title.label, "3 месяца")
        XCTAssertTrue(skip.wait(for: \.isHittable, toEqual: true, timeout: 7))
        app.buttons["demo.playback.repeat"].tap()
        XCTAssertEqual(title.label, "3 месяца")
        XCTAssertTrue(app.buttons["celebration.viewResults"].waitForExistence(timeout: 6))

        app.buttons["demo.playback.previous"].tap()
        XCTAssertEqual(title.label, "2 месяца")
        let close = app.buttons["celebration.close"]
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        close.tap()
        XCTAssertTrue(secondMonth.waitForExistence(timeout: 5))
        XCTAssertTrue(secondMonth.isSelected)
    }
}

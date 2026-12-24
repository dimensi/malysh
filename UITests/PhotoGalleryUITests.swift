import XCTest

@MainActor
final class PhotoGalleryUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = testApplication()
        app.launchArguments = testLaunchArguments(["--ui-testing", "--reset-data"] + extra)
        app.launch()
        XCTAssertTrue(app.buttons["photo.gallery.open"].waitUntilExists(timeout: 10))
        return app
    }

    private func firstPhoto(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "photo.grid.")).firstMatch
    }

    private func action(_ identifier: String, app: XCUIApplication) {
        app.buttons["photo.actions"].tap()
        let button = app.buttons[identifier]
        XCTAssertTrue(button.waitUntilExists(timeout: 3))
        button.tap()
    }

    func testOlderPinnedAvatarPersistsAndDeletionFallsBackToNewestThenBrand() {
        let app = launch(["--photo-fixtures", "--dark-mode", "--large-text"])
        let oldID = "00000000-0000-0000-0000-000000000001"
        let newID = "00000000-0000-0000-0000-000000000002"
        let avatar = app.buttons["photo.gallery.open"]
        let newestValue = avatar.value as? String
        XCTAssertNotNil(newestValue)
        XCTAssertTrue(newestValue?.hasPrefix("Главное фото от ") == true)
        avatar.tap()
        app.buttons["photo.grid.\(oldID)"].tap()
        action("photo.pin", app: app)
        app.buttons["BackButton"].tap()
        app.buttons["photo.gallery.close"].tap()
        let olderPinnedValue = avatar.value as? String
        XCTAssertNotNil(olderPinnedValue)
        XCTAssertTrue(olderPinnedValue?.hasPrefix("Главное фото от ") == true)
        XCTAssertNotEqual(olderPinnedValue, newestValue)
        app.terminate()
        app.launchArguments = testLaunchArguments(["--ui-testing"])
        app.launch()
        XCTAssertTrue(avatar.waitUntilExists(timeout: 10))
        XCTAssertEqual(avatar.value as? String, olderPinnedValue)
        app.buttons["Малыш"].tap()
        let profileAvatar = app.buttons["child.profile.avatar"]
        XCTAssertTrue(profileAvatar.waitUntilExists(timeout: 5))
        XCTAssertEqual(profileAvatar.value as? String, olderPinnedValue)
        app.buttons["Сегодня"].tap()
        avatar.tap()
        app.buttons["photo.grid.\(oldID)"].tap()
        app.buttons["photo.delete"].tap()
        app.buttons["photo.delete.confirm"].firstMatch.tap()
        XCTAssertTrue(app.images["photo.full.\(newID)"].waitUntilHittable(timeout: 5))
        app.buttons["BackButton"].tap()
        app.buttons["photo.gallery.close"].tap()
        XCTAssertEqual(avatar.value as? String, newestValue)
        avatar.tap()
        app.buttons["photo.grid.\(newID)"].tap()
        app.buttons["photo.delete"].tap()
        app.buttons["photo.delete.confirm"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["photo.empty"].waitUntilExists(timeout: 5))
        app.buttons["photo.gallery.close"].tap()
        XCTAssertEqual(avatar.value as? String, "Фотографий пока нет")
    }

    func testFullscreenPagingSystemShareAndWidgetRoute() throws {
        let app = launch(["--photo-fixtures"])
        XCTAssertTrue(app.buttons["Малыш"].waitUntilHittable(timeout: 5), app.debugDescription)
        app.buttons["Малыш"].tap()
        let album = app.buttons["child.profile.photos"]
        for _ in 0 ..< 6 where !album.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(album.isHittable)
        XCTAssertTrue(album.label.contains("Количество фото: 2"))
        album.tap()
        XCTAssertTrue(app.staticTexts["photo.gallery.title"].waitUntilExists(timeout: 5))
        XCTAssertFalse(app.buttons["photo.gallery.close"].exists)
        let newID = "00000000-0000-0000-0000-000000000002"
        let oldID = "00000000-0000-0000-0000-000000000001"
        let newestTile = app.buttons["photo.grid.\(newID)"]
        let olderTile = app.buttons["photo.grid.\(oldID)"]
        XCTAssertTrue(newestTile.waitUntilHittable(timeout: 5))
        XCTAssertEqual(newestTile.frame.midY, olderTile.frame.midY, accuracy: 1)
        XCTAssertEqual(newestTile.frame.maxX, olderTile.frame.minX, accuracy: 2)
        newestTile.tap()
        let newestImage = app.images["photo.full.\(newID)"]
        XCTAssertTrue(newestImage.waitUntilHittable(timeout: 5))
        let initialWidth = newestImage.frame.width
        newestImage.pinch(withScale: 2, velocity: 2)
        XCTAssertGreaterThan(newestImage.frame.width, initialWidth)
        let beforePan = newestImage.frame.minX
        newestImage.swipeLeft()
        XCTAssertLessThan(newestImage.frame.minX, beforePan)
        XCTAssertTrue(app.buttons["photo.strip.\(newID)"].isSelected)
        // The zoomed frame extends under the filmstrip where XCTest starts its pinch.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["photo.actions"].waitUntilGone(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.buttons["photo.favorite"].waitUntilGone(timeout: 3))
        XCTAssertTrue(app.buttons["photo.strip.\(newID)"].waitUntilGone(timeout: 3))
        newestImage.pinch(withScale: 0.25, velocity: -2)
        XCTAssertEqual(newestImage.frame.width, initialWidth, accuracy: 1)
        newestImage.tap()
        XCTAssertTrue(app.buttons["photo.actions"].waitUntilHittable(timeout: 3))
        newestImage.swipeLeft()
        let olderImage = app.images["photo.full.\(oldID)"]
        XCTAssertTrue(olderImage.waitUntilHittable(timeout: 5))
        let olderWidth = olderImage.frame.width
        olderImage.doubleTap()
        XCTAssertGreaterThan(olderImage.frame.width, olderWidth)
        olderImage.doubleTap()
        XCTAssertEqual(olderImage.frame.width, olderWidth, accuracy: 1)
        olderImage.swipeDown()
        XCTAssertTrue(olderTile.waitUntilHittable(timeout: 5), app.debugDescription)
        olderTile.tap()
        XCTAssertTrue(olderImage.waitUntilHittable(timeout: 5), app.debugDescription)
        let newestThumbnail = app.buttons["photo.strip.\(newID)"]
        XCTAssertTrue(newestThumbnail.waitUntilHittable(timeout: 3))
        olderImage.tap()
        XCTAssertTrue(app.buttons["photo.actions"].waitUntilGone(timeout: 3))
        XCTAssertTrue(newestThumbnail.waitUntilGone(timeout: 3))
        XCTAssertTrue(app.buttons["photo.favorite"].waitUntilGone(timeout: 3))
        olderImage.tap()
        XCTAssertTrue(app.buttons["photo.favorite"].waitUntilHittable(timeout: 3))
        XCTAssertTrue(newestThumbnail.waitUntilHittable(timeout: 3))
        newestThumbnail.tap()
        XCTAssertTrue(app.images["photo.full.\(newID)"].waitUntilHittable(timeout: 5))
        app.buttons["photo.info"].tap()
        XCTAssertTrue(app.buttons["photo.info.close"].waitUntilHittable(timeout: 5))
        app.buttons["photo.info.close"].tap()
        app.buttons["photo.favorite"].tap()
        app.buttons["photo.share"].tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitUntilExists(timeout: 5)
            || app.buttons["Copy"].exists || app.buttons["Скопировать"].exists)
        app.swipeDown()
        XCTAssertTrue(app.buttons["photo.actions"].waitUntilExists(timeout: 5))
        try app.open(XCTUnwrap(URL(string: "malysh://widget/diaper")))
        XCTAssertTrue(app.navigationBars["Сегодня"].waitUntilExists(timeout: 8))
        XCTAssertFalse(app.buttons["photo.actions"].exists)
        XCTAssertTrue(app.sheets["Подгузник"].buttons["Мокрый"].waitUntilExists(timeout: 5))
    }

    func testUndatedImportRequiresChoiceAndSkipDoesNotCreatePhoto() {
        let app = launch(["--photo-import-date-fixture", "--light-mode"])
        func startImport(from button: String) {
            app.buttons[button].tap()
            let source = app.buttons.matching(identifier: "photo.source.library").firstMatch
            XCTAssertTrue(source.waitUntilExists(timeout: 5))
            source.tap()
            XCTAssertTrue(app.navigationBars["Указать дату съёмки"].waitUntilExists(timeout: 5))
            XCTAssertTrue(app.datePickers["photo.import.date"].exists)
        }
        startImport(from: "photo.add")
        app.buttons["photo.import.skip"].tap()
        app.buttons["photo.gallery.open"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["photo.empty"].waitUntilExists(timeout: 5))
        startImport(from: "photo.gallery.add")
        app.buttons["photo.import.today"].tap()
        XCTAssertTrue(firstPhoto(app).waitUntilExists(timeout: 5))
        app.buttons["photo.gallery.close"].tap()
        let avatar = app.buttons["photo.gallery.open"]
        let saved = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value BEGINSWITH %@", "Главное фото от "), object: avatar
        )
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 8), .completed)
        avatar.tap()
        XCTAssertTrue(firstPhoto(app).waitUntilExists(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(identifier: "photo.date.group").count, 1)
        let today = Date()
        let label = firstPhoto(app).label
        let matchesToday = [Locale(identifier: "ru"), .current].contains { locale in
            let date = today.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale))
            let prefix = "Фотография, \(date)"
            guard let dateRange = label.range(of: prefix, options: .anchored) else { return false }
            let separator = label[dateRange.upperBound...].first
            return separator == "," || separator?.isWhitespace == true
        }
        XCTAssertTrue(matchesToday, label)
    }

    func testMultiSelectionShareCancelDeleteAndConfirmDelete() {
        let app = launch(["--photo-fixtures", "--photo-selection-fixture"])
        let newID = "00000000-0000-0000-0000-000000000002"
        let oldID = "00000000-0000-0000-0000-000000000001"
        app.buttons["photo.gallery.open"].tap()
        let select = app.buttons["photo.gallery.select"]
        XCTAssertTrue(select.waitUntilExists(timeout: 5))
        select.tap()
        let newestTile = app.buttons["photo.grid.\(newID)"]
        let olderTile = app.buttons["photo.grid.\(oldID)"]
        XCTAssertTrue(newestTile.waitUntilHittable(timeout: 5))
        newestTile.tap()
        olderTile.tap()
        XCTAssertTrue(newestTile.isSelected)
        XCTAssertTrue(olderTile.isSelected)
        let share = app.buttons["photo.selection.share"]
        XCTAssertTrue(share.waitUntilExists(timeout: 3))
        share.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitUntilExists(timeout: 5)
            || app.buttons["Copy"].exists || app.buttons["Скопировать"].exists)
        let sheet = app.otherElements["ActivityListView"]
        let handle = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        handle.press(forDuration: 0.1, thenDragTo: bottom)
        XCTAssertTrue(sheet.waitUntilGone(timeout: 5))
        let delete = app.buttons["photo.selection.delete"]
        XCTAssertTrue(delete.waitUntilHittable(timeout: 5))
        delete.tap()
        let cancelDelete = app.buttons["photo.selection.cancelDelete"].firstMatch
        XCTAssertTrue(cancelDelete.waitUntilExists(timeout: 3))
        cancelDelete.tap()
        XCTAssertTrue(newestTile.waitUntilExists(timeout: 3))
        XCTAssertTrue(olderTile.waitUntilExists(timeout: 3))
        XCTAssertTrue(newestTile.isSelected)
        XCTAssertTrue(olderTile.isSelected)
        delete.tap()
        let confirmDelete = app.buttons["photo.selection.confirmDelete"].firstMatch
        XCTAssertTrue(confirmDelete.waitUntilExists(timeout: 3))
        confirmDelete.tap()
        XCTAssertTrue(newestTile.waitUntilGone(timeout: 5))
        XCTAssertTrue(olderTile.waitUntilGone(timeout: 5))
        XCTAssertTrue(app.buttons["photo.grid.00000000-0000-0000-0000-000000000003"].isHittable)
    }

    func testWidgetRouteCancelsPendingPhotoImport() throws {
        let app = launch(["--photo-import-date-fixture", "--photo-import-date-batch-fixture"])
        app.buttons["photo.add"].tap()
        let source = app.buttons.matching(identifier: "photo.source.library").firstMatch
        XCTAssertTrue(source.waitUntilExists(timeout: 5))
        source.tap()
        let dateSheet = app.navigationBars["Указать дату съёмки"]
        XCTAssertTrue(dateSheet.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.datePickers["photo.import.date"].exists)

        let url = try XCTUnwrap(URL(string: "malysh://widget/today"))
        XCUIDevice.shared.system.open(url)
        XCTAssertTrue(dateSheet.waitUntilGone(timeout: 8))
        XCTAssertTrue(app.navigationBars["Сегодня"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.buttons["Сегодня"].isSelected)
        XCTAssertTrue(app.buttons["photo.add"].waitUntilEnabled(timeout: 5))

        // Give the canceled batch task time to reach the next item instead of
        // checking for a new date sheet only immediately after the first closes.
        let reopened = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true"),
            object: dateSheet
        )
        reopened.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [reopened], timeout: 2), .completed)
        XCTAssertFalse(dateSheet.exists)

        let avatar = app.buttons["photo.gallery.open"]
        XCTAssertEqual(avatar.value as? String, "Фотографий пока нет")
        avatar.tap()
        XCTAssertTrue(app.descendants(matching: .any)["photo.empty"].waitUntilExists(timeout: 5))
        XCTAssertFalse(firstPhoto(app).exists)
    }
}

import XCTest

@MainActor
final class ProfileUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(_ appearance: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-data"] + appearance
        app.launch()
        XCTAssertTrue(app.buttons["child.profile.open"].waitUntilExists(timeout: 10))
        return app
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0 ..< 6 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    private func replace(_ field: XCUIElement, with text: String) {
        field.tap()
        if let old = field.value as? String, old != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
    }

    func testPediatricianPDFPreviewSettingsAndShare() {
        let app = launch()
        app.buttons["action.diaper"].tap()
        let identifiedDiaper = app.buttons.matching(identifier: "diaper.wet").firstMatch
        let wetDiaper = identifiedDiaper.exists ? identifiedDiaper : app.buttons["Мокрый"].firstMatch
        XCTAssertTrue(wetDiaper.waitUntilExists(timeout: 5))
        wetDiaper.tap()

        app.tabBars.buttons["Малыш"].tap()
        let report = app.buttons["child.profile.report"]
        reveal(report, in: app)
        report.tap()

        let toolbar = app.navigationBars["Отчёт для педиатра"]
        let settings = toolbar.buttons["diary.pdf.settings"]
        let share = app.buttons["diary.pdf.share"]
        XCTAssertTrue(share.waitUntilExists(timeout: 10))

        settings.tap()
        let period = app.descendants(matching: .any).matching(identifier: "diary.pdf.period").firstMatch
        let format = app.descendants(matching: .any).matching(identifier: "diary.pdf.format").firstMatch
        XCTAssertTrue(format.waitUntilExists(timeout: 5))
        format.tap()
        let detailed = app.buttons["Подробный"].firstMatch
        XCTAssertTrue(detailed.waitUntilExists(timeout: 5))
        detailed.tap()
        let notes = app.switches["diary.pdf.notes"]
        XCTAssertTrue(notes.waitUntilExists(timeout: 5))
        XCTAssertEqual(notes.value as? String, "0")
        app.buttons["diary.pdf.settings.done"].tap()
        XCTAssertTrue(share.waitUntilExists(timeout: 10))

        share.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitUntilExists(timeout: 10)
            || app.buttons["Copy"].exists || app.buttons["Скопировать"].exists)
        let closeShare = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label IN %@",
            "header.closeButton",
            ["Close", "Закрыть"]
        )).firstMatch
        XCTAssertTrue(closeShare.waitUntilExists(timeout: 10), app.debugDescription)
        closeShare.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(settings.waitUntilHittable(timeout: 5))

        settings.tap()
        XCTAssertTrue(period.waitUntilExists(timeout: 5))
        XCTAssertTrue(notes.exists)
        period.tap()
        let threeDays = app.buttons["3 дня"].firstMatch
        XCTAssertTrue(threeDays.waitUntilExists(timeout: 5))
        threeDays.tap()
        app.buttons["diary.pdf.settings.done"].tap()
        XCTAssertTrue(share.waitUntilExists(timeout: 10))

        share.tap()
        let saveToFiles = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ OR (label BEGINSWITH[c] %@ AND label CONTAINS[c] %@)",
            "Save to Files",
            "Сохранить в",
            "Файл"
        )).firstMatch
        XCTAssertTrue(saveToFiles.waitUntilExists(timeout: 10), app.debugDescription)
        saveToFiles.tap()
        let save = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label IN %@",
            "DOCPicker.actionButton",
            ["Save", "Сохранить"]
        )).firstMatch
        if !save.waitUntilEnabled(timeout: 10) {
            let localStorage = app.descendants(matching: .any).matching(NSPredicate(
                format: "label IN %@",
                ["On My iPhone", "На iPhone", "На моём iPhone"]
            )).firstMatch
            XCTAssertTrue(localStorage.waitUntilExists(timeout: 10), app.debugDescription)
            localStorage.tap()
        }
        XCTAssertTrue(save.waitUntilEnabled(timeout: 10), app.debugDescription)
        save.tap()
        // A previous run can leave the exported PDF in the Files destination.
        let replaceLabels = NSPredicate(format: "label IN %@", ["Replace", "Заменить"])
        let replaceFile = app.buttons.matching(replaceLabels).firstMatch
        if replaceFile.waitUntilExists(timeout: 10) {
            replaceFile.tap()
        } else {
            let replaceAlert = app.alerts.buttons.matching(replaceLabels).firstMatch
            if replaceAlert.waitUntilExists(timeout: 5) {
                replaceAlert.tap()
            }
        }
        XCTAssertTrue(share.waitUntilHittable(timeout: 20), app.debugDescription)
    }

    func testMeasurementAddEditAndImmediateDelete() {
        let app = launch(["--dark-mode", "--large-text"])
        app.tabBars.buttons["Малыш"].tap()
        let addMeasurement = app.buttons["child.measurement.add"]
        reveal(addMeasurement, in: app)
        addMeasurement.tap()
        let type = app.buttons["Вес"].firstMatch
        XCTAssertTrue(type.waitUntilExists(timeout: 5))
        type.tap()
        let value = app.textFields["measurement.editor.value"]
        XCTAssertTrue(value.waitUntilExists(timeout: 5))
        value.tap()
        value.typeText("4200")
        app.buttons["measurement.editor.save"].tap()
        let weight = app.buttons["measurement.history.weight"]
        app.swipeDown()
        XCTAssertTrue(weight.isHittable)
        XCTAssertTrue(weight.label.contains("200"))
        weight.tap()
        XCTAssertTrue(app.navigationBars["Вес"].waitUntilExists(timeout: 5))
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "measurement.row.")).firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("200"))
        row.tap()
        XCTAssertTrue(value.waitUntilExists(timeout: 5))
        replace(value, with: "4300")
        app.buttons["measurement.editor.save"].tap()
        XCTAssertTrue(row.waitUntilExists(timeout: 5))
        XCTAssertTrue(row.label.contains("300"))
        row.tap()
        let delete = app.buttons["measurement.editor.delete"]
        reveal(delete, in: app)
        delete.tap()
        XCTAssertTrue(row.waitUntilGone(timeout: 5))
        XCTAssertTrue(app.staticTexts["Пока нет измерений"].exists)

        let addFromHistory = app.navigationBars["Вес"].buttons["measurement.add"]
        XCTAssertTrue(addFromHistory.isHittable)
        addFromHistory.tap()
        XCTAssertTrue(app.navigationBars["Новое измерение"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["measurement.editor.unit"].exists)
    }

    func testProfileTabAndPrivateParentSettings() {
        let app = launch()
        let tabs = app.tabBars.buttons
        XCTAssertEqual(tabs.count, 4)
        for title in ["История", "Статистика", "Малыш", "Сегодня"] {
            tabs[title].tap()
            XCTAssertTrue(app.navigationBars[title].waitUntilExists(timeout: 5))
        }
        app.buttons["child.profile.open"].tap()
        XCTAssertTrue(tabs["Малыш"].isSelected)
        app.navigationBars["Малыш"].buttons["child.profile.edit"].tap()
        XCTAssertTrue(app.navigationBars["Изменить профиль"].waitUntilExists(timeout: 5))
        XCTAssertTrue(tabs["Малыш"].exists)
        tabs["Сегодня"].tap()
        app.buttons["settings.open"].tap()
        let settings = app.navigationBars["Настройки"]
        XCTAssertTrue(settings.waitUntilExists(timeout: 5))

        let importDiary = app.buttons["diary.import"]
        reveal(importDiary, in: app)
        importDiary.tap()
        let cancelImport = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label IN %@",
            "DOCPicker.cancelButton",
            ["Cancel", "Close", "Отменить", "Отмена", "Закрыть"]
        )).firstMatch
        XCTAssertTrue(cancelImport.waitUntilHittable(timeout: 25), app.debugDescription)
        cancelImport.tap()
        XCTAssertTrue(importDiary.waitUntilHittable(timeout: 5))
        XCTAssertTrue(importDiary.isEnabled)
        XCTAssertTrue(app.buttons["diary.export"].isEnabled)
        XCTAssertTrue(settings.exists)

        XCTAssertFalse(app.buttons["settings.child.open"].exists)
        XCTAssertFalse(app.textFields["baby-name"].exists)
        // A local diary without iCloud keeps only the owner's profile row;
        // the family/invite section stays hidden until iCloud is requested.
        XCTAssertFalse(app.buttons["invite-family"].exists)
        let parent = app.buttons["family.member.owner"]
        reveal(parent, in: app)
        parent.tap()
        let name = app.textFields["family.profile.name"]
        XCTAssertTrue(name.waitUntilExists(timeout: 5))
        name.tap()
        name.typeText("Nikita")
        let role = app.descendants(matching: .any).matching(identifier: "family.profile.role").firstMatch
        role.tap()
        app.buttons["Папа"].firstMatch.tap()
        app.buttons["family.profile.save"].tap()
        XCTAssertTrue(parent.waitUntilExists(timeout: 5))
        XCTAssertTrue(parent.label.contains("Nikita"))
        XCTAssertTrue(parent.label.contains("Папа"))
        // Requesting iCloud replaces the profile row with the full family section.
        enableCloudSync(app)
        // The Form instantiates rows lazily, so scroll back up to the section
        // that appears above the toggle.
        let familyStatus = app.descendants(matching: .any).matching(identifier: "family.status").firstMatch
        for _ in 0 ..< 6 where !familyStatus.exists {
            app.swipeDown()
        }
        XCTAssertTrue(familyStatus.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.buttons["invite-family"].waitUntilExists(timeout: 5))
        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        XCTAssertTrue(app.buttons["settings.open"].waitUntilExists(timeout: 10))
        app.buttons["settings.open"].tap()
        // The saved name and role persist across relaunch in local mode.
        XCTAssertFalse(app.buttons["invite-family"].exists)
        XCTAssertTrue(parent.waitUntilExists(timeout: 5))
        XCTAssertTrue(parent.label.contains("Nikita"))
        XCTAssertTrue(parent.label.contains("Папа"))
    }

    private func enableCloudSync(_ app: XCUIApplication) {
        let toggle = app.switches["cloud-toggle"]
        reveal(toggle, in: app)
        let control = toggle.switches.firstMatch
        if control.exists {
            control.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        reveal(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "1")
    }

    func testBirthMeasurementRequiresBirthdayAndCanBeEditedInHistory() {
        let app = launch()
        app.tabBars.buttons["Малыш"].tap()
        app.buttons["child.profile.edit"].tap()
        let birthWeight = app.textFields["child.editor.birth.weight"]
        reveal(birthWeight, in: app)
        birthWeight.tap()
        birthWeight.typeText("3200")
        app.buttons["child.editor.save"].tap()
        let error = app.alerts["Не удалось изменить профиль"]
        XCTAssertTrue(error.staticTexts.containing(NSPredicate(
            format: "label BEGINSWITH %@",
            "Укажите дату рождения"
        ))
        .firstMatch.waitUntilExists(timeout: 5))
        error.buttons["Понятно"].tap()
        let setBirthDate = app.buttons["child.editor.setBirthDate"]
        XCTAssertTrue(setBirthDate.exists)
        setBirthDate.tap()
        app.buttons["child.editor.save"].tap()
        XCTAssertTrue(app.navigationBars["Малыш"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["child.profile.age"].exists)
        app.buttons["child.profile.edit"].tap()
        XCTAssertTrue(app.navigationBars["Изменить профиль"].waitUntilExists(timeout: 5))
        XCTAssertFalse(birthWeight.exists)
        app.navigationBars["Изменить профиль"].buttons.firstMatch.tap()
        let weight = app.buttons["measurement.history.weight"]
        reveal(weight, in: app)
        weight.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "measurement.row.")).firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("200"))
        row.tap()
        replace(app.textFields["measurement.editor.value"], with: "3300")
        app.buttons["measurement.editor.save"].tap()
        XCTAssertTrue(row.waitUntilExists(timeout: 5))
        XCTAssertTrue(row.label.contains("300"))
    }

    func testOptionalBirthTimePersistsAcrossLaunchAndCanBeRemoved() {
        let app = launch()
        app.tabBars.buttons["Малыш"].tap()
        let edit = app.buttons["child.profile.edit"]
        edit.tap()
        let addTime = app.buttons["child.editor.setBirthTime"]
        let removeTime = app.buttons["child.editor.removeBirthTime"]
        let save = app.buttons["child.editor.save"]
        XCTAssertFalse(addTime.exists)
        app.buttons["child.editor.setBirthDate"].tap()
        XCTAssertTrue(addTime.exists)
        XCTAssertFalse(removeTime.exists)
        addTime.tap()
        XCTAssertTrue(removeTime.exists)
        save.tap()
        XCTAssertTrue(edit.waitUntilExists(timeout: 5))
        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        app.tabBars.buttons["Малыш"].tap()
        XCTAssertTrue(edit.waitUntilExists(timeout: 5))
        edit.tap()
        XCTAssertTrue(removeTime.waitUntilExists(timeout: 5))
        removeTime.tap()
        save.tap()
        XCTAssertTrue(edit.waitUntilExists(timeout: 5))
        edit.tap()
        XCTAssertTrue(addTime.waitUntilExists(timeout: 5))
        XCTAssertFalse(removeTime.exists)
    }

    func testHoldingGuideFuturePoseDetailsDebugPoseAndSafety() {
        let app = launch()
        app.buttons["child.profile.open"].tap()
        XCTAssertTrue(app.navigationBars["Малыш"].waitUntilExists(timeout: 5))
        app.buttons["child.profile.edit"].tap()
        app.buttons["child.editor.setBirthDate"].tap()
        app.buttons["child.editor.save"].tap()
        XCTAssertTrue(app.navigationBars["Малыш"].waitUntilExists(timeout: 5))

        let guide = app.buttons["child.profile.holdingGuide"]
        reveal(guide, in: app)
        guide.tap()
        XCTAssertTrue(app.navigationBars["Справочник"].waitUntilExists(timeout: 5))
        XCTAssertFalse(app.staticTexts["holdingGuide.draft"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(
            format: "label CONTAINS[c] %@",
            "Черновик для проверки врачом"
        )).firstMatch.exists)

        let safety = app.buttons["holdingGuide.generalSafety"]
        XCTAssertTrue(safety.waitUntilHittable(timeout: 5))
        safety.tap()
        XCTAssertTrue(app.navigationBars["Безопасность"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Лицо всегда на виду"].exists)
        backToCatalog(app)

        let sixth = app.buttons["holdingGuide.pose.chest-to-chest-bent-legs"]
        revealMore(sixth, in: app)
        sixth.tap()
        XCTAssertTrue(app.navigationBars["Животом к груди с согнутыми ногами"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["holdingGuide.image"].exists)
        let source = app.descendants(matching: .any)["holdingGuide.source.uw-activities-at-home"]
        revealMore(source, in: app)
        XCTAssertTrue(source.isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["holdingGuide.disclaimer"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(
            format: "label CONTAINS[c] %@",
            "Черновик для проверки врачом"
        )).firstMatch.exists)
        backToCatalog(app)

        let futurePose = app.buttons["holdingGuide.pose.hip"]
        revealMore(futurePose, in: app)
        XCTAssertTrue(app.staticTexts["На будущее"].exists)
        futurePose.tap()
        XCTAssertTrue(app.navigationBars["На бедре"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Ориентир — около 9 месяцев"].exists)
        backToCatalog(app)
    }

    private func backToCatalog(_ app: XCUIApplication) {
        let back = app.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.waitUntilHittable(timeout: 5), app.debugDescription)
        back.tap()
        XCTAssertTrue(app.navigationBars["Справочник"].waitUntilExists(timeout: 5))
    }

    private func revealMore(_ element: XCUIElement, in app: XCUIApplication, swipes: Int = 14) {
        for _ in 0 ..< swipes where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }
}

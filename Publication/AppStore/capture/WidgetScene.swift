
    func testStorefrontWidget() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing", "--reset-data", "--widget-testing", "--storefront-fixture", "--light-mode",
            "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
        ]
        app.launch()
        XCTAssertTrue(app.buttons["action.feed"].waitForExistence(timeout: 10))
        let springboard = home()
        XCUIDevice.shared.press(.home)
        let sleep = try installWidget(.smallSleep, in: springboard)
        waitForWidget("widget.sleep.start", label: "Начать сон", in: sleep)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "11-home-widget"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

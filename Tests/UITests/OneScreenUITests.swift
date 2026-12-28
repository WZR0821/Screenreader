import XCTest

/// 3.0.0: Both the split 翻译 page and the 设置 page fit cleanly on one screen
/// above the tab bar without outer scrolling, while very short screens fall back
/// to scrolling on 设置.
final class OneScreenUITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor private func launch(_ extra: [String] = []) {
        continueAfterFailure = false
        app = XCUIApplication(); app.launchArguments = ["--ui-test"] + extra; app.launch()
        XCTAssertTrue(app.tabBars.buttons["设置"].waitForExistence(timeout: 10))
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor private func assertTranslationFitsAboveTabBar(_ name: String) {
        let tabBarTop = app.tabBars.firstMatch.frame.minY
        for id in ["choosePhoto", "takePhoto", "recentTranslationsButton", "translateButton"] {
            let btn = app.buttons[id].firstMatch
            XCTAssertTrue(btn.waitForExistence(timeout: 5), "\(name): missing \(id)")
            XCTAssertTrue(btn.isHittable, "\(name): \(id) not hittable")
            XCTAssertLessThanOrEqual(btn.frame.maxY, tabBarTop + 1.5, "\(name): \(id) clipped by tab bar")
        }
    }

    @MainActor private func assertSettingsFitsAboveTabBar(_ name: String) {
        let tabBarTop = app.tabBars.firstMatch.frame.minY
        for id in [
            "fullScreenShortcutLink", "basicSettingsLink", "languagesSettingsLink",
            "displaySettingsLink", "apiSettingsLink", "promptSettingsLink",
            "dataSettingsLink", "dictionarySettingsLink", "usageGuideLink"
        ] {
            let row = app.buttons[id].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "\(name): missing \(id)")
            XCTAssertLessThanOrEqual(row.frame.maxY, tabBarTop + 1.5, "\(name): \(id) clipped by tab bar")
        }
        let version = app.staticTexts["appVersionLabel"].firstMatch
        XCTAssertTrue(version.waitForExistence(timeout: 5), "\(name): missing version")
        XCTAssertLessThanOrEqual(version.frame.maxY, tabBarTop + 1.5, "\(name): version clipped by tab bar")
    }

    @MainActor func testBothMainScreensFillOneScreen() {
        launch(["--fixture-history"])
        assertTranslationFitsAboveTabBar("翻译浅色")
        attach("3.0-home-translation")
        app.selectTab("设置")
        assertSettingsFitsAboveTabBar("设置浅色")
        attach("3.0-home-settings")
    }

    @MainActor func testBothMainScreensInDarkAppearance() {
        launch(["--fixture-history", "--fixture-dark"])
        assertTranslationFitsAboveTabBar("翻译深色")
        attach("3.0-home-translation-dark")
        app.selectTab("设置")
        assertSettingsFitsAboveTabBar("设置深色")
        attach("3.0-home-settings-dark")
    }

    @MainActor func testTheMainScreensAreAsTheyWereAfterAVisitElsewhere() {
        launch(["--fixture-history"])
        let translateBtn = app.buttons["translateButton"].firstMatch
        XCTAssertTrue(translateBtn.waitForExistence(timeout: 5))
        let initialY = translateBtn.frame.minY

        app.selectTab("设置")
        let version = app.staticTexts["appVersionLabel"].firstMatch
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        let settingsVersionY = version.frame.minY
        app.buttons["basicSettingsLink"].firstMatch.tap()
        XCTAssertTrue(app.waitForPage("翻译偏好", timeout: 5))
        app.goBack()
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        XCTAssertEqual(version.frame.minY, settingsVersionY, accuracy: 1.5)

        app.selectTab("翻译")
        XCTAssertTrue(translateBtn.waitForExistence(timeout: 5))
        XCTAssertEqual(translateBtn.frame.minY, initialY, accuracy: 1.5)
    }

    @MainActor func testAScreenTooShortScrollsSettingsInstead() {
        launch(["--fixture-history", "--fixture-shorter=150"])
        app.selectTab("设置")
        let version = app.staticTexts["appVersionLabel"].firstMatch
        XCTAssertTrue(app.buttons["basicSettingsLink"].waitForExistence(timeout: 5))
        attach("3.0-home-settings-too-short")
        for _ in 0..<5 where !(version.exists && version.isHittable) { app.swipeUp() }
        XCTAssertTrue(version.isHittable)
    }
}

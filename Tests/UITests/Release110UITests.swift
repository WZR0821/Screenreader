import XCTest

final class Release110UITests: XCTestCase {
    @MainActor func testCameraPasteHiddenPromptCreditAndLanguagePacks() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-test"]; app.launch()
        XCTAssertTrue(app.buttons["takePhoto"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["choosePhoto"].exists)
        XCTAssertTrue(app.buttons["recentTranslationsButton"].exists)
        XCTAssertFalse(app.buttons["chooseFile"].exists)
        let home = XCTAttachment(screenshot: app.screenshot()); home.name = "1.2.0-home"; home.lifetime = .keepAlways; add(home)
        app.buttons["takePhoto"].tap()
        XCTAssertTrue(app.staticTexts["errorBanner"].waitForExistence(timeout: 3))
        app.tabBars.buttons["设置"].tap()
        app.revealForNavigation(app.staticTexts["developerCredit"])
        XCTAssertEqual(app.staticTexts["developerCredit"].label, "Jerry Wong")
        // The test bundle is built with the app's MARKETING_VERSION (Scripts/generate_project.py).
        let version = Bundle(for: Release110UITests.self).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        XCTAssertNotNil(version)
        XCTAssertTrue(app.staticTexts["appVersionLabel"].label.contains(version ?? "missing"))
        let settings = XCTAttachment(screenshot: app.screenshot()); settings.name = "1.2.0-settings"; settings.lifetime = .keepAlways; add(settings)
        app.revealForNavigation(app.buttons["promptSettingsLink"]); app.buttons["promptSettingsLink"].tap()
        app.swipeUp()
        XCTAssertFalse(app.buttons["promptPreview"].exists)
        XCTAssertFalse(app.staticTexts["预览模型指令（英文）"].exists)
        app.goBack()
        app.revealForNavigation(app.buttons["basicSettingsLink"]); app.buttons["basicSettingsLink"].tap()
        // 2.3 moved the 操作按钮 switches up this page: 本机语言包 may be below the fold.
        app.revealForNavigation(app.buttons["languagePacksLink"]); app.buttons["languagePacksLink"].tap()
        XCTAssertTrue(app.staticTexts["languagePackStatus"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["languagePackStatus"].label.contains("请在 iPhone 真机检查"))
        XCTAssertTrue(app.buttons["languagePackTargetPicker"].label.contains("中文"))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "1.1.0-language-packs"; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor func testCopyClearAndRetranslateFlow() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-test"]; app.launch()
        let editor = app.textViews["sourceEditor"]
        editor.tap(); editor.typeText("Hello"); app.dismissKeyboard()
        let input = XCTAttachment(screenshot: app.screenshot()); input.name = "1.2.1-输入与操作"
        input.lifetime = .keepAlways; add(input)
        app.buttons["translateButton"].tap()
        app.openExpandedTranslationReader(timeout: 15)
        XCTAssertTrue(app.buttons["copyTranslation"].waitForExistence(timeout: 10))
        app.buttons["copyTranslation"].tap()
        XCTAssertEqual(app.buttons["copyTranslation"].value as? String, "已复制")
        app.buttons["editTranslationSource"].tap()
        let clear = app.buttons["clearInput"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertFalse(clear.waitForExistence(timeout: 1.5))
    }

    @MainActor func testVerticalReviewShowsOriginalCropAndAppliesConfirmedText() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-test", "--fixture-image", "--fixture-vertical"]; app.launch()
        let menu = app.buttons["attachedImageMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let reviewAction = app.buttons["核对文字"].firstMatch
        XCTAssertTrue(reviewAction.waitForExistence(timeout: 5))
        reviewAction.tap()
        XCTAssertTrue(app.navigationBars["复核不确定文字"].waitForExistence(timeout: 20))
        let first = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewText-'")).firstMatch
        // Multiline TextField is represented as a TextView on some iOS releases.
        XCTAssertTrue(first.exists || app.textViews.matching(NSPredicate(format: "identifier BEGINSWITH 'reviewText-'")).firstMatch.exists)
        let toggles = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'confirmReview-'")).firstMatch
        toggles.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(toggles.value as? String, "1")
        XCTAssertTrue(app.buttons["applyOCRReview"].isEnabled)
        let review = XCTAttachment(screenshot: app.screenshot()); review.name = "1.1.0-ocr-review"; review.lifetime = .keepAlways; add(review)
        app.buttons["applyOCRReview"].tap()
        XCTAssertTrue(app.textViews["sourceEditor"].waitForExistence(timeout: 5))
        XCTAssertTrue((app.textViews["sourceEditor"].value as? String ?? "").contains("日本語"))
    }
}

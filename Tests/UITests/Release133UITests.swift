import XCTest

/// 1.3.3: a screenshot translation opens as text. 原图直译 is a setting in
/// 基本设置, off by default. Since 1.5.0 a quick result keeps the pieces'
/// positions (numbered lines), so turning the setting on shows 原图直译 for
/// it at once; only a reply that ignored the numbers is translated again.
final class Release133UITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor private func translateQuickScreenshot(_ extra: [String] = []) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-test", "--fixture-image", "--fixture-layout", "--fixture-reader-collapsed"] + extra
        app.launch()
        app.segmentedControls["translationModePicker"].buttons["快速"].tap()
        app.revealForNavigation(app.buttons["translateButton"]); app.buttons["translateButton"].tap()
        XCTAssertTrue(app.buttons["copyTranslation"].waitForExistence(timeout: 40))
        XCTAssertTrue(app.staticTexts["translationResult"].exists)
        XCTAssertFalse(app.segmentedControls["translationPresentationPicker"].exists)
        XCTAssertFalse(app.buttons["imageTranslationBlock-1-0"].exists)
    }

    @MainActor private func turnOnImageOverlay() {
        app.tabBars.buttons["设置"].tap(); app.buttons["basicSettingsLink"].tap()
        let toggle = app.switches["imageOverlayToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        app.revealForNavigation(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.tabBars.buttons["翻译"].tap()
    }

    @MainActor func testQuickScreenshotOpensAsTextUntilImageOverlayIsTurnedOn() {
        translateQuickScreenshot()
        XCTAssertEqual(app.staticTexts["translationResult"].label, "早餐菜单")
        attach("1.5.0-快速截图直出文字")
        turnOnImageOverlay()
        // The same result already has the positions: no second request.
        let picker = app.segmentedControls["translationPresentationPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.buttons["原图直译"].isSelected)
        XCTAssertEqual(app.buttons["imageTranslationBlock-1-0"].label, "早餐菜单")
        attach("1.5.0-开启后原图直译")
        app.buttons["editTranslationSource"].tap()
        let translate = app.buttons["translateButton"]
        XCTAssertTrue(translate.waitForExistence(timeout: 5))
        XCTAssertTrue(translate.label.contains("查看译文"), translate.label)
    }

    @MainActor func testAReplyWithoutNumbersIsTranslatedAgainForImageOverlay() {
        translateQuickScreenshot(["--fixture-plain-reply"])
        attach("1.5.0-未按编号回复的文字结果")
        turnOnImageOverlay()
        XCTAssertFalse(app.segmentedControls["translationPresentationPicker"].exists,
                       "A reply that ignored the numbers has nothing to place on the image")
        // That result has no positions, but the on-screen OCR does: the main
        // button translates the same screenshot again instead of reopening it.
        app.buttons["editTranslationSource"].tap()
        let translate = app.buttons["translateButton"]
        XCTAssertTrue(translate.waitForExistence(timeout: 5))
        app.revealForNavigation(translate)
        XCTAssertFalse(translate.label.contains("查看译文"), translate.label)
        XCTAssertTrue(translate.label.contains("翻译"), translate.label)
        attach("1.5.0-开关打开后主按钮")
    }
}

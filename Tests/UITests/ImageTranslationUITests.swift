import XCTest

/// 3.0.0: 识图 lives inline inside the 翻译 page; dragging the orange line reveals the original picture.
final class ImageTranslationUITests: XCTestCase {
    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test", "--fixture-image", "--fixture-reader-collapsed"]
            + (extra.contains("--fixture-long") ? [] : ["--fixture-layout"]) + extra
        app.launch()
        if extra.contains("--fixture-vertical") {
            let menu = app.buttons["attachedImageMenu"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
            menu.tap()
            let dirMenu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '文字方向'")).firstMatch
            XCTAssertTrue(dirMenu.waitForExistence(timeout: 5))
            dirMenu.tap()
            let vert = app.buttons["竖排日语"].firstMatch
            XCTAssertTrue(vert.waitForExistence(timeout: 5))
            vert.tap()
        }
        app.switchTranslationMode("image")
        XCTAssertTrue(app.buttons["imageTranslationBlock-1-0"].waitForExistence(timeout: 45))
        return app
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name
        attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor func testImagePageShowsTranslationOriginalReadingAndReview() {
        let app = launch()
        XCTAssertEqual(app.buttons["imageTranslationBlock-1-0"].label, "早餐菜单")
        XCTAssertTrue(app.scrollViews["imageTranslationZoom"].exists)
        XCTAssertTrue(app.scrollViews["imageTranslationZoom"].buttons["1"].exists)
        XCTAssertTrue(app.scrollViews["imageTranslationZoom"].buttons["450 日元"].exists)
        capture(app, "2.0-识图页")

        // Drag orange split knob down to reveal the original image cleanly, then drag back up.
        let knob = app.buttons["imageSplitKnob"].firstMatch
        XCTAssertTrue(knob.waitForExistence(timeout: 5))
        knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        capture(app, "2.0-识图拖线露原图")
        knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.14)))

        app.buttons["imageModuleRead"].tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["translationResult"].label, "早餐菜单")
        XCTAssertTrue(app.staticTexts["数量"].exists)
        XCTAssertTrue(app.staticTexts["1"].exists)
        XCTAssertTrue(app.staticTexts["450 日元"].exists)
        XCTAssertFalse(app.segmentedControls["translationPresentationPicker"].exists, "the page itself shows the picture")
        capture(app, "2.0-识图阅读")
        app.navigationBars["阅读"].buttons["完成"].tap()

        app.buttons["imageTranslationBlock-1-0"].tap()
        XCTAssertTrue(app.navigationBars["核对译文"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["translationReviewCrop"].waitForExistence(timeout: 5))
        capture(app, "2.0-识图点按核对")
        app.buttons["closeTranslationReview"].tap()

        // Switch smoothly back to AI mode.
        app.switchTranslationMode("ai")
        XCTAssertTrue(app.textViews["sourceEditor"].waitForExistence(timeout: 5))
    }

    @MainActor func testLongTranslationOpensInFullFromTheTile() {
        let app = launch(["--fixture-long"])
        let tile = app.buttons["imageTranslationBlock-1-0"]
        let expected = tile.label
        capture(app, "2.0-识图长译文")
        tile.tap()
        let full = app.staticTexts["expandedImageTranslation"]
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        XCTAssertEqual(full.label, expected)
    }

    @MainActor func testTableCellsStaySeparateAndZoomKeepsReview() {
        let app = launch(["--fixture-review-table"])
        // 3.0.0 (54): every cell is a text of its own. 4 is Coffee, 6 its price.
        XCTAssertTrue(app.buttons["imageTranslationBlock-4-0"].exists)
        XCTAssertTrue(app.buttons["imageTranslationBlock-6-0"].exists)
        capture(app, "2.0-识图表格")
        let zoom = app.scrollViews["imageTranslationZoom"]
        zoom.pinch(withScale: 2, velocity: 1)
        zoom.doubleTap()
        let cell = zoom.buttons["imageTranslationBlock-6-0"]
        let text = cell.label
        cell.tap()
        XCTAssertTrue(app.navigationBars["核对译文"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["expandedImageTranslation"].label, text)
    }

    @MainActor func testDarkLargeTextKeepsThePageControlsReachable() {
        let app = launch(["--fixture-dark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let read = app.buttons["imageModuleRead"]
        let lookup = app.buttons["imageModuleLookUp"]
        let translate = app.buttons["imageModuleRetranslate"]
        let share = app.buttons["imageModuleShare"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["cancelImageModule"].waitForNonExistence(timeout: 5))
        for button in [read, lookup, translate, share] { XCTAssertTrue(button.isHittable) }
        capture(app, "2.0-识图深色大字号")
        read.tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 8))
    }

    @MainActor func testJapaneseMenuKeepsQuantityAndBothDrinkPricesInReading() {
        let app = launch(["--fixture-japanese"])
        let zoom = app.scrollViews["imageTranslationZoom"]
        for value in ["数量", "1", "450日元（含税）", "400日元（含税）"] {
            XCTAssertTrue(zoom.buttons[value].exists, value)
        }
        capture(app, "日文菜单识图数量")
        app.buttons["imageModuleRead"].tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 5))
        for value in ["数量", "1", "450日元（含税）", "400日元（含税）"] {
            XCTAssertTrue(app.staticTexts[value].exists, value)
        }
        capture(app, "日文菜单阅读数量")
    }

    @MainActor private func checkBottom(dark: Bool, large: Bool) {
        let app = launch((dark ? ["--fixture-dark"] : []) +
            (large ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : []))
        let zoom = app.scrollViews["imageTranslationZoom"]
        let bar = app.otherElements["imageGlassToolbar"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let last = zoom.buttons["加入购物车"]
        let start = zoom.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.65))
        start.press(forDuration: 0.12, thenDragTo: zoom.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.08)))
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        let label = (dark ? "深色" : "浅色") + (large ? "AX5" : "标准")
        capture(app, "默认缩放到底-" + label)
        XCTAssertGreaterThan(last.frame.height, 0)
        XCTAssertGreaterThanOrEqual(last.frame.minY, zoom.frame.minY)
        XCTAssertLessThanOrEqual(last.frame.maxY, bar.frame.minY)
        XCTAssertTrue(last.isHittable)
        last.tap()
        XCTAssertTrue(app.navigationBars["核对译文"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["expandedImageTranslation"].label, "加入购物车")
        capture(app, "末行核对-" + label)
    }

    @MainActor func testBottomLight() { checkBottom(dark: false, large: false) }
    @MainActor func testBottomDark() { checkBottom(dark: true, large: false) }
    @MainActor func testBottomLightAX5() { checkBottom(dark: false, large: true) }
    @MainActor func testBottomDarkAX5() { checkBottom(dark: true, large: true) }

    @MainActor func testVerticalJapaneseRetainsRightToLeftColumns() {
        let app = launch(["--fixture-vertical"])
        let first = app.buttons["imageTranslationBlock-1-0"], second = app.buttons["imageTranslationBlock-2-0"]
        XCTAssertTrue(first.label.contains("竖排")); XCTAssertGreaterThan(first.frame.minX, second.frame.minX)
        XCTAssertGreaterThan(first.frame.height, first.frame.width * 3)
        capture(app, "2.0-识图竖排")
    }
}

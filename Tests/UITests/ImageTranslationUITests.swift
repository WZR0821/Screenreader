import XCTest

/// 2.0: 识图 is a part of its own. A picture opens on a full-screen page with
/// the translation over the original text.
final class ImageTranslationUITests: XCTestCase {
    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test", "--fixture-image", "--fixture-reader-collapsed"]
            + (extra.contains("--fixture-long") ? [] : ["--fixture-layout"]) + extra
        app.launch()
        if extra.contains("--fixture-vertical") {
            app.segmentedControls["translationModePicker"].buttons["AI"].tap()
            app.revealForNavigation(app.segmentedControls["textDirectionPicker"])
            app.segmentedControls["textDirectionPicker"].buttons["竖排日语"].tap()
        }
        app.segmentedControls["translationModePicker"].buttons["识图"].tap()
        let open = app.buttons["openCurrentImage"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(app.navigationBars["识图"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["imageTranslationBlock-1-0"].waitForExistence(timeout: 40))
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
        capture(app, "2.0-识图页")
        let toggle = app.buttons["imageModuleOriginalToggle"]
        toggle.tap()
        XCTAssertFalse(app.buttons["imageTranslationBlock-1-0"].exists)
        capture(app, "2.0-识图原图")
        toggle.tap()
        XCTAssertTrue(app.buttons["imageTranslationBlock-1-0"].waitForExistence(timeout: 3))
        app.buttons["imageModuleRead"].tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["translationResult"].label, "早餐菜单")
        XCTAssertFalse(app.segmentedControls["translationPresentationPicker"].exists, "the page itself shows the picture")
        capture(app, "2.0-识图阅读")
        app.navigationBars["阅读"].buttons["完成"].tap()
        app.buttons["imageTranslationBlock-1-0"].tap()
        XCTAssertTrue(app.navigationBars["核对译文"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["translationReviewCrop"].waitForExistence(timeout: 5))
        capture(app, "2.0-识图点按核对")
        app.buttons["closeTranslationReview"].tap()
        app.buttons["closeImageModule"].tap()
        XCTAssertTrue(app.buttons["reopenImageModule"].waitForExistence(timeout: 5) || app.buttons["openCurrentImage"].exists)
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
        XCTAssertTrue(app.buttons["imageTranslationBlock-2-0"].exists)
        XCTAssertTrue(app.buttons["imageTranslationBlock-2-2"].exists)
        capture(app, "2.0-识图表格")
        let zoom = app.scrollViews["imageTranslationZoom"]
        zoom.pinch(withScale: 2, velocity: 1)
        zoom.doubleTap()
        let cell = zoom.buttons["imageTranslationBlock-2-2"]
        let text = cell.label
        cell.tap()
        XCTAssertTrue(app.navigationBars["核对译文"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["expandedImageTranslation"].label, text)
    }

    @MainActor func testDarkLargeTextKeepsThePageControlsReachable() {
        let app = launch(["--fixture-dark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        capture(app, "2.0-识图深色大字号")
        XCTAssertTrue(app.buttons["imageModuleRead"].isHittable)
        XCTAssertTrue(app.buttons["closeImageModule"].isHittable)
    }

    @MainActor func testVerticalJapaneseRetainsRightToLeftColumns() {
        let app = launch(["--fixture-vertical"])
        let first = app.buttons["imageTranslationBlock-1-0"], second = app.buttons["imageTranslationBlock-2-0"]
        XCTAssertTrue(first.label.contains("竖排")); XCTAssertGreaterThan(first.frame.minX, second.frame.minX)
        XCTAssertGreaterThan(first.frame.height, first.frame.width * 3)
        capture(app, "2.0-识图竖排")
    }
}

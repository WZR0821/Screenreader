import XCTest

@MainActor
final class StepOneHandoffUITests: XCTestCase {
    private func launch(_ flags: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test", "--fixture-handoff", "--fixture-image-system"] + flags
        app.launch()
        return app
    }

    private func newImage(_ app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
    }

    func testPendingScreenshotWaitsForExplicitDiscard() {
        let app = launch(["--fixture-popup", "--fixture-popup-block"])
        let review = app.buttons["reviewTranslationBlock-1"]
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        review.tap()
        let draft = app.descendants(matching: .any).matching(identifier: "translationReviewSource-0").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 8))
        draft.tap()
        draft.typeText("draft")
        newImage(app)
        XCTAssertTrue(app.staticTexts["pendingImageEditor"].waitForExistence(timeout: 10))
        XCTAssertTrue((draft.value as? String)?.contains("draft") == true)
        app.buttons["closeTranslationReview"].tap()
        app.buttons["继续编辑"].tap()
        XCTAssertTrue((draft.value as? String)?.contains("draft") == true)
        app.buttons["closeTranslationReview"].tap()
        app.buttons["放弃修改"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["imageGlassToolbar"].firstMatch.waitForExistence(timeout: 45))
    }

    func testDictionaryThenNestedReaderYieldsToNextImage() {
        let app = launch(["--fixture-dictionary-home"])
        XCTAssertTrue(app.tabBars.buttons["词典"].waitForExistence(timeout: 15))
        newImage(app)
        let read = app.buttons["imageModuleRead"]
        XCTAssertTrue(read.waitForExistence(timeout: 45))
        read.tap()
        XCTAssertTrue(app.navigationBars["阅读"].waitForExistence(timeout: 8))
        newImage(app)
        XCTAssertTrue(app.descendants(matching: .any)["imageGlassToolbar"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.navigationBars["阅读"].exists)
        XCTAssertTrue(read.waitForExistence(timeout: 45))
    }
}

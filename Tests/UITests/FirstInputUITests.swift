import XCTest
@MainActor
final class FirstInputUITests: XCTestCase {
    func testFirstTypeSwipeDoneAndReopen() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test"]
        app.launch()
        let editor = app.textViews["sourceEditor"].firstMatch
        let done = app.buttons["finishEditingButton"].firstMatch
        let keys = app.keyboards.firstMatch
        guard editor.waitForExistence(timeout: 12) else { return XCTFail("missing sourceEditor") }
        func sample(_ name: String) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.65))
            let a = XCTAttachment(screenshot: app.screenshot())
            a.name = name
            a.lifetime = .keepAlways
            add(a)
        }
        sample("00-cold")
        editor.tap()
        XCTAssertTrue(keys.waitForExistence(timeout: 4))
        sample("01-focus")
        editor.typeText("n")
        sample("02-first")
        editor.typeText("i")
        sample("03-second")
        editor.swipeDown()
        sample("04-drag")
        XCTAssertFalse(keys.exists, "Dragging down at top should dismiss the keyboard")
        func refocus() {
            if !keys.exists {
                editor.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.62)).tap()
                XCTAssertTrue(keys.waitForExistence(timeout: 4))
            }
        }
        refocus()
        if keys.exists && done.exists && done.isHittable { done.tap() }
        sample("05-done")
        XCTAssertFalse(keys.exists)
        XCTAssertFalse(done.exists)
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.62)).tap()
        XCTAssertTrue(keys.waitForExistence(timeout: 4))
        editor.typeText("你好")
        sample("06-more")
        if keys.exists {
            let outside = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: app.frame.width * 0.50, dy: (editor.frame.maxY + 95 + keys.frame.minY - 65) / 2))
            outside.tap()
            sample("06a-targetBlank")
            XCTAssertFalse(keys.exists, "Tap on empty target pane")
        }
        refocus()
        if keys.exists && done.exists && done.isHittable {
            let center = done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            center.withOffset(CGVector(dx: 22, dy: 0)).tap()
            sample("06b-doneRight")
            XCTAssertFalse(keys.exists, "Whole Done capsule")
        }
        refocus()
        if done.exists && done.isHittable { done.tap() }
        sample("07-finish")
        XCTAssertEqual(editor.value as? String, "ni你好")
        XCTAssertFalse(keys.exists)
        XCTAssertFalse(done.exists)
    }

    func testQuickReaderRefreshUsesSystemTranslation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test", "--fixture-module=quick"]
        app.launch()
        let editor = app.textViews["sourceEditor"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("The museum opens at noon.")
        app.dismissKeyboard()
        app.openExpandedTranslationReader()
        let menu = app.buttons["translationActions"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        app.buttons["retranslateResult"].firstMatch.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        app.buttons["showTranslationInformation"].firstMatch.tap()
        let engine = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Apple 翻译")).firstMatch
        XCTAssertTrue(engine.waitForExistence(timeout: 8))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "快速重译引擎"
        shot.lifetime = .keepAlways
        add(shot)
    }
}

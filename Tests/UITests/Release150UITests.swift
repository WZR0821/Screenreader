import XCTest

/// 1.5.0: 对照原文 puts each source line right above its translation (1.5.2:
/// for the result on screen only).
/// 1.5.1: a screenshot reads in the compact layout, every piece from the same
/// left edge (no centred titles, no replies on the right).
final class Release150UITests: XCTestCase {
    @MainActor func testAChatScreenshotKeepsItsLayoutAndPairsTheSource() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test", "--fixture-image", "--fixture-chat", "--fixture-reader-collapsed"]
        app.launch()
        app.buttons["translateButton"].tap()
        app.showReadingPresentation()
        let title = app.staticTexts["translationResult"]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        app.revealForNavigation(title)
        XCTAssertTrue(title.label.hasPrefix("山田"), title.label)
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "明白！")).firstMatch
        for _ in 0..<6 where !reply.isHittable { app.swipeUp() }
        XCTAssertTrue(reply.isHittable)
        // 3.0.0 (54): the name stands in the middle, a sent message at the right, as in the chat.
        XCTAssertLessThan(abs(title.frame.midX - app.frame.midX), 6, "\(title.frame)")
        XCTAssertGreaterThan(reply.frame.minX, app.frame.midX, "\(reply.frame)")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'translationSource-'")).firstMatch.exists)
        attach(app, "1.5.1-聊天截图-仅译文")

        let toggle = app.buttons["originalPairsToggle"]
        for _ in 0..<6 where !toggle.isHittable { app.swipeDown() }
        XCTAssertTrue(toggle.isHittable); toggle.tap()
        let source = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "了解です")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(source.identifier.hasPrefix("translationSource-"), source.identifier)
        for _ in 0..<6 where !source.isHittable { app.swipeUp() }
        XCTAssertTrue(reply.isHittable)
        XCTAssertLessThan(source.frame.maxY, reply.frame.maxY, "The source sits above its translation")
        attach(app, "1.5.1-聊天截图-逐行对照")

        // 1.5.2: the button is for this result only; 默认对照原文 stays off.
        app.tabBars.buttons["设置"].tap(); app.buttons["displaySettingsLink"].tap(); app.buttons["readerSettingsLink"].tap()
        let setting = app.switches["readerOriginalToggle"]
        for _ in 0..<5 where !setting.isHittable { app.swipeUp() }
        XCTAssertTrue(setting.isHittable)
        XCTAssertEqual(setting.label, "默认对照原文")
        XCTAssertEqual(setting.value as? String, "0")
        attach(app, "1.5.2-默认对照原文设置")
    }

    @MainActor private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

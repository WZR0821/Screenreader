import XCTest

/// 1.5.0: a screenshot reads in the screen's own arrangement (centred titles
/// and times, replies on the right), and 逐行对照原文 puts each source line
/// right above its translation.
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
        let width = app.frame.width
        XCTAssertLessThan(abs(title.frame.midX - width / 2), 24, "The chat title stays centred: \(title.frame)")
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "明白！")).firstMatch
        for _ in 0..<6 where !reply.isHittable { app.swipeUp() }
        XCTAssertTrue(reply.isHittable)
        XCTAssertGreaterThan(reply.frame.midX, width * 0.6, "A sent message stays on the right: \(reply.frame)")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'translationSource-'")).firstMatch.exists)
        attach(app, "1.5.0-聊天截图-仅译文")

        let toggle = app.buttons["originalPairsToggle"]
        for _ in 0..<6 where !toggle.isHittable { app.swipeDown() }
        XCTAssertTrue(toggle.isHittable); toggle.tap()
        let source = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "了解です")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(source.identifier.hasPrefix("translationSource-"), source.identifier)
        for _ in 0..<6 where !source.isHittable { app.swipeUp() }
        XCTAssertTrue(reply.isHittable)
        XCTAssertLessThan(source.frame.maxY, reply.frame.maxY, "The source sits above its translation")
        attach(app, "1.5.0-聊天截图-逐行对照")

        // The switch is the same setting as 显示 › 译文阅读 › 逐行对照原文.
        app.tabBars.buttons["设置"].tap(); app.buttons["displaySettingsLink"].tap(); app.buttons["readerSettingsLink"].tap()
        let setting = app.switches["readerOriginalToggle"]
        for _ in 0..<5 where !setting.isHittable { app.swipeUp() }
        XCTAssertTrue(setting.isHittable)
        XCTAssertEqual(setting.label, "逐行对照原文")
        XCTAssertEqual(setting.value as? String, "1")
        attach(app, "1.5.0-逐行对照原文设置")
    }

    @MainActor private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

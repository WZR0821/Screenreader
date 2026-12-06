import XCTest

/// 2.3.1: an English page under four tabs read "Privacy en" was named Dutch
/// and 识图 stopped with "暂不支持". Read on the simulator with the real text
/// recognition and language guess: the page is translated, and a page that
/// really is Dutch is translated too, with a note saying so.
final class Release231UITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor private func openImage(_ fixture: String) {
        continueAfterFailure = false
        app = XCUIApplication()
        let dark = ProcessInfo.processInfo.environment["SCREENREADER_UI_DARK"] == "1" ? ["--fixture-dark"] : []
        app.launchArguments = ["--ui-test", "--fixture-image", fixture, "--fixture-image-system", "--fixture-reader-collapsed"] + dark
        app.launch()
        app.tabBars.buttons["翻译"].tap()
        app.segmentedControls["translationModePicker"].buttons["识图"].tap()
        let open = app.buttons["openCurrentImage"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        let dark = ProcessInfo.processInfo.environment["SCREENREADER_UI_DARK"] == "1"
        attachment.name = name + (dark ? "-深色" : ""); attachment.lifetime = .keepAlways; add(attachment)
    }

    /// Waits until the picture carries its translation or 识图 reports an error.
    @MainActor private func waitForTranslation() -> XCUIElement {
        let block = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'imageTranslationBlock-'")).firstMatch
        let error = app.descendants(matching: .any)["imageModuleError"].firstMatch
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline && !block.exists && !error.exists { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertFalse(error.exists, error.exists ? error.label : "")
        XCTAssertTrue(block.exists, "the translation is on the picture")
        return block
    }

    @MainActor func testTheEnglishCertificateWarningIsTranslated() {
        openImage("--fixture-cert")
        _ = waitForTranslation()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertGreaterThan(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Your connection is not private'")).count, 0)
        // English is not a guess worth a note.
        XCTAssertFalse(app.staticTexts["imageModuleTargetNote"].exists)
        attach("2.3.1-识图-英文证书警告")
    }

    @MainActor func testADutchNoticeIsTranslatedWithANote() {
        openImage("--fixture-dutch")
        _ = waitForTranslation()
        Thread.sleep(forTimeInterval: 1.5)
        let note = app.staticTexts["imageModuleTargetNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertTrue(note.label.contains("荷兰语") && note.label.contains("已照常翻译"), note.label)
        attach("2.3.1-识图-荷兰语说明")
    }
}

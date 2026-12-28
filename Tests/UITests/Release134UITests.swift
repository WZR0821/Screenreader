import XCTest

/// 1.3.4: 语言优先级. Chinese typed with 自动识别 → 中文 is translated into the
/// next language in the order, and the page says so before and after.
final class Release134UITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor private func launch(_ extra: [String] = []) {
        continueAfterFailure = false
        app = XCUIApplication(); app.launchArguments = ["--ui-test"] + extra
        app.launch()
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor private func type(_ text: String) {
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap(); editor.typeText(text)
        app.dismissKeyboard()
    }

    @MainActor private func openPriority() {
        app.tabBars.buttons["设置"].tap()
        let basic = app.buttons["basicSettingsLink"]
        XCTAssertTrue(basic.waitForExistence(timeout: 5)); basic.tap()
        let link = app.buttons["languagePriorityLink"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        app.revealForNavigation(link)
    }

    @MainActor func testChineseInputIsShownAndTranslatedIntoTheNextLanguage() {
        launch()
        let source = app.buttons["sourceLanguageButton"].firstMatch
        let target = app.buttons["targetLanguageButton"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertEqual(source.value as? String, "自动识别")
        XCTAssertEqual(target.value as? String, "中文")
        let top = target.frame
        type("这个东西多少钱？")
        // Before anything is sent the page already shows where this text goes.
        XCTAssertEqual(source.value as? String, "中文")
        XCTAssertEqual(target.value as? String, "日语")
        XCTAssertEqual(target.frame.height, top.height, accuracy: 0.5, "The hint must not change the one-screen layout")
        attach("1.3.4-输入中文后提示改译为日语")

        app.buttons["translateButton"].firstMatch.tap()
        app.openExpandedTranslationReader(timeout: 15)
        let result = app.staticTexts["translationResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertTrue(result.label.contains("こんにちは"), result.label)
        XCTAssertFalse(app.staticTexts["targetNote"].exists)
        attach("1.3.4-改译结果与说明")
        app.buttons["translationActions"].tap(); app.buttons["showTranslationInformation"].tap()
        let note = app.staticTexts["targetNoteInformation"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertEqual(note.label, "原文是中文，已按语言优先级改译为日语。")
        attach("1.3.4-翻译信息里的说明")
    }

    @MainActor func testEnglishInputAndExplicitSourceKeepTheSelectedTarget() {
        launch()
        let source = app.buttons["sourceLanguageButton"].firstMatch
        let target = app.buttons["targetLanguageButton"].firstMatch
        type("Good morning.")
        XCTAssertEqual(target.value as? String, "中文")
        // Selecting the same language in the picker auto-swaps source and target:
        // source becomes 中文 and target becomes 英语 (D5).
        app.pickLanguages(targetCode: "en")
        XCTAssertEqual(source.value as? String, "中文")
        XCTAssertEqual(target.value as? String, "英语")
        attach("1.3.4-选语言同语自动互换")
        // A source language picked by hand is respected directly.
        app.pickLanguages(sourceCode: "en", targetCode: "ja", autoDetect: false)
        XCTAssertEqual(source.value as? String, "英语")
        XCTAssertEqual(target.value as? String, "日语")
    }

    @MainActor func testPriorityCanBeReorderedAndSwitchedOff() {
        launch()
        openPriority()
        let link = app.buttons["languagePriorityLink"]
        XCTAssertTrue(link.label.contains("中文 › 日语 › 英语"), link.label)
        attach("1.3.4-翻译偏好里的语言优先级")
        link.tap()
        XCTAssertTrue(app.waitForPage("语言优先级", timeout: 5))
        let toggle = app.switches["smartTargetToggle"]
        XCTAssertEqual(toggle.value as? String, "1", "On by default")
        func row(_ position: Int) -> XCUIElement { app.descendants(matching: .any)["languagePriorityRow-\(position)"].firstMatch }
        func effect(_ code: String) -> XCUIElement { app.descendants(matching: .any)["languagePriorityEffect-\(code)"].firstMatch }
        XCTAssertEqual(row(1).value as? String, "中文"); XCTAssertEqual(row(2).value as? String, "日语")
        XCTAssertEqual(row(3).value as? String, "英语")
        XCTAssertTrue(effect("zh-Hans").label.contains("译为日语"), effect("zh-Hans").label)
        XCTAssertTrue(effect("ja").label.contains("译为中文")); XCTAssertTrue(effect("en").label.contains("译为中文"))
        attach("1.3.4-语言优先级页面")

        let moveUp = app.buttons["上移英语"].firstMatch
        XCTAssertTrue(moveUp.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(moveUp.frame.width, 46)
        XCTAssertGreaterThanOrEqual(moveUp.frame.height, 46)
        moveUp.tap()
        XCTAssertEqual(row(1).value as? String, "中文"); XCTAssertEqual(row(2).value as? String, "英语")
        XCTAssertEqual(row(3).value as? String, "日语")
        XCTAssertTrue(effect("zh-Hans").label.contains("译为英语"), effect("zh-Hans").label)
        attach("1.3.4-调整顺序后")
        app.goBack()
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        XCTAssertTrue(link.label.contains("中文 › 英语 › 日语"), link.label)

        // The new order decides where Chinese goes.
        app.tabBars.buttons["翻译"].tap()
        type("这个东西多少钱？")
        XCTAssertEqual(app.buttons["targetLanguageButton"].firstMatch.value as? String, "英语")
        attach("1.3.4-新顺序下改译为英语")

        // Switched off, the page translates exactly as selected.
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(link.waitForExistence(timeout: 5)); link.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5)); toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(row(1).waitForExistence(timeout: 1)); XCTAssertFalse(effect("ja").exists)
        attach("1.3.4-关闭自动改译")
        app.goBack()
        XCTAssertTrue(link.waitForExistence(timeout: 5)); XCTAssertTrue(link.label.contains("关闭"), link.label)
        app.tabBars.buttons["翻译"].tap()
        XCTAssertEqual(app.buttons["targetLanguageButton"].firstMatch.value as? String, "中文")
        let sourceBtn = app.buttons["sourceLanguageButton"].firstMatch
        XCTAssertEqual(sourceBtn.value as? String, "中文")
        XCTAssertTrue(sourceBtn.label.contains("自动识别"), sourceBtn.label)
    }
}

extension Release134UITests {
    @MainActor func testChangingSmartTargetInvalidatesWrongLanguageResult() {
        launch()
        type("这个东西多少钱？")
        app.buttons["translateButton"].firstMatch.tap()
        app.openExpandedTranslationReader(timeout: 15)
        let switched = app.staticTexts["translationResult"]
        XCTAssertTrue(switched.waitForExistence(timeout: 10))
        XCTAssertTrue(switched.label.contains("こんにちは"), switched.label)
        app.closeExpandedReaderIfOpen()

        openPriority()
        app.buttons["languagePriorityLink"].tap()
        let toggle = app.switches["smartTargetToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        app.tabBars.buttons["翻译"].tap()
        let target = app.buttons["targetLanguageButton"].firstMatch
        let button = app.buttons["translateButton"].firstMatch
        XCTAssertEqual(target.value as? String, "中文")
        button.tap()
        app.openExpandedTranslationReader(timeout: 15)
        XCTAssertTrue(switched.waitForExistence(timeout: 10))
        XCTAssertFalse(switched.label.contains("こんにちは"), switched.label)
    }
}

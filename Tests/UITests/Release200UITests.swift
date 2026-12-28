import XCTest

/// 2.0–3.0: the three parts, more languages, and the dictionary.
final class Release200UITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor private func launch(_ extra: [String] = []) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-test"] + extra
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["词典"].waitForExistence(timeout: 10))
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor private func type(_ text: String) {
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap(); editor.typeText(text)
    }

    @MainActor func testOpensOnAIWithAKeyAndOnQuickWithout() {
        launch()
        let translate = app.buttons["translateButton"].firstMatch
        XCTAssertTrue(translate.waitForExistence(timeout: 5))
        XCTAssertTrue(translate.label.contains("AI"), translate.label)
        attach("2.0-AI首页")
        app.terminate()
        launch(["--fixture-defaults"])
        let quickTranslate = app.buttons["translateButton"].firstMatch
        XCTAssertTrue(quickTranslate.waitForExistence(timeout: 5))
        XCTAssertTrue(quickTranslate.label.contains("快速"), quickTranslate.label)
        attach("2.0-快速首页")
    }

    @MainActor func testQuickShowsTheTranslationInPlace() {
        launch(["--fixture-module=quick"])
        type("children")
        let output = app.textViews["quickOutput"].firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 8))
        let rendered = (output.value as? String) ?? output.label
        XCTAssertTrue(rendered.contains("children"), rendered)
        app.dismissKeyboard()
        attach("2.0-快速单词")
    }

    @MainActor func testALanguageThatIsOffIsNamedAndCanBeSwitchedOn() {
        launch(["--fixture-module=quick"])
        type("오늘은 날씨가 정말 좋네요. 같이 산책하러 갈까요?")
        let notice = app.staticTexts["quickNotice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.label.contains("韩语"), notice.label)
        attach("2.0-未开启语言")
        app.dismissKeyboard()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["enableLanguageButton"].tap()
        XCTAssertTrue(app.textViews["quickOutput"].firstMatch.waitForExistence(timeout: 8))
        app.tabBars.buttons["设置"].tap(); app.buttons["languagesSettingsLink"].tap()
        XCTAssertEqual(app.switches["languageToggle-ko"].value as? String, "1")
        attach("2.0-语言设置")
    }

    @MainActor func testAnUnsupportedLanguageIsOnlyNamed() {
        launch(["--fixture-module=quick"])
        type("วันนี้อากาศดีมาก เราไปเดินเล่นกันไหม")
        let notice = app.staticTexts["quickNotice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.label.contains("泰语") && notice.label.contains("暂不支持"), notice.label)
        XCTAssertFalse(app.buttons["enableLanguageButton"].exists)
    }

    @MainActor func testDictionaryTabFindsTheBaseFormAndAsksTheModelOnRequest() {
        launch()
        app.tabBars.buttons["词典"].tap()
        app.openDictionaryEntry("went")
        let headword = app.staticTexts["dictionaryHeadword"].firstMatch
        XCTAssertEqual(headword.label, "go")
        attach("2.0-词典卡")
        app.buttons["dictionaryAI-examples"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["dictionaryAIText"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["dictionarySaveWord"].firstMatch.tap()
        app.returnToDictionaryHome()
        app.buttons["openWordbook"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["go"].waitForExistence(timeout: 5))
        attach("2.0-收藏")
    }

    @MainActor func testWordsOfAResultCanBeLookedUp() {
        launch()
        type("The children were running home.")
        app.dismissKeyboard()
        app.buttons["translateButton"].tap()
        app.openExpandedTranslationReader(timeout: 20)
        let lookUp = app.buttons["lookUpWords"]
        XCTAssertTrue(lookUp.waitForExistence(timeout: 10))
        lookUp.tap()
        // The id is the word's offset in the text: "children" starts at 4. Words are buttons.
        let token = app.descendants(matching: .any).matching(identifier: "dictionaryToken-4").firstMatch
        XCTAssertTrue(token.waitForExistence(timeout: 5))
        token.tap()
        XCTAssertTrue(app.staticTexts["dictionaryHeadword"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["dictionaryHeadword"].firstMatch.label, "child")
        XCTAssertTrue(app.buttons["dictionaryAI-inContext"].firstMatch.exists)
        attach("2.0-译文查词")
    }

    @MainActor func testActionButtonGuideOffersThreeShortcuts() {
        launch()
        app.tabBars.buttons["设置"].tap()
        let link = app.buttons["fullScreenShortcutLink"]
        XCTAssertTrue(link.waitForExistence(timeout: 5)); link.tap()
        for identifier in ["importFullShortcut", "importQuickShortcut", "importImageShortcut"] {
            let button = app.buttons[identifier]
            for _ in 0..<4 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.exists, identifier)
        }
        attach("2.0-三个快捷指令")
    }
}

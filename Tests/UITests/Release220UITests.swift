import XCTest

/// 2.2: the module chosen on the translation page is remembered and the
/// 读屏 shortcut follows it; 变形 is made on the phone; a cut-off or failed
/// AI answer is asked again or offers a retry; Chinese finds English and
/// Japanese words; 生词本 has a review; 速度记录; 识图 shows the system
/// translation first.
final class Release220UITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor private func launch(_ extra: [String] = [], dictionary: Bool = true) {
        continueAfterFailure = false
        app = XCUIApplication()
        // TEST_RUNNER_SCREENREADER_UI_DARK=1 runs the same steps in dark mode, for the screenshots.
        let dark = ProcessInfo.processInfo.environment["SCREENREADER_UI_DARK"] == "1" ? ["--fixture-dark"] : []
        app.launchArguments = ["--ui-test"] + (dictionary ? ["--fixture-dictionary-home"] : []) + extra + dark
        app.launch()
        if dictionary { XCTAssertTrue(app.textFields["dictionarySearchField"].waitForExistence(timeout: 10)) }
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        let dark = ProcessInfo.processInfo.environment["SCREENREADER_UI_DARK"] == "1"
        attachment.name = name + (dark ? "-深色" : ""); attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor private func search(_ word: String) {
        let field = app.textFields["dictionarySearchField"]
        field.tap()
        let clear = app.buttons["清除输入"]
        if clear.exists { clear.tap() }
        field.typeText(word)
    }

    @MainActor private func openFirstResult(_ word: String) {
        search(word)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryResult-'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5), word)
        result.tap()
        XCTAssertTrue(app.staticTexts["dictionaryHeadword"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor private func back() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    @MainActor private func choose(_ option: String, in picker: XCUIElement) {
        picker.tap()
        let item = app.buttons[option].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3), option)
        item.tap()
    }

    // MARK: 模块与操作按钮

    @MainActor func testTheChosenModuleIsWhatTheActionButtonUses() {
        launch(dictionary: false)
        app.tabBars.buttons["翻译"].tap()
        let modes = app.segmentedControls["translationModePicker"]
        XCTAssertTrue(modes.waitForExistence(timeout: 5))
        modes.buttons["识图"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["moduleFollowsActionButton"].firstMatch.exists)
        app.tabBars.buttons["设置"].tap()
        app.buttons["basicSettingsLink"].tap()
        let picker = app.buttons["defaultModulePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let shown = "\(picker.label) \(picker.value as? String ?? "")"
        XCTAssertTrue(shown.contains("识图"), shown)
        attach("2.2-翻译偏好-当前模块")
        // Chosen here, the translation page follows.
        choose("快速", in: picker)
        back()
        app.buttons["fullScreenShortcutLink"].tap()
        let current = app.descendants(matching: .any)["actionButtonCurrentModule"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(current.label.contains("快速"), current.label)
        for _ in 0..<3 where !app.buttons["importMainShortcut"].exists { app.swipeUp() }
        XCTAssertTrue(app.buttons["importMainShortcut"].exists)
        attach("2.2-操作按钮-读屏")
        for identifier in ["importFullShortcut", "importQuickShortcut", "importImageShortcut"] {
            let button = app.buttons[identifier]
            for _ in 0..<4 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.exists, identifier)
        }
        // iOS 26 collapses the tab bar after scrolling past the new installers.
        let translationTab = app.tabBars.buttons["翻译"]
        if !translationTab.exists { app.tabBars.buttons["设置"].tap() }
        XCTAssertTrue(translationTab.waitForExistence(timeout: 5))
        translationTab.tap()
        XCTAssertTrue(app.segmentedControls["translationModePicker"].buttons["快速"].isSelected)
    }

    // MARK: 词典

    @MainActor func testFormsAreMadeOnThePhone() {
        launch()
        openFirstResult("食べる")
        app.buttons["dictionaryAI-forms"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["dictionaryFormsTable"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '食べます'")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["dictionaryAIText"].exists, "no AI answer was asked for")
        attach("2.2-变形-日语")
        back()
        openFirstResult("went")
        app.buttons["dictionaryAI-forms"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["dictionaryFormsTable"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '不规则'")).firstMatch.exists)
        attach("2.2-变形-英语")
    }

    /// The first answer arrives as a lone "•" (what 2.1 once showed and kept):
    /// it is asked again by itself, and the whole answer is shown and kept.
    @MainActor func testACutOffAnswerIsAskedAgainAndKept() {
        launch(["--fixture-dictionary-dot"])
        openFirstResult("went")
        app.buttons["dictionaryAI-explain"].firstMatch.tap()
        let text = app.staticTexts["dictionaryAIText"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 15))
        XCTAssertTrue(text.label.count > 4 && text.label != "•", text.label)
        XCTAssertTrue(app.buttons["dictionaryAIRegenerate"].waitForExistence(timeout: 5))
        attach("2.2-详解-重新生成")
        // Opened again, the kept answer is shown at once.
        app.buttons["dictionaryAI-examples"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["dictionaryAIText"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["dictionaryAI-explain"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '存在本机'")).firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testAFailedAnswerSaysWhyAndOffersARetry() {
        launch(["--fixture-dictionary-fail"])
        openFirstResult("went")
        app.buttons["dictionaryAI-synonyms"].firstMatch.tap()
        let failure = app.descendants(matching: .any)["dictionaryAIFailure"].firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 20))
        XCTAssertTrue(failure.label.contains("暂时出了问题"), failure.label)
        XCTAssertTrue(app.buttons["dictionaryAIRetry"].exists)
        attach("2.2-词典-出错重试")
    }

    @MainActor func testChineseFindsEnglishAndJapaneseWords() {
        launch()
        search("苹果")
        let apple = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryResult-en:'")).firstMatch
        XCTAssertTrue(apple.waitForExistence(timeout: 5))
        XCTAssertTrue(apple.label.contains("apple"), apple.label)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '英语'")).firstMatch.exists)
        if app.keyboards.firstMatch.exists {
            app.buttons["dismissDictionaryKeyboard"].tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        let japanese = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '日语'")).firstMatch
        for _ in 0..<5 where !japanese.exists { app.swipeUp() }
        XCTAssertTrue(japanese.exists)
        attach("2.2-中文查词")
    }

    /// A misspelling: AI says which word is meant, and one tap looks it up.
    @MainActor func testAMisspellingLeadsToTheWordMeant() {
        launch()
        search("recieve\n")
        let suggestion = app.buttons["dictionaryAISuggestion"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 15))
        XCTAssertTrue(suggestion.label.contains("receive"), suggestion.label)
        attach("2.2-拼错的词")
        suggestion.tap()
        let headword = app.staticTexts["dictionaryHeadword"].firstMatch
        XCTAssertTrue(headword.waitForExistence(timeout: 10))
        XCTAssertEqual(headword.label, "receive")
    }

    @MainActor func testHistoryRowsSwipeAway() {
        launch()
        openFirstResult("went")
        back()
        app.buttons["清除输入"].tap()
        let row = app.buttons["dictionaryHistory-go"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        attach("2.2-词典首页-最近查过")
        row.swipeLeft()
        let delete = app.buttons["删除"].firstMatch
        if delete.waitForExistence(timeout: 2) { delete.tap() }
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: row)
        wait(for: [gone], timeout: 5)
    }

    @MainActor func testWordbookIsGroupedAndReviewed() {
        launch()
        for word in ["went", "食べる"] {
            openFirstResult(word)
            app.buttons["dictionarySaveWord"].firstMatch.tap()
            back()
        }
        app.buttons["openWordbook"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '今天'")).firstMatch.waitForExistence(timeout: 5))
        attach("2.2-生词本")
        app.buttons["wordbookReview"].tap()
        let card = app.descendants(matching: .any)["reviewCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        attach("2.2-复习-正面")
        card.tap()
        sleep(1)
        attach("2.2-复习-背面")
        for _ in 0..<2 { app.buttons["reviewRemembered"].tap(); sleep(1) }
        XCTAssertTrue(app.staticTexts["复习完了"].waitForExistence(timeout: 5))
    }

    @MainActor func testDictionaryHasItsOwnModelChoice() {
        launch(dictionary: false)
        app.tabBars.buttons["设置"].tap()
        app.buttons["dictionarySettingsLink"].tap()
        XCTAssertTrue(app.buttons["dictionaryModelPicker"].waitForExistence(timeout: 5))
        attach("2.2-词典设置")
    }

    // MARK: 速度记录

    @MainActor func testSpeedRecordsAreListed() {
        launch(["--fixture-speedlog"], dictionary: false)
        app.tabBars.buttons["设置"].tap()
        app.buttons["dataSettingsLink"].tap()
        let link = app.buttons["speedLogLink"]
        for _ in 0..<4 where !link.isHittable { app.swipeUp() }
        link.tap()
        XCTAssertTrue(app.staticTexts["操作按钮 · 快速"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '平均'")).firstMatch.exists)
        attach("2.2-速度记录")
    }

    // MARK: 识图

    /// The system translation is on the picture first; the AI one replaces it.
    @MainActor func testImageShowsTheSystemTranslationFirst() {
        launch(["--fixture-image", "--fixture-layout", "--fixture-reader-collapsed", "--fixture-provisional", "--fixture-delayed"],
               dictionary: false)
        app.tabBars.buttons["翻译"].tap()
        app.segmentedControls["translationModePicker"].buttons["识图"].tap()
        let open = app.buttons["openCurrentImage"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let block = app.buttons["imageTranslationBlock-1-0"]
        // Real OCR runs before either translation. Allow a slow recognition
        // pass only while the image page is explicitly reporting that phase.
        // An AI result appearing first must still fail the label assertion.
        if !block.waitForExistence(timeout: 20) {
            let progress = app.staticTexts["imageModuleProgress"]
            guard progress.exists, progress.label == "正在识别文字" else {
                return XCTFail("No first translation appeared after recognition")
            }
            attach("识字超过20秒")
            XCTAssertTrue(block.waitForExistence(timeout: 20))
        }
        XCTAssertTrue(block.label.hasPrefix("［"), "the system translation first: \(block.label)")
        attach("2.2-识图-先出系统译文")
        XCTAssertTrue(app.descendants(matching: .any)["imageModuleUpgraded"].firstMatch.waitForExistence(timeout: 40))
        XCTAssertEqual(app.buttons["imageTranslationBlock-1-0"].label, "早餐菜单")
        attach("2.2-识图-换成AI译文")
    }
}

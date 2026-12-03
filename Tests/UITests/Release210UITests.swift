import XCTest

/// 2.1: the app opens on 词典; an entry has 变形, 详解, 例句 and 近义词;
/// a word the dictionary lacks is looked up by AI 查词; 最近查过 lists each
/// word on its own row with its reading and meaning.
final class Release210UITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor private func launch(_ extra: [String] = []) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-test", "--fixture-dictionary-home"] + extra
        app.launch()
        XCTAssertTrue(app.textFields["dictionarySearchField"].waitForExistence(timeout: 10))
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor private func search(_ word: String) {
        let field = app.textFields["dictionarySearchField"]
        field.tap()
        if let value = field.value as? String, !value.isEmpty, value != field.placeholderValue {
            let clear = app.buttons["清除输入"]
            if clear.exists { clear.tap() }
        }
        field.typeText(word)
    }

    @MainActor private func back() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.textFields["dictionarySearchField"].waitForExistence(timeout: 5))
    }

    @MainActor func testOpensOnTheDictionaryWithOnlyTheTitleAndTheField() {
        launch()
        XCTAssertTrue(app.tabBars.buttons["词典"].isSelected)
        XCTAssertEqual(app.tabBars.buttons.element(boundBy: 0).label, "词典")
        XCTAssertTrue(app.navigationBars["词典"].exists)
        let field = app.textFields["dictionarySearchField"]
        XCTAssertGreaterThanOrEqual(field.frame.height, 40)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryHistory-'")).firstMatch.exists)
        attach("2.1-词典首页")
    }

    @MainActor func testAnEntryOffersFormsExplanationExamplesAndSynonyms() {
        launch()
        search("went")
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryResult-'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["dictionaryAISearch"].exists, "AI 查词 is offered under the results too")
        result.tap()
        XCTAssertEqual(app.staticTexts["dictionaryHeadword"].firstMatch.label, "go")
        for kind in ["forms", "explain", "examples", "synonyms"] {
            XCTAssertTrue(app.buttons["dictionaryAI-" + kind].firstMatch.exists, kind)
        }
        XCTAssertFalse(app.buttons["dictionaryAI-inContext"].exists, "no sentence, no 在这句话里")
        attach("2.1-词条AI按钮")
        app.buttons["dictionaryAI-forms"].firstMatch.tap()
        // 2.2: 变形 comes from the dictionary on the phone, without the model.
        XCTAssertTrue(app.descendants(matching: .any)["dictionaryFormsTable"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'went'")).firstMatch.exists)
        attach("2.1-变形")
        app.buttons["dictionaryAI-explain"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["dictionaryAIText"].firstMatch.waitForExistence(timeout: 15))
        back()
        app.buttons["清除输入"].tap()
        let row = app.buttons["dictionaryHistory-go"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("go") && row.label.contains("去"), row.label)
    }

    @MainActor func testAWordTheDictionaryLacksIsLookedUpByAI() {
        launch()
        search("rizz")
        let ask = app.buttons["dictionaryAISearch"]
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        attach("2.1-查不到")
        ask.tap()
        let headword = app.staticTexts["dictionaryHeadword"].firstMatch
        XCTAssertTrue(headword.waitForExistence(timeout: 15))
        XCTAssertEqual(headword.label, "rizz")
        XCTAssertTrue(app.staticTexts["dictionaryAIEntryNote"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '魅力'")).firstMatch.exists)
        // The AI entry has the same buttons as a bundled one.
        XCTAssertTrue(app.buttons["dictionaryAI-examples"].firstMatch.exists)
        app.buttons["dictionaryAI-examples"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["dictionaryAIText"].firstMatch.waitForExistence(timeout: 15))
        attach("2.1-AI查词")
        back()
        app.buttons["清除输入"].tap()
        let row = app.buttons["dictionaryHistory-rizz"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("魅力"), row.label)
        // Opening it again shows what the model wrote, kept on the phone.
        row.tap()
        XCTAssertTrue(app.staticTexts["dictionaryAIEntryNote"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["dictionaryAILookup"].exists)
    }

    @MainActor func testReturnOnAMissingWordAsksAIAndARefusalIsShown() {
        launch()
        search("zzzq\n")
        let refusal = app.staticTexts["dictionaryAIRefusal"]
        XCTAssertTrue(refusal.waitForExistence(timeout: 15))
        XCTAssertTrue(refusal.label.contains("不像是一个词"), refusal.label)
        XCTAssertTrue(app.buttons["dictionaryAILookup"].label.contains("再查一次"), app.buttons["dictionaryAILookup"].label)
        back()
        app.buttons["清除输入"].tap()
        XCTAssertFalse(app.buttons["dictionaryHistory-zzzq"].exists, "a refusal is not kept")
    }

    /// For the release notes: a few words on 最近查过, a bundled one, a Japanese
    /// one and one from AI 查词.
    @MainActor func testHistoryRowsShowReadingAndMeaning() {
        launch()
        for word in ["went", "食べる"] {
            search(word)
            let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryResult-'")).firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 5))
            result.tap()
            XCTAssertTrue(app.staticTexts["dictionaryHeadword"].firstMatch.waitForExistence(timeout: 5))
            back()
        }
        search("ググる")
        app.buttons["dictionaryAISearch"].tap()
        XCTAssertTrue(app.staticTexts["dictionaryAIEntryNote"].firstMatch.waitForExistence(timeout: 15))
        back()
        app.buttons["清除输入"].tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryHistory-'"))
        XCTAssertTrue(app.buttons["dictionaryHistory-ググる"].waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(app.buttons["dictionaryHistory-食べる"].label.contains("たべる"), app.buttons["dictionaryHistory-食べる"].label)
        // The field stays the larger, higher thing on the page.
        let field = app.textFields["dictionarySearchField"].frame
        XCTAssertLessThan(field.maxY, app.buttons["dictionaryHistory-ググる"].frame.minY)
        attach("2.1-最近查过")
    }
}

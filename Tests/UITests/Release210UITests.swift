import XCTest

/// 2.1–3.0: the app opens on 词典; an entry has 变形, 详解, 例句 and 近义词;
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
        let field = app.textFields["dictionarySearchField"].firstMatch
        field.tap()
        if let value = field.value as? String, !value.isEmpty, value != field.placeholderValue {
            let clear = app.buttons["clearDictionarySearch"].firstMatch
            if clear.exists && clear.isHittable { clear.tap() }
            else if app.buttons["清除输入"].firstMatch.exists { app.buttons["清除输入"].firstMatch.tap() }
        }
        field.typeText(word)
    }

    @MainActor private func clearSearch() {
        let clear = app.buttons["clearDictionarySearch"].firstMatch
        if clear.exists && clear.isHittable { clear.tap() }
        else if app.buttons["清除输入"].firstMatch.exists { app.buttons["清除输入"].firstMatch.tap() }
        if app.keyboards.firstMatch.exists { app.dismissKeyboard() }
    }

    @MainActor private func back() {
        app.returnToDictionaryHome()
    }

    @MainActor func testOpensOnTheDictionaryWithOnlyTheTitleAndTheField() {
        launch()
        XCTAssertTrue(app.tabBars.buttons["词典"].isSelected)
        XCTAssertEqual(app.tabBars.buttons.element(boundBy: 0).label, "词典")
        // D8: Dictionary home uses a custom split header rather than a system navigation bar.
        XCTAssertTrue(app.staticTexts["词典"].firstMatch.exists)
        let field = app.textFields["dictionarySearchField"]
        XCTAssertGreaterThanOrEqual(field.frame.height, 40)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryHistory-'")).firstMatch.exists)
        attach("2.1-词典首页")
    }

    @MainActor func testAnEntryOffersFormsExplanationExamplesAndSynonyms() {
        launch()
        app.openDictionaryEntry("went")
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
        clearSearch()
        let row = app.buttons["dictionaryHistory-go"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("go") && row.label.contains("去"), row.label)
    }

    @MainActor func testAWordTheDictionaryLacksIsLookedUpByAI() {
        launch()
        search("rizz")
        if app.keyboards.firstMatch.exists { app.dismissKeyboard() }
        let ask = app.buttons["dictionaryAISearch"].firstMatch
        for _ in 0..<4 where !ask.isHittable { app.swipeUp() }
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        attach("2.1-查不到")
        ask.tap()
        // D8: Wait until the AI entry resolves and dictionaryHeadword becomes "rizz" (not nearby "Rizzo").
        let headword = app.staticTexts["dictionaryHeadword"].firstMatch
        expectation(for: NSPredicate(format: "exists == true AND label == 'rizz'"), evaluatedWith: headword)
        waitForExpectations(timeout: 15)
        XCTAssertTrue(app.staticTexts["dictionaryAIEntryNote"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '魅力'")).firstMatch.exists)
        // The AI entry has the same buttons as a bundled one.
        XCTAssertTrue(app.buttons["dictionaryAI-examples"].firstMatch.exists)
        app.buttons["dictionaryAI-examples"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["dictionaryAIText"].firstMatch.waitForExistence(timeout: 15))
        attach("2.1-AI查词")
        back()
        clearSearch()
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
        clearSearch()
        XCTAssertFalse(app.buttons["dictionaryHistory-zzzq"].exists, "a refusal is not kept")
    }

    /// For the release notes: a few words on 最近查过, a bundled one, a Japanese
    /// one and one from AI 查词.
    @MainActor func testHistoryRowsShowReadingAndMeaning() {
        launch()
        for word in ["went", "食べる"] {
            app.openDictionaryEntry(word)
            // Touch an interactive action (or Enter) so hoisted entries are recorded into 最近查过 (#14).
            app.buttons["dictionarySpeak"].firstMatch.tap()
            back()
        }
        search("ググる")
        if app.keyboards.firstMatch.exists { app.dismissKeyboard() }
        let ask = app.buttons["dictionaryAISearch"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        ask.tap()
        XCTAssertTrue(app.staticTexts["dictionaryAIEntryNote"].firstMatch.waitForExistence(timeout: 15))
        back()
        clearSearch()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryHistory-'"))
        XCTAssertTrue(app.buttons["dictionaryHistory-ググる"].waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(app.buttons["dictionaryHistory-食べる"].label.contains("たべる"), app.buttons["dictionaryHistory-食べる"].label)
        // The field stays the larger, higher thing on the page.
        let field = app.textFields["dictionarySearchField"].frame
        XCTAssertLessThan(field.maxY, app.buttons["dictionaryHistory-ググる"].frame.minY)
        attach("2.1-最近查过")
    }

    @MainActor func testFastVerticalDragsStartingInsideHistoryRowsReachTheLastWord() {
        launch()
        let words = ["internationalization", "representative", "coffee", "dinner", "elephant",
                     "forest", "garden", "history", "island", "jacket", "kitchen", "language",
                     "machine", "newspaper", "orange"]
        for word in words {
            search(word + "\n")
            let detailBack = app.buttons["dictionaryDetailBack"].firstMatch
            if detailBack.exists && detailBack.isHittable { detailBack.tap() }
        }
        clearSearch()
        let hide = app.buttons["dismissDictionaryKeyboard"].firstMatch
        if hide.exists { hide.tap() }
        let row = app.buttons["dictionaryHistory-machine"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let initialY = row.frame.minY
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.465, dy: 0.687))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.465, dy: 0.408))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.08)
        XCTAssertTrue(!row.exists || row.frame.minY < initialY - 100)

        let last = app.buttons["dictionaryHistory-internationalization"].firstMatch
        for _ in 0..<3 {
            if last.exists && last.isHittable && last.frame.maxY < app.frame.height - 75 { break }
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
        attach("最近查过-连续快速上滑")
        XCTAssertTrue(last.exists && last.isHittable)
        XCTAssertLessThan(last.frame.maxY, app.frame.maxY)
        XCTAssertFalse(app.buttons["删除"].exists)
        XCTAssertFalse(app.buttons["dictionaryDetailBack"].exists)
    }
}

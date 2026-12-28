import notify
import XCTest

final class TranslationPolishUITests: XCTestCase {
    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-test"] + extra; app.launch()
        return app
    }

    @MainActor private func translateAndOpenReader(_ app: XCUIApplication) {
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap(); editor.typeText("Please translate this short paragraph.")
        app.dismissKeyboard()
        if app.launchArguments.contains("--fixture-dark") { capture(app, "1.2.1-大字号翻译操作") }
        app.buttons["translateButton"].firstMatch.tap()
        app.openExpandedTranslationReader(timeout: 15)
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 10))
    }

    @MainActor func testEmptyInputKeepsActionNearbyAndNoReadingButtonsInNavigation() {
        let app = launch()
        XCTAssertFalse(app.buttons["translationReaderSettings"].exists)
        XCTAssertFalse(app.buttons["translationFuriganaToggle"].exists)
        XCTAssertFalse(app.buttons["recentResultButton"].exists)
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(editor.frame.height, 140)
        for identifier in ["choosePhoto", "takePhoto", "recentTranslationsButton", "translateButton"] {
            let control = app.buttons[identifier].firstMatch
            XCTAssertTrue(control.isHittable, identifier)
        }
        capture(app, "界面优化-输入页")
        app.tabBars.buttons["设置"].tap()
        capture(app, "1.2.1-原生设置首页")
        app.buttons["displaySettingsLink"].tap(); app.buttons["readerSettingsLink"].tap()
        XCTAssertTrue(app.waitForPage("译文显示", timeout: 5))
        let fontSize = app.sliders["readerFontSizeSlider"]
        XCTAssertTrue(fontSize.isHittable)
        fontSize.adjust(toNormalizedSliderPosition: 0.8)
        XCTAssertNotEqual(app.staticTexts["readerFontSizeValue"].label, "17 pt")
        capture(app, "1.5.4-字号与预览")
    }

    @MainActor func testFontSliderIsOnTheFirstScreenAtLargestAccessibilitySize() {
        let app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        app.tabBars.buttons["设置"].tap()
        for id in ["displaySettingsLink", "readerSettingsLink"] {
            let link = app.buttons[id]
            for _ in 0..<8 where !link.isHittable { app.swipeUp() }
            XCTAssertTrue(link.isHittable)
            link.tap()
        }
        let slider = app.sliders["readerFontSizeSlider"]
        XCTAssertTrue(slider.isHittable)
        XCTAssertLessThan(slider.frame.maxY, app.tabBars.firstMatch.frame.minY)
        let sizePicker = app.descendants(matching: .any)["readerTextSizePicker"].firstMatch
        // The presets below the slider can be behind the floating tab bar.
        // A short automatic reveal snaps back as the preview expands again.
        if sizePicker.frame.maxY >= app.frame.maxY - 100 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.60))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.34))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.15)
        }
        XCTAssertLessThan(sizePicker.frame.maxY, app.frame.maxY - 100)
        if sizePicker.buttons["较大"].exists {
            XCTAssertTrue(sizePicker.buttons["较大"].isHittable)
            sizePicker.buttons["较大"].tap()
        } else {
            sizePicker.tap()
            app.buttons["较大"].tap()
        }
        XCTAssertEqual(app.staticTexts["readerFontSizeValue"].label, "20 pt")
        // WakeSlider draws its own track. UIKit's adjust can return while
        // the drag is still crossing intermediate ticks. Use the visible
        // track from the 20 pt tick to 85% of the 12...30 pt scale.
        let start = slider.coordinate(withNormalizedOffset: CGVector(dx: 8.0 / 18.0, dy: 0.5))
        let end = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.12, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        let chosen = app.staticTexts["readerFontSizeValue"].label
        XCTAssertNotEqual(chosen, "20 pt")
        XCTAssertEqual(chosen, "27 pt")
        capture(app, "1.5.4-最大字号设置")
        app.goBack()
        app.buttons["readerSettingsLink"].tap()
        XCTAssertEqual(app.staticTexts["readerFontSizeValue"].label, chosen)
    }

    @MainActor func testChineseResultIsCompactAndDetailsRemainAvailable() {
        let app = launch(); translateAndOpenReader(app)
        XCTAssertFalse(app.textViews["sourceEditor"].isHittable)
        XCTAssertFalse(app.buttons["translationReaderSettings"].exists)
        XCTAssertFalse(app.buttons["translationFuriganaToggle"].exists)
        XCTAssertTrue(app.buttons["copyTranslation"].isHittable)
        capture(app, "界面优化-中文译文")
        app.buttons["translationActions"].tap(); app.buttons["showTranslationInformation"].tap()
        XCTAssertTrue(app.waitForPage("翻译信息", timeout: 3))
        XCTAssertTrue(app.staticTexts["本次总计"].exists)
        app.goBack()
        app.buttons["editTranslationSource"].tap()
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.exists); XCTAssertTrue((editor.value as? String ?? "").contains("Please translate"))
        app.openTranslationHistory()
        let clearBtn = app.buttons["clearAllHistoryButton"].firstMatch
        if clearBtn.waitForExistence(timeout: 3) { clearBtn.tap() } else { app.buttons["清空"].tap() }
        XCTAssertTrue(app.buttons["undoClearHistory"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["confirmClearHistory"].exists)
        XCTAssertTrue(clearBtn.waitForNonExistence(timeout: 3))
        app.goBack()
        app.buttons["recentTranslationsButton"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["recentTranslationsEmpty"].waitForExistence(timeout: 5))
    }

    @MainActor func testJapaneseFuriganaBelongsToResultHeader() {
        let app = launch()
        app.pickLanguages(targetCode: "ja")
        XCTAssertFalse(app.buttons["translationFuriganaToggle"].exists)
        translateAndOpenReader(app)
        let toggle = app.buttons["translationFuriganaToggle"]
        let header = app.descendants(matching: .any)["translationResultHeader"]
        XCTAssertTrue(toggle.isHittable)
        XCTAssertGreaterThanOrEqual(toggle.frame.minY, header.frame.minY)
        XCTAssertLessThanOrEqual(toggle.frame.maxY, header.frame.maxY)
        toggle.tap()
        let result = app.staticTexts["translationResult"]
        expectation(for: NSPredicate(format: "value == '假名注音已开启'"), evaluatedWith: result)
        waitForExpectations(timeout: 8)
        capture(app, "界面优化-日语译文")
    }

    @MainActor func testLongReadingReachesLastParagraphWithoutBottomActionBar() {
        let app = launch(["--fixture-long"]); translateAndOpenReader(app)
        XCTAssertFalse(app.buttons["translateButton"].exists)
        let ending = app.staticTexts.containing(NSPredicate(format: "label CONTAINS '全文结束'")).firstMatch
        for _ in 0..<15 where !ending.isHittable { app.swipeUp() }
        XCTAssertTrue(ending.isHittable)
        capture(app, "界面优化-长文末段")
    }

    @MainActor func testDarkLargeTextKeepsInputAndTranslationReachable() {
        let app = launch(["--fixture-dark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.isHittable)
        XCTAssertLessThan(editor.frame.maxY, app.tabBars.firstMatch.frame.minY)
        capture(app, "1.5.4-深色大字输入")
        translateAndOpenReader(app)
        XCTAssertTrue(app.staticTexts["translationResult"].isHittable)
        capture(app, "界面优化-深色大字")
    }

    @MainActor func testDashboardHistoryOpensAndReturnsToHome() {
        let app = launch(["--fixture-history"])
        app.openTranslationHistory()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'")).count, 3)
        capture(app, "界面优化-全部记录")
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 5))
        app.closeExpandedReaderIfOpen()
        if app.hasPage("翻译记录") {
            app.goBack()
        }
        XCTAssertFalse(app.buttons["recentResultButton"].exists)
    }

    @MainActor func testChangingTargetInSettingsReturnsToInput() {
        let app = launch(); translateAndOpenReader(app)
        app.tabBars.buttons["设置"].tap(); app.buttons["basicSettingsLink"].tap()
        app.buttons["settingsTargetLanguagePicker"].tap(); app.buttons["日语"].tap()
        app.tabBars.buttons["翻译"].tap()
        XCTAssertTrue(app.textViews["sourceEditor"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["targetLanguageButton"].firstMatch.label.contains("日语"))
    }

    @MainActor func testBackgroundCompletionKeepsHistoryOpenAndResultAppearsOnReturn() {
        let app = launch(["--fixture-delayed", "--fixture-history"])
        let editor = app.textViews["sourceEditor"]
        editor.tap(); editor.typeText("Please translate this paragraph."); app.dismissKeyboard()
        app.buttons["translateButton"].firstMatch.tap()
        XCTAssertTrue(app.buttons["cancelTranslation"].waitForExistence(timeout: 3))
        capture(app, "构建25-翻译等待")
        // During StageWords full-screen transition only Stop is shown at the bottom; switch to Dictionary tab and stay there while it finishes.
        app.selectTab("词典")
        XCTAssertTrue(app.textFields["dictionarySearchField"].waitForExistence(timeout: 5))
        // The local delayed transport takes eight seconds. Stay on the other
        // tab through delivery before checking the result and the new record.
        Thread.sleep(forTimeInterval: 9)
        XCTAssertTrue(app.textFields["dictionarySearchField"].exists, "Finishing a request must not navigate away from the active tab")
        capture(app, "构建25-后台完成留在词典")
        app.selectTab("翻译")
        XCTAssertTrue(app.textViews["quickOutput"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["cancelTranslation"].exists)
        app.openTranslationHistory()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 4, "三条初始记录加上刚译完的一条")
    }

    @MainActor func testWholeRetranslationFailureKeepsPreviousTextAndOffersRetry() {
        let app = launch(["--fixture-retry-error"]); translateAndOpenReader(app)
        let before = app.staticTexts["translationResult"].label
        app.buttons["translationActions"].tap(); app.buttons["retranslateResult"].tap()
        XCTAssertTrue(app.buttons["retryTranslation"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["translationResult"].label, before)
        capture(app, "构建25-重试失败保留译文")
        app.buttons["editTranslationSource"].tap()
        XCTAssertTrue((app.textViews["sourceEditor"].value as? String ?? "").contains("Please translate"))
    }

    @MainActor func testCancelInitialTranslationReturnsToPreservedInput() {
        let app = launch(["--fixture-delayed"])
        let editor = app.textViews["sourceEditor"]
        editor.tap(); editor.typeText("Keep the original input."); app.dismissKeyboard()
        app.buttons["translateButton"].firstMatch.tap()
        XCTAssertTrue(app.buttons["cancelTranslation"].waitForExistence(timeout: 3))
        app.buttons["cancelTranslation"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Keep the original input.")
        XCTAssertFalse(app.textViews["quickOutput"].exists)
    }

    @MainActor func testChangingTargetDuringPreviewStartsOneNewTranslation() {
        let app = launch(["--fixture-switch-stream", "--fixture-module=ai"])
        let editor = app.textViews["sourceEditor"]
        let source = "Two rivers meet in this town."
        editor.tap(); editor.typeText(source); app.dismissKeyboard()
        app.buttons["translateButton"].firstMatch.tap()
        let output = app.textViews["quickOutput"].firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 4))
        XCTAssertEqual(output.value as? String, "小镇在两条河流交汇处，")
        XCTAssertTrue(app.buttons["cancelTranslation"].firstMatch.exists)
        app.pickLanguages(targetCode: "ja")
        let translated = "こんにちは、世界。これは確認用の翻訳です。"
        expectation(for: NSPredicate(format: "value == %@", translated), evaluatedWith: output)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(editor.value as? String, source)
        XCTAssertTrue(app.buttons["targetLanguageButton"].firstMatch.label.contains("日语"))
        XCTAssertFalse(app.buttons["cancelTranslation"].exists)
        capture(app, "流式首段后切换日语")
        app.openTranslationHistory()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1)
    }

    @MainActor func testSwapDuringPreviewKeepsRequestAndOnlyReversesCompletedText() {
        let requests = XCTestExpectation(description: "One forward and one reverse request")
        requests.expectedFulfillmentCount = 2
        requests.assertForOverFulfill = true
        var token: Int32 = -1
        XCTAssertEqual(notify_register_dispatch("com.raydon.ScreenTranslate.uitest.swap.request", &token, .main) { _ in
            requests.fulfill()
        }, 0)
        defer { notify_cancel(token) }
        let app = launch(["--fixture-swap-stream", "--fixture-module=ai"])
        let editor = app.textViews["sourceEditor"]
        let source = "Two rivers meet in this town."
        let preview = "小镇在两条河流交汇处，"
        let complete = preview + "河边有一座老磨坊。"
        let reverse = "Hello, world. This is a verified translation."
        let output = app.textViews["quickOutput"].firstMatch
        let knob = app.buttons["swapLanguagesButton"].firstMatch
        let from = app.buttons["sourceLanguageButton"].firstMatch
        let to = app.buttons["targetLanguageButton"].firstMatch
        editor.tap(); editor.typeText(source); app.dismissKeyboard()
        app.buttons["translateButton"].firstMatch.tap()
        XCTAssertTrue(output.waitForExistence(timeout: 4))
        XCTAssertEqual(output.value as? String, preview)
        XCTAssertTrue(knob.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["cancelTranslation"].firstMatch.exists)
        capture(app, "首段出现时点按前")
        knob.tap()
        let start = knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let y = knob.frame.midY
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 65)))
        capture(app, "首段点按并拖动后")
        XCTAssertGreaterThan(knob.frame.midY, y + 35)
        XCTAssertEqual(from.value as? String, "英语")
        XCTAssertEqual(to.value as? String, "中文")
        XCTAssertEqual(editor.value as? String, source)
        XCTAssertEqual(output.value as? String, preview)
        XCTAssertTrue(app.buttons["cancelTranslation"].firstMatch.exists)
        XCTAssertEqual(knob.label, "调整原文和译文区域高度")
        XCTAssertEqual(notify_post("com.raydon.ScreenTranslate.uitest.swap.finish"), 0)
        expectation(for: NSPredicate(format: "value == %@", complete), evaluatedWith: output)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(editor.value as? String, source)
        XCTAssertFalse(app.buttons["cancelTranslation"].exists)
        XCTAssertEqual(knob.label, "对调原文和译文语言")
        capture(app, "英文原请求完整结束")
        knob.tap()
        expectation(for: NSPredicate(format: "value == %@", reverse), evaluatedWith: output)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(from.value as? String, "中文")
        XCTAssertEqual(to.value as? String, "英语")
        XCTAssertEqual(editor.value as? String, complete)
        capture(app, "只对调完整结果一次")
        app.openTranslationHistory()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 2)
        capture(app, "两条完整互译历史")
        let labels = rows.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(labels.contains { $0.contains(source) && $0.contains(complete) }, "\(labels)")
        XCTAssertTrue(labels.contains { $0.contains(complete) && $0.contains(reverse) }, "\(labels)")
        wait(for: [requests], timeout: 1)
    }

    @MainActor func testQuickSwapWaitsForEveryParagraphAndIgnoresHeldTouch() {
        let requests = XCTestExpectation(description: "One forward batch and one reverse batch")
        requests.expectedFulfillmentCount = 2
        requests.assertForOverFulfill = true
        let held = XCTestExpectation(description: "The final batch arrived before lift-off")
        held.assertForOverFulfill = true
        var counter: Int32 = -1, touch: Int32 = -1
        XCTAssertEqual(notify_register_dispatch("com.raydon.ScreenTranslate.uitest.quick.request", &counter, .main) { _ in
            requests.fulfill()
        }, 0)
        XCTAssertEqual(notify_register_dispatch("com.raydon.ScreenTranslate.uitest.quick.held", &touch, .main) { _ in
            held.fulfill()
        }, 0)
        defer { notify_cancel(counter); notify_cancel(touch) }
        let app = launch(["--fixture-quick-batch", "--fixture-module=quick"])
        let source = "Red.\nBlue.\nGreen.", complete = "红色。\n蓝色。\n绿色。"
        let editor = app.textViews["sourceEditor"].firstMatch
        let output = app.textViews["quickOutput"].firstMatch
        let knob = app.buttons["swapLanguagesButton"].firstMatch
        let from = app.buttons["sourceLanguageButton"].firstMatch
        let to = app.buttons["targetLanguageButton"].firstMatch
        editor.tap(); editor.typeText(source); app.dismissKeyboard()
        XCTAssertTrue(output.waitForExistence(timeout: 4))
        XCTAssertTrue(knob.waitForExistence(timeout: 2))
        XCTAssertEqual(output.value as? String, "红色。")
        capture(app, "快速只收到首段")
        knob.tap()
        XCTAssertEqual(from.value as? String, "英语")
        XCTAssertEqual(to.value as? String, "中文")
        XCTAssertEqual(editor.value as? String, source)
        XCTAssertEqual(output.value as? String, "红色。")
        XCTAssertEqual(knob.label, "调整原文和译文区域高度")
        let y = knob.frame.midY
        let start = knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 65)))
        XCTAssertGreaterThan(knob.frame.midY, y + 35)
        XCTAssertEqual(editor.value as? String, source)
        XCTAssertEqual(output.value as? String, "红色。")
        capture(app, "快速点按并拖动后")
        XCTAssertEqual(notify_post("com.raydon.ScreenTranslate.uitest.quick.arm"), 0)
        knob.press(forDuration: 1)
        wait(for: [held], timeout: 1)
        XCTAssertEqual(from.value as? String, "英语")
        XCTAssertEqual(to.value as? String, "中文")
        XCTAssertEqual(editor.value as? String, source)
        XCTAssertEqual(output.value as? String, complete)
        XCTAssertEqual(knob.label, "对调原文和译文语言")
        capture(app, "快速按住到三段到齐才松手")
        knob.tap()
        expectation(for: NSPredicate(format: "value == %@", source), evaluatedWith: output)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(from.value as? String, "中文")
        XCTAssertEqual(to.value as? String, "英语")
        XCTAssertEqual(editor.value as? String, complete)
        capture(app, "快速完整反向一次")
        app.openTranslationHistory()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'"))
        expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: rows)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(rows.count, 2)
        let labels = rows.allElementsBoundByIndex.map(\.label)
        // HistoryFormatting joins sentences with one space in English and
        // directly after ideographic punctuation in Chinese.
        let en = "Red. Blue. Green.", zh = "红色。蓝色。绿色。"
        let directions = labels.compactMap { label -> Bool? in
            guard let a = label.range(of: en), let b = label.range(of: zh) else { return nil }
            return a.lowerBound < b.lowerBound
        }
        XCTAssertEqual(directions.filter { $0 }.count, 1, "\(labels)")
        XCTAssertEqual(directions.filter { !$0 }.count, 1, "\(labels)")
        capture(app, "快速两条完整历史")
        wait(for: [requests], timeout: 1)
    }

    @MainActor func testStopDuringStreamingKeepsSourceAndOnlyRecordsRetry() {
        let app = launch(["--fixture-streaming", "--fixture-module=ai"])
        let editor = app.textViews["sourceEditor"]
        let source = "Two rivers meet in the town. An old mill stands by the river."
        editor.tap(); editor.typeText(source); app.dismissKeyboard()
        let start = app.buttons["translateButton"].firstMatch
        let output = app.textViews["quickOutput"].firstMatch
        start.tap()
        let previewDeadline = Date().addingTimeInterval(4)
        XCTAssertTrue(output.waitForExistence(timeout: 4))
        // The first token can be visible during the sweep, while the full-width
        // Stop is being replaced. Verify the split row within the same budget
        // before resolving its Stop, which shares the outgoing identifier.
        let mode = app.buttons["switchModuleButton"].firstMatch
        var splitVisible = mode.exists
        while !splitVisible && Date() < previewDeadline {
            splitVisible = mode.exists
        }
        XCTAssertTrue(splitVisible)
        XCTAssertEqual(output.value as? String, "小镇在两条河流交汇处，")
        let stop = app.buttons["cancelTranslation"]
        XCTAssertTrue(stop.isHittable)
        stop.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(start.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["最近翻译"].exists)
        XCTAssertEqual(editor.value as? String, source)
        XCTAssertFalse(output.exists)
        start.tap()
        expectation(for: NSPredicate(format: "value == %@", "小镇在两条河流交汇处，河边有一座老磨坊。"), evaluatedWith: output)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(start.isHittable)
        XCTAssertEqual(output.value as? String, "小镇在两条河流交汇处，河边有一座老磨坊。")
        app.openTranslationHistory()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1)
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name
        attachment.lifetime = .keepAlways; add(attachment)
    }
}

import XCTest

final class ScreenTranslateUITests: XCTestCase {
    var app: XCUIApplication!
    @MainActor private func launch(error: Bool = false, extra: [String] = []) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-test"] + (error ? ["--fixture-error"] : []) + extra
        app.launch()
    }

    @MainActor private func translate(_ text: String, openReader: Bool = true) {
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap(); editor.typeText(text)
        app.dismissKeyboard()
        let button = app.buttons["translateButton"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5)); button.tap()
        if openReader {
            app.openExpandedTranslationReader(timeout: 20)
        }
    }

    @MainActor func testTextTranslationShowsResultAndRecentResult() {
        launch()
        translate("Hello, world!")
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["translationResult"].label.contains("你好"))
        XCTAssertTrue(app.staticTexts["translationResult"].isHittable, "Translation should scroll into view automatically")
        attach("译文界面")
        app.openTranslationHistory()
        XCTAssertTrue(app.waitForPage("翻译记录", timeout: 5))
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 5))
    }

    @MainActor func testProfessionalScreenshotHasTypedLayoutAndRequestsFreshRetranslation() {
        launch(extra: ["--fixture-image", "--fixture-layout"])
        app.buttons["translateButton"].firstMatch.tap()
        app.openExpandedTranslationReader(timeout: 25)
        app.showReadingPresentation()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 25))
        XCTAssertEqual(app.staticTexts["translationResult"].label, "早餐菜单")
        XCTAssertTrue(app.staticTexts["说明"].exists)
        XCTAssertTrue(app.staticTexts["数量"].exists)
        XCTAssertTrue(app.staticTexts["1"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "450")).firstMatch.exists)
        attach("专业排版首屏-1.8")
        let last = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "加入购物车")).firstMatch
        for _ in 0..<10 where !last.isHittable { app.swipeUp() }
        XCTAssertTrue(last.isHittable)
        attach("专业排版末段-1.8")
        let actions = app.buttons["translationActions"]
        for _ in 0..<10 where !actions.isHittable { app.swipeDown() }
        actions.tap(); app.buttons["retranslateResult"].tap()
        XCTAssertTrue(app.buttons["copyTranslation"].waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["cancelTranslation"])
        waitForExpectations(timeout: 10)
        app.showReadingPresentation()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 10))
        actions.tap(); app.buttons["showTranslationInformation"].tap()
        let cache = app.staticTexts["复用译文"]
        XCTAssertFalse(cache.exists, "Explicit retranslation requests fresh output")
        attach("主动重新翻译的信息")
    }

    @MainActor func testJapaneseMenuShowsItemPricesConditionsAndLastButton() {
        launch(extra: ["--fixture-image", "--fixture-japanese"])
        app.buttons["translateButton"].firstMatch.tap()
        app.openExpandedTranslationReader(timeout: 30)
        app.showReadingPresentation()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.staticTexts["translationResult"].label, "午餐菜单")
        XCTAssertTrue(app.staticTexts["数量"].exists)
        XCTAssertTrue(app.staticTexts["1"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "400日元")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "不加酱汁")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "450日元")).firstMatch.exists)
        attach("日语菜单App首屏-1.9")
        let last = app.staticTexts["加入购物车"]
        for _ in 0..<8 where !last.isHittable { app.swipeUp() }
        XCTAssertTrue(last.isHittable)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "优惠券不可叠加")).firstMatch.exists)
        attach("日语菜单App末段-1.9")
    }

    @MainActor func testJapaneseVisualMenuHasSectionsAndReadableOriginal() {
        launch(extra: ["--fixture-image", "--fixture-japanese"])
        // 3.0: 看图讲解 lives in the attached image context menu.
        let menu = app.buttons["attachedImageMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let look = app.buttons["发图给 AI 讲解"].firstMatch
        XCTAssertTrue(look.waitForExistence(timeout: 5))
        look.tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.staticTexts["translationResult"].label, "文字大意")
        attach("日语识图App首屏-1.9")
        let heading = app.staticTexts["画面大意"]
        for _ in 0..<8 where !heading.isHittable { app.swipeUp() }
        XCTAssertTrue(heading.isHittable)
        let original = app.buttons["originalPairsToggle"]
        for _ in 0..<5 where !original.isHittable { app.swipeDown() }
        XCTAssertTrue(original.isHittable); original.tap()
        let source = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "ランチメニュー")).firstMatch
        for _ in 0..<8 where !source.isHittable { app.swipeUp() }
        XCTAssertTrue(source.exists)
        attach("日语识图原文-1.9")
    }

    @MainActor func testUncertainOCRCanRetryInVisualMode() {
        launch(extra: ["--fixture-image", "--fixture-uncertain"])
        app.buttons["translateButton"].firstMatch.tap()
        app.openExpandedTranslationReader(timeout: 25)
        app.showReadingPresentation()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 20))
        let retry = app.buttons["retryVisualMode"]
        for _ in 0..<8 where !retry.isHittable { app.swipeUp() }
        XCTAssertTrue(retry.isHittable); attach("低置信度重试入口-1.8")
        retry.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "蓝色杯子")).firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.textViews["sourceEditor"].exists)
        app.buttons["editTranslationSource"].tap()
        XCTAssertTrue(app.buttons["translateButton"].firstMatch.label.contains("AI"))
        attach("识图重试结果-1.8")
    }

    @MainActor func testAuthenticationFailureIsVisibleAndRetryRemainsAvailable() {
        launch(error: true)
        translate("Hello!", openReader: false)
        XCTAssertTrue(app.otherElements["errorBanner"].waitForExistence(timeout: 10)
                      || app.staticTexts["errorBanner"].waitForExistence(timeout: 3)
                      || app.staticTexts.containing(NSPredicate(format: "label CONTAINS '401'")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["retryTranslation"].exists)
        attach("接口错误提示")
    }

    @MainActor func testProviderKeyAddressAndModelsAreAvailable() {
        launch()
        app.tabBars.buttons["设置"].tap()
        openSettings("apiSettingsLink")
        XCTAssertTrue(app.buttons["provider-custom"].waitForExistence(timeout: 5))
        app.buttons["provider-custom"].tap()
        XCTAssertTrue(app.buttons["editCredentialsButton"].waitForExistence(timeout: 5))
        app.buttons["editCredentialsButton"].tap()
        XCTAssertTrue(app.secureTextFields["apiKeyField"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["apiURLField"].exists)
        app.buttons["cancelCredentialsButton"].tap()
        XCTAssertTrue(app.buttons["addModelButton"].waitForExistence(timeout: 5))
        app.buttons["addModelButton"].tap()
        XCTAssertTrue(app.textFields["modelField"].waitForExistence(timeout: 5))
        app.buttons["fetchModelsButton"].tap()
        XCTAssertTrue(app.waitForPage("选择模型", timeout: 5))
        XCTAssertTrue(app.buttons["model-ui-test-model"].exists)
        attach("设置界面")
    }

    @MainActor func testSettingsOverviewHasDeveloperAndUsageInstructions() {
        launch()
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["basicSettingsLink"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["apiSettingsLink"].exists)
        for _ in 0..<3 where !app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Jerry Wong'")).firstMatch.isHittable { app.swipeUp() }
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Jerry Wong'")).firstMatch.exists)
        attach("新版设置总览")
        openSettings("usageGuideLink")
        XCTAssertTrue(app.waitForPage("使用说明", timeout: 5))
        for _ in 0..<3 where !app.buttons["actionButtonInstructionsLink"].isHittable { app.swipeUp() }
        app.buttons["actionButtonInstructionsLink"].tap()
        XCTAssertTrue(app.waitForPage("操作按钮", timeout: 5))
        attach("操作按钮教程首页")
        for _ in 0..<5 { app.swipeUp() }
        attach("操作按钮教程后半部分")
        for _ in 0..<8 where !app.buttons["openShortcutsFromGuide"].isHittable { app.swipeDown() }
        app.buttons["openShortcutsFromGuide"].tap()
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.shortcuts").wait(for: .runningForeground, timeout: 10))
    }

    @MainActor func testLanguageSelectionTranslationAndSettingsRemainConsistent() {
        launch()
        app.pickLanguages(sourceCode: "en", targetCode: "ja", autoDetect: false)
        attach("中英日语言选择")
        translate("Hello, world!")
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["translationResult"].label.contains("こんにちは"))
        attach("英语翻译日语")
        app.closeExpandedReaderIfOpen()
        app.tabBars.buttons["设置"].tap()
        openSettings("basicSettingsLink")
        XCTAssertTrue(app.buttons["settingsSourceLanguagePicker"].label.contains("英语"))
        XCTAssertTrue(app.buttons["settingsTargetLanguagePicker"].label.contains("日语"))
        selectLanguage("settingsSourceLanguagePicker", title: "日语")
        selectLanguage("settingsTargetLanguagePicker", title: "英语")
        attach("基础设置语言")
        app.tabBars.buttons["翻译"].tap()
        XCTAssertEqual(app.buttons["sourceLanguageButton"].firstMatch.value as? String, "日语")
        XCTAssertEqual(app.buttons["targetLanguageButton"].firstMatch.value as? String, "英语")
        app.buttons["swapLanguagesButton"].firstMatch.tap()
        XCTAssertEqual(app.buttons["sourceLanguageButton"].firstMatch.value as? String, "英语")
        XCTAssertEqual(app.buttons["targetLanguageButton"].firstMatch.value as? String, "日语")
    }

    @MainActor private func selectLanguage(_ identifier: String, title: String) {
        let picker = app.buttons[identifier]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        let options = app.buttons.matching(identifier: title)
        XCTAssertTrue(options.firstMatch.waitForExistence(timeout: 5))
        options.element(boundBy: options.count - 1).tap()
    }

    @MainActor func testProviderPresetSelectionAndPromptSaveRemainSeparate() {
        launch()
        app.tabBars.buttons["设置"].tap()
        openSettings("apiSettingsLink")
        app.buttons["addProviderButton"].tap()
        XCTAssertTrue(app.buttons["preset-deepSeek"].waitForExistence(timeout: 5))
        app.buttons["preset-deepSeek"].tap()
        let key = app.secureTextFields["apiKeyField"]
        XCTAssertTrue(key.waitForExistence(timeout: 5)); key.tap(); key.typeText("sk-ui-test")
        app.buttons["confirmAddProviderButton"].tap()
        XCTAssertTrue(app.buttons["provider-deepSeek"].waitForExistence(timeout: 5))
        app.buttons["switchModelButton"].tap()
        XCTAssertTrue(app.buttons["switch-deepSeek-deepseek-v4-pro"].waitForExistence(timeout: 5))
        app.buttons["switch-deepSeek-deepseek-v4-pro"].tap()
        let card = app.descendants(matching: .any).matching(identifier: "activeModelCard").firstMatch
        expectation(for: NSPredicate(format: "label CONTAINS 'deepseek-v4-pro'"), evaluatedWith: card)
        waitForExpectations(timeout: 5)
        attach("主流AI预设")
        app.goBack()
        openSettings("promptSettingsLink")
        let editor = app.textViews["customPromptEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap(); editor.typeText("Keep names. {target_language}")
        app.buttons["savePromptButton"].tap()
        XCTAssertTrue(app.staticTexts["promptSavedNotice"].waitForExistence(timeout: 5))
        attach("自定义提示词")
        app.goBack()
        openSettings("apiSettingsLink")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("deepseek-v4-pro"), card.label)
        app.goBack()
        openSettings("promptSettingsLink")
        XCTAssertTrue(app.textViews["customPromptEditor"].value as? String == "Keep names. {target_language}")
    }

    @MainActor func testMinimalHomeAndClearInputKeepsActionsAvailable() {
        launch()
        XCTAssertFalse(app.buttons["shortcutGuide"].exists)
        XCTAssertFalse(app.staticTexts["设置操作按钮"].exists)
        XCTAssertTrue(app.buttons["choosePhoto"].exists)
        XCTAssertFalse(app.buttons["chooseFile"].exists)
        XCTAssertTrue(app.buttons["takePhoto"].exists)
        XCTAssertTrue(app.buttons["recentTranslationsButton"].exists)
        attach("极简翻译首页")
        let editor = app.textViews["sourceEditor"]
        editor.tap(); editor.typeText("Hello")
        XCTAssertTrue(app.buttons["translateButton"].firstMatch.isEnabled)
        app.buttons["clearInput"].firstMatch.tap()
        XCTAssertEqual(editor.value as? String, "")
        XCTAssertFalse(app.buttons["clearInput"].exists)
        editor.tap(); editor.typeText("   ")
        XCTAssertTrue(app.buttons["clearInput"].firstMatch.exists)
        app.buttons["clearInput"].firstMatch.tap()
        XCTAssertEqual(editor.value as? String, "")
        app.tabBars.buttons["设置"].tap()
        XCTAssertFalse(app.buttons["simulatorActionButtonLink"].exists)
        XCTAssertFalse(app.staticTexts["模拟操作按钮"].exists)
    }

    @MainActor func testEditingSourceClearsStaleTranslation() {
        launch()
        translate("Hello!")
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 10))
        app.buttons["editTranslationSource"].tap()
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) {
            editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        }
        editor.typeText(" Updated.")
        app.dismissKeyboard()
        XCTAssertFalse(app.textViews["quickOutput"].exists)
    }

    @MainActor func testLongResultScrollsToLastParagraphInRecentResult() {
        launch(extra: ["--fixture-long"])
        translate("A long screen of text")
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 10))
        attach("紧凑长译文首段")
        app.openTranslationHistory()
        XCTAssertTrue(app.waitForPage("翻译记录", timeout: 5))
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'")).firstMatch.tap()
        let scroll = app.scrollViews["recentResultScroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let end = scroll.staticTexts["translationParagraph-24"]
        for _ in 0..<16 where !end.isHittable { scroll.swipeUp() }
        attach("长文滚动检查")
        if !end.isHittable {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "长文滚动界面结构"; tree.lifetime = .keepAlways; add(tree)
        }
        XCTAssertTrue(end.isHittable, "Last paragraph must be visible after scrolling")
        XCTAssertTrue(end.label.contains("全文结束"))
        attach("全文最后一段")
    }

    @MainActor func testVisualModeShowsDisclosureAndProducesSeparateOverview() {
        launch(extra: ["--fixture-image"])
        let menu = app.buttons["attachedImageMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        attach("让AI看图入口-3.0")
        menu.tap()
        let look = app.buttons["发图给 AI 讲解"].firstMatch
        XCTAssertTrue(look.waitForExistence(timeout: 5))
        look.tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["translationParagraph-1"].label.contains("画面大意"))
        attach("看图理解结果")
    }

    @MainActor func testProfessionalModeKeepsBlocksAndSavedDefault() {
        launch(extra: ["--fixture-detailed"])
        translate("Title\n\nDescription\n\nPrice: 1200")
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["translationResult"].label.contains("第1块"))
        XCTAssertTrue(app.staticTexts["translationParagraph-2"].label.contains("第3块"))
        attach("专业模式分段译文")
        app.closeExpandedReaderIfOpen()
        app.tabBars.buttons["设置"].tap()
        openSettings("basicSettingsLink")
        let layout = app.descendants(matching: .any)["aiLayoutPicker"].firstMatch
        for _ in 0..<4 where !layout.isHittable { app.swipeUp() }
        let layoutShown = "\(layout.label) \(layout.value as? String ?? "")"
        XCTAssertTrue(layoutShown.contains("总是精细"), layoutShown)
        let ask = app.switches["askModeInShortcutsToggle"]
        for _ in 0..<4 where !ask.isHittable { app.swipeDown() }
        for _ in 0..<4 where !ask.isHittable { app.swipeUp() }
        ask.tap()
        attach("排版精细度与每次询问")
    }

    /// 2.0: 快速 is the system translation on the phone. It never calls the
    /// AI service, so an API failure does not reach it.
    @MainActor func testQuickTranslatesOnThePhoneWithoutCallingTheAPI() {
        launch(error: true)
        app.switchTranslationMode("quick")
        let editor = app.textViews["sourceEditor"]
        editor.tap(); editor.typeText("Hello")
        let output = app.textViews["quickOutput"].firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 8))
        let rendered = (output.value as? String) ?? output.label
        XCTAssertTrue(rendered.contains("Hello"), rendered)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '401'")).firstMatch.exists)
        attach("快速边输边出-2.0")
    }

    @MainActor func testVisualModeRequiresImageAndCanSwitchBack() {
        launch()
        app.switchTranslationMode("image")
        XCTAssertFalse(app.textViews["sourceEditor"].exists)
        XCTAssertTrue(app.buttons["choosePhoto"].exists)
        attach("识图模块首页")
        app.switchTranslationMode("quick")
        XCTAssertTrue(app.textViews["sourceEditor"].waitForExistence(timeout: 5))
        attach("快速模块首页")
    }

    @MainActor func testServiceRestrictionsAndAppearanceSelection() {
        launch()
        app.tabBars.buttons["设置"].tap()
        openSettings("basicSettingsLink")
        XCTAssertTrue(app.descendants(matching: .any)["defaultModulePicker"].firstMatch.waitForExistence(timeout: 5))
        app.goBack()
        openSettings("appearanceSettingsLink")
        app.descendants(matching: .any)["appearancePicker"].firstMatch.buttons["浅色"].tap()
        app.buttons["accent-terracotta"].tap()
        XCTAssertEqual(app.buttons["accent-terracotta"].value as? String, "已选")
        attach("纸白陶土配色")
        app.tabBars.buttons["翻译"].tap()
        XCTAssertTrue(app.buttons["translateButton"].firstMatch.exists)
        let editor = app.textViews["sourceEditor"]
        editor.tap(); editor.typeText("A quiet place to read.")
        app.dismissKeyboard()
        attach("纸白翻译首页")
        app.tabBars.buttons["设置"].tap()
        XCTAssertEqual(app.buttons["accent-terracotta"].value as? String, "已选")
        app.descendants(matching: .any)["appearancePicker"].firstMatch.buttons["深色"].tap()
        app.buttons["accent-blue"].tap()
        attach("深色深蓝配色")
        app.buttons["accent-custom"].tap()
        let color = app.descendants(matching: .any).matching(identifier: "customColorPicker").firstMatch
        for _ in 0..<3 where !color.isHittable { app.swipeUp() }
        XCTAssertTrue(color.waitForExistence(timeout: 5))
        app.tabBars.buttons["翻译"].tap()
        attach("深色翻译首页")
    }

    @MainActor func testHistorySearchDeleteAndFullDetail() {
        launch(extra: ["--fixture-history"])
        app.openTranslationHistory()
        XCTAssertTrue(app.waitForPage("翻译记录", timeout: 5))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'"))
        XCTAssertEqual(rows.count, 3)
        attach("多条翻译记录")
        let search = app.textFields["historySearchField"].firstMatch.exists
            ? app.textFields["historySearchField"].firstMatch
            : app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap(); search.typeText("coffee")
        XCTAssertEqual(rows.count, 1)
        rows.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["translationResult"].label.contains("咖啡"))
        app.closeExpandedReaderIfOpen()
        let clearSearch = app.buttons["清除搜索"].firstMatch
        let cancel = app.buttons["取消"].firstMatch
        if clearSearch.exists { clearSearch.tap() }
        else if cancel.exists { cancel.tap() }
        else {
            XCTAssertTrue(app.buttons["关闭"].exists); app.buttons["关闭"].tap()
        }
        let removed = rows.firstMatch.identifier
        rows.firstMatch.swipeLeft()
        app.buttons["删除"].tap()
        XCTAssertTrue(app.buttons[removed].waitForNonExistence(timeout: 8))
        XCTAssertEqual(rows.count, 2)
        app.goBack()
        app.openTranslationHistory()
        XCTAssertEqual(rows.count, 2)
        XCTAssertFalse(app.buttons[removed].exists)
        let clearAll = app.buttons["clearAllHistoryButton"].firstMatch
        if clearAll.waitForExistence(timeout: 3) { clearAll.tap() } else { app.buttons["清空"].tap() }
        let undo = app.buttons["undoClearHistory"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["confirmClearHistory"].exists)
        XCTAssertEqual(rows.count, 0)
        undo.tap()
        XCTAssertTrue(clearAll.waitForExistence(timeout: 3))
        XCTAssertEqual(rows.count, 2)
        XCTAssertFalse(app.buttons[removed].exists)
        clearAll.tap()
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["还没有翻译记录"].waitForExistence(timeout: 5))
    }

    @MainActor func testReaderPreferencesApplyToHistory() {
        launch(extra: ["--fixture-history"])
        app.tabBars.buttons["设置"].tap()
        openSettings("readerSettingsLink")
        // 默认对照原文 sits near the top card above the font size and spacing pickers.
        let toggle = app.switches["readerOriginalToggle"]
        for _ in 0..<4 where !toggle.isHittable { app.swipeUp() }
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        let sizePicker = app.descendants(matching: .any)["readerTextSizePicker"].firstMatch
        for _ in 0..<5 where !sizePicker.isHittable { app.swipeUp() }
        sizePicker.buttons["较大"].tap()
        let spacingPicker = app.descendants(matching: .any)["readerSpacingPicker"].firstMatch
        for _ in 0..<5 where !spacingPicker.isHittable { app.swipeUp() }
        spacingPicker.buttons["宽松"].tap()
        attach("译文显示自定义")
        app.selectTab("翻译")
        app.openTranslationHistory()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'" )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "阅读设置应用详情结构"; tree.lifetime = .keepAlways; add(tree)
        attach("原文展开检查")
        XCTAssertTrue(app.staticTexts["Open the window."].waitForExistence(timeout: 5))
        attach("自定义译文阅读界面")
    }

    @MainActor private func openSettings(_ identifier: String) {
        if ["appearanceSettingsLink", "readerSettingsLink"].contains(identifier), !app.buttons[identifier].exists {
            openSettings("displaySettingsLink")
        }
        let link = app.buttons[identifier]
        for _ in 0..<3 where !link.isHittable { app.swipeUp() }
        for _ in 0..<4 where !link.isHittable { app.swipeDown() }
        XCTAssertTrue(link.isHittable); link.tap()
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

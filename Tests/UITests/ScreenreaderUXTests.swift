import XCTest

final class ScreenreaderUXTests: XCTestCase {
    private var app: XCUIApplication!
    @MainActor private func launch() {
        continueAfterFailure = false
        app = XCUIApplication(); app.launchArguments = ["--ui-test"]; app.launch()
    }
    @MainActor func testNativeSettingsSectionsAndCreditRemainReachable() {
        launch(); app.tabBars.buttons["设置"].tap()
        let ids = ["basicSettingsLink", "displaySettingsLink", "apiSettingsLink", "promptSettingsLink", "dataSettingsLink", "fullScreenShortcutLink", "usageGuideLink"]
        XCTAssertTrue(app.buttons[ids[0]].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["settingsAccessibleScroll"].exists)
        for id in ids { app.revealForNavigation(app.buttons[id]); XCTAssertTrue(app.buttons[id].isHittable) }
        app.revealForNavigation(app.staticTexts["developerCredit"])
        XCTAssertTrue(app.staticTexts["developerCredit"].isHittable)
        XCTAssertEqual(app.staticTexts["developerCredit"].label, "Jerry Wong")
        attach("1.2.1-settings-sections-and-credit")
    }

    @MainActor func testThreePromptDraftsSaveSeparatelyAndResetOnlySelectedMode() {
        launch(); app.tabBars.buttons["设置"].tap(); app.buttons["promptSettingsLink"].tap()
        let picker = app.descendants(matching: .any)["promptModePicker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let expected = ["简洁": "Brief labels.", "精细": "Keep tables.", "看图讲解": "Describe visible objects."]
        for mode in ["简洁", "精细", "看图讲解"] {
            picker.buttons[mode].tap()
            let editor = app.textViews["customPromptEditor"]
            XCTAssertEqual(editor.value as? String, "")
            editor.tap()
            // Type only once the keyboard is fully up: keys sent while the
            // previous one is still going down arrive out of order.
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 0.6)
            // One key at a time: on a busy Mac the simulator drops keys sent as
            // one burst. Assert the actual input before testing persistence.
            for character in expected[mode]! { editor.typeText(String(character)); Thread.sleep(forTimeInterval: 0.05) }
            XCTAssertEqual(editor.value as? String, expected[mode])
            app.buttons["完成"].tap()
            let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
            wait(for: [gone], timeout: 5)
        }
        app.buttons["savePromptButton"].tap()
        XCTAssertTrue(app.staticTexts["promptSavedNotice"].waitForExistence(timeout: 5))
        app.goBack(); app.buttons["promptSettingsLink"].tap()
        for mode in ["简洁", "精细", "看图讲解"] {
            picker.buttons[mode].tap()
            XCTAssertEqual(app.textViews["customPromptEditor"].value as? String, expected[mode])
        }
        picker.buttons["精细"].tap(); app.buttons["resetPromptButton"].tap()
        app.buttons["savePromptButton"].tap()
        picker.buttons["简洁"].tap()
        XCTAssertEqual(app.textViews["customPromptEditor"].value as? String, expected["简洁"])
        picker.buttons["看图讲解"].tap()
        XCTAssertEqual(app.textViews["customPromptEditor"].value as? String, expected["看图讲解"])
        attach("Screenreader-independent-mode-prompts")
    }

    @MainActor func testRapidLanguageSwapsKeepThePairConsistent() {
        launch()
        app.pickLanguages(sourceCode: "en", targetCode: "ja", autoDetect: false)
        let swap = app.buttons["swapLanguagesButton"].firstMatch
        XCTAssertTrue(swap.waitForExistence(timeout: 5))
        for _ in 0..<5 { swap.tap() }
        XCTAssertEqual(swap.frame.width, 48, accuracy: 2)
        XCTAssertEqual(swap.frame.height, 48, accuracy: 2)
        XCTAssertEqual(app.buttons["sourceLanguageButton"].firstMatch.value as? String, "日语")
        XCTAssertEqual(app.buttons["targetLanguageButton"].firstMatch.value as? String, "英语")
        app.tabBars.buttons["设置"].tap(); app.buttons["basicSettingsLink"].tap()
        XCTAssertTrue(app.buttons["settingsSourceLanguagePicker"].label.contains("日语"))
        XCTAssertTrue(app.buttons["settingsTargetLanguagePicker"].label.contains("英语"))
        attach("Screenreader-swap-languages")
    }

    @MainActor func testDataPreferencesSaveWithoutChangingLanguageOrProvider() {
        launch(); app.tabBars.buttons["设置"].tap(); app.buttons["dataSettingsLink"].tap()
        let keep = app.descendants(matching: .any)["historyLimitPicker"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        if keep.buttons["100 条"].exists { keep.buttons["100 条"].tap() }
        else { keep.tap(); app.buttons["100 条"].tap() }
        // 1.3.1: data settings apply immediately, without a Save button.
        XCTAssertFalse(app.buttons["saveSettingsButton"].exists)
        app.goBack(); app.buttons["dataSettingsLink"].tap()
        let limitPicker = app.descendants(matching: .any)["historyLimitPicker"].firstMatch
        XCTAssertTrue(limitPicker.waitForExistence(timeout: 5))
        XCTAssertTrue("\(limitPicker.label) \(limitPicker.value as? String ?? "")".contains("100"))
        app.goBack(); app.buttons["apiSettingsLink"].tap()
        let card = app.descendants(matching: .any).matching(identifier: "activeModelCard").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("自定义 API") && card.label.contains("ui-test-model"), card.label)
        attach("Screenreader-data-preferences")
    }

    @MainActor func testFreshInstallUsesChineseTargetAndDeepSeek() {
        continueAfterFailure = false
        app = XCUIApplication(); app.launchArguments = ["--ui-test", "--fixture-defaults"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["翻译"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["targetLanguageButton"].firstMatch.value as? String, "中文")
        XCTAssertEqual(app.buttons["sourceLanguageButton"].firstMatch.value as? String, "自动识别")
        XCTAssertLessThanOrEqual(app.buttons["sourceLanguageButton"].firstMatch.frame.height, 48)
        attach("1.2.0-default-Chinese")
        app.tabBars.buttons["设置"].tap()
        app.buttons["apiSettingsLink"].tap()
        let card = app.descendants(matching: .any).matching(identifier: "activeModelCard").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("DeepSeek") && card.label.contains("deepseek-flash"), card.label)
        XCTAssertTrue(app.buttons["provider-deepSeek"].exists)
        attach("1.2.0-default-provider")
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

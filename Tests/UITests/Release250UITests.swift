import XCTest

@MainActor
final class Release250UITests: XCTestCase {
    private var app: XCUIApplication!
    private func start(_ extra: [String] = []) {
        continueAfterFailure = false
        // An aborted test can leave the simulator in landscape.
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["--ui-test"] + extra
        app.launch()
        waitForPortrait()
        XCTAssertTrue(app.tabBars.buttons["设置"].waitForExistence(timeout: 12))
    }
    private func waitForPortrait() {
        let deadline = Date().addingTimeInterval(5)
        while app.frame.height <= app.frame.width && Date() < deadline {
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.1)))
        }
        XCTAssertGreaterThan(app.frame.height, app.frame.width)
    }
    private func shot(_ title: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = "250-" + title; a.lifetime = .keepAlways; add(a)
    }
    private func tab(_ title: String) { app.selectTab(title) }
    private func back() { app.navigationBars.buttons.firstMatch.tap() }
    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
    private func tap(_ id: String) {
        let b = button(id)
        XCTAssertTrue(b.waitForExistence(timeout: 6), id)
        b.tap()
    }
    private func settings(_ link: String) { tab("设置"); tap(link) }
    private func reveal(_ e: XCUIElement) {
        for _ in 0..<6 {
            if e.exists && e.isHittable && e.frame.minY > 80 && e.frame.maxY < app.frame.maxY - 72 { return }
            if e.exists && e.frame.minY <= 80 { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(e.isHittable)
    }
    private func flip(_ id: String) {
        let toggle = app.switches[id].firstMatch
        reveal(toggle)
        let old = toggle.value as? String
        XCTAssertTrue(toggle.isEnabled)
        // SwiftUI exposes the full Form row as the switch. The control is
        // inset from the trailing edge, regardless of the row's width.
        let center = toggle.frame.width > 100
            ? toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -46, dy: 0))
            : toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()
        let changed = expectation(for: NSPredicate(format: "value == %@", old == "1" ? "0" : "1"), evaluatedWith: toggle)
        wait(for: [changed], timeout: 10)
    }
    private func saveWord(_ word: String) {
        let field = app.textFields["dictionarySearchField"]
        field.tap()
        if button("清除输入").exists { tap("清除输入") }
        field.typeText(word)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryResult-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap(); tap("dictionarySaveWord")
        XCTAssertEqual(button("dictionarySaveWord").label, "移出生词本")
        back()
    }

    func testQuickLanguageOffAndOnRestoresValidOutput() {
        start(["--fixture-module=quick"])
        settings("languagesSettingsLink"); flip("languageToggle-ko"); back()
        tab("翻译")
        let editor = app.textViews["sourceEditor"]
        editor.tap(); editor.typeText("오늘은 날씨가 정말 좋네요. 같이 산책하러 갈까요?")
        let output = app.staticTexts["quickOutput"]
        XCTAssertTrue(output.waitForExistence(timeout: 8))
        if button("完成").exists { tap("完成") }
        tap("quickCopy")
        shot("快速-韩语开启")
        settings("languagesSettingsLink"); flip("languageToggle-ko"); back()
        tab("翻译")
        XCTAssertTrue(app.staticTexts["quickNotice"].waitForExistence(timeout: 6))
        shot("快速-韩语关闭")
        settings("languagesSettingsLink"); flip("languageToggle-ko"); back()
        tab("翻译")
        let restored = output.waitForExistence(timeout: 6)
        shot("快速-韩语重新开启")
        XCTAssertTrue(restored, "设置中重新开启韩语，原文未变时应自动恢复译文")
    }

    func testPromptExampleAloneInsertsText() {
        start(); settings("promptSettingsLink")
        let editor = app.textViews["customPromptEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "")
        tap("insertPromptExampleButton")
        shot("模式提示词-点击示例")
        let first = editor.value as? String ?? ""
        let saveActive = button("savePromptButton").isEnabled
        if !first.isEmpty { tap("resetPromptButton") }
        XCTAssertEqual(editor.value as? String, "")
        editor.tap(); editor.typeText("Draft 1213"); tap("完成")
        XCTAssertTrue((editor.value as? String ?? "").contains("1213"))
        let example = button("insertPromptExampleButton")
        shot("模式提示词-示例前")
        example.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)
        let next = editor.value as? String ?? ""
        shot("模式提示词-原有草稿点示例后")
        XCTAssertTrue(first.contains("{target_language}") && saveActive && next.contains("{target_language}"), "点示例应填入示例且可以保存")
        tap("undoPromptReplacement")
        XCTAssertEqual(editor.value as? String, "Draft 1213")
    }

    func testDiscardChangesAndVariableList() {
        start(); settings("promptSettingsLink")
        let field = app.textViews["customPromptEditor"]
        field.tap(); field.typeText("Discard me"); tap("完成")
        tap("discardChangesButton"); shot("提示词-放弃确认")
        tap("放弃更改"); tap("promptSettingsLink")
        XCTAssertEqual(field.value as? String, "")
        let exp = button("可用变量")
        reveal(exp); exp.tap(); app.swipeUp()
        shot("提示词-变量")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS 'glossary'")).firstMatch.exists)
    }

    func testSpeedLogClearAndParentSummary() {
        start(["--fixture-speedlog"]); settings("dataSettingsLink")
        let link = button("speedLogLink")
        reveal(link); link.tap()
        tap("clearSpeedLog"); shot("速度记录-清除确认"); tap("清除记录")
        XCTAssertFalse(button("clearSpeedLog").waitForExistence(timeout: 1) && button("clearSpeedLog").isHittable)
        shot("速度记录-空状态"); back()
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        shot("缓存与记录-清除后")
        let summary = link.label + " " + (link.value as? String ?? "")
        XCTAssertTrue(summary.contains("暂无"), summary)
    }

    func testCacheAndClearHistory() {
        start(["--fixture-history"]); settings("dataSettingsLink")
        flip("translationCacheToggle"); flip("translationCacheToggle")
        tap("clearTranslationCache")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format:"label CONTAINS '临时缓存已清除'")).firstMatch.waitForExistence(timeout: 5))
        reveal(button("清空翻译记录")); tap("清空翻译记录"); shot("数据-清空确认"); tap("清空记录")
        let empty = expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: button("清空翻译记录"))
        wait(for: [empty], timeout: 5); back(); tab("翻译")
        XCTAssertTrue(app.descendants(matching: .any)["recentTranslationsEmpty"].firstMatch.waitForExistence(timeout: 6))
    }

    func testReviewAgainAndExportMenu() {
        start(["--fixture-dictionary-home"])
        saveWord("went"); saveWord("children")
        tap("openWordbook"); tap("导出生词本")
        XCTAssertTrue(button("导出 CSV").waitForExistence(timeout: 5))
        XCTAssertTrue(button("导出给 Anki").exists); shot("生词本-导出菜单")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.72)).tap()
        tap("wordbookReview")
        tap("reviewAgain"); shot("复习-还不熟")
        XCTAssertTrue(app.staticTexts["记住 0 / 2"].waitForExistence(timeout: 5))
        tap("reviewRemembered")
        XCTAssertTrue(app.staticTexts["记住 1 / 2"].waitForExistence(timeout: 5))
        tap("reviewRemembered")
        XCTAssertTrue(app.staticTexts["复习完了"].waitForExistence(timeout: 5))
        tap("完成"); tap("wordbookReview"); tap("关闭")
        XCTAssertTrue(button("wordbookReview").waitForExistence(timeout: 5))
    }

    func testImageCancelHasRecovery() {
        start(["--fixture-image","--fixture-layout","--fixture-reader-collapsed","--fixture-delayed"])
        app.segmentedControls["translationModePicker"].buttons["识图"].tap()
        tap("openCurrentImage")
        let cancel = app.buttons.matching(NSPredicate(format:"label == '取消' OR identifier == 'cancelImageModule'")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        cancel.tap()
        Thread.sleep(forTimeInterval: 1)
        shot("识图-取消后")
        tap("resumeImageTranslation")
        XCTAssertTrue(button("imageModuleRead").waitForExistence(timeout: 60))
        XCTAssertTrue(button("imageModuleRetranslate").isEnabled)
        tap("imageModuleRead")
        XCTAssertTrue(button("readerSource").waitForExistence(timeout: 8))
        shot("识图-继续后打开完整译文")
        app.navigationBars["阅读"].buttons["完成"].tap()
        tap("closeImageModule")
        XCTAssertTrue(button("openCurrentImage").waitForExistence(timeout: 5))
    }

    func testAddProviderAndModelCancel() {
        start(); settings("apiSettingsLink")
        tap("addProviderButton"); tap("cancelAddProvider")
        tap("provider-custom"); tap("addModelButton")
        let field = app.textFields["modelField"]
        field.tap(); field.typeText("test-cancel")
        tap("cancelAddModel"); XCTAssertTrue(button("addModelButton").waitForExistence(timeout: 5))
        XCTAssertFalse(button("model-test-cancel").exists)
        back(); shot("模型-取消添加")
        XCTAssertTrue(button("provider-custom").exists)
    }

    func testMorePreferencesLanguagesAndPacks() {
        start(); settings("basicSettingsLink")
        tap("languagesLink")
        XCTAssertFalse(app.switches["languageToggle-zh-Hans"].firstMatch.isEnabled)
        flip("languageToggle-ko"); back()
        flip("imageOverlayToggle")
        reveal(button("languagePacksLink")); tap("languagePacksLink")
        tap("languagePackSourcePicker"); tap("英语")
        tap("刷新状态")
        XCTAssertTrue(app.staticTexts["languagePackStatus"].label.contains("真机"))
        shot("本机语言包-更换原文"); back()
        flip("visualProofreadToggle"); flip("cleanScreenTextToggle")
        reveal(button("tonePicker")); tap("tonePicker"); tap("贴近原文")
        reveal(button("imageEnginePicker")); tap("imageEnginePicker"); tap("系统翻译")
        let glossary = app.descendants(matching:.any).matching(identifier: "glossaryField").firstMatch
        reveal(glossary); glossary.tap(); glossary.typeText("apple = fruit"); tap("完成"); back()
        tap("basicSettingsLink")
        reveal(glossary); shot("翻译偏好-返回后")
        XCTAssertTrue((glossary.value as? String ?? "").contains("fruit"))
        let engine = button("imageEnginePicker")
        XCTAssertTrue((engine.label + (engine.value as? String ?? "")).contains("系统翻译"))
    }

    func testImageLookupRetranslateAndSharePreview() {
        start(["--fixture-image","--fixture-layout","--fixture-reader-collapsed"])
        app.segmentedControls["translationModePicker"].buttons["识图"].tap()
        tap("openCurrentImage")
        XCTAssertTrue(button("imageModuleRead").waitForExistence(timeout: 45))
        tap("imageModuleLookUp")
        XCTAssertTrue(app.navigationBars["查词"].waitForExistence(timeout: 5))
        let token = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH 'dictionaryToken-'")).firstMatch
        if token.exists { token.tap() }
        shot("识图-查词"); app.navigationBars["查词"].buttons["完成"].tap()
        tap("imageModuleRetranslate")
        let ready = expectation(for: NSPredicate(format:"isEnabled == true"), evaluatedWith: button("imageModuleShare"))
        wait(for: [ready], timeout: 40)
        tap("imageModuleShare")
        XCTAssertTrue(button("分享带译文的图片").waitForExistence(timeout: 8))
        shot("识图-分享预览")
    }

    func testDictionaryHistoryClearAndWordbookFromSettings() {
        start(["--fixture-dictionary-home"])
        saveWord("went"); tap("清除输入")
        tap("clearDictionaryHistory"); tap("确认清除")
        let empty = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: button("dictionaryHistory-go"))
        wait(for:[empty], timeout: 5)
        if button("完成").exists { tap("完成") }
        if app.keyboards.firstMatch.exists {
            shot("词典-清空后的键盘")
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.40))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.96))
            start.press(forDuration: 0.08, thenDragTo: end)
            Thread.sleep(forTimeInterval: 1)
        }
        if app.keyboards.firstMatch.exists {
            tap("openWordbook")
            XCTAssertTrue(app.navigationBars["生词本"].waitForExistence(timeout: 6))
            back()
        }
        XCTAssertTrue(app.tabBars.buttons["设置"].isHittable, "切换前底部标签必须能点按")
        settings("dictionarySettingsLink")
        let wordbook = app.buttons.matching(NSPredicate(format: "label CONTAINS '生词本'")).firstMatch
        XCTAssertTrue(wordbook.waitForExistence(timeout: 5)); wordbook.tap()
        XCTAssertTrue(app.navigationBars["生词本"].waitForExistence(timeout: 5))
        shot("设置-词典-生词本"); back()
        reveal(button("清除最近查过"))
        for label in ["清除最近查过", "清除 AI 写的内容"] {
            let action = button(label)
            XCTAssertTrue(action.exists)
            if action.isEnabled {
                action.tap(); tap("确认清除")
                let disabled = expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: action)
                wait(for: [disabled], timeout: 5)
            }
        }
    }

    func testAllAccentChoices() {
        start(); settings("displaySettingsLink"); tap("appearanceSettingsLink")
        for name in ["blue","graphite","terracotta","olive","rose","custom"] {
            let b = button("accent-" + name)
            reveal(b); b.tap()
            XCTAssertEqual(b.value as? String, "已选", name)
        }
        let custom = app.descendants(matching:.any).matching(identifier: "customColorPicker").firstMatch
        reveal(custom); shot("主题色-自定义")
        custom.tap(); shot("主题色-系统选色面板")
    }

    func testBlockCancelDuringRequest() {
        start(["--fixture-image","--fixture-layout","--fixture-reader-collapsed","--fixture-delayed"])
        tap("translateButton")
        XCTAssertTrue(button("copyTranslation").waitForExistence(timeout: 120))
        app.showReadingPresentation()
        tap("reviewTranslationBlock-2")
        let submit = button("retranslateBlock")
        reveal(submit); submit.tap(); tap("cancelBlockRetranslation")
        XCTAssertTrue(app.navigationBars["核对译文"].exists)
        shot("核对-停止重译"); tap("closeTranslationReview")
        XCTAssertTrue(button("copyTranslation").waitForExistence(timeout: 6))
    }
}

extension Release250UITests {
    private func shareOnly(_ id:String) {
        start(); settings("fullScreenShortcutLink")
        reveal(button(id)); tap(id)
        let choice = app.descendants(matching:.any).matching(NSPredicate(format:"label == '快捷指令' OR label == '存储到“文件”' OR label == '拷贝' OR label == '复制'")).firstMatch
        let visible = choice.waitForExistence(timeout: 10)
        shot("安装分享-"+id)
        XCTAssertTrue(visible, "Share sheet missing")
    }
    func testDefaultTranslationSettingsEntry() throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Default translation requires iOS 18.4") }
        start(); settings("fullScreenShortcutLink")
        let entry = app.descendants(matching: .any)["defaultTranslationSettings"].firstMatch
        reveal(entry)
        XCTAssertTrue(entry.isHittable)
        entry.tap()
        let prefs = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertTrue(prefs.wait(for: .runningForeground, timeout: 15))
        let translation = prefs.staticTexts.matching(NSPredicate(format: "label IN %@", ["翻译","Translation"])).firstMatch
        let listed = prefs.staticTexts.matching(NSPredicate(format: "label IN %@", ["读屏","Screenreader", "读屏翻译"])).firstMatch
        let chooser = prefs.navigationBars.matching(NSPredicate(format: "identifier CONTAINS '默认翻译' OR identifier CONTAINS 'Default Translation' OR label CONTAINS '默认翻译' OR label CONTAINS 'Default Translation'")).firstMatch
        // Settings may resume the chooser, the defaults list, Apps, or its root.
        if !chooser.exists && !translation.waitForExistence(timeout: 4) && !chooser.exists {
            let defaults = prefs.staticTexts.matching(NSPredicate(format: "label IN %@", ["默认App", "默认 App", "Default Apps"])).firstMatch
            if !defaults.exists {
                let apps = prefs.staticTexts.matching(NSPredicate(format: "label IN %@", ["App", "Apps"])).firstMatch
                for _ in 0..<5 where !apps.isHittable { prefs.swipeUp() }
                XCTAssertTrue(apps.isHittable)
                apps.tap()
            }
            XCTAssertTrue(defaults.waitForExistence(timeout: 6))
            defaults.tap()
        }
        if !chooser.exists {
            XCTAssertTrue(translation.waitForExistence(timeout: 6))
            translation.tap()
        }
        XCTAssertTrue(listed.waitForExistence(timeout: 8))
        let tree = XCTAttachment(string: prefs.debugDescription)
        tree.name = "翻译偏好界面"; tree.lifetime = .keepAlways; add(tree)
        let capture = XCTAttachment(screenshot: prefs.screenshot())
        capture.name = "默认翻译系统列表"; capture.lifetime = .keepAlways; add(capture)
        app.activate()
    }

    func testTranslateSelectedTextWithDefaultProvider() throws {
        guard #available(iOS 18.4, *) else { throw XCTSkip("Default translation requires iOS 18.4") }
        start()
        let editor = app.textViews["sourceEditor"]
        editor.tap()
        editor.typeText("London")
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.12)).doubleTap()
        let inline = app.menuItems.matching(NSPredicate(format: "label IN %@", ["翻译", "Translate"])).firstMatch
        let expanded = app.cells.buttons.containing(.image, identifier: "translate").firstMatch
        for _ in 0..<4 where !inline.isHittable && !expanded.isHittable {
            let more = app.buttons.matching(NSPredicate(format: "label IN %@", ["前进", "Forward", "更多", "显示更多项目", "More", "Show more items", "显示更多"])).firstMatch
            if more.waitForExistence(timeout: 2) { more.tap() } else { break }
        }
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "选词翻译菜单"; tree.lifetime = .keepAlways; add(tree)
        shot("选词翻译入口")
        let translate = inline.isHittable ? inline : expanded
        XCTAssertTrue(translate.waitForExistence(timeout: 4))
        translate.tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let ai = app.segmentedControls.buttons["DeepSeek"].firstMatch
        let confirmation = NSPredicate(format: "label IN %@", ["继续", "Continue"])
        let buttons = [app!, system].map { $0.buttons.matching(confirmation).firstMatch }
        let deadline = Date().addingTimeInterval(16)
        var presented = false
        while Date() < deadline {
            if ai.exists { presented = true; break }
            // The first-use prompt can appear in either hierarchy after the sheet opens.
            for allow in buttons {
                if Date() >= deadline { break }
                if allow.exists && allow.isHittable {
                    allow.tap()
                    break
                }
            }
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.25)))
        }
        let hierarchy = XCTAttachment(string: app.debugDescription + "\n" + system.debugDescription)
        hierarchy.name = "默认翻译扩展层级"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        shot("默认翻译扩展")
        XCTAssertTrue(presented)
        XCTAssertTrue(app.staticTexts["London"].firstMatch.exists)
        ai.tap()
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 5))
        let close = app.buttons.matching(NSPredicate(format: "label IN %@", ["关闭", "Close"])).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(ai.waitForNonExistence(timeout: 8))
    }

    func testSelectedTextShareExtension() {
        start(["--fixture-popup"])
        XCTAssertTrue(button("copyTranslation").waitForExistence(timeout: 10))
        tap("translationActions"); tap("分享译文")
        let share = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["读屏", "用读屏翻译", "Screenreader"])).firstMatch
        if !share.waitForExistence(timeout: 6) {
            let more = app.cells.matching(NSPredicate(format: "label IN %@", ["更多", "More"])).firstMatch
            if more.exists { more.tap() }
        }
        shot("共享入口")
        XCTAssertTrue(share.waitForExistence(timeout: 6))
        share.tap()
        let picker = app.segmentedControls.buttons["DeepSeek"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 5))
        shot("共享翻译密钥")
        app.segmentedControls.buttons["系统翻译"].firstMatch.tap()
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["selectionClose"].firstMatch.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
    }

    func testShortcutGuideMatchesInstalledExtensions() {
        let distribution = ProcessInfo.processInfo.environment["READER_DISTRIBUTION"] ?? "full"
        start()
        settings("fullScreenShortcutLink")
        if #available(iOS 26, *) { reveal(button("importTextCardShortcut")) }
        let provider = app.descendants(matching: .any)["defaultTranslationSettings"].firstMatch
        if #available(iOS 18.4, *), distribution == "full" {
            reveal(provider)
        } else {
            XCTAssertFalse(provider.exists)
        }
        let help = app.cells.buttons["不能截屏时怎么翻译？"].firstMatch
        reveal(help)
        help.tap()
        let copy = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '复制文字后'")).firstMatch
        reveal(copy)
        let share = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '选中文字后点共享'")).firstMatch
        XCTAssertEqual(share.exists, distribution != "lite")
        shot("安装包可用入口-" + distribution)
    }

    func testInstallClipboardOrFindShareHelp() {
        if #available(iOS 26, *) {
            shareOnly("importTextCardShortcut")
        } else {
            start(); settings("fullScreenShortcutLink")
            checkGroups([("不能截屏时怎么翻译？", "选中文字后")])
        }
    }
    func testInstallMainToShareSheet() { shareOnly("importMainShortcut") }
    func testInstallQuickToShareSheet() { shareOnly("importQuickShortcut") }
    func testInstallImageToShareSheet() { shareOnly("importImageShortcut") }

    func testPhotosPickerCancellationForEachModule() {
        start()
        for module in ["AI","快速","识图"] {
            app.segmentedControls["translationModePicker"].buttons[module].tap()
            tap("choosePhoto")
            let cancel = app.buttons.matching(NSPredicate(format:"label IN %@",["取消","Cancel","关闭","Close"])).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 15))
            // During Photos' initial loading transition the dismiss button can
            // already exist, while a tap is ignored. The app beneath the sheet
            // also remains in the accessibility tree on some iOS releases.
            let loading = app.activityIndicators.firstMatch
            XCTAssertTrue(loading.waitForNonExistence(timeout: 15))
            XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 8))
            shot("选照片-" + module)
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
            let selected = app.segmentedControls["translationModePicker"].buttons[module]
            XCTAssertTrue(selected.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertTrue(button("choosePhoto").waitForExistence(timeout: 8))
            XCTAssertTrue(selected.isSelected)
        }
    }
    func testQuickLinksToImageAndReturns() {
        start(["--fixture-image","--fixture-layout","--fixture-reader-collapsed"])
        app.segmentedControls["translationModePicker"].buttons["快速"].tap()
        XCTAssertTrue(button("quickToImage").waitForExistence(timeout: 8))
        tap("quickToImage")
        XCTAssertTrue(button("imageModuleRead").waitForExistence(timeout: 45))
        shot("快速-在原图上看")
        tap("closeImageModule")
        XCTAssertTrue(app.segmentedControls["translationModePicker"].buttons["快速"].isSelected)
    }
    func testEntrySpeakToggleStarSynonymsAndRegenerate() {
        start(["--fixture-dictionary-home"])
        let field = app.textFields["dictionarySearchField"]
        field.tap(); field.typeText("went")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryResult-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6)); row.tap()
        tap("dictionarySpeak"); tap("dictionarySaveWord"); tap("dictionarySaveWord")
        XCTAssertEqual(button("dictionarySaveWord").label,"加入生词本")
        tap("dictionaryAI-synonyms")
        let answer = app.staticTexts["dictionaryAIText"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 15))
        reveal(button("dictionaryAIRegenerate")); tap("dictionaryAIRegenerate")
        XCTAssertTrue(answer.waitForExistence(timeout: 15)); shot("近义词-重新生成")
    }
    private func exportFile(_ label:String) {
        start(["--fixture-dictionary-home"])
        saveWord("went"); tap("openWordbook"); tap("导出生词本"); tap(label)
        let share = app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS '读屏生词本' OR label CONTAINS '存储到' OR label == '拷贝' OR label == '复制'")).firstMatch
        let presented = share.waitForExistence(timeout: 12)
        shot("生词本-"+label)
        XCTAssertTrue(presented)
    }
    func testExportCSVToSheet() { exportFile("导出 CSV") }
    func testExportAnkiToSheet() { exportFile("导出给 Anki") }
}

extension Release250UITests {
    func testProgressResumeThenShareTranslation() {
        start(["--fixture-delayed"])
        let field = app.textViews["sourceEditor"]
        field.tap(); field.typeText("Please translate the weather forecast."); tap("完成")
        tap("translateButton")
        XCTAssertTrue(app.navigationBars["译文"].waitForExistence(timeout: 4))
        back(); tap("resumeTranslation")
        XCTAssertTrue(app.navigationBars["译文"].waitForExistence(timeout: 4))
        XCTAssertTrue(button("copyTranslation").waitForExistence(timeout: 20))
        tap("translationActions"); tap("分享译文")
        let choice = app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS '存储到' OR label == '拷贝' OR label == '复制' OR label == 'Copy'")).firstMatch
        let presented = choice.waitForExistence(timeout: 10)
        shot("译文-继续查看进度后分享"); XCTAssertTrue(presented)
    }
    private func checkGroups(_ items:[(String,String)]) {
        for (title, copy) in items {
            let exp = app.cells.buttons.matching(NSPredicate(format:"label == %@",title)).firstMatch
            reveal(exp); exp.tap()
            let text = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",copy)).firstMatch
            if !text.waitForExistence(timeout: 2) { app.swipeUp() }
            XCTAssertTrue(text.waitForExistence(timeout: 3),title)
            if !exp.isHittable || exp.frame.minY < 90 { app.swipeDown() }
            exp.tap()
        }
    }
    func testAllUsageGuideSectionsThenShortcutGuide() {
        start(); settings("usageGuideLink")
        checkGroups([("三个模块","苹果的系统翻译"),("语言","支持中文"),("词典","打开 App 先是"),("文字与图片","获取剪贴板"),("阅读与记录","译文支持滚动"),("提示词与隐私","分别设置简洁")])
        reveal(button("actionButtonInstructionsLink")); tap("actionButtonInstructionsLink")
        XCTAssertTrue(button("importMainShortcut").waitForExistence(timeout: 5)); shot("使用说明-操作按钮")
        back(); XCTAssertTrue(app.navigationBars["使用说明"].waitForExistence(timeout: 4))
    }
    func testAllShortcutHelpSectionsAndOpenShortcuts() {
        start(); settings("fullScreenShortcutLink")
        checkGroups([("选了 AI，按下却用了快速？","还没在"),("快速译成了别的语言？","默认译成手机"),("原文、关闭与停止","全文窗口按截图"),("灵动岛上的“读屏”什么时候收起？","读屏会把"),("AI 的排版","排版精细度"),("识别到没开启或不支持的语言","快速会停下"),("找不到 App，或总让选图片？","先打开一次读屏")])
        let link = app.descendants(matching:.any)["openShortcutsFromGuide"].firstMatch
        reveal(link); shot("操作按钮-常见问题"); link.tap()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        XCTAssertTrue(shortcuts.wait(for: .runningForeground, timeout: 10))
        app.activate()
        XCTAssertTrue(app.navigationBars["操作按钮"].waitForExistence(timeout: 5))
    }
}

extension Release250UITests {
    private func selectLanguage(_ control: String, _ code: String, title: String) {
        tap(control)
        let item = button(control + "-" + code)
        if item.waitForExistence(timeout: 2) { item.tap() }
        else { tap(title) }
    }

    private func waitForLanguage(_ control: String, _ title: String) {
        let element = button(control)
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        let expectation = expectation(for: NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", title, title),
                                      evaluatedWith: element)
        wait(for: [expectation], timeout: 12)
    }

    private func checkCompletedReader(_ text: String) {
        XCTAssertTrue(button("readerStop").waitForNonExistence(timeout: 65))
        XCTAssertTrue(button("readerDiscard").waitForNonExistence(timeout: 4))
        XCTAssertFalse(button("readerApply").exists)
        waitForLanguage("readerTarget", "日语")
        let title = app.staticTexts.matching(NSPredicate(format: "label == '日语'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        let output = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 8), text)
        tap("copyTranslation")
        let copy = button("copyTranslation")
        XCTAssertEqual(copy.value as? String, "已复制")
    }

    func testPopupQuickCancelSameLanguageAndRetry() {
        start(["--fixture-popup"])
        waitForLanguage("readerSource", "英语")
        waitForLanguage("readerTarget", "中文")
        selectLanguage("readerTarget", "en", title: "英语")
        XCTAssertTrue(button("readerShowOriginal").waitForExistence(timeout: 5))
        XCTAssertFalse(button("readerApply").exists)
        tap("readerShowOriginal")
        XCTAssertTrue(app.staticTexts["translationSource-0"].waitForExistence(timeout: 5))
        shot("快速弹窗-同语种")
        tap("readerDiscard")
        waitForLanguage("readerTarget", "中文")
        selectLanguage("readerSource", "en", title: "英语")
        selectLanguage("readerTarget", "ja", title: "日语")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '列车十点到达'")).firstMatch.exists)
        tap("readerApply")
        checkCompletedReader("［日语］")
        shot("快速弹窗-重译为日语")
        tap("closeReaderPopup")
        XCTAssertTrue(button("readerTarget").waitForNonExistence(timeout: 6))
    }

    func testPopupLargeTextAndDarkAppearance() {
        start(["--fixture-popup", "--fixture-dark", "-UIPreferredContentSizeCategoryName",
               "UICTContentSizeCategoryAccessibilityXXXL"])
        let source = button("readerSource"), target = button("readerTarget")
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertFalse(source.frame.intersects(target.frame))
        XCTAssertGreaterThanOrEqual(source.frame.minX, 0)
        XCTAssertLessThanOrEqual(target.frame.maxX, app.frame.width)
        shot("弹窗-深色超大字")
        selectLanguage("readerTarget", "ja", title: "日语")
        reveal(button("readerApply"))
        tap("readerApply")
        XCTAssertTrue(button("readerStop").waitForNonExistence(timeout: 30))
        XCTAssertTrue(button("readerApply").waitForNonExistence(timeout: 10))
        tap("closeReaderPopup")
    }

    func testReaderAIReplacesOnlyConfirmedSelection() {
        start(["--fixture-delayed"])
        let field = app.textViews["sourceEditor"]
        field.tap(); field.typeText("Please translate the weather forecast."); tap("完成")
        tap("translateButton")
        XCTAssertTrue(button("readerSource").waitForExistence(timeout: 35))
        selectLanguage("readerTarget", "ja", title: "日语")
        selectLanguage("readerSource", "en", title: "英语")
        shot("AI弹窗-确认前")
        tap("readerApply")
        tap("readerStop")
        tap("readerDiscard")
        waitForLanguage("readerTarget", "中文")
        selectLanguage("readerTarget", "ja", title: "日语")
        tap("readerApply")
        checkCompletedReader("こんにちは")
        shot("AI弹窗-重译后")
    }

    func testImageReadingLanguageChange() {
        start(["--fixture-image", "--fixture-layout", "--fixture-reader-collapsed"])
        app.segmentedControls["translationModePicker"].buttons["识图"].tap()
        tap("openCurrentImage")
        XCTAssertTrue(button("imageModuleRead").waitForExistence(timeout: 45))
        tap("imageModuleRead")
        XCTAssertTrue(button("readerSource").waitForExistence(timeout: 8))
        selectLanguage("readerSource", "en", title: "英语")
        selectLanguage("readerTarget", "ja", title: "日语")
        tap("readerApply")
        checkCompletedReader("朝食メニュー")
        shot("识图阅读-指定原文和译文")
    }

    func testHistoryDetailLanguagePersistsOnOneRow() {
        start(["--fixture-history"])
        app.openTranslationHistory()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'"))
        XCTAssertEqual(rows.count, 3)
        let id = rows.firstMatch.identifier
        rows.firstMatch.tap()
        waitForLanguage("readerTarget", "中文")
        selectLanguage("readerSource", "en", title: "英语")
        selectLanguage("readerTarget", "ja", title: "日语")
        tap("readerApply")
        checkCompletedReader("こんにちは")
        back()
        XCTAssertTrue(app.navigationBars["翻译记录"].waitForExistence(timeout: 6))
        XCTAssertEqual(rows.count, 3)
        tap(id)
        waitForLanguage("readerSource", "英语")
        waitForLanguage("readerTarget", "日语")
        shot("历史-重开原记录")
    }

    func testShortcutLanguageToggleRoundTrip() {
        start()
        settings("fullScreenShortcutLink")
        let toggle = app.switches["actionLanguageToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        flip("actionLanguageToggle")
        back()
        tap("fullScreenShortcutLink")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")
        shot("弹窗选语言-开关")
        flip("actionLanguageToggle")
    }
}

extension Release250UITests {
    func testDirectLanguageLinkStartsOnce() {
        start(["--fixture-popup", "--fixture-popup-japanese"])
        waitForLanguage("readerTarget", "日语")
        checkCompletedReader("［日语］")
        shot("指定日语自动重译")
        tap("closeReaderPopup")
    }

    func testPopupReviewAndBusyExclusion() {
        start(["--fixture-popup", "--fixture-popup-block", "--fixture-delayed"])
        let review = button("reviewTranslationBlock-1")
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.tap()
        XCTAssertTrue(app.navigationBars["核对译文"].waitForExistence(timeout: 6))
        shot("弹窗三级核对")
        tap("closeTranslationReview")
        selectLanguage("readerTarget", "ja", title: "日语")
        tap("readerApply")
        XCTAssertTrue(button("readerStop").waitForExistence(timeout: 5))
        XCTAssertFalse(review.isEnabled)
        tap("readerStop"); tap("readerDiscard")
        XCTAssertTrue(review.isEnabled)
        tap("closeReaderPopup")
    }

    func testCustomProviderKeepsDraftBetweenSegments() {
        start(); settings("apiSettingsLink"); tap("addProviderButton")
        let picker = app.segmentedControls["addProviderMode"]
        picker.buttons["自定义"].tap()
        let name = app.textFields["providerNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 6)); name.tap(); name.typeText("Test251")
        if button("完成").exists { tap("完成") }
        tap("显示密钥"); XCTAssertTrue(app.textFields["apiKeyField"].exists); tap("隐藏密钥")
        picker.buttons["预设"].tap(); picker.buttons["自定义"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        XCTAssertEqual(name.value as? String, "Test251")
        shot("供应商保留草稿"); tap("cancelAddProvider")
    }

    func testSystemProgressCancelAndResume() {
        start(["--fixture-image", "--fixture-image-system", "--fixture-layout", "--fixture-system-progress"])
        app.segmentedControls["translationModePicker"].buttons["识图"].tap()
        tap("openCurrentImage")
        let parts = app.staticTexts["systemParts"]
        XCTAssertTrue(parts.waitForExistence(timeout: 60))
        XCTAssertTrue(parts.label.contains("1 / 3"))
        shot("本机翻译分段进度"); tap("cancelSystemTranslation")
        tap("resumeImageTranslation")
        XCTAssertTrue(parts.waitForExistence(timeout: 30))
        tap("cancelSystemTranslation"); tap("closeImageModule")
    }

    func testInlineOverlayAndZoomControls() {
        start(["--fixture-popup", "--fixture-image-overlay", "--fixture-reader-collapsed"])
        XCTAssertTrue(button("copyTranslation").waitForExistence(timeout: 12))
        let picker = app.segmentedControls["translationPresentationPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        picker.buttons["原图直译"].tap()
        let original = button("imageOriginalToggle")
        reveal(original); original.tap()
        XCTAssertEqual(original.value as? String, "原图")
        original.tap()
        tap("expandImageTranslation")
        tap("zoomOriginalToggle"); shot("全屏原图"); tap("zoomOriginalToggle")
        tap("closeImageTranslation")
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        XCTAssertEqual(original.value as? String, "译文")
        let overflow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'expandImageText-'")).firstMatch
        reveal(overflow); overflow.tap()
        XCTAssertTrue(app.navigationBars["核对译文"].waitForExistence(timeout: 5))
        shot("内嵌原图展开长译文"); tap("closeTranslationReview")
        tap("closeReaderPopup")
    }
}

extension Release250UITests {
    func testHistoryLimitAndMinimumTwoLanguages() {
        start(["--fixture-history-limit"]); settings("dataSettingsLink")
        let limit = button("historyLimitPicker")
        reveal(limit); limit.tap(); tap("10 条")
        shot("缩减记录确认")
        tap("删除较早的 2 条")
        let changed = expectation(for: NSPredicate(format: "label CONTAINS '10' OR value CONTAINS '10'"), evaluatedWith: limit)
        wait(for: [changed], timeout: 8)
        back(); tap("dataSettingsLink")
        reveal(limit)
        XCTAssertTrue(limit.label.contains("10") || (limit.value as? String ?? "").contains("10"))
        back(); tap("languagesSettingsLink"); flip("languageToggle-ja")
        XCTAssertFalse(app.switches["languageToggle-en"].firstMatch.isEnabled)
        flip("languageToggle-ja")
        XCTAssertTrue(app.switches["languageToggle-en"].firstMatch.isEnabled)
    }

    func testPromptContinueEditingAndSaveOnExit() {
        start(); settings("promptSettingsLink")
        let editor = app.textViews.firstMatch
        editor.tap(); editor.typeText("Keep this 251"); tap("完成")
        tap("discardChangesButton"); tap("继续编辑")
        XCTAssertTrue((editor.value as? String ?? "").contains("Keep this 251"))
        tap("discardChangesButton")
        let save = app.alerts.buttons["保存"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 6)); save.tap()
        tap("promptSettingsLink")
        XCTAssertTrue((editor.value as? String ?? "").contains("Keep this 251"))
    }

    func testOCRCandidateAndDiscard() {
        start(["--fixture-image", "--fixture-vertical", "--fixture-ocr-candidate"])
        tap("recognizeOnly")
        XCTAssertTrue(app.navigationBars["复核不确定文字"].waitForExistence(timeout: 45))
        let menu = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'ocrAlternatives-'")).firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 6))
        let itemID = String(menu.identifier.dropFirst("ocrAlternatives-".count))
        menu.tap()
        shot("复核候选菜单")
        tap("修正候选文字")
        let draft = app.descendants(matching: .any).matching(identifier: "reviewText-" + itemID).firstMatch
        XCTAssertEqual(draft.value as? String, "修正候选文字")
        XCTAssertFalse(button("applyOCRReview").isEnabled)
        tap("取消"); tap("继续编辑")
        XCTAssertEqual(draft.value as? String, "修正候选文字")
        tap("取消"); tap("放弃修改")
        XCTAssertTrue(app.textViews["sourceEditor"].waitForExistence(timeout: 5))
        XCTAssertFalse((app.textViews["sourceEditor"].value as? String ?? "").contains("修正候选文字"))
    }

    func testReaderRetranslationRetryAfterFailure() {
        start(["--fixture-popup", "--fixture-popup-block", "--fixture-error"])
        selectLanguage("readerTarget", "ja", title: "日语")
        tap("readerApply")
        for attempt in 0..<2 {
            let retry = button("readerApply")
            let ready = expectation(for: NSPredicate(format: "label == '重试'"), evaluatedWith: retry)
            wait(for: [ready], timeout: 20)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '列车十点到达'")).firstMatch.exists)
            if attempt == 0 { retry.tap() }
        }
        tap("readerDiscard"); waitForLanguage("readerTarget", "中文")
        tap("closeReaderPopup")
    }

    func testAccessibilitySettingsMenus() {
        start(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        tab("设置")
        reveal(button("displaySettingsLink")); tap("displaySettingsLink")
        for (link, picker) in [("readerSettingsLink", "readerSpacingPicker"), ("appearanceSettingsLink", "appearancePicker"), ("promptSettingsLink", "promptModePicker")] {
            if link == "promptSettingsLink" { back() }
            reveal(button(link)); tap(link)
            let control = button(picker)
            reveal(control)
            XCTAssertGreaterThan(control.frame.width, 0)
            XCTAssertLessThanOrEqual(control.frame.maxX, app.frame.width + 1)
            shot("超大字号-" + picker); back()
        }
    }
}

extension Release250UITests {
    func testFullReaderCanRetranslateWithoutLosingComparison() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive result cards need iOS 26") }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-test", "--fixture-popup", "--fixture-full-reader", "--fixture-reader", "--fixture-reader-collapsed"]
        app.launch()
        let page = app.webViews.firstMatch
        let compare = page.staticTexts["对照原文"]
        XCTAssertTrue(compare.waitForExistence(timeout: 18))
        XCTAssertTrue(app.buttons["readerShare"].exists)
        let line = page.staticTexts["The train arrives at ten."]
        XCTAssertFalse(line.exists)
        compare.tap()
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        shot("全文-逐行阅读")
        let menu = page.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '切换语言'")).firstMatch
        menu.tap()
        let japanese = page.links.matching(NSPredicate(format: "label CONTAINS '译成日语'")).firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 5))
        japanese.tap()
        XCTAssertTrue(page.staticTexts["日语注音"].waitForExistence(timeout: 15))
        XCTAssertTrue(line.waitForExistence(timeout: 5), "对照选择应在重译后保留")
        // WebKit exposes ruby base words as separate accessibility elements.
        XCTAssertTrue(page.staticTexts.matching(NSPredicate(format: "label CONTAINS '→ 日语'")).firstMatch.exists)
        XCTAssertFalse(page.staticTexts["列车十点到达。"].exists)
        shot("全文-原地重译")
        menu.tap()
        page.links.matching(NSPredicate(format: "label CONTAINS '指定原文和译文语言'")).firstMatch.tap()
        XCTAssertTrue(button("readerSource").waitForExistence(timeout: 6))
        selectLanguage("readerSource", "en", title: "英语")
        selectLanguage("readerTarget", "zh-Hans", title: "中文")
        tap("readerApply")
        XCTAssertTrue(page.staticTexts.matching(NSPredicate(format: "label CONTAINS '［中文］'")).firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        tap("readerMore")
        XCTAssertTrue(app.buttons["originalPairsToggle"].waitForExistence(timeout: 8))
    }
}

extension Release250UITests {
    func testStepThreeCancelSmallerHistoryLimitPreservesRows() {
        start(["--fixture-history-limit"])
        settings("dataSettingsLink")
        let limit = button("historyLimitPicker")
        reveal(limit)
        let previous = limit.value as? String
        for _ in 0..<2 {
            limit.tap()
            tap("10 条")
            XCTAssertTrue(button("删除较早的 2 条").waitForExistence(timeout: 6))
            tap("取消")
            XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 6))
            XCTAssertEqual(limit.value as? String, previous)
        }
        shot("取消后保留十二条")
    }

    func testStepThreeProviderDraftSurvivesScreenshotHandoff() {
        start(["--fixture-handoff", "--fixture-image-system"])
        settings("apiSettingsLink")
        tap("addProviderButton")
        app.segmentedControls["addProviderMode"].buttons["自定义"].tap()
        let name = app.textFields["providerNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        name.tap()
        name.typeText("Draft300")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        XCTAssertTrue(app.staticTexts["pendingImageEditor"].waitForExistence(timeout: 10))
        XCTAssertEqual(name.value as? String, "Draft300")
        shot("外部截图等待模型草稿")
        tap("cancelAddProvider")
        XCTAssertTrue(button("closeImageModule").waitForExistence(timeout: 15))
    }

    func testStepThreeAX5ReducedDarkGuideAndReadingPreview() {
        start(["--fixture-dark", "--fixture-reduced", "-UIPreferredContentSizeCategoryName",
               "UICTContentSizeCategoryAccessibilityXXXL"])
        tab("设置")
        let guide = button("fullScreenShortcutLink")
        reveal(guide)
        guide.tap()
        let module = app.descendants(matching: .any).matching(identifier: "actionButtonCurrentModule").firstMatch
        XCTAssertTrue(module.waitForExistence(timeout: 8))
        reveal(module)
        XCTAssertTrue(module.label.contains("跟随翻译页"))
        XCTAssertLessThanOrEqual(module.frame.maxX, app.frame.width)
        shot("AX5-减少动效与透明度-操作按钮")
        back()
        let display = button("displaySettingsLink")
        reveal(display)
        display.tap()
        reveal(button("readerSettingsLink"))
        tap("readerSettingsLink")
        let compact = app.switches["cardCompactScale"].firstMatch
        reveal(compact)
        XCTAssertTrue(compact.isEnabled)
        let preview = app.scrollViews["readerPreview"].firstMatch
        reveal(preview)
        XCTAssertTrue(preview.isHittable)
        XCTAssertLessThanOrEqual(preview.frame.maxX, app.frame.width)
        shot("AX5-阅读设置")
        let table = app.scrollViews["readerTablePreview"].firstMatch
        for _ in 0..<8 where !table.isHittable { preview.swipeUp() }
        XCTAssertTrue(table.isHittable)
        let amount = app.staticTexts["960 円"].firstMatch
        for _ in 0..<4 where !amount.isHittable { table.swipeLeft() }
        XCTAssertTrue(amount.exists)
        shot("AX5-阅读宽表")
    }

    func testStepThreeLandscapeInputAndKeyboardDismissal() {
        start(["--fixture-reduced"])
        defer {
            XCUIDevice.shared.orientation = .portrait
            waitForPortrait()
        }
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeText("Tea")
        XCUIDevice.shared.orientation = .landscapeLeft
        let deadline = Date().addingTimeInterval(10)
        while app.frame.width <= app.frame.height && Date() < deadline {
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.1)))
        }
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        if button("完成").isHittable { tap("完成") }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let scroll = app.scrollViews["translationScroll"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let action = button("translateButton")
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "横屏收键盘后"; tree.lifetime = .keepAlways; add(tree)
        // Drag in the outer scroll view's padding, clear of the editor and both bars.
        let bounds = scroll.frame
        let edge = (editor.frame.minX - bounds.minX - 8) / bounds.width
        for _ in 0..<5 where !action.isHittable {
            let from = scroll.coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.75))
            let to = scroll.coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.30))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(action.isHittable)
        XCTAssertTrue(action.isEnabled)
        XCTAssertLessThanOrEqual(action.frame.maxX, app.frame.width)
        shot("浅色-横屏主操作")
        action.tap()
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 15))
    }
}

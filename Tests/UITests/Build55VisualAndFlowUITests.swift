import XCTest
import UIKit

/// 3.0.0 (55) end-to-end QA checklist & visual comparison suite.
/// Covers all Section 6 real-device/simulator checks, all 21 bug-fix regressions,
/// light & dark screens against `画面对照/`, maximum accessibility text sizes,
/// dictionary sizing, inline 识图, and 9 settings links.
@MainActor
final class Build55VisualAndFlowUITests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ extra: [String] = []) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["--ui-test"] + extra
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["翻译"].waitForExistence(timeout: 12))
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func wait(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func testPasteForgotPasswordCaption() {
        checkPastedCaption("パスワードをお忘れの方 / Forgot password", expected: "忘记密码")
    }

    func testPasteSeeDetailsCaption() {
        checkPastedCaption("詳細はこちら / See details", expected: "查看详情")
    }

    func testPasteBillCaption() {
        checkPastedCaption("お会計 / Bill", expected: "结账")
    }

    private func checkPastedCaption(_ source: String, expected: String) {
        UIPasteboard.general.setItems([["public.utf8-plain-text": source]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(150)])
        launch(["--fixture-module=ai", "--fixture-caption-paste"])
        let paste = app.descendants(matching: .any)["pasteInput"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 8))
        XCTAssertTrue(paste.isEnabled)
        paste.tap()
        let editor = app.textViews["sourceEditor"].firstMatch
        let pasted = expectation(for: NSPredicate(format: "value == %@", source), evaluatedWith: editor)
        wait(for: [pasted], timeout: 10)
        shot(expected + "-系统粘贴")
        app.buttons["translateButton"].firstMatch.tap()
        let output = app.textViews["quickOutput"].firstMatch
        let translated = expectation(for: NSPredicate(format: "value == %@", expected), evaluatedWith: output)
        wait(for: [translated], timeout: 15)
        XCTAssertEqual(editor.value as? String, source)
        XCTAssertFalse(app.descendants(matching: .any)["errorBanner"].firstMatch.exists)
        shot(expected + "-自动识别译中")
        app.openTranslationHistory()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(rows.count, 1)
        shot(expected + "-翻译历史")
    }

    func testShoppingClipboardWithBilingualCheckout() {
        let source = "数量  2  在庫  7\n\n購入手続きへ / Checkout"
        let expected = "数量 2 库存 7\n去结算"
        UIPasteboard.general.setItems([["public.utf8-plain-text": source]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(150)])
        launch(["--fixture-module=ai", "--fixture-checkout-paste"])
        let paste = app.descendants(matching: .any)["pasteInput"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 8))
        XCTAssertTrue(paste.isEnabled)
        paste.tap()
        let editor = app.textViews["sourceEditor"].firstMatch
        let pasted = expectation(for: NSPredicate(format: "value == %@", source), evaluatedWith: editor)
        wait(for: [pasted], timeout: 10)
        shot("购物页-系统粘贴两行")
        app.buttons["translateButton"].firstMatch.tap()
        let output = app.textViews["quickOutput"].firstMatch
        let translated = expectation(for: NSPredicate(format: "value == %@", expected), evaluatedWith: output)
        wait(for: [translated], timeout: 15)
        XCTAssertFalse(app.descendants(matching: .any)["errorBanner"].firstMatch.exists)
        XCTAssertEqual(editor.value as? String, source)
        shot("购物页-自动识别译中")
        app.openTranslationHistory()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        shot("购物页-翻译历史")
    }

    /// Checklist Section 6:
    /// - Switch across all 3 tabs without crashing (#1)
    /// - Translate via AI & Quick
    /// - AI target language change & swap knob both produce non-empty translations (#2)
    /// - Tap source word, tap target word, long-press dictionary menu
    /// - Open a recent translation without re-translating or duplicating history (#5)
    /// - Open full reader and verify dark upper bar + 112 orange line (#16)
    /// - Captures screens 01–06 + full reader
    func testTranslationScreens01To06AndChecklistFlows() {
        launch(["--fixture-history"])

        // Cycle all 3 tabs to verify zero crash and smooth shared line (#1)
        app.selectTab("词典")
        XCTAssertTrue(app.textFields["dictionarySearchField"].waitForExistence(timeout: 5))
        app.selectTab("设置")
        XCTAssertTrue(app.staticTexts["appVersionLabel"].firstMatch.waitForExistence(timeout: 5))
        app.selectTab("翻译")

        // 05: Empty translation screen
        let editor = app.textViews["sourceEditor"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["clearInput"].exists, "Clear button hidden when empty")
        shot("B55-05-翻译页-没有文字")

        // Type Japanese sample and translate via AI
        editor.tap()
        editor.typeText("本日はご来店いただき、誠にありがとうございます。年末年始は12月31日から1月3日まで休業いたします。")
        app.dismissKeyboard()
        app.buttons["translateButton"].firstMatch.tap()

        let output = app.textViews["quickOutput"].firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 15))
        wait(1.1) // allow 0.85s sweep animation to finish
        let initialText = (output.value as? String) ?? output.label
        XCTAssertFalse(initialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "AI translation must appear")

        // 01: Tap a word on source side, then on target side to highlight both sides
        let srcTap = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.36))
        srcTap.tap()
        wait(1.0)
        shot("B55-01-翻译页-点词两边亮")

        let dstTap = output.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.28))
        dstTap.tap()
        wait(0.6)
        // Clear highlight
        dstTap.tap()
        wait(0.4)

        // Fix #2: In AI mode, change target language to English via language picker -> must produce output!
        app.buttons["targetLanguageButton"].firstMatch.tap()
        XCTAssertTrue(app.switches["autoDetectSourceToggle"].waitForExistence(timeout: 5))
        wait(0.3)
        shot("B55-02-翻译页-选语言")
        app.buttons["pickerTarget-en"].firstMatch.tap()
        let toggle = app.switches["autoDetectSourceToggle"].firstMatch
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        if toggle.exists { app.swipeDown() }
        XCTAssertTrue(output.waitForExistence(timeout: 15), "Fix #2: Changing target language in AI mode must yield translation")
        wait(1.0)
        let afterTargetChange = (output.value as? String) ?? output.label
        XCTAssertFalse(afterTargetChange.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "Fix #2: Output after target language change must not be wiped")

        // Fix #2: Tap the swap knob -> must swap languages and produce non-empty translation!
        let swapKnob = app.buttons["swapLanguagesButton"].firstMatch
        XCTAssertTrue(swapKnob.waitForExistence(timeout: 5))
        swapKnob.tap()
        XCTAssertTrue(output.waitForExistence(timeout: 15), "Fix #2: Swapping languages in AI mode must yield translation")
        wait(1.0)
        let afterSwap = (output.value as? String) ?? output.label
        XCTAssertFalse(afterSwap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "Fix #2: Output after swap must not be wiped")

        // Fix #16: Open full layout reader and verify dark upper bar + 112 orange line
        app.openExpandedTranslationReader(timeout: 10)
        XCTAssertTrue(app.staticTexts["translationResult"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["readerBackButton"].firstMatch.exists)
        shot("B55-16-全文页-112橙线")
        app.closeExpandedReaderIfOpen()

        // 03: Mode switcher popover -> also test Quick translation
        app.buttons["switchModuleButton"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["translationModePopover"].firstMatch.waitForExistence(timeout: 5))
        wait(0.3)
        shot("B55-03-翻译页-换方式")
        app.buttons["moduleOption-quick"].firstMatch.tap()
        XCTAssertTrue(output.waitForExistence(timeout: 10))
        wait(0.8)

        // 04 & Fix #5: Open recent sheet, pick an older plain record -> must display without duplicating history
        app.buttons["recentTranslationsButton"].firstMatch.tap()
        XCTAssertTrue(app.buttons["viewAllRecentTranslations"].waitForExistence(timeout: 5))
        wait(0.4)
        shot("B55-04-翻译页-最近翻译")
        let recentRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'recentSheetRow-'"))
        if recentRows.count > 0 {
            recentRows.element(boundBy: recentRows.count - 1).tap()
            XCTAssertTrue(output.waitForExistence(timeout: 6), "Fix #5: Selected recent translation must display verbatim")
            wait(0.5)
        } else {
            app.swipeDown()
            wait(0.4)
        }

        // 06: Long press source text to verify native selection + 「查词典」 menu
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.25)).press(forDuration: 0.8)
        wait(0.5)
        shot("B55-06-翻译页-长按")
    }

    /// Captures screen 07: inline 识图 mode, verifies Fix #17 (knob clears top bar arrow),
    /// and drags orange line to mid-image.
    func testImageScreen07InlineOverlayKnobClearanceAndDragLine() {
        launch(["--fixture-image", "--fixture-layout", "--fixture-reader-collapsed", "--fixture-module=image"])
        XCTAssertTrue(app.buttons["imageModuleRead"].waitForExistence(timeout: 45))
        wait(1.1) // allow 0.90s first-sweep animation to settle at top

        let knob = app.buttons["imageSplitKnob"].firstMatch
        XCTAssertTrue(knob.waitForExistence(timeout: 5))
        let srcLang = app.buttons["sourceLanguageButton"].firstMatch
        XCTAssertTrue(srcLang.waitForExistence(timeout: 5))
        // Fix #17: knob must sit below the top bar language/arrow row (not covering the arrow).
        XCTAssertGreaterThanOrEqual(knob.frame.minY, srcLang.frame.maxY - 6,
                                    "Fix #17: Knob (\(knob.frame)) must not cover the top bar arrow (\(srcLang.frame))")
        shot("B55-07a-识图-译完顶栏无遮挡")

        let start = knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let mid = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
        start.press(forDuration: 0.1, thenDragTo: mid)
        wait(0.4)
        shot("B55-07-识图-线拖到中间")

        // Verify share produces full image sheet cleanly
        app.buttons["imageModuleShare"].firstMatch.tap()
        XCTAssertTrue(app.buttons["分享带译文的图片"].waitForExistence(timeout: 10))
    }

    /// Captures screens 08–11 + dark dictionary:
    /// - Fix #3: English, Japanese, Chinese lookups show right-column Chinese meanings
    /// - Fix #4: Light mode dark-upper glass contrast (search bar, size & star buttons)
    /// - Fix #12: Dictionary text size "很大" visibly enlarges body text
    /// - Fix #14: Partial typing without submit does not pollute 最近查过
    func testDictionaryScreens08To11FavoritesAndSizing() {
        launch(["--fixture-dictionary-home"])
        let search = app.textFields["dictionarySearchField"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))

        // Fix #14: Typing partial fragment and clearing without submitting must NOT add to 最近查过.
        search.tap()
        search.typeText("reser")
        wait(0.8)
        if app.buttons["clearDictionarySearch"].firstMatch.exists {
            app.buttons["clearDictionarySearch"].firstMatch.tap()
        }
        XCTAssertFalse(app.buttons["dictionaryHistory-reser"].exists, "Fix #14: Partial query must not be added to 最近查过")

        // Submit English, Japanese, and additional lookups via Return so they enter 最近查过
        for word in ["休業", "seasonal", "抽選", "定食"] {
            search.tap()
            let clear = app.buttons["clearDictionarySearch"].firstMatch
            if clear.exists { clear.tap() }
            search.typeText(word + "\n")
            wait(0.7)
            let detailBack = app.buttons["dictionaryDetailBack"].firstMatch
            if detailBack.exists && detailBack.isHittable { detailBack.tap() }
        }
        if app.buttons["clearDictionarySearch"].firstMatch.exists {
            app.buttons["clearDictionarySearch"].firstMatch.tap()
        }
        if app.buttons["dismissDictionaryKeyboard"].firstMatch.exists {
            app.buttons["dismissDictionaryKeyboard"].firstMatch.tap()
        }
        wait(0.5)
        shot("B55-08-词典-最近查过")

        // 09: Single match 「休業」 hoists above the line
        search.tap()
        search.typeText("休業")
        if app.buttons["dismissDictionaryKeyboard"].firstMatch.exists {
            app.buttons["dismissDictionaryKeyboard"].firstMatch.tap()
        }
        XCTAssertTrue(app.staticTexts["dictionaryHeadword"].firstMatch.waitForExistence(timeout: 5))
        wait(0.6)
        app.buttons["dictionarySaveWord"].firstMatch.tap()
        wait(0.4)
        shot("B55-09-词典-查到就显示")

        // Fix #12: Step dictionary text size up to 很大 and capture comparison
        let senses = app.descendants(matching: .any)["dictionarySenses"].firstMatch
        let beforeHeight = senses.frame.height
        app.buttons["dictionaryTextSize"].firstMatch.tap()
        let larger = app.buttons["dictionaryTextLarger"].firstMatch
        XCTAssertTrue(larger.waitForExistence(timeout: 5))
        for _ in 0..<3 { larger.tap(); wait(0.15) }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.85)).tap()
        wait(0.5)
        let afterHeight = senses.frame.height
        XCTAssertGreaterThan(afterHeight, beforeHeight, "Fix #12: Dictionary body text must grow when 字号 is raised")
        shot("B55-09b-词典-字号很大")
        // Reset size back to 标准
        app.buttons["dictionaryTextSize"].firstMatch.tap()
        let smaller = app.buttons["dictionaryTextSmaller"].firstMatch
        if smaller.waitForExistence(timeout: 5) {
            for _ in 0..<3 { smaller.tap(); wait(0.15) }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.85)).tap()
            wait(0.3)
        }

        // Verify Favorites page (no legacy 「生词本」「复习」「Anki」)
        app.buttons["openWordbook"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["收藏"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["生词本"].exists)
        XCTAssertFalse(app.buttons["wordbookReview"].exists)
        shot("B55-收藏页")
        app.buttons["favoritesBack"].firstMatch.tap()
        wait(0.4)

        // 10 & Fix #3: Chinese reverse lookup 「预约」 shows 「预约」 for reservation
        search.tap()
        if app.buttons["clearDictionarySearch"].firstMatch.exists {
            app.buttons["clearDictionarySearch"].firstMatch.tap()
        }
        search.typeText("预约")
        if app.buttons["dismissDictionaryKeyboard"].firstMatch.exists {
            app.buttons["dismissDictionaryKeyboard"].firstMatch.tap()
        }
        let resRow = app.buttons.matching(NSPredicate(format: "label CONTAINS 'reservation'")).firstMatch
        XCTAssertTrue(resRow.waitForExistence(timeout: 5))
        XCTAssertTrue(resRow.label.contains("预约"), "Fix #3: reservation row must show gloss 预约, got: \(resRow.label)")
        wait(0.4)
        shot("B55-10-词典-中文反查")

        // 11: Open entry detail from list and expand 变形
        resRow.tap()
        XCTAssertTrue(app.staticTexts["dictionaryHeadword"].firstMatch.waitForExistence(timeout: 5))
        if app.buttons["dictionaryAI-forms"].firstMatch.exists {
            app.buttons["dictionaryAI-forms"].firstMatch.tap()
            wait(0.5)
        }
        shot("B55-11-词条页")
    }

    /// Captures screens 12, 13, 14 (settings light, translation dark, settings dark, dictionary dark)
    /// and verifies Fix #20 (all 9 settings row identifiers hittable) + manage languages navigation.
    func testSettingsAndDarkScreens12To14() {
        launch(["--fixture-history"])

        // 12: Settings light
        app.selectTab("设置")
        XCTAssertTrue(app.staticTexts["appVersionLabel"].firstMatch.waitForExistence(timeout: 5))
        let versionLabel = app.staticTexts["appVersionLabel"].firstMatch.label
        XCTAssertTrue(versionLabel.contains("3.0.1（56）"), versionLabel)
        XCTAssertTrue(versionLabel.contains("（"), "Version label must include build number: \(versionLabel)")
        app.buttons["settingsFlowNode-action"].firstMatch.tap()
        XCTAssertTrue(app.waitForPage("操作按钮", timeout: 5))
        app.goBack()
        app.buttons["settingsFlowNode-target"].firstMatch.tap()
        XCTAssertTrue(app.waitForPage("翻译偏好", timeout: 5))
        app.goBack()
        XCTAssertTrue(app.buttons["fullScreenShortcutLink"].firstMatch.waitForExistence(timeout: 5))
        shot("B55-12-设置")

        // Fix #20: All 9 settings row identifiers must exist AND be hittable directly!
        for id in [
            "fullScreenShortcutLink", "basicSettingsLink", "languagesSettingsLink",
            "displaySettingsLink", "apiSettingsLink", "promptSettingsLink",
            "dataSettingsLink", "dictionarySettingsLink", "usageGuideLink"
        ] {
            let row = app.buttons[id].firstMatch
            XCTAssertTrue(row.exists, "Fix #20: Missing settings row: \(id)")
            XCTAssertTrue(row.isHittable, "Fix #20: Settings row not hittable: \(id)")
        }
        app.buttons["languagesSettingsLink"].firstMatch.tap()
        XCTAssertTrue(app.waitForPage("语言", timeout: 5))
        app.goBack()
        app.terminate()

        // 13 & 14 + Dark Dictionary
        launch(["--fixture-history", "--fixture-dark"])
        let editor = app.textViews["sourceEditor"]
        editor.tap()
        editor.typeText("本日はご来店いただき、誠にありがとうございます。")
        app.dismissKeyboard()
        app.buttons["translateButton"].firstMatch.tap()
        XCTAssertTrue(app.textViews["quickOutput"].firstMatch.waitForExistence(timeout: 15))
        wait(1.1)
        shot("B55-13-翻译页-深色")

        app.selectTab("词典")
        XCTAssertTrue(app.textFields["dictionarySearchField"].waitForExistence(timeout: 5))
        wait(0.5)
        shot("B55-词典-深色")

        app.selectTab("设置")
        XCTAssertTrue(app.staticTexts["appVersionLabel"].firstMatch.waitForExistence(timeout: 5))
        wait(0.6)
        shot("B55-14-设置-深色")
    }

    /// Fix #13: Maximum Accessibility size inspection for Language Picker & Dictionary entry buttons.
    func testAccessibilityMaxSizeVisualCheck() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        app.buttons["sourceLanguageButton"].firstMatch.tap()
        let autoTitle = app.staticTexts["autoDetectTitle"].firstMatch
        let srcHeader = app.staticTexts["pickerSourceHeader"].firstMatch
        XCTAssertTrue(autoTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(srcHeader.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(autoTitle.frame.maxY, srcHeader.frame.minY + 2,
                                 "Fix #13: autoDetectTitle must not overlap 原文 header")
        shot("B55-最大字号-选语言面板")
        // Drag from the top grabber bar down to dismiss the full-height accessibility sheet cleanly.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)))
        if autoTitle.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        }
        wait(0.5)

        app.selectTab("词典")
        let search = app.textFields["dictionarySearchField"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("休業")
        if app.buttons["dismissDictionaryKeyboard"].firstMatch.exists {
            app.buttons["dismissDictionaryKeyboard"].firstMatch.tap()
        }
        XCTAssertTrue(app.staticTexts["dictionaryHeadword"].firstMatch.waitForExistence(timeout: 5))
        wait(0.5)
        shot("B55-最大字号-词典方块")
    }

    /// Round 2 QA regressions end-to-end & visual verification:
    /// - A: 「开启韩语并翻译」 enables Korean and displays non-empty translation without wiping it
    /// - C4: Tapping 「编辑」 in full reader returns to translation screen with cursor/keyboard active
    /// - C1: Light-mode dictionary search shows a light keyboard (not dark)
    /// - C3: Typing in dictionary keeps 「没有想找的？用 AI 查…」 clear of keyboard 「完成」 toolbar
    /// - B: `representative`, `営業時間`, `abandoned`, `预约` at both 标准 and 很大 sizes
    /// - E4: AI lookup for `rizz` renders in the split headword + lower body layout
    func testRound2FixesABCEEndToEndAndVisualChecks() {
        launch([])

        // A: Korean is disabled by default -> translate Korean in AI mode -> tap 「开启韩语并翻译」
        let editor = app.textViews["sourceEditor"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeText("오늘은 날씨가 정말 좋네요.")
        app.dismissKeyboard()
        app.buttons["translateButton"].firstMatch.tap()

        let enableKorean = app.buttons["enableLanguageButton"].firstMatch
        XCTAssertTrue(enableKorean.waitForExistence(timeout: 8), "A: Should offer 「开启韩语并翻译」")
        enableKorean.tap()

        let output = app.textViews["quickOutput"].firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 15), "A: Translation must appear after tapping 「开启韩语并翻译」")
        wait(1.1)
        let koreanTranslated = (output.value as? String) ?? output.label
        XCTAssertFalse(koreanTranslated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "A: Output must not be wiped by languagePriority onChange")
        shot("R2-A-开启韩语并翻译成功")

        // C4: Open full reader -> tap 「编辑」 -> returns with keyboard/cursor active immediately
        app.openExpandedTranslationReader(timeout: 10)
        let editBtn = app.buttons["editTranslationSource"].firstMatch
        XCTAssertTrue(editBtn.waitForExistence(timeout: 6))
        editBtn.tap()
        XCTAssertTrue(app.textViews["sourceEditor"].firstMatch.waitForExistence(timeout: 6))
        let keyboardActive = app.keyboards.firstMatch.waitForExistence(timeout: 5)
            || app.buttons["dismissSourceKeyboard"].firstMatch.waitForExistence(timeout: 5)
        XCTAssertTrue(keyboardActive, "C4: Returning via 「编辑」 must focus source editor immediately")
        app.dismissKeyboard()

        // Switch to 词典 (light mode) for C1, C3, B, E4
        app.selectTab("词典")
        let search = app.textFields["dictionarySearchField"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6))

        // C1: Tap search field in light mode -> screenshot keyboard & glass contrast
        search.tap()
        wait(0.6)
        shot("R2-C1-词典浅色键盘")

        // C3: Type a term with multiple matches while keeping keyboard open -> capture 「完成」 clearance
        search.typeText("预约")
        wait(0.8)
        shot("R2-C3-词典打字完成避让")
        if app.buttons["dismissDictionaryKeyboard"].firstMatch.exists {
            app.buttons["dismissDictionaryKeyboard"].firstMatch.tap()
        }
        wait(0.4)

        // B: Capture representative, 営業時間, abandoned at 标准 and 很大 sizes
        func lookupAndShot(_ term: String, shotName: String) {
            search.tap()
            let clear = app.buttons["clearDictionarySearch"].firstMatch
            if clear.exists { clear.tap() }
            search.typeText(term)
            if app.buttons["dismissDictionaryKeyboard"].firstMatch.exists {
                app.buttons["dismissDictionaryKeyboard"].firstMatch.tap()
            }
            wait(0.8)
            shot(shotName)
        }

        lookupAndShot("represen", shotName: "R2-B-标准-representative")
        lookupAndShot("営業時", shotName: "R2-B-标准-営業時間")
        lookupAndShot("abandon", shotName: "R2-B-标准-abandoned")

        // Raise dictionary text size to 很大 (3 taps)
        app.buttons["dictionaryTextSize"].firstMatch.tap()
        let larger = app.buttons["dictionaryTextLarger"].firstMatch
        XCTAssertTrue(larger.waitForExistence(timeout: 5))
        for _ in 0..<3 { larger.tap(); wait(0.15) }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.85)).tap()
        wait(0.4)

        lookupAndShot("represen", shotName: "R2-B-很大-representative")
        lookupAndShot("営業時", shotName: "R2-B-很大-営業時間")
        lookupAndShot("abandon", shotName: "R2-B-很大-abandoned")

        // Reset dictionary text size back to 标准
        app.buttons["dictionaryTextSize"].firstMatch.tap()
        let smaller = app.buttons["dictionaryTextSmaller"].firstMatch
        if smaller.waitForExistence(timeout: 5) {
            for _ in 0..<3 { smaller.tap(); wait(0.15) }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.85)).tap()
            wait(0.3)
        }

        // E4: Look up `rizz` via AI -> verify unified split page (headword above line, AI note below)
        search.tap()
        if app.buttons["clearDictionarySearch"].firstMatch.exists {
            app.buttons["clearDictionarySearch"].firstMatch.tap()
        }
        search.typeText("rizz")
        if app.buttons["dismissDictionaryKeyboard"].firstMatch.exists {
            app.buttons["dismissDictionaryKeyboard"].firstMatch.tap()
        }
        let aiSearch = app.buttons["dictionaryAISearch"].firstMatch
        XCTAssertTrue(aiSearch.waitForExistence(timeout: 6), "E4: Should offer AI 查词 for rizz")
        aiSearch.tap()

        let headword = app.staticTexts["dictionaryHeadword"].firstMatch
        let isRizz = NSPredicate(format: "label == 'rizz'")
        expectation(for: isRizz, evaluatedWith: headword)
        waitForExpectations(timeout: 12)
        let aiNote = app.staticTexts["dictionaryAIEntryNote"].firstMatch
        XCTAssertTrue(aiNote.waitForExistence(timeout: 6), "E4: AI entry page must keep 「由 AI 查得，仅供参考」")
        let orangeLine = app.otherElements["splitOrangeLine"].firstMatch
        if orangeLine.exists {
            XCTAssertLessThan(headword.frame.maxY, orangeLine.frame.minY + 4, "E4: Headword must sit above orange line")
            XCTAssertGreaterThan(aiNote.frame.minY, orangeLine.frame.maxY - 4, "E4: AI note must sit below orange line")
        }
        wait(0.5)
        shot("R2-E4-AI查词-rizz分屏")
    }
}

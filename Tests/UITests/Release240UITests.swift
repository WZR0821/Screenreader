import XCTest

/// 2.4: the dictionary has a text size of its own. A 字号 button sits in the
/// navigation bar of every dictionary page (also under 设置 › 外观与阅读 ›
/// 词典字号); a bigger size grows the entry, is kept, and at the largest size
/// the AI tiles and the forms table still stay clear of each other.
///
/// Every UI-test launch starts from fresh settings (`DebugFixtures.makeStore`
/// clears the test defaults and directory), so "kept" means kept while the app
/// runs: across pages and tabs, not across a relaunch. Each test still brings
/// the size back to 标准 before it ends.
final class Release240UITests: XCTestCase {
    private var app: XCUIApplication!

    /// The six sizes in order, as `DictionaryTextStep.titles` names them.
    private let titles = ["小", "标准", "大", "较大", "很大", "特大"]

    @MainActor private func launch(_ extra: [String] = [], dictionary: Bool = true) {
        continueAfterFailure = false
        app = XCUIApplication()
        // TEST_RUNNER_SCREENREADER_UI_DARK=1 runs the same steps in dark mode, for the screenshots.
        let dark = ProcessInfo.processInfo.environment["SCREENREADER_UI_DARK"] == "1" ? ["--fixture-dark"] : []
        // TEST_RUNNER_SCREENREADER_UI_ACCENT=graphite (an AccentTheme value) for a theme colour.
        let accent = ProcessInfo.processInfo.environment["SCREENREADER_UI_ACCENT"].map { ["--fixture-accent=" + $0] } ?? []
        app.launchArguments = ["--ui-test"] + (dictionary ? ["--fixture-dictionary-home"] : []) + extra + dark + accent
        app.launch()
        if dictionary { XCTAssertTrue(app.textFields["dictionarySearchField"].waitForExistence(timeout: 10)) }
        else { XCTAssertTrue(app.tabBars.buttons["词典"].waitForExistence(timeout: 10)) }
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        let dark = ProcessInfo.processInfo.environment["SCREENREADER_UI_DARK"] == "1"
        let accent = ProcessInfo.processInfo.environment["SCREENREADER_UI_ACCENT"].map { "-" + $0 } ?? ""
        attachment.name = name + (dark ? "-深色" : "") + accent; attachment.lifetime = .keepAlways; add(attachment)
    }

    // MARK: 词典里的操作

    @MainActor private func search(_ word: String) {
        let field = app.textFields["dictionarySearchField"]
        field.tap()
        let clear = app.buttons["清除输入"]
        if clear.exists { clear.tap() }
        field.typeText(word)
    }

    /// Searches `word`, opens the first result and waits for the entry.
    @MainActor private func openEntry(_ word: String) {
        search(word)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryResult-'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), word)
        result.tap()
        XCTAssertTrue(app.staticTexts["dictionaryHeadword"].firstMatch.waitForExistence(timeout: 10), word)
        XCTAssertTrue(app.descendants(matching: .any)["dictionarySenses"].firstMatch.waitForExistence(timeout: 10), word)
    }

    @MainActor private func back() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.textFields["dictionarySearchField"].waitForExistence(timeout: 5))
    }

    @MainActor private func reveal(_ element: XCUIElement) {
        for _ in 0..<4 where !element.isHittable { app.swipeUp() }
    }

    // MARK: 测量

    /// Polls `condition` until it holds or the time is up; the simulator is slow.
    @MainActor @discardableResult private func waitUntil(_ timeout: TimeInterval = 6, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return condition()
    }

    /// The frame around every element carrying `id`. SwiftUI hands an identifier
    /// set on a stack to the views inside it, so one element may be only a line
    /// of the block: the union is the block.
    @MainActor private func blockFrame(_ id: String) -> CGRect? {
        let frames = app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
            .map(\.frame).filter { $0.width > 0 && $0.height > 0 }
        guard var frame = frames.first else { return nil }
        for other in frames.dropFirst() { frame = frame.union(other) }
        return frame
    }

    @MainActor private func sensesHeight() -> CGFloat { blockFrame("dictionarySenses")?.height ?? 0 }

    /// The height once the size animation has finished: the same twice in a row.
    @MainActor private func settledSensesHeight() -> CGFloat {
        var last: CGFloat = -1
        var settled: CGFloat = sensesHeight()
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.35)
            let now = sensesHeight()
            if abs(now - last) < 0.5 { settled = now; break }
            last = now; settled = now
        }
        return settled
    }

    // MARK: 字号按钮

    /// The size the 字号 button on the page reports.
    @MainActor private func buttonValue() -> String {
        let button = app.buttons["dictionaryTextSize"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the 字号 button")
        return button.value as? String ?? ""
    }

    @MainActor private func openSizePopover() {
        let button = app.buttons["dictionaryTextSize"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the 字号 button")
        button.tap()
        XCTAssertTrue(app.buttons["dictionaryTextLarger"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["dictionaryTextSmaller"].exists)
        XCTAssertTrue(app.sliders["dictionaryTextSlider"].exists)
        XCTAssertTrue(app.staticTexts["dictionaryTextStepTitle"].exists)
    }

    /// The size's name as the popover shows it ("标准（跟随系统）" is "标准").
    @MainActor private func popoverTitle() -> String {
        app.staticTexts["dictionaryTextStepTitle"].label.replacingOccurrences(of: "（跟随系统）", with: "")
    }

    /// Closes the bubble with a tap outside it. A popover swallows that tap, so
    /// nothing under the finger is pressed, and the point is below the bubble on
    /// every page. A bubble that came up as a sheet (no popover) is swiped away.
    @MainActor private func dismissPopover() {
        let larger = app.buttons["dictionaryTextLarger"]
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        if !waitUntil(2, { !larger.exists }) {
            app.swipeDown()
            waitUntil(3) { !larger.exists }
        }
        XCTAssertFalse(larger.exists, "the size control closed")
    }

    /// Brings the dictionary to the size named `title`, through the bubble on the page.
    @MainActor private func setStep(_ title: String) {
        guard let target = titles.firstIndex(of: title) else { return XCTFail("no size named \(title)") }
        if titles.firstIndex(of: buttonValue()) == target { return }
        openSizePopover()
        for _ in 0..<8 {
            let now = popoverTitle()
            guard let index = titles.firstIndex(of: now), index != target else { break }
            let button = app.buttons[index < target ? "dictionaryTextLarger" : "dictionaryTextSmaller"]
            guard button.isEnabled else { break }
            button.tap()
            waitUntil(3) { self.popoverTitle() != now }
        }
        XCTAssertEqual(popoverTitle(), title)
        dismissPopover()
        XCTAssertEqual(buttonValue(), title)
    }

    // MARK: 设置里的词典字号

    @MainActor private func openDisplaySettings() {
        app.tabBars.buttons["设置"].tap()
        let link = app.buttons["displaySettingsLink"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(app.descendants(matching: .any)["dictionaryTextSizeSettingsLink"].firstMatch.waitForExistence(timeout: 5))
    }

    /// The size named in the 词典字号 row of 外观与阅读.
    @MainActor private func settingsRowTitle() -> String {
        let row = app.descendants(matching: .any)["dictionaryTextSizeSettingsLink"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let shown = "\(row.label) \(row.value as? String ?? "")".trimmingCharacters(in: .whitespacesAndNewlines)
        // Longer names first: "较大" ends in "大" too.
        for title in titles.sorted(by: { $0.count > $1.count }) where shown.hasSuffix(title) { return title }
        XCTFail("the 词典字号 row names no size: \(shown)")
        return shown
    }

    // MARK: 测试

    @MainActor func testDictionaryTextSizeGrowsTheEntryAndIsKept() {
        launch()
        openEntry("went")
        // A failed earlier run may have left another size: start from 标准.
        setStep("标准")
        let standard = settledSensesHeight()
        XCTAssertGreaterThan(standard, 20, "the meanings have a height")
        attach("240-词条-标准")

        openSizePopover()
        app.buttons["dictionaryTextLarger"].tap()
        waitUntil(3) { self.popoverTitle() == "大" }
        app.buttons["dictionaryTextLarger"].tap()
        XCTAssertTrue(waitUntil(3) { self.popoverTitle().contains("较大") }, popoverTitle())
        XCTAssertTrue(app.buttons["dictionaryTextSmaller"].isEnabled)
        XCTAssertTrue(app.buttons["dictionaryTextLarger"].isEnabled)
        dismissPopover()

        XCTAssertTrue(waitUntil { self.sensesHeight() >= standard * 1.1 }, "the meanings grow: \(standard) -> \(sensesHeight())")
        let grown = settledSensesHeight()
        XCTAssertGreaterThanOrEqual(grown, standard * 1.1)
        XCTAssertEqual(buttonValue(), "较大")
        attach("240-词条-较大")

        // Leave the entry and open it again: the size is kept.
        back()
        openEntry("went")
        XCTAssertEqual(buttonValue(), "较大")
        XCTAssertEqual(settledSensesHeight(), grown, accuracy: 2)

        // A launch starts from fresh settings, so a relaunch cannot show it is
        // saved; the 设置 page, reached from another tab, shows what the app holds.
        openDisplaySettings()
        XCTAssertEqual(settingsRowTitle(), "较大")
        app.tabBars.buttons["词典"].tap()
        XCTAssertTrue(app.buttons["dictionaryTextSize"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(buttonValue(), "较大")
        XCTAssertEqual(settledSensesHeight(), grown, accuracy: 2)

        // Back to 标准, so nothing is left for the next test.
        setStep("标准")
        XCTAssertEqual(settledSensesHeight(), standard, accuracy: 2)
    }

    @MainActor func testLargestDictionaryTextKeepsTilesApart() {
        launch()
        openEntry("食べる")
        setStep("特大")
        let larger = app.buttons["dictionaryTextLarger"]
        openSizePopover()
        XCTAssertFalse(larger.isEnabled, "特大 is the last step")
        XCTAssertEqual(popoverTitle(), "特大")
        dismissPopover()
        Thread.sleep(forTimeInterval: 0.8)

        let kinds = ["forms", "explain", "examples", "synonyms"]
        let tiles = kinds.map { app.buttons["dictionaryAI-" + $0].firstMatch }
        for (kind, tile) in zip(kinds, tiles) { XCTAssertTrue(tile.waitForExistence(timeout: 5), kind) }
        reveal(tiles[0])
        let screen = app.frame

        func checkTilesApart(_ when: String) {
            let frames = tiles.map(\.frame)
            for (index, frame) in frames.enumerated() {
                XCTAssertGreaterThan(frame.width, 20, "\(kinds[index]) \(when)")
                XCTAssertGreaterThanOrEqual(frame.minX, screen.minX - 1, "\(kinds[index]) is inside the screen \(when)")
                XCTAssertLessThanOrEqual(frame.maxX, screen.maxX + 1, "\(kinds[index]) is inside the screen \(when)")
                for other in frames.indices where other > index {
                    XCTAssertFalse(frame.intersects(frames[other]), "\(kinds[index]) and \(kinds[other]) overlap \(when): \(frame) \(frames[other])")
                }
            }
        }
        checkTilesApart("before 变形 is open")

        XCTAssertTrue(tiles[0].isHittable)
        tiles[0].tap()
        let table = app.descendants(matching: .any)["dictionaryFormsTable"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 0.8)
        checkTilesApart("with 变形 open")
        let tableFrame = blockFrame("dictionaryFormsTable")
        XCTAssertNotNil(tableFrame)
        if let tableFrame {
            XCTAssertGreaterThan(tableFrame.height, 20)
            XCTAssertGreaterThanOrEqual(tableFrame.minX, screen.minX - 1)
            XCTAssertLessThanOrEqual(tableFrame.maxX, screen.maxX + 1)
            for (kind, tile) in zip(kinds, tiles) {
                XCTAssertFalse(tableFrame.intersects(tile.frame), "the forms table covers \(kind): \(tableFrame) \(tile.frame)")
            }
        }
        attach("240-dictionary-largest")

        setStep("标准")
    }

    /// A word looked up from a sentence has five tiles, 在这句话里 the longest.
    /// At 特大 they no longer fit one row whole, so they stand one under another
    /// instead of 在这句话里 being cut short.
    @MainActor func testLargestTextInTheLookUpSheetStacksTheFiveTiles() {
        launch(dictionary: false)
        let editor = app.textViews["sourceEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap(); editor.typeText("The children were running home.")
        let done = app.buttons["完成"].firstMatch
        if done.waitForExistence(timeout: 2) { done.tap() }
        app.buttons["translateButton"].tap()
        let lookUp = app.buttons["lookUpWords"]
        XCTAssertTrue(lookUp.waitForExistence(timeout: 30))
        lookUp.tap()
        let token = app.descendants(matching: .any).matching(identifier: "dictionaryToken-4").firstMatch
        XCTAssertTrue(token.waitForExistence(timeout: 5))
        token.tap()
        XCTAssertTrue(app.staticTexts["dictionaryHeadword"].firstMatch.waitForExistence(timeout: 8))
        setStep("特大")
        Thread.sleep(forTimeInterval: 0.8)

        let kinds = ["inContext", "forms", "explain", "examples", "synonyms"]
        let tiles = kinds.map { app.buttons["dictionaryAI-" + $0].firstMatch }
        for (kind, tile) in zip(kinds, tiles) { XCTAssertTrue(tile.waitForExistence(timeout: 5), kind) }
        let frames = tiles.map(\.frame)
        let screen = app.frame
        for (index, frame) in frames.enumerated() {
            // One under another: each tile about as wide as the sheet.
            XCTAssertGreaterThan(frame.width, screen.width * 0.6, "\(kinds[index]) has a row of its own: \(frame)")
            for other in frames.indices where other > index {
                XCTAssertFalse(frame.intersects(frames[other]), "\(kinds[index]) and \(kinds[other]) overlap: \(frame) \(frames[other])")
            }
        }
        reveal(tiles[0])
        attach("240-12b-查词弹窗-特大")
    }

    @MainActor func testDictionaryTextSizeFromSettings() {
        launch(dictionary: false)
        openDisplaySettings()
        XCTAssertEqual(settingsRowTitle(), "标准")
        app.descendants(matching: .any)["dictionaryTextSizeSettingsLink"].firstMatch.tap()
        let preview = app.descendants(matching: .any)["dictionaryTextPreview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let larger = app.buttons["dictionaryTextLarger"], smaller = app.buttons["dictionaryTextSmaller"]
        XCTAssertTrue(larger.waitForExistence(timeout: 5))
        XCTAssertTrue(smaller.exists)
        XCTAssertTrue(app.staticTexts["dictionaryTextStepTitle"].label.contains("标准"))
        let standard = preview.frame.height
        XCTAssertGreaterThan(standard, 20)
        attach("240-词典字号设置-标准")

        larger.tap()
        XCTAssertTrue(waitUntil { preview.frame.height > standard + 1 }, "the preview grows: \(standard) -> \(preview.frame.height)")
        XCTAssertTrue(waitUntil(3) { self.app.staticTexts["dictionaryTextStepTitle"].label == "大" },
                      app.staticTexts["dictionaryTextStepTitle"].label)
        attach("240-词典字号设置-大")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertEqual(settingsRowTitle(), "大")

        // Back to 标准 from the same page.
        app.descendants(matching: .any)["dictionaryTextSizeSettingsLink"].firstMatch.tap()
        XCTAssertTrue(smaller.waitForExistence(timeout: 5))
        smaller.tap()
        XCTAssertTrue(waitUntil { abs(preview.frame.height - standard) < 2 }, "the preview is back: \(preview.frame.height)")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertEqual(settingsRowTitle(), "标准")
    }

    /// Screenshots for review (the names start with 240-, so a script can export
    /// them): the dictionary, the new button and its bubble, the word book and
    /// its cards, the 查词 sheet, the other tabs. Pages that need a fixture the
    /// launch does not give are skipped, not failed.
    @MainActor func testGlassScreensForReview() {
        launch()
        XCTAssertTrue(app.buttons["dictionaryTextSize"].firstMatch.exists, "the 字号 button is left of the star")
        XCTAssertTrue(app.buttons["openWordbook"].exists)
        let sizeButton = app.buttons["dictionaryTextSize"].firstMatch.frame, star = app.buttons["openWordbook"].frame
        XCTAssertLessThan(sizeButton.maxX, star.minX + 1, "the 字号 button is on the left of 生词本")
        attach("240-01-词典首页")

        // 最近查过: look two words up.
        for word in ["went", "食べる"] { openEntry(word); back() }
        let clear = app.buttons["清除输入"]
        if clear.exists { clear.tap() }
        if app.buttons["dictionaryHistory-go"].waitForExistence(timeout: 5) { attach("240-02-词典首页-最近查过") }

        // The entry at 标准, the bubble, and the tiles.
        openEntry("went")
        XCTAssertEqual(buttonValue(), "标准")
        attach("240-03-词条页-标准")
        openSizePopover()
        attach("240-04-字号弹窗")
        dismissPopover()
        let forms = app.buttons["dictionaryAI-forms"].firstMatch
        reveal(forms)
        forms.tap()
        if app.descendants(matching: .any)["dictionaryFormsTable"].firstMatch.waitForExistence(timeout: 8) {
            Thread.sleep(forTimeInterval: 0.5)
            attach("240-05-词条页-变形")
        }
        let explain = app.buttons["dictionaryAI-explain"].firstMatch
        if explain.exists && explain.isHittable {
            explain.tap()
            if app.staticTexts["dictionaryAIText"].firstMatch.waitForExistence(timeout: 20) { attach("240-06-词条页-详解") }
        }

        // 生词本: save both words, then the list and the cards.
        let save = app.buttons["dictionarySaveWord"].firstMatch
        for _ in 0..<4 where !save.isHittable { app.swipeDown() }
        save.tap()
        back()
        openEntry("食べる")
        let saveSecond = app.buttons["dictionarySaveWord"].firstMatch
        for _ in 0..<4 where !saveSecond.isHittable { app.swipeDown() }
        saveSecond.tap()
        back()
        app.buttons["openWordbook"].tap()
        let review = app.buttons["wordbookReview"]
        if review.waitForExistence(timeout: 8) {
            XCTAssertTrue(app.buttons["dictionaryTextSize"].firstMatch.exists, "the 生词本 page has the 字号 button")
            attach("240-07-生词本")
            review.tap()
            let card = app.descendants(matching: .any)["reviewCard"].firstMatch
            if card.waitForExistence(timeout: 5) {
                attach("240-08-复习-正面")
                card.tap()
                sleep(1)
                attach("240-09-复习-背面")
                for _ in 0..<2 where app.buttons["reviewRemembered"].exists {
                    app.buttons["reviewRemembered"].tap(); sleep(1)
                }
                if app.staticTexts["复习完了"].waitForExistence(timeout: 5) { attach("240-10-复习-完成") }
            }
            // The review covers the whole screen; 完成 or 关闭 closes it.
            if app.buttons["完成"].exists { app.buttons["完成"].tap() }
            else if app.buttons["关闭"].exists { app.buttons["关闭"].tap() }
        }
        // (If the word book could not be reached with this launch, its pages are skipped.)

        // 查词 sheet: from a translation result, which starts on the 翻译 page.
        app.terminate()
        launch(dictionary: false)
        if app.segmentedControls["translationModePicker"].waitForExistence(timeout: 10) { attach("240-11-翻译页") }
        let editor = app.textViews["sourceEditor"]
        if editor.waitForExistence(timeout: 5) {
            editor.tap(); editor.typeText("The children were running home.")
            let done = app.buttons["完成"].firstMatch
            if done.waitForExistence(timeout: 2) { done.tap() }
            let translate = app.buttons["translateButton"]
            if translate.waitForExistence(timeout: 5) {
                attach("240-11a-翻译页-有输入")
                translate.tap()
                let lookUp = app.buttons["lookUpWords"]
                if lookUp.waitForExistence(timeout: 30) {
                    lookUp.tap()
                    let token = app.descendants(matching: .any).matching(identifier: "dictionaryToken-4").firstMatch
                    if token.waitForExistence(timeout: 5) {
                        token.tap()
                        if app.staticTexts["dictionaryHeadword"].firstMatch.waitForExistence(timeout: 8) {
                            XCTAssertTrue(app.buttons["dictionaryTextSize"].firstMatch.exists, "the 查词 sheet has the 字号 button")
                            attach("240-12-查词弹窗")
                        }
                        // The sheet covers the tab bar: 完成 closes it, then back from 译文.
                        let sheetDone = app.buttons["完成"].firstMatch
                        if sheetDone.waitForExistence(timeout: 3) { sheetDone.tap() }
                    }
                    if app.navigationBars["译文"].waitForExistence(timeout: 3) {
                        attach("240-11b-译文页")
                        app.navigationBars["译文"].buttons.element(boundBy: 0).tap()
                    }
                }
            }
        }
        if app.segmentedControls["translationModePicker"].waitForExistence(timeout: 5) { attach("240-11c-翻译页-有记录") }

        // The other tabs.
        app.tabBars.buttons["设置"].tap()
        let display = app.buttons["displaySettingsLink"]
        XCTAssertTrue(display.waitForExistence(timeout: 8))
        attach("240-13-设置首页")
        display.tap()
        XCTAssertTrue(app.descendants(matching: .any)["dictionaryTextSizeSettingsLink"].firstMatch.waitForExistence(timeout: 5))
        attach("240-14-外观与阅读")
        app.descendants(matching: .any)["dictionaryTextSizeSettingsLink"].firstMatch.tap()
        if app.descendants(matching: .any)["dictionaryTextPreview"].firstMatch.waitForExistence(timeout: 5) { attach("240-15-词典字号设置") }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let appearance = app.descendants(matching: .any)["appearanceSettingsLink"].firstMatch
        if appearance.waitForExistence(timeout: 5) {
            appearance.tap()
            Thread.sleep(forTimeInterval: 0.6)
            attach("240-16-外观与颜色")
        }

        // 识图: its bar floats over the bottom of the picture.
        app.terminate()
        launch(["--fixture-image", "--fixture-layout", "--fixture-scene", "--fixture-reader-collapsed", "--fixture-delayed"],
               dictionary: false)
        app.tabBars.buttons["翻译"].tap()
        app.segmentedControls["translationModePicker"].buttons["识图"].tap()
        let open = app.buttons["openCurrentImage"]
        if open.waitForExistence(timeout: 5) {
            open.tap()
            if app.descendants(matching: .any)["imageModuleProgress"].firstMatch.waitForExistence(timeout: 10) {
                Thread.sleep(forTimeInterval: 1.0)
                attach("240-17-识图-识别中")
            }
            if app.buttons["imageModuleRead"].waitForExistence(timeout: 60) {
                Thread.sleep(forTimeInterval: 1.5)
                attach("240-18-识图-结果")
            }
        }
    }
}

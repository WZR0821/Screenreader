import XCTest

final class FuriganaUITests: XCTestCase {
    @MainActor func testTranslationSettingsAndHistoryShareOneSwitchWithoutRetranslating() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-test"]
        app.launch()
        let toggle = app.buttons["translationFuriganaToggle"]
        XCTAssertFalse(toggle.exists)
        app.pickLanguages(targetCode: "ja")
        let editor = app.textViews["sourceEditor"]
        editor.tap(); editor.typeText("Hello, world. This is a translation.")
        app.dismissKeyboard()
        app.buttons["translateButton"].tap()
        app.openExpandedTranslationReader(timeout: 15)
        let result = app.staticTexts["translationResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        let plain = result.label
        XCTAssertTrue(plain.contains("翻訳"))
        toggle.tap()
        expectation(for: NSPredicate(format: "value == '假名注音已开启'"), evaluatedWith: result)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(result.label, plain)
        capture(app, "日语注音-翻译页开启")
        app.tabBars.buttons["设置"].tap()
        app.buttons["displaySettingsLink"].tap()
        app.buttons["readerSettingsLink"].tap()
        changeFurigana(app, from: "1", to: "0")
        app.selectTab("翻译")
        XCTAssertEqual(toggle.value as? String, "关闭")
        XCTAssertEqual(result.label, plain)
        XCTAssertNotEqual(result.value as? String, "假名注音已开启")
        let plainHeight = result.frame.height
        app.selectTab("设置")
        changeFurigana(app, from: "0", to: "1")
        let sizePreset = app.descendants(matching: .any)["readerTextSizePicker"].firstMatch
        revealSetting(app, sizePreset, towardTop: true)
        sizePreset.buttons["较大"].tap()
        capture(app, "日语注音-设置与预览")
        app.selectTab("翻译")
        XCTAssertEqual(toggle.value as? String, "开启")
        expectation(for: NSPredicate(format: "value == '假名注音已开启'"), evaluatedWith: result)
        waitForExpectations(timeout: 10)
        XCTAssertGreaterThan(result.frame.height, plainHeight, "Saved text size applies immediately to the reading page")
        app.closeExpandedReaderIfOpen()
        app.openTranslationHistory()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-'"))
        XCTAssertEqual(rows.count, 1, "Changing a reading preference must not create another translation")
        rows.firstMatch.tap()
        let historyResult = app.scrollViews["recentResultScroll"].staticTexts["translationResult"]
        XCTAssertTrue(historyResult.waitForExistence(timeout: 5))
        XCTAssertEqual(historyResult.label, plain)
        let historyToggle = app.scrollViews["recentResultScroll"].buttons["translationFuriganaToggle"]
        historyToggle.tap()
        XCTAssertEqual(historyToggle.value as? String, "关闭")
        XCTAssertEqual(historyResult.label, plain)
        XCTAssertNotEqual(historyResult.value as? String, "假名注音已开启")
    }

    @MainActor func testJapaneseParagraphListTableAndLargeText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test", "--fixture-furigana"]
        app.launch()
        app.openTranslationHistory()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyRow-' ")).firstMatch.tap()
        let result = app.staticTexts["translationResult"]
        app.buttons["translationFuriganaToggle"].tap()
        expectation(for: NSPredicate(format: "value == '假名注音已开启'"), evaluatedWith: result)
        waitForExpectations(timeout: 10)
        capture(app, "日语注音-段落列表表格")
        let ending = app.staticTexts["translationParagraph-6"]
        reveal(app, ending)
        XCTAssertTrue(ending.label.contains("最後"))
        capture(app, "日语注音-表格与末段")
    }

    @MainActor private func changeFurigana(_ app: XCUIApplication, from old: String, to new: String) {
        let setting = app.switches["readerFuriganaToggle"]
        revealSetting(app, setting, towardTop: false)
        XCTAssertEqual(setting.value as? String, old)
        let track = setting.frame.width > 100
            ? setting.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -46, dy: 0))
            : setting.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        track.tap()
        let changed = expectation(for: NSPredicate(format: "value == %@", new), evaluatedWith: setting)
        wait(for: [changed], timeout: 5)
    }

    @MainActor private func revealSetting(_ app: XCUIApplication, _ element: XCUIElement, towardTop: Bool) {
        // A full swipe can move the switch straight from behind the tab bar to behind the navigation bar.
        // Drag the Form margin, outside both scrollable previews, and stop without momentum.
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.38))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.65))
        for _ in 0..<10 {
            var dragDown = towardTop
            if element.exists {
                let frame = element.frame
                let splitLine = app.descendants(matching: .any)["splitOrangeLine"].firstMatch
                let navBar = app.navigationBars.firstMatch
                let top = (splitLine.exists ? splitLine.frame.maxY : (navBar.exists ? navBar.frame.maxY : 120)) + 8
                let bottom = app.tabBars.firstMatch.frame.minY - 8
                if frame.minY >= top && frame.maxY <= bottom && element.isHittable { return }
                if !frame.isEmpty { dragDown = frame.minY < top }
            }
            let start = dragDown ? upper : lower
            start.press(forDuration: 0.08, thenDragTo: dragDown ? lower : upper,
                        withVelocity: .default, thenHoldForDuration: 0.28)
        }
        XCTFail("设置控件未完整滚入导航栏与标签栏之间：\(element)")
    }

    @MainActor private func reveal(_ app: XCUIApplication, _ element: XCUIElement) {
        for _ in 0..<10 {
            if element.isHittable && element.frame.minY > 110 && element.frame.maxY < app.frame.maxY - 100 { return }
            if element.exists && element.frame.minY < 110 { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable)
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

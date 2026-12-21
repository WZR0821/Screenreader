import XCTest

/// 2.3: 操作按钮 is the first row of 设置 and can show its result as a
/// notification; 识图 lifts the source text off the picture and draws the
/// translation on the background, with a reading animation before it.
final class Release230UITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor private func launch(_ extra: [String] = []) {
        continueAfterFailure = false
        app = XCUIApplication()
        // TEST_RUNNER_SCREENREADER_UI_DARK=1 runs the same steps in dark mode, for the screenshots.
        let dark = ProcessInfo.processInfo.environment["SCREENREADER_UI_DARK"] == "1" ? ["--fixture-dark"] : []
        app.launchArguments = ["--ui-test"] + extra + dark
        app.launch()
    }

    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        let dark = ProcessInfo.processInfo.environment["SCREENREADER_UI_DARK"] == "1"
        attachment.name = name + (dark ? "-深色" : ""); attachment.lifetime = .keepAlways; add(attachment)
    }

    // MARK: 设置

    @MainActor func testTheActionButtonComesFirstAndCanUseNotifications() {
        launch()
        app.tabBars.buttons["设置"].tap()
        let action = app.buttons["fullScreenShortcutLink"]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        let preferences = app.buttons["basicSettingsLink"]
        XCTAssertTrue(preferences.exists)
        XCTAssertLessThan(action.frame.minY, preferences.frame.minY, "操作按钮 is the first row")
        XCTAssertEqual(app.buttons.matching(identifier: "fullScreenShortcutLink").count, 1, "no second 操作按钮 row further down")
        attach("2.3-设置首页")

        action.tap()
        let toggle = app.switches["actionNotificationToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        // Turning it on asks for permission (the simulator remembers an answer
        // given in an earlier run).
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        toggle.switches.firstMatch.tap()
        let allow = springboard.buttons["允许"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        let on = NSPredicate(format: "value == '1'")
        expectation(for: on, evaluatedWith: toggle)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.switches["actionLanguageToggle"].firstMatch.isEnabled)
        attach("2.3-操作按钮-通知显示")
        // Off again: the window is back.
        toggle.switches.firstMatch.tap()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 5)
    }

    // MARK: 识图

    /// The scene fixture: a gradient banner, a photo, a cream card, a dark
    /// list and a red button, each with its own text colour.
    @MainActor func testImageLiftsTheTextOffEverySurface() {
        launch(["--fixture-image", "--fixture-layout", "--fixture-scene", "--fixture-reader-collapsed", "--fixture-delayed",
                "--fixture-overlay-metrics"])
        app.tabBars.buttons["翻译"].tap()
        app.segmentedControls["translationModePicker"].buttons["识图"].tap()
        let open = app.buttons["openCurrentImage"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        // While the answer is on its way the recognised lines are marked.
        let progress = app.descendants(matching: .any)["imageModuleProgress"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1.2)
        attach("2.3-识图-识别中")
        let title = app.buttons["imageTranslationBlock-1-0"]
        let translated = NSPredicate(format: "label == '早餐菜单'")
        expectation(for: translated, evaluatedWith: title)
        waitForExpectations(timeout: 40)
        // Let the reveal finish: the translation is still there afterwards
        // (an animation ending late once hid every block again).
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(title.exists && title.isHittable, "the translation stays on the picture")
        attach("2.3-识图-擦字排版")
        let blocks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'imageTranslationBlock-'"))
        var metrics: [String] = []
        for index in 0..<blocks.count {
            let block = blocks.element(boundBy: index)
            metrics.append("\(block.identifier)\t\(block.label)\t\(block.value as? String ?? "")\t\(block.frame)")
        }
        let report = XCTAttachment(string: metrics.joined(separator: "\n"))
        report.name = "2.3-识图-排版数据"; report.lifetime = .keepAlways; add(report)
        XCTAssertGreaterThanOrEqual(metrics.count, 10, "every line of the scene has its translation")
        for label in ["饮料", "咖啡", "加入购物车"] {
            XCTAssertGreaterThan(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).count, 0, label)
        }
        // Bold where the picture is bold (the title, the headings, the red
        // button), regular where it is regular.
        func weight(of label: String) -> String {
            let value = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch.value as? String ?? ""
            return value.contains("bold yes") ? "bold" : value.contains("bold no") ? "regular" : "?"
        }
        for label in ["早餐菜单", "饮料", "说明", "加入购物车"] { XCTAssertEqual(weight(of: label), "bold", label) }
        for label in ["咖啡", "茶", "橙汁", "苏打水", "数量"] { XCTAssertEqual(weight(of: label), "regular", label) }
        let original = app.descendants(matching: .any)["imageModuleOriginalToggle"].firstMatch
        if original.exists && original.isHittable {
            original.tap()
            Thread.sleep(forTimeInterval: 0.6)
            attach("2.3-识图-原图")
            original.tap()
        }
    }
}

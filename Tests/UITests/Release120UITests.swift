import XCTest

final class Release120UITests: XCTestCase {
    private var app: XCUIApplication!
    @MainActor private func launch() {
        continueAfterFailure = false
        app = XCUIApplication(); app.launchArguments = ["--ui-test", "--fixture-history"]
        app.launch()
    }

    @MainActor func testCustomTypographyInSettingsPersistsAcrossTabsAndResets() {
        launch()
        openReaderSettings()
        let size = app.sliders["readerFontSizeSlider"]
        reveal(size, towardTop: true)
        let sliderY = size.frame.minY
        attach("阅读字号-初始")
        dragTrack(size, from: 5.0 / 18.0, to: 0.995)
        print("阅读字号 y \(sliderY) → \(size.frame.minY)")
        attach("阅读字号-拖动后")
        XCTAssertEqual(size.frame.minY, sliderY, accuracy: 1, "Preview changes must not move the active slider")
        XCTAssertTrue(app.staticTexts["readerFontSizeValue"].wait(for: \.label, toEqual: "30 pt", timeout: 4))
        let chosenSize = app.staticTexts["readerFontSizeValue"].label
        XCTAssertGreaterThan(Int(chosenSize.split(separator: " ")[0]) ?? 0, 17)
        let font = app.buttons["readerFontPicker"]
        reveal(font); font.tap(); app.buttons["衬线字体"].tap()
        let weight = app.switches["readerEmphasisToggle"]
        reveal(weight); weight.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let line = app.sliders["readerLineSpacingSlider"]
        reveal(line); line.adjust(toNormalizedSliderPosition: 1)
        let chosenLine = settledReading(app.staticTexts["readerLineSpacingValue"])
        XCTAssertGreaterThan(Int(chosenLine.split(separator: " ")[0]) ?? 0, 5)
        let paragraph = app.sliders["readerParagraphSpacingSlider"]
        reveal(paragraph); paragraph.adjust(toNormalizedSliderPosition: 1)
        let chosenParagraph = settledReading(app.staticTexts["readerParagraphSpacingValue"])
        XCTAssertGreaterThan(Int(chosenParagraph.split(separator: " ")[0]) ?? 0, 14)
        attach("1.2.0-custom-spacing")
        app.selectTab("翻译")
        app.selectTab("设置")
        reveal(size, towardTop: true)
        XCTAssertEqual(app.staticTexts["readerFontSizeValue"].label, chosenSize)
        reveal(font); XCTAssertTrue(font.label.contains("衬线字体"))
        reveal(line); XCTAssertEqual(app.staticTexts["readerLineSpacingValue"].label, chosenLine)
        reveal(paragraph); XCTAssertEqual(app.staticTexts["readerParagraphSpacingValue"].label, chosenParagraph)
        let reset = app.buttons["resetReaderPreferences"]
        reveal(reset); reset.tap()
        reveal(line, towardTop: true); XCTAssertEqual(app.staticTexts["readerLineSpacingValue"].label, "5 pt")
        reveal(size, towardTop: true); XCTAssertEqual(app.staticTexts["readerFontSizeValue"].label, "17 pt")
        for _ in 0..<4 { app.swipeDown() }
        attach("1.2.0-reader-preview")
    }

    @MainActor func testTranslationFontSizeSliderStaysPutFromMinimumToMaximum() {
        launch()
        openReaderSettings()
        let slider = app.sliders["translationTextSizeSlider"]
        reveal(slider, towardTop: true)
        let value = app.staticTexts["translationTextSizeValue"]
        let y = slider.frame.minY
        dragTrack(slider, from: 10.0 / 24.0, to: 0.005)
        XCTAssertTrue(value.wait(for: \.label, toEqual: "16 pt", timeout: 4))
        XCTAssertEqual(value.label, "16 pt")
        print("翻译页字号 16 y \(y) → \(slider.frame.minY)")
        XCTAssertEqual(slider.frame.minY, y, accuracy: 1)
        attach("翻译页字号-最小")
        dragTrack(slider, from: 0.005, to: 0.995)
        XCTAssertTrue(value.wait(for: \.label, toEqual: "40 pt", timeout: 4))
        XCTAssertEqual(value.label, "40 pt")
        print("翻译页字号 40 y \(y) → \(slider.frame.minY)")
        XCTAssertEqual(slider.frame.minY, y, accuracy: 1)
        attach("翻译页字号-最大")
    }

    @MainActor func testSpacingAndSizePresetsReplaceCustomValues() {
        launch(); openReaderSettings()
        let size = app.sliders["readerFontSizeSlider"]
        reveal(size, towardTop: true); size.adjust(toNormalizedSliderPosition: 0.8)
        let sizes = app.descendants(matching: .any)["readerTextSizePicker"].firstMatch
        reveal(sizes); sizes.buttons["较大"].tap()
        XCTAssertEqual(app.staticTexts["readerFontSizeValue"].label, "20 pt")
        let line = app.sliders["readerLineSpacingSlider"]
        reveal(line); line.adjust(toNormalizedSliderPosition: 1)
        let paragraph = app.sliders["readerParagraphSpacingSlider"]
        reveal(paragraph); paragraph.adjust(toNormalizedSliderPosition: 1)
        let spacing = app.descendants(matching: .any)["readerSpacingPicker"].firstMatch
        reveal(spacing, towardTop: true); spacing.buttons["紧凑"].tap()
        reveal(line); XCTAssertEqual(app.staticTexts["readerLineSpacingValue"].label, "2 pt")
        reveal(paragraph); XCTAssertEqual(app.staticTexts["readerParagraphSpacingValue"].label, "8 pt")
    }

    @MainActor func testAccessibilitySizeKeepsSettingsReachable() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-test", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["sourceLanguageButton"].isHittable)
        XCTAssertTrue(app.buttons["targetLanguageButton"].isHittable)
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["settingsAccessibleScroll"].waitForExistence(timeout: 5))
        attach("设置首页-AX5-三步说明与分界线")
        let usage = app.buttons["usageGuideLink"]
        for _ in 0..<12 where !usage.isHittable { app.swipeUp() }
        XCTAssertTrue(usage.isHittable)
        let credit = app.staticTexts["developerCredit"]
        for _ in 0..<5 where !credit.isHittable { app.swipeUp() }
        XCTAssertTrue(credit.isHittable)
        attach("1.2.0-accessibility-settings")
    }

    // UIKit can still be sending the last slider updates when adjust returns.
    // Capture a stable value before leaving, then require it verbatim on return.
    @MainActor private func settledReading(_ value: XCUIElement) -> String {
        var previous = value.label
        for _ in 0..<5 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.45))
            let current = value.label
            if current == previous { return current }
            previous = current
        }
        XCTFail("间距读数未稳定：\(value.identifier)")
        return previous
    }

    // WakeSlider draws its own track over the accessibility UISlider. Drag
    // across that track at a fixed screen Y, including the first and last bars.
    @MainActor private func dragTrack(_ slider: XCUIElement, from start: CGFloat, to end: CGFloat) {
        let rect = slider.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func point(_ x: CGFloat) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: rect.minX + x * rect.width, dy: rect.midY))
        }
        point(start).press(forDuration: 0.12, thenDragTo: point(end), withVelocity: .slow, thenHoldForDuration: 0.25)
    }

    @MainActor private func openReaderSettings() {
        app.tabBars.buttons["设置"].tap(); app.buttons["displaySettingsLink"].tap(); app.buttons["readerSettingsLink"].tap()
    }
    @MainActor private func reveal(_ element: XCUIElement, towardTop: Bool = false) {
        for _ in 0..<12 {
            if element.exists && element.isHittable && element.frame.minY > 110 && element.frame.maxY < app.frame.maxY - 100 { return }
            if element.exists ? element.frame.minY < 110 : towardTop { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable)
    }
    @MainActor private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

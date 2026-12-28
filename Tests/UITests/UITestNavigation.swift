import XCTest

extension XCUIApplication {
    /// On iOS 26 a scrolled tab can collapse the bar to the selected button.
    @MainActor func selectTab(_ title: String) {
        let target = tabBars.buttons[title]
        if !target.exists {
            let first = tabBars.buttons.firstMatch
            if first.waitForExistence(timeout: 5), !target.exists { first.tap() }
        }
        guard target.waitForExistence(timeout: 5) else {
            XCTFail("未找到底部标签「\(title)」")
            return
        }
        target.tap()
    }

    /// Waits for a result and leaves it in reading form. Since 3.0.0 (55) full reading
    /// presentation lives inside the expanded reader; if still on the split translation page,
    /// open the expanded reader first (D9).
    @MainActor func showReadingPresentation() {
        let picker = segmentedControls["translationPresentationPicker"]
        let copy = buttons["copyTranslation"]
        let expand = buttons["expandTranslationReader"].firstMatch
        let deadline = Date().addingTimeInterval(45)
        while !picker.exists && !copy.exists && Date() < deadline {
            if expand.exists && expand.isHittable {
                openExpandedTranslationReader(timeout: 10)
                break
            }
            _ = copy.waitForExistence(timeout: 0.8)
        }
        if !picker.exists && !copy.exists {
            _ = copy.waitForExistence(timeout: 15)
        }
        XCTAssertTrue(picker.exists || copy.exists, "No translation result appeared")
        guard picker.exists else { return }
        revealForNavigation(picker); picker.buttons["阅读"].tap()
    }

    @MainActor func revealForNavigation(_ element: XCUIElement) {
        for _ in 0..<12 {
            if element.isHittable && element.frame.minY > 100 && element.frame.maxY < frame.maxY - 90 { return }
            if element.exists && element.frame.minY < 100 { swipeDown() } else { swipeUp() }
        }
        XCTAssertTrue(element.isHittable)
    }

    @MainActor func dismissKeyboard() {
        let finish = buttons["finishEditingButton"].firstMatch
        if finish.waitForExistence(timeout: 1.5) && finish.isHittable { finish.tap(); return }
        let dictDone = buttons["dismissDictionaryKeyboard"].firstMatch
        if dictDone.exists && dictDone.isHittable { dictDone.tap(); return }
        if keyboards.buttons["完成"].exists { keyboards.buttons["完成"].tap(); return }
        let done = buttons["完成"].firstMatch
        if done.exists && done.isHittable { done.tap() }
    }

    @MainActor func openTranslationHistory() {
        closeExpandedReaderIfOpen()
        let recent = buttons["recentTranslationsButton"].firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 5), "recentTranslationsButton")
        recent.tap()
        let all = buttons["viewAllRecentTranslations"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5), "viewAllRecentTranslations")
        all.tap()
        XCTAssertTrue(waitForPage("翻译记录", timeout: 5), "翻译记录")
    }

    /// C3: Waits for either a new `SplitPageHeader` (`splitHeaderTitle`) or a system `navigationBar`.
    @MainActor func waitForPage(_ title: String, timeout: TimeInterval = 5) -> Bool {
        let headerTitle = staticTexts.matching(NSPredicate(format: "identifier == 'splitHeaderTitle' AND label == %@", title)).firstMatch
        let navBar = navigationBars[title]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if headerTitle.exists || navBar.exists { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        return headerTitle.exists || navBar.exists
    }

    @MainActor func hasPage(_ title: String) -> Bool {
        let headerTitle = staticTexts.matching(NSPredicate(format: "identifier == 'splitHeaderTitle' AND label == %@", title)).firstMatch
        return headerTitle.exists || navigationBars[title].exists
    }

    /// C3: Taps the top-left back/close button of a `SplitPageHeader` page, falling back to the system navigation bar.
    @MainActor func goBack() {
        let namedBackIDs = [
            "splitHeaderBack", "historyBackButton", "closeTranslationInfo",
            "closeFetchedModels", "closeModelSwitcher", "closeAIHelp",
            "readerBackButton", "recentDetailBackButton", "dictionaryDetailBack",
            "favoritesBack", "discardChangesButton", "cancelCredentialsButton",
            "cancelAddModel", "cancelAddProvider"
        ]
        for id in namedBackIDs {
            let btn = buttons[id].firstMatch
            if btn.exists && btn.isHittable {
                btn.tap()
                return
            }
        }
        let suffixBack = buttons.matching(NSPredicate(format: "identifier ENDSWITH 'Back'")).firstMatch
        if suffixBack.exists && suffixBack.isHittable {
            suffixBack.tap()
            return
        }
        let topLeftBack = buttons.matching(NSPredicate(format: "label IN {'返回', '关闭', '完成', 'Back', 'Close'}")).allElementsBoundByIndex.first {
            $0.exists && $0.isHittable && $0.frame.minY < 160 && $0.frame.minX < 130
        }
        if let topLeftBack {
            topLeftBack.tap()
            return
        }
        let navBtn = navigationBars.buttons.element(boundBy: 0)
        if navBtn.exists {
            navBtn.tap()
        }
    }

    @MainActor func switchTranslationMode(_ raw: String) {
        let chevron = buttons["switchModuleButton"].firstMatch
        XCTAssertTrue(chevron.waitForExistence(timeout: 5), "switchModuleButton")
        chevron.tap()
        let option = buttons["moduleOption-\(raw)"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), "moduleOption-\(raw)")
        option.tap()
    }

    @MainActor func pickLanguages(sourceCode: String? = nil, targetCode: String? = nil, autoDetect: Bool? = nil) {
        let opener = targetCode != nil && sourceCode == nil
            ? buttons["targetLanguageButton"].firstMatch
            : buttons["sourceLanguageButton"].firstMatch
        XCTAssertTrue(opener.waitForExistence(timeout: 5), "language picker opener")
        opener.tap()
        let toggle = switches["autoDetectSourceToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "autoDetectSourceToggle")

        if let autoDetect {
            let isOn = (toggle.value as? String) == "1"
            if isOn != autoDetect {
                let targetCoord = toggle.frame.width > 80
                    ? toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
                    : toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                targetCoord.tap()
            }
        }
        if let sourceCode {
            let btn = buttons["pickerSource-\(sourceCode)"].firstMatch
            XCTAssertTrue(btn.waitForExistence(timeout: 5), "pickerSource-\(sourceCode)")
            btn.tap()
        }
        if let targetCode {
            let btn = buttons["pickerTarget-\(targetCode)"].firstMatch
            XCTAssertTrue(btn.waitForExistence(timeout: 5), "pickerTarget-\(targetCode)")
            btn.tap()
        }

        // Dismiss the sheet downwards so `onCommit` fires on disappear.
        let sheetStart = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let sheetEnd = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        sheetStart.press(forDuration: 0.05, thenDragTo: sheetEnd)
        if toggle.exists {
            swipeDown()
        }
        _ = toggle.waitForNonExistence(timeout: 4)
    }

    /// D2: Waits until `expandTranslationReader` settles in place (two consecutive stable frames)
    /// and is hittable so the tap never misses during the 0.85s orange-line sweep, then confirms
    /// the expanded reader actually opened.
    @MainActor func openExpandedTranslationReader(timeout: TimeInterval = 25) {
        let expand = buttons["expandTranslationReader"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: timeout), "expandTranslationReader")

        let settleDeadline = Date().addingTimeInterval(4.0)
        var previousFrame = CGRect.null
        while Date() < settleDeadline {
            let current = expand.frame
            if expand.isHittable,
               !current.isEmpty,
               !previousFrame.isNull,
               abs(current.minX - previousFrame.minX) < 1.0,
               abs(current.minY - previousFrame.minY) < 1.0 {
                break
            }
            previousFrame = current
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }

        expand.tap()
        let readerOpen = buttons["readerBackButton"].firstMatch
        let copy = buttons["copyTranslation"].firstMatch
        let result = staticTexts["translationResult"].firstMatch
        if !readerOpen.waitForExistence(timeout: 4) && !copy.exists && !result.exists {
            if expand.exists && expand.isHittable { expand.tap() }
            XCTAssertTrue(
                readerOpen.waitForExistence(timeout: 8) || copy.exists || result.exists,
                "Expanded translation reader did not open"
            )
        }
    }

    @MainActor func closeExpandedReaderIfOpen() {
        let back = buttons["readerBackButton"].firstMatch
        if back.exists && back.isHittable { back.tap(); return }
        let recentBack = buttons["recentDetailBackButton"].firstMatch
        if recentBack.exists && recentBack.isHittable { recentBack.tap(); return }
        if navigationBars["译文"].exists { navigationBars["译文"].buttons.element(boundBy: 0).tap() }
    }

    /// D1: Shared dictionary lookup helper.
    /// Waits up to 3s for a single-hit entry to hoist directly onto the dictionary home page
    /// (dismissing the keyboard without tapping a "similar word" row); only taps the first
    /// list row when no entry hoisted automatically.
    @MainActor func openDictionaryEntry(_ word: String) {
        let field = textFields["dictionarySearchField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), "dictionarySearchField")
        field.tap()
        let clear = buttons["clearDictionarySearch"].firstMatch
        if clear.exists && clear.isHittable { clear.tap() }
        else if buttons["清除输入"].firstMatch.exists && buttons["清除输入"].firstMatch.isHittable {
            buttons["清除输入"].firstMatch.tap()
        }
        field.typeText(word)

        let headword = staticTexts["dictionaryHeadword"].firstMatch
        if headword.waitForExistence(timeout: 3.0) {
            if keyboards.firstMatch.exists {
                dismissKeyboard()
                _ = keyboards.firstMatch.waitForNonExistence(timeout: 3)
            }
            XCTAssertTrue(headword.waitForExistence(timeout: 5), word)
            return
        }

        if keyboards.firstMatch.exists {
            dismissKeyboard()
            _ = keyboards.firstMatch.waitForNonExistence(timeout: 3)
        }
        if headword.exists { return }

        let result = buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dictionaryResult-'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 8), word)
        result.tap()
        XCTAssertTrue(headword.waitForExistence(timeout: 8), word)
    }

    /// D1: Returns to the dictionary home idle state whether currently on a pushed detail/favorites
    /// page or already on the home page with a hoisted entry.
    @MainActor func returnToDictionaryHome() {
        let detailBack = buttons["dictionaryDetailBack"].firstMatch
        if detailBack.exists && detailBack.isHittable {
            detailBack.tap()
            _ = textFields["dictionarySearchField"].firstMatch.waitForExistence(timeout: 5)
            return
        }
        let favBack = buttons["favoritesBack"].firstMatch
        if favBack.exists && favBack.isHittable {
            favBack.tap()
            _ = textFields["dictionarySearchField"].firstMatch.waitForExistence(timeout: 5)
            return
        }
        if textFields["dictionarySearchField"].firstMatch.exists {
            let clear = buttons["clearDictionarySearch"].firstMatch
            if clear.exists && clear.isHittable { clear.tap() }
            else if buttons["清除输入"].firstMatch.exists && buttons["清除输入"].firstMatch.isHittable {
                buttons["清除输入"].firstMatch.tap()
            }
            if keyboards.firstMatch.exists { dismissKeyboard() }
            return
        }
        navigationBars.buttons.element(boundBy: 0).tap()
    }
}

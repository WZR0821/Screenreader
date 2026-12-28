import XCTest

final class ShortcutsSystemTests: XCTestCase {
    /// The editor's run button: “运行快捷指令” up to iOS 18, a ▶ labelled “播放” in iOS 26's bottom bar.
    @MainActor private func runButton(_ shortcuts: XCUIApplication) -> XCUIElement {
        shortcuts.buttons.matching(NSPredicate(format: "label IN %@", ["运行快捷指令", "播放"])).firstMatch
    }

    @MainActor func testImportFullShortcutAndReadLastParagraphInSystemQuickLook() {
        runFullShortcut(languagePicker: false)
    }

    // Check the actual end of the text, not just a label present offscreen.
    @MainActor private func verifyContinuousReading(owner: XCUIApplication, system: XCUIApplication, app: XCUIApplication) {
        XCTAssertFalse(owner.buttons["上一页"].exists)
        XCTAssertFalse(owner.buttons["下一页"].exists)
        let body = owner.staticTexts.matching(NSPredicate(format: "label CONTAINS '全文结束：最后一段可以读到。'")).firstMatch
        let details = owner.buttons["查看详情"].firstMatch
        func capture(_ name: String, text: XCUIElement) {
            let screenshot = system.screenshot()
            let image = XCTAttachment(screenshot: screenshot)
            image.name = name; image.lifetime = .keepAlways; add(image)
            // AX still reports every line when Shortcuts fails to draw an oversized layer.
            // Check contrast inside a visible paragraph, excluding the buttons.
            guard let screen = screenshot.image.cgImage else { return XCTFail("没有截到弹窗") }
            let scale = CGFloat(screen.width) / system.frame.width
            let visible = text.frame.intersection(CGRect(x: 0, y: 0, width: system.frame.width, height: details.frame.minY - 10))
            guard !visible.isEmpty, let paragraph = screen.cropping(to: visible.applying(.init(scaleX: scale, y: scale))),
                  let context = CGContext(data: nil, width: paragraph.width, height: paragraph.height, bitsPerComponent: 8,
                                          bytesPerRow: paragraph.width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = context.data else {
                return XCTFail("\(name)没有可见段落")
            }
            context.draw(paragraph, in: CGRect(x: 0, y: 0, width: paragraph.width, height: paragraph.height))
            let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: paragraph.width * paragraph.height)
            XCTAssertGreaterThan(Int(pixels.max() ?? 0) - Int(pixels.min() ?? 0), 125, "\(name)弹窗正文空白")
            withExtendedLifetime(context) {}
        }
        XCTAssertTrue(body.waitForExistence(timeout: 6))
        let first = owner.staticTexts.matching(NSPredicate(format: "label CONTAINS '这段译文用于核验'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        let initial = first.frame
        let bottom = min(details.frame.minY, owner.frame.height) - 10
        let top = initial.minY - 45
        capture("全文顶部", text: first)
        XCTAssertGreaterThan(body.frame.maxY, bottom)
        let origin = owner.coordinate(withNormalizedOffset: .zero)
        let low = origin.withOffset(CGVector(dx: owner.frame.midX, dy: bottom - 30))
        let high = origin.withOffset(CGVector(dx: owner.frame.midX, dy: top))
        // The banner can still be decelerating when XCTest returns. Swiping
        // again after the text reaches the bottom dismisses the whole card.
        func scroll(_ from: XCUICoordinate, _ to: XCUICoordinate) {
            from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .default, thenHoldForDuration: 0.28)
            var last = body.frame.maxY
            for _ in 0..<10 {
                Thread.sleep(forTimeInterval: 0.4)
                let current = body.frame.maxY
                if abs(current - last) < 1 { break }
                last = current
            }
        }
        for _ in 0..<16 {
            if body.frame.maxY <= bottom + 4 { break }
            scroll(low, high)
        }
        capture("全文末尾", text: body)
        XCTAssertLessThan(first.frame.minY, initial.minY - 30)
        XCTAssertLessThanOrEqual(body.frame.maxY, bottom + 4)
        XCTAssertGreaterThan(body.frame.maxY, top)
        XCTAssertNotEqual(app.state, .runningForeground)
        for _ in 0..<16 {
            if first.frame.minY >= initial.minY - 4 { break }
            scroll(high, low)
        }
        XCTAssertEqual(first.frame.minY, initial.minY, accuracy: 5)
        XCTAssertNotEqual(app.state, .runningForeground)
    }

    // SpringBoard exposes the interactive snippet's Button in local coordinates
    // and its text child in screen coordinates. Tap the visible label's centre.
    @MainActor private func tapSnippet(_ button: XCUIElement, owner: XCUIApplication) {
        let text = button.staticTexts.firstMatch
        // During a snippet refresh the button can return before its screen-space label.
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if text.exists && !text.frame.isEmpty { break }
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.25)))
        }
        if text.exists && !text.frame.isEmpty {
            let visible = NSPredicate { object, _ in
                guard let element = object as? XCUIElement else { return false }
                return !element.frame.isEmpty && owner.frame.contains(element.frame)
            }
            if !owner.frame.contains(text.frame) {
                expectation(for: visible, evaluatedWith: text)
                waitForExpectations(timeout: 6)
            }
            let frame = text.frame
            XCTAssertTrue(owner.frame.contains(frame))
            owner.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: frame.midX - owner.frame.minX, dy: frame.midY - owner.frame.minY)).tap()
        } else {
            XCTAssertTrue(button.isHittable)
            button.tap()
        }
    }

    @MainActor private func openLanguageMenu(_ button: XCUIElement, owner: XCUIApplication, choice: XCUIElement) {
        tapSnippet(button, owner: owner)
        // SpringBoard can keep the previous card visible while the intent is running.
        // Do not tap again: a second tap would close the newly opened menu.
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            if choice.exists || (button.exists && button.value as? String == "已展开") { return }
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.25)))
        }
    }

    @MainActor func testShortcutLanguageCardThenFullText() {
        runFullShortcut(languagePicker: true)
    }

    @MainActor func testResultCardTranslatesWithoutOpeningReader() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive result snippets need iOS 26") }
        runFullShortcut(languagePicker: true, resultCard: true)
    }

    @MainActor func testClipboardCardNeedsNoScreenshotOrAppSwitch() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive result snippets need iOS 26") }
        runFullShortcut(languagePicker: true, resultCard: true, clipboard: true)
    }

    @MainActor func testCardPreservesScreenshotRowsAndTableWhenTogglingSources() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive result snippets need iOS 26") }
        runFullShortcut(languagePicker: true, resultCard: true, menuLayout: true)
    }

    @MainActor private func runFullShortcut(languagePicker: Bool, resultCard: Bool = false,
                                          clipboard: Bool = false, menuLayout: Bool = false) {
        continueAfterFailure = false
        // Dismiss a previous system reader/runner before importing another copy.
        XCUIApplication(bundleIdentifier: "com.apple.shortcuts").terminate()
        XCUIDevice.shared.press(.home)
        let app = XCUIApplication()
        // 原图直译 is off by default since 1.3.3; this test reads it in Quick Look.
        app.launchArguments = ["--ui-test", "--fixture-reader", "--fixture-image-overlay"]
        app.launchArguments += clipboard ? ["--fixture-layout"] : ["--fixture-long", "--fixture-askmode", "--fixture-reader-collapsed"]
        if menuLayout { app.launchArguments = ["--ui-test", "--fixture-layout", "--fixture-card-layout", "--fixture-image-overlay"] }
        if languagePicker { app.launchArguments.append("--fixture-language-card") }
        // 3.0.0 (54): the card no longer sets a long text smaller. Read to the
        // end what fits; Build54IntegrationTests looks at what does not.
        if resultCard { app.launchArguments.append("--fixture-card-fits") }
        app.launch()
        app.tabBars.buttons["设置"].tap()
        let entry = app.buttons["fullScreenShortcutLink"]
        for _ in 0..<4 where !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.waitForExistence(timeout: 5)); entry.tap()
        let installer = app.buttons[clipboard ? "importTextCardShortcut" : resultCard ? "importCardShortcut" : "importFullShortcut"]
        // List creates off-screen install rows lazily, particularly on smaller displays.
        for _ in 0..<4 where !installer.isHittable { app.swipeUp() }
        XCTAssertTrue(installer.waitForExistence(timeout: 5))
        installer.tap()
        let shareDebug = XCTAttachment(string: app.debugDescription)
        shareDebug.name = "分享指令文件界面"; shareDebug.lifetime = .keepAlways; add(shareDebug)
        let cells = app.cells.containing(NSPredicate(format: "label == %@", "快捷指令"))
        _ = cells.firstMatch.waitForExistence(timeout: 5)
        let bounds = app.frame
        func canTap(_ target: XCUIElement) -> Bool {
            // XCTest itself can fail when asked for a hit point on a hidden
            // share-sheet cell with infinite coordinates. Check the frame first.
            let frame = target.frame
            guard !frame.isEmpty, !frame.isInfinite, frame.minX.isFinite, frame.minY.isFinite,
                  frame.maxX.isFinite, frame.maxY.isFinite, bounds.intersects(frame) else { return false }
            return target.isHittable
        }
        guard let shareTarget = cells.allElementsBoundByIndex.first(where: canTap)
            ?? app.staticTexts.matching(identifier: "快捷指令").allElementsBoundByIndex.first(where: canTap) else {
            return XCTFail("分享面板中没有位置有效且可点的「快捷指令」")
        }
        shareTarget.tap()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        // A cold launch may spend several seconds on the Shortcuts splash
        // screen. Wait for the actual foreground handoff before querying it.
        XCTAssertTrue(shortcuts.wait(for: .runningForeground, timeout: 30))
        let addButton = shortcuts.buttons["添加快捷指令"]
        if !addButton.waitForExistence(timeout: 30) {
            let debug = XCTAttachment(string: app.debugDescription + "\n" + shortcuts.debugDescription)
            debug.name = "导入诊断"; debug.lifetime = .keepAlways; add(debug)
        }
        XCTAssertTrue(addButton.exists)
        addButton.tap()
        let run = runButton(shortcuts)
        if clipboard {
            UIPasteboard.general.setItems([["public.utf8-plain-text": "Breakfast menu\nFreshly made every morning.\nServed until noon."]],
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(150)])
        }
        let replace = shortcuts.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["替换", "Replace"])).firstMatch
        if !run.waitForExistence(timeout: 5), replace.exists { replace.tap() }
        if run.waitForExistence(timeout: 5) {
            run.tap()
        } else {
            if shortcuts.navigationBars.buttons["快捷指令"].exists { shortcuts.navigationBars.buttons["快捷指令"].tap() }
            let full = shortcuts.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", clipboard ? "读屏文字" : resultCard ? "读屏弹窗" : "读屏全文")).firstMatch
            if !full.waitForExistence(timeout: 5) { shortcuts.swipeDown() }
            XCTAssertTrue(full.waitForExistence(timeout: 5), shortcuts.debugDescription)
            full.tap()
        }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        var pickedMode = false
        var applied = false
        for _ in 0..<22 {
            if system.webViews["QLWKWebViewControllerWkWebViewAccessibilityIdentifier"].waitForExistence(timeout: 3) { break }
            for owner in [shortcuts, system] {
                // 2.0 names the choices AI · 简洁 / AI · 精细 / AI · 看图讲解.
                let choice = owner.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "AI · 简洁")).firstMatch
                if choice.exists {
                    let modes = XCTAttachment(screenshot: system.screenshot())
                    modes.name = "操作按钮选择模式"; modes.lifetime = .keepAlways; add(modes)
                    choice.tap(); pickedMode = true
                }
                if #available(iOS 26, *), languagePicker, !applied {
                    let target = owner.buttons.matching(NSPredicate(format: "label BEGINSWITH '译文语言' OR label BEGINSWITH '译（'")).firstMatch
                    if target.exists {
                        let card = XCTAttachment(screenshot: system.screenshot())
                        card.name = "弹窗选语言-系统卡片"; card.lifetime = .keepAlways; add(card)
                        if menuLayout || clipboard {
                            func line(_ label: String) -> XCUIElement {
                                owner.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
                            }
                            if menuLayout {
                                func checkColumns() {
                                    XCTAssertTrue(line("饮料").waitForExistence(timeout: 6))
                                    XCTAssertEqual(line("饮料").frame.minY, line("说明").frame.minY, accuracy: 3)
                                    XCTAssertLessThan(line("饮料").frame.minX, line("说明").frame.minX)
                                    XCTAssertEqual(line("咖啡").frame.minY, line("茶").frame.minY, accuracy: 3)
                                    XCTAssertEqual(line("咖啡").frame.minX, line("橙汁").frame.minX, accuracy: 3)
                                    XCTAssertEqual(line("茶").frame.minX, line("苏打水").frame.minX, accuracy: 3)
                                    XCTAssertEqual(line("商品").frame.minY, line("价格").frame.minY, accuracy: 3)
                                    XCTAssertEqual(line("450 日元").frame.maxX, line("300 日元").frame.maxX, accuracy: 3)
                                }
                                checkColumns()
                                tapSnippet(owner.buttons["对照"].firstMatch, owner: owner)
                                XCTAssertTrue(owner.buttons["对照"].firstMatch.waitForExistence(timeout: 8))
                                let paired = XCTAttachment(screenshot: system.screenshot())
                                paired.name = "弹窗-菜单逐行对照"; paired.lifetime = .keepAlways; add(paired)
                                // Vision can combine the two first lines as one paragraph.
                                let english = owner.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Breakfast menu'")).firstMatch
                                let chinese = owner.staticTexts.matching(NSPredicate(format: "label CONTAINS '早餐菜单'")).firstMatch
                                XCTAssertTrue(english.waitForExistence(timeout: 5))
                                XCTAssertLessThan(english.frame.midY, chinese.frame.midY)
                                XCTAssertLessThan(line("Drinks").frame.midY, line("饮料").frame.midY)
                                checkColumns()
                                tapSnippet(owner.buttons["更多"].firstMatch, owner: owner)
                                XCTAssertTrue(owner.buttons["复制原文"].firstMatch.waitForExistence(timeout: 8))
                                XCTAssertTrue(owner.buttons["复制译文"].exists)
                                tapSnippet(owner.buttons["原图直译"].firstMatch, owner: owner)
                                XCTAssertTrue(owner.buttons["返回阅读"].firstMatch.waitForExistence(timeout: 15))
                                XCTAssertTrue(owner.buttons["原图对照"].exists)
                                let overlay = XCTAttachment(screenshot: system.screenshot())
                                overlay.name = "卡片-原图直译"; overlay.lifetime = .keepAlways; add(overlay)
                                tapSnippet(owner.buttons["原图对照"].firstMatch, owner: owner)
                                XCTAssertTrue(owner.buttons["原图直译"].firstMatch.waitForExistence(timeout: 10))
                                tapSnippet(owner.buttons["返回阅读"].firstMatch, owner: owner)
                                XCTAssertTrue(owner.buttons["返回阅读"].firstMatch.waitForNonExistence(timeout: 8))
                                XCTAssertTrue(english.waitForExistence(timeout: 5))
                            } else {
                                let collapse = owner.buttons["对照"].firstMatch
                                XCTAssertTrue(collapse.waitForExistence(timeout: 8))
                                let labels = ["Breakfast menu", "早餐菜单", "Freshly made every morning.", "每天早上新鲜制作。",
                                              "Served until noon.", "供应至中午。"]
                                let frames = labels.map { line($0).frame }
                                for (upper, lower) in zip(frames, frames.dropFirst()) {
                                    XCTAssertLessThan(upper.midY, lower.midY)
                                    XCTAssertEqual(upper.minX, lower.minX, accuracy: 2)
                                }
                                tapSnippet(collapse, owner: owner)
                                XCTAssertTrue(owner.buttons["对照"].firstMatch.waitForExistence(timeout: 8))
                                XCTAssertTrue(line("Breakfast menu").waitForNonExistence(timeout: 8))
                                XCTAssertTrue(owner.staticTexts.matching(NSPredicate(format: "label CONTAINS '供应至中午。'")).firstMatch.exists)
                            }
                            XCTAssertNotEqual(app.state, .runningForeground)
                            let end = owner.buttons.matching(NSPredicate(format: "label IN %@", ["完成","Done", "取消", "Cancel"])).firstMatch
                            XCTAssertTrue(end.waitForExistence(timeout: 8))
                            end.tap()
                            XCTAssertTrue(runButton(shortcuts).waitForExistence(timeout: 10))
                            return
                        }
                        if resultCard {
                            verifyContinuousReading(owner: owner, system: system, app: app)
                            tapSnippet(owner.buttons["对照"].firstMatch, owner: owner)
                            XCTAssertTrue(owner.buttons["对照"].firstMatch.waitForExistence(timeout: 8))
                            verifyContinuousReading(owner: owner, system: system, app: app)
                        }
                        let ja = owner.buttons["日语"].firstMatch
                        openLanguageMenu(target, owner: owner, choice: ja)
                        XCTAssertTrue(ja.waitForExistence(timeout: 10))
                        tapSnippet(ja, owner: owner)
                        XCTAssertTrue(ja.waitForNonExistence(timeout: 30))
                        let source = owner.buttons.matching(NSPredicate(format: "label BEGINSWITH '原文语言' OR label BEGINSWITH '原（'")).firstMatch
                        XCTAssertTrue(source.waitForExistence(timeout: 8))
                        let en = owner.buttons["英语"].firstMatch
                        openLanguageMenu(source, owner: owner, choice: en)
                        XCTAssertTrue(en.waitForExistence(timeout: 8))
                        tapSnippet(en, owner: owner)
                        XCTAssertTrue(en.waitForNonExistence(timeout: 30))
                        let confirm = owner.buttons["重新翻译"].firstMatch
                        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
                        tapSnippet(confirm, owner: owner)
                        XCTAssertTrue(confirm.waitForNonExistence(timeout: 65))
                        let updated = owner.buttons.matching(NSPredicate(format: "label BEGINSWITH '译文语言，日语' OR label BEGINSWITH '译（日）'")).firstMatch
                        XCTAssertTrue(updated.waitForExistence(timeout: 10))
                        if resultCard {
                            // The language button updates before the translated text finishes replacing the previous card.
                            let japanese = owner.staticTexts.matching(NSPredicate(format: "label CONTAINS '最後の段落まで読めます。'")).firstMatch
                            XCTAssertTrue(japanese.waitForExistence(timeout: 10))
                            let previous = owner.staticTexts.matching(NSPredicate(format: "label CONTAINS '这段译文用于核验'")).firstMatch
                            XCTAssertTrue(previous.waitForNonExistence(timeout: 5))
                            XCTAssertTrue(owner.buttons["对照"].firstMatch.waitForExistence(timeout: 8))
                        }
                        let done = XCTAttachment(screenshot: system.screenshot())
                        done.name = "系统卡片-重译后"; done.lifetime = .keepAlways; add(done)
                        if resultCard {
                            XCTAssertFalse(system.webViews.firstMatch.exists)
                            XCTAssertNotEqual(app.state, .runningForeground)
                            XCTAssertFalse(owner.buttons["Continue"].exists)
                            tapSnippet(owner.buttons["更多"].firstMatch, owner: owner)
                            let furigana = owner.buttons["日语注音"].firstMatch
                            XCTAssertTrue(furigana.waitForExistence(timeout: 6))
                            tapSnippet(furigana, owner: owner)
                            XCTAssertTrue(owner.buttons["收起注音"].firstMatch.waitForExistence(timeout: 8))
                            let annotated = owner.staticTexts.matching(NSPredicate(format: "label CONTAINS '日本語（にほんご）'")).firstMatch
                            XCTAssertTrue(annotated.waitForExistence(timeout: 6))
                            let ruby = XCTAttachment(screenshot: system.screenshot())
                            ruby.name = "卡片-日语注音"; ruby.lifetime = .keepAlways; add(ruby)
                            let details = owner.buttons["查看详情"].firstMatch
                            XCTAssertTrue(details.waitForExistence(timeout: 8))
                            details.tap()
                            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 12))
                            XCTAssertTrue(app.buttons["closeReaderPopup"].waitForExistence(timeout: 8))
                            let page = app.webViews.firstMatch
                            XCTAssertTrue(page.staticTexts["对照原文"].waitForExistence(timeout: 20))
                            XCTAssertTrue(page.staticTexts["日语注音"].exists)
                            XCTAssertTrue(page.staticTexts["原图直译"].exists)
                            XCTAssertTrue(page.staticTexts.matching(NSPredicate(format: "label CONTAINS '→ 日语'")).firstMatch.exists)
                            let before = page.staticTexts.count
                            page.staticTexts["对照原文"].tap()
                            let hidden = NSPredicate { _, _ in page.staticTexts.count < before }
                            XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: hidden, object: nil)], timeout: 6), .completed)
                            page.staticTexts["对照原文"].tap()
                            let full = XCTAttachment(screenshot: app.screenshot())
                            full.name = "查看详情-全文日语对照"; full.lifetime = .keepAlways; add(full)
                            app.buttons["closeReaderPopup"].tap()
                            shortcuts.activate()
                            XCTAssertTrue(runButton(shortcuts).waitForExistence(timeout: 10), "快捷指令应已结束，编辑器应重新出现运行按钮")
                            XCTAssertTrue(owner.buttons["对照"].firstMatch.waitForNonExistence(timeout: 5))
                            let idle = XCTAttachment(screenshot: shortcuts.screenshot())
                            idle.name = "读屏弹窗-详情后运行结束"; idle.lifetime = .keepAlways; add(idle)
                            return
                        }
                        let go = owner.buttons.matching(NSPredicate(format: "label IN %@", ["继续", "Continue"])).firstMatch
                        XCTAssertTrue(go.waitForExistence(timeout: 10))
                        go.tap()
                        applied = true
                    }
                }
                for label in ["始终允许", "Always Allow", "允许一次", "Allow Once", "允许", "Allow", "允许粘贴", "Allow Paste"] {
                    if owner.buttons[label].exists { owner.buttons[label].tap(); break }
                }
            }
        }
        XCTAssertFalse(resultCard, "Missing result snippet")
        XCTAssertTrue(pickedMode, "Saved ask preference should prompt before translation")
        let debug = XCTAttachment(string: shortcuts.debugDescription + "\n" + system.debugDescription)
        debug.name = "全文弹窗界面结构"; debug.lifetime = .keepAlways; add(debug)
        let screenshot = XCTAttachment(screenshot: system.screenshot()); screenshot.name = "全文弹窗首屏"; screenshot.lifetime = .keepAlways; add(screenshot)
        let reader = system.webViews["QLWKWebViewControllerWkWebViewAccessibilityIdentifier"]
        XCTAssertTrue(reader.waitForExistence(timeout: 10), shortcuts.debugDescription)
        let close = system.buttons.matching(NSPredicate(format: "identifier == %@ OR label IN %@", "QLOverlayDoneButtonAccessibilityIdentifier", ["完成", "Done", "关闭", "Close"])).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "System close control must be visible on presentation")
        XCTAssertTrue(close.isHittable)
        if languagePicker {
            let toggle = reader.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '切换语言'")).firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            toggle.tap()
            let link = reader.links.matching(NSPredicate(format: "label CONTAINS '指定原文和译文语言'")).firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 5))
            if #available(iOS 26, *) {
                XCTAssertTrue(applied)
                XCTAssertTrue(reader.staticTexts.matching(NSPredicate(format: "label CONTAINS '→ 日语'")).firstMatch.waitForExistence(timeout: 5))
                close.tap()
            } else {
                let direct = reader.links.matching(NSPredicate(format: "label CONTAINS '译成日语'")).firstMatch
                XCTAssertTrue(direct.waitForExistence(timeout: 5))
                direct.tap()
                for surface in [system, shortcuts] {
                    let open = surface.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["打开", "Open"])).firstMatch
                    if open.waitForExistence(timeout: 2) { open.tap(); break }
                }
                let source = app.buttons["readerSource"].firstMatch
                XCTAssertTrue(source.waitForExistence(timeout: 12))
                XCTAssertTrue(app.buttons["readerTarget"].exists)
                let chosen = expectation(for: NSPredicate(format: "value CONTAINS '日语' OR label CONTAINS '日语'"),
                                         evaluatedWith: app.buttons["readerTarget"].firstMatch)
                wait(for: [chosen], timeout: 10)
                XCTAssertTrue(app.buttons["readerStop"].waitForNonExistence(timeout: 80))
                XCTAssertFalse(app.buttons["readerApply"].exists)
                let popup = XCTAttachment(screenshot: app.screenshot())
                popup.name = "快捷指令-转到原生弹窗"; popup.lifetime = .keepAlways; add(popup)
                app.buttons["closeReaderPopup"].tap()
                XCTAssertTrue(app.buttons["closeReaderPopup"].waitForNonExistence(timeout: 8))
                // Quick Look on iOS 18 can stay attached to the running
                // shortcut after opening a link. Finish it before a second run.
                shortcuts.activate()
                if reader.waitForExistence(timeout: 5), close.isHittable { close.tap() }
                if let stop = ["停止快捷指令", "停止", "Stop"].map({ shortcuts.buttons[$0].firstMatch })
                    .first(where: { $0.exists && $0.isHittable }) { stop.tap() }
            }
            XCTAssertTrue(reader.waitForNonExistence(timeout: 10))
            return
        }
        let menu = reader.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '切换语言'")).firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 6))
        menu.tap()
        let direct = reader.links.matching(NSPredicate(format: "label CONTAINS '译成日语'")).firstMatch
        XCTAssertTrue(direct.waitForExistence(timeout: 5))
        let panel = XCTAttachment(screenshot: system.screenshot())
        panel.name = "全文弹窗-切换语言菜单"; panel.lifetime = .keepAlways; add(panel)
        menu.tap()
        XCTAssertTrue(direct.waitForNonExistence(timeout: 5))
        let screenshotImage = reader.images["原始截图"]
        XCTAssertTrue(screenshotImage.waitForExistence(timeout: 5), "Screenshot translations should open in the original layout")
        let overlay = reader.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "第1段。")).firstMatch
        XCTAssertTrue(overlay.exists)
        let compare = reader.staticTexts["原图对照"]
        XCTAssertTrue(compare.exists)
        compare.tap()
        XCTAssertFalse(overlay.exists, "Original comparison hides the translated regions")
        compare.tap()
        XCTAssertTrue(overlay.waitForExistence(timeout: 5))
        overlay.tap()
        let dismissReview = reader.staticTexts["关闭核对"]
        XCTAssertTrue(dismissReview.waitForExistence(timeout: 5), "Tapping an overlay should show its review in Quick Look")
        XCTAssertTrue(reader.staticTexts["完整译文"].isHittable)
        XCTAssertTrue(reader.staticTexts["原文"].exists)
        let review = XCTAttachment(screenshot: system.screenshot())
        review.name = "系统快速查看-点按核对"; review.lifetime = .keepAlways; add(review)
        dismissReview.tap()
        XCTAssertFalse(dismissReview.exists)
        let reading = reader.staticTexts["阅读"]
        XCTAssertTrue(reading.exists)
        reading.tap()
        XCTAssertFalse(screenshotImage.exists)
        // 1.5.0: no fold inside the page (a tap there can hide the system
        // toolbar). 1.5.2: a 对照原文 button shows each piece's source above
        // its translation; it starts off (默认对照原文 is off in this fixture).
        let original = reader.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "查看原文")).firstMatch
        XCTAssertFalse(original.exists)
        XCTAssertTrue(reader.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "关闭键在窗口顶部")).firstMatch.exists)
        XCTAssertTrue(close.exists)
        let pairs = reader.staticTexts["对照原文"]
        XCTAssertTrue(pairs.waitForExistence(timeout: 5), "The reading page offers 对照原文")
        let before = reader.staticTexts.count
        pairs.tap()
        let shown = NSPredicate { _, _ in reader.staticTexts.count > before }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: 5), .completed,
                       "Pressing 对照原文 adds the sources (\(before) texts before)")
        let paired = XCTAttachment(screenshot: system.screenshot()); paired.name = "系统快速查看-对照原文-1.5.2"; paired.lifetime = .keepAlways; add(paired)
        if !close.exists { reader.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.25)).tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 5), "The close button is still reachable after pressing 对照原文")
        pairs.tap()
        let hidden = NSPredicate { _, _ in reader.staticTexts.count == before }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: hidden, object: nil)], timeout: 5), .completed,
                       "Pressing 对照原文 again hides the sources")
        if !close.exists { reader.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.25)).tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let clean = XCTAttachment(screenshot: system.screenshot()); clean.name = "精简全文首屏-1.5.0"; clean.lifetime = .keepAlways; add(clean)
        // Check that tapping a non-interactive area does not make closing
        // unavailable in this runtime; do not change the system presentation.
        reader.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.25)).tap()
        XCTAssertTrue(close.exists)
        let last = reader.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "全文结束")).firstMatch
        // WK static text is not an interactive target. Its isHittable query can
        // fail on offscreen nodes; use the visible frame and drag within the
        // document, away from Quick Look's bottom toolbar / home gesture.
        func lastIsVisible() -> Bool {
            guard last.exists else { return false }
            let visible = reader.frame.insetBy(dx: 0, dy: 65)
            return !last.frame.isEmpty && visible.contains(last.frame)
        }
        for _ in 0..<20 where !lastIsVisible() {
            reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                .press(forDuration: 0.05, thenDragTo: reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28)))
        }
        XCTAssertTrue(lastIsVisible(), "Quick Look must expose the last paragraph")
        XCTAssertTrue(close.exists, "System close control must remain available after reading the final paragraph")
        let end = XCTAttachment(screenshot: system.screenshot()); end.name = "全文弹窗末段"; end.lifetime = .keepAlways; add(end)
        XCTAssertNotEqual(app.state, .runningForeground)
        XCTAssertTrue(close.isHittable); close.tap()
        // Run again without restarting Shortcuts: a completed reader must not
        // leave the next run stuck behind an old system presentation.
        XCTAssertTrue(reader.waitForNonExistence(timeout: 5))
        XCTAssertTrue(runButton(shortcuts).waitForExistence(timeout: 5))
        // Play regains its accessibility label while the previous action
        // is still finishing. The editor's toolbar is disabled until it ends.
        let editorAction = shortcuts.buttons.matching(NSPredicate(
            format: "label IN %@ AND enabled == true", ["共享", "分享", "Share", "撤销", "Undo"]
        )).firstMatch
        let ready = NSPredicate { _, _ in
            editorAction.exists && editorAction.isHittable && run.exists && run.isEnabled && run.isHittable
        }
        let finished = XCTNSPredicateExpectation(predicate: ready, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [finished], timeout: 10), .completed, "快捷指令应已结束，编辑器工具栏应恢复可点")
        runButton(shortcuts).tap()
        for _ in 0..<10 {
            if reader.waitForExistence(timeout: 3) { break }
            for owner in [shortcuts, system] {
                // 2.0 names the choices AI · 简洁 / AI · 精细 / AI · 看图讲解.
                let choice = owner.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "AI · 简洁")).firstMatch
                if choice.exists { choice.tap() }
                for label in ["始终允许", "Always Allow", "允许一次", "Allow Once", "允许", "Allow", "允许粘贴", "Allow Paste"] {
                    if owner.buttons[label].exists { owner.buttons[label].tap(); break }
                }
            }
        }
        XCTAssertTrue(reader.waitForExistence(timeout: 5))
        XCTAssertTrue(close.exists)
        XCTAssertTrue(screenshotImage.waitForExistence(timeout: 5))
        let second = XCTAttachment(screenshot: system.screenshot()); second.name = "再次运行全文弹窗"; second.lifetime = .keepAlways; add(second)
        XCTAssertTrue(close.isHittable); close.tap()
        if shortcuts.buttons["完成"].exists { shortcuts.buttons["完成"].tap() }
    }

    @MainActor func testScreenshotActionCanBeAddedAndHasImageParameter() {
        continueAfterFailure = false
        XCUIApplication(bundleIdentifier: "com.apple.shortcuts").terminate()
        XCUIDevice.shared.press(.home)
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test"]
        app.launch()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        if shortcuts.buttons["完成"].exists { shortcuts.buttons["完成"].tap() }
        XCTAssertTrue(shortcuts.buttons["创建快捷指令"].waitForExistence(timeout: 10))
        shortcuts.buttons["创建快捷指令"].tap()
        // A text field up to iOS 18, a search field in iOS 26.
        var search = shortcuts.textFields["搜索操作"]
        if !search.waitForExistence(timeout: 10) { search = shortcuts.searchFields["搜索操作"] }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        if shortcuts.buttons["Continue"].waitForExistence(timeout: 1) { shortcuts.buttons["Continue"].tap() }
        search.typeText("翻译截图全文")
        let translateAction = shortcuts.staticTexts["翻译截图全文"].firstMatch
        XCTAssertTrue(translateAction.waitForExistence(timeout: 10))
        translateAction.tap()
        let action = shortcuts.otherElements["editor.action.com.raydon.ScreenTranslate.TranslateScreenshotDocumentIntent"]
        // iOS 26 gives the added action no identifier: one line reading “翻译, 图片, 全文”, 图片 being the image input.
        let line = shortcuts.otherElements.matching(NSPredicate(format: "label == %@", "翻译, 图片, 全文")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5) || line.exists)
        if action.exists {
            XCTAssertTrue(action.otherElements.containing(NSPredicate(format: "label CONTAINS %@", "图片")).firstMatch.exists)
        }
        XCTAssertTrue(runButton(shortcuts).isEnabled)
        let snapshot = XCTAttachment(screenshot: shortcuts.screenshot())
        snapshot.name = "图片输入快捷指令编辑器"; snapshot.lifetime = .keepAlways; add(snapshot)
        // iOS 26's editor has a back button instead of “完成”.
        if shortcuts.buttons["完成"].exists { shortcuts.buttons["完成"].tap() }
        else { shortcuts.navigationBars.buttons["BackButton"].tap() }
    }

    @MainActor func testSystemDiscoversActionsAndPresentsTranslationCard() {
        continueAfterFailure = false
        XCUIApplication(bundleIdentifier: "com.apple.shortcuts").terminate()
        XCUIDevice.shared.press(.home)
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test"]
        app.launch()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        if shortcuts.buttons["完成"].exists { shortcuts.buttons["完成"].tap() }
        for label in ["Continue", "继续", "Get Started", "开始使用"] {
            if shortcuts.buttons[label].waitForExistence(timeout: 2) { shortcuts.buttons[label].tap() }
        }
        if shortcuts.navigationBars.buttons["快捷指令"].exists { shortcuts.navigationBars.buttons["快捷指令"].tap() }
        // Saved test shortcuts can push an app's horizontal preview past four
        // items. Open the app's complete collection before querying its actions.
        let collection = shortcuts.buttons.matching(NSPredicate(format: "label IN %@", ["读屏", "Screenreader"])).firstMatch
        for _ in 0..<6 where !collection.exists { shortcuts.swipeUp() }
        XCTAssertTrue(collection.waitForExistence(timeout: 10))
        if !collection.isHittable { shortcuts.swipeUp() }
        collection.tap()
        // Accumulated saved shortcuts occupy the first (virtualized) section.
        // Scroll to the generated App Shortcut section before checking its actions.
        for _ in 0..<8 where !shortcuts.buttons["character.bubble"].exists { shortcuts.swipeUp() }
        XCTAssertFalse(shortcuts.buttons["text.viewfinder"].exists, "Do not recommend the legacy screenshot preview as an Action Button workflow")
        XCTAssertTrue(shortcuts.buttons["character.bubble"].waitForExistence(timeout: 5))
        XCTAssertFalse(shortcuts.buttons["button.programmable"].exists, "The test-only action must not appear in the app collection")
        shortcuts.buttons["character.bubble"].tap()
        // App Shortcut prompts and snippets are presented by the system runner,
        // whose accessibility tree belongs to SpringBoard rather than Shortcuts.
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let input = system.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 20), system.debugDescription)
        input.tap()
        input.typeText("Hello, world!")
        system.buttons.matching(NSPredicate(format: "label IN %@", ["完成", "Done"])).firstMatch.tap()
        let translation = system.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "你好，世界")).firstMatch
        XCTAssertTrue(translation.waitForExistence(timeout: 20), system.debugDescription)
        XCTAssertNotEqual(app.state, .runningForeground, "Translation must not open the main app")
        let attachment = XCTAttachment(string: system.debugDescription)
        attachment.name = "系统翻译卡片界面结构"
        attachment.lifetime = .keepAlways
        add(attachment)
        let screenshot = XCTAttachment(screenshot: system.screenshot())
        screenshot.name = "系统翻译结果卡片"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertEqual(shortcuts.state, .runningForeground)
        system.buttons.matching(NSPredicate(format: "label IN %@", ["完成", "Done"])).firstMatch.tap()
    }
}

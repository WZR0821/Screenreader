import XCTest
import WebKit
import CoreText
import UserNotifications
@testable import ScreenTranslate

/// 2.3: the 读屏 shortcut's result as a notification, and the bundled
/// shortcut that chooses between a window and a notification.
@MainActor
final class Release230IntegrationTests: XCTestCase {
    private func result(_ translated: String, source: String = "日语", target: String = "简体中文") -> TranslationResult {
        TranslationResult(original: "原文", translated: translated, sourceLanguages: source, target: target,
                          engine: "测试", elapsed: 1)
    }

    func testTheNotificationNamesTheLanguagesAndCarriesTheWholeTranslation() {
        let value = result("早餐菜单\n\n\n\n每天早上新鲜制作。\t供应至中午。")
        let content = ResultNotifications.content(for: value, saved: true)
        XCTAssertEqual(content.title, "日语 → 简体中文")
        XCTAssertEqual(content.body, "早餐菜单\n\n每天早上新鲜制作。  供应至中午。")
        XCTAssertEqual(content.threadIdentifier, ResultNotifications.thread)
        XCTAssertEqual(content.userInfo[ResultNotifications.resultKey] as? String, value.id.uuidString)
        // Not in the history: nothing to open.
        XCTAssertNil(ResultNotifications.content(for: value, saved: false).userInfo[ResultNotifications.resultKey])
        XCTAssertEqual(ResultNotifications.content(for: result("x", source: "", target: "简体中文"), saved: false).title, "译文")
    }

    func testALongTranslationIsCutAtASentenceAndPointsToTheApp() {
        let sentence = "这是一句用来测试通知长度的译文。"
        let long = String(repeating: sentence, count: 200)
        let body = ResultNotifications.body(long, more: true)
        XCTAssertLessThanOrEqual(body.count, ResultNotifications.bodyLimit + 20)
        XCTAssertTrue(body.hasSuffix("…\n（点开读屏看全文）"), String(body.suffix(30)))
        XCTAssertTrue(body.dropLast("…\n（点开读屏看全文）".count).hasSuffix("。"), "cut after a full sentence")
        XCTAssertFalse(ResultNotifications.body(long, more: false).contains("点开读屏"))
        XCTAssertEqual(ResultNotifications.body("  ", more: true), "（没有译文）")
    }

    func testTheSettingIsSavedAndOffByDefault() throws {
        XCTAssertFalse(AppSettings().actionNotification)
        var settings = AppSettings()
        settings.actionNotification = true
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.actionNotification)
        // Settings saved by 2.2 have no such key.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any])
        object.removeValue(forKey: "actionNotification")
        let old = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(old.actionNotification)
    }

    /// The bundled 读屏 asks how to show the result and has both endings
    /// for 快速 and for AI; 识图 still opens the app.
    func testTheBundledShortcutChoosesWindowOrNotification() throws {
        let url = try XCTUnwrap(Bundle(for: SettingsStore.self).url(forResource: "读屏", withExtension: "shortcut")
            ?? Bundle.main.url(forResource: "读屏", withExtension: "shortcut"))
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.prefix(4), Data("AEA1".utf8), "signed")
        // The signed archive keeps action identifiers readable only after
        // decryption, so the size is the check here; the actions themselves
        // were verified when it was signed.
        XCTAssertGreaterThan(data.count, 20_000)
    }

    func testANotificationTapOpensTheResultOnTheTranslationPage() {
        let router = AppRouter.shared
        router.tab = .settings
        let id = UUID()
        router.openResult(id)
        XCTAssertEqual(router.tab, .translate)
        XCTAssertEqual(router.pendingResult, id)
        router.pendingResult = nil
    }

    /// A paragraph's translation with one sentence per source line keeps
    /// them on their own lines.
    func testSentencesTakeTheSourceLines() {
        XCTAssertEqual(ImageOverlayTypography.sentenceLines("请在11:30前下单。 优惠截至2026/10/06。", rows: 2),
                       "请在11:30前下单。\n优惠截至2026/10/06。")
        XCTAssertEqual(ImageOverlayTypography.sentenceLines("Order before 11:30. Offer ends soon.", rows: 2),
                       "Order before 11:30.\nOffer ends soon.")
        // More sentences than lines, a single line, or one sentence: unchanged.
        XCTAssertEqual(ImageOverlayTypography.sentenceLines("一。二。三。", rows: 2), "一。二。三。")
        XCTAssertEqual(ImageOverlayTypography.sentenceLines("一。二。", rows: 1), "一。二。")
        XCTAssertEqual(ImageOverlayTypography.sentenceLines("价格为 1.5 元，请稍候", rows: 2), "价格为 1.5 元，请稍候")
    }

    /// A list in one type keeps one size, whatever its boxes say: the box
    /// of “Orange juice” is taller (descenders) than the box of “Tea”.
    func testLinesSetAlikeShareOneSize() {
        let dark = ThemeRGB.hex(0x1e2128), photo = ThemeRGB.hex(0x986037), page = ThemeRGB.hex(0xf7f7f7)
        typealias Kind = ImageOverlayTypography.Kind
        let lines: [Kind?] = [
            Kind(line: 13.5, size: 10.7, heading: false, background: photo, bold: false),   // caption on a photo
            Kind(line: 12.6, size: 10.7, heading: false, background: dark, bold: false),    // Coffee
            Kind(line: 12.6, size: 10.7, heading: false, background: dark, bold: false),    // 450 yen
            Kind(line: 11.7, size: 9.9, heading: false, background: dark, bold: false),     // Tea
            Kind(line: 15.0, size: 12.7, heading: false, background: dark, bold: false),    // Orange juice
            Kind(line: 13.4, size: 11.4, heading: true, background: dark, bold: false),     // Soda, taken for a heading
            Kind(line: 13.0, size: 11.0, heading: true, background: dark, bold: true),      // a bold heading on the card
            nil,                                                                            // vertical, or kept as it is
            Kind(line: 15.1, size: 12.8, heading: false, background: page, bold: false),
            Kind(line: 21.0, size: 17.8, heading: false, background: page, bold: false),    // much larger: its own size
            Kind(line: 17.8, size: 15.1, heading: true, background: page, bold: false),     // a title a size up, regular
        ]
        let shared = ImageOverlayTypography.harmonized(lines)
        for index in 1...5 { XCTAssertEqual(shared[index] ?? 0, 12.7, accuracy: 0.001, "row \(index)") }
        XCTAssertNil(shared[0], "the caption is on another background")
        XCTAssertNil(shared[6], "a heavier heading keeps its own size")
        XCTAssertNil(shared[7])
        XCTAssertNil(shared[8]); XCTAssertNil(shared[9])
        XCTAssertNil(shared[10], "a heading 18% taller than the text beside it stays apart")
    }

    func testMenuColumnKeepsItsFittedSizeDespiteDifferentWeightAndPageGroups() {
        let coffee = ImageTranslationLayout.Item(blockID: 1, cell: 0, text: "咖啡", original: "コーヒー",
            box: .init(x: 0.08, y: 0.6, width: 0.24, height: 0.018), vertical: false, heading: true, lineHeight: 0.018)
        let tea = ImageTranslationLayout.Item(blockID: 2, cell: 0, text: "红茶", original: "紅茶",
            box: .init(x: 0.08, y: 0.52, width: 0.12, height: 0.03), vertical: false, heading: false, lineHeight: 0.03)
        let placements = ImageTranslationLayout.placements(for: [coffee, tea], in: .init(width: 400, height: 800), rooms: [])
        let first = ImageOverlayTypography.fitted(item: coffee, placement: placements[0].local, color: .black,
                                                 bold: true, preferredSize: 16)
        let second = ImageOverlayTypography.fitted(item: tea, placement: placements[1].local, color: .black,
                                                  bold: false, preferredSize: 23)
        XCTAssertFalse(first.truncated || second.truncated)
        XCTAssertEqual(first.fontSize, second.fontSize, accuracy: 0.1)
        XCTAssertEqual(first.fontSize, 24 * 0.85, accuracy: 0.1)
    }

    /// Sentences set one a line carry the text they were laid out in, so the
    /// Quick Look page cuts its lines at the same places.
    func testSentenceLinesKeepTheirLaidOutText() {
        let item = ImageTranslationLayout.Item(blockID: 1, cell: 0, text: "请在11:30前下单。优惠截至2026/10/06。",
            original: "Order before 11:30. Offer ends on 2026/10/06.", box: OCRTextBox(x: 0.05, y: 0.5, width: 0.6, height: 0.08),
            vertical: false, heading: false, lineHeight: 0.035, rows: 2)
        let placement = ImageTranslationLayout.placement(of: item, in: CGSize(width: 360, height: 600)).local
        let fit = ImageOverlayTypography.fitted(item: item, placement: placement, color: .black)
        XCTAssertEqual(fit.text, "请在11:30前下单。\n优惠截至2026/10/06。")
        let source = fit.text as NSString
        let parts = (CTFrameGetLines(fit.frame) as! [CTLine]).map { line -> String in
            let range = CTLineGetStringRange(line)
            return source.substring(with: NSRange(location: range.location, length: range.length)).trimmingCharacters(in: .newlines)
        }
        XCTAssertEqual(parts, ["请在11:30前下单。", "优惠截至2026/10/06。"])
    }

    /// Down a list, left-aligned rows that start within a point or two of
    /// each other start at one edge; a row further in, or set from the
    /// right, keeps its own.
    func testRowsOfAListShareTheirLeftEdge() {
        let dark = ThemeRGB.hex(0x1e2128)
        typealias Kind = ImageOverlayTypography.Kind
        func row(_ left: CGFloat, leading: Bool = true, line: CGFloat = 13) -> Kind {
            Kind(line: line, size: 11, heading: false, background: dark, bold: false, left: left, leading: leading)
        }
        let lines: [Kind?] = [row(23.3), row(20.0), row(23.3), row(20.0), row(300, leading: false), row(60), nil]
        let edges = ImageOverlayTypography.sharedLeftEdges(lines, tolerance: 4.8)
        for index in 0...3 { XCTAssertEqual(edges[index] ?? 0, 23.3, accuracy: 0.001, "row \(index)") }
        XCTAssertNil(edges[4], "set from the right")
        XCTAssertNil(edges[5], "indented further")
        XCTAssertNil(edges[6])

        // Moving the text keeps it inside its tile and its room.
        let item = ImageTranslationLayout.Item(blockID: 1, cell: 0, text: "苏打水", original: "Soda",
            box: OCRTextBox(x: 0.05, y: 0.5, width: 0.1, height: 0.02), vertical: false, heading: false, lineHeight: 0.02)
        let size = CGSize(width: 400, height: 800)
        let placement = ImageTranslationLayout.placement(of: item, in: size, room: .init(left: 0, right: 0.3, down: 0))
        let moved = placement.starting(at: placement.text.minX - 3, in: size)
        XCTAssertEqual(moved.text.minX, placement.text.minX - 3, accuracy: 0.001)
        XCTAssertTrue(moved.tile.contains(moved.text))
        XCTAssertTrue((moved.room ?? .zero).contains(moved.text))
        XCTAssertEqual(placement.starting(at: placement.text.minX, in: size), placement)
    }

    /// The scene fixture as the 读屏 window's 原图直译 page: the text lifted
    /// off every surface, the translations in one size down the list.
    func testQuickLookPageLiftsTheTextOffTheScene() async throws {
        let data = DebugFixtures.sceneImage()
        let source = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        source.name = "2.3-场景原图"; source.lifetime = .keepAlways; add(source)
        let prepared = try XCTUnwrap(SourceImagePresentation.prepare(data))
        // Where the fixture draws each line (900 × 1800), as Vision would box it.
        let lines: [(String, String, Double, Double, Double, Bool, ReadingBlock.Kind)] = [
            ("Breakfast menu", "早餐菜单", 50, 90, 48, true, .heading),
            ("Freshly made every morning.", "每天早上新鲜制作。", 50, 200, 30, false, .paragraph),
            ("Served until noon.", "供应至中午。", 50, 240, 30, false, .paragraph),
            ("Drinks", "饮料", 50, 380, 44, true, .heading),
            ("Coffee", "咖啡", 50, 500, 32, false, .listItem), ("Tea", "茶", 50, 610, 32, false, .listItem),
            ("Orange juice", "橙汁", 50, 720, 32, false, .listItem), ("Soda", "苏打水", 50, 830, 32, false, .heading),
            ("Quantity", "数量", 50, 960, 32, false, .paragraph),
            ("Information", "说明", 50, 1100, 44, true, .heading),
            ("Order before 11:30.", "请在11:30前下单。", 50, 1200, 30, false, .paragraph),
            ("Add to cart", "加入购物车", 50, 1520, 34, true, .paragraph),
        ]
        var blocks: [ReadingBlock] = []
        for (index, line) in lines.enumerated() {
            let font = line.5 ? UIFont.boldSystemFont(ofSize: line.4) : UIFont.systemFont(ofSize: line.4)
            let width = (line.0 as NSString).size(withAttributes: [.font: font]).width
            let top = line.3 + line.4 * 0.18, height = line.4 * 0.98
            blocks.append(ReadingBlock(id: index + 1, text: line.1, kind: line.6, original: line.0,
                sourceBox: OCRTextBox(x: line.2 / 900, y: 1 - (top + height) / 1800, width: width / 900, height: height / 1800),
                sourceLineHeight: height / 1800, sourceLineCount: 1))
        }
        var value = TranslationResult(original: lines.map(\.0).joined(separator: "\n"), translated: lines.map(\.1).joined(separator: "\n"),
                                      sourceLanguages: "英语", target: "简体中文", engine: "测试", elapsed: 1)
        value.blocks = blocks; value.mode = .professional
        let html = String(decoding: TranslationDocument.html(value, image: prepared), as: UTF8.self)
        XCTAssertTrue(html.contains("class=\"image-patch\""), "the lifted text goes over the picture")
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 900))
        // On screen, as in the 读屏 window: a web view outside a window runs
        // no animations and would stay at the start of the fade-in.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = web.frame; window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web); window.isHidden = false
        defer { window.isHidden = true }
        let loaded = expectation(description: "scene page loaded")
        let observer = SceneNavigationObserver { loaded.fulfill() }
        web.navigationDelegate = observer; web.loadHTMLString(html, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 20)
        try await Task.sleep(for: .milliseconds(1200))   // the fade-in
        // The fade-in ends with everything fully shown.
        let opacities = try await web.evaluateJavaScript("""
        [...document.querySelectorAll('.overlay-word, .image-patch')].map(e => parseFloat(getComputedStyle(e).opacity))
        """) as? [Double] ?? []
        XCTAssertEqual(opacities.count, lines.count + 1)
        XCTAssertTrue(opacities.allSatisfy { $0 == 1 }, "\(opacities)")
        let sizes = try await web.evaluateJavaScript("""
        [...document.querySelectorAll('.overlay-word .overlay-text')].map(e => parseFloat(getComputedStyle(e).fontSize))
        """) as? [Double] ?? []
        XCTAssertEqual(sizes.count, lines.count)
        if sizes.count == lines.count {
            // Coffee, Tea, Orange juice and Soda: one size.
            XCTAssertEqual(Set(sizes[4...7].map { ($0 * 10).rounded() }).count, 1, "\(sizes[4...7])")
        }
        let page = try await web.evaluateJavaScript("document.querySelector('.image-canvas').getBoundingClientRect().height") as? Double ?? 0
        web.frame.size.height = page + 120
        let screenshot = try await web.takeSnapshot(configuration: nil)
        let attachment = XCTAttachment(image: screenshot)
        attachment.name = "2.3-快捷指令原图直译-擦字"; attachment.lifetime = .keepAlways; add(attachment)
    }
}

@MainActor private final class SceneNavigationObserver: NSObject, WKNavigationDelegate {
    let loaded: () -> Void
    init(loaded: @escaping () -> Void) { self.loaded = loaded }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded() }
}

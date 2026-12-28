import XCTest
import WebKit
import ImageIO
import UniformTypeIdentifiers
@testable import ScreenTranslate

/// Answers a stubbed request in the format it used: JSON blocks
/// (professional mode) are translated block by block; anything else
/// (quick mode's numbered lines since 1.5.0, plain text) goes to `transform`
/// whole, so tags such as "[3] " pass through unless `transform` changes them.
func imageLayoutResponse(_ request: URLRequest, transform: (String) -> String) throws -> (Int, Data) {
    let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
    let text = (body["messages"] as! [[String: Any]]).last!["content"] as! String
    let content: String
    if let document = try? JSONDecoder().decode(ProfessionalLayout.Document.self, from: Data(text.utf8)) {
        let output = ProfessionalLayout.Document(blocks: document.blocks.reversed().map { .init(id: $0.id, text: transform($0.text)) })
        content = String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
    } else { content = transform(text) }
    return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content], "finish_reason": "stop"]]]))
}

@MainActor final class ImageTranslationIntegrationTests: XCTestCase {
    func testFloatingToolbarInsetAppliedOnceAndRemovedAtBottom() throws {
        let scroll = TranslationZoomScrollView(frame: CGRect(x: 0, y: 0, width: 430, height: 674))
        scroll.ratio = 2
        let tile = ImageTranslationTile(item: try XCTUnwrap(ImageTranslationLayout.items(in: fixture().1).first))
        XCTAssertTrue(scroll.touchesShouldCancel(in: tile))
        scroll.setNeedsLayout(); scroll.layoutIfNeeded()
        XCTAssertEqual(scroll.zoomScale, 1)
        XCTAssertEqual(scroll.contentSize.height, 860)
        for height: CGFloat in [70, 70, 150, 150, 70, 0] {
            scroll.setToolbarInset(height)
            XCTAssertEqual(scroll.contentInset.bottom, height)
            XCTAssertEqual(scroll.verticalScrollIndicatorInsets.bottom, height)
            let end = scroll.contentSize.height + height - scroll.bounds.height
            XCTAssertLessThanOrEqual(scroll.contentOffset.y, end)
            scroll.contentOffset.y = end
            XCTAssertEqual(scroll.convert(CGPoint(x: 0, y: 860), from: scroll.canvas).y - scroll.contentOffset.y,
                           scroll.bounds.height - height, accuracy: 0.01)
        }
        XCTAssertEqual(scroll.contentOffset.y, 186)
    }

    #if DEBUG
    func testOnlyVisibleQuantityDigitsRecoveredInEnglishAndJapaneseMenus() throws {
        for ja in [false, true] {
            for quantity in ["1", "12", "0", "", "+", "|"] {
                let data = DebugFixtures.menuImage(japanese: ja, quantity: quantity)
                let image = try XCTUnwrap(UIImage(data: data)?.cgImage)
                let label = RecognizedLine(text: ja ? "数量" : "Quantity", x: 50 / 900,
                    y: 1 - (ja ? 916.0 : 996.0) / 1800, width: (ja ? 64.0 : 130.0) / 900, height: 32 / 1800, confidence: 1)
                var input = [label]
                OCRIsolatedGlyphs.quantities(in: &input, image: image)
                OCRIsolatedGlyphs.quantities(in: &input, image: image)
                if quantity.first?.isNumber == true {
                    XCTAssertEqual(input.map(\.text), [label.text, quantity])
                    let value = try XCTUnwrap(input.last)
                    XCTAssertGreaterThan(value.x, 0.8)
                    XCTAssertEqual(value.y + value.height / 2, label.y + label.height / 2, accuracy: 0.004)
                    let blocks = ScreenArrangement.blocks(input, aspect: 2, pixels: ScreenPixels(image), clean: true).blocks
                    XCTAssertEqual(blocks.map(\.text), [label.text, quantity])
                    XCTAssertEqual(blocks.first?.place?.row, blocks.last?.place?.row)
                } else {
                    XCTAssertEqual(input, [label])
                }
            }
        }
    }
    #endif

    func testChineseSpecificationNeedsVisibleInkForEveryChange() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let rect = CGRect(x: 16, y: 16, width: 160, height: 48)
        let font = try XCTUnwrap(UIFont(name: "PingFangSC-Regular", size: 40))
        func confirms(_ printed: String, _ candidate: String) throws -> Bool {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 84), format: format).image { context in
                UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 200, height: 84))
                (printed as NSString).draw(at: rect.origin, withAttributes: [
                    .font: font, .foregroundColor: UIColor(white: 0.46, alpha: 1)
                ])
            }
            return OCRIsolatedGlyphs.confirmsLabel(original: "帯温度汁", candidate: candidate,
                                                    image: try XCTUnwrap(image.cgImage), in: rect)
        }
        XCTAssertTrue(try confirms("带温度计", "带温度计"))
        XCTAssertFalse(try confirms("带温度计", "带温度表"))
        XCTAssertFalse(try confirms("带温度汁", "带温度计"))
        XCTAssertFalse(try confirms("帯温度计", "带温度计"))
        XCTAssertFalse(try confirms("带温度", "带温度计"))
        XCTAssertFalse(try confirms("", "带温度计"))
    }

    func testInlineCommandRequiresInkForLettersAndOptionGaps() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let font = UIFont.systemFont(ofSize: 46)
        func read(_ printed: String, space: Bool = true, dark: Bool = false, uncertainFlag: Bool = false,
                  votes: [Set<String>] = [["$ls-la"], ["$ls-la"]]) throws -> String? {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 230, height: 100), format: format).image { c in
                (dark ? UIColor.black : UIColor.white).setFill()
                c.fill(CGRect(x: 0, y: 0, width: 230, height: 100))
                for (i, ch) in printed.enumerated() {
                    // Move the whole option to vary the word space. The
                    // uncertain case separately widens the gap inside "-l".
                    let x = [40, 80, 99, 135, 151, 170][i] - (i >= 3 && !space ? 15 : 0)
                        + (i >= 4 && uncertainFlag ? 4 : 0)
                    let text = String(ch) as NSString
                    let size = text.size(withAttributes: [.font: font])
                    text.draw(at: CGPoint(x: CGFloat(x) - size.width / 2, y: 20), withAttributes: [
                        .font: font, .foregroundColor: dark ? UIColor.white : UIColor.black])
                }
            }
            let rect = CGRect(x: 27, y: 20, width: space ? 160 : 145, height: 55)
            return OCRIsolatedGlyphs.inlineCommand("$Is-la", image: try XCTUnwrap(image.cgImage), in: rect) { _ in votes }
        }
        XCTAssertEqual(try read("$ls-la"), "$ ls -la")
        XCTAssertEqual(try read("$ls-la", dark: true), "$ ls -la")
        XCTAssertEqual(try read("$ls-la", space: false), "$ ls-la")
        XCTAssertNil(try read("$ls-la", uncertainFlag: true))
        XCTAssertNil(try read("$ls-la", dark: true, uncertainFlag: true))
        XCTAssertNil(try read("$ls-la", space: false, uncertainFlag: true))
        XCTAssertNil(try read("$Is-la"))
        XCTAssertNil(try read("$Is-la", dark: true))
        XCTAssertNil(try read("$ls-la", votes: [["$ls-la"], ["$Is-la"]]))
        XCTAssertNil(try read("$ls-la", votes: [["$ls-la"]]))
        XCTAssertNil(try read("$ls.la"))
        XCTAssertNil(try read("$ls-a"))
        XCTAssertNil(try read(""))
    }

    func testCodeBracesRecoveredFromMatchingInkOnly() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        for closing in [true, false] {
            let content = ["func retry() {", "for attempt in 1...3 {", "let value = 1", "return value"]
                + (closing ? ["}", "}"] : [])
            let image = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1200), format: format).image { context in
                UIColor.black.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 1200))
                for (i, line) in content.enumerated() {
                    let x = 70 + [0, 60, 120, 120, 60, 0][i]
                    (line as NSString).draw(at: CGPoint(x: x, y: 150 + i * 64), withAttributes: [
                        .font: UIFont.monospacedSystemFont(ofSize: 36, weight: .regular), .foregroundColor: UIColor.white])
                }
            }
            let cg = try XCTUnwrap(image.cgImage)
            var input: [RecognizedLine] = []
            for i in 0..<4 {
                let x = Double(70 + [0, 60, 120, 120][i])
                let width = (content[i] as NSString).size(withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 36, weight: .regular)]).width
                input.append(RecognizedLine(text: i == 1 ? "for attempt in 1...3 ‹" : content[i],
                    x: x / 900, y: 1 - Double(194 + i * 64) / 1200, width: width / 900, height: 44 / 1200, confidence: 1))
            }
            let raw = ScreenArrangement.blocks(input, aspect: 4 / 3, pixels: nil, clean: true)
            XCTAssertTrue(OCRIsolatedGlyphs.code(in: &input, image: cg, blocks: raw.blocks, members: raw.lines))
            let restored = ScreenArrangement.blocks(input, aspect: 4 / 3, pixels: ScreenPixels(cg), clean: true)
            XCTAssertEqual(restored.blocks.map(\.text), content)
            XCTAssertTrue(restored.blocks.allSatisfy { $0.place?.monospaced == true && $0.place?.codeVerbatim == true })
        }
    }

    private func fixture() -> (Data, TranslationResult) {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 720, height: 1200), format: format).pngData { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 720, height: 1200))
            ("Breakfast menu" as NSString).draw(at: CGPoint(x: 50, y: 70), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 40), .foregroundColor: UIColor.black])
            ("Coffee 450 yen" as NSString).draw(at: CGPoint(x: 50, y: 220), withAttributes: [.font: UIFont.systemFont(ofSize: 32), .foregroundColor: UIColor.black])
        }
        let blocks: [ReadingBlock] = [
            .init(id: 1, text: "早餐菜单", kind: .heading, original: "Breakfast menu", sourceBox: .init(x: 0.07, y: 0.89, width: 0.7, height: 0.05)),
            .init(id: 2, text: "咖啡450日元 <script>test</script>", original: "Coffee 450 yen", sourceBox: .init(x: 0.07, y: 0.77, width: 0.7, height: 0.04))]
        return (data, .init(original: "Breakfast menu\n\nCoffee 450 yen", translated: blocks.map(\.text).joined(separator: "\n\n"),
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0.1, mode: .quick, blocks: blocks))
    }

    func testQuickImagePipelineKeepsBlockIDsBoundsAndCacheWithoutUploadingPixels() async throws {
        let (data, _) = fixture()
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let count = RequestCounter()
        StubURLProtocol.registry.set { request in
            count.increment(); XCTAssertFalse(String(decoding: requestBody(request), as: UTF8.self).contains("image_url"))
            return try imageLayoutResponse(request) { $0.replacingOccurrences(of: "Breakfast menu", with: "早餐菜单").replacingOccurrences(of: "Coffee", with: "咖啡").replacingOccurrences(of: "yen", with: "日元") }
        }
        var settings = AppSettings(); settings.provider = .custom; settings.source = .english; settings.imageOverlay = true
        settings.configuration.baseURL = "https://mock.test"; settings.configuration.model = "fixture"
        let pipeline = TranslationPipeline(client: APIClient(session: session))
        let first = try await pipeline.image(data, settings: settings, key: "fixture-key")
        let second = try await pipeline.image(data, settings: settings, key: "fixture-key")
        XCTAssertEqual(first.mode, .quick); XCTAssertFalse(ImageTranslationLayout.items(in: first).isEmpty)
        XCTAssertEqual(first.blocks, second.blocks); XCTAssertEqual(count.value, 1)
        XCTAssertEqual(second.usedCache, true); XCTAssertTrue(first.translated.contains("450"))
        XCTAssertTrue(first.blocks!.allSatisfy { $0.original != nil && $0.sourceBox?.isValid == true })
    }

    func testOrientedPresentationMatchesVisionAndDropsMetadata() throws {
        let original = UIImage(data: fixture().0)!.cgImage!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, original, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let prepared = try XCTUnwrap(SourceImagePresentation.prepare(data as Data))
        XCTAssertEqual(prepared.width, 1200); XCTAssertEqual(prepared.height, 720)
        let source = CGImageSourceCreateWithData(prepared.data as CFData, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertTrue(properties[kCGImagePropertyOrientation] == nil || (properties[kCGImagePropertyOrientation] as? Int) == 1)
        XCTAssertNil(SourceImagePresentation.prepare(Data("not an image".utf8)))
    }

    func testCanvasUsesBottomLeftBoxesAndOriginalToggleRemovesAllInteractiveTiles() throws {
        let (data, result) = fixture()
        let canvas = ImageTranslationCanvasView(frame: CGRect(x: 0, y: 0, width: 360, height: 600))
        let image = try XCTUnwrap(UIImage(data: data)), items = ImageTranslationLayout.items(in: result)
        var selected: Int?
        canvas.configure(image: image, items: items, original: false, reader: .init(), target: "中文", enabled: true) { selected = $0.blockID }
        canvas.layoutIfNeeded()
        func findTiles(in view: UIView) -> [ImageTranslationTile] {
            ((view as? ImageTranslationTile).map { [$0] } ?? []) + view.subviews.flatMap(findTiles(in:))
        }
        let tiles = findTiles(in: canvas)
        // The source text is 25.2, 36, 252 × 30; the margin is 12% of that line.
        XCTAssertEqual(tiles.count, 2)
        let firstTile = try XCTUnwrap(tiles.first)
        let firstItem = try XCTUnwrap(items.first)
        let firstFrame = firstTile.convert(firstTile.bounds, to: canvas)
        XCTAssertEqual(firstFrame.minX, 21.6, accuracy: 0.01)
        XCTAssertEqual(firstFrame.minY, 32.4, accuracy: 0.01)
        XCTAssertTrue(firstFrame.contains(CGRect(x: 25.2, y: 36, width: 252, height: 30)))
        XCTAssertEqual(firstTile.placement, ImageTranslationLayout.placement(of: firstItem, in: canvas.bounds.size).local)
        XCTAssertNil(firstTile.palette, "Without the pixels the tile keeps the system colours")
        let light = UITraitCollection(userInterfaceStyle: .light)
        XCTAssertEqual(firstTile.backgroundColor?.resolvedColor(with: light), UIColor.systemBackground.resolvedColor(with: light))
        firstTile.sendActions(for: .touchUpInside); XCTAssertEqual(selected, 1)
        canvas.configure(image: image, items: items, original: true, reader: .init(), target: "中文", enabled: true) { selected = $0.blockID }
        XCTAssertTrue(tiles.allSatisfy(\.isHidden)); XCTAssertEqual(canvas.accessibilityLabel, "原始图片")
    }

    func testTypographyFitsRubyAndVerticalTextAndReportsOverflow() {
        var item = ImageTranslationLayout.items(in: fixture().1)[0]
        func placed(_ size: CGSize) -> ImageTranslationLayout.Placement {
            let rect = CGRect(origin: .zero, size: size)
            return .init(tile: rect, text: rect, line: item.vertical ? size.width : size.height, pitch: nil, rows: 1,
                         single: true, alignment: .leading, padding: 0)
        }
        item.text = "日本語"; item.heading = false
        let ruby = ImageOverlayTypography.fitted(item: item, placement: placed(CGSize(width: 160, height: 44)), color: .black,
            annotations: JapaneseFurigana.annotations(for: item.text))
        XCTAssertFalse(ruby.truncated); XCTAssertGreaterThanOrEqual(ruby.fontSize, 8)
        XCTAssertNil(ruby.lineHeight, "Furigana keeps CoreText's own line spacing")
        item.vertical = true; item.text = "縦書きの文章"
        XCTAssertFalse(ImageOverlayTypography.fitted(item: item, placement: placed(CGSize(width: 32, height: 180)), color: .black).truncated)
        item.vertical = false; item.text = String(repeating: "完整译文", count: 80)
        XCTAssertTrue(ImageOverlayTypography.fitted(item: item, placement: placed(CGSize(width: 30, height: 14)), color: .black).truncated)
    }

    func testQuickLookOverlaySwitchesToReadingAndOpensFullTextWithoutScripts() async throws {
        let (data, value) = fixture()
        let prepared = try XCTUnwrap(SourceImagePresentation.prepare(data))
        let html = String(decoding: TranslationDocument.html(value, image: prepared), as: UTF8.self)
        XCTAssertFalse(html.contains("<script>")); XCTAssertTrue(html.contains("&lt;script&gt;"))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 700))
        let loaded = expectation(description: "Overlay document loaded")
        let observer = ImageDocumentNavigationObserver { loaded.fulfill() }
        web.navigationDelegate = observer; web.loadHTMLString(html, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        let metrics = try await web.evaluateJavaScript("""
        (()=>({width:document.documentElement.scrollWidth, viewport:innerWidth,
          image:document.querySelector('.image-canvas img').naturalWidth,
          count:document.querySelectorAll('.overlay-word').length,
          main:getComputedStyle(document.querySelector('main')).display,
          position:document.querySelector('.overlay-word').getBoundingClientRect().top-document.querySelector('.image-canvas').getBoundingClientRect().top,
          canvasWidth:document.querySelector('.image-canvas').getBoundingClientRect().width}))()
        """) as! [String: Any]
        XCTAssertLessThanOrEqual(metrics["width"] as! Double, metrics["viewport"] as! Double)
        XCTAssertEqual(metrics["image"] as? Int, prepared.width); XCTAssertEqual(metrics["count"] as? Int, 2)
        // The same tile as the app's, on the 360-point reference canvas.
        let tile = ImageTranslationLayout.placement(of: ImageTranslationLayout.items(in: value)[0],
                                                    in: CGSize(width: 360, height: 360 * Double(prepared.height) / Double(prepared.width))).tile
        XCTAssertEqual(metrics["main"] as? String, "none")
        XCTAssertEqual(metrics["position"] as! Double, (metrics["canvasWidth"] as! Double) * tile.minY / 360, accuracy: 0.1)
        let screenshot = try await web.takeSnapshot(configuration: nil)
        let attachment = XCTAttachment(image: screenshot); attachment.name = "1.3.0-快捷指令原图直译-320pt"; attachment.lifetime = .keepAlways; add(attachment)
        // Quick Look treats even same-document links as requests to leave Shortcuts.
        let inspection = try await web.evaluateJavaScript("""
        (() => {
          const initialURL = location.href;
          document.querySelector('.overlay-word').click();
          const detail = document.querySelector('.image-detail');
          const opened = getComputedStyle(detail).display === 'flex';
          detail.querySelector('header label').click();
          return opened && getComputedStyle(detail).display === 'none' && location.href === initialURL;
        })()
        """)
        XCTAssertEqual(inspection as? Bool, true)
        _ = try await web.evaluateJavaScript("document.querySelector('#image-original').click(); true")
        let hidden = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('.image-overlay')).display")
        XCTAssertEqual(hidden as? String, "none")
        let reading = try await web.evaluateJavaScript("document.querySelector('#presentation-reading').click(); getComputedStyle(document.querySelector('main')).display")
        XCTAssertNotEqual(reading as? String, "none")
    }

    func testQuickLookImageRubyToggleKeepsReadingAboveKanjiWithinTheRegion() async throws {
        let (data, original) = fixture()
        var value = original; value.target = "日语"
        value.blocks = [ReadingBlock(id: 1, text: "日本語", original: "Japanese",
            sourceBox: .init(x: 0.07, y: 0.84, width: 0.7, height: 0.1))]
        value.translated = "日本語"
        let prepared = try XCTUnwrap(SourceImagePresentation.prepare(data))
        let html = String(decoding: TranslationDocument.html(value, image: prepared), as: UTF8.self)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 700))
        let loaded = expectation(description: "Japanese image reader loaded")
        let observer = ImageDocumentNavigationObserver { loaded.fulfill() }
        web.navigationDelegate = observer; web.loadHTMLString(html, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        let hidden = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('.overlay-word rt')).display")
        XCTAssertEqual(hidden as? String, "none")
        let metrics = try await web.evaluateJavaScript("""
        document.querySelector('#show-furigana').click();
        (()=>{const tile=document.querySelector('.overlay-word'), rt=tile.querySelector('rt');
          return {ruby:getComputedStyle(rt).display, size:parseFloat(getComputedStyle(rt).fontSize),
            base:parseFloat(getComputedStyle(tile.querySelector('.overlay-text')).fontSize), top:rt.getBoundingClientRect().top,
            tileTop:tile.getBoundingClientRect().top, bottom:rt.getBoundingClientRect().bottom,
            tileBottom:tile.getBoundingClientRect().bottom};})()
        """) as! [String: Any]
        XCTAssertNotEqual(metrics["ruby"] as? String, "none")
        XCTAssertLessThan(metrics["size"] as! Double, metrics["base"] as! Double)
        XCTAssertGreaterThanOrEqual(metrics["top"] as! Double, (metrics["tileTop"] as! Double) - 1)
        XCTAssertLessThanOrEqual(metrics["bottom"] as! Double, metrics["tileBottom"] as! Double)
    }
}

@MainActor private final class ImageDocumentNavigationObserver: NSObject, WKNavigationDelegate {
    let loaded: () -> Void
    init(loaded: @escaping () -> Void) { self.loaded = loaded }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded() }
}

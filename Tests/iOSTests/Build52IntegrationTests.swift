import XCTest
import SwiftUI
import WebKit
@testable import ScreenTranslate

/// 3.0.0 (52): the popup's buttons run from edge to edge and the full page keeps
/// its controls in one or two rows. The menu is an older result, without places.
@MainActor
final class Build52IntegrationTests: XCTestCase {
    static func menu(target: String = "中文") -> TranslationResult {
        func box(_ y: Double, _ height: Double = 0.02) -> OCRTextBox { .init(x: 0.05, y: y, width: 0.6, height: height) }
        func item(_ id: Int, _ text: String, _ original: String, _ y: Double) -> ReadingBlock {
            .init(id: id, text: text, kind: .field, original: original, sourceBox: box(y, 0.05),
                  sourceCellBoxes: [box(y + 0.03), box(y)], sourceLineHeight: 0.02, sourceLineCount: 1)
        }
        func line(_ id: Int, _ text: String, _ original: String, _ y: Double, _ kind: ReadingBlock.Kind = .paragraph) -> ReadingBlock {
            .init(id: id, text: text, kind: kind, original: original, sourceBox: box(y), sourceLineHeight: 0.02, sourceLineCount: 1)
        }
        let blocks = [
            line(1, "冬季推荐", "冬のおすすめ", 0.88, .heading),
            line(2, "上午 8:00～晚上 10:00 可点餐", "ご注文受付時間 8:00～22:00", 0.84),
            item(3, "鸡肉奶油锅派：660 日元", "チキンクリームポットパイ：660円", 0.74),
            line(4, "【数量限定】在料足的奶油炖菜上覆盖酥脆派皮烤制。", "【数量限定】濃厚なクリームシチューをサクサクのパイで包みました。", 0.70),
            item(5, "鸡肉奶油锅派超值套餐：1,690 日元", "チキンクリームポットパイよくばりセット：1,690円", 0.60),
            line(6, "【数量限定】锅派套餐加一块原味鸡。", "【数量限定】セットにオリジナルチキンが入りました。", 0.56),
            item(7, "锅派分享餐：2,900 日元", "ポットパイパック：2,900円", 0.46),
            line(8, "【数量限定】两个锅派、两块原味鸡，配可选小食。", "【数量限定】ポットパイ2個、オリジナルチキン2ピース、選べるサイド。", 0.42)
        ]
        var result = TranslationResult(original: blocks.compactMap(\.original).joined(separator: "\n"),
            translated: blocks.map(\.text).joined(separator: "\n"), sourceLanguages: "日语", target: target,
            engine: "DeepSeek · deepseek-chat", elapsed: 3.9, blocks: blocks)
        result.warning = "部分文字不清晰，已让 AI 对照截图校正 3 处，仍可核对原文。"
        result.targetNote = "原文是日语，已按语言优先级改译为中文。"
        result.uncertainOCR = true
        return result
    }

    private func withStore(_ body: (SettingsStore) async throws -> Void) async throws {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: folder) }
        try await body(SettingsStore(defaults: defaults, directory: folder, keychain: KeychainStore(service: name)))
    }

    func testPopupButtonsReachBothEdges() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await withStore { store in
            let session = ReaderSession.begin(Self.menu(), image: nil, store: store, resultCard: true)
            defer { session.close() }
            let card = ReaderSnippet(session: session)
            XCTAssertNil(card.note); XCTAssertNil(card.warning)
            XCTAssertEqual(card.lowConfidence?.components(separatedBy: "\n").count, 2, "Both remarks wait in 更多")
            for width: CGFloat in [288, 358, 400] {
                let renderer = ImageRenderer(content: card.environment(\.colorScheme, .light).dynamicTypeSize(.large).frame(width: width))
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage)
                var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
                let context = try XCTUnwrap(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                // The middle of the buttons: 8 pt inset plus half of the 44 pt target.
                let row = 30 * 2 * image.width * 4
                // The glass itself is not drawn here, the colour on it is.
                let tinted = (0..<image.width).filter { pixels[row + $0 * 4 + 3] > 40 }
                XCTAssertLessThan(Double(tinted.first ?? 9999) / 2, 10, "\(width)")
                XCTAssertGreaterThan(Double(tinted.last ?? 0) / 2, Double(width) - 10, "\(width)")
            }
        }
    }

    func testMenuPageHasOneSizeOneWeightAndKeepsItsControlsTogether() async throws {
        let result = Self.menu(target: "日语")
        var settings = AppSettings(); settings.reader.showOriginal = false
        let html = String(decoding: TranslationDocument.html(result, settings: settings, readerID: UUID(), inPlace: true), as: UTF8.self)
        for text in ["部分文字不清晰", "已按语言优先级改译", "读屏 · 译文"] { XCTAssertFalse(html.contains(text), text) }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 402, height: 760))
        let loaded = expectation(description: "page")
        let observer = PageObserver { loaded.fulfill() }
        web.navigationDelegate = observer
        web.loadHTMLString(html, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        let script = """
        (() => { const all = s => Array.from(document.querySelectorAll(s)), style = e => getComputedStyle(e);
          const labels = all('.tools label');
          return {tops: labels.map(e => Math.round(e.getBoundingClientRect().top)), names: labels.map(e => e.innerText.trim()),
            main: document.querySelector('main').getBoundingClientRect().top,
            sizes: [...new Set(all('main .cell').map(e => style(e).fontSize))], weights: [...new Set(all('main .cell').map(e => style(e).fontWeight))],
            cells: all('main .cell').map(e => e.lastElementChild.innerText), body: style(document.body).fontSize,
            source: all('main .src').map(e => style(e).display), width: document.documentElement.scrollWidth,
            // VoiceOver works the checkboxes themselves: nothing may lie over them.
            covered: all('.tools input').filter(e => { const b = e.getBoundingClientRect();
              return document.elementFromPoint(b.left + b.width / 2, b.top + b.height / 2) !== e; }).map(e => e.id)}; })()
        """
        let page = try await web.evaluateJavaScript(script) as! [String: Any]
        XCTAssertEqual(Set(page["tops"] as! [Int]).count, 1, "One row: \(page["names"]!)")
        XCTAssertEqual((page["names"] as! [String]).count, 3)
        XCTAssertTrue((page["names"] as! [String])[0].hasPrefix("日语 → 日语"))
        XCTAssertLessThan(page["main"] as! Double, 90)
        XCTAssertEqual(page["sizes"] as? [String], [page["body"] as! String]); XCTAssertEqual((page["weights"] as! [String]).count, 1)
        let cells = page["cells"] as! [String]
        XCTAssertEqual(cells.count, 11, "\(cells)"); XCTAssertTrue(cells.contains("鸡肉奶油锅派") && cells.contains("660 日元"), "\(cells)")
        XCTAssertTrue((page["source"] as! [String]).allSatisfy { $0 == "none" })
        XCTAssertLessThanOrEqual(page["width"] as! Double, 402)
        XCTAssertEqual(page["covered"] as? [String], [])
        // 对照原文 shows the sources; grey is then theirs alone.
        _ = try await web.evaluateJavaScript("document.querySelector('label[for=show-original]').click(); true")
        let paired = try await web.evaluateJavaScript(script) as! [String: Any]
        XCTAssertTrue((paired["source"] as! [String]).allSatisfy { $0 == "block" })
        XCTAssertEqual(paired["sizes"] as? [String], page["sizes"] as? [String])
    }
}

private final class PageObserver: NSObject, WKNavigationDelegate {
    let finished: () -> Void
    init(_ finished: @escaping () -> Void) { self.finished = finished }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished() }
}

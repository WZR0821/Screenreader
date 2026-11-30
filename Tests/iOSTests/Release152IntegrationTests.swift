import XCTest
import WebKit
@testable import ScreenTranslate

/// 1.5.2: the full-text page has its own 对照原文 button (a CSS checkbox;
/// Quick Look runs no scripts). It starts off, so the page shows the
/// translation alone; pressing it shows each piece's source above it.
@MainActor
final class Release152IntegrationTests: XCTestCase {
    private final class Loaded: NSObject, WKNavigationDelegate {
        let done: () -> Void
        init(_ done: @escaping () -> Void) { self.done = done }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
    }

    private func screenshotResult() -> TranslationResult {
        func block(_ id: Int, _ text: String, _ original: String, y: Double) -> ReadingBlock {
            ReadingBlock(id: id, text: text, kind: .paragraph, original: original,
                         sourceBox: .init(x: 0.1, y: y, width: 0.6, height: 0.02), sourceLineHeight: 0.02, sourceLineCount: 1)
        }
        var result = TranslationResult(original: "お疲れさまです！\n了解です！\n12", translated: "辛苦了！\n明白！\n12",
            sourceLanguages: "日语", target: "中文", engine: "fixture", elapsed: 0.1)
        result.mode = .quick
        result.blocks = [block(1, "辛苦了！", "お疲れさまです！", y: 0.8), block(2, "明白！", "了解です！", y: 0.7),
                         block(3, "12", "12", y: 0.6)]
        return result
    }

    private var views: [WKWebView] = []
    private var delegates: [Loaded] = []

    private func load(_ html: Data) async throws -> WKWebView {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 430, height: 932))
        let ready = expectation(description: "page loaded")
        let delegate = Loaded { ready.fulfill() }; view.navigationDelegate = delegate
        views.append(view); delegates.append(delegate)
        view.loadHTMLString(String(decoding: html, as: UTF8.self), baseURL: nil)
        await fulfillment(of: [ready], timeout: 15)
        return view
    }

    private func visibleSources(_ view: WKWebView) async throws -> Int {
        try await view.evaluateJavaScript("[...document.querySelectorAll('main .src')].filter(e => e.getClientRects().length > 0).length") as! Int
    }

    func testThePageOpensWithTheTranslationAloneAndTheButtonShowsTheSource() async throws {
        let html = TranslationDocument.html(screenshotResult())
        let page = String(decoding: html, as: UTF8.self)
        XCTAssertTrue(page.contains("id=\"show-original\"><label for=\"show-original\" class=\"original-toggle\">对照原文</label>"))
        XCTAssertFalse(page.contains("<script"), "Quick Look runs no scripts")
        let view = try await load(html)
        let initial = try await visibleSources(view)
        XCTAssertEqual(initial, 0, "The page opens with the translation alone")
        let height = try await view.evaluateJavaScript("document.body.scrollHeight") as! Double
        _ = try await view.evaluateJavaScript("document.querySelector('label[for=show-original]').click(); true")
        let shown = try await visibleSources(view)
        XCTAssertEqual(shown, 2, "Both sources show; the number that stayed as it was does not")
        let first = try await view.evaluateJavaScript("""
        (() => { const s = document.querySelector('main .src'); const t = s.nextElementSibling;
          return [s.textContent, s.getBoundingClientRect().bottom <= t.getBoundingClientRect().top + 1]; })()
        """) as! [Any]
        XCTAssertEqual(first[0] as? String, "お疲れさまです！")
        XCTAssertEqual(first[1] as? Bool, true, "The source sits above its translation")
        let taller = try await view.evaluateJavaScript("document.body.scrollHeight") as! Double
        XCTAssertGreaterThan(taller, height)
        _ = try await view.evaluateJavaScript("document.querySelector('label[for=show-original]').click(); true")
        let hidden = try await visibleSources(view)
        XCTAssertEqual(hidden, 0, "Pressing again hides them")
        let image = try await view.takeSnapshot(configuration: nil)
        let attachment = XCTAttachment(image: image); attachment.name = "1.5.2-对照原文-收起"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testDefaultOriginalPressesTheButtonInAdvance() async throws {
        var settings = AppSettings(); settings.reader.showOriginal = true
        let html = TranslationDocument.html(screenshotResult(), settings: settings)
        XCTAssertTrue(String(decoding: html, as: UTF8.self).contains("id=\"show-original\" checked"))
        let view = try await load(html)
        let shown = try await visibleSources(view)
        XCTAssertEqual(shown, 2)
    }

    func testNoButtonWithoutASourceToShow() {
        var result = screenshotResult()
        result.blocks = result.blocks?.map { var block = $0; block.original = block.text; return block }
        result.original = result.translated
        let page = String(decoding: TranslationDocument.html(result), as: UTF8.self)
        // The stylesheet always names #show-original; the button is the input.
        XCTAssertFalse(page.contains("id=\"show-original\""), "Nothing differs from the translation: no button")
        XCTAssertFalse(page.contains("class=\"src\""))
    }
}

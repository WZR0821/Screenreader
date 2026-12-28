import XCTest
import WebKit
@testable import ScreenTranslate

/// 1.5.0: the action button's full-text page can pair every line with its
/// source and stopping a run returns at once. 1.5.1: the page uses the compact
/// layout (one size, one left edge). Uses the phone screenshots in Tests/Fixtures/screen-priority-v1.
@MainActor
final class Release150IntegrationTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    private final class Loaded: NSObject, WKNavigationDelegate {
        let done: () -> Void
        init(_ done: @escaping () -> Void) { self.done = done }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
    }

    /// A provider that follows the numbered-line protocol: every tag comes
    /// back with a stand-in translation of the same length (each kana becomes
    /// 译, so the reply reads as Chinese), so layout and pairing are tested,
    /// not wording.
    private func context(delay: TimeInterval = 0) throws -> (SettingsStore, TranslationPipeline, Counter) {
        let suite = "ScreenTranslate.Release150.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let keychain = KeychainStore(service: suite)
        let store = SettingsStore(defaults: defaults, directory: directory, keychain: keychain)
        var settings = AppSettings(); settings.provider = .custom; settings.target = .simplifiedChinese; settings.mode = .quick
        // 1.5's quick screen layout is 2.0's concise AI layout. Left on 自动,
        // the timeline's many paragraphs would choose the detailed one.
        settings.aiLayout = .concise
        settings.cacheTranslations = false; settings.smartTarget = false
        settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = suite
        try store.save(settings, keys: [AIProvider.custom.rawValue: "fixture-key"])
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel(); StubURLProtocol.registry.set(nil)
            defaults.removePersistentDomain(forName: suite)
            try? keychain.write("", provider: .custom); try? FileManager.default.removeItem(at: directory)
        }
        let requests = Counter()
        StubURLProtocol.registry.set { request in
            requests.next()
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
            let messages = body["messages"] as! [[String: Any]]
            XCTAssertTrue((messages[0]["content"] as! String).contains("NUMBERED LINE PROTOCOL"))
            let input = messages.last!["content"] as! String
            let reply = input.replacingOccurrences(of: "[\\p{Hiragana}\\p{Katakana}ー]", with: "译", options: .regularExpression)
            return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": reply], "finish_reason": "stop"]]]))
        }
        return (store, TranslationPipeline(client: APIClient(session: session)), requests)
    }

    private func screenshot(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "png"), name)
        return try Data(contentsOf: url)
    }

    /// Loads the page at the user's phone width and reports its geometry.
    private func measure(_ html: Data, name: String, pressOriginal: Bool = false) async throws -> [String: Any] {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 430, height: 932))
        let ready = expectation(description: "page loaded")
        let delegate = Loaded { ready.fulfill() }; view.navigationDelegate = delegate
        view.loadHTMLString(String(decoding: html, as: UTF8.self), baseURL: nil)
        await fulfillment(of: [ready], timeout: 15)
        // 1.5.2: the page's own 对照原文 button (a CSS checkbox behind a label).
        if pressOriginal { _ = try await view.evaluateJavaScript("document.querySelector('label[for=show-original]').click(); true") }
        let stats = try await view.evaluateJavaScript("""
        (() => ({height: Math.ceil(Math.max(...[...document.body.children].map(e => e.getBoundingClientRect().bottom))
            + parseFloat(getComputedStyle(document.body).paddingBottom)),
          width: document.documentElement.scrollWidth,
          rows: document.querySelectorAll('main .row').length,
          sources: [...document.querySelectorAll('main .src')].filter(e => e.getClientRects().length > 0).length,
          toggle: document.querySelectorAll('#show-original').length,
          pressed: !!document.querySelector('#show-original:checked'),
          details: document.querySelectorAll('details').length,
          counts: [...document.querySelectorAll('main .row')].filter(r => r.children.length >= 4)
            .map(r => [...r.children].map(c => Math.round(c.getBoundingClientRect().top))),
          posts: [...new Set([...document.querySelectorAll('main .row')].filter(r => r.children.length === 1 && r.innerText.length > 30)
            .map(r => Math.round(r.firstElementChild.getBoundingClientRect().left)))],
          sides: [...document.querySelectorAll('main .bubble')].map(e => { const b = e.getBoundingClientRect(), m = document.querySelector('main').getBoundingClientRect();
            return Math.abs(b.left - m.left) < 2 ? 'l' : Math.abs(b.right - m.right) < 2 ? 'r' : '-'; }).join(''),
          clashes: [...document.querySelectorAll('main .row')].filter(r => [...r.children].some((c, i) => i > 0
            && c.getBoundingClientRect().left < r.children[i - 1].getBoundingClientRect().right - 1
            && c.getBoundingClientRect().top < r.children[i - 1].getBoundingClientRect().bottom - 1)).length,
          styled: document.querySelectorAll('main [style*="text-align"], main [style*="font-size"]').length}))()
        """) as! [String: Any]
        let image = try await view.takeSnapshot(configuration: nil)
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        let page = XCTAttachment(data: html, uniformTypeIdentifier: "public.html"); page.name = name + ".html"; page.lifetime = .keepAlways; add(page)
        return stats
    }

    func testTheTimelinePageKeepsTheScreensRowsAndFitsOnOneScreen() async throws {
        let (store, pipeline, requests) = try context()
        let (result, _) = try await IntentTranslationWork.image(try screenshot("ja-timeline-zh-ui"), store: store, pipeline: pipeline)
        XCTAssertEqual(requests.count, 1)
        let blocks = try XCTUnwrap(result.blocks)
        XCTAssertTrue(blocks.allSatisfy { $0.original != nil && $0.sourceBox != nil })
        XCTAssertNotNil(ScreenLayout.make(blocks))

        var settings = store.settings
        let plain = try await measure(TranslationDocument.html(result, settings: settings), name: "1.5.0-时间线-仅译文")
        XCTAssertLessThanOrEqual(plain["width"] as! Double, 431, "No sideways scrolling")
        XCTAssertLessThanOrEqual(plain["height"] as! Double, 932, "One screen of timeline stays within one screen")
        XCTAssertEqual(plain["details"] as? Int, 0)
        XCTAssertEqual(plain["sources"] as? Int, 0)
        // Each row of counts (likes, reposts…) stays one line, as on the screen.
        let counts = plain["counts"] as! [[Double]]
        XCTAssertGreaterThanOrEqual(counts.count, 3)
        for row in counts { XCTAssertEqual(Set(row).count, 1, "\(row)") }
        // One size for the whole page, and the posts on one edge.
        XCTAssertEqual((plain["posts"] as! [Double]).count, 1, "\(plain["posts"]!)")
        XCTAssertEqual(plain["clashes"] as? Int, 0)
        XCTAssertEqual(plain["styled"] as? Int, 0)
        // 1.5.2: the sources are on the page behind 对照原文, which starts off.
        XCTAssertEqual(plain["toggle"] as? Int, 1)
        XCTAssertEqual(plain["pressed"] as? Bool, false)
        let pressed = try await measure(TranslationDocument.html(result, settings: settings), name: "1.5.2-时间线-按下对照原文", pressOriginal: true)
        XCTAssertEqual(pressed["pressed"] as? Bool, true)
        XCTAssertGreaterThan(pressed["sources"] as! Int, 3, "Pressing 对照原文 shows the sources")
        XCTAssertGreaterThan(pressed["height"] as! Double, plain["height"] as! Double)

        settings.reader.showOriginal = true
        let paired = try await measure(TranslationDocument.html(result, settings: settings), name: "1.5.0-时间线-逐行对照")
        XCTAssertGreaterThan(paired["sources"] as! Int, 3, "The posts show their source above the translation")
        XCTAssertLessThanOrEqual(paired["width"] as! Double, 431)
        XCTAssertLessThan(paired["height"] as! Double, 932 * 1.6)
    }

    func testTheChatPageKeepsItsSidesAndPairsEachMessage() async throws {
        let (store, pipeline, _) = try context()
        let (result, _) = try await IntentTranslationWork.image(try screenshot("ja-chat-zh-ui"), store: store, pipeline: pipeline)
        let layout = try XCTUnwrap(ScreenLayout.make(try XCTUnwrap(result.blocks)))
        XCTAssertEqual(layout.page, .chat)
        let plain = try await measure(TranslationDocument.html(result, settings: store.settings), name: "1.5.1-聊天-仅译文")
        XCTAssertEqual(plain["sides"] as? String, "lrlrl", "Theirs on the left, mine on the right")
        XCTAssertEqual(plain["styled"] as? Int, 0)
        var settings = store.settings; settings.reader.showOriginal = true
        let paired = try await measure(TranslationDocument.html(result, settings: settings), name: "1.5.0-聊天-逐行对照")
        XCTAssertGreaterThanOrEqual(paired["sources"] as! Int, 4); XCTAssertEqual(paired["sides"] as? String, "lrlrl"); XCTAssertEqual(paired["clashes"] as? Int, 0)
        XCTAssertLessThanOrEqual(paired["height"] as! Double, 932)
    }

    /// Stopping the shortcut while the screenshot is read or the request is
    /// out returns at once, without waiting for either to finish.
    func testStoppingTheActionButtonReturnsAtOnce() async throws {
        let (store, pipeline, _) = try context(delay: 8)
        let data = try screenshot("ja-timeline-zh-ui")
        for pause in [0.3, 1.5] {
            let run = Task { try await IntentTranslationWork.image(data, store: store, pipeline: pipeline) }
            try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            let stopped = Date()
            run.cancel()
            do { _ = try await run.value; XCTFail("Expected the run to stop") } catch {}
            let seconds = Date().timeIntervalSince(stopped)
            XCTAssertLessThan(seconds, 2, "Stopped after \(pause) s, returned \(seconds) s later")
        }
    }
}

import XCTest
import SwiftUI
import WebKit
@testable import ScreenTranslate

@MainActor
final class StepTwoIntegrationTests: XCTestCase {
    private func isolated(_ body: (SettingsStore) async throws -> Void) async throws {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = SettingsStore(defaults: defaults, directory: dir, keychain: KeychainStore(service: name))
        try await body(store)
    }

    private var sample: TranslationResult {
        TranslationResult(original: "Tea", translated: "茶", sourceLanguages: "英语", target: "中文",
                          engine: "系统翻译", elapsed: 1, module: .quick, sourceChoice: .automatic)
    }

    func testPanelsPreserveBodyPendingLanguagesAndActionableWarnings() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            let initial = store.settings
            var value = sample
            value.sourceLanguages = "未知"
            value.warning = TranslationResult.lowConfidenceNote + "\n请核对金额。"
            value.localRecovery = .retry
            let session = ReaderSession.begin(value, image: nil, store: store, resultCard: true, timing: "共 0.7 秒")
            defer { session.close() }
            @MainActor func card() -> ReaderSnippet { ReaderSnippet(session: session) }
            XCTAssertEqual(card().source, "原（自动）")
            XCTAssertEqual(card().target, "译（中）")
            XCTAssertNil(card().timing)
            XCTAssertEqual(card().warning, "请核对金额。")
            XCTAssertEqual(card().lowConfidence, TranslationResult.lowConfidenceNote)
            XCTAssertNotNil(card().retryTitle)
            await session.select("source")
            XCTAssertEqual(session.page, .source)
            await session.select("target")
            XCTAssertEqual(session.page, .target)
            XCTAssertNotNil(card().reading)
            await session.select("target")
            XCTAssertEqual(session.page, .result)
            await session.select("more")
            XCTAssertEqual(session.page, .more)
            XCTAssertEqual(card().timing, "共 0.7 秒")
            XCTAssertNotNil(card().reading)
            XCTAssertNotNil(card().retryTitle)
            await session.select("source")
            await session.select("s-ja")
            XCTAssertEqual(card().sourceLabel, "原文语言，手动指定为日语")
            XCTAssertTrue(session.changed)
            await session.select("more")
            await session.select("flip")
            XCTAssertEqual(session.page, .result)
            XCTAssertFalse(session.originalVisible)
            await session.select("reset")
            XCTAssertFalse(session.changed)
            XCTAssertEqual(session.result, value)
            XCTAssertEqual(store.settings, initial)
            XCTAssertTrue(store.history.isEmpty)
        }
    }

    func testFullCopyWithBlanksMissingRowsAndDeniedWrite() async throws {
        try await isolated { store in
            var value = sample
            value.target = "日语"
            value.blocks = [.init(id: 1, text: "日本語", original: "Japanese"),
                            .init(id: 2, text: "\t〔未译〕Tea\t\t180円\t", kind: .tableRow,
                                  original: "\tTea\t\t180 yen\t", untranslated: true)]
            let session = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
            defer { session.close() }
            var writes: [String] = [], requests = 0
            session.writePasteboard = { writes.append($0); return true }
            for action in ["copy-original", "more", "ruby", "copy-original", "copy-translated"] {
                await session.select(action, execute: { _ in requests += 1; throw CancellationError() })
            }
            XCTAssertEqual(writes, ["Japanese\n\n\tTea\t\t180 yen\t", "日本語\n\n\t〔未译〕Tea\t\t180円\t"])
            XCTAssertEqual(session.copyFeedback?.succeeded, true)
            XCTAssertTrue(session.copyFeedback?.notice?.contains("未译") == true)
            session.writePasteboard = { _ in false }
            await session.select("copy-translated")
            XCTAssertEqual(session.copyFeedback?.succeeded, false)
            XCTAssertTrue(session.copyFeedback?.notice?.contains("查看详情") == true)
            await session.select("more")
            XCTAssertNil(session.copyFeedback)
            XCTAssertEqual(requests, 0)
            XCTAssertEqual(session.result, value)
        }
    }

    func testCacheKeepsGenerationEngineAcrossCustomRename() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let hits = RequestCounter()
        StubURLProtocol.registry.set { _ in
            hits.increment()
            return (200, Data(#"{"choices":[{"message":{"content":"咖啡"},"finish_reason":"stop"}]}"#.utf8))
        }
        var settings = AppSettings()
        settings.provider = .custom
        settings.configuration.baseURL = "https://mock.test"
        settings.configuration.name = "原服务"
        settings.configuration.model = "model-A"
        let pipeline = TranslationPipeline(client: APIClient(session: session))
        let first = try await pipeline.text("Coffee", settings: settings, key: "fixture")
        settings.configuration.name = "新名称"
        let second = try await pipeline.text("Coffee", settings: settings, key: "fixture")
        XCTAssertEqual(first.readerEngine, "原服务 · model-A")
        XCTAssertEqual(second.readerEngine, "缓存 · 原服务 · model-A")
        XCTAssertEqual(hits.value, 1)
    }

    func testStopAndPartialRetranslationPreserveLastCompleteResult() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            var first = sample
            first.sourceChoice = .english
            let session = ReaderSession.begin(first, image: Data([1]), store: store, resultCard: true)
            defer { session.close() }
            await session.select("t-ja")
            XCTAssertFalse(session.pair.needsRecognition(first, hasImage: true))
            var calls = 0
            let entered = expectation(description: "translation started")
            let finished = expectation(description: "late reply ignored")
            await session.select("apply", execute: { _ in
                calls += 1
                entered.fulfill()
                while !Task.isCancelled { await Task.yield() }
                return .init(text: "遅い", preparationSeconds: 0, translationSeconds: 1)
            }, refresh: { if !session.busy { finished.fulfill() } })
            await fulfillment(of: [entered], timeout: 4)
            await session.select("apply", execute: { _ in calls += 1; throw CancellationError() })
            await session.select("stop")
            await fulfillment(of: [finished], timeout: 4)
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(session.result, first)
            await session.select("apply", execute: { _ in
                .init(text: "〔未译〕Tea", preparationSeconds: 0, translationSeconds: 0, recovery: .retry)
            })
            XCTAssertEqual(session.result, first)
            XCTAssertNotNil(session.message)
            XCTAssertFalse(session.busy)
        }
    }

    func testAmountReviewAndTableAnchors() throws {
        var result = sample
        result.blocks = [.init(id: 7, text: "名称\t数量\t价格\t备注", kind: .tableHeader, original: "Item\tQty\tPrice\tNote"),
                         .init(id: 8, text: "\t1\t3,98017\t", kind: .tableRow, original: "\t1\t3,98017\t",
                               sourceBox: .init(x: 0, y: 0.5, width: 1, height: 0.1))]
        result.markAmounts([.init(x: 0.6, y: 0.51, width: 0.1, height: 0.04)])
        XCTAssertNil(result.blocks?[0].checkAmount)
        XCTAssertEqual(result.blocks?[1].checkAmount, true)
        XCTAssertNil(result.warning)
        result.markAmounts([.init(x: 0.6, y: 0.2, width: 0.1, height: 0.04)])
        XCTAssertEqual(result.cardNotices.inline, TranslationResult.amountWarning)
        for show in [false, true] {
            var settings = AppSettings()
            settings.reader.showOriginal = show
            let html = String(decoding: TranslationDocument.html(result, settings: settings, inPlace: true), as: UTF8.self)
            XCTAssertTrue(html.contains("<tr data-block-id=\"b7\">"))
            XCTAssertTrue(html.contains("<tr data-block-id=\"b8\">"))
            XCTAssertTrue(html.contains("请核对本行金额"))
            XCTAssertTrue(html.contains("min-width:448px"))
            XCTAssertEqual(result.blocks?.last?.tableCells, ["", "1", "3,98017", ""])
        }
    }

    func testCardHeightAndToolbarAtFiveWidths() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            var value = sample
            value.sourceLanguages = "未知"
            let short = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
            @MainActor func height<V: View>(_ view: V, width: CGFloat) -> CGFloat {
                UIHostingController(rootView: view.environment(\.displayScale, 3))
                    .sizeThatFits(in: CGSize(width: width, height: 10000)).height
            }
            let widths: [CGFloat] = [288, 320, 350, 375, 400]
            for width in widths {
                let body = ReaderCardBody(layout: CardReadingLayout(value), reader: short.reader, paired: false)
                let chrome = height(ReaderSnippet(session: short), width: width) - height(body, width: width - 16)
                // 44pt hit area, two 8pt gaps, 16pt outer inset and a hairline.
                XCTAssertEqual(chrome, 76.33, accuracy: 1)
            }
            value.translated = String(repeating: "最后的内容。\n", count: 450)
            let session = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
            defer { session.close() }
            for width in widths {
                let card = ReaderSnippet(session: session)
                for size: DynamicTypeSize in [.large, .accessibility3, .accessibility5] {
                    let h = height(card.dynamicTypeSize(size), width: width)
                    XCTAssertLessThan(h * 3, 8192)
                    XCTAssertGreaterThan(h, 100)
                }
            }
            XCTAssertTrue(session.result.readerCopy(original: false)?.hasSuffix("最后的内容。\n") == true)
        }
    }
}

extension StepTwoIntegrationTests {
    func testIsolatedWebViewRestoresSourceAfterPairRubyAndReload() async throws {
        try await isolated { store in
            var value = sample
            value.target = "日语"
            value.blocks = (1...36).map { index in
                ReadingBlock(id: index, text: "日本語の文章を読みます。第\(index)段。", original: "Source paragraph \(index)")
            }
            let session = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
            defer { session.close() }
            let coordinator = ReaderDocumentView.Coordinator(session: session, loaded: .constant(false))
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            let controller = config.userContentController
            controller.add(coordinator, contentWorld: .defaultClient, name: "readingOptions")
            controller.addUserScript(WKUserScript(source: ReaderPosition.script, injectionTime: .atDocumentEnd,
                                                   forMainFrameOnly: true, in: .defaultClient))
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 460), configuration: config)
            // An offscreen web view can finish navigation before it has a scrollable viewport.
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = web.frame
            window.rootViewController = UIViewController()
            web.scrollView.contentInsetAdjustmentBehavior = .never
            window.rootViewController?.view.addSubview(web)
            window.isHidden = false
            window.layoutIfNeeded()
            defer { window.isHidden = true }
            web.navigationDelegate = coordinator

            @MainActor func run(_ script: String) async throws -> String {
                let answer = try await web.callAsyncJavaScript(script, contentWorld: .defaultClient)
                return try XCTUnwrap(answer as? String)
            }

            // Wait for geometry only. Never retry a click or move the page to the expected anchor.
            @MainActor func waitForLayout(_ stage: String) async throws {
                var previous = ""
                var stable = 0
                for _ in 0..<100 {
                    let geometry = try await run("""
                        const height = document.documentElement.scrollHeight
                        if (document.readyState !== 'complete' || document.fonts.status !== 'loaded'
                            || innerHeight <= 0 || height <= innerHeight) return ''
                        return [innerWidth, innerHeight, height, scrollY].join(',')
                        """)
                    stable = !geometry.isEmpty && geometry == previous ? stable + 1 : 0
                    if stable >= 2 { return }
                    previous = geometry
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTFail("WebKit layout did not settle at \(stage). Last geometry: \(previous)")
            }

            @MainActor func anchor(_ stage: String, action: String = "") async throws -> String {
                if !action.isEmpty { _ = try await run(action + "\nreturn 'done'") }
                try await waitForLayout(stage)
                let id = try await run("""
                    return window.readerPosition.current()?.id ??
                        ('missing, scrollY=' + scrollY + ', viewport=' + innerHeight
                         + ', height=' + document.documentElement.scrollHeight)
                    """)
                return id.hasPrefix("missing,") ? "\(stage): \(id)" : id
            }

            @MainActor func load(_ result: TranslationResult) async throws {
                var settings = store.settings
                settings.reader = session.reader
                settings.reader.showOriginal = session.originalVisible
                let page = ReaderPage(result: result, settings: settings, image: nil, timing: "共 1 秒",
                                      id: session.id, readingFirst: true, compareImage: false)
                let shared = String(decoding: page.forSharing(session).sharedHTML(), as: UTF8.self)
                for marker in [session.id.uuidString, "screenreader-translate:", "readingOptions", "readerPosition"] {
                    XCTAssertFalse(shared.contains(marker))
                }
                coordinator.navigation = web.loadHTMLString(String(decoding: page.html, as: UTF8.self), baseURL: nil)
                for _ in 0..<300 where coordinator.navigation != nil { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertNil(coordinator.navigation)
                try await waitForLayout("navigation")
            }
            try await load(value)
            let id = try await anchor("initial scroll", action: """
                const node = document.querySelector('[data-block-id="b16"]')
                window.scrollBy(0, node.getBoundingClientRect().top + 3)
                window.dispatchEvent(new Event('scroll'))
                """)
            XCTAssertEqual(id, "b16")
            for option in ["show-original","show-furigana"] {
                let after = try await anchor(option, action: "document.getElementById('\(option)').click()")
                XCTAssertEqual(after, id, option)
            }
            XCTAssertTrue(session.originalVisible)
            XCTAssertTrue(session.furiganaVisible)
            XCTAssertEqual(coordinator.anchor?["id"] as? String, id)
            value.blocks?[0].text += String(repeating: "長い文章です。", count: 15)
            try await load(value)
            let restored = try await anchor("reload")
            XCTAssertEqual(restored, id)
            let offset = try await run("return String(window.readerPosition.current()?.offset)")
            XCTAssertEqual(try XCTUnwrap(Double(offset)), -3, accuracy: 2)
            let options = try await run("""
                return ['show-original', 'show-furigana'].map(key => document.getElementById(key).checked).join(',')
                """)
            XCTAssertEqual(options, "true,true")

            // A table's source row precedes its translated row in the DOM. Both
            // belong to the same anchor even when the source is the top line.
            value.blocks = (1...36).map { index in
                ReadingBlock(id: index, text: "商品\(index)\t\t500円", kind: .tableRow,
                             original: "Item \(index)\t\t500 yen")
            }
            try await load(value)
            let first = try await anchor("table source", action: """
                const row = document.querySelector('tr[data-block-id="b20"]')
                window.scrollBy(0, row.previousElementSibling.getBoundingClientRect().top + 3)
                window.dispatchEvent(new Event('scroll'))
                """)
            let toggle = "document.getElementById('show-original').click()"
            let hidden = try await anchor("table translation", action: toggle)
            let shown = try await anchor("table source restored", action: toggle)
            let rows = [first, hidden, shown].joined(separator: ",")
            XCTAssertEqual(rows, "b20,b20,b20")
        }
    }
}

extension StepTwoIntegrationTests {
    func testImageRoundTripThenReleaseAndExpiryCannotRestoreOldCard() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            try store.change { $0.imageOverlay = true }
            var result = sample
            result.sourceLanguages = "日语"
            result.original = "お茶"
            result.blocks = [.init(id: 1, text: "茶", original: "お茶",
                                   sourceBox: .init(x: 0.1, y: 0.7, width: 0.6, height: 0.1))]
            let session = ReaderSession.begin(result, image: Data([1]), store: store, resultCard: true)
            let token = session.id.uuidString
            XCTAssertEqual(ReaderSnippet(session: session).sourceLabel, "原文语言，自动识别为日语")
            let chosen = session.pair
            await session.select("flip")
            await session.select("more")
            await session.select("picture")
            XCTAssertEqual(session.presentation, .translatedImage)
            await session.select("compare-picture")
            XCTAssertEqual(session.presentation, .sourceImage)
            await session.select("read")
            XCTAssertTrue(session.originalVisible)
            XCTAssertEqual(session.pair, chosen)
            XCTAssertEqual(session.result, result)
            await session.select("picture")
            ReaderSession.releaseImages()
            XCTAssertNil(session.image)
            XCTAssertFalse(session.supportsImage)
            XCTAssertEqual(session.presentation, .reading)
            XCTAssertNil(ReaderSession.find(token, now: session.deadline))
            let fresh = ReaderSession.begin(sample, image: nil, store: store, resultCard: true)
            defer { fresh.close() }
            await session.select("flip")
            XCTAssertFalse(fresh.originalVisible)
            XCTAssertNil(ReaderSession.find(token))
        }
    }

    func testCardNoSourceAndLongCopyDoNotUsePreview() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            var result = sample
            result.original = ""
            result.translated = String(repeating: "段落内容\n\n", count: 1500) + "最后一行"
            let session = ReaderSession.begin(result, image: nil, store: store, resultCard: true)
            defer { session.close() }
            let card = ReaderSnippet(session: session)
            XCTAssertNil(card.original)
            XCTAssertFalse(card.canCopySource)
            await session.select("flip")
            XCTAssertFalse(session.originalVisible)
            var copies = [String]()
            session.writePasteboard = { copies.append($0); return true }
            await session.select("more")
            await session.select("copy-original")
            await session.select("copy-translated")
            XCTAssertEqual(copies, [result.translated])
        }
    }
}

extension StepTwoIntegrationTests {
    func testHistoryAlwaysWritesARequiredNonemptyEngine() async throws {
        try await isolated { store in
            var legacy = sample
            legacy.engine = nil
            try store.record(legacy)
            XCTAssertEqual(store.recentResult?.engine, "未记录")
            var next = legacy
            next.engine = "  "
            next.translated = "お茶"
            XCTAssertTrue(try store.replaceRecordedResult(legacy, with: next))
            store.refreshRecent()
            XCTAssertEqual(store.recentResult?.engine, "未记录")
            XCTAssertEqual(store.recentResult?.translated, next.translated)
        }
    }
}

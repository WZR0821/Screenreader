import XCTest
import WebKit
@testable import ScreenTranslate

@MainActor
final class TranslationInteractionTests: XCTestCase {
    private func context(transport: URLProtocol.Type = StubURLProtocol.self) throws -> (SettingsStore, TranslationPipeline) {
        let suite = "ScreenTranslate.Interaction.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let keychain = KeychainStore(service: suite)
        let store = SettingsStore(defaults: defaults, directory: directory, keychain: keychain)
        var settings = AppSettings(); settings.provider = .custom; settings.cacheTranslations = true
        settings.configuration.baseURL = "https://mock.test/v1"
        settings.configuration.model = suite
        try store.save(settings, keys: [AIProvider.custom.rawValue: "fixture-key"])
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [transport]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel(); StubURLProtocol.registry.set(nil)
            defaults.removePersistentDomain(forName: suite)
            try? keychain.write("", provider: .custom); try? FileManager.default.removeItem(at: directory)
        }
        return (store, TranslationPipeline(client: APIClient(session: session)))
    }

    private nonisolated static func response(_ value: String) throws -> (Int, Data) {
        (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": value], "finish_reason": "stop"]]]))
    }

    private func waitForIdle(_ model: TranslationViewModel) async throws {
        // A low-confidence screenshot gets a second reading with every language (2.0).
        for _ in 0..<1_500 where model.busy { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.busy)
    }

    func testExplicitRetryBypassesCacheAndFailurePreservesReadableResult() async throws {
        let (store, pipeline) = try context()
        StubURLProtocol.registry.set { _ in try Self.response("第一份译文。") }
        let model = TranslationViewModel(store: store, pipeline: pipeline)
        model.text = "Read this paragraph."; model.translate(); try await waitForIdle(model)
        let before = try XCTUnwrap(model.result)
        let calls = RequestCounter()
        StubURLProtocol.registry.set { _ in calls.increment(); return (503, Data()) }
        model.translate(forceRefresh: true)
        XCTAssertEqual(model.result, before, "Retry keeps the previous result visible")
        try await waitForIdle(model)
        XCTAssertEqual(calls.value, 1, "Explicit retry must not replay the cached response")
        XCTAssertEqual(model.result, before); XCTAssertNotNil(model.error)
        XCTAssertEqual(store.history, [before]); XCTAssertTrue(store.settings.cacheTranslations)
        StubURLProtocol.registry.set { _ in calls.increment(); return try Self.response("更新后的译文。") }
        model.translate(forceRefresh: true); try await waitForIdle(model)
        XCTAssertEqual(calls.value, 2); XCTAssertEqual(model.result?.translated, "更新后的译文。")
        XCTAssertNil(model.error); XCTAssertEqual(store.history.count, 2)
        model.invalidateTranslation(); model.translate(); try await waitForIdle(model)
        XCTAssertEqual(model.result?.translated, "更新后的译文。")
        XCTAssertEqual(model.result?.usedCache, true); XCTAssertEqual(calls.value, 2)
    }

    func testCancelRetryPreservesPreviousResultAndIgnoresLateCompletion() async throws {
        let (store, pipeline) = try context()
        StubURLProtocol.registry.set { _ in try Self.response("保留这一份译文。") }
        let model = TranslationViewModel(store: store, pipeline: pipeline)
        model.text = "Keep this paragraph."; model.translate(); try await waitForIdle(model)
        let before = try XCTUnwrap(model.result)
        let calls = RequestCounter()
        StubURLProtocol.registry.set { _ in
            calls.increment(); Thread.sleep(forTimeInterval: 0.2)
            return try Self.response("不应该出现的过期译文。")
        }
        model.translate(forceRefresh: true); model.translate(forceRefresh: true)
        for _ in 0..<50 where calls.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(calls.value, 1, "Repeated taps cannot start overlapping translations")
        model.cancel()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(model.busy); XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(model.result, before); XCTAssertEqual(store.history, [before])
        XCTAssertNil(model.error)
    }

    func testCancelledRequestCannotOverwriteNewInputOrSaveAnOldResult() async throws {
        let (store, pipeline) = try context()
        let calls = RequestCounter()
        StubURLProtocol.registry.set { _ in
            calls.increment(); Thread.sleep(forTimeInterval: 0.15)
            return try Self.response("已取消的译文。")
        }
        let model = TranslationViewModel(store: store, pipeline: pipeline)
        model.text = "Old input."; model.translate()
        for _ in 0..<50 where calls.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        model.clear(); model.text = "New input."
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.text, "New input."); XCTAssertNil(model.result)
        XCTAssertTrue(store.history.isEmpty); XCTAssertFalse(model.busy)
    }

    private func startedStream() async throws -> (SettingsStore, TranslationViewModel, Int) {
        let (store, pipeline) = try context(transport: EditingStreamProtocol.self)
        try store.change {
            $0.aiLayout = .concise; $0.smartTarget = false; $0.target = .simplifiedChinese
        }
        let start = EditingStreamProtocol.calls.value
        let model = TranslationViewModel(store: store, pipeline: pipeline)
        model.text = "The mill stands by the river."
        model.translate(forceRefresh: true)
        for _ in 0..<100 where model.streamingText.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.streamingText, "河边")
        XCTAssertTrue(model.isTranslating)
        XCTAssertEqual(EditingStreamProtocol.calls.value, start + 1)
        return (store, model, start)
    }

    func testEditingDuringLivePreviewRevokesOldResultWithoutClear() async throws {
        let (store, model, start) = try await startedStream()
        let same = model.text
        model.text = same
        XCTAssertTrue(model.busy)
        model.text = "A different sentence."
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.streamingText.isEmpty)
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertNil(model.error); XCTAssertNil(model.result)
        XCTAssertEqual(model.text, "A different sentence.")
        XCTAssertTrue(model.streamingText.isEmpty); XCTAssertTrue(store.history.isEmpty)
        XCTAssertEqual(EditingStreamProtocol.calls.value, start + 1)
    }

    func testLanguageSelectionDuringLivePreviewOnlyRecordsReplacement() async throws {
        let (store, model, start) = try await startedStream()
        try store.updateLanguages(source: .english, target: .japanese)
        XCTAssertFalse(model.busy); XCTAssertTrue(model.streamingText.isEmpty)
        XCTAssertNil(model.result); XCTAssertTrue(store.history.isEmpty)
        model.translate(forceRefresh: true)
        try await waitForIdle(model)
        try await Task.sleep(for: .milliseconds(850))
        let result = try XCTUnwrap(model.result)
        XCTAssertEqual(result.original, "The mill stands by the river.")
        XCTAssertEqual(result.target, TargetLanguage.japanese.title)
        XCTAssertEqual(result.translated, "川沿いの水車小屋。")
        XCTAssertEqual(store.history, [result])
        XCTAssertEqual(EditingStreamProtocol.calls.value, start + 2)
        XCTAssertTrue(model.streamingText.isEmpty); XCTAssertNil(model.error)
    }

    func testPastingNewContentInvalidatesResultAndLeavesItReadyForManualTranslation() async throws {
        let (store, pipeline) = try context()
        let calls = RequestCounter()
        StubURLProtocol.registry.set { _ in calls.increment(); return try Self.response("先前的译文。") }
        let model = TranslationViewModel(store: store, pipeline: pipeline)
        model.text = "Previous input."; model.translate(); try await waitForIdle(model)
        XCTAssertNotNil(model.result)
        model.paste([NSItemProvider(object: "A newly pasted paragraph." as NSString)])
        try await waitForIdle(model)
        XCTAssertNil(model.result); XCTAssertEqual(model.text, "A newly pasted paragraph.")
        XCTAssertEqual(calls.value, 1, "Pasting previews input without automatically sending it")
    }

    func testCancelledShortcutCannotStoreAResult() async throws {
        let (store, pipeline) = try context()
        let calls = RequestCounter()
        StubURLProtocol.registry.set { _ in
            calls.increment(); Thread.sleep(forTimeInterval: 0.15)
            return try Self.response("不应保存的快捷指令结果。")
        }
        let task = Task { try await IntentTranslationWork.text("Cancelled shortcut.", store: store, pipeline: pipeline) }
        for _ in 0..<50 where calls.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        do { _ = try await task.value; XCTFail("A cancelled shortcut must not return a success value") }
        catch { XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled) }
        XCTAssertTrue(store.history.isEmpty)
    }

    func testQuickLookReaderFitsNarrowScreenAndOriginalFollowsTranslation() async throws {
        let blocks: [ReadingBlock] = [
            .init(id: 1, text: "日本語の読み方", kind: .heading),
            .init(id: 2, text: "今日、学校で日本語の文章を読みます。", kind: .paragraph),
            .init(id: 3, text: "• 新しい言葉を覚える。", kind: .listItem),
            .init(id: 4, text: "商品\t料金\t数量\t説明\t備考", kind: .tableHeader),
            .init(id: 5, text: "紅茶\t三百円\t二\t温かい飲み物\t無料", kind: .tableRow)]
        let value = TranslationResult(original: "Original text <script>source</script>", translated: blocks.map(\.text).joined(separator: "\n\n"),
            sourceLanguages: "英语", target: "日语", engine: "fixture", elapsed: 0.1, blocks: blocks)
        // 默认对照原文 shows the source from the start; these blocks
        // carry none of their own, so it follows the translation as a section.
        var settings = AppSettings(); settings.reader.showJapaneseFurigana = true; settings.reader.showOriginal = true
        let html = String(decoding: TranslationDocument.html(value, settings: settings), as: UTF8.self)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 700))
        let loaded = expectation(description: "Reader loaded")
        let observer = InteractionNavigationObserver { loaded.fulfill() }
        web.navigationDelegate = observer; web.loadHTMLString(html, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        let metrics = try await web.evaluateJavaScript("""
        (() => {
          const main=document.querySelector('main'), original=document.querySelector('.original');
          const label=document.querySelector('label'), table=document.querySelector('.table-scroll');
          // 3.0.0 (52): the pill is drawn 36 px high; what counts is where a tap still finds it.
          const box=label.getBoundingClientRect(), x=box.left+box.width/2;
          const hit=Array.from({length:Math.round(box.height)+24}, (_, i) => box.top-12+i+0.5)
            .filter(y => document.elementFromPoint(x, y)===label).length;
          return {width:document.documentElement.scrollWidth, viewport:innerWidth,
            after:!!(main.compareDocumentPosition(original)&Node.DOCUMENT_POSITION_FOLLOWING),
            original:original.querySelector('p').textContent, hit:hit,
            tableScroll:table.scrollWidth>table.clientWidth, ruby:getComputedStyle(document.querySelector('rt')).display};
        })()
        """) as! [String: Any]
        XCTAssertLessThanOrEqual(metrics["width"] as! Double, (metrics["viewport"] as! Double) + 1)
        XCTAssertEqual(metrics["after"] as? Bool, true); XCTAssertEqual(metrics["original"] as? String, value.original)
        XCTAssertGreaterThanOrEqual(metrics["hit"] as! Double, 44)
        XCTAssertEqual(metrics["tableScroll"] as? Bool, true); XCTAssertNotEqual(metrics["ruby"] as? String, "none")
        // Nothing on the page folds: a tap near the top must not hide Quick Look's close button.
        let folds = try await web.evaluateJavaScript("document.querySelectorAll('details, summary').length")
        XCTAssertEqual(folds as? Int, 0)
        let image = try await web.takeSnapshot(configuration: nil)
        let attachment = XCTAttachment(image: image); attachment.name = "快捷指令全文窗口-320pt"
        attachment.lifetime = .keepAlways; add(attachment)
    }
}

@MainActor private final class InteractionNavigationObserver: NSObject, WKNavigationDelegate {
    let loaded: () -> Void
    init(loaded: @escaping () -> Void) { self.loaded = loaded }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded() }
}

extension TranslationInteractionTests {
    private func seedReviewableOCR(_ model: TranslationViewModel, _ store: SettingsStore,
                                   _ pipeline: TranslationPipeline, clean: Bool) async throws {
        let data = DebugFixtures.image()
        let lines = [
            RecognizedLine(text: "Coffee 450", x: 0.1, y: 0.7, width: 0.6, height: 0.04, confidence: 0.4),
            RecognizedLine(text: "Breakfast today", x: 0.1, y: 0.4, width: 0.6, height: 0.04, confidence: 0.9)
        ]
        let items = OCRReview.items(lines, imageWidth: 900, imageHeight: 1000, japanese: false)
        XCTAssertTrue(items.contains(where: { $0.id == 0 }))
        let ocr = OCRResult(text: OCRLayout.assemble(lines), languages: "英语", lowConfidence: true,
                            rawText: OCRLayout.assemble(lines), blocks: OCRLayout.readingBlocks(lines),
                            lines: lines, reviewItems: items)
        let settings = store.settings
        let cacheKey = try OCRCache.key(data: data, source: settings.source,
            customWords: TextPreparation.recognitionWords(glossary: settings.glossary), cleanScreenText: clean,
            // 2.0: the AI part reads every screenshot with the second look.
            mode: .professional, direction: .automatic)
        await pipeline.ocrCache.insert(ocr, for: cacheKey, generation: await pipeline.ocrCache.generationToken())
        try model.acceptImage(data)
    }

    func testReviewedOCRSurvivesQuickToProfessional() async throws {
        let (store, pipeline) = try context()
        let model = TranslationViewModel(store: store, pipeline: pipeline)
        try await seedReviewableOCR(model, store, pipeline, clean: false)
        model.recognize(); try await waitForIdle(model)
        model.applyReview([0: "Coffee 460"])
        XCTAssertTrue(model.text.contains("460"))
        try store.updateMode(.professional)
        model.modeChanged()
        XCTAssertTrue(model.text.contains("460"), "After switching to professional, source = <\(model.text)>")
    }

    func testOverlayRetryActuallyRequestsGeometry() async throws {
        let (store, pipeline) = try context()
        let model = TranslationViewModel(store: store, pipeline: pipeline)
        // This test is about the overlay retry; 看图校对 of the low-confidence reading is covered elsewhere.
        try store.change { $0.visualProofread = false }
        try await seedReviewableOCR(model, store, pipeline, clean: store.settings.cleanScreenText)
        let counter = RequestCounter()
        StubURLProtocol.registry.set { request in
            counter.increment()
            if counter.value == 1 { return try Self.response("咖啡 450，今日早餐。") }
            return try imageLayoutResponse(request) { $0 }
        }
        model.translate(); try await waitForIdle(model)
        XCTAssertNil(model.error); XCTAssertNil(model.result?.blocks)
        try store.change { $0.imageOverlay = true }
        XCTAssertTrue(model.needsImageTranslation(store.settings))
        model.translate(); try await waitForIdle(model)
        XCTAssertEqual(counter.value, 2, "cacheHit=\(String(describing: model.result?.usedCache)), needsGeometry=\(model.needsImageTranslation(store.settings)), history=\(store.history.count)")
        XCTAssertFalse(model.needsImageTranslation(store.settings))
        XCTAssertFalse(ImageTranslationLayout.items(in: try XCTUnwrap(model.result)).isEmpty)

        // A provider may ignore the numbering again. Keep its readable answer
        // and leave further network retries to the explicit retry action.
        StubURLProtocol.registry.set { _ in try Self.response("再次返回的纯文字。") }
        model.translate(forceRefresh: true); try await waitForIdle(model)
        XCTAssertNil(model.result?.blocks)
        XCTAssertTrue(model.result?.warning?.contains("已显示文字译文") == true)
        XCTAssertFalse(model.needsImageTranslation(store.settings))

    }

    func testQuickLookIncludesEscapedOCRWarning() {
        let warning = "部分文字不清晰，请对照原文核对。\n请核对 <Coffee> & 价格。"
        let result = TranslationResult(original: "Coffee 450", translated: "咖啡 450", sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0.1, warning: warning)
        let page = String(decoding: TranslationDocument.html(result), as: UTF8.self)
        XCTAssertTrue(page.contains("请核对 &lt;Coffee&gt; &amp; 价格。"))
        XCTAssertFalse(page.contains("<Coffee>"))
        XCTAssertFalse(page.contains("部分文字不清晰"), "3.0.0 (52): only what needs checking is on the page")
    }

    func testHistoryConflictDoesNotPublishStaleDraft() async throws {
        let (store, pipeline) = try context()
        StubURLProtocol.registry.set { _ in try Self.response("原译文") }
        let model = TranslationViewModel(store: store, pipeline: pipeline)
        model.text = "Coffee"; model.translate(); try await waitForIdle(model)
        let first = try XCTUnwrap(model.result)
        var newer = first; newer.translated = "已保存的修订"
        XCTAssertTrue(try store.replaceRecordedResult(first, with: newer))
        var stale = first; stale.translated = "基于旧版本的修订"
        XCTAssertThrowsError(try model.applyBlockReview(stale, expected: first))
        XCTAssertEqual(model.result?.translated, newer.translated, "On-screen=\(model.result?.translated ?? ""), stored=\(store.history.first?.translated ?? "")")
    }
}

/// A real URLSession event stream whose first job would finish *after* its
/// replacement. Different text per target makes a stale completion visible.
private final class EditingStreamProtocol: URLProtocol, @unchecked Sendable {
    static let calls = RequestCounter()
    private var pending: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.calls.increment()
        let prompt = String(decoding: requestBody(request), as: UTF8.self)
        let japanese = prompt.contains("Translate every part into Japanese")
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !japanese {
            client?.urlProtocol(self, didLoad: Data("data: {\"choices\":[{\"delta\":{\"content\":\"河边\"}}]}\n\n".utf8))
        }
        let finish = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let tail = japanese ? "川沿いの水車小屋。" : "的旧磨坊。"
            let event = #"data: {"choices":[{"delta":{"content":"\#(tail)"},"finish_reason":"stop"}]}"#
            self.client?.urlProtocol(self, didLoad: Data((event + "\n\ndata: [DONE]\n\n").utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        pending = finish
        DispatchQueue.main.asyncAfter(deadline: .now() + (japanese ? 0.05 : 0.7), execute: finish)
    }
    override func stopLoading() { pending?.cancel() }
}

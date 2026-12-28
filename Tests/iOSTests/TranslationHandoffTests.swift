import UIKit
import XCTest
@testable import ScreenTranslate

@MainActor
final class TranslationHandoffTests: XCTestCase {
    private func withStore(key: Bool, _ body: (SettingsStore, TranslationPipeline, RequestCounter) async throws -> Void) async throws {
        let name = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let fixture = KeychainStore(service: name)
        let previous = SpeedLog.defaults
        SpeedLog.defaults = defaults
        let store = SettingsStore(defaults: defaults, directory: dir, keychain: fixture)
        var settings = AppSettings()
        settings.provider = .custom
        settings.mode = .professional
        settings.aiLayout = .detailed
        settings.configuration.baseURL = "https://mock.test/v1"
        settings.configuration.model = "fixture"
        settings.source = .english
        settings.target = .simplifiedChinese
        settings.smartTarget = false
        settings.imageEngine = .ai
        settings.visualProofread = false
        settings.saveRecentResult = true
        settings.cacheTranslations = true
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let http = URLSession(configuration: config)
        defer {
            http.invalidateAndCancel()
            StubURLProtocol.registry.set(nil)
            SpeedLog.defaults = previous
            defaults.removePersistentDomain(forName: name)
            try? fixture.write("", account: settings.activeID)
            try? FileManager.default.removeItem(at: dir)
        }
        try store.save(settings, keys: key ? [settings.activeID: "fixture"] : [:])
        let calls = RequestCounter()
        StubURLProtocol.registry.set { request in
            calls.increment()
            XCTAssertEqual(request.url?.host, "mock.test")
            let reply = #"{"blocks":[{"id":1,"text":"新车站"},{"id":2,"text":"今天开放"}]}"#
            return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": reply], "finish_reason": "stop"]]]))
        }
        try await body(store, TranslationPipeline(client: APIClient(session: http)), calls)
    }

    func testQuickRefreshWithAndWithoutAIKeepsSystemAndRevision() async throws {
        for hasKey in [false, true] {
            try await withStore(key: hasKey) { store, pipeline, calls in
                let quick = QuickTranslator(store: store)
                var old = TranslationResult(original: "The museum opens at noon.", translated: "博物馆中午开放。",
                    sourceLanguages: "英语", target: "简体中文", engine: "系统翻译", elapsed: 1)
                old.module = .quick
                old.sourceChoice = .english
                old.targetChoice = .simplifiedChinese
                try store.record(old)
                quick.adoptSaved(old, settings: store.settings, origin: .external)
                let model = TranslationViewModel(store: store)
                model.adoptResult(old)
                let work = ReaderRetranslation(previous: old, pair: ReaderLanguagePair(old, settings: store.settings), image: nil)
                guard case .system(let request) = try await work.run(store: store, pipeline: pipeline) else {
                    return XCTFail("Quick refresh must use Apple Translation")
                }
                let new = work.completed(request, output: .init(text: "博物馆正午开门。", preparationSeconds: 0, translationSeconds: 1))
                try model.applyBlockReview(new, expected: old)
                quick.adoptReaderRevision(try XCTUnwrap(model.result))
                quick.recordIfNeeded()
                XCTAssertEqual(quick.output, new.translated)
                XCTAssertEqual(quick.job?.origin, .external)
                XCTAssertEqual(store.history.map(\.translated), [new.translated])
                XCTAssertEqual(calls.value, 0)
                quick.reset()
                quick.adoptReaderRevision(old)
                XCTAssertNil(quick.result)
            }
        }
    }

    func testNewImageOutlivesPreviousAttachmentAndDelayedDecode() async throws {
        try await withStore(key: true) { store, pipeline, calls in
            func picture(_ text: String, width: CGFloat) -> Data {
                UIGraphicsImageRenderer(size: CGSize(width: width, height: 180)).pngData { _ in
                    (text as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
                }
            }
            let first = picture("Old park", width: 240)
            let second = picture("New station\nOpen today", width: 400)
            let model = TranslationViewModel(store: store, pipeline: pipeline)
            try model.acceptImage(first)
            model.text = "Keep this draft"
            let image = ImageModuleModel(store: store, pipeline: pipeline)
            let settings = store.settings
            let key = try OCRCache.key(data: second, source: settings.source,
                customWords: TextPreparation.recognitionWords(glossary: settings.glossary),
                cleanScreenText: settings.cleanScreenText, mode: .professional, direction: .automatic, enabled: settings.enabledLanguages)
            let source = [ReadingBlock(id: 1, text: "New station"), ReadingBlock(id: 2, text: "Open today")]
            let text = "New station\n\nOpen today"
            await pipeline.ocrCache.insert(OCRResult(text: text, languages: "英语", lowConfidence: false, rawText: text, blocks: source),
                for: key, generation: await pipeline.ocrCache.generationToken())
            let router = AppRouter()
            try router.openImage(second)
            let request = try XCTUnwrap(router.consumeImage(try XCTUnwrap(router.readyImage)))
            image.open(first)
            let oldID = image.openID
            model.prepareForImageHandoff()
            image.open(request.data)
            XCTAssertNil(model.imageData)
            XCTAssertNil(model.preview)
            XCTAssertEqual(model.text, "Keep this draft")
            for _ in 0..<100 where image.busy || image.image == nil { try await Task.sleep(for: .milliseconds(50)) }
            let width = try XCTUnwrap(image.image?.size.width)
            image.acceptDecoded(SourceImagePresentation.prepare(first), pixels: nil, id: oldID)
            XCTAssertEqual(image.image?.size.width, width)
            XCTAssertEqual(image.data, second)
            XCTAssertEqual(image.result?.original, text, image.error ?? "")
            XCTAssertEqual(store.history.map(\.original), [text])
            XCTAssertEqual(calls.value, 1)
            let latest = image.openID
            image.clear()
            image.acceptDecoded(SourceImagePresentation.prepare(second), pixels: nil, id: latest)
            XCTAssertNil(image.image)
            XCTAssertNil(image.data)
            XCTAssertNil(image.result)
            XCTAssertFalse(image.busy)
        }
    }
}

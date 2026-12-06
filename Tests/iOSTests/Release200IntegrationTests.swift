import XCTest
@testable import ScreenTranslate

/// 2.0 on the phone: shortcuts from 1.x keep their layout, a language that
/// is off stops before any request, the AI part reads every screenshot with
/// the second look and chooses the layout, and the bundled dictionary works.
@MainActor
final class Release200IntegrationTests: XCTestCase {
    private func makeStore(_ edit: (inout AppSettings) -> Void = { _ in }) throws -> (SettingsStore, () -> Void) {
        let suite = "ScreenTranslate.Release200.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let keychain = KeychainStore(service: suite)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let store = SettingsStore(defaults: defaults, directory: directory, keychain: keychain)
        var settings = AppSettings(); settings.provider = .custom; settings.saveRecentResult = true
        settings.configuration.baseURL = "https://mock.test"; settings.configuration.model = "fixture"
        edit(&settings)
        try store.save(settings, keys: [AIProvider.custom.rawValue: "fixture-key"])
        return (store, {
            defaults.removePersistentDomain(forName: suite)
            try? keychain.write("", provider: .custom)
            try? FileManager.default.removeItem(at: directory)
        })
    }

    private func stubbedPipeline(proofreading: Bool = false, _ handler: @escaping HandlerRegistry.Handler) -> (TranslationPipeline, URLSession) {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        StubURLProtocol.registry.set(handler, proofreading: proofreading)
        return (TranslationPipeline(client: APIClient(session: session), cache: TranslationCache(), ocrCache: OCRCache()), session)
    }

    func testShortcutModesFromOneXFixTheLayout() throws {
        let (store, cleanup) = try makeStore { $0.aiLayout = .automatic; $0.mode = .quick }
        defer { cleanup() }
        XCTAssertEqual(try IntentTranslationWork.credentials(store: store, mode: .quick).0.aiLayout, .concise)
        XCTAssertEqual(try IntentTranslationWork.credentials(store: store, mode: .professional).0.aiLayout, .detailed)
        XCTAssertEqual(try IntentTranslationWork.credentials(store: store, mode: .visual).0.mode, .visual)
        let followed = try IntentTranslationWork.credentials(store: store, mode: nil).0
        XCTAssertEqual(followed.aiLayout, .automatic); XCTAssertNotEqual(followed.mode, .visual)
        let title = try XCTUnwrap(ShortcutTranslationMode.caseDisplayRepresentations[.professional]).title
        XCTAssertEqual(String(localized: title), "AI · 精细")
    }

    func testALanguageThatIsOffStopsBeforeAnyRequest() async throws {
        let (store, cleanup) = try makeStore()
        defer { cleanup() }
        let counter = RequestCounter()
        let (pipeline, session) = stubbedPipeline { _ in counter.increment(); return (200, Data()) }
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        do {
            _ = try await pipeline.text("오늘은 날씨가 정말 좋네요. 같이 산책하러 갈까요?", settings: store.settings, key: "fixture-key", origin: .keyboard)
            XCTFail("Korean is off by default")
        } catch { XCTAssertEqual((error as? TranslationError)?.disabledLanguage, .korean) }
        XCTAssertEqual(counter.value, 0)
        // 2.3.1: Italian is only guessed from Latin letters, and a guess never
        // stops a translation: it is sent, and the result says what was guessed.
        StubURLProtocol.registry.set { _ in counter.increment(); return (200, Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"今天天气很好，我们去河边的公园散步吧。"}}]}"#.utf8)) }
        let italian = try await pipeline.text("Oggi il tempo è bellissimo, andiamo a fare una passeggiata nel parco vicino al fiume.",
                                              settings: store.settings, key: "fixture-key", origin: .keyboard)
        XCTAssertEqual(counter.value, 1)
        XCTAssertTrue(italian.targetNote?.contains("意大利语") == true, italian.targetNote ?? "no note")
        // The Korean text with the language switched on is sent.
        try store.change { $0.enabledLanguages.append(.korean) }
        StubURLProtocol.registry.set { _ in counter.increment(); return (200, Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"今天天气真好。要一起去散步吗？"}}]}"#.utf8)) }
        let result = try await pipeline.text("오늘은 날씨가 정말 좋네요. 같이 산책하러 갈까요?", settings: store.settings, key: "fixture-key", origin: .keyboard)
        XCTAssertEqual(counter.value, 2); XCTAssertTrue(result.translated.contains("散步"))
        XCTAssertNil(result.targetNote)
    }

    func testTheAIPartChoosesTheLayoutFromTheText() async throws {
        let (store, cleanup) = try makeStore { $0.aiLayout = .automatic }
        defer { cleanup() }
        let (pipeline, session) = stubbedPipeline { request in
            let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
            let system = ((body["messages"] as! [[String: Any]])[0]["content"] as! String)
            XCTAssertTrue(system.contains("QUICK MODE"), "a chat line goes 简洁")
            return (200, Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"明天见！"}}]}"#.utf8))
        }
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let result = try await pipeline.text("See you tomorrow!", settings: store.settings, key: "fixture-key", origin: .keyboard)
        XCTAssertEqual(result.mode, .quick)
        XCTAssertEqual(result.displayMode, "AI · 简洁")
    }

    private final class TextBox: @unchecked Sendable {
        private let lock = NSLock(); private var value = ""
        private var all: [String] = []
        func set(_ text: String) { lock.lock(); value = text; all.append(text); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return value }
        var texts: [String] { lock.lock(); defer { lock.unlock() }; return all }
    }

    /// 看图校对: an unsure reading goes to the model with the picture; a small
    /// fix is taken, the fixed text is translated, and the result says so.
    /// 2.2: the translation of the reading as it was starts at the same time
    /// and is dropped when the check fixes something.
    func testAnUnsureScreenshotIsProofreadAgainstThePictureFirst() async throws {
        let (store, cleanup) = try makeStore { $0.aiLayout = .concise; $0.visualProofread = true; $0.source = .english }
        defer { cleanup() }
        let counter = RequestCounter(), sent = TextBox()
        let (pipeline, session) = stubbedPipeline(proofreading: true) { request in
            counter.increment()
            let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
            let content = (body["messages"] as! [[String: Any]]).last!["content"]
            if let parts = content as? [[String: Any]] {
                XCTAssertTrue(parts.contains { $0["type"] as? String == "image_url" }, "the picture goes with the lines")
                // One small fix and one rewrite; only the fix is taken.
                let reply = "0\tCoffee 450 yen\n1\tGreen tea is three hundred yen"
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": "stop", "message": ["content": reply]]]]))
            }
            sent.set(content as? String ?? "")
            return try imageLayoutResponse(request) {
                $0.replacingOccurrences(of: "Coffee", with: "咖啡").replacingOccurrences(of: "Tea", with: "茶").replacingOccurrences(of: "yen", with: "日元")
            }
        }
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let data = DebugFixtures.image()
        let lines = [RecognizedLine(text: "Coffee 45O yen", x: 0.1, y: 0.4, width: 0.6, height: 0.04, confidence: 0.3),
                     RecognizedLine(text: "Tea 300 yen", x: 0.1, y: 0.6, width: 0.6, height: 0.04, confidence: 0.9)]
        let ocr = OCRResult(text: OCRLayout.assemble(lines), languages: "英语", lowConfidence: true,
                            rawText: OCRLayout.assemble(lines), blocks: OCRLayout.readingBlocks(lines), lines: lines, reviewItems: [])
        let settings = store.settings
        let key = try OCRCache.key(data: data, source: settings.source,
            customWords: TextPreparation.recognitionWords(glossary: settings.glossary), cleanScreenText: settings.cleanScreenText,
            mode: .professional, direction: .automatic, enabled: settings.enabledLanguages)
        await pipeline.ocrCache.insert(ocr, for: key, generation: await pipeline.ocrCache.generationToken())
        let result = try await pipeline.image(data, settings: settings, key: "fixture-key")
        XCTAssertTrue((2...3).contains(counter.value), "the look at the picture and the translation, maybe one dropped: \(counter.value)")
        let fixed = sent.texts.filter { $0.contains("Coffee 450 yen") && !$0.contains("45O") }
        XCTAssertEqual(fixed.count, 1, "the fixed text is translated once: \(sent.texts)")
        XCTAssertTrue(fixed.first?.contains("Tea 300 yen") == true, "a rewrite is not taken: \(sent.texts)")
        XCTAssertTrue(result.original.contains("Coffee 450 yen"))
        XCTAssertTrue(result.warning?.contains("校正 1 处") == true, result.warning ?? "no warning")
    }

    func testTheBundledDictionaryLooksUpAndKeepsAWordBook() async throws {
        let suite = "ScreenTranslate.Dictionary.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let service = DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: directory, defaults: defaults)
        XCTAssertEqual(service.store.languages, [.english, .japanese])
        let went = await service.lookup("went")
        let go = try XCTUnwrap(went.first)
        XCTAssertEqual(go.headword, "go"); XCTAssertEqual(go.note, "went 是 go 的过去式")
        let eaten = await service.lookup("食べた")
        XCTAssertEqual(eaten.first?.headword, "食べる")
        service.noteLookup(go)
        service.toggleSaved(go, sentence: "She went home.")
        XCTAssertTrue(service.isSaved(go))
        let reopened = DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: directory, defaults: defaults)
        XCTAssertEqual(reopened.history.map(\.headword), ["go"])
        XCTAssertEqual(reopened.wordbook.first?.sentence, "She went home.")
        let csv = try String(contentsOf: reopened.export(anki: false), encoding: .utf8)
        XCTAssertTrue(csv.contains("\"go\"") && csv.contains("She went home."))
        let anki = try String(contentsOf: reopened.export(anki: true), encoding: .utf8)
        XCTAssertTrue(anki.hasPrefix("go\t"))
        let key = DictionaryService.noteKey(go, kind: .examples, context: nil)
        // 2.2: a note must be long enough to be an answer (a lone "•" is not kept).
        reopened.saveNote("She went home.\n她回家了。", for: key)
        XCTAssertEqual(DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: directory, defaults: defaults).note(for: key),
                       "She went home.\n她回家了。")
    }
}

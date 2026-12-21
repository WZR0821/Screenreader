import XCTest
import UIKit
@testable import ScreenTranslate

@MainActor
final class Release250RegressionTests: XCTestCase {
    private func temporary(_ body: (UserDefaults, URL) throws -> Void) rethrows {
        let suite = "Regression1213." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        try body(defaults, dir)
    }

    func testQuickRecoversAfterRejectedText() throws {
        temporary { defaults, dir in
            let quick = QuickTranslator(store: SettingsStore(defaults: defaults, directory: dir))
            var settings = AppSettings()
            settings.source = .english; settings.target = .english
            quick.request("Hello", settings: settings, origin: .keyboard)
            XCTAssertEqual(quick.output, "Hello")
            quick.request(String(repeating: "h", count: 16001), settings: settings, origin: .keyboard)
            XCTAssertNil(quick.result)
            quick.request("Hello", settings: settings, origin: .keyboard)
            XCTAssertEqual(quick.output, "Hello", "Restoring the last valid text should recover")
        }
    }

    func testProviderChangeDropsPreviousDictionaryOverride() throws {
        var s = AppSettings()
        s.provider = .deepSeek
        s.configuration = ProviderConfiguration(provider: .deepSeek)
        s.dictionaryModel = "deepseek-v4-pro"
        var other = ProviderConfiguration(provider: .custom)
        other.model = "new-translation"
        other.upsert(SavedModel(id: "deepseek-v4-pro", style: other.style), provider: .custom)
        let id = s.addProvider(.custom, configuration: other, keyed: ["deepSeek"])
        s.activate(id)
        s.normalizePreferences()
        XCTAssertEqual(s.forDictionary.configuration.model, s.configuration.model, "设置 › 词典承诺换服务商自动跟随翻译")
    }

    func testWordbookWriteFailureDoesNotClaimSuccess() throws {
        try temporary { defaults, dir in
            try Data([0]).write(to: dir)
            let service = DictionaryService(directory: dir, defaults: defaults)
            let entry = try XCTUnwrap(service.store.lookup("go").first)
            service.toggleSaved(entry, sentence: nil)
            let reopened = DictionaryService(directory: dir, defaults: defaults)
            XCTAssertEqual(service.isSaved(entry), reopened.isSaved(entry), "Star should reflect durable state when writing fails")
        }
    }

    func testNewestNotesSurviveEviction() throws {
        try temporary { defaults, dir in
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let seeded = Dictionary(uniqueKeysWithValues: (1...400).map { ("n\($0)", "test note \($0)") })
            let file = dir.appendingPathComponent("ai-notes.json")
            try JSONEncoder().encode(seeded).write(to: file)
            let service = DictionaryService(directory: dir, defaults: defaults)
            var missing = [String]()
            for index in 401...1108 {
                let key = "n\(index)"
                service.saveNote("test note \(index)", for: key)
                if index % 101 == 98 && service.note(for: key) == nil { missing.append(key) }
            }
            XCTAssertTrue(missing.isEmpty)
            let reopened = DictionaryService(directory: dir, defaults: defaults)
            XCTAssertEqual(reopened.note(for: "n1108"), "test note 1108")
            let latestMissing = (809...1108).filter { service.note(for: "n\($0)") == nil }
            XCTAssertEqual(latestMissing.count, 0, "Recency eviction must retain the newest 300")
        }
    }

    func testFullReaderUsesTargetLocaleForAllNineLanguages() {
        var mismatched = [String]()
        for lang in TargetLanguage.allCases {
            let r = TranslationResult(original: "hello", translated: "sample", sourceLanguages: "英语", target: lang.title, engine: "fixture", elapsed: 0)
            let html = String(decoding: TranslationDocument.html(r), as: UTF8.self)
            if !html.contains("<html lang=\"\(lang.languageCode)\"") { mismatched.append(lang.languageCode) }
        }
        XCTAssertTrue(mismatched.isEmpty, "Expected language codes " + mismatched.joined(separator:","))
    }
}

extension Release250RegressionTests {
    func testImageReviewRejectsOutdatedRevision() async throws {
        let suite = "Regression1213Image." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let keychain = KeychainStore(service: suite)
        let store = SettingsStore(defaults: defaults, directory: directory, keychain: keychain)
        var settings = AppSettings()
        settings.provider = .custom
        settings.configuration.baseURL = "https://fixture.invalid/v1"
        settings.configuration.model = "fixture"
        settings.source = .english; settings.target = .simplifiedChinese
        settings.imageEngine = .ai; settings.visualProofread = false; settings.aiLayout = .concise
        try store.save(settings, keys: [settings.activeID:"test-image"])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        let oldLog = SpeedLog.defaults
        SpeedLog.defaults = defaults
        defer {
            session.invalidateAndCancel()
            StubURLProtocol.registry.set(nil)
            SpeedLog.defaults = oldLog
            defaults.removePersistentDomain(forName: suite)
            try? keychain.write("", account: settings.activeID)
            try? FileManager.default.removeItem(at: directory)
        }
        StubURLProtocol.registry.set { request in
            try imageLayoutResponse(request) { $0.replacingOccurrences(of: "Breakfast menu", with: "早餐菜单") }
        }
        let pipeline = TranslationPipeline(client: APIClient(session: session), cache: TranslationCache(), ocrCache: OCRCache())
        let model = ImageModuleModel(store:store,pipeline:pipeline)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width:720,height:600),format:format).pngData { context in
            UIColor.white.setFill();context.fill(CGRect(x:0,y:0,width:720,height:600))
            ("Breakfast menu" as NSString).draw(at: CGPoint(x:50,y:70),withAttributes:[.font:UIFont.boldSystemFont(ofSize:40),.foregroundColor:UIColor.black])
        }
        model.open(picture)
        for _ in 0..<400 where model.busy { try await Task.sleep(for:.milliseconds(100)) }
        let old = try XCTUnwrap(model.result, model.error ?? "No image translation")
        var recent = old; recent.translated = "已保存的修订"
        XCTAssertTrue(try store.replaceRecordedResult(old, with: recent))
        var stale = old; stale.translated = "基于旧版本的修订"
        XCTAssertThrowsError(try model.applyReview(stale, expected:old))
        XCTAssertEqual(model.result?.translated,store.history.first?.translated)
    }
}

extension Release250RegressionTests {
    private func readerExample() -> TranslationResult {
        TranslationResult(original: "The train arrives at ten.", translated: "列车十点到达。",
            sourceLanguages: "英语", target: "中文", engine: "系统翻译", elapsed: 1,
            imageMode: .text, mode: .quick, module: .quick)
    }

    func testReaderChangesOnlyLocalSettingsAndKeepsLegacyRecords() throws {
        var settings = AppSettings()
        settings.smartTarget = true
        let data = try JSONEncoder().encode(readerExample())
        let old = try JSONDecoder().decode(TranslationResult.self, from: data)
        XCTAssertNil(old.sourceChoice)
        var pair = ReaderLanguagePair(old, settings: settings)
        XCTAssertEqual(pair.target, .simplifiedChinese)
        XCTAssertEqual(pair.sourceTitle(old), "自动（英语）")
        pair.target = .english
        XCTAssertNotNil(pair.problem(old, settings: settings))
        pair.source = .english
        XCTAssertNotNil(pair.problem(old, settings: settings))
        pair.target = .korean
        XCTAssertNotNil(pair.problem(old, settings: settings))
        pair.target = .japanese
        let snapshot = try ReaderRetranslation(previous: old, pair: pair, image: nil).snapshot(settings)
        XCTAssertFalse(snapshot.smartTarget)
        XCTAssertEqual(snapshot.target, .japanese)
        XCTAssertEqual(snapshot.source, .english)
        XCTAssertTrue(settings.smartTarget)
        XCTAssertTrue(pair.hint(old, hasImage: false).contains("已有原文"))
        settings.actionLanguagePicker = true
        let saved = try JSONEncoder().encode(settings)
        XCTAssertTrue(try JSONDecoder().decode(AppSettings.self, from: saved).actionLanguagePicker)
    }

    func testReaderRejectsPunctuationAndIncompleteRereading() {
        let source = "请在九点半以前到站，出示预约号码 A17-2046 并保留车票。"
        XCTAssertTrue(ReaderRetranslation.shouldRetainSource(old: source, candidate: "<"))
        XCTAssertTrue(ReaderRetranslation.shouldRetainSource(old: source, candidate: "A1"))
        XCTAssertFalse(ReaderRetranslation.shouldRetainSource(old: source, candidate: source + " 09:30"))
        XCTAssertFalse(ReaderRetranslation.shouldRetainSource(old: "一", candidate: "1"))
    }

    func testReaderUsesImageOnlyForUnreviewedSourceChange() {
        var value = readerExample()
        var pair = ReaderLanguagePair(value, settings: AppSettings())
        pair.target = .japanese
        XCTAssertFalse(pair.needsRecognition(value, hasImage: true))
        pair.source = .english
        XCTAssertTrue(pair.needsRecognition(value, hasImage: true))
        XCTAssertFalse(pair.needsRecognition(value, hasImage: false))
        value.hasReviewedSource = true
        XCTAssertFalse(pair.needsRecognition(value, hasImage: true))
        value.mode = .visual
        XCTAssertNotNil(pair.problem(value, settings: AppSettings()))
        value.visualOCR = true
        XCTAssertNil(pair.problem(value, settings: AppSettings()))
    }

    func testQuickReaderCarriesLanguageCodesPreservesIdentityAndDoesNotUseAI() async throws {
        let store = SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let before = store.settings
        let old = readerExample()
        var pair = ReaderLanguagePair(old, settings: before)
        pair.target = .japanese
        pair.source = .english
        let work = ReaderRetranslation(previous: old, pair: pair, image: nil)
        let outcome = try await work.run(store: store)
        guard case .system(let request) = outcome else { return XCTFail("Expected Apple Translation") }
        XCTAssertEqual(request.settings.source, .english)
        XCTAssertEqual(request.settings.target, .japanese)
        let updated = work.completed(request, output: .init(text: "電車は10時に到着します。", preparationSeconds: 0, translationSeconds: 1))
        XCTAssertEqual(updated.id, old.id)
        XCTAssertEqual(updated.date, old.date)
        XCTAssertEqual(updated.sourceChoice, .english)
        XCTAssertEqual(updated.targetChoice, .japanese)
        XCTAssertEqual(updated.original, old.original)
        XCTAssertEqual(updated.manuallyTranslated, true)
        XCTAssertEqual(store.settings, before)
    }

    func testPopupNeverRecreatesDeletedRecordsOrAcceptsOutdatedVersion() throws {
        try temporary { defaults, directory in
            let store = SettingsStore(defaults: defaults, directory: directory)
            try store.change { $0.saveRecentResult = true }
            let old = readerExample()
            try store.record(old)
            let session = ReaderSession.begin(old, image: Data([0]), store: store)
            defer { session.close() }
            var new = old
            new.translated = "新版本"
            try store.record(new)
            XCTAssertThrowsError(try session.commit(old, old))
            XCTAssertEqual(session.result, new)
            try store.deleteResult(new.id)
            try session.commit(new, old)
            XCTAssertTrue(store.history.isEmpty)
            try store.change { $0.saveRecentResult = false }
            try session.commit(old, new)
            XCTAssertTrue(store.history.isEmpty)
        }
    }

    func testMismatchedReviewColumnsAreReadOnly() {
        var result = readerExample()
        result.blocks = [ReadingBlock(id: 1, text: "单列", kind: .tableRow, original: "A\tB")]
        let model = TranslationBlockReviewModel(selection: .init(result: result, blockID: 1), imageData: nil)
        XCTAssertFalse(model.isTable)
        XCTAssertFalse(TranslationReview.canReview(result, blockID: 1))
        XCTAssertEqual(model.drafts, ["A\tB"])
    }

    func testLanguageLinksAllowOnlyEnabledLanguagesAndApplyOnce() {
        temporary { defaults, directory in
            let store = SettingsStore(defaults: defaults, directory: directory)
            let session = ReaderSession.begin(readerExample(), image: nil, store: store)
            defer { session.close() }
            let base = "screenreader-translate://reader/\(session.id.uuidString)?"
            for invalid in ["go=1", "target=xxx", "source=de", "target=ja&go=0", "target=ja&target=en"] {
                XCTAssertNil(ReaderSession.from(url: URL(string: base + invalid)!))
            }
            XCTAssertTrue(ReaderSession.from(url: URL(string: base + "source=en&target=ja&go=1")!) === session)
            guard let selection = session.pending else { return XCTFail("未收到语言选择") }
            XCTAssertTrue(selection.apply)
            XCTAssertEqual(selection.pair.target, .japanese)
            XCTAssertNotNil(session.consume(selection.id))
            XCTAssertNil(session.consume(selection.id))
            ReaderSession.rememberQuick(Data([9]), text: "A", source: .english)
            XCTAssertNil(ReaderSession.takeQuick(text: "B"))
            XCTAssertEqual(ReaderSession.takeQuick(text: "A")?.image, Data([9]))
        }
    }

    func testQuickLookLanguageMenuIsEscapedEnabledAndExcludesCurrentTarget() {
        var settings = AppSettings()
        settings.enabledLanguages = [.english, .simplifiedChinese, .japanese, .korean]
        let token = UUID()
        let html = String(decoding: TranslationDocument.html(readerExample(), settings: settings, readerID: token), as: UTF8.self)
        XCTAssertTrue(html.contains("id=\"toggle-lang\""))
        XCTAssertTrue(html.contains("切换语言"))
        for code in ["en", "ja", "ko"] {
            XCTAssertTrue(html.contains("reader/\(token.uuidString)?target=\(code)&amp;go=1"))
        }
        XCTAssertFalse(html.contains("?target=de"))
        XCTAssertFalse(html.contains("?target=zh-Hans"))
        XCTAssertTrue(html.contains("指定原文和译文语言"))
        XCTAssertFalse(html.contains("<script"))
    }

    func testReaderLinksExpireAndDoNotCarryContent() throws {
        temporary { defaults, directory in
            let store = SettingsStore(defaults: defaults, directory: directory)
            let value = readerExample()
            let first = ReaderSession.begin(value, image: Data([1]), store: store)
            let session = ReaderSession.begin(value, image: Data([2]), store: store)
            XCTAssertNil(first.image)
            XCTAssertNil(ReaderSession.find(first.id.uuidString))
            let url = "screenreader-translate://reader/" + session.id.uuidString
            XCTAssertTrue(ReaderSession.from(url: URL(string: url)!) === session)
            XCTAssertNil(ReaderSession.from(url: URL(string: url + "?text=foo")!))
            let html = String(decoding: TranslationDocument.html(value, readerID: session.id), as: UTF8.self)
            XCTAssertTrue(html.contains("href=\"\(url)\""))
            XCTAssertFalse(String(decoding: TranslationDocument.html(value), as: UTF8.self).contains("screenreader-translate://"))
            XCTAssertNil(ReaderSession.find(session.id.uuidString, now: session.deadline))
            XCTAssertNil(session.image)
            XCTAssertTrue(session.closed)
        }
    }

    func testCardMenuCancelAndMissingKeyKeepOldResult() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, keychain: KeychainStore(service: suite))
        var result = readerExample()
        result.engine = "fixture"; result.module = .ai
        let session = ReaderSession.begin(result, image: nil, store: store)
        defer { session.close() }
        await session.select("source")
        XCTAssertEqual(session.page, .source)
        await session.select("s-en")
        await session.select("target")
        await session.select("t-ja")
        XCTAssertNil(session.message)
        XCTAssertEqual(session.pair.source, .english)
        XCTAssertEqual(session.pair.target, .japanese)
        await session.select("reset")
        XCTAssertFalse(session.changed)
        await session.select("t-ja")
        await session.select("apply")
        XCTAssertNotNil(session.message)
        XCTAssertEqual(session.result, result)
        XCTAssertFalse(session.busy)
        XCTAssertTrue(store.history.isEmpty)
    }

    func testQueuedVisionWorkDoesNotReportImmediateTimeout() async throws {
        let ready = expectation(description: "review started")
        let first = Task.detached {
            try await VisionWork.run(optional: true, timeout: .seconds(4)) {
                ready.fulfill()
                Thread.sleep(forTimeInterval: 0.3)
                return 1
            }
        }
        await fulfillment(of: [ready], timeout: 3)
        let second = try await VisionWork.run(optional: true, timeout: .seconds(4)) { 2 }
        let initial = try await first.value
        XCTAssertEqual(initial, 1)
        XCTAssertEqual(second, 2)
    }

    func testRepeatedImageHasANewRevisionAndIdleDownloadDoesNotSpin() throws {
        try temporary { defaults, directory in
            let store = SettingsStore(defaults: defaults, directory: directory)
            let quick = QuickTranslator(store: store)
            quick.download()
            XCTAssertEqual(quick.status, .idle)
            let model = TranslationViewModel(store: store)
            let bytes = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).pngData { _ in }
            try model.acceptImage(bytes)
            let first = model.imageRevision
            try model.acceptImage(bytes)
            XCTAssertEqual(model.imageRevision, first + 1)
        }
    }

    func testFirstPassDeadlineAndCancellation() async throws {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal(); gate.signal() }
        let start = Date()
        let timedOut = try await VisionWork.run(optional: false, timeout: .milliseconds(80)) {
            _ = gate.wait(timeout: .now() + 5)
            return 1
        }
        XCTAssertNil(timedOut)
        let run = Task {
            try await VisionWork.run(optional: false, timeout: .seconds(5)) {
                _ = gate.wait(timeout: .now() + 5)
                return 2
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        run.cancel()
        do { _ = try await run.value; XCTFail("Cancellation must propagate") }
        catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testOptionalVisionDeadlineAndSuccessfulReview() async throws {
        let ok = try await OCRService.optionalReview(timeout: .seconds(2)) { 24 }
        XCTAssertEqual(ok, 24)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let start = Date()
        let timedOut = try await OCRService.optionalReview(timeout: .milliseconds(50)) {
            _ = release.wait(timeout: .now() + 5)
            return 25
        }
        XCTAssertNil(timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testBulletRequiresNeighbourAndRoundMarker() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 500, height: 400), format: format).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 500, height: 400))
            UIColor.blue.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 72, y: 176, width: 9, height: 9))
            ctx.fill(CGRect(x: 70, y: 267, width: 25, height: 3))
        }
        let cg = try XCTUnwrap(image.cgImage)
        let anchor = RecognizedLine(text: "• First", x: 0.14, y: 0.62, width: 0.5, height: 0.05, confidence: 1)
        let second = RecognizedLine(text: "Item two", x: 0.2, y: 0.525, width: 0.5, height: 0.05, confidence: 1)
        var lines = [second]
        OCRBulletRecovery.restore(in: &lines, image: cg)
        XCTAssertEqual(lines[0].text, "Item two")
        lines = [anchor, second, .init(text: "No bullet", x: 0.2, y: 0.42, width: 0.5, height: 0.05, confidence: 1),
                 .init(text: "Dash", x: 0.2, y: 0.305, width: 0.5, height: 0.05, confidence: 1)]
        OCRBulletRecovery.restore(in: &lines, image: cg)
        XCTAssertEqual(lines.map(\.text), ["• First", "• Item two", "No bullet", "Dash"])
    }
}

import XCTest
import AppIntents
import UniformTypeIdentifiers
import UIKit
@testable import ScreenTranslate

@MainActor
final class StepOneIntegrationTests: XCTestCase {
    private func isolated(_ body: (SettingsStore) async throws -> Void) async throws {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let old = SpeedLog.defaults
        SpeedLog.defaults = defaults
        defer { SpeedLog.defaults = old; defaults.removePersistentDomain(forName: name) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await body(SettingsStore(defaults: defaults, directory: dir, keychain: KeychainStore(service: name)))
    }

    func testHandoffSurvivesMemoryPressureExpiresAndConsumesOnce() throws {
        let router = AppRouter()
        let data = Data([42])
        let first = try router.stageImage(data)
        let second = try router.stageImage(data)
        XCTAssertNotEqual(first, second)
        ReaderSession.releaseImages()
        XCTAssertFalse(router.activateImage(first))
        XCTAssertTrue(router.activateImage(second))
        XCTAssertFalse(router.activateImage(second))
        XCTAssertEqual(router.tab, .translate)
        XCTAssertEqual(router.consumeImage(second)?.data, data)
        XCTAssertNil(router.consumeImage(second))
        let third = try router.stageImage(data, now: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(router.activateImage(third))
        XCTAssertThrowsError(try router.stageImage(Data()))
        XCTAssertNil(router.pendingImage)
    }

    func testEditorAndModalHoldLatestOnlyUntilDismissal() throws {
        let router = AppRouter()
        let parent = UUID(), editor = UUID()
        router.presented(parent, editor: false)
        router.presented(editor, editor: true)
        try router.openImage(Data([3]))
        let first = try XCTUnwrap(router.pendingImage?.id)
        try router.openImage(Data([4]))
        let second = try XCTUnwrap(router.pendingImage?.id)
        XCTAssertNil(router.dismissForImage)
        XCTAssertNil(router.consumeImage(second))
        router.dismissed(editor)
        XCTAssertEqual(router.dismissForImage, parent)
        XCTAssertNil(router.consumeImage(second))
        router.dismissed(parent)
        XCTAssertNil(router.consumeImage(first))
        XCTAssertEqual(router.consumeImage(second)?.data, Data([4]))
    }

    func testSameImageReopensAndLateDecodeCannotReplaceCurrent() async throws {
        try await isolated { store in
            let model = ImageModuleModel(store: store)
            model.open(Data([1])); let first = model.openID
            model.open(Data([1])); let second = model.openID
            model.open(Data([2])); let last = model.openID
            model.cancel()
            XCTAssertNotEqual(first, second)
            XCTAssertNotEqual(last, second)
            model.acceptDecoded(nil, pixels: nil, id: first)
            XCTAssertNil(model.error)
            model.acceptDecoded(nil, pixels: nil, id: last)
            XCTAssertNotNil(model.error)
            XCTAssertEqual(model.data, Data([2]))
        }
    }

    func testQuickCardCacheHitSkipsSessionAndLogsOCR() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            try store.change { $0.source = .init(target: .japanese); $0.target = .simplifiedChinese; $0.saveRecentResult = false }
            var calls = 0
            let cache = TranslationCache()
            for hit in [false, true] {
                let value = try await CardTranslation.quick("お茶", store: store, screenshotStart: Date().addingTimeInterval(-0.25),
                    note: "已回退本机", cache: cache) { request in
                    calls += 1
                    return .init(text: "茶", preparationSeconds: 0.1, translationSeconds: 0.2)
                }
                XCTAssertEqual(value.module, .quick)
                XCTAssertEqual(value.engine, "系统翻译")
                XCTAssertEqual(value.usedCache == true, hit)
                XCTAssertTrue(value.warning?.contains("已回退本机") == true)
                XCTAssertGreaterThanOrEqual(value.recognitionSeconds ?? 0, 0.24)
            }
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(SpeedLog.all().count, 2)
            XCTAssertEqual(SpeedLog.all().last?.stages.map(\.name), ["识字", "系统翻译"])
        }
    }

    func testPackAndSameLanguageKeepSourceWithoutAIOrHistory() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            try store.change { $0.source = .init(target: .japanese); $0.target = .simplifiedChinese }
            let value = try await CardTranslation.quick("お茶", store: store, cache: TranslationCache()) { _ in
                throw LocalIssue.pack(.japanese, .simplifiedChinese)
            }
            XCTAssertTrue(value.warning?.contains("日语→中文") == true)
            XCTAssertTrue(value.needsLanguagePack)
            XCTAssertEqual(value.translated, "お茶")
            XCTAssertEqual(value.module, .quick)
            XCTAssertFalse(store.history.contains { $0.id == value.id })
            try store.change { $0.target = .japanese }
            let same = try await CardTranslation.quick("お茶", store: store, cache: TranslationCache()) { _ in
                XCTFail("No session for same language"); throw CancellationError()
            }
            XCTAssertTrue(same.warning?.contains("相同") == true)
            XCTAssertEqual(same.translated, same.original)
        }
    }

    func testPartialCannotReplaceReviewedHistory() async throws {
        try await isolated { store in
            try store.change { $0.saveRecentResult = true }
            var saved = TranslationResult(original: "Tea", translated: "茶", sourceLanguages: "英语", target: "中文", engine: "系统翻译", elapsed: 1)
            saved.hasReviewedSource = true
            try store.record(saved)
            var partial = saved
            partial.blocks = [.init(id: 1, text: "Tea", untranslated: true)]
            try store.record(partial)
            _ = try store.commitRevision(partial, replacing: saved)
            XCTAssertEqual(store.history.first, saved)
        }
    }

    func testDiagnosticsAreBoundedSanitizedAndLeaveOldSpeedLogAlone() async throws {
        try await isolated { _ in
            SpeedLog.add(.init(route: "旧版", stages: [], total: 2))
            let old = SpeedLog.defaults.data(forKey: "screenTranslate.speedLog")
            let secret = "sk-test-正文/图片/剪贴板"
            for _ in 0...SpeedLog.diagnosticLimit {
                var entry = TranslationDiagnostic(route: .screenCard, module: .quick)
                entry.failed(NSError(domain: secret, code: 12, userInfo: [NSLocalizedDescriptionKey: secret]))
                SpeedLog.diagnose(entry)
            }
            let records = SpeedLog.diagnostics()
            XCTAssertEqual(records.count, SpeedLog.diagnosticLimit)
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(records), as: UTF8.self).contains(secret))
            var entry = TranslationDiagnostic(route: .legacyQuick, module: .quick)
            entry.failed(URLError(.timedOut))
            XCTAssertEqual(entry.code, URLError.timedOut.rawValue)
            XCTAssertEqual(entry.domain, NSURLErrorDomain)
            SpeedLog.clearDiagnostics()
            XCTAssertTrue(SpeedLog.diagnostics().isEmpty)
            XCTAssertEqual(old, SpeedLog.defaults.data(forKey: "screenTranslate.speedLog"))
            XCTAssertEqual(SpeedLog.all().first?.route, "旧版")
        }
    }
}

extension StepOneIntegrationTests {
    func testEmptyOrUnsupportedClipboardAndDeniedProviderHaveAlternatives() async throws {
        let denied = NSItemProvider()
        denied.registerDataRepresentation(forTypeIdentifier: "public.utf8-plain-text", visibility: .all) { completion in
            Task { @MainActor in completion(nil, NSError(domain: "PRIVATE", code: 42)) }
            return nil
        }
        for providers in [[], [NSItemProvider()], [denied], [NSItemProvider(object: "  " as NSString)]] {
            do { _ = try await ClipboardInput.load(providers, imagesOnly: false); XCTFail() }
            catch {
                XCTAssertFalse(error.localizedDescription.contains("PRIVATE"))
                XCTAssertTrue(error.localizedDescription.contains("输入") || error.localizedDescription.contains("复制"))
            }
        }
        for error: TranslationError in [.invalidImage, .noText] {
            XCTAssertTrue(error.localizedDescription.contains("文字"))
        }
    }
}

extension StepOneIntegrationTests {
    func testScreenCardImageBypassesOCRAndConfirmationWithNoKey() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            try store.change { $0.lastModule = .image; $0.imageOverlay = false; $0.imageEngine = .ai }
            let value = ReaderSession.latest
            let bytes = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48)).pngData { _ in }
            let action = ScreenCardIntent()
            action.image = IntentFile(data: bytes, filename: "sample.png", type: .png)
            action.mode = .visual
            let next = try await action.destination(store: store)
            XCTAssertTrue(value === ReaderSession.latest)
            XCTAssertNil(AppRouter.shared.pendingImage)
            ReaderSession.releaseImages()
            _ = try await next.perform()
            let id = try XCTUnwrap(UUID(uuidString: next.token))
            XCTAssertEqual(AppRouter.shared.consumeImage(id)?.data, bytes)
            XCTAssertNil(AppRouter.shared.consumeImage(id))
            XCTAssertEqual(CardTranslation.decision(store, textOnly: true).module, .quick)
            try store.change { $0.lastModule = .ai }
            let fallback = CardTranslation.decision(store, textOnly: false)
            XCTAssertEqual(fallback.module, .quick)
            XCTAssertNotNil(fallback.note)
        }
    }

    func testPartialCardRetryDoesNotReissueSuccessfulRowsOrOverwriteCache() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            try store.change { $0.source = .english; $0.target = .simplifiedChinese }
            let cache = TranslationCache()
            let first = try await CardTranslation.quick("Tea\nCake", store: store, cache: cache) { request in
                let result = try await LocalWork(request.text, blocks: nil).run(batch: { _, accept in
                    accept(0, "茶")
                }, single: { _ in throw URLError(.timedOut) })
                return .init(text: result.output.text, preparationSeconds: 0, translationSeconds: 1,
                             blocks: result.output.blocks, warning: result.output.warning)
            }
            let stats = await cache.statistics()
            XCTAssertEqual(stats.count, 0)
            XCTAssertTrue(first.hasMissingRows)
            XCTAssertFalse(store.history.contains { $0.id == first.id })
            let pair = ReaderLanguagePair(first, settings: store.settings)
            let work = ReaderRetranslation(previous: first, pair: pair, image: nil)
            guard case .system(let request) = try await work.run(store: store) else { return XCTFail() }
            let reply = try await LocalWork(request.text, blocks: request.readingBlocks).run(previous: request.previous,
                batch: { rows, accept in
                    XCTAssertEqual(rows.map(\.text), ["Cake"])
                    accept(rows[0].index, "蛋糕")
                }, single: { _ in XCTFail(); return "" })
            XCTAssertEqual(reply.output.text, "茶\n蛋糕")
            try store.change { $0.cacheTranslations = false }
            for _ in 0..<2 {
                let uncached = try await CardTranslation.quick("Tea", store: store, cache: cache) { _ in
                    .init(text: "茶", preparationSeconds: 0, translationSeconds: 1)
                }
                XCTAssertFalse(uncached.usedCache == true)
            }
            let end = await cache.statistics()
            XCTAssertEqual(end.count, 0)
        }
    }

    func testImageAndReaderRetryPreserveSuspectAmountOCRAndHistory() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let http = URLSession(configuration: config)
        defer { http.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let text = "Import contacts.csv\n\nTotal 3,98017"
        let png = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 240)).pngData { _ in
            (text as NSString).draw(at: CGPoint(x: 24, y: 24), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
        }
        let price = OCRTextBox(x: 0.1, y: 0.4, width: 0.6, height: 0.08)
        let other = OCRTextBox(x: 0.1, y: 0.2, width: 0.3, height: 0.04)
        let source = [ReadingBlock(id: 1, text: "Import contacts.csv"), .init(id: 2, text: "Total 3,98017", sourceBox: price)]
        let items = [price, other].enumerated().map { OCRReviewItem(id: $0.offset, text: "3,98017", box: $0.element,
                                                                  reasons: ["金额或货币符号"], alternatives: []) }
        for image in [true, false] {
            let name = UUID().uuidString, dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name)), fixture = KeychainStore(service: name)
            let old = SpeedLog.defaults
            SpeedLog.defaults = defaults
            func reopen() -> SettingsStore { SettingsStore(defaults: defaults, directory: dir, keychain: fixture) }
            let store = reopen()
            var settings = AppSettings()
            settings.provider = .custom; settings.mode = .professional; settings.aiLayout = .detailed
            settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
            settings.source = .english; settings.target = .simplifiedChinese; settings.smartTarget = false
            settings.imageEngine = .ai; settings.visualProofread = false; settings.saveRecentResult = true
            defer {
                SpeedLog.defaults = old
                defaults.removePersistentDomain(forName: name)
                try? fixture.write("", account: settings.activeID)
                try? FileManager.default.removeItem(at: dir)
            }
            try store.save(settings, keys: [settings.activeID: "fixture"])
            let ocr = OCRCache(), cache = TranslationCache()
            let key = try OCRCache.key(data: png, source: settings.source,
                customWords: TextPreparation.recognitionWords(glossary: settings.glossary),
                cleanScreenText: settings.cleanScreenText, mode: .professional, direction: .automatic, enabled: settings.enabledLanguages)
            let input = OCRResult(text: text, languages: "英语", lowConfidence: true, rawText: "raw", blocks: source, reviewItems: items)
            await ocr.insert(input, for: key, generation: await ocr.generationToken())
            StubURLProtocol.registry.set { request in
                XCTAssertEqual(request.url?.host, "mock.test")
                let reply = #"{"blocks":[{"id":1,"text":"导入"},{"id":2,"text":"合计 3,98017"}]}"#
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": reply], "finish_reason": "stop"]]]))
            }
            let model = ImageModuleModel(store: store, pipeline: TranslationPipeline(client: APIClient(session: http),
                                                                                    cache: cache, ocrCache: ocr))
            model.open(png)
            defer { model.cancel() }
            for _ in 0..<100 where model.busy && model.systemRequest == nil { try await Task.sleep(for: .milliseconds(50)) }
            let first = try XCTUnwrap(model.result, model.error ?? model.notice ?? "")
            XCTAssertEqual(first.blocks?.map(\.untranslated), [true, nil])
            XCTAssertEqual(first.blocks?.map(\.checkAmount), [nil, true])
            XCTAssertTrue(first.warning?.contains(TranslationResult.amountWarning) == true)
            XCTAssertTrue(reopen().history.isEmpty)
            let retry: @MainActor (SystemTranslationRequest) async throws -> SystemTranslationOutput = { request in
                XCTAssertEqual(request.previous, first.blocks)
                let work = LocalWork(request.text, blocks: request.readingBlocks)
                let answer = try await work.run(previous: request.previous, batch: { rows, accept in
                    XCTAssertEqual(rows.map(\.text), ["Import ⟦F1⟧"])
                    for row in rows { accept(row.index, "导入 ⟦F1⟧") }
                }, single: { _ in XCTFail(); return "" })
                return .init(text: answer.output.text, preparationSeconds: 0, translationSeconds: 1,
                             blocks: answer.output.blocks, warning: answer.output.warning)
            }
            let value: TranslationResult
            if image {
                model.retryMissing()
                let request = try XCTUnwrap(model.systemRequest)
                model.completeSystem(request.id, outcome: .success(try await retry(request)))
                value = try XCTUnwrap(model.result)
            } else {
                let session = ReaderSession.begin(first, image: nil, store: store, resultCard: true)
                defer { session.close() }
                if #available(iOS 26, *) {
                    await session.select("retry", cache: cache, execute: retry)
                } else {
                    let work = ReaderRetranslation(previous: first, pair: session.pair, image: nil)
                    guard case .system(let request) = try await work.run(store: store, cache: cache) else { return XCTFail() }
                    try session.commit(first, work.completed(request, output: try await retry(request)))
                }
                XCTAssertNil(session.message)
                value = session.result
            }
            let history = reopen()
            XCTAssertEqual(history.history.count, 1)
            for result in [value, try XCTUnwrap(history.recentResult)] {
                XCTAssertFalse(result.incomplete)
                XCTAssertEqual(result.translated, "导入 contacts.csv\n\n合计 3,98017")
                XCTAssertEqual(result.blocks?.map(\.checkAmount), [nil, true])
                XCTAssertEqual(result.blocks?.map(\.checkNumbers), [nil, nil])
                XCTAssertEqual(result.cardNotices.inline, TranslationResult.amountWarning)
                XCTAssertEqual(result.cardNotices.more, TranslationResult.lowConfidenceNote)
                XCTAssertEqual(result.rawOCR, "raw")
                XCTAssertEqual(result.uncertainOCR, true)
                let layout = CardReadingLayout(result)
                XCTAssertTrue(layout.canCompare)
                let rows = layout.screen?.pieces.map(\.block) ?? layout.rows.flatMap(\.blocks)
                XCTAssertEqual(rows.map(\.checkAmount), [nil, true])
                for paired in [true, false] {
                    settings.reader.showOriginal = paired
                    for inPlace in [true, false] {
                        let html = String(decoding: TranslationDocument.html(result, settings: settings, inPlace: inPlace), as: UTF8.self)
                        XCTAssertEqual(html.components(separatedBy: "请核对本行金额").count, 2)
                        XCTAssertTrue(html.contains(TranslationResult.amountWarning))
                        XCTAssertTrue(html.contains("合计 3,98017"))
                        XCTAssertFalse(html.contains("未译"))
                    }
                }
            }
        }
    }

    func testImageAndReaderRetainNumberWarningThroughRetryHistoryAndCorrection() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let http = URLSession(configuration: config)
        defer { http.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let text = "import contacts.csv\n\nTotal $20"
        let source = [ReadingBlock(id: 1, text: "import contacts.csv"), .init(id: 2, text: "Total $20")]
        let warning = "第 2 段的数字和原文不完全一样，请核对。"
        let png = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 240)).pngData { _ in
            (text as NSString).draw(at: CGPoint(x: 24, y: 24), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
        }
        for fromImage in [true, false] {
            let name = UUID().uuidString, dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name)), fixture = KeychainStore(service: name)
            let old = SpeedLog.defaults
            SpeedLog.defaults = defaults
            func reopen() -> SettingsStore { SettingsStore(defaults: defaults, directory: dir, keychain: fixture) }
            let store = reopen()
            var settings = AppSettings()
            settings.provider = .custom; settings.mode = .professional; settings.aiLayout = .detailed
            settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
            settings.source = .english; settings.target = .simplifiedChinese; settings.smartTarget = false
            settings.imageEngine = .ai; settings.visualProofread = false
            settings.saveRecentResult = true; settings.cacheTranslations = true
            defer {
                SpeedLog.defaults = old
                defaults.removePersistentDomain(forName: name)
                try? fixture.write("", account: settings.activeID)
                try? FileManager.default.removeItem(at: dir)
            }
            try store.save(settings, keys: [settings.activeID: "fixture"])
            let ocr = OCRCache(), cache = TranslationCache()
            let identity = try OCRCache.key(data: png, source: settings.source,
                customWords: TextPreparation.recognitionWords(glossary: settings.glossary),
                cleanScreenText: settings.cleanScreenText, mode: .professional, direction: .automatic, enabled: settings.enabledLanguages)
            await ocr.insert(OCRResult(text: text, languages: "英语", lowConfidence: false, rawText: text, blocks: source),
                             for: identity, generation: await ocr.generationToken())
            let calls = RequestCounter()
            StubURLProtocol.registry.set { request in
                calls.increment()
                XCTAssertEqual(request.url?.host, "mock.test")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
                let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
                let input = try XCTUnwrap(messages.last?["content"])
                let sent = try JSONDecoder().decode(ProfessionalLayout.Document.self, from: Data(input.utf8))
                XCTAssertEqual(sent.blocks.map(\.text), ["import ⟦F1⟧", "Total $20"])
                let reply = #"{"blocks":[{"id":1,"text":"导入"},{"id":2,"text":"合计 $30"}]}"#
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": reply], "finish_reason": "stop"]]]))
            }
            let model = ImageModuleModel(store: store, pipeline: TranslationPipeline(client: APIClient(session: http),
                                                                                     cache: cache, ocrCache: ocr))
            model.open(png)
            defer { model.cancel() }
            for _ in 0..<100 where model.busy && model.systemRequest == nil { try await Task.sleep(for: .milliseconds(50)) }
            let first = try XCTUnwrap(model.result, model.error ?? model.notice ?? "No professional result")
            XCTAssertEqual(calls.value, 1)
            XCTAssertEqual(first.mode, .professional)
            XCTAssertEqual(first.blocks?.map(\.untranslated), [true, nil])
            XCTAssertEqual(first.blocks?.map(\.checkNumbers), [nil, true])
            XCTAssertTrue(first.cardNotices.inline?.contains(warning) == true)
            XCTAssertTrue(reopen().history.isEmpty)
            var batches = [[String]]()
            let retry: @MainActor (SystemTranslationRequest) async throws -> SystemTranslationOutput = { request in
                XCTAssertEqual(request.previous, first.blocks)
                let work = LocalWork(request.text, blocks: request.readingBlocks)
                let result = try await work.run(previous: request.previous, batch: { rows, accept in
                    batches.append(rows.map(\.text))
                    for row in rows { accept(row.index, "导入 ⟦F1⟧") }
                }, single: { _ in XCTFail(); return "" })
                return .init(text: result.output.text, preparationSeconds: 0, translationSeconds: 1,
                             blocks: result.output.blocks, warning: result.output.warning)
            }
            let value: TranslationResult
            if fromImage {
                model.retryMissing()
                let request = try XCTUnwrap(model.systemRequest)
                let output = try await retry(request)
                model.completeSystem(request.id, outcome: .success(output))
                value = try XCTUnwrap(model.result)
            } else {
                let reader = ReaderSession.begin(first, image: nil, store: store, resultCard: true)
                defer { reader.close() }
                XCTAssertTrue(reader.canRetry)
                if #available(iOS 26, *) {
                    await reader.select("retry", cache: cache, execute: retry)
                } else {
                    let work = ReaderRetranslation(previous: first, pair: reader.pair, image: nil)
                    guard case .system(let request) = try await work.run(store: store, cache: cache) else { return XCTFail() }
                    try reader.commit(first, work.completed(request, output: try await retry(request)))
                }
                XCTAssertNil(reader.message)
                XCTAssertFalse(reader.canRetry)
                value = reader.result
            }
            XCTAssertEqual(batches, [["import ⟦F1⟧"]])
            XCTAssertEqual(value.translated, "导入 contacts.csv\n\n合计 $30")
            XCTAssertFalse(value.incomplete)
            XCTAssertEqual(value.cardNotices.inline, warning)
            let history = reopen()
            XCTAssertEqual(history.history.count, 1)
            let saved = try XCTUnwrap(history.recentResult)
            XCTAssertEqual(saved.blocks?.map(\.checkNumbers), [nil, true])
            XCTAssertEqual(saved.cardNotices.inline, warning)
            XCTAssertEqual(saved.translated, value.translated)
            var fixed = try XCTUnwrap(saved.blocks?.last)
            XCTAssertThrowsError(try TranslationReview.replacing(in: saved, blockID: 2, with: fixed))
            fixed.text = "合计 $20"
            let updated = try TranslationReview.replacing(in: saved, blockID: 2, with: fixed)
            _ = try history.commitRevision(updated, replacing: saved)
            let reopened = try XCTUnwrap(reopen().recentResult)
            XCTAssertEqual(reopened.id, saved.id)
            XCTAssertEqual(reopened.blocks?.last?.text, "合计 $20")
            XCTAssertNil(reopened.blocks?.last?.checkNumbers)
            XCTAssertNil(reopened.cardNotices.inline)
        }
    }

    @available(iOS 26, *)
    func testNumberWarningSurvivesSystemCardCacheWithoutOldNotices() async throws {
        try await isolated { store in
            try store.change {
                $0.source = .english; $0.target = .simplifiedChinese; $0.smartTarget = false
                $0.saveRecentResult = false; $0.cacheTranslations = true
            }
            let cache = TranslationCache(), source = [ReadingBlock(id: 1, text: "Total $20")]
            let result = [ReadingBlock(id: 1, text: "合计 $30", original: "Total $20", checkNumbers: true)]
            let warning = "第 1 段的数字和原文不完全一样，请核对。"
            var calls = 0
            for note in ["首次", "再次"] {
                let value = try await CardTranslation.quick("Total $20", imageBlocks: source, store: store, screenshotStart: Date(),
                                                            note: note, cache: cache) { _ in
                    calls += 1
                    return .init(text: "合计 $30", preparationSeconds: 0, translationSeconds: 1, blocks: result, warning: warning)
                }
                XCTAssertEqual(value.usedCache, note == "再次")
                XCTAssertEqual(value.cardNotices.inline, note + "\n" + warning)
            }
            XCTAssertEqual(calls, 1)
        }
    }

    func testReaderRetriesFailedAIFileRowsAndOnlyRecordsCompleteResult() async throws {
        for mode in [TranslationMode.professional, .quick] {
            try await isolated { store in
                try store.change { $0.source = .english; $0.target = .simplifiedChinese; $0.saveRecentResult = true }
                let cache = TranslationCache()
                let row = "import a-7.csv\treturn b.msg\t$20"
                let source = [ReadingBlock(id: 1, text: row, kind: .tableRow), ReadingBlock(id: 2, text: "return policy")]
                let bad = "导入 ⟦F1⟧\t退回\t$20"
                let layout = ProfessionalLayout(row, readingBlocks: source)
                let blocks: [ReadingBlock]
                if mode == .professional {
                    let doc = ProfessionalLayout.Document(blocks: [.init(id: 1, text: bad), .init(id: 2, text: "退货政策")])
                    let json = String(decoding: try JSONEncoder().encode(doc), as: UTF8.self)
                    blocks = try layout.restoreBlocks(json, strictNumbers: false, filenames: layout.filenames)
                } else {
                    let reply = NumberedLines(source).restoreBlocks("[1] \(bad)\n[2] 退货政策", filenames: layout.filenames)
                    blocks = NumberedLines.completed(try XCTUnwrap(reply))
                }
                let first = TranslationResult(original: row + "\n\nreturn policy", translated: row + "\n\n退货政策",
                    sourceLanguages: "英语", target: "中文", engine: "AI", elapsed: 1, imageMode: .text,
                    mode: mode, blocks: blocks, module: .image, sourceChoice: .english, targetChoice: .simplifiedChinese)
                XCTAssertTrue(first.hasMissingRows)
                XCTAssertNil(first.blocks?.first?.untranslatedCells)
                try store.record(first)
                XCTAssertTrue(store.history.isEmpty)
                let session = ReaderSession.begin(first, image: nil, store: store, resultCard: true)
                defer { session.close() }
                var batches = [[String]](), singles = [String]()
                for success in [false, true] {
                    XCTAssertTrue(session.canRetry)
                    let prior = session.result
                    let execute: @MainActor (SystemTranslationRequest) async throws -> SystemTranslationOutput = { input in
                        XCTAssertEqual(input.settings.translationService, .system)
                        XCTAssertEqual(input.previous, prior.blocks)
                        XCTAssertEqual(input.readingBlocks?.map(\.text), [row, "return policy"])
                        let work = LocalWork(input.text, blocks: input.readingBlocks)
                        let answer = try await work.run(previous: input.previous, batch: { rows, accept in
                            batches.append(rows.map(\.text))
                            for item in rows {
                                if item.index == 0 { accept(item.index, "导入 ⟦F1⟧") }
                                else if success { accept(item.index, "退回 ⟦F2⟧") }
                            }
                        }, single: { item in singles.append(item.text); return "退回" })
                        XCTAssertEqual(answer.failures, success ? 0 : 1)
                        return .init(text: answer.output.text, preparationSeconds: 0, translationSeconds: 1,
                                     blocks: answer.output.blocks, warning: answer.output.warning)
                    }
                    if #available(iOS 26, *) {
                        await session.select("retry", cache: cache, execute: execute)
                    } else {
                        let work = ReaderRetranslation(previous: prior, pair: session.pair, image: nil)
                        guard case .system(let input) = try await work.run(store: store, cache: cache) else { return XCTFail() }
                        let output = try await execute(input)
                        try session.commit(prior, work.completed(input, output: output))
                    }
                    XCTAssertNil(session.message)
                    XCTAssertEqual(session.result.incomplete, !success)
                    if !success {
                        XCTAssertEqual(session.result.blocks?.first?.untranslatedCells, [1])
                        XCTAssertTrue(session.result.warning?.contains("未译") == true)
                        XCTAssertTrue(store.history.isEmpty)
                        let stats = await cache.statistics()
                        XCTAssertEqual(stats.count, 0)
                    }
                }
                XCTAssertEqual(batches, [["import ⟦F1⟧", "return ⟦F2⟧"], ["return ⟦F2⟧"]])
                XCTAssertEqual(singles, ["return ⟦F2⟧"])
                XCTAssertEqual(session.result.translated, "导入 a-7.csv\t退回 b.msg\t$20\n\n退货政策")
                XCTAssertFalse(session.canRetry)
                store.refreshRecent()
                XCTAssertEqual(store.history.map(\.id), [first.id])
                XCTAssertEqual(store.history.first?.translated, session.result.translated)
            }
        }
    }

    func testMissingInnerMenuActionsStayRetryableInAllReplyFormats() async throws {
        let samples: [(String, String, String, String, SourceLanguage, TargetLanguage)] = [
            ("Tap “Open a.pdf and print report.pdf”", "Tap “Open ⟦F1⟧ and print ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“打开 ⟦F1⟧ 和 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and print report.pdf”", "Tap “Open ⟦F1⟧ and print ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“⟦F1⟧ 和打印 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and Print Report.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“打开 ⟦F1⟧ 和 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and Print Report.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“⟦F1⟧ 和打印 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and PRINT My Report.pdf”", "Tap “Open ⟦F1⟧ and PRINT ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“打开 ⟦F1⟧ 和 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and PRINT My Report.pdf”", "Tap “Open ⟦F1⟧ and PRINT ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“⟦F1⟧ 和打印 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and Print Guide to Paris.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“打开 ⟦F1⟧ 和 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and Print Guide to Paris.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“⟦F1⟧ 和打印 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf in Preview, then print it”", "Tap “Open ⟦F1⟧ in Preview, then print it”",
             "点按“使用系统预览，打开 ⟦F1⟧，然后打印”", "点按“使用系统预览，打开 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf in Preview, then print it”", "Tap “Open ⟦F1⟧ in Preview, then print it”",
             "点按“使用系统预览，打开 ⟦F1⟧，然后打印”", "点按“使用系统预览，打印 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf in Preview, then print it”", "Tap “Open ⟦F1⟧ in Preview, then print it”",
             "点按“使用系统预览打开 ⟦F1⟧，再打印”", "点按“使用系统预览打开 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf in Preview, then print it”", "Tap “Open ⟦F1⟧ in Preview, then print it”",
             "点按“使用系统预览打开 ⟦F1⟧，再打印”", "点按“使用系统预览打印 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf in Preview, then print it”", "Tap “Open ⟦F1⟧ in Preview, then print it”",
             "点按“打开 ⟦F1⟧ 并打印，使用系统预览”", "点按“打开 ⟦F1⟧，使用系统预览”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf in Preview, then print it”", "Tap “Open ⟦F1⟧ in Preview, then print it”",
             "点按“打开 ⟦F1⟧ 并打印，使用系统预览”", "点按“打印 ⟦F1⟧，使用系统预览”", .english, .simplifiedChinese),
            ("「report.pdfを開いて印刷」をタップ", "「⟦F1⟧を開いて印刷」をタップ",
             "Tap “Open ⟦F1⟧ and print”", "Tap “Open ⟦F1⟧”", .japanese, .english),
            ("「report.pdfを開いて印刷」をタップ", "「⟦F1⟧を開いて印刷」をタップ",
             "Tap “Open ⟦F1⟧ and print”", "Tap “Print ⟦F1⟧”", .japanese, .english),
            ("Tap “Open report.pdf and print”", "Tap “Open ⟦F1⟧ and print”",
             "「⟦F1⟧を開いて印刷」をタップ", "「⟦F1⟧を開く」をタップ", .english, .japanese),
            ("Tap “Open report.pdf and print”", "Tap “Open ⟦F1⟧ and print”",
             "「⟦F1⟧を開いて印刷」をタップ", "「⟦F1⟧を印刷」をタップ", .english, .japanese),
            ("「report.pdfを開いて印刷」をタップ", "「⟦F1⟧を開いて印刷」をタップ",
             "点按“打开 ⟦F1⟧ 并打印”", "点按“打开 ⟦F1⟧”", .japanese, .simplifiedChinese),
            ("「report.pdfを開いて印刷」をタップ", "「⟦F1⟧を開いて印刷」をタップ",
             "点按“打开 ⟦F1⟧ 并打印”", "点按“打印 ⟦F1⟧”", .japanese, .simplifiedChinese),
            ("点按“打开 report.pdf 并打印”", "点按“打开 ⟦F1⟧ 并打印”",
             "「⟦F1⟧を開いて印刷」をタップ", "「⟦F1⟧を開く」をタップ", .chinese, .japanese),
            ("点按“打开 report.pdf 并打印”", "点按“打开 ⟦F1⟧ 并打印”",
             "「⟦F1⟧を開いて印刷」をタップ", "「⟦F1⟧を印刷」をタップ", .chinese, .japanese),
            ("「report.pdfを保存して開く」をタップ", "「⟦F1⟧を保存して開く」をタップ",
             "Tap “Save and open ⟦F1⟧”", "Tap “Save ⟦F1⟧”", .japanese, .english),
            ("「report.pdfを保存して開く」をタップ", "「⟦F1⟧を保存して開く」をタップ",
             "Tap “Save and open ⟦F1⟧”", "Tap “Open ⟦F1⟧”", .japanese, .english),
            ("Tap “Save and open report.pdf”", "Tap “Save and open ⟦F1⟧”",
             "「⟦F1⟧を保存して開く」をタップ", "「⟦F1⟧を保存」をタップ", .english, .japanese),
            ("Tap “Save and open report.pdf”", "Tap “Save and open ⟦F1⟧”",
             "「⟦F1⟧を保存して開く」をタップ", "「⟦F1⟧を開く」をタップ", .english, .japanese),
            ("「report.pdfを保存して開く」をタップ", "「⟦F1⟧を保存して開く」をタップ",
             "点按“保存并打开 ⟦F1⟧”", "点按“保存 ⟦F1⟧”", .japanese, .simplifiedChinese),
            ("「report.pdfを保存して開く」をタップ", "「⟦F1⟧を保存して開く」をタップ",
             "点按“保存并打开 ⟦F1⟧”", "点按“打开 ⟦F1⟧”", .japanese, .simplifiedChinese),
            ("点按“保存并打开 report.pdf”", "点按“保存并打开 ⟦F1⟧”",
             "「⟦F1⟧を保存して開く」をタップ", "「⟦F1⟧を保存」をタップ", .chinese, .japanese),
            ("点按“保存并打开 report.pdf”", "点按“保存并打开 ⟦F1⟧”",
             "「⟦F1⟧を保存して開く」をタップ", "「⟦F1⟧を開く」をタップ", .chinese, .japanese),
            ("「report.pdfをダウンロードして開く」をタップ", "「⟦F1⟧をダウンロードして開く」をタップ",
             "Tap “Download and open ⟦F1⟧”", "Tap “Download ⟦F1⟧”", .japanese, .english),
            ("「report.pdfをダウンロードして開く」をタップ", "「⟦F1⟧をダウンロードして開く」をタップ",
             "Tap “Download and open ⟦F1⟧”", "Tap “Open ⟦F1⟧”", .japanese, .english),
            ("Tap “Download and open report.pdf”", "Tap “Download and open ⟦F1⟧”",
             "「⟦F1⟧をダウンロードして開く」をタップ", "「⟦F1⟧をダウンロード」をタップ", .english, .japanese),
            ("Tap “Download and open report.pdf”", "Tap “Download and open ⟦F1⟧”",
             "「⟦F1⟧をダウンロードして開く」をタップ", "「⟦F1⟧を開く」をタップ", .english, .japanese),
            ("「report.pdfをダウンロードして開く」をタップ", "「⟦F1⟧をダウンロードして開く」をタップ",
             "点按“下载并打开 ⟦F1⟧”", "点按“下载 ⟦F1⟧”", .japanese, .simplifiedChinese),
            ("「report.pdfをダウンロードして開く」をタップ", "「⟦F1⟧をダウンロードして開く」をタップ",
             "点按“下载并打开 ⟦F1⟧”", "点按“打开 ⟦F1⟧”", .japanese, .simplifiedChinese),
            ("点按“下载并打开 report.pdf”", "点按“下载并打开 ⟦F1⟧”",
             "「⟦F1⟧をダウンロードして開く」をタップ", "「⟦F1⟧をダウンロード」をタップ", .chinese, .japanese),
            ("点按“下载并打开 report.pdf”", "点按“下载并打开 ⟦F1⟧”",
             "「⟦F1⟧をダウンロードして開く」をタップ", "「⟦F1⟧を開く」をタップ", .chinese, .japanese),
            ("Tap “Open report.pdf and print”", "Tap “Open ⟦F1⟧ and print”",
             "点按“打开 ⟦F1⟧ 并打印”", "点按“打开 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf and print”", "Tap “Open ⟦F1⟧ and print”",
             "点按“打开 ⟦F1⟧ 并打印”", "点按“打印 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf in Preview, then print it”", "Tap “Open ⟦F1⟧ in Preview, then print it”",
             "点按“在预览中打开 ⟦F1⟧，然后打印”", "点按“在预览中打开 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf in Preview, then print it”", "Tap “Open ⟦F1⟧ in Preview, then print it”",
             "点按“在预览中打开 ⟦F1⟧，然后打印”", "点按“在预览中打印 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf with Acrobat and print it”", "Tap “Open ⟦F1⟧ with Acrobat and print it”",
             "点按“用 Acrobat 打开 ⟦F1⟧ 并打印”", "点按“用 Acrobat 打开 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open report.pdf with Acrobat and print it”", "Tap “Open ⟦F1⟧ with Acrobat and print it”",
             "点按“用 Acrobat 打开 ⟦F1⟧ 并打印”", "点按“用 Acrobat 打印 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf in Preview, then print b.pdf”", "Tap “Open ⟦F1⟧ in Preview, then print ⟦F2⟧”",
             "点按“用预览打开 ⟦F1⟧，再打印 ⟦F2⟧”", "点按“在预览中打开 ⟦F1⟧ 和 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf in Preview, then print b.pdf”", "Tap “Open ⟦F1⟧ in Preview, then print ⟦F2⟧”",
             "点按“用预览打开 ⟦F1⟧，再打印 ⟦F2⟧”", "点按“⟦F1⟧ 和打印 ⟦F2⟧”", .english, .simplifiedChinese),
            ("Tap “Download and open report.pdf”", "Tap “Download and open ⟦F1⟧”",
             "点按“把 ⟦F1⟧ 下载后打开”", "点按“把 ⟦F1⟧ 打开”", .english, .simplifiedChinese),
            ("Tap “Download and open report.pdf”", "Tap “Download and open ⟦F1⟧”",
             "点按“将 ⟦F1⟧ 下载并打开”", "点按“将 ⟦F1⟧ 下载”", .english, .simplifiedChinese),
            ("Tap “Download and open report.pdf”", "Tap “Download and open ⟦F1⟧”",
             "点按“请将 ⟦F1⟧ 下载后打开”", "点按“请将 ⟦F1⟧ 打开”", .english, .simplifiedChinese),
            ("Tap “Open and print report.pdf”", "Tap “Open and print ⟦F1⟧”",
             "点按“把 ⟦F1⟧ 打开并打印”", "点按“把 ⟦F1⟧ 打开”", .english, .simplifiedChinese),
            ("Tap “Open and print report.pdf”", "Tap “Open and print ⟦F1⟧”",
             "点按“将 ⟦F1⟧ 打开后打印”", "点按“将 ⟦F1⟧ 打印”", .english, .simplifiedChinese),
            ("Tap “Open and print report.pdf”", "Tap “Open and print ⟦F1⟧”",
             "點按“請將 ⟦F1⟧ 打開並列印”", "點按“請將 ⟦F1⟧ 列印”", .english, .traditionalChinese),
            ("「contacts.csv をインポート」を選択してください。", "「⟦F1⟧ をインポート」を選択してください。",
             "请选择“导入 ⟦F1⟧”。", "请选择“⟦F1⟧”。", .japanese, .simplifiedChinese),
            ("Tap “Open report.pdf in Preview”", "Tap “Open ⟦F1⟧ in Preview”",
             "点按“用预览打开 ⟦F1⟧”", "点按“⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Download and open report.pdf”", "Tap “Download and open ⟦F1⟧”",
             "点按“下载 ⟦F1⟧ 后打开”", "点按“下载 ⟦F1⟧”", .english, .simplifiedChinese),
            ("Tap “Open and print report.pdf”", "Tap “Open and print ⟦F1⟧”",
             "点按“打开 ⟦F1⟧ 并打印”", "点按“⟦F1⟧ 并打印”", .english, .simplifiedChinese),
            ("Tap “Download a.pdf and print b.pdf”", "Tap “Download ⟦F1⟧ and print ⟦F2⟧”",
             "点按“下载 ⟦F1⟧，⟦F2⟧ 再打印”", "点按“⟦F1⟧ 和打印 ⟦F2⟧”", .english, .simplifiedChinese),
            (#"Select "Import contacts.csv" to continue."#, #"Select "Import ⟦F1⟧" to continue."#,
             "选择“导入 ⟦F1⟧”以继续。", "选择“⟦F1⟧”以继续。", .english, .simplifiedChinese),
            ("点击“打开报告.pdf”继续。", "点击“打开⟦F1⟧”继续。",
             "Click “Open ⟦F1⟧” to continue.", "Click “⟦F1⟧” to continue.", .chinese, .english),
            ("Tap “Import a.csv and export b.pdf”", "Tap “Import ⟦F1⟧ and export ⟦F2⟧”",
             "点按“导入 ⟦F1⟧ 和导出 ⟦F2⟧”", "点按“导入 ⟦F1⟧ 和 ⟦F2⟧”", .english, .simplifiedChinese)
        ]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let http = URLSession(configuration: config)
        defer { http.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        for (source, input, complete, missing, from, to) in samples {
            let blocks = [ReadingBlock(id: 1, text: source, sourceBox: .init(x: 0.1, y: 0.7, width: 0.8, height: 0.05))]
            for reply in [complete, missing, input.contains("⟦F2⟧") ? "⟦F1⟧ ⟦F2⟧" : "⟦F1⟧"] {
                let ok = reply == complete
                for route in ["system", "numbered", "plain", "professional"] {
                    try await isolated { store in
                        try store.change { $0.source = from; $0.target = to; $0.saveRecentResult = true }
                        let cache = TranslationCache()
                        let value: TranslationResult
                        if route == "system" {
                            let answer = try await LocalWork(source, blocks: blocks).run(batch: { requests, accept in
                                XCTAssertEqual(requests.map(\.text), [input])
                                for request in requests { accept(request.index, reply) }
                            }, single: { request in XCTAssertEqual(request.text, input); return reply })
                            XCTAssertEqual(answer.retries, ok ? 0 : 1)
                            XCTAssertEqual(answer.failures, ok ? 0 : 1)
                            await cache.insert(answer.output, for: "menu")
                            value = TranslationResult(original: source, translated: answer.output.text, sourceLanguages: from.title,
                                target: to.title, engine: "系统翻译", elapsed: 1, warning: answer.output.warning, imageMode: .text,
                                mode: .quick, blocks: answer.output.blocks, module: .image, sourceChoice: from, targetChoice: to)
                        } else {
                            var settings = store.settings
                            settings.provider = .custom; settings.mode = route == "professional" ? .professional : .quick
                            settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
                            settings.cacheTranslations = true
                            let count = RequestCounter()
                            StubURLProtocol.registry.set { request in
                                count.increment()
                                XCTAssertEqual(request.url?.host, "mock.test")
                                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
                                let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
                                let content = try XCTUnwrap(messages.last?["content"])
                                let response: String
                                if route == "professional" {
                                    let doc = try JSONDecoder().decode(ProfessionalLayout.Document.self, from: Data(content.utf8))
                                    XCTAssertEqual(doc.blocks.map(\.text), [input])
                                    let output = ProfessionalLayout.Document(blocks: [.init(id: 1, text: reply)])
                                    response = String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
                                } else {
                                    XCTAssertEqual(content, "[1] " + input)
                                    response = route == "numbered" ? "[1] " + reply : reply
                                }
                                return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": response], "finish_reason": "stop"]]]))
                            }
                            let pipeline = TranslationPipeline(client: APIClient(session: http), cache: cache)
                            value = try await pipeline.text(source, settings: settings, key: "fixture", fromImageText: true, readingBlocks: blocks)
                            XCTAssertEqual(count.value, 1)
                        }
                        let detail = "\(route): \(reply)"
                        XCTAssertEqual(value.hasMissingRows, !ok, detail)
                        XCTAssertEqual(value.cardNotices.inline != nil, !ok, detail)
                        XCTAssertEqual(value.blocks?.first?.sourceBox, blocks[0].sourceBox)
                        XCTAssertFalse(value.translated.contains("⟦"))
                        if !ok { XCTAssertEqual(value.readerCopy(original: false), "〔未译〕" + source, detail) }
                        let html = String(decoding: TranslationDocument.html(value), as: UTF8.self)
                        XCTAssertTrue(html.contains(TranslationDocument.escaped(source)), detail)
                        XCTAssertFalse(html.contains("⟦"), detail)
                        XCTAssertEqual(html.contains(#"class="reader-warning""#), !ok, detail)
                        let block = try XCTUnwrap(value.blocks?.first)
                        if to == .japanese {
                            try checkJapaneseMenuExport(html, text: block.text, detail: detail)
                        } else {
                            XCTAssertTrue(html.contains(TranslationDocument.escaped(block.text)), detail)
                        }
                        if ok {
                            let expected = ScreenFilenames(rows: [(1, source)]).expanded(complete)
                            XCTAssertEqual(block.text, expected, detail)
                            XCTAssertEqual(value.readerCopy(original: false), expected, detail)
                        } else {
                            XCTAssertEqual(block.untranslated, true, detail)
                            XCTAssertTrue(block.text.hasSuffix(source), detail)
                        }
                        try store.record(value)
                        store.refreshRecent()
                        XCTAssertEqual(store.history.count, ok ? 1 : 0, detail)
                        let entries = await cache.statistics()
                        XCTAssertEqual(entries.count, ok ? 1 : 0, detail)
                        let reader = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
                        defer { reader.close() }
                        XCTAssertEqual(reader.canRetry, !ok, detail)
                    }
                }
            }
        }
    }

    private func checkJapaneseMenuExport(_ html: String, text: String, detail: String) throws {
        // Even with readings hidden, the exported paragraph contains inline ruby.
        // Consume each exact annotation in order and verify the entire visible text.
        let main = try XCTUnwrap(html.range(of: "<main>"), detail)
        let start = try XCTUnwrap(html.range(of: "<p>", range: main.upperBound..<html.endIndex), detail)
        let end = try XCTUnwrap(html.range(of: "</p>", range: start.upperBound..<html.endIndex), detail)
        var paragraph = html[start.upperBound..<end.lowerBound]
        var visible = ""
        let source = text as NSString
        for note in JapaneseFurigana.annotations(for: text) {
            let base = TranslationDocument.escaped(source.substring(with: note.range))
            let reading = TranslationDocument.escaped(note.reading)
            let ruby = "<ruby>\(base)<rt aria-hidden=\"true\">\(reading)</rt></ruby>"
            let match = try XCTUnwrap(paragraph.range(of: ruby), detail)
            visible += paragraph[..<match.lowerBound] + base
            paragraph = paragraph[match.upperBound...]
        }
        XCTAssertEqual(visible + paragraph, TranslationDocument.escaped(text), detail)
    }

    func testUntaggedFileWithoutActionDoesNotEnterHistory() async throws {
        try await isolated { store in
            try store.change { $0.saveRecentResult = true }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubURLProtocol.self]
            let http = URLSession(configuration: config)
            defer { http.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
            let cache = TranslationCache()
            let pipeline = TranslationPipeline(client: APIClient(session: http), cache: cache)
            var settings = store.settings
            settings.provider = .custom; settings.mode = .quick; settings.source = .english; settings.target = .simplifiedChinese
            settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
            settings.cacheTranslations = true
            let original = "import contacts.csv"
            for response in ["[1] ⟦F1⟧", "⟦F1⟧", "导入 ⟦F1⟧"] {
                let calls = RequestCounter()
                StubURLProtocol.registry.set { _ in
                    calls.increment()
                    return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": response], "finish_reason": "stop"]]]))
                }
                let value = try await pipeline.text(original, settings: settings, key: "fixture", fromImageText: true,
                                                    readingBlocks: [.init(id: 1, text: original)])
                XCTAssertEqual(calls.value, 1)
                try store.record(value)
                store.refreshRecent()
                let good = response.hasPrefix("导入")
                XCTAssertEqual(value.hasMissingRows, !good)
                XCTAssertEqual(value.translated, good ? "导入 contacts.csv" : original)
                XCTAssertEqual(value.readerCopy(original: false), good ? "导入 contacts.csv" : "〔未译〕" + original)
                XCTAssertEqual(store.history.count, good ? 1 : 0)
                let stats = await cache.statistics()
                XCTAssertEqual(stats.count, good ? 1 : 0)
            }
        }
    }

    func testQuotedFileActionsThroughLocalAndBothAIProtocolsCopyAndExport() async throws {
        let cases: [(String, String, String, String, SourceLanguage, TargetLanguage)] = [
            ("点击“使用文本编辑器打开安装指南.txt”", "点击“使用文本编辑器打开⟦F1⟧”",
             "Click “Open ⟦F1⟧ with a text editor”", "Click “Open 安装指南.txt with a text editor”", .chinese, .english),
            ("点击“使用系统预览打开操作指南.pdf”", "点击“使用系统预览打开⟦F1⟧”",
             "Click “Open ⟦F1⟧ with System Preview”", "Click “Open 操作指南.pdf with System Preview”", .chinese, .english),
            ("Tap “Open Terms of Service.pdf”", "Tap “Open ⟦F1⟧”",
             "点按“打开 ⟦F1⟧”", "点按“打开 Terms of Service.pdf”", .english, .simplifiedChinese),
            ("Tap “Open Guide to Paris.pdf”", "Tap “Open ⟦F1⟧”",
             "点按“打开 ⟦F1⟧”", "点按“打开 Guide to Paris.pdf”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and print report.pdf”", "Tap “Open ⟦F1⟧ and print ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“打开 a.pdf 并打印 report.pdf”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and Print Report.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“打开 a.pdf 并打印 Report.pdf”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and PRINT My Report.pdf”", "Tap “Open ⟦F1⟧ and PRINT ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“打开 a.pdf 并打印 My Report.pdf”", .english, .simplifiedChinese),
            ("Tap “Open a.pdf and Print Guide to Paris.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧”",
             "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“打开 a.pdf 并打印 Guide to Paris.pdf”", .english, .simplifiedChinese),
            ("Tap “Merge a.pdf with Research and Development.pdf”", "Tap “Merge ⟦F1⟧ with ⟦F2⟧”",
             "点按“合并 ⟦F1⟧ 与 ⟦F2⟧”", "点按“合并 a.pdf 与 Research and Development.pdf”", .english, .simplifiedChinese),
            ("点击“使用文本编辑器打开报告.txt”", "点击“使用文本编辑器打开⟦F1⟧”",
             "Click “Open ⟦F1⟧ with a text editor”", "Click “Open 报告.txt with a text editor”", .chinese, .english),
            ("点击“下载并用图片查看器打开照片.jpg”", "点击“下载并用图片查看器打开⟦F1⟧”",
             "Click “Download and open ⟦F1⟧ with an image viewer”",
             "Click “Download and open 照片.jpg with an image viewer”", .chinese, .english),
            ("点击“使用系统预览打开报告.pdf”", "点击“使用系统预览打开⟦F1⟧”",
             "Click “Open ⟦F1⟧ with System Preview”", "Click “Open 报告.pdf with System Preview”", .chinese, .english),
            ("点击“使用解压缩工具解压备份文件.tar.gz”", "点击“使用解压缩工具解压⟦F1⟧”",
             "Click “Extract ⟦F1⟧ with the archive utility”",
             "Click “Extract 备份文件.tar.gz with the archive utility”", .chinese, .english),
            ("点击“下载并用浏览器打开报告.pdf”", "点击“下载并用浏览器打开⟦F1⟧”",
             "Click “Download and open ⟦F1⟧ in a browser”", "Click “Download and open 报告.pdf in a browser”", .chinese, .english),
            ("点击“下载后用系统默认程序打开报告.pdf”", "点击“下载后用系统默认程序打开⟦F1⟧”",
             "Click “Download ⟦F1⟧ then open with the default app”",
             "Click “Download 报告.pdf then open with the default app”", .chinese, .english),
            ("Tap “Download and open the file report.pdf”", "Tap “Download and open the file ⟦F1⟧”",
             "点按“下载并打开文件 ⟦F1⟧”", "点按“下载并打开文件 report.pdf”", .english, .simplifiedChinese),
            ("Tap “Open the file named Return Policy.pdf”", "Tap “Open the file named ⟦F1⟧”",
             "点按“打开名为 ⟦F1⟧ 的文件”", "点按“打开名为 Return Policy.pdf 的文件”", .english, .simplifiedChinese),
            ("import contacts.csv", "import ⟦F1⟧", "导入 ⟦F1⟧", "导入 contacts.csv", .english, .simplifiedChinese),
            ("Select “Import contacts.csv” to continue.", "Select “Import ⟦F1⟧” to continue.",
             "选择“导入 ⟦F1⟧”以继续。", "选择“导入 contacts.csv”以继续。", .english, .simplifiedChinese),
            ("点击“打开报告.pdf”继续。", "点击“打开⟦F1⟧”继续。",
             "Click “Open ⟦F1⟧” to continue.", "Click “Open 报告.pdf” to continue.", .chinese, .english),
            ("Tap “Download and open report.pdf”", "Tap “Download and open ⟦F1⟧”",
             "点按“下载并打开 ⟦F1⟧”", "点按“下载并打开 report.pdf”", .english, .simplifiedChinese),
            ("点击“打开并打印报告.pdf”", "点击“打开并打印⟦F1⟧”",
             "Click “Open and print ⟦F1⟧”", "Click “Open and print 报告.pdf”", .chinese, .english),
            ("点击“批量导入联系人.csv”继续。", "点击“批量导入⟦F1⟧”继续。",
             "Click “Batch import ⟦F1⟧” to continue.", "Click “Batch import 联系人.csv” to continue.", .chinese, .english),
            ("Select “Back up contacts.csv” to continue.", "Select “Back up ⟦F1⟧” to continue.",
             "选择“备份 ⟦F1⟧”以继续。", "选择“备份 contacts.csv”以继续。", .english, .simplifiedChinese),
            ("Open “Return Policy.pdf”", "Open “⟦F1⟧”", "打开“⟦F1⟧”", "打开“Return Policy.pdf”", .english, .simplifiedChinese),
            ("Open “Notes 1.EML”", "Open “⟦F1⟧”", "打开“⟦F1⟧”", "打开“Notes 1.EML”", .english, .simplifiedChinese)
        ]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let http = URLSession(configuration: config)
        defer { http.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let pipeline = TranslationPipeline(client: APIClient(session: http))
        try await isolated { store in
            let board = UIPasteboard.withUniqueName()
            defer { UIPasteboard.remove(withName: board.name) }
            for (original, input, reply, expected, from, to) in cases {
                let blocks = [ReadingBlock(id: 1, text: original, sourceBox: .init(x: 0.1, y: 0.7, width: 0.8, height: 0.05))]
                let local = try await LocalWork(original, blocks: blocks).run(batch: { rows, accept in
                    XCTAssertEqual(rows.map(\.text), [input])
                    for row in rows { accept(row.index, reply) }
                }, single: { _ in XCTFail(); return "" })
                XCTAssertEqual(local.successes, 1)
                var results = [TranslationResult(original: original, translated: local.output.text, sourceLanguages: from.title,
                    target: to.title, engine: "系统翻译", elapsed: 1, mode: .quick, blocks: local.output.blocks)]
                for mode in [TranslationMode.quick, .professional] {
                    var settings = store.settings
                    settings.provider = .custom; settings.mode = mode; settings.source = from; settings.target = to
                    settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
                    let calls = RequestCounter()
                    StubURLProtocol.registry.set { request in
                        calls.increment()
                        XCTAssertEqual(request.url?.host, "mock.test")
                        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
                        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
                        let content = try XCTUnwrap(messages.last?["content"])
                        let answer: String
                        if mode == .quick {
                            XCTAssertEqual(content, "[1] " + input)
                            answer = "[1] " + reply
                        } else {
                            let requestDoc = try JSONDecoder().decode(ProfessionalLayout.Document.self, from: Data(content.utf8))
                            XCTAssertEqual(requestDoc.blocks.map(\.text), [input])
                            let doc = ProfessionalLayout.Document(blocks: [.init(id: 1, text: reply)])
                            answer = String(decoding: try JSONEncoder().encode(doc), as: UTF8.self)
                        }
                        return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": answer], "finish_reason": "stop"]]]))
                    }
                    let result = try await pipeline.text(original, settings: settings, key: "fixture", fromImageText: true,
                                                        readingBlocks: blocks, forceRefresh: true)
                    XCTAssertEqual(calls.value, 1)
                    results.append(result)
                }
                for result in results {
                    XCTAssertFalse(result.incomplete)
                    XCTAssertEqual(result.translated, expected)
                    XCTAssertEqual(try XCTUnwrap(result.blocks).map { try XCTUnwrap($0.original) }, [original])
                    XCTAssertEqual(result.blocks?.map(\.text), [expected])
                    XCTAssertEqual(result.blocks?.first?.sourceBox, blocks[0].sourceBox)
                    XCTAssertTrue(CardReadingLayout(result).canCompare)
                    let html = String(decoding: TranslationDocument.html(result), as: UTF8.self)
                    XCTAssertTrue(html.contains(original))
                    XCTAssertTrue(html.contains(expected))
                    XCTAssertFalse(html.contains("⟦"))
                    let reader = ReaderSession.begin(result, image: nil, store: store, resultCard: true)
                    defer { reader.close() }
                    reader.writePasteboard = { text in board.string = text; return board.string == text }
                    await reader.select("more")
                    for (command, copy) in [("copy-original", original), ("copy-translated", expected)] {
                        await reader.select(command)
                        XCTAssertEqual(reader.copyFeedback?.succeeded, true)
                        XCTAssertEqual(board.string, copy)
                    }
                }
            }
        }
    }

    func testRecognitionTimeoutAndNoTextHaveNoPayload() async throws {
        try await isolated { _ in
            var trace = TranslationDiagnostic(route: .screenCard, module: .quick, source: .japanese, target: .simplifiedChinese)
            trace.failed(TranslationError.recognitionTimeout)
            XCTAssertEqual(trace.category, .recognitionTimeout)
            XCTAssertEqual(trace.sourceID, Locale.Language(identifier: "ja").minimalIdentifier)
            trace.failed(TranslationError.noText)
            XCTAssertEqual(trace.category, .noInput)
            trace.failed(TranslationError.httpDetail(429, "PRIVATE"))
            SpeedLog.diagnose(trace)
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(SpeedLog.diagnostics()), as: UTF8.self).contains("PRIVATE"))
        }
    }
}

extension StepOneIntegrationTests {
    func testFirstCompleteCardRecoveryRecordsAndCachesOnlyOnce() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            try store.change {
                $0.source = .english
                $0.target = .simplifiedChinese
                $0.saveRecentResult = true
                $0.cacheTranslations = true
            }
            for pack in [false, true] {
                let cache = TranslationCache()
                let first = try await CardTranslation.quick("Tea\nCake", store: store, cache: cache) { _ in
                    if pack { throw LocalIssue.pack(.english, .simplifiedChinese) }
                    return .init(text: "茶\n〔未译〕Cake", preparationSeconds: 0, translationSeconds: 1,
                                 blocks: [.init(id: 0, text: "茶", original: "Tea"),
                                          .init(id: 1, text: "〔未译〕Cake", original: "Cake", untranslated: true)])
                }
                XCTAssertTrue(first.incomplete)
                XCTAssertFalse(store.history.contains { $0.id == first.id })
                let session = ReaderSession.begin(first, image: nil, store: store, resultCard: true)
                defer { session.close() }
                let output = SystemTranslationOutput(text: "茶\n蛋糕", preparationSeconds: 0, translationSeconds: 1)
                if pack {
                    let work = ReaderRetranslation(previous: first, pair: session.pair, image: nil)
                    guard case .system(let input) = try await work.run(store: store, cache: cache) else { return XCTFail() }
                    XCTAssertTrue(input.preparePack)
                    try session.commit(first, work.completed(input, output: output))
                    await input.cacheCardRevision(session.result, in: cache)
                } else {
                    await session.select("retry", cache: cache, execute: { input in
                        XCTAssertEqual(input.previous, first.blocks)
                        return output
                    })
                }
                XCTAssertEqual(store.history.first, session.result)
                XCTAssertEqual(session.result.translated, output.text)
                try store.deleteResult(first.id)
                try session.commit(session.result, session.result)
                _ = try store.commitRevision(session.result, replacing: first)
                XCTAssertFalse(store.history.contains { $0.id == first.id })
                let hit = try await CardTranslation.quick(first.original, store: store, cache: cache) { _ in
                    XCTFail("Retry must populate the same cache key")
                    throw CancellationError()
                }
                XCTAssertEqual(hit.usedCache, true)
                XCTAssertEqual(hit.translated, output.text)
            }
        }
    }

    func testAIWithoutKeyFallsBackWithOneSuccessfulDiagnostic() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            try store.change { $0.lastModule = .ai; $0.source = .english; $0.target = .simplifiedChinese }
            let decision = CardTranslation.decision(store, textOnly: false)
            XCTAssertEqual(decision.module, .quick)
            XCTAssertNotNil(decision.note)
            _ = try await CardTranslation.quick("Tea", store: store, note: decision.note, cache: TranslationCache()) { _ in
                .init(text: "茶", preparationSeconds: 0, translationSeconds: 1)
            }
            XCTAssertEqual(SpeedLog.diagnostics().count, 1)
            XCTAssertNil(SpeedLog.diagnostics().first?.category)
        }
    }
}

extension StepOneIntegrationTests {
    func testEmptyLegacyShortcutCreatesRecoverableDocumentWithoutSaving() async throws {
        try await isolated { store in
            ReaderSession.forgetQuick()
            SpeedLog.beginRun()
            let work = try await QuickDocumentIntent.finish(original: "新宿駅です\nSettings", translated: " \n ",
                                                           route: "读屏快速", using: store)
            XCTAssertFalse(work.saved)
            XCTAssertTrue(work.result.incomplete)
            XCTAssertEqual(work.result.original, work.result.translated)
            XCTAssertTrue(store.history.isEmpty)
            XCTAssertNil(SpeedLog.recentRun())
            let session = ReaderSession.begin(work.result, image: nil, store: store)
            defer { session.close() }
            XCTAssertTrue(session.canRetry)
            let page = TranslationDocument.html(work.result, settings: store.settings, readerID: session.id)
            XCTAssertTrue(String(decoding: page, as: UTF8.self).contains("在读屏中继续翻译"))
        }
    }

    func testScreenshotRecoveryPreservesOCRAndRejectsAnOlderCompletion() async throws {
        try await isolated { store in
            let source = "次の電車です。\nPlatform 3"
            let input = OCRResult(text: source, languages: "日语、英语", lowConfidence: false,
                blocks: [.init(id: 23, text: source)])
            let pending = TranslationPipeline.pendingAction(input, settings: store.settings, problem: .emptyResponse,
                started: Date(), recognitionSeconds: 0.12, route: .screenCard)
            XCTAssertEqual(pending.blocks?.first?.original, source)
            XCTAssertEqual(pending.localRecovery, .retry)
            XCTAssertTrue(pending.recoveryTitle.contains("AI"))
            try store.record(pending)
            XCTAssertTrue(store.history.isEmpty)
            let stale = ReaderSession.startScreenshot()
            let active = ReaderSession.startScreenshot()
            let session = try ReaderSession.presentScreenshot(active, result: pending, image: Data([2]), store: store, timing: nil)
            defer { session.close() }
            XCTAssertThrowsError(try ReaderSession.presentScreenshot(stale, result: pending, image: Data([1]), store: store, timing: nil))
            XCTAssertTrue(ReaderSession.latest === session)
            XCTAssertEqual(session.image, Data([2]))
        }
    }

    func testBlankSystemOutputNeverReachesHistoryOrCache() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip() }
        try await isolated { store in
            let cache = TranslationCache()
            let result = try await CardTranslation.quick("今すぐ予約\nSettings", store: store,
                screenshotStart: Date(), cache: cache) { _ in
                .init(text: "\n ", preparationSeconds: 0, translationSeconds: 0)
            }
            XCTAssertTrue(result.incomplete)
            XCTAssertEqual(result.original, result.translated)
            XCTAssertTrue(store.history.isEmpty)
            let stats = await cache.statistics()
            XCTAssertEqual(stats.count, 0)
        }
    }
}

extension StepOneIntegrationTests {
    func testReenteringListsHaveContentUnderTheMovingHeader() throws {
        for tab in [AppRouter.Tab.settings, .dictionary] {
            let stage = SplitStageCoordinator()
            stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 88, activeTab: .translate)
            stage.recordDesiredY(242, for: tab)
            stage.switchTab(to: tab, reduceMotion: false)
            let start = try XCTUnwrap(stage.tabMotion).from
            XCTAssertGreaterThan(start, 242)
            XCTAssertEqual(stage.lowerPane(for: tab, activeTab: tab, divider: start).top, 242)
            XCTAssertEqual(stage.lowerPane(for: tab, activeTab: tab, divider: 242).clip, 242)
            XCTAssertEqual(stage.lowerPane(for: tab, activeTab: tab, divider: 198).top, 198)
        }
    }

    func testLeavingListsNeverSlideAheadOfTheDivider() {
        for tab in [AppRouter.Tab.settings, .dictionary] {
            let stage = SplitStageCoordinator()
            stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 88, activeTab: tab)
            stage.recordDesiredY(242, for: tab)
            stage.switchTab(to: .translate, reduceMotion: false)
            for position: CGFloat in [242, 285, 360, 419] {
                let list = stage.lowerPane(for: tab, activeTab: .translate, divider: position)
                XCTAssertEqual(list.top, 242)
                XCTAssertEqual(list.clip, list.top)
                let incoming = stage.lowerPane(for: .translate, activeTab: .translate, divider: position)
                XCTAssertEqual(incoming.top, position)
                XCTAssertEqual(incoming.clip, position)
            }
            stage.setImmediate(932, for: .translate, activeTab: .translate, rememberAsDesired: false, holdLowerAt: 419)
            let held = stage.lowerPane(for: .translate, activeTab: .translate, divider: 932)
            XCTAssertEqual(held.top, 419)
            XCTAssertEqual(held.clip, 932)
        }
    }

    func testPendingPageIsReadableBeforeTheFirstLayoutFinishes() throws {
        let stage = SplitStageCoordinator()
        stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 88, activeTab: .translate)
        stage.switchTab(to: .settings, reduceMotion: false)
        let stamp = try XCTUnwrap(stage.pendingTabStart)
        let motion = try XCTUnwrap(stage.tabMotion)
        let first = motion.paneOpacity(at: stamp)
        let middle = motion.paneOpacity(at: stamp + TabDividerMotion.fade / 2)
        XCTAssertGreaterThanOrEqual(first, 0.8)
        XCTAssertGreaterThan(middle, first)
        XCTAssertLessThan(middle, 1)
        XCTAssertEqual(motion.paneOpacity(at: stamp + 1), 1)
        XCTAssertEqual(stage.displayedY, motion.from)
    }

    func testMountedTabOwnsTheStartOfTravel() throws {
        let stage = SplitStageCoordinator()
        stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 88, activeTab: .dictionary)
        let first = stage.lineY
        stage.switchTab(to: .settings, reduceMotion: false)
        let stale = try XCTUnwrap(stage.pendingTabStart)
        stage.switchTab(to: .translate, reduceMotion: false)
        let current = try XCTUnwrap(stage.pendingTabStart)
        stage.startPresentedTravel(for: .settings, stamp: stale)
        XCTAssertEqual(stage.pendingTabStart, current)
        XCTAssertEqual(stage.displayedY, first, accuracy: 0.001)
        stage.startPresentedTravel(for: .translate, stamp: current)
        XCTAssertNil(stage.pendingTabStart)
        let running = try XCTUnwrap(stage.tabMotion)
        XCTAssertEqual(running.from, first)
        XCTAssertGreaterThanOrEqual(running.start, current)
        stage.setDesiredY(stage.lineY - 15, for: .translate, activeTab: .translate)
        XCTAssertEqual(stage.tabMotion?.contentStart, running.contentStart)
        XCTAssertNil(stage.pendingTabStart)
        stage.setImmediate(330, for: .translate, activeTab: .translate)
        XCTAssertNil(stage.tabMotion)
        XCTAssertEqual(stage.displayedY, 330)
    }

    func testIncomingAndOutgoingPanesShareTabMotion() throws {
        for origin in [AppRouter.Tab.settings, .dictionary] {
            let stage = SplitStageCoordinator()
            stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 88, activeTab: origin)
            for (from, to) in [(origin, AppRouter.Tab.translate), (.translate, origin)] {
                stage.switchTab(to: to, reduceMotion: false)
                let incoming = try XCTUnwrap(stage.motion(for: to, activeTab: to, reduceMotion: false))
                let outgoing = try XCTUnwrap(stage.motion(for: from, activeTab: to, reduceMotion: false))
                XCTAssertEqual(incoming, outgoing)
                let middle = incoming.start + TabDividerMotion.duration / 2
                XCTAssertEqual(incoming.position(at: middle), outgoing.position(at: middle))
                XCTAssertNotEqual(outgoing.position(at: middle), stage.lineY)
                XCTAssertNil(stage.motion(for: to, activeTab: to, reduceMotion: true))
                stage.switchTab(to: to, reduceMotion: true)
            }
            stage.move(to: stage.lineY + 25, for: origin, activeTab: origin)
            XCTAssertNotNil(stage.motion(for: origin, activeTab: origin, reduceMotion: false))
            XCTAssertNil(stage.motion(for: .translate, activeTab: origin, reduceMotion: false))
        }
    }

    func testStopBeforeRootTabChangeReleasesHeldPane() {
        for origin in [AppRouter.Tab.dictionary, .settings] {
            let stage = SplitStageCoordinator()
            stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 88, activeTab: origin)
            let rest = stage.defaultY(for: .translate)
            let previous = stage.lineY
            stage.setImmediate(932, for: .translate, activeTab: origin, rememberAsDesired: false, holdLowerAt: rest)
            XCTAssertEqual(stage.lineY, previous)
            XCTAssertNil(stage.holdLowerAtY)

            stage.setImmediate(932, for: .translate, activeTab: .translate, rememberAsDesired: false, holdLowerAt: rest)
            XCTAssertEqual(stage.holdLowerAtY, rest)
            stage.setDesiredY(rest, for: .translate, activeTab: .translate, reduceMotion: true)
            XCTAssertEqual(stage.displayedY, rest, accuracy: 0.5)
            XCTAssertNil(stage.holdLowerAtY)
            stage.switchTab(to: .translate, reduceMotion: false)
            XCTAssertEqual(stage.displayedY, rest, accuracy: 0.5)
            XCTAssertNil(stage.tabMotion)
        }
    }

    func testTabCallbacksCanArriveInEitherOrderAndDraggingCancelsMotion() {
        let stage = SplitStageCoordinator()
        stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 83, activeTab: .settings)
        let origin = stage.lineY
        stage.setDesiredY(411, for: .translate, activeTab: .translate)
        XCTAssertEqual(stage.lineY, origin)
        stage.switchTab(to: .translate, reduceMotion: false)
        XCTAssertEqual(stage.tabMotion?.from, origin)
        stage.setDesiredY(420, for: .translate, activeTab: .translate)
        XCTAssertEqual(stage.tabMotion?.to, 420)
        stage.setImmediate(351, for: .translate, activeTab: .translate)
        XCTAssertNil(stage.tabMotion)
        XCTAssertEqual(stage.displayedY, 351)
        stage.switchTab(to: .dictionary, reduceMotion: true)
        XCTAssertNil(stage.tabMotion)
        stage.switchTab(to: .translate, reduceMotion: true)
        XCTAssertEqual(stage.lineY, 351)
    }
}

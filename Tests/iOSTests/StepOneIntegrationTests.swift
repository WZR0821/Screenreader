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

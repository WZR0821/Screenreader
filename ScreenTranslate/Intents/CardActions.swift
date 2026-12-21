import AppIntents
import Foundation
import UniformTypeIdentifiers
@preconcurrency import Translation

/// The confirmation belongs to Shortcuts. Its positive action dismisses the
/// card before handing off to the app; opening the app from a snippet button
/// would leave the result overlay alive above the app.
@available(iOS 26, *)
struct ScreenCardIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "翻译截图并显示交互卡片"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "图片", supportedContentTypes: [.image]) var image: IntentFile
    @Parameter(title: "模式", default: .saved) var mode: ShortcutTranslationMode

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: try await destination(store: .shared))
    }

    func destination(store: SettingsStore) async throws -> OpenCardDetailIntent {
        #if DEBUG
        let data = DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-card-layout")
            ? await DebugFixtures.image() : image.data
        #else
        let data = image.data
        #endif
        let decision = await CardTranslation.decision(store, textOnly: false)
        let start = Date()
        let result: TranslationResult
        let timing: String?
        do {
            try Task.checkCancellation()
            guard !data.isEmpty else { throw TranslationError.invalidImage }
            switch decision.module {
            case .image:
                let id = try await AppRouter.shared.stageImage(data)
                SpeedLog.diagnose(.init(route: .screenCard, module: .image))
                return OpenCardDetailIntent(id.uuidString)
            case .quick:
                var settings = await store.settings
                settings.mode = .quick
                let pipeline = TranslationPipeline()
                let recognized = try await pipeline.recognize(data, settings: settings)
                guard !recognized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationError.noText }
                var probeError: Error?
                do { try await pipeline.probeLanguage(data, recognized: recognized, settings: settings, light: true) }
                catch is CancellationError { throw CancellationError() }
                catch { probeError = error }
                result = try await CardTranslation.quick(recognized.text, imageBlocks: recognized.blocks, store: store,
                    screenshotStart: start, note: decision.note, probeError: probeError)
                timing = CardTranslation.speed(result, route: .screenCard).summary
            case .ai:
                let work = try await IntentTranslationWork.action(data, mode: mode, parameter: $mode, progress: progress,
                                                                   route: "读屏弹窗")
                result = work.result
                timing = work.record.summary
                CardTranslation.trace(result, route: .screenCard)
            }
        } catch {
            CardTranslation.failure(error, route: .screenCard, module: decision.module, start: start)
            throw error
        }
        try Task.checkCancellation()
        let session = await ReaderSession.begin(result, image: data, store: store, resultCard: true, timing: timing)
        return try await presentReader(session)
    }
}

@available(iOS 26, *)
struct TextCardIntent: AppIntent {
    static let title: LocalizedStringResource = "翻译文字并显示交互卡片"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "文字") var text: String

    func perform() async throws -> some IntentResult & OpensIntent {
        let store = await SettingsStore.shared
        let decision = await CardTranslation.decision(store, textOnly: true)
        let start = Date()
        let result: TranslationResult
        do {
            let clean = try TextPreparation.validated(text)
            if decision.module == .ai {
                result = try await IntentTranslationWork.text(clean, store: store, note: decision.note).0
                CardTranslation.trace(result, route: .textCard)
            } else {
                result = try await CardTranslation.quick(clean, store: store, note: decision.note)
            }
        } catch {
            CardTranslation.failure(error, route: .textCard, module: decision.module, start: start)
            throw error
        }
        try Task.checkCancellation()
        let session = await ReaderSession.begin(result, image: nil, store: store, resultCard: true)
        return .result(opensIntent: try await presentReader(session))
    }
}

@available(iOS 26, *)
struct OpenCardDetailIntent: AppIntent {
    static let title: LocalizedStringResource = "查看本次读屏详情"
    static let openAppWhenRun = true
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "会话") var token: String
    init() {}
    init(_ token: String) { self.token = token }
    @MainActor func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: token), AppRouter.shared.activateImage(id) { return .result() }
        guard let session = ReaderSession.find(token), session.resultCard else {
            throw ReaderRetranslation.Notice(message: "本次结果已过期，请重新翻译。")
        }
        AppRouter.shared.openReader(session)
        return .result()
    }
}

@available(iOS 26, *)
enum CardTranslation {
    @MainActor static func decision(_ store: SettingsStore, textOnly: Bool) -> (module: AppModule, note: String?) {
        let settings = store.settings
        let keyed = !store.apiKey(for: settings.activeID).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return textOnly ? settings.textAction(hasAIKey: keyed) : settings.actionModule(hasAIKey: keyed)
    }

    static func speed(_ result: TranslationResult, route: TranslationDiagnostic.Route) -> SpeedRecord {
        SpeedRecord(route: route.rawValue + " · 快速", stages: [
            ("识字", result.recognitionSeconds), (result.usedCache == true ? "读取缓存" : "系统翻译", result.requestSeconds)
        ], total: result.elapsed)
    }

    static func trace(_ result: TranslationResult, route: TranslationDiagnostic.Route) {
        var record = TranslationDiagnostic(route: route, module: result.module ?? .ai,
                                           source: result.detectedSource, target: result.resolvedTarget)
        record.ocr = result.recognitionSeconds
        record.translation = result.requestSeconds
        record.elapsed = result.elapsed
        SpeedLog.diagnose(record)
    }

    static func failure(_ error: Error, route: TranslationDiagnostic.Route, module: AppModule, start: Date) {
        var record = TranslationDiagnostic(route: route, module: module)
        record.elapsed = Date().timeIntervalSince(start)
        if route == .screenCard && module == .quick { record.ocr = record.elapsed }
        record.failed(error)
        SpeedLog.diagnose(record)
    }

    @MainActor static func quick(_ text: String, imageBlocks: [ReadingBlock]? = nil, store: SettingsStore,
                                 screenshotStart: Date? = nil, note: String? = nil, probeError: Error? = nil,
                                 cache: TranslationCache = .shared,
                                 execute: (@MainActor (SystemTranslationRequest) async throws -> SystemTranslationOutput)? = nil) async throws -> TranslationResult {
        let start = Date()
        let clean = try TextPreparation.validated(text)
        let route: TranslationDiagnostic.Route = screenshotStart == nil ? .textCard : .screenCard
        let resolution = store.settings.resolvingTarget(for: clean, origin: .external)
        var settings = resolution.settings
        settings.mode = .quick
        let ocr = screenshotStart.map { start.timeIntervalSince($0) }
        let request = SystemTranslationRequest(id: UUID(), text: clean, settings: settings,
            started: screenshotStart ?? start, warning: note, recognitionSeconds: ocr,
            readingBlocks: imageBlocks?.isEmpty == false ? imageBlocks : nil, route: route)
        var value = TranslationResult(original: clean, translated: clean,
            sourceLanguages: request.language?.title ?? "未确定",
            target: settings.target.title, engine: "系统翻译", elapsed: 0, warning: note)
        value.recognitionSeconds = ocr
        value.mode = .quick
        value.module = .quick
        value.sourceChoice = settings.source
        value.targetChoice = settings.target
        value.targetNote = resolution.note
        if imageBlocks != nil { value.imageMode = .text }
        var loggedBySystem = false
        do {
            if let probeError { throw probeError }
            let work = LocalWork(clean, blocks: request.readingBlocks)
            var identity = settings
            if !work.requests.isEmpty {
                identity.source = SourceLanguage(target: try LocalLanguage.resolve(clean, settings: settings, origin: .external))
            }
            let key = try TranslationCache.key(text: clean, settings: identity, apiKey: "",
                readingBlocks: request.readingBlocks, fromImageText: screenshotStart != nil, engine: "AppleTranslation")
            let generation = await cache.generationToken()
            if settings.cacheTranslations, let cached = await cache.value(for: key) {
                value.usedCache = true
                value.translated = cached.text
                value.blocks = cached.blocks
                value.requestSeconds = Date().timeIntervalSince(start)
            } else {
                let output: SystemTranslationOutput
                if let execute { output = try await execute(request) }
                else {
                    loggedBySystem = true
                    output = try await translate(request)
                }
                try Task.checkCancellation()
                value.usedCache = false
                value.translated = output.text
                value.blocks = output.blocks
                value.localRecovery = output.recovery
                value.warning = LanguageIdentification.joined(note, output.warning)
                value.requestSeconds = output.translationSeconds
                value.preparationSeconds = output.preparationSeconds
                if settings.cacheTranslations && !value.incomplete {
                    await cache.insert(.init(text: output.text, warning: nil, blocks: output.blocks), for: key, generation: generation)
                }
            }
        } catch is CancellationError { throw CancellationError() }
        catch {
            switch error {
            case LocalIssue.pack: value.localRecovery = .pack
            case LocalIssue.same, LocalIssue.ambiguous, TranslationError.languageNotEnabled,
                 TranslationError.unsupportedLanguage, TranslationError.systemLanguageUnsupported:
                value.localRecovery = .changeLanguage
            default: value.localRecovery = .retry
            }
            let help = value.localRecovery == .retry ? "本机翻译未完成，已保留原文。可以重试或改选语言。" : error.localizedDescription
            value.warning = LanguageIdentification.joined(note, help)
            value.blocks = request.readingBlocks?.map { block in
                var copy = block; copy.original = block.text; return copy
            }
            if !loggedBySystem {
                var diagnostic = TranslationDiagnostic(route: route, module: .quick, source: request.language, target: settings.target)
                diagnostic.ocr = ocr
                diagnostic.failed(error)
                diagnostic.elapsed = Date().timeIntervalSince(screenshotStart ?? start)
                SpeedLog.diagnose(diagnostic)
                loggedBySystem = true
            }
        }
        try Task.checkCancellation()
        value.elapsed = Date().timeIntervalSince(screenshotStart ?? start)
        if !loggedBySystem { trace(value, route: route) }
        if note != nil && store.settings.openingModule(hasAIKey: false) == .ai {
            failure(TranslationError.missingKey, route: route, module: .quick, start: start)
        }
        SpeedLog.add(speed(value, route: route))
        if !value.incomplete, store.settings.saveRecentResult {
            do { try store.record(value) }
            catch { value.warning = LanguageIdentification.joined(value.warning, "本次译文未能保存到历史记录。") }
        }
        return value
    }

    @MainActor static func translate(_ request: SystemTranslationRequest) async throws -> SystemTranslationOutput {
        try await LocalSystem.translate(request)
    }
}

@available(iOS 26, *)
private extension AppIntent {
    func presentReader(_ session: ReaderSession) async throws -> OpenCardDetailIntent {
        do {
            try await requestConfirmation(
                actionName: .custom(acceptLabel: "查看详情", acceptAlternatives: ["打开读屏"],
                                    denyLabel: "完成", denyAlternatives: ["关闭"]),
                dialog: "读屏 · 译文",
                snippetIntent: ReaderSnippetIntent(session.id.uuidString))
            _ = try await session.confirmedResult()
            try Task.checkCancellation()
            return OpenCardDetailIntent(session.id.uuidString)
        } catch {
            await session.close()
            throw error
        }
    }
}

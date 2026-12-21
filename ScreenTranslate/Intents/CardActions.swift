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
        #if DEBUG
        let data = DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-card-layout")
            ? await DebugFixtures.image() : image.data
        #else
        let data = image.data
        #endif
        guard !data.isEmpty else { throw TranslationError.invalidImage }
        let store = await SettingsStore.shared
        let result: TranslationResult
        let timing: String?
        if await CardTranslation.local(store) {
            let start = Date()
            var settings = await store.settings
            settings.mode = .quick
            let pipeline = TranslationPipeline()
            let recognized = try await pipeline.recognize(data, settings: settings)
            try await pipeline.probeLanguage(data, recognized: recognized, settings: settings, light: true)
            result = try await CardTranslation.quick(recognized.text, imageBlocks: recognized.blocks, store: store,
                screenshotStart: start)
            timing = nil
        } else {
            let work = try await IntentTranslationWork.action(data, mode: mode, parameter: $mode, progress: progress,
                                                               route: "读屏弹窗")
            result = work.result
            timing = work.record.summary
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
        let clean = try TextPreparation.validated(text)
        let store = await SettingsStore.shared
        let result: TranslationResult
        if await CardTranslation.local(store) {
            result = try await CardTranslation.quick(clean, store: store)
        } else {
            result = try await IntentTranslationWork.text(clean, store: store).0
        }
        try Task.checkCancellation()
        let session = await ReaderSession.begin(result, image: nil, store: store, resultCard: true)
        return try await presentReader(session)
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
        guard let session = ReaderSession.find(token), session.resultCard else {
            throw ReaderRetranslation.Notice(message: "本次结果已过期，请重新翻译。")
        }
        AppRouter.shared.openReader(session)
        return .result()
    }
}

@available(iOS 26, *)
enum CardTranslation {
    @MainActor static func local(_ store: SettingsStore) -> Bool {
        let settings = store.settings
        let keyed = !store.apiKey(for: settings.activeID).isEmpty
        return !keyed || settings.openingModule(hasAIKey: keyed) == .quick
    }

    @MainActor static func quick(_ text: String, imageBlocks: [ReadingBlock]? = nil, store: SettingsStore,
                                 screenshotStart: Date? = nil) async throws -> TranslationResult {
        let start = Date()
        let clean = try TextPreparation.validated(text)
        let resolution = store.settings.resolvingTarget(for: clean, origin: .external)
        let settings = resolution.settings
        let request = SystemTranslationRequest(id: UUID(), text: clean, settings: settings,
                                                started: start, warning: resolution.note, recognitionSeconds: nil,
                                                readingBlocks: imageBlocks?.isEmpty == false ? imageBlocks : nil)
        let output = try await translate(request)
        try Task.checkCancellation()
        var value = TranslationResult(original: clean, translated: output.text,
            sourceLanguages: settings.source.targetLanguage?.title ?? LanguageDetector.describe(clean),
            target: settings.target.title, engine: "系统翻译", elapsed: Date().timeIntervalSince(screenshotStart ?? start), warning: resolution.note)
        value.recognitionSeconds = screenshotStart.map { start.timeIntervalSince($0) }
        value.requestSeconds = output.translationSeconds
        value.preparationSeconds = output.preparationSeconds
        value.mode = .quick
        value.module = .quick
        value.sourceChoice = settings.source
        value.targetChoice = settings.target
        if imageBlocks != nil { value.imageMode = .text }
        value.blocks = output.blocks
        if settings.saveRecentResult {
            do { try store.record(value) }
            catch { value.warning = "本次译文未能保存到历史记录。" }
        }
        return value
    }

    static func translate(_ request: SystemTranslationRequest) async throws -> SystemTranslationOutput {
        let settings = request.settings
        guard let language = settings.source.targetLanguage ??
            LanguageIdentification.quickSource(request.text, enabled: settings.enabledLanguages) else {
            throw ReaderRetranslation.Notice(message: "未识别出原文语言，请明确选择原文语言。")
        }
        guard language != settings.target else { throw ReaderRetranslation.SameLanguage() }
        let source = Locale.Language(identifier: language.languageCode)
        let availability = await LanguageAvailability().status(from: source, to: request.target)
        guard availability != .unsupported else { throw TranslationError.systemLanguageUnsupported }
        guard availability == .installed else {
            throw ReaderRetranslation.Notice(message: "请先在系统翻译中下载这两种语言，再使用快速翻译。")
        }
        let start = Date()
        let session = TranslationSession(installedSource: source, target: request.target)
        let plan = LocalTranslationPlan(request.text)
        let layout = request.readingBlocks.map(LocalImageTranslationPlan.init)
        let requests = layout?.requests ?? plan.requests
        var replies: [Int:String] = [:]
        for item in requests {
            try Task.checkCancellation()
            replies[item.index] = try await session.translate(item.text).targetText
        }
        let blocks = try layout?.restored(replies)
        let text = try blocks?.map(\.text).joined(separator: "\n\n") ?? plan.restored(replies)
        return .init(text: text, preparationSeconds: start.timeIntervalSince(request.started),
                     translationSeconds: Date().timeIntervalSince(start), blocks: blocks)
    }
}

@available(iOS 26, *)
private extension AppIntent {
    func presentReader(_ session: ReaderSession) async throws -> some IntentResult & OpensIntent {
        do {
            try await requestConfirmation(
                actionName: .custom(acceptLabel: "查看详情", acceptAlternatives: ["打开读屏"],
                                    denyLabel: "完成", denyAlternatives: ["关闭"]),
                dialog: "读屏 · 译文",
                snippetIntent: ReaderSnippetIntent(session.id.uuidString))
            _ = try await session.confirmedResult()
            try Task.checkCancellation()
            return .result(opensIntent: OpenCardDetailIntent(session.id.uuidString))
        } catch {
            await session.close()
            throw error
        }
    }
}

import AppIntents
import SwiftUI
import UniformTypeIdentifiers

enum ShortcutTranslationMode: String, AppEnum {
    case saved, ask, quick, professional, visual
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "翻译模式"
    // The stored values stay as they were, so shortcuts made with 1.x keep
    // working: 快速 is AI 简洁, 专业 is AI 精细, 识图 is 看图讲解.
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .saved: "跟随 App 设置", .ask: "每次询问", .quick: "AI · 简洁", .professional: "AI · 精细", .visual: "AI · 看图讲解"
    ]
    var concrete: TranslationMode? {
        switch self { case .quick: return .quick; case .professional: return .professional; case .visual: return .visual; default: return nil }
    }
    /// Nil follows the app: the AI layout chosen by 排版精细度.
    static func resolve(_ selection: Self, parameter: IntentParameter<Self>, store: SettingsStore,
                        allowsVisual: Bool = true) async throws -> TranslationMode? {
        let settings = await store.settings
        if selection == .ask || (selection == .saved && settings.askModeInShortcuts) {
            let selected = try await parameter.requestDisambiguation(among: allowsVisual ? [.quick, .professional, .visual] : [.quick, .professional],
                dialog: "请选择翻译方式")
            guard let concrete = selected.concrete else { throw CancellationError() }
            return concrete
        }
        if selection.concrete == .visual && !allowsVisual { throw TranslationError.imageRequired }
        return selection.concrete
    }
}

struct TranslateScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "翻译截图（旧版预览）"
    static let description = IntentDescription("仅用于兼容旧快捷指令，请在读屏设置中安装全文快捷指令。")
    static let isDiscoverable = false
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "图片", supportedContentTypes: [.image])
    var image: IntentFile

    @Parameter(title: "模式", default: .saved) var mode: ShortcutTranslationMode

    static var parameterSummary: some ParameterSummary { Summary("翻译\(\.$image)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ShowsSnippetView {
        do {
            let store = await SettingsStore.shared
            let chosen = try await ShortcutTranslationMode.resolve(mode, parameter: $mode, store: store)
            let (final, saved) = try await IntentTranslationWork.image(image.data, store: store, mode: chosen)
            return .result(value: final.translated,
                           view: TranslationSnippetView(result: final, error: nil, saved: saved, legacyScreenshot: true))
        } catch is CancellationError { throw CancellationError() }
        catch {
            throw IntentTranslationWork.displayError(error)
        }
    }
}

struct TranslateTextIntent: AppIntent {
    static let title: LocalizedStringResource = "翻译文字"
    static let description = IntentDescription("使用读屏里正在用的 AI 模型翻译文字。")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "文字") var text: String
    @Parameter(title: "模式", default: .saved) var mode: ShortcutTranslationMode
    static var parameterSummary: some ParameterSummary { Summary("翻译\(\.$text)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ShowsSnippetView {
        do {
            let store = await SettingsStore.shared
            let chosen = try await ShortcutTranslationMode.resolve(mode, parameter: $mode, store: store, allowsVisual: false)
            let (final, saved) = try await IntentTranslationWork.text(text, store: store, mode: chosen)
            return .result(value: final.translated,
                           view: TranslationSnippetView(result: final, error: nil, saved: saved))
        } catch is CancellationError { throw CancellationError() }
        catch {
            throw IntentTranslationWork.displayError(error)
        }
    }
}

struct TranslateScreenshotDocumentIntent: AppIntent {
    static let title: LocalizedStringResource = "翻译截图全文"
    static let description = IntentDescription("用 AI 翻译截图，显示全文译文；开启“全文窗口附带原图直译”后，也可在截图原位置看译文。在此操作后添加“快速查看”。")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "图片", supportedContentTypes: [.image])
    var image: IntentFile
    @Parameter(title: "模式", default: .saved) var mode: ShortcutTranslationMode
    static var parameterSummary: some ParameterSummary { Summary("翻译\(\.$image)全文") }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        do {
            let run = SpeedLog.currentRun()
            let store = await SettingsStore.shared
            let chosen = try await ShortcutTranslationMode.resolve(mode, parameter: $mode, store: store)
            let (result, _) = try await IntentTranslationWork.image(image.data, store: store, mode: chosen)
            let settings = await store.settings
            // Without 原图直译 the document holds text only, which opens sooner.
            let prepared = !settings.imageOverlay || ImageTranslationLayout.items(in: result).isEmpty ? nil
                : try await PromptCancellation.value(of: Task.detached(priority: .userInitiated) { SourceImagePresentation.prepare(image.data) })
            try Task.checkCancellation()
            let record = SpeedRecord(route: "操作按钮 · AI", stages: [
                ("识字", result.recognitionSeconds),
                (result.proofreadText == nil ? "看图校对（同时进行）" : "看图校对", result.proofreadSeconds),
                (result.usedCache == true ? "读取缓存" : "AI 翻译", result.requestSeconds)], total: Date().timeIntervalSince(run.start))
            SpeedLog.add(record); SpeedLog.endRun()
            let data = TranslationDocument.html(result, settings: settings, image: prepared, footer: record.summary)
            return .result(value: IntentFile(data: data, filename: "Screenreader.html", type: .html))
        } catch is CancellationError { throw CancellationError() }
        catch let error as TranslationError where error.isLanguageNotice {
            let settings = await SettingsStore.shared.settings
            return .result(value: IntentFile(data: TranslationDocument.notice(error.localizedDescription, settings: settings),
                                             filename: "Screenreader.html", type: .html))
        } catch {
            throw IntentTranslationWork.displayError(error)
        }
    }
}

/// 读屏快速, step one: the text of a screenshot, read on the phone. The
/// system's 翻译文本 action translates it next, without an AI model.
struct RecognizeScreenshotTextIntent: AppIntent {
    static let title: LocalizedStringResource = "识别截图文字"
    static let description = IntentDescription("在本机识别截图里的文字，不联网。可接系统的“翻译文本”和读屏的“排版快速译文”。")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "图片", supportedContentTypes: [.image])
    var image: IntentFile
    static var parameterSummary: some ParameterSummary { Summary("识别\(\.$image)里的文字") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        do {
            let started = Date()
            let settings = await SettingsStore.shared.settings
            var snapshot = settings; snapshot.mode = .quick
            let pipeline = TranslationPipeline()
            let recognized = try await pipeline.recognize(image.data, settings: snapshot)
            // 2.2: 快速 reads the picture once; a second reading with every
            // language only when almost nothing was read.
            try await pipeline.probeLanguage(image.data, recognized: recognized, settings: snapshot, light: true)
            SpeedLog.mark("识字", seconds: Date().timeIntervalSince(started))
            let text = recognized.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw TranslationError.noText }
            if settings.source == .automatic {
                try LanguageIdentification.check(text, origin: .external, enabled: settings.enabledLanguages)
            }
            return .result(value: text)
        } catch is CancellationError { throw CancellationError() }
        catch { throw IntentTranslationWork.displayError(error) }
    }
}

/// 读屏快速, last step: the source and the system translation as one page
/// for 快速查看, saved in the history like any other 快速 result.
struct QuickDocumentIntent: AppIntent {
    static let title: LocalizedStringResource = "排版快速译文"
    static let description = IntentDescription("把原文和系统翻译的译文排成一页，在此操作后添加“快速查看”。")
    static let openAppWhenRun = false

    @Parameter(title: "原文") var original: String
    @Parameter(title: "译文") var translated: String
    static var parameterSummary: some ParameterSummary { Summary("排版\(\.$translated)（原文\(\.$original)）") }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let now = Date()
        let run = SpeedLog.currentRun(now: now)
        let store = await SettingsStore.shared
        let settings = await store.settings
        let source = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let output = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else { throw IntentTranslationWork.displayError(TranslationError.emptyResponse) }
        let target = LanguageIdentification.quickSource(output, enabled: TargetLanguage.allCases)
        // 操作按钮 set to AI without a model comes here instead (2.2).
        let note = await MainActor.run { settings.actionModule(hasAIKey: !store.apiKey(for: settings.activeID).isEmpty).note }
        var result = TranslationResult(original: source, translated: output,
            sourceLanguages: LanguageIdentification.quickSource(source, enabled: TargetLanguage.allCases)?.title ?? LanguageDetector.describe(source),
            target: target?.title ?? "译文", engine: "系统翻译", elapsed: now.timeIntervalSince(run.start), warning: note)
        result.mode = .quick; result.module = .quick
        let recognized = run.marks["识字"]
        let record = SpeedRecord(route: "操作按钮 · 快速", stages: [("识字", recognized),
            ("系统翻译", recognized == nil ? nil : now.timeIntervalSince(run.lastStep))], total: Date().timeIntervalSince(run.start))
        result.recognitionSeconds = recognized
        let final = result
        let page = TranslationDocument.html(final, settings: settings, footer: record.summary)
        SpeedLog.add(record); SpeedLog.endRun()
        await MainActor.run { _ = try? store.record(final) }
        return .result(value: IntentFile(data: page, filename: "Screenreader.html", type: .html))
    }
}

/// 读屏 (2.2), the first step of the one shortcut for 操作按钮: which part
/// is chosen on the translation page, so the shortcut takes the same path
/// (快速 → 系统翻译 in a window, AI → AI in a window, 识图 → the app).
struct CurrentModuleIntent: AppIntent {
    static let title: LocalizedStringResource = "读屏当前模式"
    static let description = IntentDescription("返回读屏翻译页上选中的模式：快速、AI 或识图。“读屏”快捷指令按它走对应的路。")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        SpeedLog.beginRun()
        let module = await MainActor.run { () -> AppModule in
            let store = SettingsStore.shared
            return store.settings.actionModule(hasAIKey: !store.apiKey(for: store.settings.activeID).isEmpty).module
        }
        return .result(value: module.title)
    }
}

/// 读屏识图: opens the app on the 识图 page with the screenshot.
struct ImageScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "在原图上翻译"
    static let description = IntentDescription("打开读屏，把译文直接显示在截图原来的位置。")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "图片", supportedContentTypes: [.image])
    var image: IntentFile
    static var parameterSummary: some ParameterSummary { Summary("在原图上翻译\(\.$image)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.openImage(image.data)
        return .result()
    }
}

struct ScreenTranslateShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TranslateTextIntent(),
            phrases: ["使用\(.applicationName)翻译"], shortTitle: "翻译文字", systemImageName: "character.bubble")
    }
}

enum IntentTranslationWork {
    static func displayError(_ error: Error) -> NSError {
        // Stop the shortcut with a readable error instead of sending an empty
        // success value to Quick Look, Copy, or another downstream action.
        NSError(domain: "Screenreader.Translation", code: 1,
                userInfo: [NSLocalizedDescriptionKey: error.localizedDescription])
    }

    static func image(_ data: Data, store: SettingsStore,
                      pipeline: TranslationPipeline = TranslationPipeline(), mode: TranslationMode? = nil) async throws -> (TranslationResult, Bool) {
        let (settings, key) = try await credentials(store: store, mode: mode)
        let result = try await pipeline.image(data, settings: settings, key: key)
        return try await record(result, store: store)
    }

    static func text(_ text: String, store: SettingsStore,
                     pipeline: TranslationPipeline = TranslationPipeline(), mode: TranslationMode? = nil) async throws -> (TranslationResult, Bool) {
        let (settings, key) = try await credentials(store: store, mode: mode)
        let result = try await pipeline.text(text, settings: settings, key: key, origin: .external)
        return try await record(result, store: store)
    }

    /// The AI part's settings for one request. An explicit mode from a 1.x
    /// shortcut fixes the layout; otherwise 排版精细度 decides.
    @MainActor static func credentials(store: SettingsStore, mode: TranslationMode?) throws -> (AppSettings, String) {
        var (settings, key) = try store.credentials()
        switch mode {
        case .visual?: settings.mode = .visual
        case .quick?: settings.mode = .quick; settings.aiLayout = .concise
        case .professional?: settings.mode = .professional; settings.aiLayout = .detailed
        case nil: if settings.mode == .visual { settings.mode = .quick }
        }
        return (settings, key)
    }

    @MainActor private static func record(_ result: TranslationResult, store: SettingsStore) throws -> (TranslationResult, Bool) {
        try Task.checkCancellation()
        var result = result
        if result.module == nil { result.module = .ai }
        var saved = store.settings.saveRecentResult
        do { try store.record(result) }
        catch {
            saved = false
            result.warning = [result.warning, "译文已生成，但翻译记录保存失败。"].compactMap { $0 }.joined(separator: "\n")
        }
        return (result, saved)
    }
}

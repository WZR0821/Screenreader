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
            let ticket = await ReaderSession.startScreenshot()
            let languages = await store.settings.actionLanguages
            let chosen = try await ShortcutTranslationMode.resolve(mode, parameter: $mode, store: store)
            let (final, saved) = try await IntentTranslationWork.image(image.data, store: store, mode: chosen,
                recoveryRoute: .legacy, ticket: ticket, languages: languages)
            let readerID = try await ReaderSession.presentScreenshot(ticket, result: final, image: image.data,
                store: store, resultCard: false).id
            return .result(value: final.translated,
                           view: TranslationSnippetView(result: final, error: nil, saved: saved, readerID: readerID, legacyScreenshot: true))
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
            let readerID = await ReaderSession.begin(final, image: nil, store: store).id
            return .result(value: final.translated,
                           view: TranslationSnippetView(result: final, error: nil, saved: saved, readerID: readerID))
        } catch is CancellationError { throw CancellationError() }
        catch {
            throw IntentTranslationWork.displayError(error)
        }
    }
}

/// 2.3: reports its steps (识字 → 翻译 → 排版), so the shortcut's progress
/// moves while it runs instead of spinning without a sign of where it is.
struct TranslateScreenshotDocumentIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "翻译截图全文"
    static let description = IntentDescription("用 AI 翻译截图，显示全文译文；开启“全文窗口附带原图直译”后，也可在截图原位置看译文。在此操作后添加“快速查看”。")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "图片", supportedContentTypes: [.image])
    var image: IntentFile
    @Parameter(title: "模式", default: .saved) var mode: ShortcutTranslationMode
    static var parameterSummary: some ParameterSummary { Summary("翻译\(\.$image)全文") }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let ticket = await ReaderSession.startScreenshot()
        do {
            var work = try await IntentTranslationWork.action(image.data, mode: mode, parameter: $mode, progress: progress,
                                                              route: "操作按钮 · AI", ticket: ticket)
            let settings = work.settings
            let session = try await ReaderSession.presentScreenshot(work.ticket, result: work.result, image: image.data,
                                                                    store: .shared, resultCard: false)
            if settings.actionLanguagePicker {
                if #available(iOS 26, *) {
                    do {
                        try await requestConfirmation(dialog: "选好语言后点重新翻译，点继续阅读全文。",
                            snippetIntent: ReaderSnippetIntent(session.id.uuidString))
                        try Task.checkCancellation()
                        work.result = try await session.confirmedResult()
                    } catch {
                        await session.close()
                        throw error
                    }
                }
            }
            // Without 原图直译 the document holds text only, which opens sooner.
            let prepared = !settings.imageOverlay || ImageTranslationLayout.items(in: work.result).isEmpty ? nil
                : try await PromptCancellation.value(of: Task.detached(priority: .userInitiated) { [data = image.data] in
                    SourceImagePresentation.prepare(data) })
            try await ReaderSession.requireScreenshot(work.ticket)
            await session.reduceImage(using: prepared)
            let readerID = await ReaderSession.find(session.id.uuidString)?.id
            let data = TranslationDocument.html(work.result, settings: settings, image: prepared, footer: work.result.manuallyTranslated == true ? nil : work.record.summary, readerID: readerID)
            try await ReaderSession.requireScreenshot(work.ticket)
            progress.completedUnitCount = 3
            return .result(value: IntentFile(data: data, filename: "Screenreader.html", type: .html))
        } catch is CancellationError { throw CancellationError() }
        catch let error as TranslationError where error.isLanguageNotice {
            try await ReaderSession.requireScreenshot(ticket)
            let settings = await SettingsStore.shared.settings
            return .result(value: IntentFile(data: TranslationDocument.notice(error.localizedDescription, settings: settings),
                                             filename: "Screenreader.html", type: .html))
        } catch {
            throw IntentTranslationWork.displayError(error)
        }
    }
}

/// 2.3: the AI path of the 读屏 shortcut when 用通知显示结果 is on. The
/// result goes into a notification banner, so the shortcut ends at once and
/// the Dynamic Island closes with it.
struct TranslateScreenshotNotificationIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "翻译截图并通知"
    static let description = IntentDescription("用 AI 翻译截图，译文以通知显示：几秒后自己收起，下拉或长按通知看全文，点按打开读屏。")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "图片", supportedContentTypes: [.image])
    var image: IntentFile
    @Parameter(title: "模式", default: .saved) var mode: ShortcutTranslationMode
    static var parameterSummary: some ParameterSummary { Summary("翻译\(\.$image)并通知") }

    func perform() async throws -> some IntentResult {
        let ticket = await ReaderSession.startScreenshot()
        do {
            let work = try await IntentTranslationWork.action(image.data, mode: mode, parameter: $mode, progress: progress,
                                                              route: "操作按钮 · AI · 通知", ticket: ticket)
            try await ResultNotifications.post(work.result, saved: work.saved, image: image.data, ticket: ticket)
            progress.completedUnitCount = 3
            return .result()
        } catch is CancellationError { throw CancellationError() }
        catch let error as TranslationError where error.isLanguageNotice {
            do { try await ResultNotifications.post(notice: error.localizedDescription, ticket: ticket) }
            catch { throw IntentTranslationWork.displayError(error) }
            return .result()
        } catch {
            throw IntentTranslationWork.displayError(error)
        }
    }
}

/// 2.3: which way the 读屏 shortcut shows its result — 窗口 or 通知. Falls
/// back to 窗口 when notifications are off, so the result is never lost.
struct ResultStyleIntent: AppIntent {
    static let title: LocalizedStringResource = "读屏结果显示方式"
    static let description = IntentDescription("返回“窗口”或“通知”：在读屏“设置 › 操作按钮”开启“用通知显示结果”且允许通知时为“通知”。“读屏”快捷指令按它决定弹窗还是发通知。")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let wanted = await MainActor.run { SettingsStore.shared.settings.actionNotification }
        let notify = wanted ? await ResultNotifications.canShow() : false
        return .result(value: notify ? "通知" : "窗口")
    }
}

/// 读屏快速, step one: the text of a screenshot, read on the phone. The
/// system's 翻译文本 action translates it next, without an AI model.
struct RecognizeScreenshotTextIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "识别截图文字"
    static let description = IntentDescription("在本机识别截图里的文字，不联网。可接系统的“翻译文本”和读屏的“排版快速译文”。")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "图片", supportedContentTypes: [.image])
    var image: IntentFile
    static var parameterSummary: some ParameterSummary { Summary("识别\(\.$image)里的文字") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let run = SpeedLog.currentRun()
        do {
            let started = Date()
            progress.totalUnitCount = 1; progress.completedUnitCount = 0
            progress.localizedDescription = "正在识别文字"
            let ticket = await ReaderSession.startScreenshot()
            let settings = await SettingsStore.shared.settings.forAction
            var snapshot = settings; snapshot.mode = .quick
            let pipeline = TranslationPipeline().forScreenshot(ticket)
            guard !image.data.isEmpty else { throw TranslationError.invalidImage }
            let recognized = try await pipeline.recognize(image.data, settings: snapshot)
            // 2.2: 快速 reads the picture once; a second reading with every
            // language only when almost nothing was read.
            try await pipeline.probeLanguage(image.data, recognized: recognized, settings: snapshot, light: true)
            try await ReaderSession.requireScreenshot(ticket)
            SpeedLog.mark("识字", seconds: Date().timeIntervalSince(started))
            progress.completedUnitCount = 1
            let text = recognized.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw TranslationError.noText }
            if settings.source == .automatic && ChineseScreen.plan(text, settings: settings) == nil {
                try LanguageIdentification.check(text, origin: .external, enabled: settings.enabledLanguages)
            }
            await ReaderSession.rememberQuick(image.data, text: text, source: settings.source, blocks: recognized.blocks,
                                              ticket: ticket, languages: settings.actionLanguages)
            try await ReaderSession.requireScreenshot(ticket)
            return .result(value: text)
        } catch {
            var trace = TranslationDiagnostic(route: .legacyQuick, module: .quick)
            trace.failed(error)
            SpeedLog.diagnose(trace)
            SpeedLog.endRun(run)
            if error is CancellationError { throw CancellationError() }
            throw IntentTranslationWork.displayError(error)
        }
    }
}

/// 读屏快速, last step: the source and the system translation as one page
/// for 快速查看, saved in the history like any other 快速 result.
struct QuickDocumentIntent: AppIntent {
    static let title: LocalizedStringResource = "排版快速译文"
    static let description = IntentDescription("把原文和系统翻译的译文排成一页，在此操作后添加“快速查看”。")
    static let openAppWhenRun = false

    @Parameter(title: "原文") var original: String
    @Parameter(title: "译文") var translated: String?
    static var parameterSummary: some ParameterSummary { Summary("排版\(\.$translated)（原文\(\.$original)）") }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let work = try await Self.finish(original: original, translated: translated ?? "", route: "操作按钮 · 快速")
        let readerID = try await ReaderSession.presentScreenshot(work.ticket, result: work.result, image: work.sourceImage,
                                                                 store: .shared, resultCard: false).id
        let page = TranslationDocument.html(work.result, settings: work.settings, footer: work.record.summary, readerID: readerID)
        try await ReaderSession.requireScreenshot(work.ticket)
        return .result(value: IntentFile(data: page, filename: "Screenreader.html", type: .html))
    }

    /// The 快速 result from the source and the system translation, recorded
    /// in the history and the speed log.
    static func finish(original: String, translated: String, route: String,
                       using suppliedStore: SettingsStore? = nil) async throws -> IntentTranslationWork.Finished {
        let now = Date()
        let run = SpeedLog.currentRun(now: now)
        let store = await MainActor.run { suppliedStore ?? SettingsStore.shared }
        let settings = await store.settings
        let source = original.trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()
        guard !source.isEmpty else { throw IntentTranslationWork.displayError(TranslationError.emptyText) }
        let (ticket, input, ambiguous) = try await ReaderSession.claimQuick(text: source)
        defer { SpeedLog.endRun(run) }
        let output = ambiguous ? "" : translated.trimmingCharacters(in: .whitespacesAndNewlines)
        var selected = (input?.languages ?? settings.actionLanguages).applying(to: settings)
        if let input { selected.source = input.source }
        let resolved = selected.resolvingTarget(for: source, origin: .external).settings
        let mixed = ChineseScreen.plan(source, settings: resolved)
        let chinese = resolved.target == .simplifiedChinese
        let review = ChineseScreen.reviewLegacy(source: source, output: output, chinese: chinese)
        let needsRetry = output.isEmpty || review.incomplete
        // The external Translate Text action can have its own target.
        // Never describe an unchecked foreign reply as a Chinese success.
        let target: TargetLanguage? = needsRetry || chinese ? resolved.target :
            LanguageIdentification.quickSource(output, enabled: settings.enabledLanguages, origin: .external)
        // 操作按钮 set to AI without a model comes here instead (2.2).
        let note = await MainActor.run { settings.actionModule(hasAIKey: !store.apiKey(for: settings.activeID).isEmpty).note }
        var result = TranslationResult(original: source, translated: output,
            sourceLanguages: LanguageIdentification.quickSource(source, enabled: TargetLanguage.allCases, origin: .external)?.title ?? LanguageDetector.describe(source),
            target: target?.title ?? "译文", engine: "系统翻译", elapsed: now.timeIntervalSince(run.start), warning: note)
        result.mode = .quick; result.module = .quick
        result.sourceChoice = resolved.source; result.targetChoice = target
        if let mixed { result.sourceLanguages = mixed.title }
        if needsRetry {
            result.translated = output.isEmpty ? source : output
            result.localRecovery = .retry
            result.warning = output.isEmpty ? "系统没有返回文字，已保留原文。可在读屏中重新翻译。" :
                "系统返回的译文有缺漏或与原文不对应，已保留原文。可在读屏中继续翻译。"
            if ambiguous { result.warning = "连续截屏的文字相同，已保留最新原图。可在读屏中继续翻译。" }
            if output.isEmpty, let blocks = input?.blocks, !blocks.isEmpty {
                result.blocks = blocks.map { item in var block = item; block.original = item.text; return block }
            } else if let rows = review.rows {
                result.blocks = rows
                let parts = LocalTranslationPlan(source).parts
                result.translated = zip(rows, parts).map { $0.text + $1.separator }.joined()
            }
        }
        if input != nil { result.imageMode = .text }
        let recognized = run.marks["识字"]
        let record = SpeedRecord(route: route, stages: [("识字", recognized),
            ("系统翻译", recognized == nil ? nil : now.timeIntervalSince(run.lastStep))], total: Date().timeIntervalSince(run.start))
        result.recognitionSeconds = recognized
        var trace = TranslationDiagnostic(route: .legacyQuick, module: .quick, source: result.detectedSource, target: target)
        trace.ocr = recognized
        if needsRetry {
            trace.category = output.isEmpty ? .emptySystem : .incomplete
            trace.total = result.blocks?.count ?? input?.blocks.count ?? 1
            trace.failedCount = max(1, review.rows?.filter { $0.untranslated == true }.count ?? trace.total)
            trace.success = max(0, trace.total - trace.failedCount)
        }
        trace.translation = recognized == nil ? nil : now.timeIntervalSince(run.lastStep)
        trace.elapsed = record.total
        SpeedLog.diagnose(trace)
        try Task.checkCancellation()
        // Only the legacy system action is retried here, on device. A successful
        // external response never gets reissued. On iOS 18 the visible reader
        // hosts the session, including language-pack preparation.
        if #available(iOS 26, *), let input, needsRetry, output.isEmpty || result.hasMissingRows {
            let rows = output.isEmpty ? input.blocks : []
            let repaired = try await CardTranslation.quick(source, imageBlocks: rows, store: store,
                screenshotStart: run.start, note: note, snapshot: selected, previous: output.isEmpty ? nil : result.blocks,
                routeOverride: .legacyQuick, ticket: ticket)
            let saved = await MainActor.run { !repaired.incomplete && store.history.contains { $0.id == repaired.id } }
            return .init(result: repaired, settings: settings, record: CardTranslation.speed(repaired, route: .legacyQuick),
                         saved: saved, sourceImage: input.image, ticket: ticket)
        }
        let final = result
        SpeedLog.add(record)
        let saved = try await MainActor.run {
            try ReaderSession.requireScreenshot(ticket)
            return !final.incomplete && store.settings.saveRecentResult && (try? store.record(final)) != nil
        }
        return .init(result: final, settings: settings, record: record, saved: saved, sourceImage: input?.image, ticket: ticket)
    }
}

/// 2.3: 读屏快速's last step when 用通知显示结果 is on: the system
/// translation as a notification banner instead of a window.
struct QuickNotificationIntent: AppIntent {
    static let title: LocalizedStringResource = "通知快速译文"
    static let description = IntentDescription("把系统翻译的译文以通知显示：几秒后自己收起，下拉或长按通知看全文，点按打开读屏。")
    static let openAppWhenRun = false

    @Parameter(title: "原文") var original: String
    @Parameter(title: "译文") var translated: String?
    static var parameterSummary: some ParameterSummary { Summary("通知\(\.$translated)（原文\(\.$original)）") }

    func perform() async throws -> some IntentResult {
        let work = try await QuickDocumentIntent.finish(original: original, translated: translated ?? "", route: "操作按钮 · 快速 · 通知")
        do { try await ResultNotifications.post(work.result, saved: work.saved, image: work.sourceImage, ticket: work.ticket) }
        catch { throw IntentTranslationWork.displayError(error) }
        return .result()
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
        SpeedLog.diagnose(.init(route: .legacy, module: module))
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
        let ticket = ReaderSession.startScreenshot()
        try AppRouter.shared.openImage(image.data, languages: SettingsStore.shared.settings.actionLanguages, ticket: ticket)
        SpeedLog.diagnose(.init(route: .legacyImage, module: .image))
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
    /// One finished run of the 读屏 shortcut, ready to show.
    struct Finished {
        var result: TranslationResult
        var settings: AppSettings
        var record: SpeedRecord
        /// In the history, so a notification can open it.
        var saved: Bool
        var sourceImage: Data? = nil
        var ticket: UUID? = nil
    }

    /// The AI path of the 读屏 shortcut up to the result, reporting its
    /// steps (识字 → 翻译 → 排版) as it goes (2.3).
    static func action(_ data: Data, mode: ShortcutTranslationMode, parameter: IntentParameter<ShortcutTranslationMode>,
                       progress: Progress, route: String, ticket existing: UUID? = nil,
                       languages selected: ActionLanguages? = nil) async throws -> Finished {
        let ticket = await MainActor.run { existing ?? ReaderSession.startScreenshot() }
        let run = SpeedLog.currentRun()
        let store = await SettingsStore.shared
        let languages = await MainActor.run { selected ?? store.settings.actionLanguages }
        defer { SpeedLog.endRun(run) }
        let chosen = try await ShortcutTranslationMode.resolve(mode, parameter: parameter, store: store)
        progress.totalUnitCount = 3; progress.completedUnitCount = 0
        progress.localizedDescription = "正在识别文字"
        let (result, saved) = try await image(data, store: store, mode: chosen, recoveryRoute: route == "读屏弹窗" ? .screenCard : .legacy,
                                              ticket: ticket, languages: languages) {
            progress.completedUnitCount = 1; progress.localizedDescription = "正在翻译"
        }
        progress.completedUnitCount = 2; progress.localizedDescription = "正在排版"
        let settings = await store.settings
        let record = SpeedRecord(route: route, stages: [
            ("识字", result.recognitionSeconds),
            (result.proofreadText == nil ? "看图校对（同时进行）" : "看图校对", result.proofreadSeconds),
            (result.usedCache == true ? "读取缓存" : "AI 翻译", result.requestSeconds)], total: Date().timeIntervalSince(run.start))
        SpeedLog.add(record)
        return Finished(result: result, settings: settings, record: record, saved: saved, ticket: ticket)
    }

    static func displayError(_ error: Error) -> NSError {
        // Stop the shortcut with a readable error instead of sending an empty
        // success value to Quick Look, Copy, or another downstream action.
        NSError(domain: "Screenreader.Translation", code: 1,
                userInfo: [NSLocalizedDescriptionKey: error.localizedDescription])
    }

    static func image(_ data: Data, store: SettingsStore,
                      pipeline: TranslationPipeline = TranslationPipeline(), mode: TranslationMode? = nil,
                      recoveryRoute: TranslationDiagnostic.Route? = nil, ticket: UUID? = nil,
                      languages: ActionLanguages? = nil, recognized: (@Sendable () -> Void)? = nil) async throws -> (TranslationResult, Bool) {
        try await ReaderSession.requireScreenshot(ticket)
        let (base, key) = try await credentials(store: store, mode: mode)
        let settings = languages?.applying(to: base) ?? base
        let result = try await pipeline.forScreenshot(ticket).image(data, settings: settings, key: key,
                                                                    recognized: recognized, recoveryRoute: recoveryRoute)
        return try await record(result, store: store, ticket: ticket)
    }

    static func text(_ text: String, store: SettingsStore,
                     pipeline: TranslationPipeline = TranslationPipeline(), mode: TranslationMode? = nil,
                     note: String? = nil, languages: ActionLanguages? = nil,
                     ticket: UUID? = nil) async throws -> (TranslationResult, Bool) {
        try await ReaderSession.requireScreenshot(ticket)
        let (base, key) = try await credentials(store: store, mode: mode)
        let settings = languages?.applying(to: base) ?? base
        let result = try await pipeline.forScreenshot(ticket).text(text, settings: settings, key: key,
                                                                    initialWarning: note, origin: .external)
        return try await record(result, store: store, ticket: ticket)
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

    @MainActor private static func record(_ result: TranslationResult, store: SettingsStore, ticket: UUID? = nil) throws -> (TranslationResult, Bool) {
        try ReaderSession.requireScreenshot(ticket)
        var result = result
        if result.module == nil { result.module = .ai }
        var saved = !result.incomplete && store.settings.saveRecentResult
        do { try store.record(result) }
        catch {
            saved = false
            result.warning = [result.warning, "译文已生成，但翻译记录保存失败。"].compactMap { $0 }.joined(separator: "\n")
        }
        return (result, saved)
    }
}

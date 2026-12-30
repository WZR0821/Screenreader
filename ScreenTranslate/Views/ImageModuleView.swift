import SwiftUI
@preconcurrency import Translation

/// 识图: the translation placed over the picture, on a page of its own.
/// The AI model translates by default; without one, or when its request
/// fails, the system translation does it on the phone and the page says so.
@MainActor
final class ImageModuleModel: ObservableObject {
    enum Stage: Equatable { case idle, reading, translating }
    @Published private(set) var data: Data?
    @Published private(set) var image: UIImage?
    @Published private(set) var pixels: ImageOverlayPalette.Pixels?
    @Published private(set) var result: TranslationResult?
    @Published private(set) var stage = Stage.idle {
        didSet { if stage != oldValue { stageStartedAt = Date() } }
    }
    @Published private(set) var stageStartedAt = Date()
    @Published var error: String?
    /// Information, such as the switch to the system translation.
    @Published private(set) var notice: String?
    @Published private(set) var enableSuggestion: TargetLanguage?
    @Published var systemRequest: SystemTranslationRequest?
    /// 2.2: while the AI model works, the system translation puts a first
    /// translation on the picture when its languages are already on the
    /// phone; the AI translation replaces it. Shown, never recorded.
    @Published private(set) var provisional = false
    private var provisionalPass: LocalSystem.Next?
    @Published var provisionalConfiguration: TranslationSession.Configuration?
    /// Says for a moment that the AI translation has replaced the first one.
    @Published private(set) var upgraded = false
    /// 2.3: the lines found on the picture, marked on it until their
    /// translation arrives (a transition instead of a blank wait).
    @Published private(set) var recognizedBoxes: [OCRTextBox] = []
    /// 3.2: detected source language for StageWords upper-layer copy.
    @Published private(set) var detectedSourceLanguage: TargetLanguage? = nil
    private var provisionalJob: (id: UUID, recognition: OCRResult, settings: AppSettings, note: String?)?
    private var provisionalSeconds: TimeInterval?
    private var job: Task<Void, Never>?
    private(set) var jobID = UUID()
    private(set) var openID = UUID()
    private var decode: Task<Void, Never>?
    private var started = Date()
    private var recognition: TimeInterval?
    let store: SettingsStore
    let pipeline: TranslationPipeline

    init(store: SettingsStore, pipeline: TranslationPipeline = TranslationPipeline()) {
        self.store = store; self.pipeline = pipeline
    }

    var busy: Bool { stage != .idle }

    // The pipeline advances immediately. Only the scan and caption finish
    // their pass, and neither can hold back a provisional or final result.
    private var scan: OCRScan?
    @Published private var finishingPass = false
    var activeScan: OCRScan? { busy && !provisional ? scan : nil }

    func showsReading(reduceMotion: Bool) -> Bool {
        stage == .reading || (!reduceMotion && activeScan != nil && finishingPass)
    }

    /// How the picture's text runs; the AI part's 文字方向 sets it.
    var direction = OCRTextDirection.automatic

    @Published private(set) var actionLanguages: ActionLanguages?
    // Keep the visible direction paired with its last confirmed translation.
    // A failed change can be retried without publishing the candidate first.
    private var pendingLanguages: ActionLanguages?
    private var screenshotTicket: UUID?
    var languageSettings: AppSettings {
        actionLanguages?.applying(to: store.settings) ?? store.settings
    }

    func selectActionLanguages(source: SourceLanguage, target: TargetLanguage) {
        guard data != nil, actionLanguages != nil else { return }
        let requested = ActionLanguages(source: source, target: target, smart: false,
                                        keepChinese: target == .simplifiedChinese)
        translate(force: true, changingTo: requested)
    }

    func open(_ data: Data, direction: OCRTextDirection = .automatic,
              languages: ActionLanguages? = nil, ticket: UUID? = nil) {
        clear()
        actionLanguages = languages
        let id = openID
        self.direction = direction
        self.data = data
        decode = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { () -> (SourceImagePresentation?, ImageOverlayPalette.Pixels?) in
                guard !Task.isCancelled, let source = SourceImagePresentation.prepare(data),
                      !Task.isCancelled else { return (nil, nil) }
                return (source, ImageOverlayPalette.Pixels(data: source.data))
            }
            let prepared = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            self?.acceptDecoded(prepared.0, pixels: prepared.1, id: id)
        }
        translate(ticket: ticket)
    }

    func acceptDecoded(_ prepared: SourceImagePresentation?, pixels: ImageOverlayPalette.Pixels?, id: UUID) {
        guard id == openID else { return }
        image = prepared.flatMap { UIImage(data: $0.data) }
        self.pixels = pixels
        if image == nil { error = TranslationError.invalidImage.localizedDescription }
    }

    func clear() {
        supersede()
        actionLanguages = nil; screenshotTicket = nil
        data = nil; image = nil; pixels = nil; result = nil
        error = nil; notice = nil; enableSuggestion = nil
        detectedSourceLanguage = nil
        recognition = nil
    }

    func supersede() {
        openID = UUID()
        decode?.cancel()
        decode = nil
        cancel()
    }

    func cancel() {
        screenshotTicket = nil
        pendingLanguages = nil
        scan = nil
        finishingPass = false
        recognizedBoxes = []
        job?.cancel(); jobID = UUID(); stage = .idle; systemRequest = nil
        provisionalJob = nil; provisionalConfiguration = nil
        provisionalSeconds = nil; upgraded = false
        if provisional { result = nil; provisional = false }
    }

    private func acceptsScreenshot() -> Bool {
        guard ReaderSession.isCurrent(screenshotTicket) else { cancel(); return false }
        return true
    }

    func retry() {
        translate(force: true, changingTo: pendingLanguages)
    }

    func translate(force: Bool = false, ticket: UUID? = nil, changingTo requested: ActionLanguages? = nil) {
        guard let data else { return }
        cancel()
        pendingLanguages = requested
        screenshotTicket = ticket
        guard acceptsScreenshot() else { return }
        if let current = result, let saved = store.newerReview(of: current) {
            result = saved
            if actionLanguages != nil, let source = saved.sourceChoice, let target = saved.resolvedTarget {
                actionLanguages = ActionLanguages(source: source, target: target, smart: false,
                                                  keepChinese: target == .simplifiedChinese)
            }
        }
        let previous = result
        error = nil; notice = nil; enableSuggestion = nil
        let settings = requested?.applying(to: store.settings) ?? languageSettings
        let pipeline = self.pipeline.forScreenshot(ticket)
        var snapshot = settings
        // The pieces must keep their place on the picture.
        snapshot.imageOverlay = true
        if snapshot.mode == .visual { snapshot.mode = .quick }
        let key = try? store.credentials().1
        let useAI = settings.imageEngine == .ai && key != nil
        let id = jobID
        started = Date()
        scan = OCRScan(start: started)
        stageStartedAt = started
        stage = .reading
        job = Task {
            do {
                var reading = snapshot; reading.mode = .professional
                if useAI { pipeline.warmUp(snapshot) }
                let recognized: OCRResult
                if let previous, previous.preservesReaderText {
                    // The pixels and OCR cache both predate the user's corrections.
                    // Keep the same source and geometry even after a language change.
                    recognized = OCRResult(text: previous.original, languages: previous.sourceLanguages,
                        lowConfidence: false, rawText: previous.original,
                        blocks: ReaderRetranslation.savedInput(previous))
                } else {
                    recognized = try await pipeline.recognize(data, settings: reading, direction: direction,
                                                               protecting: previous)
                    try await pipeline.probeLanguage(data, recognized: recognized, settings: snapshot)
                }
                #if DEBUG
                if DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-ocr-delay") {
                    try await Task.sleep(for: .milliseconds(3200))
                }
                #endif
                try Task.checkCancellation()
                guard id == jobID, acceptsScreenshot() else { return }
                guard !recognized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationError.noText }
                recognition = Date().timeIntervalSince(started)
                if result == nil {
                    detectedSourceLanguage = snapshot.source.targetLanguage
                        ?? LanguageIdentification.quickSource(recognized.text, enabled: snapshot.enabledLanguages, origin: .external)
                }
                recognizedBoxes = recognized.lines.map { OCRTextBox(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
                    .filter(\.isValid)
                scan?.recognized = Date()
                finishingPass = true
                stage = .translating
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(OCRScan.finish))
                    guard self?.jobID == id else { return }
                    self?.finishingPass = false
                }
                if useAI, let key {
                    startProvisional(recognized, settings: snapshot, id: id)
                    do {
                        var value = try await pipeline.recognizedText(recognized, settings: snapshot, key: key, forceRefresh: force)
                        try Task.checkCancellation()
                        guard id == jobID, acceptsScreenshot() else { return }
                        value.recognitionSeconds = recognition
                        value.elapsed = Date().timeIntervalSince(started)
                        finish(value)
                        return
                    } catch is CancellationError { throw CancellationError() }
                    catch let failure as TranslationError where failure.stopsImageTranslation { throw failure }
                    catch {
                        try Task.checkCancellation()
                        guard id == jobID, acceptsScreenshot() else { return }
                        if result != nil && !provisional { throw error }
                        notice = "AI 翻译没有完成，已改用系统翻译。原因：\(error.localizedDescription)"
                        // The first translation is already on the picture: keep it.
                        if provisional, var value = result, id == jobID {
                            provisionalJob = nil; provisionalConfiguration = nil
                            value.elapsed = Date().timeIntervalSince(started)
                            provisional = false
                            finish(value); return
                        }
                        provisionalJob = nil; provisionalConfiguration = nil
                    }
                } else if settings.imageEngine == .ai {
                    notice = "还没有设置 AI 大模型，这次用系统翻译。"
                }
                let languageNote = settings.source == .automatic
                    ? try LanguageIdentification.check(recognized.text, origin: .external, enabled: settings.enabledLanguages) : nil
                #if DEBUG
                if DebugFixtures.enabled {
                    if ProcessInfo.processInfo.arguments.contains("--fixture-system-progress") {
                        systemRequest = SystemTranslationRequest(id: id, text: recognized.text, settings: snapshot,
                            started: started, warning: nil, recognitionSeconds: recognition, recognition: recognized)
                        return
                    }
                    let blocks = recognized.blocks.map { block -> ReadingBlock in
                        var value = block; value.original = block.text
                        value.text = DebugFixtures.quickTranslation(block.text, target: snapshot.target); return value
                    }
                    var value = TranslationResult(original: recognized.text, translated: blocks.map(\.text).joined(separator: "\n\n"),
                        sourceLanguages: recognized.languages, target: snapshot.target.title, engine: "系统翻译", elapsed: 0.1, warning: nil)
                    value.blocks = blocks; value.mode = .quick; value.imageMode = .text
                    value.sourceChoice = snapshot.source; value.targetChoice = snapshot.target
                    value.targetNote = languageNote
                    recognized.applyNotices(to: &value)
                    finish(value); return
                }
                #endif
                #if targetEnvironment(simulator)
                throw TranslationError.systemUnavailable
                #else
                let resolution = snapshot.resolvingTarget(for: recognized.text, origin: .external)
                systemRequest = SystemTranslationRequest(id: id, text: recognized.text, settings: resolution.settings, started: started,
                    warning: nil,
                    recognitionSeconds: recognition, readingBlocks: recognized.blocks,
                    targetNote: LanguageIdentification.joined(languageNote, resolution.note), route: .image,
                    recognition: recognized)
                #endif
            } catch is CancellationError {
                if id == jobID { cancel() }
            } catch {
                guard id == jobID, acceptsScreenshot() else { return }
                if provisional, let first = result, !first.incomplete {
                    notice = "AI 翻译没有完成，已保留系统译文。原因：\(error.localizedDescription)"
                    finish(first)
                    return
                }
                provisionalJob = nil; provisionalConfiguration = nil
                if case TranslationError.languageNotEnabled(let language) = error { enableSuggestion = language }
                self.error = error.localizedDescription; stage = .idle
            }
        }
    }

    private func startProvisional(_ recognized: OCRResult, settings: AppSettings, id: UUID) {
        guard result == nil, !recognized.blocks.isEmpty else { return }
        let resolution = settings.resolvingTarget(for: recognized.text, origin: .external)
        provisionalPass = nil
        provisionalJob = (id, recognized, resolution.settings, resolution.note)
        #if DEBUG
        if DebugFixtures.enabled {
            // Substitute only the system replies. Use the same OCR cell IDs,
            // literal filenames and untouched numeric cells as on the phone.
            if ProcessInfo.processInfo.arguments.contains("--fixture-provisional") {
                let plan = LocalImageTranslationPlan(recognized.blocks)
                var responses: [Int: String] = [:]
                for row in plan.translationRequests {
                    let reply = DebugFixtures.quickTranslation(row.text, target: resolution.settings.target)
                    responses[row.index] = plan.filenames.restored(reply, id: row.index)
                }
                guard let blocks = try? plan.restored(responses) else { return }
                applyProvisional(SystemTranslationOutput(text: blocks.map(\.text).joined(separator: "\n\n"), preparationSeconds: 0,
                                                         translationSeconds: 0.1, blocks: blocks), for: id)
            }
            return
        }
        #endif
        #if !targetEnvironment(simulator)
        let source = (try? LocalLanguage.resolve(recognized.text, settings: resolution.settings, origin: .external)) ?? resolution.settings.source.targetLanguage ?? LanguageIdentification.quickSource(recognized.text, enabled: resolution.settings.enabledLanguages, origin: .external)
        provisionalConfiguration = .init(source: source.map { Locale.Language(identifier: $0.languageCode) },
                                         target: Locale.Language(identifier: resolution.settings.target.languageCode))
        #endif
    }

    /// Runs in the page's `.translationTask`: only with languages already on
    /// the phone, so iOS never asks anything while the AI model works.
    func runProvisional(_ session: TranslationSession) async {
        guard let job = provisionalJob, job.id == jobID, result == nil else { return }
        if ChineseScreen.plan(job.recognition.text, settings: job.settings) != nil {
            let request = SystemTranslationRequest(id: job.id, text: job.recognition.text, settings: job.settings,
                started: Date(), warning: nil, recognitionSeconds: nil, readingBlocks: job.recognition.blocks, route: .image)
            do {
                let result = try await LocalSystem.translate(request, session: session, continuing: provisionalPass)
                try Task.checkCancellation()
                guard result.blocks?.contains(where: { $0.untranslated == true }) != true else { return }
                applyProvisional(result, for: job.id)
            } catch let next as LocalSystem.Next {
                guard !Task.isCancelled, provisionalJob?.id == job.id, job.id == jobID, result == nil else { return }
                provisionalPass = next
                provisionalConfiguration = next.configuration
            } catch { /* The primary AI operation still owns the final result. */ }
            return
        }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let availability = LanguageAvailability()
            let target = Locale.Language(identifier: job.settings.target.languageCode)
            let source = job.settings.source.targetLanguage ?? LanguageIdentification.quickSource(job.recognition.text, enabled: job.settings.enabledLanguages, origin: .external)
            guard let source, source != job.settings.target,
                  await availability.status(from: Locale.Language(identifier: source.languageCode), to: target) == .installed else { return }
            try Task.checkCancellation()
            guard provisionalJob?.id == job.id, jobID == job.id else { return }
            let plan = LocalImageTranslationPlan(job.recognition.blocks)
            var responses: [Int: String] = [:]
            for try await response in session.translate(batch: plan.translationRequests.map {
                TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.index)) }) {
                try Task.checkCancellation()
                guard provisionalJob?.id == job.id, jobID == job.id else { return }
                guard let raw = response.clientIdentifier, let index = Int(raw) else { continue }
                responses[index] = plan.filenames.restored(response.targetText, id: index)
            }
            let blocks = try plan.restored(responses)
            applyProvisional(SystemTranslationOutput(text: blocks.map(\.text).joined(separator: "\n\n"), preparationSeconds: 0,
                translationSeconds: ProcessInfo.processInfo.systemUptime - started, blocks: blocks), for: job.id)
        } catch {}
    }

    /// Shows the system translation until the AI one arrives.
    func applyProvisional(_ output: SystemTranslationOutput, for id: UUID) {
        guard let job = provisionalJob, job.id == id, id == jobID, stage == .translating, result == nil,
              !output.text.allSatisfy(\.isWhitespace), output.recovery == nil,
              output.blocks?.contains(where: { $0.untranslated == true }) != true,
              acceptsScreenshot() else { return }
        var value = TranslationResult(original: job.recognition.text, translated: TranslationFormatting.normalized(output.text),
            sourceLanguages: ChineseScreen.plan(job.recognition.text, settings: job.settings)?.title ?? LanguageDetector.describe(job.recognition.text), target: job.settings.target.title, engine: "系统翻译",
            elapsed: Date().timeIntervalSince(started), warning: output.warning)
        value.blocks = output.blocks; value.mode = .quick; value.imageMode = .text; value.module = .image
        value.recognitionSeconds = recognition; value.requestSeconds = output.translationSeconds
        value.targetNote = job.note
        value.localRecovery = output.recovery
        job.recognition.applyNotices(to: &value)
        value.sourceChoice = job.settings.source; value.targetChoice = job.settings.target
        provisionalSeconds = Date().timeIntervalSince(started)
        provisional = true
        result = value
    }

    func completeSystem(_ id: UUID, outcome: Result<SystemTranslationOutput, Error>) {
        guard let request = systemRequest, id == jobID, id == request.id, acceptsScreenshot() else { return }
        systemRequest = nil
        switch outcome {
        case .success(let output):
            var value = TranslationResult(original: request.text, translated: TranslationFormatting.normalized(output.text),
                sourceLanguages: ChineseScreen.plan(request.text, settings: request.settings)?.title ?? (request.settings.source == .automatic ? LanguageDetector.describe(request.text) : request.settings.source.title),
                target: request.settings.target.title, engine: "系统翻译", elapsed: Date().timeIntervalSince(started), warning: LanguageIdentification.joined(request.warning, output.warning))
            value.blocks = output.blocks; value.mode = .quick; value.imageMode = .text
            value.localRecovery = output.recovery
            value.recognitionSeconds = request.recognitionSeconds
            value.preparationSeconds = output.preparationSeconds; value.requestSeconds = output.translationSeconds
            value.sourceChoice = request.settings.source; value.targetChoice = request.settings.target
            value.targetNote = request.targetNote
            if let recognition = request.recognition {
                recognition.applyNotices(to: &value)
            } else if request.previous != nil, let result {
                value.retainRecognition(from: result)
                value.hasReviewedSource = result.hasReviewedSource
            }
            finish(value)
        case .failure(let failure):
            stage = .idle
            error = failure is CancellationError ? "系统翻译已取消，可以重试。" : "系统翻译未完成：\(failure.localizedDescription)"
        }
    }

    private func finish(_ value: TranslationResult) {
        guard acceptsScreenshot() else { return }
        // Only the initial automatic run belongs to the shortcut. Later
        // edits are explicit work on this image, with its own languages.
        screenshotTicket = nil
        var value = value
        let previous = provisional ? nil : result
        let blank = value.translated.allSatisfy(\.isWhitespace)
        if blank || value.incomplete, let current = result, !current.incomplete || pendingLanguages != nil {
            if provisional {
                value = current
                notice = "AI 译文不完整，已保留完整的系统译文。"
            } else {
                let reason = ProfessionalLayout.numberMismatchWarning(for: value.blocks ?? [])
                error = (reason ?? "") + "新译文不完整，已保留原译文和翻译方向。可以重试。"
                stage = .idle
                return
            }
        } else if blank {
            error = "没有收到可显示的译文，请重试。"
            stage = .idle
            return
        }
        value.module = .image
        if let previous, previous.preservesReaderText {
            value.retainReviewedSource(from: previous)
            value.retainRecognition(from: previous)
        }
        upgraded = provisional && value.engine != "系统翻译"
        provisional = false; provisionalJob = nil; provisionalConfiguration = nil
        let run = SpeedLog.recentRun()
        SpeedLog.add(SpeedRecord(route: run == nil ? "App · 识图" : "操作按钮 · 识图", stages: [
            ("识字", value.recognitionSeconds), ("系统译文先出", upgraded ? provisionalSeconds : nil),
            (value.engine == "系统翻译" ? "系统翻译" : "AI 翻译", value.requestSeconds)],
            total: Date().timeIntervalSince(run?.start ?? started)))
        if let run { SpeedLog.endRun(run) }
        provisionalSeconds = nil
        if upgraded {
            let id = jobID
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard self?.jobID == id else { return }
                self?.upgraded = false
            }
        }
        do {
            if let previous, !previous.incomplete, actionLanguages != nil || previous.preservesReaderText {
                value.id = previous.id
                value = try store.commitRevision(value, replacing: previous)
            } else {
                try store.record(value)
            }
        } catch TranslationError.reviewConflict {
            if let previous, let saved = store.newerReview(of: previous) { result = saved }
            error = TranslationError.reviewConflict.localizedDescription
            stage = .idle
            return
        } catch { value.warning = [value.warning, "译文已生成，但翻译记录保存失败。"].compactMap { $0 }.joined(separator: "\n") }
        if let pendingLanguages { actionLanguages = pendingLanguages }
        pendingLanguages = nil
        detectedSourceLanguage = value.sourceChoice?.targetLanguage ?? value.detectedSource
        result = value; stage = .idle
    }

    func applyReview(_ updated: TranslationResult, expected: TranslationResult) throws {
        guard !busy, !provisional, result == expected else { throw TranslationError.reviewConflict }
        do {
            let saved = try store.commitRevision(updated, replacing: expected, fromReader: true)
            if !saved.incomplete, saved.manuallyTranslated == true,
               let source = saved.sourceChoice, let target = saved.resolvedTarget {
                // The confirmed direction belongs to this picture. Opening
                // the next one replaces it with that picture's own settings.
                actionLanguages = ActionLanguages(source: source, target: target, smart: false,
                                                  keepChinese: target == .simplifiedChinese)
                pendingLanguages = nil
                detectedSourceLanguage = source.targetLanguage ?? saved.detectedSource
                error = nil
                notice = nil
            }
            result = saved
        }
        catch TranslationError.reviewConflict {
            if let saved = store.history.first(where: { $0.id == expected.id }) { result = saved }
            throw TranslationError.reviewConflict
        }
    }

    func retryMissing() {
        guard let result, result.hasMissingRows, !busy, let target = result.resolvedTarget else { return }
        var settings = languageSettings
        settings.source = result.sourceChoice ?? .automatic
        settings.target = target
        cancel()
        started = Date()
        stage = .translating
        systemRequest = .init(id: jobID, text: result.original, settings: settings, started: started,
                              warning: nil, recognitionSeconds: result.recognitionSeconds,
                              readingBlocks: TranslationReview.sourceBlocks(in: result), targetNote: result.targetNote,
                              route: .image, previous: result.blocks, preparePack: result.needsLanguagePack)
    }

    func enableSuggestedLanguage() {
        guard let language = enableSuggestion else { return }
        do { try store.change { $0.enabledLanguages.append(language) } }
        catch { self.error = error.localizedDescription; return }
        retry()
    }

    /// The picture with the translation on it, for sharing.
    func renderedImage() async -> UIImage? {
        guard let image, let result else { return nil }
        let items = ImageTranslationLayout.items(in: result)
        let pixels = self.pixels
        let scene = await Task.detached(priority: .userInitiated) {
            ImageOverlayScene.prepare(pixels: pixels, items: items)
        }.value
        guard !Task.isCancelled, self.result == result, self.image === image else { return nil }
        return ImageTranslationCanvasView.render(image: image, items: items, pixels: pixels, scene: scene,
            original: false, reader: store.settings.reader, target: result.target)
    }
}

extension ImageTranslationCanvasView {
    static func render(image: UIImage, items: [ImageTranslationLayout.Item], pixels: ImageOverlayPalette.Pixels?,
                       scene: ImageOverlayScene, original: Bool, reader: ReaderPreferences, target: String,
                       maxWidth: CGFloat = 1_400, maxHeight: CGFloat = 8192) -> UIImage {
        let width = min(image.size.width, maxWidth, maxHeight * image.size.width / max(1, image.size.height))
        let size = CGSize(width: width, height: width * image.size.height / max(1, image.size.width))
        let canvas = ImageTranslationCanvasView(frame: CGRect(origin: .zero, size: size))
        canvas.immediate = true; canvas.preparedScene = scene
        canvas.configure(image: image, pixels: pixels, items: items, original: original,
                         reader: reader, target: target, enabled: false, tapped: { _ in })
        canvas.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { canvas.layer.render(in: $0.cgContext) }
    }
}

private extension TranslationError {
    /// Failures the system translation would meet as well.
    var stopsImageTranslation: Bool {
        switch self {
        case .unsupportedLanguage, .languageNotEnabled, .noText, .emptyText, .tooMuchText, .invalidImage, .imageTooLarge: return true
        default: return false
        }
    }
}

extension ResultContent {
    // Both image readers must submit through the model that owns the
    // screenshot, including its confirmed language pair and retry state.
    static func imageReader(_ result: TranslationResult, model: ImageModuleModel, store: SettingsStore,
                            onRetranslate: @escaping () -> Void) -> ResultContent {
        ResultContent(result: result, store: store, compactHeading: true, isWorking: model.busy,
                      onRetranslate: onRetranslate, sourceImageData: model.data, direction: model.direction,
                      onLanguageChange: { try model.applyReview($1, expected: $0) })
    }
}

struct ImageModulePage: View {
    @Environment(\.readerReduceMotion) private var reducedMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject var model: ImageModuleModel
    @ObservedObject var store: SettingsStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsOriginal = false
    @State private var showReader = false
    @State private var retranslateAfterReader = false
    @State private var sharing = false
    @State private var shareFailed = false
    @State private var lookingUp = false
    @State private var review: TranslationReviewSelection?
    @State private var shared: SharedImage?
    @State private var shareBounce = 0

    struct SharedImage: Identifiable { let id = UUID(); let image: Image }

    var body: some View {
        NavigationStack {
            Group {
                if let image = model.image {
                    ZoomedTranslationImage(image: image, pixels: model.pixels,
                        items: model.result.map { ImageTranslationLayout.items(in: $0) } ?? [],
                        original: showsOriginal || model.result == nil, reader: store.settings.reader,
                        target: model.result?.target ?? "", enabled: !model.busy,
                        scan: model.activeScan, highlights: model.recognizedBoxes) { item in
                        if let result = model.result { review = .init(result: result, blockID: item.blockID, imageItem: item) }
                    }
                    .id(model.openID)
                    // The zoom view inside keeps its own identifier, imageTranslationZoom.
                } else if model.error == nil {
                    ReaderLoading(title: "正在准备原图").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                }
            }
            .background(Theme.background.ignoresSafeArea())
            // A light tap when the translation lands on the picture.
            .sensoryFeedback(.impact(weight: .light), trigger: model.result?.translated) { old, new in old == nil && new != nil }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .navigationTitle("识图").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { model.cancel(); dismiss() }.accessibilityIdentifier("closeImageModule")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(showsOriginal ? "显示译文" : "查看原图") { showsOriginal.toggle() }
                        .disabled(model.result == nil).accessibilityIdentifier("imageModuleOriginalToggle")
                }
            }
            .translationTask(model.provisionalConfiguration) { session in await model.runProvisional(session) }
            .sheet(item: $model.systemRequest) { request in
                SystemTranslationView(request: request, completed: { model.completeSystem($0, outcome: $1) }, cancel: model.cancel)
                    .presentationDragIndicator(.visible).sheetCorners().imageHandoffPresentation()
            }
            .alert("无法生成分享图片，请重试", isPresented: $shareFailed) { Button("好") {} }
            .sheet(isPresented: $showReader, onDismiss: {
                guard retranslateAfterReader, router.pendingImage == nil else { return }
                retranslateAfterReader = false
                model.translate(force: true)
            }) {
                if let result = model.result {
                    NavigationStack {
                        ScrollView {
                            ResultContent.imageReader(result, model: model, store: store) {
                                retranslateAfterReader = true; showReader = false
                            }
                                .padding(20)
                        }.pageBackground(Theme.canvas).navigationTitle("阅读").navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showReader = false } } }
                    }.environment(\.appTheme, theme).readerSheet().imageHandoffPresentation()
                }
            }
            .sheet(isPresented: $lookingUp) {
                if let result = model.result {
                    DictionaryLookupSheet(text: result.original, store: store).environment(\.appTheme, theme)
                        .presentationDetents([.medium, .large]).imageHandoffPresentation()
                }
            }
            .sheet(item: $review) { selection in
                TranslationBlockReviewView(selection: selection, imageData: model.data, store: store, pipeline: model.pipeline) { expected, updated in
                    try model.applyReview(updated, expected: expected)
                }.readerSheet().imageHandoffPresentation(editor: true)
            }
            .sheet(item: $shared) { item in
                ShareSheetContent(image: item.image).presentationDetents([.medium]).imageHandoffPresentation()
            }
        }
        .environment(\.appTheme, theme)
        .onChange(of: router.pendingImage?.id, initial: true) { _, id in
            guard id != nil, router.pendingImage?.id == id else { return }
            shareFailed = false
            retranslateAfterReader = false
            if review == nil && !router.hasEditor { model.supersede() }
        }
        .onChange(of: router.readyImage, initial: true) { _, id in
            guard let id, review == nil, let request = router.consumeImage(id) else { return }
            showsOriginal = false
            model.open(request.data, direction: model.direction, languages: request.actionLanguages, ticket: request.screenshotTicket)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if model.busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(model.showsReading(reduceMotion: reducedMotion) ? "正在识别文字" : (model.provisional ? "先显示系统译文，AI 译文稍后替换" : "正在翻译"))
                        .font(.subheadline)
                        .accessibilityIdentifier("imageModuleProgress")
                    Spacer()
                    Button("取消") { model.cancel() }.accessibilityIdentifier("cancelImageModule")
                }
            } else if model.data != nil, model.result == nil, model.error == nil {
                HStack {
                    Text("翻译已取消").foregroundStyle(.secondary)
                    Spacer()
                    Button("继续翻译") { model.translate() }
                        .buttonStyle(.bordered).accessibilityIdentifier("resumeImageTranslation")
                }
            }
            if let error = model.error {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error).font(.subheadline).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("imageModuleError")
                    HStack {
                        if let language = model.enableSuggestion {
                            Button("开启\(language.title)并翻译") { model.enableSuggestedLanguage() }
                                .buttonStyle(LinePrimaryButtonStyle(height: 44, cornerRadius: 16, fontSize: 16, variant: .primary, fullWidth: false))
                                .accessibilityIdentifier("enableLanguageButton")
                        }
                        if let data = model.data {
                            Button("重试") {
                                if model.image == nil { model.open(data, direction: model.direction) }
                                else { model.translate(force: true) }
                            }.buttonStyle(.bordered).accessibilityIdentifier("retryImageModule")
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.upgraded {
                Label { Text("已换成 AI 译文").foregroundStyle(.secondary) } icon: {
                    Image(systemName: "sparkles").foregroundStyle(theme.accent)
                }.font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("imageModuleUpgraded")
            }
            if let notice = model.notice {
                Label(notice, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("imageModuleNotice")

            }
            // 2.3.1: what 自动识别 guessed (a language that is off or has no
            // setting), as in the other modules. 3.0.0 (52): routine remarks are left out.
            if let note = model.result?.cardNotices.note {
                Label(note, systemImage: "arrow.triangle.branch").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("imageModuleTargetNote")

            }
            if let warning = model.result?.cardNotices.inline {
                Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.result?.hasMissingRows == true && model.result?.localRecovery != .changeLanguage && !model.busy {
                Button(model.result?.needsLanguagePack == true ? "准备语言包并续译" : "重试未译部分") { model.retryMissing() }
            }
            if model.result != nil && !model.provisional {
                // One VStack, so the buttons and the hint come and go as one.
                VStack(spacing: 10) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0),
                                              count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 6) {
                        barButton("阅读", image: "text.alignleft", id: "imageModuleRead") { showReader = true }
                        barButton("查词", image: "character.book.closed", id: "imageModuleLookUp") { lookingUp = true }
                        barButton("重新翻译", image: "arrow.clockwise", id: "imageModuleRetranslate") { model.translate(force: true) }
                        barButton("分享", image: "square.and.arrow.up", id: "imageModuleShare", bounce: shareBounce) {
                            shareBounce += 1
                            guard !sharing else { return }
                            sharing = true
                            let id = model.openID
                            Task {
                                defer { sharing = false }
                                let image = await model.renderedImage()
                                guard id == model.openID, router.pendingImage == nil else { return }
                                if let image { shared = .init(image: Image(uiImage: image)) }
                                else { shareFailed = true }
                            }
                        }
                    }.disabled(model.busy || sharing)
                    if !typeSize.isAccessibilitySize {
                        Text("双指缩放 · 点按译文核对").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 10).floatingBar()
            .transaction { $0.animation = nil }
    }

    private func barButton(_ title: String, image: String, id: String, bounce: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(spacing: 3))
            layout {
                Image(systemName: image).font(.body)
                    .symbolEffect(.bounce, value: reducedMotion ? 0 : bounce)
                Text(title).font(.caption2).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(PressableStyle()).foregroundStyle(theme.accent).accessibilityIdentifier(id)
    }
}

private struct ShareSheetContent: View {
    let image: Image
    var body: some View {
        VStack(spacing: 16) {
            image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12)).padding(.horizontal, 24)
            ShareLink(item: image, preview: SharePreview("读屏识图", image: image)) {
                Label("分享带译文的图片", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(LinePrimaryButtonStyle(height: 58, cornerRadius: 20, fontSize: 19, variant: .primary, fullWidth: true))
            .padding(.horizontal, 24)
        }.padding(.vertical, 24)
    }
}

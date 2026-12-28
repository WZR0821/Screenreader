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
    private var jobID = UUID()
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

    func open(_ data: Data, direction: OCRTextDirection = .automatic) {
        clear()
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
        translate()
    }

    func acceptDecoded(_ prepared: SourceImagePresentation?, pixels: ImageOverlayPalette.Pixels?, id: UUID) {
        guard id == openID else { return }
        image = prepared.flatMap { UIImage(data: $0.data) }
        self.pixels = pixels
        if image == nil { error = TranslationError.invalidImage.localizedDescription }
    }

    func clear() {
        supersede()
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
        scan = nil
        finishingPass = false
        recognizedBoxes = []
        job?.cancel(); jobID = UUID(); stage = .idle; systemRequest = nil
        provisionalJob = nil; provisionalConfiguration = nil
        provisionalSeconds = nil; upgraded = false
        if provisional { result = nil; provisional = false }
    }

    func translate(force: Bool = false) {
        guard let data else { return }
        cancel()
        error = nil; notice = nil; enableSuggestion = nil
        let settings = store.settings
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
                let recognized = try await pipeline.recognize(data, settings: reading, direction: direction)
                #if DEBUG
                if DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-ocr-delay") {
                    try await Task.sleep(for: .milliseconds(3200))
                }
                #endif
                try await pipeline.probeLanguage(data, recognized: recognized, settings: snapshot)
                try Task.checkCancellation()
                guard id == jobID else { return }
                guard !recognized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationError.noText }
                recognition = Date().timeIntervalSince(started)
                detectedSourceLanguage = snapshot.source.targetLanguage
                    ?? LanguageIdentification.quickSource(recognized.text, enabled: snapshot.enabledLanguages, origin: .external)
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
                        guard id == jobID else { return }
                        value.recognitionSeconds = recognition
                        value.elapsed = Date().timeIntervalSince(started)
                        finish(value)
                        return
                    } catch is CancellationError { throw CancellationError() }
                    catch let failure as TranslationError where failure.stopsImageTranslation { throw failure }
                    catch {
                        try Task.checkCancellation()
                        guard id == jobID else { return }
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
            } catch {
                guard id == jobID else { return }
                if case TranslationError.languageNotEnabled(let language) = error { enableSuggestion = language }
                self.error = error.localizedDescription; stage = .idle
            }
        }
    }

    private func startProvisional(_ recognized: OCRResult, settings: AppSettings, id: UUID) {
        guard !recognized.blocks.isEmpty else { return }
        let resolution = settings.resolvingTarget(for: recognized.text, origin: .external)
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
        let source = resolution.settings.source.targetLanguage ?? LanguageIdentification.quickSource(recognized.text, enabled: resolution.settings.enabledLanguages, origin: .external)
        provisionalConfiguration = .init(source: source.map { Locale.Language(identifier: $0.languageCode) },
                                         target: Locale.Language(identifier: resolution.settings.target.languageCode))
        #endif
    }

    /// Runs in the page's `.translationTask`: only with languages already on
    /// the phone, so iOS never asks anything while the AI model works.
    func runProvisional(_ session: TranslationSession) async {
        guard let job = provisionalJob, job.id == jobID, result == nil else { return }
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
        guard let job = provisionalJob, job.id == id, id == jobID, stage == .translating, result == nil else { return }
        var value = TranslationResult(original: job.recognition.text, translated: TranslationFormatting.normalized(output.text),
            sourceLanguages: LanguageDetector.describe(job.recognition.text), target: job.settings.target.title, engine: "系统翻译",
            elapsed: Date().timeIntervalSince(started), warning: output.warning)
        value.blocks = output.blocks; value.mode = .quick; value.imageMode = .text; value.module = .image
        value.recognitionSeconds = recognition; value.requestSeconds = output.translationSeconds
        value.targetNote = job.note
        job.recognition.applyNotices(to: &value)
        value.sourceChoice = job.settings.source; value.targetChoice = job.settings.target
        provisionalSeconds = Date().timeIntervalSince(started)
        provisional = true
        result = value
    }

    func completeSystem(_ id: UUID, outcome: Result<SystemTranslationOutput, Error>) {
        guard let request = systemRequest, id == jobID, id == request.id else { return }
        systemRequest = nil
        switch outcome {
        case .success(let output):
            var value = TranslationResult(original: request.text, translated: TranslationFormatting.normalized(output.text),
                sourceLanguages: request.settings.source == .automatic ? LanguageDetector.describe(request.text) : request.settings.source.title,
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
        var value = value
        value.module = .image
        upgraded = provisional && value.engine != "系统翻译"
        provisional = false; provisionalJob = nil; provisionalConfiguration = nil
        let run = SpeedLog.recentRun()
        SpeedLog.add(SpeedRecord(route: run == nil ? "App · 识图" : "操作按钮 · 识图", stages: [
            ("识字", value.recognitionSeconds), ("系统译文先出", upgraded ? provisionalSeconds : nil),
            (value.engine == "系统翻译" ? "系统翻译" : "AI 翻译", value.requestSeconds)],
            total: Date().timeIntervalSince(run?.start ?? started)))
        if run != nil { SpeedLog.endRun() }
        provisionalSeconds = nil
        if upgraded {
            let id = jobID
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard self?.jobID == id else { return }
                self?.upgraded = false
            }
        }
        do { try store.record(value) }
        catch { value.warning = [value.warning, "译文已生成，但翻译记录保存失败。"].compactMap { $0 }.joined(separator: "\n") }
        result = value; stage = .idle
    }

    func applyReview(_ updated: TranslationResult, expected: TranslationResult) throws {
        guard !busy, !provisional, result == expected else { throw TranslationError.reviewConflict }
        do { result = try store.commitRevision(updated, replacing: expected) }
        catch TranslationError.reviewConflict {
            if let saved = store.history.first(where: { $0.id == expected.id }) { result = saved }
            throw TranslationError.reviewConflict
        }
    }

    func retryMissing() {
        guard let result, result.hasMissingRows, !busy, let target = result.resolvedTarget else { return }
        var settings = store.settings
        settings.source = result.sourceChoice ?? .automatic
        settings.target = target
        cancel()
        started = Date()
        stage = .translating
        systemRequest = .init(id: jobID, text: result.original, settings: settings, started: started,
                              warning: nil, recognitionSeconds: result.recognitionSeconds,
                              readingBlocks: TranslationReview.sourceBlocks(in: result), targetNote: result.targetNote,
                              route: .image, previous: result.blocks)
    }

    func enableSuggestedLanguage() {
        guard let language = enableSuggestion else { return }
        do { try store.change { $0.enabledLanguages.append(language) } }
        catch { self.error = error.localizedDescription; return }
        translate()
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
                        original: showsOriginal || model.result == nil || model.activeScan != nil, reader: store.settings.reader,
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
                            ResultContent(result: result, store: store, compactHeading: true, isWorking: model.busy,
                                onRetranslate: { retranslateAfterReader = true; showReader = false },
                                sourceImageData: model.data, direction: model.direction,
                                onLanguageChange: { try model.applyReview($1, expected: $0) })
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
            model.open(request.data, direction: model.direction)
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
                Button("重试未译部分") { model.retryMissing() }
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

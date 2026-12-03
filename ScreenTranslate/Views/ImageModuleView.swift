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
    @Published private(set) var stage = Stage.idle
    @Published var error: String?
    /// Information, such as the switch to the system translation.
    @Published private(set) var notice: String?
    @Published private(set) var enableSuggestion: TargetLanguage?
    @Published var systemRequest: SystemTranslationRequest?
    private var job: Task<Void, Never>?
    private var jobID = UUID()
    private var started = Date()
    private var recognition: TimeInterval?
    let store: SettingsStore
    let pipeline: TranslationPipeline

    init(store: SettingsStore, pipeline: TranslationPipeline = TranslationPipeline()) {
        self.store = store; self.pipeline = pipeline
    }

    var busy: Bool { stage != .idle }

    /// How the picture's text runs; the AI part's 文字方向 sets it.
    var direction = OCRTextDirection.automatic

    func open(_ data: Data, direction: OCRTextDirection = .automatic) {
        cancel()
        self.direction = direction
        self.data = data; image = nil; pixels = nil; result = nil; error = nil; notice = nil; enableSuggestion = nil
        Task {
            let prepared = await Task.detached(priority: .userInitiated) { () -> (SourceImagePresentation?, ImageOverlayPalette.Pixels?) in
                let presentation = SourceImagePresentation.prepare(data)
                return (presentation, presentation.flatMap { ImageOverlayPalette.Pixels(data: $0.data) })
            }.value
            guard self.data == data else { return }
            image = prepared.0.flatMap { UIImage(data: $0.data) }; pixels = prepared.1
            if image == nil { error = TranslationError.invalidImage.localizedDescription }
        }
        translate()
    }

    func cancel() {
        job?.cancel(); jobID = UUID(); stage = .idle; systemRequest = nil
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
        started = Date(); stage = .reading
        job = Task {
            do {
                var reading = snapshot; reading.mode = .professional
                if useAI { pipeline.warmUp(snapshot) }
                let recognized = try await pipeline.recognize(data, settings: reading, direction: direction)
                try await pipeline.probeLanguage(data, recognized: recognized, settings: snapshot)
                try Task.checkCancellation()
                guard id == jobID else { return }
                guard !recognized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationError.noText }
                recognition = Date().timeIntervalSince(started)
                stage = .translating
                if useAI, let key {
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
                    catch { notice = "AI 翻译没有完成，已改用系统翻译。原因：\(error.localizedDescription)" }
                } else if settings.imageEngine == .ai {
                    notice = "还没有设置 AI 大模型，这次用系统翻译。"
                }
                if settings.source == .automatic {
                    try LanguageIdentification.check(recognized.text, origin: .external, enabled: settings.enabledLanguages)
                }
                #if DEBUG
                if DebugFixtures.enabled {
                    let blocks = recognized.blocks.map { block -> ReadingBlock in
                        var value = block; value.original = block.text
                        value.text = DebugFixtures.quickTranslation(block.text, target: snapshot.target); return value
                    }
                    var value = TranslationResult(original: recognized.text, translated: blocks.map(\.text).joined(separator: "\n\n"),
                        sourceLanguages: recognized.languages, target: snapshot.target.title, engine: "系统翻译", elapsed: 0.1, warning: nil)
                    value.blocks = blocks; value.mode = .quick; value.imageMode = .text
                    finish(value); return
                }
                #endif
                #if targetEnvironment(simulator)
                throw TranslationError.systemUnavailable
                #else
                let resolution = snapshot.resolvingTarget(for: recognized.text, origin: .external)
                systemRequest = SystemTranslationRequest(id: id, text: recognized.text, settings: resolution.settings, started: started,
                    warning: recognized.lowConfidence ? "部分文字不清晰，可点按译文核对。" : nil,
                    recognitionSeconds: recognition, readingBlocks: recognized.blocks, targetNote: resolution.note)
                #endif
            } catch is CancellationError {
            } catch {
                guard id == jobID else { return }
                if case TranslationError.languageNotEnabled(let language) = error { enableSuggestion = language }
                self.error = error.localizedDescription; stage = .idle
            }
        }
    }

    func completeSystem(_ id: UUID, outcome: Result<SystemTranslationOutput, Error>) {
        guard let request = systemRequest, id == jobID, id == request.id else { return }
        systemRequest = nil
        switch outcome {
        case .success(let output):
            var value = TranslationResult(original: request.text, translated: TranslationFormatting.normalized(output.text),
                sourceLanguages: request.settings.source == .automatic ? LanguageDetector.describe(request.text) : request.settings.source.title,
                target: request.settings.target.title, engine: "系统翻译", elapsed: Date().timeIntervalSince(started), warning: request.warning)
            value.blocks = output.blocks; value.mode = .quick; value.imageMode = .text
            value.recognitionSeconds = request.recognitionSeconds
            value.preparationSeconds = output.preparationSeconds; value.requestSeconds = output.translationSeconds
            value.targetNote = request.targetNote
            finish(value)
        case .failure(let failure):
            stage = .idle
            error = failure is CancellationError ? "系统翻译已取消，可以重试。" : "系统翻译未完成：\(failure.localizedDescription)"
        }
    }

    private func finish(_ value: TranslationResult) {
        var value = value
        value.module = .image
        do { try store.record(value) }
        catch { value.warning = [value.warning, "译文已生成，但翻译记录保存失败。"].compactMap { $0 }.joined(separator: "\n") }
        result = value; stage = .idle
    }

    func applyReview(_ updated: TranslationResult, expected: TranslationResult) throws {
        guard result == expected else { throw TranslationError.reviewConflict }
        _ = try? store.replaceRecordedResult(expected, with: updated)
        result = updated
    }

    func enableSuggestedLanguage() {
        guard let language = enableSuggestion else { return }
        try? store.change { $0.enabledLanguages.append(language) }
        translate()
    }

    /// The picture with the translation on it, for sharing.
    func renderedImage() -> UIImage? {
        guard let image, let result else { return nil }
        let width = min(image.size.width, 1_400)
        let size = CGSize(width: width, height: width * image.size.height / max(1, image.size.width))
        let canvas = ImageTranslationCanvasView(frame: CGRect(origin: .zero, size: size))
        canvas.configure(image: image, pixels: pixels, items: ImageTranslationLayout.items(in: result), original: false,
                         reader: store.settings.reader, target: result.target, enabled: false, tapped: { _ in })
        canvas.layoutIfNeeded()
        return UIGraphicsImageRenderer(size: size).image { _ in canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true) }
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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @ObservedObject var model: ImageModuleModel
    @ObservedObject var store: SettingsStore
    @State private var showsOriginal = false
    @State private var showReader = false
    @State private var lookingUp = false
    @State private var review: TranslationReviewSelection?
    @State private var shared: SharedImage?

    struct SharedImage: Identifiable { let id = UUID(); let image: Image }

    var body: some View {
        NavigationStack {
            Group {
                if let image = model.image {
                    ZoomedTranslationImage(image: image, pixels: model.pixels,
                        items: model.result.map { ImageTranslationLayout.items(in: $0) } ?? [],
                        original: showsOriginal || model.result == nil, reader: store.settings.reader,
                        target: model.result?.target ?? "", enabled: !model.busy) { item in
                        if let result = model.result { review = .init(result: result, blockID: item.blockID, imageItem: item) }
                    }
                    // The zoom view inside keeps its own identifier, imageTranslationZoom.
                } else if model.error == nil {
                    ProgressView("正在准备原图").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                }
            }
            .background(Theme.background.ignoresSafeArea())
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
            .sheet(item: $model.systemRequest) { request in
                SystemTranslationView(request: request, completed: { model.completeSystem($0, outcome: $1) }, cancel: model.cancel)
                    .presentationDragIndicator(.visible).presentationCornerRadius(28)
            }
            .sheet(isPresented: $showReader) {
                if let result = model.result {
                    NavigationStack {
                        ScrollView {
                            ResultContent(result: result, store: store, compactHeading: true, isWorking: model.busy,
                                onRetranslate: { showReader = false; model.translate(force: true) })
                                .padding(20)
                        }.background(Theme.canvas).navigationTitle("阅读").navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showReader = false } } }
                    }.environment(\.appTheme, theme).readerSheet()
                }
            }
            .sheet(isPresented: $lookingUp) {
                if let result = model.result {
                    DictionaryLookupSheet(text: result.original, store: store).environment(\.appTheme, theme)
                        .presentationDetents([.medium, .large])
                }
            }
            .sheet(item: $review) { selection in
                TranslationBlockReviewView(selection: selection, imageData: model.data, store: store, pipeline: model.pipeline) { expected, updated in
                    try model.applyReview(updated, expected: expected)
                }.readerSheet()
            }
            .sheet(item: $shared) { item in
                ShareSheetContent(image: item.image).presentationDetents([.medium])
            }
        }
        .environment(\.appTheme, theme)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if model.busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(model.stage == .reading ? "正在识别文字" : "正在翻译").font(.subheadline)
                    Spacer()
                    Button("取消") { model.cancel() }.accessibilityIdentifier("cancelImageModule")
                }.accessibilityIdentifier("imageModuleProgress")
            }
            if let error = model.error {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error).font(.subheadline).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("imageModuleError")
                    HStack {
                        if let language = model.enableSuggestion {
                            Button("开启\(language.title)并翻译") { model.enableSuggestedLanguage() }
                                .buttonStyle(.borderedProminent).accessibilityIdentifier("enableLanguageButton")
                        }
                        if model.data != nil { Button("重试") { model.translate(force: true) }.buttonStyle(.bordered) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let notice = model.notice {
                Label(notice, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("imageModuleNotice")
            }
            if let warning = model.result?.warning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.result != nil {
                HStack(spacing: 0) {
                    barButton("阅读", image: "text.alignleft", id: "imageModuleRead") { showReader = true }
                    barButton("查词", image: "character.book.closed", id: "imageModuleLookUp") { lookingUp = true }
                    barButton("重新翻译", image: "arrow.clockwise", id: "imageModuleRetranslate") { model.translate(force: true) }
                    barButton("分享", image: "square.and.arrow.up", id: "imageModuleShare") {
                        if let image = model.renderedImage() { shared = .init(image: Image(uiImage: image)) }
                    }
                }.disabled(model.busy)
                Text("双指缩放 · 点按译文核对").font(.caption2).foregroundStyle(.tertiary)
            }
        }.padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
    }

    private func barButton(_ title: String, image: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: image).font(.system(size: 18))
                Text(title).font(.caption2)
            }.frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.plain).foregroundStyle(theme.accent).accessibilityIdentifier(id)
    }
}

private struct ShareSheetContent: View {
    let image: Image
    var body: some View {
        VStack(spacing: 16) {
            image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12)).padding(.horizontal, 24)
            ShareLink(item: image, preview: SharePreview("读屏识图", image: image)) {
                Label("分享带译文的图片", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.borderedProminent).padding(.horizontal, 24)
        }.padding(.vertical, 24)
    }
}

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
@preconcurrency import Translation

/// The redesigned split-screen translation page (3.0.0 (55)):
/// - Above the dividing orange line: dark theme surface with source language & source text.
/// - Below the orange line: light/dark surface with target language & translated text.
/// - 识图 (image overlay translation) lives right inside this page as one of the three modes.
/// - Above the bottom action row there are only source and translation (no extra cards/banners).
struct TranslationView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var store: SettingsStore
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var stage: SplitStageCoordinator
    @StateObject private var model: TranslationViewModel
    @StateObject private var quick: QuickTranslator
    @StateObject private var imageModule: ImageModuleModel
    @StateObject private var wordPairs: WordPairController
    @State private var previewLifecycle = TranslationPreviewLifecycle()

    @State private var module: AppModule
    /// Set before the app itself changes the module (e.g. shortcut opening 识图),
    /// so that only the user's own choice is persisted.
    @State private var moduleChangedByApp = false

    // Editing & keyboard
    @State private var editingSource = false
    @State private var keyboardHeight: CGFloat = 0

    // Line & animation state
    @State private var customSplitY: CGFloat? = nil
    @State private var dragStartY: CGFloat? = nil
    @State private var swapAllowedAtTouchDown = false
    @State private var isDraggingKnob = false
    @State private var showKnob = true
    @State private var isSwapping = false
    @State private var swapAngle: Double = 0
    @State private var swapProgress: CGFloat = 0
    @State private var lastSweptImageResultID: UUID? = nil

    // 3.2 StageWords & dividing-line transition state machine (A1/A2 unified lifecycle)
    @State private var transition = TranslationTransitionState()
    @State private var stageDelayTask: Task<Void, Never>? = nil
    @State private var deferredSweepTask: Task<Void, Never>? = nil
    @State private var sweepCleanupTask: Task<Void, Never>? = nil
    @State private var imageStageStartDate = Date()
    @State private var stopMotion: StopLineMotion?
    @State private var stopTask: Task<Void, Never>?
    @State private var fadingHeadline: (action: StageWordsAction, fraction: CGFloat, clock: Date)?
    @State private var stoppedToastID: UUID?
    @State private var imageToolbarHeight: CGFloat = 0

    private var showStageWords: Bool { transition.showStageWords }
    private var stageWordsStartDate: Date { transition.stageWordsStartDate ?? Date() }

    // Modals, sheets & navigation
    @State private var showLanguagePicker = false
    @State private var showModePopover = false
    @State private var showTextSizeSlider = false
    @State private var pinchStartSize: Double? = nil
    @State private var showRecentSheet = false
    @State private var showAllHistory = false
    @State private var showTranslationReader = false
    @State private var historySelectionID: UUID? = nil
    @State private var blockReview: TranslationReviewSelection? = nil
    @State private var dictionaryLookup: LookupRequest? = nil

    // Photo & camera
    @State private var photo: PhotosPickerItem? = nil
    @State private var showCamera = false
    @State private var cameraDenied = false
    @State private var cameraStarting = false
    @State private var cameraResult: Result<Data, Error>? = nil

    // Image mode auxiliary sheets
    @State private var showImageReader = false
    @State private var retranslateImageAfterReader = false
    @State private var showImageLookup = false
    @State private var sharingImage = false
    @State private var shareImageFailed = false
    @State private var sharedImageItem: SharedImagePayload? = nil

    // Copy feedback & furigana cache for translation text
    @State private var copiedFeedback = false
    @State private var copyFeedbackTask: Task<Void, Never>? = nil
    @State private var targetFurigana: [JapaneseFurigana.Annotation] = []
    @State private var targetFuriganaText: String = ""

    // Self-initiated setting/module guards so observers never cancel our own retranslation (fixes #2, #5, #6, A)
    @State private var handledLanguageSnapshot: LanguageSnapshot? = nil
    @State private var suppressModuleChangeSideEffect = false
    @State private var sourceScrollToTopToken: Int = 0
    @State private var focusSourceOnReturn = false

    private struct LanguageSnapshot: Equatable {
        let source: SourceLanguage
        let target: TargetLanguage
        let enabled: [TargetLanguage]
        let priority: [TargetLanguage]
    }

    private struct LookupRequest: Identifiable, Hashable {
        let id = UUID()
        let word: String
        let sentence: String?
    }

    private struct SharedImagePayload: Identifiable {
        let id = UUID()
        let image: Image
    }

    init(store: SettingsStore, stage: SplitStageCoordinator = .shared) {
        self.store = store
        self.stage = stage
        _wordPairs = StateObject(wrappedValue: WordPairController(stage: stage))
        let model = TranslationViewModel(store: store)
        #if DEBUG
        if DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-image") {
            try? model.acceptImage(DebugFixtures.image())
        }
        #endif
        _model = StateObject(wrappedValue: model)
        _quick = StateObject(wrappedValue: QuickTranslator(store: store))
        _imageModule = StateObject(wrappedValue: ImageModuleModel(store: store, pipeline: model.pipeline))
        let hasKey = store.activeKeyConfigured
        var opening = store.settings.openingModule(hasAIKey: hasKey)
        #if DEBUG
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--fixture-module=") }),
           let value = AppModule(rawValue: String(argument.dropFirst("--fixture-module=".count))) { opening = value }
        #endif
        _module = State(initialValue: opening)
    }

    // MARK: - Computed State

    private var hasText: Bool { !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hasContent: Bool { model.imageData != nil || !model.text.isEmpty }
    private var hasAIKey: Bool { store.activeKeyConfigured }

    private var activeResult: TranslationResult? {
        switch module {
        case .quick: return quick.result
        case .ai: return model.result
        case .image: return imageModule.result
        }
    }

    /// Displayed translation text in the lower half (either finished result or live AI stream).
    private var displayedTranslation: String {
        switch module {
        case .quick:
            return quick.output
        case .ai:
            if model.busy && !model.streamingText.isEmpty { return model.streamingText }
            return model.result?.translated ?? ""
        case .image:
            return ""
        }
    }

    private var editorLanguages: AppSettings {
        module == .image ? imageModule.languageSettings : store.settings
    }

    /// Detected source language when automatic recognition is active.
    private var detectedSourceLanguage: TargetLanguage? {
        if let explicit = editorLanguages.source.targetLanguage { return explicit }
        if let resultDetected = activeResult?.detectedSource { return resultDetected }
        if module == .image { return imageModule.detectedSourceLanguage }
        if module == .quick, let jobSource = quick.job?.source { return jobSource }
        let trimmed = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let origin: LanguageGuess.Origin = model.imageData == nil ? .keyboard : .external
        if let quickLang = LanguageIdentification.quickSource(trimmed, enabled: store.settings.enabledLanguages, origin: origin) {
            return quickLang
        }
        if case .supported(let language) = LanguageIdentification.identify(trimmed, origin: origin) {
            return language
        }
        return nil
    }

    private var effectiveTargetLanguage: TargetLanguage {
        if let resultTarget = activeResult?.resolvedTarget { return resultTarget }
        if module == .image { return editorLanguages.target }
        if module == .quick, let jobTarget = quick.job?.target { return jobTarget }
        if hasText {
            return model.targetResolution(store.settings).settings.target
        }
        return store.settings.target
    }

    private var sourceHeaderLabel: String {
        if let explicit = editorLanguages.source.targetLanguage { return explicit.title }
        if let result = activeResult, result.sourceChoice == .automatic, result.sourceLanguages.contains("、"),
           result.resolvedTarget == .simplifiedChinese { return result.sourceLanguages }
        if let detected = detectedSourceLanguage { return detected.title }
        return "自动识别"
    }

    private var showAutoBadge: Bool {
        editorLanguages.source == .automatic && detectedSourceLanguage != nil
    }

    private var isTargetJapanese: Bool {
        JapaneseFurigana.isJapanese(target: effectiveTargetLanguage.title)
    }

    private var translationTargetNote: String? {
        guard module != .image else { return nil }
        let combined = LanguageIdentification.joined(activeResult?.cardNotices.note, activeResult?.cardNotices.inline)
        if let combined { return combined }
        if let ocrWarn = model.ocrWarning, !displayedTranslation.isEmpty { return ocrWarn }
        return nil
    }

    private var isTranslatingNow: Bool {
        switch module {
        case .quick: return model.busy
        case .ai: return model.busy
        case .image: return imageModule.busy
        }
    }

    private var autoTextMetrics: (fontSize: CGFloat, lineHeight: CGFloat) {
        SplitLineMetrics.translationTextMetrics(source: model.text, target: displayedTranslation, manualSize: nil)
    }

    private var activeTextMetrics: (fontSize: CGFloat, lineHeight: CGFloat) {
        SplitLineMetrics.translationTextMetrics(
            source: model.text,
            target: displayedTranslation,
            manualSize: store.settings.translationTextSize
        )
    }

    private var imageToolbarHasContent: Bool {
        guard module == .image else { return false }
        return imageModule.busy
            || imageModule.error != nil
            || imageModule.notice != nil
            || imageModule.upgraded
            || imageModule.result != nil
            || (imageModule.data != nil && imageModule.result == nil && imageModule.error == nil)
    }

    private var imageToolbarInset: CGFloat {
        guard imageToolbarHasContent, !imageModule.busy || imageModule.provisional else { return 0 }
        return imageToolbarHeight + 10
    }

    private func restingLineY(for metrics: SplitStageGeometry) -> CGFloat {
        if module == .image {
            return SplitLineMetrics.imageTopY(topInset: metrics.topInset)
        }
        if keyboardHeight > 0 {
            return SplitLineMetrics.translateY(
                height: metrics.size.height,
                topInset: metrics.topInset,
                bottomInset: metrics.bottomInset,
                keyboardHeight: keyboardHeight
            )
        }
        if let customSplitY {
            let range = SplitLineMetrics.translateDragRange(
                height: metrics.size.height,
                topInset: metrics.topInset,
                bottomInset: metrics.bottomInset
            )
            return min(range.upperBound, max(range.lowerBound, customSplitY))
        }
        return SplitLineMetrics.translateY(
            height: metrics.size.height,
            topInset: metrics.topInset,
            bottomInset: metrics.bottomInset
        )
    }

    private func bottomControlsOffset(for metrics: SplitStageGeometry) -> CGFloat {
        bottomControlsOffset(height: metrics.size.height, bottomInset: metrics.bottomInset)
    }

    private func bottomControlsOffset(height: CGFloat, bottomInset: CGFloat) -> CGFloat {
        let inset = keyboardHeight > 0 ? keyboardHeight : max(bottomInset, 16)
        let gap: CGFloat = keyboardHeight > 0 && height < 500 ? 6 : SplitLineMetrics.bottomActionGapAboveBar
        return inset + gap
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            splitContent
                .navigationDestination(isPresented: $showTranslationReader) { translatedPage }
                .navigationDestination(item: $historySelectionID) { RecentResultDetailView(store: store, resultID: $0) }
                .navigationDestination(item: $dictionaryLookup) { request in
                    DictionaryWordPage(word: request.word, context: request.sentence, store: store)
                }
        }
        .onChange(of: showTranslationReader) { _, isPresented in
            // C4: Returning from 译文 via 「编辑」 enters source editing immediately with cursor active.
            if !isPresented && focusSourceOnReturn {
                focusSourceOnReturn = false
                editingSource = true
            }
        }
        .onChange(of: router.pendingImage?.id) { _, id in
            guard id != nil, router.pendingImage?.id == id else { return }
            cameraResult = nil
            cameraDenied = false
            if !router.hasEditor { imageModule.supersede() }
        }
        .onChange(of: router.readyImage, initial: true) { _, id in
            guard let id, !model.showReview, blockReview == nil,
                  let request = router.consumeImage(id) else { return }
            model.prepareForImageHandoff()
            editingSource = false
            wordPairs.clear()
            if module != .image {
                moduleChangedByApp = true
                suppressModuleChangeSideEffect = true
                module = .image
            }
            openInlineImage(request.data, languages: request.actionLanguages, ticket: request.screenshotTicket)
        }
    }

    private var splitContent: some View {
        presentingSheets
    }

    private var splitBase: some View {
        SplitStageView(stage: stage, tab: .translate, customSplitLayer: module == .image,
                       stopMotion: reduceMotion ? nil : stopMotion) { metrics in
            if module == .image {
                imageModeLayers(metrics)
            } else {
                sourceHalf(metrics)
            }
        } lower: { metrics in
            if module == .image {
                Color.clear
            } else {
                targetHalf(metrics)
            }
        } overlay: { metrics in
            overlayControls(metrics)
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { interruptStop() }
        }
        .quickTranslationHost(quick)
        .translationTask(imageModule.provisionalConfiguration) { session in await imageModule.runProvisional(session) }
    }

    private var observingKeyboardAndText: some View {
        splitBase
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                handleKeyboardNotification(note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                updateKeyboardHeight(0)
            }
            .onChange(of: stage.screenSize.width > stage.screenSize.height) { _, _ in
                // A sweep or keyboard dismissal remembered the resting height
                // for the previous orientation. Recompute it from live insets.
                guard router.tab == .translate, !isTranslatingNow, stopMotion == nil else { return }
                stage.setDesiredY(currentRestingY(), for: .translate, activeTab: router.tab)
            }
            .onChange(of: model.text) { _, _ in
                wordPairs.clear()
            }
            .onChange(of: displayedTranslation) { _, newValue in
                wordPairs.clear()
                if module == .ai && model.busy && !newValue.isEmpty && !transition.aiSweepTriggeredForJob {
                    transition.markAISweepTriggered()
                    handoffStageWordsToSweep()
                }
            }
            .onChange(of: model.result) { _, revision in
                if module == .quick, let revision { quick.adoptReaderRevision(revision) }
            }
            .onChange(of: model.result?.id) { _, newID in
                if newID != nil && module == .ai && !transition.aiSweepTriggeredForJob {
                    transition.markAISweepTriggered()
                    handoffStageWordsToSweep()
                }
                if newID == nil && !model.busy { showTranslationReader = false }
            }
            .onChange(of: editingSource) { _, editing in
                if editing && showTextSizeSlider { showTextSizeSlider = false }
            }
            .onChange(of: router.tab) { oldTab, newTab in
                handleTabChanged(from: oldTab, to: newTab)
            }
    }

    private var observingTranslation: some View {
        observingKeyboardAndText
            .onChange(of: model.busy) { _, busy in
                if busy {
                    if module != .image {
                        scheduleStageWordsIfNeeded()
                    }
                } else {
                    handleModelBusyEnded()
                }
            }
            .onChange(of: imageModule.stage) { _, newStage in
                if newStage != .idle {
                    interruptStop()
                    imageStageStartDate = Date()
                }
            }
            .onChange(of: imageModule.busy, initial: true) { _, busy in
                syncTabBarAppearance()
                if !busy && module == .image {
                    let topY = SplitLineMetrics.imageTopY(topInset: stage.topInset)
                    if stage.isLineDisplaced(from: topY) {
                        stage.setDesiredY(topY, for: .translate, activeTab: router.tab, animated: true, duration: 0.32, reduceMotion: reduceMotion)
                    }
                }
            }
            .onChange(of: imageModule.provisional, initial: true) { _, _ in
                syncTabBarAppearance()
            }
            .onChange(of: quick.status) { _, newStatus in
                handleQuickStatusChanged(newStatus)
            }
            .onChange(of: imageModule.result?.date) { _, _ in
                // Successful direction changes retain the history ID.
                guard module == .image, let newID = imageModule.result?.id, newID != lastSweptImageResultID else { return }
                lastSweptImageResultID = newID
                performImageFirstSweep()
            }
            .onChange(of: photo) { _, item in
                if let item {
                    editingSource = false
                    wordPairs.clear()
                    model.loadPhoto(item)
                    photo = nil
                }
            }
            .onChange(of: model.imageRevision) { _, _ in
                imageArrived(model.imageData)
            }
            .onChange(of: module) { old, new in
                moduleChanged(from: old, to: new)
            }
    }

    private var observingSettingsA: some View {
        observingTranslation
            .onChange(of: store.settings.lastModule) { _, chosen in
                if let chosen, chosen != module { module = chosen }
            }
            .onChange(of: store.settings.source) { _, _ in
                if isHandledLanguageSnapshot() { return }
                handledLanguageSnapshot = nil
                model.resetRecognition()
            }
            .onChange(of: store.settings.glossary) { _, _ in model.resetRecognition() }
            .onChange(of: store.settings.cleanScreenText) { _, _ in model.resetRecognition() }
            .onChange(of: store.settings.target) { _, _ in
                if isHandledLanguageSnapshot() { return }
                handledLanguageSnapshot = nil
                model.invalidateTranslation()
            }
    }

    private var observingSettingsB: some View {
        observingSettingsA
            .onChange(of: store.settings.smartTarget) { _, _ in model.invalidateTranslation() }
            .onChange(of: store.settings.keepChineseTarget) { _, _ in
                model.invalidateTranslation()
                if module == .quick { quick.reset() }
            }
            .onChange(of: store.settings.languagePriority) { _, _ in
                if isHandledLanguageSnapshot() { return }
                handledLanguageSnapshot = nil
                model.invalidateTranslation()
            }
            .onChange(of: store.settings.enabledLanguages) { _, _ in
                if isHandledLanguageSnapshot() { return }
                handledLanguageSnapshot = nil
                model.invalidateTranslation()
            }
            .onChange(of: store.history) { _, _ in model.refreshReviewedResult() }
            .onChange(of: router.pendingResult, initial: true) { _, id in
                guard let id else { return }
                router.pendingResult = nil
                store.refreshRecent()
                if store.history.contains(where: { $0.id == id }) { historySelectionID = id }
            }
    }

    private var observingSettingsAndTasks: some View {
        let furiganaKey = isTargetJapanese && store.settings.reader.showJapaneseFurigana ? displayedTranslation : ""
        return observingSettingsB
            .task(id: QuickInput(text: model.text, module: module, settings: store.settings, image: model.imageData != nil)) {
                await quickAfterPause()
            }
            .task(id: quick.result?.id) {
                await recordQuickAfterRest()
            }
            .task(id: furiganaKey) {
                await loadTargetFurigana(for: furiganaKey)
            }
            .onAppear {
                #if DEBUG
                if module == .image, imageModule.data == nil, let data = model.imageData {
                    openInlineImage(data)
                }
                #endif
                // Only lock desiredY on appear for 识图 or user-dragged custom height;
                // default translation height stays bound to live device safe-area geometry (fix #10).
                if module == .image {
                    let topY = SplitLineMetrics.imageTopY(topInset: stage.topInset)
                    stage.setDesiredY(topY, for: .translate, activeTab: router.tab, animated: false)
                } else if let customSplitY {
                    stage.setDesiredY(customSplitY, for: .translate, activeTab: router.tab, animated: false)
                } else {
                    stage.recordDesiredY(nil, for: .translate)
                }
                syncTabBarAppearance()
            }
            .onDisappear {
                interruptStop()
                quick.recordIfNeeded()
                if quick.status == .translating && router.tab == .translate { quick.reset() }
                wordPairs.clear()
            }
    }

    private func loadTargetFurigana(for text: String) async {
        guard isTargetJapanese, store.settings.reader.showJapaneseFurigana, !text.isEmpty else {
            targetFurigana = []
            targetFuriganaText = ""
            return
        }
        let annotations = await Task.detached(priority: .userInitiated) {
            JapaneseFurigana.annotations(for: text)
        }.value
        guard !Task.isCancelled else { return }
        targetFurigana = annotations
        targetFuriganaText = text
    }

    private var presentingSheets: some View {
        presentingImageSheets
    }

    private var presentingCoreSheets: some View {
        observingSettingsAndTasks
            .sheet(isPresented: $showLanguagePicker) {
                LanguagePickerSheet(
                    store: store,
                    detectedSource: detectedSourceLanguage,
                    actionLanguages: module == .image ? imageModule.actionLanguages : nil,
                    hasInputText: hasText,
                    onCommit: { newSource, newTarget in
                        handleLanguageSelection(source: newSource, target: newTarget)
                    },
                    onManageLanguages: {
                        router.openLanguagesSettings()
                    }
                )
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
                .sheetSurface(theme.lowerBackground)
                .environment(\.appTheme, theme)
                .imageHandoffPresentation()
            }
            .sheet(isPresented: $showRecentSheet) {
                RecentTranslationsSheet(
                    store: store,
                    onSelectPlain: { saved in
                        adoptPlainRecent(saved)
                    },
                    onSelectFullReader: { id in
                        historySelectionID = id
                    },
                    onViewAll: {
                        showAllHistory = true
                    },
                    onRetranslate: { saved in
                        retranslateFromHistory(saved)
                    }
                )
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.fraction(0.82), .large])
                .presentationDragIndicator(.visible)
                .sheetSurface(theme.lowerBackground)
                .environment(\.appTheme, theme)
                .imageHandoffPresentation()
            }
            .sheet(isPresented: $showAllHistory) {
                RecentResultView(store: store, onRetranslate: { saved in
                    retranslateFromHistory(saved)
                })
                .readerSheet()
                .imageHandoffPresentation()
            }
            .sheet(isPresented: $model.showReview) {
                if let data = model.imageData, let recognized = model.recognizedOCR {
                    OCRReviewView(items: recognized.reviewItems, imageData: data, apply: model.applyReview)
                        .readerSheet().imageHandoffPresentation(editor: true)
                }
            }
            .fullScreenCover(isPresented: $showCamera, onDismiss: finishCamera) {
                CameraCaptureView { result in
                    cameraResult = router.pendingImage == nil ? result : nil
                    showCamera = false
                }.ignoresSafeArea().imageHandoffPresentation()
            }
            .alert("需要相机权限", isPresented: $cameraDenied) {
                Button("前往设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                Button("取消", role: .cancel) {}
            } message: { Text("请允许读屏使用相机，然后重新拍照。") }
    }

    private var presentingImageSheets: some View {
        presentingCoreSheets
            .sheet(item: $blockReview) { selection in
            let reviewImage = module == .image ? imageModule.data : model.imageData
            TranslationBlockReviewView(selection: selection, imageData: reviewImage, store: store, pipeline: model.pipeline) { expected, updated in
                if module == .image {
                    try imageModule.applyReview(updated, expected: expected)
                } else {
                    try model.applyBlockReview(updated, expected: expected)
                }
            }.readerSheet().imageHandoffPresentation(editor: true)
        }
        .sheet(item: $imageModule.systemRequest) { request in
            SystemTranslationView(request: request, completed: { imageModule.completeSystem($0, outcome: $1) }, cancel: imageModule.cancel)
                .presentationDragIndicator(.visible).sheetCorners().imageHandoffPresentation()
        }
        .alert("无法生成分享图片，请重试", isPresented: $shareImageFailed) { Button("好") {} }
        .sheet(isPresented: $showImageReader, onDismiss: {
            guard retranslateImageAfterReader, router.pendingImage == nil else { return }
            retranslateImageAfterReader = false
            imageModule.translate(force: true)
        }) {
            if let result = imageModule.result {
                NavigationStack {
                    ScrollView {
                        ResultContent.imageReader(result, model: imageModule, store: store) {
                            retranslateImageAfterReader = true; showImageReader = false
                        }
                            .padding(20)
                    }.pageBackground(Theme.canvas).navigationTitle("阅读").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showImageReader = false } } }
                }.environment(\.appTheme, theme).readerSheet().imageHandoffPresentation()
            }
        }
        .sheet(isPresented: $showImageLookup) {
            if let result = imageModule.result {
                DictionaryLookupSheet(text: result.original, store: store).environment(\.appTheme, theme)
                    .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large]).imageHandoffPresentation()
            }
        }
        .sheet(item: $sharedImageItem) { item in
            ImageShareSheetContent(image: item.image).presentationDetents([.medium]).imageHandoffPresentation()
        }
    }

    // MARK: - Upper Half (Source Language + Source Text)

    private func sourceHalf(_ metrics: SplitStageGeometry) -> some View {
        let headerTop = metrics.headerTop
        let textTop = headerTop + SplitLineMetrics.sourceHeaderHeight + 4
        let restY = restingLineY(for: metrics)
        // The divider can travel to the bottom of the screen; the editor
        // must stay in the text pane. Otherwise the scroll edge briefly
        // reaches the tab bar on stop and changes its glass on the next run.
        let sourceLine = stopMotion?.restY ?? stage.holdLowerAtY ?? metrics.lineY
        let normalTextAreaHeight = max(44, sourceLine - textTop - SplitLineMetrics.sourceTextGapBelowLine)
        // 3.2: While StageWords is active on the darkened screen, source text stays dimmed (55%) up to 430pt tall with a soft bottom fade.
        let stageSourceHeight = min(430, max(120, metrics.size.height * 0.45)) - textTop
        let textAreaHeight = showStageWords ? max(80, stageSourceHeight) : normalTextAreaHeight
        let typo = activeTextMetrics

        return ZStack(alignment: .topLeading) {
            // Source header row (y = headerTop, height = 44)
            HStack(spacing: 8) {
                Button {
                    editingSource = false
                    showModePopover = false
                    showLanguagePicker = true
                } label: {
                    HStack(spacing: 7) {
                        Text(sourceHeaderLabel)
                            .scaledFont(size: 17, weight: .semibold, relativeTo: .headline, maxSize: 24)
                            .foregroundStyle(theme.upperText)
                            .lineLimit(1)
                        if showAutoBadge {
                            Text("自动识别")
                                .scaledFont(size: 13, weight: .medium, relativeTo: .footnote, maxSize: 18)
                                .foregroundStyle(theme.upperSecondary)
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.upperSecondary)
                    }
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sourceLanguageButton")
                .accessibilityLabel("原文语言：\(sourceHeaderLabel)\(showAutoBadge ? "，自动识别" : "")")
                .accessibilityValue(sourceHeaderLabel)

                Spacer(minLength: 8)

                // Attached picture thumbnail menu (section 4.4)
                if let previewImage = model.preview {
                    imageContextMenu(previewImage)
                }

                // Done editing button when keyboard is visible (section 4.4)
                if editingSource {
                    Button("完成") {
                        editingSource = false
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.upperText)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(theme.upperControlFill, in: Capsule())
                    .accessibilityIdentifier("finishEditingButton")
                }

                // Clear ✕ button (only visible when there is text or an image)
                if hasContent {
                    Button {
                        clearAll()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(theme.upperSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空原文")
                    .accessibilityIdentifier("clearInput")
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .offset(y: headerTop)

            // Source text area (x = 20..width-20, y = textTop, gap 32 above line)
            SplitInteractiveTextView(
                text: $model.text,
                isEditing: $editingSource,
                allowEditing: true,
                placeholder: "输入要翻译的文字",
                fontSize: typo.fontSize,
                lineHeight: typo.lineHeight,
                fontWeight: .regular,
                textColor: theme.upperTextUIColor,
                placeholderColor: theme.upperSecondaryUIColor,
                highlightColor: theme.scanLineUIColor,
                highlightTextColor: theme.highlightTextUIColor,
                sentenceHighlightColor: theme.scanLineUIColor.withAlphaComponent(0.30),
                highlightedWords: wordPairs.highlight.sourceWords,
                highlightedSentence: wordPairs.highlight.sourceSentence,
                reduceMotion: reduceMotion,
                exactManualMetrics: store.settings.translationTextSize != nil,
                scrollToTopToken: sourceScrollToTopToken,
                accessibilityID: "sourceEditor",
                accessibilityLabelText: "原文",
                onTapCharacter: { offset in
                    handleWordTap(at: offset, side: .source)
                },
                onTapBlank: {
                    if showTextSizeSlider {
                        closeTextSizeSlider()
                    } else if !wordPairs.highlight.isEmpty {
                        wordPairs.clear()
                    } else {
                        showModePopover = false
                        editingSource = true
                    }
                },
                onLookupDictionary: { word, sentence in
                    openDictionaryLookup(word: word, sentence: sentence)
                },
                onPinchScale: { scale, state in
                    handlePinchFontResize(scale: scale, state: state)
                }
            )
            .frame(width: max(1, metrics.size.width - 40), height: textAreaHeight)
            .reportLayoutFrame("translationSourceTextArea")
            .mask {
                if showStageWords {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.72),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    Color.black
                }
            }
            .offset(x: 20, y: textTop + swapProgress * (restY - 70))
            .opacity(showStageWords ? 0.55 : Double(1 - swapProgress))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: showStageWords)

            // 3.2 StageWords full-screen transition overlay inside the dark upper layer
            // (so the 0.85s upward orange line sweep naturally wipes over it!).
            if showStageWords || fadingHeadline != nil {
                stageWordsTextLayer(metrics)
                    .allowsHitTesting(false)
                    .accessibilityHidden(!showStageWords)
                    .opacity(showStageWords ? 1 : 0)
                    .transition(.opacity)
            }
        }
        .frame(width: metrics.size.width, height: max(0, metrics.lineY), alignment: .topLeading)
        .clipped()
    }

    private var currentHeadlineAction: StageWordsAction {
        switch model.phase {
        case .loading, .preparing: return .preparingImage
        case .understanding: return .understandingImage
        case .recognizing: return .readingText
        default: return .translating
        }
    }

    private func stageWordsTextLayer(_ metrics: SplitStageGeometry) -> some View {
        let action = fadingHeadline?.action ?? currentHeadlineAction
        let sourceLang = store.settings.source.targetLanguage ?? detectedSourceLanguage
        let words = StageWordsCatalog.pair(for: action, sourceLanguage: sourceLang)
        let bottomOffset = bottomControlsOffset(for: metrics)
        let actionTopY = metrics.size.height - bottomOffset - SplitLineMetrics.bottomActionHeight
        // Mockup #4 places StageWords at y = 540 on 430×932; clamp gracefully for shorter screens (e.g. SE).
        let headlineY = stageHeadlineY(height: metrics.size.height, actionTop: actionTopY)
        let subtitle: String = {
            switch action {
            case .preparingImage: return "正在处理原图"
            case .understandingImage: return "\(store.settings.displayName(for: store.settings.activeID)) · 看图讲解"
            case .readingText: return "\(sourceHeaderLabel) · 本地识别"
            default: return "\(sourceHeaderLabel) → \(effectiveTargetLanguage.title) · \(store.settings.displayName(for: store.settings.activeID))"
            }
        }()

        return VStack(alignment: .leading, spacing: 0) {
            StageWords(
                upperText: words.upper,
                lowerText: words.lower,
                preferredSize: StageWordsSizing.defaultPreferredSize,
                minSize: StageWordsSizing.defaultMinSize,
                upperColor: theme.scanLine,
                lowerColor: theme.upperText,
                lineColor: fadingHeadline == nil ? theme.scanLine : .clear,
                animated: fadingHeadline == nil,
                reduceMotionOverride: reduceMotion,
                staticFraction: fadingHeadline?.fraction ?? 0.5,
                startDate: stageWordsStartDate,
                accessibilityAnnouncement: words.lower
            )
            .accessibilityIdentifier("stageWordsHeadline")

            Text(subtitle)
                .scaledFont(size: 20, weight: .regular, relativeTo: .title3, maxSize: 24)
                .foregroundStyle(theme.upperSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.top, 16)
                .accessibilityIdentifier("stageWordsSubtitle")

            TimelineView(.periodic(from: fadingHeadline?.clock ?? model.phaseStartedAt, by: 1)) { context in
                let seconds = max(0, Int(context.date.timeIntervalSince(fadingHeadline?.clock ?? model.phaseStartedAt)))
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(seconds)")
                        .font(.system(size: 44, weight: .light))
                        .monospacedDigit()
                        .foregroundStyle(theme.scanLine)
                    Text("秒")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(theme.scanLine)
                }
                .accessibilityHidden(true)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 20)
        .frame(width: metrics.size.width, alignment: .leading)
        .offset(y: headlineY)
        .allowsHitTesting(false)
    }

    private func imageContextMenu(_ thumbnail: UIImage) -> some View {
        Menu {
            Button {
                switchToImageWithCurrentData()
            } label: {
                Label("在原图上看", systemImage: "photo.on.rectangle")
            }
            Button {
                model.requestReview()
            } label: {
                Label("核对文字", systemImage: "text.magnifyingglass")
            }
            Menu {
                ForEach(OCRTextDirection.allCases) { dir in
                    Button {
                        model.textDirection = dir
                    } label: {
                        if model.textDirection == dir {
                            Label(dir.title, systemImage: "checkmark")
                        } else {
                            Text(dir.title)
                        }
                    }
                }
            } label: {
                Label("文字方向：\(model.textDirection.title)", systemImage: "text.alignleft")
            }
            Button {
                lookAtPicture()
            } label: {
                Label("发图给 AI 讲解", systemImage: "eye")
            }
        } label: {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(theme.upperText.opacity(0.45), lineWidth: 1)
                }
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("图片选项")
        .accessibilityIdentifier("attachedImageMenu")
    }

    // MARK: - Lower Half (Target Language + Translation Text / Status)

    private func targetHalf(_ metrics: SplitStageGeometry) -> some View {
        let lowerHeight = max(0, metrics.size.height - metrics.lowerTopY)
        let space = lowerHeight - bottomControlsOffset(for: metrics) - SplitLineMetrics.bottomActionHeight
        let compactEditing = keyboardHeight > 0 && metrics.size.height < 500
        // A landscape keyboard may leave room for just the language row.
        // Keep the entire tap target above the actions or let the keyboard cover it.
        let headerRoom = space - SplitLineMetrics.targetHeaderHeight
        let headerOffset = compactEditing
            ? min(SplitLineMetrics.targetHeaderOffsetBelowLine, max(0, headerRoom / 2))
            : SplitLineMetrics.targetHeaderOffsetBelowLine
        let actionTopInLower = max(SplitLineMetrics.targetTextOffsetBelowLine + 40, space)
        let textAreaHeight = max(44, actionTopInLower - SplitLineMetrics.targetTextOffsetBelowLine - SplitLineMetrics.bottomTextMarginAboveActions)
        let typo = activeTextMetrics
        let restY = restingLineY(for: metrics)

        return ZStack(alignment: .topLeading) {
            // Target language row (y = 24 below line, height = 44)
            HStack(spacing: 4) {
                Button {
                    editingSource = false
                    showModePopover = false
                    showLanguagePicker = true
                } label: {
                    HStack(spacing: 7) {
                        Text(effectiveTargetLanguage.title)
                            .scaledFont(size: 17, weight: .semibold, relativeTo: .headline, maxSize: 24)
                            .foregroundStyle(theme.lowerText)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.lowerSecondary)
                    }
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("targetLanguageButton")
                .accessibilityLabel("译文语言：\(effectiveTargetLanguage.title)")
                .accessibilityValue(effectiveTargetLanguage.title)

                Spacer(minLength: 8)

                // Order per 3.1: 注音, 大小, 展开, 复制
                if !displayedTranslation.isEmpty && isTargetJapanese {
                    FuriganaToggleButton(store: store)
                }

                if !displayedTranslation.isEmpty || hasText {
                    Button {
                        if showTextSizeSlider {
                            closeTextSizeSlider()
                        } else {
                            openTextSizeSlider()
                        }
                    } label: {
                        Image(systemName: "textformat.size")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(showTextSizeSlider ? theme.scanLine : theme.lowerAccent)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("译文字号")
                    .accessibilityValue(
                        store.settings.translationTextSize.map { "\(Int($0.rounded()))" }
                            ?? "\(Int(autoTextMetrics.fontSize.rounded()))，自动"
                    )
                    .accessibilityIdentifier("translationTextSizeButton")
                }

                if !displayedTranslation.isEmpty {
                    // Expand to full layout reader (section 4.4)
                    if model.result != nil || quick.result != nil {
                        Button {
                            openExpandedReader()
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(theme.lowerAccent)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("看完整排版")
                        .accessibilityIdentifier("expandTranslationReader")
                    }

                    // Copy translation
                    Button {
                        copyDisplayedTranslation()
                    } label: {
                        Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(theme.lowerAccent)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("复制译文")
                    .accessibilityValue(copiedFeedback ? "已复制" : "")
                    .accessibilityIdentifier("copyQuickOutput")
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .offset(y: headerOffset)
            .opacity(compactEditing && headerRoom < 0 ? 0 : 1)

            // Translation body / status area (y = 72 below line)
            targetBodyContent(width: max(1, metrics.size.width - 40), height: textAreaHeight, typo: typo)
                .frame(width: max(1, metrics.size.width - 40), height: textAreaHeight, alignment: .topLeading)
                .reportLayoutFrame("translationTargetTextArea")
                .offset(x: 20, y: SplitLineMetrics.targetTextOffsetBelowLine - swapProgress * (restY - 70))
                .opacity(compactEditing && space < SplitLineMetrics.targetTextOffsetBelowLine + 44 ? 0 : Double(1 - swapProgress))
        }
        .frame(width: metrics.size.width, height: lowerHeight, alignment: .topLeading)
    }

    @ViewBuilder
    private func targetBodyContent(width: CGFloat, height: CGFloat, typo: (fontSize: CGFloat, lineHeight: CGFloat)) -> some View {
        if let errorText = activeInlineError {
            let providerName = store.settings.displayName(for: store.settings.activeID)
            let errorInfo = HumanErrorInfo.from(message: errorText, providerName: providerName,
                                                disabledLanguage: activeEnableSuggestion)
            var actions: [LineErrorAction] = []
            let _ = {
                if let suggested = activeEnableSuggestion {
                    actions.append(LineErrorAction(title: "开启\(suggested.title)并翻译", isPrimary: true, identifier: "enableLanguageButton") {
                        enableLanguageAndTranslate(suggested)
                    })
                } else if case .needsDownload = quick.status, module == .quick {
                    actions.append(LineErrorAction(title: "下载系统语言包", isPrimary: true, identifier: "downloadLanguagePackButton") {
                        quick.download()
                    })
                } else if errorInfo.suggestsSettings, let primaryTitle = errorInfo.primaryActionTitle {
                    actions.append(LineErrorAction(title: primaryTitle, isPrimary: true, identifier: "openErrorSettings") {
                        router.tab = .settings
                    })
                }
                if module == .ai && hasContent {
                    actions.append(LineErrorAction(title: "重试", isPrimary: actions.isEmpty, identifier: "retryTranslation") {
                        triggerPrimaryAction()
                    })
                }
            }()
            ScrollView(showsIndicators: false) {
                LineErrorView(
                    title: errorInfo.title,
                    explanation: errorInfo.explanation,
                    technicalDetail: errorInfo.technicalDetail,
                    actions: actions,
                    accessibilityID: model.error != nil ? "errorBanner" : "quickNotice"
                )
                .padding(.top, 6)
            }
        } else if !displayedTranslation.isEmpty {
            let previewStart = module == .ai && model.result == nil ? model.startedAt : nil
            let attach = previewLifecycle.attachment(for: previewStart)
            VStack(alignment: .leading, spacing: 6) {
                if isTargetJapanese, store.settings.reader.showJapaneseFurigana,
                   targetFuriganaText == displayedTranslation, !targetFurigana.isEmpty {
                    SplitInteractiveRubyView(
                        text: displayedTranslation,
                        annotations: targetFurigana,
                        fontSize: typo.fontSize,
                        lineHeight: typo.lineHeight,
                        textColor: theme.lowerTextUIColor,
                        highlightColor: theme.scanLineUIColor,
                        highlightTextColor: theme.highlightTextUIColor,
                        sentenceHighlightColor: theme.scanLineUIColor.withAlphaComponent(0.30),
                        highlightedWords: wordPairs.highlight.targetWords,
                        highlightedSentence: wordPairs.highlight.targetSentence,
                        reduceMotion: reduceMotion,
                        exactManualMetrics: store.settings.translationTextSize != nil,
                        accessibilityID: "quickOutput",
                        attachPreview: attach,
                        onTapCharacter: { offset in
                            handleWordTap(at: offset, side: .target)
                        },
                        onTapBlank: {
                            if editingSource { editingSource = false }
                            else if showTextSizeSlider { closeTextSizeSlider() }
                            else { wordPairs.clear() }
                        },
                        onLookupDictionary: { word, sentence in
                            openDictionaryLookup(word: word, sentence: sentence)
                        },
                        onPinchScale: { scale, state in
                            handlePinchFontResize(scale: scale, state: state)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    SplitInteractiveTextView(
                        text: .constant(displayedTranslation),
                        isEditing: .constant(false),
                        allowEditing: false,
                        placeholder: "",
                        fontSize: typo.fontSize,
                        lineHeight: typo.lineHeight,
                        fontWeight: .medium,
                        textColor: theme.lowerTextUIColor,
                        placeholderColor: .clear,
                        highlightColor: theme.scanLineUIColor,
                        highlightTextColor: theme.highlightTextUIColor,
                        sentenceHighlightColor: theme.scanLineUIColor.withAlphaComponent(0.30),
                        highlightedWords: wordPairs.highlight.targetWords,
                        highlightedSentence: wordPairs.highlight.targetSentence,
                        reduceMotion: reduceMotion,
                        exactManualMetrics: store.settings.translationTextSize != nil,
                        accessibilityID: "quickOutput",
                        accessibilityLabelText: "译文",
                        attachPreview: attach,
                        onTapCharacter: { offset in
                            handleWordTap(at: offset, side: .target)
                        },
                        onTapBlank: {
                            if editingSource { editingSource = false }
                            else if showTextSizeSlider { closeTextSizeSlider() }
                            else { wordPairs.clear() }
                        },
                        onLookupDictionary: { word, sentence in
                            openDictionaryLookup(word: word, sentence: sentence)
                        },
                        onPinchScale: { scale, state in
                            handlePinchFontResize(scale: scale, state: state)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if let note = translationTargetNote {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(theme.lowerSecondary)
                        .lineLimit(2)
                        .accessibilityIdentifier("targetNote")
                }
            }
        } else if editingSource {
            Color.clear.contentShape(Rectangle()).onTapGesture { editingSource = false }
        } else {
            Color.clear
        }
    }

    private var activeInlineError: String? {
        if let err = model.error { return err }
        if module == .quick {
            switch quick.status {
            case .needsDownload(let pair):
                return "需要先在系统里下载「\(pair)」语言包才能使用快速翻译。"
            case .notice(let message):
                return message
            default:
                return nil
            }
        }
        return nil
    }

    private var activeEnableSuggestion: TargetLanguage? {
        model.enableSuggestion ?? (module == .quick ? quick.enableSuggestion : nil)
    }

    // MARK: - Image Mode Layers (Section 5: 识图 inside Translation Page)

    private func imageModeLayers(_ metrics: SplitStageGeometry) -> some View {
        let topBarHeight = SplitLineMetrics.imageTopY(topInset: metrics.topInset)
        let imageTransitionActive = imageModule.busy && !imageModule.provisional
        let bottomControlsTop = metrics.size.height - bottomControlsOffset(for: metrics) - SplitLineMetrics.bottomActionHeight
        // During full-screen StageWords transition (mockup #5), extend dark backdrop all the way to the bottom edge
        // so the light-bordered full-width Stop button sits cleanly on dark surface in both light & dark modes.
        let viewportHeight = max(120, bottomControlsTop - topBarHeight)
        let canvasHeight = imageTransitionActive
            ? max(120, metrics.size.height - topBarHeight)
            : viewportHeight
        let splitOffsetInCanvas = metrics.lineY - topBarHeight

        return ZStack(alignment: .top) {
            // Picture canvas spans from top bar bottom down to the bottom action bar.
            ZStack {
                imageTransitionActive ? theme.upperBackground : theme.lowerBackground
                if let image = imageModule.image {
                    AnimatableZoomedTranslationImage(
                        image: image,
                        pixels: imageModule.pixels,
                        items: imageModule.result.map { ImageTranslationLayout.items(in: $0) } ?? [],
                        original: imageModule.result == nil,
                        reader: store.settings.reader,
                        target: imageModule.result?.target ?? "",
                        enabled: !imageModule.busy,
                        scan: imageModule.activeScan, highlights: imageModule.recognizedBoxes,
                        splitLineViewportY: splitOffsetInCanvas,
                        maskActive: imageModule.result != nil,
                        toolbarInset: imageToolbarInset
                    ) { item in
                        if let result = imageModule.result {
                            blockReview = .init(result: result, blockID: item.blockID, imageItem: item)
                        }
                    }
                    .allowsHitTesting(!imageTransitionActive)
                    .id(imageModule.openID)
                    // Keep the actual scroll viewport above the controls. A mask on a
                    // full-height scroll view still leaves it behind the system glass.
                    .frame(height: viewportHeight)
                    .mask {
                        if imageTransitionActive {
                            VStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 56)
                            }
                        } else {
                            Color.black
                        }
                    }
                    .frame(height: canvasHeight, alignment: .top)

                    // 3.2 Image mode StageWords transition overlay (mockup #5):
                    // Reading: 82% dark veil + centered StageWords + 3-stage progress (识别/翻译/排版)
                    // Translating: 55% dark veil revealing lit recognized text boxes + StageWords 「正在翻译」
                    if imageModule.busy && !imageModule.provisional {
                        let isReading = imageModule.showsReading(reduceMotion: reduceMotion)
                        let srcLang = editorLanguages.source.targetLanguage ?? imageModule.detectedSourceLanguage
                        let words = StageWordsCatalog.pair(for: isReading ? .readingText : .translating, sourceLanguage: srcLang)
                        // The moving 82% veil is clipped to the actual photo in the zoom canvas.
                        let outerOpacity: Double = imageModule.activeScan == nil ? 0.55 : 0
                        GeometryReader { veilProxy in
                            let h = max(1, veilProxy.size.height)
                            // Center band behind StageWords + 3-stage progress sits at 97% opacity,
                            // feathering smoothly over 60pt above and below to outerOpacity (82% / 55%).
                            let bandHalf: CGFloat = 118
                            let feather: CGFloat = 60
                            let centerY = h * 0.5
                            let stop1 = min(1, max(0, (centerY - bandHalf - feather) / h))
                            let stop2 = min(1, max(stop1, (centerY - bandHalf) / h))
                            let stop3 = min(1, max(stop2, (centerY + bandHalf) / h))
                            let stop4 = min(1, max(stop3, (centerY + bandHalf + feather) / h))
                            ZStack {
                                LinearGradient(
                                    stops: [
                                        .init(color: theme.upperBackground.opacity(outerOpacity), location: 0),
                                        .init(color: theme.upperBackground.opacity(outerOpacity), location: stop1),
                                        .init(color: theme.upperBackground.opacity(0.97), location: stop2),
                                        .init(color: theme.upperBackground.opacity(0.97), location: stop3),
                                        .init(color: theme.upperBackground.opacity(outerOpacity), location: stop4),
                                        .init(color: theme.upperBackground.opacity(outerOpacity), location: 1)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: isReading)

                                VStack(alignment: .leading, spacing: 26) {
                                    StageWords(
                                        upperText: words.upper,
                                        lowerText: words.lower,
                                        preferredSize: StageWordsSizing.defaultPreferredSize,
                                        minSize: StageWordsSizing.defaultMinSize,
                                        upperColor: theme.scanLine,
                                        lowerColor: theme.upperText,
                                        lineColor: theme.scanLine,
                                        reduceMotionOverride: reduceMotion,
                                        startDate: imageStageStartDate,
                                        accessibilityAnnouncement: words.lower
                                    )
                                    .accessibilityIdentifier("imageStageWordsHeadline")

                                    StageProgressSegments(
                                        activeIndex: isReading ? 0 : 1,
                                        activeColor: theme.scanLine,
                                        activeTextColor: theme.upperText,
                                        inactiveTrackColor: theme.upperText.opacity(0.25),
                                        inactiveTextColor: theme.upperSecondary
                                    )
                                    .accessibilityIdentifier("imageModuleProgress")
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    }
                } else if imageModule.data != nil && imageModule.error == nil {
                    ZStack {
                        theme.upperBackground
                        StageWords(
                            upperText: "正在准备图片",
                            lowerText: "正在准备图片",
                            preferredSize: 44,
                            minSize: 32,
                            upperColor: theme.scanLine,
                            lowerColor: theme.upperText,
                            lineColor: theme.scanLine,
                            reduceMotionOverride: reduceMotion,
                            startDate: imageStageStartDate,
                            accessibilityAnnouncement: "正在准备图片"
                        )
                        .padding(.horizontal, 20)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text("选一张图片，译文会盖在原图上")
                        .font(.body)
                        .foregroundStyle(theme.lowerSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .accessibilityIdentifier("imageEmptyPrompt")
                }
            }
            .frame(width: metrics.size.width, height: canvasHeight)
            .clipped()
            .offset(y: topBarHeight)
            .sensoryFeedback(.impact(weight: .light), trigger: imageModule.result?.translated) { old, new in
                old == nil && new != nil
            }

            // Shallow dark top bar (height = topBarHeight ≈ 106 on 430×932)
            ZStack(alignment: .top) {
                theme.upperBackground
                HStack {
                    Button {
                        showModePopover = false
                        showLanguagePicker = true
                    } label: {
                        HStack(spacing: 6) {
                            Text(sourceHeaderLabel)
                                .scaledFont(size: 17, weight: .semibold, relativeTo: .headline, maxSize: 24)
                                .foregroundStyle(theme.upperText)
                                .lineLimit(1)
                            if showAutoBadge {
                                Text("自动识别")
                                    .scaledFont(size: 13, weight: .medium, relativeTo: .footnote, maxSize: 18)
                                    .foregroundStyle(theme.upperSecondary)
                                    .lineLimit(1)
                            }
                            Image(systemName: "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.upperSecondary)
                        }
                        .frame(height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sourceLanguageButton")

                    Spacer()

                    Image(systemName: "arrow.right")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.upperSecondary)
                        .accessibilityHidden(true)

                    Spacer()

                    Button {
                        showModePopover = false
                        showLanguagePicker = true
                    } label: {
                        HStack(spacing: 6) {
                            Text(effectiveTargetLanguage.title)
                                .scaledFont(size: 17, weight: .semibold, relativeTo: .headline, maxSize: 24)
                                .foregroundStyle(theme.upperText)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.upperSecondary)
                        }
                        .frame(height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("targetLanguageButton")
                }
                .padding(.horizontal, 20)
                .offset(y: metrics.headerTop)
            }
            .frame(width: metrics.size.width, height: topBarHeight, alignment: .top)
            .clipped()
        }
        .frame(width: metrics.size.width, height: metrics.size.height, alignment: .top)
    }

    // MARK: - Overlay Controls (Knob, Image Toolbar, Mode Popover, Bottom Action Row)

    private func overlayControls(_ metrics: SplitStageGeometry) -> some View {
        let bottomOffset = bottomControlsOffset(for: metrics)
        let actionTopY = metrics.size.height - bottomOffset - SplitLineMetrics.bottomActionHeight

        return ZStack(alignment: .top) {
            // Mode popover scrim (#8/#14: stop intercepting touches immediately once dismissing)
            if showModePopover {
                Color.clear
                    .contentShape(Rectangle())
                    .allowsHitTesting(showModePopover)
                    .onTapGesture {
                        showModePopover = false
                    }
            }

            // Center draggable knob on the orange dividing line.
            // In 识图 mode, keep the knob just below the top language bar when the line rests at the top
            // so it never covers the arrow between source and target languages (fix #17).
            if stopMotion == nil && showKnob && (module != .image || imageModule.result != nil) {
                let topBarHeight = SplitLineMetrics.imageTopY(topInset: metrics.topInset)
                let knobY = module == .image ? max(metrics.lineY, topBarHeight + 26) : metrics.lineY
                lineKnob(metrics)
                    .position(x: metrics.size.width / 2, y: knobY)
            }

            // Image mode floating glass toolbar above bottom row (section 5)
            // Hide the compact toolbar while full-screen StageWords stop bar owns the screen.
            if module == .image && imageToolbarHasContent && !(imageModule.busy && !imageModule.provisional) {
                imageGlassToolbar
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { imageToolbarHeight = $0 }
                    .padding(.horizontal, 16)
                    .frame(width: metrics.size.width)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, bottomOffset + SplitLineMetrics.bottomActionHeight + 10)
            }

            // Mode switcher popover anchored above the split chevron (section 4.2 & 3)
            if showModePopover {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        TranslationModePopover(
                            selected: module,
                            aiModelName: store.settings.displayName(for: store.settings.activeID),
                            hasAIKey: hasAIKey
                        ) { chosen in
                            // #8/#14: Dismiss synchronously so the scrim and popover stop eating taps immediately.
                            showModePopover = false
                            selectModuleFromPopover(chosen)
                        }
                        .padding(.trailing, 16)
                        .padding(.bottom, bottomOffset + SplitLineMetrics.bottomActionHeight + 10)
                    }
                }
                .allowsHitTesting(showModePopover)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.86, anchor: UnitPoint(x: 0.88, y: 1.0)).combined(with: .opacity))
            }

            // Bottom action bar OR in-place 58pt WakeSlider (3.1) OR full-width 58pt Stop bar during StageWords (3.2)
            let showFullWidthStop = (showStageWords && module != .image) || (module == .image && imageModule.busy && !imageModule.provisional)
            ZStack {
                if showTextSizeSlider && module != .image && !showFullWidthStop {
                    textSizeSliderBar
                        .allowsHitTesting(showTextSizeSlider && !showFullWidthStop)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .bottom)))
                } else if !showFullWidthStop {
                    // Remove the split control from the accessibility tree when
                    // the full bar takes over. Both advertise the same Stop.
                    bottomActionRow(metrics)
                        .allowsHitTesting(!showFullWidthStop && !showTextSizeSlider)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
                }
                // Keep Stop above the outgoing glass row from the first frame.
                stageWordsStopBar(active: showFullWidthStop)
                    .allowsHitTesting(showFullWidthStop)
                    .zIndex(1)
            }
            .frame(width: metrics.size.width, height: SplitLineMetrics.bottomActionHeight)
            .zIndex(20)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.26), value: showTextSizeSlider)
            .animation(reduceMotion ? nil : .easeInOut(duration: StageWordsCycle.stopFadeDuration), value: showFullWidthStop)
            .position(x: metrics.size.width / 2, y: actionTopY + SplitLineMetrics.bottomActionHeight / 2)
        }
        .frame(width: metrics.size.width, height: metrics.size.height)
        .lineToastHost(bottomOffset: bottomOffset + SplitLineMetrics.bottomActionHeight + 16 + stoppedImageInset)
    }

    // On large text the resume toolbar wraps. Leave its button accessible
    // throughout the stop acknowledgement, without moving the toolbar.
    private var stoppedImageInset: CGFloat {
        guard module == .image, stoppedToastID != nil, imageToolbarHasContent, !imageModule.busy else { return 0 }
        return imageToolbarHeight + 10
    }

    private var canSwapLanguages: Bool {
        guard !model.busy else { return false }
        switch module {
        case .image: return false
        case .quick: return quick.canSwap(source: model.text)
        case .ai: return !model.isTranslating && model.result?.incomplete != true
        }
    }

    private func lineKnob(_ metrics: SplitStageGeometry) -> some View {
        let isImage = module == .image
        let iconName = canSwapLanguages ? "arrow.up.arrow.down" : "chevron.up.chevron.down"
        let range = isImage
            ? SplitLineMetrics.imageDragRange(
                height: metrics.size.height,
                topInset: metrics.topInset,
                bottomInset: metrics.bottomInset,
                toolbarHeight: imageToolbarInset
            )
            : SplitLineMetrics.translateDragRange(
                height: metrics.size.height,
                topInset: metrics.topInset,
                bottomInset: keyboardHeight > 0 ? keyboardHeight : metrics.bottomInset
            )

        return ZStack {
            Image(systemName: iconName)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(theme.lowerText)
                .rotationEffect(.degrees(isImage ? 0 : swapAngle))
        }
        .frame(width: 48, height: 48)
        .splitGlass(Circle(), fallback: theme.lowerCard, interactive: true)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 7, x: 0, y: 3)
        .contentShape(Circle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartY == nil {
                        dragStartY = stage.displayedY
                        swapAllowedAtTouchDown = canSwapLanguages
                        #if DEBUG
                        if DebugFixtures.batchedQuick { DebugFixtures.quickDividerDown() }
                        #endif
                    }
                    let dy = value.translation.height
                    if abs(dy) > 5 {
                        isDraggingKnob = true
                        stage.setPersistentGlow(true, reason: "dragKnob")
                    }
                    if isDraggingKnob, let start = dragStartY {
                        let clamped = min(range.upperBound, max(range.lowerBound, start + dy))
                        stage.setImmediate(clamped, for: .translate, activeTab: router.tab, rememberAsDesired: true)
                        if !isImage { customSplitY = clamped }
                    }
                }
                .onEnded { _ in
                    let tappedSwap = !isDraggingKnob && swapAllowedAtTouchDown
                    #if DEBUG
                    if DebugFixtures.batchedQuick && !swapAllowedAtTouchDown && !isDraggingKnob && quick.status == .done {
                        DebugFixtures.quickCompletedDuringPress()
                    }
                    #endif
                    dragStartY = nil
                    swapAllowedAtTouchDown = false
                    isDraggingKnob = false
                    stage.setPersistentGlow(false, reason: "dragKnob")
                    if tappedSwap {
                        performLanguageSwap()
                    }
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isImage ? "对比原图和译文" : canSwapLanguages ? "对调原文和译文语言" : "调整原文和译文区域高度")
        .accessibilityHint(isImage ? "上下轻扫移动橙线露出原图或译文" :
            canSwapLanguages ? "轻点对调语言，上下拖动调整两半高度" : "上下轻扫调整两半高度，翻译完成后可对调语言")
        .accessibilityValue(isImage ? imageRevealAccessibilityValue(metrics: metrics, range: range) : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if canSwapLanguages { performLanguageSwap() }
        }
        .accessibilityAction(named: isImage ? "显示更多原图" : "扩大原文区") {
            let next = min(range.upperBound, stage.lineY + 72)
            stage.setDesiredY(next, for: .translate, activeTab: router.tab, animated: true, duration: 0.25, reduceMotion: reduceMotion)
            if !isImage { customSplitY = next }
        }
        .accessibilityAction(named: isImage ? "显示更多译文" : "扩大译文区") {
            let next = max(range.lowerBound, stage.lineY - 72)
            stage.setDesiredY(next, for: .translate, activeTab: router.tab, animated: true, duration: 0.25, reduceMotion: reduceMotion)
            if !isImage { customSplitY = next }
        }
        .accessibilityAdjustableAction { direction in
            let step: CGFloat = 72
            let next: CGFloat
            switch direction {
            case .increment: next = min(range.upperBound, stage.lineY + step)
            case .decrement: next = max(range.lowerBound, stage.lineY - step)
            @unknown default: return
            }
            stage.setDesiredY(next, for: .translate, activeTab: router.tab, animated: true, duration: 0.25, reduceMotion: reduceMotion)
            if !isImage { customSplitY = next }
        }
        .accessibilityIdentifier(isImage ? "imageSplitKnob" : "swapLanguagesButton")
    }

    private func imageRevealAccessibilityValue(metrics: SplitStageGeometry, range: ClosedRange<CGFloat>) -> String {
        let span = max(1, range.upperBound - range.lowerBound)
        let ratio = min(1, max(0, (metrics.lineY - range.lowerBound) / span))
        return "露出原图 \(Int((ratio * 100).rounded()))%"
    }

    private var imageGlassToolbar: some View {
        VStack(spacing: 8) {
            if imageModule.busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(imageModule.showsReading(reduceMotion: reduceMotion) ? "正在识别文字" : (imageModule.provisional ? "先显示系统译文，AI 译文稍后替换" : "正在翻译"))
                        .font(.subheadline)
                        .foregroundStyle(theme.lowerText)
                        .accessibilityIdentifier("imageModuleProgress")
                    Spacer()
                    Button("取消") { cancelActiveTranslation() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.lowerAccent)
                        .accessibilityIdentifier("cancelImageModule")
                }
            } else if imageModule.data != nil, imageModule.result == nil, imageModule.error == nil {
                HStack {
                    Text("翻译已取消").font(.subheadline).foregroundStyle(theme.lowerSecondary)
                    Spacer()
                    Button("继续翻译") { imageModule.translate() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.lowerAccent)
                        .accessibilityIdentifier("resumeImageTranslation")
                }
            }

            if let error = imageModule.error {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error).font(.footnote).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("imageModuleError")
                    HStack(spacing: 10) {
                        if let language = imageModule.enableSuggestion {
                            Button("开启\(language.title)并翻译") { imageModule.enableSuggestedLanguage() }
                                .buttonStyle(LinePrimaryButtonStyle(height: 44, cornerRadius: 16, fontSize: 16, variant: .primary, fullWidth: false))
                                .accessibilityIdentifier("enableLanguageButton")
                        }
                        if let data = imageModule.data {
                            Button("重试") {
                                if imageModule.image == nil {
                                    imageModule.open(data, direction: imageModule.direction, languages: imageModule.actionLanguages)
                                } else { imageModule.retry() }
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .accessibilityIdentifier("retryImageModule")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if imageModule.upgraded {
                Label("已换成 AI 译文", systemImage: "sparkles")
                    .font(.caption).foregroundStyle(theme.lowerSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("imageModuleUpgraded")
            }

            if let notice = imageModule.notice {
                Label(notice, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(theme.lowerSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("imageModuleNotice")
            }

            if let notices = imageModule.result?.cardNotices,
               let note = LanguageIdentification.joined(notices.note, notices.inline) {
                Label(note, systemImage: "arrow.triangle.branch")
                    .font(.caption).foregroundStyle(theme.lowerSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("imageModuleTargetNote")
            }

            if imageModule.result?.hasMissingRows == true && imageModule.result?.localRecovery != .changeLanguage && !imageModule.busy {
                Button(imageModule.result?.needsLanguagePack == true ? "准备语言包并续译" : "重试未译部分") { imageModule.retryMissing() }
                    .font(.caption.weight(.semibold))
            }

            if imageModule.result != nil && !imageModule.provisional {
                HStack(spacing: 0) {
                    imageBarAction("阅读", systemImage: "text.alignleft", id: "imageModuleRead") { showImageReader = true }
                    imageBarAction("查词", systemImage: "book", id: "imageModuleLookUp") { showImageLookup = true }
                    imageBarAction("重新翻译", systemImage: "arrow.clockwise", id: "imageModuleRetranslate") { imageModule.translate(force: true) }
                    imageBarAction("分享", systemImage: "square.and.arrow.up", id: "imageModuleShare") {
                        shareRenderedImage()
                    }
                }
                .disabled(imageModule.busy || sharingImage)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .splitGlass(
            RoundedRectangle(cornerRadius: 18, style: .continuous),
            fallback: theme.lowerCard,
            interactive: false
        )
        .shadow(color: .black.opacity(0.12), radius: 12, x: 0, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("imageGlassToolbar")
    }

    private func imageBarAction(_ title: String, systemImage: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage).font(.system(size: 16, weight: .medium))
                Text(title).font(.caption2.weight(.medium))
            }
            // A bright image shows through the dark glass behind these labels.
            .foregroundStyle(colorScheme == .dark ? theme.lowerText : theme.lowerAccent)
            .frame(maxWidth: .infinity, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.94))
        .accessibilityIdentifier(id)
    }

    private var stopButtonFill: UIColor {
        guard module != .image else { return theme.upperTextUIColor.withAlphaComponent(0.08) }
        // The text pane sweeps past Stop before the split row returns. Keep
        // the same 8% tint over the upper colour even over the light pane.
        let surface = theme.upperBackgroundRGB
        let ink = ThemeRGB.splitUpperText
        return UIColor(rgb: ThemeRGB(
            red: surface.red * 0.92 + ink.red * 0.08,
            green: surface.green * 0.92 + ink.green * 0.08,
            blue: surface.blue * 0.92 + ink.blue * 0.08
        ))
    }

    private func stageWordsStopBar(active: Bool) -> some View {
        StageStopControlButton(
            active: active,
            title: "停止",
            textColor: theme.upperTextUIColor,
            borderColor: theme.upperTextUIColor.withAlphaComponent(0.42),
            fillColor: stopButtonFill,
            reduceMotion: reduceMotion,
            accessibilityLabelText: module == .image ? "停止识图" : "停止翻译",
            accessibilityID: module == .image ? "cancelImageModule" : "cancelTranslation"
        ) {
            cancelActiveTranslation()
        }
        .frame(maxWidth: .infinity)
        .frame(height: SplitLineMetrics.bottomActionHeight)
        .padding(.horizontal, 16)
    }

    private var textSizeSliderBar: some View {
        let autoFont = Double(autoTextMetrics.fontSize)
        let currentFont = store.settings.translationTextSize ?? autoFont
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return WakeSlider(
            value: Binding(
                get: { currentFont },
                set: { newValue in
                    setManualTranslationFontSize(newValue)
                }
            ),
            range: SplitLineMetrics.translationTextSizeRange,
            step: 1,
            autoValue: autoFont,
            isAuto: store.settings.translationTextSize == nil,
            onResetToAuto: {
                try? store.change { $0.translationTextSize = nil }
            },
            showConfirmButton: true,
            onConfirm: {
                closeTextSizeSlider()
            },
            staggerOnAppear: true,
            accessibilityLabelText: "译文字号",
            accessibilityValueFormatter: { v, isAuto in
                isAuto ? "\(Int(v.rounded()))，自动" : "\(Int(v.rounded()))"
            },
            accessibilityID: "translationTextSizeSlider"
        )
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity)
        .frame(height: SplitLineMetrics.bottomActionHeight)
        .splitGlass(shape, fallback: theme.lowerCard, interactive: false)
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 8, x: 0, y: 2)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("translationTextSizeBar")
    }

    private func openTextSizeSlider() {
        editingSource = false
        showModePopover = false
        wordPairs.clear()
        // 3.1: If the dividing line was dragged off-center, glide back to exact center in 0.32s.
        if customSplitY != nil {
            customSplitY = nil
            let centerY = SplitLineMetrics.translateY(
                height: stage.screenSize.height,
                topInset: stage.topInset,
                bottomInset: stage.bottomInset,
                keyboardHeight: keyboardHeight
            )
            stage.setDesiredY(centerY, for: .translate, activeTab: router.tab, animated: true, duration: 0.32, reduceMotion: reduceMotion)
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) {
            showTextSizeSlider = true
        }
    }

    private func closeTextSizeSlider() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) {
            showTextSizeSlider = false
        }
    }

    private func setManualTranslationFontSize(_ value: Double) {
        let clamped = min(
            SplitLineMetrics.translationTextSizeRange.upperBound,
            max(SplitLineMetrics.translationTextSizeRange.lowerBound, value.rounded())
        )
        guard store.settings.translationTextSize != clamped else { return }
        try? store.change { $0.translationTextSize = clamped }
    }

    private func handlePinchFontResize(scale: CGFloat, state: UIGestureRecognizer.State) {
        guard module != .image else { return }
        switch state {
        case .began:
            pinchStartSize = store.settings.translationTextSize ?? Double(autoTextMetrics.fontSize)
            if !showTextSizeSlider { openTextSizeSlider() }
        case .changed:
            let base = pinchStartSize ?? Double(autoTextMetrics.fontSize)
            let next = base * Double(scale)
            setManualTranslationFontSize(next)
        case .ended, .cancelled, .failed:
            pinchStartSize = nil
        default:
            break
        }
    }

    private func bottomActionRow(_ metrics: SplitStageGeometry) -> some View {
        let gap: CGFloat = metrics.size.width < 390 ? 6 : 8
        let iconWidth = SplitLineMetrics.bottomIconWidth(availableWidth: metrics.size.width, spacing: gap)
        let iconShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let primaryShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return HStack(spacing: gap) {
            // 1. Photo picker (iconWidth × 58, icon 22, cornerRadius 18)
            PhotosPicker(selection: $photo, matching: .images) {
                Image(systemName: "photo")
            }
            .buttonStyle(LineBottomIconButtonStyle(width: iconWidth, height: SplitLineMetrics.bottomActionHeight))
            .accessibilityLabel("选择照片")
            .accessibilityIdentifier("choosePhoto")
            .reportLayoutFrame("choosePhoto")

            // 2. Camera (iconWidth × 58, icon 22, cornerRadius 18)
            Button {
                openCamera()
            } label: {
                Image(systemName: "camera")
            }
            .buttonStyle(LineBottomIconButtonStyle(width: iconWidth, height: SplitLineMetrics.bottomActionHeight))
            .accessibilityLabel("拍照")
            .accessibilityIdentifier("takePhoto")
            .reportLayoutFrame("takePhoto")

            // 3. System UIPasteControl (iconWidth × 58, solid background so it never renders grey)
            ClipboardPasteButton(
                imagesOnly: module == .image,
                backgroundColor: theme.lowerCardUIColor,
                foregroundColor: theme.lowerTextUIColor
            ) { providers in
                editingSource = false
                showModePopover = false
                transition.markQuickSweepPending()
                model.paste(providers, imagesOnly: module == .image)
            }
            .frame(width: iconWidth, height: SplitLineMetrics.bottomActionHeight)
            .clipShape(iconShape)
            .overlay { iconShape.strokeBorder(theme.lowerSeparator, lineWidth: 0.7) }

            // 4. Recent translations (iconWidth × 58, icon 22, cornerRadius 18)
            Button {
                editingSource = false
                showModePopover = false
                showRecentSheet = true
            } label: {
                Image(systemName: "clock")
            }
            .buttonStyle(LineBottomIconButtonStyle(width: iconWidth, height: SplitLineMetrics.bottomActionHeight))
            .accessibilityLabel("最近翻译")
            .accessibilityIdentifier("recentTranslationsButton")
            .reportLayoutFrame("recentTranslationsButton")

            // 5. Primary action split button (>= 118pt wide, 58pt tall, cornerRadius 20, orange bottom line)
            primarySplitButton(shape: primaryShape)
                .reportLayoutFrame("translateButton")
        }
        .glassGroup(spacing: gap)
        .padding(.horizontal, 16)
        .frame(width: metrics.size.width, height: SplitLineMetrics.bottomActionHeight)
    }

    private func primarySplitButton(shape: RoundedRectangle) -> some View {
        SplitPrimaryControl(
            shape: shape,
            isTranslatingNow: isTranslatingNow,
            primaryActionTitle: primaryActionTitle,
            stageStart: module == .image ? imageModule.stageStartedAt : model.phaseStartedAt,
            stepLabel: module == .image
                ? (imageModule.stage == .reading ? "识字" : "翻译")
                : (model.phase == .recognizing ? "识字" : (model.phase == .understanding ? "看图" : "翻译")),
            showModePopover: showModePopover,
            onPrimaryTap: {
                showModePopover = false
                if isTranslatingNow {
                    cancelActiveTranslation()
                } else {
                    triggerPrimaryAction()
                }
            },
            onSwitchModeTap: {
                editingSource = false
                withAnimation(reduceMotion ? nil : .timingCurve(0.2, 0.9, 0.3, 1.0, duration: 0.19)) {
                    showModePopover.toggle()
                }
            }
        )
    }

    private var primaryActionTitle: String {
        switch module {
        case .quick: return "快速翻译"
        case .ai: return "AI 翻译"
        case .image: return "识图"
        }
    }

    // MARK: - Actions & Transitions

    private func currentRestingY() -> CGFloat {
        if module == .image {
            return SplitLineMetrics.imageTopY(topInset: stage.topInset)
        }
        if keyboardHeight > 0 {
            return SplitLineMetrics.translateY(
                height: stage.screenSize.height,
                topInset: stage.topInset,
                bottomInset: stage.bottomInset,
                keyboardHeight: keyboardHeight
            )
        }
        if let customSplitY {
            let range = SplitLineMetrics.translateDragRange(
                height: stage.screenSize.height,
                topInset: stage.topInset,
                bottomInset: stage.bottomInset
            )
            return min(range.upperBound, max(range.lowerBound, customSplitY))
        }
        return SplitLineMetrics.translateY(
            height: stage.screenSize.height,
            topInset: stage.topInset,
            bottomInset: stage.bottomInset
        )
    }

    private func handleWordTap(at offset: Int, side: WordPairs.Side) {
        showModePopover = false
        guard !model.text.isEmpty, !displayedTranslation.isEmpty else { return }
        wordPairs.tap(
            at: offset,
            on: side,
            source: model.text,
            target: displayedTranslation,
            store: store,
            reduceMotion: reduceMotion
        )
    }

    private func openDictionaryLookup(word: String, sentence: String?) {
        editingSource = false
        showModePopover = false
        dictionaryLookup = LookupRequest(word: word, sentence: sentence)
    }

    private func clearAll() {
        editingSource = false
        showModePopover = false
        wordPairs.clear()
        model.clear()
        imageModule.clear()
        quick.reset()
        customSplitY = nil
        finishTranslationTransition(reason: .cleared)
        let rest = currentRestingY()
        stage.setDesiredY(rest, for: .translate, activeTab: router.tab, animated: true, duration: 0.32, reduceMotion: reduceMotion)
    }

    private func retranslateFromHistory(_ saved: TranslationResult) {
        guard !saved.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        finishTranslationTransition(reason: .openedHistory)
        if module == .image {
            moduleChangedByApp = true
            suppressModuleChangeSideEffect = true
            module = .ai
        }
        editingSource = false
        wordPairs.clear()
        imageModule.clear()
        model.clear()
        model.text = saved.original
        if module == .quick {
            transition.markQuickSweepPending()
            quick.reset()
            quick.request(saved.original, settings: store.settings, origin: .keyboard)
            if quick.status == .done {
                finishTranslationTransition(reason: .completedWithReveal)
            }
        } else {
            startAITranslation(forceRefresh: true)
        }
    }

    private func triggerPrimaryAction() {
        interruptStop()
        editingSource = false
        wordPairs.clear()
        switch module {
        case .quick:
            if model.imageData != nil && !hasText {
                transition.markQuickSweepPending()
                model.recognizeForQuick()
            } else if hasText {
                transition.markQuickSweepPending()
                quick.reset()
                quick.request(model.text, settings: store.settings, origin: model.imageData == nil ? .keyboard : .external)
                if quick.status == .done {
                    finishTranslationTransition(reason: .completedWithReveal)
                }
            }
        case .ai:
            guard hasContent else { return }
            startAITranslation(forceRefresh: model.result != nil)
        case .image:
            if let data = imageModule.data ?? model.imageData {
                if imageModule.data == nil {
                    openInlineImage(data)
                } else {
                    imageModule.translate(force: true)
                }
            }
        }
    }

    private func stageHeadlineY(height: CGFloat, actionTop: CGFloat) -> CGFloat {
        min(540, max(height * 0.48, actionTop - 216))
    }

    private func interruptStop() {
        stopTask?.cancel()
        stopTask = nil
        fadingHeadline = nil
        if let id = stoppedToastID { LineToastCenter.shared.dismiss(id: id) }
        stoppedToastID = nil
        guard let motion = stopMotion else { return }
        stopMotion = nil
        showKnob = true
        stage.setImmediate(motion.restY, for: .translate, activeTab: router.tab)
        syncTabBarAppearance()
    }

    private func cancelActiveTranslation() {
        interruptStop()
        let now = Date()
        let height = stage.screenSize.height
        let buttonTop = height - bottomControlsOffset(height: height, bottomInset: stage.bottomInset) - SplitLineMetrics.bottomActionHeight
        let rest = module == .image ? SplitLineMetrics.imageTopY(topInset: stage.topInset) : currentRestingY()
        // In full-screen text mode the divider is offscreen. Continue from
        // the visible stroke crossing the headline, at its current phase.
        let headline = stageHeadlineY(height: height, actionTop: buttonTop)
        let fraction = StageWordsCycle.lineFraction(elapsed: now.timeIntervalSince(stageWordsStartDate))
        let origin = showStageWords ? headline + (StageWordsSizing.defaultPreferredSize * 1.19).rounded() * fraction : stage.lineY
        let animate = !reduceMotion && router.tab == .translate
        // A cancelled retranslation restores its previous completed result in
        // the same view. Only an uncommitted first translation leaves the pane.
        if module == .ai, model.result == nil, !model.streamingText.isEmpty {
            previewLifecycle.dismiss(startedAt: model.startedAt, animated: animate)
        }
        if animate {
            if showStageWords {
                fadingHeadline = (currentHeadlineAction, fraction, model.phaseStartedAt)
            }
            stopMotion = StopLineMotion(start: now, originY: origin, buttonY: buttonTop - 6, restY: rest)
        }
        withAnimation(animate ? .easeOut(duration: StopLineMotion.squeeze) : nil) {
            if module == .image {
                imageModule.cancel()
            } else {
                model.cancel()
                if module == .quick { quick.reset() }
            }
            finishTranslationTransition(reason: .stopped)
        }
        guard animate else {
            stoppedToastID = LineToastCenter.shared.show("已停止", systemImage: "stop.fill")
            return
        }
        stopTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(StopLineMotion.squeeze))
                guard !Task.isCancelled, stopMotion?.start == now else { return }
                fadingHeadline = nil
                syncTabBarAppearance()
                stoppedToastID = LineToastCenter.shared.show("已停止", systemImage: "stop.fill")
                if stage.isLineDisplaced(from: rest) {
                    stage.move(to: rest, for: .translate, activeTab: router.tab,
                               duration: StopLineMotion.vibration, glow: false)
                }
                try await Task.sleep(for: .seconds(max(0, StopLineMotion.duration - Date().timeIntervalSince(now))))
                guard !Task.isCancelled, stopMotion?.start == now else { return }
                stopMotion = nil
                showKnob = true
                stopTask = nil
            } catch { return }
        }
    }

    private var isTextBusy: Bool {
        module != .image && (model.busy || (module == .quick && quick.status == .translating && transition.pendingQuickSweep))
    }

    private func syncTabBarAppearance() {
        let isImageDark = module == .image && imageModule.busy && !imageModule.provisional
        stage.preferDarkTabBar = router.tab == .translate
            && transition.usesDarkTabBar(imageActive: isImageDark, fadingHeadline: fadingHeadline != nil)
    }

    private func handleTabChanged(from oldTab: AppRouter.Tab, to newTab: AppRouter.Tab) {
        if oldTab == .translate && newTab != .translate {
            if keyboardHeight > 0 {
                keyboardHeight = 0
                stage.recordDesiredY(currentRestingY(), for: .translate)
            }
            interruptStop()
            if sweepCleanupTask != nil {
                sweepCleanupTask?.cancel()
                sweepCleanupTask = nil
                if !isTextBusy {
                    transition.completeSweepCleanup()
                    showKnob = true
                }
            }
            transition.handleLeftTranslateTab()
            stage.preferDarkTabBar = false
            return
        }
        guard newTab == .translate else { return }
        let isImageBusy = module == .image && imageModule.busy && !imageModule.provisional
        let targetY = module == .image ? SplitLineMetrics.imageTopY(topInset: stage.topInset) : currentRestingY()
        let action = transition.handleReturnedToTranslateTab(
            isBusy: isTextBusy,
            isImageTransitionBusy: isImageBusy,
            at: Date().timeIntervalSinceReferenceDate,
            reduceMotion: reduceMotion,
            // The previous tab's divider is a valid starting position.
            isLineDisplaced: stage.holdLowerAtY != nil
        )
        syncTabBarAppearance()
        switch action {
        case .lowerToFullScreenDark:
            showKnob = false
            stage.resumeBusyTranslation(rest: targetY, reduceMotion: reduceMotion)
        case .restoreToRest:
            stage.setPersistentGlow(false, reason: "translating")
            stage.setDesiredY(targetY, for: .translate, activeTab: router.tab, animated: true,
                              duration: TabDividerMotion.duration, reduceMotion: reduceMotion)
            showKnob = true
        case .none, .sweepToRest, .recordRestInBackground:
            if isTextBusy && !showStageWords && stageDelayTask == nil {
                scheduleStageWordsIfNeeded(preserveStart: true)
            }
        }
    }

    private func handleModelBusyEnded() {
        guard stopMotion == nil else { return }
        if module == .ai {
            if !transition.aiSweepTriggeredForJob {
                finishTranslationTransition(reason: model.error != nil ? .failed : .completedWithoutReveal)
            }
        } else if module == .quick {
            if model.error == nil, hasText, transition.pendingQuickSweep {
                if quick.status == .done {
                    handoffStageWordsToSweep()
                } else {
                    if quick.status != .translating {
                        quick.request(model.text, settings: store.settings, origin: model.imageData == nil ? .keyboard : .external)
                    }
                    if quick.status == .done {
                        handoffStageWordsToSweep()
                    } else if quick.status != .translating {
                        finishTranslationTransition(reason: .completedWithoutReveal)
                    }
                }
            } else {
                finishTranslationTransition(reason: model.error != nil ? .failed : .completedWithoutReveal)
            }
        } else {
            finishTranslationTransition(reason: .completedWithoutReveal)
        }
        if model.result == nil && model.error == nil { showTranslationReader = false }
    }

    private func handleQuickStatusChanged(_ newStatus: QuickTranslator.Status) {
        guard module == .quick else { return }
        switch newStatus {
        case .done:
            let rest = currentRestingY()
            if transition.pendingQuickSweep || showStageWords || transition.lineLoweredToBottom || stage.isLineDisplaced(from: rest) {
                handoffStageWordsToSweep()
            }
        case .translating:
            interruptStop()
            if transition.pendingQuickSweep && !showStageWords && stageDelayTask == nil {
                scheduleStageWordsIfNeeded(preserveStart: true)
            }
        case .notice, .needsDownload, .idle:
            if !model.busy && stopMotion == nil {
                let rest = currentRestingY()
                if showStageWords || transition.lineLoweredToBottom || transition.pendingQuickSweep || stage.isLineDisplaced(from: rest) {
                    finishTranslationTransition(reason: .failed)
                }
            }
        }
    }

    private func scheduleStageWordsIfNeeded(preserveStart: Bool = false) {
        interruptStop()
        stageDelayTask?.cancel()
        deferredSweepTask?.cancel()
        sweepCleanupTask?.cancel()
        sweepCleanupTask = nil
        let now = Date().timeIntervalSinceReferenceDate
        if !preserveStart || transition.stageWordsGate.startedAt == nil {
            transition.beginJob(at: now, isQuick: module == .quick)
        }
        let startedAt = transition.stageWordsGate.startedAt ?? now
        let remainingDelay = max(0, StageWordsCycle.appearDelay - (now - startedAt))
        stageDelayTask = Task { @MainActor in
            if remainingDelay > 0.005 {
                try? await Task.sleep(for: .milliseconds(Int((remainingDelay * 1000).rounded())))
            }
            guard !Task.isCancelled, module != .image else { return }
            guard isTextBusy else { return }
            if module == .ai && !model.streamingText.isEmpty && model.phase == .translating { return }
            let current = Date().timeIntervalSinceReferenceDate
            let rest = currentRestingY()
            stage.recordDesiredY(rest, for: .translate)
            let action = transition.activateStageWordsIfReady(
                at: current,
                isOnTranslateTab: router.tab == .translate,
                reduceMotion: reduceMotion
            )
            syncTabBarAppearance()
            if action == .lowerToFullScreenDark {
                showKnob = false
                stage.setImmediate(stage.screenSize.height, for: .translate, activeTab: router.tab, rememberAsDesired: false, holdLowerAt: rest)
                stage.setPersistentGlow(true, reason: "translating")
            }
        }
    }

    private func handoffStageWordsToSweep() {
        stageDelayTask?.cancel()
        stageDelayTask = nil
        deferredSweepTask?.cancel()
        let remaining = transition.remainingMinimumDwell(at: Date().timeIntervalSinceReferenceDate, reduceMotion: reduceMotion)
        if showStageWords && remaining > 0.02 && !reduceMotion && router.tab == .translate {
            deferredSweepTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int((remaining * 1000).rounded())))
                guard !Task.isCancelled else { return }
                finishTranslationTransition(reason: .completedWithReveal)
            }
        } else {
            finishTranslationTransition(reason: .completedWithReveal)
        }
    }

    /// Unified exit for all transition endings (AI, Quick, image OCR, error, stop, clear, mode switch, history).
    private func finishTranslationTransition(reason: TranslationTransitionState.EndReason) {
        if reason != .stopped { interruptStop() }
        stageDelayTask?.cancel()
        stageDelayTask = nil
        deferredSweepTask?.cancel()
        deferredSweepTask = nil
        sweepCleanupTask?.cancel()
        sweepCleanupTask = nil

        stage.setPersistentGlow(false, reason: "translating")

        let targetY = module == .image
            ? SplitLineMetrics.imageTopY(topInset: stage.topInset)
            : currentRestingY()
        let displaced = stage.isLineDisplaced(from: targetY)
        let wasShowingStageWords = showStageWords

        let action = transition.finish(
            reason: reason,
            isOnTranslateTab: router.tab == .translate,
            reduceMotion: reduceMotion,
            isLineDisplaced: displaced
        )
        syncTabBarAppearance()
        if reason == .stopped, stopMotion != nil {
            stage.recordDesiredY(targetY, for: .translate)
            showKnob = false
            return
        }

        switch action {
        case .recordRestInBackground:
            stage.recordDesiredY(targetY, for: .translate)
            showKnob = true

        case .sweepToRest:
            if !editingSource {
                sourceScrollToTopToken &+= 1
            }
            showKnob = false
            stage.sweep(
                from: stage.screenSize.height,
                to: targetY,
                for: .translate,
                activeTab: router.tab,
                duration: 0.85,
                holdLower: true,
                reduceMotion: false
            )
            sweepCleanupTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(850))
                guard !Task.isCancelled else { return }
                transition.completeSweepCleanup()
                syncTabBarAppearance()
                withAnimation(.easeIn(duration: 0.16)) { showKnob = true }
            }

        case .restoreToRest(let fadeWords):
            if (fadeWords || wasShowingStageWords) && !reduceMotion {
                withAnimation(.easeOut(duration: StageWordsCycle.stopFadeDuration)) {
                    showKnob = true
                }
                stage.move(to: targetY, for: .translate, activeTab: router.tab, duration: 0.32, glow: false, holdLowerAt: nil, reduceMotion: false)
            } else {
                stage.setImmediate(targetY, for: .translate, activeTab: router.tab, rememberAsDesired: true, holdLowerAt: nil)
                showKnob = true
            }

        case .none, .lowerToFullScreenDark:
            if router.tab == .translate && stage.isLineDisplaced(from: targetY) {
                stage.move(to: targetY, for: .translate, activeTab: router.tab, duration: 0.32, glow: false, holdLowerAt: nil, reduceMotion: reduceMotion)
            }
            showKnob = true
        }
    }

    private func currentLanguageSnapshot() -> LanguageSnapshot {
        LanguageSnapshot(
            source: store.settings.source,
            target: store.settings.target,
            enabled: store.settings.enabledLanguages,
            priority: store.settings.languagePriority
        )
    }

    private func isHandledLanguageSnapshot() -> Bool {
        guard let handledLanguageSnapshot else { return false }
        return handledLanguageSnapshot == currentLanguageSnapshot()
    }

    private func startAITranslation(forceRefresh: Bool = false, visual: Bool = false) {
        interruptStop()
        editingSource = false
        wordPairs.clear()
        transition.beginJob(at: Date().timeIntervalSinceReferenceDate, isQuick: false)
        model.translate(forceRefresh: forceRefresh, visual: visual)
        if model.busy {
            // Keep resting line remembered; actual full-screen drop happens in scheduleStageWordsIfNeeded()
            // only if the request takes >= 0.35s, preventing flashes on instant errors/cached hits.
            stage.recordDesiredY(currentRestingY(), for: .translate)
        } else if model.result != nil {
            transition.markAISweepTriggered()
            finishTranslationTransition(reason: .completedWithReveal)
        }
    }

    /// Backwards-compatible wrapper routing through the unified transition exit.
    private func performSweepToRest() {
        finishTranslationTransition(reason: .completedWithReveal)
    }

    /// 0.90s sweep from bottom of image to top bar when 识图 finishes its first translation.
    private func performImageFirstSweep() {
        let topY = SplitLineMetrics.imageTopY(topInset: stage.topInset)
        let bottomY = SplitLineMetrics.bottomActionTop(height: stage.screenSize.height, bottomInset: stage.bottomInset)
        guard router.tab == .translate else {
            stage.recordDesiredY(topY, for: .translate)
            showKnob = true
            return
        }
        if reduceMotion {
            showKnob = true
            stage.setImmediate(topY, for: .translate, activeTab: router.tab, rememberAsDesired: true, holdLowerAt: nil)
            return
        }
        showKnob = false
        stage.sweep(
            from: bottomY,
            to: topY,
            for: .translate,
            activeTab: router.tab,
            duration: 0.90,
            holdLower: false,
            reduceMotion: false
        )
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            withAnimation(.easeIn(duration: 0.16)) { showKnob = true }
        }
    }

    private func performLanguageSwap() {
        // A live preview isn't a source for the reverse direction. Leave the
        // request running and the divider draggable until the job finishes.
        guard canSwapLanguages, !isSwapping else { return }
        let currentSource = store.settings.source.targetLanguage ?? detectedSourceLanguage
        guard let resolvedSource = currentSource else { return }
        let resolvedTarget = effectiveTargetLanguage
        guard resolvedSource != resolvedTarget else { return }

        isSwapping = true
        editingSource = false
        wordPairs.clear()

        let previousTranslation = displayedTranslation
        let previousResultID = activeResult?.id
        let previousSource = model.text
        let previousLanguages = currentLanguageSnapshot()
        let previousModule = module
        let duration: Double = reduceMotion ? 0.01 : 0.30
        withAnimation(reduceMotion ? nil : .timingCurve(0.45, 0, 0.2, 1, duration: duration)) {
            swapAngle += 180
            swapProgress = 1
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 10 : 300))
            defer {
                swapProgress = 0
                isSwapping = false
            }
            guard canSwapLanguages, previousModule == module, previousLanguages == currentLanguageSnapshot(),
                  previousSource == model.text, previousTranslation == displayedTranslation,
                  previousResultID == activeResult?.id else { return }
            let newSource = SourceLanguage.from(resolvedTarget)
            let newTarget = resolvedSource
            do {
                try store.updateLanguages(source: newSource, target: newTarget)
                handledLanguageSnapshot = currentLanguageSnapshot()
            } catch {
                model.error = error.localizedDescription
                return
            }

            if !previousTranslation.isEmpty {
                model.text = previousTranslation
            }
            if hasText {
                if module == .ai {
                    startAITranslation(forceRefresh: true)
                } else if module == .quick {
                    transition.markQuickSweepPending()
                    quick.recordIfNeeded()
                    quick.reset()
                    quick.request(model.text, settings: store.settings, origin: .keyboard)
                    if quick.status == .done {
                        finishTranslationTransition(reason: .completedWithReveal)
                    }
                }
            }
        }
    }

    private func handleLanguageSelection(source: SourceLanguage, target: TargetLanguage) {
        let oldSource = editorLanguages.source
        let oldTarget = editorLanguages.target
        guard oldSource != source || oldTarget != target else { return }
        if module == .image, imageModule.actionLanguages != nil {
            imageModule.selectActionLanguages(source: source, target: target)
            lastSweptImageResultID = nil
            return
        }
        // Publishing the new settings synchronously retires the old stream.
        // Decide whether to restart while its state is still available.
        let replacingStream = module == .ai && model.isTranslating
        let shouldTranslate = replacingStream || (hasText && !displayedTranslation.isEmpty)
        do {
            try store.updateLanguages(source: source, target: target)
            handledLanguageSnapshot = currentLanguageSnapshot()
        } catch {
            model.error = error.localizedDescription
            return
        }

        if module == .image {
            if imageModule.data != nil {
                lastSweptImageResultID = nil
                imageModule.translate(force: true)
            }
            return
        }
        guard shouldTranslate else {
            model.invalidateTranslation()
            return
        }
        if module == .ai {
            startAITranslation(forceRefresh: true)
            // Cancel and restart can coalesce into a single busy frame.
            if replacingStream && model.busy { scheduleStageWordsIfNeeded(preserveStart: true) }
        } else if module == .quick {
            transition.markQuickSweepPending()
            quick.reset()
            quick.request(model.text, settings: store.settings, origin: model.imageData == nil ? .keyboard : .external)
            if quick.status == .done {
                finishTranslationTransition(reason: .completedWithReveal)
            }
        }
    }

    private func selectModuleFromPopover(_ chosen: AppModule) {
        guard chosen != module else { return }
        module = chosen
    }

    private func moduleChanged(from old: AppModule, to new: AppModule) {
        if new == .image && showTextSizeSlider { showTextSizeSlider = false }
        if moduleChangedByApp { moduleChangedByApp = false }
        else if store.settings.lastModule != new { try? store.change { $0.lastModule = new } }

        let skipSideEffects = suppressModuleChangeSideEffect
        suppressModuleChangeSideEffect = false

        finishTranslationTransition(reason: .switchedModule)
        wordPairs.clear()
        quick.recordIfNeeded()
        if new != .quick { quick.reset() }

        if skipSideEffects {
            if new != .image {
                let rest = currentRestingY()
                stage.recordDesiredY(rest, for: .translate)
            }
            return
        }

        if old == .quick, new == .ai { model.invalidateTranslation() }

        if new == .image {
            editingSource = false
            let topY = SplitLineMetrics.imageTopY(topInset: stage.topInset)
            stage.setDesiredY(topY, for: .translate, activeTab: router.tab, animated: true, duration: 0.42, reduceMotion: reduceMotion)
            if let data = model.imageData, imageModule.data != data {
                openInlineImage(data)
            }
        } else {
            let rest = currentRestingY()
            stage.setDesiredY(rest, for: .translate, activeTab: router.tab, animated: true, duration: 0.42, reduceMotion: reduceMotion)
            if hasText {
                if new == .ai {
                    startAITranslation(forceRefresh: false)
                } else if new == .quick {
                    transition.markQuickSweepPending()
                    quick.request(model.text, settings: store.settings, origin: model.imageData == nil ? .keyboard : .external)
                    if quick.status == .done {
                        finishTranslationTransition(reason: .completedWithReveal)
                    }
                }
            }
        }
    }

    private func openInlineImage(_ data: Data, languages: ActionLanguages? = nil, ticket: UUID? = nil) {
        lastSweptImageResultID = nil
        let topY = SplitLineMetrics.imageTopY(topInset: stage.topInset)
        stage.setDesiredY(topY, for: .translate, activeTab: router.tab, animated: true, duration: 0.42, reduceMotion: reduceMotion)
        imageModule.open(data, direction: model.textDirection, languages: languages, ticket: ticket)
    }

    private func switchToImageWithCurrentData() {
        guard let data = model.imageData else { return }
        editingSource = false
        if module != .image {
            module = .image
        } else {
            openInlineImage(data)
        }
    }

    private func lookAtPicture() {
        editingSource = false
        if module != .ai {
            moduleChangedByApp = true
            suppressModuleChangeSideEffect = true
            module = .ai
        }
        model.invalidateTranslation()
        model.translate(visual: true)
        if model.busy || model.result != nil {
            showTranslationReader = true
        }
    }

    private func openExpandedReader() {
        editingSource = false
        if module == .quick, let qResult = quick.result {
            quick.recordIfNeeded()
            model.adoptResult(qResult, preserveImage: true)
        }
        showTranslationReader = true
    }

    /// Displays a saved plain-text translation from 最近翻译 verbatim without re-translating
    /// or creating a duplicate history record (fix #5).
    private func adoptPlainRecent(_ saved: TranslationResult) {
        finishTranslationTransition(reason: .openedHistory)
        editingSource = false
        wordPairs.clear()
        let desiredModule: AppModule = saved.module == .quick ? .quick : .ai
        if module != desiredModule {
            moduleChangedByApp = true
            suppressModuleChangeSideEffect = true
            module = desiredModule
        }
        imageModule.clear()
        model.adoptResult(saved, preserveImage: false)
        if desiredModule == .quick {
            quick.adoptSaved(saved, settings: store.settings)
        }
        finishTranslationTransition(reason: .completedWithReveal)
    }

    private func enableLanguageAndTranslate(_ language: TargetLanguage) {
        do {
            try store.change { $0.enabledLanguages.append(language) }
            handledLanguageSnapshot = currentLanguageSnapshot()
        } catch {
            model.error = error.localizedDescription
            return
        }
        switch module {
        case .quick:
            if model.imageData != nil && !hasText {
                transition.markQuickSweepPending()
                model.recognizeForQuick()
            } else {
                transition.markQuickSweepPending()
                quick.request(model.text, settings: store.settings, origin: model.imageData == nil ? .keyboard : .external)
            }
        case .ai:
            startAITranslation(forceRefresh: true)
        case .image:
            imageModule.translate(force: true)
        }
    }

    private func copyDisplayedTranslation() {
        guard !displayedTranslation.isEmpty else { return }
        UIPasteboard.general.string = displayedTranslation
        if module == .quick { quick.recordIfNeeded() }
        LineToastCenter.shared.show("已复制译文", systemImage: "checkmark")
        copiedFeedback = true
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            copiedFeedback = false
        }
    }

    private func shareRenderedImage() {
        guard !sharingImage else { return }
        sharingImage = true
        let id = imageModule.openID
        Task {
            defer { sharingImage = false }
            let image = await imageModule.renderedImage()
            guard id == imageModule.openID, router.pendingImage == nil else { return }
            if let image { sharedImageItem = .init(image: Image(uiImage: image)) }
            else { shareImageFailed = true }
        }
    }

    private func quickAfterPause() async {
        guard module == .quick else { return }
        let trimmed = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // If we just restored a saved quick translation from 最近翻译, keep it verbatim (fix #5).
        if quick.status == .done,
           let job = quick.job,
           job.text == trimmed,
           job.origin == (model.imageData == nil ? .keyboard : .external),
           job.settings.smartTarget == store.settings.smartTarget,
           job.settings.keepChineseTarget == store.settings.keepChineseTarget,
           job.settings.languagePriority == store.settings.languagePriority,
           job.settings.source == store.settings.source,
           job.settings.enabledLanguages == store.settings.enabledLanguages,
           job.settings.target == store.settings.target {
            return
        }
        if let job = quick.job, job.text != trimmed
            || job.settings.keepChineseTarget != store.settings.keepChineseTarget
            || job.settings.source != store.settings.source || job.settings.enabledLanguages != store.settings.enabledLanguages
            || job.target != store.settings.resolvingTarget(for: model.text, origin: job.origin).settings.target {
            quick.reset()
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        quick.request(model.text, settings: store.settings, origin: model.imageData == nil ? .keyboard : .external)
    }

    private func recordQuickAfterRest() async {
        guard quick.result != nil else { return }
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled else { return }
        quick.recordIfNeeded()
    }

    private func imageArrived(_ data: Data?) {
        guard let data else { return }
        let revision = model.imageRevision
        DispatchQueue.main.async {
            guard revision == model.imageRevision, model.imageData == data, router.pendingImage == nil else { return }
            switch module {
            case .image:
                openInlineImage(data)
            case .quick:
                transition.markQuickSweepPending()
                if model.text.isEmpty { model.recognizeForQuick() }
            case .ai:
                startAITranslation()
            }
        }
    }

    private func openCamera() {
        guard !cameraStarting, !showCamera, !model.busy else { return }
        editingSource = false
        showModePopover = false
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            model.error = "当前设备无法使用相机，请选择照片或粘贴图片。"; return
        }
        cameraStarting = true
        Task { @MainActor in
            let granted = await CameraAccess.request()
            cameraStarting = false
            guard router.pendingImage == nil, router.tab == .translate else { return }
            if granted { cameraResult = nil; showCamera = true } else { cameraDenied = true }
        }
    }

    private func finishCamera() {
        guard let captured = cameraResult else { return }
        cameraResult = nil
        do {
            // `acceptImage` bumps `imageRevision`, and `imageArrived` triggers the active
            // mode exactly once so camera photos are never opened twice (fix #19).
            try model.acceptImage(captured.get())
        } catch { model.error = error.localizedDescription }
    }

    private func handleKeyboardNotification(_ notification: Notification) {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let screenHeight = UIScreen.main.bounds.height
        let overlap = max(0, screenHeight - frame.minY)
        updateKeyboardHeight(overlap)
    }

    private func updateKeyboardHeight(_ newHeight: CGFloat) {
        guard router.tab == .translate, module != .image,
              abs(keyboardHeight - newHeight) > 1 else { return }
        keyboardHeight = newHeight
        let target = currentRestingY()
        stage.setDesiredY(target, for: .translate, activeTab: router.tab, animated: true, duration: 0.28, reduceMotion: reduceMotion)
    }

    private var translatedPage: some View {
        LiveTranslationReader(
            model: model,
            store: store,
            editSource: {
                if model.busy { model.cancel() }
                focusSourceOnReturn = true
                showTranslationReader = false
            },
            review: { blockReview = $0 },
            retryVisual: { lookAtPicture() }
        )
    }
}

// MARK: - Supporting Models & Controls

private struct ReaderStage: Equatable {
    var busy: Bool, streaming: Bool, error: String?, result: UUID?
}

private struct QuickInput: Equatable {
    var text: String
    var module: AppModule
    var source: SourceLanguage, target: TargetLanguage
    var priority: [TargetLanguage], smart: Bool, keepChinese: Bool, enabled: [TargetLanguage]
    var image: Bool
    init(text: String, module: AppModule, settings: AppSettings, image: Bool) {
        self.text = text; self.module = module; source = settings.source; target = settings.target
        priority = settings.languagePriority; smart = settings.smartTarget; enabled = settings.enabledLanguages
        keepChinese = settings.keepChineseTarget
        self.image = image
    }
}

/// Native UIButton wrapper for the full-width 58pt Stop bar during 60fps StageWords transitions
/// so touches respond immediately without competing with high-frequency TimelineView updates.
private struct StageStopControlButton: UIViewRepresentable {
    let active: Bool
    let title: String
    let textColor: UIColor
    let borderColor: UIColor
    let fillColor: UIColor
    let reduceMotion: Bool
    let accessibilityLabelText: String
    let accessibilityID: String
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action, reduceMotion: reduceMotion) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.isUserInteractionEnabled = active
        button.alpha = active ? 1 : 0
        button.layer.cornerRadius = 20
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = 1.5
        button.titleLabel?.font = .systemFont(ofSize: 19, weight: .semibold)
        button.addTarget(context.coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
        button.addTarget(context.coordinator, action: #selector(Coordinator.pressDown(_:)), for: .touchDown)
        button.addTarget(context.coordinator, action: #selector(Coordinator.pressUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        updateUIView(button, context: context)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        context.coordinator.reduceMotion = reduceMotion
        button.setTitle(title, for: .normal)
        button.setTitleColor(textColor, for: .normal)
        button.backgroundColor = fillColor
        button.layer.borderColor = borderColor.cgColor
        button.isAccessibilityElement = active
        button.accessibilityLabel = active ? accessibilityLabelText : nil
        button.accessibilityIdentifier = active ? accessibilityID : nil

        // SwiftUI's insertion transition starts with an untappable host.
        // Transfer the hit area immediately in both directions, fading only
        // the native button so a quick retry never meets a departing Stop.
        guard button.isUserInteractionEnabled != active else { return }
        button.isUserInteractionEnabled = active
        let alpha: CGFloat = active ? 1 : 0
        UIView.animate(withDuration: reduceMotion ? 0 : StageWordsCycle.stopFadeDuration,
                       delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseInOut]) {
            button.alpha = alpha
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var action: () -> Void
        var reduceMotion: Bool
        init(action: @escaping () -> Void, reduceMotion: Bool) {
            self.action = action
            self.reduceMotion = reduceMotion
        }
        @objc func tapped() { action() }
        @objc func pressDown(_ sender: UIButton) {
            guard !reduceMotion else { return }
            UIView.animate(withDuration: 0.14) {
                sender.transform = CGAffineTransform(scaleX: 0.97, y: 0.97)
                sender.alpha = 0.85
            }
        }
        @objc func pressUp(_ sender: UIButton) {
            guard !reduceMotion else { return }
            UIView.animate(withDuration: 0.18) {
                sender.transform = .identity
                sender.alpha = sender.isUserInteractionEnabled ? 1 : 0
            }
        }
    }
}

/// System UIPasteControl keeps user-initiated clipboard access without prompting
/// permission alerts on every tap. Uses a solid background colour so iOS never
/// draws it as a flat grey square.
private struct ClipboardPasteButton: UIViewRepresentable {
    let imagesOnly: Bool
    let backgroundColor: UIColor
    let foregroundColor: UIColor
    let receive: ([NSItemProvider]) -> Void

    func makeUIView(context: Context) -> PasteReceiverView { PasteReceiverView() }
    func updateUIView(_ view: PasteReceiverView, context: Context) {
        view.receive = receive
        view.configure(imagesOnly: imagesOnly, background: backgroundColor, foreground: foregroundColor)
    }
}

private final class PasteReceiverView: UIView {
    var receive: (([NSItemProvider]) -> Void)?
    private(set) var control: UIPasteControl?
    private var imagesOnly: Bool?
    private var lastBackground: UIColor?
    private var lastForeground: UIColor?

    func configure(imagesOnly: Bool, background: UIColor, foreground: UIColor) {
        if self.imagesOnly != imagesOnly {
            self.imagesOnly = imagesOnly
            pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers:
                imagesOnly ? [UTType.image.identifier] : [UTType.image.identifier, UTType.text.identifier])
        }
        let resolvedBG = background.resolvedColor(with: traitCollection)
        let resolvedFG = foreground.resolvedColor(with: traitCollection)
        guard control == nil || lastBackground != resolvedBG || lastForeground != resolvedFG else { return }
        lastBackground = resolvedBG
        lastForeground = resolvedFG
        control?.removeFromSuperview()

        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconOnly
        configuration.cornerStyle = .fixed
        configuration.baseBackgroundColor = background
        configuration.baseForegroundColor = foreground
        let control = UIPasteControl(configuration: configuration)
        control.traitOverrides.preferredContentSizeCategory = .accessibilityMedium
        control.target = self
        control.accessibilityIdentifier = "pasteInput"
        control.accessibilityLabel = "粘贴"
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        self.control = control
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: leadingAnchor),
            control.trailingAnchor.constraint(equalTo: trailingAnchor),
            control.topAnchor.constraint(equalTo: topAnchor),
            control.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    override func paste(itemProviders: [NSItemProvider]) { receive?(itemProviders) }
}

private struct ImageShareSheetContent: View {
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

private struct StreamingTranslationCard: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("正在接收译文，完成校验后替换为正式结果", systemImage: "ellipsis.bubble")
                .font(.caption).foregroundStyle(.secondary)
            StreamingLinesText(text: text, font: .body, lineSpacing: 6)
                .accessibilityIdentifier("streamingTranslation")
        }
        .padding(16)
        .glassCard(RoundedRectangle(cornerRadius: LiquidGlass.isActive ? 22 : 18, style: .continuous), fallback: Theme.background)
        .aiWorkingGlow(true, cornerRadius: LiquidGlass.isActive ? 22 : 18)
    }
}

/// Full-layout reader page using `SplitCollapsiblePage` (mockup #2: 232 -> 112, 40pt title + meta + 2 language pills).
private struct LiveTranslationReader: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: TranslationViewModel
    @ObservedObject var store: SettingsStore
    let editSource: () -> Void
    let review: (TranslationReviewSelection) -> Void
    let retryVisual: () -> Void
    @State private var languageDraft: ReaderLanguagePair? = nil

    var body: some View {
        SplitCollapsiblePage(
            title: "译文",
            inlineMeta: readerHeaderMeta(for: model.result),
            preset: .reader,
            backIdentifier: "readerBackButton",
            scrollIdentifier: "translationReaderScroll",
            onBack: { dismiss() }
        ) {
            Button("编辑", action: editSource)
                .buttonStyle(LinePillButtonStyle(onDarkSurface: true, height: 46))
                .accessibilityLabel("编辑原文")
                .accessibilityIdentifier("editTranslationSource")
        } headerSubtitle: {
            if let result = model.result {
                ReaderHeaderLanguagePills(
                    result: result,
                    store: store,
                    draft: $languageDraft,
                    disabled: model.busy
                )
            }
        } content: { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if model.busy {
                    TranslationProgressContent(model: model)
                        .padding(16)
                        .glassCard(RoundedRectangle(cornerRadius: LiquidGlass.isActive ? 22 : 18, style: .continuous), fallback: theme.lowerCard)
                        .transition(.lift(y: -6, scale: 0.98))
                    if !model.streamingText.isEmpty {
                        StreamingTranslationCard(text: model.streamingText)
                            .transition(.lift)
                    } else if model.result != nil {
                        Text("下方保留上次译文，完成后更新。").font(.caption).foregroundStyle(theme.lowerSecondary)
                            .transition(.opacity)
                    }
                }
                if let error = model.error {
                    let providerName = store.settings.displayName(for: store.settings.activeID)
                    var actions: [LineErrorAction] = []
                    let _ = {
                        if let language = model.enableSuggestion {
                            actions.append(LineErrorAction(title: "开启\(language.title)并翻译", isPrimary: true, identifier: "enableLanguageButton") {
                                do { try store.change { $0.enabledLanguages.append(language) } }
                                catch { model.error = error.localizedDescription; return }
                                model.translate()
                            })
                        }
                        actions.append(LineErrorAction(title: "重试翻译", isPrimary: actions.isEmpty, identifier: "retryTranslation") {
                            model.translate(forceRefresh: true)
                        })
                    }()
                    LineErrorView(message: error, providerName: providerName, actions: actions)
                        .padding(.top, model.result == nil ? 12 : 0)
                        .transition(.lift)
                }
                if let result = model.result, !(model.busy && !model.streamingText.isEmpty) {
                    ResultContent(
                        result: result,
                        store: store,
                        compactHeading: true,
                        isWorking: model.busy,
                        onRetranslate: { model.translate(forceRefresh: true) },
                        onReview: review,
                        sourceImageData: model.imageData,
                        direction: model.textDirection,
                        onLanguageChange: { try model.applyBlockReview($1, expected: $0) },
                        externalLanguageDraft: $languageDraft
                    )
                    .id("reader-start")
                    .transition(.lift(y: 12))
                }
                if model.imageData != nil, !model.busy, model.result?.mode != .visual,
                   model.result?.uncertainOCR == true || model.ocrWarning != nil || model.error == TranslationError.noText.localizedDescription {
                    Button(action: retryVisual) { Label("发图给 AI 讲解", systemImage: "eye") }
                        .buttonStyle(LinePrimaryButtonStyle(height: 52, cornerRadius: 18, fontSize: 18, variant: .secondary, fullWidth: false))
                        .transition(.lift)
                        .accessibilityIdentifier("retryVisualMode")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, max(bottomInset, 24) + 24)
            .motion(Motion.standard, value: ReaderStage(busy: model.busy, streaming: !model.streamingText.isEmpty,
                                                        error: model.error, result: model.result?.id))
            .sensoryFeedback(.success, trigger: model.result?.id) { _, id in id != nil }
        }
        .environment(\.appTheme, AppTheme(settings: store.settings))
    }
}

private struct TranslationProgressContent: View {
    @Environment(\.readerReduceMotion) private var reducedMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var model: TranslationViewModel

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: model.phase == .recognizing ? "text.viewfinder" : "sparkles")
                    .font(.title3).foregroundStyle(.tint).padding(.top, 2)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reducedMotion)
                    .contentTransition(reducedMotion ? .identity : .symbolEffect(.replace))
                    .accessibilityHidden(true)
                TimelineView(.periodic(from: model.startedAt, by: 1)) { context in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.phase.title).font(.subheadline.weight(.medium))
                        Text(waitingMessage(at: context.date)).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }.accessibilityIdentifier("translationProgress")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button("取消") { model.cancel() }.buttonStyle(.bordered).controlSize(.regular)
                .frame(minHeight: 44).accessibilityIdentifier("cancelTranslation")
        }.padding(.vertical, 4)
    }

    private func waitingMessage(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(model.phaseStartedAt)))
        let message: String
        switch model.phase {
        case .recognizing: message = seconds > 5 ? "正在识字与局部复核" : "在本机识别文字"
        case .preparing: message = "正在准备图片"
        case .understanding, .translating: message = seconds > 10 ? "仍在等待结果，可随时取消" : "完成后在这里显示译文"
        default: message = "正在读取所选内容"
        }
        return "\(seconds) 秒 · \(message)"
    }
}

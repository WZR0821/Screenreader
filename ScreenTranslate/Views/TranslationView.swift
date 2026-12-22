import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// The translation page: 快速, AI and 识图 share the languages and the input,
/// and each shows its result its own way. 快速 translates on the phone as
/// the reader types; AI opens the translation page; 识图 opens the picture
/// with the translation on it.
struct TranslationView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var store: SettingsStore
    @ObservedObject private var router = AppRouter.shared
    @StateObject private var model: TranslationViewModel
    @StateObject private var quick: QuickTranslator
    @StateObject private var imageModule: ImageModuleModel
    @State private var module: AppModule
    /// Set before the app itself changes the module (a shortcut opening 识图,
    /// 用 AI 重新翻译), so that only the user's own choice is remembered.
    @State private var moduleChangedByApp = false
    @State private var photo: PhotosPickerItem?
    @State private var showCamera = false
    @State private var cameraDenied = false
    @State private var cameraStarting = false
    @State private var cameraResult: Result<Data, Error>?
    @State private var showRecent = false
    @State private var showTranslationReader = false
    @State private var showImagePage = false
    @State private var historySelectionID: UUID?
    @State private var blockReview: TranslationReviewSelection?
    @State private var dictionaryWord: String?
    @State private var wordEntry: DictionaryEntry?
    @State private var swapAngle = 0.0
    @State private var swapCount = 0
    @State private var quickCopied = 0
    @FocusState private var editing: Bool
    @ScaledMetric(relativeTo: .body) private var inputFontSize = 20

    private var sourceLanguage: Binding<SourceLanguage> {
        Binding(get: { store.settings.source }, set: { updateLanguages(source: $0, target: store.settings.target) })
    }
    private var targetLanguage: Binding<TargetLanguage> {
        Binding(get: { store.settings.target }, set: { updateLanguages(source: store.settings.source, target: $0) })
    }
    private var hasInput: Bool { model.imageData != nil || !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hasContent: Bool { model.imageData != nil || !model.text.isEmpty }

    init(store: SettingsStore) {
        self.store = store
        let model = TranslationViewModel(store: store)
        #if DEBUG
        if DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-image") {
            try? model.acceptImage(DebugFixtures.image())
        }
        #endif
        _model = StateObject(wrappedValue: model)
        _quick = StateObject(wrappedValue: QuickTranslator(store: store))
        _imageModule = StateObject(wrappedValue: ImageModuleModel(store: store, pipeline: model.pipeline))
        // 2.2: the part last chosen. Before any choice, 自动 opens on AI once a
        // key is saved, and on 快速 before that.
        let hasKey = !store.apiKey(for: store.settings.activeID).isEmpty
        var opening = store.settings.openingModule(hasAIKey: hasKey)
        #if DEBUG
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--fixture-module=") }),
           let value = AppModule(rawValue: String(argument.dropFirst("--fixture-module=".count))) { opening = value }
        #endif
        _module = State(initialValue: opening)
    }

    var body: some View {
        NavigationStack { presented }
            .onChange(of: router.pendingImage?.id) { _, id in
                guard id != nil, router.pendingImage?.id == id else { return }
                cameraResult = nil
                cameraDenied = false
                if !router.hasEditor { imageModule.supersede() }
            }
            .onChange(of: router.readyImage, initial: true) { _, id in
                guard let id, !showImagePage, !model.showReview, blockReview == nil,
                      let request = router.consumeImage(id) else { return }
                model.cancel()
                if module != .image { moduleChangedByApp = true; module = .image }
                openImagePage(request.data)
            }
            .fullScreenCover(isPresented: $showImagePage) {
                ImageModulePage(model: imageModule, store: store)
                    .environment(\.appTheme, theme).tint(theme.accent)
            }
    }

    private var page: some View {
        ScrollViewReader { dashboard in
            OneScreenPage(identifier: "translationScroll") { size in dashboardContent(size) }
                .scrollDismissesKeyboard(.interactively).pageBackground()
                .onChange(of: model.error) { _, error in
                    if error != nil { DispatchQueue.main.async { dashboard.scrollTo("translation-error", anchor: .center) } }
                }
        }
        .navigationTitle("翻译").navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .inline : .large)
        .toolbar {
            if blockReview == nil && !showRecent && !model.showReview {
                ToolbarItemGroup(placement: .keyboard) { Button("完成") { editing = false }; Spacer() }
            }
        }
        .navigationDestination(isPresented: $showTranslationReader) { translatedPage }
        .navigationDestination(item: $historySelectionID) { RecentResultDetailView(store: store, resultID: $0) }
        .navigationDestination(item: $dictionaryWord) { headword in
            if let entry = wordEntry, entry.headword == headword {
                // Preserve inflection and the original match (e.g. children → child).
                DictionaryEntryPage(entry: entry, store: store)
            } else {
                DictionaryWordPage(word: headword, store: store)
            }
        }
    }

    private var observing: some View {
        page
            .onChange(of: model.result?.id) { _, id in
                if id == nil && !model.busy { showTranslationReader = false }
            }
            .onChange(of: model.busy) { _, busy in
                if !busy && model.result == nil && model.error == nil { showTranslationReader = false }
            }
            .onChange(of: photo) { _, item in
                if let item { editing = false; model.loadPhoto(item); photo = nil }
            }
            .onChange(of: model.imageRevision) { _, _ in imageArrived(model.imageData) }
            .onChange(of: module) { old, new in moduleChanged(from: old, to: new) }
            // Chosen in 设置 › 翻译偏好: the page follows.
            .onChange(of: store.settings.lastModule) { _, chosen in
                if let chosen, chosen != module { module = chosen }
            }
            .onChange(of: store.settings.source) { _, _ in model.resetRecognition() }
            .onChange(of: store.settings.glossary) { _, _ in model.resetRecognition() }
            .onChange(of: store.settings.cleanScreenText) { _, _ in model.resetRecognition() }
    }

    private var observingSettings: some View {
        observing
            .onChange(of: store.settings.target) { _, _ in model.invalidateTranslation() }
            .onChange(of: store.settings.smartTarget) { _, _ in model.invalidateTranslation() }
            .onChange(of: store.settings.languagePriority) { _, _ in model.invalidateTranslation() }
            .onChange(of: store.settings.enabledLanguages) { _, _ in model.invalidateTranslation() }
            .onChange(of: store.history) { _, _ in model.refreshReviewedResult() }
            .onChange(of: router.pendingResult, initial: true) { _, id in
                guard let id else { return }
                router.pendingResult = nil
                store.refreshRecent()
                if store.history.contains(where: { $0.id == id }) { historySelectionID = id }
            }
    }

    private var working: some View {
        observingSettings
            // 快速: translate once typing pauses.
            .task(id: QuickInput(text: model.text, module: module, settings: store.settings, image: model.imageData != nil)) {
                await quickAfterPause()
            }
            // A result kept unchanged for a few seconds goes into the history.
            .task(id: quick.result?.id) { await recordQuickAfterRest() }
            .task(id: SingleWord(text: model.text, module: module)) { await lookUpSingleWord() }
            .onDisappear { quick.recordIfNeeded(); if quick.status == .translating { quick.reset() } }
            .quickTranslationHost(quick)
    }

    private var presented: some View {
        working
            .sheet(isPresented: $model.showReview) {
                if let data = model.imageData, let recognized = model.recognizedOCR {
                    OCRReviewView(items: recognized.reviewItems, imageData: data, apply: model.applyReview)
                        .readerSheet().imageHandoffPresentation(editor: true)
                }
            }
            .fullScreenCover(isPresented: $showCamera, onDismiss: finishCamera) {
                CameraCaptureView { result in cameraResult = router.pendingImage == nil ? result : nil; showCamera = false }.ignoresSafeArea().imageHandoffPresentation()
            }
            .alert("需要相机权限", isPresented: $cameraDenied) {
                Button("前往设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                Button("取消", role: .cancel) {}
            } message: { Text("请允许读屏使用相机，然后重新拍照。") }
            .sheet(isPresented: $showRecent) { RecentResultView(store: store).readerSheet().imageHandoffPresentation() }
            .sheet(item: $blockReview) { selection in
                TranslationBlockReviewView(selection: selection, imageData: model.imageData, store: store,
                    pipeline: model.pipeline) { expected, updated in
                    try model.applyBlockReview(updated, expected: expected)
                }.readerSheet().imageHandoffPresentation(editor: true)
            }
    }

    private func moduleChanged(from old: AppModule, to new: AppModule) {
        // 2.2: the user's choice is remembered; the app opens on it and 操作按钮 follows it.
        if moduleChangedByApp { moduleChangedByApp = false }
        else if store.settings.lastModule != new { try? store.change { $0.lastModule = new } }
        quick.recordIfNeeded()
        if new != .quick { quick.reset() }
        if old == .quick, new == .ai { model.invalidateTranslation() }
    }

    private func quickAfterPause() async {
        guard module == .quick else { return }
        // Invalidate the old result before the debounce delay, including its copy action.
        if let job = quick.job, job.text != model.text.trimmingCharacters(in: .whitespacesAndNewlines)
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

    // MARK: Page

    /// One screen: the input card takes whatever height the recent
    /// translations leave; they keep one line each, and a short screen
    /// shows one.
    private func dashboardContent(_ size: CGSize) -> some View {
        let recentCount = size.height < 600 || typeSize.isAccessibilitySize ? 1 : 2
        return FillStack {
            moduleControls
            inputCard.padding(.top, 10).stretch(.infinity).squeezes()
            if let error = model.error {
                VStack(alignment: .leading, spacing: 8) {
                    ErrorBanner(message: error)
                    if let language = model.enableSuggestion { enableButton(language) {
                        switch module {
                        case .quick: model.recognizeForQuick()
                        case .image: openImagePage(model.imageData)
                        case .ai: model.translate()
                        }
                    } }
                }.id("translation-error").padding(.top, 12)
                    .transition(.lift(y: -6))
            }
            if module == .ai, model.imageData != nil, !model.busy {
                // 看图讲解: the model looks at the picture itself. Always there
                // for a picture, and suggested when the text was hard to read.
                Button { lookAtPicture() } label: {
                    Label(canAskToLook ? "文字不清晰？发图给 AI 讲解" : "发图给 AI 讲解", systemImage: "eye")
                }.glassButton { $0 }
                    .font(.subheadline).frame(minHeight: 40).padding(.top, LiquidGlass.isActive ? 8 : 2)
                    .transition(.lift)
                    .accessibilityHint("会把压缩后的图片发给 AI 模型").accessibilityIdentifier("retryVisualMode")
            }
            recentHeader.padding(.top, 6)
            if recentResults(recentCount).isEmpty { recentEmpty } else { recentList(recentCount) }
        }.padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 10)
            .motion(Motion.standard, value: model.error)
            .motion(Motion.standard, value: model.busy)
            .motion(Motion.standard, value: model.imageData != nil)
    }

    private var accessibleDetail: String {
        switch module {
        case .quick: return "在本机快速翻译"
        case .ai: return "保留段落和表格"
        case .image: return "在原图上看译文"
        }
    }

    private var moduleControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("模块", selection: $module) {
                ForEach(AppModule.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("translationModePicker")
                .accessibilityHint(module.detail)
            let stacked = typeSize.isAccessibilitySize
            let details = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
            details {
                Text(stacked ? accessibleDetail : module.detail).contentTransition(.opacity)
                    .accessibilityLabel(module.detail)
                if !stacked { Spacer(minLength: 4) }
                // 2.2: the 读屏 shortcut takes the same path.
                Label("跟随模块", systemImage: "button.programmable").labelStyle(.titleAndIcon)
                    .font(.caption2).foregroundStyle(.tertiary)
                    .accessibilityLabel("读屏弹窗和读屏快捷指令跟随这个模式").accessibilityIdentifier("moduleFollowsActionButton")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                .lineLimit(stacked ? nil : 1).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: stacked)
                .accessibilityElement(children: .combine).accessibilityIdentifier("moduleDetail")
                .animation(reduceMotion ? Motion.fade : .smooth(duration: 0.25), value: module)
        }.disabled(model.busy)
            .sensoryFeedback(.selection, trigger: module)
    }

    private var inputCard: some View {
        VStack(spacing: 0) {
            languageControls
                .fixedSize(horizontal: false, vertical: module == .image)
            Divider().padding(.horizontal, 16)
            // 2.2: the parts cross-fade instead of switching in one frame.
            Group {
                switch module {
                case .quick: quickBody
                case .ai: aiBody
                case .image: imageBody
                }
            }.id(module).transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
        }
        .animation(reduceMotion ? Motion.fade : .smooth(duration: 0.3), value: module)
        .motion(Motion.standard, value: wordEntry?.id)
        .glassCard(RoundedRectangle(cornerRadius: LiquidGlass.cardRadius, style: .continuous)) {
            $0.background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.primary.opacity(0.04)))
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("translationInputPanel")
    }

    // MARK: 快速

    private var quickBody: some View {
        VStack(spacing: 0) {
            inputHeader.padding(.horizontal, 20).padding(.top, 8)
            if model.preview != nil { imageStrip.padding(.horizontal, 20).padding(.bottom, 6) }
            editor(placeholder: model.imageData == nil ? "输入或粘贴文字，停一下就出译文" : "正在识别图片里的文字…")
                .frame(minHeight: 64, idealHeight: 120, maxHeight: .infinity)
                .padding(.horizontal, 15)
            Divider().padding(.horizontal, 16)
            quickOutput
                .frame(minHeight: 64, idealHeight: 110, maxHeight: .infinity)
                .padding(.horizontal, 20).padding(.vertical, 8)
            if let wordEntry, module == .quick { wordRow(wordEntry).padding(.horizontal, 16).transition(.lift(y: 4)) }
            HStack(spacing: 4) {
                compactImports
                Spacer(minLength: 4)
                Button {
                    UIPasteboard.general.string = quick.output; quickCopied += 1; quick.recordIfNeeded()
                } label: {
                    Image(systemName: "doc.on.doc").symbolEffect(.bounce, value: reduceMotion ? 0 : quickCopied).frame(width: 40, height: 40)
                }
                    .disabled(quick.output.isEmpty).accessibilityLabel("复制译文").accessibilityIdentifier("quickCopy")
                    .sensoryFeedback(.success, trigger: quickCopied)
                if model.imageData != nil {
                    Button { openImagePage(model.imageData) } label: { Image(systemName: "photo.on.rectangle").frame(width: 40, height: 40) }
                        .disabled(model.busy).accessibilityLabel("在原图上看").accessibilityIdentifier("quickToImage")
                }
                Button { retranslateWithAI() } label: {
                    Label("AI 重译", systemImage: "sparkles").font(.subheadline.weight(.medium))
                        .padding(.horizontal, 10).frame(minHeight: 34)
                        .background(theme.accent.opacity(0.12), in: Capsule())
                }.disabled(!hasInput || model.busy).accessibilityIdentifier("quickToAI")
            }.buttonStyle(PressableStyle()).foregroundStyle(theme.accent)
                .padding(.horizontal, 12).padding(.bottom, 8)
        }
    }

    @ViewBuilder private var quickOutput: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch quick.status {
            case .idle:
                Text(model.busy ? model.phase.title : "译文直接出现在这里").font(.body).foregroundStyle(.tertiary)
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            case .translating where quick.output.isEmpty:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            case .needsDownload(let pair):
                VStack(alignment: .leading, spacing: 8) {
                    Text("系统翻译需要先下载“\(pair)”的语言包，之后可离线使用。").font(.subheadline).foregroundStyle(.secondary)
                    Button("下载语言包") { quick.download() }.buttonStyle(.bordered).accessibilityIdentifier("quickDownload")
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.lift(y: 4))
            case .notice(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Text(message).font(.subheadline).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("quickNotice")
                    if let language = quick.enableSuggestion {
                        enableButton(language) { quick.reset() }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.lift(y: 4))
            default:
                ScrollView {
                    Text(quick.output).font(.system(size: inputFontSize)).lineSpacing(5)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: quick.output)
                        .accessibilityIdentifier("quickOutput")
                }
                .transition(.opacity)
            }
            if quick.result?.hasMissingRows == true && quick.result?.localRecovery != .changeLanguage && quick.status == .done {
                Button("重试未译部分") { quick.retryMissing() }
            }
            if let note = quick.result?.targetNote, quick.status == .done {
                Label(note, systemImage: "arrow.triangle.branch").font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            if let warning = model.ocrWarning { Text(warning).font(.caption).foregroundStyle(.orange).lineLimit(2) }
        }
        .motion(Motion.quick, value: QuickStage(quick.status, outputEmpty: quick.output.isEmpty))
    }

    // MARK: AI

    private var aiBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            inputHeader
            if model.preview != nil { imageStrip }
            editor(placeholder: model.imageData == nil ? "输入或粘贴文字…" : "识别图片或输入文字…")
                .frame(minHeight: 90, idealHeight: 200, maxHeight: .infinity)
                .padding(.horizontal, -5)
            if let warning = model.ocrWarning { Text(warning).font(.caption).foregroundStyle(.orange) }
            if model.imageData != nil {
                HStack(spacing: 8) {
                    Picker("文字方向", selection: $model.textDirection) {
                        ForEach(OCRTextDirection.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented).disabled(model.busy).accessibilityIdentifier("textDirectionPicker")
                    Button(model.recognizedOCR?.reviewItems.isEmpty == false ? "复核 \(model.recognizedOCR?.reviewItems.count ?? 0) 处" : "核对文字") {
                        editing = false; model.requestReview()
                    }.font(.subheadline).frame(minHeight: 40).disabled(model.busy).accessibilityIdentifier("recognizeOnly")
                }
            }
            if let wordEntry, module == .ai { wordRow(wordEntry).transition(.lift(y: 4)) }
            if model.busy {
                // 2.4: the button row gives way to 翻译中 in its place, and back.
                VStack(spacing: 6) {
                    TranslationProgressContent(model: model)
                    if model.isTranslating {
                        Button("查看进度") { editing = false; showTranslationReader = true }
                            .frame(maxWidth: .infinity, minHeight: 40).accessibilityIdentifier("resumeTranslation")
                    }
                }
                .transition(.lift(y: 6, scale: 0.97))
            } else {
                let controls = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 4))
                controls {
                    compactImports
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    translateButton
                }
                .frame(maxWidth: .infinity)
                .transition(.lift(y: -6, scale: 0.97))
            }
        }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
            .motion(Motion.standard, value: model.busy)
    }

    private var translateButton: some View {
        let opensResult = model.result != nil
        return Button {
            if opensResult { editing = false; showTranslationReader = true } else { startTranslation() }
        } label: {
            HStack(spacing: 6) {
                Text(opensResult ? "查看译文" : (model.imageData != nil && model.text.isEmpty ? "识字并翻译" : "翻译"))
                Image(systemName: opensResult ? "doc.text" : "arrow.right").accessibilityHidden(true)
            }.font(ReaderDesign.action)
                .foregroundStyle(hasInput ? theme.onAccent : Color.secondary)
                .padding(.horizontal, 6).frame(minHeight: 22)
        }.modifier(TranslateButtonLook(enabled: hasInput, accent: theme.accent))
            .controlSize(.large).buttonBorderShape(.capsule)
            .disabled(!hasInput).accessibilityIdentifier("translateButton")
    }

    /// iOS 26 draws a disabled prominent button as a plain white (dark: black)
    /// capsule, which reads as a hole in the glass card. While there is nothing
    /// to translate it takes the grey bordered look instead, the same size.
    private struct TranslateButtonLook: ViewModifier {
        let enabled: Bool
        let accent: Color

        func body(content: Content) -> some View {
            if LiquidGlass.isActive && !enabled {
                // The system's disabled button is near black in dark mode, a hole
                // in the glass card: draw the capsule with the fill of the swap button.
                content.buttonStyle(QuietCapsule())
            } else {
                content.buttonStyle(.borderedProminent).tint(accent)
            }
        }
    }

    /// The size of a large bordered capsule (52 pt high with the default text
    /// size), on the fill the card's other plain buttons use.
    private struct QuietCapsule: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, 21).padding(.vertical, 15)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .contentShape(Capsule())
        }
    }

    private var canAskToLook: Bool {
        model.result?.mode != .visual && (model.result?.uncertainOCR == true || model.ocrWarning != nil
            || model.error == TranslationError.noText.localizedDescription)
    }

    // MARK: 识图

    private var imageBody: some View {
        // Share extra room with the spacers, but measure the actual controls
        // at their intrinsic height. When they stack, OneScreenPage must be
        // able to scroll the entire card, including the current image action.
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 14) {
                if typeSize.isAccessibilitySize {
                    currentImageAction
                } else {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 40))
                        .foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                Text("选好图片后直接进入原图页，译文盖在原文的位置上。").font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 8)
                imageImports
                if !typeSize.isAccessibilitySize { currentImageAction }
            }
            .padding(.horizontal, 16)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.vertical, 12)
            .disabled(model.busy)
    }

    @ViewBuilder private var currentImageAction: some View {
        if let data = model.imageData {
            Button { openImagePage(data) } label: {
                Label("在原图上翻译当前图片", systemImage: "arrow.right.circle")
                    .multilineTextAlignment(.center).frame(minHeight: 44)
            }.font(.subheadline).accessibilityIdentifier("openCurrentImage")
        } else if imageModule.result != nil {
            Button { showImagePage = true } label: {
                Label("回到上次的原图", systemImage: "arrow.uturn.backward")
                    .multilineTextAlignment(.center).frame(minHeight: 44)
            }.font(.subheadline).accessibilityIdentifier("reopenImageModule")
        }
    }

    private var imageImports: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            PhotosPicker(selection: $photo, matching: .images) { LargeImageAction(title: "照片", image: "photo") }
                .accessibilityLabel("选择照片").accessibilityIdentifier("choosePhoto")
            Button { openCamera() } label: { LargeImageAction(title: "拍照", image: "camera") }
                .disabled(cameraStarting).accessibilityIdentifier("takePhoto")
            ClipboardPasteButton(imagesOnly: true, compact: false, tint: UIColor(theme.accent)) { providers in
                model.paste(providers, imagesOnly: true)
            }.frame(maxWidth: .infinity, minHeight: 56)
        }.buttonStyle(PressableStyle())
    }

    private struct LargeImageAction: View {
        let title: String
        let image: String
        @Environment(\.appTheme) private var theme

        var body: some View {
            VStack(spacing: 6) {
                Image(systemName: image).font(.system(size: 22))
                Text(title).font(.subheadline.weight(.medium))
            }.foregroundStyle(theme.accent).frame(maxWidth: .infinity, minHeight: 56)
                // In the glass card: a fill, not a second piece of glass.
                .background(LiquidGlass.isActive ? Color(uiColor: .tertiarySystemFill) : Theme.background,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
        }
    }

    // MARK: Shared pieces

    private var aiInputLabels: (full: String, compact: String) {
        if model.imageData != nil && model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.settings.visualProofread {
            return ("原文 · 校对时可能发送图片", "原文 · 可能发图")
        }
        return ("原文 · 仅发送文字", "原文 · 仅发文字")
    }

    private var inputHeader: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: ReaderDesign.gap)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if module == .ai {
                let (aiInputLabel, compactLabel) = aiInputLabels
                Text(typeSize.isAccessibilitySize ? compactLabel : aiInputLabel)
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .accessibilityLabel(aiInputLabel)
            } else {
                Text("原文").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            if !typeSize.isAccessibilitySize { Spacer() }
            if !model.text.isEmpty {
                Text("\(model.text.count) / 16000").font(.caption2.monospacedDigit())
                    .foregroundStyle(model.text.count > 16000 ? Color.orange : Color.secondary)
            }
            if hasContent {
                Button { model.clear(); quick.reset(); photo = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 18)).frame(width: 32, height: 32)
                        .frame(minWidth: 44, minHeight: 44)
                }.foregroundStyle(.tertiary).buttonStyle(.plain).disabled(model.busy)
                    .padding(.vertical, -10)
                    .accessibilityLabel("清空原文").accessibilityIdentifier("clearInputButton")
            }
        }.frame(minHeight: 24)
    }

    private var imageStrip: some View {
        HStack(spacing: 10) {
            if let preview = model.preview {
                Image(uiImage: preview).resizable().scaledToFill().frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).accessibilityLabel("已选图片")
            }
            Text(model.busy ? model.phase.title : (model.text.isEmpty ? "已选图片" : "已识别图片文字，可修改"))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func editor(placeholder: String) -> some View {
        ZStack(alignment: .topLeading) {
            if model.text.isEmpty {
                Text(placeholder).font(.system(size: inputFontSize)).foregroundStyle(.tertiary)
                    .padding(.top, 8).padding(.leading, 5).allowsHitTesting(false)
            }
            TextEditor(text: $model.text).font(.system(size: inputFontSize)).lineSpacing(5)
                .textInputAutocapitalization(.sentences).autocorrectionDisabled()
                .scrollContentBackground(.hidden).focused($editing).disabled(model.busy)
                .accessibilityLabel("原文").accessibilityIdentifier("sourceEditor")
        }
    }

    /// Photo, camera and paste as small buttons, leaving the height to the text.
    private var compactImports: some View {
        HStack(spacing: 2) {
            PhotosPicker(selection: $photo, matching: .images) {
                Image(systemName: "photo").frame(width: 40, height: 40)
            }.accessibilityLabel("选择照片").accessibilityIdentifier("choosePhoto")
            Button { openCamera() } label: { Image(systemName: "camera").frame(width: 40, height: 40) }
                .disabled(cameraStarting).accessibilityLabel("拍照").accessibilityIdentifier("takePhoto")
            ClipboardPasteButton(imagesOnly: false, compact: true, tint: UIColor(theme.accent)) { providers in
                editing = false; model.paste(providers)
            }.frame(width: 44, height: 40)
        }.font(.system(size: 17)).buttonStyle(PressableStyle(scale: 0.92)).foregroundStyle(theme.accent).disabled(model.busy)
    }

    private func wordRow(_ entry: DictionaryEntry) -> some View {
        Button { editing = false; dictionaryWord = entry.headword } label: {
            HStack(spacing: 8) {
                Image(systemName: "character.book.closed").foregroundStyle(theme.accent)
                Text(entry.headword).font(.subheadline.weight(.semibold))
                if let reading = entry.reading, entry.language == .japanese { Text(reading).font(.caption).foregroundStyle(.secondary) }
                Text(entry.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }.padding(.horizontal, 10).frame(minHeight: 36)
                .background(LiquidGlass.isActive ? Color(uiColor: .tertiarySystemFill) : Theme.background,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }.buttonStyle(PressableStyle(scale: 0.98)).accessibilityIdentifier("singleWordEntry")
    }

    private func enableButton(_ language: TargetLanguage, then: @escaping () -> Void) -> some View {
        Button("开启\(language.title)并翻译") {
            do { try store.change { $0.enabledLanguages.append(language) } } catch { model.error = error.localizedDescription; return }
            then()
        }.buttonStyle(.borderedProminent).controlSize(.small).accessibilityIdentifier("enableLanguageButton")
    }

    // MARK: Recent

    private func recentResults(_ count: Int) -> [TranslationResult] { Array(store.history.prefix(count)) }

    private var recentHeader: some View {
        HStack {
            Text("最近翻译").font(.headline)
            Spacer()
            Button(typeSize.isAccessibilitySize ? "全部" : "查看全部") { editing = false; store.refreshRecent(); showRecent = true }
                .font(.subheadline).frame(minHeight: 40).accessibilityLabel("查看全部翻译记录")
                .accessibilityIdentifier("dashboardAllHistory")
        }
    }

    private var recentEmpty: some View {
        Text(store.settings.saveRecentResult ? "还没有翻译记录" : "翻译记录已关闭，可在设置的“缓存与记录”中开启。")
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .glassCard(RoundedRectangle(cornerRadius: LiquidGlass.isActive ? 22 : 16, style: .continuous), fallback: Theme.card)
            .accessibilityIdentifier("recentTranslationsEmpty")
    }

    private func recentList(_ count: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(recentResults(count).enumerated()), id: \.element.id) { offset, result in
                if offset > 0 { Divider().padding(.horizontal, 14) }
                Button {
                    editing = false
                    if result.id == model.result?.id { showTranslationReader = true }
                    else { historySelectionID = result.id }
                } label: {
                    HStack(spacing: 10) {
                        Text(result.translated).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(result.date.formatted(date: .omitted, time: .shortened))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.padding(.horizontal, 14).frame(minHeight: 42).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(result.translated + "，" + result.displayMode)
                    .accessibilityIdentifier("dashboardResult-" + result.id.uuidString)
            }
        }.glassCard(RoundedRectangle(cornerRadius: LiquidGlass.isActive ? 22 : 16, style: .continuous), fallback: Theme.card)
    }

    // MARK: Languages

    private var languageControls: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 0))
            : AnyLayout(HStackLayout(spacing: 2))
        let resolution = module == .image ? TargetResolution(settings: store.settings, requested: store.settings.target)
            : model.targetResolution(store.settings)
        let switched = resolution.switched
        let source = switched ? resolution.requested.title : store.settings.source.title
        let target = resolution.settings.target.title
        let enabled = store.settings.enabledLanguages
        return layout {
            Menu {
                Text(switched ? "自动识别到\(source)" : "原文语言")
                ForEach(SourceLanguage.allCases.filter { $0 == .automatic || $0 == store.settings.source || $0.targetLanguage.map(enabled.contains) == true }) { language in
                    Button { sourceLanguage.wrappedValue = language } label: {
                        if language == store.settings.source { Label(language.title, systemImage: "checkmark") }
                        else { Text(language.title) }
                    }
                }
            } label: {
                languageLabel(source, caption: switched ? "自动识别到" : "原文语言", highlighted: switched)
            }.buttonStyle(.plain)
                .accessibilityLabel("原文语言：\(store.settings.source.title)" + (switched ? "，识别到\(source)" : ""))
                .accessibilityValue(source).accessibilityIdentifier("sourceLanguagePicker")
            Button {
                do {
                    try withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) {
                        try store.swapLanguages(); swapAngle += 180; swapCount += 1
                    }
                } catch { model.error = error.localizedDescription }
            } label: {
                Image(systemName: typeSize.isAccessibilitySize ? "arrow.up.arrow.down" : "arrow.left.arrow.right")
                    .font(.system(size: 16, weight: .medium))
                    .rotationEffect(.degrees(reduceMotion ? 0 : swapAngle))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
                    .background(LiquidGlass.isActive ? Color(uiColor: .tertiarySystemFill) : Theme.background, in: Circle())
            }.buttonStyle(PressableStyle(scale: 0.92)).foregroundStyle(.secondary)
                .accessibilityLabel("交换语言").accessibilityIdentifier("swapLanguagesButton")
                .accessibilityHint(store.settings.source == .automatic ? "请先选择原文语言" : "交换原文和目标语言")
                .disabled(store.settings.source == .automatic)
                .sensoryFeedback(.selection, trigger: swapCount)
            Menu {
                Text(switched ? "原文已是\(source)，按语言优先级译为\(target)" : "目标语言")
                ForEach(TargetLanguage.allCases.filter { enabled.contains($0) || $0 == store.settings.target }) { language in
                    Button { targetLanguage.wrappedValue = language } label: {
                        if language == store.settings.target { Label(language.title, systemImage: "checkmark") }
                        else { Text(language.title) }
                    }
                }
            } label: {
                languageLabel(target, caption: switched ? "按优先级译为" : "译为", highlighted: switched)
            }.buttonStyle(.plain)
                .accessibilityLabel("目标语言：\(store.settings.target.title)" + (switched ? "，这段文字按语言优先级译为\(target)" : ""))
                .accessibilityValue(target).accessibilityIdentifier("targetLanguagePicker")
        }.padding(.horizontal, 12).padding(.vertical, 6).tint(theme.accent)
            .disabled(model.busy)
    }

    private func languageLabel(_ title: String, caption: String, highlighted: Bool = false) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        languageParts(title, caption: caption == "原文语言" ? "原文" : caption, highlighted: highlighted)
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 2) { languageParts(title, caption: caption, highlighted: highlighted) }
                }
            } else {
                VStack(spacing: 2) { languageParts(title, caption: caption, highlighted: highlighted) }
            }
        }.frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: title)
    }

    @ViewBuilder private func languageParts(_ title: String, caption: String, highlighted: Bool) -> some View {
        Text(caption).font(.caption2)
            .foregroundStyle(highlighted ? AnyShapeStyle(theme.accent) : AnyShapeStyle(.secondary))
            .contentTransition(.opacity)
        HStack(spacing: 6) {
            Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary).contentTransition(.opacity)
                .lineLimit(1).minimumScaleFactor(0.8)
            Image(systemName: "chevron.down").font(.caption2.weight(.medium)).foregroundStyle(.tertiary)
        }
    }

    // MARK: Actions

    private var translatedPage: some View {
        LiveTranslationReader(model: model, store: store,
            editSource: {
                if model.busy { model.cancel() }
                editing = false; showTranslationReader = false
            },
            review: { blockReview = $0 },
            retryVisual: { lookAtPicture() })
    }

    private func imageArrived(_ data: Data?) {
        guard let data else { return }
        // The loading job finishes in the same turn; act once it has.
        DispatchQueue.main.async {
            guard model.imageData == data, !showImagePage, router.pendingImage == nil else { return }
            switch module {
            case .image: openImagePage(data)
            case .quick: if model.text.isEmpty { model.recognizeForQuick() }
            case .ai: break
            }
        }
    }

    private func openImagePage(_ data: Data?) {
        guard let data else { return }
        editing = false
        quick.recordIfNeeded()
        imageModule.open(data, direction: model.textDirection)
        showImagePage = true
    }

    private func startTranslation(visual: Bool = false) {
        editing = false
        model.translate(visual: visual)
        if model.busy || model.result != nil { showTranslationReader = true }
    }

    private func lookAtPicture() {
        model.invalidateTranslation()
        startTranslation(visual: true)
    }

    private func retranslateWithAI() {
        quick.recordIfNeeded()
        if module != .ai { moduleChangedByApp = true; module = .ai }
        model.invalidateTranslation()
        startTranslation(visual: false)
    }

    private func lookUpSingleWord() async {
        let word = SingleWord(text: model.text, module: module)
        guard word.isWord, module != .image else { wordEntry = nil; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let found = await DictionaryService.shared.lookup(word.value)
        guard !Task.isCancelled else { return }
        wordEntry = found.first
    }

    private func openCamera() {
        guard !cameraStarting, !showCamera, !model.busy else { return }
        editing = false
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            model.error = "当前设备无法使用相机，请选择照片或粘贴图片。"; return
        }
        cameraStarting = true
        Task { @MainActor in
            let granted = await CameraAccess.request()
            cameraStarting = false
            guard !showImagePage, router.pendingImage == nil, router.tab == .translate else { return }
            if granted { cameraResult = nil; showCamera = true } else { cameraDenied = true }
        }
    }

    private func finishCamera() {
        guard let captured = cameraResult else { return }
        cameraResult = nil
        do {
            try model.acceptImage(captured.get())
            if module == .ai { startTranslation() }
        } catch { model.error = error.localizedDescription }
    }

    private func updateLanguages(source: SourceLanguage, target: TargetLanguage) {
        do { try store.updateLanguages(source: source, target: target) } catch { model.error = error.localizedDescription }
    }
}

/// The 快速 output's state, for its motion: only a change of kind moves.
private struct QuickStage: Equatable {
    var kind: Int
    init(_ status: QuickTranslator.Status, outputEmpty: Bool) {
        switch status {
        case .idle: kind = 0
        case .translating where outputEmpty: kind = 1
        case .needsDownload: kind = 2
        case .notice: kind = 3
        default: kind = 4
        }
    }
}

/// What the translation page shows, for its motion.
private struct ReaderStage: Equatable {
    var busy: Bool, streaming: Bool, error: String?, result: UUID?
}

/// What 快速 translates; a change starts a new translation after a pause.
private struct QuickInput: Equatable {
    var text: String
    var module: AppModule
    var source: SourceLanguage, target: TargetLanguage
    var priority: [TargetLanguage], smart: Bool, enabled: [TargetLanguage]
    var image: Bool
    init(text: String, module: AppModule, settings: AppSettings, image: Bool) {
        self.text = text; self.module = module; source = settings.source; target = settings.target
        priority = settings.languagePriority; smart = settings.smartTarget; enabled = settings.enabledLanguages
        self.image = image
    }
}

/// Input that is one word: the page shows its dictionary entry.
private struct SingleWord: Equatable {
    var value: String
    let module: AppModule
    init(text: String, module: AppModule) { self.module = module; value = text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isWord: Bool {
        guard !value.isEmpty, value.count <= 24, !value.contains(where: { $0.isWhitespace }) else { return false }
        if DictionaryStore.isJapaneseOrKanji(value) {
            return value.count <= 12 && value.allSatisfy { DictionaryStore.isJapaneseOrKanji(String($0)) }
        }
        return value.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" } && value.contains(where: \.isASCII)
    }
}

/// The system paste control keeps user-initiated clipboard access while allowing
/// the same neutral surface as the photo and camera tools.
private struct ClipboardPasteButton: UIViewRepresentable {
    let imagesOnly: Bool
    var compact = false
    let tint: UIColor
    let receive: ([NSItemProvider]) -> Void

    func makeUIView(context: Context) -> PasteReceiverView { PasteReceiverView() }
    func updateUIView(_ view: PasteReceiverView, context: Context) {
        view.receive = receive
        view.configure(imagesOnly: imagesOnly, compact: compact, tint: tint)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PasteReceiverView, context: Context) -> CGSize? {
        let size = uiView.control?.sizeThatFits(CGSize(width: proposal.width ?? 120, height: .greatestFiniteMagnitude)) ?? .zero
        return CGSize(width: proposal.width ?? max(compact ? 44 : 100, size.width), height: max(compact ? 40 : 44, size.height))
    }
}

private final class PasteReceiverView: UIView {
    /// The system draws a clear background as a grey square, so on a glass
    /// card the compact control keeps the card colour it has before iOS 26.
    static let glassCompactBackground = UIColor.secondarySystemGroupedBackground
    var receive: (([NSItemProvider]) -> Void)?
    private(set) var control: UIPasteControl?
    private var imagesOnly: Bool?
    private var compact: Bool?
    private var foreground: UIColor?

    func configure(imagesOnly: Bool, compact: Bool, tint: UIColor) {
        if self.imagesOnly != imagesOnly {
            self.imagesOnly = imagesOnly
            pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers:
                imagesOnly ? [UTType.image.identifier] : [UTType.image.identifier, UTType.text.identifier])
        }
        guard control == nil || foreground != tint || self.compact != compact else { return }
        foreground = tint; self.compact = compact
        control?.removeFromSuperview()
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = compact ? .iconOnly : .iconAndLabel
        configuration.cornerStyle = compact ? .medium : .capsule
        // The system draws a clear background as a dark square; the card's own
        // colour makes the compact button sit like the icons beside it.
        configuration.baseBackgroundColor = compact
            ? (LiquidGlass.isActive ? PasteReceiverView.glassCompactBackground : .secondarySystemGroupedBackground)
            : (LiquidGlass.isActive ? .tertiarySystemFill : .systemGroupedBackground)
        configuration.baseForegroundColor = tint
        let control = UIPasteControl(configuration: configuration)
        // Match the other fixed-size import symbols. An accessibility-sized
        // system paste glyph can be wider than the entire compact control.
        if compact { control.traitOverrides.preferredContentSizeCategory = .large }
        control.target = self
        control.accessibilityIdentifier = "pasteInput"
        control.accessibilityLabel = "粘贴"
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control); self.control = control
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: leadingAnchor), control.trailingAnchor.constraint(equalTo: trailingAnchor),
            control.topAnchor.constraint(equalTo: topAnchor), control.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        invalidateIntrinsicContentSize()
    }

    override func paste(itemProviders: [NSItemProvider]) { receive?(itemProviders) }
}

/// Text arriving from a streamed reply. It has not passed the layout, number
/// and language checks yet, so it is labelled and replaced when they finish.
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

private struct LiveTranslationReader: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var model: TranslationViewModel
    @ObservedObject var store: SettingsStore
    let editSource: () -> Void
    let review: (TranslationReviewSelection) -> Void
    let retryVisual: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if model.busy {
                        TranslationProgressContent(model: model)
                            .padding(16)
                            .glassCard(RoundedRectangle(cornerRadius: LiquidGlass.isActive ? 22 : 18, style: .continuous), fallback: Theme.background)
                            .transition(.lift(y: -6, scale: 0.98))
                        if !model.streamingText.isEmpty {
                            StreamingTranslationCard(text: model.streamingText)
                                .transition(.lift)
                        } else if model.result != nil {
                            Text("下方保留上次译文，完成后更新。").font(.caption).foregroundStyle(.secondary)
                                .transition(.opacity)
                        }
                    }
                    if let error = model.error {
                        if model.result == nil {
                            ContentUnavailableView {
                                Label("翻译未完成", systemImage: "text.bubble")
                            } description: {
                                Text(error)
                            } actions: {
                                if let language = model.enableSuggestion { enableButton(language) }
                                retryButton
                            }.padding(.top, 24)
                                .transition(.lift)
                        } else {
                            VStack(alignment: .leading, spacing: 12) {
                                ErrorBanner(message: error)
                                if let language = model.enableSuggestion { enableButton(language) }
                                retryButton
                            }
                            .transition(.lift)
                        }
                    }
                    if let result = model.result, !(model.busy && !model.streamingText.isEmpty) {
                        ResultContent(result: result, store: store, compactHeading: true,
                            isWorking: model.busy,
                            onRetranslate: { model.translate(forceRefresh: true) }, onReview: review,
                            sourceImageData: model.imageData, direction: model.textDirection,
                            onLanguageChange: { try model.applyBlockReview($1, expected: $0) })
                            .id("reader-start")
                            .transition(.lift(y: 12))
                    }
                    if model.imageData != nil, !model.busy, model.result?.mode != .visual,
                       model.result?.uncertainOCR == true || model.ocrWarning != nil || model.error == TranslationError.noText.localizedDescription {
                        Button(action: retryVisual) { Label("发图给 AI 讲解", systemImage: "eye") }
                            .glassButton { $0 }
                            .frame(minHeight: 44).transition(.lift).accessibilityIdentifier("retryVisualMode")
                    }
                }.padding(.horizontal, 20).padding(.vertical, 16)
                    .motion(Motion.standard, value: ReaderStage(busy: model.busy, streaming: !model.streamingText.isEmpty,
                                                                error: model.error, result: model.result?.id))
            }.accessibilityIdentifier("translationReaderScroll").pageBackground(Theme.canvas)
                .sensoryFeedback(.success, trigger: model.result?.id) { _, id in id != nil }
                .onChange(of: model.result?.id) { _, id in
                    if id != nil { DispatchQueue.main.async { proxy.scrollTo("reader-start", anchor: .top) } }
                }
        }.navigationTitle("译文").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑", action: editSource).accessibilityLabel("编辑原文").accessibilityIdentifier("editTranslationSource")
                }
            }
            .environment(\.appTheme, AppTheme(settings: store.settings))
    }

    private func enableButton(_ language: TargetLanguage) -> some View {
        Button("开启\(language.title)并翻译") {
            do { try store.change { $0.enabledLanguages.append(language) } }
            catch { model.error = error.localizedDescription; return }
            model.translate()
        }.buttonStyle(.bordered).accessibilityIdentifier("enableLanguageButton")
    }

    private var retryButton: some View {
        Button { model.translate(forceRefresh: true) } label: {
            Label("重试翻译", systemImage: "arrow.clockwise")
                .font(.subheadline.weight(.semibold)).foregroundStyle(theme.onAccent)
                .frame(minHeight: 28)
        }.buttonStyle(.borderedProminent).controlSize(.large)
            .accessibilityIdentifier("retryTranslation")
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

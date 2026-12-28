import SwiftUI

enum Theme {
    static let canvas = Color(uiColor: .systemBackground)
    static let background = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
}

extension UIColor {
    convenience init(rgb: ThemeRGB) {
        let value = rgb.normalized
        self.init(red: value.red, green: value.green, blue: value.blue, alpha: 1)
    }
}

struct AppTheme {
    var settings = AppSettings()
    var rawColor: ThemeRGB {
        settings.accentTheme == .custom ? settings.customAccent : settings.accentTheme.color
    }
    private func color(dark: Bool) -> ThemeRGB {
        rawColor.accessible(on: .hex(dark ? 0x2C2C2E : 0xF2F2F7))
    }
    var accent: Color { Color(uiColor: UIColor { UIColor(rgb: color(dark: $0.userInterfaceStyle == .dark)) }) }
    var onAccent: Color { Color(uiColor: UIColor { UIColor(rgb: color(dark: $0.userInterfaceStyle == .dark).foreground) }) }
    var colorScheme: ColorScheme? {
        switch settings.appearance { case .system: return nil; case .light: return .light; case .dark: return .dark }
    }

    // MARK: - 3.0.0 (55) Split-line palette

    /// Deepened theme colour for the upper half; stays the same in light and dark mode.
    var upperBackgroundRGB: ThemeRGB { rawColor.upperSurface }
    var upperBackground: Color { Color(uiColor: UIColor(rgb: upperBackgroundRGB)) }
    var upperText: Color { Color(uiColor: UIColor(rgb: .hex(0xF6F2EA))) }
    var upperSecondary: Color { Color(uiColor: UIColor(rgb: .hex(0xF6F2EA))).opacity(0.70) }
    var upperControlFill: Color { Color(uiColor: UIColor(rgb: .hex(0xF6F2EA))).opacity(0.13) }

    /// The dividing orange line and word highlight.
    var scanLine: Color { Color(uiColor: UIColor(rgb: .hex(0xEDA03A))) }
    var highlightText: Color { Color(uiColor: UIColor(rgb: .hex(0x16222B))) }
    var sentenceHighlight: Color { scanLine.opacity(0.30) }

    /// Lower half surfaces and typography.
    var lowerBackground: Color {
        Color(uiColor: UIColor { UIColor(rgb: .hex($0.userInterfaceStyle == .dark ? 0x0E1418 : 0xF1F4F5)) })
    }
    var lowerCard: Color {
        Color(uiColor: UIColor { UIColor(rgb: .hex($0.userInterfaceStyle == .dark ? 0x1A242A : 0xFFFFFF)) })
    }
    var lowerText: Color {
        Color(uiColor: UIColor { UIColor(rgb: .hex($0.userInterfaceStyle == .dark ? 0xE9EFF2 : 0x16222B)) })
    }
    var lowerSecondary: Color {
        Color(uiColor: UIColor { UIColor(rgb: .hex($0.userInterfaceStyle == .dark ? 0x96A4AD : 0x5B6972)) })
    }
    var lowerSeparator: Color {
        Color(uiColor: UIColor {
            let dark = $0.userInterfaceStyle == .dark
            return UIColor(rgb: .hex(dark ? 0xE9EFF2 : 0x16222B)).withAlphaComponent(dark ? 0.12 : 0.10)
        })
    }
    var lowerAccent: Color {
        Color(uiColor: UIColor {
            let dark = $0.userInterfaceStyle == .dark
            return UIColor(rgb: rawColor.accessible(on: .hex(dark ? 0x1A242A : 0xF1F4F5)))
        })
    }
    var lowerCardUIColor: UIColor {
        UIColor { UIColor(rgb: .hex($0.userInterfaceStyle == .dark ? 0x1A242A : 0xFFFFFF)) }
    }
    var lowerTextUIColor: UIColor {
        UIColor { UIColor(rgb: .hex($0.userInterfaceStyle == .dark ? 0xE9EFF2 : 0x16222B)) }
    }
    var upperTextUIColor: UIColor { UIColor(rgb: .hex(0xF6F2EA)) }
    var upperSecondaryUIColor: UIColor { UIColor(rgb: .hex(0xF6F2EA)).withAlphaComponent(0.70) }
    var scanLineUIColor: UIColor { UIColor(rgb: .hex(0xEDA03A)) }
    var highlightTextUIColor: UIColor { UIColor(rgb: .hex(0x16222B)) }
}

struct AdaptivePickerStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View {
        if size.isAccessibilitySize { content.pickerStyle(.menu) }
        else { content.pickerStyle(.segmented) }
    }
}

private struct AppThemeKey: EnvironmentKey { static let defaultValue = AppTheme() }
extension EnvironmentValues {
    var appTheme: AppTheme { get { self[AppThemeKey.self] } set { self[AppThemeKey.self] = newValue } }
}

extension View {
    func readerSheet() -> some View {
        presentationDetents([.large]).presentationDragIndicator(.visible)
            .sheetSurface(Theme.background)
    }

    /// The look every settings list shares: taller rows than the system default,
    /// and less empty space above the first group and between groups.
    /// - Parameter icons: every row carries an icon, so rows get a little more height.
    /// - Parameter backdrop: on glass, the page's backdrop behind the list
    ///   (the dictionary's lists) instead of the plain grouped background.
    func settingsList(icons: Bool = false, backdrop: Bool = false) -> some View {
        modifier(SettingsListStyle(icons: icons, backdrop: backdrop))
    }

    /// Only the spacing of `settingsList()`, for lists whose rows hold longer
    /// text or images and so set their own height.
    func groupedListSpacing() -> some View {
        listSectionSpacing(ListMetrics.sectionSpacing)
            .environment(\.defaultMinListHeaderHeight, 0)
            // Setting the margin replaces the system's own space above the first group.
            .contentMargins(.top, ListMetrics.topMargin, for: .scrollContent)
    }

    /// A group title in a grouped list: the system look, without forced capitals
    /// and with less empty space above it. `listSectionSpacing` alone leaves the
    /// title's own padding in place, which is most of the gap between two groups.
    func sectionTitle() -> some View {
        textCase(nil).listRowInsets(EdgeInsets(top: ListMetrics.titleTop, leading: 20,
                                               bottom: ListMetrics.titleBottom, trailing: 20))
    }
}

/// Spacing of the settings lists. Measured on screen, two groups with a title
/// between them end up `sectionSpacing + titleTop + titleBottom + 15.7` points
/// apart, and two groups without one exactly `sectionSpacing`.
enum ListMetrics {
    /// Between two groups; a group's title adds its own height to this.
    static let sectionSpacing: CGFloat = 20
    /// Above the first group under an inline navigation bar.
    static let topMargin: CGFloat = 12
    static let titleTop: CGFloat = 2
    static let titleBottom: CGFloat = 6
    /// The least height of a row of text, and of a row that carries an icon.
    static let rowHeight: CGFloat = 52
    static let iconRowHeight: CGFloat = 60
    /// Above and below a label of two lines, which makes its row a little taller than a one-line row.
    static let twoLinePadding: CGFloat = 2
}

private struct SettingsListStyle: ViewModifier {
    @ScaledMetric private var rowHeight: CGFloat
    private let backdrop: Bool

    init(icons: Bool, backdrop: Bool = false) {
        _rowHeight = ScaledMetric(wrappedValue: icons ? ListMetrics.iconRowHeight : ListMetrics.rowHeight,
                                  relativeTo: .body)
        self.backdrop = backdrop
    }

    func body(content: Content) -> some View {
        content
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden).pageBackground(Theme.background, backdrop: backdrop)
            .environment(\.defaultMinListRowHeight, rowHeight)
            .groupedListSpacing()
    }
}

struct ReaderEmptyState: View {
    let title: String
    let symbol: String
    let detail: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol).font(ReaderDesign.title)
        } description: {
            Text(detail).font(ReaderDesign.message).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ReaderLoading: View {
    let title: String
    var body: some View {
        ProgressView { Text(title).font(ReaderDesign.message) }
            .frame(maxWidth: .infinity)
    }
}

struct Surface<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: ReaderDesign.contentSpacing) { content }
            .padding(ReaderDesign.inset).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: ReaderDesign.radius, style: .continuous))
    }
}

struct ErrorBanner: View {
    var message: String
    var providerName: String? = nil
    var actions: [LineErrorAction] = []

    var body: some View {
        LineErrorView(message: message, providerName: providerName, actions: actions)
            .padding(.vertical, 6)
    }
}

struct ResultContent: View {
    @Environment(\.readerReduceMotion) private var reducedMotion
    @Environment(\.appTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var textScale = 1.0
    @State private var showInformation = false
    @State private var copied = false
    @State private var copyCount = 0
    @State private var showsImageTranslation = true
    /// Local overrides take precedence over the card's choice and the saved default.
    @State private var showsOriginal: Bool?
    var result: TranslationResult
    var store: SettingsStore? = nil
    var compactHeading = false
    var isWorking = false
    var onRetranslate: (() -> Void)? = nil
    var onReview: ((TranslationReviewSelection) -> Void)? = nil
    private var onReviewBlock: ((Int) -> Void)? {
        guard let onReview else { return nil }
        return { onReview(.init(result: result, blockID: $0)) }
    }
    var sourceImageData: Data? = nil
    /// Since 2.0 the translation on the picture has a page of its own (识图);
    /// a result shows it inline only where a caller asks for it.
    var allowsImageOverlay = false
    var direction: OCRTextDirection = .automatic
    var onLanguageChange: ((TranslationResult, TranslationResult) throws -> Void)? = nil
    var externalLanguageDraft: Binding<ReaderLanguagePair?>? = nil
    var readerSession: ReaderSession? = nil
    @ViewBuilder private var retranslateButton: some View {
        if let onRetranslate {
            let inReader = store != nil && onLanguageChange != nil
            Button {
                // The screen's generic refresh starts an AI request. Keep
                // system translations on their original service and pair.
                if inReader && (result.usesSystemReader || result.manuallyTranslated == true) {
                    languageRefresh += 1
                } else if !result.usesSystemReader {
                    onRetranslate()
                }
            } label: { Label("重新翻译", systemImage: "arrow.clockwise") }
                .disabled(isWorking || languageBusy || (result.usesSystemReader && !inReader))
                .accessibilityIdentifier("retranslateResult")
        }
    }

    @State private var languageRefresh = 0
    @State private var languageBusy = false
    @State private var lookingUp = false
    private var hasImageTranslation: Bool {
        allowsImageOverlay && sourceImageData != nil && !ImageTranslationLayout.items(in: result).isEmpty
    }
    var body: some View {
        let overlayAvailable = hasImageTranslation
        let viewingOverlay = overlayAvailable && showsImageTranslation
        VStack(alignment: .leading, spacing: 14) {
            if compactHeading {
                Group {
                    if typeSize.isAccessibilitySize || typeSize >= .xxxLarge {
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                            spacing: 8
                        ) {
                            compactTextActions(viewingOverlay)
                        }
                    } else {
                        HStack(spacing: 8) {
                            compactTextActions(viewingOverlay)
                        }
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("translationResultHeader")
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) {
                        heading.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 4)
                        HStack(spacing: 2) { actions(viewingOverlay) }.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        heading
                        FlowLayout(spacing: 2, lineSpacing: 2) { actions(viewingOverlay) }
                    }
                }.buttonStyle(.plain).tint(.secondary)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("translationResultHeader")
            }
            if let store, let onLanguageChange {
                ReaderLanguageBar(result: result, store: store, image: sourceImageData, direction: direction,
                    refresh: languageRefresh, session: readerSession, selectionID: readerSession?.pending?.id,
                    externalDraft: externalLanguageDraft, hidePickers: externalLanguageDraft != nil,
                    working: $languageBusy, commit: onLanguageChange) {
                        showsImageTranslation = false
                        showsOriginal = true
                    }.disabled(isWorking)
            }
            // 3.0.0 (52): routine remarks wait in 翻译信息.
            if let note = result.cardNotices.note {
                // Information, not a problem: the same grey as other secondary text.
                Label(note, systemImage: "arrow.triangle.branch")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("targetNote")
            }
            if let warning = result.cardNotices.inline {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if overlayAvailable {
                Picker("译文显示方式", selection: $showsImageTranslation) {
                    Text("原图直译").tag(true)
                    Text("阅读").tag(false)
                }.pickerStyle(.segmented).accessibilityIdentifier("translationPresentationPicker")
            }
            if viewingOverlay, let sourceImageData {
                ImageTranslationView(data: sourceImageData, result: result, isWorking: isWorking || languageBusy) { item in
                    onReview?(.init(result: result, blockID: item.blockID, imageItem: item))
                }
            } else if let layout = screenLayout {
                ScreenLayoutReading(layout: layout, result: result, reader: theme.settings.reader, textScale: textScale,
                    pairs: pairs, onReviewBlock: onReviewBlock, isWorking: isWorking || languageBusy)
                    .textSelection(.enabled)
            } else {
            VStack(alignment: .leading, spacing: theme.settings.reader.paragraphSpacing) {
                if let paired = pairedParagraphs {
                    ForEach(Array(paired.enumerated()), id: \.offset) { index, pair in
                        VStack(alignment: .leading, spacing: 1) {
                            if let source = pair.original { sourceText(source, index: index) }
                            JapaneseTranslationText(text: pair.translation, target: result.target, reader: theme.settings.reader, textScale: textScale)
                                .accessibilityIdentifier(index == 0 ? "translationResult" : "translationParagraph-\(index)")
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                ForEach(Array(readingGroups.enumerated()), id: \.offset) { groupIndex, group in
                    let index = readingGroups.prefix(groupIndex).reduce(0) { $0 + $1.count }
                    let block = group[0]
                    if block.tableCells != nil {
                        TranslationTableView(blocks: group, firstIndex: index,
                            reader: theme.settings.reader, textScale: textScale, target: result.target, onReviewBlock: onReviewBlock, isWorking: isWorking || languageBusy,
                            reviewableIDs: Set(group.filter { TranslationReview.canReview(result, blockID: $0.id) }.map(\.id)),
                            sources: pairs)
                    } else {
                    VStack(alignment: .leading, spacing: 1) {
                    if pairs, let source = OriginalPairing.original(of: block) { sourceText(source, index: index) }
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Group {
                        if let field = block.fieldParts {
                            HStack(alignment: .firstTextBaseline, spacing: 16) {
                                translatedText(field.label, block: block)
                                Spacer(minLength: 0)
                                translatedText(field.value, block: block, alignment: .right, checks: block.checkAmount == true)
                            }.accessibilityElement(children: .combine)
                                .accessibilityLabel(block.text)
                                .accessibilityIdentifier(index == 0 ? "translationResult" : "translationParagraph-\(index)")
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                if block.kind == .listItem && !block.hasVisibleListMarker { Text("•").foregroundStyle(.secondary) }
                                translatedText(block.kind == .listItem ? block.listText : block.text, block: block, checks: block.checkAmount == true)
                                    .accessibilityAddTraits(block.kind == .heading ? .isHeader : [])
                                    .accessibilityIdentifier(index == 0 ? "translationResult" : "translationParagraph-\(index)")
                            }
                        }
                    }.font(theme.settings.reader.displayFont(scale: textScale, heading: block.kind == .heading))
                        .lineSpacing(theme.settings.reader.lineSpacing * textScale).textSelection(.enabled)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    if let onReviewBlock, TranslationReview.canReview(result, blockID: block.id) {
                        // The 44-point target reaches past the line, so a short
                        // block stays as tall as its text.
                        TranslationReviewButton(block: block) { onReviewBlock(block.id) }
                            .disabled(isWorking || languageBusy).padding(.vertical, -10)
                    }
                    }
                    }
                    }
                }
                }
            }
            }
            if !viewingOverlay, showsOriginalSection {
                // No line-by-line pairing is known (vision mode, or paragraphs
                // that do not line up): the source follows as one section.
                VStack(alignment: .leading, spacing: 6) {
                    Text("原文").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(result.original).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("originalSection")
                }.padding(.top, 4)
            }
            if !viewingOverlay, pairs, let raw = result.rawOCR {
                DisclosureGroup("完整识别文字（含已过滤项）") {
                    Text(raw).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                }.font(.caption).foregroundStyle(.secondary)
            }
            if hasReviews {
                Text("已局部重译 · \((result.blocks ?? []).filter { $0.reviewEngine != nil }.count) 段")
                    .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("translationReviewSummary")
            }
        }
        .onChange(of: result) { _, _ in copied = false }
        .onChange(of: result.id) { _, _ in copied = false; showsImageTranslation = true; showsOriginal = nil }
        .task(id: copyCount) {
            guard copyCount > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copied = false
        }
        .sheet(isPresented: $lookingUp) {
            DictionaryLookupSheet(text: result.original, store: store ?? .shared).imageHandoffPresentation()
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                .environment(\.appTheme, theme)
        }
        .sheet(isPresented: $showInformation) {
            TranslationInformationView(result: result).imageHandoffPresentation()
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                .sheetSurface(Theme.background)
        }
    }

    private func translatedText(_ text: String, block: ReadingBlock, alignment: NSTextAlignment = .natural, checks: Bool = false) -> some View {
        JapaneseTranslationText(text: text, target: result.target, reader: theme.settings.reader,
            textScale: textScale, heading: block.kind == .heading, medium: alignment == .right, alignment: alignment, checksAmount: checks)
    }
    private var hasReviews: Bool { result.blocks?.contains { $0.reviewEngine != nil } == true }
    private var isVisual: Bool { result.mode == .visual || result.imageMode == .visual }
    /// 对照原文: the header button shows the source for this result only;
    /// 默认对照原文 in the settings decides how a result opens.
    private var heading: some View {
        HStack(spacing: 8) {
            Text(compactHeading ? result.target : "译文").font(.subheadline.weight(.semibold))
            if !compactHeading { Text(result.target).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func compactPillContent(title: String, systemImage: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func compactTextActions(_ viewingOverlay: Bool) -> some View {
        if hasOriginal, !viewingOverlay, store != nil {
            Button {
                showsOriginal = !pairsOn
            } label: {
                compactPillContent(title: "原文", systemImage: "doc.text")
            }
            .buttonStyle(LinePillButtonStyle(onDarkSurface: false, isSelected: pairsOn, height: 46, horizontalPadding: 8, fullWidth: true))
            .accessibilityLabel("对照原文")
            .accessibilityValue(pairsOn ? "开启" : "关闭")
            .accessibilityIdentifier("originalPairsToggle")
        }
        if JapaneseFurigana.isJapanese(target: result.target), let store {
            let furiganaOn = store.settings.reader.showJapaneseFurigana
            Button {
                try? store.change { $0.reader.showJapaneseFurigana.toggle() }
            } label: {
                compactPillContent(title: "注音", systemImage: "character.ja")
            }
            .buttonStyle(LinePillButtonStyle(onDarkSurface: false, isSelected: furiganaOn, height: 46, horizontalPadding: 8, fullWidth: true))
            .accessibilityLabel("日语注音")
            .accessibilityValue(furiganaOn ? "开启" : "关闭")
            .accessibilityIdentifier("translationFuriganaToggle")
        }
        if !result.original.isEmpty, !DictionaryService.shared.store.languages.isEmpty {
            Button { lookingUp = true } label: {
                compactPillContent(title: "查词", systemImage: "character.book.closed")
            }
            .buttonStyle(LinePillButtonStyle(onDarkSurface: false, isSelected: false, height: 46, horizontalPadding: 8, fullWidth: true))
            .accessibilityLabel("在原文里查词")
            .accessibilityIdentifier("lookUpWords")
            .disabled(isWorking || languageBusy)
        }
        Button {
            copyResultText()
        } label: {
            if copied {
                // Japanese adds a fifth action. Keep the confirmation legible
                // without changing the widths of the neighbouring buttons.
                ViewThatFits(in: .horizontal) {
                    compactPillContent(title: "已复制", systemImage: "checkmark")
                        .fixedSize(horizontal: true, vertical: false)
                    Text("已复制")
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                .frame(maxWidth: .infinity)
            } else {
                compactPillContent(title: "复制", systemImage: "doc.on.doc")
            }
        }
        .buttonStyle(LinePillButtonStyle(onDarkSurface: false, isSelected: copied, height: 46, horizontalPadding: 8, fullWidth: true))
        .disabled(languageBusy)
        .accessibilityLabel("复制译文")
        .accessibilityValue(copied ? "已复制" : "")
        .accessibilityIdentifier("copyTranslation")
        .sensoryFeedback(.success, trigger: copyCount)

        Menu {
            ShareLink(item: result.translated) { Label("分享译文", systemImage: "square.and.arrow.up") }
            Button { showInformation = true } label: { Label("翻译信息", systemImage: "info.circle") }
                .accessibilityIdentifier("showTranslationInformation")
            retranslateButton
        } label: {
            compactPillContent(title: "更多", systemImage: "ellipsis")
                .scaledFont(size: 17, weight: .semibold, relativeTo: .body, maxSize: 22)
                .foregroundStyle(theme.lowerText)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background {
                    Color.clear.splitGlass(
                        Capsule(),
                        fallback: theme.lowerCard.opacity(0.92),
                        interactive: true
                    )
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更多译文操作")
        .accessibilityIdentifier("translationActions")
    }

    private func copyResultText() {
        UIPasteboard.general.string = result.translated
        copied = true
        #if DEBUG
        if DebugFixtures.enabled {
            copied = UIPasteboard.general.string == result.translated
        }
        #endif
        copyCount += 1
        LineToastCenter.shared.show("已复制译文", systemImage: "checkmark")
    }

    @ViewBuilder private func actions(_ viewingOverlay: Bool) -> some View {
        if hasOriginal, !viewingOverlay, store != nil {
            OriginalPairsToggleButton(isOn: Binding(get: { pairsOn }, set: { showsOriginal = $0 }))
        }
        if JapaneseFurigana.isJapanese(target: result.target), let store {
            FuriganaToggleButton(store: store)
        }
        if !result.original.isEmpty, !DictionaryService.shared.store.languages.isEmpty {
            Button { lookingUp = true } label: {
                Image(systemName: "character.book.closed").font(.system(size: 17)).frame(width: 44, height: 44)
            }.foregroundStyle(.secondary).accessibilityLabel("在原文里查词").accessibilityIdentifier("lookUpWords").disabled(isWorking || languageBusy)
        }
        Button {
            copyResultText()
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 17)).frame(width: 44, height: 44)
                .contentTransition(reducedMotion ? .identity : .symbolEffect(.replace))
        }.foregroundStyle(copied ? theme.accent : Color.secondary)
            .disabled(languageBusy)
            .accessibilityLabel("复制译文").accessibilityValue(copied ? "已复制" : "")
            .accessibilityIdentifier("copyTranslation").sensoryFeedback(.success, trigger: copyCount)
        Menu {
            ShareLink(item: result.translated) { Label("分享译文", systemImage: "square.and.arrow.up") }
            Button { showInformation = true } label: { Label("翻译信息", systemImage: "info.circle") }
                .accessibilityIdentifier("showTranslationInformation")
            retranslateButton
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 17)).frame(width: 44, height: 44)
        }.foregroundStyle(.secondary).accessibilityLabel("更多译文操作").accessibilityIdentifier("translationActions")
    }

    private var pairsOn: Bool { showsOriginal ?? readerSession?.originalVisible ?? theme.settings.reader.showOriginal }
    private var pairs: Bool { pairsOn && hasOriginal }
    private var hasOriginal: Bool { !result.original.isEmpty && (!isVisual || result.visualOCR == true) }
    /// The screenshot's own arrangement, when the result carries its geometry.
    private var screenLayout: ScreenLayout? {
        guard !isVisual, let blocks = result.blocks else { return nil }
        return ScreenLayout.make(blocks)
    }
    private var pairedParagraphs: [OriginalPairing.Pair]? {
        guard pairs, !isVisual, result.blocks == nil else { return nil }
        return OriginalPairing.paragraphs(original: result.original, translated: result.translated)
    }
    private var showsOriginalSection: Bool {
        guard pairs else { return false }
        if isVisual { return true }
        guard let blocks = result.blocks else { return pairedParagraphs == nil }
        // Results saved without the source of each block.
        return !blocks.contains { $0.original != nil }
    }
    private func sourceText(_ text: String, index: Int) -> some View {
        Text(text).font(theme.settings.reader.displayFont(scale: textScale * 0.82)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("translationSource-\(index)")
    }
    private var readingGroups: [[ReadingBlock]] {
        var groups: [[ReadingBlock]] = []
        for block in result.blocks ?? ReadingBlock.plainText(result.translated) {
            if block.kind == .tableRow, groups.last?.last?.tableCells != nil { groups[groups.count - 1].append(block) }
            else { groups.append([block]) }
        }
        return groups
    }

}

private struct TranslationInformationView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let result: TranslationResult
    private var hasReviews: Bool { result.blocks?.contains { $0.reviewEngine != nil } == true }
    var body: some View {
        SplitCollapsiblePage(
            title: "翻译信息",
            subtitle: "\(result.displayMode) · \(duration(result.elapsed))",
            preset: .standard,
            backIcon: "xmark",
            backAccessibilityLabel: "完成",
            backIdentifier: "closeTranslationInfo",
            enableSwipeBack: false,
            onBack: { dismiss() }
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "翻译")
                    LineCard {
                        LineRowLabel(title: "目标语言", value: result.target)
                        if let note = result.targetNote {
                            LineDivider()
                            Text(note)
                                .scaledFont(size: 15, relativeTo: .subheadline, maxSize: 19)
                                .foregroundStyle(theme.lowerSecondary)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .accessibilityIdentifier("targetNoteInformation")
                        }
                        LineDivider()
                        LineRowLabel(title: "模式", value: result.displayMode)
                        LineDivider()
                        LineRowLabel(title: hasReviews ? "初次翻译引擎" : "引擎", value: result.readerEngine)
                        if result.usedCache == true {
                            LineDivider()
                            LineRowLabel(title: "复用译文", systemImage: "checkmark.circle")
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: hasReviews ? "初次翻译耗时" : "耗时")
                    LineCard {
                        if let seconds = result.preparationSeconds {
                            LineRowLabel(title: "图片／语言准备", value: duration(seconds))
                            LineDivider()
                        }
                        if let seconds = result.recognitionSeconds {
                            LineRowLabel(title: "本机识字", value: duration(max(0, seconds - (result.refinementSeconds ?? 0))))
                            LineDivider()
                        }
                        if let seconds = result.refinementSeconds {
                            LineRowLabel(title: "局部复核", value: duration(seconds))
                            LineDivider()
                        }
                        if let seconds = result.requestSeconds {
                            LineRowLabel(title: result.usedCache == true ? "读取缓存" : "翻译", value: duration(seconds))
                            LineDivider()
                        }
                        LineRowLabel(title: "本次总计", value: duration(result.elapsed))
                    }
                    .accessibilityIdentifier("translationTimings")
                }

                if let warning = result.warning {
                    VStack(alignment: .leading, spacing: 8) {
                        LineSectionHeader(title: "提示")
                        LineCard {
                            Text(warning)
                                .scaledFont(size: 16, relativeTo: .subheadline, maxSize: 20)
                                .foregroundStyle(theme.lowerText)
                                .padding(18)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
    }
    private func duration(_ seconds: TimeInterval) -> String { String(format: "%.2f 秒", seconds) }
}

/// A quiet icon beside each block. It sits on the block's first text line, so a
/// page of short blocks no longer reads as a column of buttons.
struct TranslationReviewButton: View {
    @Environment(\.appTheme) private var theme
    let block: ReadingBlock
    let action: () -> Void
    private var reviewed: Bool { block.reviewEngine != nil }
    private var needsNumberCheck: Bool { block.checkNumbers == true && !reviewed }
    var body: some View {
        Button(action: action) {
            Text(Image(systemName: reviewed ? "checkmark.circle.fill" : "text.magnifyingglass"))
                .font(.callout)
                .foregroundStyle(
                    reviewed
                        ? AnyShapeStyle(theme.accent)
                        : (needsNumberCheck ? AnyShapeStyle(theme.scanLine) : AnyShapeStyle(.tertiary))
                )
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityValue(reviewed ? "已核对" : (needsNumberCheck ? "数字需核对" : ""))
            .accessibilityLabel("核对第\(block.id)\(block.tableCells == nil ? "段" : "行")译文")
            .accessibilityIdentifier("reviewTranslationBlock-\(block.id)")
    }
}

struct RecentResultView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    private var needsUndoSpace: Bool { typeSize.isAccessibilitySize && store.clearingHistory }
    @Environment(\.appTheme) private var theme
    @ObservedObject var store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    var onRetranslate: ((TranslationResult) -> Void)? = nil
    @State private var error: String?
    @State private var query = ""
    @State private var filter: HistoryFilterKind = .all
    @Environment(\.readerReduceMotion) private var reduceMotion
    @State private var selectedResultID: UUID? = nil
    @FocusState private var searchFocused: Bool
    @Namespace private var zoomNamespace

    private var filtered: [TranslationResult] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.history.filter { item in
            guard HistoryFormatting.matches(item, filter: filter) else { return false }
            if term.isEmpty { return true }
            return item.translated.localizedCaseInsensitiveContains(term)
                || item.original.localizedCaseInsensitiveContains(term)
        }
    }
    private var days: [Date] {
        Array(Set(filtered.map { Calendar.current.startOfDay(for: $0.date) })).sorted(by: >)
    }

    private func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "今天" }
        if cal.isDateInYesterday(day) { return "昨天" }
        let comps = cal.dateComponents([.year, .month, .day], from: day)
        let nowYear = cal.component(.year, from: Date())
        let m = comps.month ?? 1, d = comps.day ?? 1
        if let y = comps.year, y != nowYear { return "\(y)年\(m)月\(d)日" }
        return "\(m)月\(d)日"
    }

    var body: some View {
        NavigationStack {
            SplitCollapsiblePage(
                title: "翻译记录",
                subtitle: store.history.isEmpty ? "暂无记录" : "\(store.history.count) 条",
                preset: .standard,
                backIdentifier: "historyBackButton",
                scrollPause: store.clearingHistory ? true : (store.history.isEmpty ? nil : false),
                onBack: { dismiss() },
                // This sheet has no tab bar. Let the undo pill use its safe
                // bottom margin while the empty state needs the extra space.
                toastBottomOffset: needsUndoSpace ? 20 : 112
            ) {
                if !store.history.isEmpty {
                    Button("清空") {
                        searchFocused = false
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                            LineToastCenter.shared.clearHistory(in: store)
                        }
                    }
                        .buttonStyle(LinePillButtonStyle(onDarkSurface: true, height: 46))
                        .accessibilityLabel("清空翻译记录")
                        .accessibilityIdentifier("clearAllHistoryButton")
                }
            } content: { bottomInset, _ in
                VStack(alignment: .leading, spacing: 14) {
                    if let error { ErrorBanner(message: error) }
                    if let issue = store.storageWarning { ErrorBanner(message: issue) }

                    // Search bar (58pt height, 19pt radius, 20pt text, orange bottom line on focus)
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(theme.lowerSecondary)
                        TextField("搜索原文或译文", text: $query)
                            .scaledFont(size: 20, relativeTo: .body, maxSize: 25)
                            .foregroundStyle(theme.lowerText)
                            .focused($searchFocused)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("historySearchField")
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(theme.lowerSecondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除搜索")
                        }
                    }
                    .lineInputField(isFocused: searchFocused, onDarkSurface: false, height: 58, cornerRadius: 19)
                    .contentShape(Rectangle())
                    .onTapGesture { searchFocused = true }

                    // Filter row: 全部、快速、AI、识图 (3.3)
                    LinePillPicker(
                        options: HistoryFilterKind.allCases,
                        selection: $filter,
                        onDarkSurface: false,
                        title: \.title,
                        identifier: { "historyFilter-\($0.rawValue)" }
                    )

                    if !store.settings.saveRecentResult {
                        ReaderEmptyState(title: "翻译记录已关闭", symbol: "clock", detail: "可在设置的“缓存与记录”中开启。")
                            .padding(.top, needsUndoSpace ? 0 : 36)
                    } else if filtered.isEmpty {
                        ReaderEmptyState(
                            title: (query.isEmpty && filter == .all) ? "还没有翻译记录" : "没有匹配的记录",
                            symbol: (query.isEmpty && filter == .all) ? "clock" : "magnifyingglass",
                            detail: (query.isEmpty && filter == .all)
                                ? "完成翻译后自动保存，最多保留 \(store.settings.historyLimit) 条。"
                                : "试试其他筛选或关键词。"
                        )
                        .padding(.top, needsUndoSpace ? 0 : 36)
                    } else {
                        ForEach(days, id: \.self) { day in
                            let dayItems = filtered.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
                            VStack(alignment: .leading, spacing: 10) {
                                LineSectionHeader(title: dayTitle(day))
                                LazyVStack(spacing: 12) {
                                    ForEach(dayItems) { result in
                                        SwipeToDeleteRow(cornerRadius: 20, includeDeleteContextMenu: false, onDelete: {
                                            do { try store.deleteResult(result.id) } catch { self.error = error.localizedDescription }
                                        }, onOpen: {
                                            selectedResultID = result.id
                                        }) { open in
                                            Button(action: open) {
                                                HistoryMiniSplitCard(result: result, searchQuery: query)
                                            }
                                            .buttonStyle(.plain)
                                            .matchedTransitionSource(id: result.id, in: zoomNamespace)
                                            .accessibilityIdentifier("historyRow-\(result.id.uuidString)")
                                            .historyCardContextMenu(
                                                result: result,
                                                onRetranslate: onRetranslate.map { handler in
                                                    { chosen in
                                                        dismiss()
                                                        handler(chosen)
                                                    }
                                                },
                                                onDelete: {
                                                    do { try store.deleteResult(result.id) } catch { self.error = error.localizedDescription }
                                                }
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, max(bottomInset, 24) + 24)
            }
            .navigationDestination(item: $selectedResultID) { id in
                RecentResultDetailView(store: store, resultID: id)
                    .navigationTransition(.zoom(sourceID: id, in: zoomNamespace))
            }
        }
    }
}

struct RecentResultDetailView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore
    let resultID: UUID
    @State private var review: TranslationReviewSelection?
    @State private var languageDraft: ReaderLanguagePair? = nil
    private var result: TranslationResult? { store.history.first { $0.id == resultID } }

    var body: some View {
        SplitCollapsiblePage(
            title: "译文",
            inlineMeta: readerHeaderMeta(for: result),
            preset: .reader,
            backIdentifier: "recentDetailBackButton",
            scrollIdentifier: "recentResultScroll",
            onBack: { dismiss() }
        ) {
            EmptyView()
        } headerSubtitle: {
            if let result {
                ReaderHeaderLanguagePills(
                    result: result,
                    store: store,
                    draft: $languageDraft
                )
            }
        } content: { bottomInset, _ in
            Group {
                if let result {
                    ResultContent(
                        result: result,
                        store: store,
                        compactHeading: true,
                        onReview: { review = $0 },
                        onLanguageChange: { expected, updated in
                            _ = try store.commitRevision(updated, replacing: expected)
                        },
                        externalLanguageDraft: $languageDraft
                    )
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, max(bottomInset, 24) + 24)
                } else {
                    ContentUnavailableView("这条记录已删除", systemImage: "clock")
                        .padding(.top, 40)
                }
            }
        }
        .environment(\.appTheme, AppTheme(settings: store.settings))
        .sheet(item: $review) { selection in
            TranslationBlockReviewView(selection: selection, imageData: nil, store: store) { expected, updated in
                _ = try store.commitRevision(updated, replacing: expected)
            }.readerSheet().imageHandoffPresentation(editor: true)
        }
    }
}

/// Pages that keep a draft hide the back button while it differs from what is
/// saved, so leaving never drops changes silently.
struct UnsavedChangesGuard: ViewModifier {
    let hasChanges: Bool
    let save: () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var asking = false

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(hasChanges)
            .toolbar {
                if hasChanges {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") { asking = true }.accessibilityIdentifier("discardChangesButton")
                    }
                }
            }
            .alert("有尚未保存的更改", isPresented: $asking) {
                Button("保存") { if save() { dismiss() } }
                Button("放弃更改", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
    }
}

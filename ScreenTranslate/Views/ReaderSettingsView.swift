import SwiftUI

extension ReaderPreferences {
    /// `strong` marks a title or an item without changing its size.
    func displayFont(scale: Double = 1, heading: Bool = false, strong: Bool = false) -> Font {
        let design: Font.Design
        switch font { case .system: design = .default; case .serif: design = .serif; case .rounded: design = .rounded }
        return .system(size: (fontSize + (heading ? 3 : 0)) * scale,
                       weight: heading || strong ? .semibold : (emphasized ? .medium : .regular), design: design)
    }
}

/// 2.3 #4 & 3.1 (mockup #7): 译文显示 with symmetric 1:1 preview hugging the orange line
/// (Japanese sentence bottom-aligned above the line, Chinese sentence top-aligned below with equal padding)
/// and WakeSlider controls for both split translation size (16...40) and reader/popup size (12...30).
struct ReaderSettingsView: View {
    private enum ActivePreviewSource {
        case translation
        case reader
    }

    @Environment(\.appTheme) private var theme
    @ObservedObject var store: SettingsStore
    @State private var error: String?
    @State private var previewSource: ActivePreviewSource = .translation
    @ScaledMetric(relativeTo: .body) private var textScale = 1.0
    private var reader: ReaderPreferences { store.settings.reader }

    private var translationAutoDefault: Double { 26 }

    private var translationSizeValue: Double {
        store.settings.translationTextSize ?? translationAutoDefault
    }

    private var previewPointSize: CGFloat {
        switch previewSource {
        case .translation:
            return CGFloat(min(40, max(16, translationSizeValue)))
        case .reader:
            return CGFloat(min(40, max(12, reader.fontSize)))
        }
    }

    private let sourceExample = "春が来た。"
    private let translatedExample = "春天来了。"

    private var previewDesign: Font.Design {
        switch reader.font {
        case .system: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        }
    }

    private var previewWeight: Font.Weight {
        reader.emphasized ? .semibold : .medium
    }

    private var previewEdgePadding: CGFloat { 14 }

    private func pairExample(size: Double) -> some View {
        var prefs = reader
        prefs.customFontSize = size
        return VStack(alignment: .leading, spacing: 3) {
            Text("Please keep your ticket.")
                .font(prefs.displayFont(scale: textScale * 0.82))
                .foregroundStyle(theme.lowerSecondary)
            Text("请保留车票。")
                .font(prefs.displayFont(scale: textScale))
                .foregroundStyle(theme.lowerText)
        }
    }

    var body: some View {
        let headerMeta = "\(reader.font.title) · \(Int(previewPointSize.rounded())) 点 · 行距\(reader.spacing.title)"
        SplitCollapsiblePage(
            title: "译文显示",
            inlineMeta: headerMeta,
            preset: .preview,
            backIdentifier: "readerSettingsBack",
            bottomAlignedSubtitle: true
        ) {
            EmptyView()
        } headerSubtitle: {
            // Both samples use the live size and the same distance to the divider.
            Group {
                if reader.showJapaneseFurigana {
                    var previewPrefs = reader
                    let _ = { previewPrefs.customFontSize = Double(min(30, previewPointSize)) }()
                    JapaneseTranslationText(
                        text: sourceExample,
                        target: "日语",
                        reader: previewPrefs,
                        textScale: previewPointSize > 30 ? Double(previewPointSize / 30.0) : 1.0
                    )
                    .environment(\.colorScheme, .dark)
                    .foregroundStyle(theme.upperText)
                    .lineLimit(1)
                    .accessibilityIdentifier("readerFuriganaPreview")
                } else {
                    Text(sourceExample)
                        .font(.system(size: previewPointSize, weight: previewWeight, design: previewDesign))
                        .foregroundStyle(theme.upperText)
                        .lineLimit(1)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("readerFuriganaPreview")
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, previewEdgePadding)
            .reportLayoutFrame("readerSettingsUpperPreview")
        } content: { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }

                // Reserve the actual tallest line in this font, even while switching sliders.
                VStack(alignment: .leading, spacing: 10) {
                    ZStack(alignment: .topLeading) {
                        Text(translatedExample)
                            .font(.system(size: SplitLineMetrics.translationTextSizeRange.upperBound,
                                          weight: previewWeight, design: previewDesign))
                            .lineLimit(1)
                            .hidden()
                            .accessibilityHidden(true)
                        Text(translatedExample)
                            .font(.system(size: previewPointSize, weight: previewWeight, design: previewDesign))
                            .foregroundStyle(theme.lowerText)
                            .lineLimit(1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("readerPreview")
                    .reportLayoutFrame("readerSettingsLowerPreview")

                    if reader.showOriginal {
                        ZStack(alignment: .topLeading) {
                            pairExample(size: ReaderPreferences.fontSizeRange.upperBound)
                                .hidden()
                                .accessibilityHidden(true)
                            pairExample(size: reader.fontSize)
                        }
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(theme.lowerAccent.opacity(0.35))
                                .frame(width: 2)
                        }
                        .accessibilityIdentifier("readerPairPreview")
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, previewEdgePadding)

                // Main quick display options card (matching mockup #7: 字体、注音、对照原文、段落间距)
                LineCard {
                    Menu {
                        ForEach(ReaderFont.allCases) { font in
                            Button {
                                update { $0.font = font }
                            } label: {
                                if reader.font == font { Label(font.title, systemImage: "checkmark") }
                                else { Text(font.title) }
                            }
                        }
                    } label: {
                        LineRowLabel(title: "字体", value: reader.font.title, showDropdownArrow: true)
                    }
                    .buttonStyle(LineListRowButtonStyle())
                    .accessibilityIdentifier("readerFontPicker")

                    LineDivider()

                    LineToggleRow(
                        title: "注音",
                        isOn: Binding(get: { reader.showJapaneseFurigana }, set: { value in update { $0.showJapaneseFurigana = value } }),
                        identifier: "readerFuriganaToggle"
                    )

                    LineDivider()

                    LineToggleRow(
                        title: "默认对照原文",
                        isOn: Binding(get: { reader.showOriginal }, set: { value in update { $0.showOriginal = value } }),
                        identifier: "readerOriginalToggle"
                    )

                    LineDivider()

                    Menu {
                        ForEach(ReaderSpacing.allCases) { preset in
                            Button {
                                update { $0.spacing = preset; $0.customLineSpacing = nil; $0.customParagraphSpacing = nil }
                            } label: {
                                if reader.spacing == preset && reader.customLineSpacing == nil && reader.customParagraphSpacing == nil {
                                    Label(preset.title, systemImage: "checkmark")
                                } else {
                                    Text(preset.title)
                                }
                            }
                        }
                    } label: {
                        LineRowLabel(title: "段落间距", value: reader.customLineSpacing == nil && reader.customParagraphSpacing == nil ? reader.spacing.title : "自定义", showDropdownArrow: true)
                    }
                    .buttonStyle(LineListRowButtonStyle())
                }

                // Font size card (3.1 WakeSlider): translation page size (16...40) + reader/popup size (12...30)
                LineCard {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("翻译页字号")
                                    .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                                    .foregroundStyle(theme.lowerText)
                                Spacer()
                                Text(store.settings.translationTextSize.map { "\(Int($0.rounded())) pt" } ?? "自动")
                                    .scaledFont(size: 17, weight: .semibold, relativeTo: .callout, maxSize: 21)
                                    .monospacedDigit()
                                    .foregroundStyle(theme.lowerSecondary)
                                    .accessibilityIdentifier("translationTextSizeValue")
                            }

                            WakeSlider(
                                value: Binding(
                                    get: { translationSizeValue },
                                    set: { newValue in
                                        previewSource = .translation
                                        updateSettings { $0.translationTextSize = newValue.rounded() }
                                    }
                                ),
                                range: SplitLineMetrics.translationTextSizeRange,
                                step: 1,
                                autoValue: translationAutoDefault,
                                isAuto: store.settings.translationTextSize == nil,
                                onResetToAuto: {
                                    previewSource = .translation
                                    updateSettings { $0.translationTextSize = nil }
                                },
                                accessibilityLabelText: "翻译页字号",
                                accessibilityValueFormatter: { v, isAuto in
                                    isAuto ? "\(Int(v.rounded()))，自动" : "\(Int(v.rounded()))"
                                },
                                accessibilityID: "translationTextSizeSlider"
                            )
                        }

                        LineDivider(leadingInset: 0)

                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("阅读字号")
                                    .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                                    .foregroundStyle(theme.lowerText)
                                Spacer()
                                Text("\(Int(reader.fontSize)) pt")
                                    .scaledFont(size: 17, weight: .semibold, relativeTo: .callout, maxSize: 21)
                                    .monospacedDigit()
                                    .foregroundStyle(theme.lowerSecondary)
                                    .accessibilityIdentifier("readerFontSizeValue")
                            }

                            WakeSlider(
                                value: Binding(
                                    get: { reader.fontSize },
                                    set: { newValue in
                                        previewSource = .reader
                                        update { $0.customFontSize = newValue.rounded() }
                                    }
                                ),
                                range: ReaderPreferences.fontSizeRange,
                                step: 1,
                                autoValue: ReaderTextSize.regular.points,
                                isAuto: reader.customFontSize == nil && reader.textSize == .regular,
                                onResetToAuto: {
                                    previewSource = .reader
                                    update {
                                        $0.textSize = .regular
                                        $0.customFontSize = nil
                                    }
                                },
                                accessibilityLabelText: "阅读字号",
                                accessibilityValueFormatter: { v, _ in "\(Int(v.rounded())) 点" },
                                accessibilityID: "readerFontSizeSlider"
                            )

                            LineSegmentedControl(
                                options: ReaderTextSize.allCases.map(Optional.some) + [nil],
                                selection: sizePreset,
                                title: { $0?.title ?? "自定义" },
                                accessibilityID: "readerTextSizePicker"
                            )
                        }
                    }
                    .padding(18)
                }

                // Extra typography options
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "更多排版选项")
                    LineCard {
                        LineToggleRow(
                            title: "加重正文",
                            isOn: Binding(get: { reader.emphasized }, set: { value in update { $0.emphasized = value } }),
                            identifier: "readerEmphasisToggle"
                        )

                        LineDivider()

                        LineToggleRow(
                            title: "弹窗紧凑字号",
                            subtitle: "开启为 88%，仅作用于读屏弹窗",
                            isOn: Binding(get: { reader.cardCompactScale != false }, set: { enabled in update { $0.cardCompactScale = enabled } }),
                            identifier: "cardCompactScale"
                        )
                    }
                }

                // Spacing card
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "阅读间距")
                    LineCard {
                        VStack(alignment: .leading, spacing: 14) {
                            LineSegmentedControl(
                                options: ReaderSpacing.allCases.map(Optional.some) + [nil],
                                selection: spacingPreset,
                                title: { $0?.title ?? "自定义" },
                                accessibilityID: "readerSpacingPicker"
                            )

                            LineDivider(leadingInset: 0)

                            adjustment("行间距", value: reader.lineSpacing, range: ReaderPreferences.lineSpacingRange,
                                       id: "readerLineSpacing") { value in update { $0.customLineSpacing = value } }

                            LineDivider(leadingInset: 0)

                            adjustment("段落间距", value: reader.paragraphSpacing, range: ReaderPreferences.paragraphSpacingRange,
                                       id: "readerParagraphSpacing") { value in update { $0.customParagraphSpacing = value } }
                        }
                        .padding(18)
                    }
                    LineSectionFooter(text: "行间距是在字体默认行高之外增加的留白；段落间距控制相邻段落之间的距离。")
                }

                // Table preview card
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "表格预览")
                    LineCard {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Grid(alignment: .leading, horizontalSpacing: ReaderDesign.inset, verticalSpacing: reader.lineSpacing) {
                                GridRow { Text("商品"); Text("数量"); Text("金额") }.fontWeight(.semibold)
                                GridRow { Text("咖啡"); Text("2"); Text("960 円").gridColumnAlignment(.trailing) }
                                GridRow { Text("抹茶"); Text("1"); Text("620 円") }
                            }
                            .font(reader.displayFont(scale: textScale))
                            .monospacedDigit()
                            .fixedSize()
                            .padding(18)
                        }
                        .accessibilityIdentifier("readerTablePreview")
                    }
                }

                Button("恢复默认排版") {
                    previewSource = .reader
                    updateSettings {
                        $0.reader = ReaderPreferences()
                        $0.translationTextSize = nil
                    }
                    LineToastCenter.shared.show("已恢复默认排版", systemImage: "checkmark")
                }
                .buttonStyle(LinePrimaryButtonStyle(height: 54, cornerRadius: 18, fontSize: 18, variant: .secondary))
                .accessibilityIdentifier("resetReaderPreferences")
            }
            .padding(.horizontal, 16)
            .padding(.top, 0)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .onAppear {
            previewSource = store.settings.translationTextSize != nil ? .translation : .reader
        }
    }

    private var sizePreset: Binding<ReaderTextSize?> {
        Binding(get: { reader.customFontSize == nil ? reader.textSize : nil }, set: { value in
            previewSource = .reader
            update {
                if let value { $0.textSize = value; $0.customFontSize = nil }
                else { $0.customFontSize = $0.fontSize }
            }
        })
    }

    private var spacingPreset: Binding<ReaderSpacing?> {
        Binding(get: { reader.customLineSpacing == nil && reader.customParagraphSpacing == nil ? reader.spacing : nil }, set: { value in
            update {
                if let value { $0.spacing = value; $0.customLineSpacing = nil; $0.customParagraphSpacing = nil }
                else { $0.customLineSpacing = $0.lineSpacing; $0.customParagraphSpacing = $0.paragraphSpacing }
            }
        })
    }

    private func adjustment(_ title: String, value: Double, range: ClosedRange<Double>, id: String,
                            set: @escaping @MainActor @Sendable (Double) -> Void) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(title)
                    .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                    .foregroundStyle(theme.lowerText)
                Spacer()
                Text("\(Int(value)) pt")
                    .scaledFont(size: 17, weight: .semibold, relativeTo: .callout, maxSize: 21)
                    .monospacedDigit()
                    .foregroundStyle(theme.lowerSecondary)
                    .accessibilityIdentifier(id + "Value")
            }
            Slider(value: Binding(get: { value }, set: set), in: range, step: 1)
                .tint(theme.lowerAccent)
                .accessibilityLabel(title)
                .accessibilityValue("\(Int(value)) 点")
                .accessibilityIdentifier(id + "Slider")
        }
    }

    private func update(_ change: (inout ReaderPreferences) -> Void) {
        updateSettings { change(&$0.reader) }
    }

    private func updateSettings(_ change: (inout AppSettings) -> Void) {
        var settings = store.settings
        change(&settings)
        do { try store.save(settings, keys: [:]); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

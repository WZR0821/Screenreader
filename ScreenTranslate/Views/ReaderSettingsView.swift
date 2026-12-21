import SwiftUI

extension ReaderPreferences {
    func displayFont(scale: Double = 1, heading: Bool = false) -> Font {
        let design: Font.Design
        switch font { case .system: design = .default; case .serif: design = .serif; case .rounded: design = .rounded }
        return .system(size: (fontSize + (heading ? 3 : 0)) * scale,
                       weight: heading ? .semibold : (emphasized ? .medium : .regular), design: design)
    }
}

struct ReaderSettingsView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var store: SettingsStore
    @State private var error: String?
    @ScaledMetric(relativeTo: .body) private var textScale = 1.0
    private var reader: ReaderPreferences { store.settings.reader }

    var body: some View {
        Form {
            if let error { Section { ErrorBanner(message: error) } }
            Section {
                adjustment("字号", value: reader.fontSize, range: ReaderPreferences.fontSizeRange,
                           id: "readerFontSize") { value in update { $0.customFontSize = value } }
                if typeSize.isAccessibilitySize {
                    sizePicker.pickerStyle(.menu)
                } else {
                    sizePicker.pickerStyle(.segmented)
                }
            } header: { Text("阅读字号").sectionTitle() }
            Section {
                Toggle("弹窗紧凑字号", isOn: Binding(get: { reader.cardCompactScale != false },
                    set: { enabled in update { $0.cardCompactScale = enabled } }))
                    .accessibilityIdentifier("cardCompactScale")
            } footer: {
                Text("开启为 95%，关闭为 100%。仅作用于读屏弹窗，不改变全文阅读字号。")
            }
            Section {
                ScrollView {
                    VStack(alignment: .leading, spacing: reader.paragraphSpacing) {
                        Text("让译文读起来更舒服").font(reader.displayFont(scale: textScale, heading: true))
                        Text("保留原文的段落与重点。字号、行距和段距，可以按你的阅读习惯分别调整。")
                        Divider()
                        VStack(alignment: .leading, spacing: ReaderDesign.gap) {
                            Text("双语对照").font(ReaderDesign.caption).foregroundStyle(.secondary)
                            Text("Please keep your ticket.").font(reader.displayFont(scale: textScale * 0.82)).foregroundStyle(.secondary)
                            Text("请保留车票。")
                        }.accessibilityIdentifier("readerPairPreview")
                        ScrollView(.horizontal) {
                            Grid(alignment: .leading, horizontalSpacing: ReaderDesign.inset, verticalSpacing: reader.lineSpacing) {
                                GridRow { Text("商品"); Text("数量"); Text("金额") }.fontWeight(.semibold)
                                GridRow { Text("咖啡"); Text("2"); Text("960 円").gridColumnAlignment(.trailing) }
                                GridRow { Text("抹茶"); Text("1"); Text("620 円") }
                            }.monospacedDigit().fixedSize()
                        }.accessibilityIdentifier("readerTablePreview")
                    }
                    .font(reader.displayFont(scale: textScale)).lineSpacing(reader.lineSpacing * textScale)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                }
                // A growing preview must not move a slider out from under the finger.
                .frame(height: 190 * min(textScale, 1.5))
                .accessibilityIdentifier("readerPreview")
            } header: { Text("实时预览 · 单语、对照与表格").sectionTitle() } footer: {
                Text("上下滚动查看全文字号下的样例，宽表可横滑。更改即保存，弹窗缩放不影响这里。")
            }
            Section {
                Toggle("日语假名注音", isOn: Binding(get: { reader.showJapaneseFurigana }, set: { value in update { $0.showJapaneseFurigana = value } }))
                    .accessibilityIdentifier("readerFuriganaToggle")
                ScrollView {
                    JapaneseTranslationText(text: "日本語の文章を読む。", target: "日语", reader: reader, textScale: textScale)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("readerFuriganaPreview")
                }.frame(height: 64 * min(textScale, 1.5))
            } header: { Text("日语注音").sectionTitle() }
              footer: { Text("在日语译文的汉字上方显示小号平假名，可在翻译页随时切换。读音由本机生成，多音字和姓名请结合语境核对。") }
            Section {
                Picker("字体", selection: Binding(get: { reader.font }, set: { value in update { $0.font = value } })) {
                    ForEach(ReaderFont.allCases) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("readerFontPicker")
                Toggle("加重正文", isOn: Binding(get: { reader.emphasized }, set: { value in update { $0.emphasized = value } }))
                    .accessibilityIdentifier("readerEmphasisToggle")
            } header: { Text("字体").sectionTitle() }
            Section {
                Picker("间距预设", selection: spacingPreset) {
                    ForEach(ReaderSpacing.allCases) { Text($0.title).tag(Optional($0)) }
                    Text("自定义").tag(nil as ReaderSpacing?)
                }.modifier(AdaptivePickerStyle()).accessibilityIdentifier("readerSpacingPicker")
                adjustment("行间距", value: reader.lineSpacing, range: ReaderPreferences.lineSpacingRange,
                           id: "readerLineSpacing") { value in update { $0.customLineSpacing = value } }
                adjustment("段落间距", value: reader.paragraphSpacing, range: ReaderPreferences.paragraphSpacingRange,
                           id: "readerParagraphSpacing") { value in update { $0.customParagraphSpacing = value } }
            } header: { Text("阅读间距").sectionTitle() } footer: {
                Text("行间距是在字体默认行高之外增加的留白；段落间距控制相邻段落之间的距离。字体会按语言自动回退到支持的字形。")
            }
            Section {
                Toggle("默认对照原文", isOn: Binding(get: { reader.showOriginal }, set: { value in update { $0.showOriginal = value } }))
                    .accessibilityIdentifier("readerOriginalToggle")
                Button("恢复默认排版") { update { $0 = ReaderPreferences() } }
                    .accessibilityIdentifier("resetReaderPreferences")
            } header: { Text("原文与恢复").sectionTitle() } footer: {
                Text("开启后，读屏弹窗、读屏文字、全文窗口和 App 译文页都会在译文上方显示对应原文。点“对照原文”或译文页的“原文”可临时切换，只影响本次结果。")
            }
        }
        .settingsList()
        .navigationTitle("译文显示").navigationBarTitleDisplayMode(.inline)
    }

    private var sizePicker: some View {
        Picker("字号预设", selection: sizePreset) {
            ForEach(ReaderTextSize.allCases) { Text($0.title).tag(Optional($0)) }
            Text("自定义").tag(nil as ReaderTextSize?)
        }.accessibilityIdentifier("readerTextSizePicker")
    }

    private var sizePreset: Binding<ReaderTextSize?> {
        Binding(get: { reader.customFontSize == nil ? reader.textSize : nil }, set: { value in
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
        VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value)) pt").monospacedDigit().foregroundStyle(.secondary).accessibilityIdentifier(id + "Value")
            }
            Slider(value: Binding(get: { value }, set: set), in: range, step: 1)
                .accessibilityLabel(title).accessibilityValue("\(Int(value)) 点")
                .accessibilityIdentifier(id + "Slider")
        }.padding(.vertical, 4)
    }

    private func update(_ change: (inout ReaderPreferences) -> Void) {
        var settings = store.settings
        change(&settings.reader)
        do { try store.save(settings, keys: [:]); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

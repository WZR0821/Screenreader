import SwiftUI

// MARK: - 词典字号 (2.4.0, Docs/SPEC_2.4.0.md section 2)

private struct DictionarySystemTypeSizeKey: EnvironmentKey {
    static let defaultValue: DynamicTypeSize? = nil
}

extension EnvironmentValues {
    /// The system's text size, kept where the dictionary's own size is set, so
    /// that a page inside a page does not move it twice.
    var dictionarySystemTypeSize: DynamicTypeSize? {
        get { self[DictionarySystemTypeSizeKey.self] }
        set { self[DictionarySystemTypeSizeKey.self] = newValue }
    }
}

/// The dictionary's text at the user's step above the system size. Every
/// semantic font and `@ScaledMetric` inside follows; the bars around do not.
struct DictionaryTextSizing: ViewModifier {
    @Environment(\.dynamicTypeSize) private var current
    @Environment(\.dictionarySystemTypeSize) private var base
    @Environment(\.appTheme) private var theme

    func body(content: Content) -> some View {
        let system = base ?? current
        content
            .dynamicTypeSize(Self.size(system: system, step: theme.settings.dictionaryTextStep))
            .environment(\.dictionarySystemTypeSize, system)
    }

    static func size(system: DynamicTypeSize, step: Int) -> DynamicTypeSize {
        let sizes = DynamicTypeSize.allCases
        let index = sizes.firstIndex(of: system) ?? DictionaryTextStep.systemDefault
        let shifted = DictionaryTextStep.size(system: index, step: step)
        return sizes.indices.contains(shifted) ? sizes[shifted] : system
    }
}

extension View {
    /// The dictionary's own text size (设置 › 外观与阅读 › 词典字号, or the
    /// 字号 button on the dictionary's pages).
    func dictionaryTextSize() -> some View { modifier(DictionaryTextSizing()) }
}

/// The 字号 button in the navigation bar of the dictionary's pages: a small
/// bubble with the size control under it.
struct DictionaryTextSizeButton: View {
    @Environment(\.appTheme) private var theme
    var onDarkSurface: Bool = false
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Image(systemName: "textformat.size")
        }
        .buttonStyle(
            LineCircleButtonStyle(onDarkSurface: onDarkSurface, diameter: onDarkSurface ? 48 : 44, iconSize: onDarkSurface ? 20 : 18)
        )
        .accessibilityLabel("词典字号")
        .accessibilityValue(DictionaryTextStep.title(theme.settings.dictionaryTextStep))
        .accessibilityIdentifier("dictionaryTextSize")
        .popover(isPresented: $showing) {
            DictionaryTextSizeControl()
                .padding(.horizontal, 18).padding(.vertical, 14)
                .frame(width: 320)
                .presentationCompactAdaptation(.popover)
                .environment(\.appTheme, theme)
                .tint(theme.accent)
        }
    }
}

/// A small A to step down, the six sizes on a slider, a large A to step up,
/// and the size's name. Each change applies at once and is saved.
struct DictionaryTextSizeControl: View {
    @ObservedObject var store = SettingsStore.shared
    @Environment(\.appTheme) private var theme

    private var step: Int { store.settings.dictionaryTextStep }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                stepButton("缩小词典文字", id: "dictionaryTextSmaller", to: step - 1) {
                    Text(verbatim: "A").font(.system(size: 14, weight: .medium))
                }
                .disabled(step <= DictionaryTextStep.range.lowerBound)

                WakeSlider(
                    value: Binding(
                        get: { Double(step) },
                        set: { set(Int($0.rounded())) }
                    ),
                    range: Double(DictionaryTextStep.range.lowerBound)...Double(DictionaryTextStep.range.upperBound),
                    step: 1,
                    barCount: 25,
                    autoValue: Double(DictionaryTextStep.standard),
                    isAuto: step == DictionaryTextStep.standard,
                    onResetToAuto: { set(DictionaryTextStep.standard) },
                    showLeadingAccessory: false,
                    showTrailingReadout: false,
                    accessibilityLabelText: "词典字号",
                    accessibilityValueFormatter: { v, _ in DictionaryTextStep.title(Int(v.rounded())) },
                    accessibilityID: "dictionaryTextSlider"
                )

                stepButton("放大词典文字", id: "dictionaryTextLarger", to: step + 1) {
                    Text(verbatim: "A").font(.system(size: 22, weight: .medium))
                }
                .disabled(step >= DictionaryTextStep.range.upperBound)
            }
            Text(DictionaryTextStep.title(step) + (step == DictionaryTextStep.standard ? "（跟随系统）" : ""))
                .font(.footnote).foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .motion(Motion.quick, value: step)
                .accessibilityIdentifier("dictionaryTextStepTitle")
        }
        // The control keeps its own size whatever the dictionary's is.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func stepButton<Label: View>(_ title: String, id: String, to value: Int,
                                         @ViewBuilder label: () -> Label) -> some View {
        Button { set(value) } label: {
            label().frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .foregroundStyle(theme.accent)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private func set(_ value: Int) {
        let value = DictionaryTextStep.clamped(value)
        guard value != step else { return }
        withAnimation(Motion.animation(.snappy(duration: 0.3))) {
            try? store.change { $0.dictionaryTextStep = value }
        }
    }
}

/// 设置 › 外观与阅读 › 词典字号: SplitCollapsiblePage + live dictionary sample + size slider.
struct DictionaryTextSizeSettingsView: View {
    @Environment(\.appTheme) private var theme

    var body: some View {
        SplitCollapsiblePage(
            title: "词典字号",
            subtitle: DictionaryTextStep.title(theme.settings.dictionaryTextStep),
            preset: .standard,
            backIdentifier: "dictionaryTextSizeBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "字号调节")
                    LineCard {
                        DictionaryTextSizeControl()
                            .padding(18)
                    }
                    LineSectionFooter(text: "只改变词典里的文字：词条、释义、AI 讲解和收藏一起变大或变小。“标准”跟随系统的文字大小。")
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "预览")
                    LineCard {
                        sample
                            .padding(18)
                            .dictionaryTextSize()
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("dictionaryTextPreview")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
    }

    private var sample: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: "読む")
                    .font(.title.bold())
                    .foregroundStyle(theme.lowerText)
                Text(verbatim: "よむ")
                    .font(.title3)
                    .foregroundStyle(theme.lowerSecondary)
            }
            Text("动词")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.lowerAccent)
            Text("读；阅读；看（书、报等）。")
                .font(.body)
                .foregroundStyle(theme.lowerText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .motion(Motion.standard, value: theme.settings.dictionaryTextStep)
    }
}

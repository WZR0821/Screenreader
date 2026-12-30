import SwiftUI

private struct LanguageRowMidYKey: PreferenceKey {
    struct Entry: Equatable {
        let side: Int // 0 = source, 1 = target
        let language: TargetLanguage
        let midY: CGFloat
    }
    static let defaultValue: [Entry] = []
    static func reduce(value: inout [Entry], nextValue: () -> [Entry]) {
        value.append(contentsOf: nextValue())
    }
}

/// Bottom sheet for selecting source and target languages at once (02翻译页-选语言.png).
/// Adapts cleanly to maximum Accessibility Dynamic Type sizes without clipping or overlap (fix #13).
struct LanguagePickerSheet: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore

    let detectedSource: TargetLanguage?
    let hasInputText: Bool
    let onCommit: (_ source: SourceLanguage, _ target: TargetLanguage) -> Void
    let onManageLanguages: () -> Void

    @State private var isAuto: Bool
    @State private var selectedSource: TargetLanguage
    @State private var selectedTarget: TargetLanguage
    @State private var measuredCenters: [String: CGFloat] = [:]
    @State private var sourceCurveY: CGFloat = 60
    @State private var targetCurveY: CGFloat = 60

    init(
        store: SettingsStore,
        detectedSource: TargetLanguage?,
        actionLanguages: ActionLanguages? = nil,
        hasInputText: Bool,
        onCommit: @escaping (SourceLanguage, TargetLanguage) -> Void,
        onManageLanguages: @escaping () -> Void
    ) {
        self.store = store
        self.detectedSource = detectedSource
        self.hasInputText = hasInputText
        self.onCommit = onCommit
        self.onManageLanguages = onManageLanguages

        let settings = actionLanguages?.applying(to: store.settings) ?? store.settings
        let enabled = settings.enabledLanguages
        let autoOn = settings.source == .automatic
        let initialTarget = enabled.contains(settings.target) ? settings.target : (enabled.first ?? .simplifiedChinese)
        let fallbackSource: TargetLanguage = detectedSource.flatMap { enabled.contains($0) ? $0 : nil }
            ?? enabled.first(where: { $0 != initialTarget })
            ?? initialTarget
        let initialSource: TargetLanguage = settings.source.targetLanguage.flatMap { enabled.contains($0) ? $0 : nil } ?? fallbackSource

        _isAuto = State(initialValue: autoOn)
        _selectedSource = State(initialValue: initialSource)
        _selectedTarget = State(initialValue: initialTarget)
    }

    private var languages: [TargetLanguage] {
        store.settings.enabledLanguages.isEmpty ? TargetLanguage.defaultEnabled : store.settings.enabledLanguages
    }

    private var connectorWidth: CGFloat {
        typeSize.isAccessibilitySize ? 34 : 62
    }

    private var autoSubtitle: String {
        if isAuto {
            if hasInputText, let detectedSource {
                return "认出来是\(detectedSource.title)"
            }
            return "粘贴或拍照后自动认"
        }
        return "关着，按左边选的来"
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                autoDetectCard
                    .padding(.top, 22)
                    .padding(.horizontal, 18)

                ZStack(alignment: .topLeading) {
                    HStack(alignment: .top, spacing: 0) {
                        // Left column: 原文
                        VStack(alignment: .leading, spacing: 7) {
                            Text("原文")
                                .scaledFont(size: 14, weight: .medium, relativeTo: .subheadline, maxSize: 22)
                                .foregroundStyle(theme.lowerSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 4)
                                .padding(.top, 10)
                                .padding(.bottom, 2)
                                .accessibilityIdentifier("pickerSourceHeader")
                                .reportLayoutFrame("pickerSourceHeader")

                            ForEach(languages) { lang in
                                let selected = lang == selectedSource
                                Button {
                                    selectSource(lang)
                                } label: {
                                    languageTile(lang, isSourceSelected: selected, isTargetSelected: false)
                                }
                                .buttonStyle(PressableStyle(scale: 0.98))
                                .background {
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: LanguageRowMidYKey.self,
                                            value: [.init(side: 0, language: lang, midY: geo.frame(in: .named("pickerColumns")).midY)]
                                        )
                                    }
                                }
                                .accessibilityIdentifier("pickerSource-\(lang.languageCode)")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        .frame(maxWidth: .infinity)

                        Color.clear
                            .frame(width: connectorWidth)

                        // Right column: 译成
                        VStack(alignment: .leading, spacing: 7) {
                            Text("译成")
                                .scaledFont(size: 14, weight: .medium, relativeTo: .subheadline, maxSize: 22)
                                .foregroundStyle(theme.lowerSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 4)
                                .padding(.top, 10)
                                .padding(.bottom, 2)
                                .accessibilityIdentifier("pickerTargetHeader")
                                .reportLayoutFrame("pickerTargetHeader")

                            ForEach(languages) { lang in
                                let selected = lang == selectedTarget
                                Button {
                                    selectTarget(lang)
                                } label: {
                                    languageTile(lang, isSourceSelected: false, isTargetSelected: selected)
                                }
                                .buttonStyle(PressableStyle(scale: 0.98))
                                .background {
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: LanguageRowMidYKey.self,
                                            value: [.init(side: 1, language: lang, midY: geo.frame(in: .named("pickerColumns")).midY)]
                                        )
                                    }
                                }
                                .accessibilityIdentifier("pickerTarget-\(lang.languageCode)")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    // Center Bezier curve aligned precisely with measured button centers.
                    GeometryReader { geo in
                        let colWidth = (geo.size.width - connectorWidth) / 2
                        LanguageConnectorCurve(fromY: sourceCurveY, toY: targetCurveY)
                            .stroke(theme.scanLine, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .frame(width: connectorWidth, height: geo.size.height)
                            .offset(x: colWidth)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .coordinateSpace(name: "pickerColumns")
                .onPreferenceChange(LanguageRowMidYKey.self) { entries in
                    var map = measuredCenters
                    for entry in entries {
                        map["\(entry.side)-\(entry.language.rawValue)"] = entry.midY
                    }
                    measuredCenters = map
                    syncCurve(animated: false)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 10)

                Button {
                    dismiss()
                    onManageLanguages()
                } label: {
                    Text("管理语言")
                        .scaledFont(size: 16, weight: .medium, relativeTo: .body, maxSize: 26)
                        .foregroundStyle(theme.lowerAccent)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .accessibilityIdentifier("manageLanguagesButton")
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
            }
        }
        .background(theme.lowerBackground.ignoresSafeArea())
        .onDisappear {
            let finalSource: SourceLanguage = isAuto ? .automatic : SourceLanguage.from(selectedSource)
            onCommit(finalSource, selectedTarget)
        }
    }

    private var autoDetectCard: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("自动识别原文")
                    .scaledFont(size: 17, weight: .semibold, relativeTo: .body, maxSize: 28)
                    .foregroundStyle(theme.lowerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("autoDetectTitle")
                    .reportLayoutFrame("autoDetectTitle")
                Text(autoSubtitle)
                    .scaledFont(size: 13, weight: .regular, relativeTo: .footnote, maxSize: 22)
                    .foregroundStyle(theme.lowerSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("自动识别原文", isOn: Binding(
                get: { isAuto },
                set: { enabled in
                    isAuto = enabled
                    if enabled, let detectedSource, languages.contains(detectedSource) {
                        if selectedTarget == detectedSource {
                            selectedTarget = selectedSource
                        }
                        selectedSource = detectedSource
                        syncCurve(animated: true)
                    }
                }
            ))
            .labelsHidden()
            .fixedSize()
            .tint(theme.upperBackground)
            .accessibilityIdentifier("autoDetectSourceToggle")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 58)
        .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func languageTile(_ lang: TargetLanguage, isSourceSelected: Bool, isTargetSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(lang.title)
                .scaledFont(size: 17, weight: .semibold, relativeTo: .body, maxSize: 28)
                .foregroundStyle(isSourceSelected ? theme.upperText : theme.lowerText)
                .fixedSize(horizontal: false, vertical: true)
            Text(lang.rawValue)
                .scaledFont(size: 13, weight: .regular, relativeTo: .footnote, maxSize: 22)
                .foregroundStyle(isSourceSelected ? theme.upperSecondary : theme.lowerSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            isSourceSelected ? theme.upperBackground : theme.lowerCard,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            if isTargetSelected {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(theme.scanLine, lineWidth: 2)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isSourceSelected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isTargetSelected)
    }

    private func selectSource(_ lang: TargetLanguage) {
        if lang == selectedTarget {
            selectedTarget = selectedSource
        }
        selectedSource = lang
        isAuto = false
        syncCurve(animated: true)
    }

    private func selectTarget(_ lang: TargetLanguage) {
        if lang == selectedSource {
            selectedSource = selectedTarget
            isAuto = false
        }
        selectedTarget = lang
        syncCurve(animated: true)
    }

    private func syncCurve(animated: Bool) {
        let fallbackSrc = CGFloat(languages.firstIndex(of: selectedSource) ?? 0) * 65 + 60
        let fallbackDst = CGFloat(languages.firstIndex(of: selectedTarget) ?? 0) * 65 + 60
        let nextSource = measuredCenters["0-\(selectedSource.rawValue)"] ?? fallbackSrc
        let nextTarget = measuredCenters["1-\(selectedTarget.rawValue)"] ?? fallbackDst
        if animated && !reduceMotion {
            withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.26)) {
                sourceCurveY = nextSource
                targetCurveY = nextTarget
            }
        } else {
            sourceCurveY = nextSource
            targetCurveY = nextTarget
        }
    }
}

private struct LanguageConnectorCurve: Shape {
    var fromY: CGFloat
    var toY: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(fromY, toY) }
        set {
            fromY = newValue.first
            toY = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let startX: CGFloat = 4
        let endX = max(startX + 4, rect.width - 4)
        path.move(to: CGPoint(x: startX, y: fromY))
        path.addCurve(
            to: CGPoint(x: endX, y: toY),
            control1: CGPoint(x: rect.width * 0.55, y: fromY),
            control2: CGPoint(x: rect.width * 0.45, y: toY)
        )
        return path
    }
}

extension SourceLanguage {
    static func from(_ target: TargetLanguage) -> SourceLanguage {
        SourceLanguage.allCases.first { $0.targetLanguage == target } ?? .automatic
    }
}

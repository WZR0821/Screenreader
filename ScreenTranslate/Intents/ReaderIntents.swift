import AppIntents
import SwiftUI
import UIKit

/// An explicit foreground action for older Shortcuts and for Apple's language packs.
struct OpenReaderLanguageIntent: AppIntent {
    static let title: LocalizedStringResource = "选语言并重译"
    static let description = IntentDescription("打开最近的读屏全文结果，只为这次改原文和译文语言。请在五分钟内使用。")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        guard let last = ReaderSession.latest, let session = ReaderSession.find(last.id.uuidString) else {
            throw ReaderRetranslation.Notice(message: "没有可用的结果，请重新读屏。")
        }
        AppRouter.shared.openReader(session)
        return .result()
    }
}

@available(iOS 26.0, *)
struct ReaderChoiceIntent: AppIntent {
    static let title: LocalizedStringResource = "调整本次翻译语言"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "会话") var token: String
    @Parameter(title: "选择") var command: String
    init() {}
    init(_ token: String, _ command: String) { self.token = token; self.command = command }

    @MainActor func perform() async throws -> some IntentResult {
        if let session = ReaderSession.find(token), ((command == "apply" && session.changed) || (command == "retry" && session.canRetry)), session.problem == nil {
            await session.select(command, refresh: { ReaderSnippetIntent.reload() })
            return .result()
        }
        if let session = ReaderSession.find(token) { await session.select(command) }
        ReaderSnippetIntent.reload()
        return .result()
    }
}

@available(iOS 26.0, *)
struct ReaderSnippetIntent: SnippetIntent {
    static let title: LocalizedStringResource = "读屏语言选择"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "会话") var token: String
    init() {}
    init(_ token: String) { self.token = token }

    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
        let session = ReaderSession.find(token)
        let picture = await session?.cardPicture()
        return .result(view: ReaderSnippet(session: ReaderSession.find(token), picture: picture))
    }
}

/// The system scrolls the full height of the snippet and refreshes it after each intent.
@available(iOS 26.0, *)
struct ReaderSnippet: View {
    let token: String
    let source: String
    let target: String
    let reading: CardReadingLayout?
    let reader: ReaderPreferences
    let note: String?
    let warning: String?
    let timing: String?
    let picture: UIImage?
    let supportsImage: Bool
    let comparingPicture: Bool
    let japanese: Bool
    let accent: ThemeRGB
    let appearance: AppAppearance
    @Environment(\.colorScheme) private var systemScheme
    let page: ReaderSession.Page
    let enabled: [TargetLanguage]
    let message: String?
    let changed: Bool
    let busy: Bool
    let canApply: Bool
    let isIncomplete: Bool
    let retryTitle: String?
    let original: Bool?

    @MainActor init(session: ReaderSession?, picture: UIImage? = nil) {
        self.picture = picture
        isIncomplete = session?.result.incomplete == true
        retryTitle = session?.canRetry == true ? session?.result.recoveryTitle : nil
        supportsImage = session?.supportsImage == true
        comparingPicture = session?.presentation == .sourceImage
        japanese = JapaneseFurigana.isJapanese(target: session?.result.target ?? "")
        accent = session?.accent ?? AccentTheme.blue.color
        appearance = session?.appearance ?? .system
        timing = session?.page == .more ? session?.timing : nil
        warning = session?.result.cardNotices.inline
        lowConfidence = session?.result.cardNotices.more
        engine = session?.result.readerEngine ?? "未记录"
        feedback = session?.copyFeedback
        selectedSource = session?.pair.source ?? .automatic
        selectedTarget = session?.pair.target
        canCopySource = session?.result.readerCopy(original: true) != nil
        canCopyTranslation = session?.result.readerCopy(original: false) != nil
        token = session?.id.uuidString ?? ""
        if let session {
            let manual = session.pair.source.targetLanguage
            let detected = session.result.sourceChoice?.targetLanguage == nil ? session.result.detectedSource : nil
            let mixed = manual == nil && session.result.sourceLanguages == "日语、英语"
            source = mixed ? "原（日英）" : "原（" + ((manual ?? detected)?.cardAbbreviation ?? "自动") + "）"
            sourceLabel = mixed ? "原文语言，自动识别为日语和英语" : "原文语言，" + (manual.map { "手动指定为" + $0.cardTitle }
                ?? detected.map { "自动识别为" + $0.cardTitle } ?? "自动识别，尚未确定")
            target = "译（" + session.pair.target.cardAbbreviation + "）"
            targetLabel = "译文语言，" + session.pair.target.cardTitle
            let result = session.result
            reader = session.reader
            reading = CardReadingLayout(result)
            original = reading?.canCompare == true ? session.originalVisible : nil
            note = result.cardNotices.note
            page = session.page
            let current = [manual, session.pair.target].compactMap { $0 }
            enabled = TargetLanguage.allCases.filter { session.enabled.contains($0) || current.contains($0) }
            changed = session.changed
            busy = session.busy
            canApply = session.problem == nil
            message = session.message ?? (changed ? session.problem ?? session.pair.hint(session.result, hasImage: session.image != nil) : nil)
        } else {
            source = ""; target = ""; sourceLabel = ""; targetLabel = ""; original = nil; reading = nil; reader = .init(); note = nil
            page = .result; enabled = []; changed = false; busy = false; canApply = false; message = nil
        }
    }

    private var scheme: ColorScheme {
        switch appearance { case .light: return .light; case .dark: return .dark; case .system: return systemScheme }
    }
    private static func paper(_ scheme: ColorScheme) -> ThemeRGB { .hex(scheme == .dark ? 0x1C1C1E : 0xFFFFFF) }
    private var paper: ThemeRGB { Self.paper(scheme) }
    private var ink: Color { Color(uiColor: UIColor(rgb: accent.accessible(on: paper))) }
    /// The four buttons lie on the system's popup, light or dark as the
    /// system is, whatever this app is set to.
    private var toolPaper: Color { Color(uiColor: UIColor(rgb: Self.paper(systemScheme))) }
    private var toolInk: Color { Color(uiColor: UIColor(rgb: accent.accessible(on: Self.paper(systemScheme)))) }

    @Environment(\.dynamicTypeSize) private var typeSize
    let sourceLabel: String
    let targetLabel: String
    let selectedSource: SourceLanguage
    let selectedTarget: TargetLanguage?
    let engine: String
    let lowConfidence: String?
    let feedback: ReaderSession.CopyFeedback?
    let canCopySource: Bool
    let canCopyTranslation: Bool

    /// C4 / #4: Hard upper width cap derived from the device's portrait width (`nativeBounds / nativeScale - 32`)
    /// so cold-boot system snippet layouts that momentarily propose 2x screen width never blow up and clip the card.
    static var maxSnippetWidth: CGFloat {
        let native = UIScreen.main.nativeBounds
        let scale = max(1, UIScreen.main.nativeScale)
        let portraitPoints = min(native.width, native.height) / scale
        return max(280, floor(portraitPoints - 32))
    }

    var maxWidthOverride: CGFloat? = nil

    private var resolvedMaxWidth: CGFloat {
        maxWidthOverride ?? Self.maxSnippetWidth
    }

    var body: some View {
        // The buttons lie on the system's own glass, what is read on an opaque card.
        let cap = resolvedMaxWidth
        SnippetWidthCapLayout(maxWidth: cap) {
            VStack(alignment: .leading, spacing: 8) {
                if let reading {
                    toolbar.environment(\.colorScheme, systemScheme)
                    card(reading, maxWidth: cap)
                } else { Text("本次结果已过期，请重新翻译。").padding(8) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Color(uiColor: UIColor(rgb: .hex(scheme == .dark ? 0xF2F2F7 : 0x1C1C1E))))
        .tint(ink).buttonStyle(.plain).environment(\.colorScheme, scheme)
    }

    private func card(_ reading: CardReadingLayout, maxWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
                if busy {
                    let theme = AppTheme()
                    let srcLang = TargetLanguage.allCases.first { $0.title == source }
                    let words = StageWordsCatalog.pair(for: .translating, sourceLanguage: srcLang)
                    VStack(alignment: .leading, spacing: 10) {
                        StaticPopupStageWords(
                            upperText: words.upper,
                            lowerText: words.lower,
                            activeStageIndex: 1,
                            lineColor: theme.scanLine,
                            textColor: Color(uiColor: UIColor(rgb: .hex(scheme == .dark ? 0xF2F2F7 : 0x1C1C1E))),
                            secondaryColor: .secondary
                        )
                        choice("停止重译", "stop")
                    }
                    .padding(.vertical, 4)
                } else {
                    if page == .source || page == .target { languages }
                    if page == .more { more }
                    if changed && page == .result {
                        HStack {
                            choice("重新翻译", "apply").disabled(!canApply)
                            choice("取消", "reset")
                        }
                    }
                    if let retryTitle, page == .result {
                        choice(retryTitle, "retry")
                            .padding(.vertical, 6).frame(maxWidth: .infinity)
                            .background(ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if original == nil && !isIncomplete {
                    Text(canCopySource ? "原文与译文相同，无需对照。" : "没有可用的原文，无法对照。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let note { Text(verbatim: note).font(.footnote).foregroundStyle(.secondary) }
                if let warning {
                    Text(verbatim: warning).font(.footnote).fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(ink.opacity(0.06)).overlay(alignment: .leading) { Rectangle().fill(ink).frame(width: 3) }
                }
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 1120)
                        .accessibilityLabel(comparingPicture ? "原始截图" : "原图直译预览")
                    Text("点「查看详情」可缩放、核对译文。").font(.caption).foregroundStyle(.secondary)
                } else {
                    ReaderCardBody(layout: reading, reader: reader, paired: original == true, japanese: japanese,
                                   expanded: page != .result, hasNotices: warning != nil || message != nil || note != nil,
                                   accent: ink, maxCardWidth: max(240, maxWidth - 24))
                }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: UIColor(rgb: paper)), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder private var toolbar: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 2) { languageButtons; displayButtons }
        } else {
            // 3.0.0 (52): four equal buttons from edge to edge.
            HStack(spacing: 6) { languageButtons; displayButtons }
        }
    }

    @ViewBuilder private var languageButtons: some View {
        tool(source, "source", label: sourceLabel, expanded: page == .source)
        tool(target, "target", label: targetLabel, expanded: page == .target)
    }

    @ViewBuilder private var displayButtons: some View {
        tool("对照", "flip", label: "对照", active: original == true)
            .disabled(original == nil || changed || page == .source || page == .target)
        tool("更多", "more", label: "更多", expanded: page == .more)
            .disabled(changed)
    }

    private func tool(_ title: String, _ command: String, label: String, expanded: Bool? = nil, active: Bool = false) -> some View {
        let accessible = typeSize.isAccessibilitySize
        let highlighted = active || expanded == true
        return Button(intent: ReaderChoiceIntent(token, command)) {
            HStack(spacing: 2) {
                Text(verbatim: title).font(accessible ? .body.weight(.medium) : .system(size: 16, weight: .medium))
                    .lineLimit(accessible ? nil : 1).minimumScaleFactor(accessible ? 1 : 0.72)
                    .fixedSize(horizontal: false, vertical: true)
                if let expanded {
                    Path { path in
                        path.move(to: .init(x: 0, y: 0))
                        path.addLine(to: .init(x: 4.5, y: 4.5))
                        path.addLine(to: .init(x: 9, y: 0))
                    }.stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 9, height: 5).rotationEffect(.degrees(expanded ? 180 : 0))
                }
            }
            .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(active ? toolPaper : toolInk)
            .modifier(ToolSurface(ink: toolInk, paper: toolPaper, active: active, highlighted: highlighted))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(expanded.map { $0 ? "已展开" : "已收起" } ?? (active ? "已开启" : "已关闭"))
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(busy)
    }

    private var languages: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 150 : 82))], spacing: 3) {
            if page == .source { choice("自动识别", "auto", selected: selectedSource == .automatic) }
            ForEach(enabled) { language in
                let selected = page == .source ? selectedSource.targetLanguage == language : selectedTarget == language
                choice(language.cardTitle, (page == .source ? "s-" : "t-") + language.languageCode, selected: selected)
            }
        }
    }

    private var more: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text("本次翻译").foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(verbatim: engine).fontWeight(.medium).multilineTextAlignment(.trailing)
            }.font(.footnote).fixedSize(horizontal: false, vertical: true)
            // 3.0.0 (52): at most five actions in one row, so the translation
            // below stays in view while the panel is open.
            if typeSize.isAccessibilitySize {
                VStack(spacing: 6) { actions }
            } else {
                HStack(alignment: .top, spacing: 6) { actions }
            }
            if let notice = feedback?.notice { Text(notice).font(.caption) }
            if let timing { Text(verbatim: timing).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            if let lowConfidence {
                Text(verbatim: lowConfidence).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8).background(ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var actions: some View {
        copyButton("复制原文", "copy-original", image: "doc.on.doc").disabled(!canCopySource)
        copyButton("复制译文", "copy-translated", image: "doc.on.doc.fill").disabled(!canCopyTranslation)
        if japanese {
            action(reader.showJapaneseFurigana ? "收起注音" : "日语注音", "ruby", image: "textformat.superscript")
        }
        if supportsImage {
            if picture == nil || comparingPicture { action("原图直译", "picture", image: "text.below.photo") }
            if !comparingPicture { action("原图对照", "compare-picture", image: "photo") }
            if picture != nil { action("返回阅读", "read", image: "text.alignleft") }
        }
    }

    private func copyButton(_ title: String, _ command: String, image: String) -> some View {
        guard feedback?.command == command else { return action(title, command, image: image) }
        let copied = feedback?.succeeded == true
        return action(copied ? "已复制" : "复制失败", command, image: copied ? "checkmark" : "exclamationmark.triangle")
    }

    private func action(_ title: String, _ command: String, image: String) -> some View {
        let accessible = typeSize.isAccessibilitySize
        let layout = accessible ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 3))
        return Button(intent: ReaderChoiceIntent(token, command)) {
            layout {
                Image(systemName: image).font(accessible ? .body : .system(size: 15)).frame(height: accessible ? nil : 18)
                    .accessibilityHidden(true)
                Text(verbatim: title).font(accessible ? .footnote : .system(size: 11, weight: .medium))
                    .lineLimit(accessible ? nil : 1).minimumScaleFactor(accessible ? 1 : 0.75)
            }
            .foregroundStyle(ink).padding(.horizontal, 2)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.accessibilityLabel(Text(verbatim: title))
    }

    private func choice(_ title: String, _ command: String, selected: Bool = false) -> some View {
        Button(intent: ReaderChoiceIntent(token, command)) {
            HStack(spacing: 3) {
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote).foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The popup's four buttons, clear on the popup's own Liquid Glass and lit
/// along the edge as glass is. They cannot be glass themselves: with
/// `glassEffect` anywhere in it the system fails to encode the whole card
/// (“Failed to encode Snippet View archive”) and shows none of it, and a
/// material turns black. Solid with 降低透明度 or 增强对比度.
@available(iOS 26, *)
private struct ToolSurface: ViewModifier {
    @Environment(\.readerReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    let ink: Color, paper: Color
    let active: Bool
    var highlighted: Bool = false

    private static var scanLine: Color { AppTheme().scanLine }

    /// Light caught at the upper left and the lower right.
    private var rim: LinearGradient {
        let light = scheme == .dark ? 0.45 : 0.95
        return LinearGradient(colors: [.white.opacity(light), .white.opacity(light * 0.15), .white.opacity(light * 0.12), .white.opacity(light * 0.65)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    func body(content: Content) -> some View {
        let base: AnyView = if reduceTransparency || contrast == .increased || !LiquidGlass.isActive {
            AnyView(
                content.background(active ? ink : ink.opacity(0.09), in: Capsule()).background(paper, in: Capsule())
                    .overlay { if contrast == .increased { Capsule().strokeBorder(ink, lineWidth: 1) } }
            )
        } else {
            AnyView(
                content.background { Capsule().fill(active ? ink : paper.opacity(scheme == .dark ? 0.35 : 0.45)).shadow(color: .black.opacity(0.12), radius: 3, y: 1) }
                    .overlay { Capsule().strokeBorder(rim, lineWidth: 1) }
            )
        }
        return base.overlay(alignment: .bottom) {
            if highlighted {
                Capsule()
                    .fill(Self.scanLine)
                    .frame(height: 2)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 4)
            }
        }
    }
}

/// Shortcuts scrolls a single rendered layer, and on some devices even the
/// buttons disappear if the layer exceeds 8192 pixels. The text keeps the
/// reader's size (3.0.0 (54)): what does not fit under that height is left
/// for 「查看详情」, never set smaller.
@available(iOS 26, *)
struct ReaderCardBody: View {
    let layout: CardReadingLayout
    let reader: ReaderPreferences
    let paired: Bool
    var japanese = false
    var expanded = false
    var hasNotices = false
    var accent: Color = .accentColor
    var maxCardWidth: CGFloat? = nil
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    var body: some View {
        // Reserve space for the controls above and the system's below.
        let reserve: CGFloat = 360.0 + (expanded ? 260 : 0) + (hasNotices ? 150 : 0)
        let available = 8192 / max(1, displayScale) - reserve
        let points = reader.cardPoints(dynamic: scale)
        // The card is 330 points wide or a little more; what is certainly too
        // long need not be laid out to find that out.
        let line = points.translation * (layout.screen == nil ? 1.7 : 1.45)
        let layoutWidth = Double(maxCardWidth ?? 330)
        let fitting = layout.letters(filling: available, width: layoutWidth, em: points.translation, line: line, paired: paired)
        let whole = layout.letters(filling: available * 1.35, width: layoutWidth, em: points.translation, line: line, paired: paired)
        CardHeightProposal(height: available, maxWidth: maxCardWidth) {
            ViewThatFits(in: .vertical) {
                if whole >= layout.length { rows(layout) }
                ForEach([1.2, 1.05, 0.92, 0.8, 0.65, 0.45, 0.25, 0.1, 0.03], id: \.self) { share in
                    beginning(max(1, Int(Double(fitting) * share)))
                }
            }
        }
    }

    private func beginning(_ letters: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            rows(layout.prefix(letters: letters))
            Divider()
            Text("内容较长，以上为开头。点「查看详情」阅读全文。").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func rows(_ layout: CardReadingLayout) -> some View {
        let points = reader.cardPoints(dynamic: scale)
        return ReaderCardRows(layout: layout, reader: reader, paired: paired, scale: points.translation / reader.fontSize,
                              sourceScale: points.original / reader.fontSize,
                              furigana: japanese && reader.showJapaneseFurigana, accent: accent)
    }
}

/// Caps the snippet's proposed width to `min(proposed, maxWidth)` and centers the content
/// horizontally without introducing any glass or animations (archive-safe for App Intents).
@available(iOS 26, *)
private struct SnippetWidthCapLayout: Layout {
    let maxWidth: CGFloat

    private func cappedWidth(for proposal: ProposedViewSize) -> CGFloat {
        if let proposed = proposal.width, proposed.isFinite, proposed > 0 {
            return min(proposed, maxWidth)
        }
        return maxWidth
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = cappedWidth(for: proposal)
        let fitted = child.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
        return CGSize(width: width, height: fitted.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let width = min(bounds.width, maxWidth)
        let x = bounds.minX + max(0, (bounds.width - width) / 2)
        child.place(
            at: CGPoint(x: x, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: bounds.height)
        )
    }
}

/// The system's scroll view proposes an unbounded height. Give ViewThatFits
/// a finite proposal without making a short card occupy that much space.
private struct CardHeightProposal: Layout {
    let height: CGFloat
    var maxWidth: CGFloat? = nil

    private func effectiveWidth(_ proposed: CGFloat?) -> CGFloat? {
        guard let maxWidth else { return proposed }
        if let proposed, proposed.isFinite, proposed > 0 {
            return min(proposed, maxWidth)
        }
        return maxWidth
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(.init(width: effectiveWidth(proposal.width), height: height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = effectiveWidth(proposal.width) ?? bounds.width
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: min(bounds.width, width), height: height))
    }
}

@available(iOS 26, *)
private struct ReaderCardRows: View {
    let layout: CardReadingLayout
    let reader: ReaderPreferences
    let paired: Bool
    let scale: Double
    let sourceScale: Double
    let furigana: Bool
    var accent: Color = .accentColor
    private var em: Double { reader.fontSize * scale }
    /// The user's custom line spacing is already additional leading in points.
    private var leading: Double {
        let lineHeight = max(1.25, reader.htmlLineHeight - (layout.screen != nil ? ScreenLayout.lineHeightReduction : 0))
        return (reader.customLineSpacing ?? reader.fontSize * (lineHeight - 1.2)) * scale
    }

    var body: some View {
        Group {
            if let screen = layout.screen {
                ScreenFlowView(layout: screen, em: em, leading: leading, spacingScale: reader.spacingScale, paired: paired, accent: accent) { _, piece in
                    let showOrig = piece.showsOriginal(paired: paired)
                    let quiet = piece.rendersQuiet(paired: paired)
                    if let list = piece.pairedListParts(paired: paired) {
                        let hasListOrig = list.originalBody != nil
                        let stepMark = piece.isStepNumber
                        HStack(alignment: hasListOrig ? .top : .firstTextBaseline, spacing: hasListOrig ? 8 : 6) {
                            Text(verbatim: list.marker)
                                .font(pieceFont(piece))
                                .fontWeight(stepMark || piece.isBold ? .semibold : (reader.emphasized ? .medium : .regular))
                                .monospacedDigit()
                                .foregroundStyle(stepMark || piece.isAccent ? AnyShapeStyle(accent) : (quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)))
                                .frame(minWidth: em * (stepMark && list.marker.count > 2 ? 2.6 : 1.15), alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                if let srcBody = list.originalBody { original(srcBody) }
                                pieceText(list.translatedBody, piece: piece, quiet: quiet)
                                    .overlay(alignment: .leading) {
                                        if hasListOrig {
                                            RoundedRectangle(cornerRadius: 1)
                                                .fill(accent.opacity(0.35))
                                                .frame(width: 2)
                                                .padding(.vertical, 2)
                                                .offset(x: -5)
                                        }
                                    }
                            }
                        }
                    } else {
                        VStack(alignment: piece.edge.horizontal, spacing: 2) {
                            if showOrig, let source = piece.original { original(source) }
                            pieceText(piece.text, piece: piece, quiet: quiet)
                                .padding(.leading, showOrig ? 8 : 0)
                                .overlay(alignment: .leading) {
                                    if showOrig {
                                        RoundedRectangle(cornerRadius: 1)
                                            .fill(accent.opacity(0.35))
                                            .frame(width: 2)
                                            .padding(.vertical, 2)
                                    }
                                }
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: reader.paragraphSpacing * scale) {
                    ForEach(Array(layout.rows.enumerated()), id: \.offset) { _, row in
                        Group {
                            if row.isTable { table(row.blocks) } else { block(row.blocks[0]) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func block(_ block: ReadingBlock) -> some View {
        let checks = block.checkAmount == true
        if let field = block.fieldParts {
            VStack(alignment: .leading, spacing: 1) {
                if paired, let source = OriginalPairing.original(of: block) { original(source) }
                HStack(alignment: .firstTextBaseline, spacing: em * 0.6) {
                    translated(field.label)
                    Spacer(minLength: 0)
                    translated(field.value, checks: checks).monospacedDigit().multilineTextAlignment(.trailing).layoutPriority(1)
                }
            }
        } else {
            let pairs = layout.lines(for: block, paired: paired)
            let bullet = block.kind == .listItem && !block.hasVisibleListMarker && pairs.count == 1
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(pairs.enumerated()), id: \.offset) { index, pair in
                    VStack(alignment: .leading, spacing: 1) {
                        if let source = pair.original { original(source) }
                        if bullet {
                            HStack(alignment: .firstTextBaseline, spacing: em * 0.4) {
                                translated("•")
                                translated(block.listText, checks: checks)
                            }
                        } else { translated(pair.translation, heading: block.kind == .heading, checks: checks && index == pairs.count - 1) }
                    }.padding(.top, index == 0 ? 0 : reader.lineSpacing * scale)
                }
            }
        }
    }

    private func pieceFont(_ piece: ScreenLayout.Piece) -> Font {
        let size = reader.fontSize * scale
        if piece.isMonospaced && !piece.isPrice {
            return .system(size: size, weight: piece.isBold ? .semibold : .regular, design: .monospaced)
        }
        return reader.displayFont(scale: scale, heading: false)
    }

    private func pieceText(_ text: String, piece: ScreenLayout.Piece, quiet: Bool) -> some View {
        let display = piece.isMonospaced && !piece.isPrice ? text : (furigana ? JapaneseFurigana.inlineReading(text) : text)
        return AmountSign.text(display, checks: piece.checksAmount)
            .font(pieceFont(piece))
            .fontWeight(piece.isBold ? .semibold : (reader.emphasized ? .medium : .regular))
            .monospacedDigit()
            .foregroundStyle(piece.isAccent ? AnyShapeStyle(accent) : (quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)))
            .lineSpacing(leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func original(_ text: String) -> some View {
        Text(verbatim: text).font(reader.displayFont(scale: sourceScale))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func translated(_ text: String, heading: Bool = false, quiet: Bool = false, checks: Bool = false) -> some View {
        AmountSign.text(furigana ? JapaneseFurigana.inlineReading(text) : text, checks: checks)
            .font(reader.displayFont(scale: scale, heading: heading))
            .foregroundStyle(quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .lineSpacing(leading).fixedSize(horizontal: false, vertical: true)
    }

    private func table(_ blocks: [ReadingBlock]) -> some View {
        let columns = blocks.map { $0.tableCells?.count ?? 0 }.max() ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 3) {
                    if paired, OriginalPairing.original(of: block) != nil, let source = block.original {
                        cells(source.components(separatedBy: "\t"), count: columns, source: true)
                    }
                    cells(block.tableCells ?? [], count: columns, source: false, checks: block.checkAmount == true)
                        .fontWeight(block.kind == .tableHeader ? .semibold : nil)
                }.padding(.vertical, 7)
            }
        }.monospacedDigit()
    }

    private func cells(_ values: [String], count: Int, source: Bool, checks: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(0..<count, id: \.self) { index in
                let text = values.indices.contains(index) ? values[index] : ""
                let trailing = index == count - 1 || ReadingBlock.numericCell(text)
                Group {
                    if source { original(text) }
                    else { translated(text, checks: checks && index == count - 1) }
                }
                .multilineTextAlignment(trailing ? .trailing : .leading)
                .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
            }
        }
    }
}

private extension ReaderSession {
    /// Do the image work only after an explicit tap. Keep the card payload
    /// bounded even when the input is a full-page screenshot.
    func cardPicture() async -> UIImage? {
        guard presentation != .reading, supportsImage, let image else { return nil }
        let expected = result
        let items = ImageTranslationLayout.items(in: expected)
        let original = presentation == .sourceImage
        let (prepared, pixels, scene) = await Task.detached(priority: .userInitiated) {
            let prepared = SourceImagePresentation.prepare(image)
            let pixels = original ? nil : prepared.flatMap { ImageOverlayPalette.Pixels(data: $0.data) }
            let scene = original ? ImageOverlayScene.empty : ImageOverlayScene.prepare(pixels: pixels, items: items)
            return (prepared, pixels, scene)
        }.value
        guard !Task.isCancelled, !closed, self.image != nil, result == expected, presentation == (original ? .sourceImage : .translatedImage),
              let prepared, let photo = UIImage(data: prepared.data) else { return nil }
        return ImageTranslationCanvasView.render(image: photo, items: original ? [] : items, pixels: pixels, scene: scene,
            original: original, reader: reader, target: result.target, maxWidth: 550, maxHeight: 1160)
    }
}

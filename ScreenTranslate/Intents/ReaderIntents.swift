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
    let retryTitle: String?
    let original: Bool?

    @MainActor init(session: ReaderSession?, picture: UIImage? = nil) {
        self.picture = picture
        retryTitle = session?.canRetry == true ? (session?.result.hasMissingRows == true ? "重试未译部分" : "重试本机翻译") : nil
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
            source = "原（" + ((manual ?? detected)?.cardAbbreviation ?? "自动") + "）"
            sourceLabel = "原文语言，" + (manual.map { "手动指定为" + $0.cardTitle }
                ?? detected.map { "自动识别为" + $0.cardTitle } ?? "自动识别，尚未确定")
            target = "译（" + session.pair.target.cardAbbreviation + "）"
            targetLabel = "译文语言，" + session.pair.target.cardTitle
            let result = session.result
            reader = session.reader
            reading = CardReadingLayout(result)
            original = reading?.canCompare == true ? session.originalVisible : nil
            note = result.targetNote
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
    private var paper: ThemeRGB { .hex(scheme == .dark ? 0x1C1C1E : 0xFFFFFF) }
    private var ink: Color { Color(uiColor: UIColor(rgb: accent.accessible(on: paper))) }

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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let reading {
                toolbar
                Divider()
                if busy {
                    HStack { Text("正在重译…"); choice("停止重译", "stop") }
                } else {
                    if page == .source || page == .target { languages }
                    if page == .more { more }
                    if changed && page == .result {
                        HStack {
                            choice("重新翻译", "apply").disabled(!canApply)
                            choice("取消", "reset")
                        }
                    }
                    if let retryTitle { choice(retryTitle, "retry") }
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if original == nil {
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
                                   expanded: page != .result, hasNotices: warning != nil || message != nil || note != nil)
                }
            } else { Text("本次结果已过期，请重新翻译。") }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: UIColor(rgb: paper)), in: RoundedRectangle(cornerRadius: 16))
        .foregroundStyle(Color(uiColor: UIColor(rgb: .hex(scheme == .dark ? 0xF2F2F7 : 0x1C1C1E))))
        .tint(ink).buttonStyle(.plain).environment(\.colorScheme, scheme)
    }

    @ViewBuilder private var toolbar: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 2) { languageButtons; displayButtons }
        } else {
            HStack(spacing: 4) { languageButtons; displayButtons }.frame(maxWidth: .infinity)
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
            .accessibilityHint(lowConfidence == nil ? "" : "含识字提示")
    }

    private func tool(_ title: String, _ command: String, label: String, expanded: Bool? = nil, active: Bool = false) -> some View {
        let accessible = typeSize.isAccessibilitySize
        return Button(intent: ReaderChoiceIntent(token, command)) {
            HStack(spacing: 3) {
                Text(verbatim: title).font(accessible ? .body.weight(.medium) : .system(size: 13, weight: .medium))
                    .lineLimit(accessible ? nil : 1).minimumScaleFactor(accessible ? 1 : 0.8)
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
            .padding(.horizontal, 6).frame(minWidth: 44, minHeight: 29)
            .foregroundStyle(active ? Color(uiColor: UIColor(rgb: paper)) : ink)
            .background(active ? ink : ink.opacity(0.09), in: Capsule())
            .overlay(alignment: .topTrailing) {
                if command == "more" && lowConfidence != nil {
                    Circle().fill(.orange).frame(width: 6, height: 6)
                }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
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
            HStack(spacing: 6) {
                copyButton("复制原文", "copy-original").disabled(!canCopySource)
                copyButton("复制译文", "copy-translated").disabled(!canCopyTranslation)
            }
            if let notice = feedback?.notice { Text(notice).font(.caption) }
            if japanese { choice(reader.showJapaneseFurigana ? "收起注音" : "日语注音", "ruby") }
            if supportsImage {
                HStack {
                    if picture == nil || comparingPicture { choice("原图直译", "picture") }
                    if !comparingPicture { choice("原图对照", "compare-picture") }
                    if picture != nil { choice("返回阅读", "read") }
                }
            }
            if let lowConfidence { Text(lowConfidence).font(.caption) }
            if let timing { Text(verbatim: timing).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
        }
        .padding(8).background(ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private func copyButton(_ title: String, _ command: String) -> some View {
        let status = feedback?.succeeded == true ? "已复制" : "复制失败"
        return choice(feedback?.command == command ? status : title, command)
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

/// Shortcuts scrolls a single rendered layer. On some devices even the buttons
/// disappear if the layer exceeds 8192 pixels. Reserve space for the controls,
/// and measure at the actual card width before tightening any typography.
@available(iOS 26, *)
struct ReaderCardBody: View {
    let layout: CardReadingLayout
    let reader: ReaderPreferences
    let paired: Bool
    var japanese = false
    var expanded = false
    var hasNotices = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    var body: some View {
        let reserve: CGFloat = 360.0 + (expanded ? 260 : 0) + (hasNotices ? 150 : 0)
        let available = 8192 / max(1, displayScale) - reserve
        // A hard line break or an independent row costs at least 12 pt, even
        // before wrapping. Avoid laying out thousands of unreachable lines.
        let limit = Int(available / 12)
        let tooLong = layout.rows.count > limit || layout.rows.contains { row in
            row.blocks.contains { $0.text.lazy.filter(\.isNewline).prefix(limit).count == limit }
        }
        return CardHeightProposal(height: available) {
            if tooLong { excerpt }
            else {
                ViewThatFits(in: .vertical) {
                    rows(reader, scale: scale)
                    if !typeSize.isAccessibilitySize {
                        rows(relaxed, scale: min(scale, 1))
                        rows(compact, scale: min(scale, 1))
                    }
                    excerpt
                }
            }
        }
    }

    private func rows(_ style: ReaderPreferences, scale: Double) -> some View {
        let points = style.cardPoints(dynamic: scale)
        return ReaderCardRows(layout: layout, reader: style, paired: paired, scale: points.translation / style.fontSize,
                       sourceScale: points.original / style.fontSize,
                       furigana: japanese && style.showJapaneseFurigana)
    }

    // A single extra glyph can double every line in a long screenshot. Try
    // one small adjustment with paragraph and line spacing intact first.
    private var relaxed: ReaderPreferences {
        var style = reader
        style.customFontSize = min(reader.fontSize, 19)
        return style
    }

    private var compact: ReaderPreferences {
        var style = reader
        style.customFontSize = min(reader.fontSize, 16)
        style.customLineSpacing = 0
        style.customParagraphSpacing = min(reader.paragraphSpacing, 8)
        return style
    }

    // A very long clipboard or document can exceed even the compact layout.
    // Always show actual content and leave the complete result in the session.
    private var excerpt: some View {
        let large = typeSize.isAccessibilitySize
        let points = compact.cardPoints(dynamic: scale)
        let lines = layout.rows.lazy.flatMap(\.blocks).flatMap { layout.lines(for: $0, paired: paired) }.prefix(large ? 1 : 3)
        return VStack(alignment: .leading, spacing: 8) {
            Text("内容较长，以下为开头。点「查看详情」阅读全文。").font(.footnote)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, pair in
                VStack(alignment: .leading, spacing: 1) {
                    if let source = pair.original {
                        Text(verbatim: String(source.prefix(200))).font(compact.displayFont(scale: points.original / compact.fontSize))
                            .foregroundStyle(.secondary).lineLimit(large ? 2 : 3)
                    }
                    Text(verbatim: String(pair.translation.prefix(600))).font(compact.displayFont(scale: points.translation / compact.fontSize)).lineLimit(large ? 3 : 6)
                }
            }
        }
    }
}

/// The system's scroll view proposes an unbounded height. Give ViewThatFits
/// a finite proposal without making a short card occupy that much space.
private struct CardHeightProposal: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(.init(width: proposal.width, height: height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: height))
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
    @Environment(\.dynamicTypeSize) private var typeSize
    private var em: Double { reader.fontSize * scale }
    // Keep custom line spacing, paragraph spacing and accessibility sizes intact.
    private var compactLeading: Bool {
        reader.cardScale < 1 && reader.spacing == .standard && reader.customLineSpacing == nil
            && !typeSize.isAccessibilitySize
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { index, row in
                content(row)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, index == 0 ? 0 : layout.compact
                             ? row.topPadding(reader: reader, scale: scale) : reader.paragraphSpacing * scale)
            }
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func content(_ row: ScreenLayout.Row) -> some View {
        switch row.kind {
        case .table:
            table(row.blocks)
        case .grid(let columns):
            EvenColumnsLayout(columns: columns, spacing: em * 0.9) {
                ForEach(row.blocks) { block in piece(block) }
            }
        case .line:
            if row.blocks.count == 1, let block = row.blocks.first {
                piece(block, wide: true)
            } else {
                WrappingRowLayout(spacing: em * 1.15) {
                    ForEach(row.blocks) { block in piece(block) }
                }
            }
        }
    }

    private func piece(_ block: ReadingBlock, wide: Bool = false) -> some View {
        let heading = !layout.compact && block.kind == .heading
        return VStack(alignment: .leading, spacing: 1) {
            if block.checkAmount == true { amountWarning }
            if let field = block.fieldParts {
                if paired, let source = OriginalPairing.original(of: block) { original(source) }
                HStack(alignment: .firstTextBaseline, spacing: em * 0.6) {
                    translated(field.label)
                    if wide { Spacer(minLength: 0) }
                    translated(field.value).monospacedDigit().multilineTextAlignment(.trailing).layoutPriority(1)
                }
            } else {
                let pairs = layout.lines(for: block, paired: paired)
                let bullet = !layout.compact && block.kind == .listItem && !block.hasVisibleListMarker && pairs.count == 1
                ForEach(Array(pairs.enumerated()), id: \.offset) { index, pair in
                    VStack(alignment: .leading, spacing: 1) {
                        if let source = pair.original { original(source) }
                        if bullet && index == 0 {
                            HStack(alignment: .firstTextBaseline, spacing: em * 0.4) {
                                translated("•")
                                translated(block.listText)
                            }
                        } else { translated(pair.translation, heading: heading) }
                    }.padding(.top, index == 0 ? 0 : (compactLeading ? 3 : reader.lineSpacing) * scale)
                }
            }
        }
    }

    private func original(_ text: String) -> some View {
        Text(verbatim: text).font(reader.displayFont(scale: sourceScale))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func translated(_ text: String, heading: Bool = false) -> some View {
        // The user's custom line spacing is already additional leading in points.
        let reduction = layout.compact ? 0.15 : (compactLeading ? 0.10 : 0)
        let lineHeight = max(1.25, reader.htmlLineHeight - reduction)
        let leading = reader.customLineSpacing ?? (reader.fontSize * (lineHeight - 1.2))
        return Text(verbatim: furigana ? JapaneseFurigana.inlineReading(text) : text)
            .font(reader.displayFont(scale: scale, heading: heading))
            .lineSpacing(leading * scale).fixedSize(horizontal: false, vertical: true)
    }

    private var amountWarning: some View {
        Label("请核对本行金额", systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.orange)
    }

    private func table(_ blocks: [ReadingBlock]) -> some View {
        let columns = blocks.map { $0.tableCells?.count ?? 0 }.max() ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 3) {
                    if block.checkAmount == true { amountWarning }
                    if paired, OriginalPairing.original(of: block) != nil, let source = block.original {
                        cells(source.components(separatedBy: "\t"), count: columns, source: true)
                    }
                    cells(block.tableCells ?? [], count: columns, source: false)
                        .fontWeight(block.kind == .tableHeader ? .semibold : nil)
                }.padding(.vertical, 7)
            }
        }.monospacedDigit()
    }

    private func cells(_ values: [String], count: Int, source: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(0..<count, id: \.self) { index in
                let text = values.indices.contains(index) ? values[index] : ""
                let trailing = index == count - 1 || ReadingBlock.numericCell(text)
                Group {
                    if source { original(text) }
                    else { translated(text) }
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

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
            await session.select(command) { ReaderSnippetIntent.reload() }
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
        timing = session?.timing
        warning = session?.result.warning
        token = session?.id.uuidString ?? ""
        if let session {
            source = session.pair.sourceTitle(session.result)
            target = session.pair.target.title
            let result = session.result
            reader = session.reader
            reading = session.page == .result ? CardReadingLayout(result) : nil
            original = reading?.canCompare == true ? session.originalVisible : nil
            note = result.targetNote
            page = session.page
            enabled = session.enabled
            changed = session.changed
            busy = session.busy
            canApply = session.problem == nil
            message = session.message ?? (changed ? session.problem ?? session.pair.hint(session.result, hasImage: session.image != nil) : nil)
        } else {
            source = ""; target = ""; original = nil; reading = nil; reader = .init(); note = nil
            page = .result; enabled = []; changed = false; busy = false; canApply = false; message = nil
        }
    }

    private var scheme: ColorScheme {
        switch appearance { case .light: return .light; case .dark: return .dark; case .system: return systemScheme }
    }
    private var paper: ThemeRGB { .hex(scheme == .dark ? 0x1C1C1E : 0xFFFFFF) }
    private var ink: Color { Color(uiColor: UIColor(rgb: accent.accessible(on: paper))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if page == .result {
                if !token.isEmpty && !busy {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { languageButtons; displayButtons }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 6) {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) { languageButtons }.fixedSize(horizontal: true, vertical: false)
                                VStack(alignment: .leading) { languageButtons }
                            }
                            HStack(spacing: 6) { displayButtons }
                        }
                    }
                    Divider()
                }
                if let message { Text(message).font(.caption).lineLimit(2) }
                if busy { HStack { Text("正在重译…"); choice("停止重译", "stop") } }
                else if changed {
                    HStack {
                        if canApply { choice("重新翻译", "apply") }
                        choice("取消修改", "reset")
                    }
                }
                if !busy && !changed, let retryTitle { choice(retryTitle, "retry") }
                if let reading {
                    if let note { Text(verbatim: note).font(.footnote).foregroundStyle(.secondary) }
                    if let warning {
                        Text(verbatim: "提示　" + warning).font(.footnote).fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 6).padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(ink.opacity(0.06)).overlay(alignment: .leading) { Rectangle().fill(ink).frame(width: 3) }
                    }
                    if let picture {
                        Image(uiImage: picture).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 1120)
                            .accessibilityLabel(comparingPicture ? "原始截图" : "原图直译预览")
                        Text("点「查看详情」可缩放、核对译文。").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ReaderCardBody(layout: reading, reader: reader, paired: original == true, japanese: japanese)
                    }
                    if let timing {
                        Divider()
                        Text(verbatim: timing).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                } else { Text("本次结果已过期，请重新翻译。") }
            } else {
                HStack {
                    Text(page == .source ? "原文语言" : "译文语言").font(.headline)
                    Spacer()
                    choice("返回", "back")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))], spacing: 6) {
                    if page == .source { choice("自动识别", "auto") }
                    ForEach(enabled) { language in
                        choice(language.title, (page == .source ? "s-" : "t-") + language.languageCode)
                    }
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: UIColor(rgb: paper)), in: RoundedRectangle(cornerRadius: 16))
        .foregroundStyle(Color(uiColor: UIColor(rgb: .hex(scheme == .dark ? 0xF2F2F7 : 0x1C1C1E))))
        .tint(ink).buttonStyle(.bordered).environment(\.colorScheme, scheme)
    }

    @ViewBuilder private var displayButtons: some View {
        if !changed {
            if picture != nil {
                choice("阅读", "read")
                choice(comparingPicture ? "原图直译" : "原图对照", comparingPicture ? "picture" : "compare-picture")
            } else {
                if let original { choice(original ? "收起原文" : "对照原文", "flip") }
                if japanese { choice(reader.showJapaneseFurigana ? "收起注音" : "日语注音", "ruby") }
                if supportsImage { choice("原图直译", "picture") }
            }
        }
    }

    @ViewBuilder private var languageButtons: some View {
        choice("原文 · \(source) ﹀", "source")
        choice("译文 · \(target) ﹀", "target")
    }

    private func choice(_ title: String, _ command: String) -> some View {
        Button(intent: ReaderChoiceIntent(token, command)) { Text(title).font(.footnote).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.8) }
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
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    var body: some View {
        CardHeightProposal(height: 8192 / max(1, displayScale) - 360) {
            ViewThatFits(in: .vertical) {
                rows(reader, scale: scale)
                rows(relaxed, scale: min(scale, 1))
                rows(compact, scale: min(scale, 1))
                excerpt
            }
        }
    }

    private func rows(_ style: ReaderPreferences, scale: Double) -> some View {
        ReaderCardRows(layout: layout, reader: style, paired: paired, scale: scale,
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
        let lines = layout.rows.lazy.flatMap(\.blocks).flatMap { layout.lines(for: $0, paired: paired) }.prefix(5)
        return VStack(alignment: .leading, spacing: 8) {
            Text("内容较长，以下为开头。点「查看详情」阅读全文。").font(.footnote)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, pair in
                VStack(alignment: .leading, spacing: 1) {
                    if let source = pair.original {
                        Text(verbatim: String(source.prefix(200))).font(compact.displayFont(scale: 0.82))
                            .foregroundStyle(.secondary).lineLimit(4)
                    }
                    Text(verbatim: String(pair.translation.prefix(600))).font(compact.displayFont()).lineLimit(12)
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
    let furigana: Bool
    private var em: Double { reader.fontSize * scale }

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
            if let field = block.fieldParts {
                if paired, let source = OriginalPairing.original(of: block) { original(source) }
                HStack(alignment: .firstTextBaseline, spacing: em * 0.6) {
                    translated(field.label)
                    if wide { Spacer(minLength: 0) }
                    translated(field.value).monospacedDigit().multilineTextAlignment(.trailing)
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
                    }.padding(.top, index == 0 ? 0 : reader.lineSpacing * scale)
                }
            }
        }
    }

    private func original(_ text: String) -> some View {
        Text(verbatim: text).font(reader.displayFont(scale: scale * 0.82))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func translated(_ text: String, heading: Bool = false) -> some View {
        // Match the full reader's CSS line height for the presets. The user’s
        // custom line spacing is already additional leading in points.
        let lineHeight = max(1.25, reader.htmlLineHeight - (layout.compact ? 0.15 : 0))
        let leading = reader.customLineSpacing ?? (reader.fontSize * (lineHeight - 1.2))
        return Text(verbatim: furigana ? JapaneseFurigana.inlineReading(text) : text)
            .font(reader.displayFont(scale: scale, heading: heading))
            .lineSpacing(leading * scale).fixedSize(horizontal: false, vertical: true)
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
                let last = index == count - 1
                Group {
                    if source { original(text) }
                    else { translated(text.isEmpty ? "—" : text) }
                }
                .multilineTextAlignment(last ? .trailing : .leading)
                .frame(maxWidth: .infinity, alignment: last ? .trailing : .leading)
            }
        }
    }
}

private extension ReaderSession {
    /// Do the image work only after an explicit tap. Keep the card payload
    /// bounded even when the input is a full-page screenshot.
    func cardPicture() async -> UIImage? {
        guard page == .result, presentation != .reading, supportsImage, let image else { return nil }
        let expected = result
        let items = ImageTranslationLayout.items(in: expected)
        let original = presentation == .sourceImage
        let (prepared, pixels, scene) = await Task.detached(priority: .userInitiated) {
            let prepared = SourceImagePresentation.prepare(image)
            let pixels = original ? nil : prepared.flatMap { ImageOverlayPalette.Pixels(data: $0.data) }
            let scene = original ? ImageOverlayScene.empty : ImageOverlayScene.prepare(pixels: pixels, items: items)
            return (prepared, pixels, scene)
        }.value
        guard !Task.isCancelled, !closed, self.image != nil, result == expected,
              let prepared, let photo = UIImage(data: prepared.data) else { return nil }
        return ImageTranslationCanvasView.render(image: photo, items: original ? [] : items, pixels: pixels, scene: scene,
            original: original, reader: reader, target: result.target, maxWidth: 550, maxHeight: 1160)
    }
}

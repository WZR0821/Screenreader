import SwiftUI

/// The in-app counterpart of the full-text page's screen layout
/// (`ScreenLayout`): rows at the screenshot's own positions, sizes and
/// spacing, with each piece's source right above it when 逐行对照原文 is on.
struct ScreenLayoutReading: View {
    let layout: ScreenLayout
    let result: TranslationResult
    let reader: ReaderPreferences
    let textScale: Double
    let pairs: Bool
    var onReviewBlock: ((Int) -> Void)? = nil
    var isWorking = false

    private var em: Double { reader.fontSize * textScale }
    /// The reader's spacing preset still widens or tightens the layout.
    private var spacingScale: Double { min(1.8, max(0.5, reader.paragraphSpacing / 14)) }
    private var positions: [Int: Int] {
        Dictionary((result.blocks ?? []).enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        let positions = positions
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { offset, row in
                Group {
                    if row.isTable {
                        TranslationTableView(blocks: row.items.map(\.block), firstIndex: positions[row.items[0].block.id] ?? 0,
                            reader: reader, textScale: textScale, target: result.target, onReviewBlock: onReviewBlock, isWorking: isWorking,
                            reviewableIDs: Set(row.items.map(\.block).filter { TranslationReview.canReview(result, blockID: $0.id) }.map(\.id)),
                            sources: pairs)
                    } else {
                        ScreenRowLayout(gaps: row.gaps, fixed: row.gaps.indices.map(row.isFixedIndent),
                                        fills: row.items.map { $0.block.fieldParts != nil }, spacing: em * 0.5) {
                            ForEach(Array(row.items.enumerated()), id: \.offset) { _, item in
                                piece(item, index: positions[item.block.id] ?? 0)
                            }
                        }
                    }
                }.padding(.top, offset == 0 ? 0 : row.spaceBefore * em * spacingScale)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func piece(_ item: ScreenLayout.Item, index: Int) -> some View {
        let block = item.block
        let scale = textScale * item.scale
        let alignment: HorizontalAlignment = item.align == .center ? .center : (item.align == .trailing ? .trailing : .leading)
        let textAlignment: TextAlignment = item.align == .center ? .center : (item.align == .trailing ? .trailing : .leading)
        VStack(alignment: alignment, spacing: 1) {
            if pairs, let source = OriginalPairing.original(of: block) {
                Text(source).font(reader.displayFont(scale: scale * 0.82)).foregroundStyle(.secondary)
                    .multilineTextAlignment(textAlignment).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("translationSource-\(index)")
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                if let field = block.fieldParts {
                    HStack(alignment: .firstTextBaseline, spacing: em * 0.6) {
                        text(field.label, block: block, scale: scale)
                        Spacer(minLength: 0)
                        text(field.value, block: block, scale: scale, alignment: .right)
                    }.accessibilityElement(children: .combine).accessibilityLabel(block.text)
                        .accessibilityIdentifier(index == 0 ? "translationResult" : "translationParagraph-\(index)")
                } else {
                    text(block.text, block: block, scale: scale,
                         alignment: item.align == .center ? .center : (item.align == .trailing ? .right : .natural))
                        .accessibilityAddTraits(block.kind == .heading ? .isHeader : [])
                        .accessibilityIdentifier(index == 0 ? "translationResult" : "translationParagraph-\(index)")
                }
                // Counts and other bare numbers have nothing to correct, and
                // pieces left as they were (names, times, the phone's own
                // labels) would only fill the screen with buttons.
                let untranslated = block.original != nil && OriginalPairing.original(of: block) == nil
                if let onReviewBlock, !untranslated, block.text.rangeOfCharacter(from: .letters) != nil,
                   TranslationReview.canReview(result, blockID: block.id) {
                    TranslationReviewButton(block: block) { onReviewBlock(block.id) }
                        .disabled(isWorking).padding(.vertical, -12).padding(.horizontal, -8)
                }
            }
        }
    }

    private func text(_ value: String, block: ReadingBlock, scale: Double, alignment: NSTextAlignment = .natural) -> some View {
        JapaneseTranslationText(text: value, target: result.target, reader: reader, textScale: scale,
            semibold: block.kind == .heading, medium: alignment == .right && block.fieldParts != nil, alignment: alignment)
    }
}

/// Places one row: the anchored edge keeps its indent as a share of the
/// width, items take their natural width (shared fairly when they do not
/// fit), and the remaining free space goes to the other gaps in proportion,
/// as the full-text page's CSS grid does.
struct ScreenRowLayout: Layout {
    var gaps: [Double]
    var fixed: [Bool]
    var fills: [Bool]
    var spacing: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320
        return CGSize(width: width, height: frames(width: width, subviews: subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (frame, subview) in zip(frames(width: bounds.width, subviews: subviews), subviews) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        let count = subviews.count
        guard count > 0 else { return [] }
        guard gaps.count == count + 1, fixed.count == gaps.count else {
            // Unexpected input: stack the pieces full width.
            var y: CGFloat = 0
            return subviews.map { subview in
                let height = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
                defer { y += height }
                return CGRect(x: 0, y: y, width: width, height: height)
            }
        }
        let fixedSpace = gaps.indices.filter { fixed[$0] }.reduce(CGFloat(0)) { $0 + CGFloat(gaps[$1]) * width }
        let available = max(0, width - fixedSpace - CGFloat(spacing) * CGFloat(count - 1))
        var widths = subviews.map { min(ceil($0.sizeThatFits(.unspecified).width), available) }
        if widths.reduce(0, +) > available { widths = Self.share(widths, available) }
        let stretch = fills.indices.filter { fills[$0] }
        if !stretch.isEmpty {
            let extra = max(0, available - widths.reduce(0, +)) / CGFloat(stretch.count)
            for index in stretch where index < widths.count { widths[index] += extra }
        }
        let free = max(0, available - widths.reduce(0, +))
        let weights = gaps.indices.map { fixed[$0] ? 0 : max(0.001, gaps[$0]) }
        let total = max(0.001, weights.reduce(0, +))
        var x: CGFloat = 0
        var frames: [CGRect] = []
        for index in 0..<count {
            x += fixed[index] ? CGFloat(gaps[index]) * width : free * CGFloat(weights[index] / total)
            if index > 0 { x += CGFloat(spacing) }
            let height = subviews[index].sizeThatFits(ProposedViewSize(width: widths[index], height: nil)).height
            frames.append(CGRect(x: x, y: 0, width: widths[index], height: height))
            x += widths[index]
        }
        return frames
    }

    /// Fair shares: pieces narrower than an equal share keep their width; the
    /// rest split what is left equally and wrap.
    static func share(_ ideal: [CGFloat], _ total: CGFloat) -> [CGFloat] {
        var result = ideal
        var open = Set(ideal.indices)
        var remaining = total
        while !open.isEmpty {
            let equal = remaining / CGFloat(open.count)
            let small = open.filter { ideal[$0] <= equal }
            if small.isEmpty { for index in open { result[index] = max(0, equal) }; break }
            for index in small { result[index] = ideal[index]; remaining -= ideal[index]; open.remove(index) }
        }
        return result
    }
}

/// Header switch for 逐行对照原文; the setting also shapes the action
/// button's full-text page.
struct OriginalPairsToggleButton: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var store: SettingsStore
    @State private var error: String?
    var body: some View {
        let on = store.settings.reader.showOriginal
        Button {
            var settings = store.settings; settings.reader.showOriginal.toggle()
            do { try store.save(settings, keys: [:]) } catch { self.error = error.localizedDescription }
        } label: {
            Text("原文").font(.caption.weight(.medium))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(on ? theme.accent.opacity(0.10) : Theme.background, in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
        }.buttonStyle(.plain)
            .foregroundStyle(on ? theme.accent : .secondary)
            .accessibilityLabel("逐行对照原文").accessibilityValue(on ? "开启" : "关闭")
            .accessibilityHint("在每段译文上方显示对应的原文，不需要重新翻译")
            .accessibilityIdentifier("originalPairsToggle")
            .alert("未能保存设置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
    }
}

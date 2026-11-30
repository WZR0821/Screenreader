import SwiftUI

/// The in-app counterpart of the full-text page's compact layout
/// (`ScreenLayout`, 1.5.1): one size from one left edge, pieces on one row of
/// the screen side by side, aligned rows as an even grid, and each piece's
/// source right above it when 逐行对照原文 is on.
struct ScreenLayoutReading: View {
    let layout: ScreenLayout
    let result: TranslationResult
    let reader: ReaderPreferences
    let textScale: Double
    let pairs: Bool
    var onReviewBlock: ((Int) -> Void)? = nil
    var isWorking = false

    private var em: Double { reader.fontSize * textScale }
    /// The reader's spacing preset still widens or tightens the gaps.
    private var spacingScale: Double { min(1.8, max(0.5, reader.paragraphSpacing / 14)) }
    private var positions: [Int: Int] {
        Dictionary((result.blocks ?? []).enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        let positions = positions
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { offset, row in
                Group {
                    switch row.kind {
                    case .table:
                        TranslationTableView(blocks: row.blocks, firstIndex: positions[row.blocks[0].id] ?? 0,
                            reader: reader, textScale: textScale, target: result.target, onReviewBlock: onReviewBlock, isWorking: isWorking,
                            reviewableIDs: Set(row.blocks.filter { TranslationReview.canReview(result, blockID: $0.id) }.map(\.id)),
                            sources: pairs)
                    case .grid(let columns):
                        EvenColumnsLayout(columns: columns, spacing: em * 0.9) {
                            ForEach(Array(row.blocks.enumerated()), id: \.offset) { _, block in
                                piece(block, index: positions[block.id] ?? 0)
                            }
                        }
                    case .line:
                        if row.blocks.count == 1, row.blocks[0].fieldParts != nil {
                            // A lone label and value keep the value at the right edge.
                            piece(row.blocks[0], index: positions[row.blocks[0].id] ?? 0, wide: true)
                        } else {
                            WrappingRowLayout(spacing: em * 1.15) {
                                ForEach(Array(row.blocks.enumerated()), id: \.offset) { _, block in
                                    piece(block, index: positions[block.id] ?? 0)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, offset == 0 ? 0 : space(row.spaceBefore))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func space(_ spacing: ScreenLayout.Spacing) -> Double {
        switch spacing {
        case .tight: return em * 0.12
        case .small: return em * 0.5 * spacingScale
        case .section: return em * 0.95 * spacingScale
        }
    }

    @ViewBuilder private func piece(_ block: ReadingBlock, index: Int, wide: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if pairs, let source = OriginalPairing.original(of: block) {
                Text(source).font(reader.displayFont(scale: textScale * 0.82)).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("translationSource-\(index)")
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                if let field = block.fieldParts {
                    HStack(alignment: .firstTextBaseline, spacing: em * 0.6) {
                        text(field.label, block: block)
                        if wide { Spacer(minLength: 0) }
                        text(field.value, block: block, alignment: wide ? .right : .natural)
                    }.accessibilityElement(children: .combine).accessibilityLabel(block.text)
                        .accessibilityIdentifier(index == 0 ? "translationResult" : "translationParagraph-\(index)")
                } else {
                    text(block.text, block: block)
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
        }.frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
    }

    private func text(_ value: String, block: ReadingBlock, alignment: NSTextAlignment = .natural) -> some View {
        JapaneseTranslationText(text: value, target: result.target, reader: reader, textScale: textScale,
            medium: alignment == .right && block.fieldParts != nil, alignment: alignment)
    }
}

/// One row of the screen: pieces at their natural width, a fixed space
/// between them, and a whole piece moves to the next line when it does not
/// fit (a piece wider than the row wraps inside the full width), as the
/// full-text page's flex row does.
struct WrappingRowLayout: Layout {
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

    func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for subview in subviews {
            let pieceWidth = min(ceil(subview.sizeThatFits(.unspecified).width), width)
            let height = subview.sizeThatFits(ProposedViewSize(width: pieceWidth, height: nil)).height
            if x > 0, x + pieceWidth > width + 0.5 { x = 0; y += lineHeight; lineHeight = 0 }
            frames.append(CGRect(x: x, y: y, width: pieceWidth, height: height))
            x += pieceWidth + CGFloat(spacing)
            lineHeight = max(lineHeight, height)
        }
        return frames
    }
}

/// Rows of cells in columns of equal width, row by row; each row is as tall
/// as its tallest cell, as the full-text page's CSS grid does.
struct EvenColumnsLayout: Layout {
    var columns: Int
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

    func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        let count = max(1, columns)
        let column = max(0, (width - CGFloat(spacing) * CGFloat(count - 1)) / CGFloat(count))
        var frames: [CGRect] = []
        var y: CGFloat = 0
        var start = 0
        while start < subviews.count {
            let end = min(start + count, subviews.count)
            let heights = (start..<end).map { subviews[$0].sizeThatFits(ProposedViewSize(width: column, height: nil)).height }
            for (offset, height) in heights.enumerated() {
                frames.append(CGRect(x: CGFloat(offset) * (column + CGFloat(spacing)), y: y, width: column, height: height))
            }
            y += heights.max() ?? 0
            start = end
        }
        return frames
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

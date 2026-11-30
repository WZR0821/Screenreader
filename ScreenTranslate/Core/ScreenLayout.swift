import Foundation

/// The screenshot's own arrangement, rebuilt from OCR geometry for the reader:
/// pieces that sit side by side on the screen share a row and keep their
/// horizontal positions, text keeps its relative size, and the space between
/// rows follows the space on the screen. Before 1.5.0 every piece became its
/// own paragraph with a full paragraph gap, so one screen read as two or more.
struct ScreenLayout: Equatable {
    enum Align: String, Equatable { case leading, center, trailing }

    struct Item: Equatable {
        var block: ReadingBlock
        /// Font size relative to the reading size, from the piece's line
        /// height on the screen (headings larger, captions smaller).
        var scale: Double
        var align: Align
    }

    struct Row: Equatable {
        var items: [Item]
        /// Free space before, between and after the items, as shares of the
        /// content width: `items.count + 1` values. Empty for a table.
        var gaps: [Double]
        /// Space above the row in em of the reading font.
        var spaceBefore: Double
        var isTable: Bool { items.first.map { $0.block.kind == .tableHeader || $0.block.kind == .tableRow } ?? false }

        /// The edge the row is anchored to keeps its small indent as a fixed
        /// share of the width: the left edge for left-aligned text, the right
        /// edge for text pinned to the right. Everything else (the far edge,
        /// the spaces between items, edges wider than a fifth) shares the free
        /// space in proportion, so a translation longer than its source can
        /// run on instead of wrapping early.
        func isFixedIndent(_ index: Int) -> Bool {
            guard let first = gaps.first, let last = gaps.last, gaps.count >= 2,
                  !(items.count == 1 && items[0].align == .center) else { return false }
            let limit = ScreenLayout.fixedIndentLimit
            if index == 0 { return first < limit }
            // Pinned to the right: a wide space on the left, little on the right.
            if index == gaps.count - 1 { return last < limit && first >= limit }
            return false
        }
    }

    static let fixedIndentLimit = 0.2

    var rows: [Row]

    /// nil when the blocks carry too little geometry to rebuild the screen:
    /// typed text, vision mode, vertical writing or results saved before 1.3.
    static func make(_ blocks: [ReadingBlock]) -> ScreenLayout? {
        let boxed = blocks.compactMap { block -> OCRTextBox? in
            guard let box = block.sourceBox, box.isValid else { return nil }
            return box
        }
        guard blocks.count >= 2, boxed.count * 5 >= blocks.count * 4,
              !blocks.contains(where: { $0.sourceVertical == true }) else { return nil }
        let left = boxed.map(\.x).min()!, right = boxed.map { $0.x + $0.width }.max()!
        let width = max(right - left, 0.2)
        // The body size is the line height that carries most of the text, not
        // the median piece: a timeline has more counters than posts.
        let weighted = blocks.compactMap { block -> (Double, Int)? in
            NumberedLines.lineHeight(block).map { ($0, max(1, block.text.count)) }
        }.sorted { $0.0 < $1.0 }
        let total = weighted.reduce(0) { $0 + $1.1 }
        var running = 0
        let unit = max(0.002, weighted.first(where: { running += $0.1; return running * 2 >= total })?.0 ?? 0.02)

        var rows: [Row] = []
        var pending: [ReadingBlock] = []
        var previousBottom: Double?

        func space(above top: Double?) -> Double {
            guard let top, let bottom = previousBottom, !rows.isEmpty else { return 0 }
            let lines = max(0, bottom - top) / unit
            switch lines {
            case ..<0.45: return 0.1
            case ..<1.0: return 0.35
            case ..<2.0: return 0.65
            default: return 1.0
            }
        }
        func scale(_ block: ReadingBlock) -> Double {
            // Icons read as a symbol keep the reading size.
            guard block.text.rangeOfCharacter(from: .alphanumerics) != nil,
                  let height = NumberedLines.lineHeight(block) else { return 1 }
            // Box heights are a noisy measure of type size (descenders, mixed
            // scripts), so only clearly larger or smaller text changes size.
            let ratio = height / unit
            if ratio < 0.8 { return 0.85 }
            if ratio > 1.18 { return (min(1.35, ratio) * 100).rounded() / 100 }
            return 1
        }
        func flush() {
            guard !pending.isEmpty else { return }
            let boxes = pending.compactMap(\.sourceBox)
            let top = boxes.map { $0.y + $0.height }.max()
            let spaceBefore = space(above: top)
            if pending.count == 1, pending[0].sourceBox == nil {
                rows.append(Row(items: [Item(block: pending[0], scale: 1, align: .leading)], gaps: [0, 0], spaceBefore: rows.isEmpty ? 0 : 0.3))
            } else {
                let sorted = pending.sorted { ($0.sourceBox?.x ?? 0) < ($1.sourceBox?.x ?? 0) }
                var gaps: [Double] = []
                var edge = left
                for block in sorted {
                    let box = block.sourceBox!
                    gaps.append(Self.share(box.x - edge, of: width))
                    edge = max(edge, box.x + box.width)
                }
                gaps.append(Self.share(right - edge, of: width))
                var items = sorted.map { Item(block: $0, scale: scale($0), align: .leading) }
                if items.count >= 3 {
                    // A row of counts or tabs is one size on the screen.
                    let sizes = items.map(\.scale).sorted()
                    for index in items.indices { items[index].scale = sizes[sizes.count / 2] }
                }
                if items.count > 1, gaps[gaps.count - 1] < 0.05, gaps[gaps.count - 2] > 0.08 {
                    // A value or count pinned to the right edge stays right-aligned.
                    items[items.count - 1].align = .trailing
                }
                rows.append(Row(items: items, gaps: gaps, spaceBefore: spaceBefore))
            }
            if let bottom = boxes.map(\.y).min() { previousBottom = bottom }
            pending = []
        }

        for block in blocks {
            let table = block.kind == .tableHeader || block.kind == .tableRow
            if table {
                flush()
                if let last = rows.last, last.isTable {
                    rows[rows.count - 1].items.append(Item(block: block, scale: 1, align: .leading))
                } else {
                    let top = block.sourceBox.map { $0.y + $0.height }
                    rows.append(Row(items: [Item(block: block, scale: 1, align: .leading)], gaps: [], spaceBefore: space(above: top)))
                }
                if let box = block.sourceBox { previousBottom = box.y }
                continue
            }
            guard let box = block.sourceBox, box.isValid else {
                flush(); pending = [block]; flush(); continue
            }
            if !pending.isEmpty, Self.beside(box, block, pending) { pending.append(block) }
            else { flush(); pending = [block] }
        }
        flush()
        // Centred titles and timestamps: about as much space on both sides,
        // and not starting at a left margin other rows share (a left-aligned
        // line can happen to end near the mirror of its indent).
        var margins: [Int: Int] = [:]
        for row in rows where !row.isTable && row.gaps.count >= 2 {
            margins[Int((row.gaps[0] * 100).rounded()), default: 0] += 1
        }
        for index in rows.indices where !rows[index].isTable && rows[index].items.count == 1 && rows[index].gaps.count == 2 {
            let lead = rows[index].gaps[0], trail = rows[index].gaps[1]
            let key = Int((lead * 100).rounded())
            let shared = (key - 1...key + 1).reduce(0) { $0 + margins[$1, default: 0] } - 1
            if lead > 0.1, trail > 0.1, abs(lead - trail) < 0.06, shared < 2 { rows[index].items[0].align = .center }
        }
        return rows.isEmpty ? nil : ScreenLayout(rows: rows)
    }

    /// A piece joins the row when it overlaps the row vertically by at least
    /// half a line and does not sit in the same column as a piece already in it.
    private static func beside(_ box: OCRTextBox, _ block: ReadingBlock, _ row: [ReadingBlock]) -> Bool {
        let boxes = row.compactMap(\.sourceBox)
        guard boxes.count == row.count else { return false }
        let top = boxes.map { $0.y + $0.height }.max()!, bottom = boxes.map(\.y).min()!
        let line = min(NumberedLines.lineHeight(block) ?? box.height,
                       row.compactMap(NumberedLines.lineHeight).min() ?? box.height)
        let overlap = min(top, box.y + box.height) - max(bottom, box.y)
        guard overlap >= line * 0.5 else { return false }
        return !boxes.contains { other in
            let shared = min(other.x + other.width, box.x + box.width) - max(other.x, box.x)
            return shared > min(other.width, box.width) * 0.3
        }
    }

    private static func share(_ value: Double, of width: Double) -> Double {
        (min(1, max(0, value / width)) * 1000).rounded() / 1000
    }
}

/// Pairs each piece of a translation with its source, for 逐行对照原文.
enum OriginalPairing {
    struct Pair: Equatable {
        var original: String?
        var translation: String
    }

    /// The source text to show above a block's translation, or nil when it
    /// would only repeat it (numbers, handles, names left as they are).
    static func original(of block: ReadingBlock) -> String? {
        guard let original = block.original?.trimmingCharacters(in: .whitespacesAndNewlines), !original.isEmpty else { return nil }
        func key(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        let source = block.tableCells == nil ? original : original.replacingOccurrences(of: "\t", with: "　")
        return key(source) == key(block.text.replacingOccurrences(of: "\t", with: "　")) ? nil : source
    }

    /// For results without source blocks (typed text, older results): the
    /// source paragraphs beside the translated ones when both have the same
    /// count, otherwise nil and the caller shows the source after the text.
    static func paragraphs(original: String, translated: String) -> [Pair]? {
        let sources = ReadingBlock.plainText(original).map(\.text)
        let targets = ReadingBlock.plainText(translated).map(\.text)
        guard !sources.isEmpty, sources.count == targets.count else { return nil }
        return zip(sources, targets).map { source, target in
            Pair(original: source.filter { !$0.isWhitespace } == target.filter { !$0.isWhitespace } ? nil : source, translation: target)
        }
    }
}

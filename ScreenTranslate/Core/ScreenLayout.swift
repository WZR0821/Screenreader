import Foundation

/// The compact reading layout for a screenshot (1.5.1). 1.5.0 rebuilt the
/// screen's own positions, sizes and indents without the screenshot behind
/// them, and that read as clutter: sizes jumped, narrow columns wrapped every
/// few characters and one screen ran to two. Now everything is one size from
/// one left edge. Pieces that sit side by side on the screen share a line,
/// separated by a fixed space; consecutive rows whose columns line up become
/// an even grid; and the space between rows has three steps only.
struct ScreenLayout: Equatable {
    enum Spacing: Equatable { case tight, small, section }

    enum Kind: Equatable {
        /// Pieces on one visual row, in order, wrapping as whole pieces.
        case line
        /// Rows of the same number of pieces whose columns line up on the
        /// screen; `blocks` holds the cells row by row.
        case grid(columns: Int)
        /// A table recognised from the screenshot, kept as a table.
        case table
    }

    struct Row: Equatable {
        var kind: Kind
        var blocks: [ReadingBlock]
        /// Space above the row; ignored for the first row.
        var spaceBefore: Spacing
        var isTable: Bool { kind == .table }
        var columns: Int { if case .grid(let columns) = kind { return columns }; return 1 }

        func topPadding(reader: ReaderPreferences, scale: Double = 1) -> Double {
            let em = reader.fontSize * scale
            let spacingScale = min(1.8, max(0.5, reader.paragraphSpacing / 14))
            switch spaceBefore {
            case .tight: return em * 0.12
            case .small: return em * 0.5 * spacingScale
            case .section: return em * 0.95 * spacingScale
            }
        }
    }

    var rows: [Row]

    /// Tolerance, as a share of the screen width, for two pieces to count as
    /// the same column (by left edge or by centre).
    static let columnTolerance = 0.05

    /// nil when the blocks carry too little geometry to read the screen's
    /// rows: typed text, vision mode, vertical writing or results saved
    /// before 1.3.
    static func make(_ blocks: [ReadingBlock]) -> ScreenLayout? {
        let boxed = blocks.filter { $0.sourceBox?.isValid == true }
        guard blocks.count >= 2, boxed.count * 5 >= blocks.count * 4,
              !blocks.contains(where: { $0.sourceVertical == true }) else { return nil }
        // The body size is the line height that carries most of the text, not
        // the median piece: a timeline has more counters than posts.
        let weighted = blocks.compactMap { block -> (Double, Int)? in
            NumberedLines.lineHeight(block).map { ($0, max(1, block.text.count)) }
        }.sorted { $0.0 < $1.0 }
        let total = weighted.reduce(0) { $0 + $1.1 }
        var running = 0
        let unit = max(0.002, weighted.first(where: { running += $0.1; return running * 2 >= total })?.0 ?? 0.02)

        // 1. Visual rows, and tables kept whole.
        var lines: [(blocks: [ReadingBlock], table: Bool)] = []
        var pending: [ReadingBlock] = []
        func flush() {
            let kept = trimmedSymbols(pending.sorted { ($0.sourceBox?.x ?? 0) < ($1.sourceBox?.x ?? 0) })
            if !kept.isEmpty { lines.append((kept, false)) }
            pending = []
        }
        for block in blocks {
            if block.kind == .tableHeader || block.kind == .tableRow {
                flush()
                if let last = lines.last, last.table { lines[lines.count - 1].blocks.append(block) }
                else { lines.append(([block], true)) }
                continue
            }
            guard let box = block.sourceBox, box.isValid else {
                flush(); pending = [block]; flush(); continue
            }
            if !pending.isEmpty, beside(box, block, pending) { pending.append(block) }
            else { flush(); pending = [block] }
        }
        flush()

        // 2. Rows whose columns line up become one grid; spacing from the screen.
        var rows: [Row] = []
        var previousBottom: Double?
        var index = 0
        while index < lines.count {
            var end = index
            if !lines[index].table {
                while end + 1 < lines.count, !lines[end + 1].table, columnsMatch(lines[end].blocks, lines[end + 1].blocks) { end += 1 }
            }
            let group = lines[index...end]
            let members = group.flatMap(\.blocks)
            let boxes = members.compactMap(\.sourceBox)
            let top = boxes.map { $0.y + $0.height }.max()
            let kind: Kind = group.first!.table ? .table : (end > index ? .grid(columns: group.first!.blocks.count) : .line)
            rows.append(Row(kind: kind, blocks: members, spaceBefore: spacing(from: previousBottom, to: top, unit: unit)))
            if let bottom = boxes.map(\.y).min() { previousBottom = bottom }
            index = end + 1
        }
        return rows.isEmpty ? nil : ScreenLayout(rows: rows)
    }

    /// Lone icons read as a symbol ("•", "=", ">") carry nothing to read. One
    /// between two pieces of text (an arrow between two stations) stays.
    private static func trimmedSymbols(_ row: [ReadingBlock]) -> [ReadingBlock] {
        func symbol(_ block: ReadingBlock) -> Bool {
            block.tableCells == nil && block.text.rangeOfCharacter(from: .alphanumerics) == nil
        }
        var row = row
        while let first = row.first, symbol(first) { row.removeFirst() }
        while let last = row.last, symbol(last) { row.removeLast() }
        return row
    }

    private static func spacing(from bottom: Double?, to top: Double?, unit: Double) -> Spacing {
        guard let bottom else { return .tight }
        guard let top else { return .small }
        let lines = max(0, bottom - top) / unit
        if lines >= 2.6 { return .section }
        if lines >= 0.9 { return .small }
        return .tight
    }

    /// Two rows line up when they hold the same number of pieces (at least
    /// two) and each piece starts, or is centred, where the one above it is.
    static func columnsMatch(_ upper: [ReadingBlock], _ lower: [ReadingBlock]) -> Bool {
        guard upper.count == lower.count, upper.count >= 2 else { return false }
        return zip(upper, lower).allSatisfy { a, b in
            guard let p = a.sourceBox, let q = b.sourceBox else { return false }
            let left = abs(p.x - q.x), centre = abs((p.x + p.width / 2) - (q.x + q.width / 2))
            return min(left, centre) <= columnTolerance
        }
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
}

/// Keep the same rows for both states of the shortcut's 对照原文 button.
/// Plain text and vertical writing lack horizontal geometry. Preserve their
/// reading order, heading styles, field values and contiguous table rows.
struct CardReadingLayout {
    let rows: [ScreenLayout.Row]
    let compact: Bool
    let canCompare: Bool
    let visual: Bool

    init(_ result: TranslationResult) {
        visual = result.imageMode == .visual || result.mode == .visual
        let blocks = result.blocks ?? []
        if !visual, let layout = ScreenLayout.make(blocks) {
            rows = layout.rows
            compact = true
        } else {
            compact = false
            var flow: [ScreenLayout.Row] = []
            let parts: [ReadingBlock]
            if !visual, !blocks.isEmpty, blocks.contains(where: { $0.original != nil }) {
                parts = blocks
            } else if !visual, let groups = OriginalPairing.paragraphs(original: result.original, translated: result.translated) {
                parts = groups.enumerated().map { index, pair in
                    ReadingBlock(id: index + 1, text: pair.translation, original: pair.original)
                }
            } else {
                // Explanations and unmatched paragraphs have no trustworthy line mapping.
                let source = !visual || result.visualOCR == true ? result.original : nil
                parts = [.init(id: 1, text: result.translated, original: source)]
            }
            for block in parts {
                if block.tableCells != nil, flow.last?.isTable == true {
                    flow[flow.count - 1].blocks.append(block)
                } else {
                    flow.append(.init(kind: block.tableCells == nil ? .line : .table,
                                      blocks: [block], spaceBefore: .small))
                }
            }
            rows = flow
        }
        canCompare = rows.contains { row in row.blocks.contains { OriginalPairing.original(of: $0) != nil } }
    }

    func lines(for block: ReadingBlock, paired: Bool) -> [OriginalPairing.Pair] {
        let pair = OriginalPairing.Pair(original: paired ? OriginalPairing.original(of: block) : nil, translation: block.text)
        return visual || block.tableCells != nil ? [pair] : OriginalPairing.lines(in: pair)
    }
}

/// Pairs each piece of a translation with its source, for 对照原文.
enum OriginalPairing {
    struct Pair: Equatable {
        var original: String?
        var translation: String
    }

    /// Never zip unequal counts. A merged translation stays with its entire source.
    static func lines(in pair: Pair) -> [Pair] {
        guard let original = pair.original else { return [pair] }
        let sources = original.split(whereSeparator: \.isNewline)
        let targets = pair.translation.split(whereSeparator: \.isNewline)
        guard sources.count > 1, sources.count == targets.count else { return [pair] }
        return zip(sources, targets).map { source, target in
            Pair(original: source.filter { !$0.isWhitespace } == target.filter { !$0.isWhitespace } ? nil : String(source),
                 translation: String(target))
        }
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

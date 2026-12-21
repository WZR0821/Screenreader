import Foundation

/// Quick mode's block protocol for screenshots: one tagged line per piece of
/// the screen. It costs a few tokens per piece (professional mode's JSON costs
/// several times more) and keeps every translation paired with its source
/// piece, so the reader can rebuild the screen's arrangement and show the
/// original line by line. It is lenient, as quick mode must be: a piece the
/// model leaves empty is folded into the piece it continues, and a reply that
/// ignores the tags falls back to plain text instead of failing.
struct NumberedLines {
    let source: [ReadingBlock]

    init(_ blocks: [ReadingBlock]) { source = blocks }

    static let instructions = """
    NUMBERED LINE PROTOCOL (takes precedence over the line-break advice above): every input line that starts with a tag such as [3] is one piece of the screen, in reading order; an untagged line continues the piece above it. Reply with the same tags in the same order, one per piece, written as "[n] translation", and nothing else: no introduction, no notes. Keep each translation under its own tag and never move words, names or numbers to another tag. When one sentence runs on into the next tag, translate it whole under the first tag and leave the following tag empty ("[n]" alone). Copy numbers, handles and names that need no translation under their tag.
    """

    /// 2.3, 识图: the translation goes back onto the picture, so it should
    /// fit there and suit what the picture shows.
    static let overlayInstructions = """
    PICTURE OVERLAY: each translation is drawn back onto the picture in place of its source piece. Read all the pieces together first to tell what the picture is (an app screen, a menu, a sign, a chat, a document) and choose the wording that fits that scene. Keep each translation about as long as its source; buttons, tabs, labels, prices and signs get the shortest natural wording.
    """

    func requestText() -> String {
        source.enumerated().map { index, block in
            let lines = block.text.components(separatedBy: "\n").enumerated().map { offset, line in
                // A continuation line that looks like a tag must not start a new piece.
                offset == 0 ? line : line.replacingOccurrences(of: #"^(\s*)\[(?=\d)"#, with: "$1［", options: .regularExpression)
            }
            return "[\(index + 1)] " + lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// One block per source piece, in source order, carrying the source text
    /// and geometry. A piece the reply skipped or left empty has empty text
    /// (see `folded`). nil when the reply does not follow the protocol well
    /// enough to trust the pairing; the caller then keeps the plain text.
    func restoreBlocks(_ output: String) -> [ReadingBlock]? {
        guard !source.isEmpty else { return nil }
        var texts = [String?](repeating: nil, count: source.count)
        var current: Int?
        var tagged = false
        let padding = CharacterSet.whitespaces.subtracting(.init(charactersIn: "\t"))
        for raw in output.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: padding)
            if let (id, rest) = Self.tag(line) {
                tagged = true
                guard (1...source.count).contains(id) else { current = nil; continue }
                current = id - 1
                let value = rest.trimmingCharacters(in: source[id - 1].tableCells == nil ? .whitespaces : padding)
                if let existing = texts[id - 1], !existing.isEmpty {
                    if !value.isEmpty { texts[id - 1] = existing + "\n" + value }
                } else { texts[id - 1] = value }
            } else if let index = current, !line.isEmpty {
                let existing = texts[index] ?? ""
                texts[index] = existing.isEmpty ? line : existing + "\n" + line
            }
        }
        let answered = texts.compactMap { $0 }
        // Most pieces must carry their tag; otherwise the pairing is a guess.
        guard tagged, answered.count * 10 >= source.count * 7,
              answered.contains(where: { !$0.isEmpty }) else { return nil }
        return zip(source, texts).enumerated().map { index, pair in
            let (piece, text) = pair
            var block = ReadingBlock(id: index + 1,
                text: TranslationFormatting.professionalText(text ?? "", source: piece.text, kind: piece.kind),
                kind: piece.kind, original: piece.text)
            block.copyGeometry(from: piece)
            return block
        }
    }

    /// The reply with its tags removed, for the plain-text fallback and for
    /// the streaming preview.
    static func plainText(_ output: String) -> String {
        output.components(separatedBy: "\n").compactMap { raw -> String? in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let (_, rest) = tag(line) else { return line }
            let value = rest.trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Resolves the pieces the model left empty. A piece that continues the
    /// piece before it (no sentence end, right below it or beside it) joins
    /// that piece: its source text is appended and the box grows. Anything
    /// else keeps its source text untranslated, so nothing on the screen is
    /// silently lost. Blocks are renumbered from 1.
    static func folded(_ blocks: [ReadingBlock]) -> [ReadingBlock] {
        var result: [ReadingBlock] = []
        for block in blocks {
            let empty = block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard empty else { result.append(block); continue }
            let table = block.kind == .tableHeader || block.kind == .tableRow
            if !table, let last = result.last, last.tableCells == nil, continues(last, with: block) {
                absorb(block, into: &result[result.count - 1])
            } else {
                var kept = block
                kept.text = block.original ?? ""
                if !kept.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(kept) }
            }
        }
        for index in result.indices { result[index].id = index + 1 }
        return result
    }

    private static func continues(_ previous: ReadingBlock, with piece: ReadingBlock) -> Bool {
        guard let before = previous.original?.trimmingCharacters(in: .whitespacesAndNewlines),
              let last = before.last, !"。！？.!?".contains(last) else { return false }
        guard let upper = previous.sourceBox, let lower = piece.sourceBox else { return true }
        let line = max(0.004, min(lineHeight(previous) ?? upper.height, lineHeight(piece) ?? lower.height))
        let vertical = min(upper.y + upper.height, lower.y + lower.height) - max(upper.y, lower.y)
        if vertical > line * 0.5 { return true } // beside it on the same row
        let gap = upper.y - (lower.y + lower.height)
        let horizontal = min(upper.x + upper.width, lower.x + lower.width) - max(upper.x, lower.x)
        return gap > -line * 0.5 && gap < line * 1.5 && horizontal > 0
    }

    private static func absorb(_ piece: ReadingBlock, into block: inout ReadingBlock) {
        let sameRow: Bool = {
            guard let a = block.sourceBox, let b = piece.sourceBox else { return false }
            let line = min(lineHeight(block) ?? a.height, lineHeight(piece) ?? b.height)
            let lastLineBottom = a.y
            return min(lastLineBottom + line, b.y + b.height) - max(lastLineBottom, b.y) > line * 0.5
        }()
        block.original = (block.original ?? "") + (sameRow ? " " : "\n") + (piece.original ?? "")
        guard let box = piece.sourceBox else { return }
        block.sourceBox = block.sourceBox.map { $0.union(box) } ?? box
        block.sourceLineCount = (block.sourceLineCount ?? 1) + (sameRow ? 0 : (piece.sourceLineCount ?? 1))
        block.sourceLineHeight = [block.sourceLineHeight, piece.sourceLineHeight].compactMap { $0 }.max()
        block.sourceCellBoxes = nil
    }

    static func lineHeight(_ block: ReadingBlock) -> Double? {
        if let height = block.sourceLineHeight, height.isFinite, height > 0 { return height }
        guard let box = block.sourceBox, box.isValid else { return nil }
        return box.height / Double(max(1, block.sourceLineCount ?? 1))
    }

    private static func tag(_ line: String) -> (Int, String)? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let digits = line[line.index(after: line.startIndex)..<close]
        guard (1...4).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let id = Int(digits) else { return nil }
        return (id, String(line[line.index(after: close)...]))
    }
}

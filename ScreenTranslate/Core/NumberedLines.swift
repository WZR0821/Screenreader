import Foundation

/// Quick mode's block protocol for screenshots: one tagged line per piece of
/// the screen. It costs a few tokens per piece (professional mode's JSON costs
/// several times more) and keeps every translation paired with its source
/// piece, so the reader can rebuild the screen's arrangement and show the
/// original line by line. It is lenient, as quick mode must be: a piece the
/// model leaves empty is asked for once more and otherwise shown as it was,
/// and a reply that ignores the tags falls back to plain text.
struct NumberedLines {
    let source: [ReadingBlock]

    init(_ blocks: [ReadingBlock]) { source = blocks }

    static let instructions = """
    NUMBERED LINE PROTOCOL (takes precedence over the line-break advice above): every input line that starts with a tag such as [3] is one piece of the screen, in reading order; an untagged line continues the piece above it. Reply with the same tags in the same order, one per piece, written as "[n] translation", and nothing else: no introduction, no notes. Keep each translation under its own tag and never move words, names or numbers to another tag. When one sentence runs on into the next tag, split its translation at the matching point, so that every tag has the meaning of its own words. Never leave a tag empty. Copy numbers, handles and names that need no translation under their tag.
    """

    /// 2.3, 识图: the translation goes back onto the picture, so it should
    /// fit there and suit what the picture shows.
    static let overlayInstructions = """
    PICTURE OVERLAY: each translation is drawn back onto the picture in place of its source piece. Read all the pieces together first to tell what the picture is (an app screen, a menu, a sign, a chat, a document) and choose the wording that fits that scene. Keep each translation about as long as its source; buttons, tabs, labels, prices and signs get the shortest natural wording.
    """

    func requestText(protecting files: ScreenFilenames = .init()) -> String {
        source.enumerated().map { index, block in
            let input = files.input(block.text, id: index + 1)
            let lines = input.components(separatedBy: "\n").enumerated().map { offset, line in
                // A continuation line that looks like a tag must not start a new piece.
                offset == 0 ? line : line.replacingOccurrences(of: #"^(\s*)\[(?=\d)"#, with: "$1［", options: .regularExpression)
            }
            return "[\(index + 1)] " + lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// One block per source piece, in source order, carrying the source text
    /// and geometry. A piece the reply skipped or left empty has empty text
    /// (see `completed`). nil when the reply does not follow the protocol well
    /// enough to trust the pairing; the caller then keeps the plain text.
    func restoreBlocks(_ output: String, filenames: ScreenFilenames = .init(), allowGaps: Bool = false) -> [ReadingBlock]? {
        guard !source.isEmpty else { return nil }
        var texts = [String?](repeating: nil, count: source.count)
        var current: Int?
        var tagged = false
        var monotone = true, lastID = 0
        let padding = CharacterSet.whitespaces.subtracting(.init(charactersIn: "\t"))
        for raw in output.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: padding)
            if let (id, rest) = Self.tag(line) {
                tagged = true
                if id <= lastID || !(1...source.count).contains(id) { monotone = false }
                lastID = id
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
        // Some replies put prose before the first marker on the same
        // line. Preserve it only when every row still has its own, ordered
        // marker. A stray [1] in prose cannot repair an ambiguous mapping.
        if allowGaps, tagged, monotone, texts[0] == nil,
           texts.dropFirst().allSatisfy({ $0 != nil }) {
            let rows = output.components(separatedBy: "\n").filter { !Self.isBlank($0) }
            if rows.count == source.count, let first = rows.first,
               let token = first.range(of: " [1] "),
               first[..<token.lowerBound].contains(where: { !$0.isWhitespace }),
               !first[token.upperBound...].isEmpty,
               !first[token.upperBound...].contains("[1]"),
               !first[..<token.lowerBound].contains("[1]") {
                texts[0] = first.replacingCharacters(in: token, with: " ")
            }
        }
        let answered = texts.compactMap { $0 }
        // Allow sparse replies only for unambiguous IDs. Missing rows are
        // repaired in one batch or retained as visibly incomplete originals.
        if allowGaps && tagged && !monotone { return nil }
        guard tagged, allowGaps || (answered.count * 10 >= source.count * 7 &&
            answered.contains(where: { !$0.isEmpty })) else { return nil }
        return zip(source, texts).enumerated().map { index, pair in
            let (piece, text) = pair
            let restored = filenames.restored(text ?? "", id: index + 1)
            let finalText = piece.place?.codeVerbatim == true
                ? piece.text
                : TranslationFormatting.professionalText(restored ?? "", source: piece.text, kind: piece.kind)
            var block = ReadingBlock(id: index + 1,
                text: finalText,
                kind: piece.kind, original: piece.text)
            block.copyGeometry(from: piece)
            if restored == nil && piece.place?.codeVerbatim != true { block.untranslated = true }
            if !Self.validShape(of: block, source: piece) {
                block.text = ""
                block.missingLine = true
            }
            return block
        }
    }

    private static func validShape(of block: ReadingBlock, source: ReadingBlock) -> Bool {
        guard let before = source.tableCells, let after = block.tableCells else { return true }
        return before.count == after.count && zip(before, after).allSatisfy { $0.isEmpty == $1.isEmpty }
    }

    static func missingWarning(for blocks: [ReadingBlock]) -> String? {
        let missing = blocks.filter { $0.untranslated == true && $0.missingLine == true }.map { String($0.id) }
        guard !missing.isEmpty else { return nil }
        return "第 \(missing.joined(separator: "、")) 段未完整翻译，已保留原文。"
    }

    /// If uncertain, retain source geometry instead of joining unmatched
    /// translations into a complete-looking reply.
    func needsFallbackBlocks(_ output: String) -> Bool {
        let rows = output.components(separatedBy: "\n").filter { !Self.isBlank($0) }
        // A provider can return a single continuous translation instead of
        // line pairs. Keep that prose intact, without guessing any geometry.
        return (rows.count != 1 && rows.count != source.count) || source.contains { $0.tableCells != nil }
            || rows.contains { Self.tag($0.trimmingCharacters(in: .whitespaces)) != nil }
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

    /// A filename check needs a retryable source block even if the model
    /// ignored the numbering. Do not guess boundaries across merged lines.
    func fallbackBlocks(_ output: String, filenames: ScreenFilenames = .init()) -> [ReadingBlock] {
        let rows = output.components(separatedBy: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
        let aligned = rows.count == source.count && !rows.contains { Self.tag($0.trimmingCharacters(in: .whitespaces)) != nil }
        return source.enumerated().map { index, piece in
            var block = ReadingBlock(id: index + 1, text: piece.text, kind: piece.kind, original: piece.text)
            block.copyGeometry(from: piece)
            guard piece.place?.codeVerbatim != true else { return block }
            if aligned, let value = filenames.unpaired(rows[index], row: index + 1) {
                block.text = TranslationFormatting.professionalText(value, source: piece.text, kind: piece.kind)
            } else if !LocalTranslationPlan.passthrough(piece.text) {
                if !filenames.protects(row: index + 1) { block.text = ""; block.missingLine = true }
                else { block.untranslated = true }
            }
            if !Self.validShape(of: block, source: piece) {
                block.text = ""
                block.missingLine = true
            }
            return block
        }
    }

    /// The pieces the reply left empty, to ask for once more. Numbers need no
    /// translation; they are shown as they were.
    static func unanswered(_ blocks: [ReadingBlock]) -> [Int] {
        blocks.indices.filter { index in
            let block = blocks[index]
            guard isBlank(block.text), let original = block.original, block.place?.codeVerbatim != true else { return false }
            return block.missingLine == true || !LocalTranslationPlan.passthrough(original)
        }
    }

    /// Whatever is still empty keeps its source text, so nothing on the screen
    /// is silently lost. Every piece stays by itself (3.0.0 (54)): joined to
    /// the one before, a line lost its place. Blocks are numbered from 1.
    static func completed(_ blocks: [ReadingBlock]) -> [ReadingBlock] {
        var result: [ReadingBlock] = []
        for var block in blocks {
            if isBlank(block.text) {
                block.text = block.original ?? ""
                if block.place?.codeVerbatim != true, block.untranslated != true,
                   block.missingLine == true || !LocalTranslationPlan.passthrough(block.text) {
                    block.untranslated = true
                    block.missingLine = true
                }
            } else if block.untranslated != true { block.missingLine = nil }
            block.checkNumbers = ProfessionalLayout.hasNumberMismatch(block) ? true : nil
            guard !isBlank(block.text) else { continue }
            block.id = result.count + 1
            result.append(block)
        }
        return result
    }

    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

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

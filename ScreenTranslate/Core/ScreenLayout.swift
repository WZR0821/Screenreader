import Foundation

/// The translation of a screenshot, set the way the screen itself is (3.0.0
/// (54)): every text on its own line, with the source above it when asked
/// for. The popup, the app and the full page draw the same pieces.
struct ScreenLayout: Equatable {
    struct ListParts: Equatable {
        var marker: String
        var body: String
        var checked: Bool
    }

    /// List item split for both single-language and paired modes so the marker
    /// occupies its own column once and original + translation share one left edge.
    struct PairedListParts: Equatable {
        var marker: String
        var originalBody: String?
        var translatedBody: String
        var checked: Bool
    }

    /// Longest unbroken ASCII word in `text`, used to prevent mid-word breaks in narrow columns.
    static func longestEnglishWord(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9'’]*"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        var best: String? = nil
        var bestUnits = 0.0
        for match in regex.matches(in: text, range: range) {
            guard let r = Range(match.range, in: text) else { continue }
            let word = String(text[r])
            // Avoid locking an entire container on an ultra-long identifier/URL slug.
            guard word.count <= 20 else { continue }
            let u = estimatedLatinWordUnits(word)
            if u > bestUnits {
                bestUnits = u
                best = word
            }
        }
        return best
    }

    /// Conservative width estimate in `em` units for an unbroken ASCII word in SF Pro.
    static func estimatedLatinWordUnits(_ word: String, monospaced: Bool = false, bold: Bool = false) -> Double {
        if monospaced { return Double(word.count) * 0.64 + 0.15 }
        var sum = 0.0
        for ch in word {
            switch ch {
            case "i", "l", "j", "f", "t", "I", "1", "'", "’": sum += 0.36
            case "r": sum += 0.42
            case "m", "w": sum += 0.86
            case "M", "W": sum += 0.94
            case "A"..."Z": sum += 0.72
            default: sum += 0.58
            }
        }
        return sum * (bold ? 1.06 : 1.0) + 0.22
    }

    /// Splits a leading list marker («•», «・», «- », «①», «1.», «(1)», «☑», «☐», «✓», …)
    /// so wrapped lines hang cleanly under the text instead of the symbol.
    static func listParts(of text: String) -> ListParts? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let patterns: [(String, Bool)] = [
            (#"^([☑✓✔✅■]|\[[xX]\])\s+(.+)$"#, true),
            (#"^([☑✓✔✅■])(\S.*)$"#, true),
            (#"^([☐□]|\[\s?\])\s+(.+)$"#, false),
            (#"^([☐□])(\S.*)$"#, false),
            (#"^([•●▪◦‣・])\s*(.+)$"#, false),
            (#"^(-\s+)(.+)$"#, false),
            (#"^([①-⑳])\s*(.+)$"#, false),
            (#"^([\(（][0-9０-９]{1,2}[\)）])\s*(.+)$"#, false),
            (#"^([0-9０-９]{1,2}[.)、．])(?![0-9０-９])\s*(.+)$"#, false),
            (#"^([\(（]?[A-Ha-h][.)、．\)）])\s+(.+)$"#, false),
            (#"^((?i:STEP)\s*\.?\s*[0-9]{1,2}|(?:步骤|手順|ステップ|단계)\s*[0-9]{1,2})\s+(.+)$"#, false)
        ]
        for (pattern, checked) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
                  let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                  let markRange = Range(match.range(at: 1), in: trimmed),
                  let bodyRange = Range(match.range(at: 2), in: trimmed) else { continue }
            let marker = trimmed[markRange].trimmingCharacters(in: .whitespaces)
            let body = trimmed[bodyRange].trimmingCharacters(in: .whitespaces)
            guard !marker.isEmpty, !body.isEmpty else { continue }
            return ListParts(marker: marker, body: body, checked: checked)
        }
        return nil
    }

    struct Piece: Equatable {
        var block: ReadingBlock
        var text: String
        /// The source, when it says something else than the translation.
        var original: String?
        var place: ScreenPlace
        /// The first piece of its block: older results keep a row's cells in one.
        var leads = true
        /// How many pieces share this piece's visual row (filled by `ScreenLayout.init`).
        var rowColumnCount: Int = 1
        /// The amount in it may have been misread.
        var checksAmount: Bool { block.checkAmount == true && (block.place != nil || leads) }
        /// A message inside its bubble starts at the left on either side.
        var isBubble: Bool { place.page == .chat && place.boxed }
        var isPill: Bool { !isBubble && place.pill == true }
        var isBold: Bool { place.bold == true || place.heading == true || isPill || isPrice }
        var isHeading: Bool { place.heading == true }
        var isPrice: Bool { place.price == true }
        var isSection: Bool { place.section == true }
        var isStanza: Bool { place.stanza == true }
        var isMonospaced: Bool { place.monospaced == true }
        var isAccent: Bool { place.accent == true }
        var isStepNumber: Bool { place.page == .steps || place.region == .steps }
        var timeline: String? { place.timeline }
        var isTimelineNote = false
        var hasTimelineInset: Bool { timeline != nil || isTimelineNote }
        var listParts: ListParts? { isBubble || isPill || isMonospaced ? nil : ScreenLayout.listParts(of: text) }
        var edge: ScreenPlace.Edge { isBubble ? .left : place.edge }

        /// Rows with 5 or more columns never cram original text above the translation.
        func showsOriginal(paired: Bool) -> Bool {
            paired && original != nil && rowColumnCount < 5
        }

        /// Secondary / quiet text stays grey whenever no original text is shown above it.
        func rendersQuiet(paired: Bool) -> Bool {
            place.quiet && !showsOriginal(paired: paired)
        }

        /// List marker separated once for both single-language and paired rendering,
        /// stripping duplicated leading markers from the original so original & translation
        /// share one clean left edge.
        func pairedListParts(paired: Bool) -> PairedListParts? {
            guard !isBubble, !isPill, !isMonospaced else { return nil }
            let showOrig = showsOriginal(paired: paired)
            let trParts = ScreenLayout.listParts(of: text)
            let srcParts = showOrig ? original.flatMap { ScreenLayout.listParts(of: $0) } : nil
            if let tr = trParts {
                var origBody: String? = showOrig ? (srcParts?.body ?? original) : nil
                if let ob = origBody, ob.filter({ !$0.isWhitespace }) == tr.body.filter({ !$0.isWhitespace }) {
                    origBody = nil
                }
                return PairedListParts(marker: tr.marker, originalBody: origBody, translatedBody: tr.body, checked: tr.checked)
            }
            if let src = srcParts {
                let origBody = src.body.filter({ !$0.isWhitespace }) == text.filter({ !$0.isWhitespace }) ? nil : src.body
                return PairedListParts(marker: src.marker, originalBody: origBody, translatedBody: text, checked: src.checked)
            }
            return nil
        }

        /// Minimum width in `em` units for the longest unbroken English word in this piece.
        func minWordUnits(paired: Bool) -> Double {
            let mono = isMonospaced && !isPrice
            let trText = listParts?.body ?? text
            var units = ScreenLayout.longestEnglishWord(in: trText).map {
                ScreenLayout.estimatedLatinWordUnits($0, monospaced: mono, bold: isBold)
            } ?? 0
            if showsOriginal(paired: paired), let orig = original {
                let srcText = pairedListParts(paired: true)?.originalBody ?? orig
                if let w = ScreenLayout.longestEnglishWord(in: srcText) {
                    units = max(units, ScreenLayout.estimatedLatinWordUnits(w, monospaced: false, bold: false) * 0.82)
                }
            }
            if let list = pairedListParts(paired: paired) {
                let markerEm = (isStepNumber && list.marker.count > 2 ? 2.6 : 1.15) + 0.5
                units = units > 0 ? units + markerEm : 0
            }
            return units
        }

        func extraFlowWidth(paired: Bool) -> Double {
            var w = isBubble ? 24.0 : (isPill ? 28.0 : 0.0)
            if hasTimelineInset { w += 16.0 }
            if showsOriginal(paired: paired) && pairedListParts(paired: paired) == nil { w += 8.0 }
            return w
        }
    }

    var pieces: [Piece]
    var page: ScreenPlace.Page { pieces.first?.place.page ?? .plain }
    /// Index of the time below a tracking date. Keep both pieces (and their
    /// source anchors) even though they share one cell beside the status.
    let stackedClocks: [Int: Int]

    init(pieces: [Piece]) {
        var counts: [Int: Int] = [:]
        for p in pieces { counts[p.place.row, default: 0] += 1 }
        self.pieces = pieces.map { p in
            var copy = p
            copy.rowColumnCount = counts[p.place.row] ?? 1
            if p.timeline == nil, let above = p.place.above, pieces.indices.contains(above) {
                let parent = pieces[above]
                copy.isTimelineNote = parent.timeline != nil && parent.place.line == p.place.line
            }
            return copy
        }
        var clocks = [Int: Int]()
        for (i, time) in pieces.enumerated() where time.isMonospaced && time.place.quiet {
            guard let date = time.place.above, date >= 0, date + 1 < i,
                  pieces[date].isMonospaced, pieces[date].place.line == time.place.line,
                  pieces[date + 1].timeline != nil, pieces[date + 1].place.row == pieces[date].place.row,
                  (time.original ?? time.text).range(of: #"^\d{1,2}[:：]\d{2}$"#, options: .regularExpression) != nil
            else { continue }
            clocks[date] = i
        }
        stackedClocks = clocks
        if !clocks.isEmpty { alignStackedTimelines() }
    }

    /// A wrapped status can acquire both a separate OCR guide and the generic
    /// heading style. Resolve these on the display copies, before measuring
    /// either language, without changing the stored blocks or their anchors.
    private mutating func alignStackedTimelines() {
        var nodes: [Int] = []
        func align(_ nodes: [Int]) {
            guard nodes.contains(where: { stackedClocks[$0 - 1] != nil }) else { return }
            let lines = nodes.map { pieces[$0].place.line }.sorted()
            // Leave already clustered columns (within one guide step) alone.
            // Otherwise a single long status can squeeze its own guide to the left.
            let shared = lines[lines.count - 1] - lines[0] > 1 / ScreenFlow.Item.guidesPerWidth
            let median = lines[(lines.count - 1) / 2]
            for i in nodes {
                if shared { pieces[i].place.line = median }
                if pieces[i].timeline == "current" || pieces[i].timeline == "current-last" {
                    pieces[i].place.bold = true
                } else {
                    pieces[i].place.bold = nil
                    pieces[i].place.heading = nil
                }
            }
        }
        for i in pieces.indices where pieces[i].timeline != nil {
            nodes.append(i)
            if pieces[i].timeline == "last" || pieces[i].timeline == "current-last" {
                align(nodes)
                nodes.removeAll(keepingCapacity: true)
            }
        }
        if !nodes.isEmpty { align(nodes) }
        for i in pieces.indices where pieces[i].isTimelineNote {
            if let parent = pieces[i].place.above { pieces[i].place.line = pieces[parent].place.line }
        }
    }

    /// Screenshot text is set a little closer than an article.
    static let lineHeightReduction = 0.05

    var flow: ScreenFlow { flow(paired: false) }

    func flow(paired: Bool) -> ScreenFlow {
        ScreenFlow(items: pieces.map {
            .init(row: $0.place.row, edge: $0.place.edge, line: $0.place.line, far: $0.place.far, boxed: $0.place.boxed,
                  above: $0.place.above, ruled: $0.place.ruled, heading: $0.place.heading == true,
                  section: $0.place.section == true, stanza: $0.place.stanza == true, pill: $0.isPill,
                  timeline: $0.place.timeline, isTimelineNote: $0.isTimelineNote,
                  minWordUnits: $0.minWordUnits(paired: paired),
                  extraWidth: $0.extraFlowWidth(paired: paired))
        }, page: page, stackedClocks: stackedClocks)
    }

    /// The first `count` pieces, for a popup that cannot hold them all.
    func prefix(_ count: Int) -> ScreenLayout { ScreenLayout(pieces: Array(pieces.prefix(count))) }

    /// nil when the blocks do not say where they were on the screen: typed
    /// text, vision mode, vertical writing or results saved before 1.3.
    static func make(_ blocks: [ReadingBlock]) -> ScreenLayout? {
        guard blocks.count >= 2, !blocks.contains(where: { $0.sourceVertical == true }) else { return nil }
        if blocks.allSatisfy({ $0.place != nil }) { return placed(blocks) }
        let boxed = blocks.filter { $0.sourceBox?.isValid == true }
        return boxed.count * 5 >= blocks.count * 4 ? derived(boxed) : nil
    }

    private static func placed(_ blocks: [ReadingBlock]) -> ScreenLayout {
        let ordered = blocks.sorted { $0.place!.order < $1.place!.order }
        // A block may be missing; the places still count all of them.
        var position = [Int: Int]()
        for (index, block) in ordered.enumerated() { position[block.place!.order] = index }
        return ScreenLayout(pieces: ordered.map { block in
            var place = block.place!
            place.above = place.above.flatMap { position[$0] }
            return Piece(block: block, text: block.text, original: OriginalPairing.original(of: block), place: place)
        })
    }

    /// Results from before 3.0.0 (54): the same rules, applied to their boxes.
    private static func derived(_ blocks: [ReadingBlock]) -> ScreenLayout? {
        var parts: [(piece: Piece, box: OCRTextBox)] = []
        let blank = ScreenPlace(row: 0, edge: .left, line: 0, far: false, boxed: false, page: .plain)
        for block in blocks {
            guard let box = block.sourceBox else { continue }
            var texts = [block.text], sources = [OriginalPairing.original(of: block)], boxes = [box]
            if let cells = block.sourceCellBoxes, cells.allSatisfy(\.isValid) {
                if let values = block.tableCells, values.count == cells.count {
                    let originals = block.original?.components(separatedBy: "\t") ?? []
                    texts = values; boxes = cells
                    sources = values.indices.map { originals.count == values.count && originals[$0] != values[$0] ? originals[$0] : nil }
                } else if cells.count == 2, let field = block.fieldParts {
                    var original = block; original.text = block.original ?? ""
                    let source = original.fieldParts
                    texts = [field.label, field.value]; boxes = cells
                    sources = source.map { [$0.label == field.label ? nil : $0.label, $0.value == field.value ? nil : $0.value] } ?? [sources[0], nil]
                }
            }
            for index in texts.indices where texts[index].contains(where: { $0.isLetter || $0.isNumber }) {
                parts.append((Piece(block: block, text: texts[index], original: sources[index], place: blank, leads: index == 0), boxes[index]))
            }
        }
        guard !parts.isEmpty else { return nil }
        let result = ScreenArrangement.arrange(boxes: parts.map { part in
            let block = part.piece.block, lines = max(1, block.sourceLineCount ?? 1)
            // A cell of a row is one line, whatever its block says.
            let single = block.sourceCellBoxes != nil && part.box != block.sourceBox
            let height = single ? part.box.height : min(part.box.height, block.sourceLineHeight ?? part.box.height / Double(lines))
            return (part.piece.block.original ?? part.piece.text, part.box, height, single ? 1 : lines)
        })
        var pieces: [Piece] = []
        for (row, texts) in result.rows.enumerated() {
            for text in texts {
                var piece = parts[text.lines[0]].piece
                piece.place = ScreenPlace(row: row, edge: text.edge, line: text.line, far: text.far, boxed: text.boxed, order: pieces.count,
                                          above: text.above, quiet: text.quiet, ruled: text.ruled, page: result.page,
                                          bold: text.bold ? true : nil, heading: text.heading ? true : nil,
                                          pill: text.pill ? true : nil, price: text.price ? true : nil,
                                          section: text.section ? true : nil, stanza: text.stanza ? true : nil,
                                          monospaced: text.monospaced ? true : nil,
                                          accent: text.accent ? true : nil, timeline: text.timeline, region: text.region)
                pieces.append(piece)
            }
        }
        return ScreenLayout(pieces: pieces)
    }
}

/// What the popup shows. A screenshot keeps the screen's own arrangement;
/// plain text and vertical writing have none, so they keep their reading
/// order, heading styles, field values and tables.
struct CardReadingLayout {
    /// One block, or the rows of a table.
    struct Row: Equatable {
        var blocks: [ReadingBlock]
        var isTable: Bool { blocks.first?.tableCells != nil }
    }

    let screen: ScreenLayout?
    let rows: [Row]
    let canCompare: Bool
    let visual: Bool

    init(_ result: TranslationResult) {
        visual = result.imageMode == .visual || result.mode == .visual
        let blocks = result.blocks ?? []
        if !visual, let layout = ScreenLayout.make(blocks) {
            screen = layout; rows = []
            canCompare = layout.pieces.contains { $0.original != nil }
            return
        }
        screen = nil
        var flow: [Row] = []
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
            if block.tableCells != nil, flow.last?.isTable == true { flow[flow.count - 1].blocks.append(block) }
            else { flow.append(Row(blocks: [block])) }
        }
        rows = flow
        canCompare = flow.contains { row in row.blocks.contains { OriginalPairing.original(of: $0) != nil } }
    }

    private init(screen: ScreenLayout?, rows: [Row], canCompare: Bool, visual: Bool) {
        self.screen = screen; self.rows = rows; self.canCompare = canCompare; self.visual = visual
    }

    /// How many letters it holds. The shortest text counts as twelve.
    var length: Int {
        (screen?.pieces.map(\.text) ?? rows.flatMap(\.blocks).map(\.text)).reduce(0) { $0 + max(12, $1.count) }
    }

    /// About how many letters fill `height`, counted as `prefix(letters:)`
    /// does. Only a guess to begin measuring from: setting a long text ten
    /// times to find out where it ends takes seconds.
    func letters(filling height: Double, width: Double, em: Double, line: Double, paired: Bool) -> Int {
        var used = 0.0, letters = 0
        func lines(_ text: String, _ width: Double) -> Double {
            text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, (ScreenArrangement.units(String($1)) * em / width).rounded(.up)) }
        }
        func tall(_ text: String, _ original: String?, _ width: Double) -> Double {
            line * (lines(text, width) + (paired ? 0.8 * (original.map { lines($0, width / 0.82) } ?? 0) : 0))
        }
        if let screen {
            for (_, row) in Dictionary(grouping: screen.pieces, by: \.place.row).sorted(by: { $0.key < $1.key }) {
                let room = max(em * 3, width / Double(row.count))
                used += (row.map { tall($0.text, $0.showsOriginal(paired: paired) ? $0.original : nil, room) }.max() ?? 0) + em * (row.contains { $0.place.far } ? 0.9 : 0.35)
                if used > height { return letters }
                letters += row.reduce(0) { $0 + max(12, $1.text.count) }
            }
            return letters
        }
        for block in rows.flatMap(\.blocks) {
            let source = paired ? OriginalPairing.original(of: block) : nil, needed = tall(block.text, source, width) + em * 0.6
            // A paragraph longer than what is left is cut.
            if used + needed > height { return letters + Int(Double(block.text.count) * max(0, height - used) / needed) }
            used += needed; letters += max(12, block.text.count)
        }
        return letters
    }

    /// The beginning, up to about `letters`. A paragraph longer than that is
    /// cut; the pieces of a screen are whole.
    func prefix(letters: Int) -> CardReadingLayout {
        var left = letters
        if let screen {
            let count = screen.pieces.prefix { left -= max(12, $0.text.count); return left >= 0 }.count
            // Whole rows only.
            var end = max(1, count)
            while end < screen.pieces.count, end > 1, screen.pieces[end].place.row == screen.pieces[end - 1].place.row { end -= 1 }
            return .init(screen: screen.prefix(end), rows: [], canCompare: canCompare, visual: visual)
        }
        var kept: [Row] = []
        for row in rows where left > 0 {
            var row = row
            row.blocks = row.blocks.prefix { _ in left > 0 }.map { block in
                var block = block
                if block.text.count > left {
                    block.original = block.original.map { String($0.prefix(left)) }
                    block.text = String(block.text.prefix(left)) + "…"
                }
                left -= max(12, block.text.count)
                return block
            }
            if !row.blocks.isEmpty { kept.append(row) }
        }
        return .init(screen: nil, rows: kept, canCompare: canCompare, visual: visual)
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

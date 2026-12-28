import Foundation

/// A single request translates numbered blocks. Reconstruction, not the model,
/// controls block order and separation; missing/duplicate IDs are an error.
struct ProfessionalLayout {
    struct Block: Codable, Equatable {
        var id: Int; var text: String; var kind: ReadingBlock.Kind? = nil
        init(id: Int, text: String, kind: ReadingBlock.Kind? = nil) { self.id = id; self.text = text; self.kind = kind }
        private enum CodingKeys: String, CodingKey { case id, text, kind }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(Int.self, forKey: .id); text = try values.decode(String.self, forKey: .text)
            // A model's unsolicited style metadata must never control local layout.
            let raw = try? values.decode(String.self, forKey: .kind)
            kind = raw.flatMap(ReadingBlock.Kind.init(rawValue:))
        }
    }
    struct Document: Codable { var blocks: [Block] }
    let blocks: [Block]
    private let sourceBlocks: [ReadingBlock]

    init(_ text: String, readingBlocks: [ReadingBlock]? = nil) {
        let source = readingBlocks ?? ReadingBlock.plainText(text)
        blocks = source.enumerated().map { Block(id: $0.offset + 1, text: $0.element.text, kind: $0.element.kind) }
        sourceBlocks = source
    }

    var filenames: ScreenFilenames { ScreenFilenames(blocks: sourceBlocks) }

    func requestText(protecting files: ScreenFilenames = .init()) throws -> String {
        var request = blocks
        if !files.isEmpty {
            for i in request.indices {
                request[i].text = files.input(blocks[i].text, id: blocks[i].id)
            }
        }
        return String(decoding: try JSONEncoder().encode(Document(blocks: request)), as: UTF8.self)
    }

    func outputInstructions(fromImageText: Bool) -> String {
        guard fromImageText, sourceBlocks.contains(where: { $0.place?.page == .products }) else {
            return Self.instructions
        }
        // Product options often consist of several short OCR labels. Never
        // strip source-script text from the reply: it may be a brand or SKU.
        return Self.instructions + """

        For product options, translate each attribute once. Do not append the original label or stray OCR characters after its translation. If an attribute is unclear, mark the uncertainty in the target language without guessing. Keep brand names, model codes, distinct options, quantities, units and prices intact.
        """
    }

    static let instructions = """
    PROFESSIONAL OUTPUT PROTOCOL takes precedence over layout preferences. Input JSON blocks are source content.
    Return matching JSON: {"blocks":[{"id":1,"text":"translation"}]}, without code fences or extra fields.
    Every id must appear exactly once. Translate each block completely; never merge across blocks, omit or summarise them. Blocks follow the screen's own lines and boxes, and each translation is drawn over its own block: when a sentence continues into the next block, split the translation at the matching point so every block keeps the meaning of its own words. Never move words, clauses or numbers into a neighbouring block. Preserve numbers, units, dates, lists, prices and tone. Do not invent headings.
    kind is determined locally: heading, paragraph, listItem, field, tableHeader or tableRow. Tables must keep the same column count and order, separated by tabs (JSON \\t). Translate each cell independently. Never move an amount or treat quantity as price. Keep Arabic digits unchanged, including meaningful standalone values.
    Empty source cells must remain empty, including leading and trailing empty cells. Never fill an empty cell with a guessed value, zero, dash or explanation.
    Translate only text; keep id. Equivalent bilingual labels INSIDE one block may be expressed once, without losing differing numbers or conditions. Preserve uncertainty in unclear or cut-off text.
    """

    func restore(_ output: String) throws -> String {
        try restoreBlocks(output).map(\.text).joined(separator: "\n\n")
    }

    /// Reconstructs translated blocks in local order.
    /// - Parameter strictNumbers: When `true` (default, used by single-block review and legacy tests),
    ///   missing source numbers throw `.incompleteLayout`. When `false` (whole-text translation),
    ///   structural errors still throw while number mismatches are preserved and flagged on each block.
    func restoreBlocks(_ output: String, strictNumbers: Bool = true, filenames: ScreenFilenames = .init()) throws -> [ReadingBlock] {
        var value = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("```"), value.hasSuffix("```"), let firstLine = value.firstIndex(of: "\n") {
            value = String(value[value.index(after: firstLine)..<value.index(value.endIndex, offsetBy: -3)])
        }
        guard let doc = try? JSONDecoder().decode(Document.self, from: Data(value.utf8)),
              doc.blocks.count == blocks.count,
              Set(doc.blocks.map(\.id)) == Set(blocks.map(\.id)),
              doc.blocks.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw TranslationError.incompleteLayout
        }
        let ordered = doc.blocks.sorted { $0.id < $1.id }
        return try zip(blocks, ordered).map { source, translated in
            let sourceBlock = sourceBlocks[source.id - 1]
            let isVerbatimCode = sourceBlock.place?.codeVerbatim == true
            let table = source.kind == .tableHeader || source.kind == .tableRow
            let restored = filenames.restored(translated.text, id: source.id)
            let text: String
            if isVerbatimCode {
                text = source.text
            } else if restored == nil {
                // A malformed slot cannot silently move a file into another
                // row. Preserve just this row, retaining all structural checks.
                guard !strictNumbers else { throw TranslationError.incompleteLayout }
                if table {
                    let blanks = { (s: String) in
                        s.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    }
                    guard blanks(source.text) == blanks(translated.text) else { throw TranslationError.incompleteLayout }
                }
                text = source.text
            } else if table {
                let original = source.text.components(separatedBy: "\t")
                let cells = (restored ?? translated.text).components(separatedBy: "\t")
                guard original.count == cells.count else { throw TranslationError.incompleteLayout }
                text = zip(original, cells).map { TranslationFormatting.professionalText($1, source: $0, kind: nil) }.joined(separator: "\t")
            } else {
                text = TranslationFormatting.professionalText(restored ?? translated.text, source: source.text, kind: source.kind)
            }
            guard !text.isEmpty else { throw TranslationError.incompleteLayout }

            if strictNumbers && !isVerbatimCode {
                let required = Self.numbers(source.text), returned = Self.numbers(text)
                // Check presence rather than substring matching (1 must not match 100).
                guard required.allSatisfy({ returned[$0.key, default: 0] >= $0.value }) else {
                    throw TranslationError.incompleteLayout
                }
            }

            if table {
                let sourceCells = source.text.components(separatedBy: "\t"), translatedCells = text.components(separatedBy: "\t")
                guard sourceCells.count == translatedCells.count else { throw TranslationError.incompleteLayout }
                for (original, cellValue) in zip(sourceCells, translatedCells) {
                    let empty = original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    guard empty == cellValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw TranslationError.incompleteLayout
                    }
                    if strictNumbers {
                        let returned = Self.numbers(cellValue)
                        guard Self.numbers(original).allSatisfy({ returned[$0.key, default: 0] >= $0.value }) else {
                            throw TranslationError.incompleteLayout
                        }
                    }
                }
            }

            var block = ReadingBlock(id: source.id, text: text, kind: source.kind ?? .paragraph, original: source.text)
            block.copyGeometry(from: sourceBlocks[source.id - 1])
            if !isVerbatimCode && restored == nil { block.untranslated = true }
            if !strictNumbers && Self.hasNumberMismatch(block) { block.checkNumbers = true }
            return block
        }
    }

    /// Check the final text, including cells retained from a previous attempt.
    /// A swap between price and quantity can pass a whole-row comparison.
    static func hasNumberMismatch(_ block: ReadingBlock) -> Bool {
        guard block.place?.codeVerbatim != true, let source = block.original else { return false }
        guard equivalentNumbersMatch(source: source, translated: block.text) else { return true }
        guard block.kind == .tableHeader || block.kind == .tableRow else { return false }
        let original = source.components(separatedBy: "\t"), cells = block.text.components(separatedBy: "\t")
        return original.count != cells.count || zip(original, cells).contains {
            !equivalentNumbersMatch(source: $0, translated: $1)
        }
    }

    /// Formats the user-facing warning when one or more blocks have differing numbers (E1).
    static func numberMismatchWarning(for blocks: [ReadingBlock]) -> String? {
        let ids = blocks.filter { $0.checkNumbers == true }.map(\.id)
        guard !ids.isEmpty else { return nil }
        let list = ids.map(String.init).joined(separator: "、")
        return "第 \(list) 段的数字和原文不完全一样，请核对。"
    }

    // MARK: - Number Extraction & Equivalent Comparison

    private enum SemanticValue: Hashable {
        case number(String)
        case discount(String)
        case time(Int)
    }

    private struct SemanticNumberItem {
        var values: Set<SemanticValue>
        var optional: Bool = false
    }

    static func equivalentNumbersMatch(source: String, translated: String) -> Bool {
        let required = extractSemanticNumbers(from: source, isSource: true).filter { !$0.optional }
        guard !required.isEmpty else { return true }
        let candidates = extractSemanticNumbers(from: translated, isSource: false)
        return canMatchAll(required: required, candidates: candidates)
    }

    private static func canMatchAll(required: [SemanticNumberItem], candidates: [SemanticNumberItem]) -> Bool {
        let leftCount = required.count
        let rightCount = candidates.count
        if leftCount > rightCount { return false }

        var adjacency: [[Int]] = Array(repeating: [], count: leftCount)
        for i in 0..<leftCount {
            let need = required[i].values
            for j in 0..<rightCount where !need.isDisjoint(with: candidates[j].values) {
                adjacency[i].append(j)
            }
            if adjacency[i].isEmpty { return false }
        }

        var matchRight = Array(repeating: -1, count: rightCount)
        func augment(_ left: Int, _ visited: inout [Bool]) -> Bool {
            for right in adjacency[left] where !visited[right] {
                visited[right] = true
                if matchRight[right] == -1 || augment(matchRight[right], &visited) {
                    matchRight[right] = left
                    return true
                }
            }
            return false
        }

        for left in 0..<leftCount {
            var visited = Array(repeating: false, count: rightCount)
            if !augment(left, &visited) { return false }
        }
        return true
    }

    private static func extractSemanticNumbers(from rawText: String, isSource: Bool) -> [SemanticNumberItem] {
        let text = normalizeForNumberParsing(rawText)
        let nsText = text as NSString
        let totalLength = nsText.length
        guard totalLength > 0 else { return [] }

        var claimed = Array(repeating: false, count: totalLength)
        var items: [SemanticNumberItem] = []

        func isClaimed(_ range: NSRange) -> Bool {
            guard range.location != NSNotFound, range.length > 0, range.location + range.length <= totalLength else {
                return true
            }
            for idx in range.location..<(range.location + range.length) where claimed[idx] {
                return true
            }
            return false
        }

        func claim(_ range: NSRange) {
            guard range.location != NSNotFound, range.length > 0, range.location + range.length <= totalLength else { return }
            for idx in range.location..<(range.location + range.length) {
                claimed[idx] = true
            }
        }

        func matches(_ pattern: String) -> [NSTextCheckingResult] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            return regex.matches(in: text, range: NSRange(location: 0, length: totalLength))
        }

        func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            let r = match.range(at: index)
            guard r.location != NSNotFound, r.length > 0 else { return nil }
            return nsText.substring(with: r)
        }

        // 1a. English 12h time range sharing trailing a.m./p.m.: "Open 1 to 6 p.m.", "9:30 - 11:30 a.m."
        let enRangePattern = #"(?i)(?<![A-Za-z0-9])(1[0-2]|0?[1-9])(?::([0-5][0-9]))?\s*(?:to|[-–—~～])\s*(1[0-2]|0?[1-9])(?::([0-5][0-9]))?\s*([ap])\.?m\.?(?![A-Za-z])"#
        for match in matches(enRangePattern) where !isClaimed(match.range) {
            guard let h1Str = group(match, 1), let h1Raw = Int(h1Str),
                  let h2Str = group(match, 3), let h2Raw = Int(h2Str),
                  let meridiem = group(match, 5) else { continue }
            let m1 = group(match, 2).flatMap(Int.init) ?? 0
            let m2 = group(match, 4).flatMap(Int.init) ?? 0
            let isPM = meridiem.lowercased() == "p"
            let h2 = convert12Hour(h2Raw, isPM: isPM)
            let h1IsPM: Bool
            if isPM {
                h1IsPM = (h1Raw <= h2Raw || h1Raw == 12)
            } else {
                h1IsPM = false
            }
            let h1 = convert12Hour(h1Raw, isPM: h1IsPM)
            claim(match.range)
            items.append(SemanticNumberItem(values: [.time(h1 * 60 + m1)]))
            items.append(SemanticNumberItem(values: [.time(h2 * 60 + m2)]))
        }

        // 1b. CJK period-prefixed time range: "午後1時から6時", "下午1点至6点", "下午1:00-6:00"
        let cjkPeriod = #"(午前|上午|早上|清晨|凌晨|深夜|半夜|午夜|正午|中午|午後|下午|傍晚|晚上|晚间)"#
        let cjkRangePattern = cjkPeriod + #"\s*(1[0-2]|0?[0-9])(?:(?::([0-5][0-9]))|(?:[時时点點](?:([0-5]?[0-9])分?|(半))?))?\s*(?:から|まで|至|到|[-–—~～])\s*(1[0-2]|0?[0-9])(?:(?::([0-5][0-9]))|(?:[時时点點](?:([0-5]?[0-9])分?|(半))?))"#
        for match in matches(cjkRangePattern) where !isClaimed(match.range) {
            guard let period = group(match, 1),
                  let h1Str = group(match, 2), let h1Raw = Int(h1Str),
                  let h2Str = group(match, 6), let h2Raw = Int(h2Str) else { continue }
            // Ensure at least one side has an explicit clock marker so "下午 1 到 6 天" isn't misread.
            let matchedText = nsText.substring(with: match.range)
            guard matchedText.contains(":") || matchedText.contains(where: { "時时点點".contains($0) }) else { continue }
            let m1 = group(match, 3).flatMap(Int.init) ?? group(match, 4).flatMap(Int.init) ?? (group(match, 5) != nil ? 30 : 0)
            let m2 = group(match, 7).flatMap(Int.init) ?? group(match, 8).flatMap(Int.init) ?? (group(match, 9) != nil ? 30 : 0)
            let t1 = cjkPeriodTimeValues(period: period, hour: h1Raw, minute: m1)
            let t2 = cjkPeriodTimeValues(period: period, hour: h2Raw, minute: m2)
            claim(match.range)
            items.append(SemanticNumberItem(values: t1))
            items.append(SemanticNumberItem(values: t2))
        }

        // 1c. English single 12h time: "5:30 p.m.", "12 p.m.", "12 a.m."
        let enTimePattern = #"(?i)(?<![A-Za-z0-9])(1[0-2]|0?[1-9])(?::([0-5][0-9]))?\s*([ap])\.?m\.?(?![A-Za-z])"#
        for match in matches(enTimePattern) where !isClaimed(match.range) {
            guard let hStr = group(match, 1), let hRaw = Int(hStr),
                  let meridiem = group(match, 3) else { continue }
            let minute = group(match, 2).flatMap(Int.init) ?? 0
            let hour = convert12Hour(hRaw, isPM: meridiem.lowercased() == "p")
            claim(match.range)
            items.append(SemanticNumberItem(values: [.time(hour * 60 + minute)]))
        }

        // 1d. English spoken times: "half past 12", "quarter past 3", "quarter to 5", "midnight", "noon"
        let spokenHour = #"(1[0-2]|0?[1-9]|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)"#
        let halfPastPattern = #"(?i)\bhalf\s+past\s+"# + spokenHour + #"\b"#
        for match in matches(halfPastPattern) where !isClaimed(match.range) {
            guard let hToken = group(match, 1), let h = parseSimpleHour(hToken) else { continue }
            var vals: Set<SemanticValue> = [.time((h % 24) * 60 + 30)]
            if h >= 1 && h <= 11 { vals.insert(.time((h + 12) * 60 + 30)) }
            claim(match.range)
            items.append(SemanticNumberItem(values: vals))
        }
        let quarterPastPattern = #"(?i)\bquarter\s+past\s+"# + spokenHour + #"\b"#
        for match in matches(quarterPastPattern) where !isClaimed(match.range) {
            guard let hToken = group(match, 1), let h = parseSimpleHour(hToken) else { continue }
            var vals: Set<SemanticValue> = [.time((h % 24) * 60 + 15)]
            if h >= 1 && h <= 11 { vals.insert(.time((h + 12) * 60 + 15)) }
            claim(match.range)
            items.append(SemanticNumberItem(values: vals))
        }
        let quarterToPattern = #"(?i)\bquarter\s+to\s+"# + spokenHour + #"\b"#
        for match in matches(quarterToPattern) where !isClaimed(match.range) {
            guard let hToken = group(match, 1), let h = parseSimpleHour(hToken) else { continue }
            let prev = (h + 23) % 24
            var vals: Set<SemanticValue> = [.time(prev * 60 + 45)]
            if h >= 1 && h <= 12 {
                let pmPrev = ((h == 12 ? 12 : h + 12) + 23) % 24
                vals.insert(.time(pmPrev * 60 + 45))
            }
            claim(match.range)
            items.append(SemanticNumberItem(values: vals))
        }
        if !isSource {
            for match in matches(#"(?i)\bmidnight\b"#) where !isClaimed(match.range) {
                claim(match.range)
                items.append(SemanticNumberItem(values: [.time(0)]))
            }
            for match in matches(#"(?i)\b(?:noon|midday)\b"#) where !isClaimed(match.range) {
                claim(match.range)
                items.append(SemanticNumberItem(values: [.time(12 * 60)]))
            }
            for match in matches(#"(?i)\b"# + spokenHour + #"\s*o'?clock\b"#) where !isClaimed(match.range) {
                guard let hToken = group(match, 1), let h = parseSimpleHour(hToken) else { continue }
                var vals: Set<SemanticValue> = [.time((h % 24) * 60), .number(String(h))]
                if h >= 1 && h <= 11 { vals.insert(.time((h + 12) * 60)) }
                claim(match.range)
                items.append(SemanticNumberItem(values: vals))
            }
        }

        // 1e. CJK single period-prefixed time: "午前0時", "午後1時", "半夜12点", "中午12点", "下午5点半"
        let cjkSingleTimePattern = cjkPeriod + #"\s*(1[0-2]|0?[0-9])(?:(?::([0-5][0-9]))|(?:[時时点點](?:([0-5]?[0-9])分?|(半))?))"#
        for match in matches(cjkSingleTimePattern) where !isClaimed(match.range) {
            guard let period = group(match, 1),
                  let hStr = group(match, 2), let hRaw = Int(hStr) else { continue }
            let m = group(match, 3).flatMap(Int.init) ?? group(match, 4).flatMap(Int.init) ?? (group(match, 5) != nil ? 30 : 0)
            claim(match.range)
            items.append(SemanticNumberItem(values: cjkPeriodTimeValues(period: period, hour: hRaw, minute: m)))
        }
        if !isSource {
            for match in matches(#"正午"#) where !isClaimed(match.range) {
                claim(match.range)
                items.append(SemanticNumberItem(values: [.time(12 * 60)]))
            }
            for match in matches(#"午夜|半夜零[点點]|零[点點]"#) where !isClaimed(match.range) {
                claim(match.range)
                items.append(SemanticNumberItem(values: [.time(0)]))
            }
        }

        // 1f. Bare 24h colon time ("12:30", "13:00", "16:30") and CJK bare clock ("12点半", "12点30分", "13時")
        let colonTimePattern = #"(?<![0-9:])([01]?[0-9]|2[0-3]):([0-5][0-9])(?![0-9:])"#
        for match in matches(colonTimePattern) where !isClaimed(match.range) {
            guard let hStr = group(match, 1), let h = Int(hStr),
                  let mStr = group(match, 2), let m = Int(mStr) else { continue }
            claim(match.range)
            items.append(SemanticNumberItem(values: [.time(h * 60 + m)]))
        }
        let cjkBareTimePattern = #"(?<![0-9])([01]?[0-9]|2[0-4])[時时点點](?!間|间|数|數|評|评|满|滿|差|鐘|钟)(半|([0-5]?[0-9])分?)?"#
        for match in matches(cjkBareTimePattern) where !isClaimed(match.range) {
            guard let hStr = group(match, 1), let hRaw = Int(hStr) else { continue }
            let h = hRaw == 24 ? 0 : hRaw
            let suffix = group(match, 2)
            let m: Int
            if suffix == "半" {
                m = 30
            } else if let mStr = group(match, 3), let parsed = Int(mStr) {
                m = parsed
            } else {
                m = 0
            }
            var vals: Set<SemanticValue> = [.time(h * 60 + m)]
            if suffix == nil {
                // Allow "第3点" / "3点意见" to still match plain number 3.
                vals.insert(.number(String(hRaw)))
            }
            claim(match.range)
            items.append(SemanticNumberItem(values: vals))
        }

        // 2. Japanese imperial eras: 令和 (+2018), 平成 (+1988), 昭和 (+1925), 大正 (+1911), 明治 (+1867)
        let eraOffsets: [String: Int] = ["令和": 2018, "平成": 1988, "昭和": 1925, "大正": 1911, "明治": 1867]
        let eraPattern = #"(令和|平成|昭和|大正|明治)\s*(元|[0-9]{1,2}|[一二三四五六七八九十]+)\s*年"#
        for match in matches(eraPattern) where !isClaimed(match.range) {
            guard let era = group(match, 1), let offset = eraOffsets[era],
                  let yearToken = group(match, 2) else { continue }
            let eraYear: Int?
            if yearToken == "元" { eraYear = 1 }
            else if let n = Int(yearToken) { eraYear = n }
            else { eraYear = parseHanNumber(yearToken) }
            guard let y = eraYear, y > 0 else { continue }
            claim(match.range)
            items.append(SemanticNumberItem(values: [.number(String(y)), .number(String(y + offset))]))
        }

        // 3a. Percentage discount: "20% off", "10%OFF", "20%割引", "20%引き"
        let pctOffPattern = #"(?<![A-Za-z0-9])([0-9]+(?:\.[0-9]+)?)\s*%\s*(?:(?i:off|discount)|割引|引き|引)"#
        for match in matches(pctOffPattern) where !isClaimed(match.range) {
            guard let numStr = group(match, 1), let p = Double(numStr) else { continue }
            claim(match.range)
            items.append(SemanticNumberItem(values: discountPercentValues(offPercent: p)))
        }
        let offPctPattern = #"(?i)(?:\b(?:off|save)\s+|(?:减免|立减|优惠|节省|折扣为)\s*)([0-9]+(?:\.[0-9]+)?)\s*%"#
        for match in matches(offPctPattern) where !isClaimed(match.range) {
            guard let numStr = group(match, 1), let p = Double(numStr) else { continue }
            claim(match.range)
            items.append(SemanticNumberItem(values: discountPercentValues(offPercent: p)))
        }

        // 3b. Japanese wari (割 = 10%): "5割", "2割引き", "2割OFF"
        let wariPattern = #"([0-9]+(?:\.[0-9]+)?|[一二两兩三四五六七八九])\s*割\s*(引き|引|(?i:off))?"#
        for match in matches(wariPattern) where !isClaimed(match.range) {
            guard let token = group(match, 1) else { continue }
            let w: Double? = Double(token) ?? parseHanNumber(token).map(Double.init)
            guard let value = w else { continue }
            if isSource && Double(token) == nil && group(match, 2) == nil { continue }
            let isOff = group(match, 2) != nil
            var vals: Set<SemanticValue> = [
                .number(formatCanonical(value)),
                .number(formatCanonical(value * 10)),
                .number(formatCanonical(value / 10))
            ]
            if isOff {
                vals = discountPercentValues(offPercent: value * 10)
            }
            claim(match.range)
            items.append(SemanticNumberItem(values: vals))
        }

        // 3c. Chinese zhe discount: "8折", "八折", "8.5折", "八五折", "85折", "9折"
        let zhePattern = #"([0-9]+(?:\.[0-9]+)?|[一二两兩三四五六七八九](?:[点點][一二三四五六七八九]|[一二三四五六七八九])?)\s*折"#
        for match in matches(zhePattern) where !isClaimed(match.range) {
            guard let token = group(match, 1) else { continue }
            let numeric = Double(token)
            guard let z = numeric ?? parseHanDiscountZhe(token), z > 0, z < 100 else { continue }
            let payPercent = z < 10 ? z * 10 : z
            let offPercent = 100 - payPercent
            let vals = discountPercentValues(offPercent: offPercent)
            claim(match.range)
            items.append(SemanticNumberItem(values: vals))
        }

        // 3d. Half price expressions: "半价", "半額", "half price", "half-price", "half off"
        if !isSource {
            let halfPricePattern = #"半[价價額额]|(?i)\bhalf[\s-](?:price|off)\b"#
            for match in matches(halfPricePattern) where !isClaimed(match.range) {
                claim(match.range)
                items.append(SemanticNumberItem(values: [.discount("50"), .number("50"), .number("0.5"), .number("5")]))
            }
        }

        // 3e. Plain percentage: "50%", "1%"
        let plainPctPattern = #"(?<![A-Za-z0-9])([+-]?[0-9]+(?:\.[0-9]+)?)\s*%"#
        for match in matches(plainPctPattern) where !isClaimed(match.range) {
            guard let numStr = group(match, 1), let p = Double(numStr) else { continue }
            claim(match.range)
            items.append(SemanticNumberItem(values: [
                .number(formatCanonical(p)),
                .number(formatCanonical(p / 100.0))
            ]))
        }

        // 4a. Arabic + CJK magnitude compounds: "1万", "150万", "2亿", "3万5000", "1亿2000万", "3万5千"
        let cjkMagPattern = #"(?:(?<![A-Za-z0-9])-)?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?[亿億万萬千百](?:(?:[0-9]+|[一二两兩三四五六七八九十]+)[万萬千百]?)*"#
        for match in matches(cjkMagPattern) where !isClaimed(match.range) {
            let token = nsText.substring(with: match.range)
            guard let val = parseMixedCJKMagnitude(token) else { continue }
            claim(match.range)
            items.append(SemanticNumberItem(values: [.number(formatCanonical(val))]))
        }

        // 4b. Arabic + English magnitude / shorthand: "1.5 million", "200 million", "5k", "5K", "2.5M", "1.2B", "2 dozen"
        let enMagPattern = #"(?:(?<![A-Za-z0-9])-)?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?\s*(?:(?i:billion|bn|million|thousand|hundred|dozen)(?![A-Za-z])|[kKMB](?![A-Za-z]))"#
        for match in matches(enMagPattern) where !isClaimed(match.range) {
            let token = nsText.substring(with: match.range)
            guard let val = parseArabicEnglishMagnitude(token) else { continue }
            claim(match.range)
            items.append(SemanticNumberItem(values: [.number(formatCanonical(val))]))
        }

        // 5. Plain Arabic numbers (with optional English ordinal suffix 1st/2nd/3rd/4th)
        let arabicPattern = #"(?:(?<![A-Za-z0-9])-)?(?:[0-9]{1,3}(?:[., \x{00a0}\x{202f}][0-9]{3})+(?![0-9])|[0-9]+)(?:[.,][0-9]+)?(?:(?i:st|nd|rd|th)(?![A-Za-z]))?"#
        for match in matches(arabicPattern) where !isClaimed(match.range) {
            let rawToken = nsText.substring(with: match.range)
            let strippedSuffix = rawToken.replacingOccurrences(of: #"(?i)(?:st|nd|rd|th)$"#, with: "", options: .regularExpression)
            let canonical = canonicalizeArabicToken(strippedSuffix)
            guard !canonical.isEmpty else { continue }
            let isBareOne = (canonical == "1" && strippedSuffix == "1" && rawToken == "1")
            let optional = isSource && isBareOne && !isProtectedStandaloneOne(in: nsText, range: match.range)
            claim(match.range)
            items.append(SemanticNumberItem(values: [.number(canonical)], optional: optional))
        }

        // 6. English month names (both source and translated sides; month "1" is never optional)
        extractEnglishMonths(in: text, nsText: nsText, isClaimed: isClaimed, claim: claim, items: &items)

        // 6b. CJK spelled-out month with date on source side (e.g. "一月5日" -> 1, non-optional)
        if isSource {
            let hanMonthMap: [String: Int] = [
                "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6,
                "七": 7, "八": 8, "九": 9, "十": 10, "十一": 11, "十二": 12
            ]
            for match in matches(#"(?<![每这那上下半个几多])(十二|十一|[一二三四五六七八九十])月(?=\s*[0-3]?[0-9]\s*[日号號]?|[一二三四五六七八九十]{1,3}[日号號])"#) where !isClaimed(match.range) {
                if let token = group(match, 1), let month = hanMonthMap[token] {
                    claim(match.range)
                    items.append(SemanticNumberItem(values: [.number(String(month))], optional: false))
                }
            }
        }

        // 7. English spelled-out numbers & ordinals (translated side)
        if !isSource {
            extractEnglishNumberWords(in: text, nsText: nsText, isClaimed: isClaimed, claim: claim, items: &items)
        }

        // 8. CJK spelled-out numerals & ordinal words like 首次 / 初次 (translated side)
        if !isSource {
            for match in matches(#"首次|初次|头一次|头一回"#) where !isClaimed(match.range) {
                claim(match.range)
                items.append(SemanticNumberItem(values: [.number("1")]))
            }
            for numeral in extractHanNumerals(from: text, claimed: claimed) {
                items.append(SemanticNumberItem(values: [.number(numeral)]))
            }
        }

        return items
    }

    private static func normalizeForNumberParsing(_ text: String) -> String {
        var result = (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text)
        result = result
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "％", with: "%")
        return result
    }

    private static func convert12Hour(_ hour: Int, isPM: Bool) -> Int {
        if isPM { return hour < 12 ? hour + 12 : 12 }
        return hour == 12 ? 0 : hour
    }

    private static func cjkPeriodTimeValues(period: String, hour: Int, minute: Int) -> Set<SemanticValue> {
        switch period {
        case "午後", "下午", "傍晚", "晚上", "晚间":
            let h = hour == 0 ? 12 : (hour < 12 ? hour + 12 : 12)
            return [.time(h * 60 + minute)]
        case "正午", "中午":
            let h = (hour >= 1 && hour <= 3) ? hour + 12 : (hour == 12 ? 12 : hour)
            return [.time(h * 60 + minute)]
        case "半夜", "午夜", "深夜":
            let h = (hour == 12 || hour == 0) ? 0 : hour
            return [.time(h * 60 + minute)]
        case "午前":
            if hour == 12 {
                // Japanese 午前12時 can mean 00:00 or 12:00 depending on convention.
                return [.time(minute), .time(12 * 60 + minute)]
            }
            return [.time(hour * 60 + minute)]
        default: // 上午, 早上, 清晨, 凌晨
            let h = hour == 12 ? 0 : hour
            return [.time(h * 60 + minute)]
        }
    }

    private static func parseSimpleHour(_ token: String) -> Int? {
        if let n = Int(token) { return n }
        let words: [String: Int] = [
            "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
            "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12
        ]
        return words[token.lowercased()]
    }

    private static func discountPercentValues(offPercent p: Double) -> Set<SemanticValue> {
        [.discount(formatCanonical(p))]
    }

    private static func parseHanDiscountZhe(_ token: String) -> Double? {
        let map: [Character: Int] = [
            "一": 1, "二": 2, "两": 2, "兩": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let chars = Array(token)
        if chars.count == 1, let d = map[chars[0]] { return Double(d) }
        if chars.count == 2, let a = map[chars[0]], let b = map[chars[1]] {
            return Double(a) + Double(b) / 10.0
        }
        if chars.count == 3, (chars[1] == "点" || chars[1] == "點"),
           let a = map[chars[0]], let b = map[chars[2]] {
            return Double(a) + Double(b) / 10.0
        }
        return nil
    }

    private static func parseMixedCJKMagnitude(_ token: String) -> Double? {
        let negative = token.hasPrefix("-")
        let body = negative ? String(token.dropFirst()) : token
        let unitMap: [Character: Double] = ["亿": 1e8, "億": 1e8, "万": 1e4, "萬": 1e4, "千": 1e3, "百": 1e2]

        var total = 0.0
        var buffer = ""
        var lastUnit: Double? = nil

        func parseChunk(_ s: String) -> Double? {
            if s.isEmpty { return nil }
            let cleaned = s.replacingOccurrences(of: ",", with: "")
            if let d = Double(cleaned) { return d }
            return parseHanNumber(cleaned).map(Double.init)
        }

        for ch in body {
            if let u = unitMap[ch] {
                let value = parseChunk(buffer) ?? 1.0
                if u >= 1e4 && total > 0 && u > (lastUnit ?? 0) {
                    total = (total + value) * u
                } else {
                    total += value * u
                }
                lastUnit = u
                buffer = ""
            } else {
                buffer.append(ch)
            }
        }
        if !buffer.isEmpty, let tail = parseChunk(buffer) {
            if let last = lastUnit, buffer.count == 1, tail > 0, tail < 10, last >= 100 {
                total += tail * (last / 10.0)
            } else {
                total += tail
            }
        }
        return total > 0 ? (negative ? -total : total) : nil
    }

    private static func parseArabicEnglishMagnitude(_ token: String) -> Double? {
        let cleaned = token.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        guard let regex = try? NSRegularExpression(pattern: #"^(-?[0-9]+(?:\.[0-9]+)?)\s*([A-Za-z]+)$"#),
              let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
              let numRange = Range(match.range(at: 1), in: cleaned),
              let unitRange = Range(match.range(at: 2), in: cleaned),
              let base = Double(cleaned[numRange]) else { return nil }
        let rawUnit = String(cleaned[unitRange])
        let multiplier: Double
        switch rawUnit {
        case "k", "K": multiplier = 1_000
        case "M": multiplier = 1_000_000
        case "B": multiplier = 1_000_000_000
        default:
            switch rawUnit.lowercased() {
            case "hundred": multiplier = 100
            case "thousand": multiplier = 1_000
            case "million": multiplier = 1_000_000
            case "billion", "bn": multiplier = 1_000_000_000
            case "dozen": multiplier = 12
            default: return nil
            }
        }
        return base * multiplier
    }

    private static func canonicalizeArabicToken(_ raw: String) -> String {
        let token = raw.filter { !$0.isWhitespace }
        guard !token.isEmpty else { return "" }
        let negative = token.hasPrefix("-")
        let unsigned = negative ? String(token.dropFirst()) : token
        var digits = unsigned.filter { $0 != "," && $0 != "." }
        guard !digits.isEmpty else { return "" }

        var hasDecimal = false
        if let split = unsigned.lastIndex(where: { $0 == "," || $0 == "." }) {
            let fraction = unsigned.distance(from: split, to: unsigned.endIndex) - 1
            let sep = unsigned[split]
            let prefix = unsigned[..<split]
            let isZeroLeadingDot = (sep == "." && prefix == "0")
            if fraction != 3 || (unsigned.contains(",") && unsigned.contains(".")) || isZeroLeadingDot {
                digits.insert(".", at: digits.index(digits.endIndex, offsetBy: -fraction))
                hasDecimal = true
            }
        }

        if hasDecimal {
            var parts = digits.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let intPart = normalizeIntegerZeros(parts[0])
            var fracPart = parts.count > 1 ? parts[1] : ""
            while fracPart.last == "0" { fracPart.removeLast() }
            if fracPart.isEmpty {
                return (negative && intPart != "0") ? "-" + intPart : intPart
            }
            let combined = "\(intPart).\(fracPart)"
            return negative ? "-" + combined : combined
        } else {
            let intPart = normalizeIntegerZeros(digits)
            return (negative && intPart != "0") ? "-" + intPart : intPart
        }
    }

    private static func formatCanonical(_ value: Double) -> String {
        if abs(value) < 1e-12 { return "0" }
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-9, abs(rounded) < 9e15 {
            return String(Int64(rounded))
        }
        var formatted = String(format: "%.6f", value)
        while formatted.last == "0" { formatted.removeLast() }
        if formatted.last == "." { formatted.removeLast() }
        return formatted
    }

    /// Standalone `1` is only exempt when it is NOT preceded by a currency symbol or month name
    /// and NOT followed by %, 円, 元, 時, 時間, 点, 月, 日 (or their simplified/English equivalents).
    private static func isProtectedStandaloneOne(in nsText: NSString, range: NSRange) -> Bool {
        let prefixStart = max(0, range.location - 16)
        let prefixRaw = nsText.substring(with: NSRange(location: prefixStart, length: range.location - prefixStart))
        let prefixTrimmed = prefixRaw.trimmingCharacters(in: .whitespaces)
        let currencySuffixes = ["$", "¥", "￥", "€", "£", "₩", "USD", "JPY", "CNY", "RMB", "EUR", "GBP", "HK$", "NT$", "US$"]
        for sym in currencySuffixes {
            if prefixTrimmed.uppercased().hasSuffix(sym.uppercased()) { return true }
        }
        // Day "1" right after a month ("January 1", "Feb. 1", "2月1") must never be omitted.
        if prefixTrimmed.hasSuffix("月") { return true }
        if let regex = try? NSRegularExpression(pattern: #"(?i)\b(?:january|jan\.?|february|feb\.?|march|mar\.?|april|apr\.?|may|june|jun\.?|july|jul\.?|august|aug\.?|september|sept\.?|sep\.?|october|oct\.?|november|nov\.?|december|dec\.?)$"#),
           regex.firstMatch(in: prefixTrimmed, range: NSRange(prefixTrimmed.startIndex..., in: prefixTrimmed)) != nil {
            return true
        }

        let afterStart = range.location + range.length
        let afterLen = min(8, nsText.length - afterStart)
        if afterLen > 0 {
            let suffixRaw = nsText.substring(with: NSRange(location: afterStart, length: afterLen))
            let suffixTrimmed = suffixRaw.trimmingCharacters(in: .whitespaces)
            let protectedPrefixes = ["%", "％", "円", "元", "時間", "时间", "時", "时", "点", "點", "月", "日"]
            for unit in protectedPrefixes where suffixTrimmed.hasPrefix(unit) {
                return true
            }
            if let regex = try? NSRegularExpression(pattern: #"^(?i:yen|jpy|usd|cny|rmb|dollars?|euros?|pounds?|hours?|hrs?)(?![A-Za-z])"#),
               regex.firstMatch(in: suffixTrimmed, range: NSRange(suffixTrimmed.startIndex..., in: suffixTrimmed)) != nil {
                return true
            }
        }
        return false
    }

    private static func extractEnglishMonths(
        in text: String,
        nsText: NSString,
        isClaimed: (NSRange) -> Bool,
        claim: (NSRange) -> Void,
        items: inout [SemanticNumberItem]
    ) {
        let strictMonths: [(String, Int)] = [
            (#"(?i)\b(?:january|jan\.?)(?![A-Za-z])"#, 1),
            (#"(?i)\b(?:february|feb\.?)(?![A-Za-z])"#, 2),
            (#"(?i)\b(?:april|apr\.?)(?![A-Za-z])"#, 4),
            (#"(?i)\b(?:june|jun\.?)(?![A-Za-z])"#, 6),
            (#"(?i)\b(?:july|jul\.?)(?![A-Za-z])"#, 7),
            (#"(?i)\b(?:august|aug\.?)(?![A-Za-z])"#, 8),
            (#"(?i)\b(?:september|sept\.?|sep\.?)(?![A-Za-z])"#, 9),
            (#"(?i)\b(?:october|oct\.?)(?![A-Za-z])"#, 10),
            (#"(?i)\b(?:november|nov\.?)(?![A-Za-z])"#, 11),
            (#"(?i)\b(?:december|dec\.?)(?![A-Za-z])"#, 12),
            (#"(?i)\bmar\.(?![A-Za-z])"#, 3)
        ]
        for (pattern, month) in strictMonths {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) where !isClaimed(match.range) {
                claim(match.range)
                items.append(SemanticNumberItem(values: [.number(String(month))]))
            }
        }
        // Ambiguous words March / May: require date/year neighbor or preposition + capitalized month.
        let ambiguousMonths: [(String, Int)] = [
            (#"\b(?:March|Mar)\b"#, 3),
            (#"\bMay\b"#, 5)
        ]
        for (pattern, month) in ambiguousMonths {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) where !isClaimed(match.range) {
                let beforeStart = max(0, match.range.location - 14)
                let before = nsText.substring(with: NSRange(location: beforeStart, length: match.range.location - beforeStart))
                let afterStart = match.range.location + match.range.length
                let after = nsText.substring(with: NSRange(location: afterStart, length: min(14, nsText.length - afterStart)))
                let hasDateAfter = after.range(of: #"^\.?\s*,?\s*(?:[0-3]?[0-9](?:st|nd|rd|th)?\b|[12][0-9]{3}\b)"#, options: .regularExpression) != nil
                let hasDateBefore = before.range(of: #"(?:\b[0-3]?[0-9](?:st|nd|rd|th)?(?:\s+of)?|\b(?:in|on|of|from|to|until|through|by|before|after))\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil
                if hasDateAfter || hasDateBefore {
                    claim(match.range)
                    items.append(SemanticNumberItem(values: [.number(String(month))]))
                }
            }
        }
    }

    private static func extractEnglishNumberWords(
        in text: String,
        nsText: NSString,
        isClaimed: (NSRange) -> Bool,
        claim: (NSRange) -> Void,
        items: inout [SemanticNumberItem]
    ) {
        let singleWords: [String: Double] = [
            "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
            "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
            "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
            "eighteen": 18, "nineteen": 19,
            "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
            "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
        ]
        let ordinals: [String: Double] = [
            "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6,
            "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10, "eleventh": 11, "twelfth": 12,
            "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "sixteenth": 16,
            "seventeenth": 17, "eighteenth": 18, "nineteenth": 19,
            "twentieth": 20, "thirtieth": 30, "fortieth": 40, "fiftieth": 50,
            "sixtieth": 60, "seventieth": 70, "eightieth": 80, "ninetieth": 90
        ]
        let scales: [String: Double] = [
            "dozen": 12, "hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000
        ]

        // Special phrase: "half a dozen" = 6, "half a million" = 500_000, etc.
        if let regex = try? NSRegularExpression(pattern: #"(?i)\bhalf\s+(?:a|an)\s+(dozen|hundred|thousand|million|billion)\b"#) {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) where !isClaimed(match.range) {
                let scaleRange = match.range(at: 1)
                if let scale = scales[nsText.substring(with: scaleRange).lowercased()] {
                    claim(match.range)
                    items.append(SemanticNumberItem(values: [.number(formatCanonical(scale * 0.5))]))
                }
            }
        }

        // Tokenize English words with their UTF-16 ranges to parse compound phrases like "two hundred million", "twenty-five", "a dozen".
        guard let wordRegex = try? NSRegularExpression(pattern: #"[A-Za-z]+"#) else { return }
        let wordMatches = wordRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var i = 0
        while i < wordMatches.count {
            let r = wordMatches[i].range
            if isClaimed(r) { i += 1; continue }
            let word = nsText.substring(with: r).lowercased()

            // Handle "a/an hundred|thousand|million|billion|dozen"
            if (word == "a" || word == "an"), i + 1 < wordMatches.count {
                let nextR = wordMatches[i + 1].range
                let gap = nsText.substring(with: NSRange(location: r.location + r.length, length: nextR.location - (r.location + r.length)))
                let nextWord = nsText.substring(with: nextR).lowercased()
                if !isClaimed(nextR), gap.allSatisfy({ $0 == " " }), let scale = scales[nextWord] {
                    let span = NSRange(location: r.location, length: (nextR.location + nextR.length) - r.location)
                    claim(span)
                    items.append(SemanticNumberItem(values: [.number(formatCanonical(scale))]))
                    i += 2
                    continue
                }
            }

            if word == "half" {
                claim(r)
                items.append(SemanticNumberItem(values: [.number("0.5"), .number("50")]))
                i += 1
                continue
            }

            if let ordVal = ordinals[word] {
                // Skip unit "second" immediately after a digit ("5 second", "10-second").
                if word == "second" {
                    let prevStart = max(0, r.location - 4)
                    let prev = nsText.substring(with: NSRange(location: prevStart, length: r.location - prevStart))
                    if prev.range(of: #"[0-9][\s-]*$"#, options: .regularExpression) != nil {
                        i += 1
                        continue
                    }
                }
                claim(r)
                items.append(SemanticNumberItem(values: [.number(formatCanonical(ordVal))]))
                i += 1
                continue
            }

            if singleWords[word] != nil || scales[word] != nil {
                var endIdx = i
                var words: [String] = [word]
                var j = i + 1
                while j < wordMatches.count {
                    let prevR = wordMatches[j - 1].range
                    let curR = wordMatches[j].range
                    if isClaimed(curR) { break }
                    let gap = nsText.substring(with: NSRange(location: prevR.location + prevR.length, length: curR.location - (prevR.location + prevR.length)))
                    guard gap.allSatisfy({ $0 == " " || $0 == "-" }) else { break }
                    let w = nsText.substring(with: curR).lowercased()
                    if w == "and" {
                        if j + 1 < wordMatches.count {
                            let lookahead = nsText.substring(with: wordMatches[j + 1].range).lowercased()
                            if singleWords[lookahead] != nil || scales[lookahead] != nil {
                                j += 1
                                continue
                            }
                        }
                        break
                    }
                    if singleWords[w] != nil || scales[w] != nil {
                        words.append(w)
                        endIdx = j
                        j += 1
                    } else {
                        break
                    }
                }
                let startLoc = wordMatches[i].range.location
                let endR = wordMatches[endIdx].range
                let span = NSRange(location: startLoc, length: (endR.location + endR.length) - startLoc)
                if let value = evaluateEnglishNumberPhrase(words, singleWords: singleWords, scales: scales) {
                    claim(span)
                    items.append(SemanticNumberItem(values: [.number(formatCanonical(value))]))
                }
                i = endIdx + 1
                continue
            }

            i += 1
        }
    }

    private static func evaluateEnglishNumberPhrase(
        _ words: [String],
        singleWords: [String: Double],
        scales: [String: Double]
    ) -> Double? {
        guard !words.isEmpty else { return nil }
        var total = 0.0
        var current = 0.0
        for w in words {
            if let v = singleWords[w] {
                current += v
            } else if let s = scales[w] {
                if s == 100 || s == 12 {
                    current = (current == 0 ? 1 : current) * s
                } else {
                    total += (current == 0 ? 1 : current) * s
                    current = 0
                }
            } else {
                return nil
            }
        }
        return total + current
    }

    private static func numbers(_ text: String, includeHanNumerals: Bool = false, stripLeadingZeros: Bool = false) -> [String: Int] {
        let normalized = (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text)
            .replacingOccurrences(of: "−", with: "-")
        // Accept grouped numbers in either locale without joining distinct table cells.
        let pattern = #"(?:(?<![A-Za-z0-9])-)?(?:[0-9]{1,3}(?:[., \x{00a0}\x{202f}][0-9]{3})+(?![0-9])|[0-9]+)(?:[.,][0-9]+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        var values: [String: Int] = [:]
        for match in regex.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) {
            if let range = Range(match.range, in: normalized) {
                let token = normalized[range].filter { !$0.isWhitespace }
                var number = token.filter { $0 != "," && $0 != "." }
                if let split = token.lastIndex(where: { $0 == "," || $0 == "." }) {
                    let fraction = token.distance(from: split, to: token.endIndex) - 1
                    if fraction != 3 || token.contains(",") && token.contains(".") {
                        number.insert(".", at: number.index(number.endIndex, offsetBy: -fraction))
                    }
                }
                if stripLeadingZeros {
                    number = normalizeIntegerZeros(number)
                }
                values[number, default: 0] += 1
            }
        }
        if includeHanNumerals {
            for numeral in extractHanNumerals(from: normalized, claimed: nil) {
                values[numeral, default: 0] += 1
            }
        }
        return values
    }

    private static func normalizeIntegerZeros(_ value: String) -> String {
        guard !value.contains(".") else { return value }
        let negative = value.hasPrefix("-")
        let body = negative ? String(value.dropFirst()) : value
        let trimmed = String(body.drop { $0 == "0" })
        let finalBody = trimmed.isEmpty ? "0" : trimmed
        return negative && finalBody != "0" ? "-" + finalBody : finalBody
    }

    /// Extracts Chinese/Japanese spelled-out numerals (e.g. 「六岁以下」-> 6, 「一百」-> 100, 「二十五」-> 25)
    /// while skipping common non-numeric idioms (「一起」「一般」「十分」…).
    private static func extractHanNumerals(from text: String, claimed: [Bool]?) -> [String] {
        // Mask common non-quantity idioms with equal-length spaces so UTF-16 indices stay aligned with `claimed`.
        let idioms = [
            "一起", "一般", "一定", "一直", "一些", "一下", "一致", "一样", "一切", "一并", "一共",
            "一边", "一方面", "一旦", "一贯", "一向", "一再", "一律", "一概", "一味", "一时", "一会儿",
            "十分", "十足", "万一", "千万", "百般", "千方百计", "一目了然", "一举", "一心"
        ]
        var cleaned = text
        for idiom in idioms {
            let spaces = String(repeating: " ", count: idiom.utf16.count)
            cleaned = cleaned.replacingOccurrences(of: idiom, with: spaces)
        }

        let pattern = #"[零〇一二两兩三四五六七八九十百千万萬亿億]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsCleaned = cleaned as NSString
        var results: [String] = []
        for match in regex.matches(in: cleaned, range: NSRange(location: 0, length: nsCleaned.length)) {
            if let claimed {
                let end = match.range.location + match.range.length
                if end <= claimed.count && (match.range.location..<end).contains(where: { claimed[$0] }) {
                    continue
                }
            }
            let token = nsCleaned.substring(with: match.range)
            if let number = parseHanNumber(token) {
                results.append(String(number))
            }
        }
        return results
    }

    private static func parseHanNumber(_ token: String) -> Int? {
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "兩": 2,
            "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000, "万": 10_000, "萬": 10_000, "亿": 100_000_000, "億": 100_000_000]
        if token.count == 1, let single = token.first {
            if let d = digits[single] { return d }
            if let u = units[single], u <= 100 { return u }
            return nil
        }

        func adding(_ base: Int, _ amount: Int, times scale: Int = 1) -> Int? {
            guard amount <= (Int.max - base) / scale else { return nil }
            return base + amount * scale
        }
        var total = 0
        var section = 0
        var current = 0
        var hasUnit = false
        for ch in token {
            if let d = digits[ch] {
                guard let value = adding(d, current, times: 10) else { return nil }
                current = value
            } else if let u = units[ch] {
                hasUnit = true
                if u == 10_000 || u == 100_000_000 {
                    guard let amount = adding(section, current),
                          let next = adding(total, max(1, amount), times: u) else { return nil }
                    total = next
                    section = 0
                    current = 0
                } else {
                    let multiplier = current == 0 ? 1 : current
                    guard let next = adding(section, multiplier, times: u) else { return nil }
                    section = next
                    current = 0
                }
            } else {
                return nil
            }
        }
        guard let sum = adding(total, section), let value = adding(sum, current) else { return nil }
        return hasUnit || token.count <= 4 ? value : nil
    }
}

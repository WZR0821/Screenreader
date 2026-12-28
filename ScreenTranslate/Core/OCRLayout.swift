import Foundation

struct OCRTextBox: Codable, Equatable, Sendable {
    var x: Double; var y: Double; var width: Double; var height: Double

    var isValid: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && width > 0 && height > 0
    }

    func union(_ other: OCRTextBox) -> OCRTextBox {
        let left = min(x, other.x), bottom = min(y, other.y)
        return .init(x: left, y: bottom, width: max(x + width, other.x + other.width) - left,
                     height: max(y + height, other.y + other.height) - bottom)
    }
}

struct RecognizedLine: Equatable {
    var text: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var confidence: Float
    var dateBox: OCRTextBox? = nil
    var currencyBox: OCRTextBox? = nil
    var scriptBox: OCRTextBox? = nil
    /// Keep the original substring bounds when another pass revises the
    /// surrounding prose. A missing box must not shift the later matches.
    var commandBoxes: [OCRTextBox?] = []
    var commandsVerified = false
    var glyphEm: Double? = nil
    var vertical: Bool = false
    var alternatives: [String] = []
    /// The line without the icons read as signs at either end of it.
    var textBox: OCRTextBox? = nil
    /// How much the line rises towards the right, as height over width.
    var slope = 0.0
    var box: OCRTextBox { .init(x: x, y: y, width: width, height: height) }
}

enum OCRLayout {
    /// Aligned gaps in a list can make a slice through several horizontal
    /// sentences look like a column of upright glyphs. Compare glyph centres
    /// and first-pass boxes in Vision's normalised, bottom-left coordinates.
    static func crossesHorizontalRows(x: Double, glyphCenters: [Double], aspect: Double,
                                      lines: [RecognizedLine]) -> Bool {
        let threshold = max(3, (glyphCenters.count + 1) / 2)
        guard lines.count >= threshold else { return false }
        var hits = Set<Int>()
        for row in lines where !row.vertical && row.height > 0 && row.width >= 4 * row.height * aspect
                && row.x <= x && x <= row.x + row.width {
            guard row.text.lazy.filter({ $0.isLetter || $0.isNumber }).prefix(4).count == 4,
                  let index = glyphCenters.firstIndex(where: { row.y <= $0 && $0 <= row.y + row.height })
            else { continue }
            hits.insert(index)
            if hits.count >= threshold { return true }
        }
        return false
    }

    static func readableLines(_ lines: [RecognizedLine], aspectRatio: Double) -> [RecognizedLine] {
        let phoneShape = (1.7...2.5).contains(aspectRatio)
        let clock = lines.first { line in
            guard line.x < 0.4 && line.y > 0.93 else { return false }
            let plain = line.text.range(of: #"^\s*(?:[01]?[0-9]|2[0-3])[:：][0-5][0-9]\s*$"#, options: .regularExpression) != nil
            // The silent-mode icon can be read as 必 or another short glyph.
            // Require a compact clock box as well as right-hand status evidence.
            let iconSuffix = line.width < 0.30 && line.height < 0.04 && line.text.range(
                of: #"^\s*(?:[01]?[0-9]|2[0-3])[:：][0-5][0-9]\s*[1IlAa！!必]{1,2}\s*$"#,
                options: .regularExpression) != nil
            return plain || iconSuffix
        }
        func statusIndicator(_ item: RecognizedLine) -> Bool {
            guard let clock, item.x > 0.65, item.y > 0.93,
                  abs(clock.y - item.y) < max(clock.height, item.height),
                  item.height < 0.05, item.width < 0.32 else { return false }
            // Vision sometimes reads the signal bars and battery as “：！！！の 39分”.
            // Minutes alone are never evidence of a status bar.
            if item.text.range(of: #"^[:：]?[!！|]{2,}の$"#, options: .regularExpression) != nil { return true }
            let compact = item.text.filter { !$0.isWhitespace }
            guard !compact.isEmpty else { return false }
            // A network type and battery may share one box. Vision often
            // recognises signal bars as 三 or = and the Wi-Fi icon as の.
            return compact.range(of: #"^(?:[.:：!！|Il•●◉▮◀︎=三]+[のつ]?|[45]G|LTE|Wi-Fi)?[（(]?(?:100|[0-9]{1,2})%?[）)・]?$|^(?:[45]G|LTE|Wi-Fi|[.:：!！|Il•●◉▮=三]+[のつ]?)$"#,
                                 options: [.regularExpression, .caseInsensitive]) != nil
        }
        let hasStatusBar = phoneShape && lines.contains(where: statusIndicator)
        let navigation: Set<String> = ["帖子", "返回", "关注", "推荐", "首页", "搜索", "通知", "消息", "Post", "Posts", "Home", "Back"]
        let symbols: Set<String> = ["←", "→", "‹", "›", "×", "⌄", "⌃", "⋯"]
        return lines.compactMap { original in
            var line = original
            line.text = original.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.text.isEmpty else { return nil }
            // Only a clock plus right-side status evidence establishes screenshot chrome.
            if hasStatusBar, let clock, original == clock || statusIndicator(original)
                || (line.x > 0.8 && line.width < 0.14 && abs(line.y - clock.y) < clock.height
                    && line.text.range(of: #"^[0-9]{1,2}分$"#, options: .regularExpression) != nil
                    && lines.contains(where: { $0.x < line.x && statusIndicator($0) }))
                || (line.text == "译" && line.width < 0.06 && abs(line.y - clock.y) < clock.height) { return nil }
            if hasStatusBar, (line.y > 0.87 || line.y < 0.07), navigation.contains(line.text) { return nil }
            // A sender avatar is presentation chrome, not an isolated digit.
            // Require both email header labels beside the same small initial.
            if line.text.count == 1, line.text.first?.isLetter == true,
               line.x < 0.16, line.width < 0.08, line.height < 0.05 {
                let nearby = lines.filter { $0.x > line.x + line.width && abs($0.y - line.y) < 0.075 }
                if nearby.contains(where: { $0.text.lowercased().hasPrefix("from:") }),
                   nearby.contains(where: { $0.text.lowercased().hasPrefix("to:") }),
                   nearby.contains(where: { $0.text.contains("@") }) { return nil }
            }
            // A long, thin separator between text regions is decoration. Stars,
            // emoji, mathematical operators and standalone numbers are not.
            if line.width > 0.3, line.height < 0.018,
               line.text.range(of: #"^[─━—_－]{3,}$"#, options: .regularExpression) != nil,
               lines.contains(where: { $0.y > line.y + line.height && $0.text.rangeOfCharacter(from: .alphanumerics) != nil }),
               lines.contains(where: { $0.y + $0.height < line.y && $0.text.rangeOfCharacter(from: .alphanumerics) != nil }) { return nil }
            let hasTextOnRight = lines.contains { other in
                other.x >= line.x + line.width && other.x - line.x - line.width < 0.10
                    && abs(other.y + other.height / 2 - line.y - line.height / 2) < max(other.height, line.height) * 0.6
                    && other.text.rangeOfCharacter(from: .alphanumerics) != nil
            }
            let hasTextOnLeft = lines.contains { other in
                line.x >= other.x + other.width && line.x - other.x - other.width < 0.04
                    && abs(other.y + other.height / 2 - line.y - line.height / 2) < max(other.height, line.height) * 0.6
                    && other.text.rangeOfCharacter(from: .alphanumerics) != nil
            }
            let sameRow: (RecognizedLine) -> Bool = { other in
                abs((other.y + other.height / 2) - (line.y + line.height / 2)) < max(other.height, line.height) * 0.9
            }
            let inlineRelation = ["×", "←", "→", "‹", "›", "<", ">", "=", "＝"].contains(line.text)
                && lines.contains(where: { $0.x + $0.width <= line.x && sameRow($0)
                    && $0.text.rangeOfCharacter(from: .alphanumerics) != nil })
                && lines.contains(where: { $0.x >= line.x + line.width && sameRow($0)
                    && $0.text.rangeOfCharacter(from: .alphanumerics) != nil })
            if symbols.contains(line.text) && !inlineRelation { return nil }
            if hasStatusBar, !inlineRelation, line.y > 0.84 && line.y < 0.945, line.x > 0.82, line.width < 0.09,
               ["=", "＝", "≡", "Q!", "Q！"].contains(line.text),
               lines.contains(where: { $0.x < 0.6 && sameRow($0) && $0.text.count >= 3
                   && $0.text.rangeOfCharacter(from: .letters) != nil
                   && $0.text.rangeOfCharacter(from: .decimalDigits) == nil }) { return nil }
            // An increment/decrement control is identified by its quantity
            // label and number on the same row. '+' elsewhere may be content.
            let quantityControl = lines.contains { other in
                sameRow(other) && other.text.range(of: #"^(?:数量|quantity)\s*[：:]?\s*\d*\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil
            }
            if (["+", "＋", "−", "-"].contains(line.text) || (line.text == "十" && line.confidence < 0.7)), line.width < 0.08,
               quantityControl,
               lines.contains(where: { $0.text.range(of: #"^\d+$"#, options: .regularExpression) != nil && sameRow($0) }),
               !lines.contains(where: { ["=", "×", "÷"].contains($0.text) && sameRow($0) }) { return nil }
            if hasStatusBar, !inlineRelation, [">", "<"].contains(line.text), line.width < 0.06,
               (line.y < 0.10 || line.y > 0.87), (line.x < 0.1 || line.x > 0.7),
               lines.contains(where: { $0 != original && sameRow($0) && $0.text.count > 4 }) { return nil }
            if line.text.range(of: #"^[!！:：.;；,，。・·•…|丨\s]+$"#, options: .regularExpression) != nil,
               !(hasTextOnRight && ["・", "•", "·", "●", ":", "："].contains(line.text)),
               !(hasTextOnLeft && line.text.count <= 3) { return nil }
            if hasStatusBar, line.width < 0.06, line.confidence < 0.55,
               ["く", "へ", "v", "V", "✓", "√", "+", "−", "-", "○", "◯"].contains(line.text),
               lines.contains(where: { ($0.x > line.x + line.width || $0.x + $0.width < line.x)
                   && abs($0.y - line.y) < max($0.height, line.height) }) { return nil }
            // Position/size/confidence alone cannot distinguish a count from a
            // UI badge. Keep standalone digits outside a confirmed status bar.
            // This is an exact standalone UI label, never a substring replacement.
            if hasStatusBar, ["显示翻译", "查看翻译", "Translate post", "Show translation"].contains(line.text) { return nil }
            // Some screenshot icons are returned in the same observation as a
            // bottom action. Restrict cleanup to known actions, never sentences.
            if hasStatusBar, line.y < 0.15, line.text.range(of: #"^[!！]\s*(?:カートに追加する|購入手続きへ|Checkout|View tickets)(?:\s|/|／|$)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                line.text = String(line.text.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            return line
        }
    }

    /// All the text as one string, in reading order.
    static func assemble(_ lines: [RecognizedLine], aspect: Double = 2.17) -> String {
        guard lines.contains(where: \.vertical) else {
            return ScreenArrangement.plainText(ScreenArrangement.blocks(lines, aspect: aspect, pixels: nil, clean: false).blocks)
        }
        let ordered = orderedLines(lines)
        guard !ordered.isEmpty else { return "" }
        let heights = ordered.map(\.height).sorted()
        let typicalHeight = heights[heights.count / 2]
        var result = ""
        var previous: RecognizedLine?
        for line in ordered {
            if let last = previous {
                if startsParagraph(after: last, line: line, typicalHeight: typicalHeight) { result += "\n\n" }
                else if isAmount(last.text) || isAmount(line.text) || ReadingBlock.isListRow(line.text) { result += "\n" }
                else { result += needsSpace(between: last.text, and: line.text) ? " " : "" }
            }
            result += line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            previous = line
        }
        return result
    }

    /// The pieces to translate. From 3.0.0 (54) the screen's own arrangement
    /// decides them; a page with vertical columns has none and is read in order.
    static func readingBlocks(_ lines: [RecognizedLine], aspect: Double = 2.17, pixels: ScreenPixels? = nil, clean: Bool = false) -> [ReadingBlock] {
        guard lines.contains(where: \.vertical) else {
            return ScreenArrangement.blocks(lines, aspect: aspect, pixels: pixels, clean: clean).blocks
        }
        let ordered = orderedLines(lines)
        guard !ordered.isEmpty else { return [] }
        let heights = ordered.map(\.height).sorted()
        let typical = heights[heights.count / 2]
        let candidates = ordered.filter { !$0.text.contains("\n") && !$0.text.contains("：") }
        let bodyEms = candidates.filter { endsSentence($0.text) && $0.text.count >= 10 }.map(estimatedEm).sorted()
        let ems = bodyEms.count >= 2 ? bodyEms : candidates.map(estimatedEm).sorted()
        let typicalEm = ems.isEmpty ? 0 : ems[ems.count / 2]
        var blocks: [ReadingBlock] = []
        var previous: RecognizedLine?
        for (index, line) in ordered.enumerated() {
            let bounds = OCRTextBox(x: line.x, y: line.y, width: line.width, height: line.height)
            let sourceBox: OCRTextBox? = bounds.isValid ? bounds : nil
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Stacked form values arrive as one line holding several rows.
            let rows = max(1, text.components(separatedBy: "\n").count)
            let lineSize = (line.vertical ? line.width : line.height) / Double(rows)
            let measuredLine: Double? = sourceBox != nil && lineSize.isFinite && lineSize > 0 ? lineSize : nil
            let field = text.range(of: #"(?:価格|价格|数量|合計|总计|Quantity|Price|Total)[：:]|[¥￥$€£]\s*\d|\d[\d,.，．]*\s*(?:円|元|日元|yen|USD|JPY)"#,
                options: [.regularExpression, .caseInsensitive]) != nil && text.count < 160
            let dateOrTime = text.range(of: #"^(?:\d{4}[/.-]\d{1,2}[/.-]\d{1,2}|(?:(?:OPEN|START|開場|開演)\s*[|｜:：]?\s*)?\d{1,2}[:：]\d{2}(?:\s*[~〜～–-]\s*\d{1,2}[:：]\d{2})?)$"#,
                options: [.regularExpression, .caseInsensitive]) != nil
            let prose = text.count >= 18 && (endsSentence(text) || text.contains("。") || endsInLatinConnector(text))
            let choiceHeading = text.count < 90 && ["必須選択", "必选", "Required", "Optional"].contains(where: text.contains)
            let heading = text.rangeOfCharacter(from: .alphanumerics) != nil && !isMetadata(text) && !field && !dateOrTime && !prose && !isAmount(text) && !ReadingBlock.isListRow(text) && !text.contains("\n") && text.count <= 180
                && (choiceHeading || (line.height > typical * 1.2 && estimatedEm(line) > typicalEm * 1.08) || estimatedEm(line) > typicalEm * 1.22)
            let next = index + 1 < ordered.count ? ordered[index + 1] : nil
            let listLike: (RecognizedLine?) -> Bool = { other in
                guard let other else { return false }
                let gap = abs(line.y - other.y)
                return text.count <= 90 && other.text.count <= 90
                    && !endsSentence(text) && !endsSentence(other.text)
                    && !(line.y > other.y ? japaneseWrap(after: line, line: other) : japaneseWrap(after: other, line: line))
                    && !isMetadata(text) && !isMetadata(other.text)
                    && !isAmount(text) && !isAmount(other.text)
                    && abs(line.x - other.x) < 0.05
                    && max(line.height, other.height) / max(0.0001, min(line.height, other.height)) < 1.3
                    && gap > max(line.height, other.height) * 1.6 && gap < max(line.height, other.height) * 8
            }
            let wrappedProse = previous.map { japaneseWrap(after: $0, line: line) } == true
                || next.map { japaneseWrap(after: line, line: $0) } == true
            let list = ReadingBlock.isListRow(text) || (!wrappedProse && !heading && !field && !dateOrTime && (listLike(previous) || listLike(next)))
            let kind: ReadingBlock.Kind = field || dateOrTime ? .field : (heading ? .heading : (list ? .listItem : .paragraph))
            if let last = previous, let block = blocks.last {
                let near = !startsParagraph(after: last, line: line, typicalHeight: typical)
                // Wrapped headings remain one heading; list options stay separate.
                let continuation = block.kind == kind && (kind == .paragraph || kind == .heading) && near
                let wrappedList = block.kind == .listItem && ReadingBlock.isListRow(block.text)
                    && !ReadingBlock.isListRow(text) && kind == .paragraph && near
                    && !endsSentence(last.text) && line.x >= last.x - 0.015
                let captionGap = last.y - (line.y + line.height)
                let nearCaption = captionGap >= -max(last.height, line.height) * 0.4
                    && captionGap < max(last.height, line.height) * 1.2
                let bilingualHeading = (block.kind == .heading || block.kind == .paragraph) && nearCaption && !endsSentence(block.text)
                    && block.text.count <= 24 && block.text.range(of: #"[\p{Han}\p{Hiragana}\p{Katakana}]"#, options: .regularExpression) != nil && text.count < 50
                    && text.range(of: #"^[A-Za-z][A-Za-z'’ &/-]+$"#, options: .regularExpression) != nil
                    && abs(line.x - last.x) < 0.04 && abs(line.width - last.width) < 0.2
                    && line.height <= last.height * 1.1
                if continuation || wrappedList || bilingualHeading {
                    blocks[blocks.count - 1].text += (bilingualHeading ? " / " : needsSpace(between: block.text, and: text) ? " " : "") + text
                    if let sourceBox {
                        blocks[blocks.count - 1].sourceBox = block.sourceBox.map { $0.union(sourceBox) } ?? sourceBox
                        // A piece beside the previous one adds no row to the box.
                        let overlap = line.vertical
                            ? min(line.x + line.width, last.x + last.width) - max(line.x, last.x)
                            : min(line.y + line.height, last.y + last.height) - max(line.y, last.y)
                        let sameRow = line.vertical == last.vertical
                            && overlap > 0.5 * min(line.vertical ? line.width : line.height, last.vertical ? last.width : last.height)
                        blocks[blocks.count - 1].sourceLineCount = block.sourceBox == nil ? rows
                            : (block.sourceLineCount ?? 1) + (sameRow ? 0 : rows)
                        blocks[blocks.count - 1].sourceLineHeight = [block.sourceLineHeight, measuredLine].compactMap { $0 }.max()
                    }
                    previous = line; continue
                }
            }
            blocks.append(.init(id: blocks.count + 1, text: text, kind: kind, sourceBox: sourceBox,
                                sourceVertical: line.vertical ? true : nil,
                                sourceLineHeight: measuredLine, sourceLineCount: sourceBox == nil ? nil : rows))
            previous = line
        }
        return blocks
    }

    private static func orderedLines(_ input: [RecognizedLine]) -> [RecognizedLine] {
        let vertical = input.filter(\.vertical)
        if !vertical.isEmpty {
            // Vertical Japanese: top to bottom within a column, columns right to left.
            // Keep each detected column intact; never row-join it with horizontal text.
            let ordered = vertical.sorted { $0.x == $1.x ? $0.y > $1.y : $0.x > $1.x }
            let horizontal = orderedLines(input.filter { !$0.vertical })
            let top = vertical.map { $0.y + $0.height }.max() ?? 0
            let split = horizontal.firstIndex { $0.y + $0.height < top } ?? horizontal.count
            return Array(horizontal.prefix(split)) + ordered + Array(horizontal.dropFirst(split))
        }
        let measured = input.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { line in
            var line = line; line.glyphEm = estimatedEm(line); return line
        }
        // Beside vertical columns: band by band, and inside a band cell by cell,
        // so a sentence wrapped beside an icon is read whole.
        return bands(measured).flatMap { cellRows($0) }.flatMap { row -> [RecognizedLine] in
            // Vision sometimes splits one visual line into adjacent text boxes.
            var joined: [RecognizedLine] = []
            for line in row.sorted(by: { $0.x < $1.x }) {
                if var last = joined.last, line.x - (last.x + last.width) < max(0.025, min(line.height, last.height) * 0.7) {
                    last.text += (needsSpace(between: last.text, and: line.text) ? " " : "") + line.text
                    last.width = max(last.x + last.width, line.x + line.width) - last.x
                    last.confidence = min(last.confidence, line.confidence)
                    joined[joined.count - 1] = last
                } else { joined.append(line) }
            }
            return joined
        }
    }

    /// Lines grouped into visual rows by their vertical centres, top down.
    /// Grouping uses geometry rather than a non-transitive fuzzy sort comparator.
    private static func simpleRows(_ lines: [RecognizedLine]) -> [[RecognizedLine]] {
        let topDown = lines.sorted { ($0.y + $0.height) > ($1.y + $1.height) }
        var rows: [[RecognizedLine]] = []
        for line in topDown {
            if let last = rows.last, let anchor = last.first,
               abs((line.y + line.height / 2) - (anchor.y + anchor.height / 2))
                < min(line.height, anchor.height) * 0.45 {
                rows[rows.count - 1].append(line)
            } else { rows.append([line]) }
        }
        return rows
    }

    /// Horizontal bands of the screen: a line joins the band above when it
    /// overlaps the band's vertical extent (directly, or through a taller
    /// neighbour) by at least three tenths of its own height.
    static func bands(_ lines: [RecognizedLine]) -> [[RecognizedLine]] {
        let topDown = lines.sorted { ($0.y + $0.height) > ($1.y + $1.height) }
        var bands: [[RecognizedLine]] = []
        var bottom = 0.0
        for line in topDown {
            let inside = (line.y + line.height) - max(bottom, line.y)
            if !bands.isEmpty, inside > line.height * 0.3 {
                bands[bands.count - 1].append(line); bottom = min(bottom, line.y)
            } else { bands.append([line]); bottom = line.y }
        }
        return bands
    }

    /// The rows of one band. A band of a single row stays as it is. A band
    /// with stacked lines is split at vertical gutters into cells, read left
    /// to right, each cell top down (recursively, for cells within cells).
    static func cellRows(_ band: [RecognizedLine]) -> [[RecognizedLine]] {
        let simple = simpleRows(band)
        guard simple.count > 1 else { return simple }
        var cells: [[RecognizedLine]] = []
        var edge = -1.0
        for line in band.sorted(by: { $0.x < $1.x }) {
            if cells.isEmpty || line.x - edge > 0.025 { cells.append([line]) }
            else { cells[cells.count - 1].append(line) }
            edge = max(edge, line.x + line.width)
        }
        guard cells.count > 1 else { return simple }
        return cells.flatMap { cell in bands(cell).flatMap { cellRows($0) } }
    }

    private static func startsParagraph(after last: RecognizedLine, line: RecognizedLine, typicalHeight: Double) -> Bool {
        if last.vertical || line.vertical { return true }
        // A post header (name, @handle, · and a short time) is its own line,
        // not the start of the post's text.
        if isPostHeader(last.text) { return true }
        if japaneseWrap(after: last, line: line) { return false }
        if line.text.range(of: #"^(?:[（(]注[）)]|※)"#, options: .regularExpression) != nil { return true }
                let gap = last.y - (line.y + line.height)
                let overlap = min(last.x + last.width, line.x + line.width) - max(last.x, line.x)
                let differentColumn = overlap < min(last.width, line.width) * 0.2
        let containsRows = last.text.contains("\n") || line.text.contains("\n")
                // A title and its description often have little whitespace but
                // visibly different type sizes. Do not glue them together.
        let latinWrap = endsInLatinConnector(last.text)
        let latinPair = [last.text, line.text].allSatisfy { $0.count >= 8 && !$0.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) }
        let emChange = max(estimatedEm(last), estimatedEm(line)) / max(0.0001, min(estimatedEm(last), estimatedEm(line)))
                let sizeChange = !latinWrap && (!latinPair || emChange > 1.16)
                    && max(last.height, line.height) / max(0.0001, min(last.height, line.height)) > 1.16
                    && gap > min(last.height, line.height) * 0.28
                let independentShortRow = last.text.count < 28 && line.text.count > 28
                    && !latinWrap
                    && gap > min(last.height, line.height) * 0.05
                    && !last.text.hasSuffix("/")
                    && !(last.height > typicalHeight * 1.15 && line.height > typicalHeight * 1.15)
        let bilingualLabel = last.text.count <= 90 && !endsSentence(last.text)
            && last.text.rangeOfCharacter(from: .decimalDigits) == nil
            && last.text.range(of: #"[\p{Han}\p{Hiragana}\p{Katakana}].*[／/]\s*[A-Za-z]"#, options: .regularExpression) != nil
            && endsSentence(line.text) && line.text.count >= 20
            && gap > min(last.height, line.height) * 0.28
        let noteBoundary = ["すべて税込", "税込", "税抜", "Tax included", "All prices include tax."].contains(last.text)
        let scriptTransition = endsSentence(last.text)
            && (JapaneseText.kanaCount(last.text) >= 2) != (JapaneseText.kanaCount(line.text) >= 2)
        return isMetadata(last.text) || isMetadata(line.text) || noteBoundary || scriptTransition || containsRows || gap > max(last.height, line.height) * 0.85 || differentColumn || sizeChange || independentShortRow || bilingualLabel
    }

    private static func japaneseWrap(after last: RecognizedLine, line: RecognizedLine) -> Bool {
        // Japanese web prose wraps inside words. Font boxes vary between kana,
        // kanji and linked text, so height alone must not split the sentence.
        guard !last.vertical, !line.vertical,
              !last.text.contains("\n"), !line.text.contains("\n"),
              !ReadingBlock.isListRow(last.text), !ReadingBlock.isListRow(line.text),
              !endsSentence(last.text), last.text.count >= 18, last.width >= 0.5,
              last.text.range(of: #"[／/]\s*[A-Za-z]"#, options: .regularExpression) == nil,
              JapaneseText.kanaCount(last.text) >= 2, JapaneseText.kanaCount(line.text) >= 1,
              line.text.range(of: #"^(?:[（(]注[）)]|※)"#, options: .regularExpression) == nil,
              abs(last.x - line.x) < 0.04 else { return false }
        let gap = last.y - (line.y + line.height)
        let emRatio = max(estimatedEm(last), estimatedEm(line)) / max(0.0001, min(estimatedEm(last), estimatedEm(line)))
        return gap >= -min(last.height, line.height) * 0.25
            && gap <= max(last.height, line.height) * 1.2 && emRatio < 1.2
    }

    static func isPostHeader(_ text: String) -> Bool {
        text.count <= 60 && text.range(of: #"[@＠][A-Za-z0-9_.]{2,30}\s*[・•·]\s*\S{1,8}$"#, options: .regularExpression) != nil
    }

    private static func isAmount(_ text: String) -> Bool {
        let normalized = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        return normalized.range(of: #"^\s*[¥￥$€£]?\s*[0-9][0-9\s,.]*(?:円|元|日元|ドル|yen|JPY|USD)?(?:起|から|〜|~)?\s*(?:[（(]\s*(?:税込|税抜|税別|含税|税前|tax included|incl\.? tax)\s*[）)])?\s*$"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return "。！？.!?".contains(last)
    }

    private static func isMetadata(_ text: String) -> Bool {
        // Sender/recipient/URL rows are fields, not an implied bulleted list.
        text.range(of: #"^\S+@\S+$"#, options: .regularExpression) != nil || text.hasPrefix("https://") || text.hasPrefix("http://")
            || text.range(of: #"^(?:From|To|Cc|Bcc|Subject|送信者|宛先|件名|发件人|收件人)[：:]"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func endsInLatinConnector(_ text: String) -> Bool {
        !endsSentence(text) && text.range(of: #"\b(?:at|before|after|the|a|an|on|of|in|to|and|or|from|for|with|by|until|between|during|is|are|was|be|than)\s*$"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func estimatedEm(_ line: RecognizedLine) -> Double {
        if let estimate = line.glyphEm { return estimate }
        // A lowercase heading may have the same bounding-box height as a body
        // line with descenders. Horizontal glyph size provides a second cue.
        let units = line.text.unicodeScalars.reduce(0.0) { total, scalar in
            if scalar.value >= 0x2E80 { return total + 1 }
            if CharacterSet.whitespaces.contains(scalar) { return total + 0.28 }
            if CharacterSet.uppercaseLetters.contains(scalar) { return total + 0.65 }
            if CharacterSet.alphanumerics.contains(scalar) { return total + 0.5 }
            return total + 0.3
        }
        return line.width / max(1, units)
    }

    static func isMenuPrice(_ text: String) -> Bool {
        let currency = #"[¥￥$€£]|円|元|yen|JPY|USD"#
        if isAmount(text) { return text.range(of: currency, options: [.regularExpression, .caseInsensitive]) != nil }
        return text.range(of: #"^\s*(?:[¥￥$€£]\s*[\d,.]+|[\d,.]+\s*(?:円|元|日元|yen|JPY|USD))\s*(?:[¥￥$€£]\s*[\d,.]+|[\d,.]+\s*(?:円|元|日元|yen|JPY|USD))\s*$"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func needsSpace(between left: String, and right: String) -> Bool {
        guard let a = left.unicodeScalars.last, let b = right.unicodeScalars.first else { return false }
        if "、。，．：；！？)]}）］｝」』】〉》,.;:!?".unicodeScalars.contains(b)
            || "([{（［｛「『【〈《".unicodeScalars.contains(a) { return false }
        let latin: (UnicodeScalar) -> Bool = { $0.value < 0x3000 }
        return latin(a) && latin(b)
    }
}

import Foundation

/// Where a text sits on its screen. Saved with the block, because it needs the
/// picture to tell; results from before 3.0.0 (54) have none.
struct ScreenPlace: Codable, Equatable, Sendable {
    enum Edge: String, Codable, Sendable { case left, center, right }
    /// What the whole screen is, when that is plain to see.
    enum Page: String, Codable, Sendable {
        case plain
        /// Cells on the same lines, row after row.
        case table
        /// Names with a value each: settings, a product's data, an order.
        case fields
        /// Fields that add up to a total.
        case receipt
        /// Times down one side, what happens then beside them.
        case schedule
        /// Things with prices.
        case menu
        /// Bubbles on both sides.
        case chat
        /// Posts or comments, one under the other.
        case feed
        /// Paragraphs to read.
        case article
        /// Numbered steps or recipes.
        case steps
        /// To-do or packing checklist.
        case checklist
        /// Shipping / order tracking timeline.
        case tracking
        /// Boarding pass, train ticket, admission pass.
        case ticket
        /// Transit transfer route.
        case route
        /// Product list or shopping cart.
        case products
        /// User ratings and reviews.
        case reviews
        /// Modal alert or notification dialog.
        case dialog
        /// Email message with headers and body.
        case mail
        /// Input form with labels and fields.
        case form
        /// Multiple-choice quiz question.
        case quiz
        /// Metric / KPI stat dashboard.
        case stats
        /// Monthly calendar or weather forecast grid.
        case calendar
        /// Source code or terminal session (code kept verbatim, comments translated).
        case code
        /// Song lyrics or poetry.
        case lyrics
        /// Poster or signage with strong size hierarchy.
        case poster

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = ScreenPlace.Page(rawValue: raw) ?? .plain
        }
    }

    var row: Int
    /// The edge the text keeps, and the line it keeps it on (0–1 across the content).
    var edge: Edge
    var line: Double
    /// Set apart from the text above it in its own column.
    var far: Bool
    /// Inside a button, a bubble or a label of its own.
    var boxed: Bool
    /// Its position in reading order, and that of the text above it in its own column.
    var order = 0
    var above: Int?
    /// Beside the point: a time, a count, a small print. Set in grey.
    var quiet = false
    /// A thin line above its row.
    var ruled = false
    var page: Page
    /// Visual emphasis (semibold): headings, buttons, prices, titles. Optional for backward compatibility.
    var bold: Bool? = nil
    /// Prominent heading line: semibold plus 6pt extra top spacing.
    var heading: Bool? = nil
    /// Short button / pill with background or border: outlined capsule (h 34, r 17, 1pt 45% accent, semibold).
    var pill: Bool? = nil
    /// Price value: monospaced digits and semibold.
    var price: Bool? = nil
    /// Section boundary (20pt spacing + 10% hairline above).
    var section: Bool? = nil
    /// Stanza / blank break (20pt spacing without hairline, e.g. between lyric stanzas).
    var stanza: Bool? = nil
    /// Monospaced rendering (code, compact calendars).
    var monospaced: Bool? = nil
    /// Accent-colored text (e.g. step numbers).
    var accent: Bool? = nil
    /// Timeline marker for tracking pages ("current", "past", "last").
    var timeline: String? = nil
    /// Non-comment code line that must stay untranslated.
    var codeVerbatim: Bool? = nil
    /// Region-level page kind inside a partitioned screen.
    var region: Page? = nil
    /// Vision supplied separate word bounds and the original bullet lies outside the overlay.
    var outsideBullet: Bool? = nil
}

/// One text on the screen: a line, or a sentence whose wrapped lines are
/// joined. Distances are in screen widths, from the top left.
struct ScreenText: Equatable {
    var text: String
    var x: Double, right: Double, top: Double, bottom: Double
    /// The middle of its first line, and that line's height and letter width.
    var first: Double, size: Double, em: Double
    /// Where its last line ends.
    var lastRight: Double
    /// The recognised lines it was read from, and how many rows they fill.
    var lines: [Int] = []
    var count = 1
    /// The middle of its last line, and how far that is below the one before.
    var last = 0.0, pitch: Double?
    /// It began with a bullet.
    var marked = false
    /// Its lines all begin at one place.
    var flush = true
    /// An amount of money, with its sign or, among others that have one, without.
    var price = false

    /// Edges of the button, bubble or label around it; its own without one.
    var left = 0.0, end = 0.0, boxed = false
    var edge = ScreenPlace.Edge.left, line = 0.0
    var far = false, quiet = false, ruled = false
    var above: Int?
    /// Round 3 1.3 visual style marks.
    var bold = false, heading = false, pill = false, section = false, stanza = false
    var monospaced = false, accent = false
    var timeline: String? = nil
    var codeVerbatim = false
    var region: ScreenPlace.Page? = nil

    var middle: Double { (left + end) / 2 }
}

/// 3.0.0 (54): one set of rules for every screen. A text keeps the line it
/// stands on (its left edge, its right edge or its middle); texts share a row
/// only where they really are beside each other; and a gap, a card's edge or a
/// picture sets them apart. Nothing here counts columns or knows a kind of
/// page. The few rules for tables, menus and chats come on top, each only
/// where its shape is plainly there.
enum ScreenArrangement {
    struct Result: Equatable {
        var page: ScreenPlace.Page
        var rows: [[ScreenText]]
    }

    /// Everything at once: lines as recognised, to rows of texts.
    /// - Parameter clean: leave out what is not the page's own text: the status
    ///   bar, lone letters read off icons, and print on things in a photo.
    static func read(_ lines: [RecognizedLine], aspect: Double, pixels: ScreenPixels?, clean: Bool = true, forTranslation: Bool = false) -> Result {
        let level = levelled(lines, aspect: aspect)
        var texts = self.texts(level ?? lines, aspect: aspect, clean: clean, pixels: level == nil ? pixels : nil, forTranslation: forTranslation)
        if clean { texts = withoutStatusBar(texts, aspect: aspect) }
        // A tilted photo has no buttons to find, and its pixels are elsewhere.
        let photo = level != nil || leans(lines)
        let page = arrange(texts, aspect: aspect, pixels: level == nil ? pixels : nil, photo: photo)
        // Pure punctuation is normally filtered out twice during grouping.
        // Restore individual rows only next to code that was recognised
        // without them. Keep the actual source index for review and export.
        guard page.page == .code else { return page }
        var code = page.rows.joined().filter(\.monospaced)
        let count = texts.count
        let input = level ?? lines
        let candidates = input.indices.filter { ScreenPages.isCodeDelimiter(input[$0].text) }
            .sorted { input[$0].y > input[$1].y }
        for index in candidates {
            let line = input[index], height = line.height * aspect
            let top = (1 - line.y - line.height) * aspect, middle = top + height / 2
            guard !texts.contains(where: { $0.lines.contains(index) || abs($0.first - middle) < 0.5 * $0.size }),
                  code.contains(where: {
                      abs($0.first - middle) < 2.7 * max(height, $0.size)
                          && (0.45...1.6).contains(height / $0.size) && line.x >= $0.x - 5 * $0.size
                          && line.x < $0.right + $0.size
                  }) else { continue }
            let mark = ScreenText(text: line.text, x: line.x, right: line.x + line.width, top: top, bottom: top + height,
                                  first: middle, size: height, em: line.width / Double(line.text.count),
                                  lastRight: line.x + line.width, lines: [index], last: middle)
            texts.append(mark)
            code.append(mark)
        }
        guard texts.count > count else { return page }
        texts.sort { $0.top < $1.top }
        let restored = arrange(texts, aspect: aspect, pixels: level == nil ? pixels : nil, photo: photo)
        return restored.page == .code ? restored : page
    }

    // MARK: Tilt

    /// Some lines rise or fall, all the same way: a photo, even where most of
    /// its lines were read as level.
    static func leans(_ lines: [RecognizedLine]) -> Bool {
        let long = lines.filter { $0.width > 0.12 && $0.text.count >= 4 }, tilted = long.filter { abs($0.slope) > 0.03 && abs($0.slope) < 0.4 }
        guard tilted.count >= 3, tilted.count * 4 >= long.count else { return false }
        return Set(tilted.map { $0.slope > 0 }).count == 1
    }

    /// A photo held at an angle: the lines turned back to level, or nil when
    /// they are level already. The angle may change down the page, as on a
    /// board seen from the side.
    static func levelled(_ lines: [RecognizedLine], aspect: Double) -> [RecognizedLine]? {
        // Short lines are measured too roughly to tell.
        func longer(than width: Double) -> [RecognizedLine] { lines.filter { $0.width > width && $0.text.count >= 4 && abs($0.slope) < 0.4 } }
        var long = longer(than: 0.2)
        if long.count < 4 { long = longer(than: 0.12) }
        let weight = long.reduce(0) { $0 + $1.width }
        let tilted = long.filter { abs($0.slope) > 0.012 }
        guard long.count >= 3, weight > 0, tilted.reduce(0, { $0 + $1.width }) > weight * 0.4 else { return nil }
        let rising = tilted.filter { $0.slope > 0 }.count
        guard rising == 0 || rising == tilted.count else { return nil }
        // An exact zero among them is a line whose slope was not measured.
        if tilted.count >= 3 { long.removeAll { $0.slope == 0 } }
        let measured = long.reduce(0) { $0 + $1.width }
        // slope = middle + change · (y − centre), by least squares.
        func y(_ line: RecognizedLine) -> Double { (1 - line.y - line.height / 2) * aspect }
        let centre = long.reduce(0) { $0 + $1.width * y($1) } / measured
        let middle = long.reduce(0) { $0 + $1.width * $1.slope } / measured
        let spread = long.reduce(0) { $0 + $1.width * pow(y($1) - centre, 2) }
        let change = long.count >= 5 && spread > 0
            ? long.reduce(0) { $0 + $1.width * (y($1) - centre) * ($1.slope - middle) } / spread : 0
        let steady = abs(change) * aspect < 0.03
        return lines.map { line in
            var line = line
            let slope = steady ? middle : middle + change * (y(line) - centre)
            let shift = (x: steady ? slope * (y(line) - aspect / 2) : 0, y: slope * (line.x + line.width / 2 - 0.5))
            // The upright box around a slanting line is taller than the line.
            let height = max(line.height * 0.5, line.height - line.width * abs(slope) / aspect)
            let middle = line.y + line.height / 2 - shift.y / aspect
            line.height = height; line.y = middle - height / 2
            line.x -= shift.x
            if var box = line.textBox { box.x -= shift.x; box.y = line.y; box.height = height; line.textBox = box }
            line.slope = 0
            return line
        }
    }

    // MARK: Signs

    static func isCJK(_ character: Character?) -> Bool {
        character?.unicodeScalars.first.map { $0.value >= 0x2E80 } ?? false
    }

    /// The width of a text in its own letters: 1 for a character as wide as it is high.
    static func units(_ text: String) -> Double {
        text.unicodeScalars.reduce(0) { sum, scalar in
            sum + (scalar.value >= 0x2E80 ? 1 : scalar == " " ? 0.28 : CharacterSet.uppercaseLetters.contains(scalar) ? 0.65
                   : CharacterSet.decimalDigits.contains(scalar) ? 0.58 : CharacterSet.alphanumerics.contains(scalar) ? 0.5 : 0.3)
        }
    }

    static func isFigure(_ text: String) -> Bool { text.filter(\.isNumber).count * 2 >= text.count }

    static func hasPrice(_ text: String) -> Bool {
        text.range(of: #"[¥￥$€£₩]\s?\d|\d\s?[円元원]"#, options: .regularExpression) != nil
    }

    static func isQuantityLabel(_ text: String) -> Bool {
        ["quantity", "qty", "数量"].contains(text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " :：")))
    }

    /// The sign of an amount is easily lost, and 円 is read as a letter. Where
    /// other amounts are plain to see, a bare number on their edge is one too.
    private static func isBarePriceCandidate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.range(of: #"^[^\p{L}\p{N}]{0,2}\d{1,6}(?:[,，]\d{3})*(?:\.\d{1,2})?\s?[A-Z]?$"#, options: .regularExpression) != nil else {
            return false
        }
        // Exclude standalone 4-digit years (e.g. 2026) and single-decimal star ratings (0.0–5.0).
        let digitsOnly = trimmed.trimmingCharacters(in: CharacterSet.decimalDigits.union(CharacterSet(charactersIn: ".,")).inverted)
        if digitsOnly.range(of: #"^(?:19|20)\d{2}$"#, options: .regularExpression) != nil { return false }
        if digitsOnly.range(of: #"^[0-5]\.\d$"#, options: .regularExpression) != nil { return false }
        return true
    }

    private static func findPrices(_ texts: inout [ScreenText]) {
        func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        // A count can share a price column's edge. Only exclude the label's
        // immediate value, so a separate price farther along the row still counts.
        var quantities = Set<Int>()
        for label in texts where isQuantityLabel(label.text) {
            let peers = texts.indices.filter {
                texts[$0].x >= label.right && abs(texts[$0].first - label.first) < 0.5 * min(texts[$0].size, label.size)
            }
            if let index = peers.min(by: { texts[$0].x < texts[$1].x }),
               matches(texts[index].text, #"^\s*\d+(?:[,，]\d{3})*\s*$"#) {
                quantities.insert(index)
            }
        }
        let explicitPrices = texts.indices.filter { hasPrice(texts[$0].text) }
        let clear = texts.indices.filter { index in
            guard !quantities.contains(index) else { return false }
            let text = texts[index]
            if hasPrice(text.text) { return true }
            guard matches(text.text, #"^[^\p{L}\p{N}]{0,2}(?:\d{1,3}(?:[,，.]\d{3})+\s?[A-Z~〜～]?|\d{2,6}\s?[~〜～])$"#) else { return false }
            // Three counts or more in a row are likes and views.
            return texts.filter { abs($0.first - text.first) < 0.4 * text.size && isFigure($0.text) }.count < 3
        }
        for index in clear where clear.count >= 2 || hasPrice(texts[index].text) { texts[index].price = true }

        // B2: If a right-aligned column has even a single explicit currency price, bare numbers
        // of matching format aligned to that column are treated as prices for layout only (never adding "¥").
        guard clear.count >= 2 || !explicitPrices.isEmpty else { return }
        let anchors = clear.count >= 2 ? clear : explicitPrices
        let anchorHasDecimals = anchors.contains { texts[$0].text.contains(".") }
        for index in texts.indices where !texts[index].price && !quantities.contains(index) && isBarePriceCandidate(texts[index].text) {
            let text = texts[index]
            // Avoid tables / stat grids with 3+ numeric columns on the same row.
            let sameRowFigures = texts.filter { abs($0.first - text.first) < 0.4 * text.size && isFigure($0.text) }.count
            guard sameRowFigures < 3 else { continue }
            if !anchorHasDecimals && text.text.contains(".") { continue }
            let alignedRight = anchors.contains { anchor in
                texts[anchor].right > 0.55 && abs(texts[anchor].right - text.right) < 0.025
            }
            let alignedLeft = clear.count >= 2 && anchors.contains { abs(texts[$0].x - text.x) < 0.007 }
            if alignedRight || alignedLeft {
                texts[index].price = true
            }
        }
    }

    // MARK: Lines into sentences

    /// A price, a note, a numbered step, an answer to choose, an address or a
    /// label with its colon begins something of its own.
    private static func startsAnew(_ text: String) -> Bool {
        text.range(of: #"^(?:[¥￥$€£]\s?\d|※|[•・●▪◦‣☑☐✓✔✅□■]\s*\S|\[[xX\s]\]\s*\S|[①-⑳]|[(（]?[0-9A-Ha-h][.)．）、]\s*(?=\D)|[^\s：:、。,.]{1,10}[：:](?!\d|//)|[A-Za-z0-9.\-]+\.[a-z]{2,}/\S*$)"#, options: .regularExpression) != nil
    }

    /// Any explicit list marker (bullet, Japanese middle dot, checkbox, or numbered prefix).
    private static func isListItemStart(_ text: String) -> Bool {
        text.range(of: #"^\s*(?:[•・●▪◦‣☑☐✓✔✅□■\-–—]|\[[xX\s]\]|[①-⑳]|[(（]?[0-9]{1,2}[.)．）、])\s*\S"#, options: .regularExpression) != nil
    }

    private static func endsWithOpenClause(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last, !"。！？.!?…".contains(last) else { return false }
        if "、，,;：（([「『【".contains(last) { return true }
        if isCJK(last) && "のをにでがはとへやてしかも".contains(last) { return true }
        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        if let lastWord = words.last?.lowercased(), words.count >= 3 {
            let dangling: Set<String> = [
                "to", "of", "in", "on", "at", "for", "with", "from", "by", "into", "onto",
                "before", "after", "near", "under", "over", "through", "during", "without",
                "the", "a", "an", "and", "or", "but", "that", "which", "who", "when", "where",
                "is", "are", "was", "were", "be", "been", "will", "should", "must", "can"
            ]
            if dangling.contains(lastWord) { return true }
        }
        return false
    }

    private static let bullet = #"^\s*[•●▪◦‣]\s*\S"#
    private static let edgeSymbols = #"^[^\p{L}\p{N}¥￥$€£₩※(（「『【〈<#@+\-）」』】)・☑☐✓✔✅□■★☆①-⑳]+|[\s=•…·|＝]+$"#

    /// Icons read as a sign at either end of a line are not part of it.
    static func trimmed(_ text: String) -> String {
        let leadingTrimmed = text.trimmingCharacters(in: .whitespaces)
        if leadingTrimmed.hasSuffix("…"), ScreenPages.ambiguousStatement(leadingTrimmed) { return leadingTrimmed }
        if leadingTrimmed.range(of: #"^(?:\[[xX\s]\]|//|/\*|--\s|\$\s)\s*\S"#, options: .regularExpression) != nil {
            return leadingTrimmed.replacingOccurrences(of: #"[\s=•…·|＝]+$"#, with: "", options: .regularExpression)
        }
        var kept = text.replacingOccurrences(of: edgeSymbols, with: "", options: .regularExpression)
        // The arrow at the end of a row that opens something.
        if !kept.contains(where: { "<＜〈".contains($0) }) {
            kept = kept.replacingOccurrences(of: #"[\s>＞›〉]+$"#, with: "", options: .regularExpression)
        }
        return kept.isEmpty ? text : kept
    }

    private static func endsWithPrice(_ text: String) -> Bool {
        text.range(of: #"(?:[¥￥$€£]\s?\d[\d,.]*|\d\s?(?:円|元|日元))\s*$"#, options: .regularExpression) != nil
    }

    /// What goes between two pieces of one sentence.
    private static func space(_ first: String, _ second: String) -> String {
        guard let last = first.last, let next = second.first else { return "" }
        return isCJK(last) || isCJK(next) || "([{".contains(last) || ")]},.!?:;%".contains(next) ? "" : " "
    }

    /// Evidence of a continuation at the break itself, independent of width.
    private static func continuesAtMark(_ first: String, _ second: String) -> Bool {
        guard let last = first.last, let next = second.first, !(endsWithPrice(first) && endsWithPrice(second)) else { return false }
        return "をぁぃぅぇぉっゃゅょァィゥェォッャュョーン々、。，．）」』】)],.;".contains(next) || "、，,（「『【([".contains(last)
    }

    /// Navigation instructions and routes are translatable rows, even when
    /// Vision substitutes a full-width sign for part of the arrow.
    private static func hasPathArrow(_ text: String) -> Bool {
        guard text.contains(where: { ">＞→⇒➔⟶".contains($0) }) else { return false }
        return text.range(of: #"\S\s*(?:[-－=＝][>＞]|[→⇒➔⟶])\s*\S"#, options: .regularExpression) != nil
    }

    /// A Latin or Korean wrap can leave room for several characters but
    /// not the next word. In Han/kana the line can break after one glyph.
    static func filledBodyLine(_ text: ScreenText, before next: String, em: Double, end: Double) -> Bool {
        let word = next.prefix { !$0.isWhitespace }
        let width: Double
        switch dominantScript(of: String(word)) {
        case .latin, .hangul: width = units(String(word)) + 0.55
        default: width = 2.0 // a glyph and the uncertainty of the right margin
        }
        return text.lastRight + width * em >= end
    }

    /// - Parameter clean: leave out what is not the page's own text: lone
    ///   letters read off icons, and print on things in a photo.
    static func texts(_ lines: [RecognizedLine], aspect: Double, clean: Bool = true, pixels: ScreenPixels? = nil, forTranslation: Bool = false) -> [ScreenText] {
        struct Line {
            var indexes: [Int], text: String, x: Double, rawX: Double, right: Double, top: Double, height: Double, em: Double, marked: Bool

            var screenText: ScreenText {
                ScreenText(text: (marked ? "• " : "") + text, x: x, right: right, top: top, bottom: top + height,
                           first: top + height / 2, size: height, em: em, lastRight: right,
                           lines: indexes, last: top + height / 2, marked: marked)
            }
        }
        var measured = lines.enumerated().compactMap { index, line -> Line? in
            let text = trimmed(line.text)
            let isStarRating = isStarOnlyText(text) && text.filter { "★⭐☆*＊".contains($0) }.count >= 2
            guard isStarRating || text.rangeOfCharacter(from: .alphanumerics.subtracting(CharacterSet(charactersIn: "〇"))) != nil
                    || (text.count <= 2 && text.allSatisfy { ")]!?.,）」』】！？。、".contains($0) }) else { return nil }
            let rawX = line.x
            var x = line.x, width = line.width
            if let box = line.textBox { x = box.x; width = box.width }
            else if text != line.text, let range = line.text.range(of: text) {
                let unit = line.width / max(1, units(line.text))
                x += units(String(line.text[..<range.lowerBound])) * unit
                width = units(text) * unit
            }
            return Line(indexes: [index], text: text, x: x, rawX: rawX, right: x + width, top: (1 - line.y - line.height) * aspect,
                        height: line.height * aspect, em: width / max(1, units(text)),
                        marked: line.text.range(of: bullet, options: .regularExpression) != nil)
        }.sorted { $0.x < $1.x }
        // One line read in pieces: no more than a space lies between them.
        for index in measured.indices.reversed() {
            let piece = measured[index]
            guard let before = measured[..<index].lastIndex(where: { line in
                let height = min(line.height, piece.height), gap = piece.x - line.right
                return gap > -0.3 * height && gap < 0.34 * height && !piece.marked && !(isFigure(line.text) && isFigure(piece.text))
                    && abs(line.top + line.height / 2 - piece.top - piece.height / 2) < 0.25 * height && max(line.height, piece.height) < 1.35 * height
            }) else { continue }
            measured[before].text += space(measured[before].text, piece.text) + piece.text
            measured[before].indexes += piece.indexes
            measured[before].right = piece.right
            measured[before].em = (piece.right - measured[before].x) / max(1, units(measured[before].text))
            measured.remove(at: index)
        }
        measured = measured.filter {
            $0.text.rangeOfCharacter(from: .alphanumerics) != nil
                || (isStarOnlyText($0.text) && $0.text.filter { "★⭐☆*＊".contains($0) }.count >= 2)
        }.sorted { $0.top < $1.top }

        /// A number stands to the right: this line is a row of its own.
        func leadsToNumber(_ top: Double, _ bottom: Double, _ right: Double) -> Bool {
            measured.contains { other in
                other.x > right && isFigure(other.text)
                    && min(other.top + other.height, bottom) - max(other.top, top) > 0.6 * min(other.height, bottom - top)
            }
        }
        let explicitPriceRights = measured.filter { hasPrice($0.text) && $0.right > 0.55 }.map(\.right)
        /// A price stands to the right (explicit currency or right-aligned bare price column):
        /// this line is a product/item title row of its own and must not merge with its subtitle.
        func leadsToPrice(_ top: Double, _ bottom: Double, _ right: Double) -> Bool {
            measured.contains { other in
                guard other.x > right,
                      min(other.top + other.height, bottom) - max(other.top, top) > 0.6 * min(other.height, bottom - top) else {
                    return false
                }
                if hasPrice(other.text) { return true }
                guard !explicitPriceRights.isEmpty, isBarePriceCandidate(other.text) else { return false }
                return explicitPriceRights.contains { abs($0 - other.right) < 0.025 }
            }
        }
        /// The right edge of the lines that start where this one does.
        func columnEnd(_ line: Line) -> Double {
            measured.filter { abs($0.x - line.x) < 0.5 * line.height && max($0.height, line.height) < 1.3 * min($0.height, line.height) }
                .map(\.right).max() ?? line.right
        }
        let bodyMeasured = measured.filter { $0.top >= 0.12 || aspect <= 1.8 }
        let pageLeft = bodyMeasured.map(\.rawX).min() ?? 0.05
        let pageRight = max(bodyMeasured.map(\.right).max() ?? 0.95, 1 - pageLeft)
        let pageSpan = max(0.55, pageRight - pageLeft)

        // Let the timeline decide whether another line under a status is a
        // wrap or a paler note, after we have measured the ink of each line.
        let dates = measured.filter {
            $0.x < 0.25 && ScreenPages.parseDateTimeStamp($0.text) != nil
        }
        lazy var hasCodeSyntax = measured.contains { ScreenPages.confirmsCodeSyntax($0.text) }

        // A small recurring label followed by a count is a caption on a
        // card. Its title may fill the entire column without wrapping into it.
        func countLabel(_ value: String) -> String? {
            guard value.count <= 22, value.last?.isNumber == true,
                  let start = value.firstIndex(where: \.isNumber),
                  value[start...].allSatisfy({ $0.isNumber || $0 == "," }) else { return nil }
            let name = value[..<start].trimmingCharacters(in: .whitespaces)
            return name.count >= 2 && name.allSatisfy(\.isLetter) ? name : nil
        }
        let labels = Dictionary(grouping: measured.compactMap { countLabel($0.text) }, by: { $0 })


        func continues(_ line: Line, _ upper: ScreenText, upperRawX: Double) -> Bool {
            let latin = !isCJK(upper.text.last) && !isCJK(line.text.first), short = line.text.count <= (latin ? 6 : 2)
            // A word left over at the end may have no tall letter to measure.
            let atMark = continuesAtMark(upper.text, line.text)
            let open = atMark || (line.text.first?.isLowercase == true && line.text.first?.isASCII == true
                && upper.text.last?.isLetter == true && upper.text.last?.isASCII == true && upper.text.split(separator: " ").count >= 3)
            let gap = line.top - upper.bottom, height = short ? max(line.height, min(upper.size, line.height * 1.6)) : line.height
            // A line that filled its column went on in the next, whatever was misread in it.
            let full = upper.lastRight + 1.2 * line.em > columnEnd(line) && upper.right - upper.x > 9 * line.em
                && abs(line.x - upper.x) < 0.5 * height && max(height, upper.size) < 1.25 * min(height, upper.size) && !"。！？.!?…".contains(upper.text.last ?? " ")
            // The same step down as between the lines before.
            let steady = upper.pitch.map { abs(line.top + line.height / 2 - upper.last - $0) < 0.12 * $0 } == true && abs(line.x - upper.x) < 0.3 * height
            guard gap < max(height, upper.size) || steady else { return false }
            if line.height < 0.94 * upper.size, (line.right - line.x) < 0.7 * (upper.right - upper.x),
               let label = countLabel(line.text), (labels[label]?.count ?? 0) >= 2 { return false }
            // Code lines, star-rating rows, and standalone centered lyric lines must never merge into prose.
            // Short statements stand alone in code and in lists of
            // adjacent labels, but may also finish a wrapped sentence.
            if ScreenPages.ambiguousStatement(upper.text) && ScreenPages.ambiguousStatement(line.text) { return false }
            if ScreenPages.looksLikeCodeLine(upper.text) || ScreenPages.looksLikeCodeLine(line.text), hasCodeSyntax { return false }
            if ScreenPages.isCodeCommentLine(upper.text) || ScreenPages.isCodeCommentLine(line.text) { return false }
            if isStarOnlyText(line.text) { return false }
            if leadsToPrice(upper.bottom - upper.size, upper.bottom, upper.right),
               (line.height < upper.size * 0.94 || line.text.contains("·") || line.text.contains("•") || line.text.contains("/")) {
                return false
            }
            if dates.count >= 3, abs(line.x - upper.x) < 0.08,
               dates.contains(where: { $0.right < upper.x && abs($0.top + $0.height / 2 - upper.first) < 0.55 * max($0.height, upper.size) }) {
                // Keep the ordinary joiner for true wraps. Leave short lines
                // and smaller or paler notes for the confirmed timeline.
                guard filledBodyLine(upper, before: line.text, em: line.em, end: pageRight),
                      line.em >= 0.86 * upper.em || short else { return false }
            }
            // A3: Wrapped continuation line of a marked/numbered/checkbox list item.
            let upperIsList = upper.marked || isListItemStart(upper.text)
            let lineIsList = line.marked || isListItemStart(line.text)
            let listAligned = upperIsList && (
                abs(line.x - upperRawX) < 0.55 * height
                || abs(line.x - upper.x) < 0.55 * height
                || (line.x > upperRawX && line.x - upperRawX < 2.8 * height)
            )
            let upperEndsSentence = upper.text.last.map { "。！？.!?…".contains($0) } ?? false
            let upperFills75 = (upper.lastRight - pageLeft) >= 0.75 * pageSpan
                || (upper.lastRight - upperRawX) >= 0.75 * pageSpan
            // A column of short routes can fill its own local width. A long
            // instruction can wrap at the page margin, even inside a path.
            if !open && (hasPathArrow(upper.text) || hasPathArrow(line.text)) {
                guard !upperEndsSentence, upperFills75,
                      filledBodyLine(upper, before: line.text, em: line.em, end: pageRight) else { return false }
                if let pixels, pixels.divider(from: upper.bottom, to: line.top, left: max(line.x, upper.x),
                                              right: min(line.right, upper.lastRight)) != .none { return false }
            }
            let upperIsLongUnfinishedCJK = !upperEndsSentence
                && (isCJK(upper.text.last) || isCJK(line.text.first))
                && upper.text.filter({ isCJK($0) }).count >= 8
                && (upper.lastRight - upperRawX) >= 0.50 * pageSpan
            let listContinuation = upperIsList && !lineIsList && listAligned && !upperEndsSentence
                && !isFigure(upper.text) && !isFigure(line.text)
                && !(endsWithPrice(upper.text) && endsWithPrice(line.text))
                && !startsAnew(line.text) && !OCRLayout.isPostHeader(upper.text)
                && gap > -0.4 * height && (steady || gap < 0.85 * min(height, upper.size))
                && max(height, upper.size) / min(height, upper.size) < (short ? 1.45 : 1.35)
                && (short || steady || max(line.em, upper.em) / max(0.0001, min(line.em, upper.em)) < 1.35)
                && (upperFills75 || open || upperIsLongUnfinishedCJK || endsWithOpenClause(upper.text))
            if upperIsList {
                return listContinuation
                    && !(leadsToNumber(line.top, line.top + height, line.right)
                         && leadsToNumber(upper.bottom - upper.size, upper.bottom, upper.right))
            }
            let upperMid = (upper.x + upper.right) / 2, lineMid = (line.x + line.right) / 2
            let upperWidth = upper.right - upper.x, lineWidth = line.right - line.x
            if abs(upperMid - 0.5) < 0.025, abs(lineMid - 0.5) < 0.025,
               upperWidth < 0.58, lineWidth < 0.58,
               upper.x > 0.18, upper.right < 0.82, line.x > 0.18, line.right < 0.82,
               !open, !upper.text.contains(where: { "。！？.!?".contains($0) }) {
                let centeredSolo = measured.filter { m in
                    let mw = m.right - m.x, mm = (m.x + m.right) / 2
                    guard mw < 0.58, abs(mm - 0.5) < 0.025, m.x > 0.18, m.right < 0.82 else { return false }
                    return !measured.contains { o in o.indexes != m.indexes && abs(o.top + o.height / 2 - (m.top + m.height / 2)) < 0.6 * max(o.height, m.height) }
                }
                if centeredSolo.count >= 5, Set(centeredSolo.map { ($0.x * 50).rounded() }).count >= 2 { return false }
            }
            // A new instruction starts after a change of pitch or a short
            // unfilled line. Keep sentences within a regular paragraph together.
            if latin, line.text.first?.isUppercase == true, !open, abs(upper.x - line.x) < 0.5 * height {
                if upperEndsSentence, let pitch = upper.pitch,
                   line.top + line.height / 2 - upper.last > 1.2 * pitch, upper.lastRight + 1.5 * line.em < pageRight { return false }
                if upper.count == 1, upper.text.split(separator: " ").count >= 3,
                   gap > 0.4 * height, upper.lastRight + 4 * line.em < pageRight { return false }
            }
            // With boxes alone and two labels of nearly equal length, keep
            // separate visual rows unless there is evidence of a continuous
            // background. Translation can also use the grammatical continuation.
            func uninterrupted() -> Bool {
                if let pixels {
                    return pixels.divider(from: upper.bottom, to: line.top, left: max(line.x, upper.x),
                                          right: min(line.right, upper.lastRight)) == .none
                }
                return forTranslation
            }
            if latin, open, !full, upper.count == 1, gap > 0.4 * height,
               abs(line.right - upper.lastRight) < 0.5 * line.em, !uninterrupted() { return false }
            // An address ends its line.
            if !open, upper.text.range(of: #"\S@\S+\.[a-z]{2,}$"#, options: .regularExpression) != nil { return false }
            guard !isFigure(upper.text), !isFigure(line.text), !(endsWithPrice(upper.text) && endsWithPrice(line.text)),
                  !line.marked, !startsAnew(line.text), !OCRLayout.isPostHeader(upper.text), gap > -0.4 * height else { return false }
            let word = latin ? units(String(line.text.prefix { !$0.isWhitespace })) * line.em : line.em
            let wordWrap = upper.lastRight + word + 0.5 * line.em > columnEnd(line) && upper.right - upper.x > 12 * line.em
            guard open || upper.lastRight > line.right - 1.6 * line.em || wordWrap else { return false }

            // Vision boxes can omit ascenders or include extra leading. Use
            // the larger box only for a left-aligned, unfinished paragraph of
            // the same script and width, never across a visible separator.
            let large = max(height, upper.size), small = min(height, upper.size)
            let taller = large / small
            let wider = max(line.em, upper.em) / max(0.0001, min(line.em, upper.em))
            // Similar-length Han/kana labels often fill their own column.
            // Keep the original bounds unless the break itself is meaningful.
            let script = dominantScript(of: upper.text)
            let wordBased = script == .latin || script == .hangul
            let continuation = wordBased ? (open || (wordWrap && !upperEndsSentence)) : atMark
            // A lowercase continuation or an open clause is stronger evidence
            // than a word merely failing to fit in the available width.
            let widthLimit = wordBased && open ? 1.15 : 1.10
            let sameBody = continuation && wider <= widthLimit && taller <= 1.8
                && abs(line.x - upper.x) < 0.5 * small && script == dominantScript(of: line.text)
                && uninterrupted()
            guard steady || gap < (sameBody ? large : (open || full ? 1 : 0.62) * small) else { return false }
            // A sentence that ended with room to spare ended its paragraph, and
            // one that ended before another language did too.
            if let last = upper.text.last, "。！？.!?".contains(last) {
                if last == "。", !isCJK(line.text.first), line.text.first?.isLetter == true, line.text.filter({ isCJK($0) }).isEmpty { return false }
                if abs(line.x - upper.x) < 0.5 * height, upper.lastRight + word + 1.5 * line.em < columnEnd(line) { return false }
            }
            // The same letters: a title and the small print under it are not one sentence.
            // Letter widths tell better than heights, which take in tall signs.
            // How wide the letters of one script are says little about another's.
            let rough = latin || [upper.text, line.text].contains { $0.filter { $0.isASCII && $0.isLetter }.count >= 3 }
            // The words after a sign hang behind it: 「① …」, 「• …」.
            let hanging = line.x > upper.x && line.x - upper.x < 2.5 * height && (upper.marked || upper.text.range(of: #"^(?:[①-⑳]|※|[0-9]{1,2}[.)．）])"#, options: .regularExpression) != nil)
            guard taller < 1.45 || sameBody, sameBody || short || steady || wider < (open ? 1.35 : full ? (gap < 0.3 * height && taller < 1.08 ? 1.3 : 1.18) : 1.08) || (wider < (rough ? 1.3 : 1.13) && taller * wider < (rough ? 1.45 : 1.32)), abs(line.x - upper.x) < 0.5 * height || hanging
                    || abs((line.x + line.right) / 2 - (upper.x + upper.right) / 2) < 0.4 * height else { return false }
            return !(leadsToNumber(line.top, line.top + height, line.right)
                     && leadsToNumber(upper.bottom - upper.size, upper.bottom, upper.right))
        }

        var result: [ScreenText] = [], rawLefts: [Double] = [], unsure = Set<Int>()
        for line in measured {
            let next = line.screenText
            if let index = result.indices.last(where: { index in
                let upper = result[index]
                guard continues(line, upper, upperRawX: rawLefts[index]) else { return false }
                // Require both narrower and shorter glyphs. Prefer actual
                // strokes when Vision's boxes include different padding.
                if line.text.count > 2, line.em < 0.86 * upper.em,
                   dominantScript(of: line.text) == dominantScript(of: upper.text) {
                    if upper.count == 1, let a = pixels?.inkHeight(of: upper), let b = pixels?.inkHeight(of: next) {
                        if b < 0.86 * a { return false }
                    } else if line.height < 0.86 * upper.size { return false }
                }
                return pixels?.differentInk(upper, next) != true
            }) {
                result[index].text += space(result[index].text, line.text) + line.text
                result[index].bottom = line.top + line.height
                if abs(line.x - result[index].x) > 0.5 * line.height { result[index].flush = false }
                result[index].pitch = line.top + line.height / 2 - result[index].last
                result[index].last = line.top + line.height / 2
                result[index].lastRight = line.right
                result[index].right = max(result[index].right, line.right)
                result[index].lines += line.indexes; result[index].count += 1
                unsure.remove(index)
            } else {
                let isCalendarWeekday = line.text.count == 1
                    && "日月火水木金土一二三四五六일월화수목금토".contains(line.text)
                    && measured.filter { $0.text.count == 1 && abs($0.top - line.top) < max($0.height, line.height) * 0.8 }.count >= 5
                if !isCalendarWeekday, lines[line.indexes[0]].confidence <= 0.3, line.text.filter({ $0.isLetter || $0.isNumber }).count <= 1, line.text.first?.isNumber == false { unsure.insert(result.count) }
                rawLefts.append(line.rawX)
                result.append(next)
            }
        }
        guard clean, !result.isEmpty else { return result }
        let usual = median(result.map(\.size))
        // A letter with nothing beside it is the shape of an icon.
        func isIcon(_ text: ScreenText) -> Bool {
            text.text.count == 1 && text.text.first!.isASCII && text.text.first!.isLetter
                && !result.contains { $0 != text && min($0.bottom, text.bottom) - max($0.top, text.top) > 0.4 * min($0.size, text.size) }
        }
        // And lines and dots with a letter in between are a drawing (except star ratings like ★★★★★ / *****).
        func isDrawing(_ text: String) -> Bool {
            if isStarOnlyText(text) { return false }
            return text.count >= 5 && text.filter { $0.isLetter || $0.isNumber }.count <= 2
        }
        let kept = result.enumerated().filter {
            !unsure.contains($0.offset) && $0.element.size >= 0.45 * usual && !isIcon($0.element) && !isDrawing($0.element.text)
        }.map(\.element)
        // An icon in front of one of several equal buttons is not a bullet.
        return kept.map { text in
            guard text.marked, kept.contains(where: { !$0.marked && "• " + $0.text == text.text }) else { return text }
            var text = text; text.marked = false; text.text.removeFirst(2)
            return text
        }
    }

    /// The clock and the signs beside it at the very top of a phone's
    /// screenshot, and icons of the bar below read as a single character.
    static func withoutStatusBar(_ texts: [ScreenText], aspect: Double) -> [ScreenText] {
        guard aspect > 1.8 else { return texts }
        let clock = texts.contains { $0.top < 0.13 && $0.text.range(of: #"^\d{1,2}:\d{2}"#, options: .regularExpression) != nil }
        return texts.filter { text in
            if clock, text.bottom < 0.13 { return false }
            let sameRowPeers = texts.filter { $0 != text && abs($0.first - text.first) < max($0.size, text.size) * 0.7 }.count
            return !(sameRowPeers < 3 && text.text.count == 1 && text.text.first!.isLetter && text.top < 0.3 && (text.x < 0.12 || text.right > 0.8))
        }
    }

    // MARK: Rows, lines and gaps

    private static func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    /// Values that sit on one line: for each, the line and how many share it.
    /// - Parameter chained: the line may lean, as in a photo.
    private static func lines(_ values: [Double], within tolerance: Double, chained: Bool = false) -> [(at: Double, count: Int)] {
        var result = [(at: Double, count: Int)](repeating: (0, 0), count: values.count), group: [Int] = []
        func close() {
            let at = group.reduce(0) { $0 + values[$1] } / Double(max(1, group.count))
            for index in group { result[index] = (at, group.count) }
            group = []
        }
        for index in values.indices.sorted(by: { values[$0] < values[$1] }) {
            if let start = chained ? group.last : group.first, values[index] - values[start] > tolerance { close() }
            group.append(index)
        }
        close()
        return result
    }

    /// B3: Standalone star-rating row verification from pixels.
    /// Counts filled (`★`) and empty (`☆`) stars directly from the image when pixels are available;
    /// omits the row whenever the count cannot be verified so we never render a misleading partial rating (e.g. `★★`).
    private static func isStarOnlyText(_ text: String) -> Bool {
        let stripped = text.trimmingCharacters(in: .whitespaces)
        guard !stripped.isEmpty, stripped.count <= 9 else { return false }
        let starChars = stripped.filter { "★⭐☆*＊".contains($0) }
        guard !starChars.isEmpty else { return false }
        return stripped.allSatisfy { "★⭐☆*＊ ".contains($0) }
    }

    private static func resolveStarRows(_ texts: inout [ScreenText], pixels: ScreenPixels?) {
        var resolved: [ScreenText] = []
        resolved.reserveCapacity(texts.count)
        for var t in texts {
            guard isStarOnlyText(t.text) else {
                resolved.append(t)
                continue
            }
            if let pixels {
                if let counts = pixels.countStars(x: t.x, right: t.right, top: t.top, bottom: t.bottom, line: t.size) {
                    t.text = String(repeating: "★", count: counts.filled) + String(repeating: "☆", count: counts.empty)
                    resolved.append(t)
                }
                // Otherwise ambiguous: omit row instead of drawing an inaccurate star count.
            } else {
                let starCount = t.text.filter { "★⭐☆*＊".contains($0) }.count
                if starCount >= 3 {
                    resolved.append(t)
                }
            }
        }
        texts = resolved
    }

    /// - Parameter photo: texts share a line more loosely, and the line may lean.
    static func arrange(_ input: [ScreenText], aspect: Double, pixels: ScreenPixels?, photo: Bool = false, preserveBlocks: Bool = false) -> Result {
        guard !input.isEmpty else { return Result(page: .plain, rows: []) }
        var texts = input
        resolveStarRows(&texts, pixels: pixels)
        guard !texts.isEmpty else { return Result(page: .plain, rows: []) }
        findPrices(&texts)
        findBoxes(&texts, pixels: pixels)
        let rows = self.rows(texts)
        let size = median(texts.map(\.size))
        // The margin on the right is the one on the left, even where no line reaches it.
        let low = texts.map(\.left).min()!, high = max(texts.map(\.end).max()!, 1 - low, low + 0.6)
        chooseLines(&texts, rows: rows, size: size, low: low, high: high, photo: photo)
        let cuts = findGaps(&texts, rows: rows, size: size, pixels: pixels)
        findQuiet(&texts, rows: rows, pixels: pixels)
        var page = ScreenPages(texts: texts, rows: rows, cuts: cuts, size: size, low: low, high: high, bottom: aspect, pixels: pixels)
        page.preserveBlocks = preserveBlocks
        page.recognise()
        texts = page.texts
        let finalRows = page.rows
        applyGeneralFormatting(&texts, rows: finalRows, size: size, low: low, high: high, cuts: cuts, pixels: pixels, page: page.kind)
        ScreenPages.matchRepeatedStyles(&texts, rows: finalRows, page: page.kind)
        // `above` counts texts in reading order from here on.
        let order = finalRows.flatMap { $0 }
        var position = [Int: Int]()
        for (offset, index) in order.enumerated() { position[index] = offset }
        for index in texts.indices { texts[index].above = texts[index].above.flatMap { position[$0] } }
        return Result(page: page.kind, rows: finalRows.map { $0.map { texts[$0] } })
    }

    private static func findBoxes(_ texts: inout [ScreenText], pixels: ScreenPixels?) {
        func release(_ index: Int) { texts[index].left = texts[index].x; texts[index].end = texts[index].right; texts[index].boxed = false }
        for index in texts.indices {
            let text = texts[index]
            release(index)
            // A list in a box stands on its own line.
            if !text.marked, let box = pixels?.container(x: text.x, right: text.right, top: text.top, bottom: text.bottom, line: text.size) {
                texts[index].left = box.left; texts[index].end = box.right; texts[index].boxed = true
            }
        }
        // A box seen around only one of two equal texts: keep to the texts.
        for index in texts.indices where texts[index].boxed && texts.contains(where: {
            !$0.boxed && $0.text == texts[index].text && abs($0.x - texts[index].x) < 0.014
        }) { release(index) }
        let left = lines(texts.map(\.left), within: 0.014), right = lines(texts.map(\.end), within: 0.014)
        let plain = lines(texts.map(\.x), within: 0.014)
        for index in texts.indices where texts[index].boxed && left[index].count == 1 && right[index].count == 1 && plain[index].count > 1 {
            release(index)
        }
    }

    /// Texts really beside each other, left to right; rows from the top.
    private static func rows(_ texts: [ScreenText]) -> [[Int]] {
        func beside(_ a: ScreenText, _ b: ScreenText) -> Bool {
            let line = min(a.size, b.size)
            guard min(a.bottom, b.bottom) - max(a.top, b.top) > 0.5 * line,
                  min(a.right, b.right) - max(a.x, b.x) < 0.3 * min(a.right - a.x, b.right - b.x) else { return false }
            let price = a.price != b.price && a.count == 1 && b.count == 1
            if abs(a.first - b.first) < (price ? 0.5 : 0.36) * line { return true }
            // A price centred beside a name of two or three lines.
            let (tall, short) = a.bottom - a.top > b.bottom - b.top ? (a, b) : (b, a)
            let height = (tall.bottom - tall.top) / tall.size
            if height > 1.5, height < 3.6, isFigure(short.text) { return short.first > tall.first && short.first < tall.bottom - 0.5 * tall.size }
            // A cell of one line centred beside a cell of two.
            return tall.count == 2 && short.count == 1 && abs((short.top + short.bottom) - (tall.top + tall.bottom)) < 0.3 * line
        }
        var rows: [[Int]] = []
        for index in texts.indices.sorted(by: { texts[$0].first < texts[$1].first }) {
            if let row = rows.lastIndex(where: { $0.allSatisfy { beside(texts[$0], texts[index]) } }) { rows[row].append(index) }
            else { rows.append([index]) }
        }
        func top(_ row: [Int]) -> Double { row.map { texts[$0].first }.min()! }
        return rows.map { $0.sorted { texts[$0].x < texts[$1].x } }.sorted { top($0) < top($1) }
    }

    /// Each text keeps the edge it shares with the most others.
    private static func chooseLines(_ texts: inout [ScreenText], rows: [[Int]], size: Double, low: Double, high: Double, photo: Bool) {
        let span = high - low
        let L = lines(texts.map(\.left), within: photo ? 0.04 : 0.014, chained: photo), R = lines(texts.map(\.end), within: photo ? 0.04 : 0.014, chained: photo)
        let C = lines(texts.map(\.middle), within: photo ? 0.018 : 0.009)
        for (number, row) in rows.enumerated() {
            // Evenly spread, like a tab bar: each keeps its middle.
            let steps = zip(row.dropFirst(), row).map { texts[$0].middle - texts[$1].middle }
            let step = steps.reduce(0, +) / Double(max(1, steps.count))
            let even = row.count >= 4 && steps.allSatisfy { abs($0 - step) < 0.12 * step }
                && row.contains { L[$0].count < 2 } && !row.contains { texts[$0].price }
            // Cells of the row above or below with the same middles but not the same sides.
            let centred = row.count > 1 && [number - 1, number + 1].filter(rows.indices.contains).contains { other in
                rows[other].count == row.count && zip(rows[other], row).allSatisfy {
                    let (a, b) = (texts[$0], texts[$1])
                    return abs(a.middle - b.middle) < 0.015 && abs(a.left - b.left) > 0.012 && abs(a.end - b.end) > 0.012
                }
            }
            for index in row {
                let text = texts[index], middle = text.middle, inset = text.left - low > 1.5 * size
                var edge = ScreenPlace.Edge.left, at = L[index].at
                // What it lines up with nearby counts first, the rest of the page after that.
                let near = rows[max(0, number - 3)...min(rows.count - 1, number + 3)].joined().filter { $0 != index }
                let l = near.filter { photo ? L[$0].at == L[index].at : abs(texts[$0].left - text.left) < 0.007 }.count * 2 + min(3, L[index].count - 1)
                let r = near.filter { photo ? R[$0].at == R[index].at : abs(texts[$0].end - text.end) < 0.007 }.count * 2 + min(3, R[index].count - 1)
                let c = near.filter { abs(texts[$0].middle - middle) < (photo ? 0.018 : 0.009) }.count * 2 + min(3, C[index].count - 1)
                if even || centred {
                    edge = .center; at = even ? middle : C[index].at
                } else if row.count == 1 {
                    let continuesColumn = [number - 1, number + 1].filter(rows.indices.contains).flatMap { rows[$0] }
                        .contains { abs(texts[$0].left - text.left) < 0.008 }
                    // A paragraph whose lines begin at one place is not centred.
                    let paragraph = text.count > 1 && text.flush && text.right - text.x > 0.5 * span
                    if !continuesColumn, inset, !paragraph, abs(middle - 0.5) < 0.03 { edge = .center; at = C[index].count > 1 ? C[index].at : middle }
                    else if photo, middle > low + span * 0.5, R[index].count > 1, high - R[index].at < 0.05 { edge = .right; at = R[index].at }
                    else if L[index].count > 1 { }
                    else if text.end - text.left > 0.6 * span { at = low }
                    else if inset, R[index].count > 1, middle > low + span * 0.5 { edge = .right; at = R[index].at }
                    else if inset, middle > low + span * 0.6, high - text.end < 0.9 * (text.left - low) { edge = .right; at = text.end }
                } else if photo, index == row[0], !text.price, L[index].count > 1 {
                    // On a board seen from the side the names still start together.
                } else if C[index].count >= 3, c > max(l, r) {
                    edge = .center; at = C[index].at
                } else if text.price ? r > 0 && r >= l : isFigure(text.text) ? r > l : r > 2 * l {
                    edge = .right; at = R[index].at
                } else if l == 0, inset {
                    if high - text.end < 1.5 * size { edge = .right; at = text.end } else { edge = .center; at = middle }
                }
                // A text by itself keeps its side of the screen, not a stray indent.
                if row.count == 1, edge == .left, L[index].count == 1 { at = low }
                if edge == .left, at - low < 1.5 * size { at = low }
                if edge == .right, high - at < 1.5 * size { at = high }
                texts[index].edge = edge; texts[index].line = min(1, max(0, (at - low) / span))
            }
        }
        // Cells of one column that could stand on either edge follow most of it.
        let chosen = texts, cells = rows.filter { $0.count > 1 }.flatMap { $0 }
        func share(_ edge: ScreenPlace.Edge, _ at: Double) -> [Int] {
            cells.filter { chosen[$0].edge == edge && (edge == .left ? L : edge == .right ? R : C)[$0].at == at }
        }
        for row in rows where row.count > 1 {
            for index in row {
                let edge = chosen[index].edge, own = share(edge, (edge == .left ? L : edge == .right ? R : C)[index].at).count
                let others = [share(.left, L[index].at), share(.right, R[index].at), share(.center, C[index].at)].max { $0.count < $1.count }!
                if others.count >= 3, others.count > own, let first = others.first { texts[index].edge = chosen[first].edge; texts[index].line = chosen[first].line }
            }
        }
        // The points of a list stand on one line, wherever their signs were seen.
        let points = texts.indices.filter { texts[$0].marked }
        for index in points {
            let near = points.map { texts[$0].x }.filter { abs($0 - texts[index].x) < 0.05 }.sorted()
            let at = near[near.count / 2]
            texts[index].edge = .left; texts[index].line = at - low < 1.5 * size ? 0 : (at - low) / span
        }
    }

    /// Near or far, seen from the text above in the same column. Returns, for
    /// the near ones, whether something is drawn in between.
    private static func findGaps(_ texts: inout [ScreenText], rows: [[Int]], size: Double, pixels: ScreenPixels?) -> [Int: Bool] {
        var cuts: [Int: Bool] = [:], lined = Set<Int>(), gaps: [Int: Double] = [:]
        for row in rows {
            for (offset, index) in row.enumerated() {
                let text = texts[index]
                let from = offset > 0 ? texts[row[offset - 1]].end : 0, to = offset + 1 < row.count ? texts[row[offset + 1]].left : 1
                let candidates = texts.indices.filter { other in
                    let upper = texts[other]
                    guard other != index, !row.contains(other), upper.first < text.first - 0.5 * text.size else { return false }
                    // What stands in the middle of the page follows everything above it.
                    if row.count == 1, text.edge == .center, abs(text.middle - 0.5) < 0.05 { return true }
                    return min(upper.end, text.end) - max(upper.left, text.left) > 0
                        || (upper.edge == text.edge && abs(upper.line - text.line) < 0.01)
                        || (row.count > 1 && upper.middle > from && upper.middle < to)
                }
                guard var above = candidates.max(by: { texts[$0].bottom < texts[$1].bottom }) else { continue }
                // Of two that end side by side, the one it stands under.
                if let own = candidates.filter({ texts[$0].bottom > texts[above].bottom - 0.15 * size && min(texts[$0].end, text.end) > max(texts[$0].left, text.left) })
                    .max(by: { texts[$0].bottom < texts[$1].bottom }) { above = own }
                let upper = texts[above], distance = text.top - upper.bottom
                texts[index].above = above
                gaps[index] = distance
                if distance > 2.6 * size { texts[index].far = true; continue }
                let overlap = (max(upper.x, text.x), min(upper.right, text.right))
                let (left, right) = overlap.0 < overlap.1 ? overlap : (min(upper.x, text.x), max(upper.right, text.right))
                let divider = pixels?.divider(from: upper.bottom, to: text.top, left: left, right: right) ?? .none
                cuts[index] = divider == .edge || (text.boxed && upper.boxed)
                if divider == .line { lined.insert(index) }
            }
        }
        let usual = gaps.values.filter { $0 > 0 }, typical = usual.isEmpty ? size : median(usual)
        for (index, distance) in gaps where distance > 1.7 * size && distance > 2.2 * typical { texts[index].far = true }
        // Many pages have two sizes of gap, inside an entry and between
        // entries. The step from one to the other shows which is which.
        let sorted = gaps.values.map { max($0, 0.3 * size) }.sorted()
        func mean(_ values: ArraySlice<Double>) -> Double { values.reduce(0, +) / Double(max(1, values.count)) }
        let steps = sorted.indices.dropFirst().filter {
            (sorted.count - $0) * 4 <= sorted.count * 3 && sorted[$0] >= 0.75 * size && sorted[$0] >= 1.25 * sorted[$0 - 1] && mean(sorted[$0...]) >= 1.8 * mean(sorted[..<$0])
        }
        if let step = steps.max(by: { sorted[$0] / sorted[$0 - 1] < sorted[$1] / sorted[$1 - 1] }).map({ sorted[$0] }) {
            let wide = gaps.filter { $0.value >= step }
            for index in wide.keys { texts[index].far = true }
        }
        // A list of lines at even distances holds together, however far apart they are.
        func isListed(_ index: Int, under above: Int) -> Bool {
            texts[index].count == 1 && texts[above].count == 1 && texts[index].edge == texts[above].edge && texts[index].line == texts[above].line
        }
        let listed = gaps.compactMap { index, gap in texts[index].above.flatMap { isListed(index, under: $0) ? (index: index, above: $0, gap: gap) : nil } }
        for item in listed where listed.contains(where: { ($0.above == item.index || $0.index == item.above) && abs($0.gap - item.gap) < 0.2 * item.gap }) {
            texts[item.index].far = false
        }
        // Inside cards a hairline only sets rows apart; without any card it does what their edges do.
        if !cuts.values.contains(true) { for index in lined { cuts[index] = true } }
        // The same edge after every text parts nothing: that is a plain list.
        let parted = cuts.values.filter { $0 }.count
        if parted < cuts.count, parted < cuts.count * 4 / 5 { for (index, cut) in cuts where cut { texts[index].far = true } }
        return cuts
    }

    /// Texts the screen itself sets in grey: times, counts, hints.
    private static func findQuiet(_ texts: inout [ScreenText], rows: [[Int]], pixels: ScreenPixels?) {
        guard let pixels else { return }
        let contrast = texts.map { pixels.contrast(of: $0) }
        let known = zip(contrast, texts).compactMap { value, text in value.map { (value: $0, length: text.text.count) } }.sorted { $0.value < $1.value }
        guard known.count >= 3 else { return }
        // The strongest quarter of the words is the page's own ink.
        let total = known.reduce(0) { $0 + $1.length }
        var running = 0
        let ink = known.first { running += $0.length; return running * 4 >= total * 3 }!.value
        guard ink > 7 else { return }
        for (index, value) in contrast.enumerated() { if let value, value < 6.5, value < ink * 0.55 { texts[index].quiet = true } }
        // Texts of one form, like the likes under every picture, are all grey or none.
        func form(_ text: String) -> String { text.filter { !$0.isNumber && !",. ".contains($0) } }
        for (_, same) in Dictionary(grouping: texts.indices.filter { form(texts[$0].text).filter(\.isLetter).count >= 2 && texts[$0].text.contains(where: \.isNumber) }, by: { form(texts[$0].text) }) where same.count > 1 {
            let quiet = same.filter { texts[$0].quiet }.count * 2 > same.count
            for index in same { texts[index].quiet = quiet }
        }
        // One cell of a column that looks paler than the rest was measured
        // badly; a whole row that does is small print.
        let cells = rows.filter { row in row.count > 1 && !row.allSatisfy { texts[$0].quiet } }.flatMap { $0 }
        for (_, column) in Dictionary(grouping: cells, by: { "\(texts[$0].edge) \((texts[$0].line * 50).rounded())" }) where column.count > 2 {
            if column.filter({ texts[$0].quiet }).count * 2 <= column.count { for index in column { texts[index].quiet = false } }
        }
    }

    // MARK: Round 3 1.3a General Formatting Rules

    private enum ScriptFamily: Hashable { case han, kana, hangul, latin, other }

    private static func dominantScript(of text: String) -> ScriptFamily {
        var han = 0, kana = 0, hangul = 0, latin = 0
        for s in text.unicodeScalars {
            let v = s.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) { han += 1 }
            else if (0x3040...0x30FF).contains(v) { kana += 1 }
            else if (0xAC00...0xD7AF).contains(v) { hangul += 1 }
            else if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) { latin += 1 }
        }
        let best = [(ScriptFamily.han, han), (.kana, kana), (.hangul, hangul), (.latin, latin)].max { $0.1 < $1.1 }!
        return best.1 > 0 ? best.0 : .other
    }

    /// Applies the universal formatting rules (a1 headings, a2 button pills, a3 prices,
    /// a5 three-tier section spacing + hairline) without disturbing page kind or row grouping.
    private static func applyGeneralFormatting(
        _ texts: inout [ScreenText],
        rows: [[Int]],
        size: Double,
        low: Double,
        high: Double,
        cuts: [Int: Bool],
        pixels: ScreenPixels?,
        page: ScreenPlace.Page
    ) {
        guard !texts.isEmpty else { return }

        // Body height & em weighted by character count; exclude large stat values so page titles still stand out.
        func weightedMedianMetric(_ keyPath: KeyPath<ScreenText, Double>, excluding excluded: Set<Int>) -> Double {
            let weighted = texts.indices.compactMap { idx -> (Double, Int)? in
                guard !excluded.contains(idx) else { return nil }
                let t = texts[idx]
                if page == .stats && t.bold && !t.quiet { return nil }
                return (t[keyPath: keyPath], max(1, t.text.count))
            }.sorted { $0.0 < $1.0 }
            let total = weighted.reduce(0) { $0 + $1.1 }
            guard total > 0 else { return size }
            var acc = 0
            return weighted.first { acc += $0.1; return acc * 2 >= total }?.0 ?? size
        }
        let bodySize = weightedMedianMetric(\.size, excluding: [])
        let topRowIndices = Set(rows.first ?? [])
        let restBodySize = min(bodySize, weightedMedianMetric(\.size, excluding: topRowIndices))
        let restBodyEm = weightedMedianMetric(\.em, excluding: topRowIndices)

        // a3. Prices: monospaced digits + semibold; right-align when sharing a row with a name (never override centered KPI stats tiles).
        for row in rows {
            let priceIndices = row.filter { texts[$0].price }
            for idx in priceIndices {
                texts[idx].bold = true
                texts[idx].monospaced = true
            }
            if page != .stats, row.count >= 2, priceIndices.count == 1, let last = row.last, texts[last].price {
                let before = row.dropLast()
                if before.contains(where: { !texts[$0].price && !isFigure(texts[$0].text) }) {
                    texts[last].edge = .right
                    if texts[last].line < 0.7 { texts[last].line = 1 }
                }
            }
        }

        // a2. Buttons / pills: only genuine buttons (solid uniform fill or complete border,
        // horizontally & vertically centered, clean non-photo surroundings). Never turn photo
        // text, corner badges ("期間限定", "必須選択"), or left-aligned label rows ("最低文字数") into pills.
        if page != .chat && page != .code && page != .calendar {
            for row in rows {
                let isDenseTableRow = (page == .table || page == .calendar || page == .receipt) && row.count >= 3
                if isDenseTableRow || row.count >= 4 { continue }
                for idx in row {
                    let t = texts[idx]
                    guard !t.pill, !t.quiet, !t.price, !t.marked, !isFigure(t.text),
                          t.count == 1, t.text.count >= 1, t.text.count <= 22,
                          t.text.contains(where: { $0.isLetter || $0.isNumber }),
                          !t.text.contains("。"), !t.text.contains(". ") else { continue }
                    // Exclude small trailing status badges beside a longer label (e.g. "ドリンク / Drinks" | "必須選択").
                    if row.count == 2, idx == row[1], t.edge == .right, t.size < bodySize * 0.95, texts[row[0]].text.count >= 4 {
                        continue
                    }
                    if let pixels, pixels.buttonBox(x: t.x, right: t.right, top: t.top, bottom: t.bottom, line: t.size) != nil {
                        texts[idx].pill = true
                        texts[idx].bold = true
                    }
                }
            }
        }

        // a1. Headings:
        // - Top row of the page (single item): height >= 1.20x body -> heading (works on all non-code/non-poster pages including stats & calendar dates like "2026年12月").
        // - Other short lines: height >= 1.25x body, OR (height >= 1.08x body AND noticeably heavier stroke density compared ONLY against same-column, same-script neighbor rows).
        if page != .code && page != .poster {
            let densities: [Double?] = pixels.map { p in texts.map { p.inkDensity(of: $0) } } ?? Array(repeating: nil, count: texts.count)
            func colKey(_ idx: Int) -> Int {
                let t = texts[idx]
                return (t.edge == .left ? 0 : t.edge == .right ? 1_000 : 2_000) + Int((t.line * 25).rounded())
            }

            // In a column of Latin labels and Japanese instructions, Vision can
            // give a full-width sentence a much taller box than a label at the
            // same point size. Use the character advances of the prose as a
            // second measure, independent of the number of English words.
            let mixedBodyEm: Double? = {
                guard page == .plain, rows.count >= 3, rows.allSatisfy({ $0.count == 1 }),
                      texts.contains(where: { dominantScript(of: $0.text) == .latin }) else { return nil }
                let widths = rows.dropFirst().compactMap { row -> Double? in
                    let t = texts[row[0]]
                    guard t.count == 1, t.text.hasSuffix("。"), t.em > 0,
                          !t.quiet, !t.pill, !t.price else { return nil }
                    return t.em
                }.sorted()
                return widths.isEmpty ? nil : widths[widths.count / 2]
            }()

            var strokeBoldCandidates = Set<Int>()
            for (r, row) in rows.enumerated() {
                for idx in row {
                    let t = texts[idx]
                    guard !t.quiet, !t.price, !t.pill,
                          t.count <= 2, t.text.count <= 40,
                          t.text.contains(where: \.isLetter) else { continue }
                    // Pure numbers are not headings, but dates with letters/kanji (e.g. "2026年12月") on the top row are valid titles.
                    if r > 0 && isFigure(t.text) { continue }
                    let endsSentence = t.text.last.map { "。！？.!?".contains($0) } ?? false
                    if endsSentence && t.text.count > 16 { continue }

                    if let em = mixedBodyEm {
                        if r > 0, t.text.hasSuffix("。"), t.em < em * 1.18,
                           t.em < restBodyEm * 1.25 { continue }
                        if r == 0, t.count == 1, !endsSentence, t.size >= restBodySize,
                           t.em >= em * 1.25, t.text.contains(where: { isCJK($0) }) {
                            texts[idx].heading = true
                            texts[idx].bold = true
                            continue
                        }
                    }

                    // Page top line: >= 1.20x body height (also allow >= 1.12x height when em width is >= 1.25x body, e.g. Hangul titles above tall checkbox rows).
                    if r == 0 && row.count == 1 && t.count == 1 && (t.size >= restBodySize * 1.18 || (t.size >= restBodySize * 1.12 && t.em >= restBodyEm * 1.25)) {
                        texts[idx].heading = true
                        texts[idx].bold = true
                        continue
                    }

                    // Do not run general body heading heuristics on stats metric tiles.
                    if page == .stats { continue }

                    if t.size >= bodySize * 1.25 {
                        texts[idx].heading = true
                        texts[idx].bold = true
                        continue
                    }

                    // Stroke density check: require height >= 1.08x body and compare only against same-column, same-script neighbors.
                    if let ink = densities[idx],
                       t.count == 1, t.text.count <= 26, !endsSentence,
                       t.size >= bodySize * 1.08, row.count <= 2 {
                        let myCol = colKey(idx)
                        let myScript = dominantScript(of: t.text)
                        let peerInks = rows.indices.compactMap { pr -> Double? in
                            guard pr != r, abs(pr - r) <= 5 else { return nil }
                            return rows[pr].compactMap { pIdx -> Double? in
                                let pt = texts[pIdx]
                                guard !pt.quiet, !pt.price, !pt.pill,
                                      colKey(pIdx) == myCol,
                                      dominantScript(of: pt.text) == myScript,
                                      pt.size <= bodySize * 1.18 else { return nil }
                                return densities[pIdx]
                            }.first
                        }.sorted()
                        if peerInks.count >= 2 {
                            let peerMedian = peerInks[peerInks.count / 2]
                            if ink >= peerMedian * 1.35 && ink >= 0.25 {
                                strokeBoldCandidates.insert(idx)
                            }
                        }
                    }
                }
            }

            // Same-column label consistency: in a column of labels, either all are bold or none.
            if !strokeBoldCandidates.isEmpty {
                let byCol = Dictionary(grouping: texts.indices.filter { !texts[$0].quiet && !texts[$0].price && !texts[$0].pill && texts[$0].count == 1 && texts[$0].size < bodySize * 1.20 }, by: colKey)
                for (_, colIndices) in byCol where colIndices.count >= 3 {
                    let hits = colIndices.filter { strokeBoldCandidates.contains($0) }
                    if !hits.isEmpty && hits.count * 2 <= colIndices.count {
                        for h in hits { strokeBoldCandidates.remove(h) }
                    }
                }
                for idx in strokeBoldCandidates {
                    texts[idx].heading = true
                    texts[idx].bold = true
                }
            }
        }

        // a5. Three-tier spacing: detect section breaks from wide blank gaps or full-width dividing lines.
        if rows.count >= 3 {
            var rowGaps: [Int: Double] = [:]
            var linedRows = Set<Int>()
            var statusBottom = -Double.infinity
            for r in 1..<rows.count {
                let previous = rows[r - 1]
                // A clock stacked below its date can be the last row of an
                // event while the status beside it extends farther down.
                if page == .tracking, let status = previous.first(where: { texts[$0].timeline != nil }) {
                    statusBottom = texts[status].bottom
                }
                let prevBottom = max(previous.map { texts[$0].bottom }.max() ?? 0, statusBottom)
                let curTop = rows[r].map { texts[$0].top }.min() ?? prevBottom
                let gap = curTop - prevBottom
                rowGaps[r] = gap
                if let pixels, gap > 0.08 * size {
                    let divider = pixels.divider(from: prevBottom, to: curTop, left: low, right: high)
                    if divider == .line { linedRows.insert(r) }
                }
            }
            let positiveGaps = rowGaps.values.filter { $0 > 0 }.sorted()
            let typicalGap = positiveGaps.isEmpty ? size : positiveGaps[positiveGaps.count / 2]
            let sparseLines = linedRows.count > 0 && linedRows.count * 2 < rows.count
            for r in 1..<rows.count {
                let gap = rowGaps[r] ?? 0
                let isWideBlank = gap > max(3.2 * size, 2.8 * typicalGap) && gap >= 2.6 * size
                let isSectionDivider = sparseLines && linedRows.contains(r) && gap >= 0.5 * size
                // Do not double-mark rows that already carry a rule or stanza break from page-specific layout, nor every row of a uniform list.
                if (isWideBlank || isSectionDivider) && !rows[r].contains(where: { texts[$0].stanza }) {
                    for idx in rows[r] {
                        texts[idx].section = true
                    }
                }
            }
        }
    }
}

// MARK: Reading blocks

extension ScreenArrangement {
    /// The texts of a screen as blocks to translate, each with its place, and
    /// for each block the lines it was read from.
    static func blocks(_ lines: [RecognizedLine], aspect: Double, pixels: ScreenPixels?, clean: Bool) -> (blocks: [ReadingBlock], lines: [[Int]]) {
        let result = read(lines, aspect: aspect, pixels: pixels, clean: clean, forTranslation: true)
        let texts = result.rows.enumerated().flatMap { row, texts in texts.map { (row, $0) } }
        // The body is what most of the letters are set in.
        let sizes = texts.map { ($0.1.em, $0.1.text.count) }.sorted { $0.0 < $1.0 }, letters = sizes.reduce(0) { $0 + $1.1 }
        var running = 0
        let body = sizes.first { running += $0.1; return running * 2 >= letters }?.0 ?? 0
        let blocks = texts.enumerated().map { order, item -> ReadingBlock in
            let (row, text) = item
            let sources = text.lines.map { lines[$0] }
            let box: OCRTextBox? = sources.first.map { first in
                var start = first.textBox ?? first.box
                // Semantic prefixes are drawn with the translated row. A
                // recovered dot on a timeline remains in the original pixels.
                if first.textBox != nil, text.text.range(of: #"^(?:\[[xX\s]\]|//|/\*)"#, options: .regularExpression) != nil {
                    start = first.box
                } else if text.timeline != nil, let marker = first.text.first, "•・·●○".contains(marker),
                          let body = pixels?.timelineBody(first) {
                    start = body
                }
                let merged = sources.dropFirst().reduce(start) { $0.union($1.textBox ?? $1.box) }
                return merged.isValid ? merged : nil
            } ?? nil
            let outsideBullet = sources.first.flatMap { first -> Bool? in
                guard let box, first.textBox != nil, let mark = text.text.first, "•・·●▪◦‣".contains(mark),
                      box.x - first.x >= first.height * aspect * 0.45 else { return nil }
                return true
            }
            return ReadingBlock(id: order + 1, text: text.text, kind: kind(text, body: body),
                                sourceBox: box, sourceLineHeight: sources.map(\.height).max(), sourceLineCount: text.count,
                                place: ScreenPlace(row: row, edge: text.edge, line: text.line, far: text.far, boxed: text.boxed,
                                                   order: order, above: text.above, quiet: text.quiet, ruled: text.ruled, page: result.page,
                                                   bold: text.bold ? true : nil, heading: text.heading ? true : nil,
                                                   pill: text.pill ? true : nil, price: text.price ? true : nil,
                                                   section: text.section ? true : nil, stanza: text.stanza ? true : nil,
                                                   monospaced: text.monospaced ? true : nil,
                                                   accent: text.accent ? true : nil, timeline: text.timeline,
                                                   codeVerbatim: text.codeVerbatim ? true : nil, region: text.region,
                                                   outsideBullet: outsideBullet))
        }
        return (blocks, texts.map(\.1.lines))
    }

    private static func kind(_ text: ScreenText, body: Double) -> ReadingBlock.Kind {
        if ReadingBlock.isListRow(text.text) { return .listItem }
        if text.text.count < 40, text.price || hasPrice(text.text) || text.text.range(of: #"^\d{1,4}[:：/.-]\d{1,2}(?:[/.-]\d{1,2})?|\b\d{1,2}[:：]\d{2}\b"#, options: .regularExpression) != nil { return .field }
        // Joining a long status changes the page's median letter width. It
        // should not turn a short sibling into an accessibility heading.
        if text.timeline != nil, !text.heading { return .paragraph }
        let ended = text.text.last.map { "。.!?！？".contains($0) } ?? false
        // A short line with room above it needs less to stand out.
        return text.em > body * (text.far && text.count == 1 && text.text.count <= 30 ? 1.1 : 1.15) && text.text.count <= 90 && !ended && text.text.contains(where: \.isLetter) ? .heading : .paragraph
    }

    /// Where a bar of evenly spaced names lacks one, as shares of the picture.
    struct Cell: Equatable {
        var box: OCRTextBox
        /// Height and middle of the names beside it.
        var height: Double, middle: Double
    }

    static func missingCell(_ blocks: [ReadingBlock], aspect: Double) -> Cell? {
        let rows = Dictionary(grouping: blocks.filter { $0.place != nil && $0.sourceBox != nil }, by: { $0.place!.row })
        for row in rows.values.sorted(by: { $0[0].place!.row > $1[0].place!.row }) where row.count >= 4 {
            guard row.allSatisfy({ $0.place!.edge == .center && $0.text.count <= 14 }) else { continue }
            let boxes = row.compactMap(\.sourceBox).sorted { $0.x < $1.x }, middles = boxes.map { $0.x + $0.width / 2 }
            let step = (middles.last! - middles[0]) / Double(middles.count - 1)
            // One more fits between the first name and the edge, and not after the last.
            let left = middles[0], right = 1 - middles.last!
            guard abs(left - right) > step * 0.6, max(left, right) > step * 1.2 else { continue }
            let at = left > right ? middles[0] - step : middles.last! + step
            let height = boxes.map(\.height).sorted()[boxes.count / 2]
            let middle = boxes.map { $0.y + $0.height / 2 }.sorted()[boxes.count / 2]
            let tall = height * 3
            return Cell(box: OCRTextBox(x: max(0, at - step / 2), y: max(0, middle - tall / 2), width: min(step, 1 - max(0, at - step / 2)), height: tall),
                        height: height, middle: middle)
        }
        return nil
    }

    /// The wrapped lines of one text as one sentence.
    static func joined(_ lines: [String]) -> String {
        guard let first = lines.first else { return "" }
        let marked = first.range(of: bullet, options: .regularExpression) != nil
        return (marked ? "• " : "") + lines.map(trimmed).reduce("") { sentence, line in
            sentence.isEmpty ? line : sentence + space(sentence, line) + line
        }
    }

    /// All of a screen as plain text: a line for each row, a blank one where
    /// the screen sets something apart.
    static func plainText(_ blocks: [ReadingBlock]) -> String {
        var text = ""
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                let place = block.place, before = blocks[index - 1].place
                text += place?.row == before?.row && place != nil ? "  " : place?.far == true ? "\n\n" : "\n"
            }
            text += block.text
        }
        return text
    }

    /// Places for results saved without them, worked out from the boxes of
    /// their blocks: the picture is not needed for more than the buttons.
    static func arrange(boxes: [(text: String, box: OCRTextBox, height: Double, lines: Int)]) -> Result {
        // The boxes are shares of the screen's own width and height. How long
        // the screen is shows in letters, about as wide as they are high.
        let shapes = boxes.filter { $0.lines == 1 && $0.text.count >= 3 }.map { $0.box.width / max(1, units($0.text)) * 1.25 / max(0.0001, $0.height) }.sorted()
        let aspect = shapes.isEmpty ? 2.17 : min(4, max(0.4, shapes[shapes.count / 2]))
        let texts = boxes.map { item -> ScreenText in
            let top = (1 - item.box.y - item.box.height) * aspect, size = item.height * aspect
            return ScreenText(text: item.text, x: item.box.x, right: item.box.x + item.box.width, top: top, bottom: top + item.box.height * aspect,
                              first: top + size / 2, size: size, em: size / 1.25, lastRight: item.box.x + item.box.width, count: item.lines)
        }
        return arrange(texts.enumerated().map { var text = $1; text.lines = [$0]; return text }, aspect: aspect, pixels: nil, preserveBlocks: true)
    }
}

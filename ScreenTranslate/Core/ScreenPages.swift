import Foundation
import UniformTypeIdentifiers

/// Rules for pages with a shape of their own, on top of `ScreenArrangement`.
/// Each looks for signs that leave no doubt and changes spacing, a thin line
/// or a side; the lines the texts stand on stay as the general rules put them.
/// Without such signs a page keeps the general rules alone.
struct ScreenPages {
    var texts: [ScreenText]
    var rows: [[Int]]
    /// For texts near the one above: whether something is drawn in between.
    let cuts: [Int: Bool]
    let size: Double, low: Double, high: Double
    /// Height of the screen, in screen widths.
    let bottom: Double
    let pixels: ScreenPixels?
    let allowPartition: Bool
    /// Already translated results must keep their original block identities.
    var preserveBlocks = false
    private(set) var kind = ScreenPlace.Page.plain

    init(texts: [ScreenText], rows: [[Int]], cuts: [Int: Bool], size: Double, low: Double, high: Double, bottom: Double, pixels: ScreenPixels? = nil, allowPartition: Bool = true) {
        self.texts = texts; self.rows = rows; self.cuts = cuts
        self.size = size; self.low = low; self.high = high; self.bottom = bottom; self.pixels = pixels; self.allowPartition = allowPartition
    }

    private var span: Double { high - low }

    mutating func recognise() {
        if chat() { kind = .chat; return }
        if dialog() { kind = .dialog; return }
        if poster() { kind = .poster; return }
        if code() { kind = .code; return }
        if calendar() { kind = .calendar; tabBar(); return }
        if tracking() { kind = .tracking; tabBar(); return }
        if ticket() { kind = .ticket; tabBar(); return }
        if mail() { kind = .mail; tabBar(); return }
        if allowPartition, partitionRegions() { tabBar(); return }
        if feed() { kind = .feed }
        else if reviews() { kind = .reviews }
        else if schedule() { kind = .schedule }
        else if route() { kind = .route }
        else if quiz() { kind = .quiz }
        else if steps() { kind = .steps }
        else if checklist() { kind = .checklist }
        else if stats() { kind = .stats }
        else if products() { kind = .products }
        else if form() { kind = .form }
        else if let cells = cells() { kind = cells }
        else if menu() { kind = .menu }
        else if article() { kind = .article }
        else if lyrics() { kind = .lyrics }
        tabBar()
    }

    /// Compare like roles after all per-line measurements. A missing
    /// rating must not remove the author from the vote. In a tie keep the
    /// measured style rather than inventing a majority.
    static func matchRepeatedStyles(_ texts: inout [ScreenText], rows: [[Int]], page: ScreenPlace.Page) {
        var groups: [[Int]] = []
        switch page {
        case .reviews, .mail, .feed, .plain, .fields:
            let headers = rows.filter { row in
                guard row.count == 2, texts[row[0]].count == 1, texts[row[0]].text.contains(where: \.isLetter) else { return false }
                let date = texts[row[1]].text
                return isTime(date) || isAgo(date) || parseDateTimeStamp(date) != nil
            }
            groups = [headers.map { $0[0] }, headers.map { $0[1] }]
        case .products:
            let priced = rows.filter { row in row.contains { texts[$0].price } }
            groups = [priced.compactMap { row in row.first { !texts[$0].price } },
                      priced.compactMap { row in row.first { texts[$0].price } }]
        default: return
        }
        for group in groups {
            let indices = group.filter { !texts[$0].pill && !texts[$0].accent }
            guard indices.count >= 3 else { continue }
            for key in [\ScreenText.bold, \.quiet, \.heading] {
                let votes = indices.filter { texts[$0][keyPath: key] }.count
                guard votes * 2 != indices.count else { continue }
                for i in indices { texts[i][keyPath: key] = votes * 2 > indices.count }
            }
        }
    }

    // MARK: Signs

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static func isTime(_ text: String) -> Bool { matches(text, #"^(?:\d{1,2}[:：]\d{2}(?!\d)|\d{3,4}[着発发])"#) }
    private static func isCount(_ text: String) -> Bool { matches(text, #"^[\d,.，．]+\s?(?:[万萬億亿千KMk]|mil)?$"#) }
    private static func isTotal(_ text: String) -> Bool {
        matches(text, #"^(?:小計|合計|総計|総額|お会計|お支払|ご請求|小计|合计|总计|应付|实付|sub\s?total|total|amount due|grand total)"#)
    }
    private static func namesAuthor(_ text: String) -> Bool { matches(text, #"[@＠][A-Za-z0-9_.]{2,30}"#) && text.count <= 60 && !matches(text, #"\S@\S+\.\S"#) }
    private static func isAgo(_ text: String) -> Bool {
        text.count <= 60 && matches(text, #"\p{L}.*\s?\d+\s?(?:(?:分|時間|小时|小時|分钟|天|日|週間|周|か月|ヶ月|个月|年)前|(?:min(?:ute)?|hour|day|week|month|year)s? ago)$"#)
    }

    private func key(_ index: Int) -> Int {
        (texts[index].edge == .left ? 0 : texts[index].edge == .right ? 1_000 : 2_000) + Int((texts[index].line * 40).rounded())
    }

    private mutating func set(_ row: Int, far: Bool, ruled: Bool = false) {
        for index in rows[row] { texts[index].far = far; if ruled { texts[index].ruled = true } }
        // The whole row moves down from the one before.
        if far, row > 0, let first = rows[row].first, !rows[row].contains(where: { texts[$0].above.map(rows[row - 1].contains) == true }) {
            texts[first].above = rows[row - 1].max { texts[$0].bottom < texts[$1].bottom }
        }
    }

    // MARK: Chat

    /// Bubbles on both sides: theirs on the left edge, mine on the right.
    private mutating func chat() -> Bool {
        let single = rows.filter { $0.count == 1 }.map { $0[0] }
        let theirs = single.filter { texts[$0].boxed && texts[$0].left < low + span * 0.2 && texts[$0].end < high - span * 0.03 }
        let mine = single.filter { texts[$0].boxed && texts[$0].end > high - span * 0.12 && texts[$0].left > low + span * 0.03 }
        // With one bubble on either side, the time in the middle settles it.
        let timed = single.contains { !texts[$0].boxed && abs(texts[$0].middle - 0.5) < 0.05 && Self.matches(texts[$0].text, #"\d{1,2}[:：]\d{2}\s?(?:[AP]M)?$"#) }
        guard !theirs.isEmpty, !mine.isEmpty, theirs.count + mine.count >= (timed ? 2 : 4), single.count * 4 >= texts.count * 3 else { return false }
        for index in single {
            if theirs.contains(index) { texts[index].edge = .left; texts[index].line = 0 }
            else if mine.contains(index) { texts[index].edge = .right; texts[index].line = 1 }
            // The time or “read” under a bubble follows its side.
            else if abs(texts[index].middle - 0.5) < 0.08 { texts[index].edge = .center; texts[index].line = 0.5 }
            else if texts[index].middle > 0.6 { texts[index].edge = .right; texts[index].line = 1 }
        }
        for index in texts.indices { texts[index].quiet = !texts[index].boxed }
        return true
    }

    // MARK: Posts and comments

    /// Two posts or more: a name with its handle or its age on top, counts below.
    private mutating func feed() -> Bool {
        // The counts belong to one post, not to three things side by side.
        let counts = Set(rows.indices.filter { rows[$0].count >= 3 && rows[$0].allSatisfy { Self.isCount(texts[$0].text) } && $0 > 0 && rows[$0 - 1].count == 1 })
        let authors = Set(rows.indices.filter { rows[$0].contains { Self.namesAuthor(texts[$0].text) } })
        let ages = Set(rows.indices.filter { rows[$0].contains { Self.isAgo(texts[$0].text) && (texts[$0].far || texts[$0].above == nil) } })
        guard counts.count >= 2 || (authors.count >= 2 && !counts.isEmpty) || authors.count >= 3 || ages.count >= 3 else { return false }
        // The counts under every post stand on the same lines.
        let columns = Dictionary(grouping: counts, by: { rows[$0].count })
        for (_, same) in columns {
            for column in rows[same[0]].indices {
                let at = same.map { (texts[rows[$0][column]].left - low) / span }.min()!
                for row in same { texts[rows[row][column]].edge = .left; texts[rows[row][column]].line = max(0, at) }
            }
        }
        for row in rows.indices {
            if counts.contains(row) {
                set(row, far: false)
                for index in rows[row] { texts[index].quiet = true }
            } else if row > 0, authors.contains(row) || ages.contains(row) || counts.contains(row - 1) {
                set(row, far: true, ruled: true)
            }
            if authors.contains(row), rows[row].count == 1 { texts[rows[row][0]].quiet = false }
        }
        return true
    }

    // MARK: Times

    /// Three times or more down the left side, each with what happens then.
    private mutating func schedule() -> Bool {
        let times = rows.indices.filter { rows[$0].count >= 2 && Self.isTime(texts[rows[$0][0]].text) }
        guard times.count >= 3, Set(times.map { key(rows[$0][0]) }).count == 1,
              let column = Dictionary(grouping: times, by: { key(rows[$0][1]) }).max(by: { $0.value.count < $1.value.count }),
              column.value.count * 4 >= times.count * 3 else { return false }
        let details = rows.indices.filter { $0 > times[0] && rows[$0].count <= 2 && !times.contains($0) && key(rows[$0][0]) == column.key }
        // Times with nothing under them are a table.
        guard details.count * 2 >= times.count else { return false }
        for row in times where row > 0 { set(row, far: true) }
        for row in details where !times.contains(row) { set(row, far: false) }
        // The times take the room they need, and the words the rest.
        for index in texts.indices where key(index) == column.key && texts[index].first >= texts[rows[times[0]][0]].first - 0.01 {
            texts[index].line = min(texts[index].line, 0.17)
        }
        return true
    }

    // MARK: Cells

    /// Three rows or more whose cells stand on the same lines.
    private mutating func cells() -> ScreenPlace.Page? {
        var run: [Int] = [], best: [Int] = []
        for (number, row) in rows.enumerated() {
            let keys = Set(row.map(key))
            // The second line of a cell in the row above.
            if row.count == 1, let last = run.last, last == number - 1, rows[last].count >= 3, texts[row[0]].count == 1, !texts[row[0]].far,
               texts[row[0]].above.map(rows[last].contains) == true, key(row[0]) == texts[row[0]].above.map(key) { continue }
            let previous = run.last.map { Set(rows[$0].map(key)) }
            if row.count >= 2, previous.map({ $0.intersection(keys).count >= max(2, min($0.count, keys.count) - 1) }) ?? true { run.append(number) }
            else if let last = run.last, run.count == 1, row.count >= 3, heads(rows[last], row) { run.append(number) }
            else { run = row.count >= 2 ? [number] : [] }
            if run.count > best.count { best = run }
        }
        // Rows of a label and a value, wherever they stand on the page.
        func pair(_ row: [Int]) -> [Int]? { row.count == 2 ? [key(row[0]), key(row[1])] : nil }
        let pairs = Dictionary(grouping: rows.indices.filter { pair(rows[$0]) != nil }, by: { pair(rows[$0])! })
            .max { ($0.value.count, $1.key[0]) < ($1.value.count, $0.key[0]) }?.value ?? []
        let named = pairs.filter { texts[rows[$0][0]].edge == .left && !texts[rows[$0][0]].price }
        // Two prices beside each other belong to two things, not to a name.
        let isFields = named.count >= 3 && !rows.contains { $0.filter { texts[$0].price }.count > 1 } && best.allSatisfy { rows[$0].count == 2 }
        if isFields {
            best = named
            // A value that was read a letter short still ends where the others do.
            let label = texts[rows[named[0]][0]], value = texts[rows[named[0]][1]]
            for row in rows where row.count == 2 && value.edge == .right && !named.contains(where: { rows[$0] == row }) {
                if texts[row[0]].edge == label.edge, texts[row[0]].line == label.line, texts[row[1]].end > high - 0.12 {
                    texts[row[1]].edge = .right; texts[row[1]].line = value.line
                }
            }
        }
        // A column holds one sort of thing; prices under names are cards.
        var sorts: [Int: Set<Bool>] = [:]
        for number in best.dropFirst() { for index in rows[number] { sorts[key(index), default: []].insert(texts[index].price) } }
        let mixed = sorts.values.contains { $0.count > 1 }
        guard best.count >= 3, isFields || !mixed else { return nil }

        let totals = rows.indices.filter { rows[$0].count >= 2 && Self.isTotal(texts[rows[$0][0]].text) && texts[rows[$0].last!].price }
        let priced = rows.indices.filter { rows[$0].count >= 2 && texts[rows[$0].last!].price }
        let isReceipt = totals.first.map { total in priced.filter { $0 < total }.count >= 1 && priced.count >= 3 } == true
        let members = isReceipt ? Array(Set(best).union(priced)).sorted() : best
        spread(members, rules: isReceipt || !isFields)
        if isReceipt, let total = totals.first { set(total, far: true, ruled: true); return .receipt }
        if isFields { return .fields }
        // The names of the columns, over a thin line.
        if rows[best[0]].count > 2, !rows[best[0]].contains(where: { texts[$0].text.contains(where: \.isNumber) }),
           rows[best[1]].contains(where: { texts[$0].text.contains(where: \.isNumber) }) {
            for index in rows[best[1]] { texts[index].ruled = true }
        }
        return .table
    }

    /// Names of columns above the first row: another edge, but each over its own cell.
    private func heads(_ names: [Int], _ row: [Int]) -> Bool {
        guard names.count >= row.count, !names.contains(where: { texts[$0].text.contains(where: \.isNumber) }),
              row.contains(where: { texts[$0].text.contains(where: \.isNumber) }) else { return false }
        let over = row.map { cell in names.filter { min(texts[$0].right, texts[cell].right) > max(texts[$0].x, texts[cell].x) } }
        return over.allSatisfy { $0.count == 1 } && Set(over.joined()).count == row.count
    }

    /// Rows of cells keep one distance, except where the page itself leaves
    /// more room or draws a line that the other rows do not have. The headings
    /// between them belong to the rows below.
    private mutating func spread(_ members: [Int], rules: Bool) {
        let cells = Set(members), next = members.filter { cells.contains($0 - 1) }
        guard !next.isEmpty, let first = members.first, let last = members.last else { return }
        func gap(_ row: Int) -> Double {
            rows[row].map { texts[$0].top }.min()! - rows[row - 1].map { texts[$0].bottom }.max()!
        }
        func cut(_ row: Int) -> Bool { rows[row].contains { cuts[$0] == true } }
        let typical = next.map(gap).sorted()[next.count / 2], drawn = next.filter(cut).count
        for row in max(1, first)...min(rows.count - 1, last + 1) {
            if next.contains(row) {
                let parted = cut(row) && drawn * 2 <= next.count
                let wide = gap(row) > 1.5 * typical + 0.2 * size
                set(row, far: wide || parted, ruled: rules && parted)
            } else if cells.contains(row - 1) {
                set(row, far: gap(row) > 1.25 * typical || cut(row))
            } else if cells.contains(row), row > first {
                // Under a heading, or after the second line of the cell above.
                set(row, far: gap(row) > 1.25 * gap(row - 1))
            } else if cut(row) {
                set(row, far: true)
            }
        }
    }

    // MARK: Prices

    private mutating func menu() -> Bool {
        guard texts.filter({ $0.price }).count >= 2 else { return false }
        // A price closes its item; whatever leads to it stays with it.
        for index in texts.indices where texts[index].price && cuts[index] != true { texts[index].far = false }
        // A label that opens an item leads its name, even with the picture between them.
        for index in rows.joined() {
            guard let above = texts[index].above, texts[index].far, texts[above].far,
                  !texts[above].price, !texts[index].price else { continue }
            if texts.contains(where: { $0.above == index && $0.price }) { texts[index].far = false }
        }
        return true
    }

    // MARK: Paragraphs

    /// Mostly wrapped lines from edge to edge.
    private mutating func article() -> Bool {
        let paragraphs = texts.indices.filter { texts[$0].count >= 2 && texts[$0].right - texts[$0].x > 0.55 * span }
        let markedParagraphs = paragraphs.filter { texts[$0].marked }.count
        guard markedParagraphs * 2 < paragraphs.count else { return false }
        let letters = texts.reduce(0) { $0 + $1.text.count }, read = paragraphs.reduce(0) { $0 + texts[$1].text.count }
        guard paragraphs.count >= 2, read * 10 >= letters * 6, rows.filter({ $0.count == 1 }).count * 5 >= rows.count * 4 else { return false }
        for index in paragraphs where texts[index].edge != .left { texts[index].edge = .left; texts[index].line = 0 }
        // Preserve clear paragraph gaps (12pt) when uniform spacing did not trigger a gap step in findGaps.
        let gapThreshold = allowPartition ? 1.15 : 0.60
        for r in 1..<rows.count where rows[r].count == 1 {
            let cur = texts[rows[r][0]]
            let prevBottom = rows[r - 1].map { texts[$0].bottom }.max() ?? cur.top
            let gap = cur.top - prevBottom
            if gap > cur.size * gapThreshold {
                set(r, far: true)
            }
        }
        return true
    }

    // MARK: Tabs along the bottom

    private mutating func tabBar() {
        guard let row = rows.lastIndex(where: { $0.count >= 4 && $0.allSatisfy { texts[$0].edge == .center && texts[$0].text.count <= 14 } }),
              row > 0, texts[rows[row][0]].first > bottom * 0.84 else { return }
        set(row, far: true, ruled: true)
        for index in rows[row] { texts[index].quiet = true }
        if row + 1 < rows.count { set(row + 1, far: true) }
    }

    // MARK: Round 3 1.3b Group 1: code, dialog, poster, calendar

    /// Candidate statements include short ones that need surrounding code.
    /// Unlike UI labels, programming language keywords are case sensitive.
    static func looksLikeCodeLine(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return false }
        func syntax(_ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
        if s.contains("==") || s.contains("!=") || s.contains("&&") || s.contains("||")
            || s.contains("();") || (s.contains("{") && s.contains("}")) { return true }
        if s.contains("=>"), syntax(#"(?:^|[=(,]\s*)(?:\([^)]*\)|[a-z_]\w*)\s*=>\s*\S"#) { return true }
        if s.first == "$" || s.first == "%" {
            return syntax(#"^[$%]\s+(?:[a-z][\w.-]*|Swift|[./]+[\w./-]+)(?:\s|$)"#)
        }
        guard !s.contains(where: { ScreenArrangement.isCJK($0) }) else { return false }
        if s.contains("="), syntax(#"^[A-Za-z_][\w.]*\s*=\s*[\w.]+\s*[-+*/%]\s*[\w.]+;?$"#) { return true }
        guard s.first?.isLowercase == true else { return false }
        // A dot must introduce another name. A period or ellipsis at the
        // end of a menu item isn't member access or a module path.
        let name = #"[a-zA-Z_]\w*(?:\.[a-zA-Z_]\w*)*"#
        if syntax(#"^(?:import\s+\#(name)|from\s+[\w.]+\s+import\s+(?:\*|\w+(?:,\s*\w+)*));?$"#) { return true }
        if syntax(#"^(?:(?:public|private|internal|export|async)\s+)*(?:(?:func|def|fn)\s+\w+\s*\(|(?:class|struct|enum|interface|protocol|type)\s+[A-Z]\w*\s*[:<{=])"#) { return true }
        if syntax(#"^(?:var|const|let)\s+\w+\s*(?:=\s*\S|:\s*[A-Z]\w*\s*(?:$|[=<]))"#) { return true }
        // A chevron can be a damaged brace. Recognise the loop, but leave
        // the character alone unless the picture independently confirms it.
        if syntax(#"^for\s+\w+\s+in\s+[\w.]+\s*[{:<‹]$"#) { return true }
        if syntax(#"^(?:if|elif|while|for|switch|catch)\s*(?:\(.+\)|\s+[\w.]+)\s*[{:]\s*$"#) { return true }
        // A parenthetical note isn't a call. Require argument separators,
        // labels or operators between adjacent tokens outside string literals.
        guard s.hasPrefix("return") || s.hasPrefix("throw") || s.hasPrefix("await") else { return false }
        let atom = #"(?:\.?\#(name)|\d+(?:\.\d+)?|"[^"]*"|'[^']*')"#
        let arguments = #"\(\s*(?:\#(atom)(?:\s*[,:\-+*/=]\s*\#(atom))*)?\s*\)"#
        return syntax(#"^(?:return|throw|await)\s+(?:\.?\#(name)(?:\#(arguments))?|\d+(?:\.\d+)?|\"[^\"]*\"|'[^']*');?$"#)
    }

    static func isCodeDelimiter(_ text: String) -> Bool {
        (1...4).contains(text.count) && text.contains { "{}[]()".contains($0) }
            && text.allSatisfy { "{}[]();,".contains($0) }
    }

    // A screenshot can come from another platform. Common filenames must
    // remain ambiguous even when no app on this device declares their type.
    static let fileExtensions = Set("""
        eml emlx msg mbox pst oft ics ical ifb vcf vcard contact
        txt text rtf rtfd md markdown pdf doc docx docm dotx odt pages
        csv tsv xls xlsx xlsm ods numbers ppt pptx odp key epub mobi azw azw3
        json jsonl ndjson xml yaml yml toml ini cfg log sql db sqlite sqlite3
        htm html xhtml css js ts py swift sh java cpp rs go srt vtt gpx kml kmz
        jpg jpeg png gif heic heif avif webp bmp tif tiff svg raw dng psd ai
        mp3 m4a aac wav flac ogg opus mp4 mov m4v mkv avi webm mpeg mpg
        zip rar tar gz tgz bz2 xz zst dmg iso pkg apk ipa exe bin dat bak
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// A short statement may be valid inside code and still be an ordinary
    /// menu entry. Repetition alone cannot resolve "return policy", etc.
    static func ambiguousStatement(_ text: String) -> Bool {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard let first = s.first, "irta".contains(first),
              let prefix = s.range(of: #"^(?:import|return|throw|await)\s+"#, options: .regularExpression) else { return false }
        let tail = s[prefix.upperBound...]
        guard tail.first != "." else { return false }
        let value = tail.trimmingCharacters(in: CharacterSet(charactersIn: ".;…").union(.whitespaces))
        // A single label can have a locale, count, shortcut or explanation.
        // Preserve legitimate short calls inside an independently proven block.
        if value.range(of: #"^[a-zA-Z_]\w*(?:\s*[(（][^()（）]+[)）])?$"#, options: .regularExpression) != nil { return true }
        guard value.contains(".") else { return false }
        let name = value.prefix { $0 != "(" && $0 != "（" && !$0.isWhitespace }
        guard let dot = name.lastIndex(of: ".") else { return false }
        let suffix = name[name.index(after: dot)...]
        guard suffix.first?.isLetter == true else { return false }
        // A dotted import alone cannot distinguish a module from a filename,
        // even for an unfamiliar extension. A file can also have a note
        // like "(US)". Preserve actual calls and member access as evidence.
        if first == "i" { return true }
        if value[name.endIndex...].range(of: #"^\s*\(\s*\)$"#, options: .regularExpression) != nil { return false }
        let ext = suffix.lowercased()
        return fileExtensions.contains(ext) || UTType(filenameExtension: ext)?.isDeclared == true
    }

    static func confirmsCodeSyntax(_ text: String) -> Bool {
        looksLikeCodeLine(text) && !ambiguousStatement(text)
    }

    static func isCodeCommentLine(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if matches(s, #"^(?://|/\*)"#) { return true }
        if s.hasPrefix("#") && !matches(s, #"^#(?:include|define|ifdef|ifndef|endif|pragma|!)"#) { return true }
        return false
    }

    /// B6: Detects a natural-language comment line whose leading `//` was misread as `I`/`|`/`l` or dropped.
    /// Returns the normalized comment prefixed with `"// "` when safe, or `nil` for code/filenames/short tokens.
    static func recoveredCodeComment(from raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, !isCodeCommentLine(s), !looksLikeCodeLine(s) else { return nil }
        // Strip common OCR misreads of leading "//" (e.g. "I Retry...", "| Wait...", "l Check...").
        var body = s
        if let misread = body.range(of: #"^(?:[Il|｜1/／]{1,2})\s+(?=[A-Z\p{Lo}])"#, options: .regularExpression) {
            body = String(body[misread.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        guard !body.isEmpty, !looksLikeCodeLine(body) else { return nil }
        // Reject filenames (e.g. "retry.swift") and lines with code operators/delimiters.
        if matches(body, #"^[A-Za-z0-9_.\-]+\.[A-Za-z0-9]{1,6}$"#) { return nil }
        if body.contains("{") || body.contains("}") || body.contains(";") || body.contains("=")
            || body.contains("->") || body.contains("()") {
            return nil
        }
        let cjkCount = body.unicodeScalars.filter {
            $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value)
        }.count
        if cjkCount >= 4 {
            return "// " + body
        }
        let words = body.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 3 else { return nil }
        // Reject snake_case or camelCase identifiers masquerading as prose.
        let hasCodeIdent = words.contains { w in
            let str = String(w)
            if str.contains("_") { return true }
            return str.range(of: #"[a-z][A-Z]"#, options: .regularExpression) != nil
        }
        guard !hasCodeIdent else { return nil }
        let alphaWords = words.filter { w in
            let cleaned = w.trimmingCharacters(in: CharacterSet.punctuationCharacters)
            return !cleaned.isEmpty && cleaned.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" }
        }.count
        guard alphaWords * 10 >= words.count * 7 else { return nil }
        return "// " + body
    }

    /// B5: True when the page contains a real UI action button (from pixels, existing pill mark,
    /// or a standalone centered action button label at the bottom), disqualifying lyrics and posters.
    private func hasActionButton() -> Bool {
        if texts.contains(where: \.pill) { return true }
        if let pixels {
            for row in rows where row.count <= 3 {
                for idx in row {
                    let t = texts[idx]
                    guard t.count == 1, t.text.count >= 1, t.text.count <= 22, !t.price, !t.marked else { continue }
                    if pixels.buttonBox(x: t.x, right: t.right, top: t.top, bottom: t.bottom, line: t.size) != nil {
                        return true
                    }
                }
            }
        }
        // Fallback when pixels are unavailable: standalone centered action button in the bottom 1–2 rows.
        let actionPattern = #"^(?:同意して続ける|同意并继续|同意する|確認|確定|キャンセル|閉じる|次へ|続ける|完了|ダウンロード|确认|确定|取消|继续|下一步|提交|去结算|结算|立即购买|加入购物车|登录|注册|好的|知道了|允许|不允许|agree(?:\s+and\s+continue)?|continue|confirm|submit|cancel|ok|done|allow|don't allow|download|accept|close|next|checkout|save)$"#
        for row in rows.suffix(2) where row.count <= 2 {
            for idx in row {
                let t = texts[idx]
                if t.count == 1 && Self.matches(t.text.trimmingCharacters(in: .whitespaces), actionPattern) {
                    if row.count == 2 || abs(t.middle - 0.5) < 0.12 {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Count only confirmed statements and explicit comments, never inferred comments.
    private mutating func code() -> Bool {
        guard rows.count >= 3 else { return false }
        let singleRows = rows.filter { $0.count == 1 }
        guard singleRows.count * 4 >= rows.count * 3 else { return false }
        guard texts.filter({ $0.price }).count < 2 else { return false }

        let strictSyntax = Set(texts.indices.filter {
            !Self.isCodeCommentLine(texts[$0].text) && Self.looksLikeCodeLine(texts[$0].text)
        })
        guard strictSyntax.count >= 2, strictSyntax.contains(where: { Self.confirmsCodeSyntax(texts[$0].text) }) else { return false }
        let statements = strictSyntax.union(texts.indices.filter { Self.isCodeCommentLine(texts[$0].text) })
        let delimiters = Set(texts.indices.filter { Self.isCodeDelimiter(texts[$0].text) })
        guard statements.count >= 3, statements.count * 2 >= texts.count - delimiters.count else { return false }
        let codeIndices = statements.union(delimiters)

        let minCodeX = codeIndices.map { texts[$0].x }.min() ?? low
        let codeRowSet = Set(rows.indices.filter { r in rows[r].contains { codeIndices.contains($0) } })
        let firstCodeRow = codeRowSet.min() ?? 0
        let lastCodeRow = codeRowSet.max() ?? (rows.count - 1)

        for r in rows.indices {
            let insideCodeBlock = r >= firstCodeRow && r <= lastCodeRow
            for idx in rows[r] {
                let t = texts[idx]
                let isComment = Self.isCodeCommentLine(t.text)
                let isCode = strictSyntax.contains(idx) || delimiters.contains(idx)
                // A damaged prefix or a missing line marker inside an indented
                // block needs an adjacent statement at the same indentation.
                // Never turn unrelated prose into a comment or suppress its translation.
                let canRecover = !isCode && !isComment && rows[r].count == 1
                    && (insideCodeBlock || r == firstCodeRow - 1)
                    && (t.text.range(of: #"^[Il|｜1/／]{1,2}\s+"#, options: .regularExpression) != nil
                        || (insideCodeBlock && r > firstCodeRow && t.x > minCodeX + 0.025 && rows[r - 1].contains(where: { strictSyntax.contains($0) })))
                    && rows.indices.contains(r + 1) && rows[r + 1].contains(where: {
                        strictSyntax.contains($0) && abs(texts[$0].x - t.x) < 0.03
                            && texts[$0].top - t.bottom < 1.3 * max(size, t.size)
                    })
                let recovered = canRecover ? Self.recoveredCodeComment(from: t.text) : nil
                if isCode || isComment || recovered != nil {
                    texts[idx].monospaced = true
                    texts[idx].edge = .left
                    texts[idx].line = min(0.45, max(0, (t.x - minCodeX) / max(0.2, span)))
                    texts[idx].far = false
                    if let recovered {
                        texts[idx].text = recovered
                        texts[idx].quiet = true
                        texts[idx].codeVerbatim = false
                    } else if isComment {
                        texts[idx].quiet = true
                        texts[idx].codeVerbatim = false
                    } else {
                        texts[idx].codeVerbatim = true
                    }
                }
            }
        }
        return true
    }

    /// Modal alert or notification dialog: all text inside one box, 1–3 short buttons at the bottom,
    /// empty space surrounding the dialog.
    private mutating func dialog() -> Bool {
        guard rows.count >= 2, rows.count <= 6, texts.count >= 2, texts.count <= 8 else { return false }
        guard texts.filter({ $0.price }).isEmpty else { return false }
        // A dialog begins with a single title row, never a two-column key/value table.
        guard rows[0].count == 1 else { return false }

        let minTop = texts.map(\.top).min() ?? 0
        let maxBottom = texts.map(\.bottom).max() ?? bottom
        let minX = texts.map(\.left).min() ?? 0
        let maxRight = texts.map(\.end).max() ?? 1
        let occupiedH = maxBottom - minTop
        // Surroundings must be visibly empty (centered modal or floating card).
        let verticalEmpty = minTop > bottom * 0.14 && (bottom - maxBottom) > bottom * 0.14 && occupiedH < bottom * 0.56
        let horizontalInset = minX > 0.07 && maxRight < 0.93
        guard verticalEmpty && (horizontalInset || occupiedH < bottom * 0.40) else { return false }

        // Exclude poster-like large typography with >= 2x size jump and no bottom button bar.
        let lastRow = rows[rows.count - 1]
        func isShortButton(_ idx: Int) -> Bool {
            let t = texts[idx]
            return t.count == 1 && !ScreenArrangement.isFigure(t.text) && t.text.contains(where: \.isLetter)
                && t.text.count >= 1 && t.text.count <= 14 && !t.text.contains("。") && !t.text.contains(". ")
        }
        var buttonIndices: [Int] = []
        if (1...3).contains(lastRow.count), lastRow.allSatisfy(isShortButton) {
            if lastRow.count >= 2 {
                buttonIndices = lastRow
            } else {
                // Single button on bottom row, or 2–3 stacked buttons at bottom.
                let idx = lastRow[0]
                let hasVisualBtn = texts[idx].boxed
                    || (pixels?.buttonBox(x: texts[idx].x, right: texts[idx].right, top: texts[idx].top, bottom: texts[idx].bottom, line: texts[idx].size) != nil)
                let centered = abs(texts[idx].middle - 0.5) < 0.08
                if hasVisualBtn || (centered && rows.count >= 3 && texts[rows[0][0]].text.count <= 26) {
                    buttonIndices = [idx]
                    // Check for vertically stacked secondary button right above.
                    if rows.count >= 4, rows[rows.count - 2].count == 1 {
                        let prev = rows[rows.count - 2][0]
                        if isShortButton(prev), abs(texts[prev].middle - 0.5) < 0.08,
                           texts[prev].boxed || (pixels?.buttonBox(x: texts[prev].x, right: texts[prev].right, top: texts[prev].top, bottom: texts[prev].bottom, line: texts[prev].size) != nil) {
                            buttonIndices.insert(prev, at: 0)
                        }
                    }
                }
            }
        }
        guard !buttonIndices.isEmpty, buttonIndices.count <= 3, buttonIndices.count < texts.count else { return false }
        let nonButtons = texts.indices.filter { !buttonIndices.contains($0) }
        guard !nonButtons.isEmpty else { return false }
        // Must have a title + body (or clear message + button), not just giant poster words.
        let sizes = nonButtons.map { texts[$0].size }
        if let maxS = sizes.max(), let minS = sizes.min(), minS > 0, maxS / minS >= 2.2, buttonIndices.count == 1, !texts[buttonIndices[0]].boxed {
            return false
        }

        // Layout: centered bold title, body below, pill button row at bottom.
        for idx in rows[0] {
            texts[idx].bold = true
            texts[idx].edge = .center
            texts[idx].line = 0.5
        }
        for r in 1..<rows.count {
            let isBtnRow = rows[r].allSatisfy { buttonIndices.contains($0) }
            if isBtnRow {
                set(r, far: true)
                for (pos, idx) in rows[r].enumerated() {
                    texts[idx].pill = true
                    texts[idx].bold = true
                    texts[idx].quiet = false
                    if rows[r].count == 1 {
                        texts[idx].edge = .center; texts[idx].line = 0.5
                    } else {
                        texts[idx].edge = .center
                        texts[idx].line = Double(pos + 1) / Double(rows[r].count + 1)
                    }
                }
            } else {
                for idx in rows[r] {
                    if rows[r].count == 1 && texts[idx].count == 1 && abs(texts[idx].middle - 0.5) < 0.12 {
                        texts[idx].edge = .center; texts[idx].line = 0.5
                    }
                }
            }
        }
        return true
    }

    /// Poster or signage: <= 5 rows and >= 2x font height difference.
    private mutating func poster() -> Bool {
        guard !hasActionButton() else { return false }
        guard rows.count >= 2, rows.count <= 5, texts.count >= 2, texts.count <= 7 else { return false }
        guard texts.filter({ $0.price }).count < 3 else { return false }
        let sizes = texts.map(\.size)
        guard let maxSize = sizes.max(), let minSize = sizes.min(), minSize > 0, maxSize / minSize >= 2.0 else { return false }
        // Exclude multi-column dense grids (e.g., stats cards).
        guard rows.allSatisfy({ $0.count <= 2 }) else { return false }

        if let hero = texts.indices.max(by: { texts[$0].size < texts[$1].size }) {
            texts[hero].bold = true
            texts[hero].heading = true
        }
        // Preserve centered poster typography even when the widest line defines `low`.
        let centeredRows = rows.filter { $0.count == 1 && abs(texts[$0[0]].middle - 0.5) < 0.06 && texts[$0[0]].x > 0.06 && texts[$0[0]].right < 0.94 }
        if centeredRows.count * 2 >= rows.count {
            for row in centeredRows {
                texts[row[0]].edge = .center
                texts[row[0]].line = 0.5
            }
        }
        return true
    }

    /// Monthly calendar (7 weekdays) or weather/hourly forecast (5+ times/dates) with >= 2 aligned rows below.
    private mutating func calendar() -> Bool {
        let weekdayPatterns = [
            #"^(?:日|月|火|水|木|金|土)$"#,
            #"^(?:日|一|二|三|四|五|六)$"#,
            #"^(?:sun|mon|tue|wed|thu|fri|sat)\.?$"#,
            #"^(?:su|mo|tu|we|th|fr|sa)$"#,
            #"^(?:일|월|화|수|목|금|토)$"#,
            #"^[SMTWF]$"#
        ]
        func isWeekday(_ s: String) -> Bool {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            return weekdayPatterns.contains { Self.matches(trimmed, $0) }
        }
        func isSlotHeader(_ s: String) -> Bool {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            if isWeekday(trimmed) { return true }
            if Self.matches(trimmed, #"^(?:\d{1,2}[:：]\d{2}|\d{1,2}[時时点]|now|现在|現在|今|지금|今日|明日|明後日|今天|明天|后天|today|tomorrow)$"#) { return true }
            if Self.matches(trimmed, #"^\d{1,2}[/.-]\d{1,2}$"#) { return true }
            if Self.matches(trimmed, #"^(?:1[0-2]|[1-9])(?:am|pm)$"#) { return true }
            return false
        }

        var headerRow: Int? = nil
        var isMonth = false
        for r in rows.indices {
            let row = rows[r]
            if row.count == 7, row.allSatisfy({ isWeekday(texts[$0].text) }) {
                headerRow = r; isMonth = true; break
            }
            if row.count >= 5, row.filter({ isSlotHeader(texts[$0].text) }).count * 5 >= row.count * 4 {
                headerRow = r; isMonth = false; break
            }
        }
        guard let head = headerRow, head + 2 < rows.count else { return false }

        let below = ((head + 1)..<rows.count).filter { r in
            let row = rows[r]
            if isMonth {
                return row.count >= 2 && row.count <= 7 && row.allSatisfy { Self.matches(texts[$0].text, #"^\d{1,2}$"#) }
            } else {
                return row.count >= max(4, rows[head].count - 1)
            }
        }
        guard below.count >= 2 else { return false }

        // Header row in grey, compact tabular-digit table below (keep word cells proportional so 6–7 cols stay single-line).
        for idx in rows[head] {
            texts[idx].quiet = true
            texts[idx].monospaced = false
        }
        for r in below {
            set(r, far: false, ruled: r == below[0])
            for idx in rows[r] {
                texts[idx].monospaced = false
            }
        }
        return true
    }

    // MARK: Round 3 1.3b Group 2: quiz, steps, checklist, lyrics

    /// Multiple-choice quiz: a question prompt followed by >= 3 options labelled A/B/C/D or ①②③④.
    private mutating func quiz() -> Bool {
        guard rows.count >= 4, texts.filter({ $0.price }).isEmpty else { return false }

        func letterOption(_ s: String) -> Int? {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            guard let regex = try? NSRegularExpression(pattern: #"^(?:[\(（\[]?)([A-Ha-h])(?:[\)）\].、．])(?:\s+|$)"#),
                  let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                  let r = Range(match.range(at: 1), in: trimmed),
                  let scalar = trimmed[r].uppercased().unicodeScalars.first else {
                // Also support standalone single letter column "A" beside option text.
                if trimmed.count == 1, let ch = trimmed.first, ("A"..."H").contains(ch) {
                    return Int(ch.unicodeScalars.first!.value - 65) + 1
                }
                return nil
            }
            return Int(scalar.value - 65) + 1
        }
        func circledOption(_ s: String) -> Int? {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            guard let first = trimmed.first, let v = first.unicodeScalars.first?.value, (0x2460...0x2467).contains(v) else { return nil }
            return Int(v - 0x2460) + 1
        }

        // Scan options in reading order (supports both single-column and 2-column A|B / C|D layouts).
        var letterHits: [(row: Int, idx: Int, num: Int)] = []
        var circledHits: [(row: Int, idx: Int, num: Int)] = []
        for (r, row) in rows.enumerated() {
            if row.count == 2, let n = letterOption(texts[row[0]].text), texts[row[0]].text.count <= 3 {
                letterHits.append((r, row[0], n))
            } else {
                for idx in row {
                    if let n = letterOption(texts[idx].text), texts[idx].text.count > 2 {
                        letterHits.append((r, idx, n))
                    } else if let n = circledOption(texts[idx].text) {
                        circledHits.append((r, idx, n))
                    }
                }
            }
        }

        func contiguousSequence(_ hits: [(row: Int, idx: Int, num: Int)]) -> [(row: Int, idx: Int, num: Int)] {
            var best: [(row: Int, idx: Int, num: Int)] = []
            var cur: [(row: Int, idx: Int, num: Int)] = []
            for h in hits {
                if cur.isEmpty {
                    if h.num == 1 { cur = [h] }
                } else if h.num == cur.last!.num + 1 {
                    cur.append(h)
                } else if h.num == 1 {
                    if cur.count > best.count { best = cur }
                    cur = [h]
                }
            }
            if cur.count > best.count { best = cur }
            return best
        }

        let seqLetter = contiguousSequence(letterHits)
        let seqCircled = contiguousSequence(circledHits)
        let chosen = seqLetter.count >= 3 ? seqLetter : (seqCircled.count >= 3 ? seqCircled : [])
        guard chosen.count >= 3 else { return false }
        let firstOptionRow = chosen[0].row
        guard firstOptionRow >= 1 else { return false }

        // Circled numbers ①②③ can also be steps; require question/quiz signal above when using ①②③.
        if seqLetter.count < 3 {
            let promptText = (0..<firstOptionRow).flatMap { rows[$0] }.map { texts[$0].text }.joined(separator: " ")
            let looksLikeQuiz = promptText.contains("?") || promptText.contains("？")
                || Self.matches(promptText, #"(?:问题|問題|题目|題目|选择|選択|選べ|選び|question|quiz|choose|select|which|what|문제|고르|정답|Q\d|問\d|第\d+题)"#)
                || chosen.allSatisfy { texts[$0.idx].text.count <= 36 }
            guard looksLikeQuiz else { return false }
        }

        // Bold the question stem row(s) above options (skip short progress badge like "Q3 / 10").
        for r in 0..<firstOptionRow {
            for idx in rows[r] {
                let s = texts[idx].text
                let isMeta = Self.matches(s, #"^(?:Q\d+\s*/\s*\d+|Question\s+\d+|問題\s*\d+|第\d+[题題問]|문제\s*\d+|\d+\s*/\s*\d+)$"#)
                if isMeta { texts[idx].quiet = true }
                else if s.count >= 4 { texts[idx].bold = true }
            }
        }
        // Indent single-column options slightly; preserve two-column options as-is.
        let optionRows = Set(chosen.map(\.row))
        let isTwoColumn = optionRows.contains { r in
            rows[r].count == 2 && chosen.filter({ $0.row == r }).count >= 2
        }
        for r in optionRows.sorted() {
            set(r, far: r == firstOptionRow)
            if !isTwoColumn, rows[r].count == 1 {
                texts[rows[r][0]].edge = .left
                texts[rows[r][0]].line = max(texts[rows[r][0]].line, 0.04)
            }
        }
        return true
    }

    /// Numbered steps or recipe instructions: >= 3 rows incrementing 1, 2, 3 or STEP 1, STEP 2, STEP 3.
    private mutating func steps() -> Bool {
        guard rows.count >= 3, texts.filter({ $0.price }).count < 2 else { return false }

        func stepNumber(in row: [Int]) -> (num: Int, separateColumn: Bool)? {
            guard let first = row.first else { return nil }
            let s = texts[first].text.trimmingCharacters(in: .whitespaces)
            // Separate column number: "1" / "01" / "STEP 1" / "步骤1" beside instruction text.
            if row.count == 2 {
                if let n = Int(s), (1...20).contains(n), !Self.isTime(texts[row[1]].text), !texts[row[1]].price, texts[row[1]].text.count >= 3 {
                    return (n, true)
                }
                if let regex = try? NSRegularExpression(pattern: #"^(?:(?i:STEP)\s*\.?\s*|步骤|手順|ステップ|단계\s*)0?([1-9][0-9]?)$"#),
                   let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                   let r = Range(m.range(at: 1), in: s), let n = Int(s[r]) {
                    return (n, true)
                }
            }
            // Inline step prefix: "STEP 1 ...", "步骤1 ...", "1. ...", "① ..."
            let inlinePatterns = [
                #"^(?:(?i:STEP)\s*\.?\s*|步骤|手順|ステップ|단계\s*)0?([1-9][0-9]?)(?:[\s.:：、]|$)"#,
                #"^0?([1-9][0-9]?)[.)、．](?![0-9])\s*\S"#
            ]
            for pat in inlinePatterns {
                if let regex = try? NSRegularExpression(pattern: pat),
                   let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                   let r = Range(m.range(at: 1), in: s), let n = Int(s[r]) {
                    if row.count >= 3 { return nil }
                    if row.contains(where: { texts[$0].price }) { return nil }
                    return (n, false)
                }
            }
            if let ch = s.first, let v = ch.unicodeScalars.first?.value, (0x2460...0x2473).contains(v), row.count <= 2 {
                return (Int(v - 0x2460) + 1, false)
            }
            return nil
        }

        var best: [(row: Int, num: Int, separate: Bool)] = []
        var cur: [(row: Int, num: Int, separate: Bool)] = []
        for r in rows.indices {
            guard let hit = stepNumber(in: rows[r]) else { continue }
            if cur.isEmpty {
                if hit.num == 1 { cur = [(r, hit.num, hit.separateColumn)] }
            } else if hit.num == cur.last!.num + 1 {
                cur.append((r, hit.num, hit.separateColumn))
            } else if hit.num == 1 {
                if cur.count > best.count { best = cur }
                cur = [(r, hit.num, hit.separateColumn)]
            }
        }
        if cur.count > best.count { best = cur }
        guard best.count >= 3 else { return false }

        let stepRows = Set(best.map(\.row))
        for item in best {
            let r = item.row
            if r > 0 { set(r, far: true) }
            if item.separate, rows[r].count == 2 {
                texts[rows[r][0]].bold = true
                texts[rows[r][0]].accent = true
                texts[rows[r][0]].monospaced = true
                texts[rows[r][0]].edge = .left
                texts[rows[r][0]].line = 0
                texts[rows[r][1]].edge = .left
                texts[rows[r][1]].line = min(texts[rows[r][1]].line, 0.14)
            } else {
                texts[rows[r][0]].edge = .left
                texts[rows[r][0]].line = 0
            }
        }
        // Continuation notes under a step stay close to their step.
        if let firstStep = best.first?.row, let lastStep = best.last?.row {
            for r in (firstStep + 1)..<min(rows.count, lastStep + 2) where !stepRows.contains(r) {
                set(r, far: false)
                if rows[r].count == 1 {
                    texts[rows[r][0]].quiet = true
                }
            }
        }
        return true
    }

    /// Checklist / to-do list: >= 3 rows starting with checkbox, check mark, or bullet.
    private mutating func checklist() -> Bool {
        guard rows.count >= 3 else { return false }
        let checkedPattern = #"^(?:[☑✓✔✅■]|\[[xX]\]|囚)"#
        let ocrCheckPattern = #"^(?:[Vv√レ]\s+\S|[Vv√レ]$)"#
        let uncheckedPattern = #"^(?:[☐□○]|\[\s?\])"#
        let ocrBoxPattern = #"^口(?:\s+\S|\p{Han})"#
        let bulletPattern = #"^[•・●▪◦‣]\s*\S"#

        var boxRows: [(row: Int, checked: Bool, separateCol: Bool)] = []
        var ocrBoxRows: [Int] = []
        var ocrCheckRows: [(row: Int, separateCol: Bool)] = []
        var bulletRows: [Int] = []

        for (r, row) in rows.enumerated() {
            guard row.count <= 2, let first = row.first else { continue }
            let s = texts[first].text.trimmingCharacters(in: .whitespaces)
            if Self.matches(s, checkedPattern) {
                boxRows.append((r, true, row.count == 2 && s.count <= 3))
            } else if Self.matches(s, uncheckedPattern) {
                boxRows.append((r, false, row.count == 2 && s.count <= 3))
            } else if Self.matches(s, ocrBoxPattern) {
                ocrBoxRows.append(r)
            } else if Self.matches(s, ocrCheckPattern) {
                ocrCheckRows.append((r, row.count == 2 && s.count == 1))
            } else if texts[first].marked || Self.matches(s, bulletPattern) {
                bulletRows.append(r)
            }
        }
        // Vision OCR frequently reads ☐ as 口 and ✓ as V/v/レ when beside other checklist items.
        if ocrBoxRows.count >= 3 || (ocrBoxRows.count >= 2 && (!boxRows.isEmpty || !ocrCheckRows.isEmpty)) {
            for r in ocrBoxRows { boxRows.append((r, false, false)) }
        }
        if !ocrCheckRows.isEmpty && (bulletRows.count >= 2 || boxRows.count >= 2) {
            for item in ocrCheckRows { boxRows.append((item.row, true, item.separateCol)) }
        }

        // True checkboxes (>= 3) always qualify; bullet-only lists must dominate the page (avoiding article + 3 bullets).
        let isBoxList = boxRows.count >= 3
        let isBulletList = !isBoxList && (boxRows.count + bulletRows.count) >= 3
            && (boxRows.count + bulletRows.count) * 10 >= rows.count * 45 / 10
            && texts.filter({ $0.count >= 2 && $0.right - $0.x > 0.55 * span }).count < 2
        guard isBoxList || isBulletList else { return false }

        // Normalize OCR-misread leading checkmarks ("V ", "v ", "レ ", "√ ") to "✓ ".
        let ocrCheckRowSet = Set(ocrCheckRows.map(\.row))
        for item in boxRows {
            if ocrCheckRowSet.contains(item.row), let first = rows[item.row].first {
                let raw = texts[first].text.trimmingCharacters(in: .whitespaces)
                if raw.count == 1, ["V", "v", "レ", "√"].contains(raw) {
                    texts[first].text = "✓"
                } else {
                    texts[first].text = raw.replacingOccurrences(of: #"^[Vv√レ]\s+"#, with: "✓ ", options: .regularExpression)
                }
            }
            if item.checked {
                for idx in rows[item.row] { texts[idx].quiet = true }
            }
            if item.separateCol, rows[item.row].count == 2 {
                texts[rows[item.row][0]].edge = .left; texts[rows[item.row][0]].line = 0
                texts[rows[item.row][1]].edge = .left; texts[rows[item.row][1]].line = min(texts[rows[item.row][1]].line, 0.1)
            }
        }
        return true
    }

    /// Lyrics or poetry: >= 6 short lines, consistent alignment, no sentence-ending periods or prices.
    private mutating func lyrics() -> Bool {
        guard !hasActionButton() else { return false }
        guard rows.count >= 6, texts.filter({ $0.price }).isEmpty else { return false }
        let singleRows = rows.filter { $0.count == 1 }
        guard singleRows.count * 10 >= rows.count * 8 else { return false }

        // Exclude pages with mail/form/code/rating/timestamp markers.
        let hasNonLyricCue = texts.contains { t in
            Self.matches(t.text, #"[@＠]|https?://|★|⭐|\d{1,2}[:：]\d{2}|（必須）|\(必填\)|Required|[{};$]"#)
        }
        guard !hasNonLyricCue else { return false }

        let shortLines = singleRows.map { $0[0] }.filter { idx in
            let t = texts[idx]
            guard t.count == 1, t.text.count >= 2, t.text.count <= 46 else { return false }
            let hasPeriod = t.text.contains("。") || Self.matches(t.text, #"\.(?:\s|$)"#)
            let isList = ScreenLayout.listParts(of: t.text) != nil
            return !hasPeriod && !isList && !t.text.contains(":") && !t.text.contains("：")
        }
        guard shortLines.count >= 6, shortLines.count * 10 >= texts.count * 6 else { return false }
        // Left-aligned controls do not always have a filled button or a border.
        // Look for several different whole labels, so a repeated refrain can still be verse.
        if ScreenLabels.isControlList(shortLines.map { texts[$0].text }) { return false }

        // Exclude short factual notes/logs packed with dates, quantities, or metrics.
        let numericLines = shortLines.filter { texts[$0].text.contains(where: \.isNumber) }.count
        guard numericLines * 3 < shortLines.count else { return false }

        // Consistent alignment across at least 80% of lyric lines.
        let groups = Dictionary(grouping: shortLines, by: { key($0) })
        let dominant = groups.values.map(\.count).max() ?? 0
        guard dominant * 10 >= shortLines.count * 8 else { return false }

        // Keep each lyric line as its own row with clean rhythm, preserving centered lyrics even when one line sets `low`.
        let centeredLyrics = shortLines.filter { abs(texts[$0].middle - 0.5) < 0.06 && texts[$0].x > 0.08 && texts[$0].right < 0.92 }
        if centeredLyrics.count * 10 >= shortLines.count * 8 {
            for r in rows where r.count == 1 && abs(texts[r[0]].middle - 0.5) < 0.08 {
                texts[r[0]].edge = .center
                texts[r[0]].line = 0.5
            }
        } else if let topEdge = groups.max(by: { $0.value.count < $1.value.count })?.value.first {
            let edge = texts[topEdge].edge, line = texts[topEdge].line
            for idx in shortLines {
                texts[idx].edge = edge
                texts[idx].line = line
            }
        }

        // Preserve stanza breaks (20pt blank gap without a hairline) between lyric verses.
        let lyricRowSet = Set(rows.indices.filter { rows[$0].count == 1 && shortLines.contains(rows[$0][0]) })
        var verseGaps: [(row: Int, gap: Double)] = []
        for r in 1..<rows.count where lyricRowSet.contains(r) && lyricRowSet.contains(r - 1) {
            let gap = texts[rows[r][0]].top - texts[rows[r - 1][0]].bottom
            if gap > 0 { verseGaps.append((r, gap)) }
        }
        if verseGaps.count >= 3 {
            let sortedGaps = verseGaps.map(\.gap).sorted()
            let typical = sortedGaps[sortedGaps.count / 2]
            for item in verseGaps where item.gap > typical * 1.40 && (item.gap - typical) > 0.25 * size {
                for idx in rows[item.row] {
                    texts[idx].stanza = true
                }
            }
        }
        return true
    }

    // MARK: Round 3 1.3b Group 3: tracking, ticket, reviews, stats

    static func parseDateTimeStamp(_ s: String) -> Int? {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        // ISO / numeric date + optional time: "2026-12-24 14:30", "12/24 14:30", "12.24 09:15", "12/24"
        if let regex = try? NSRegularExpression(pattern: #"^(?:(20\d{2})[/.\-])?(\d{1,2})[/.\-](\d{1,2})(?:\s+(\d{1,2})[:：](\d{2}))?"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let moR = Range(m.range(at: 2), in: trimmed), let dayR = Range(m.range(at: 3), in: trimmed),
           let mo = Int(trimmed[moR]), let day = Int(trimmed[dayR]),
           (1...12).contains(mo), (1...31).contains(day) {
            let yr = m.range(at: 1).location != NSNotFound ? (Range(m.range(at: 1), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 2026) : 2026
            let hr = m.range(at: 4).location != NSNotFound ? (Range(m.range(at: 4), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 0) : 0
            let mi = m.range(at: 5).location != NSNotFound ? (Range(m.range(at: 5), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 0) : 0
            return (((yr * 100 + mo) * 100 + day) * 100 + hr) * 100 + mi
        }
        // CJK date: "12月24日 14:30" or "12月24日"
        if let regex = try? NSRegularExpression(pattern: #"^(\d{1,2})月(\d{1,2})日(?:\s*(\d{1,2})[:：](\d{2}))?"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let moR = Range(m.range(at: 1), in: trimmed), let dayR = Range(m.range(at: 2), in: trimmed),
           let mo = Int(trimmed[moR]), let day = Int(trimmed[dayR]),
           (1...12).contains(mo), (1...31).contains(day) {
            let hr = m.range(at: 3).location != NSNotFound ? (Range(m.range(at: 3), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 0) : 0
            let mi = m.range(at: 4).location != NSNotFound ? (Range(m.range(at: 4), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 0) : 0
            return (((2026 * 100 + mo) * 100 + day) * 100 + hr) * 100 + mi
        }
        // English month date: "Dec 24, 14:30" / "Dec 24 09:15" / "Dec 24"
        let monthMap = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
        if let regex = try? NSRegularExpression(pattern: #"(?i)^(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z.]*\s+(\d{1,2})(?:[,\s]+(\d{1,2})[:：](\d{2}))?"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let moR = Range(m.range(at: 1), in: trimmed), let dayR = Range(m.range(at: 2), in: trimmed),
           let mo = monthMap[trimmed[moR].lowercased()], let day = Int(trimmed[dayR]), (1...31).contains(day) {
            let hr = m.range(at: 3).location != NSNotFound ? (Range(m.range(at: 3), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 0) : 0
            let mi = m.range(at: 4).location != NSNotFound ? (Range(m.range(at: 4), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 0) : 0
            return (((2026 * 100 + mo) * 100 + day) * 100 + hr) * 100 + mi
        }
        return nil
    }

    /// Order / shipping tracking: >= 3 rows with date-time on the left, status on the right, sorted chronologically.
    private mutating func tracking() -> Bool {
        guard rows.count >= 3 else { return false }
        struct Node { var row: Int; var stamp: Int; var timeIndices: [Int]; var statusIndex: Int; var subRows: [Int] }
        var nodes: [Node] = []
        var r = 0
        while r < rows.count {
            let row = rows[r]
            if row.count == 2, let baseStamp = Self.parseDateTimeStamp(texts[row[0]].text),
               !texts[row[1]].price, !ScreenArrangement.isFigure(texts[row[1]].text),
               texts[row[1]].text.contains(where: \.isLetter) {
                let statusRow = r
                var stamp = baseStamp
                var timeIndices = [row[0]]
                var subRows: [Int] = []
                // A clock can stand alone or beside any part of the wrap.
                // Do not consume the next date or a neighbouring column.
                while rows.indices.contains(r + 1) {
                    let next = rows[r + 1]
                    guard let first = next.first, next.count <= 2 else { break }
                    let clock = timeIndices.count == 1 && abs(texts[first].left - texts[row[0]].left) < 0.08
                        && Self.matches(texts[first].text, #"^\d{1,2}[:：]\d{2}$"#)
                    let content = next.dropFirst(clock ? 1 : 0)
                    guard content.count <= 1, content.allSatisfy({
                        abs(texts[$0].x - texts[row[1]].x) < 0.08 && Self.parseDateTimeStamp(texts[$0].text) == nil
                    }) else { break }
                    if clock {
                        let parts = texts[first].text.split(whereSeparator: { $0 == ":" || $0 == "：" })
                        if parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), stamp % 10000 == 0 {
                            stamp += h * 100 + m
                        }
                        timeIndices.append(first)
                    }
                    r += 1
                    subRows.append(r)
                }
                nodes.append(Node(row: statusRow, stamp: stamp, timeIndices: timeIndices, statusIndex: row[1], subRows: subRows))
            }
            r += 1
        }
        guard nodes.count >= 3 else { return false }

        // Require timestamps to be monotonically ascending or descending (and not all identical).
        let stamps = nodes.map(\.stamp)
        let ascending = zip(stamps, stamps.dropFirst()).allSatisfy { $0 <= $1 }
        let descending = zip(stamps, stamps.dropFirst()).allSatisfy { $0 >= $1 }
        guard (ascending || descending), Set(stamps).count >= 2 else { return false }

        var joinedTo: [Int: Int] = [:]
        let latestNodeIndex = descending ? 0 : (nodes.count - 1)
        for (i, node) in nodes.enumerated() {
            let isFirst = (i == 0), isLast = (i == nodes.count - 1), isLatest = (i == latestNodeIndex)
            // A continuation must not skew the inferred gap before the first
            // status. The timestamp and status always start on the same row.
            set(node.row, far: !isFirst || texts[node.timeIndices[0]].far)
            for tIdx in node.timeIndices {
                texts[tIdx].quiet = true
                texts[tIdx].monospaced = true
                texts[tIdx].edge = .left
                texts[tIdx].line = 0
            }
            let parent = node.statusIndex
            texts[parent].edge = .left
            // Most bullets have already been excluded by the OCR text box.
            // Vision can also report a Japanese middle dot as actual text.
            if let dot = texts[parent].text.first, "•・·●○".contains(dot) {
                let body = String(texts[parent].text.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !texts[parent].marked {
                    let offset = ScreenArrangement.units(texts[parent].text) - ScreenArrangement.units(body)
                    texts[parent].x += offset * texts[parent].em
                    texts[parent].left = texts[parent].x
                    texts[parent].line = (texts[parent].x - low) / max(0.2, span)
                }
                texts[parent].text = body
                texts[parent].marked = false
            }
            texts[parent].line = min(max(texts[parent].line, 0.24), 0.34)
            var wrapping = true
            if isLatest {
                texts[node.statusIndex].bold = true
                texts[node.statusIndex].timeline = isLast ? "current-last" : "current"
            } else {
                texts[node.statusIndex].timeline = isLast ? "last" : "past"
            }
            for sub in node.subRows {
                set(sub, far: false)
                for idx in rows[sub] where !node.timeIndices.contains(idx) {
                    let next = texts[idx]
                    let status = texts[parent]
                    if wrapping, !preserveBlocks, allowPartition, cuts[idx] != true, isStatusWrap(status, next) {
                        texts[parent].text = ScreenArrangement.joined([texts[parent].text, next.text])
                        texts[parent].lines += next.lines
                        texts[parent].count += next.count
                        texts[parent].pitch = next.pitch ?? (next.first - status.last)
                        texts[parent].last = next.last
                        texts[parent].lastRight = next.lastRight
                        texts[parent].right = max(status.right, next.right)
                        texts[parent].end = max(status.end, next.end)
                        texts[parent].bottom = next.bottom
                        joinedTo[idx] = parent
                    } else {
                        wrapping = false
                        if next.em < status.em * 0.86 || next.size < status.size * 0.7 { texts[idx].quiet = true }
                        texts[idx].edge = .left
                        texts[idx].line = status.line
                        texts[idx].above = node.statusIndex
                    }
                }
            }
        }
        if !joinedTo.isEmpty {
            for idx in texts.indices {
                if let above = texts[idx].above, let parent = joinedTo[above] { texts[idx].above = parent }
            }
            rows = rows.map { $0.filter { joinedTo[$0] == nil } }.filter { !$0.isEmpty }
        }
        return true
    }

    private func isStatusWrap(_ status: ScreenText, _ next: ScreenText) -> Bool {
        let height = max(status.size, next.size)
        guard !next.quiet, !next.marked, !next.price, !next.boxed,
              abs(next.x - status.x) <= 0.8 * height,
              next.top - status.bottom < height,
              ScreenArrangement.filledBodyLine(status, before: next.text, em: next.em, end: high) else { return false }
        // A marker, descender or single short word can change Vision's height.
        // Prefer measured glyphs and letter widths over padded rectangles.
        let similarWidth = min(status.em, next.em) >= 0.84 * max(status.em, next.em)
        if status.count == 1, next.count == 1, let a = pixels?.inkHeight(of: status), let b = pixels?.inkHeight(of: next),
           min(a, b) >= 0.9 * max(a, b) { return true }
        return min(status.size, next.size) >= 0.9 * height
            || (similarWidth && min(status.size, next.size) >= 0.60 * height)
    }

    /// Ticket / boarding pass / admission pass: two opposing places or times + >= 2 of (seat, gate, train/flight, date).
    private mutating func ticket() -> Bool {
        guard rows.count >= 3, rows.count <= 18 else { return false }
        // Receipts with totals belong to receipt.
        let hasTotal = rows.contains { $0.count >= 2 && Self.isTotal(texts[$0[0]].text) && texts[$0.last!].price }
        guard !hasTotal else { return false }

        let allText = texts.map(\.text).joined(separator: "\n")
        var metaKinds = 0
        if Self.matches(allText, #"(?:座位|座席|指定席|席番|号車|\bseat\b|\bcar\b|\bcoach\b|좌석|호차)"#) { metaKinds += 1 }
        if Self.matches(allText, #"(?:检票口|検札|改札|登机口|搭乗口|站台|番線|ホーム|\bgate\b|\bboarding\b|\bplatform\b|\bterminal\b|게이트|탑승구|승강장)"#) { metaKinds += 1 }
        if Self.matches(allText, #"(?:车次|列車|便名|航班|のぞみ|ひかり|こだま|\bflight\b|\btrain\b|(?:\b(?:JL|NH|CA|MU|CZ|KE|OZ|UA|AA|DL|BA|AF|LH|SQ|CX|G|D|K|T)\s?\d{2,4}\b)|편명|열차)"#) { metaKinds += 1 }
        if Self.matches(allText, #"(?:日期|日付|搭乗日|乗車日|\bdate\b|날짜|\d{4}[/-]\d{1,2}[/-]\d{1,2}|\d{1,2}月\d{1,2}日|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z.]*\s+\d{1,2})"#) { metaKinds += 1 }
        guard metaKinds >= 2 else { return false }

        // Look for an origin -> destination row (two opposing places/codes/times, or explicit arrow pair).
        func isOpposingRow(_ r: Int) -> Bool {
            let row = rows[r]
            if row.count == 1 {
                let s = texts[row[0]].text
                return Self.matches(s, #"\S+\s*(?:→|➔|✈|->|⟶)\s*\S+"#)
            }
            if row.count == 2 || row.count == 3 {
                let first = texts[row[0]], last = texts[row.last!]
                if first.price || last.price { return false }
                let wideApart = (last.end - first.left) > span * 0.55 || (last.left - first.end) > span * 0.15
                guard wideApart else { return false }
                let bothTimes = Self.matches(first.text, #"^\d{1,2}[:：]\d{2}"#) && Self.matches(last.text, #"^\d{1,2}[:：]\d{2}"#)
                let bothCodes = Self.matches(first.text, #"^[A-Z]{3}$"#) && Self.matches(last.text, #"^[A-Z]{3}$"#)
                let bothPlaces = !Self.matches(first.text, #"^(?:seat|gate|date|flight|train|座位|检票口|日期|车次|日付|座席|搭乗口|便名|좌석|게이트|날짜)"#)
                    && first.text.count <= 18 && last.text.count <= 18
                    && first.size >= size * 1.15 && last.size >= size * 1.15
                if row.count == 3 {
                    let mid = texts[row[1]].text.trimmingCharacters(in: .whitespaces)
                    if ["→", "➔", "✈", "->", "-", "–"].contains(mid) { return true }
                }
                return bothTimes || bothCodes || bothPlaces
            }
            return false
        }

        guard let routeRow = rows.indices.prefix(6).first(where: isOpposingRow) else { return false }
        // Exclude transit route screens with 3+ station time stops.
        let timeLeftRows = rows.filter { $0.count >= 2 && Self.isTime(texts[$0[0]].text) }.count
        guard timeLeftRows < 3 else { return false }

        // Style route header row: bold origin & destination with a grey centered arrow in between.
        let header = rows[routeRow]
        for idx in header { texts[idx].bold = true }
        if header.count == 2 {
            let leftT = texts[header[0]], rightT = texts[header[1]]
            texts[header[0]].edge = .left; texts[header[0]].line = 0
            texts[header[1]].edge = .right; texts[header[1]].line = 1
            let alreadyHasArrow = [leftT.text, rightT.text].contains {
                Self.matches($0, #"[→➔✈⟶]|->"#)
            }
            if !alreadyHasArrow {
                let midX = (leftT.right + rightT.x) / 2
                let midTop = (leftT.top + rightT.top) / 2
                let midBottom = (leftT.bottom + rightT.bottom) / 2
                let midSize = min(leftT.size, rightT.size)
                let arrowX = max(leftT.right, midX - midSize * 0.4)
                let arrowRight = min(rightT.x, midX + midSize * 0.4)
                let arrow = ScreenText(
                    text: "→",
                    x: arrowX, right: max(arrowX + 0.01, arrowRight),
                    top: midTop, bottom: midBottom,
                    first: (midTop + midBottom) / 2,
                    size: midSize, em: midSize / 1.25,
                    lastRight: max(arrowX + 0.01, arrowRight),
                    lines: [], count: 1,
                    left: arrowX, end: max(arrowX + 0.01, arrowRight),
                    edge: .center, line: 0.5,
                    far: leftT.far || rightT.far,
                    quiet: true,
                    above: leftT.above ?? rightT.above,
                    bold: false, codeVerbatim: true
                )
                let arrowIdx = texts.count
                texts.append(arrow)
                rows[routeRow].insert(arrowIdx, at: 1)
            }
        } else if header.count == 3 {
            texts[header[0]].edge = .left; texts[header[0]].line = 0
            texts[header[1]].edge = .center; texts[header[1]].line = 0.5
            texts[header[1]].quiet = true; texts[header[1]].bold = false; texts[header[1]].codeVerbatim = true
            texts[header[2]].edge = .right; texts[header[2]].line = 1
        }
        // Below: key-value rows keep left quiet label, right bold value.
        for r in (routeRow + 1)..<rows.count {
            let row = rows[r]
            if r == routeRow + 1 { set(r, far: true, ruled: true) }
            if row.count == 2 {
                texts[row[0]].quiet = true
                texts[row[0]].edge = .left; texts[row[0]].line = 0
                texts[row[1]].bold = true
                texts[row[1]].monospaced = texts[row[1]].text.contains(where: \.isNumber)
                texts[row[1]].edge = .right; texts[row[1]].line = 1
            }
        }
        return true
    }

    /// Reviews: >= 2 groups with rating/stars OR (reviewer name + date + body text).
    private mutating func reviews() -> Bool {
        guard rows.count >= 4 else { return false }
        // Product grids with 3+ prices belong to products/menu.
        guard texts.filter({ $0.price }).count < 3 else { return false }

        func hasStarOrRating(_ s: String) -> Bool {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            if trimmed.contains("★") || trimmed.contains("⭐") { return true }
            if Self.matches(trimmed, #"^\*{3,5}$"#) { return true }
            return Self.matches(trimmed, #"(?:^|\s)[1-5](?:\.[0-9])?\s*(?:/\s*5|分|点|out of 5)\b"#)
        }
        func hasReviewDate(_ s: String) -> Bool {
            if Self.isAgo(s) { return true }
            return Self.matches(s, #"\d{4}[./\-年]\d{1,2}[./\-月]\d{1,2}日?|\d{1,2}月\d{1,2}日|\d+\s*(?:天|日|周|週間|个月|か月|ヶ月|年)前|\d+\s*(?:days?|weeks?|months?|years?)\s*ago"#)
        }
        func hasDateOrAge(_ s: String) -> Bool {
            Self.parseDateTimeStamp(s) != nil || hasReviewDate(s)
        }
        func isReviewerName(_ s: String) -> Bool {
            let t = s.trimmingCharacters(in: .whitespaces)
            guard t.count >= 2, t.count <= 26,
                  !hasStarOrRating(t), !hasReviewDate(t),
                  !t.contains(":"), !t.contains("："),
                  t.contains(where: \.isLetter) else { return false }
            let fieldKeyPattern = #"^(?:日期|时间|時間|订单|注文日|金額|金额|合计|合計|状态|狀態|编号|番号|航班|座位|登机口|date|time|total|status|order|flight|seat|gate|subtotal|price|address|email|phone)$"#
            return !Self.matches(t, fieldKeyPattern)
        }

        let ratingRows = rows.indices.filter { r in rows[r].contains { hasStarOrRating(texts[$0].text) } }
        var groupStarts: [Int] = []

        if ratingRows.count >= 2 {
            var bodyCount = 0
            for (i, start) in ratingRows.enumerated() {
                let end = i + 1 < ratingRows.count ? ratingRows[i + 1] : rows.count
                let hasBody = (start..<end).contains { r in
                    rows[r].contains { idx in
                        let t = texts[idx]
                        return !hasStarOrRating(t.text) && !hasDateOrAge(t.text) && t.text.count >= 12
                    }
                }
                if hasBody { bodyCount += 1 }
            }
            if bodyCount >= 2 {
                for (i, start) in ratingRows.enumerated() {
                    var blockStart = start
                    if start > 0 && (i == 0 || start - 1 > ratingRows[i - 1]) {
                        let prev = rows[start - 1]
                        if prev.count <= 2 && prev.allSatisfy({ texts[$0].text.count <= 28 && !hasStarOrRating(texts[$0].text) }) {
                            let prevHasBody = prev.contains { texts[$0].count >= 2 || texts[$0].text.count > 24 }
                            if !prevHasBody { blockStart = start - 1 }
                        }
                    }
                    groupStarts.append(blockStart)
                }
            }
        }

        // B4: Fallback when OCR misses/drops star rows: >= 2 repeated (reviewer name + date + body) groups.
        if groupStarts.count < 2 {
            let authorDateRows = rows.indices.filter { r in
                let row = rows[r]
                guard row.count == 2 else { return false }
                return texts[row[0]].count == 1 && isReviewerName(texts[row[0]].text)
                    && texts[row[1]].count == 1 && hasReviewDate(texts[row[1]].text)
            }
            if authorDateRows.count >= 2 {
                var validGroups: [Int] = []
                for (i, start) in authorDateRows.enumerated() {
                    let end = i + 1 < authorDateRows.count ? authorDateRows[i + 1] : rows.count
                    let hasBody = ((start + 1)..<end).contains { r in
                        rows[r].count == 1 && rows[r].contains { idx in
                            let t = texts[idx]
                            return !hasStarOrRating(t.text) && !hasDateOrAge(t.text) && (t.count >= 2 || t.text.count >= 16)
                        }
                    }
                    if hasBody { validGroups.append(start) }
                }
                if validGroups.count >= 2 {
                    groupStarts = validGroups
                }
            }
        }

        guard groupStarts.count >= 2 else { return false }

        for (i, blockStart) in groupStarts.enumerated() {
            let end = i + 1 < groupStarts.count ? groupStarts[i + 1] : rows.count
            if i > 0 { set(blockStart, far: true, ruled: true) }
            for r in blockStart..<end {
                for idx in rows[r] {
                    let s = texts[idx].text
                    if hasStarOrRating(s) {
                        texts[idx].accent = true
                        texts[idx].bold = true
                    } else if hasDateOrAge(s) && s.count <= 24 {
                        texts[idx].quiet = true
                        if rows[r].count >= 2 && idx == rows[r].last {
                            texts[idx].edge = .right; texts[idx].line = 1
                        }
                    } else if r == blockStart && s.count <= 26 {
                        texts[idx].bold = true
                    }
                }
            }
        }
        return true
    }

    /// KPI / stats dashboard: >= 3 groups of "large number + small label" arranged side by side.
    private mutating func stats() -> Bool {
        guard rows.count >= 2 else { return false }
        func isMetricValue(_ s: String) -> Bool {
            let t = s.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, t.count <= 16 else { return false }
            return Self.matches(t, #"^[+\-¥￥$€£₩]?\d[\d,.]*(?:\s*(?:%|％|°[CF]?|[KkMmBb万萬億亿件人回次笔筆单單時間分秒hm]|hrs?|mins?|secs?|ms|fps|bpm|pts?|cal|kcal|kWh|TB|GB|MB|KB|km|kg|lbs?|days?|wk|mo|yr|小时|小時|歩|步|元|円|원))?(?:\s+\d+[ms])?$"#)
        }
        func isMetricLabel(_ s: String) -> Bool {
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.count >= 1 && t.count <= 18 && t.contains(where: \.isLetter) && !isMetricValue(t) && !ScreenArrangement.hasPrice(t)
        }

        // Pair adjacent rows of equal column count (>= 2) where one row is big numbers and the other is smaller labels.
        var pairs: [(numRow: Int, labelRow: Int)] = []
        var usedRows = Set<Int>()
        for r in 0..<(rows.count - 1) where !usedRows.contains(r) {
            let a = rows[r], b = rows[r + 1]
            guard a.count >= 2, a.count == b.count else { continue }
            let aNums = a.allSatisfy { isMetricValue(texts[$0].text) }
            let bLabels = b.allSatisfy { isMetricLabel(texts[$0].text) }
            let aLabels = a.allSatisfy { isMetricLabel(texts[$0].text) }
            let bNums = b.allSatisfy { isMetricValue(texts[$0].text) }

            if aNums && bLabels {
                let ratio = zip(a, b).map { texts[$0].size / max(0.001, texts[$1].size) }.min() ?? 0
                if ratio >= 1.25 {
                    pairs.append((r, r + 1)); usedRows.insert(r); usedRows.insert(r + 1)
                }
            } else if aLabels && bNums {
                let ratio = zip(b, a).map { texts[$0].size / max(0.001, texts[$1].size) }.min() ?? 0
                if ratio >= 1.25 {
                    pairs.append((r + 1, r)); usedRows.insert(r); usedRows.insert(r + 1)
                }
            }
        }
        let totalCards = pairs.reduce(0) { $0 + rows[$1.numRow].count }
        guard totalCards >= 3 else { return false }
        // Exclude multi-column price grids (menus / product cards where every number is a currency price).
        let allPrices = pairs.allSatisfy { pair in rows[pair.numRow].allSatisfy { texts[$0].price } }
        guard !allPrices else { return false }
        // Exclude identical stock badges repeated under every cell ("残りわずか").
        let allLabels = pairs.flatMap { rows[$0.labelRow].map { texts[$0].text } }
        guard Set(allLabels).count >= 2 else { return false }

        // Compute a unified column center for all pairs sharing the same column count so upper & lower KPI rows stay strictly aligned.
        var sharedCentersByColCount: [Int: [Double]] = [:]
        for colCount in Set(pairs.map { rows[$0.numRow].count }) {
            let matching = pairs.filter { rows[$0.numRow].count == colCount }
            var centers: [Double] = []
            for c in 0..<colCount {
                let mids = matching.flatMap { [texts[rows[$0.numRow][c]].middle, texts[rows[$0.labelRow][c]].middle] }
                let avg = mids.reduce(0, +) / Double(max(1, mids.count))
                centers.append(min(1, max(0, (avg - low) / max(0.2, span))))
            }
            sharedCentersByColCount[colCount] = centers
        }

        for (i, pair) in pairs.enumerated() {
            let topRow = min(pair.numRow, pair.labelRow)
            let botRow = max(pair.numRow, pair.labelRow)
            if i > 0 { set(topRow, far: true) }
            set(botRow, far: false)
            let colCount = rows[pair.numRow].count
            let centers = sharedCentersByColCount[colCount]
            for (c, (nIdx, lIdx)) in zip(rows[pair.numRow], rows[pair.labelRow]).enumerated() {
                texts[nIdx].bold = true
                texts[nIdx].monospaced = false
                texts[nIdx].quiet = false
                texts[lIdx].quiet = true
                texts[lIdx].bold = false
                // Align metric value and its caption on the exact same column axis across all KPI rows.
                let relCenter = centers?[c] ?? min(1, max(0, ((texts[nIdx].middle + texts[lIdx].middle) / 2 - low) / max(0.2, span)))
                texts[nIdx].edge = .center; texts[nIdx].line = relCenter
                texts[lIdx].edge = .center; texts[lIdx].line = relCenter
            }
        }
        return true
    }

    // MARK: Round 3 1.3b Group 4: mail, route, products, form & region partitioning

    /// Email: >= 2 of (From, To, Subject, Date) in CJK / English / Korean.
    private mutating func mail() -> Bool {
        guard rows.count >= 3 else { return false }
        let headerPatterns: [(kind: String, pattern: String)] = [
            ("from", #"^(?:发件人|發件人|寄件人|差出人|送信者|from|sender|보낸\s?사람|발신)(?:\s*[:：]|$)"#),
            ("to", #"^(?:收件人|宛先|送信先|to|recipient|받는\s?사람|수신)(?:\s*[:：]|$)"#),
            ("subject", #"^(?:主题|主題|件名|标题|標題|subject|제목)(?:\s*[:：]|$)"#),
            ("date", #"^(?:日期|日時|送信日時|日付|date|sent|날짜|일시)(?:\s*[:：]|$)"#)
        ]
        func headerKind(_ row: [Int]) -> (kind: String, twoCol: Bool)? {
            guard let first = row.first, row.count <= 2 else { return nil }
            let s = texts[first].text.trimmingCharacters(in: .whitespaces)
            for (kind, pattern) in headerPatterns where Self.matches(s, pattern) {
                return (kind, row.count == 2)
            }
            return nil
        }

        var matchedKinds = Set<String>()
        var headerRows: [Int] = []
        var subjectRow: Int? = nil
        var twoColCount = 0
        for r in 0..<min(rows.count, 9) {
            if let hit = headerKind(rows[r]) {
                matchedKinds.insert(hit.kind)
                headerRows.append(r)
                if hit.kind == "subject" { subjectRow = r }
                if hit.twoCol { twoColCount += 1 }
            }
        }
        guard matchedKinds.count >= 2, let lastHeader = headerRows.last else { return false }

        // Require Subject/Date header, >= 3 distinct header fields, two-column key/value headers,
        // or a non-article layout (keeps plain 2-line From/To announcement articles as .article).
        let longParagraphs = texts.filter { $0.count >= 2 && $0.right - $0.x > 0.55 * span }.count
        let strongMailSignal = matchedKinds.count >= 3
            || matchedKinds.contains("subject")
            || matchedKinds.contains("date")
            || twoColCount >= 2
            || longParagraphs < 2
        guard strongMailSignal else { return false }

        // Subject line (explicit "Subject:" row, or prominent standalone title right before/after headers).
        if let sr = subjectRow {
            for idx in rows[sr] { texts[idx].bold = true; texts[idx].quiet = false }
        } else if let firstHeader = headerRows.first, firstHeader > 0, rows[firstHeader - 1].count == 1 {
            texts[rows[firstHeader - 1][0]].bold = true
        } else if lastHeader + 1 < rows.count, rows[lastHeader + 1].count == 1,
                  texts[rows[lastHeader + 1][0]].count == 1, texts[rows[lastHeader + 1][0]].text.count <= 60 {
            texts[rows[lastHeader + 1][0]].bold = true
        }

        for r in headerRows where r != subjectRow {
            for idx in rows[r] { texts[idx].quiet = true }
        }
        // Thin hairline separating mail header block from body; body reads left-aligned like an article with 12pt paragraph breaks.
        let bodyStart = lastHeader + 1
        if bodyStart < rows.count {
            set(bodyStart, far: true, ruled: true)
            for r in bodyStart..<rows.count {
                if rows[r].count == 1 && texts[rows[r][0]].count >= 2 {
                    texts[rows[r][0]].edge = .left; texts[rows[r][0]].line = 0
                }
                if r > bodyStart, rows[r].count == 1 {
                    let cur = texts[rows[r][0]]
                    let prevBottom = rows[r - 1].map { texts[$0].bottom }.max() ?? cur.top
                    if cur.top - prevBottom > cur.size * 0.65 {
                        set(r, far: true)
                    }
                }
            }
        }
        return true
    }

    /// Transit transfer route: >= 3 time + station stops with transit line names, durations, or transfers in between.
    private mutating func route() -> Bool {
        guard rows.count >= 5 else { return false }
        let transitCuePattern = #"(?:線|线|Line|호선|地下鉄|地铁|Subway|Metro|JR|新幹線|快速|急行|各駅|普通|特急|Express|Local|乗換|乗り換え|换乘|轉乘|Transfer|환승|\d+\s*(?:分|min|mins|분)|\d+\s*(?:駅|站|stops?|정거장)|番線|ホーム|Platform|号口)"#

        func isStopRow(_ row: [Int]) -> Bool {
            guard !row.isEmpty else { return false }
            let firstText = texts[row[0]].text
            if row.count >= 2 && Self.isTime(firstText) {
                return !texts[row[1]].price && texts[row[1]].text.contains(where: \.isLetter)
            }
            if row.count == 1 && Self.matches(firstText, #"^\d{1,2}[:：]\d{2}(?:[発着发])?\s+\S"#) {
                return true
            }
            return false
        }

        let stopRows = rows.indices.filter { isStopRow(rows[$0]) }
        guard stopRows.count >= 3 else { return false }
        let transitRows = rows.indices.filter { r in
            !stopRows.contains(r) && rows[r].contains { Self.matches(texts[$0].text, transitCuePattern) }
        }
        guard transitRows.count >= 2 else { return false }

        // Ensure transit info actually sits between stops.
        let firstStop = stopRows.first!, lastStop = stopRows.last!
        let between = transitRows.filter { $0 > firstStop && $0 < lastStop }
        guard !between.isEmpty else { return false }

        let stationLine: Double
        if let sampleStop = stopRows.first(where: { rows[$0].count >= 2 }) {
            stationLine = min(max(texts[rows[sampleStop][1]].line, 0.16), 0.28)
        } else {
            stationLine = 0.18
        }

        for r in stopRows {
            if r > firstStop { set(r, far: true) }
            if rows[r].count >= 2 {
                texts[rows[r][0]].edge = .left; texts[rows[r][0]].line = 0; texts[rows[r][0]].monospaced = true
                texts[rows[r][1]].edge = .left; texts[rows[r][1]].line = stationLine; texts[rows[r][1]].bold = true
                if rows[r].count >= 3 {
                    texts[rows[r][2]].quiet = true
                }
            } else {
                texts[rows[r][0]].bold = true
            }
        }
        for r in between {
            set(r, far: false)
            for idx in rows[r] {
                texts[idx].quiet = true
                texts[idx].edge = .left
                texts[idx].line = min(0.4, stationLine + 0.04)
            }
        }
        return true
    }

    /// Product list or shopping cart: >= 3 repeated "name + price" items with ecommerce signals (qty, ratings, badges).
    private mutating func products() -> Bool {
        let hasTotal = rows.contains { $0.count >= 2 && Self.isTotal(texts[$0[0]].text) && texts[$0.last!].price }
        guard !hasTotal else { return false }

        // Single-column product rows: reject 2–3 column menu grids where rows carry multiple prices side by side.
        let priceAttrLabel = #"^(?:販売価格|通常価格|割引価格|価格|送料|税込価格|参考価格|原价|现价|售价|运费|优惠|优惠价|价格|小计|合计|price|sale price|regular price|shipping|delivery|discount|tax|subtotal|total|가격|판매가|배송비|할인)$"#
        let priceRows = rows.indices.filter { r in
            guard rows[r].contains(where: { texts[$0].price }) else { return false }
            // Single-item price breakdowns ("販売価格 | 2,980円", "送料 | 0円") are product details, not a product list.
            if rows[r].count >= 2, Self.matches(texts[rows[r][0]].text.trimmingCharacters(in: .whitespaces), priceAttrLabel) {
                return false
            }
            if rows[r].count == 1, Self.matches(texts[rows[r][0]].text, #"^(?:割引価格|販売価格|通常価格|価格|送料|原价|现价|运费|Price|Shipping)\s"#) {
                return false
            }
            return true
        }
        let multiPriceRows = priceRows.filter { r in rows[r].filter { texts[$0].price }.count > 1 }
        guard priceRows.count >= 3, multiPriceRows.isEmpty else { return false }

        // Require ecommerce/cart signals on short metadata lines (quantity, rating/reviews, shipping/stock/cart/variant badges)
        // so restaurant menus and long dish descriptions remain .menu.
        let ecomCuePattern = #"(?:[×xX]\s*\d+|数量(?!限定)|\bQty\b|^\d+\s*[件個개]$|★|⭐|\*\s*[1-5]\.\d|已售|人付款|件のレビュー|reviews?|리뷰|包邮|送料無料|Free\s+shipping|무료배송|自营|现货|在庫|In\s+Stock|加入购物车|カート|购物车|장바구니|去结算|结算|Checkout|결제하기|规格|尺码|颜色|\bSize\b|\bColor\b|옵션)"#
        let ecomHits = texts.filter { $0.text.count <= 56 && !$0.text.contains("。") && Self.matches($0.text, ecomCuePattern) }.count
        guard ecomHits >= 2 else { return false }

        // Partition rows into product groups anchored around each price row.
        var groupStarts: [Int] = []
        for (i, pr) in priceRows.enumerated() {
            let prevBound = i == 0 ? 0 : priceRows[i - 1] + 1
            // If the price sits on the same row as the product name, the group starts at pr; otherwise look 1–2 rows above.
            let sameRowHasName = rows[pr].count >= 2 && !texts[rows[pr][0]].price
            var start = pr
            if !sameRowHasName {
                for cand in stride(from: pr - 1, through: max(prevBound, pr - 2), by: -1) {
                    if rows[cand].count <= 2, !texts[rows[cand][0]].price,
                       !Self.matches(texts[rows[cand][0]].text, #"^(?:购物车|商品|Cart|Search|搜索|排序|筛选|장바구니)$"#) {
                        start = cand
                    }
                }
            }
            groupStarts.append(start)
        }
        let startSet = Set(groupStarts)
        for (g, start) in groupStarts.enumerated() {
            let end = g + 1 < groupStarts.count ? groupStarts[g + 1] : rows.count
            if g > 0 { set(start, far: true, ruled: true) }
            // Name is the first non-price text in the group.
            if let nameIdx = rows[start].first(where: { !texts[$0].price }) {
                texts[nameIdx].bold = true
                texts[nameIdx].quiet = false
            }
            for r in start..<end {
                for idx in rows[r] {
                    if texts[idx].price {
                        texts[idx].bold = true
                        texts[idx].monospaced = true
                        texts[idx].quiet = false
                        if rows[r].count >= 2 && idx == rows[r].last {
                            texts[idx].edge = .right; texts[idx].line = 1
                        }
                    } else if r > start || (rows[r].count >= 2 && idx != rows[r].first) {
                        // Secondary metadata (quantity, rating, tags, variant) set in grey unless it's a pill button.
                        if !texts[idx].pill && !Self.matches(texts[idx].text, #"^(?:结算|去结算|Checkout|購入手続き|결제하기)"#) {
                            texts[idx].quiet = true
                        }
                    }
                }
            }
        }
        _ = startSet
        return true
    }

    /// Input form: >= 2 groups of "label + input box" or explicit required-field markers.
    private mutating func form() -> Bool {
        guard rows.count >= 4, texts.filter({ $0.price }).count < 2 else { return false }
        let requiredStandalone = #"^(?:必填|必须|必須|required|\*|＊|필수)$"#
        let requiredStarSuffix = #"[\*＊]\s*$|\bRequired\b|\(必填\)|（必填）|\(필수\)|（필수）"#

        var fieldLabels: [Int] = []
        var inputRows = Set<Int>()
        var requiredIndices = Set<Int>()

        for r in 0..<rows.count {
            let row = rows[r]
            guard row.count <= 2 else { continue }
            let first = texts[row[0]]
            guard first.count == 1, first.text.count <= 32, !first.price, !first.text.contains("。") else { continue }

            // Case 1: explicit required badge in second column or asterisk/required tag in label.
            var hasRequired = false
            if row.count == 2, Self.matches(texts[row[1]].text.trimmingCharacters(in: .whitespaces), requiredStandalone) {
                hasRequired = true
                requiredIndices.insert(row[1])
            } else if Self.matches(first.text, requiredStarSuffix) {
                hasRequired = true
            }

            // Case 2: next row is an aligned single-line input box right under the label.
            var hasInputBelow = false
            if r + 1 < rows.count, rows[r + 1].count == 1 {
                let belowIdx = rows[r + 1][0]
                let below = texts[belowIdx]
                let aligned = abs(below.x - first.x) < 0.08 && (below.top - first.bottom) < 2.4 * size
                let shortSingle = below.count == 1 && below.text.count <= 28 && !below.text.contains("。") && !below.text.contains(". ")
                let pixelBox = (aligned && shortSingle)
                    ? (pixels?.inputBox(x: below.x, right: below.right, top: below.top, bottom: below.bottom, line: below.size) ?? false)
                    : false
                if aligned && shortSingle && !below.pill && !first.boxed && (below.boxed || pixelBox) {
                    hasInputBelow = true
                    inputRows.insert(r + 1)
                }
            }

            if hasRequired || hasInputBelow {
                fieldLabels.append(r)
                // If this label has a required marker and next row is a quiet placeholder, mark it as input placeholder.
                if !hasInputBelow, r + 1 < rows.count, rows[r + 1].count == 1, texts[rows[r + 1][0]].quiet {
                    inputRows.insert(r + 1)
                }
            }
        }
        guard fieldLabels.count >= 2 else { return false }

        for (i, r) in fieldLabels.enumerated() {
            if i > 0 { set(r, far: true) }
            texts[rows[r][0]].bold = true
            texts[rows[r][0]].quiet = false
        }
        for idx in requiredIndices {
            texts[idx].quiet = true
            texts[idx].bold = false
        }
        for r in inputRows {
            set(r, far: false)
            for idx in rows[r] {
                texts[idx].quiet = true
                texts[idx].pill = false
            }
        }
        // Bottom submit button (if centered short row at end of form) styled as pill.
        if let lastRow = rows.last, lastRow.count == 1 {
            let idx = lastRow[0]
            let t = texts[idx]
            if !inputRows.contains(rows.count - 1), !fieldLabels.contains(rows.count - 1),
               t.text.count <= 16, !t.quiet, abs(t.middle - 0.5) < 0.14 || t.boxed {
                set(rows.count - 1, far: true)
                texts[idx].pill = true
                texts[idx].bold = true
            }
        }
        return true
    }

    /// Region partitioning: splits a mixed page at dividing lines, wide blank gaps, or large section headings
    /// when two adjacent zones unmistakably belong to different specialised page types (e.g. article + products).
    private mutating func partitionRegions() -> Bool {
        guard rows.count >= 7 else { return false }
        let weighted = texts.map { ($0.size, max(1, $0.text.count)) }.sorted { $0.0 < $1.0 }
        let totalChars = weighted.reduce(0) { $0 + $1.1 }
        var acc = 0
        let bodySize = weighted.first { acc += $0.1; return acc * 2 >= totalChars }?.0 ?? size

        var gaps: [Double] = []
        for r in 1..<rows.count {
            let prevBottom = rows[r - 1].map { texts[$0].bottom }.max() ?? 0
            let curTop = rows[r].map { texts[$0].top }.min() ?? prevBottom
            gaps.append(max(0, curTop - prevBottom))
        }
        let typicalGap = gaps.isEmpty ? size : gaps.sorted()[gaps.count / 2]

        // Collect candidate split points (dividing line, wide gap, or big section heading).
        var splits: [Int] = []
        for r in 3...(rows.count - 3) {
            let prevBottom = rows[r - 1].map { texts[$0].bottom }.max() ?? 0
            let curTop = rows[r].map { texts[$0].top }.min() ?? prevBottom
            let gap = curTop - prevBottom
            let hasLine = pixels?.divider(from: prevBottom, to: curTop, left: low, right: high) == .line
            let hasWideGap = gap > max(2.2 * size, 2.0 * typicalGap) && gap >= 1.8 * size
            let hasBigHeading = rows[r].count == 1 && texts[rows[r][0]].size >= bodySize * 1.25 && texts[rows[r][0]].text.count <= 32
            if hasLine || hasWideGap || hasBigHeading { splits.append(r) }
        }
        guard !splits.isEmpty else { return false }

        func classifySlice(_ range: Range<Int>) -> (kind: ScreenPlace.Page, texts: [ScreenText]) {
            let sliceRows = Array(rows[range])
            var subTexts: [ScreenText] = []
            var subRows: [[Int]] = []
            var oldToNew: [Int: Int] = [:]
            var subCuts: [Int: Bool] = [:]
            for row in sliceRows {
                var mappedRow: [Int] = []
                for oldIdx in row {
                    let newIdx = subTexts.count
                    oldToNew[oldIdx] = newIdx
                    subTexts.append(texts[oldIdx])
                    if let c = cuts[oldIdx] { subCuts[newIdx] = c }
                    mappedRow.append(newIdx)
                }
                subRows.append(mappedRow)
            }
            for i in subTexts.indices {
                subTexts[i].above = subTexts[i].above.flatMap { oldToNew[$0] }
            }
            var sub = ScreenPages(texts: subTexts, rows: subRows, cuts: subCuts, size: size, low: low, high: high, bottom: bottom, pixels: pixels, allowPartition: false)
            sub.recognise()
            return (sub.kind, sub.texts)
        }

        // Only partition when an article/intro zone sits clearly next to a distinct specialised zone (products, steps, checklist, reviews, stats, form, quiz).
        let strongMixed: Set<ScreenPlace.Page> = [.article, .products, .steps, .checklist, .reviews, .stats, .form, .quiz, .table, .fields, .tracking]
        for split in splits {
            let top = classifySlice(0..<split)
            let bot = classifySlice(split..<rows.count)
            guard top.kind != bot.kind,
                  strongMixed.contains(top.kind),
                  strongMixed.contains(bot.kind),
                  (top.kind == .article || bot.kind == .article || top.kind == .stats || bot.kind == .stats) else { continue }
            // An article region must contain real non-quiet prose paragraphs (not grey allergy/disclaimer notes).
            if top.kind == .article, top.texts.filter({ !$0.quiet && $0.count >= 2 }).count < 2 { continue }
            if bot.kind == .article, bot.texts.filter({ !$0.quiet && $0.count >= 2 }).count < 2 { continue }

            // Merge sub-region styling back into self.texts while preserving original `above` links.
            func applySlice(_ range: Range<Int>, result: (kind: ScreenPlace.Page, texts: [ScreenText])) {
                var k = 0
                for r in range {
                    for oldIdx in rows[r] {
                        let styled = result.texts[k]
                        texts[oldIdx].edge = styled.edge
                        texts[oldIdx].line = styled.line
                        texts[oldIdx].far = styled.far
                        texts[oldIdx].quiet = styled.quiet
                        texts[oldIdx].ruled = styled.ruled
                        texts[oldIdx].bold = styled.bold
                        texts[oldIdx].heading = styled.heading
                        texts[oldIdx].pill = styled.pill
                        texts[oldIdx].monospaced = styled.monospaced
                        texts[oldIdx].accent = styled.accent
                        texts[oldIdx].timeline = styled.timeline
                        texts[oldIdx].stanza = styled.stanza
                        texts[oldIdx].codeVerbatim = styled.codeVerbatim
                        texts[oldIdx].region = result.kind
                        k += 1
                    }
                }
            }
            applySlice(0..<split, result: top)
            applySlice(split..<rows.count, result: bot)
            for idx in rows[split] { texts[idx].section = true }
            // Sub-heading starting a partitioned region (e.g. "Recommended Gear", "保养步骤"):
            // promote a standalone non-item short line to bold heading with space above.
            if rows[split].count == 1 {
                let idx = rows[split][0]
                let t = texts[idx]
                let endsSentence = t.text.last.map { "。！？.!?".contains($0) } ?? false
                let isStructuredItem = t.marked || t.price || t.pill || t.quiet || t.codeVerbatim
                    || t.timeline != nil || t.accent
                    || ReadingBlock.isListRow(t.text)
                    || ScreenArrangement.isFigure(t.text)
                if t.count == 1, t.text.count <= 32, !endsSentence, !isStructuredItem, t.text.contains(where: \.isLetter) {
                    texts[idx].bold = true
                    texts[idx].heading = true
                    texts[idx].far = true
                }
            }
            kind = top.kind
            return true
        }
        return false
    }
}

import Foundation
import NaturalLanguage

/// A screenshot can contain translatable actions next to exact filenames.
/// Keep the names locally, including their case, digits and compound suffixes.
/// Each slot belongs to one request, block and table cell.
struct ScreenFilenames: Sendable {
    static let instructions = """
    Each token such as ⟦F1⟧ stands for a filename. Copy it exactly once in its original block and cell. Translate the surrounding words, including the action. Separate the filename from the action with a space.
    """

    // A quoted name can contain spaces. Otherwise stop at a word boundary
    // and avoid the tail of a URL, an email, a path or a member call.
    private static let filename = try! NSRegularExpression(
        pattern: #"(?<![\p{Latin}0-9_./\\@%+=#~-])(?:[\p{Latin}0-9_+~-]+\.)+[a-zA-Z][a-zA-Z0-9]*(?![\p{Latin}0-9_/@%+=#~-]|\.[\p{Latin}0-9_]|\h*[(（]\h*[)）])"#)

    // Structural separators are shared by source and translation.
    private static let modifiers = #"""
        (?:please|first|now|also|bulk|batch|automatically|immediately|quickly|securely|directly|
           recursively|permanently|manually|locally|silently|repeatedly|re-?try)
        """#
    private static let compactModifiers = #"""
        (?:请|請|先|一键|一鍵|一括|批量|批次地?|全部|同时|同時|自动|自動|手动|手動|快速|
           直接|立即|马上|馬上|重新|再次|永久|安全|本地|在线|線上|一起|依次|依序|单独|單獨)
        """#
    private static let connector = #"""
        (?:[,，、&]|\b(?:as\h+well\h+as|and|or|then|et|ou|puis|und|oder|dann|y|o|luego|и|или|затем)\b|
           并且?|並且?|和|与|與|或[者是]?|再|然后|然後|接着|接著|之后|之後|后|後|同时|同時|以及|及|および|または)
        """#
    private static let tool = try! NSRegularExpression(pattern: #"^(?:使用|通过|通過|透过|透過|利用|借助|用|在|以)"#)
    // Lowercase prose introduces the name. A title like "The File Name.pdf"
    // or "文件管理说明.pdf" can itself be the name.
    private static let fileIntroduction = try! NSRegularExpression(pattern: #"""
        (?x)(?:
          (?:(?:the|this|a)\h+(?:file|document|attachment|archive|folder)\h+)(?:(?:named|called)\h+)?|
          (?:文件|文档|文檔|档案|檔案|附件)(?:(?:名为|名為|名称为|名稱為)\h*|\h+(?=\p{Latin}))
        )(?=[^.\s].*\.)
        """#)
    // In 'Open “Return Policy.pdf”' it is Open that takes a file argument.
    // Treating Return as a second command would change the actual name.
    private static let fileArgument = try! NSRegularExpression(pattern: #"""
        (?ix)(?:
          \b(?:file|filename|named|called|open|close|read|preview|edit|print|import|export|save\h+as|
          rename|delete|download|upload|attach|back\h+up|copy|move|share|save|restore|ouvrir|öffnen|abrir|открыть)|
          文件名|檔名|名为|名為|打开|打開|预览|預覽|导入|導入|匯入|导出|導出|匯出|另存为|另存為|
          备份|備份|下载|下載|上传|上傳|打印|列印|复制|複製|保存|儲存
        )\h*$
        """#)
    private static let fileConnector = try! NSRegularExpression(
        pattern: #"(?ix)(?:(?:\#(connector)|\b(?:as|to|with|from)\b|と|및|와|과|[;；])\h*)+"#)
    private static let suffix = try! NSRegularExpression(
        pattern: #"\.([a-zA-Z][a-zA-Z0-9]*)(?![\p{Latin}0-9_/@%+=#~-]|\.[\p{Latin}0-9_]|\h*[(（]\h*[)）])"#)
    private static let validName = try! NSRegularExpression(
        pattern: #"^(?![wW]{3}\.)[\p{L}\p{M}\p{N}\p{Zs}_+.~&,，、()（）-]+$"#)

    // Work on a local grammatical analysis only. Hant -> Hans is for word
    // boundaries, never for the spelling copied back to the user's text.
    private struct Word {
        let start: String.Index
        let end: String.Index
        let tag: NLTag?
    }

    private static func words(_ text: Substring, language: NLLanguage) -> [Word] {
        let original = String(text)
        let normalized = language == .simplifiedChinese
            ? original.applyingTransform(StringTransform("Hant-Hans"), reverse: false) : nil
        let input = normalized.flatMap { $0.count == original.count ? $0 : nil } ?? original
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = input
        let all = input.startIndex..<input.endIndex
        tagger.setLanguage(language, range: all)
        var result: [Word] = []
        var source = text.startIndex, previous = input.startIndex
        tagger.enumerateTags(in: all, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, range in
            source = text.index(source, offsetBy: input.distance(from: previous, to: range.lowerBound))
            let end = text.index(source, offsetBy: input[range].count)
            result.append(Word(start: source, end: end, tag: tag))
            previous = range.lowerBound
            return true
        }
        return result
    }

    private static func isHan(_ c: Character) -> Bool {
        c.unicodeScalars.first.map { (0x3400...0x9FFF).contains($0.value) } ?? false
    }

    // A title is opaque once its first word is known. Only a coordinated
    // clause can start a new command after an earlier argument.
    private enum Lead { case command, coordinated, object }

    private static func canStartCommand(_ word: Substring) -> Bool {
        // A title or all-caps noun following the verb can change its tag.
        // Ask for the imperative reading with a neutral direct object.
        let base = word.lowercased()
        let phrase = base + " the file"
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = phrase
        tagger.setLanguage(.english, range: phrase.startIndex..<phrase.endIndex)
        let pos = tagger.tag(at: phrase.startIndex, unit: .word, scheme: .lexicalClass).0
        let lemma = tagger.tag(at: phrase.startIndex, unit: .word, scheme: .lemma).0
        return pos == .verb && (lemma == nil || lemma?.rawValue == base)
    }

    // An instrument must have its own object before the predicate. Prefer
    // a whole compound noun to a split before the second half of the tool.
    // Stop at the first complete predicate, even if the title begins with a verb.
    private static func toolPredicate(_ tokens: [Word], in text: Substring, end: Int, attached: Bool = true) -> Int? {
        guard end > 2 else { return nil }
        let cell = text.base
        let toolStart = tokens[1].start
        for i in 2..<end {
            let item = tokens[i]
            let name = cell[toolStart..<item.start]
            let separated = name.last?.isWhitespace == true
            let shortNoun = tokens[1].tag == .noun && name.count <= 2 && name.allSatisfy(isHan)
            // Without a direct object the last half of a short compound
            // tool name is ambiguous. Require a distinct predicate after it.
            if shortNoun && (!attached || (i + 1 < end && tokens[i + 1].tag == .verb)) { continue }
            guard item.tag == .verb || (item.tag == .noun &&
                    words(cell[item.start..<item.end], language: .simplifiedChinese).first?.tag == .verb) else { continue }
            if !separated, i + 2 < end, tokens[i + 1].tag == .noun, tokens[i + 2].tag == .verb,
               shortNoun || cell[item.start..<item.end].count == 1 || cell[tokens[i + 1].start..<tokens[i + 1].end].count == 1 { continue }
            return i
        }
        return nil
    }

    private static func argument(in phrase: Substring, lead: Lead, beforeLink: Bool = false) -> String.Index? {
        guard lead != .object, let first = phrase.first else { return nil }
        if isHan(first) {
            let tokens = words(phrase, language: .simplifiedChinese)
            guard tokens.count > 1 else { return nil }
            if hasToolPrefix(phrase) || tokens[0].tag == .preposition {
                let limit = beforeLink ? tokens.count : tokens.count - 1
                guard let i = toolPredicate(tokens, in: phrase, end: limit), i + 1 < tokens.count else { return nil }
                return tokens[i + 1].start
            }
            if tokens[0].tag == .verb { return tokens[1].start }
            guard lead == .command else { return nil }
            // Some traditional compounds are segmented into single characters.
            return tokens.dropFirst().first(where: { $0.tag != .otherWord })?.start ?? tokens.last?.start
        }

        let parts = phrase.split(whereSeparator: \.isWhitespace)
        guard parts.count > 1 else { return nil }
        let tokens = words(phrase, language: .english)
        // Keep the particle with its verb. An infinitival complement can
        // have a tool of its own. Other prepositions inside the title stay put.
        let link = tokens.indices.dropFirst().dropLast(2).first { i in
            // A tool complement needs a named instrument, an infinitive
            // and its own object. A title like "Guide to Print Settings"
            // or "Things to do" has no such transition out of the title.
            tokens[i].tag == .particle && tokens[i + 1].tag == .verb &&
                phrase[tokens[i + 1].start].isLowercase &&
                tokens[1..<i].allSatisfy { $0.tag == .noun && phrase[$0.start].isUppercase }
        }
        let phrasal = tokens.count > 1 && (tokens[1].tag == .preposition || tokens[1].tag == .particle)
            && parts[1].first?.isLowercase == true
        if lead == .coordinated {
            if phrasal && tokens.first?.tag == .noun { return nil }
            if !phrasal && !canStartCommand(parts[0]) { return nil }
        }
        if let link, tokens[link].start >= parts[1].startIndex, phrase[tokens[link].start].isLowercase,
           let object = parts.first(where: { $0.startIndex > tokens[link + 1].start }) {
            return object.startIndex
        }
        return phrasal ? parts.dropFirst(2).first?.startIndex : parts[1].startIndex
    }

    private static func nameStart(in part: Substring, before dot: String.Index, lead: Lead) -> String.Index {
        let cell = part.base
        let stem = part[..<dot].prefix { $0 != "." }
        let bounds = NSRange(stem.startIndex..<stem.endIndex, in: cell)
        var start = stem.startIndex, role = lead
        // Consume only the instruction prefix. Once the first argument
        // starts, even a lower-case conjunction can be part of its name.
        for hit in separators.matches(in: cell, range: bounds) {
            guard let r = Range(hit.range, in: cell), r.lowerBound >= start else { continue }
            let head = stem[start..<r.lowerBound]
            let tail = stem[r.upperBound...].drop(while: \.isWhitespace)
            guard !tail.isEmpty else { break }
            if role == .object {
                guard argument(in: tail, lead: .coordinated) != nil else { continue }
            } else if !(hasToolPrefix(head) && cell[r].first?.isPunctuation == true),
                      let object = argument(in: head, lead: role, beforeLink: true) {
                return object
            }
            start = tail.startIndex
            role = .command
        }
        let head = stem[start...]
        let begin = argument(in: head, lead: role) ?? start
        if let intro = fileIntroduction.firstMatch(in: cell, options: .anchored,
                range: NSRange(begin..<part.endIndex, in: cell)),
           let r = Range(intro.range, in: cell), r.upperBound < dot {
            return r.upperBound
        }
        return begin
    }

    private static func nameRanges(in cell: String) -> [Range<String.Index>] {
        func match(_ pattern: NSRegularExpression, in part: Substring) -> Range<String.Index>? {
            let bounds = NSRange(part.startIndex..<part.endIndex, in: cell)
            return pattern.firstMatch(in: cell, range: bounds).flatMap { Range($0.range, in: cell) }
        }
        var names: [Range<String.Index>] = []
        func unquoted(_ part: Substring) {
            for candidate in filename.matches(in: cell, range: NSRange(part.startIndex..<part.endIndex, in: cell)) {
                guard let range = Range(candidate.range, in: cell), let dot = cell[range].lastIndex(of: "."),
                      ScreenPages.fileExtensions.contains(cell[cell.index(after: dot)..<range.upperBound].lowercased()),
                      !cell[range].lowercased().hasPrefix("www.") else { continue }
                names.append(range)
            }
        }

        var previousWasMenu = false
        func parseLabel(_ label: Substring, context: Substring) {
            let literal = match(fileArgument, in: context) != nil
            let lead = match(fileConnector, in: context)?.upperBound ?? context.startIndex
            let menu = context[lead...].contains(where: \.isLetter)
            let continued = previousWasMenu && lead > context.startIndex
            previousWasMenu = !literal && (menu || continued)
            var start = label.startIndex
            let bounds = NSRange(label.startIndex..<label.endIndex, in: cell)
            for hit in suffix.matches(in: cell, range: bounds) {
                guard let ext = Range(hit.range(at: 1), in: cell),
                      ScreenPages.fileExtensions.contains(cell[ext].lowercased()),
                      let dot = Range(hit.range, in: cell)?.lowerBound else { continue }
                let first = start == label.startIndex
                var role: Lead = .object
                if first {
                    if menu { role = .command }
                    else if continued { role = .coordinated }
                }
                if !first {
                    let gap = cell[start..<dot]
                    if let link = match(fileConnector, in: gap) {
                        if match(separators, in: cell[link]) != nil { role = .coordinated }
                        start = link.upperBound
                    } else if let link = clauseBreaks(in: gap).last {
                        // Japanese can join the first predicate directly to
                        // the next filename without a comma or whitespace.
                        start = link.upperBound
                    }
                }
                let part = cell[start..<ext.upperBound].drop(while: \.isWhitespace)
                start = ext.upperBound
                guard part.startIndex < dot else { continue }
                let begin = literal ? part.startIndex : nameStart(in: part, before: dot, lead: role)
                let range = begin..<ext.upperBound
                if begin < dot, match(validName, in: cell[range]) != nil {
                    names.append(range)
                } else {
                    unquoted(part)
                }
            }
        }

        var cursor = cell.startIndex
        for hit in quotedLabel.matches(in: cell, range: NSRange(cell.startIndex..., in: cell)) {
            guard let range = Range(hit.range, in: cell) else { continue }
            let context = cell[cursor..<range.lowerBound]
            unquoted(context)
            parseLabel(cell[range].dropFirst().dropLast(), context: context.suffix(48))
            cursor = range.upperBound
        }
        unquoted(cell[cursor...])
        return names
    }
    private static let slot = try! NSRegularExpression(pattern: #"⟦F+[0-9]+⟧"#)
    private var prefix = "⟦F"
    private var names: [String: String] = [:]
    private var inputs: [Int: String] = [:]
    private struct Cell: Sendable {
        var keys: [String]
        var hasWords: Bool
        var menuActions: [String: Int]
    }
    func protects(row: Int) -> Bool { expected[row] != nil }
    private var expected: [Int: [Cell]] = [:]
    private var rowIDs: [Int] = []
    var isEmpty: Bool { names.isEmpty }
    var hasMenuActions: Bool { expected.values.contains { $0.contains { !$0.menuActions.isEmpty } } }

    static func missingWarning(for blocks: [ReadingBlock]) -> String? {
        let missing = blocks.filter { $0.untranslated == true && $0.missingLine != true && $0.untranslatedCells == nil }.map { String($0.id) }
        guard !missing.isEmpty else { return nil }
        return "第 \(missing.joined(separator: "、")) 段的文件名未能核对，已保留原文。"
    }

    init(blocks: [ReadingBlock]) {
        self.init(rows: blocks.enumerated().compactMap { i, block in
            block.place?.codeVerbatim == true ? nil : (i + 1, block.text)
        })
    }

    init(rows: [(Int, String)] = []) {
        while rows.contains(where: { $0.1.contains(prefix) }) { prefix.append("F") }
        for (id, text) in rows where text.contains(".") {
            var slots: [Cell] = []
            let cells = text.components(separatedBy: "\t").map { cell in
                var keys: [String] = [], result = "", cursor = cell.startIndex
                for range in Self.nameRanges(in: cell) {
                    let key = prefix + String(names.count + 1) + "⟧"
                    names[key] = String(cell[range])
                    keys.append(key)
                    result += cell[cursor..<range.lowerBound] + key
                    cursor = range.upperBound
                }
                result += cell[cursor...]
                let actions = Self.menus(in: result).reduce(into: [String: Int]()) {
                    $0.merge($1.requirements.filter { keys.contains($0.key) }, uniquingKeysWith: +)
                }
                slots.append(Cell(keys: keys, hasWords: Self.hasWords(outsideSlotsIn: result), menuActions: actions))
                return result
            }
            if slots.contains(where: { !$0.keys.isEmpty }) {
                inputs[id] = cells.joined(separator: "\t")
                expected[id] = slots
            }
        }
        if !names.isEmpty { rowIDs = rows.map(\.0) }
    }

    func input(_ original: String, id: Int) -> String { inputs[id] ?? original }

    private static func hasWords(outsideSlotsIn text: String) -> Bool {
        slot.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                      withTemplate: "").contains(where: \.isLetter)
    }

    private func keys(in text: String) -> [String] {
        Self.slot.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text), text[range].hasPrefix(prefix) else { return nil }
            return String(text[range])
        }
    }

    // Bind each action to the slot in its own label. Quote styles can change
    // across languages, but "Select ... to continue" cannot supply the verb.
    static let quotedLabel = try! NSRegularExpression(
        pattern: #"“[^“”\n]*”|‘[^‘’\n]*’|「[^「」\n]*」|『[^『』\n]*』|《[^《》\n]*》|«[^«»\n]*»|„[^„“\n]*“|"[^"\n]*"|(?<!\p{L})'[^'\n]*'"#)
    private static let separators = try! NSRegularExpression(pattern: #"""
        (?ix)\#(connector)|[;；/]+|\b\#(modifiers)\b|\#(compactModifiers)|
        하고|그리고|및
        """#)
    private static let detailOnly = try! NSRegularExpression(pattern: #"""
        (?ix)^\h*(?:
            (?:in|with|via|on|by|through|using(?!\b.*\bto\h+\p{L}))\b.*|
            (?:as|to|from|the|a|this|file|document|attachment|folder|named|called|\h)+|
            (?:的?文件|的?文档|的?檔案|以继续|以繼續)
        )\h*$
        """#)

    private static func hasToolPrefix(_ part: Substring) -> Bool {
        tool.firstMatch(in: part.base, range: NSRange(part.startIndex..<part.endIndex, in: part.base)) != nil
    }

    private static func hasCommand(_ part: Substring, attached: Bool) -> Bool {
        let trimmed = part.drop(while: \.isWhitespace)
        guard let first = trimmed.first(where: \.isLetter),
              detailOnly.firstMatch(in: part.base, range: NSRange(part.startIndex..<part.endIndex, in: part.base)) == nil
        else { return false }
        if hasToolPrefix(trimmed) {
            let tokens = words(trimmed, language: .simplifiedChinese)
            guard let command = toolPredicate(tokens, in: trimmed, end: tokens.count, attached: attached) else { return false }
            return command == tokens.count - 1
        }
        if isHan(first) {
            let tokens = words(trimmed, language: .simplifiedChinese)
            if tokens.first?.tag == .preposition {
                return tokens.dropFirst().contains { $0.tag == .verb }
            }
            if trimmed.filter(\.isLetter).count == 1 { return tokens.first?.tag == .verb }
        }
        return true
    }

    private static func clauseBreaks(in body: Substring) -> [Range<String.Index>] {
        let cell = body.base
        let bounds = NSRange(body.startIndex..<body.endIndex, in: cell)
        var breaks = separators.matches(in: cell, range: bounds).compactMap { Range($0.range, in: cell) }
        func hiragana(_ c: Character) -> Bool {
            c.unicodeScalars.first.map { (0x3041...0x3096).contains($0.value) } ?? false
        }
        guard body.contains(where: hiragana) else { return breaks }

        // Japanese lexical classes are unavailable on some systems. Use
        // segmented inflections. A medial て/で must have a verb stem on
        // the left and a second content word, not a polite ending, on the right.
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.japanese)
        tokenizer.string = cell
        let tokens = tokenizer.tokens(for: body.startIndex..<body.endIndex)
        func content(_ c: Character) -> Bool { c.isLetter && !hiragana(c) }
        for (i, span) in tokens.enumerated() {
            let token = cell[span]
            if token == "と" {
                breaks.append(span)
            } else if i > 0, i + 1 < tokens.count, token == "て" || token == "で" {
                let stem = cell[tokens[i - 1]]
                guard stem.last.map(hiragana) == true,
                      stem.contains(where: content) || (stem == "し" && i >= 2 && cell[tokens[i - 2]].contains(where: content)),
                      tokens[(i + 1)...].prefix(while: { !cell[$0].contains(where: \.isPunctuation) })
                        .contains(where: { cell[$0].contains(where: content) }) else { continue }
                breaks.append(span)
            }
        }
        return breaks.sorted { $0.lowerBound < $1.lowerBound }
    }

    // Each clause contributes at most one operation. A slot is an object,
    // not a clause boundary: 将 F1 打开 has one operation, 下载 F1 后打开 two.
    // The same analysis supplies both the request and the reply checks.
    private struct Menu {
        var keys: [String] = []
        var gaps = [0]
        var requirements: [String: Int] = [:]

        init(_ body: Substring) {
            let cell = body.base
            var group: String?, pending = 0, start = body.startIndex
            let dividers = clauseBreaks(in: body)
            let end = body.endIndex..<body.endIndex
            for divider in dividers + [end] {
                guard divider.lowerBound >= start else { continue }
                let part = cell[start..<divider.lowerBound]
                start = divider.upperBound
                guard !part.isEmpty else { continue }
                let slots = slot.matches(in: cell, range: NSRange(part.startIndex..<part.endIndex, in: cell))
                    .compactMap { Range($0.range, in: cell) }
                let first = keys.count
                var cursor = part.startIndex, action: Int?
                for token in slots {
                    if action == nil, hasCommand(cell[cursor..<token.lowerBound], attached: true) { action = keys.count }
                    keys.append(String(cell[token]))
                    gaps.append(0)
                    cursor = token.upperBound
                }
                // Only a slot within this clause can disambiguate its tool.
                // A later slot cannot turn an isolated modifier into a verb.
                if action == nil, hasCommand(cell[cursor..<part.endIndex], attached: !slots.isEmpty) { action = keys.count }
                if let action { gaps[action] += 1; pending += 1 }
                // A list sharing one command takes one requirement. New
                // commands with their own object start a separate group.
                if first < keys.count, group == nil || (action != nil && group.flatMap({ requirements[$0] }) != nil) {
                    group = keys[first]
                }
                if let group, pending > 0 {
                    requirements[group, default: 0] += pending
                    pending = 0
                }
            }
        }
    }

    private static func menus(in cell: String) -> [Menu] {
        guard cell.contains("⟦") else { return [] }
        return quotedLabel.matches(in: cell, range: NSRange(cell.startIndex..., in: cell)).compactMap {
            guard let range = Range($0.range, in: cell), cell[range].contains("⟦") else { return nil }
            return Menu(cell[range].dropFirst().dropLast())
        }
    }

    private static func containsActions(_ expected: [String: Int], in cell: String) -> Bool {
        guard !expected.isEmpty else { return true }
        var missing = expected
        for menu in menus(in: cell) {
            let required = menu.keys.indices.filter { expected[menu.keys[$0]] != nil }
            guard let first = required.first else { continue }
            // Neighboring file groups may share a gap, never its credits.
            var before = menu.gaps[first]
            for (index, i) in required.enumerated() {
                guard let count = missing.removeValue(forKey: menu.keys[i]) else { return false }
                let next = index + 1 == required.count ? menu.keys.count : required[index + 1]
                let after = menu.gaps[next]
                let needed = max(0, count - before)
                guard needed <= after else { return false }
                before = after - needed
            }
        }
        return missing.isEmpty
    }

    /// Reject dropped, repeated and misplaced filenames. A translator can
    /// reorder the names inside one sentence, but never between columns.
    func restored(_ text: String, id: Int) -> String? {
        guard let slots = expected[id] else { return !isEmpty && text.contains(prefix) ? nil : text }
        let cells = text.components(separatedBy: "\t")
        guard cells.count == slots.count else { return nil }
        var result: [String] = []
        for (cell, slot) in zip(cells, slots) {
            guard keys(in: cell).sorted() == slot.keys.sorted(),
                  !slot.hasWords || Self.hasWords(outsideSlotsIn: cell),
                  Self.containsActions(slot.menuActions, in: cell) else { return nil }
            let value = expanded(cell)
            guard !value.contains(prefix) else { return nil }
            result.append(value)
        }
        return result.joined(separator: "\t")
    }

    /// Without tags, require the original filename order in addition to
    /// the same word and column checks as a numbered reply.
    func unpaired(_ text: String, row: Int? = nil) -> String? {
        guard !isEmpty else { return text }
        let ids = row.map { [$0] } ?? rowIDs
        var lines = text.components(separatedBy: "\n")
        let positions = lines.indices.filter { !lines[$0].allSatisfy(\.isWhitespace) }
        guard positions.count == ids.count else { return nil }
        for (index, id) in zip(positions, ids) {
            let line = lines[index]
            guard keys(in: line) == (expected[id] ?? []).flatMap(\.keys),
                  let value = restored(line, id: id) else { return nil }
            lines[index] = value
        }
        return lines.joined(separator: "\n")
    }

    /// Streaming deltas may end in the middle of a slot.
    func expanded(_ text: String) -> String {
        guard !isEmpty, text.contains("⟦") else { return text }
        var value = text
        if let start = value.lastIndex(of: "⟦"), !value[start...].contains("⟧"),
           prefix.hasPrefix(value[start...]) || value[start...].hasPrefix(prefix) {
            value.removeSubrange(start...)
        }
        for match in Self.slot.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
            guard let range = Range(match.range, in: value), let name = names[String(value[range])] else { continue }
            value.replaceSubrange(range, with: name)
        }
        return value
    }
}

enum TranslationFormatting {
    /// Keep punctuation, numbers and intentional single line breaks. Normalize only
    /// presentation whitespace; never use the shortened preview as the saved result.
    static func normalized(_ text: String) -> String {
        String(text.unicodeScalars.filter { !((0...31).contains($0.value) || (127...159).contains($0.value)) || [9, 10, 13, 133].contains($0.value) })
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{0085}", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n\n")
            .components(separatedBy: "\n")
            .map { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return trimmed.hasPrefix("[") && line.contains("\t") ? line.trimmingCharacters(in: .init(charactersIn: " ")) : trimmed
            }.joined(separator: "\n")
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.subtracting(CharacterSet(charactersIn: "\t")))
    }

    /// Professional output already has local block styling. Remove only a
    /// redundant whole-block Markdown wrapper that was absent from the source.
    /// Inline asterisks, hashtags, maths and source punctuation stay untouched.
    static func professionalText(_ output: String, source: String, kind: ReadingBlock.Kind?) -> String {
        if kind == .tableHeader || kind == .tableRow {
            let cells = output.components(separatedBy: "\t"), originals = source.components(separatedBy: "\t")
            return cells.enumerated().map { i, cell in
                professionalText(cell, source: originals.indices.contains(i) ? originals[i] : "", kind: nil)
            }.joined(separator: "\t")
        }
        var value = normalized(output)
        let original = normalized(source)
        if kind == .heading, !original.hasPrefix("#") {
            value = value.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
        }
        if !original.contains("**"), value.count > 4, value.hasPrefix("**"), value.hasSuffix("**"),
           !value.dropFirst(2).dropLast(2).contains("**") {
            value = String(value.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    static func preview(_ text: String, limit: Int = 180) -> (text: String, shortened: Bool) {
        let clean = normalized(text)
        // A bounded excerpt prevents a huge static system snippet. The full string
        // is still returned to Shortcuts and rendered without line limits in the app.
        let lines = clean.components(separatedBy: "\n")
        let candidate = lines.prefix(6).joined(separator: "\n")
        let excerpt = String(candidate.prefix(max(1, limit))).trimmingCharacters(in: .whitespacesAndNewlines)
        return (excerpt, excerpt != clean)
    }
}

import Foundation
#if canImport(SQLite3)
import SQLite3
#endif

/// The two bundled dictionaries: ECDICT's common English words with Chinese
/// glosses, and Japanese words from JMdict with Chinese glosses. They give the
/// basic meaning offline; examples and usage come from the AI model on request.
enum DictionaryLanguage: String, Codable, Sendable, CaseIterable {
    case english, japanese
    /// 2.2: a Chinese word looked up with AI 查词 (中文查英语、日语).
    case chinese
    var title: String {
        switch self { case .english: return "英汉"; case .japanese: return "日汉"; case .chinese: return "汉语" }
    }
}

struct DictionarySense: Codable, Equatable, Sendable {
    /// A part-of-speech label as shown: "n.", "vt.", "一段动词 · 他动词".
    var pos: String
    var text: String
    /// JMdict's English glosses, shown when a Japanese sense has no Chinese one.
    var english: [String] = []
}

struct DictionaryEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var language: DictionaryLanguage
    var headword: String
    /// IPA for English, kana for Japanese.
    var reading: String?
    var otherForms: [String] = []
    var senses: [DictionarySense]
    /// Exam lists for English (四级, 雅思…); 常用 for common Japanese words.
    var tags: [String] = []
    /// How the looked-up form relates to the headword: "went 是 go 的过去式".
    var note: String? = nil
    /// The Chinese glosses were written by an AI model from the English ones.
    var generatedGlosses = false
    /// For an entry the AI model wrote because the bundled dictionaries have
    /// no such word (AI 查词): the word's language, in English ("Japanese").
    var aiLanguage: String? = nil
    /// JMdict's part-of-speech codes for a Japanese entry ("v5k", "adj-i"), for 变形.
    var posCodes: [String]? = nil

    var isAIEntry: Bool { aiLanguage != nil }

    /// The first meaning on one line, for lists and the word book.
    var summary: String {
        guard let sense = senses.first else { return "" }
        let text = sense.text.isEmpty ? sense.english.joined(separator: "; ") : sense.text
        return sense.pos.hasPrefix("[") || sense.pos.isEmpty ? text : sense.pos + " " + text
    }

    /// Short first gloss without part-of-speech prefix, for clean list rows.
    var compactSummary: String {
        guard let sense = senses.first else { return "" }
        let raw = sense.text.isEmpty ? sense.english.joined(separator: "; ") : sense.text
        let first = raw.components(separatedBy: CharacterSet(charactersIn: ";；,，、"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return first ?? raw
    }

    /// Best matching gloss for a Chinese reverse lookup (e.g. searching 「预约」
    /// shows 「预约」 for reservation instead of the first gloss 「保留」).
    func summary(matching query: String?) -> String {
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, DictionaryStore.isHanOnly(trimmed) else { return compactSummary }
        var best: (score: Int, length: Int, text: String)?
        for sense in senses {
            let source = sense.text.isEmpty ? sense.english.joined(separator: "; ") : sense.text
            for piece in source.components(separatedBy: CharacterSet(charactersIn: ";；,，、/")) {
                let raw = piece.trimmingCharacters(in: .whitespaces)
                guard !raw.isEmpty else { continue }
                let plain = raw.replacingOccurrences(of: #"[（(][^）)]*[）)]"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                let score: Int
                if plain == trimmed { score = 0 }
                else if plain.hasPrefix(trimmed) { score = 1 }
                else if plain.contains(trimmed) || raw.contains(trimmed) { score = 2 }
                else { continue }
                let candidate = (score: score, length: raw.count, text: raw)
                if let current = best {
                    if candidate.score < current.score || (candidate.score == current.score && candidate.length < current.length) {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
            }
        }
        return best?.text ?? compactSummary
    }
}

/// Read-only access to the bundled SQLite files. One connection per file,
/// opened in serialized mode, so it can be used from any thread.
/// The search field's results: entries for the text itself, then for
/// Chinese the words whose meaning it is.
struct DictionarySearchResults: Equatable, Sendable {
    var direct: [DictionaryEntry] = []
    var english: [DictionaryEntry] = []
    var japanese: [DictionaryEntry] = []
    var isEmpty: Bool { direct.isEmpty && english.isEmpty && japanese.isEmpty }
    var count: Int { direct.count + english.count + japanese.count }

    /// True when the query matches an entry's headword, reading, alternate form,
    /// inflected form (`note`), or (for Chinese reverse lookup) an exact Chinese gloss.
    func hasExactMatch(for query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return false }
        let lower = term.lowercased()
        let directMatch = direct.contains { entry in
            entry.headword.lowercased() == lower
                || (entry.language == .japanese && entry.reading == term)
                || entry.otherForms.contains { $0.lowercased() == lower }
                || entry.note != nil
        }
        if directMatch { return true }
        if DictionaryStore.isHanOnly(term) {
            return (english + japanese).contains { entry in
                DictionaryStore.meaningScore(term, in: entry.senses.map(\.text)) == 0
            }
        }
        return false
    }

    /// True when "用 AI 查" should be hoisted to the first row below the line:
    /// no exact/inflected match AND at most 2 total results (avoids jumping while typing prefixes like "reserv").
    func shouldHoistAILookup(for query: String) -> Bool {
        !hasExactMatch(for: query) && count <= 2
    }
}

final class DictionaryStore: @unchecked Sendable {
    private var english: OpaquePointer?
    private var japanese: OpaquePointer?

    /// `directory` holds `en-zh.sqlite` and `ja-zh.sqlite`; a missing file
    /// leaves that language out.
    init(directory: URL?) {
        guard let directory else { return }
        english = Self.open(directory.appendingPathComponent("en-zh.sqlite"))
        japanese = Self.open(directory.appendingPathComponent("ja-zh.sqlite"))
    }

    init(english: URL?, japanese: URL?) {
        self.english = english.flatMap(Self.open)
        self.japanese = japanese.flatMap(Self.open)
    }

    deinit {
        if let english { sqlite3_close_v2(english) }
        if let japanese { sqlite3_close_v2(japanese) }
    }

    var languages: [DictionaryLanguage] {
        (english == nil ? [] : [.english]) + (japanese == nil ? [] : [.japanese])
    }

    private static func open(_ url: URL) -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let handle { sqlite3_close_v2(handle) }
            return nil
        }
        return handle
    }

    // MARK: Looking up one word

    /// Entries for a word as it appears in text: an inflected English form
    /// goes to its base word, a conjugated Japanese verb to its dictionary form.
    func lookup(_ word: String) -> [DictionaryEntry] {
        let clean = word.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !clean.isEmpty else { return [] }
        if Self.isJapaneseOrKanji(clean) { return lookupJapanese(clean) }
        if clean.unicodeScalars.contains(where: { $0.properties.isAlphabetic && $0.value < 0x250 }) { return lookupEnglish(clean) }
        return []
    }

    /// The word under a tap: the longest Japanese word that starts at
    /// `offset` (in characters), or the English word around it.
    func lookup(in text: String, at offset: Int) -> (range: Range<Int>, entries: [DictionaryEntry])? {
        let characters = Array(text)
        guard characters.indices.contains(offset) else { return nil }
        if Self.isJapaneseOrKanji(String(characters[offset])) {
            let longest = characters[offset...].prefix(12).prefix { Self.isJapaneseOrKanji(String($0)) }.count
            for length in stride(from: longest, through: 1, by: -1) {
                let piece = String(characters[offset..<(offset + length)])
                let found = lookupJapanese(piece)
                if !found.isEmpty { return (offset..<(offset + length), found) }
            }
            return nil
        }
        func isLetter(_ character: Character) -> Bool { character.isLetter && !Self.isJapaneseOrKanji(String(character)) || character == "'" || character == "’" || character == "-" }
        guard isLetter(characters[offset]) else { return nil }
        var start = offset, end = offset + 1
        while start > 0, isLetter(characters[start - 1]) { start -= 1 }
        while end < characters.count, isLetter(characters[end]) { end += 1 }
        let word = String(characters[start..<end]).trimmingCharacters(in: CharacterSet(charactersIn: "'’-"))
        let found = lookupEnglish(word)
        return found.isEmpty ? nil : (start..<end, found)
    }

    /// Words that start with `prefix`, most common first, for the search field.
    func search(_ prefix: String, limit: Int = 30) -> [DictionaryEntry] {
        let clean = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }
        if Self.isJapaneseOrKanji(clean) {
            guard let japanese else { return [] }
            let ids = Self.ints(japanese, "SELECT entry FROM keys WHERE key >= ?1 AND key < ?1 || '\u{10FFFF}' GROUP BY entry ORDER BY MIN(rank), MIN(length(key)) LIMIT ?2",
                                [clean, limit])
            let exact = lookupJapanese(clean)
            return unique(exact + ids.compactMap(japaneseEntry))
        }
        guard let english else { return [] }
        let key = clean.lowercased()
        let ids = Self.ints(english, "SELECT id FROM entries WHERE key >= ?1 AND key < ?1 || '\u{10FFFF}' ORDER BY (key = ?1) DESC, rank LIMIT ?2", [key, limit])
        return unique(lookupEnglish(clean) + ids.compactMap { englishEntry($0, note: nil) })
    }

    private func unique(_ entries: [DictionaryEntry]) -> [DictionaryEntry] {
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }
    }

    // MARK: English

    private static let formNames = ["past": "过去式", "participle": "过去分词", "ing": "现在分词", "third": "第三人称单数",
                                    "comparative": "比较级", "superlative": "最高级", "plural": "复数", "possessive": "所有格"]

    func lookupEnglish(_ word: String) -> [DictionaryEntry] {
        guard let english else { return [] }
        let key = word.lowercased().replacingOccurrences(of: "’", with: "'")
        var found: [DictionaryEntry] = []
        // The base word of an inflected form comes first, then the form's own
        // entry when it has meanings of its own (left, better).
        let forms = Self.rows(english, "SELECT entry, kind FROM forms WHERE form = ?1", [key])
        for row in forms {
            guard let id = row[0] as? Int, let kind = row[1] as? String, var entry = englishEntry(id, note: nil) else { continue }
            entry.note = "\(word) 是 \(entry.headword) 的\(Self.formNames[kind] ?? "变形")"
            found.append(entry)
        }
        for id in Self.ints(english, "SELECT id FROM entries WHERE key = ?1 ORDER BY rank LIMIT 3", [key]) {
            if let entry = englishEntry(id, note: nil), !Self.isOnlyAForm(entry) || found.isEmpty { found.append(entry) }
        }
        if found.isEmpty {
            for (base, kind) in EnglishLemma.candidates(key) {
                for id in Self.ints(english, "SELECT id FROM entries WHERE key = ?1 ORDER BY rank LIMIT 1", [base]) {
                    if var entry = englishEntry(id, note: nil) {
                        entry.note = "\(word) 是 \(entry.headword) 的\(Self.formNames[kind] ?? "变形")"
                        found.append(entry)
                    }
                }
                if !found.isEmpty { break }
            }
        }
        return unique(found)
    }

    /// An entry whose every meaning is "go的过去式" adds nothing to its base word.
    private static func isOnlyAForm(_ entry: DictionaryEntry) -> Bool {
        entry.senses.allSatisfy { $0.text.contains("的过去式") || $0.text.contains("的复数") || $0.text.contains("的现在分词")
            || $0.text.contains("的第三人称") || $0.text.contains("的过去分词") }
    }

    private func englishEntry(_ id: Int, note: String?) -> DictionaryEntry? {
        guard let english, let row = Self.rows(english, "SELECT word, phonetic, senses, tags FROM entries WHERE id = ?1", [id]).first,
              let word = row[0] as? String, let senses = row[2] as? String else { return nil }
        let phonetic = (row[1] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let tags = ((row[3] as? String) ?? "").split(separator: " ").map(String.init)
        return DictionaryEntry(id: "en:\(id)", language: .english, headword: word, reading: phonetic,
                               senses: senses.components(separatedBy: "\n").map(Self.englishSense), tags: tags, note: note)
    }

    /// "n. 苹果, 家伙" → n. / 苹果；家伙. Domain lines ("[医] 苹果") keep their bracket as the label.
    static func englishSense(_ line: String) -> DictionarySense {
        var pos = "", text = line.trimmingCharacters(in: .whitespaces)
        if let match = text.range(of: #"^(?:[a-z]{1,6}\.(?:\s*&\s*[a-z]{1,6}\.)?|\[[^\]]{1,6}\])\s*"#, options: .regularExpression) {
            pos = text[match].trimmingCharacters(in: .whitespaces)
            text = String(text[match.upperBound...])
        }
        if pos == "a." { pos = "adj." }
        text = text.replacingOccurrences(of: #",\s*(?=[^\s(（])"#, with: "；", options: .regularExpression)
        return DictionarySense(pos: pos, text: text)
    }

    // MARK: Japanese

    func lookupJapanese(_ word: String) -> [DictionaryEntry] {
        guard let japanese else { return [] }
        var found: [DictionaryEntry] = []
        for candidate in JapaneseDeinflection.candidates(word) {
            let ids = Self.ints(japanese, "SELECT entry FROM keys WHERE key = ?1 ORDER BY rank LIMIT 6", [candidate.term])
            for id in ids {
                guard var entry = japaneseEntry(id), candidate.kind.accepts(posCodes(of: id)) else { continue }
                if candidate.term != word, !candidate.reasons.isEmpty {
                    // 勉強しました is a form of 勉強する, which the dictionary lists as 勉強.
                    let base = candidate.kind == .suru ? candidate.term + "する" : candidate.term
                    entry.note = "\(word) 是 \(base) 的\(candidate.reasons.joined(separator: "、"))"
                }
                found.append(entry)
            }
            // The plainest reading wins: 食べた is 食べる, not some other word.
            if !found.isEmpty { break }
        }
        return unique(found)
    }

    private func posCodes(of id: Int) -> [String] {
        guard let japanese, let json = Self.rows(japanese, "SELECT senses FROM entries WHERE id = ?1", [id]).first?[0] as? String,
              let senses = try? JSONDecoder().decode([JapaneseSenseRow].self, from: Data(json.utf8)) else { return [] }
        return senses.flatMap(\.p)
    }

    private struct JapaneseSenseRow: Decodable { var p: [String]; var z: String; var e: [String] }

    private func japaneseEntry(_ id: Int) -> DictionaryEntry? {
        guard let japanese, let row = Self.rows(japanese, "SELECT kanji, readings, senses, common FROM entries WHERE id = ?1", [id]).first,
              let kanji = row[0] as? String, let readings = row[1] as? String, let json = row[2] as? String,
              let senses = try? JSONDecoder().decode([JapaneseSenseRow].self, from: Data(json.utf8)) else { return nil }
        let kanjiForms = kanji.split(separator: "\t").map(String.init)
        let readingForms = readings.split(separator: "\t").map(String.init)
        let headword = kanjiForms.first ?? readingForms.first ?? ""
        let reading = kanjiForms.isEmpty ? nil : readingForms.first
        let others = Array(kanjiForms.dropFirst()) + (kanjiForms.isEmpty ? Array(readingForms.dropFirst()) : Array(readingForms.dropFirst()))
        var previous: [String] = []
        let mapped = senses.map { sense -> DictionarySense in
            let codes = sense.p.isEmpty ? previous : sense.p
            previous = codes
            return DictionarySense(pos: JapanesePartOfSpeech.label(codes), text: sense.z, english: sense.e)
        }
        var codes: [String] = []
        for code in senses.flatMap(\.p) where !codes.contains(code) { codes.append(code) }
        return DictionaryEntry(id: "ja:\(id)", language: .japanese, headword: headword, reading: reading, otherForms: others,
                               senses: mapped, tags: (row[3] as? Int) == 1 ? ["常用"] : [], generatedGlosses: true, posCodes: codes)
    }

    // MARK: 变形 and 中文查词 (2.2)

    /// The inflected forms ECDICT records for an English entry.
    func englishForms(of entry: DictionaryEntry) -> [(form: String, kind: String)] {
        guard let english, entry.language == .english, entry.id.hasPrefix("en:"), let id = Int(entry.id.dropFirst(3)) else { return [] }
        return Self.rows(english, "SELECT form, kind FROM forms WHERE entry = ?1", [id]).compactMap { row in
            guard let form = row[0] as? String, let kind = row[1] as? String else { return nil }
            return (form, kind)
        }
    }

    /// Chinese typed into the search field: English and Japanese words whose
    /// Chinese meaning is that word. A meaning that is exactly the word comes
    /// first (苹果 → apple, 林檎), then one that starts with it, then the rest;
    /// common words before rare ones.
    func reverse(_ chinese: String, limit: Int = 8) -> (english: [DictionaryEntry], japanese: [DictionaryEntry]) {
        let query = chinese.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 12, Self.isHanOnly(query) else { return ([], []) }
        var englishFound: [(score: Int, order: Int, id: Int)] = []
        if let english {
            for row in Self.rows(english, "SELECT id, senses, rank FROM entries WHERE senses LIKE '%' || ?1 || '%' ORDER BY rank LIMIT 300", [query]) {
                guard let id = row[0] as? Int, let senses = row[1] as? String, let rank = row[2] as? Int,
                      let score = Self.meaningScore(query, in: senses.components(separatedBy: "\n").map { Self.englishSense($0).text }) else { continue }
                englishFound.append((score, rank, id))
            }
        }
        var japaneseFound: [(score: Int, order: Int, id: Int)] = []
        if let japanese {
            for row in Self.rows(japanese, "SELECT id, senses, common FROM entries WHERE senses LIKE '%' || ?1 || '%' ORDER BY common DESC, id LIMIT 400", [query]) {
                guard let id = row[0] as? Int, let json = row[1] as? String,
                      let senses = try? JSONDecoder().decode([JapaneseSenseRow].self, from: Data(json.utf8)),
                      let score = Self.meaningScore(query, in: senses.map(\.z)) else { continue }
                // Common words first; within them JMdict's order.
                japaneseFound.append((score, ((row[2] as? Int) == 1 ? 0 : 1_000_000) + id / 10, id))
            }
        }
        func best(_ list: [(score: Int, order: Int, id: Int)]) -> [Int] {
            Array(list.sorted { $0.score != $1.score ? $0.score < $1.score : $0.order < $1.order }.prefix(max(0, limit)).map(\.id))
        }
        return (best(englishFound).compactMap { englishEntry($0, note: nil) }, best(japaneseFound).compactMap(japaneseEntry))
    }

    /// What the search field shows (2.2): the word as typed, its dictionary
    /// form and words that start with it; for Chinese characters also the
    /// English and Japanese words that mean it.
    func searchAll(_ query: String) -> DictionarySearchResults {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return DictionarySearchResults() }
        var direct = lookup(term)
        for entry in search(term, limit: 40) where !direct.contains(where: { $0.id == entry.id }) { direct.append(entry) }
        guard Self.isHanOnly(term) else { return DictionarySearchResults(direct: direct) }
        let meaning = reverse(term)
        // A Japanese word written the same way is already in the first part.
        let japanese = meaning.japanese.filter { entry in !direct.contains { $0.id == entry.id } }
        return DictionarySearchResults(direct: direct, english: meaning.english, japanese: japanese)
    }

    /// 0 when one of the meanings is the query itself, 1 when one starts with
    /// it, 2 when it only appears inside; nil when no meaning has it.
    static func meaningScore(_ query: String, in meanings: [String]) -> Int? {
        var best: Int?
        for meaning in meanings {
            // "苹果, 家伙" and "（植物）苹果；苹果树": the items, without notes in brackets.
            let plain = meaning.replacingOccurrences(of: #"[（(][^）)]*[）)]"#, with: "", options: .regularExpression)
            for item in plain.components(separatedBy: CharacterSet(charactersIn: ",，;；、/")) {
                let value = item.trimmingCharacters(in: .whitespaces)
                guard value.contains(query) else { continue }
                let score = value == query ? 0 : (value.hasPrefix(query) ? 1 : 2)
                best = min(best ?? score, score)
            }
        }
        return best
    }

    // MARK: Scripts

    /// Kana or kanji anywhere: a Japanese lookup. Chinese typed into the
    /// search field finds Japanese words written with the same characters.
    /// Chinese characters only, no kana: Chinese, or a Japanese word written in kanji.
    static func isHanOnly(_ text: String) -> Bool {
        var han = false
        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value) { han = true; continue }
            if CharacterSet.whitespaces.contains(scalar) { continue }
            return false
        }
        return han
    }

    static func isJapaneseOrKanji(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3041...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value)
            || (0x3400...0x4DBF).contains($0.value) || $0.value == 0x3005 }
    }

    // MARK: SQLite

    private static func rows(_ db: OpaquePointer, _ sql: String, _ arguments: [Any]) -> [[Any?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, argument) in arguments.enumerated() {
            if let value = argument as? Int { sqlite3_bind_int64(statement, Int32(index + 1), Int64(value)) }
            else if let value = argument as? String { sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) }
        }
        var result: [[Any?]] = []
        while !Task.isCancelled && sqlite3_step(statement) == SQLITE_ROW {
            var row: [Any?] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row.append(Int(sqlite3_column_int64(statement, column)))
                case SQLITE_TEXT: row.append(sqlite3_column_text(statement, column).map { String(cString: $0) })
                default: row.append(nil)
                }
            }
            result.append(row)
        }
        return result
    }

    private static func ints(_ db: OpaquePointer, _ sql: String, _ arguments: [Any]) -> [Int] {
        rows(db, sql, arguments).compactMap { $0.first as? Int }
    }
}

/// English inflections the word list does not record: regular plurals,
/// tenses and comparisons. Each candidate is checked against the dictionary.
enum EnglishLemma {
    static func candidates(_ word: String) -> [(String, String)] {
        var list: [(String, String)] = []
        func add(_ base: String, _ kind: String) { if base.count >= 2, !list.contains(where: { $0.0 == base }) { list.append((base, kind)) } }
        let w = word.lowercased().replacingOccurrences(of: "’", with: "'")
        if w.hasSuffix("'s") { add(String(w.dropLast(2)), "possessive"); return list }
        if w.hasSuffix("ies") { add(String(w.dropLast(3)) + "y", "plural") }
        if w.hasSuffix("es") { add(String(w.dropLast(2)), "possessive"); return list }
        if w.hasSuffix("s"), !w.hasSuffix("ss") { add(String(w.dropLast()), "plural") }
        if w.hasSuffix("ied") { add(String(w.dropLast(3)) + "y", "past") }
        if w.hasSuffix("ed") {
            let stem = String(w.dropLast(2))
            add(stem, "past"); add(stem + "e", "past")
            if let last = stem.last, stem.dropLast().last == last { add(String(stem.dropLast()), "past") }
        }
        if w.hasSuffix("ing") {
            let stem = String(w.dropLast(3))
            add(stem, "ing"); add(stem + "e", "ing")
            if let last = stem.last, stem.dropLast().last == last { add(String(stem.dropLast()), "ing") }
            if stem.hasSuffix("y") { add(String(stem.dropLast()) + "ie", "ing") }
        }
        if w.hasSuffix("ier") { add(String(w.dropLast(3)) + "y", "comparative") }
        if w.hasSuffix("er") { add(String(w.dropLast(2)), "comparative"); add(String(w.dropLast()), "comparative") }
        if w.hasSuffix("iest") { add(String(w.dropLast(4)) + "y", "superlative") }
        if w.hasSuffix("est") { add(String(w.dropLast(3)), "superlative"); add(String(w.dropLast(2)), "superlative") }
        return list
    }
}

/// JMdict's part-of-speech codes in the words a Chinese learner knows.
enum JapanesePartOfSpeech {
    static func label(_ codes: [String]) -> String {
        var names: [String] = []
        for code in codes {
            let name: String?
            switch code {
            case "n", "n-pref", "n-suf", "n-t", "n-adv": name = "名词"
            case "v1", "v1-s": name = "一段动词"
            case "vk": name = "カ变动词"
            case "vs", "vs-i", "vs-s", "vs-c": name = "する动词"
            case "vz": name = "サ变动词"
            case "vi": name = "自动词"
            case "vt": name = "他动词"
            case "adj-i", "adj-ix": name = "い形容词"
            case "adj-na": name = "な形容词"
            case "adj-no": name = "の形容词"
            case "adj-pn": name = "连体词"
            case "adj-t", "adj-f": name = "形容词"
            case "adv", "adv-to": name = "副词"
            case "prt": name = "助词"
            case "conj": name = "接续词"
            case "int": name = "感叹词"
            case "exp": name = "惯用语"
            case "pn": name = "代词"
            case "pref": name = "前缀"
            case "suf": name = "后缀"
            case "ctr": name = "量词"
            case "aux", "aux-v": name = "助动词"
            case "aux-adj": name = "补助形容词"
            case "num": name = "数词"
            case "cop": name = "系动词"
            default: name = code.hasPrefix("v5") ? "五段动词" : (code.hasPrefix("v2") || code.hasPrefix("v4") ? "古语动词" : nil)
            }
            if let name, !names.contains(name) { names.append(name) }
        }
        return names.prefix(3).joined(separator: " · ")
    }
}

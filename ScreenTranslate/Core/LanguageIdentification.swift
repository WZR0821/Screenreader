import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Names the language a text is written in when 原文语言 is 自动识别, so that
/// a language 读屏 does not translate, or one that is switched off, is said so
/// instead of being sent off.
///
/// Like `LanguageGuess` it answers only when the evidence is clear: short
/// text, mixed languages and unknown scripts give nil, and the translation
/// then goes ahead as selected. Stopping a translation the user wanted is
/// worse than translating a little too much.
enum LanguageIdentification {
    enum Result: Equatable, Sendable {
        case supported(TargetLanguage)
        /// A language 读屏 does not translate, by its ISO code (it, th, ar…).
        case unsupported(String)

        var name: String {
            switch self {
            case .supported(let language): return language.title
            case .unsupported(let code): return LanguageIdentification.name(of: code)
            }
        }
    }

    private enum Script: CaseIterable { case cjk, hangul, latin, cyrillic, greek, thai, arabic, hebrew, devanagari }

    private struct Counts {
        var letters = [Script: Int]()
        var kanaOrHan = 0
        /// Each CJK character or Hangul syllable carries about as much as a short word.
        func weight(_ script: Script) -> Int {
            let value = letters[script, default: 0]
            return script == .cjk || script == .hangul ? value * 3 : value
        }
        var total: Int { Script.allCases.reduce(0) { $0 + weight($1) } }
        mutating func add(_ other: Counts) {
            for (script, value) in other.letters { letters[script, default: 0] += value }
        }
    }

    /// The language of `text`, or nil when it is not clear.
    static func identify(_ text: String, origin: LanguageGuess.Origin) -> Result? {
        classify(text, origin: origin)?.result
    }

    /// The language and the script it was told by. Scripts name their
    /// language outright; within Latin and Cyrillic it is a statistical
    /// guess, and a guess must never stop a translation (2.3.1).
    private static func classify(_ text: String, origin: LanguageGuess.Origin) -> (result: Result, script: Script)? {
        let sample = String(text.unicodeScalars.prefix(4_000))
        // A screenshot mixes what the reader wants with the phone's own short
        // labels: once there are longer lines, only those count.
        var all = Counts(), long = Counts()
        var longText: [String] = [], allText: [String] = []
        for line in sample.components(separatedBy: .newlines) {
            let counts = count(line)
            all.add(counts); allText.append(line)
            if counts.total > 16 { long.add(counts); longText.append(line) }
        }
        let useLong = origin == .external && long.total > 0
        let counts = useLong ? long : all
        let body = (useLong ? longText : allText).joined(separator: "\n")
        let total = counts.total
        guard total >= 12, let script = Script.allCases.max(by: { counts.weight($0) < counts.weight($1) }),
              Double(counts.weight(script)) >= Double(total) * 0.75 else { return nil }
        let result: Result?
        switch script {
        case .hangul: result = .supported(.korean)
        case .cjk: result = LanguageGuess.cjkLanguage(body).map { .supported($0) }
        case .latin: result = latinLanguage(body, letters: counts.letters[.latin, default: 0])
        case .cyrillic: result = cyrillicLanguage(body)
        case .greek: result = .unsupported("el")
        case .thai: result = .unsupported("th")
        case .arabic: result = .unsupported("ar")
        case .hebrew: result = .unsupported("he")
        case .devanagari: result = .unsupported("hi")
        }
        return result.map { ($0, script) }
    }

    /// Stops a translation whose text is clearly in a language 读屏 cannot
    /// read: a script it does not read (Thai, Arabic…), or one whose language
    /// is switched off under 设置 › 语言 (Korean, Cyrillic without Russian).
    /// Unclear text passes. Simplified and traditional Chinese stand in for
    /// each other: either one lets Chinese text through.
    ///
    /// Which Latin or Cyrillic language a text is in is only a guess, and it
    /// can be wrong: an English page once read as Dutch and could not be
    /// translated at all (2.3.1). Such a guess no longer stops anything. The
    /// text is translated as usual and the returned note says what was
    /// guessed; nil when there is nothing to say.
    @discardableResult
    static func check(_ text: String, origin: LanguageGuess.Origin, enabled: [TargetLanguage]) throws -> String? {
        guard let (result, script) = classify(text, origin: origin) else { return nil }
        // 读屏 reads Cyrillic once Russian is on, whichever Cyrillic language
        // it guesses (a Russian page has been guessed Kazakh): turning
        // Russian on is the way forward.
        if script == .cyrillic && !enabled.contains(.russian) { throw TranslationError.languageNotEnabled(.russian) }
        // Latin letters are read with every setting.
        let readable = script == .latin || script == .cyrillic
        switch result {
        case .supported(let language):
            if covers(language, enabled: enabled) { return nil }
            if readable { return "原文像是\(language.title)，这种语言还没有开启，已照常翻译。在“设置 › 语言”开启后识字更准。" }
            throw TranslationError.languageNotEnabled(language)
        case .unsupported:
            if readable { return "原文像是\(result.name)，读屏没有专门适配这种语言，已照常翻译，译文仅供参考。" }
            throw TranslationError.unsupportedLanguage(result.name)
        }
    }

    /// Joins notes that may each be absent; nil when none is left.
    static func joined(_ notes: String?...) -> String? {
        let parts = notes.compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// The source language 快速 hands to the system translation. Apple asks
    /// the reader to pick a language when it cannot tell, which interrupts
    /// typing; a best guess avoids that for short text too. Nil leaves it to
    /// Apple.
    static func quickSource(_ text: String, enabled: [TargetLanguage],
                            origin: LanguageGuess.Origin = .keyboard) -> TargetLanguage? {
        if case .supported(let language)? = identify(text, origin: origin) { return language }
        var kana = 0, hangul = 0, han = 0, cyrillic = 0, ascii = 0, latin = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3041...0x30FF, 0xFF66...0xFF9F: kana += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF: han += 1
            case 0x0400...0x04FF: cyrillic += 1
            case 0x41...0x5A, 0x61...0x7A: ascii += 1; latin += 1
            case 0xC0...0x24F: latin += 1
            default: break
            }
        }
        if kana >= 2 || (kana == 1 && han == 0 && latin == 0 && hangul == 0) { return .japanese }
        if hangul > 0 { return .korean }
        if han > 0 {
            if let language = LanguageGuess.cjkLanguage(text) { return language }
            // Shared kanji on an external page need an explicit choice, not a false same-language result.
            if origin == .external { return nil }
            return enabled.contains(.traditionalChinese) && !enabled.contains(.simplifiedChinese) ? .traditionalChinese : .simplifiedChinese
        }
        if cyrillic > 0 { return .russian }
        guard latin > 0 else { return nil }
        #if canImport(NaturalLanguage)
        let candidates = enabled.filter { [.english, .french, .german, .spanish].contains($0) }
        if latin > ascii, candidates.count > 1 {
            // Accented letters: let the recognizer choose among the Latin languages that are on.
            let recognizer = NLLanguageRecognizer()
            recognizer.languageConstraints = candidates.map { NLLanguage($0.languageCode) }
            recognizer.processString(text)
            if let code = recognizer.dominantLanguage?.rawValue, let found = candidates.first(where: { $0.languageCode == code }) { return found }
        }
        #endif
        return enabled.contains(.english) ? .english : nil
    }

    static func covers(_ language: TargetLanguage, enabled: [TargetLanguage]) -> Bool {
        enabled.contains(language) || (language.isChinese && enabled.contains(where: \.isChinese))
    }

    /// Whether a second look, reading with every language, could name what
    /// the first reading missed: some languages are off, and the screenshot
    /// was hard to read or gave almost nothing.
    static func shouldProbe(_ text: String, lowConfidence: Bool, enabled: [TargetLanguage]) -> Bool {
        guard enabled.count < TargetLanguage.allCases.count else { return false }
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        return lowConfidence || letters < 12
    }

    /// The language's Chinese name: 意大利语, 泰语….
    static func name(of code: String) -> String {
        let locale = Locale(identifier: "zh-Hans")
        guard var name = locale.localizedString(forLanguageCode: code), !name.isEmpty else { return code }
        // The system says 意大利文; the rest of the app says 英语, 日语.
        if name.hasSuffix("文"), name != "中文" { name = String(name.dropLast()) + "语" }
        return name
    }

    private static func count(_ line: String) -> Counts {
        var counts = Counts()
        for scalar in line.unicodeScalars {
            let value = scalar.value
            let script: Script?
            switch value {
            case 0x3041...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x323AF:
                script = .cjk
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: script = .hangul
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF: script = value == 0xD7 || value == 0xF7 ? nil : .latin
            case 0x0400...0x04FF: script = .cyrillic
            case 0x0370...0x03FF: script = .greek
            case 0x0E00...0x0E7F: script = .thai
            case 0x0600...0x06FF, 0x0750...0x077F: script = .arabic
            case 0x0590...0x05FF: script = .hebrew
            case 0x0900...0x097F: script = .devanagari
            default: script = nil
            }
            if let script { counts.letters[script, default: 0] += 1 }
        }
        return counts
    }

    private static let latinLanguages: [String: TargetLanguage] = ["en": .english, "fr": .french, "de": .german, "es": .spanish]

    /// The lines vote, each by its own reading and weighted by its letters.
    /// One recognizer over the whole text judges it almost entirely by its
    /// first lines, and on a screen those are tab titles, menus and labels
    /// cut short: four browser tabs read "Privacy en" made a page of English
    /// Dutch (nl 0.97). Links, addresses and codes vote for nothing, and a
    /// line the recognizer is unsure of (a name, "Install") does not vote:
    /// English full of place names is still read as only 0.6 English.
    private static func latinLanguage(_ text: String, letters: Int) -> Result? {
        #if canImport(NaturalLanguage)
        // Product names, IDs and short labels say little about a language.
        guard letters >= 15 else { return nil }
        var votes = [String: Double](), counted = 0, words: [String] = []
        let recognizer = NLLanguageRecognizer()
        // Enough lines to outvote a page's chrome; reading every line of a long page only costs time.
        for line in text.components(separatedBy: .newlines) where counted < 1_200 {
            let lineWords = latinWords(line)
            let weight = lineWords.reduce(0) { $0 + $1.count }
            guard weight >= 4 else { continue }
            words += lineWords
            recognizer.reset()
            recognizer.processString(lineWords.joined(separator: " "))
            guard let top = recognizer.languageHypotheses(withMaximum: 1).first, top.value >= 0.5 else { continue }
            votes[top.key.rawValue, default: 0] += Double(weight)
            counted += weight
        }
        guard counted >= 15, let best = votes.max(by: { $0.value < $1.value }) else { return nil }
        let share = best.value / Double(counted)
        if let language = latinLanguages[best.key] { return share >= 0.7 ? .supported(language) : nil }
        // Naming a language 读屏 has no setting for needs more evidence, and
        // never for text that reads as English.
        guard counted >= 30, share >= 0.8, !readsAsEnglish(words) else { return nil }
        return .unsupported(best.key)
        #else
        return nil
        #endif
    }

    /// The words of a line in Latin letters, without links, addresses,
    /// handles, codes and numbers.
    static func latinWords(_ line: String) -> [String] {
        line.split(whereSeparator: \.isWhitespace).compactMap { token -> String? in
            let raw = String(token)
            if raw.contains("://") || raw.contains("@") || raw.hasPrefix("#") || raw.contains("_") || raw.contains("::")
                || raw.contains("/") || raw.contains(where: \.isNumber) { return nil }
            let word = raw.trimmingCharacters(in: CharacterSet.letters.inverted)
            // A dot inside a word: a domain or a file name.
            guard !word.isEmpty, !word.contains("."),
                  word.unicodeScalars.allSatisfy({ isLatinLetter($0) || $0 == "'" || $0 == "’" || $0 == "-" }) else { return nil }
            return word
        }
    }

    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x24F, 0x1E00...0x1EFF: return true
        default: return false
        }
    }

    /// Words other Latin-script languages do not use, common in any English
    /// text. "is", "of", "to", "was", "have" and "for" are left out: Dutch,
    /// Polish and the Scandinavian languages use them too.
    private static let englishWords: Set<String> = ["the", "and", "you", "your", "this", "that", "with", "from", "are",
        "not", "what", "when", "which", "there", "their", "they", "about", "been", "were", "our", "would", "should",
        "could", "these", "those", "into", "will", "can", "more", "has", "it's", "don't", "can't", "i'm", "you're"]

    static func readsAsEnglish(_ words: [String]) -> Bool {
        guard !words.isEmpty else { return false }
        let hits = words.filter { englishWords.contains($0.lowercased().replacingOccurrences(of: "’", with: "'")) }.count
        return hits >= 3 && Double(hits) >= Double(words.count) * 0.08
    }

    private static func cyrillicLanguage(_ text: String) -> Result? {
        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.russian, .ukrainian, .bulgarian, .kazakh, .mongolian,
                                          NLLanguage("sr"), NLLanguage("be"), NLLanguage("mk")]
        recognizer.processString(String(text.prefix(800)))
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first else { return .supported(.russian) }
        if best.key == .russian { return .supported(.russian) }
        // Unsure between the Cyrillic languages: Russian is by far the most common.
        return best.value >= 0.8 ? .unsupported(best.key.rawValue) : .supported(.russian)
        #else
        return .supported(.russian)
        #endif
    }
}

/// Which AI layout a request uses when the setting is 自动.
enum AILayoutChooser {
    /// 精细 for what has structure worth keeping: tables, prices, fields,
    /// several paragraphs. Chats, labels and short text go 简洁.
    static func mode(for preference: AILayoutPreference, text: String, blocks: [ReadingBlock]?) -> TranslationMode {
        switch preference {
        case .detailed: return .professional
        case .concise: return .quick
        case .automatic: return isStructured(text: text, blocks: blocks) ? .professional : .quick
        }
    }

    static func isStructured(text: String, blocks: [ReadingBlock]?) -> Bool {
        let prices = priceCount(text)
        if let blocks, !blocks.isEmpty {
            if blocks.contains(where: { $0.tableCells != nil }) { return true }
            if let page = blocks.first?.place?.page, [.table, .fields, .receipt, .schedule, .menu].contains(page) { return true }
            if blocks.filter({ $0.kind == .field || $0.fieldParts != nil }).count >= 2 { return true }
            if prices >= 2 { return true }
            let paragraphs = blocks.filter { $0.text.count >= 80 }.count
            let lists = blocks.filter { $0.kind == .listItem }.count
            return paragraphs >= 2 || lists >= 3
        }
        let rows = text.components(separatedBy: .newlines)
        if rows.contains(where: { $0.contains("\t") }) || prices >= 2 { return true }
        let paragraphs = text.components(separatedBy: "\n\n").filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).count >= 40 }.count
        let lists = rows.filter(ReadingBlock.isListRow).count
        return paragraphs >= 3 || lists >= 3 || text.count >= 600
    }

    private static let price = try? NSRegularExpression(pattern: #"(?:[¥￥$€£₩]\s*[0-9][0-9,.]*|[0-9][0-9,.]*\s*(?:円|元|日元|yen|JPY|USD|EUR|원|€))"#,
                                                        options: [.caseInsensitive])
    private static func priceCount(_ text: String) -> Int {
        price?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? 0
    }
}

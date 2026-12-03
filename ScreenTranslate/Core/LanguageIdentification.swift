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
        switch script {
        case .hangul: return .supported(.korean)
        case .cjk: return LanguageGuess.cjkLanguage(body).map { .supported($0) }
        case .latin: return latinLanguage(body, letters: counts.letters[.latin, default: 0])
        case .cyrillic: return cyrillicLanguage(body)
        case .greek: return .unsupported("el")
        case .thai: return .unsupported("th")
        case .arabic: return .unsupported("ar")
        case .hebrew: return .unsupported("he")
        case .devanagari: return .unsupported("hi")
        }
    }

    /// Stops a translation whose text is clearly in a language 读屏 does not
    /// translate, or in one that is switched off under 设置 › 语言. Unclear
    /// text passes. Simplified and traditional Chinese stand in for each
    /// other: either one lets Chinese text through.
    static func check(_ text: String, origin: LanguageGuess.Origin, enabled: [TargetLanguage]) throws {
        guard let result = identify(text, origin: origin) else { return }
        switch result {
        case .unsupported: throw TranslationError.unsupportedLanguage(result.name)
        case .supported(let language):
            if covers(language, enabled: enabled) { return }
            throw TranslationError.languageNotEnabled(language)
        }
    }

    /// The source language 快速 hands to the system translation. Apple asks
    /// the reader to pick a language when it cannot tell, which interrupts
    /// typing; a best guess avoids that for short text too. Nil leaves it to
    /// Apple.
    static func quickSource(_ text: String, enabled: [TargetLanguage]) -> TargetLanguage? {
        if case .supported(let language)? = identify(text, origin: .keyboard) { return language }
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
        if kana > 0 { return .japanese }
        if hangul > 0 { return .korean }
        if han > 0 { return LanguageGuess.cjkLanguage(text) ?? (enabled.contains(.traditionalChinese) && !enabled.contains(.simplifiedChinese) ? .traditionalChinese : .simplifiedChinese) }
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

    private static func latinLanguage(_ text: String, letters: Int) -> Result? {
        #if canImport(NaturalLanguage)
        // Product names, IDs and short labels say little about a language.
        guard letters >= 15 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(800)))
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first else { return nil }
        let code = best.key.rawValue
        if let language = latinLanguages[code] { return best.value >= 0.7 ? .supported(language) : nil }
        // Naming a language 读屏 then refuses needs more evidence.
        guard letters >= 30, best.value >= 0.9 else { return nil }
        return .unsupported(code)
        #else
        return nil
        #endif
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

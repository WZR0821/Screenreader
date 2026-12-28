import Foundation

/// Review recogniser/script failures using two readings of the same pixels.
/// Confidence alone is insufficient: Vision can give a Latin interpretation of
/// Japanese lettering a confidence of 1. No correction comes from a word list.
enum OCRScriptReview {
    private static let simplified = Set(LanguageScriptTables.chineseSimplified)
    private static let japanese = Set(LanguageScriptTables.japaneseOnly)

    /// A shell prompt plus a command and at least one option. Do not infer
    /// executable text from a currency, a percentage or a bare variable.
    private static let command = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])[$%]\h*[A-Za-z][A-Za-z0-9_]*(?:\h+[A-Za-z][A-Za-z0-9_]*){0,2}(?:\h*-{1,2}[A-Za-z][A-Za-z0-9_-]*)+"#)

    static func commandRanges(in text: String) -> [Range<String.Index>] {
        guard (text.contains("$") || text.contains("%")) && text.contains("-") else { return [] }
        return command.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    private static func onlyHan(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
    }

    /// Vision can read a row of Chinese labels with its Japanese model, even
    /// when the surrounding text is unambiguously simplified Chinese.
    static func hasChineseContext(_ lines: [RecognizedLine]) -> Bool {
        var anchors = 0
        for line in lines {
            guard !line.vertical, JapaneseText.kanaCount(line.text) == 0 else { return false }
            guard line.confidence >= 0.85 else { continue }
            if line.text.contains(where: simplified.contains) {
                anchors += 1
            }
        }
        return anchors >= 2
    }

    static func chineseLabelRanges(_ line: RecognizedLine) -> [Range<String.Index>] {
        let text = line.text
        guard line.confidence < 0.7, text.contains("・"), JapaneseText.kanaCount(text) == 0 else { return [] }
        // Only isolated labels, never the numbers, units or punctuation in
        // between. Prioritize the trailing tag, then foreign glyph forms.
        return text.split(whereSeparator: { "・/／".contains($0) }).reversed().compactMap { part in
            let word = part.trimmingCharacters(in: .whitespaces)
            guard (2...8).contains(word.count), onlyHan(word),
                  part.endIndex == text.endIndex || word.contains(where: japanese.contains)
            else { return nil }
            return text.range(of: word, range: part.startIndex..<part.endIndex)
        }
    }

    static func chineseLabel(original: String, first: String, second: String) -> String? {
        guard first == second, first != original, first.count == original.count, onlyHan(original), onlyHan(first),
              first.contains(where: simplified.contains), !first.contains(where: japanese.contains),
              zip(first, original).filter({ $0 != $1 }).count <= original.count / 2 else { return nil }
        return first
    }

    typealias Reading = (text: String, confidence: Float)
    typealias LabelReadings = (range: NSRange, first: Reading, second: Reading)

    /// A matching but uncertain crop belongs in the review sheet unless the
    /// original pixels independently distinguish every changed character.
    static func reviewingChineseLabels(_ line: RecognizedLine, _ labels: [LabelReadings],
                                      confirmedByInk: (NSRange, String, String) -> Bool = { _, _, _ in false }) -> RecognizedLine {
        var result = line
        var candidate = line.text
        for (range, first, second) in labels {
            let confidence = min(first.confidence, second.confidence)
            guard confidence > line.confidence, let original = Range(range, in: line.text),
                  let word = chineseLabel(original: String(line.text[original]), first: first.text, second: second.text),
                  let option = Range(range, in: candidate) else { continue }
            // Both sides consist of the same number of BMP Han characters.
            candidate.replaceSubrange(option, with: word)
            let verified = confidence >= 0.85
                || (confidence >= 0.5 && confirmedByInk(range, String(line.text[original]), word))
            if verified, let strong = Range(range, in: result.text) {
                result.text.replaceSubrange(strong, with: word)
            }
        }
        if candidate != result.text && !result.alternatives.contains(candidate) {
            result.alternatives.insert(candidate, at: 0)
        }
        return result
    }

    static func needsReview(_ text: String) -> Bool {
        if text.range(of: #"^\s*[·•・.*]\s*[0-9][0-9,，.．]*\s*$"#, options: .regularExpression) != nil { return true }
        return bilingualRange(in: text) != nil
    }

    static func bilingualRange(in text: String) -> Range<String.Index>? {
        guard let slash = text.lastIndex(of: "/") else { return nil }
        let prefix = text[..<slash], suffix = text[text.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        guard prefix.contains(where: \.isLetter) && (3...24).contains(suffix.count)
            && suffix.contains(where: \.isNumber) && suffix.filter(\.isLetter).count <= 1
            && suffix.filter({ !$0.isNumber && !$0.isWhitespace }).count >= 2
            && suffix.contains(where: { !$0.isLetter && !$0.isNumber && !$0.isWhitespace && !"-_:.,#()".contains($0) }) else { return nil }
        return text.range(of: suffix, range: text.index(after: slash)..<text.endIndex)
    }

    static func replacement(original: String, first: String, second: String) -> String? {
        func clean(_ value: String) -> String {
            value.precomposedStringWithCompatibilityMapping
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let value = clean(first)
        guard needsReview(original), value == clean(second), value != clean(original) else { return nil }
        if original.range(of: #"^\s*[·•・.*]\s*[0-9][0-9,，.．]*\s*$"#, options: .regularExpression) != nil {
            guard value.range(of: #"^[¥￥$€£]\s*[0-9][0-9,.]*$"#, options: .regularExpression) != nil else { return nil }
            let digits: (String) -> String = { String($0.filter(\.isNumber)) }
            return digits(original) == digits(value) ? value : nil
        }
        guard let before = original.lastIndex(of: "/"), let after = value.lastIndex(of: "/"),
              clean(String(original[..<before])) == clean(String(value[..<after])) else { return nil }
        let suffix = String(value[value.index(after: after)...])
        let japanese = suffix.unicodeScalars.filter { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
        guard japanese.count >= 2 else { return nil }
        return value
    }
}

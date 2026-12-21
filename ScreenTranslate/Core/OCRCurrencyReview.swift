import Foundation

/// Currency glyphs are reviewed from pixels, never fixed by deleting digits.
/// A changed amount requires a malformed group, nearby price context and two
/// matching high-confidence readings that include an explicit currency glyph.
enum OCRCurrencyReview {
    static func range(in text: String) -> Range<String.Index>? {
        text.range(of: #"[·•・.*]\s*[0-9][0-9,，.．]*|(?<![A-Za-z0-9])[0-9]{1,3}[,，][0-9]{4,5}(?![0-9])"#, options: .regularExpression)
    }
    static func needsReview(_ line: RecognizedLine, in lines: [RecognizedLine]) -> Bool {
        guard let range = range(in: line.text) else { return false }
        if "·•・.*".contains(line.text[range].first!) { return true }
        let priceWords = #"価格|价|price|amount|total|[¥￥]|円"#
        return line.text.range(of: priceWords, options: [.regularExpression, .caseInsensitive]) != nil
            || lines.contains { other in
                other.text.range(of: priceWords, options: [.regularExpression, .caseInsensitive]) != nil
                    && other.x < line.x
                    && abs(other.y + other.height / 2 - line.y - line.height / 2) < max(other.height, line.height) * 1.1
            }
    }
    static func replacement(original: String, first: String, second: String) -> String? {
        func clean(_ text: String) -> String {
            (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text)
                .replacingOccurrences(of: "￥", with: "¥")
                .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        }
        let value = clean(first)
        guard value == clean(second), let range = range(in: original),
              value.range(of: #"^(?:[¥$€£][0-9]+(?:,[0-9]{3})*|[0-9]+(?:,[0-9]{3})*円)$"#, options: .regularExpression) != nil else { return nil }
        let before = clean(String(original[range]))
        let digits: (String) -> String = { String($0.filter(\.isNumber)) }
        if let marker = before.first, "·•・･.*".contains(marker) {
            guard digits(before) == digits(value) else { return nil }
        } else {
            // Only yen can explain the observed numeric-looking suffix. The
            // amount must match the original prefix, not an arbitrary new price.
            guard value.contains("¥") || value.hasSuffix("円") else { return nil }
            let amount = value.replacingOccurrences(of: "¥", with: "").replacingOccurrences(of: "円", with: "")
            guard digits(before) == digits(amount) || before.hasPrefix(amount) else { return nil }
        }
        var result = original
        result.replaceSubrange(range, with: value)
        return result == original ? nil : result
    }
}

extension TranslationResult {
    static let amountWarning = "金额识别存疑，请对照原图核对。"

    mutating func markAmounts(_ boxes: [OCRTextBox]) {
        for box in boxes {
            let matches = (blocks ?? []).indices.filter { index in
                guard box.isValid, let block = blocks?[index].sourceBox, block.isValid else { return false }
                let w = min(box.x + box.width, block.x + block.width) - max(box.x, block.x)
                let h = min(box.y + box.height, block.y + block.height) - max(box.y, block.y)
                return w > 0 && h > 0 && w * h >= box.width * box.height * 0.75
            }
            if matches.count == 1, let index = matches.first {
                blocks?[index].checkAmount = true
            } else if warning?.contains(Self.amountWarning) != true {
                warning = LanguageIdentification.joined(warning, Self.amountWarning)
            }
        }
    }
}

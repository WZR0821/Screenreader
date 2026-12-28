import Foundation

/// Currency glyphs are reviewed from pixels, never fixed by deleting digits.
/// A changed amount requires a malformed group, nearby price context and two
/// matching high-confidence readings that include an explicit currency glyph.
enum OCRCurrencyReview {
    static func range(in text: String) -> Range<String.Index>? {
        // A sign inside a number is part of it: 12.26, Ver. 2.0, 1.2km, 10.30.
        text.range(of: #"(?<![\p{L}\p{N}])[·•・.*]\s*[0-9][0-9,，.．]*|(?<![\p{L}\p{N}])[0-9]{1,3}[,，][0-9]{4,5}(?![0-9])"#, options: .regularExpression)
    }
    /// Returns true when the matched token is a 0–5 star rating (e.g. "• 4.8 (312 reviews)"
    /// or "• 4.8" with no other currency amount on the same line) rather than a price missing "¥".
    static func isRatingNotPrice(matched: String, fullLine: String, afterMatch: String) -> Bool {
        // 1) Followed by review/comment count in parentheses, e.g. "(312 reviews)", "(312 条评论)", "(48 件)".
        let reviewCountPattern = #"^\s*[（(]\s*\d[\d,.，．]*\s*(?:reviews?|ratings?|件(?:のレビュー)?|条(?:评论|评价)?|评论|评价|レビュー|리뷰)"#
        if afterMatch.range(of: reviewCountPattern, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        // 2) Single-decimal rating between 0.0 and 5.0 (e.g. "4.8", "5.0") with no explicit price on the same line.
        let numberPart = matched
            .trimmingCharacters(in: CharacterSet(charactersIn: "·•・.* \t"))
            .replacingOccurrences(of: "．", with: ".")
        if numberPart.range(of: #"^[0-5]\.[0-9]$"#, options: .regularExpression) != nil,
           let val = Double(numberPart), val >= 0.0, val <= 5.0 {
            let explicitCurrencyOnLine = fullLine.range(
                of: #"[¥￥$€£₩]\s*\d|\d\s*[円元원]"#,
                options: .regularExpression
            ) != nil
            if !explicitCurrencyOnLine { return true }
        }
        return false
    }

    static func needsReview(_ line: RecognizedLine, in lines: [RecognizedLine]) -> Bool {
        guard let range = range(in: line.text) else { return false }
        let matched = String(line.text[range])
        let afterMatch = String(line.text[range.upperBound...])
        if isRatingNotPrice(matched: matched, fullLine: line.text, afterMatch: afterMatch) {
            return false
        }
        // The sign may be a yen sign that was misread only where prices are.
        let priceWords = #"価格|价|料金|金額|合計|税込|税抜|price|amount|total|[¥￥$€£]|\d\s*[円元]"#
        if "·•・.*".contains(line.text[range].first!), lines.contains(where: {
            $0 != line && $0.text.range(of: #"[¥￥$€£]\s*\d|\d\s*[円元]"#, options: .regularExpression) != nil
        }) { return true }
        return line.text.range(of: priceWords, options: [.regularExpression, .caseInsensitive]) != nil
            || lines.contains { other in
                other.text.range(of: priceWords, options: [.regularExpression, .caseInsensitive]) != nil
                    && other.x < line.x
                    && abs(other.y + other.height / 2 - line.y - line.height / 2) < max(other.height, line.height) * 1.1
            }
    }
    /// Where a warning about the amount in a text goes: right behind it.
    static func markPosition(in text: String) -> String.Index {
        let pattern = #"[¥￥$€£]\s*\d[\d,.，．]*|\d[\d,.，．]*\s*(?:日元|円|元|yen|JPY|USD|원)"#
        var end = text.endIndex, from = text.startIndex
        while let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive], range: from..<text.endIndex) {
            end = range.upperBound; from = range.upperBound
        }
        return end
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

    /// Reusing the same OCR must not reinstate translation errors. A fresh
    /// recognition pass, even with identical text, has its own evidence.
    mutating func retainRecognition(from previous: TranslationResult) {
        guard original == previous.original else { return }
        rawOCR = previous.rawOCR
        uncertainOCR = previous.uncertainOCR
        let notes = previous.warning?.components(separatedBy: "\n") ?? []
        var carried = notes.filter { $0 == Self.amountWarning || Self.isRecognitionNote($0) }
        if uncertainOCR == true && !carried.contains(where: Self.isRecognitionNote) {
            carried.append(Self.lowConfidenceNote)
        }
        for line in carried where warning?.components(separatedBy: "\n").contains(line) != true {
            warning = LanguageIdentification.joined(warning, line)
        }
        for old in previous.blocks ?? [] where old.checkAmount == true {
            if let i = blocks?.firstIndex(where: { $0.id == old.id && $0.original == old.original }) {
                blocks?[i].checkAmount = true
            } else if let box = old.sourceBox {
                markAmounts([box])
            } else if warning?.contains(Self.amountWarning) != true {
                warning = LanguageIdentification.joined(warning, Self.amountWarning)
            }
        }
    }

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

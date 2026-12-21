import Foundation

/// Retain paragraph separators and restore batch responses by ID, never arrival order.
struct LocalTranslationPlan {
    struct Part: Equatable { var text: String; var separator: String }
    struct Request: Equatable { var index: Int; var text: String }
    let parts: [Part]
    let requests: [Request]
    let sourceIndices: [Int: Int]
    init(_ text: String) {
        let regex = try! NSRegularExpression(pattern: #"(?:\r\n|[\r\n])[\t ]*(?:\r\n|[\r\n])+|\r\n|[\r\n\t]"#)
        var cursor = text.startIndex
        var result: [Part] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            result.append(.init(text: String(text[cursor..<range.lowerBound]), separator: String(text[range])))
            cursor = range.upperBound
        }
        result.append(.init(text: String(text[cursor...]), separator: ""))
        parts = result
        var firstIndex: [String: Int] = [:], sourceIndices: [Int: Int] = [:]
        var requests: [Request] = []
        for (index, part) in result.enumerated() where !Self.passthrough(part.text) {
            if let existing = firstIndex[part.text] { sourceIndices[index] = existing }
            else {
                firstIndex[part.text] = index; sourceIndices[index] = index
                requests.append(.init(index: index, text: part.text))
            }
        }
        self.requests = requests; self.sourceIndices = sourceIndices
    }
    private static let amount = try! NSRegularExpression(
        pattern: #"^(?:(?:JPY|CNY|RMB|USD|EUR|GBP|KRW|[¥￥$€£₩])\s*)?[+-]?\p{Nd}[\p{Nd},.，． ]*\s*(?:円|元|日元|美元|欧元|英镑|원|yen|JPY|CNY|RMB|USD|EUR|GBP|KRW)?$"#,
        options: .caseInsensitive)
    static func passthrough(_ text: String) -> Bool {
        if !text.unicodeScalars.contains(where: { $0.properties.isAlphabetic }) { return true }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return amount.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    var totalParts: Int { sourceIndices.count }
    func completedParts(responseIDs: Set<Int>) -> Int { sourceIndices.values.filter { responseIDs.contains($0) }.count }
    func restored(_ responses: [Int: String]) throws -> String {
        try parts.enumerated().map { index, part in
            guard sourceIndices[index] != nil else { return part.text + part.separator }
            guard let sourceIndex = sourceIndices[index], let translated = responses[sourceIndex],
                  !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TranslationError.incompleteSystemTranslation
            }
            return translated + part.separator
        }.joined()
    }
}

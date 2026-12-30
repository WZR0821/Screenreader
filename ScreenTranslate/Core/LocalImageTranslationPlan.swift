import Foundation

/// Keep local translation cells attached to their source geometry, even when
/// Apple's batch responses arrive out of order or contain paragraph breaks.
struct LocalImageTranslationPlan {
    let blocks: [ReadingBlock]
    let requests: [LocalTranslationPlan.Request]
    let cellIDs: [[Int?]]
    let filenames: ScreenFilenames

    /// Keep original text as the deduplication and retry identity. Protect
    /// filenames only at the boundary with the system translator.
    var translationRequests: [LocalTranslationPlan.Request] {
        guard !filenames.isEmpty else { return requests }
        return requests.map { .init(index: $0.index, text: filenames.input($0.text, id: $0.index)) }
    }

    init(_ blocks: [ReadingBlock]) {
        self.blocks = blocks
        var requests: [LocalTranslationPlan.Request] = [], ids: [[Int?]] = []
        var existing: [String: Int] = [:], nextID = 0
        for block in blocks {
            let cells = Self.cells(block.text)
            ids.append(cells.map { text in
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                if block.place?.codeVerbatim == true { return nil }
                if let id = existing[text] { return id }
                let id = nextID
                nextID += 1
                guard !LocalTranslationPlan.passthrough(text) else { return nil }
                requests.append(.init(index: id, text: text)); existing[text] = id
                return id
            })
        }
        self.requests = requests; cellIDs = ids
        filenames = ScreenFilenames(rows: requests.map { ($0.index, $0.text) })
    }

    static func cells(_ text: String) -> [String] { text.components(separatedBy: "\t") }

    func restored(_ responses: [Int: String], missing: Set<Int> = [], kept: [Int: [Int: String]] = [:], partial: [Int: String] = [:]) throws -> [ReadingBlock] {
        try blocks.enumerated().map { index, source in
            let original = Self.cells(source.text)
            let cells = try cellIDs[index].enumerated().map { column, id -> String in
                guard let id else { return original[column] }
                if let saved = kept[index]?[column] { return saved }
                if missing.contains(id) { return partial[id] ?? ("〔未译〕" + original[column]) }
                guard let response = responses[id], !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw TranslationError.incompleteSystemTranslation
                }
                // A translated cell cannot create an additional table column.
                return TranslationFormatting.normalized(response).replacingOccurrences(of: "\t", with: " ")
            }
            var block = source
            block.original = source.text; block.text = cells.joined(separator: "\t")
            return block
        }
    }
}

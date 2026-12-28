import Foundation

enum LocalRecovery: String, Codable { case changeLanguage, pack, retry }

enum LocalIssue: LocalizedError {
    case same, ambiguous, pack(TargetLanguage, TargetLanguage)
    var errorDescription: String? {
        switch self {
        case .same: return "两种语言相同，已保留原文。请改选语言。"
        case .ambiguous: return "未能确定原文语言，已保留原文。请选择原文语言。"
        case .pack(let from, let to): return "\(from.title)→\(to.title) 尚未下载语言包。请在「查看详情」中准备语言包并续译。"
        }
    }
}

enum LocalLanguage {
    static func resolve(_ text: String, settings: AppSettings, origin: LanguageGuess.Origin) throws -> TargetLanguage {
        let enabled = settings.enabledLanguages
        guard enabled.contains(settings.target) else { throw TranslationError.languageNotEnabled(settings.target) }
        if settings.source == .automatic { try LanguageIdentification.check(text, origin: origin, enabled: enabled) }
        guard let source = settings.source.targetLanguage ??
            LanguageIdentification.quickSource(text, enabled: enabled, origin: origin) else { throw LocalIssue.ambiguous }
        guard settings.source == .automatic ? LanguageIdentification.covers(source, enabled: enabled) : enabled.contains(source)
        else { throw TranslationError.languageNotEnabled(source) }
        guard source != settings.target else { throw LocalIssue.same }
        return source
    }
}

/// IDs belong to the original request, including when only the missing cells are resubmitted.
struct LocalWork {
    typealias Request = LocalTranslationPlan.Request
    static let missingWarning = "标有〔未译〕的内容保留了原文，可只重试未译部分。"
    static let partialWarningPrefix = "〔未译〕保留了原文。"
    struct Result {
        var output: TranslationOutput
        var successes: Int
        var retries: Int
        var failures: Int
        var error: Error?

        var recovery: LocalRecovery? {
            guard failures > 0, let error else { return nil }
            if case TranslationError.systemLanguageUnsupported = error { return .changeLanguage }
            if case LocalIssue.pack = error { return .pack }
            return nil
        }

        var warning: String? {
            guard recovery != nil, let error else { return output.warning }
            return LanguageIdentification.joined(LocalWork.partialWarningPrefix + error.localizedDescription,
                ProfessionalLayout.numberMismatchWarning(for: output.blocks ?? []))
        }
    }
    let text: LocalTranslationPlan
    let image: LocalImageTranslationPlan?
    var requests: [Request] { image?.requests ?? text.requests }
    var total: Int { image?.cellIDs.reduce(0) { $0 + $1.count } ?? text.parts.count }
    var passthrough: Int { total - slots.count }
    private var slots: [Int] { image?.cellIDs.flatMap { $0.compactMap { $0 } } ?? Array(text.sourceIndices.values) }

    init(_ input: String, blocks: [ReadingBlock]?) {
        text = LocalTranslationPlan(input)
        image = blocks.flatMap { $0.isEmpty ? nil : LocalImageTranslationPlan($0) }
    }

    private struct Retained {
        var replies: [Int: String] = [:]
        // A repeated source cell shares a request ID, but its previous
        // translation can differ by position (e.g. an AI-translated table).
        var cells: [Int: [Int: String]] = [:]
    }

    private func retained(_ previous: [ReadingBlock]?) -> Retained {
        var saved = Retained()
        guard let previous else { return saved }
        if let image {
            guard previous.count == image.blocks.count else { return saved }
            var pending = Set<Int>()
            for (i, block) in previous.enumerated() {
                guard block.id == image.blocks[i].id, block.original == image.blocks[i].text else { return Retained() }
                let values = LocalImageTranslationPlan.cells(block.text)
                let ids = image.cellIDs[i]
                let missing = Set(block.untranslatedCells ?? [])
                // AI validation marks a whole block. Only a nonempty, valid
                // list of cell positions can narrow that request.
                let whole = values.count != ids.count || (block.untranslated == true &&
                    (missing.isEmpty || !missing.allSatisfy { ids.indices.contains($0) && ids[$0] != nil }))
                for (j, key) in ids.enumerated() {
                    guard let key else { continue }
                    guard !whole, !missing.contains(j), !values[j].allSatisfy(\.isWhitespace) else {
                        pending.insert(key)
                        continue
                    }
                    saved.cells[i, default: [:]][j] = values[j]
                    saved.replies[key] = values[j]
                }
            }
            for key in pending { saved.replies[key] = nil }
        } else {
            for block in previous where block.untranslated != true {
                guard let key = text.sourceIndices[block.id], block.original == text.parts[block.id].text else { continue }
                saved.replies[key] = block.text
            }
        }
        return saved
    }

    @MainActor
    func run(previous: [ReadingBlock]? = nil,
             progress: @escaping @MainActor (Int, [Int: String]) -> Void = { _, _ in },
             batch: @MainActor ([Request], @MainActor (Int, String) -> Void) async throws -> Void,
             single: @MainActor (Request) async throws -> String) async throws -> Result {
        try Task.checkCancellation()
        let saved = retained(previous)
        var replies = saved.replies, retries = 0, failure: Error?
        let rows = (image?.translationRequests ?? requests).filter { replies[$0.index] == nil }
        let keys = Set(rows.map(\.index))
        func accept(_ id: Int, _ value: String) {
            guard keys.contains(id), replies[id] == nil,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if let image {
                guard let restored = image.filenames.restored(value, id: id) else { return }
                replies[id] = restored
            } else {
                replies[id] = value
            }
            progress(replies.count, replies)
        }
        func handle(_ error: Error) throws -> Bool {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            failure = error
            if case TranslationError.systemLanguageUnsupported = error { return false }
            if case LocalIssue.pack = error { return false }
            return true
        }
        var retry = true
        if !rows.isEmpty {
            do { try await batch(rows, accept) }
            catch { retry = try handle(error) }
        }
        if retry {
            for row in rows where replies[row.index] == nil {
                try Task.checkCancellation()
                retries += 1
                do { accept(row.index, try await single(row)) }
                catch { if try !handle(error) { retry = false; break } }
            }
        }
        try Task.checkCancellation()
        if !retry, replies.isEmpty, let failure { throw failure }
        let missing = Set(requests.lazy.map(\.index)).subtracting(replies.keys)
        let output = try render(replies, missing: missing, kept: saved.cells, retrying: previous != nil)
        let failed = image == nil ? slots.filter { missing.contains($0) }.count :
            (output.blocks ?? []).reduce(0) { $0 + ($1.untranslatedCells?.count ?? 0) }
        return Result(output: output, successes: slots.count - failed, retries: retries, failures: failed, error: failure)
    }

    private func render(_ responses: [Int: String], missing: Set<Int>, kept: [Int: [Int: String]],
                        retrying: Bool) throws -> TranslationOutput {
        var answers = responses
        for row in requests where missing.contains(row.index) { answers[row.index] = "〔未译〕" + row.text }
        let warning = missing.isEmpty ? nil : Self.missingWarning
        if let image {
            var blocks = try image.restored(answers, missing: missing, kept: kept)
            for i in blocks.indices {
                let cells = image.cellIDs[i].indices.filter { kept[i]?[$0] == nil && image.cellIDs[i][$0].map(missing.contains) == true }
                blocks[i].untranslated = cells.isEmpty ? nil : true
                blocks[i].untranslatedCells = cells.isEmpty ? nil : cells
                if retrying {
                    blocks[i].checkNumbers = ProfessionalLayout.hasNumberMismatch(blocks[i]) ? true : nil
                }
            }
            let notes = LanguageIdentification.joined(warning, ProfessionalLayout.numberMismatchWarning(for: blocks))
            return .init(text: blocks.map(\.text).joined(separator: "\n\n"), warning: notes, blocks: blocks)
        }
        let blocks: [ReadingBlock]? = missing.isEmpty ? nil : text.parts.enumerated().map { i, part in
            let id = text.sourceIndices[i]
            return ReadingBlock(id: i, text: id.flatMap { answers[$0] } ?? part.text, original: part.text,
                                untranslated: id.map(missing.contains) == true ? true : nil)
        }
        return .init(text: try text.restored(answers), warning: warning, blocks: blocks)
    }
}

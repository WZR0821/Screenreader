import Foundation

struct TranslationReviewSelection: Identifiable {
    let id = UUID()
    let result: TranslationResult
    let blockID: Int
    var imageItem: ImageTranslationLayout.Item? = nil
    var block: ReadingBlock? { result.blocks?.first { $0.id == blockID } }
}

enum TranslationReview {
    static func canReview(_ result: TranslationResult, blockID: Int) -> Bool {
        guard result.mode != .visual, result.imageMode != .visual,
              let blocks = result.blocks, !blocks.isEmpty,
              Set(blocks.map(\.id)).count == blocks.count,
              blocks.allSatisfy({ block in
                  guard let original = block.original, !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                  return block.tableCells == nil || block.tableCells?.count == original.components(separatedBy: "\t").count
              }) else { return false }
        return blocks.contains { $0.id == blockID }
    }

    /// The current API is used, but the saved translation's target is retained.
    static func settings(for result: TranslationResult, using current: AppSettings) throws -> AppSettings {
        guard let target = result.resolvedTarget else { throw TranslationError.reviewUnavailable }
        var settings = current
        settings.mode = .professional
        settings.translationService = .api
        settings.target = target
        // The isolated paragraph needs its original language context, rather
        // than whichever source the user has selected since this translation.
        settings.source = result.sourceChoice ?? SourceLanguage.allCases.first { $0 != .automatic && $0.title == result.sourceLanguages } ?? .automatic
        // The saved target is fixed for a correction. An isolated control
        // no longer has its neighbouring Japanese rows to trigger the check.
        settings.keepChineseTarget = target == .simplifiedChinese && settings.source == .automatic
        return settings
    }

    static func sourceBlock(in result: TranslationResult, blockID: Int, correctedText: String) throws -> ReadingBlock {
        guard canReview(result, blockID: blockID), let block = result.blocks?.first(where: { $0.id == blockID }) else {
            throw TranslationError.reviewUnavailable
        }
        _ = try TextPreparation.validated(correctedText)
        let text: String
        if block.tableCells != nil {
            let cells = correctedText.components(separatedBy: "\t")
            guard cells.count == block.original?.components(separatedBy: "\t").count else {
                throw TranslationError.reviewColumns
            }
            // Trimming the whole row would destroy leading/trailing empty columns.
            text = cells.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\t")
        } else {
            text = try TextPreparation.validated(correctedText)
        }
        var source = ReadingBlock(id: block.id, text: text, kind: block.kind)
        source.copyGeometry(from: block)
        return source
    }

    static func replacing(in result: TranslationResult, blockID: Int, with replacement: ReadingBlock) throws -> TranslationResult {
        // A full document can display a failed row as its source. An explicit
        // single-row edit must not commit that fallback over the saved answer.
        guard replacement.untranslated != true, let original = replacement.original else {
            throw TranslationError.incompleteLayout
        }
        guard !ScreenLabels.invalidShortAnswer(original, replacement.text) else {
            throw TranslationError.incompleteLayout
        }
        if result.resolvedTarget == .simplifiedChinese,
           result.sourceChoice == .automatic || result.imageMode == .text || result.module == .image,
           APIClient.checkedChinese([replacement]).first?.untranslated == true {
            throw TranslationError.unexpectedLanguage
        }
        let source = try sourceBlock(in: result, blockID: blockID, correctedText: original)
        guard replacement.id == blockID, replacement.kind == source.kind,
              replacement.sourceBox == source.sourceBox, replacement.sourceVertical == source.sourceVertical,
              replacement.sourceCellBoxes == source.sourceCellBoxes else { throw TranslationError.incompleteLayout }
        // Keep the same column/number checks even if a caller didn't use the pipeline.
        let document = ProfessionalLayout.Document(blocks: [.init(id: 1, text: replacement.text)])
        let encoded = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
        _ = try ProfessionalLayout(source.text, readingBlocks: [source]).restoreBlocks(encoded)
        var updated = result
        guard let index = updated.blocks?.firstIndex(where: { $0.id == blockID }) else {
            throw TranslationError.reviewUnavailable
        }
        // Line metrics are derived from the same OCR as the box; keep them even
        // when a caller built the replacement from the box alone.
        var stored = replacement
        stored.missingLine = nil
        stored.sourceLineHeight = source.sourceLineHeight; stored.sourceLineCount = source.sourceLineCount
        stored.place = source.place
        if let old = result.blocks?[index], old.original == stored.original, old.checkAmount == true {
            stored.checkAmount = true
        }
        stored.checkNumbers = ProfessionalLayout.hasNumberMismatch(stored) ? true : nil
        updated.blocks?[index] = stored
        let before = result.blocks ?? [], after = updated.blocks ?? []
        let oldNumbers = ProfessionalLayout.numberMismatchWarning(for: before)
        let oldFiles = ScreenFilenames.missingWarning(for: before)
        let oldLines = NumberedLines.missingWarning(for: before)
        // A failure before the first reply may have no marked rows. Editing
        // one paragraph cannot resolve that failure for the whole document.
        let completed = result.hasMissingRows && !updated.hasMissingRows
        if completed { updated.localRecovery = nil }
        // Missing translations independently keep the result incomplete.
        // Resolve the numeric hold on the edit that fixes the last price,
        // even if another row still needs translation. Never clear an
        // unrelated coverage hold merely because the last gap was filled.
        if result.unverifiedCoverage == true, result.unpairedSourceBlocks == nil, oldNumbers != nil {
            updated.unverifiedCoverage = after.contains { $0.checkNumbers == true } ? true : nil
        }
        func notes(_ text: String?) -> String? {
            let lines = text?.components(separatedBy: "\n").compactMap { line -> String? in
                if line == oldNumbers { return nil }
                if line == oldFiles { return ScreenFilenames.missingWarning(for: after) }
                if line == oldLines { return NumberedLines.missingWarning(for: after) }
                if line == ChineseScreen.missingWarning { return ChineseScreen.missingWarning(for: after) }
                if !updated.hasMissingRows && line == LocalWork.missingWarning { return nil }
                if completed && line.hasPrefix(LocalWork.partialWarningPrefix) { return nil }
                return line
            }
            return LanguageIdentification.joined(lines?.joined(separator: "\n"))
        }
        // QuickTranslator stores system notices beside the target choice.
        updated.targetNote = notes(result.targetNote)
        updated.warning = LanguageIdentification.joined(notes(result.warning),
                                                        ProfessionalLayout.numberMismatchWarning(for: after))
        updated.translated = updated.blocks!.map(\.text).joined(separator: "\n\n")
        updated.original = sourceBlocks(in: updated).map(\.text).joined(separator: "\n\n")
        // A mixed result is no longer a cache hit for the original full document.
        updated.usedCache = false
        updated.hasReviewedSource = true
        return updated
    }

    static func sourceBlocks(in result: TranslationResult) -> [ReadingBlock] {
        (result.blocks ?? []).compactMap { block in
            guard let original = block.original else { return nil }
            var source = ReadingBlock(id: block.id, text: original, kind: block.kind)
            source.copyGeometry(from: block)
            // A suspect reading belongs to the source, unlike a number
            // mismatch, which must be checked again against the new reply.
            source.checkAmount = block.checkAmount
            return source
        }
    }
}

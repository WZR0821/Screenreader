import Foundation

/// A draft belongs to one reader. Only a confirmed translation changes the result.
struct ReaderLanguagePair: Equatable {
    var source: SourceLanguage
    var target: TargetLanguage

    init(_ result: TranslationResult, settings: AppSettings) {
        source = result.sourceChoice ?? .automatic
        target = result.resolvedTarget ?? settings.target
    }

    func sourceTitle(_ result: TranslationResult) -> String {
        guard source == .automatic else { return source.title }
        if target == .simplifiedChinese, result.sourceChoice == .automatic, ChineseScreen.recognizes(result.original) {
            return "自动（混合语言）"
        }
        if result.sourceChoice?.targetLanguage == nil, let detected = result.detectedSource {
            return "自动（\(detected.title)）"
        }
        return "自动识别"
    }

    func problem(_ result: TranslationResult, settings: AppSettings) -> String? {
        let enabled = settings.enabledLanguages
        if !enabled.contains(target) || source.targetLanguage.map({ !enabled.contains($0) }) == true {
            return "所选语言未开启，请重新选择或在设置中开启。"
        }
        if source.targetLanguage == target ||
            (source == .automatic && result.sourceChoice?.targetLanguage == nil && result.detectedSource == target && !(target == .simplifiedChinese && ChineseScreen.recognizes(result.original))) {
            return "两种语言相同，请查看原文或重新选择。"
        }
        if result.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            ((result.mode == .visual || result.imageMode == .visual) && result.visualOCR != true) {
            return "没有可用的原文，请重新截屏识字。"
        }
        return nil
    }

    func needsRecognition(_ result: TranslationResult, hasImage: Bool) -> Bool {
        hasImage && source != (result.sourceChoice ?? .automatic) && !result.preservesReaderText
    }

    func hint(_ result: TranslationResult, hasImage: Bool) -> String {
        if result.preservesReaderText { return "保留已核对的原文，重新翻译全部段落。" }
        if needsRecognition(result, hasImage: hasImage) { return "按新语言重新识字并翻译，仅本次生效。" }
        if !hasImage && (result.imageMode != nil || result.recognitionSeconds != nil) {
            return "基于已有原文重译。若需重新识字，请重新截屏。"
        }
        return "使用已有原文，仅本次生效。"
    }
}

extension TranslationResult {
    var preservesReaderText: Bool {
        hasReviewedSource == true || blocks?.contains(where: { $0.reviewEngine != nil }) == true
    }

    mutating func retainReviewedSource(from previous: TranslationResult) {
        guard previous.preservesReaderText else { return }
        hasReviewedSource = true
        // A plain reply can still be retried from the reviewed source boxes.
        if blocks == nil, unpairedSourceBlocks == nil {
            unpairedSourceBlocks = ReaderRetranslation.savedInput(previous)
        }
    }
    var usesSystemReader: Bool { module == .quick || engine == "系统翻译" }
    var recoveryTitle: String {
        if needsLanguagePack { return "准备语言包并续译" }
        if hasMissingRows {
            let missing = blocks?.filter { $0.untranslated == true }.count ?? 0
            if usesSystemReader, missing == blocks?.count { return "重新翻译" }
            if usesSystemReader, missing == 1, let index = blocks?.firstIndex(where: { $0.untranslated == true }) {
                return "只补译第 \(index + 1) 行"
            }
            return usesSystemReader ? "仅补译未完成的 \(missing) 段" : "用本机翻译补齐 \(missing) 段"
        }
        return usesSystemReader ? "重新翻译" : "重新请求 AI 翻译"
    }
}

struct ReaderRetranslation {
    enum Outcome {
        case translated(TranslationResult)
        case system(SystemTranslationRequest)
    }

    struct SameLanguage: LocalizedError {
        var errorDescription: String? { "两种语言相同，请查看原文或重新选择。" }
    }

    struct Notice: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    let previous: TranslationResult
    let pair: ReaderLanguagePair
    let image: Data?
    var direction: OCRTextDirection = .automatic

    private var retryMissing: Bool {
        previous.hasMissingRows && (previous.sourceChoice ?? .automatic) == pair.source && previous.resolvedTarget == pair.target
    }

    func snapshot(_ settings: AppSettings) throws -> AppSettings {
        if let problem = pair.problem(previous, settings: settings) { throw Notice(message: problem) }
        var copy = settings
        copy.smartTarget = false
        // A retry belongs to the reader's confirmed pair. The typing page
        // may be translating in the opposite direction.
        copy.keepChineseTarget = pair.source == .automatic && pair.target == .simplifiedChinese
        copy.source = pair.source
        copy.target = pair.target
        // Same-language-pair retries use the same cell plan as the image page.
        copy.translationService = previous.usesSystemReader || retryMissing ? .system : .api
        // A reader never uploads the screenshot. Visual translations can be
        // retranslated from real local OCR only.
        copy.mode = previous.mode == .quick ? .quick : .professional
        copy.imageOverlay = previous.module == .image || previous.blocks?.contains { $0.sourceBox != nil } == true ||
            previous.unpairedSourceBlocks?.contains { $0.sourceBox != nil } == true
        copy.visualProofread = false
        return copy
    }

    // A correction of the source language can make the old picture unreadable.
    // Punctuation or a small fragment must not replace the stored full text.
    static func shouldRetainSource(old: String, candidate: String) -> Bool {
        let before = old.filter { $0.isLetter || $0.isNumber }.count
        let after = candidate.filter { $0.isLetter || $0.isNumber }.count
        return (before > 0 && after == 0) || (before >= 20 && after * 5 < before)
    }

    static func savedInput(_ previous: TranslationResult) -> [ReadingBlock] {
        let restored = TranslationReview.sourceBlocks(in: previous)
        if !restored.isEmpty, restored.count == previous.blocks?.count { return restored }
        if let input = previous.unpairedSourceBlocks, !input.isEmpty { return input }
        // Older image history saved only the visible text. Use its line
        // boundaries for coverage checks, without inventing image boxes.
        guard previous.module == .image || previous.imageMode == .text || previous.recognitionSeconds != nil
        else { return [] }
        let lines = previous.original.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        guard lines.count > 1 else { return [] }
        return lines.enumerated().map { ReadingBlock(id: $0.offset + 1, text: String($0.element)) }
    }

    static var lostSourceNotice: Notice {
        Notice(message: "重新识字可能漏掉了文字或读错了数字，已保留原译文和翻译方向。请核对原图后重试。")
    }

    // Two readings of the same pixels, before translation. Keep the order,
    // multiplicity and leading zeros of identifiers, even in a single block.
    // A valid thousands separator does not change the underlying digits.
    private static let numericField = try! NSRegularExpression(pattern:
        #"(?i)[a-z]+[-_]?\d+[a-z0-9]*(?:[-_][a-z0-9]+)*|(?:(?<![a-z0-9])-)?(?:\d{1,3}(?:[., \x{00a0}\x{202f}]\d{3})+(?!\d)|\d+)(?:[.,]\d+)?"#)

    private static func numericFields(_ raw: String) -> [String] {
        let text = raw.folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "−", with: "-")
        return numericField.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let field = text[range].filter { !$0.isWhitespace }
            guard let last = field.lastIndex(where: { $0 == "," || $0 == "." }) else { return field }
            let fraction = field.distance(from: last, to: field.endIndex) - 1
            var digits = field.filter { $0 != "," && $0 != "." }
            if fraction != 3 || (field.contains(",") && field.contains(".")) {
                digits.insert(".", at: digits.index(digits.endIndex, offsetBy: -fraction))
            }
            return digits
        }
    }

    private static func lostNumbers(_ old: String, in fresh: String) -> Bool {
        guard old != fresh, old.contains(where: \.isNumber) else { return false }
        // A quantity and a price ("2\n450") may now share a line. Check
        // unchanged tokens before interpreting a space as a thousands group.
        if old.split(whereSeparator: \.isWhitespace) == fresh.split(whereSeparator: \.isWhitespace) { return false }
        let required = numericFields(old)
        var remaining = numericFields(fresh)[...]
        for number in required {
            guard let index = remaining.firstIndex(of: number) else { return true }
            remaining = remaining.suffix(from: remaining.index(after: index))
        }
        return false
    }

    // Both image and reader retries operate on the same image. Check the
    // new source before the provider sees it, even on an OCR cache hit.
    static func losesSource(_ previous: TranslationResult?, candidate: OCRResult) -> Bool {
        guard let previous, !previous.incomplete else { return false }
        if shouldRetainSource(old: previous.original, candidate: candidate.text) { return true }
        if lostNumbers(previous.original, in: candidate.text) { return true }
        func key(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber }
        }
        let old = savedInput(previous).filter { !key($0.text).isEmpty }
        let fresh = candidate.blocks.filter { !key($0.text).isEmpty }
        // The provider receives the blocks when available. A stale full
        // string cannot vouch for a missing amount in the actual request.
        if !fresh.isEmpty, !old.isEmpty,
           lostNumbers(old.map(\.text).joined(separator: "\n"), in: fresh.map(\.text).joined(separator: "\n")) {
            return true
        }
        guard old.count > 1 else { return false }
        let before = old.map { key($0.text) }
        let after = fresh.isEmpty ? candidate.text.split(whereSeparator: \.isNewline)
            .map { key(String($0)) }.filter { !$0.isEmpty } : fresh.map { key($0.text) }
        let full = after.joined()
        // Unchanged content may legitimately be split or merged differently.
        if full.contains(before.joined()) { return false }
        // The number sequence alone cannot catch a price moved onto the
        // next product. Compare rows only after ruling out a plain reflow.
        if old.count == fresh.count {
            for (row, next) in zip(old, fresh) where lostNumbers(row.text, in: next.text) {
                let label = key(row.text).filter(\.isLetter)
                let newLabel = key(next.text).filter(\.isLetter)
                if !label.isEmpty, !newLabel.isEmpty, label.hasPrefix(newLabel) || newLabel.hasPrefix(label) { return true }
            }
        }
        if after.count < before.count {
            let oldRows = Set(before)
            if after.allSatisfy({ oldRows.contains($0) }) { return true }
            let uncovered = before.filter { !full.contains($0) }
            if !uncovered.isEmpty && (uncovered.count < before.count || full.count * 4 < before.joined().count * 3) {
                return true
            }
        }
        // Similar character counts do not protect a missing independent row.
        // Geometry is only evidence when all new coordinates are available.
        let boxes = fresh.compactMap(\.sourceBox).filter(\.isValid)
        guard !boxes.isEmpty, boxes.count == fresh.count else { return false }
        for (row, text) in zip(old, before) where !full.contains(text) {
            guard let box = row.sourceBox, box.isValid else { continue }
            let covered = boxes.contains { other in
                let w = min(box.x + box.width, other.x + other.width) - max(box.x, other.x)
                let h = min(box.y + box.height, other.y + other.height) - max(box.y, other.y)
                return w > 0 && h >= min(box.height, other.height) / 3
            }
            if !covered { return true }
        }
        return false
    }

    @MainActor
    func run(store: SettingsStore, pipeline: TranslationPipeline = TranslationPipeline(), cache: TranslationCache = .shared) async throws -> Outcome {
        if let saved = store.newerReview(of: previous), saved.original != previous.original {
            throw TranslationError.reviewConflict
        }
        let start = Date()
        let settings = try snapshot(store.settings)
        if pair.source == .automatic && previous.sourceChoice?.targetLanguage != nil,
           LanguageIdentification.identify(previous.original, origin: .external) == .supported(pair.target),
           ChineseScreen.plan(previous.original, settings: settings) == nil {
            throw SameLanguage()
        }
        let key = settings.translationService == .system ? nil : try store.credentials().1
        try Task.checkCancellation()
        var recognized: OCRResult?
        var incomplete = false
        if let image, pair.needsRecognition(previous, hasImage: true) {
            var reading = settings
            if previous.module == .image { reading.mode = .professional }
            do {
                let candidate = try await pipeline.recognize(image, settings: reading, direction: direction,
                                                            protecting: previous)
                if Self.shouldRetainSource(old: previous.original, candidate: candidate.text) {
                    incomplete = true
                } else { recognized = candidate }
            } catch TranslationError.noText {
                if !previous.incomplete { throw Self.lostSourceNotice }
                incomplete = true
            }
        }
        try Task.checkCancellation()
        let text = try TextPreparation.validated(recognized?.text ?? previous.original)
        // Only LocalWork's plain-text parts use zero-based paragraph IDs
        // without geometry. AI image failures can also lack cell details.
        let plainPartial = previous.hasMissingRows && previous.usesSystemReader &&
            previous.blocks?.first?.id == 0 && previous.blocks?.contains { $0.untranslatedCells != nil || $0.sourceBox != nil } != true
        let blocks = recognized?.blocks ?? (plainPartial ? [] : Self.savedInput(previous))
        let reading = blocks.isEmpty ? nil : blocks
        var warning: String?
        if pair.source == .automatic && (key != nil || ChineseScreen.plan(text, settings: settings) == nil) {
            warning = try LanguageIdentification.check(text, origin: .external, enabled: settings.enabledLanguages)
            if case .supported(let language)? = LanguageIdentification.identify(text, origin: .external),
               language == pair.target, ChineseScreen.plan(text, settings: settings) == nil { throw SameLanguage() }
        }
        if incomplete {
            warning = LanguageIdentification.joined(warning, "新语言识字不完整，已保留上次原文重译，请对照核对。")
        }
        let elapsed = recognized.map { $0.recognitionSeconds + $0.refinementSeconds } ?? previous.recognitionSeconds
        guard let key else {
            let request = SystemTranslationRequest(id: UUID(), text: text, settings: settings, started: start,
                warning: warning, recognitionSeconds: elapsed, cacheGeneration: await cache.generationToken(), readingBlocks: reading,
                previous: retryMissing && previous.original == text ? previous.blocks : nil,
                preparePack: previous.needsLanguagePack && previous.sourceChoice == pair.source && previous.resolvedTarget == pair.target,
                recognition: recognized)
            #if DEBUG
            if DebugFixtures.enabled {
                let translated = reading?.map { block -> ReadingBlock in
                    var item = block
                    item.original = block.text
                    item.text = DebugFixtures.quickTranslation(block.text, target: pair.target)
                    return item
                }
                let output = SystemTranslationOutput(text: translated?.map(\.text).joined(separator: "\n\n")
                    ?? DebugFixtures.quickTranslation(text, target: pair.target),
                    preparationSeconds: 0, translationSeconds: 0, blocks: translated)
                return .translated(completed(request, output: output))
            }
            #endif
            return .system(request)
        }
        var value = try await pipeline.text(text, settings: settings, key: key,
            source: recognized?.languages, initialWarning: warning,
            fromImageText: previous.imageMode != nil && settings.cleanScreenText,
            readingBlocks: reading, forceRefresh: true)
        try Task.checkCancellation()
        value.elapsed = Date().timeIntervalSince(start)
        value.recognitionSeconds = elapsed
        recognized?.applyNotices(to: &value)
        if settings.imageOverlay, value.blocks == nil {
            value.warning = LanguageIdentification.joined(value.warning, "本次译文无法逐行对应原图，请在阅读页查看。")
        }
        return .translated(revision(value))
    }

    func completed(_ request: SystemTranslationRequest, output: SystemTranslationOutput) -> TranslationResult {
        var value = TranslationResult(original: request.text, translated: output.text,
            sourceLanguages: pair.source.targetLanguage?.title ?? LanguageDetector.describe(request.text),
            target: pair.target.title, engine: "系统翻译", elapsed: Date().timeIntervalSince(request.started), warning: LanguageIdentification.joined(request.warning, output.warning))
        value.mode = .quick
        value.blocks = output.blocks
        value.localRecovery = output.recovery
        request.recognition?.applyNotices(to: &value)
        value.recognitionSeconds = request.recognitionSeconds
        value.preparationSeconds = output.preparationSeconds
        value.requestSeconds = output.translationSeconds
        return revision(value)
    }

    private func revision(_ value: TranslationResult) -> TranslationResult {
        var result = value
        result.id = previous.id
        result.date = previous.date
        result.module = previous.module
        if previous.imageMode != nil { result.imageMode = .text }
        result.sourceChoice = pair.source
        result.targetChoice = pair.target
        result.manuallyTranslated = true
        result.retainReviewedSource(from: previous)
        if result.original == previous.original {
            if pair.source == .automatic { result.sourceLanguages = previous.sourceLanguages }
            if result.uncertainOCR == nil { result.retainRecognition(from: previous) }
        }
        return result
    }
}

extension SystemTranslationRequest {
    func cardCacheKey(fromImage: Bool) throws -> String {
        var identity = settings
        if ChineseScreen.plan(text, settings: settings) == nil && !LocalWork(text, blocks: readingBlocks).requests.isEmpty {
            identity.source = SourceLanguage(target: try LocalLanguage.resolve(text, settings: settings, origin: origin))
        }
        return try TranslationCache.key(text: text, settings: identity, apiKey: "", readingBlocks: readingBlocks,
                                        fromImageText: fromImage, engine: "AppleTranslation")
    }

    // Only cache the accepted revision, using the generation captured before translation.
    func cacheCardRevision(_ result: TranslationResult, in cache: TranslationCache = .shared) async {
        guard settings.cacheTranslations, !result.incomplete,
              let key = try? cardCacheKey(fromImage: result.imageMode != nil) else { return }
        await cache.insert(.init(text: result.translated, warning: nil, blocks: result.blocks, engine: result.engine),
                           for: key, generation: cacheGeneration)
    }
}

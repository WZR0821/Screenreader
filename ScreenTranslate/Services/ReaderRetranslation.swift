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
            (source == .automatic && result.sourceChoice?.targetLanguage == nil && result.detectedSource == target) {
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
    var usesSystemReader: Bool { module == .quick || engine == "系统翻译" }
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

    func snapshot(_ settings: AppSettings) throws -> AppSettings {
        if let problem = pair.problem(previous, settings: settings) { throw Notice(message: problem) }
        var copy = settings
        copy.smartTarget = false
        copy.source = pair.source
        copy.target = pair.target
        copy.translationService = previous.usesSystemReader ? .system : .api
        // A reader never uploads the screenshot. Visual translations can be
        // retranslated from real local OCR only.
        copy.mode = previous.mode == .quick ? .quick : .professional
        copy.imageOverlay = previous.module == .image || previous.blocks?.contains { $0.sourceBox != nil } == true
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

    @MainActor
    func run(store: SettingsStore, pipeline: TranslationPipeline = TranslationPipeline(), cache: TranslationCache = .shared) async throws -> Outcome {
        let start = Date()
        let settings = try snapshot(store.settings)
        if pair.source == .automatic && previous.sourceChoice?.targetLanguage != nil,
           LanguageIdentification.identify(previous.original, origin: .external) == .supported(pair.target) {
            throw SameLanguage()
        }
        let key = previous.usesSystemReader ? nil : try store.credentials().1
        try Task.checkCancellation()
        var recognized: OCRResult?
        var incomplete = false
        if let image, pair.needsRecognition(previous, hasImage: true) {
            var reading = settings
            if previous.module == .image { reading.mode = .professional }
            do {
                let candidate = try await pipeline.recognize(image, settings: reading, direction: direction)
                if Self.shouldRetainSource(old: previous.original, candidate: candidate.text) {
                    incomplete = true
                } else { recognized = candidate }
            } catch TranslationError.noText {
                incomplete = true
            }
        }
        try Task.checkCancellation()
        let text = try TextPreparation.validated(recognized?.text ?? previous.original)
        let plainPartial = previous.hasMissingRows && previous.blocks?.contains { $0.untranslatedCells != nil } != true
        let oldBlocks = plainPartial ? [] : TranslationReview.sourceBlocks(in: previous)
        let blocks = recognized?.blocks ?? (oldBlocks.count == previous.blocks?.count ? oldBlocks : [])
        let reading = blocks.isEmpty ? nil : blocks
        var warning: String?
        if pair.source == .automatic {
            warning = try LanguageIdentification.check(text, origin: .external, enabled: settings.enabledLanguages)
            if case .supported(let language)? = LanguageIdentification.identify(text, origin: .external),
               language == pair.target { throw SameLanguage() }
        }
        if incomplete {
            warning = LanguageIdentification.joined(warning, "新语言识字不完整，已保留上次原文重译，请对照核对。")
        }
        if recognized?.lowConfidence ?? (previous.uncertainOCR == true && !previous.preservesReaderText) {
            warning = LanguageIdentification.joined(warning, "部分文字不清晰，请对照原文核对。")
        }
        let elapsed = recognized.map { $0.recognitionSeconds + $0.refinementSeconds } ?? previous.recognitionSeconds
        guard let key else {
            let request = SystemTranslationRequest(id: UUID(), text: text, settings: settings, started: start,
                warning: warning, recognitionSeconds: elapsed, cacheGeneration: await cache.generationToken(), readingBlocks: reading,
                previous: previous.hasMissingRows && previous.sourceChoice == pair.source &&
                    previous.resolvedTarget == pair.target && previous.original == text ? previous.blocks : nil,
                preparePack: previous.needsLanguagePack && previous.sourceChoice == pair.source && previous.resolvedTarget == pair.target,
                suspectAmounts: recognized?.suspectAmounts ?? [])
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
        value.uncertainOCR = recognized?.lowConfidence
        value.markAmounts(recognized?.suspectAmounts ?? [])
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
        value.markAmounts(request.suspectAmounts)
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
        if previous.preservesReaderText { result.hasReviewedSource = true }
        if result.original == previous.original {
            if pair.source == .automatic { result.sourceLanguages = previous.sourceLanguages }
            result.rawOCR = previous.rawOCR
            if previous.warning?.contains(TranslationResult.amountWarning) == true {
                result.warning = LanguageIdentification.joined(result.warning, TranslationResult.amountWarning)
            }
            result.markAmounts((previous.blocks ?? []).filter { $0.checkAmount == true }.compactMap(\.sourceBox))
            result.uncertainOCR = result.uncertainOCR ?? previous.uncertainOCR
        }
        return result
    }
}

extension SystemTranslationRequest {
    func cardCacheKey(fromImage: Bool) throws -> String {
        var identity = settings
        if !LocalWork(text, blocks: readingBlocks).requests.isEmpty {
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

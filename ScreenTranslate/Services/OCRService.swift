import Foundation
import Vision
import ImageIO
import NaturalLanguage
import CoreGraphics
import CoreImage

struct OCRResult {
    var text: String
    var languages: String
    var lowConfidence: Bool
    var rawText: String = ""
    var filteredLineCount: Int = 0
    var blocks: [ReadingBlock] = []
    var refinementAttempts: Int = 0
    var recoveredLineCount: Int = 0
    var lines: [RecognizedLine] = []
    /// For each block, the lines it was read from. Empty for vertical pages.
    var blockLines: [[Int]] = []
    var reviewItems: [OCRReviewItem] = []
    var recognitionSeconds: TimeInterval = 0
    var refinementSeconds: TimeInterval = 0
    var usedCache = false
    var reviewTimedOut = false
    var suspectAmounts: [OCRTextBox] {
        reviewItems.filter { $0.reasons.contains("金额或货币符号") }.map(\.box)
    }

    func applyNotices(to value: inout TranslationResult) {
        value.uncertainOCR = lowConfidence
        if !rawText.isEmpty && rawText != text { value.rawOCR = rawText }
        let note = reviewTimedOut ? TranslationResult.reviewTimedOutNote :
            (lowConfidence ? TranslationResult.lowConfidenceNote : nil)
        value.warning = LanguageIdentification.joined(value.warning, note)
        value.markAmounts(suspectAmounts)
    }

    func reviewing(_ corrections: [Int: String]) -> OCRResult {
        var value = self
        for (index, text) in corrections where value.lines.indices.contains(index) {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            value.lines[index].text = clean
            value.reviewItems.removeAll { $0.id == index }
        }
        if value.blockLines.count == value.blocks.count, !value.blocks.isEmpty {
            // Corrected words stay where the screen has them.
            for (index, members) in value.blockLines.enumerated() where members.contains(where: { corrections[$0] != nil }) {
                value.blocks[index].text = ScreenArrangement.joined(members.map { value.lines[$0].text })
            }
            value.text = ScreenArrangement.plainText(value.blocks)
        } else {
            value.text = OCRLayout.assemble(value.lines)
            value.blocks = OCRLayout.readingBlocks(value.lines)
        }
        value.lowConfidence = !value.reviewItems.isEmpty || !OCRFieldReview.regions(in: value.lines).isEmpty
        return value
    }
}

struct OCRService {
    func recognize(_ data: Data, source: SourceLanguage = .automatic, customWords: [String] = [], cleanScreenText: Bool = true, mode: TranslationMode = .professional, direction: OCRTextDirection = .automatic, enabled: [TargetLanguage] = TargetLanguage.defaultEnabled) async throws -> OCRResult {
        guard data.count <= 25 * 1_024 * 1_024 else { throw TranslationError.imageTooLarge }
        // Vision is synchronous; keep it off the UI and App Intent presentation thread.
        guard let first = try await VisionWork.run(optional: false, timeout: .seconds(120), work: {
            try Self.firstPass(data, source: source, customWords: customWords, mode: mode, direction: direction, enabled: enabled)
        }) else { throw TranslationError.recognitionTimeout }
        try Task.checkCancellation()
        if mode == .visual { return try Self.finish(first, cleanScreenText: cleanScreenText, review: false) }
        // A synchronous Vision call may outlive the soft per-line budget. Never
        // hold the caller hostage to an optional crop, or publish its late reply.
        let refined = try await Self.optionalReview(timeout: .seconds(15)) {
            try Self.finish(first, cleanScreenText: cleanScreenText, review: true)
        }
        if let refined { return refined }
        try Task.checkCancellation()
        var fallback = try Self.finish(first, cleanScreenText: cleanScreenText, review: false)
        fallback.lowConfidence = true
        fallback.reviewTimedOut = true
        return fallback
    }

    static func optionalReview<T: Sendable>(timeout: Duration, work: @escaping @Sendable () throws -> T) async throws -> T? {
        try await VisionWork.run(optional: true, timeout: timeout, work: work)
    }

    /// One quick reading with every language Vision knows, only to tell which
    /// language a screenshot is in. Its text is never translated.
    func probe(_ data: Data) async throws -> String {
        let value = try await Self.optionalReview(timeout: .seconds(10)) { () throws -> String in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    // Enough to tell the language, and much quicker than the full picture.
                    kCGImageSourceThumbnailMaxPixelSize: 1_600] as CFDictionary) else { throw TranslationError.invalidImage }
            try Task.checkCancellation()
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.automaticallyDetectsLanguage = true
            let supported = try request.supportedRecognitionLanguages()
            request.recognitionLanguages = SourceLanguage.probeRecognitionLanguages.filter { supported.contains($0) }
            request.minimumTextHeight = 0.004
            try VisionWork.perform(request, image: image)
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }
        return value ?? ""
    }

    private struct LabelCrop: Sendable {
        let line: Int
        let range: NSRange
        let pixels: CGRect
    }

    private struct FirstPass: Sendable {
        let image: CGImage
        let lines: [RecognizedLine]
        let labels: [LabelCrop]
        let language: SourceLanguage
        let mode: TranslationMode
        let recognitionWords: [String]
        let enabled: [TargetLanguage]
        let seconds: TimeInterval
    }

    private static func firstPass(_ data: Data, source language: SourceLanguage, customWords: [String],
                                  mode: TranslationMode, direction: OCRTextDirection, enabled: [TargetLanguage]) throws -> FirstPass {
        let started = ProcessInfo.processInfo.systemUptime
        try Task.checkCancellation()
        let japaneseWords = language == .japanese || language == .automatic ? JapaneseText.recognitionWords : []
        // User terminology has priority. These are exact Japanese UI/menu terms,
        // not substitutions for visually ambiguous characters or numbers.
        let recognitionWords = Array((customWords + japaneseWords).prefix(100))
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue * height.doubleValue <= 100_000_000 else {
            throw TranslationError.invalidImage
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(height.doubleValue, width.doubleValue) / max(min(width.doubleValue, height.doubleValue), 1) > 2.5 ? 8_192 : (mode == .quick ? 2_560 : 4_096),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw TranslationError.invalidImage
        }
        var lines: [RecognizedLine] = []
        var labels: [LabelCrop] = []
        let tileHeight = 3_072
        let overlap = 256
        var offset = 0
        while offset < image.height {
            try Task.checkCancellation()
            let count = min(tileHeight, image.height - offset)
            guard let tile = image.cropping(to: CGRect(x: 0, y: offset, width: image.width, height: count)) else {
                throw TranslationError.invalidImage
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = mode != .quick
            request.automaticallyDetectsLanguage = language == .automatic
            let supported = try request.supportedRecognitionLanguages()
            request.recognitionLanguages = language.recognitionLanguages(enabled: enabled).filter { supported.contains($0) }
            request.customWords = recognitionWords
            request.minimumTextHeight = 0.002
            try VisionWork.perform(request, image: tile)
            try Task.checkCancellation()
            for observation in request.results ?? [] {
                guard let candidate = observation.topCandidates(1).first else { continue }
                let box = observation.boundingBox
                let centerFromTop = (1 - box.midY) * Double(count)
                // Each overlapping band has one owner, so repeated real text is preserved
                // while a line recognized in two adjacent tiles is emitted only once.
                if offset > 0 && centerFromTop < Double(overlap / 2) { continue }
                if offset + count < image.height && centerFromTop >= Double(count - overlap / 2) { continue }
                let globalY = (Double(image.height - offset - count) + box.minY * Double(count)) / Double(image.height)
                var line = RecognizedLine(text: candidate.string, x: box.minX, y: globalY,
                    width: box.width, height: box.height * Double(count) / Double(image.height), confidence: candidate.confidence)
                if let range = OCRDateReview.range(in: candidate.string), let observation = try? candidate.boundingBox(for: range) {
                    let date = observation.boundingBox
                    line.dateBox = OCRTextBox(x: date.minX,
                        y: (Double(image.height - offset - count) + date.minY * Double(count)) / Double(image.height),
                        width: date.width, height: date.height * Double(count) / Double(image.height))
                }
                if let range = OCRCurrencyReview.range(in: candidate.string), let observation = try? candidate.boundingBox(for: range) {
                    let amount = observation.boundingBox
                    line.currencyBox = OCRTextBox(x: amount.minX,
                        y: (Double(image.height - offset - count) + amount.minY * Double(count)) / Double(image.height),
                        width: amount.width, height: amount.height * Double(count) / Double(image.height))
                }
                if let range = OCRScriptReview.bilingualRange(in: candidate.string), let observation = try? candidate.boundingBox(for: range) {
                    let script = observation.boundingBox
                    line.scriptBox = OCRTextBox(x: script.minX,
                        y: (Double(image.height - offset - count) + script.minY * Double(count)) / Double(image.height),
                        width: script.width, height: script.height * Double(count) / Double(image.height))
                }
                line.alternatives = observation.topCandidates(3).map(\.string)
                if mode == .professional, direction != .vertical {
                    line.commandBoxes = OCRScriptReview.commandRanges(in: line.text).map { range in
                        guard let b = try? candidate.boundingBox(for: range)?.boundingBox else { return nil }
                        return OCRTextBox(x: b.minX,
                            y: (Double(image.height - offset - count) + b.minY * Double(count)) / Double(image.height),
                            width: b.width, height: b.height * Double(count) / Double(image.height))
                    }
                }
                if language == .automatic, mode == .professional, direction != .vertical {
                    for range in OCRScriptReview.chineseLabelRanges(line) {
                        guard let label = try? candidate.boundingBox(for: range)?.boundingBox else { continue }
                        let pixels = CGRect(x: label.minX * Double(image.width), y: (1 - label.maxY) * Double(count) + Double(offset),
                                            width: label.width * Double(image.width), height: label.height * Double(count))
                        labels.append(LabelCrop(line: lines.count, range: NSRange(range, in: line.text), pixels: pixels))
                    }
                }
                // Icons read as signs at either end are not part of the text.
                let words = ScreenArrangement.trimmed(candidate.string)
                if words != candidate.string, let range = candidate.string.range(of: words),
                   let observation = try? candidate.boundingBox(for: range) {
                    line.textBox = OCRTextBox(x: observation.boundingBox.minX, y: globalY, width: observation.boundingBox.width, height: line.height)
                }
                let rise = Double(observation.topRight.y - observation.topLeft.y) * Double(count)
                let run = Double(observation.topRight.x - observation.topLeft.x) * Double(image.width)
                if run > 0 { line.slope = rise / run }
                lines.append(line)
            }
            if offset + count == image.height { break }
            offset += tileHeight - overlap
        }
        // 快速 (2.2) reads once: vertical columns only when asked for.
        let lookForColumns = direction == .vertical
            || (mode != .quick && direction != .horizontal && (language == .japanese || language == .automatic))
        if lookForColumns {
            var languages = language.recognitionLanguages(enabled: enabled)
            if language == .automatic, languages.contains("ja-JP") {
                languages = ["ja-JP"] + languages.filter { $0 != "ja-JP" }
            }
            let vertical = try VerticalOCR.recognize(image, forced: direction == .vertical,
                limit: mode == .quick ? 4 : 16, languages: languages, firstPass: lines)
            if !vertical.isEmpty {
                lines.removeAll { line in
                    let overlap = vertical.reduce(0.0) { total, column in
                        let w = max(0, min(line.x + line.width, column.x + column.width) - max(line.x, column.x))
                        let h = max(0, min(line.y + line.height, column.y + column.height) - max(line.y, column.y))
                        return total + w * h
                    }
                    return overlap / max(0.000001, line.width * line.height) > 0.55
                }
                lines.append(contentsOf: vertical)
            }
        }
        return FirstPass(image: image, lines: lines, labels: labels, language: language, mode: mode, recognitionWords: recognitionWords,
                         enabled: enabled, seconds: ProcessInfo.processInfo.systemUptime - started)
    }

    private static func finish(_ first: FirstPass, cleanScreenText: Bool, review: Bool) throws -> OCRResult {
        var lines = first.lines
        let image = first.image, language = first.language, mode = first.mode
        let recognitionWords = first.recognitionWords, enabled = first.enabled
        let recognitionSeconds = first.seconds
        let refinementStarted = ProcessInfo.processInfo.systemUptime
        // Limit general retries by elapsed time. Up to four visibly broken
        // dates, scripts or currency glyphs get two pixel readings even when a
        // slow device exhausts that soft budget; each crop is separately capped.
        // Every remaining first-pass line stays available for manual review.
        // 2.2: a phone reads in well under a second, and the old floor of 1.5
        // seconds of retries was most of the wait.
        // 2.3: the AI part's general retries stop sooner (at most 1.2 s, was
        // 2 s); the four most critical lines are still read again regardless.
        let refinementBudget = mode == .quick ? 0.8 : min(1.2, max(0.5, recognitionSeconds * 0.5))
        let rawText = OCRLayout.assemble(lines, aspect: Double(image.height) / Double(image.width))
        var attempts = 0, recovered = 0
        // Local ink only. This also runs on the single-pass and timeout
        // paths, where another Vision request cannot be assumed to finish.
        OCRIsolatedGlyphs.quantities(in: &lines, image: image)
        let japaneseContext = language == .japanese || (language == .automatic && lines.filter { JapaneseText.kanaCount($0.text) >= 2 }.count >= 2)
        // 快速 reads once, apart from one small crop when a number is missing
        // beside its label. Professional mode reviews at most eight local regions overall.
        if review && (mode == .professional || mode == .quick) {
            var reviewedFieldIndices = Set<Int>()
            var reviewedLineIndices = Set<Int>()
            func reviewLine(_ index: Int) throws {
                try Task.checkCancellation()
                attempts += 1; reviewedLineIndices.insert(index)
                do {
                    if let improved = try refine(lines[index], image: image, language: language, customWords: recognitionWords, japaneseContext: japaneseContext, enabled: enabled) {
                        lines[index] = improved; recovered += 1
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { /* An optional retry must not discard successful first-pass OCR. */ }
            }
            // A slow missing-field probe must not consume the whole budget before
            // an obviously broken deadline or script gets its first review.
            let critical = lines.indices.filter { mode == .professional && !lines[$0].vertical
                && OCRRefinementPolicy.priority(lines[$0], in: lines, japaneseContext: japaneseContext) < 3 }
                .sorted {
                    let lhs = OCRRefinementPolicy.priority(lines[$0], in: lines, japaneseContext: japaneseContext)
                    let rhs = OCRRefinementPolicy.priority(lines[$1], in: lines, japaneseContext: japaneseContext)
                    return lhs == rhs ? $0 < $1 : lhs < rhs
                }
            for index in critical.prefix(4) {
                try reviewLine(index)
            }
            for box in OCRFieldReview.regions(in: lines).prefix(mode == .quick ? 1 : 2) {
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime - refinementStarted < refinementBudget else { break }
                attempts += 1
                do {
                    if let value = try recoverField(box, image: image, language: language, customWords: recognitionWords, japaneseContext: japaneseContext, enabled: enabled) {
                        reviewedFieldIndices.insert(lines.count)
                        lines.append(value); recovered += 1
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { /* Empty or unrecognisable fields remain empty. */ }
            }
            if !first.labels.isEmpty, OCRScriptReview.hasChineseContext(first.lines) {
                // A vertical pass can renumber lines. hasChineseContext rejects
                // those pages. Leave date and price reviews alone as well.
                let labels = first.labels.filter { !reviewedLineIndices.contains($0.line) }.prefix(min(4, 8 - attempts))
                let crops = labels.compactMap { label -> (LabelCrop, CGImage)? in
                    let rect = label.pixels
                    let padded = rect.insetBy(dx: -max(4, rect.height * 0.12), dy: -max(4, rect.height * 0.30))
                        .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
                    guard padded.width <= 800, padded.height <= 180, let crop = image.cropping(to: padded) else { return nil }
                    return (label, crop)
                }
                attempts += crops.count
                do {
                    let firstRead = try readChineseLabels(crops.map(\.1), scale: 2)
                    let secondRead = try readChineseLabels(crops.map(\.1), scale: 3)
                    var byLine: [Int: [OCRScriptReview.LabelReadings]] = [:]
                    for (slot, pair) in crops.enumerated() {
                        guard let a = firstRead[slot], let b = secondRead[slot] else { continue }
                        byLine[pair.0.line, default: []].append((pair.0.range, a, b))
                    }
                    for (index, labels) in byLine {
                        let updated = OCRScriptReview.reviewingChineseLabels(lines[index], labels) { range, original, candidate in
                            guard let label = crops.first(where: { $0.0.line == index && $0.0.range == range }) else { return false }
                            return OCRIsolatedGlyphs.confirmsLabel(original: original, candidate: candidate,
                                                                   image: image, in: label.0.pixels)
                        }
                        if updated.text != lines[index].text && reviewedLineIndices.insert(index).inserted { recovered += 1 }
                        lines[index] = updated
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { /* Optional local reads cannot invalidate first-pass text. */ }
            }
            let candidates = lines.indices.filter { mode == .professional && !lines[$0].vertical && !reviewedFieldIndices.contains($0) && !reviewedLineIndices.contains($0)
                && (OCRRefinementPolicy.needsReview(lines[$0], imageHeight: image.height)
                    || OCRCurrencyReview.needsReview(lines[$0], in: lines)
                    || (japaneseContext && OCRScriptReview.needsReview(lines[$0].text))) }
                .sorted {
                    let lhs = OCRRefinementPolicy.priority(lines[$0], in: lines, japaneseContext: japaneseContext)
                    let rhs = OCRRefinementPolicy.priority(lines[$1], in: lines, japaneseContext: japaneseContext)
                    return lhs != rhs ? lhs < rhs : lines[$0].confidence < lines[$1].confidence
                }.prefix(8 - attempts)
            for index in candidates {
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime - refinementStarted < refinementBudget else { break }
                try reviewLine(index)
            }
        }
        try Task.checkCancellation()
        for index in lines.indices {
            if japaneseContext && language == .automatic {
                OCRIsolatedGlyphs.reviewName(&lines[index], image: image)
            }
            OCRIsolatedGlyphs.reviewClosingQuote(&lines[index], image: image)
            OCRIsolatedGlyphs.reviewFilename(&lines[index], image: image)
        }
        OCRBulletRecovery.restore(in: &lines, image: image)
        let aspect = Double(image.height) / Double(image.width)
        var selected = cleanScreenText ? OCRLayout.readableLines(lines, aspectRatio: aspect) : lines
        var blocks: [ReadingBlock] = [], blockLines: [[Int]] = []
        if selected.contains(where: \.vertical) {
            blocks = OCRLayout.readingBlocks(selected)
        } else {
            let pixels = ScreenPixels(image)
            func arrange() { (blocks, blockLines) = ScreenArrangement.blocks(selected, aspect: aspect, pixels: pixels, clean: cleanScreenText) }
            arrange()
            let count = selected.count
            if OCRIsolatedGlyphs.code(in: &selected, image: image, blocks: blocks, members: blockLines) {
                lines.append(contentsOf: selected.dropFirst(count))
                arrange()
            }
            if review, mode == .professional, blocks.first?.place?.page != .code {
                var changed = false
                for i in selected.indices where !selected[i].commandBoxes.isEmpty && attempts < 8 {
                    let source = selected[i].text
                    let matches = OCRScriptReview.commandRanges(in: source)
                    guard !matches.isEmpty, matches.count == selected[i].commandBoxes.count else { continue }
                    var confirmed = 0
                    for (range, box) in zip(matches, selected[i].commandBoxes).reversed() {
                        try Task.checkCancellation()
                        guard attempts < 8, let box, box.isValid else { continue }
                        let rect = CGRect(x: box.x * Double(image.width), y: (1 - box.y - box.height) * Double(image.height),
                                          width: box.width * Double(image.width), height: box.height * Double(image.height))
                        attempts += 1
                        do {
                            let original = String(source[range])
                            guard let verified = try OCRIsolatedGlyphs.inlineCommand(original, image: image, in: rect,
                                joinedLeft: ScreenArrangement.isCJK(source[..<range.lowerBound].last),
                                joinedRight: ScreenArrangement.isCJK(source[range.upperBound...].first), readings: readCommand)
                            else { continue }
                            confirmed += 1
                            if verified != original {
                                selected[i].text.replaceSubrange(range, with: verified)
                                changed = true
                            }
                        } catch is CancellationError { throw CancellationError() }
                        catch { /* Keep the first pass and its explicit command review item. */ }
                    }
                    selected[i].commandsVerified = confirmed == matches.count
                    if selected[i].text != source {
                        if !selected[i].alternatives.contains(source) { selected[i].alternatives.append(source) }
                        recovered += 1
                    }
                }
                if changed { arrange() }
            }
            // One icon of an evenly spaced bar without its name: look there again.
            if review, let gap = ScreenArrangement.missingCell(blocks, aspect: aspect) {
                attempts += 1
                do {
                    if let found = try recoverCell(gap, image: image, language: language, enabled: enabled) {
                        lines.append(found); selected.append(found); recovered += 1
                        arrange()
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { /* The bar stays as it was read. */ }
            }
        }
        let text = blockLines.isEmpty ? OCRLayout.assemble(selected) : ScreenArrangement.plainText(blocks)
        guard !text.isEmpty else { throw TranslationError.noText }
        let reviews = OCRReview.items(selected, imageWidth: image.width, imageHeight: image.height, japanese: japaneseContext)
        return OCRResult(text: text, languages: language == .automatic ? LanguageDetector.describe(text) : language.title,
                         lowConfidence: !OCRFieldReview.regions(in: selected).isEmpty || !reviews.isEmpty, rawText: rawText,
                         filteredLineCount: lines.count - selected.count, blocks: blocks,
                         refinementAttempts: attempts, recoveredLineCount: recovered, lines: selected, blockLines: blockLines, reviewItems: reviews,
                         recognitionSeconds: recognitionSeconds,
                         refinementSeconds: ProcessInfo.processInfo.systemUptime - refinementStarted)
    }

    /// Pale letters on a colour can be lost in one mix of the three colours and
    /// plain in another, so each is read by itself.
    private static func recoverCell(_ cell: ScreenArrangement.Cell, image: CGImage, language: SourceLanguage,
                                    enabled: [TargetLanguage]) throws -> RecognizedLine? {
        let w = Double(image.width), h = Double(image.height), box = cell.box
        let rect = CGRect(x: box.x * w, y: (1 - box.y - box.height) * h, width: box.width * w, height: box.height * h)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard rect.width >= 8, rect.height >= 8, let crop = image.cropping(to: rect) else { return nil }
        let scale = min(4, 1_600 / max(rect.width, rect.height))
        var best: RecognizedLine?
        for channel in 0..<3 {
            try Task.checkCancellation()
            var weights = [CGFloat](repeating: 0, count: 4); weights[channel] = 1
            let vector = CIVector(values: weights, count: 4)
            let gray = CIImage(cgImage: crop).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": vector, "inputGVector": vector, "inputBVector": vector])
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let enlarged = VisionWork.context.createCGImage(gray, from: gray.extent) else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
            let supported = try request.supportedRecognitionLanguages()
            request.recognitionLanguages = language.recognitionLanguages(enabled: enabled).filter { supported.contains($0) }
            request.automaticallyDetectsLanguage = language == .automatic
            try VisionWork.perform(request, image: enlarged)
            for observation in request.results ?? [] {
                guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.5 else { continue }
                let found = observation.boundingBox
                let line = RecognizedLine(text: candidate.string, x: (rect.minX + found.minX * rect.width) / w,
                    y: (h - rect.maxY + found.minY * rect.height) / h, width: found.width * rect.width / w,
                    height: found.height * rect.height / h, confidence: candidate.confidence)
                // A name like the others beside it, on their line.
                guard candidate.string.filter(\.isLetter).count >= 2, (0.6...1.7).contains(line.height / cell.height),
                      abs(line.y + line.height / 2 - cell.middle) < cell.height * 0.8 else { continue }
                if line.confidence > best?.confidence ?? 0 { best = line }
            }
        }
        return best
    }

    private static func recoverField(_ box: OCRTextBox, image: CGImage, language: SourceLanguage,
                                     customWords: [String], japaneseContext: Bool, enabled: [TargetLanguage]) throws -> RecognizedLine? {
        let w = Double(image.width), h = Double(image.height)
        let rect = CGRect(x: box.x * w, y: (1 - box.y - box.height) * h,
                          width: box.width * w, height: box.height * h)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard let crop = image.cropping(to: rect), crop.width * 3 <= 2_400 else { return nil }
        // Isolated white-on-dark short values can be missed by Vision's text
        // detector. Invert only that small region, preserving the source pixels.
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            if let probe = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                probe.interpolationQuality = .high
                probe.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
        }
        let luminance = (Double(pixel[0]) * 0.2126 + Double(pixel[1]) * 0.7152 + Double(pixel[2]) * 0.0722) / 255
        let prepared: CGImage
        if luminance < 0.35, let inverted = VisionWork.context.createCGImage(
            CIImage(cgImage: crop).applyingFilter("CIColorInvert"), from: CGRect(x: 0, y: 0, width: crop.width, height: crop.height)) {
            prepared = inverted
        } else { prepared = crop }
        func read(scale: Int) throws -> (text: String, confidence: Float, bounds: CGRect)? {
            guard let context = CGContext(data: nil, width: prepared.width * scale, height: prepared.height * scale,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(prepared, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            guard let enlarged = context.makeImage() else { return nil }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
            request.automaticallyDetectsLanguage = false
            let supported = try request.supportedRecognitionLanguages()
            request.recognitionLanguages = (japaneseContext ? ["ja-JP", "en-US"] : language.recognitionLanguages(enabled: enabled))
                .filter { supported.contains($0) }
            request.customWords = customWords; request.minimumTextHeight = 0.001
            try VisionWork.perform(request, image: enlarged); try Task.checkCancellation()
            let observations = (request.results ?? []).filter { abs($0.boundingBox.midY - 0.5) < 0.28 }
                .sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            guard !observations.isEmpty else { return nil }
            let candidates = observations.compactMap { $0.topCandidates(1).first }
            let confidence = candidates.map(\.confidence).min() ?? 0
            // Vision assigns 0.5 to some clear, isolated two-character Japanese
            // values. Agreement, numeric syntax and matching pixel positions are
            // required; keep the lower confidence so the app still offers retry.
            guard candidates.count == observations.count, confidence >= 0.5 else { return nil }
            let bounds = observations.reduce(CGRect.null) { $0.union($1.boundingBox) }
            return (candidates.map(\.string).joined(separator: " "), confidence, bounds)
        }
        guard let first = try read(scale: 2), let second = try read(scale: 3),
              let value = OCRFieldReview.agreedValue(first.text, second.text),
              abs(first.bounds.midX - second.bounds.midX) < 0.08,
              abs(first.bounds.midY - second.bounds.midY) < 0.12 else { return nil }
        let bounds = first.bounds
        return RecognizedLine(text: value, x: (rect.minX + bounds.minX * rect.width) / w,
            y: (h - rect.maxY + bounds.minY * rect.height) / h,
            width: bounds.width * rect.width / w, height: bounds.height * rect.height / h,
            confidence: min(first.confidence, second.confidence))
    }

    private static func refine(_ line: RecognizedLine, image: CGImage, language: SourceLanguage,
                               customWords: [String], japaneseContext: Bool, enabled: [TargetLanguage]) throws -> RecognizedLine? {
        let w = Double(image.width), h = Double(image.height)
        let bounds = CGRect(x: line.x * w, y: (1 - line.y - line.height) * h,
                            width: line.width * w, height: line.height * h)
        let rect = bounds.insetBy(dx: -max(6, bounds.height * 0.25), dy: -max(4, bounds.height * 0.35))
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard let crop = image.cropping(to: rect) else { return nil }
        if japaneseContext, let box = line.scriptBox, let range = OCRScriptReview.bilingualRange(in: line.text) {
            let scriptBounds = CGRect(x: box.x * w, y: (1 - box.y - box.height) * h, width: box.width * w, height: box.height * h)
            let scriptRect = scriptBounds.insetBy(dx: -max(4, scriptBounds.height * 0.15), dy: -max(4, scriptBounds.height * 0.3))
                .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
            if let scriptCrop = image.cropping(to: scriptRect), scriptCrop.width * 3 <= 2_400,
               let first = try readJapanese(scriptCrop, scale: 2), let second = try readJapanese(scriptCrop, scale: 3),
               let value = OCRScriptReview.replacement(original: line.text,
                    first: line.text.replacingCharacters(in: range, with: first.text),
                    second: line.text.replacingCharacters(in: range, with: second.text)) {
                var reviewed = line; reviewed.text = value; reviewed.confidence = min(first.confidence, second.confidence)
                return reviewed
            }
        }
        if let box = line.currencyBox {
            let amountBounds = CGRect(x: box.x * w, y: (1 - box.y - box.height) * h, width: box.width * w, height: box.height * h)
            let amountRect = amountBounds.insetBy(dx: -max(5, amountBounds.height * 0.25), dy: -max(4, amountBounds.height * 0.4))
                .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
            if let amountCrop = image.cropping(to: amountRect), amountCrop.width * 3 <= 2_400 {
                let prepared = darkTextCrop(amountCrop)
                let first = try readJapanese(prepared, scale: 2), second = try readJapanese(prepared, scale: 3)
                if let first, let second,
                   let value = OCRCurrencyReview.replacement(original: line.text, first: first.text, second: second.text) {
                    var reviewed = line; reviewed.text = value
                    reviewed.confidence = min(first.confidence, second.confidence)
                    return reviewed
                }
            }
        }
        if japaneseContext && OCRScriptReview.needsReview(line.text), crop.width * 3 <= 2_400 {
            let first = try readJapanese(crop, scale: 2), second = try readJapanese(crop, scale: 3)
            if let first, let second,
               let value = OCRScriptReview.replacement(original: line.text, first: first.text, second: second.text) {
                var reviewed = line; reviewed.text = value; reviewed.confidence = min(first.confidence, second.confidence)
                return reviewed
            }
        }
        let dateCrop: CGImage?
        if let box = line.dateBox {
            let dateBounds = CGRect(x: box.x * w, y: (1 - box.y - box.height) * h, width: box.width * w, height: box.height * h)
            let dateRect = dateBounds.insetBy(dx: -max(4, dateBounds.height * 0.15), dy: -max(4, dateBounds.height * 0.35))
                .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
            dateCrop = image.cropping(to: dateRect)
        } else { dateCrop = nil }
        if OCRDateReview.range(in: line.text) != nil {
            if let dateCrop {
                let first = try readDate(dateCrop, scale: 2), second = try readDate(dateCrop, scale: 3)
                if let first, let second,
                   let text = OCRDateReview.replacement(original: line.text, first: first.text, second: second.text) {
                    var reviewed = line; reviewed.text = text; reviewed.confidence = min(first.confidence, second.confidence)
                    return reviewed
                }
            }
        }
        let scale: Double = min(4.0, max(2.0, 42.0 / max(1.0, Double(bounds.height))), 2400.0 / Double(max(crop.width, crop.height)))
        guard scale > 1, let context = CGContext(data: nil, width: Int(Double(crop.width) * scale),
            height: Int(Double(crop.height) * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let enlarged = context.makeImage() else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = language == .automatic
        let supported = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = language.recognitionLanguages(enabled: enabled).filter { supported.contains($0) }
        request.customWords = Array(customWords.prefix(100)); request.minimumTextHeight = 0.001
        try VisionWork.perform(request, image: enlarged)
        try Task.checkCancellation()
        let expected = 1 - (bounds.midY - rect.minY) / rect.height
        let found = (request.results ?? []).filter { abs($0.boundingBox.midY - expected) < 0.25 }
            .sorted { $0.boundingBox.minX < $1.boundingBox.minX }.compactMap { $0.topCandidates(1).first }
        guard !found.isEmpty else { return nil }
        let text = found.map(\.string).joined(separator: " ")
        let confidence = found.map(\.confidence).min() ?? 0
        guard OCRRefinementPolicy.accepts(original: line, replacement: text, confidence: confidence) else { return nil }
        var updated = line; updated.text = text; updated.confidence = confidence
        return updated
    }

    private static func darkTextCrop(_ crop: CGImage) -> CGImage {
        var sample = [UInt8](repeating: 0, count: 4)
        sample.withUnsafeMutableBytes { bytes in
            if let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
        }
        let luminance = (Double(sample[0]) * 0.2126 + Double(sample[1]) * 0.7152 + Double(sample[2]) * 0.0722) / 255
        guard luminance < 0.35 else { return crop }
        return VisionWork.context.createCGImage(
            CIImage(cgImage: crop).applyingFilter("CIColorInvert"), from: CGRect(x: 0, y: 0, width: crop.width, height: crop.height)) ?? crop
    }

    private static func readDate(_ crop: CGImage, scale: Int) throws -> (text: String, confidence: Float)? {
        // Two pixel scales must fit the budget; repeating an identical capped
        // image would not supply the requested second reading.
        guard crop.width * scale <= 2_400,
              let context = CGContext(data: nil, width: crop.width * scale, height: crop.height * scale,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let image = context.makeImage() else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]; request.minimumTextHeight = 0.001
        try VisionWork.perform(request, image: image); try Task.checkCancellation()
        let candidates = (request.results ?? []).filter { abs($0.boundingBox.midY - 0.5) < 0.23 }
            .sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { $0.topCandidates(1).first }
        let confidence = candidates.map(\.confidence).min() ?? 0
        guard confidence >= 0.85 else { return nil }
        return (candidates.map(\.string).joined(separator: " "), confidence)
    }

    /// Keep each short label in its own band. Two requests cover all selected
    /// words, independent of the number of separators or products on screen.
    private static func readChineseLabels(_ crops: [CGImage], scale: Int) throws -> [Int: OCRScriptReview.Reading] {
        guard let width = crops.map(\.width).max(), let height = crops.map(\.height).max() else { return [:] }
        let step = (height + 16) * scale
        guard let context = CGContext(data: nil, width: width * scale, height: step * crops.count,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [:] }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.interpolationQuality = .high
        for (index, crop) in crops.enumerated() {
            let top = index * step + (step - crop.height * scale) / 2
            context.draw(crop, in: CGRect(x: 0, y: top, width: crop.width * scale, height: crop.height * scale))
        }
        guard let image = context.makeImage() else { return [:] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = false
        request.recognitionLanguages = SourceLanguage.chinese.recognitionLanguages
        request.minimumTextHeight = 0.001
        try VisionWork.perform(request, image: image)
        let rows = Dictionary(grouping: request.results ?? []) { Int($0.boundingBox.midY * Double(crops.count)) }
        return rows.compactMapValues { row in
            guard row.count == 1, let candidate = row[0].topCandidates(1).first else { return nil }
            return (candidate.string, candidate.confidence)
        }
    }

    /// Limit recognition to the command. Keep alternatives from both
    /// resamplings, since identical narrow strokes may rank differently.
    private static func readCommand(_ crop: CGImage) throws -> [Set<String>] {
        try [2, 3].map { scale in
            try Task.checkCancellation()
            guard let context = CGContext(data: nil, width: crop.width * scale, height: crop.height * scale,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
            context.interpolationQuality = .high
            context.draw(crop, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            guard let image = context.makeImage() else { return [] }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = ["en-US"]
            request.usesLanguageCorrection = true
            try VisionWork.perform(request, image: image)
            guard let row = request.results?.first, request.results?.count == 1 else { return [] }
            return Set(row.topCandidates(8).map { $0.string.filter { !$0.isWhitespace } })
        }
    }



    private static func readJapanese(_ crop: CGImage, scale: Int) throws -> (text: String, confidence: Float)? {
        guard let context = CGContext(data: nil, width: crop.width * scale, height: crop.height * scale,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let image = context.makeImage() else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = false
        let supported = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = ["ja-JP", "en-US"].filter { supported.contains($0) }
        request.minimumTextHeight = 0.001
        try VisionWork.perform(request, image: image); try Task.checkCancellation()
        let candidates = (request.results ?? []).filter { abs($0.boundingBox.midY - 0.5) < 0.25 }
            .sorted { $0.boundingBox.minX < $1.boundingBox.minX }.compactMap { $0.topCandidates(1).first }
        let confidence = candidates.map(\.confidence).min() ?? 0
        guard confidence >= 0.85 else { return nil }
        return (candidates.map(\.string).joined(separator: " "), confidence)
    }
}

enum LanguageDetector {
    static func describe(_ text: String) -> String {
        var found: [String] = []
        // Use independent recognizers per paragraph; sharing one across tasks is unsafe.
        for paragraph in String(text.prefix(4_000)).components(separatedBy: "\n\n").prefix(12) where paragraph.count >= 2 {
            // Short kana-rich UI labels can be misclassified as unrelated
            // languages by a statistical recognizer. Script is stronger evidence.
            if JapaneseText.kanaCount(paragraph) >= 2 {
                let name = Locale(identifier: "zh-Hans").localizedString(forLanguageCode: "ja") ?? "日语"
                if !found.contains(name) { found.append(name) }
                continue
            }
            // Counts, dates, ID fragments and short brands are not evidence of
            // another language (e.g. AIR SHELL was labelled Indonesian).
            let letters = paragraph.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            guard letters >= 12 else { continue }
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(paragraph)
            if let language = recognizer.dominantLanguage,
               recognizer.languageHypotheses(withMaximum: 1)[language, default: 0] >= 0.7 {
                let name = Locale(identifier: "zh-Hans").localizedString(forLanguageCode: language.rawValue)
                    ?? language.rawValue
                if !found.contains(name) { found.append(name) }
            }
        }
        return found.isEmpty ? "自动识别" : found.prefix(3).joined(separator: " / ")
    }
}

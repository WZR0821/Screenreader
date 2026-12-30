import Foundation
import Combine
import PhotosUI
import SwiftUI
import ImageIO

/// When a streamed reply's first words arrived, for 速度记录.
final class FirstTokenClock: @unchecked Sendable {
    private let lock = NSLock()
    private var started: TimeInterval?
    private var first: TimeInterval?
    func start() { lock.lock(); started = ProcessInfo.processInfo.systemUptime; first = nil; lock.unlock() }
    func mark() { lock.lock(); if first == nil { first = ProcessInfo.processInfo.systemUptime }; lock.unlock() }
    var firstTokenSeconds: TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        guard let started, let first, first >= started else { return nil }
        return first - started
    }
}

@MainActor
final class TranslationViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, recognizing, translating, understanding, preparing
        var title: String {
            switch self { case .idle: return ""; case .loading: return "正在读取图片";
            case .recognizing: return "正在识别文字"; case .translating: return "正在翻译";
            case .understanding: return "正在理解图片"; case .preparing: return "正在准备图片" }
        }
    }
    @Published private(set) var imageRevision = 0
    @Published var text = "" {
        didSet {
            guard text != oldValue, !installingText else { return }
            // An edit supersedes the job even after its first streamed words.
            // Revoke its ID before a queued partial or completion can run.
            if busy { cancel() }
            lastVisual = false; enableSuggestion = nil
            textCameFromOCR = false
            recognizedOCR = nil
            reviewedSourceBlocks = nil
            result = nil; error = nil; ocrWarning = nil
        }
    }
    @Published private(set) var preview: UIImage?
    @Published private(set) var phase = Phase.idle {
        didSet {
            if phase != oldValue { phaseStartedAt = Date() }
            if phase == .idle { isTranslating = false; streamingText = "" }
        }
    }
    @Published private(set) var isTranslating = false
    /// Text received so far from a streamed reply. A preview only: it is
    /// cleared when the job ends and replaced by the validated result.
    @Published private(set) var streamingText = ""
    @Published private(set) var phaseStartedAt = Date()
    @Published private(set) var result: TranslationResult?
    @Published var error: String?
    /// A language that is off and would let this text be translated.
    @Published private(set) var enableSuggestion: TargetLanguage?
    @Published private(set) var imageData: Data?
    @Published private(set) var ocrWarning: String?
    @Published private(set) var startedAt = Date()
    /// The last AI request looked at the picture (看图讲解); 重新翻译 does so again.
    private var lastVisual = false
    private var job: Task<Void, Never>?
    private var jobID = UUID()
    private var textCameFromOCR = false
    private var installingText = false
    private var languageChanges: AnyCancellable?
    private var reviewedSourceBlocks: [ReadingBlock]?
    private var lastOverlayAttempt: UUID?
    @Published private(set) var recognizedOCR: OCRResult?
    @Published var showReview = false
    @Published var textDirection: OCRTextDirection = .automatic {
        didSet { if textDirection != oldValue { resetRecognition() } }
    }
    private let store: SettingsStore
    var pipeline: TranslationPipeline
    var busy: Bool { phase != .idle }

    init(store: SettingsStore, pipeline: TranslationPipeline = TranslationPipeline()) {
        self.store = store
        self.pipeline = pipeline
        // Settings are published synchronously on the main actor. Invalidate
        // here, before SwiftUI's later onChange and before accepting a reply.
        // The picker owns restarting; a settings change alone sends nothing.
        languageChanges = store.$settings.removeDuplicates {
            $0.source == $1.source && $0.target == $1.target && $0.smartTarget == $1.smartTarget
                && $0.keepChineseTarget == $1.keepChineseTarget
                && $0.languagePriority == $1.languagePriority && $0.enabledLanguages == $1.enabledLanguages
        }.dropFirst().sink { [weak self] _ in
            guard let self, self.isTranslating else { return }
            self.invalidateTranslation()
        }
    }

    /// OCR, proofreading and restoring a saved result supply their own
    /// provenance. Only those synchronous assignments bypass the editor.
    private func installText(_ value: String) {
        installingText = true
        defer { installingText = false }
        text = value
    }

    func loadPhoto(_ item: PhotosPickerItem) {
        guard !busy else { return }
        begin(.loading)
        let id = jobID
        job = Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw TranslationError.invalidImage }
                try Task.checkCancellation()
                guard id == jobID else { return }
                try acceptImage(data)
            } catch is CancellationError {} catch { if id == jobID { self.error = error.localizedDescription } }
            if id == jobID { phase = .idle }
        }
    }

    func paste(_ providers: [NSItemProvider], imagesOnly: Bool = false) {
        guard !busy else { return }
        begin(.loading)
        let id = jobID
        job = Task {
            do {
                let content = try await ClipboardInput.load(providers, imagesOnly: imagesOnly)
                try Task.checkCancellation()
                guard id == jobID else { return }
                switch content {
                case .image(let data): try acceptImage(data)
                case .text(let value):
                    lastVisual = false; enableSuggestion = nil
                    imageData = nil; preview = nil; recognizedOCR = nil; textCameFromOCR = false
                    reviewedSourceBlocks = nil
                    ocrWarning = nil; installText(value)
                }
            } catch is CancellationError {} catch { if id == jobID { self.error = error.localizedDescription } }
            if id == jobID { phase = .idle }
        }
    }

    func acceptImage(_ data: Data) throws {
        guard data.count <= 25 * 1_024 * 1_024 else { throw TranslationError.imageTooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let h = props[kCGImagePropertyPixelHeight] as? NSNumber,
              w.doubleValue * h.doubleValue <= 100_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 900
              ] as CFDictionary) else { throw TranslationError.invalidImage }
        recognizedOCR = nil; textCameFromOCR = false
        reviewedSourceBlocks = nil; lastVisual = false
        preview = UIImage(cgImage: image)
        imageData = data; imageRevision &+= 1; enableSuggestion = nil
        result = nil
        installText("")
        ocrWarning = nil
        error = nil
    }

    func recognize() {
        guard let data = imageData, !busy else { return }
        reviewedSourceBlocks = nil
        begin(.recognizing)
        let id = jobID
        let snapshot = store.settings
        let direction = textDirection
        job = Task {
            do {
                // 识字 in the AI part reads as its translation does, without 看图校对.
                var recognized = try await pipeline.readScreenshot(data, settings: snapshot, key: nil, direction: direction,
                                                                   cleanScreenText: false).result
                #if DEBUG
                if DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-ocr-candidate"),
                   !recognized.reviewItems.isEmpty {
                    for index in recognized.reviewItems.indices {
                        recognized.reviewItems[index].alternatives = ["修正候选文字", "另一条候选"]
                    }
                }
                #endif
                try Task.checkCancellation()
                guard id == jobID else { return }
                installText(recognized.text)
                textCameFromOCR = true; recognizedOCR = recognized
                ocrWarning = recognized.lowConfidence ? "部分文字可能识别不准确，请核对后翻译。" : nil
                showReview = !recognized.reviewItems.isEmpty
            } catch is CancellationError {} catch {
                if id == jobID { self.error = error.localizedDescription; enableSuggestion = (error as? TranslationError)?.disabledLanguage }
            }
            if id == jobID { phase = .idle }
        }
    }

    /// The AI part. `visual` is 让 AI 看图 (看图讲解): the model looks at the
    /// picture itself instead of the text read from it.
    func translate(forceRefresh: Bool = false, visual: Bool? = nil) {
        guard !busy else { return }
        let looks = visual ?? lastVisual
        if looks && imageData == nil {
            error = TranslationError.imageRequired.localizedDescription; return
        }
        var snapshot: (AppSettings, String)
        do {
            if imageData == nil || (!looks && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                _ = try TextPreparation.validated(text)
            }
            snapshot = try store.credentials()
        } catch { self.error = error.localizedDescription; return }
        // 看图讲解 is a request, not a saved mode; everything else is laid out
        // by 排版精细度 once the text is known.
        if looks { snapshot.0.mode = .visual } else if snapshot.0.mode == .visual { snapshot.0.mode = .quick }
        lastVisual = looks
        let input = text
        let image = imageData
        let direction = textDirection
        let warning = ocrWarning
        let reviewedBlocks = reviewedSourceBlocks
        let visual = image != nil && snapshot.0.imageMode == .visual
        begin(visual ? .preparing : (input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .recognizing : .translating), retainingResult: true)
        let id = jobID
        let clock = FirstTokenClock()
        let partial: APIClient.PartialHandler = { text in
            clock.mark()
            Task { @MainActor in
                // Updates may arrive out of order; never let the preview shrink.
                guard id == self.jobID, self.busy, text.count >= self.streamingText.count else { return }
                self.streamingText = text
            }
        }
        job = Task {
            do {
                var translated: TranslationResult
                let started = Date()
                if visual, let image {
                    clock.start()
                    translated = try await pipeline.image(image, settings: snapshot.0, key: snapshot.1, direction: direction, progress: { stage in
                        Task { @MainActor in
                            guard id == self.jobID, self.busy else { return }
                            self.phase = stage == .requesting ? .understanding : .preparing
                        }
                    }, onPartial: partial)
                } else if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let image {
                    // Connect to the provider while OCR runs.
                    pipeline.warmUp(snapshot.0)
                    let read = try await pipeline.readScreenshot(image, settings: snapshot.0, key: nil, direction: direction)
                    let recognized = read.result
                    let recognitionSeconds = Date().timeIntervalSince(started)
                    try Task.checkCancellation()
                    guard id == jobID else { return }
                    installText(recognized.text)
                    recognizedOCR = recognized
                    textCameFromOCR = true
                    phase = .translating
                    clock.start()
                    // 2.2: 看图校对 runs beside the translation, not before it.
                    let done = try await pipeline.translateReading(image, recognized: recognized, settings: snapshot.0, key: snapshot.1,
                        forceRefresh: forceRefresh, onPartial: partial)
                    translated = done.result
                    try Task.checkCancellation()
                    guard id == jobID else { return }
                    if done.reading.text != recognized.text { installText(done.reading.text); recognizedOCR = done.reading }
                    ocrWarning = done.reading.lowConfidence && translated.proofreadSeconds == nil ? "部分文字需要复核。" : nil
                    translated.recognitionSeconds = recognitionSeconds
                    translated.refinementSeconds = recognized.refinementSeconds
                } else if let recognized = recognizedOCR, recognized.text == input {
                    clock.start()
                    translated = try await pipeline.recognizedText(recognized, settings: snapshot.0, key: snapshot.1,
                        forceRefresh: forceRefresh, onPartial: partial)
                    // This run reused the on-screen OCR. Do not count earlier work again.
                    translated.recognitionSeconds = 0; translated.refinementSeconds = 0
                } else {
                    clock.start()
                    translated = try await pipeline.text(input, settings: snapshot.0, key: snapshot.1,
                        initialWarning: warning, readingBlocks: reviewedBlocks, forceRefresh: forceRefresh,
                        origin: image == nil ? .keyboard : .external, onPartial: partial)
                }
                try Task.checkCancellation()
                guard id == jobID else { return }
                translated.elapsed = Date().timeIntervalSince(started)
                translated.module = .ai
                if reviewedBlocks != nil { translated.hasReviewedSource = true }
                SpeedLog.add(SpeedRecord(route: visual ? "App · AI 看图" : "App · AI", stages: [
                    ("识字", translated.recognitionSeconds),
                    (translated.proofreadText == nil ? "看图校对（同时进行）" : "看图校对", translated.proofreadSeconds),
                    ("AI 首字", clock.firstTokenSeconds),
                    (translated.usedCache == true ? "读取缓存" : "AI 翻译", translated.requestSeconds)], total: translated.elapsed))
                do { try store.record(translated) }
                catch { translated.warning = [translated.warning, "译文已生成，但翻译记录保存失败。"].compactMap { $0 }.joined(separator: "\n") }
                if snapshot.0.imageOverlay { lastOverlayAttempt = translated.id }
                result = translated
            } catch is CancellationError {} catch {
                if id == jobID { self.error = error.localizedDescription; enableSuggestion = (error as? TranslationError)?.disabledLanguage }
            }
            if id == jobID { phase = .idle }
        }
    }

    func cancel() {
        job?.cancel()
        jobID = UUID()
        phase = .idle
        showReview = false
    }

    /// What the main button would translate the current text into. The page
    /// shows it before the request is sent, so a changed target is expected.
    /// 识图 reads the picture only once it is sent: the page shows the saved
    /// target, and the result says if the text in the picture changed it.
    func targetResolution(_ settings: AppSettings) -> TargetResolution {
        return settings.resolvingTarget(for: text, origin: imageData == nil ? .keyboard : .external)
    }

    /// A routed picture is owned by ImageModuleModel. An older attachment
    /// must not be imported again when switching modules, even on a later turn.
    func prepareForImageHandoff() {
        guard imageData != nil else { cancel(); return }
        let draft = textCameFromOCR ? "" : text
        clear()
        installText(draft)
    }

    func clear() {
        cancel()
        recognizedOCR = nil; textCameFromOCR = false
        reviewedSourceBlocks = nil
        text = ""; imageData = nil; preview = nil; result = nil; error = nil; ocrWarning = nil; lastVisual = false; enableSuggestion = nil
    }

    /// Restores a saved plain-text translation from 最近翻译 directly into the split screen.
    /// Pass `preserveImage: true` when expanding a quick result that has an attached photo (fix #15).
    func adoptResult(_ saved: TranslationResult, preserveImage: Bool = false) {
        cancel()
        lastVisual = false; enableSuggestion = nil
        if !preserveImage {
            reviewedSourceBlocks = nil
            imageData = nil; preview = nil; recognizedOCR = nil; textCameFromOCR = false
            ocrWarning = nil
        }
        error = nil
        installText(saved.original)
        result = saved
    }

    /// The text and picture of this page, handed to another part: 快速 → AI keeps both.
    func adopt(text value: String, image: Data?) {
        cancel()
        lastVisual = false; enableSuggestion = nil; reviewedSourceBlocks = nil
        if let image, image != imageData {
            do { try acceptImage(image) }
            catch { clear(); self.error = error.localizedDescription; return }
        }
        if image == nil { imageData = nil; preview = nil; recognizedOCR = nil }
        text = value
        textCameFromOCR = image != nil
    }

    /// Reads the picture once, for 快速: one pass, no second look.
    func recognizeForQuick() {
        guard let data = imageData, !busy else { return }
        begin(.recognizing)
        let id = jobID
        var snapshot = store.settings; snapshot.mode = .quick
        let direction = textDirection
        job = Task {
            do {
                let recognized = try await pipeline.recognize(data, settings: snapshot, direction: direction, cleanScreenText: snapshot.cleanScreenText)
                try Task.checkCancellation()
                guard id == jobID else { return }
                guard !recognized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationError.noText }
                installText(recognized.text)
                textCameFromOCR = true; recognizedOCR = recognized
                ocrWarning = recognized.lowConfidence ? "部分文字可能识别不准确，可以核对，或用 AI 翻译。" : nil
            } catch is CancellationError {} catch {
                if id == jobID {
                    self.error = error.localizedDescription
                    enableSuggestion = (error as? TranslationError)?.disabledLanguage
                }
            }
            if id == jobID { phase = .idle }
        }
    }

    func invalidateTranslation() {
        cancel()
        result = nil; error = nil
    }

    /// 原图直译 was turned on after a quick translation without positions:
    /// one saved before 1.5.0, or a reply that ignored the numbered lines and
    /// fell back to plain text. The on-screen OCR still has the positions, so
    /// the main button translates again instead of reopening the result.
    func needsImageTranslation(_ settings: AppSettings) -> Bool {
        guard settings.imageOverlay, settings.imageMode != .visual, !busy, imageData != nil,
              let result, result.id != lastOverlayAttempt, result.mode == .quick, result.imageMode == .text, result.blocks == nil,
              let recognizedOCR, !recognizedOCR.blocks.isEmpty, recognizedOCR.text == text else { return false }
        return true
    }

    func requestReview() {
        if let recognizedOCR, !recognizedOCR.reviewItems.isEmpty { showReview = true }
        else { recognize() }
    }

    func applyReview(_ corrections: [Int: String]) {
        guard !busy, let recognizedOCR else { return }
        let reviewed = recognizedOCR.reviewing(corrections)
        text = reviewed.text
        self.recognizedOCR = reviewed; textCameFromOCR = true
        reviewedSourceBlocks = reviewed.blocks
        result = nil
        ocrWarning = reviewed.lowConfidence ? "仍有不确定文字，请继续核对。" : nil
    }

    func resetRecognition() {
        let shouldRecognizeAgain = imageData != nil && textCameFromOCR
        invalidateTranslation()
        recognizedOCR = nil
        reviewedSourceBlocks = nil
        if shouldRecognizeAgain { text = ""; textCameFromOCR = false; ocrWarning = nil }
    }

    func modeChanged() {
        // A mode switch should not undo text the user has already corrected.
        if reviewedSourceBlocks != nil { invalidateTranslation() }
        else { resetRecognition() }
    }

    func applyBlockReview(_ updated: TranslationResult, expected: TranslationResult) throws {
        guard !busy, result == expected, updated.id == expected.id else { throw TranslationError.reviewConflict }
        do { installReviewedResult(try store.commitRevision(updated, replacing: expected)) }
        catch TranslationError.reviewConflict {
            if let saved = store.history.first(where: { $0.id == expected.id }) { installReviewedResult(saved) }
            throw TranslationError.reviewConflict
        }
    }

    func refreshReviewedResult() {
        guard !busy, let current = result,
              let saved = store.history.first(where: { $0.id == current.id }), saved != current,
              saved.manuallyTranslated == true || saved.blocks?.contains(where: { $0.reviewEngine != nil }) == true else { return }
        installReviewedResult(saved)
    }

    private func installReviewedResult(_ updated: TranslationResult) {
        installText(updated.original)
        reviewedSourceBlocks = updated.preservesReaderText ? TranslationReview.sourceBlocks(in: updated) : nil
        // Flat OCR lines no longer describe the edited source. Keep the corrected
        // blocks as the source of the next request, including their image bounds.
        recognizedOCR = nil
        // Preserve provenance: an attached image does not make manually typed
        // source text OCR. Language changes must not erase those corrections.
        result = updated
        error = nil
    }

    private func begin(_ stage: Phase, retainingResult: Bool = false) {
        cancel()
        error = nil; enableSuggestion = nil
        if !retainingResult { result = nil }
        startedAt = Date()
        isTranslating = retainingResult
        phase = stage
    }
}

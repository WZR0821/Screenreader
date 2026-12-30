import Foundation
import Combine
import UIKit

/// The shortcut passes a random token, never the screenshot, key or text, in a link.
/// Only the most recent run can be opened. No reader session is written to disk.
@MainActor
final class ReaderSession: ObservableObject, Identifiable {
    static private(set) var latest: ReaderSession?
    @discardableResult
    static func startScreenshot() -> UUID {
        // Shortcuts hands the old quick action only the original string.
        // Keep a short-lived fingerprint to reject late, superseded replies.
        if let old = quickImage, old.until > Date() {
            retiredQuick[old.text.hashValue] = old.until
        }
        quickImage = nil
        retiredQuick = retiredQuick.filter { $0.value > Date() }
        return ScreenshotGate.shared.advance()
    }

    static func isCurrent(_ ticket: UUID?) -> Bool {
        ScreenshotGate.shared.accepts(ticket)
    }

    static func requireScreenshot(_ ticket: UUID?) throws {
        try Task.checkCancellation()
        guard isCurrent(ticket) else { throw CancellationError() }
    }

    static func presentScreenshot(_ ticket: UUID?, result: TranslationResult, image: Data?,
                                  store: SettingsStore, timing: String? = nil, resultCard: Bool = true) throws -> ReaderSession {
        try requireScreenshot(ticket)
        return begin(result, image: image, store: store, resultCard: resultCard, timing: timing, ticket: ticket)
    }

    private static var expiry: Task<Void, Never>?
    struct QuickInput {
        let ticket: UUID
        let text: String
        let image: Data
        let source: SourceLanguage
        let languages: ActionLanguages?
        let blocks: [ReadingBlock]
        let until: Date
    }
    private static var quickImage: QuickInput?
    private static var retiredQuick: [Int: Date] = [:]
    let id = UUID()
    let deadline: Date
    private(set) var resultCard = false
    @Published private(set) var originalVisible: Bool
    @Published private(set) var furiganaVisible: Bool
    enum Presentation { case reading, translatedImage, sourceImage }
    @Published private(set) var presentation: Presentation = .reading
    private var initialTiming: String?

    @Published private(set) var result: TranslationResult
    @Published private(set) var image: Data?
    @Published private(set) var closed = false
    private let store: SettingsStore

    enum Page { case result, source, target, more }
    struct CopyFeedback {
        let command: String
        let succeeded: Bool
        let notice: String?
    }
    @Published private(set) var copyFeedback: CopyFeedback?
    var writePasteboard: (String) -> Bool = { text in
        let board = UIPasteboard.general
        let before = board.changeCount
        board.string = text
        // A background intent must never read back the general clipboard.
        return board.changeCount != before
    }
    @Published var page: Page = .result
    @Published var pair: ReaderLanguagePair
    @Published var message: String?
    private struct Revision {
        let result: TranslationResult
        var local: SystemTranslationRequest?
        var cache: TranslationCache = .shared
    }
    private var request: Task<Revision, Error>?
    private var completion: Task<Void, Never>?
    @Published private var requestID: UUID?
    struct Selection: Identifiable {
        let id = UUID()
        let pair: ReaderLanguagePair
        let apply: Bool
    }
    @Published private(set) var pending: Selection?
    func consume(_ id: UUID) -> Selection? {
        guard !closed, let pending, pending.id == id else { return nil }
        self.pending = nil
        return pending
    }
    // Keep the smaller presentation JPEG when Quick Look has already produced it.
    // Never restore an image released on a memory warning or by a closed session.
    func reduceImage(using prepared: SourceImagePresentation?) {
        guard let prepared, let image, prepared.data.count < image.count, !closed else { return }
        self.image = prepared.data
    }

    static func releaseImages() {
        quickImage = nil
        latest?.image = nil
        latest?.presentation = .reading
    }
    var busy: Bool { requestID != nil }
    var reader: ReaderPreferences {
        var style = store.settings.reader
        style.showJapaneseFurigana = furiganaVisible
        return style
    }
    var appearance: AppAppearance { store.settings.appearance }
    var accent: ThemeRGB {
        let settings = store.settings
        return settings.accentTheme == .custom ? settings.customAccent : settings.accentTheme.color
    }
    var supportsImage: Bool {
        store.settings.imageOverlay && image != nil && !ImageTranslationLayout.items(in: result).isEmpty
    }
    var timing: String {
        if let initialTiming { return initialTiming }
        let revised = result.manuallyTranslated == true
        let stage = result.usedCache == true ? "读取缓存" : result.usesSystemReader ? "系统翻译" : "AI 翻译"
        return SpeedRecord(route: "读屏", stages: [
            ("识字", revised ? nil : result.recognitionSeconds),
            ("看图校对", result.proofreadSeconds), (stage, result.requestSeconds)
        ], total: result.elapsed).summary
    }
    var enabled: [TargetLanguage] { store.settings.enabledLanguages }
    var canRetry: Bool { !changed && (result.localRecovery == .retry || (result.hasMissingRows && result.localRecovery == nil)) }
    var changed: Bool { pair != ReaderLanguagePair(result, settings: store.settings) }
    var problem: String? { pair.problem(result, settings: store.settings) }

    private init(result: TranslationResult, image: Data?, store: SettingsStore) {
        self.store = store
        self.result = result
        self.image = image
        self.originalVisible = store.settings.reader.showOriginal
        self.furiganaVisible = store.settings.reader.showJapaneseFurigana
        self.pair = .init(result, settings: store.settings)
        self.deadline = Date().addingTimeInterval(300)
    }

    static func forgetQuick() {
        quickImage = nil
        retiredQuick.removeAll()
    }

    static func rememberQuick(_ image: Data, text: String, source: SourceLanguage, blocks: [ReadingBlock] = [],
                              ticket: UUID? = nil, languages: ActionLanguages? = nil) {
        let id = ticket ?? startScreenshot()
        guard isCurrent(id) else { return }
        quickImage = QuickInput(ticket: id, text: text, image: image, source: source, languages: languages,
                                blocks: blocks, until: Date().addingTimeInterval(90))
        Task {
            try? await Task.sleep(for: .seconds(90))
            if quickImage?.ticket == id { quickImage = nil }
        }
    }

    static func takeQuick(text: String) -> QuickInput? {
        guard let quickImage, quickImage.text == text, quickImage.until > Date(),
              isCurrent(quickImage.ticket) else { return nil }
        self.quickImage = nil
        return quickImage
    }

    static func claimQuick(text: String) throws -> (ticket: UUID, input: QuickInput?, ambiguous: Bool) {
        try Task.checkCancellation()
        let overlaps = (retiredQuick[text.hashValue] ?? .distantPast) > Date()
        if let input = takeQuick(text: text) {
            // A legacy reply carries no run identifier. If both screens had
            // the same text, translate the current one locally instead of
            // attaching the unidentifiable reply to either image.
            return (input.ticket, input, overlaps)
        }
        guard !overlaps, quickImage == nil else { throw CancellationError() }
        return (startScreenshot(), nil, false)
    }

    @discardableResult
    static func begin(_ result: TranslationResult, image: Data?, store: SettingsStore, resultCard: Bool = false,
                      timing: String? = nil, ticket: UUID? = nil) -> ReaderSession {
        if ticket == nil { startScreenshot() }
        latest?.close()
        let session = ReaderSession(result: result, image: image, store: store)
        session.resultCard = resultCard
        session.initialTiming = timing
        latest = session
        expiry = Task { [weak session] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            session?.close()
        }
        return session
    }

    static func find(_ token: String, now: Date = Date()) -> ReaderSession? {
        guard let latest, latest.id.uuidString == token, !latest.closed else { return nil }
        guard latest.deadline > now else { latest.close(); return nil }
        return latest
    }

    static func from(url: URL) -> ReaderSession? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "screenreader-translate", parts.percentEncodedHost == "reader",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let session = latest, parts.percentEncodedPath == "/" + session.id.uuidString,
              find(session.id.uuidString) === session else { return nil }
        var options: [String:String] = [:]
        for item in parts.queryItems ?? [] {
            guard ["target","source","go"].contains(item.name), options[item.name] == nil,
                  let value = item.value, !value.isEmpty else { return nil }
            options[item.name] = value
        }
        var pair = ReaderLanguagePair(session.result, settings: session.store.settings)
        if let code = options["target"] {
            guard let target = session.enabled.first(where: { $0.languageCode == code }) else { return nil }
            pair.target = target
        }
        if let code = options["source"] {
            if code == "auto" { pair.source = .automatic }
            else if let language = session.enabled.first(where: { $0.languageCode == code }) {
                pair.source = SourceLanguage(target: language)
            } else { return nil }
        }
        if let go = options["go"] {
            guard go == "1", options["target"] != nil || options["source"] != nil else { return nil }
        }
        session.cancel()
        session.pending = Selection(pair: pair, apply: options["go"] == "1")
        return session
    }

    func close() {
        cancel()
        pending = nil
        closed = true
        image = nil
        if Self.latest === self {
            Self.latest = nil
            Self.expiry?.cancel()
            Self.expiry = nil
        }
    }

    func cancel() {
        requestID = nil
        request?.cancel()
        request = nil
        completion = nil
    }

    // Shortcuts allows Continue even during a running snippet action.
    // Wait for the commit, not only the network reply.
    func confirmedResult() async throws -> TranslationResult {
        if let completion {
            try await withTaskCancellationHandler {
                await completion.value
                try Task.checkCancellation()
            } onCancel: { completion.cancel() }
        }
        return result
    }

    func commit(_ expected: TranslationResult, _ next: TranslationResult) throws {
        guard Self.find(id.uuidString) === self, result == expected else { throw TranslationError.reviewConflict }
        do { result = try store.commitRevision(next, replacing: expected, fromReader: true) }
        catch TranslationError.reviewConflict {
            if let saved = store.history.first(where: { $0.id == expected.id }) {
                result = saved
                pair = .init(saved, settings: store.settings)
                initialTiming = nil
                if !supportsImage { presentation = .reading }
            }
            throw TranslationError.reviewConflict
        }
        pair = .init(result, settings: store.settings)
        initialTiming = nil
        if !supportsImage { presentation = .reading }
    }

    func setReadingOptions(original: Bool? = nil, furigana: Bool? = nil, presentation: Presentation? = nil) {
        if let original { originalVisible = original }
        if let furigana { furiganaVisible = furigana }
        if let presentation { self.presentation = presentation }
    }

    /// Commands from buttons in an interactive snippet. Opening a menu cannot
    /// trigger OCR or a translation. Only an explicit stop or new selection invalidates late replies.
    func select(_ command: String, cache: TranslationCache = .shared,
                execute: (@MainActor (SystemTranslationRequest) async throws -> SystemTranslationOutput)? = nil,
                refresh: (@MainActor () -> Void)? = nil) async {
        guard Self.find(id.uuidString) === self else { return }
        guard !busy || command == "stop" else { return }
        copyFeedback = nil
        if command == "source" || command == "target" || command == "more" {
            guard command != "more" || !changed else { return }
            let next: Page = command == "source" ? .source : command == "target" ? .target : .more
            page = page == next ? .result : next
            return
        }
        if command == "copy-original" || command == "copy-translated" {
            let source = command == "copy-original"
            guard page == .more, !changed, let text = result.readerCopy(original: source) else { return }
            let success = writePasteboard(text)
            let notice = success ? (!source && result.incomplete ? "含〔未译〕内容。" : nil)
                : "复制失败，请点「查看详情」后在分享菜单中复制。"
            copyFeedback = .init(command: command, succeeded: success, notice: notice)
            return
        }
        if ["flip", "ruby", "picture", "compare-picture", "read"].contains(command) {
            guard (page == .result || page == .more), !changed else { return }
            switch command {
            case "flip" where CardReadingLayout(result).canCompare:
                originalVisible.toggle()
                page = .result
                presentation = .reading
            case "ruby" where JapaneseFurigana.isJapanese(target: result.target): furiganaVisible.toggle()
            case "picture" where supportsImage: presentation = .translatedImage
            case "compare-picture" where supportsImage: presentation = .sourceImage
            case "read": presentation = .reading
            default: break
            }
            return
        }
        message = nil
        cancel()
        page = .result
        switch command {
        case "back", "stop": break
        case "reset": pair = .init(result, settings: store.settings)
        case "auto": pair.source = .automatic
        case "apply", "retry":
            guard command == "retry" ? canRetry : changed, problem == nil else { return }
            let expected = result
            let work = ReaderRetranslation(previous: expected, pair: pair, image: image)
            let nonce = UUID()
            requestID = nonce
            let task = Task { () throws -> Revision in
                switch try await work.run(store: store, cache: cache) {
                case .translated(let value): return Revision(result: value)
                case .system(let input):
                    if #available(iOS 26, *) {
                        let output: SystemTranslationOutput
                        if let execute { output = try await execute(input) }
                        else { output = try await CardTranslation.translate(input) }
                        return Revision(result: work.completed(input, output: output), local: input, cache: cache)
                    }
                    throw ReaderRetranslation.Notice(message: "当前系统请在读屏内使用系统翻译。")
                }
            }
            request = task
            if let refresh {
                refresh()
                completion = Task { @MainActor in
                    await self.receive(task, expected: expected, nonce: nonce)
                    if Self.latest === self && !self.closed { refresh() }
                }
            } else {
                await receive(task, expected: expected, nonce: nonce)
            }
        default:
            if let language = enabled.first(where: { "s-" + $0.languageCode == command }) {
                pair.source = SourceLanguage(target: language)
            } else if let language = enabled.first(where: { "t-" + $0.languageCode == command }) {
                pair.target = language
            }
        }
    }

    private func receive(_ task: Task<Revision, Error>, expected: TranslationResult, nonce: UUID) async {
        defer { if requestID == nonce { cancel() } }
        do {
            let answer = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            guard requestID == nonce else { return }
            try commit(expected, answer.result)
            if store.settings.cacheTranslations { await answer.local?.cacheCardRevision(answer.result, in: answer.cache) }
        } catch {
            if requestID == nonce && !(error is CancellationError) { message = error.localizedDescription }
        }
    }
}

import SwiftUI
@preconcurrency import Translation

/// 快速: Apple's on-device translation, kept on the translation page while
/// the reader types. The session lives in a `.translationTask` on the page;
/// each new text invalidates the configuration, and the task runs again with
/// the latest text. Nothing is sent to an AI provider.
@MainActor
final class QuickTranslator: ObservableObject {
    enum Status: Equatable {
        case idle, translating
        /// The language pair needs Apple's language pack first.
        case needsDownload(String)
        case done
        /// A message instead of a translation: a language that is off or not
        /// supported, a pair Apple cannot translate, a failure.
        case notice(String)
    }

    struct Job: Equatable {
        var id = UUID()
        var text: String
        var source: TargetLanguage?
        var target: TargetLanguage
        var targetNote: String?
        var settings: AppSettings
        var origin: LanguageGuess.Origin
    }

    @Published private(set) var output = ""
    @Published private(set) var status = Status.idle
    @Published private(set) var result: TranslationResult?
    /// The language the reader could switch on to translate this text.
    @Published private(set) var enableSuggestion: TargetLanguage?
    @Published var configuration: TranslationSession.Configuration?
    private(set) var job: Job?
    private var allowDownload = false
    private var recordedID: UUID?
    private let store: SettingsStore

    init(store: SettingsStore) { self.store = store }

    /// Translates `text` once typing pauses; the page calls it after a short delay.
    func request(_ text: String, settings: AppSettings, origin: LanguageGuess.Origin) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        enableSuggestion = nil
        guard !clean.isEmpty else { reset(); return }
        guard clean.count <= 16_000 else { finish(notice: TranslationError.tooMuchText.localizedDescription); return }
        var languageNote: String?
        if settings.source == .automatic {
            do { languageNote = try LanguageIdentification.check(clean, origin: origin, enabled: settings.enabledLanguages) }
            catch TranslationError.languageNotEnabled(let language) {
                enableSuggestion = language
                finish(notice: TranslationError.languageNotEnabled(language).localizedDescription); return
            } catch { finish(notice: error.localizedDescription); return }
        }
        let resolution = settings.resolvingTarget(for: clean, origin: origin)
        let snapshot = resolution.settings
        let source = snapshot.source.targetLanguage ?? LanguageIdentification.quickSource(clean, enabled: snapshot.enabledLanguages)
        let next = Job(text: clean, source: source, target: snapshot.target,
                       targetNote: LanguageIdentification.joined(languageNote, resolution.note),
                       settings: snapshot, origin: origin)
        if let job, (status == .done || status == .translating),
           job.text == next.text, job.source == next.source, job.target == next.target,
           job.settings == next.settings, job.origin == next.origin, job.targetNote == next.targetNote { return }
        output = ""; result = nil; allowDownload = false
        job = next
        status = .translating
        if source == snapshot.target {
            // Apple does not translate a language into itself.
            configuration = nil
            complete(next, translated: clean, seconds: 0); return
        }
        #if DEBUG
        if DebugFixtures.enabled { complete(next, translated: DebugFixtures.quickTranslation(clean, target: snapshot.target), seconds: 0.1); return }
        #endif
        #if targetEnvironment(simulator)
        finish(notice: "模拟器里不能使用系统翻译，请在 iPhone 上试快速翻译。")
        #else
        let wanted = TranslationSession.Configuration(source: source.map { Locale.Language(identifier: $0.languageCode) },
                                                      target: Locale.Language(identifier: snapshot.target.languageCode))
        if configuration?.source == wanted.source && configuration?.target == wanted.target { configuration?.invalidate() }
        else { allowDownload = false; configuration = wanted }
        #endif
    }

    /// Lets the next run ask iOS for the language pack; iOS shows its own prompt.
    func download() {
        guard case .needsDownload = status, configuration != nil, job != nil else { return }
        allowDownload = true
        status = .translating
        configuration?.invalidate()
    }

    func reset() {
        job = nil; configuration = nil; allowDownload = false
        output = ""; result = nil; status = .idle; enableSuggestion = nil
    }

    /// Runs inside the page's `.translationTask`.
    func run(_ session: TranslationSession) async {
        guard let job, status == .translating, !Task.isCancelled else { return }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let availability = LanguageAvailability()
            let target = Locale.Language(identifier: job.target.languageCode)
            let state: LanguageAvailability.Status
            if let source = job.source { state = await availability.status(from: Locale.Language(identifier: source.languageCode), to: target) }
            else { state = try await availability.status(for: job.text, to: target) }
            guard self.job?.id == job.id else { return }
            try Task.checkCancellation()
            switch state {
            case .unsupported:
                finish(notice: "系统翻译不支持\(job.source?.title ?? "这种语言")译成\(job.target.title)。可以换一个目标语言，或用 AI 翻译。"); return
            case .supported:
                guard allowDownload else { status = .needsDownload("\(job.source?.title ?? "原文")→\(job.target.title)"); return }
                if job.source != nil { try await session.prepareTranslation() }
            default: break
            }
            guard self.job?.id == job.id else { return }
            try Task.checkCancellation()
            let plan = LocalTranslationPlan(job.text)
            let batch = plan.requests.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.index)) }
            var responses: [Int: String] = [:]
            for try await response in session.translate(batch: batch) {
                guard self.job?.id == job.id else { return }
                guard let raw = response.clientIdentifier, let index = Int(raw) else { continue }
                responses[index] = response.targetText
                // Show the paragraphs translated so far, in order.
                output = plan.requests.compactMap { responses[$0.index] }.joined(separator: "\n\n")
            }
            try Task.checkCancellation()
            let translated = try plan.restored(responses)
            complete(job, translated: translated, seconds: ProcessInfo.processInfo.systemUptime - started)
        } catch is CancellationError {
            if self.job?.id == job.id { reset() }
        } catch {
            guard self.job?.id == job.id else { return }
            if Task.isCancelled { reset(); return }
            finish(notice: "系统翻译未完成：\(error.localizedDescription)")
        }
    }

    private func complete(_ job: Job, translated: String, seconds: TimeInterval) {
        guard self.job?.id == job.id else { return }
        output = TranslationFormatting.normalized(translated)
        var value = TranslationResult(original: job.text, translated: output,
            sourceLanguages: job.source?.title ?? LanguageDetector.describe(job.text),
            target: job.target.title, engine: "系统翻译", elapsed: seconds, warning: nil)
        value.mode = .quick
        value.module = .quick
        value.sourceChoice = job.settings.source
        value.targetChoice = job.target
        value.targetNote = job.targetNote
        value.requestSeconds = seconds
        result = value
        status = .done
    }

    private func finish(notice: String) {
        job = nil; configuration = nil; allowDownload = false
        output = ""; result = nil; status = .notice(notice)
    }

    /// Typing produces many in-between results; one is kept once the text has
    /// rested, or when it is copied or the page is left.
    func recordIfNeeded() {
        guard let result, recordedID != result.id, status == .done else { return }
        recordedID = result.id
        try? store.record(result)
        SpeedLog.add(SpeedRecord(route: "App · 快速", stages: [("系统翻译", result.requestSeconds)], total: result.elapsed))
    }
}

extension View {
    /// Hosts the 快速 session on a visible view, as iOS 18 requires.
    func quickTranslationHost(_ translator: QuickTranslator) -> some View {
        translationTask(translator.configuration) { session in await translator.run(session) }
    }
}

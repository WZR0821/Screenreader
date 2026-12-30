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
        var previous: [ReadingBlock]? = nil
    }

    @Published private(set) var output = ""
    @Published private(set) var status = Status.idle
    @Published private(set) var result: TranslationResult?
    /// The language the reader could switch on to translate this text.
    @Published private(set) var enableSuggestion: TargetLanguage?
    @Published var configuration: TranslationSession.Configuration?
    private(set) var job: Job?
    private var pass: LocalSystem.Next?
    private var allowDownload = false
    private var recordedID: UUID?
    private let store: SettingsStore

    init(store: SettingsStore) { self.store = store }

    /// Only a completed result for the current input can replace the editor.
    /// A retry can still have an old result, and a failed download can leave
    /// preview text without a result.
    func canSwap(source: String) -> Bool {
        guard status != .translating else { return false }
        guard let result else { return output.isEmpty }
        return status == .done && !result.incomplete && !output.isEmpty && output == result.translated
            && job?.text == source.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Translates `text` once typing pauses; the page calls it after a short delay.
    func request(_ text: String, settings: AppSettings, origin: LanguageGuess.Origin) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        enableSuggestion = nil
        guard !clean.isEmpty else { reset(); return }
        guard clean.count <= 16_000 else { finish(notice: TranslationError.tooMuchText.localizedDescription); return }
        var languageNote: String?
        if settings.source == .automatic && ChineseScreen.plan(clean, settings: settings) == nil {
            do { languageNote = try LanguageIdentification.check(clean, origin: origin, enabled: settings.enabledLanguages) }
            catch {
                if case TranslationError.languageNotEnabled(let language) = error { enableSuggestion = language }
                var trace = TranslationDiagnostic(route: .app, module: .quick, source: enableSuggestion, target: settings.target)
                trace.failed(error); SpeedLog.diagnose(trace)
                finish(notice: error.localizedDescription); return
            }
        }
        let resolution = settings.resolvingTarget(for: clean, origin: origin)
        let snapshot = resolution.settings
        let mixed = ChineseScreen.plan(clean, settings: snapshot)
        let source = mixed?.languages.first(where: snapshot.enabledLanguages.contains) ?? snapshot.source.targetLanguage ?? LanguageIdentification.quickSource(clean, enabled: snapshot.enabledLanguages, origin: origin)
        let next = Job(text: clean, source: source, target: snapshot.target,
                       targetNote: LanguageIdentification.joined(languageNote, resolution.note),
                       settings: snapshot, origin: origin)
        if let job, (status == .done || status == .translating),
           job.text == next.text, job.source == next.source, job.target == next.target,
           job.settings == next.settings, job.origin == next.origin, job.targetNote == next.targetNote { return }
        output = ""; result = nil; allowDownload = false
        pass = nil
        job = next
        status = .translating
        if LocalTranslationPlan(clean).requests.isEmpty || mixed?.languages.isEmpty == true {
            configuration = nil
            complete(next, translated: clean, seconds: 0)
            return
        }
        do { _ = try LocalLanguage.resolve(clean, settings: snapshot, origin: origin) }
        catch {
            var trace = TranslationDiagnostic(route: .app, module: .quick, source: source, target: snapshot.target)
            trace.failed(error); SpeedLog.diagnose(trace)
            if case LocalIssue.same = error {
                configuration = nil
                complete(next, translated: clean, seconds: 0, notice: error.localizedDescription)
            } else {
                if case TranslationError.languageNotEnabled(let language) = error { enableSuggestion = language }
                finish(notice: error.localizedDescription)
            }
            return
        }
        #if DEBUG
        if DebugFixtures.enabled {
            if DebugFixtures.batchedQuick {
                Task { [weak self] in
                    do {
                        let reply = try await DebugFixtures.quickBatch(next, progress: self?.preview(next) ?? { _, _ in })
                        self?.complete(next, translated: reply.text, seconds: 0.1, blocks: reply.blocks, notice: reply.warning)
                    } catch {
                        guard self?.job?.id == next.id else { return }
                        self?.finish(notice: error.localizedDescription)
                    }
                }
            } else {
                complete(next, translated: DebugFixtures.quickTranslation(clean, target: snapshot.target), seconds: 0.1)
            }
            return
        }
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
        pass = nil; job = nil; configuration = nil; allowDownload = false
        output = ""; result = nil; status = .idle; enableSuggestion = nil
    }

    /// Ignore a late reader update if a different input has taken its place.
    func adoptReaderRevision(_ revision: TranslationResult) {
        guard status == .done, let job, result?.id == revision.id, result != revision else { return }
        adoptSaved(revision, settings: job.settings, origin: job.origin)
    }

    /// Displays a previously saved result from 最近翻译 verbatim without re-translating
    /// or writing a duplicate history entry (fix #5).
    func adoptSaved(_ saved: TranslationResult, settings: AppSettings, origin: LanguageGuess.Origin = .keyboard) {
        let clean = saved.original.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolution = settings.resolvingTarget(for: clean, origin: origin)
        let target = saved.resolvedTarget ?? resolution.settings.target
        let source = saved.detectedSource ?? settings.source.targetLanguage
            ?? LanguageIdentification.quickSource(clean, enabled: settings.enabledLanguages, origin: origin)
        configuration = nil
        allowDownload = false
        enableSuggestion = nil
        recordedID = saved.id
        job = Job(
            text: clean,
            source: source,
            target: target,
            targetNote: saved.targetNote,
            settings: settings,
            origin: origin
        )
        output = saved.translated
        result = saved
        status = .done
    }

    func retryMissing() {
        guard let result, result.hasMissingRows, var next = job, configuration != nil, status == .done else { return }
        next.id = UUID()
        next.previous = result.blocks
        allowDownload = result.needsLanguagePack
        pass = nil
        job = next
        status = .translating
        configuration?.invalidate()
    }

    private func preview(_ job: Job) -> @MainActor (Int, [Int: String]) -> Void {
        let plan = LocalTranslationPlan(job.text)
        return { [weak self] _, answers in
            guard let self, self.job?.id == job.id, self.status == .translating, job.previous == nil else { return }
            self.output = plan.requests.compactMap { answers[$0.index] }.joined(separator: "\n\n")
        }
    }

    func run(_ session: TranslationSession) async {
        guard let job, status == .translating, !Task.isCancelled else { return }
        let request = SystemTranslationRequest(id: job.id, text: job.text, settings: job.settings, started: Date(),
            warning: nil, recognitionSeconds: nil, origin: job.origin, route: .app, previous: job.previous)
        let update = preview(job)
        do {
            let reply = try await LocalSystem.translate(request, session: session, prepare: allowDownload, continuing: pass,
                progress: { count, _, answers in update(count, answers) })
            try Task.checkCancellation()
            complete(job, translated: reply.text, seconds: reply.translationSeconds, blocks: reply.blocks,
                     notice: reply.warning, recovery: reply.recovery)
        } catch let next as LocalSystem.Next {
            guard self.job?.id == next.id, !Task.isCancelled else { return }
            pass = next
            configuration = next.configuration
        } catch {
            guard self.job?.id == job.id else { return }
            if case LocalIssue.pack(let from, let to) = error {
                status = .needsDownload("\(from.title)→\(to.title)")
            } else if (error as? TranslationError) == .systemLanguageUnsupported {
                finish(notice: error.localizedDescription)
            } else if allowDownload && !Task.isCancelled {
                allowDownload = false
                status = .needsDownload("\(job.source?.title ?? "原文")→\(job.target.title)")
            } else if error is CancellationError || Task.isCancelled {
                if let result, result.hasMissingRows { output = result.translated; status = .done }
                else { reset() }
            } else { finish(notice: error.localizedDescription) }
        }
    }

    private func complete(_ job: Job, translated: String, seconds: TimeInterval, blocks: [ReadingBlock]? = nil, notice: String? = nil, recovery: LocalRecovery? = nil) {
        guard self.job?.id == job.id else { return }
        pass = nil
        output = translated
        var value = TranslationResult(original: job.text, translated: output,
            sourceLanguages: ChineseScreen.plan(job.text, settings: job.settings)?.title ?? job.source?.title ?? LanguageDetector.describe(job.text),
            target: job.target.title, engine: "系统翻译", elapsed: seconds, warning: nil)
        value.mode = .quick
        value.module = .quick
        value.sourceChoice = job.settings.source
        value.targetChoice = job.target
        value.blocks = blocks
        value.targetNote = LanguageIdentification.joined(job.targetNote, notice)
        value.localRecovery = recovery ?? (notice != nil && blocks == nil ? .changeLanguage : nil)
        value.requestSeconds = seconds
        result = value
        status = .done
    }

    private func finish(notice: String) {
        pass = nil; job = nil; configuration = nil; allowDownload = false
        output = ""; result = nil; status = .notice(notice)
    }

    /// Typing produces many in-between results; one is kept once the text has
    /// rested, or when it is copied or the page is left.
    func recordIfNeeded() {
        guard let result, !result.incomplete, recordedID != result.id, status == .done else { return }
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

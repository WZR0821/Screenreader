import Foundation
@preconcurrency import Translation

/// One execution path for Shortcuts, the typing page, the full reader and OCR.
@MainActor
enum LocalSystem {
    static func translate(_ request: SystemTranslationRequest, session supplied: TranslationSession? = nil,
                          prepare: Bool = false, continuing: Next? = nil, stage: @escaping @MainActor (String) -> Void = { _ in },
                          progress: @escaping @MainActor (Int, Int, [Int: String]) -> Void = { _, _, _ in }) async throws -> SystemTranslationOutput {
        let began = Date()
        let work = LocalWork(request.text, blocks: request.readingBlocks)
        let from = request.language
        let to = request.settings.target
        var trace = TranslationDiagnostic(route: request.route, module: request.route == .image ? .image : .quick,
                                          source: from, target: to)
        trace.ocr = request.recognitionSeconds
        trace.total = work.total
        trace.passed = work.passthrough
        var changingSession = false
        defer {
            trace.elapsed = Date().timeIntervalSince(request.started)
            if !changingSession { SpeedLog.diagnose(trace) }
        }
        do {
            try Task.checkCancellation()
            if let plan = ChineseScreen.plan(request.text, settings: request.settings, rows: work.pending(request.previous)) {
                return try await mixed(request, work: work, plan: plan, supplied: supplied, prepare: prepare,
                                       continuing: continuing, stage: stage, progress: progress, trace: &trace)
            }
            var session = supplied
            if !work.requests.isEmpty {
                let language = try LocalLanguage.resolve(request.text, settings: request.settings, origin: request.origin)
                let source = Locale.Language(identifier: language.languageCode)
                let status = await LanguageAvailability().status(from: source, to: request.target)
                try Task.checkCancellation()
                switch status {
                case .unsupported:
                    trace.availability = .unsupported
                    throw TranslationError.systemLanguageUnsupported
                case .supported:
                    trace.availability = .supported
                    guard prepare, let session else { throw LocalIssue.pack(language, to) }
                    stage("准备语言包 · \(language.title)→\(to.title)")
                    try await session.prepareTranslation()
                case .installed: trace.availability = .installed
                @unknown default: throw TranslationError.systemLanguageUnsupported
                }
                if session == nil {
                    guard #available(iOS 26, *) else { throw TranslationError.systemUnavailable }
                    session = TranslationSession(installedSource: source, target: request.target)
                }
            }
            try Task.checkCancellation()
            let ready = Date()
            trace.preparation = ready.timeIntervalSince(began)
            stage("正在本机翻译")
            let shortcut = request.route == .screenCard || request.route == .legacyQuick
            let checkChinese = to == .simplifiedChinese &&
                (request.readingBlocks?.isEmpty == false || request.route == .image ||
                 (request.settings.source == .automatic && request.settings.keepChineseTarget &&
                  (from == .japanese || from == .english)))
            let result = try await work.run(previous: request.previous, retryLimit: shortcut ? 8 : .max,
                                            checkChinese: checkChinese, progress: { count, answers in
                progress(count, work.requests.count, answers)
            }, batch: { rows, accept in
                guard let session else { throw TranslationError.systemUnavailable }
                let batch = rows.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.index)) }
                do {
                    for try await response in session.translate(batch: batch) {
                        try Task.checkCancellation()
                        guard let raw = response.clientIdentifier, let id = Int(raw) else { continue }
                        accept(id, response.targetText)
                    }
                } catch {
                    trace.captureSystemCode(error)
                    throw normalized(error, from: from, to: to)
                }
            }, single: { row in
                guard let session else { throw TranslationError.systemUnavailable }
                do { return try await session.translate(row.text).targetText }
                catch {
                    trace.captureSystemCode(error)
                    throw normalized(error, from: from, to: to)
                }
            })
            try Task.checkCancellation()
            trace.translation = Date().timeIntervalSince(ready)
            trace.retries = result.retries
            trace.success = result.successes
            trace.failedCount = result.failures
            if let error = result.error { trace.failed(error) }
            if result.failures > 0 && trace.category == nil { trace.category = .incomplete }
            return .init(text: result.output.text, preparationSeconds: ready.timeIntervalSince(began),
                         translationSeconds: trace.translation ?? 0, blocks: result.output.blocks,
                         warning: result.warning, recovery: result.recovery)
        } catch let next as Next {
            changingSession = true
            throw next
        } catch {
            let issue = normalized(error, from: from, to: to)
            trace.failed(issue)
            trace.captureSystemCode(error)
            if trace.preparation == nil { trace.preparation = Date().timeIntervalSince(began) }
            else { trace.translation = max(0, Date().timeIntervalSince(began) - (trace.preparation ?? 0)) }
            throw issue
        }
    }

    private static func normalized(_ error: Error, from: TargetLanguage?, to: TargetLanguage) -> Error {
        if Task.isCancelled || (error as? URLError)?.code == .cancelled { return CancellationError() }
        if #available(iOS 26, *) {
            if case Translation.TranslationError.alreadyCancelled = error { return CancellationError() }
            if case Translation.TranslationError.notInstalled = error, let from { return LocalIssue.pack(from, to) }
        }
        switch error {
        case Translation.TranslationError.unsupportedLanguagePairing, Translation.TranslationError.unsupportedSourceLanguage,
             Translation.TranslationError.unsupportedTargetLanguage: return TranslationError.systemLanguageUnsupported
        case Translation.TranslationError.unableToIdentifyLanguage: return LocalIssue.ambiguous
        default: return error
        }
    }
}

extension LocalSystem {
    /// iOS 18 needs a view-hosted session per language. On newer systems a
    /// second installed pair can run directly. Never retain a session after
    /// its translationTask ends, only the responses for this specific job.
    struct Next: Error {
        let id: UUID
        let language: TargetLanguage
        var answers: [Int: String]
        var completed: Set<TargetLanguage>
        var retries: Int
        var failure: Error?
        var configuration: TranslationSession.Configuration {
            .init(source: Locale.Language(identifier: language.languageCode),
                  target: Locale.Language(identifier: TargetLanguage.simplifiedChinese.languageCode))
        }
    }

    private static func mixed(_ request: SystemTranslationRequest, work: LocalWork, plan: ChineseScreen,
                              supplied: TranslationSession?, prepare: Bool, continuing: Next?,
                              stage: @escaping @MainActor (String) -> Void,
                              progress: @escaping @MainActor (Int, Int, [Int: String]) -> Void,
                              trace: inout TranslationDiagnostic) async throws -> SystemTranslationOutput {
        let previous = continuing?.id == request.id ? continuing : nil
        var answers = previous?.answers ?? plan.previousAnswers(work.retainedFragments(request.previous))
        var done = previous?.completed ?? []
        var retries = previous?.retries ?? 0, failure = previous?.failure
        let to = request.settings.target, started = Date()
        for language in plan.languages where !done.contains(language) {
            try Task.checkCancellation()
            let rows = (plan.groups[language] ?? []).filter { answers[$0.index] == nil }
            guard !rows.isEmpty else { continue }
            let from = Locale.Language(identifier: language.languageCode)
            do {
                guard request.settings.enabledLanguages.contains(language) else { throw TranslationError.languageNotEnabled(language) }
                let status = await LanguageAvailability().status(from: from, to: request.target)
                try Task.checkCancellation()
                switch status {
                case .unsupported: throw TranslationError.systemLanguageUnsupported
                case .supported: guard prepare else { throw LocalIssue.pack(language, to) }
                case .installed: break
                @unknown default: throw TranslationError.systemLanguageUnsupported
                }
                let session: TranslationSession
                if let supplied, supplied.sourceLanguage?.minimalIdentifier == from.minimalIdentifier,
                   supplied.targetLanguage?.minimalIdentifier == request.target.minimalIdentifier {
                    session = supplied
                } else if #available(iOS 26, *), status == .installed {
                    session = TranslationSession(installedSource: from, target: request.target)
                } else if supplied != nil && previous?.language != language {
                    throw Next(id: request.id, language: language, answers: answers, completed: done, retries: retries, failure: failure)
                } else { throw LocalIssue.pack(language, to) }
                if status == .supported {
                    stage("准备语言包 · \(language.title)→\(to.title)")
                    try await session.prepareTranslation()
                }
                stage("正在翻译\(language.title)")
                let batch = rows.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: String($0.index)) }
                let sources = Dictionary(uniqueKeysWithValues: rows.map { ($0.index, $0.text) })
                func accept(_ id: Int, _ text: String) {
                    guard let source = sources[id], answers[id] == nil, !text.allSatisfy(\.isWhitespace),
                          !ChineseScreen.untranslated(source, text) else { return }
                    answers[id] = text
                }
                do {
                    for try await reply in session.translate(batch: batch) {
                        try Task.checkCancellation()
                        if let key = reply.clientIdentifier, let index = Int(key) { accept(index, reply.targetText) }
                    }
                } catch {
                    let issue = normalized(error, from: language, to: to)
                    if issue is CancellationError { throw CancellationError() }
                    if case LocalIssue.pack = issue { throw issue }
                    if case TranslationError.systemLanguageUnsupported = issue { throw issue }
                    // An interrupted batch may already have supplied some valid rows.
                }
                // A completely blank batch can represent a broken system
                // session. Never fan a whole screenshot out into N retries.
                let gaps = rows.filter { answers[$0.index] == nil }
                for row in gaps.prefix(gaps.count == rows.count ? 1 : 8) {
                    try Task.checkCancellation()
                    retries += 1
                    do { accept(row.index, try await session.translate(row.text).targetText) }
                    catch {
                        let issue = normalized(error, from: language, to: to)
                        if issue is CancellationError { throw CancellationError() }
                        if case LocalIssue.pack = issue { throw issue }
                        if failure == nil { failure = issue }
                    }
                }
            } catch let next as Next { throw next }
            catch {
                let issue = normalized(error, from: language, to: to)
                if issue is CancellationError { throw CancellationError() }
                if case LocalIssue.pack = issue { failure = issue }
                else if failure == nil { failure = issue }
            }
            done.insert(language)
        }
        try Task.checkCancellation()
        let joined = plan.joined(answers)
        let result = try await work.run(previous: request.previous, retryMissing: false,
            partial: plan.partial(answers), progress: { count, values in
            progress(count, work.requests.count, values)
        }, batch: { rows, accept in
            for row in rows {
                if let value = joined[row.index] { accept(row.index, value) }
            }
            if let failure { throw failure }
        }, single: { _ in throw TranslationError.incompleteSystemTranslation })
        trace.translation = Date().timeIntervalSince(started)
        trace.retries = retries
        trace.failedCount = result.failures
        trace.success = result.successes
        if let failure { trace.failed(failure) }
        else if result.failures > 0 { trace.category = .incomplete }
        return .init(text: result.output.text, preparationSeconds: 0, translationSeconds: trace.translation ?? 0,
                     blocks: result.output.blocks, warning: result.warning, recovery: result.recovery)
    }
}

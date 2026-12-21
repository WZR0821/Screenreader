import Foundation
@preconcurrency import Translation

/// One execution path for Shortcuts, the typing page, the full reader and OCR.
@MainActor
enum LocalSystem {
    static func translate(_ request: SystemTranslationRequest, session supplied: TranslationSession? = nil,
                          prepare: Bool = false, stage: @escaping @MainActor (String) -> Void = { _ in },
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
        defer {
            trace.elapsed = Date().timeIntervalSince(request.started)
            SpeedLog.diagnose(trace)
        }
        do {
            try Task.checkCancellation()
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
            let result = try await work.run(previous: request.previous, progress: { count, answers in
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
            var recovery: LocalRecovery?
            var warning = result.output.warning
            if result.failures > 0, let error = result.error {
                if case TranslationError.systemLanguageUnsupported = error { recovery = .changeLanguage }
                if case LocalIssue.pack = error { recovery = .pack }
                if recovery != nil { warning = "〔未译〕保留了原文。" + error.localizedDescription }
            }
            return .init(text: result.output.text, preparationSeconds: ready.timeIntervalSince(began),
                         translationSeconds: trace.translation ?? 0, blocks: result.output.blocks, warning: warning, recovery: recovery)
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

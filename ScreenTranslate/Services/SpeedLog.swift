import Foundation

/// 速度记录 (2.2), kept in the app's defaults. App Intents run in the app's
/// own process, so the steps of one 读屏 shortcut run can be timed across
/// its actions: the first action marks the start, later ones read it.
enum SpeedLog {
    static let changed = Notification.Name("ScreenTranslate.speedLogChanged")
    private static let key = "screenTranslate.speedLog"
    private static let runKey = "screenTranslate.speedLog.run"
    private static let lock = NSRecursiveLock()
    nonisolated(unsafe) static var defaults: UserDefaults = .standard

    static func all() -> [SpeedRecord] {
        lock.lock(); defer { lock.unlock() }
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SpeedRecord].self, from: data)) ?? []
    }

    static func add(_ record: SpeedRecord) {
        defer { NotificationCenter.default.post(name: changed, object: nil) }
        lock.lock(); defer { lock.unlock() }
        let saved: [SpeedRecord]
        if let data = defaults.data(forKey: key) {
            guard let existing = try? JSONDecoder().decode([SpeedRecord].self, from: data) else { return }
            saved = existing
        } else { saved = [] }
        if let data = try? JSONEncoder().encode(SpeedRecord.adding(record, to: saved)) { defaults.set(data, forKey: key) }
    }

    static func clear() {
        defer { NotificationCenter.default.post(name: changed, object: nil) }
        lock.lock(); defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }

    // MARK: One shortcut run

    struct Run: Codable {
        var start: Date
        var marks: [String: Double] = [:]
        var lastStep: Date
    }

    /// The first action of a shortcut run.
    static func beginRun(at date: Date = Date()) {
        save(Run(start: date, lastStep: date))
    }

    /// The run under way: one started less than a minute ago, or a new one
    /// starting now (a shortcut from before 2.2 has no first action to mark it).
    static func currentRun(now: Date = Date()) -> Run {
        lock.lock()
        let saved = defaults.data(forKey: runKey).flatMap { try? JSONDecoder().decode(Run.self, from: $0) }
        lock.unlock()
        if let saved, now.timeIntervalSince(saved.start) < 60, now >= saved.start { return saved }
        let run = Run(start: now, lastStep: now)
        save(run)
        return run
    }

    /// A run started by the 读屏 shortcut less than a minute ago, without starting one.
    static func recentRun(now: Date = Date()) -> Run? {
        lock.lock(); defer { lock.unlock() }
        guard let saved = defaults.data(forKey: runKey).flatMap({ try? JSONDecoder().decode(Run.self, from: $0) }),
              now.timeIntervalSince(saved.start) < 60, now >= saved.start else { return nil }
        return saved
    }

    /// Records how long a step took and when it ended.
    static func mark(_ name: String, seconds: Double, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var run = currentRun(now: now)
        run.marks[name] = seconds
        run.lastStep = now
        save(run)
    }

    static func endRun(_ completed: Run? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let completed, let data = defaults.data(forKey: runKey),
           let current = try? JSONDecoder().decode(Run.self, from: data), current.start != completed.start { return }
        defaults.removeObject(forKey: runKey)
    }

    private static func save(_ run: Run) {
        lock.lock(); defer { lock.unlock() }
        if let data = try? JSONEncoder().encode(run) { defaults.set(data, forKey: runKey) }
    }
}

/// A closed schema. All visible labels are generated here, never taken from OCR,
/// provider errors, a shortcut parameter or a localized system description.
struct TranslationDiagnostic: Codable {
    enum Route: String, Codable {
        case screenCard = "读屏弹窗", textCard = "读屏文字", app = "App 快速", reader = "重译"
        case image = "识图", legacyQuick = "读屏快速", legacyImage = "读屏识图", legacy = "读屏"
    }
    enum Availability: String, Codable { case installed, supported, unsupported }
    enum Failure: String, Codable {
        case cancelled, unsupported, missingPack, sameLanguage, unknownLanguage, disabled, missingKey
        case recognitionTimeout, noInput, network, timeout, incomplete, system
        case emptySystem = "系统译文为空", emptyModel = "模型译文为空", refused = "模型拒答", provider = "模型请求失败"
    }
    let route: Route
    let module: AppModule
    var source: TargetLanguage?
    var target: TargetLanguage?
    private(set) var sourceID: String?
    private(set) var targetID: String?
    var availability: Availability?
    var ocr: Double?
    var preparation: Double?
    var translation: Double?
    var elapsed: Double?
    var total = 0, passed = 0, success = 0, retries = 0, failedCount = 0
    var category: Failure?
    private(set) var domain: String?
    private(set) var code: Int?

    init(route: Route, module: AppModule, source: TargetLanguage? = nil, target: TargetLanguage? = nil) {
        self.route = route
        self.module = module
        self.source = source
        self.target = target
        sourceID = source.map { Locale.Language(identifier: $0.languageCode).minimalIdentifier }
        targetID = target.map { Locale.Language(identifier: $0.languageCode).minimalIdentifier }
    }

    mutating func failed(_ error: Error) {
        switch error {
        case is CancellationError: category = .cancelled
        case LocalIssue.same: category = .sameLanguage
        case LocalIssue.ambiguous: category = .unknownLanguage
        case LocalIssue.pack: category = .missingPack
        case TranslationError.systemLanguageUnsupported, TranslationError.unsupportedLanguage: category = .unsupported
        case TranslationError.languageNotEnabled: category = .disabled
        case TranslationError.missingKey: category = .missingKey
        case TranslationError.recognitionTimeout: category = .recognitionTimeout
        case TranslationError.invalidImage, TranslationError.noText, TranslationError.emptyText: category = .noInput
        case TranslationError.network, is URLError: category = .network
        case TranslationError.timeout: category = .timeout
        case TranslationError.incompleteSystemTranslation: category = .emptySystem
        case TranslationError.emptyResponse: category = .emptyModel
        case TranslationError.modelRefused: category = .refused
        case TranslationError.incompleteTranslation, TranslationError.incompleteLayout: category = .incomplete
        case TranslationError.modelFailed, TranslationError.malformedResponse, TranslationError.http,
             TranslationError.httpDetail, TranslationError.streamFailure: category = .provider
        default: category = .system
        }
        if (error as? URLError)?.code == .timedOut { category = .timeout }
        if (error as? URLError)?.code == .cancelled { category = .cancelled }
        captureSystemCode(error)
    }

    mutating func captureSystemCode(_ error: Error) {
        let ns = error as NSError
        if [NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain, "Translation.TranslationError",
            "TranslationErrorDomain", "TranslationError", "com.apple.Translation", "com.apple.translation",
            "com.apple.Translation.ErrorDomain", "Translation.TranslationErrorDomain", "com.apple.Vision",
            "com.apple.translation.error", "com.apple.translation.TranslationError"].contains(ns.domain) {
            domain = ns.domain
            code = ns.code
        }
    }

    var detail: String {
        var lines = [route.rawValue + " · " + module.title]
        if let target {
            lines.append("\(source?.title ?? "自动") → \(target.title) · \(sourceID ?? "?") → \(targetID ?? "?")")
        }
        if let availability { lines.append("语言包 · " + availability.rawValue) }
        let stages = [("识字", ocr), ("准备", preparation), ("翻译", translation), ("共", elapsed)]
        let times = stages.compactMap { label, value in value.map { label + " " + SpeedRecord.format($0) } }
        if !times.isEmpty { lines.append(times.joined(separator: " · ")) }
        if total > 0 { lines.append("总数 \(total) · 透传 \(passed) · 成功 \(success) · 补跑 \(retries) · 失败 \(failedCount)") }
        if let category { lines.append(category.rawValue) }
        if let domain, let code { lines.append("\(domain) \(code)") }
        return lines.joined(separator: "\n")
    }
}

extension SpeedLog {
    private static let diagnosticKey = "screenTranslate.diagnostics.v1"
    static let diagnosticLimit = 40

    static func diagnostics() -> [TranslationDiagnostic] {
        lock.lock(); defer { lock.unlock() }
        guard let bytes = defaults.data(forKey: diagnosticKey) else { return [] }
        return (try? JSONDecoder().decode([TranslationDiagnostic].self, from: bytes)) ?? []
    }

    static func diagnose(_ item: TranslationDiagnostic) {
        defer { NotificationCenter.default.post(name: changed, object: nil) }
        lock.lock(); defer { lock.unlock() }
        if let data = defaults.data(forKey: diagnosticKey),
           (try? JSONDecoder().decode([TranslationDiagnostic].self, from: data)) == nil { return }
        let next = Array(([item] + diagnostics()).prefix(diagnosticLimit))
        if let bytes = try? JSONEncoder().encode(next) { defaults.set(bytes, forKey: diagnosticKey) }
    }

    static func unreadableRecords() -> (speed: Bool, diagnostics: Bool) {
        lock.lock(); defer { lock.unlock() }
        let speed = defaults.data(forKey: key).map { (try? JSONDecoder().decode([SpeedRecord].self, from: $0)) == nil } ?? false
        let diagnostics = defaults.data(forKey: diagnosticKey).map { (try? JSONDecoder().decode([TranslationDiagnostic].self, from: $0)) == nil } ?? false
        return (speed, diagnostics)
    }

    static func clearDiagnostics() {
        defer { NotificationCenter.default.post(name: changed, object: nil) }
        lock.lock(); defer { lock.unlock() }
        defaults.removeObject(forKey: diagnosticKey)
    }
}

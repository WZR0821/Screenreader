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
        let saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([SpeedRecord].self, from: $0) } ?? []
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

    static func endRun() {
        lock.lock(); defer { lock.unlock() }
        defaults.removeObject(forKey: runKey)
    }

    private static func save(_ run: Run) {
        lock.lock(); defer { lock.unlock() }
        if let data = try? JSONEncoder().encode(run) { defaults.set(data, forKey: runKey) }
    }
}

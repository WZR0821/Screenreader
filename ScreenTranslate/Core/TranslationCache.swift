import Foundation
import CryptoKit

/// Issued on the main actor. Cache actors check the same ticket at the
/// write itself, without suspending between the check and the mutation.
final class ScreenshotGate: @unchecked Sendable {
    static let shared = ScreenshotGate()
    private let lock = NSLock()
    private var current = UUID()

    @MainActor @discardableResult func advance() -> UUID {
        lock.lock(); defer { lock.unlock() }
        current = UUID()
        return current
    }

    func accepts(_ ticket: UUID?) -> Bool {
        guard let ticket else { return true }
        lock.lock(); defer { lock.unlock() }
        return ticket == current
    }

    func commit(_ ticket: UUID?, _ write: () -> Void) {
        guard let ticket else { write(); return }
        lock.lock(); defer { lock.unlock() }
        if current == ticket { write() }
    }
}

/// Bounded, process-local cache. No screenshots, credentials or cache files are stored.
actor TranslationCache {
    struct Statistics: Equatable, Sendable {
        var count: Int; var bytes: Int; var hits: Int; var misses: Int
    }
    static let shared = TranslationCache()
    private struct Entry { var output: TranslationOutput; var created: TimeInterval; var access: Int; var bytes: Int }
    private var entries: [String: Entry] = [:]
    private var sequence = 0
    private var generation = 0
    private var hits = 0, misses = 0
    private let capacity: Int
    private let byteLimit: Int
    private let lifetime: TimeInterval

    init(capacity: Int = 40, byteLimit: Int = 1_000_000, lifetime: TimeInterval = 1200) {
        self.capacity = max(0, capacity); self.byteLimit = max(0, byteLimit); self.lifetime = lifetime
    }

    static func key(text: String, settings: AppSettings, apiKey: String,
                    readingBlocks: [ReadingBlock]?, fromImageText: Bool, engine: String = "api") throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        if engine == "AppleTranslation" {
            return digest(try encoder.encode(["version": "AppleTranslation-5", "engine": engine,
                "text": text, "source": settings.source.rawValue, "target": settings.target.rawValue,
                "enabled": settings.enabledLanguages.map(\.rawValue).joined(separator: ","), "fixed": String(settings.keepChineseTarget),
                "mode": settings.mode.rawValue, "image": String(fromImageText),
                "blocks": String(decoding: try encoder.encode(readingBlocks), as: UTF8.self)]))
        }
        // Only what a request depends on: the other models kept under the provider do not matter.
        let config = String(decoding: try encoder.encode(settings.configuration.requestFields), as: UTF8.self)
        let blocks = String(decoding: try encoder.encode(readingBlocks), as: UTF8.self)
        let identity = ["version": TranslationPrompts.revision, "engine": engine, "text": text, "blocks": blocks,
            "provider": settings.activeID, "configuration": config, "source": settings.source.rawValue,
            "target": settings.target.rawValue, "fixed": String(settings.keepChineseTarget),
            "mode": settings.mode.rawValue, "tone": settings.tone.rawValue,
            "prompt": settings.customPrompt, "glossary": settings.glossary, "fromImage": String(fromImageText),
            // 2.3: a translation drawn on the picture is asked to stay short.
            "overlay": String(settings.imageOverlay),
            "credential": digest(Data(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).utf8))]
        return digest(try encoder.encode(identity))
    }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    func value(for key: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TranslationOutput? {
        expire(now: now)
        guard var entry = entries[key] else { misses += 1; return nil }
        hits += 1
        sequence += 1; entry.access = sequence; entries[key] = entry
        return entry.output
    }

    func insert(_ output: TranslationOutput, for key: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                generation expected: Int? = nil, screenshotTicket: UUID? = nil) {
        guard expected == nil || expected == generation else { return }
        expire(now: now)
        guard !output.text.isEmpty, !output.unverifiedCoverage,
              output.blocks?.contains(where: { $0.untranslated == true }) != true,
              let data = try? JSONEncoder().encode(output.blocks), capacity > 0 else { return }
        let size = output.text.utf8.count + data.count + (output.warning?.utf8.count ?? 0) + (output.engine?.utf8.count ?? 0)
        guard size <= byteLimit else { return }
        ScreenshotGate.shared.commit(screenshotTicket) {
            sequence += 1
            entries[key] = Entry(output: output, created: now, access: sequence, bytes: size)
        }
        while entries.count > capacity || entries.values.reduce(0, { $0 + $1.bytes }) > byteLimit {
            guard let oldest = entries.min(by: { $0.value.access < $1.value.access })?.key else { break }
            entries.removeValue(forKey: oldest)
        }
    }

    func generationToken() -> Int { generation }
    func statistics(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Statistics {
        expire(now: now)
        return .init(count: entries.count, bytes: entries.values.reduce(0) { $0 + $1.bytes }, hits: hits, misses: misses)
    }
    func clear() { entries.removeAll(); generation += 1; hits = 0; misses = 0 }
    private func expire(now: TimeInterval) { entries = entries.filter { now >= $0.value.created && now - $0.value.created < lifetime } }
}

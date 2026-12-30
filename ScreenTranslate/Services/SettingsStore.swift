import Foundation
import Combine

@MainActor
final class SettingsStore: ObservableObject {
    static let shared: SettingsStore = {
        #if DEBUG
        if DebugFixtures.enabled { return DebugFixtures.makeStore() }
        #endif
        return SettingsStore()
    }()
    @Published private(set) var settings: AppSettings
    @Published private(set) var historyUnavailable = false
    private(set) var settingsUnavailable = false
    var storageWarning: String? {
        if settingsUnavailable { return "设置无法读取，已保留原数据。请恢复可用副本后重新打开读屏。" }
        if historyUnavailable { return "翻译记录暂时无法读取，原文件已保留。请检查存储空间或恢复副本后重试。" }
        return nil
    }
    @Published private(set) var history: [TranslationResult] = []
    /// Provider entries that have an API key. Filled by `refreshKeys()`, which
    /// the settings pages call; nothing reads the keychain at launch.
    @Published private(set) var keyedIDs: Set<String> = []
    // This is a view hint only. Translation always reads the actual credential.
    private var keyHint: (id: String, configured: Bool)?
    var activeKeyConfigured: Bool {
        let id = settings.activeID
        if keyHint?.id == id, let hint = keyHint { return hint.configured }
        let configured = !apiKey(for: id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        keyHint = (id, configured)
        return configured
    }
    var recentResult: TranslationResult? { history.first }

    // Only the visible list changes during the grace period. Cold launches
    // still load the original files, including any legacy recent result.
    struct HistoryClear {
        let id = UUID()
        let rows: [TranslationResult]
        let duration: TimeInterval
        let deadline: ContinuousClock.Instant
        let ended: (UUID, Bool) -> Void
    }
    private var pendingClear: HistoryClear?
    private var clearTimer: Task<Void, Never>?
    var clearingHistory: Bool { pendingClear != nil }
    var storedHistoryCount: Int { pendingClear?.rows.count ?? history.count }
    let keychain: KeychainStore
    private let defaults: UserDefaults
    private let directory: URL
    // A stale, incomplete snapshot can outlive a later save and deletion.
    private var deletedResults = Set<UUID>()
    private var unsaved: (visible: TranslationResult, persisted: TranslationResult)?
    @Published private(set) var keychainUnavailable = false
    private let settingsKey = "screenTranslate.settings.v1"
    private var recentURL: URL { directory.appendingPathComponent("recent-result.json") }
    private var historyURL: URL { directory.appendingPathComponent("history.json") }

    init(defaults: UserDefaults = .standard, directory: URL? = nil,
         keychain: KeychainStore = KeychainStore()) {
        self.defaults = defaults
        self.keychain = keychain
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                    in: .userDomainMask)[0].appendingPathComponent("ScreenTranslate", isDirectory: true)
        if let data = defaults.data(forKey: settingsKey),
           let saved = try? JSONDecoder().decode(AppSettings.self, from: data) { settings = saved }
        else {
            settings = AppSettings()
            settingsUnavailable = defaults.object(forKey: settingsKey) != nil
        }
        refreshRecent()
    }

    func save(_ value: AppSettings, keys: [String: String]) throws {
        guard !settingsUnavailable else { throw TranslationError.persistence }
        var value = value
        value.normalizePreferences()
        guard value.glossary.count <= 4_000 else { throw TranslationError.tooMuchGlossary }
        guard value.modePrompts.values.allSatisfy({ $0.count <= TextPreparation.maximumPromptCharacters }) else { throw TranslationError.tooMuchPrompt }
        // Incomplete setup can be saved; translation validates the fields before any upload.
        if !value.configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = try APIClient.endpoint(configuration: value.configuration)
        }
        let data = try JSONEncoder().encode(value)
        let shrinking = value.saveRecentResult && value.historyLimit < settings.historyLimit
        // A smaller limit must not truncate a pending undo snapshot.
        if shrinking && clearingHistory { throw TranslationError.reviewConflict }
        let trimmed = shrinking ? Array(try loadHistory().prefix(value.historyLimit)) : nil
        var originals: [String: String] = [:]
        for (account, key) in keys {
            guard !key.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isNewline) else {
                throw TranslationError.credentialUnavailable
            }
            originals[account] = try keychain.read(account: account)
        }
        var written: [String] = []
        do {
            for (account, key) in keys {
                try keychain.write(key, account: account)
                written.append(account)
            }
            if !value.saveRecentResult && settings.saveRecentResult {
                _ = try loadHistory()
                try clearRecent()
            }
            else if let trimmed { try writeHistory(trimmed); history = trimmed }
        } catch {
            var failed = false
            for account in written.reversed() {
                do { try keychain.write(originals[account] ?? "", account: account) }
                catch { failed = true }
            }
            if failed { refreshKeys(); throw TranslationError.credentialUnavailable }
            throw error
        }
        defaults.set(data, forKey: settingsKey)
        settings = value
        if !keys.isEmpty { refreshKeys() }
    }

    func credentials() throws -> (AppSettings, String) {
        let current = settings
        let key = try keychain.read(account: current.activeID)
        guard !key.isEmpty else { throw TranslationError.missingKey }
        return (current, key)
    }

    /// The saved key of one provider entry; empty when there is none.
    func apiKey(for entryID: String) -> String { (try? keychain.read(account: entryID)) ?? "" }

    /// Re-reads which provider entries have a key.
    func refreshKeys() {
        var ids = Set(AIProvider.allCases.map(\.rawValue)).union(settings.configurations.keys)
            .union(settings.providerList ?? [])
        ids.insert(settings.activeID)
        do {
            let keyed = try ids.filter { try !keychain.read(account: $0).isEmpty }
            keyHint = (settings.activeID, keyed.contains(settings.activeID))
            if keyed != keyedIDs { keyedIDs = keyed }
            if keychainUnavailable { keychainUnavailable = false }
        } catch {
            keyHint = nil
            if !keychainUnavailable { keychainUnavailable = true }
        }
    }

    func updateLanguages(source: SourceLanguage, target: TargetLanguage) throws {
        var updated = settings
        updated.source = source
        updated.target = target
        try save(updated, keys: [:])
    }

    func swapLanguages() throws {
        guard settings.source != .automatic else { return }
        var updated = settings
        updated.swapLanguages()
        try save(updated, keys: [:])
    }

    func updateImageMode(_ mode: ImageTranslationMode) throws {
        var updated = settings
        updated.imageMode = mode
        try updateMode(updated.mode)
    }

    func updateMode(_ mode: TranslationMode) throws {
        guard settings.allowedModes.contains(mode) else { throw TranslationError.modeUnavailable }
        var updated = settings
        updated.mode = mode
        try save(updated, keys: [:])
    }

    func updateQuickEngine(_ engine: QuickTranslationEngine) throws {
        var updated = settings
        updated.quickEngine = engine
        try save(updated, keys: [:])
    }

    func credentials(for mode: TranslationMode) throws -> (AppSettings, String) {
        guard settings.allowedModes.contains(mode) else { throw TranslationError.modeUnavailable }
        var current = settings
        current.mode = mode
        let key = try keychain.read(account: current.activeID)
        guard !key.isEmpty else { throw TranslationError.missingKey }
        return (current, key)
    }

    func record(_ result: TranslationResult) throws {
        guard !result.incomplete, settings.saveRecentResult else { return }
        try commitHistoryClear()
        var updated = try loadHistory()
        updated.removeAll { $0.id == result.id }
        updated.insert(result.historyValue, at: 0)
        updated = Array(updated.prefix(settings.historyLimit))
        try writeHistory(updated)
        history = updated
    }

    // A review made in history can be newer than the still-open picture.
    // A local edit whose disk write failed takes precedence over its old row.
    func newerReview(of visible: TranslationResult) -> TranslationResult? {
        guard unsaved?.visible != visible,
              let saved = history.first(where: { $0.id == visible.id }),
              saved != visible, saved.preservesReaderText else { return nil }
        return saved
    }

    /// Revisions replace the existing row, without reviving a deleted record.
    @discardableResult
    func replaceRecordedResult(_ expected: TranslationResult, with replacement: TranslationResult) throws -> Bool {
        guard !replacement.incomplete else { return false }
        guard expected.id == replacement.id else { throw TranslationError.reviewConflict }
        guard settings.saveRecentResult, !clearingHistory else { return false }
        var updated = try loadHistory()
        guard let index = updated.firstIndex(where: { $0.id == expected.id }) else { return false }
        guard updated[index].historyValue == expected.historyValue else { throw TranslationError.reviewConflict }
        updated[index] = replacement.historyValue
        try writeHistory(updated)
        history = updated
        return true
    }

    /// Apply the same version and persistence rules in every reader.
    func commitRevision(_ replacement: TranslationResult, replacing expected: TranslationResult,
                        fromReader: Bool = false) throws -> TranslationResult {
        guard replacement.id == expected.id else { throw TranslationError.reviewConflict }
        // Reject before changing either the visible revision or the retry
        // baseline. A partially repaired document can still be repaired in steps.
        if fromReader || expected.module == .image || expected.imageMode != nil || replacement.manuallyTranslated == true,
           !expected.incomplete, replacement.incomplete || replacement.translated.allSatisfy(\.isWhitespace) {
            let reason = ProfessionalLayout.numberMismatchWarning(for: replacement.blocks ?? [])
            throw ReaderRetranslation.Notice(message: (reason ?? "") + "本次重译未完成，已保留上次完整译文。请重试或取消修改。")
        }
        var result = replacement
        let previous = unsaved?.visible == expected ? unsaved?.persisted ?? expected : expected
        if result.incomplete {
            // Keep the last complete revision as the conflict check for the eventual retry.
            unsaved = (result, previous)
            return result
        }
        do {
            if previous.incomplete {
                if settings.saveRecentResult && !deletedResults.contains(previous.id) {
                    guard try !loadHistory().contains(where: { $0.id == previous.id }) else {
                        throw TranslationError.reviewConflict
                    }
                    try record(result)
                }
            } else {
                try replaceRecordedResult(previous, with: result)
            }
            if unsaved?.visible.id == expected.id { unsaved = nil }
        }
        catch TranslationError.reviewConflict {
            refreshRecent()
            throw TranslationError.reviewConflict
        } catch {
            result.warning = [result.warning, "翻译记录更新失败，本次修改仅在当前页面显示。"]
                .compactMap { $0 }.joined(separator: "\n")
            unsaved = (result, previous)
        }
        return result
    }

    func deleteResult(_ id: UUID) throws {
        guard !clearingHistory else { return }
        let updated = try loadHistory().filter { $0.id != id }
        try writeHistory(updated)
        deletedResults.insert(id)
        history = updated
    }

    private func loadHistory() throws -> [TranslationResult] {
        do {
            if FileManager.default.fileExists(atPath: historyURL.path) {
                return try JSONDecoder().decode([TranslationResult].self, from: Data(contentsOf: historyURL))
            }
            if FileManager.default.fileExists(atPath: recentURL.path) {
                return [try JSONDecoder().decode(TranslationResult.self, from: Data(contentsOf: recentURL))]
            }
            return []
        } catch {
            historyUnavailable = true
            throw TranslationError.persistence
        }
    }

    private func writeHistory(_ results: [TranslationResult]) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(results.map(\.historyValue)).write(to: historyURL,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            historyUnavailable = false
            // Once the new file is safely written, the legacy file is no longer authoritative.
            if FileManager.default.fileExists(atPath: recentURL.path) { try FileManager.default.removeItem(at: recentURL) }
        } catch { throw TranslationError.persistence }
    }

    @discardableResult
    func beginHistoryClear(voiceOver: Bool, ended: @escaping (UUID, Bool) -> Void = { _, _ in }) -> HistoryClear? {
        guard !history.isEmpty, !historyUnavailable, pendingClear == nil else { return nil }
        let duration: TimeInterval = voiceOver ? 10 : 5
        let pending = HistoryClear(rows: history, duration: duration,
                                   deadline: .now.advanced(by: .seconds(duration)), ended: ended)
        pendingClear = pending
        history = []
        clearTimer = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: pending.deadline, clock: .continuous) } catch { return }
            guard self?.pendingClear?.id == pending.id else { return }
            self?.finishPendingHistoryClear()
        }
        return pending
    }

    func undoHistoryClear(_ id: UUID) {
        guard let pending = pendingClear, pending.id == id else { return }
        guard ContinuousClock.now < pending.deadline else { finishPendingHistoryClear(); return }
        endHistoryClear(restore: true)
    }

    private func endHistoryClear(restore: Bool, failed: Bool = false) {
        guard let pending = pendingClear else { return }
        clearTimer?.cancel()
        clearTimer = nil
        pendingClear = nil
        if restore { history = pending.rows }
        pending.ended(pending.id, failed)
    }

    /// Timeout and backgrounding share the same synchronous commit. A new
    /// record also uses it, propagating any IO failure before touching disk.
    func finishPendingHistoryClear() {
        do { try commitHistoryClear() }
        catch { /* commit restored the list and notified the presenting UI */ }
    }

    private func commitHistoryClear() throws {
        guard clearingHistory else { return }
        do { try clearRecent() }
        catch {
            endHistoryClear(restore: true, failed: true)
            throw error
        }
    }

    func clearRecent() throws {
        do {
            for url in [recentURL, historyURL] where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            deletedResults.formUnion((pendingClear?.rows ?? history).map(\.id))
            endHistoryClear(restore: false)
            history = []; unsaved = nil; historyUnavailable = false
        } catch { throw TranslationError.persistence }
    }

    func refreshRecent() {
        guard !clearingHistory else { return }
        guard settings.saveRecentResult else { history = []; return }
        guard let saved = try? loadHistory() else { return }
        historyUnavailable = false
        history = Array(saved.prefix(settings.historyLimit))
        if !saved.isEmpty && !FileManager.default.fileExists(atPath: historyURL.path) {
            try? writeHistory(history)
        }
    }
}

// MARK: - Provider entries

extension SettingsStore {
    /// Entries shown under 供应商.
    var listedProviderIDs: [String] { settings.listedProviderIDs(keyed: keyedIDs) }

    /// Applies one edit to the saved settings.
    func change(keys: [String: String] = [:], _ edit: (inout AppSettings) -> Void) throws {
        var value = settings
        edit(&value)
        try save(value, keys: keys)
    }

    /// Adds a provider with its key. It becomes the one in use only when the
    /// current one has no key yet, so adding never changes a working setup.
    func addProvider(_ kind: AIProvider, configuration: ProviderConfiguration, key: String) throws -> (id: String, activated: Bool) {
        // `save` only checks the address of the entry in use; a new one is checked here.
        _ = try APIClient.endpoint(configuration: configuration)
        refreshKeys()
        var value = settings
        let previous = value.activeID
        let id = value.addProvider(kind, configuration: configuration, keyed: keyedIDs)
        let activated = !keyedIDs.contains(previous)
        if activated {
            value.activate(id)
            // The untouched default provider was never set up; it leaves the list.
            if previous != id, value.configurations[previous] == nil { value.providerList?.removeAll { $0 == previous } }
        }
        try save(value, keys: [id: key])
        return (id, activated)
    }

    /// Removes a provider together with its key.
    func removeProvider(_ entryID: String) throws {
        refreshKeys()
        var value = settings
        guard value.removeProvider(entryID, keyed: keyedIDs) else { return }
        try save(value, keys: [entryID: ""])
    }
}

// 2.6.3 requires a string. Missing metadata must never inherit the current provider.
private extension TranslationResult {
    var historyValue: Self {
        guard engine?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else { return self }
        var value = self
        value.engine = "未记录"
        return value
    }
}

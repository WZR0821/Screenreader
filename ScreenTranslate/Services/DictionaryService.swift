import Foundation
import Combine

/// A word kept in 生词本, with the sentence it was met in.
struct WordbookEntry: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var headword: String
    var reading: String?
    var meaning: String
    var sentence: String?
    var added: Date
}

/// The bundled dictionaries, what was looked up recently, 生词本, and what
/// the AI model already wrote (notes and AI 查词 entries are each requested
/// only once).
@MainActor
final class DictionaryService: ObservableObject {
    static let shared: DictionaryService = {
        #if DEBUG
        // UI tests start with an empty word book, as they do with empty settings.
        if DebugFixtures.enabled { return DebugFixtures.makeDictionary() }
        #endif
        return DictionaryService()
    }()
    let store: DictionaryStore
    /// 最近查过, newest first, each with its reading and meaning.
    @Published private(set) var history: [DictionaryHistoryItem] = []
    @Published private(set) var wordbook: [WordbookEntry] = []
    private struct NoteArchive: Codable {
        var values: [String: String] = [:]
        var order: [String] = []
    }
    @Published private var notes = NoteArchive()
    @Published private var wordbookError: String?
    @Published private var cacheError: String?
    private var unreadableNotes = false
    private var unreadableEntries = false
    private var unreadableHistory = false
    var storageError: String? {
        if let wordbookError { return wordbookError }
        if unreadableHistory { return "最近查过无法读取，已暂停写入。恢复副本后请重开读屏。" }
        if unreadableNotes || unreadableEntries { return "部分 AI 缓存无法读取，已保留原文件。请恢复副本或清除 AI 缓存后重试。" }
        return cacheError
    }
    private var unreadableWordbook = false
    /// AI 查词 replies by the word asked and by the headword, newest last.
    @Published private var aiEntries: [AIEntryRecord] = []
    var hasAIContent: Bool { unreadableNotes || unreadableEntries || !notes.values.isEmpty || !aiEntries.isEmpty }
    private let directory: URL
    private let defaults: UserDefaults
    private let historyKey = "screenTranslate.dictionary.history"
    /// 2.0.0 kept the words alone.
    private let legacyRecentsKey = "screenTranslate.dictionary.recents"

    private struct AIEntryRecord: Codable {
        var keys: [String]
        var reply: String
        var query: String
    }

    init(bundle: Bundle = .main, directory: URL? = nil, defaults: UserDefaults = .standard) {
        func resource(_ name: String) -> URL? {
            bundle.url(forResource: name, withExtension: "sqlite")
                ?? bundle.url(forResource: name, withExtension: "sqlite", subdirectory: "Dictionary")
        }
        store = DictionaryStore(english: resource("en-zh"), japanese: resource("ja-zh"))
        self.defaults = defaults
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScreenTranslate/Dictionary", isDirectory: true)
        if FileManager.default.fileExists(atPath: wordbookURL.path) {
            do { wordbook = try JSONDecoder().decode([WordbookEntry].self, from: Data(contentsOf: wordbookURL)) }
            catch {
                unreadableWordbook = true
                wordbookError = "收藏暂时无法读取，已保留原文件。请重新打开读屏。"
            }
        }
        if let data = try? Data(contentsOf: notesURL) {
            if let saved = try? JSONDecoder().decode(NoteArchive.self, from: data) {
                notes = saved
            } else if let legacy = try? JSONDecoder().decode([String: String].self, from: data) {
                // Earlier files have no timestamps. All legacy entries precede every new write.
                notes = NoteArchive(values: legacy, order: legacy.keys.sorted())
            } else { unreadableNotes = true }
        } else if FileManager.default.fileExists(atPath: notesURL.path) { unreadableNotes = true }
        if FileManager.default.fileExists(atPath: aiEntriesURL.path) {
            do { aiEntries = try JSONDecoder().decode([AIEntryRecord].self, from: Data(contentsOf: aiEntriesURL)) }
            catch { unreadableEntries = true }
        }
        if defaults.object(forKey: historyKey) != nil {
            if let data = defaults.data(forKey: historyKey),
               let saved = try? JSONDecoder().decode([DictionaryHistoryItem].self, from: data) {
                history = saved
            } else { unreadableHistory = true }
        } else if let words = defaults.stringArray(forKey: legacyRecentsKey) {
            // Fill in what 2.0.0 did not keep; a word the dictionary no longer finds is dropped.
            history = words.prefix(30).compactMap { word in store.lookup(word).first.map { DictionaryHistoryItem($0) } }
            saveHistory()
            defaults.removeObject(forKey: legacyRecentsKey)
        }
    }

    private var wordbookURL: URL { directory.appendingPathComponent("wordbook.json") }
    private var notesURL: URL { directory.appendingPathComponent("ai-notes.json") }
    private var aiEntriesURL: URL { directory.appendingPathComponent("ai-entries.json") }

    // MARK: Lookup, off the main thread

    func lookup(_ word: String) async -> [DictionaryEntry] {
        let store = store
        return await Task.detached(priority: .userInitiated) { store.lookup(word) }.value
    }

    func lookup(in text: String, at offset: Int) async -> (range: Range<Int>, entries: [DictionaryEntry])? {
        let store = store
        return await Task.detached(priority: .userInitiated) { store.lookup(in: text, at: offset) }.value
    }

    /// The word as typed and its dictionary form first, then words that start
    /// with it; Chinese also finds English and Japanese words that mean it.
    func search(_ query: String) async -> DictionarySearchResults {
        let store = store
        return await Task.detached(priority: .userInitiated) { store.searchAll(query) }.value
    }

    /// 变形 made on the phone (2.2), or nil when the model has to answer.
    func localForms(for entry: DictionaryEntry) async -> [DictionaryFormRow]? {
        let store = store
        return await Task.detached(priority: .userInitiated) {
            DictionaryForms.rows(for: entry, englishForms: store.englishForms(of: entry))
        }.value
    }

    // MARK: 最近查过

    func noteLookup(_ entry: DictionaryEntry) {
        guard !unreadableHistory else { return }
        history.removeAll { $0.id == entry.id || $0.headword == entry.headword }
        history.insert(DictionaryHistoryItem(entry), at: 0)
        history = Array(history.prefix(50))
        saveHistory()
    }

    func removeHistory(_ id: String) { history.removeAll { $0.id == id }; saveHistory() }

    func clearHistory() { unreadableHistory = false; history = []; defaults.removeObject(forKey: historyKey) }

    private func saveHistory() {
        guard !unreadableHistory else { return }
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: historyKey) }
    }

    // MARK: 生词本

    func isSaved(_ entry: DictionaryEntry) -> Bool { wordbook.contains { $0.id == entry.id } }

    func toggleSaved(_ entry: DictionaryEntry, sentence: String?) {
        var next = wordbook
        if isSaved(entry) { next.removeAll { $0.id == entry.id } }
        else {
            // A part of speech once for the meanings under it: “一段动词 吃；食用；生活”.
            var previous: String?
            let meaning = entry.senses.prefix(3).map { sense -> String in
                let text = sense.text.isEmpty ? sense.english.joined(separator: "; ") : sense.text
                defer { previous = sense.pos }
                return (sense.pos.isEmpty || sense.pos == previous ? "" : sense.pos + " ") + text
            }.joined(separator: "；")
            next.insert(WordbookEntry(id: entry.id, headword: entry.headword, reading: entry.reading, meaning: meaning,
                                          sentence: sentence.map { String($0.prefix(300)) }, added: Date()), at: 0)
        }
        saveWordbook(next)
    }

    func remove(_ ids: [String]) { saveWordbook(wordbook.filter { !ids.contains($0.id) }) }

    private func persist<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func saveWordbook(_ next: [WordbookEntry]) {
        guard !unreadableWordbook else {
            wordbookError = "收藏无法读取，当前修改未保存。已保留原文件，请重新打开读屏。"
            return
        }
        do {
            try persist(next, to: wordbookURL)
            wordbook = next
            wordbookError = nil
        } catch {
            wordbookError = "收藏未能保存。请检查可用空间后重试。"
        }
    }

    /// Exports saved words as a spreadsheet CSV file.
    func exportCSV(directory: URL? = nil) throws -> URL {
        try export(anki: false, directory: directory)
    }

    /// Saved words as a file to share. Keeps signature compatibility while the UI exports CSV only.
    func export(anki: Bool, directory: URL? = nil) throws -> URL {
        guard !unreadableWordbook else { throw TranslationError.persistence }
        let folder = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("wordbook-export", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(anki ? "读屏收藏.txt" : "读屏收藏.csv")
        let text: String
        if anki {
            func clean(_ value: String) -> String {
                value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\t", with: " ")
                    .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                    .replacingOccurrences(of: "\n", with: "<br>")
            }
            text = wordbook.map { word in
                let back = [word.reading, word.meaning, word.sentence].compactMap { $0 }.filter { !$0.isEmpty }.map(clean).joined(separator: "<br>")
                return clean(word.headword) + "\t" + back
            }.joined(separator: "\n")
        } else {
            func field(_ value: String?) -> String {
                var text = value ?? ""
                if let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first, "=+-@".contains(first) {
                    text = "'" + text
                }
                return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            text = "\u{FEFF}词,读音,释义,例句,加入时间\n" + wordbook.map { word in
                [field(word.headword), field(word.reading), field(word.meaning), field(word.sentence),
                 field(word.added.formatted(.iso8601.year().month().day()))].joined(separator: ",")
            }.joined(separator: "\n")
        }
        let bytes = Data(text.utf8)
        try bytes.write(to: url, options: .atomic)
        guard try Data(contentsOf: url) == bytes else { throw TranslationError.persistence }
        return url
    }

    // MARK: AI notes

    static func noteKey(_ entry: DictionaryEntry, kind: DictionaryAIKind, context: String?) -> String {
        [entry.id, kind.rawValue, kind == .inContext ? (context ?? "") : ""].joined(separator: "|")
    }

    /// A note kept from before; one too short to be an answer (2.1 could keep
    /// the "•" of a cut-off reply) counts as none, so it is asked again.
    func note(for key: String) -> String? {
        notes.values[key].flatMap { DictionaryReplyCheck.isUsable($0) ? $0 : nil }
    }

    func saveNote(_ text: String, for key: String) {
        guard !unreadableNotes, DictionaryReplyCheck.isUsable(text) else { return }
        var next = notes
        next.values[key] = text
        next.order.removeAll { $0 == key }
        next.order.append(key)
        if next.order.count > 400 {
            for old in next.order.dropLast(300) { next.values[old] = nil }
            next.order = Array(next.order.suffix(300))
        }
        do { try persist(next, to: notesURL); notes = next; cacheError = nil }
        catch { cacheError = "本次 AI 补充未能保存，下次查看可能需要重新请求。" }
    }

    @discardableResult
    func clearNotes() -> Bool {
        do {
            if FileManager.default.fileExists(atPath: notesURL.path) { try FileManager.default.removeItem(at: notesURL) }
            notes = NoteArchive(); unreadableNotes = false
            if FileManager.default.fileExists(atPath: aiEntriesURL.path) { try FileManager.default.removeItem(at: aiEntriesURL) }
            aiEntries = []; unreadableEntries = false
            cacheError = nil
            return true
        } catch {
            cacheError = "AI 内容未能全部清除，请重试。"
            return false
        }
    }

    // MARK: AI 查词

    static func aiKey(_ word: String) -> String { DictionaryAILookup.clean(word).lowercased() }

    /// The entry the model wrote for this word before, if any: asked as this
    /// word, or reached by its headword (from 最近查过 or 生词本).
    func aiEntry(for word: String) -> DictionaryEntry? {
        let key = Self.aiKey(word)
        guard let record = aiEntries.last(where: { $0.keys.contains(key) }),
              case .entry(let entry)? = DictionaryAILookup.parse(record.reply, query: record.query) else { return nil }
        return entry
    }

    func saveAIEntry(_ reply: String, query: String, entry: DictionaryEntry) {
        let keys = Array(Set([Self.aiKey(query), Self.aiKey(entry.headword)]).filter { !$0.isEmpty })
        guard !unreadableEntries, !keys.isEmpty else { return }
        var next = aiEntries.filter { Set($0.keys).isDisjoint(with: keys) }
        next.append(AIEntryRecord(keys: keys, reply: reply, query: query))
        if next.count > 500 { next.removeFirst(next.count - 500) }
        do { try persist(next, to: aiEntriesURL); aiEntries = next; cacheError = nil }
        catch { cacheError = "AI 查词结果未能保存，请检查可用空间。" }
    }
}

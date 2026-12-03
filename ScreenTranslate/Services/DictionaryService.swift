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
    private var notes: [String: String] = [:]
    /// AI 查词 replies by the word asked and by the headword, newest last.
    private var aiEntries: [AIEntryRecord] = []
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
        wordbook = (try? JSONDecoder().decode([WordbookEntry].self, from: Data(contentsOf: wordbookURL))) ?? []
        notes = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: notesURL))) ?? [:]
        aiEntries = (try? JSONDecoder().decode([AIEntryRecord].self, from: Data(contentsOf: aiEntriesURL))) ?? []
        if let data = defaults.data(forKey: historyKey), let saved = try? JSONDecoder().decode([DictionaryHistoryItem].self, from: data) {
            history = saved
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
        history.removeAll { $0.id == entry.id || $0.headword == entry.headword }
        history.insert(DictionaryHistoryItem(entry), at: 0)
        history = Array(history.prefix(50))
        saveHistory()
    }

    func removeHistory(_ id: String) { history.removeAll { $0.id == id }; saveHistory() }

    func clearHistory() { history = []; defaults.removeObject(forKey: historyKey) }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: historyKey) }
    }

    // MARK: 生词本

    func isSaved(_ entry: DictionaryEntry) -> Bool { wordbook.contains { $0.id == entry.id } }

    func toggleSaved(_ entry: DictionaryEntry, sentence: String?) {
        if isSaved(entry) { wordbook.removeAll { $0.id == entry.id } }
        else {
            // A part of speech once for the meanings under it: “一段动词 吃；食用；生活”.
            var previous: String?
            let meaning = entry.senses.prefix(2).map { sense -> String in
                let text = sense.text.isEmpty ? sense.english.joined(separator: "; ") : sense.text
                defer { previous = sense.pos }
                return (sense.pos.isEmpty || sense.pos == previous ? "" : sense.pos + " ") + text
            }.joined(separator: "；")
            wordbook.insert(WordbookEntry(id: entry.id, headword: entry.headword, reading: entry.reading, meaning: meaning,
                                          sentence: sentence.map { String($0.prefix(300)) }, added: Date()), at: 0)
        }
        saveWordbook()
    }

    func remove(_ ids: [String]) { wordbook.removeAll { ids.contains($0.id) }; saveWordbook() }

    private func saveWordbook() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(wordbook).write(to: wordbookURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// 生词本 as a file to share: CSV for spreadsheets, or tab-separated text
    /// that Anki imports as front and back.
    func export(anki: Bool) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wordbook-export", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(anki ? "读屏生词本-Anki.txt" : "读屏生词本.csv")
        let text: String
        if anki {
            func clean(_ value: String) -> String { value.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: "<br>") }
            text = wordbook.map { word in
                let back = [word.reading, word.meaning, word.sentence].compactMap { $0 }.filter { !$0.isEmpty }.map(clean).joined(separator: "<br>")
                return clean(word.headword) + "\t" + back
            }.joined(separator: "\n")
        } else {
            func field(_ value: String?) -> String { "\"" + (value ?? "").replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            text = "\u{FEFF}词,读音,释义,例句,加入时间\n" + wordbook.map { word in
                [field(word.headword), field(word.reading), field(word.meaning), field(word.sentence),
                 field(word.added.formatted(.iso8601.year().month().day()))].joined(separator: ",")
            }.joined(separator: "\n")
        }
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }

    // MARK: AI notes

    static func noteKey(_ entry: DictionaryEntry, kind: DictionaryAIKind, context: String?) -> String {
        [entry.id, kind.rawValue, kind == .inContext ? (context ?? "") : ""].joined(separator: "|")
    }

    /// A note kept from before; one too short to be an answer (2.1 could keep
    /// the "•" of a cut-off reply) counts as none, so it is asked again.
    func note(for key: String) -> String? {
        notes[key].flatMap { DictionaryReplyCheck.isUsable($0) ? $0 : nil }
    }

    func saveNote(_ text: String, for key: String) {
        guard DictionaryReplyCheck.isUsable(text) else { return }
        notes[key] = text
        // Keep the newest few hundred.
        if notes.count > 400 { notes = Dictionary(uniqueKeysWithValues: notes.suffix(300).map { ($0.key, $0.value) }) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(notes).write(to: notesURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clearNotes() {
        notes = [:]; aiEntries = []
        try? FileManager.default.removeItem(at: notesURL)
        try? FileManager.default.removeItem(at: aiEntriesURL)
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
        let keys = Array(Set([Self.aiKey(query), Self.aiKey(entry.headword)]))
        aiEntries.removeAll { !Set($0.keys).isDisjoint(with: keys) }
        aiEntries.append(AIEntryRecord(keys: keys, reply: reply, query: query))
        if aiEntries.count > 500 { aiEntries.removeFirst(aiEntries.count - 500) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(aiEntries).write(to: aiEntriesURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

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

/// The bundled dictionaries, what was looked up recently, 生词本, and the
/// AI notes already fetched (each is requested only once).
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
    @Published private(set) var recents: [String] = []
    @Published private(set) var wordbook: [WordbookEntry] = []
    private var notes: [String: String] = [:]
    private let directory: URL
    private let defaults: UserDefaults
    private let recentsKey = "screenTranslate.dictionary.recents"

    init(bundle: Bundle = .main, directory: URL? = nil, defaults: UserDefaults = .standard) {
        func resource(_ name: String) -> URL? {
            bundle.url(forResource: name, withExtension: "sqlite")
                ?? bundle.url(forResource: name, withExtension: "sqlite", subdirectory: "Dictionary")
        }
        store = DictionaryStore(english: resource("en-zh"), japanese: resource("ja-zh"))
        self.defaults = defaults
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScreenTranslate/Dictionary", isDirectory: true)
        recents = defaults.stringArray(forKey: recentsKey) ?? []
        wordbook = (try? JSONDecoder().decode([WordbookEntry].self, from: Data(contentsOf: wordbookURL))) ?? []
        notes = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: notesURL))) ?? [:]
    }

    private var wordbookURL: URL { directory.appendingPathComponent("wordbook.json") }
    private var notesURL: URL { directory.appendingPathComponent("ai-notes.json") }

    // MARK: Lookup, off the main thread

    func lookup(_ word: String) async -> [DictionaryEntry] {
        let store = store
        return await Task.detached(priority: .userInitiated) { store.lookup(word) }.value
    }

    func lookup(in text: String, at offset: Int) async -> (range: Range<Int>, entries: [DictionaryEntry])? {
        let store = store
        return await Task.detached(priority: .userInitiated) { store.lookup(in: text, at: offset) }.value
    }

    func search(_ query: String) async -> [DictionaryEntry] {
        let store = store
        return await Task.detached(priority: .userInitiated) { () -> [DictionaryEntry] in
            // The word as typed and its dictionary form first, then words that start with it.
            var found = store.lookup(query)
            for entry in store.search(query, limit: 40) where !found.contains(where: { $0.id == entry.id }) { found.append(entry) }
            return found
        }.value
    }

    // MARK: Recents

    func noteLookup(_ entry: DictionaryEntry) {
        recents.removeAll { $0 == entry.headword }
        recents.insert(entry.headword, at: 0)
        recents = Array(recents.prefix(30))
        defaults.set(recents, forKey: recentsKey)
    }

    func clearRecents() { recents = []; defaults.removeObject(forKey: recentsKey) }

    // MARK: 生词本

    func isSaved(_ entry: DictionaryEntry) -> Bool { wordbook.contains { $0.id == entry.id } }

    func toggleSaved(_ entry: DictionaryEntry, sentence: String?) {
        if isSaved(entry) { wordbook.removeAll { $0.id == entry.id } }
        else {
            let meaning = entry.senses.prefix(2).map { ($0.pos.isEmpty ? "" : $0.pos + " ") + ($0.text.isEmpty ? $0.english.joined(separator: "; ") : $0.text) }
                .joined(separator: "；")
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

    func note(for key: String) -> String? { notes[key] }

    func saveNote(_ text: String, for key: String) {
        notes[key] = text
        // Keep the newest few hundred.
        if notes.count > 400 { notes = Dictionary(uniqueKeysWithValues: notes.suffix(300).map { ($0.key, $0.value) }) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(notes).write(to: notesURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clearNotes() {
        notes = [:]
        try? FileManager.default.removeItem(at: notesURL)
    }
}

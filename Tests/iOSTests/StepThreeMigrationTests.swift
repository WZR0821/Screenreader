import XCTest
@testable import ScreenTranslate

@MainActor
final class StepThreeMigrationTests: XCTestCase {
    private struct Snapshot: Codable {
        var settings: AppSettings
        var history: [TranslationResult]
        var words: [WordbookEntry]
        var speed: [SpeedRecord]
    }
    private let settingsKey = "screenTranslate.settings.v1"
    private let speedKey = "screenTranslate.speedLog"
    private let reply = "WORD: ググる\nLANGUAGE: Japanese\nREADING: ぐぐる\nNOTE: ググった 是 ググる 的过去式\nSENSE: 五段动词 | 用谷歌搜索"

    private func isolated(_ body: (URL, UserDefaults, KeychainStore) async throws -> Void) async throws {
        let id = "StepThree." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let keys = KeychainStore(service: id)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let previous = SpeedLog.defaults
        SpeedLog.defaults = defaults
        defer {
            SpeedLog.defaults = previous
            try? keys.write("", provider: .custom)
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: dir)
        }
        try await body(dir, defaults, keys)
    }

    func testFirstLaunchOfflineLookupAndFallbacksWithoutCredentials() async throws {
        try await isolated { dir, defaults, keys in
            let store = SettingsStore(defaults: defaults, directory: dir, keychain: keys)
            XCTAssertEqual(AppRouter.firstTab, .dictionary)
            XCTAssertTrue(store.history.isEmpty)
            XCTAssertThrowsError(try store.credentials())
            let dictionary = DictionaryService(directory: dir, defaults: defaults)
            for (word, lemma) in [("went", "go"), ("食べた", "食べる")] {
                let results = await dictionary.lookup(word)
                let entry = try XCTUnwrap(results.first)
                XCTAssertEqual(entry.headword, lemma)
                for _ in 0..<3 { dictionary.toggleSaved(entry, sentence: word) }
                XCTAssertEqual(dictionary.wordbook.filter { $0.id == entry.id }.count, 1)
            }
            XCTAssertEqual(dictionary.wordbook.count, 2)
            let router = AppRouter()
            router.tab = .translate
            let image = Data([1, 2, 3])
            try router.openImage(image)
            let id = try XCTUnwrap(router.readyImage)
            XCTAssertEqual(router.consumeImage(id)?.data, image)
            var settings = store.settings
            settings.lastModule = .ai
            XCTAssertEqual(settings.actionModule(hasAIKey: false).module, .quick)
            settings.lastModule = .image
            XCTAssertEqual(settings.actionModule(hasAIKey: false).module, .image)
            let model = TranslationViewModel(store: store)
            model.text = "Keep this input"
            XCTAssertThrowsError(try model.acceptImage(Data()))
            XCTAssertFalse(model.busy)
            XCTAssertEqual(model.text, "Keep this input")
        }
    }

    func testUpgradeFromActual263SnapshotAndRewriteForOldDecoder() async throws {
        try await isolated { dir, defaults, keys in
            let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "upgrade-263", withExtension: "json"))
            let bytes = try Data(contentsOf: file)
            let old = try JSONDecoder().decode(Snapshot.self, from: bytes)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            var rows = try XCTUnwrap(object["history"] as? [[String: Any]])
            // 2.6.3 emitted a required engine. Also exercise import of a still older incomplete record.
            rows[1].removeValue(forKey: "engine")
            let url = dir.appendingPathComponent("history.json")
            try JSONSerialization.data(withJSONObject: rows).write(to: url)
            defaults.set(try JSONSerialization.data(withJSONObject: XCTUnwrap(object["settings"])), forKey: settingsKey)
            defaults.set(try JSONSerialization.data(withJSONObject: XCTUnwrap(object["speed"])), forKey: speedKey)
            try JSONSerialization.data(withJSONObject: XCTUnwrap(object["words"])).write(to: dir.appendingPathComponent("wordbook.json"))
            try JSONEncoder().encode(["note": "She went home.\n她回家了。"]).write(to: dir.appendingPathComponent("ai-notes.json"))
            let ai = [["keys": ["ググる", "ググった"], "reply": reply, "query": "ググった"]]
            try JSONSerialization.data(withJSONObject: ai).write(to: dir.appendingPathComponent("ai-entries.json"))
            let token = UUID().uuidString
            try keys.write(token, provider: .custom)
            for _ in 0..<3 {
                let store = SettingsStore(defaults: defaults, directory: dir, keychain: keys)
                let dictionary = DictionaryService(directory: dir, defaults: defaults)
                XCTAssertEqual(store.settings, old.settings)
                XCTAssertEqual(store.settings.reader.cardScale, 0.88)
                XCTAssertEqual(store.history.map(\.id), old.history.map(\.id))
                XCTAssertTrue(store.history[0].preservesReaderText)
                XCTAssertEqual(store.history[1].readerEngine, "未记录")
                XCTAssertEqual(dictionary.wordbook, old.words)
                XCTAssertNil(dictionary.storageError)
                XCTAssertEqual(dictionary.note(for: "note"), "She went home.\n她回家了。")
                XCTAssertEqual(dictionary.aiEntry(for: "ググった")?.headword, "ググる")
                XCTAssertEqual(SpeedLog.all(), old.speed)
                XCTAssertTrue(try store.credentials().1 == token)
            }
            let store = SettingsStore(defaults: defaults, directory: dir, keychain: keys)
            try store.change { $0.provider = .claude }
            try store.change { $0.provider = .custom; $0.reader.cardCompactScale = false }
            let history = try XCTUnwrap(store.recentResult)
            var pair = ReaderLanguagePair(history, settings: store.settings)
            pair.target = .japanese
            let work = ReaderRetranslation(previous: history, pair: pair, image: nil)
            guard case .system(let request) = try await work.run(store: store) else { return XCTFail("Unexpected transport") }
            let revised = work.completed(request, output: .init(text: "お茶", preparationSeconds: 0, translationSeconds: 1))
            _ = try store.commitRevision(revised, replacing: history)
            let reopened = SettingsStore(defaults: defaults, directory: dir, keychain: keys)
            let dictionary = DictionaryService(directory: dir, defaults: defaults)
            XCTAssertTrue(reopened.history.first?.hasReviewedSource == true)
            XCTAssertEqual(reopened.settings.reader.cardScale, 1)
            XCTAssertEqual(reopened.history.map(\.id), old.history.map(\.id))
            XCTAssertEqual(reopened.history.first?.translated, "お茶")
            XCTAssertTrue(reopened.history.allSatisfy { $0.engine?.isEmpty == false })
            XCTAssertTrue(try reopened.credentials().1 == token)
            let csv = try String(contentsOf: dictionary.export(anki: false, directory: dir), encoding: .utf8)
            let anki = try String(contentsOf: dictionary.export(anki: true, directory: dir), encoding: .utf8)
            XCTAssertTrue(csv.contains("Tea, \"\"please\"\".\nMore\ttea."))
            XCTAssertTrue(anki.contains("Tea, \"please\".<br>More tea."))
            XCTAssertEqual(anki.split(separator: "\t").count, 2)
            XCTAssertTrue(dictionary.clearNotes())
            await TranslationPipeline.clearCaches()
            XCTAssertEqual(DictionaryService(directory: dir, defaults: defaults).wordbook, old.words)
            XCTAssertTrue(try keys.read(provider: .custom) == token)
            let snapshot = Snapshot(settings: reopened.settings, history: reopened.history, words: dictionary.wordbook, speed: SpeedLog.all())
            let after = try JSONEncoder().encode(snapshot)
            XCTAssertFalse(String(decoding: after, as: UTF8.self).contains(token))
            // Synthetic records only. The separate 2.6.3 target decodes and rewrites this attachment.
            let proof = XCTAttachment(data: after, uniformTypeIdentifier: "public.json")
            proof.name = "rollback-300.json"
            proof.lifetime = .keepAlways
            add(proof)
        }
    }

    func testDamagedFilesSurviveEditsAndBackupRestore() async throws {
        try await isolated { dir, defaults, keys in
            let broken = Data("{".utf8)
            let paths = ["history.json","ai-notes.json","ai-entries.json","wordbook.json"].map { dir.appendingPathComponent($0) }
            let clean = DictionaryService(directory: dir, defaults: defaults)
            let values = await clean.lookup("tea")
            let entry = try XCTUnwrap(values.first)
            clean.toggleSaved(entry, sentence: "Tea")
            let backup = try Data(contentsOf: paths[3])
            for path in paths { try broken.write(to: path) }
            for name in [settingsKey, speedKey, "screenTranslate.diagnostics.v1", "screenTranslate.dictionary.history"] {
                defaults.set(broken, forKey: name)
            }
            let store = SettingsStore(defaults: defaults, directory: dir, keychain: keys)
            XCTAssertNotNil(store.storageWarning)
            XCTAssertThrowsError(try store.change { $0.historyLimit = 10 })
            XCTAssertThrowsError(try store.record(.init(original: "Tea", translated: "茶", sourceLanguages: "英语", target: "中文", engine: "系统翻译", elapsed: 0)))
            let bad = DictionaryService(directory: dir, defaults: defaults)
            bad.toggleSaved(entry, sentence: nil)
            bad.noteLookup(entry)
            bad.saveNote("She went home.\n她回家了。", for: "note")
            bad.saveAIEntry(reply, query: "ググった", entry: entry)
            XCTAssertThrowsError(try bad.export(anki: false, directory: dir))
            XCTAssertNotNil(bad.storageError)
            SpeedLog.add(.init(route: "快速", stages: [], total: 1))
            SpeedLog.diagnose(.init(route: .screenCard, module: .quick))
            for path in paths { XCTAssertEqual(try Data(contentsOf: path), broken) }
            for name in [settingsKey, speedKey, "screenTranslate.diagnostics.v1", "screenTranslate.dictionary.history"] {
                XCTAssertEqual(defaults.data(forKey: name), broken)
            }
            try backup.write(to: paths[3], options: .atomic)
            let restored = DictionaryService(directory: dir, defaults: defaults)
            XCTAssertEqual(restored.wordbook, clean.wordbook)
            XCTAssertNotNil(restored.storageError)
            XCTAssertTrue(restored.clearNotes())
            restored.clearHistory()
            XCTAssertNil(restored.storageError)
        }
    }

    func testReadOnlyDirectoryFailsWithoutOverwritingThenRecovers() async throws {
        try await isolated { dir, defaults, keys in
            let store = SettingsStore(defaults: defaults, directory: dir, keychain: keys)
            let dictionary = DictionaryService(directory: dir, defaults: defaults)
            let values = await dictionary.lookup("tea")
            let word = try XCTUnwrap(values.first)
            dictionary.toggleSaved(word, sentence: nil)
            var result = TranslationResult(original: "Tea", translated: "茶", sourceLanguages: "英语", target: "中文", engine: "系统翻译", elapsed: 0)
            try store.record(result)
            let file = dir.appendingPathComponent("history.json")
            let before = try Data(contentsOf: file)
            let manager = FileManager.default
            try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
            result.translated = "New"
            XCTAssertThrowsError(try store.record(result))
            XCTAssertEqual(try Data(contentsOf: file), before)
            dictionary.toggleSaved(word, sentence: nil)
            XCTAssertNotNil(dictionary.storageError)
            XCTAssertTrue(dictionary.isSaved(word))
            XCTAssertThrowsError(try dictionary.export(anki: true, directory: dir))
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try store.record(result)
            let data = try Data(contentsOf: dictionary.export(anki: true, directory: dir))
            XCTAssertFalse(data.isEmpty)
            XCTAssertEqual(store.recentResult?.translated, "New")
            let session = ReaderSession.begin(result, image: Data([1]), store: store)
            defer { session.close() }
            ReaderSession.releaseImages()
            XCTAssertNil(session.image)
            XCTAssertEqual(session.result, result)
        }
    }
}

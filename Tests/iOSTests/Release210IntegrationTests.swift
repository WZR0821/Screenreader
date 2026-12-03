import XCTest
@testable import ScreenTranslate

/// 2.1 on the phone: 最近查过 keeps each word's reading and meaning (and
/// fills them in for the words 2.0.0 kept), and what AI 查词 wrote is kept
/// so the word opens again without a new request.
@MainActor
final class Release210IntegrationTests: XCTestCase {
    private func makeService(_ prepare: (UserDefaults) -> Void = { _ in }) -> (UserDefaults, URL, () -> DictionaryService, () -> Void) {
        let suite = "ScreenTranslate.Release210.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        prepare(defaults)
        let open = { DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: directory, defaults: defaults) }
        return (defaults, directory, open, { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) })
    }

    func testTheWordsTwoPointZeroKeptGetTheirReadingAndMeaning() {
        let (defaults, _, open, cleanup) = makeService { $0.set(["食べる", "go", "qwzxkv"], forKey: "screenTranslate.dictionary.recents") }
        defer { cleanup() }
        let service = open()
        XCTAssertEqual(service.history.map(\.headword), ["食べる", "go"], "a word the dictionary no longer finds is dropped")
        XCTAssertEqual(service.history[0].reading, "たべる")
        XCTAssertFalse(service.history[0].meaning.isEmpty)
        XCTAssertFalse(service.history[1].meaning.isEmpty)
        XCTAssertNil(defaults.stringArray(forKey: "screenTranslate.dictionary.recents"), "the old list is moved over once")
        XCTAssertEqual(open().history.map(\.headword), ["食べる", "go"])
    }

    func testAWordLookedUpAgainMovesToTheTopOnce() async throws {
        let (_, _, open, cleanup) = makeService()
        defer { cleanup() }
        let service = open()
        let goFound = await service.lookup("go"), eatFound = await service.lookup("食べる")
        let go = try XCTUnwrap(goFound.first), eat = try XCTUnwrap(eatFound.first)
        service.noteLookup(go); service.noteLookup(eat); service.noteLookup(go)
        XCTAssertEqual(service.history.map(\.headword), ["go", "食べる"])
        service.removeHistory(eat.id)
        XCTAssertEqual(open().history.map(\.headword), ["go"])
        service.clearHistory()
        XCTAssertTrue(open().history.isEmpty)
    }

    func testWhatAILookupWroteIsKeptByTheWordAskedAndItsHeadword() throws {
        let (_, _, open, cleanup) = makeService()
        defer { cleanup() }
        let service = open()
        let reply = "WORD: ググる\nLANGUAGE: Japanese\nREADING: ぐぐる\nNOTE: ググった 是 ググる 的过去式\nSENSE: 五段动词 | 用谷歌搜索"
        guard case .entry(let entry)? = DictionaryAILookup.parse(reply, query: "ググった") else { return XCTFail("no entry") }
        service.saveAIEntry(reply, query: "ググった", entry: entry)
        service.noteLookup(entry)
        let reopened = open()
        XCTAssertEqual(reopened.aiEntry(for: " ググった ")?.headword, "ググる")
        XCTAssertEqual(reopened.aiEntry(for: "ググる")?.senses.first?.text, "用谷歌搜索")
        XCTAssertNil(reopened.aiEntry(for: "ググれ"))
        XCTAssertEqual(reopened.history.first?.viaAI, true)
        XCTAssertEqual(reopened.history.first?.reading, "ぐぐる")
        // The entry's own AI buttons keep their answers under the AI entry's id.
        let key = DictionaryService.noteKey(entry, kind: .forms, context: nil)
        XCTAssertTrue(key.hasPrefix("ai:ググる|forms"))
        reopened.saveNote("• ます形: ググります", for: key)
        // A newer answer for the same word replaces the older one.
        let newer = "WORD: ググる\nLANGUAGE: Japanese\nREADING: ぐぐる\nNOTE:\nSENSE: 五段动词 | 上网搜索"
        guard case .entry(let second)? = DictionaryAILookup.parse(newer, query: "ググる") else { return XCTFail("no entry") }
        reopened.saveAIEntry(newer, query: "ググる", entry: second)
        XCTAssertEqual(open().aiEntry(for: "ググった")?.senses.first?.text, nil, "the old record went with its headword")
        XCTAssertEqual(open().aiEntry(for: "ググる")?.senses.first?.text, "上网搜索")
        // 清除 AI 写的内容 removes both kinds.
        reopened.clearNotes()
        XCTAssertNil(open().aiEntry(for: "ググる"))
        XCTAssertNil(open().note(for: key))
    }
}

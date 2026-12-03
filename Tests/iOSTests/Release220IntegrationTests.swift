import XCTest
@testable import ScreenTranslate

/// 2.2 on the phone: a dictionary note too short to be an answer is neither
/// kept nor shown (2.1 could keep the "•" of a cut-off reply); 变形 and
/// Chinese search come from the bundled dictionaries; 速度记录 times one
/// shortcut run across its actions.
@MainActor
final class Release220IntegrationTests: XCTestCase {
    private func makeService(_ prepare: (URL) throws -> Void = { _ in }) rethrows -> (DictionaryService, () -> Void) {
        let suite = "ScreenTranslate.Release220.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try prepare(directory)
        let service = DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: directory, defaults: defaults)
        return (service, { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) })
    }

    func testAnUnusableNoteIsNeitherKeptNorShown() throws {
        let (service, cleanup) = try makeService { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(["en:1|forms|": "•", "en:1|explain|": "go 的核心意思是离开原处。"])
                .write(to: directory.appendingPathComponent("ai-notes.json"))
        }
        defer { cleanup() }
        XCTAssertNil(service.note(for: "en:1|forms|"), "the dot kept by 2.1 is asked again")
        XCTAssertNotNil(service.note(for: "en:1|explain|"))
        service.saveNote(".", for: "a")
        XCTAssertNil(service.note(for: "a"))
        service.saveNote("• went\n• gone", for: "b")
        XCTAssertEqual(service.note(for: "b"), "• went\n• gone")
    }

    func testFormsAndChineseSearchComeFromTheBundledDictionaries() async throws {
        let (service, cleanup) = try makeService()
        defer { cleanup() }
        let went = await service.lookup("went")
        let go = try XCTUnwrap(went.first)
        let goForms = await service.localForms(for: go)
        let forms = try XCTUnwrap(goForms)
        XCTAssertTrue(forms.contains { $0.form == "went" && $0.irregular })
        let eat = await service.lookup("食べる")
        let taberu = try XCTUnwrap(eat.first)
        let eatForms = await service.localForms(for: taberu)
        XCTAssertTrue(eatForms?.contains { $0.form == "食べて" } == true)
        let apple = await service.search("苹果")
        XCTAssertEqual(apple.english.first?.headword, "apple")
        XCTAssertTrue(apple.japanese.contains { $0.headword == "林檎" })
    }

    func testSpeedLogTimesOneShortcutRun() {
        let suite = "ScreenTranslate.SpeedLog.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        SpeedLog.defaults = defaults
        defer { SpeedLog.defaults = .standard; defaults.removePersistentDomain(forName: suite) }
        let start = Date()
        SpeedLog.beginRun(at: start)
        SpeedLog.mark("识字", seconds: 0.5, now: start.addingTimeInterval(0.5))
        let run = SpeedLog.currentRun(now: start.addingTimeInterval(1.2))
        XCTAssertEqual(run.start.timeIntervalSince(start), 0, accuracy: 0.001)
        XCTAssertEqual(run.marks["识字"], 0.5)
        XCTAssertEqual(run.lastStep.timeIntervalSince(start), 0.5, accuracy: 0.001)
        XCTAssertNil(SpeedLog.recentRun(now: start.addingTimeInterval(90)), "a run over a minute old is not continued")
        SpeedLog.add(SpeedRecord(route: "操作按钮 · 快速", stages: [("识字", 0.5)], total: 1.2))
        XCTAssertEqual(SpeedLog.all().first?.route, "操作按钮 · 快速")
        SpeedLog.clear()
        XCTAssertTrue(SpeedLog.all().isEmpty)
    }
}

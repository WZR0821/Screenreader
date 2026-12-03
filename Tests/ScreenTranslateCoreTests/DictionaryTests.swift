import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 2.0's offline dictionary: the bundled English words (ECDICT) and a small
/// sample of the Japanese one, which has the same format as the full file.
final class DictionaryTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    /// In the app's test bundle the files are resources; under `swift test` they are read from the repository.
    private static func file(_ name: String, _ path: String) -> URL {
        for bundle in [Bundle(for: DictionaryTests.self), Bundle.main] {
            if let url = bundle.url(forResource: name, withExtension: "sqlite") { return url }
        }
        return root.appendingPathComponent(path)
    }
    private static let store = DictionaryStore(
        english: file("en-zh", "ScreenTranslate/Resources/Dictionary/en-zh.sqlite"),
        japanese: file("ja-zh-sample", "Tests/Fixtures/dictionary/ja-zh-sample.sqlite"))

    func testBothDictionariesOpen() {
        XCTAssertEqual(Self.store.languages, [.english, .japanese])
        XCTAssertEqual(DictionaryStore(directory: nil).languages, [])
    }

    func testEnglishWordsAndTheirForms() throws {
        let apple = try XCTUnwrap(Self.store.lookup("Apple").first)
        XCTAssertEqual(apple.headword, "apple")
        XCTAssertEqual(apple.senses.first?.pos, "n.")
        XCTAssertTrue(apple.senses.first?.text.contains("苹果") == true)
        XCTAssertNotNil(apple.reading)
        for (form, base, kind) in [("went", "go", "过去式"), ("children", "child", "复数"), ("running", "run", "现在分词"),
                                   ("mice", "mouse", "复数")] {
            let entry = try XCTUnwrap(Self.store.lookup(form).first, form)
            XCTAssertEqual(entry.headword, base, form)
            XCTAssertEqual(entry.note, "\(form) 是 \(base) 的\(kind)")
        }
        // A form with meanings of its own keeps its own entry too.
        XCTAssertTrue(Self.store.lookup("left").contains { $0.headword == "left" })
        XCTAssertTrue(Self.store.lookup("xqzwv").isEmpty)
    }

    func testEnglishRulesCoverRegularFormsTheListMisses() {
        XCTAssertTrue(EnglishLemma.candidates("tried").contains { $0.0 == "try" })
        XCTAssertTrue(EnglishLemma.candidates("stopped").contains { $0.0 == "stop" })
        XCTAssertTrue(EnglishLemma.candidates("making").contains { $0.0 == "make" })
        XCTAssertTrue(EnglishLemma.candidates("boxes").contains { $0.0 == "box" })
    }

    func testJapaneseConjugationsGoBackToTheDictionaryForm() throws {
        for (word, base) in [("食べられなかった", "食べる"), ("食べた", "食べる"), ("書きたい", "書く"), ("書いて", "書く"),
                             ("行った", "行く"), ("来ない", "来る"), ("高すぎる", "高い"), ("高くない", "高い"),
                             ("会いました", "会う"), ("読んでいる", "読む"), ("見ません", "見る"), ("勉強しました", "勉強"),
                             ("静かに", "静か")] {
            let entry = try XCTUnwrap(Self.store.lookup(word).first, word)
            XCTAssertEqual(entry.headword, base, word)
            if word != base { XCTAssertNotNil(entry.note, word) }
        }
        let eat = try XCTUnwrap(Self.store.lookup("食べる").first)
        XCTAssertEqual(eat.reading, "たべる")
        XCTAssertEqual(eat.senses.first?.pos, "一段动词 · 他动词")
        XCTAssertEqual(eat.senses.first?.text, "吃；食用")
        XCTAssertEqual(eat.otherForms, ["喰べる"])
        XCTAssertTrue(eat.generatedGlosses)
        XCTAssertEqual(try XCTUnwrap(Self.store.lookup("ありがとう").first).headword, "ありがとう")
    }

    func testATapFindsTheLongestWord() throws {
        let text = "東京駅で友達に会いました。"
        let station = try XCTUnwrap(Self.store.lookup(in: text, at: 0))
        XCTAssertEqual(station.range, 0..<3)
        XCTAssertEqual(station.entries.first?.headword, "東京駅")
        let meet = try XCTUnwrap(Self.store.lookup(in: text, at: 7))
        XCTAssertEqual(meet.entries.first?.headword, "会う")
        XCTAssertEqual(meet.range, 7..<12)
        let english = "The children were running home."
        let word = try XCTUnwrap(Self.store.lookup(in: english, at: 6))
        XCTAssertEqual(word.range, 4..<12)
        XCTAssertEqual(word.entries.first?.headword, "child")
        XCTAssertNil(Self.store.lookup(in: english, at: 3), "a space")
    }

    func testSearchListsCommonWordsFirst() {
        let results = Self.store.search("dict")
        XCTAssertTrue(results.prefix(5).contains { $0.headword == "dictionary" })
        XCTAssertEqual(Self.store.search("学").first?.headword, "学校")
        XCTAssertTrue(Self.store.search("").isEmpty)
    }

    func testTextSplitsIntoTappableWords() {
        let tokens = DictionaryText.tokens("Don't go! 東京へ")
        XCTAssertEqual(tokens.filter(\.isWord).map(\.text), ["Don't", "go", "東", "京", "へ"])
        XCTAssertEqual(tokens.map(\.text).joined(), "Don't go! 東京へ")
    }

    func testAIRequestsKeepTheEntryAuthoritative() throws {
        let entry = try XCTUnwrap(Self.store.lookup("食べる").first)
        let instructions = DictionaryPrompts.instructions(.inContext, entry: entry, language: .simplifiedChinese)
        XCTAssertTrue(instructions.contains("never change the reading"))
        XCTAssertTrue(instructions.contains("Simplified Chinese"))
        let input = DictionaryPrompts.input(.inContext, entry: entry, context: "朝ごはんを食べた。")
        XCTAssertTrue(input.contains("Reading: たべる"))
        XCTAssertTrue(input.contains("Sentence: 朝ごはんを食べた。"))
        XCTAssertFalse(DictionaryPrompts.input(.examples, entry: entry, context: "x").contains("Sentence"))
    }
}

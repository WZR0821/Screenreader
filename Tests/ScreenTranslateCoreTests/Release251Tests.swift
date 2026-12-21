import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

final class Release251Tests: XCTestCase {
    func testDamagedSurrogate() {
        XCTAssertEqual(StreamingPreview.blocksText(#"{"text":"a\uD83D\u0020b\uD83D\uDE00"}"#), "a b😀")
        XCTAssertEqual(StreamingPreview.blocksText(#"{"text":"a\uD83D\uD83D\uDE00"}"#), "a😀")
    }

    func testNullError() throws {
        var stream = TranslationStreamAccumulator(style: .chatCompletions)
        XCTAssertTrue(try stream.consume(line: #"data: {"error":null,"choices":[{"delta":{"content":"OK"}}]}"#))
        XCTAssertThrowsError(try stream.consume(line: #"data: {"error":{"message":"stop"}}"#))
    }

    func testKatakana() {
        for item in ["Menu / メニュー", "Menu / 新メニュー"] {
            XCTAssertEqual(OCRScriptReview.replacement(original: "Menu / 1??", first: item, second: item), item)
        }
    }

    func testCurrency() {
        XCTAssertEqual(OCRCurrencyReview.replacement(original: "・100", first: "$100", second: "$100"), "$100")
    }

    func testEuropeanNumbers() throws {
        for (source, value) in [("12,50 €","12.50"), ("1.200 €","1,200"), ("1 200,35","1,200.35"), ("1\u{202F}200 €","1200")] {
            let layout = ProfessionalLayout(source)
            XCTAssertNoThrow(try layout.restoreBlocks(#"{"blocks":[{"id":1,"text":"\#(value)"}]}"#))
            XCTAssertThrowsError(try layout.restoreBlocks(#"{"blocks":[{"id":1,"text":"12001"}]}"#))
        }
    }

    func testBlankParagraph() throws {
        let p = LocalTranslationPlan("Hello\n\n   \n\nWorld")
        XCTAssertEqual(p.requests.map(\.text), ["Hello", "World"])
        XCTAssertEqual(try p.restored([0:"甲",2:"乙"]), "甲\n\n   \n\n乙")
    }

    func testTableBoundaries() {
        let row = ReadingBlock(id: 1, text: "\t100\t200\t", kind: .tableRow)
        XCTAssertEqual(NumberedLines([row]).restoreBlocks("[1] \t100\t200\t")?.first?.tableCells, ["","100","200",""])
    }

    func testDictionaryLanguage() {
        for lang in ["Simplified Chinese", "Traditional Chinese"] {
            guard case let .entry(e)? = DictionaryAILookup.parse("見出し: 苹果\nLANGUAGE: \(lang)\nSENSE: noun | apple", query:"x") else {return XCTFail()}
            XCTAssertEqual(e.language, .chinese)
            XCTAssertEqual(e.headword, "苹果")
            XCTAssertTrue(DictionaryAILookup.voiceLanguage(e).hasPrefix("zh-"))
        }
    }

    func testVerticalAndMismatchedTable() {
        var r = TranslationResult(original: "a\tb", translated: "a", sourceLanguages: "日语", target: "法语", engine: "test", elapsed: 0)
        r.blocks = [.init(id: 1, text: "a", kind: .tableRow, original: r.original, sourceBox: .init(x:0.1,y:0.1,width:0.1,height:0.7),sourceVertical:true)]
        XCTAssertFalse(TranslationReview.canReview(r,blockID:1))
        XCTAssertEqual(ImageTranslationLayout.items(in:r).first?.vertical,false)
    }

    func testPriority() {
        XCTAssertEqual(LanguageGuess.dominant("日本", origin:.keyboard, priority:[.korean,.japanese,.simplifiedChinese]),.japanese)
    }
}

import XCTest
#if canImport(ScreenTranslate)
@testable import ScreenTranslate
#else
@testable import ScreenTranslateCore
#endif

final class StepTwoTests: XCTestCase {
    func testLanguageAbbreviationsAndCardScale() throws {
        let languages: [TargetLanguage] = [.simplifiedChinese,.traditionalChinese,.english,.japanese,.korean,.french,.german,.spanish,.russian]
        XCTAssertEqual(languages.map(\.cardAbbreviation).joined(), "中繁英日韩法德西俄")
        XCTAssertEqual(Set(languages), Set(TargetLanguage.allCases))
        var reader = try JSONDecoder().decode(ReaderPreferences.self, from: Data("{}".utf8))
        reader.customFontSize = 18
        XCTAssertEqual(reader.cardScale, 0.88)
        for cap: Double? in [nil, 19, 16] {
            let expected = min(18, cap ?? 18) * 0.88
            let sizes = reader.cardPoints(dynamic: 1, cap: cap)
            XCTAssertEqual(sizes.translation, expected, accuracy: 0.001)
            XCTAssertEqual(sizes.original, expected * 0.82, accuracy: 0.001)
        }
        reader.cardCompactScale = false
        XCTAssertEqual(reader.cardPoints(dynamic: 1).translation, 18)
        XCTAssertEqual(reader.fontSize, 18)
        XCTAssertEqual(try JSONDecoder().decode(ReaderPreferences.self, from: JSONEncoder().encode(reader)), reader)
        reader.customFontSize = 12
        XCTAssertEqual(reader.cardPoints(dynamic: 0.8).translation, 12)
        XCTAssertEqual(reader.cardPoints(dynamic: 0.8).original, 11)
        XCTAssertEqual(reader.cardPoints(dynamic: 2).translation, 24)
    }

    func testOldEngineAndWarningSeparation() throws {
        var result = TranslationResult(original: "Tea", translated: "茶", sourceLanguages: "英语", target: "中文",
                                       engine: nil, elapsed: 0)
        XCTAssertEqual(try JSONDecoder().decode(TranslationResult.self, from: JSONEncoder().encode(result)).readerEngine, "未记录")
        result.engine = "系统翻译"
        XCTAssertEqual(result.readerEngine, "本机 · Apple 翻译")
        result.usedCache = true
        XCTAssertEqual(result.readerEngine, "缓存 · 本机 · Apple 翻译")
        result.engine = "DeepSeek · deepseek-chat"
        XCTAssertEqual(result.readerEngine, "缓存 · DeepSeek · deepseek-chat")
        result.warning = TranslationResult.lowConfidenceNote + "\n请核对金额。\n需要语言包。"
        XCTAssertEqual(result.cardNotices.more, TranslationResult.lowConfidenceNote)
        XCTAssertEqual(result.cardNotices.inline, "请核对金额。\n需要语言包。")
    }

    private func line(_ text: String, _ x: Double, _ y: Double, _ width: Double = 0.16) -> RecognizedLine {
        .init(text: text, x: x, y: y, width: width, height: 0.02, confidence: 1)
    }

    func testNumericMenuLabelsBesideAndAbovePrices() {
        for name in ["2ピース","3本セット","100%ビーフ","Lサイズ 2個"] {
            for price in [line("660円", 0.38, 0.8), line("660円", 0.05, 0.77)] {
                let blocks = OCRLayout.readingBlocks([line(name,0.05,0.8,0.25), price])
                XCTAssertEqual(blocks.map(\.text), [name, "660円"])
                XCTAssertNotEqual(blocks[1].place?.far, true)
            }
        }
        for name in ["2","2個","数量：2","8:00–22:00","2026/10/31","660円"] {
            let blocks = OCRLayout.readingBlocks([line(name,0.05,0.8), line("690円",0.05,0.77)])
            XCTAssertFalse(blocks.contains { $0.text.contains(name + "：690円") }, name)
        }
    }

    func testWrappedMenuTitleStaysInItsColumnAndSamePriceSurvives() {
        let items = [line("チキンクリームポットパイよく",0.04,0.8,0.42), line("ばりセット",0.04,0.774),
                     line("1,690円",0.04,0.74), line("3本セット",0.56,0.774), line("1,690円",0.56,0.74,0.12)]
        let blocks = OCRLayout.readingBlocks(items.reversed())
        XCTAssertEqual(blocks.map(\.text), ["チキンクリームポットパイよくばりセット","3本セット","1,690円","1,690円"])
        XCTAssertGreaterThan(blocks[0].sourceBox?.height ?? 0, 0.04)
        XCTAssertEqual(blocks[1].place?.line, blocks[3].place?.line); XCTAssertEqual(blocks[3].place?.above, 1)
        let repeated = OCRLayout.readingBlocks([line("お茶",0.04,0.8),line("300円",0.28,0.8),
                                                line("お茶",0.54,0.8),line("300円",0.79,0.8)])
        XCTAssertEqual(repeated.map(\.text), ["お茶","300円","お茶","300円"])
    }

    func testMultilinePriceContextKeepsItsPrefixAndColons() {
        let box = OCRTextBox(x: 0, y: 0, width: 0.4, height: 0.2)
        let block = ReadingBlock(id: 9, text: "译文 9：価格\n特別価格 1,350円\n通常料金 1,580円\n1,860円",
                                 kind: .field, sourceCellBoxes: [box, box])
        XCTAssertNil(block.fieldParts)
    }

    func testDualPriceAndStatusEvidence() {
        for prices in [[line("1,320円",0.60,0.09),line("1,020円",0.77,0.09)],
                       [line("1,320円 1,020円",0.60,0.09,0.33)]] {
            let items = [line("セット",0.04,0.22),line("カートを見る",0.18,0.09,0.26)] + prices
            let blocks = OCRLayout.readingBlocks(items)
            XCTAssertEqual(blocks.dropFirst(2).map(\.text).joined(separator: " "), "1,320円 1,020円")
            XCTAssertEqual(Set(blocks.dropFirst().map(\.place?.row)).count, 1)
        }
        let clock = line("14:25",0.06,0.96)
        let body = [line("8:00–22:00",0.32,0.95),line("数量 2",0.77,0.945),line("不可併用",0.10,0.82),
                    line("10% OFF",0.4,0.8),line("合計 2,900円",0.3,0.72)]
        XCTAssertEqual(OCRLayout.readableLines([clock] + body, aspectRatio: 2.1), [clock] + body)
        for signal in ["89", "5G (87)", "5G (87", "三の100・", "三つ", "= の 100", "100）", "5G 62"] {
            XCTAssertEqual(OCRLayout.readableLines([clock,line(signal,0.78,0.96,0.17)] + body, aspectRatio: 2.1), body)
        }
    }
}

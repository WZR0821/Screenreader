import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 1.5.0: the action button's page follows the screenshot's own layout, the
/// source can be read line by line beside the translation, and stopping a run
/// returns at once.
final class Release150Tests: XCTestCase {
    private func block(_ id: Int, _ text: String, x: Double, y: Double, width: Double, height: Double = 0.02,
                       lines: Int = 1, kind: ReadingBlock.Kind = .paragraph) -> ReadingBlock {
        ReadingBlock(id: id, text: text, kind: kind, sourceBox: .init(x: x, y: y, width: width, height: height),
                     sourceLineHeight: height / Double(lines), sourceLineCount: lines)
    }

    // MARK: Numbered lines (quick mode)

    func testRequestTagsEveryPieceAndKeepsContinuationLinesUntagged() {
        let lines = NumberedLines([
            ReadingBlock(id: 1, text: "為你推荐"),
            ReadingBlock(id: 2, text: "数量\n[2] 個"),
            ReadingBlock(id: 3, text: "12")
        ])
        XCTAssertEqual(lines.requestText(), "[1] 為你推荐\n[2] 数量\n［2] 個\n[3] 12")
    }

    func testRestorePairsEachTranslationWithItsSourcePiece() throws {
        let source = [block(1, "お疲れさまです！", x: 0.1, y: 0.8, width: 0.5), block(2, "12", x: 0.1, y: 0.7, width: 0.05)]
        let restored = try XCTUnwrap(NumberedLines(source).restoreBlocks("Here you go:\n[1] 辛苦了！\n[2] 12"))
        XCTAssertEqual(restored.map(\.text), ["辛苦了！", "12"])
        XCTAssertEqual(restored.map(\.original), ["お疲れさまです！", "12"])
        XCTAssertEqual(restored[0].sourceBox, source[0].sourceBox)
        XCTAssertEqual(restored[1].sourceLineHeight, source[1].sourceLineHeight)
    }

    func testRestoreAppendsUntaggedLinesAndIgnoresUnknownTags() throws {
        let source = [ReadingBlock(id: 1, text: "A\nB"), ReadingBlock(id: 2, text: "C")]
        let restored = try XCTUnwrap(NumberedLines(source).restoreBlocks("[1] 甲\n乙\n[7] 不存在\n多余\n[2] 丙"))
        XCTAssertEqual(restored.map(\.text), ["甲\n乙", "丙"])
    }

    func testAReplyWithoutTagsFallsBackToPlainText() {
        let source = (1...4).map { ReadingBlock(id: $0, text: "line \($0)") }
        XCTAssertNil(NumberedLines(source).restoreBlocks("第一行\n第二行"))
        // Fewer than seven in ten pieces answered: the pairing is a guess.
        XCTAssertNil(NumberedLines(source).restoreBlocks("[1] 一\n[2] 二"))
        XCTAssertNotNil(NumberedLines(source).restoreBlocks("[1] 一\n[2] 二\n[3] 三"))
        XCTAssertEqual(NumberedLines.plainText("[1] 一\n[2]\n[3] 三\n续"), "一\n三\n续")
    }

    func testAnEmptyPieceThatContinuesASentenceJoinsThePieceAbove() throws {
        let source = [
            block(1, "お疲れさまです！明日の打ち合", x: 0.18, y: 0.80, width: 0.55),
            block(2, "わせ、10時からで大丈夫ですか？", x: 0.18, y: 0.775, width: 0.56),
            block(3, "12", x: 0.15, y: 0.60, width: 0.04)
        ]
        let restored = try XCTUnwrap(NumberedLines(source).restoreBlocks("[1] 辛苦了！明天的会从10点开始可以吗？\n[2]\n[3] 12"))
        let folded = NumberedLines.folded(restored)
        XCTAssertEqual(folded.map(\.id), [1, 2])
        XCTAssertEqual(folded[0].original, "お疲れさまです！明日の打ち合\nわせ、10時からで大丈夫ですか？")
        XCTAssertEqual(folded[0].sourceLineCount, 2)
        XCTAssertEqual(try XCTUnwrap(folded[0].sourceBox).y, 0.775, accuracy: 0.0001)
        XCTAssertEqual(folded[1].text, "12")
    }

    func testAnEmptyPieceThatDoesNotContinueKeepsItsSourceText() throws {
        let source = [
            block(1, "今日は晴れです。", x: 0.1, y: 0.8, width: 0.5),
            block(2, "3.1万", x: 0.8, y: 0.6, width: 0.08),
            block(3, "ありがとう", x: 0.1, y: 0.5, width: 0.3)
        ]
        let folded = NumberedLines.folded(try XCTUnwrap(NumberedLines(source).restoreBlocks("[1] 今天天气晴。\n[2]\n[3] 谢谢")))
        XCTAssertEqual(folded.map(\.text), ["今天天气晴。", "3.1万", "谢谢"])
        XCTAssertEqual(folded.map(\.id), [1, 2, 3])
    }

    func testQuickScreenshotsAreSentAsNumberedLinesAndComeBackPaired() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        StubURLProtocol.registry.set { request in
            let root = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
            let messages = root["messages"] as! [[String: String]]
            XCTAssertTrue(messages[0]["content"]!.contains("NUMBERED LINE PROTOCOL"))
            XCTAssertFalse(messages[0]["content"]!.contains("PROFESSIONAL OUTPUT PROTOCOL"))
            XCTAssertEqual(messages[1]["content"], "[1] 山田 由美\n[2] お疲れさまです！\n[3] 12")
            let reply = ["choices": [["message": ["content": "[1] 山田 由美\n[2] 辛苦了！\n[3] 12"], "finish_reason": "stop"]]]
            return (200, try JSONSerialization.data(withJSONObject: reply))
        }
        var settings = AppSettings(); settings.provider = .custom; settings.mode = .quick; settings.source = .japanese
        settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
        let source = [block(1, "山田 由美", x: 0.4, y: 0.9, width: 0.2), block(2, "お疲れさまです！", x: 0.1, y: 0.8, width: 0.5),
                      block(3, "12", x: 0.1, y: 0.7, width: 0.04)]
        let output = try await APIClient(session: session).translate(source.map(\.text).joined(separator: "\n\n"), settings: settings,
            apiKey: "fixture-key", preserveBlocks: true, readingBlocks: source)
        XCTAssertEqual(output.blocks?.map(\.text), ["山田 由美", "辛苦了！", "12"])
        XCTAssertEqual(output.blocks?.map(\.original), ["山田 由美", "お疲れさまです！", "12"])
        XCTAssertEqual(output.text, "山田 由美\n\n辛苦了！\n\n12")
    }

    func testQuickReplyThatIgnoresTheTagsStillTranslates() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        StubURLProtocol.registry.set { _ in
            (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "山田由美\n辛苦了！"], "finish_reason": "stop"]]]))
        }
        var settings = AppSettings(); settings.provider = .custom; settings.mode = .quick; settings.source = .japanese
        settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
        let source = [block(1, "山田 由美", x: 0.4, y: 0.9, width: 0.2), block(2, "お疲れさまです！", x: 0.1, y: 0.8, width: 0.5)]
        let output = try await APIClient(session: session).translate("山田 由美\n\nお疲れさまです！", settings: settings,
            apiKey: "fixture-key", preserveBlocks: true, readingBlocks: source)
        XCTAssertNil(output.blocks)
        XCTAssertEqual(output.text, "山田由美\n辛苦了！")
    }

    // MARK: Screen layout

    // The screen layout tests moved to Release151Tests: 1.5.1 replaced the
    // positional layout with the compact one.

    // MARK: Line-by-line source

    func testTheSourceIsShownOnlyWhenItDiffersFromTheTranslation() {
        XCTAssertNil(OriginalPairing.original(of: ReadingBlock(id: 1, text: "1,203", original: "1,203")))
        XCTAssertNil(OriginalPairing.original(of: ReadingBlock(id: 1, text: "Kenji Tanaka", original: "Kenji  Tanaka")))
        XCTAssertEqual(OriginalPairing.original(of: ReadingBlock(id: 1, text: "谢谢", original: "ありがとう")), "ありがとう")
        XCTAssertNil(OriginalPairing.original(of: ReadingBlock(id: 1, text: "谢谢")))
    }

    func testTypedParagraphsPairWhenTheyLineUp() throws {
        let pairs = try XCTUnwrap(OriginalPairing.paragraphs(original: "Hello.\n\n12", translated: "你好。\n\n12"))
        XCTAssertEqual(pairs, [.init(original: "Hello.", translation: "你好。"), .init(original: nil, translation: "12")])
        XCTAssertNil(OriginalPairing.paragraphs(original: "One.\n\nTwo.", translated: "一。二。"))
    }

    private func pairedLines(_ result: TranslationResult) -> [OriginalPairing.Pair] {
        let layout = CardReadingLayout(result)
        return layout.rows.flatMap { $0.blocks }.flatMap { layout.lines(for: $0, paired: true) }
    }

    func testCardPairsSingleBreaksAndKeepsMergedParagraphsTogether() {
        var result = TranslationResult(original: "Tea\r\nCoffee\r\n10\n\nPlease\nwait.", translated: "茶\n咖啡\n10\n\n请稍候。",
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0)
        XCTAssertEqual(pairedLines(result), [
            .init(original: "Tea", translation: "茶"), .init(original: "Coffee", translation: "咖啡"),
            .init(original: nil, translation: "10"), .init(original: "Please\nwait.", translation: "请稍候。")
        ])
        result.translated = "茶和咖啡共 10 杯，请稍候。"
        XCTAssertEqual(pairedLines(result), [.init(original: result.original, translation: result.translated)])
        result.mode = .visual
        XCTAssertFalse(CardReadingLayout(result).canCompare)
        result.visualOCR = true
        XCTAssertEqual(pairedLines(result), [.init(original: result.original, translation: result.translated)])
    }

    func testCardUsesOCRBlocksBeforeCountingLinesAndPreservesTableCells() throws {
        let plan = LocalImageTranslationPlan([
            ReadingBlock(id: 1, text: "Please\nwait."),
            ReadingBlock(id: 2, text: "Tea\t\t10", kind: .tableRow),
            ReadingBlock(id: 3, text: "Coffee")
        ])
        let blocks = try plan.restored([0: "请稍候。", 1: "茶", 2: "10", 3: "咖啡\n（热）"])
        let result = TranslationResult(original: "Please wait. Tea 10 Coffee", translated: blocks.map(\.text).joined(separator: "\n\n"),
            sourceLanguages: "英语", target: "中文", engine: "系统翻译", elapsed: 0, blocks: blocks)
        XCTAssertEqual(pairedLines(result), [
            .init(original: "Please\nwait.", translation: "请稍候。"),
            .init(original: "Tea　　10", translation: "茶\t\t10"),
            .init(original: "Coffee", translation: "咖啡\n（热）")
        ])
    }

    // MARK: OCR reading order

    func testAPostHeaderStaysItsOwnLine() {
        let lines = [
            RecognizedLine(text: "さくら日和 @sakura_biyori・3小時", x: 0.154, y: 0.845, width: 0.55, height: 0.022, confidence: 1),
            RecognizedLine(text: "今日は久しぶりに鎌倉まで足を延ばしました。紅葉は", x: 0.154, y: 0.82, width: 0.8, height: 0.022, confidence: 1),
            RecognizedLine(text: "まだ少し早かったけど、気分がすっきりします。", x: 0.154, y: 0.795, width: 0.78, height: 0.022, confidence: 1)
        ]
        let blocks = OCRLayout.readingBlocks(lines)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0].text, "さくら日和 @sakura_biyori・3小時")
        XCTAssertTrue(blocks[1].text.hasPrefix("今日は"))
        XCTAssertTrue(OCRLayout.isPostHeader("Kenji Tanaka @kenji_dev • 8h"))
        XCTAssertFalse(OCRLayout.isPostHeader("Thanks @kenji_dev for the tip about shortcuts on the iPhone today."))
    }

    // MARK: Stopping

    private static func simulateVisionDelay() { Thread.sleep(forTimeInterval: 3) }

    func testStoppingReturnsBeforeTheWorkFinishes() async throws {
        let started = Date()
        let waiting = Task {
            try await PromptCancellation.value(of: Task.detached { () -> Int in
                Release150Tests.simulateVisionDelay() // Vision does not look at cancellation mid-pass.
                return 1
            })
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        waiting.cancel()
        do { _ = try await waiting.value; XCTFail("Expected cancellation") }
        catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
    }

    func testWorkThatFinishesIsReturned() async throws {
        let value = try await PromptCancellation.value(of: Task.detached { 42 })
        XCTAssertEqual(value, 42)
        let thrown = Task.detached { () throws -> Int in throw TranslationError.noText }
        do { _ = try await PromptCancellation.value(of: thrown); XCTFail("Expected the work's error") }
        catch let error as TranslationError { XCTAssertEqual(error, .noText) }
    }
}

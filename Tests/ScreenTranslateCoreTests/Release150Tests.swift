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

    func testPiecesSideBySideShareARowAtTheirPositions() throws {
        let blocks = [
            block(1, "今日は久しぶりに鎌倉まで足を延ばしました。紅葉はまだ少し早かったけど。", x: 0.15, y: 0.76, width: 0.8, height: 0.069, lines: 3),
            block(2, "12", x: 0.15, y: 0.728, width: 0.046, height: 0.015),
            block(3, "48", x: 0.354, y: 0.728, width: 0.05, height: 0.015),
            block(4, "1,203", x: 0.563, y: 0.726, width: 0.087, height: 0.017),
            block(5, "3.1万", x: 0.813, y: 0.726, width: 0.079, height: 0.017)
        ]
        let layout = try XCTUnwrap(ScreenLayout.make(blocks))
        XCTAssertEqual(layout.rows.map { $0.items.map(\.block.id) }, [[1], [2, 3, 4, 5]])
        let counts = layout.rows[1]
        XCTAssertEqual(counts.gaps.count, 5)
        XCTAssertTrue(counts.isFixedIndent(0), "The row starts at the same indent as the post")
        XCTAssertFalse(counts.isFixedIndent(2))
        XCTAssertTrue(Set(counts.items.map(\.scale)).count == 1, "A row of counts is one size")
        XCTAssertLessThan(counts.items[0].scale, 1, "Counts are smaller than the post")
        XCTAssertEqual(layout.rows[0].items[0].scale, 1)
        XCTAssertLessThanOrEqual(counts.spaceBefore, 0.35, "The counts sit right under the post")
    }

    func testCentredTitlesAndRightAlignedReplies() throws {
        let blocks = [
            block(1, "山田 由美", x: 0.408, y: 0.90, width: 0.183, height: 0.021),
            block(2, "お疲れさまです！明日の打ち合わせ、10時からで大丈夫ですか？", x: 0.183, y: 0.753, width: 0.558, height: 0.073, lines: 3),
            block(3, "ありがとうございます。会議室は3階の第2会議室を予約しました。", x: 0.183, y: 0.544, width: 0.567, height: 0.077, lines: 3),
            block(4, "了解です！", x: 0.616, y: 0.484, width: 0.184, height: 0.022),
            block(5, "已读", x: 0.779, y: 0.448, width: 0.062, height: 0.015)
        ]
        let layout = try XCTUnwrap(ScreenLayout.make(blocks))
        XCTAssertEqual(layout.rows[0].items[0].align, .center)
        XCTAssertFalse(layout.rows[0].isFixedIndent(0), "A centred title shares the space on both sides")
        XCTAssertEqual(layout.rows[1].items[0].align, .leading)
        XCTAssertTrue(layout.rows[1].isFixedIndent(0))
        let reply = layout.rows[3]
        XCTAssertFalse(reply.isFixedIndent(0), "A reply on the right has a wide, flexible left space")
        XCTAssertGreaterThan(reply.gaps[0], 0.6)
        XCTAssertTrue(layout.rows[4].isFixedIndent(1), "已读 is pinned to the right edge")
        XCTAssertGreaterThan(layout.rows[2].spaceBefore, layout.rows[4].spaceBefore - 0.0001)
    }

    func testALeftAlignedLineIsNotCentredByAccident() throws {
        // A header that happens to end near the mirror of its indent, with
        // body text at the same indent below it.
        let blocks = [
            block(0, "为你推荐", x: 0.03, y: 0.80, width: 0.15, height: 0.021),
            block(1, "東京グルメ速報 @tokyo_gourmet・5小时", x: 0.154, y: 0.70, width: 0.73, height: 0.023),
            block(2, "【新店情報】渋谷駅から徒歩3分の場所に、行列のできるラーメン店が2号店をオープン。", x: 0.154, y: 0.62, width: 0.81, height: 0.07, lines: 3),
            block(3, "iPhoneのショートカットでスクリーンショットを翻訳できるのが便利すぎる。", x: 0.154, y: 0.50, width: 0.80, height: 0.07, lines: 3)
        ]
        let layout = try XCTUnwrap(ScreenLayout.make(blocks))
        let header = layout.rows[1]
        XCTAssertEqual(header.items[0].block.id, 1)
        XCTAssertLessThan(abs(header.gaps[0] - header.gaps[1]), 0.06, "On both sides about the same space")
        XCTAssertEqual(header.items[0].align, .leading)
        XCTAssertTrue(header.isFixedIndent(0))
    }

    func testTablesStayTogetherAndVerticalTextHasNoLayout() throws {
        let table = [
            block(1, "Menu", x: 0.1, y: 0.9, width: 0.3, height: 0.03),
            block(2, "Item\tPrice", x: 0.1, y: 0.8, width: 0.8, kind: .tableHeader),
            block(3, "Coffee\t450", x: 0.1, y: 0.75, width: 0.8, kind: .tableRow),
            block(4, "Tea\t400", x: 0.1, y: 0.70, width: 0.8, kind: .tableRow)
        ]
        let layout = try XCTUnwrap(ScreenLayout.make(table))
        XCTAssertEqual(layout.rows.count, 2)
        XCTAssertTrue(layout.rows[1].isTable)
        XCTAssertEqual(layout.rows[1].items.count, 3)
        XCTAssertEqual(layout.rows[0].items[0].scale, 1.35, "A larger title stays larger, up to 1.35")

        var vertical = table; vertical[0].sourceVertical = true
        XCTAssertNil(ScreenLayout.make(vertical))
        XCTAssertNil(ScreenLayout.make([ReadingBlock(id: 1, text: "typed"), ReadingBlock(id: 2, text: "text")]))
    }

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

    func testStoppingReturnsBeforeTheWorkFinishes() async throws {
        let started = Date()
        let waiting = Task {
            try await PromptCancellation.value(of: Task.detached { () -> Int in
                Thread.sleep(forTimeInterval: 3) // Vision does not look at cancellation mid-pass.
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

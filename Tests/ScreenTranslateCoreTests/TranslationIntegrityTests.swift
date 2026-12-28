import XCTest
#if canImport(ScreenTranslate)
@testable import ScreenTranslate
#else
@testable import ScreenTranslateCore
#endif

/// All provider responses use the project's URLProtocol stub. No live credentials.
final class TranslationIntegrityTests: XCTestCase {
    private func concise(_ pieces: [ReadingBlock], replies: [String]) async throws -> (TranslationOutput, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let calls = RequestCounter()
        StubURLProtocol.registry.set { _ in
            calls.increment()
            let reply = replies[min(calls.value, replies.count) - 1]
            let chat = ["choices": [["message": ["content": reply], "finish_reason": "stop"]]]
            return (200, try JSONSerialization.data(withJSONObject: chat))
        }
        var settings = AppSettings()
        settings.provider = .custom
        settings.configuration.baseURL = "https://mock.test/v1"
        settings.configuration.model = "fixture"
        settings.source = .english
        settings.target = .simplifiedChinese
        settings.aiLayout = .concise
        let text = pieces.map(\.text).joined(separator: "\n\n")
        let request = settings.forAI(text: text, blocks: pieces)
        XCTAssertEqual(request.mode, .quick)
        let output = try await APIClient(session: session).translate(text, settings: request, apiKey: "stub",
            fromImageText: true, preserveBlocks: true, readingBlocks: pieces)
        return (output, calls.value)
    }

    private let pieces = ["Admission", "No refunds", "Open daily"].enumerated().map { i, text in
        ReadingBlock(id: i + 1, text: text, sourceBox: .init(x: 0.1, y: 0.8 - 0.1 * Double(i), width: 0.6, height: 0.06))
    }

    func testOmittedTagCannotDropCondition() async throws {
        let (out, calls) = try await concise(pieces, replies: ["[1] 入场\n[3] 每日开放", "[1] 不可退款"])
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(out.blocks?.map(\.text), ["入场", "不可退款", "每日开放"])
        XCTAssertEqual(out.blocks?.map(\.sourceBox), pieces.map(\.sourceBox))
    }

    func testProseBeforeFirstMarkerPreservesTheWholeResult() async throws {
        let full = String(repeating: "完整译文。 ", count: 100)
        let (out, calls) = try await concise(pieces, replies: [full + "[1] 入场\n[2] 不可退款\n[3] 每日开放"])
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(out.blocks?.map(\.text), [full + "入场", "不可退款", "每日开放"])
        XCTAssertNil(out.warning)
        let partial = try XCTUnwrap(NumberedLines(pieces).restoreBlocks("附注 [1] 说明\n[3] 每日开放", allowGaps: true))
        XCTAssertEqual(NumberedLines.unanswered(partial), [0, 1])
    }

    func testAmbiguousRepliesKeepAllSourcePositions() async throws {
        for response in ["[2] 甲\n[1] 乙\n[3] 丙", "[1] 甲\n[1] 乙\n[3] 丙", "[0] 甲\n[3] 乙", "甲\n丙"] {
            let (output, requests) = try await concise(pieces, replies: [response])
            XCTAssertEqual(requests, 1)
            XCTAssertEqual(output.blocks?.map(\.text), pieces.map(\.text), response)
            XCTAssertTrue(output.blocks?.allSatisfy { $0.untranslated == true && $0.missingLine == true } == true)
            XCTAssertNotNil(output.warning)
        }
    }

    func testContinuousUntaggedProseKeepsTranslationWithoutInventedGeometry() async throws {
        let (out, count) = try await concise(pieces, replies: ["每天开放，入场后不可退款。"])
        XCTAssertEqual(count, 1)
        XCTAssertNil(out.blocks)
        XCTAssertEqual(out.text, "每天开放，入场后不可退款。")
        XCTAssertTrue(out.warning?.contains("无法逐行对照") == true)
        let (changed, _) = try await concise([ReadingBlock(id: 1, text: "Room 201")], replies: ["房间202"])
        XCTAssertTrue(changed.warning?.contains("数字") == true)
    }

    func testLargeGapAndDamagedNumericTable() async throws {
        let (output, count) = try await concise(pieces, replies: ["[2] 不可退款"])
        XCTAssertEqual(count, 1)
        XCTAssertEqual(output.blocks?.map(\.text), ["Admission", "不可退款", "Open daily"])
        XCTAssertEqual(output.blocks?.map(\.missingLine), [true, nil, true])
        let source = [ReadingBlock(id: 1, text: "10\t\t30", kind: .tableRow), pieces[1]]
        for first in ["[1] 10\t20\t30\n[2] 不可退款", "10 30\n不可退款"] {
            let (out, _) = try await concise(source, replies: [first, "[1] 10 30"])
            XCTAssertEqual(out.blocks?.first?.tableCells, ["10", "", "30"])
            XCTAssertEqual(out.blocks?.first?.untranslated, true)
            XCTAssertEqual(out.blocks?.last?.text, "不可退款")
        }
    }

    func testEmptyRetryMustRemainUntranslatedAndUncached() async throws {
        let (out, calls) = try await concise(pieces, replies: ["[1] 入场\n[2]\n[3] 每日开放", "[1]"])
        let rows = try XCTUnwrap(out.blocks)
        guard rows.count == 3 else { return XCTFail("Expected three source positions") }
        XCTAssertEqual(calls, 2)
        let cache = TranslationCache()
        await cache.insert(out, for: "test")
        let hit = await cache.value(for: "test") != nil
        let result = TranslationResult(original: pieces.map(\.text).joined(separator: "\n\n"), translated: out.text,
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0, warning: out.warning, blocks: rows)
        XCTAssertTrue(result.incomplete && !hit && rows[1].untranslated == true && out.warning != nil && out.warning?.contains("文件名") != true,
                      "Failed repair must not be a complete cached entry or a filename error")
    }

    func testSuccessfulRepairStillWorks() async throws {
        let (out, calls) = try await concise(pieces, replies: ["[1] 入场\n[2]\n[3] 每日开放", "[1] 不可退款"])
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(out.blocks?.map(\.text), ["入场", "不可退款", "每日开放"])
        XCTAssertFalse(out.blocks?.contains { $0.untranslated == true } ?? true)
        XCTAssertNil(out.warning)
    }

    func testConciseNumberMismatchReachesUser() async throws {
        let (out, _) = try await concise([ReadingBlock(id: 1, text: "Room 201")], replies: ["[1] 房间202"])
        let row = try XCTUnwrap(out.blocks?.first)
        let mismatch = ProfessionalLayout.hasNumberMismatch(row)
        XCTAssertTrue(mismatch)
        XCTAssertTrue(row.checkNumbers == true && out.warning != nil, "Concise AI lost the warning")
    }

    @MainActor func testFirstSystemImageResponseChecksPrices() async throws {
        let block = ReadingBlock(id: 1, text: "Lunch $20")
        let work = LocalWork(block.text, blocks: [block])
        let answer = try await work.run(batch: { rows, accept in
            for row in rows { accept(row.index, "午餐 $30") }
        }, single: { _ in "午餐 $30" })
        let row = try XCTUnwrap(answer.output.blocks?.first)
        let mismatch = ProfessionalLayout.hasNumberMismatch(row)
        XCTAssertTrue(mismatch)
        XCTAssertTrue(row.checkNumbers == true && answer.warning != nil, "First system image translation lost the warning")
    }

    func testConciseCollapsedTableMustRemainReviewable() async throws {
        let src = [ReadingBlock(id: 1, text: "Tea\t2\t$20", kind: .tableRow), ReadingBlock(id: 2, text: "Total: $40")]
        let (out, _) = try await concise(src, replies: ["[1] 茶 2 $20\n[2] 合计 $40", "[1] 茶\t2\t$20"])
        let value = TranslationResult(original: src.map(\.text).joined(separator: "\n"), translated: out.text,
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0, warning: out.warning, mode: .quick, blocks: out.blocks)
        let cells = out.blocks?.first?.tableCells?.count ?? 0
        let otherRowOK = TranslationReview.canReview(value, blockID: 2)
        XCTAssertTrue(cells == 3 && otherRowOK, "A collapsed table row disables review even for the valid paragraph")
    }

    func testWrongDiscountDirectionIsDetected() throws {
        let src = ReadingBlock(id: 1, text: "20% off")
        let layout = ProfessionalLayout(src.text, readingBlocks: [src])
        for (candidate, wrong) in [("8折", false), ("2折", true), ("7折", true)] {
            let json = try JSONEncoder().encode(ProfessionalLayout.Document(blocks: [.init(id: 1, text: candidate)]))
            let row = try XCTUnwrap(layout.restoreBlocks(String(decoding: json, as: UTF8.self), strictNumbers: false).first)
            XCTAssertEqual(row.checkNumbers == true, wrong, candidate)
        }
    }

    func testPercentageSignIsNotDiscarded() {
        let matched = ProfessionalLayout.equivalentNumbersMatch(source: "Change: -20%", translated: "变化：+20%")
        XCTAssertFalse(matched)
        XCTAssertTrue(ProfessionalLayout.equivalentNumbersMatch(source: "Change: -20%", translated: "变化：−20%"))
    }

    func testMessagesStopReasonAgreesWithStreaming() throws {
        var s = TranslationStreamAccumulator(style: .anthropicMessages)
        _ = try s.consume(line: #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"只译到这里"}}"#)
        _ = try s.consume(line: #"data: {"type":"message_delta","delta":{"stop_reason":"pause_turn"}}"#)
        let stream = try? s.finish()
        let json = #"{"content":[{"type":"text","text":"只译到这里"}],"stop_reason":"pause_turn"}"#
        let plain = try? APIClient.parseTranslation(Data(json.utf8), style: .anthropicMessages)
        XCTAssertTrue(stream == nil && plain == nil, "Partial turn passed as a complete translation")
    }
}

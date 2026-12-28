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
        // Each piece stays by itself; only the empty one is asked for again.
        XCTAssertEqual(NumberedLines.unanswered(restored), [1])
        let completed = NumberedLines.completed(restored)
        XCTAssertEqual(completed.map(\.id), [1, 2, 3])
        XCTAssertEqual(completed.map(\.text), ["辛苦了！明天的会从10点开始可以吗？", source[1].text, "12"])
        XCTAssertEqual(completed[0].sourceBox, source[0].sourceBox)
    }

    func testAnEmptyPieceThatDoesNotContinueKeepsItsSourceText() throws {
        let source = [
            block(1, "今日は晴れです。", x: 0.1, y: 0.8, width: 0.5),
            block(2, "3.1万", x: 0.8, y: 0.6, width: 0.08),
            block(3, "ありがとう", x: 0.1, y: 0.5, width: 0.3)
        ]
        let completed = NumberedLines.completed(try XCTUnwrap(NumberedLines(source).restoreBlocks("[1] 今天天气晴。\n[2]\n[3] 谢谢")))
        XCTAssertEqual(completed.map(\.text), ["今天天气晴。", "3.1万", "谢谢"])
        XCTAssertEqual(completed.map(\.id), [1, 2, 3])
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

    /// 3.0.0 (54): a piece the reply left empty is asked for by itself, once.
    func testAnEmptyPieceIsAskedForOnceMore() async throws {
        for answered in [true, false] {
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubURLProtocol.self]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
            let requests = Requests()
            StubURLProtocol.registry.set { request in
                let root = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
                let content = (root["messages"] as! [[String: String]])[1]["content"]!
                requests.add(content)
                let reply = requests.all.count == 1 ? "[1] 请在明天之前\n[2]\n[3] 12\n[4] 谢谢" : answered ? "[1] 回复我。" : "[1]"
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": reply], "finish_reason": "stop"]]]))
            }
            var settings = AppSettings(); settings.provider = .custom; settings.mode = .quick; settings.source = .japanese
            settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
            let source = [block(1, "明日までに", x: 0.1, y: 0.9, width: 0.4), block(2, "ご返信ください。", x: 0.1, y: 0.87, width: 0.5),
                          block(3, "12", x: 0.1, y: 0.7, width: 0.04), block(4, "ありがとう", x: 0.1, y: 0.6, width: 0.3)]
            let output = try await APIClient(session: session).translate(source.map(\.text).joined(separator: "\n\n"), settings: settings,
                apiKey: "fixture-key", preserveBlocks: true, readingBlocks: source)
            XCTAssertEqual(output.blocks?.map(\.text), ["请在明天之前", answered ? "回复我。" : "ご返信ください。", "12", "谢谢"])
            XCTAssertEqual(output.blocks?.map(\.original), source.map(\.text))
            XCTAssertEqual(requests.all.count, 2)
            XCTAssertEqual(requests.all.last, "[1] ご返信ください。")
        }
    }

    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        var all: [String] { lock.lock(); defer { lock.unlock() }; return kept }
        func add(_ value: String) { lock.lock(); kept.append(value); lock.unlock() }
    }

    // The two responses seen on real screenshots kept the extension but
    // translated the stem. The translator must see the actions in context
    // without being able to change the filename itself.
    private static func translateMenu(_ input: String) -> String {
        input.replacingOccurrences(of: "return message.msg", with: "退货消息.msg")
            .replacingOccurrences(of: "await confirmation.eml", with: "等待确认.eml")
            .replacingOccurrences(of: #"return shipping(?!\.)"#, with: "退货运费", options: .regularExpression)
            .replacingOccurrences(of: "return policy", with: "退货政策")
            .replacingOccurrences(of: "return ", with: "退回 ")
            .replacingOccurrences(of: "import ", with: "导入 ")
            .replacingOccurrences(of: "await ", with: "等待 ")
    }

    func testImageProtocolsKeepFilenamesAndTranslateEveryAction() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let inputs = ["return policy", "return shipping", "return message.msg",
                      "import video.mp4", "return shipping.pdf", "await confirmation.eml"]
        let expected = ["退货政策", "退货运费", "退回 message.msg", "导入 video.mp4", "退回 shipping.pdf", "等待 confirmation.eml"]
        let source = inputs.enumerated().map { block($0 + 7, $1, x: 0.1, y: 0.9 - Double($0) * 0.1, width: 0.7) }
        let requests = Requests()
        StubURLProtocol.registry.set { request in
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
            let messages = try XCTUnwrap(root["messages"] as? [[String: String]])
            let content = try XCTUnwrap(messages.last?["content"])
            requests.add(content)
            let response = Self.translateMenu(content)
            return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": response], "finish_reason": "stop"]]]))
        }
        for mode in [TranslationMode.quick, .professional] {
            var settings = AppSettings()
            settings.provider = .custom; settings.mode = mode; settings.source = .english; settings.target = .simplifiedChinese
            settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
            let output = try await APIClient(session: session).translate(inputs.joined(separator: "\n\n"), settings: settings,
                apiKey: "fixture", fromImageText: true, preserveBlocks: true, readingBlocks: source)
            let blocks = try XCTUnwrap(output.blocks)
            XCTAssertEqual(blocks.map(\.text), expected)
            XCTAssertEqual(blocks.map(\.original), inputs)
            XCTAssertEqual(blocks.map(\.sourceBox), source.map(\.sourceBox))
            XCTAssertTrue(blocks.allSatisfy { $0.checkNumbers != true })
            XCTAssertEqual(output.text, expected.joined(separator: "\n\n"))
        }
        XCTAssertEqual(requests.all.count, 2)
        for request in requests.all {
            XCTAssertTrue(request.contains("await ") && request.contains("return ") && request.contains("import "))
            for name in ["message.msg", "video.mp4", "shipping.pdf", "confirmation.eml"] {
                XCTAssertFalse(request.contains(name), name)
            }
        }
    }

    @MainActor
    func testLocalImageKeepsFilenamesWithOutOfOrderRepliesAndRetry() async throws {
        let rows = ["return message.msg", "await confirmation.eml", "return message.msg"]
        let originals = rows.enumerated().map { ReadingBlock(id: $0 + 1, text: $1) }
        let plan = LocalWork(rows.joined(separator: "\n"), blocks: originals)
        XCTAssertEqual(plan.requests.map(\.text), Array(rows.prefix(2)))
        let result = try await plan.run(batch: { batch, accept in
            XCTAssertEqual(batch.count, 2)
            let last = try XCTUnwrap(batch.last)
            accept(last.index, Self.translateMenu(last.text))
        }, single: { request in
            XCTAssertEqual(request.index, 0)
            return Self.translateMenu(request.text)
        })
        let blocks = try XCTUnwrap(result.output.blocks)
        XCTAssertEqual(blocks.map(\.text), ["退回 message.msg", "等待 confirmation.eml", "退回 message.msg"])
        XCTAssertEqual(blocks.map(\.original), rows)
        XCTAssertEqual(result.retries, 1)
        XCTAssertEqual(result.failures, 0)
    }

    func testFilenameSpellingPunctuationAndPreviewBoundaries() throws {
        let row = "Open “Notes 1.EML”, Archive-2.tar.gz; import contacts.csv(US)"
        let files = ScreenFilenames(rows: [(1, row)])
        XCTAssertEqual(files.input(row, id: 1), "Open “⟦F1⟧”, ⟦F2⟧; import ⟦F3⟧(US)")
        XCTAssertEqual(files.restored("打开“⟦F1⟧”、⟦F2⟧；导入 ⟦F3⟧（美国）", id: 1),
                       "打开“Notes 1.EML”、Archive-2.tar.gz；导入 contacts.csv（美国）")
        for fragment in ["⟦", "⟦F", "⟦F2"] {
            XCTAssertEqual(files.expanded("打开 ⟦F1⟧ 和 " + fragment), "打开 Notes 1.EML 和 ")
        }
        XCTAssertEqual(files.unpaired("打开 ⟦F1⟧、⟦F2⟧；导入 ⟦F3⟧"), "打开 Notes 1.EML、Archive-2.tar.gz；导入 contacts.csv")
        XCTAssertNil(files.unpaired("打开 ⟦F2⟧、⟦F1⟧；导入 ⟦F3⟧"))
        for ordinary in ["return x.value;", "await response.json()", "user@word.ai", "https://example.com/notes.pdf",
                         "www.example.ai", "See $ ls -la", "Total 15.20", "import Foundation"] {
            XCTAssertTrue(ScreenFilenames(rows: [(1, ordinary)]).isEmpty, ordinary)
        }
        let collision = ScreenFilenames(rows: [(3, "⟦F1⟧ Open new.eml")])
        XCTAssertEqual(collision.restored(collision.input("", id: 3), id: 3), "⟦F1⟧ Open new.eml")
    }

    func testFilenameSlotsStayInTheirCellsAndNeverHideAnAmountError() throws {
        let row = "import a-7.csv\treturn b.msg\t$20"
        let source = [ReadingBlock(id: 42, text: row, kind: .tableRow), ReadingBlock(id: 43, text: "return policy")]
        let layout = ProfessionalLayout(row, readingBlocks: source)
        let files = layout.filenames
        XCTAssertEqual(files.input(row, id: 1), "import ⟦F1⟧\treturn ⟦F2⟧\t$20")
        for reply in ["导入 ⟦F2⟧\t退回 ⟦F1⟧\t$20", "导入 ⟦F1⟧⟦F1⟧\t退回 ⟦F2⟧\t$20",
                      "导入 ⟦F1⟧\t退回\t$20", "导入 ⟦F1⟧\t⟦F2⟧\t$20"] {
            XCTAssertNil(files.restored(reply, id: 1), reply)
        }
        XCTAssertNil(files.restored("导入 ⟦F1⟧", id: 2))
        func document(_ first: String) throws -> String {
            let rows = [ProfessionalLayout.Block(id: 2, text: "退货政策"), .init(id: 1, text: first)]
            return String(decoding: try JSONEncoder().encode(ProfessionalLayout.Document(blocks: rows)), as: UTF8.self)
        }
        let loss = try document("导入 ⟦F1⟧\t退回\t$20")
        XCTAssertThrowsError(try layout.restoreBlocks(loss, filenames: files))
        let safe = try layout.restoreBlocks(loss, strictNumbers: false, filenames: files)
        XCTAssertEqual(safe.map(\.text), [row, "退货政策"])
        XCTAssertTrue(safe[0].untranslated == true)
        XCTAssertNil(safe[1].untranslated)
        XCTAssertThrowsError(try layout.restoreBlocks(document("导入 ⟦F1⟧\t$20"), strictNumbers: false, filenames: files))
        XCTAssertThrowsError(try layout.restoreBlocks(document("导入 ⟦F1⟧\t\t$20"), strictNumbers: false, filenames: files))
        let changed = try document("导入 ⟦F1⟧\t退回 ⟦F2⟧\t$30")
        XCTAssertThrowsError(try layout.restoreBlocks(changed, filenames: files))
        let restored = try layout.restoreBlocks(changed, strictNumbers: false, filenames: files)
        XCTAssertEqual(restored[0].text, "导入 a-7.csv\t退回 b.msg\t$30")
        XCTAssertTrue(restored[0].checkNumbers == true)
    }

    @MainActor
    func testRetryWholeMissingFilenameRowThenOnlyFailedCellsInBothLayouts() async throws {
        let row = "import a-7.csv\treturn b.msg\t$20"
        let source = [ReadingBlock(id: 42, text: row, kind: .tableRow), ReadingBlock(id: 43, text: "return policy")]
        let layout = ProfessionalLayout(row, readingBlocks: source)
        let malformed = "导入 ⟦F1⟧\t退回\t$20"
        let doc = ProfessionalLayout.Document(blocks: [.init(id: 2, text: "退货政策"), .init(id: 1, text: malformed)])
        let professional = try layout.restoreBlocks(String(decoding: JSONEncoder().encode(doc), as: UTF8.self),
                                                    strictNumbers: false, filenames: layout.filenames)
        let quick = try XCTUnwrap(NumberedLines(source).restoreBlocks("[1] \(malformed)\n[2] 退货政策", filenames: layout.filenames))
        for previous in [professional, NumberedLines.completed(quick)] {
            XCTAssertEqual(previous[0].untranslated, true)
            XCTAssertNil(previous[0].untranslatedCells)
            let work = LocalWork(row, blocks: zip(previous, source).map { ReadingBlock(id: $0.id, text: $1.text, kind: $1.kind) })
            var batches = [[String]](), singles = [String]()
            let partial = try await work.run(previous: previous, batch: { rows, accept in
                batches.append(rows.map(\.text))
                for r in rows where r.index == 0 { accept(r.index, "导入 ⟦F1⟧") }
            }, single: { r in singles.append(r.text); return "退回" })
            XCTAssertEqual(batches, [["import ⟦F1⟧", "return ⟦F2⟧"]])
            XCTAssertEqual(singles, ["return ⟦F2⟧"])
            XCTAssertEqual(partial.failures, 1)
            XCTAssertEqual(partial.output.blocks?[0].untranslatedCells, [1])
            XCTAssertEqual(partial.output.text, "导入 a-7.csv\t〔未译〕return b.msg\t$20\n\n退货政策")
            XCTAssertNotNil(partial.output.warning)
            let cache = TranslationCache()
            await cache.insert(partial.output, for: "incomplete")
            let stats = await cache.statistics()
            XCTAssertEqual(stats.count, 0)
            let completed = try await work.run(previous: partial.output.blocks, batch: { rows, accept in
                batches.append(rows.map(\.text))
                for r in rows { accept(r.index, "退回 ⟦F2⟧") }
            }, single: { _ in XCTFail(); return "" })
            XCTAssertEqual(batches, [["import ⟦F1⟧", "return ⟦F2⟧"], ["return ⟦F2⟧"]])
            XCTAssertEqual(completed.output.text, "导入 a-7.csv\t退回 b.msg\t$20\n\n退货政策")
            XCTAssertEqual(completed.failures, 0)
            XCTAssertNil(completed.output.warning)
            XCTAssertNil(completed.output.blocks?[0].untranslated)
        }
    }

    @MainActor
    func testMissingFilenameRetryNeverBorrowsAnotherRowsAnswer() async throws {
        let input = "import contacts.csv"
        let work = LocalWork(input, blocks: [.init(id: 1, text: input), .init(id: 2, text: input)])
        for detail in [nil, [], [8], [0]] as [[Int]?] {
            let previous = [ReadingBlock(id: 1, text: "导入 contacts.csv", original: input),
                            ReadingBlock(id: 2, text: input, original: input, untranslated: true, untranslatedCells: detail)]
            var sent = [String]()
            let failed = try await work.run(previous: previous, batch: { requests, _ in
                sent += requests.map(\.text)
            }, single: { row in sent.append(row.text); return "⟦F1⟧" })
            XCTAssertEqual(sent, ["import ⟦F1⟧", "import ⟦F1⟧"])
            XCTAssertEqual(failed.failures, 1)
            XCTAssertEqual(failed.successes, 1)
            XCTAssertEqual(failed.output.blocks?.map(\.text), ["导入 contacts.csv", "〔未译〕" + input])
            XCTAssertEqual(failed.output.blocks?.map(\.untranslated), [nil, true])
            let fixed = try await work.run(previous: failed.output.blocks, batch: { rows, accept in
                for row in rows { accept(row.index, "导入文件 ⟦F1⟧") }
            }, single: { _ in XCTFail(); return "" })
            XCTAssertEqual(fixed.output.blocks?.map(\.text), ["导入 contacts.csv", "导入文件 contacts.csv"])
        }
    }

    @MainActor
    func testRetryRechecksRetainedNumbersByCellUntilCorrected() async throws {
        let source = [ReadingBlock(id: 1, text: "import contacts.csv"), .init(id: 2, text: "Total $20"),
                      .init(id: 3, text: "Price $10\tCost $15", kind: .tableRow), .init(id: 4, text: "Time 15:30")]
        let layout = ProfessionalLayout("", readingBlocks: source)
        let reply = #"{"blocks":[{"id":1,"text":"导入"},{"id":2,"text":"合计 $30"},{"id":3,"text":"售价 $15\t成本 $10"},{"id":4,"text":"时间 15:30"}]}"#
        let previous = try layout.restoreBlocks(reply, strictNumbers: false, filenames: layout.filenames)
        XCTAssertEqual(previous.map(\.untranslated), [true, nil, nil, nil])
        XCTAssertEqual(previous.map(\.checkNumbers), [nil, true, true, nil])
        let work = LocalWork("", blocks: source)
        let warning = "第 2、3 段的数字和原文不完全一样，请核对。"
        var saved = previous
        for succeeds in [false, true] {
            let result = try await work.run(previous: saved, batch: { requests, accept in
                XCTAssertEqual(requests.map(\.text), ["import ⟦F1⟧"])
                if succeeds { accept(requests[0].index, "导入 ⟦F1⟧") }
            }, single: { _ in "导入" })
            saved = try XCTUnwrap(result.output.blocks)
            XCTAssertEqual(result.failures, succeeds ? 0 : 1)
            XCTAssertEqual(saved.map(\.checkNumbers), [nil, true, true, nil])
            XCTAssertEqual(saved[1].text, "合计 $30")
            XCTAssertTrue(result.output.warning?.contains(warning) == true)
            if succeeds { XCTAssertEqual(result.output.warning, warning) }
        }
        saved[1].text = "合计 $20"
        let corrected = try await work.run(previous: saved, batch: { _, _ in XCTFail() }, single: { _ in XCTFail(); return "" })
        XCTAssertEqual(corrected.output.blocks?.map(\.checkNumbers), [nil, nil, true, nil])
        XCTAssertEqual(corrected.output.warning, "第 3 段的数字和原文不完全一样，请核对。")
    }

    func testSingleMenuReviewCannotCommitLostActionsOrEraseOtherWarnings() throws {
        let source = "Select “Import contacts.csv” to continue."
        let layout = ProfessionalLayout(source, readingBlocks: [.init(id: 1, text: source)])
        let lost = #"{"blocks":[{"id":1,"text":"选择“⟦F1⟧”以继续。"}]}"#
        let missing = try XCTUnwrap(layout.restoreBlocks(lost, strictNumbers: false, filenames: layout.filenames).first)
        XCTAssertTrue(missing.untranslated == true)
        let valid = ReadingBlock(id: 1, text: "选择“导入 contacts.csv”以继续。", original: source)
        let amount = ReadingBlock(id: 2, text: "合计 $30", original: "Total $20", checkNumbers: true)
        let warning = "第 2 段的数字和原文不完全一样，请核对。"
        let other = "请检查原始图像。"
        var value = TranslationResult(original: source + "\n\nTotal $20", translated: valid.text + "\n\n合计 $30",
            sourceLanguages: "英语", target: "中文", engine: "AI", elapsed: 1, warning: other + "\n" + warning,
            imageMode: .text, mode: .professional, blocks: [valid, amount])
        XCTAssertThrowsError(try TranslationReview.replacing(in: value, blockID: 1, with: missing))
        value.blocks?[0] = missing
        value.translated = source + "\n\n合计 $30"
        value.warning = other + "\n第 1 段的文件名未能核对，已保留原文。\n" + warning
        let repaired = try TranslationReview.replacing(in: value, blockID: 1, with: valid)
        XCTAssertFalse(repaired.incomplete)
        XCTAssertEqual(repaired.warning, other + "\n" + warning)
        XCTAssertEqual(repaired.blocks?[1], amount)
        var local = value
        local.warning = other + "\n标有〔未译〕的内容保留了原文，可只重试未译部分。\n" + warning
        let localFix = try TranslationReview.replacing(in: local, blockID: 1, with: valid)
        XCTAssertEqual(localFix.warning, other + "\n" + warning)
        var third = missing
        third.id = 3
        value.blocks?.append(third)
        value.warning = other + "\n第 1、3 段的文件名未能核对，已保留原文。\n" + warning
        let partial = try TranslationReview.replacing(in: value, blockID: 1, with: valid)
        XCTAssertTrue(partial.incomplete)
        XCTAssertEqual(partial.warning, other + "\n第 3 段的文件名未能核对，已保留原文。\n" + warning)
        var fixed = amount
        fixed.text = "合计 $20"
        let checked = try TranslationReview.replacing(in: repaired, blockID: 2, with: fixed)
        XCTAssertNil(checked.blocks?[1].checkNumbers)
        XCTAssertEqual(checked.warning, other)
    }

    func testAmountSuspicionSurvivesRetryAndUnchangedSourceReview() async throws {
        let box = OCRTextBox(x: 0.1, y: 0.3, width: 0.6, height: 0.08)
        let blocks = [ReadingBlock(id: 1, text: "Import contacts.csv", original: "Import contacts.csv", untranslated: true),
                      ReadingBlock(id: 2, text: "合计 3,98017", original: "Total 3,98017", sourceBox: box, checkAmount: true)]
        var value = TranslationResult(original: "Import contacts.csv\n\nTotal 3,98017",
            translated: blocks.map(\.text).joined(separator: "\n\n"), sourceLanguages: "英语", target: "中文", elapsed: 1,
            warning: TranslationResult.amountWarning, blocks: blocks)
        let work = LocalWork(value.original, blocks: TranslationReview.sourceBlocks(in: value))
        for success in [false, true] {
            let update = try await work.run(previous: value.blocks, batch: { rows, accept in
                XCTAssertEqual(rows.map(\.text), ["Import ⟦F1⟧"])
                if success { accept(rows[0].index, "导入 ⟦F1⟧") }
            }, single: { _ in "导入" })
            XCTAssertEqual(update.failures, success ? 0 : 1)
            XCTAssertEqual(update.output.blocks?.map(\.checkAmount), [nil, true])
            XCTAssertEqual(update.output.blocks?.map(\.checkNumbers), [nil, nil])
            value.blocks = update.output.blocks
        }
        let replacement = ReadingBlock(id: 2, text: "总额 3,98017", original: "Total 3,98017", sourceBox: box)
        let reviewed = try TranslationReview.replacing(in: value, blockID: 2, with: replacement)
        XCTAssertEqual(reviewed.blocks?.last?.checkAmount, true)
        XCTAssertEqual(reviewed.warning, TranslationResult.amountWarning)
        let corrected = ReadingBlock(id: 2, text: "总额 ¥3,980", original: "Total ¥3,980", sourceBox: box)
        XCTAssertNil(try TranslationReview.replacing(in: reviewed, blockID: 2, with: corrected).blocks?.last?.checkAmount)
    }

    func testRecognitionCarryOverKeepsOnlyApplicableWarningsOnce() {
        let old = ReadingBlock(id: 1, text: "金额", original: "Amount", checkAmount: true)
        let previous = TranslationResult(original: "Amount", translated: "金额", sourceLanguages: "英语", target: "中文",
            elapsed: 1, warning: [TranslationResult.amountWarning, TranslationResult.reviewTimedOutNote,
                                 LocalWork.missingWarning, "旧回复失败"].joined(separator: "\n"),
            rawOCR: "Amount.", blocks: [old], uncertainOCR: true)
        var value = TranslationResult(original: "Amount", translated: "总额", sourceLanguages: "英语", target: "中文",
            elapsed: 1, warning: "新提示", blocks: [.init(id: 1, text: "总额", original: "Amount")])
        value.retainRecognition(from: previous)
        value.retainRecognition(from: previous)
        XCTAssertEqual(value.blocks?.first?.checkAmount, true)
        XCTAssertEqual(value.cardNotices.inline, "新提示\n" + TranslationResult.amountWarning)
        XCTAssertEqual(value.cardNotices.more, TranslationResult.reviewTimedOutNote)
        XCTAssertEqual(value.rawOCR, previous.rawOCR)
        var fresh = TranslationResult(original: "New", translated: "新", sourceLanguages: "英语", target: "中文", elapsed: 1)
        fresh.retainRecognition(from: previous)
        XCTAssertNil(fresh.warning)
        XCTAssertNil(fresh.uncertainOCR)
        XCTAssertNil(fresh.rawOCR)
    }

    func testEighthReviewKeepWholeObjectAfterTheCommand() {
        for (lead, name) in [
            ("使用文本编辑器打开", "报告.txt"), ("使用文本编辑器打开", "安装指南.txt"),
            ("使用系统预览打开", "操作指南.pdf"), ("使用系统预览打开", "打开方式.pdf"),
            ("用图片查看器打开", "下载记录.jpg"), ("使用系统预览打印", "安装说明 2.PDF"),
            ("下载并用浏览器打开", "使用说明.pdf"), ("用 WPS Office 打开", "操作手册.pdf"),
            ("使用打印助手打印", "打印设置.pdf"), ("在文本编辑器中编辑", "安装指南.txt"),
            ("使用系統預覽打開", "操作指南.pdf"), ("打开", "研究和开发.pdf"),
            ("Open ", "Terms of Service.pdf"), ("Open ", "Guide to Paris.pdf"),
            ("Open ", "terms of service.pdf"), ("Open ", "Guide to New York.tar.gz"),
            ("Open ", "Notes from Home.pdf"), ("Open ", "Research and development.pdf"),
            ("Download and open ", "Terms and Conditions.pdf"), ("Use Preview to open ", "Guide to Paris.pdf"),
            ("Save as ", "Terms of Service.pdf"), ("Import from ", "Guide to Paris.pdf")
        ] {
            let source = "Tap “\(lead)\(name)”"
            let files = ScreenFilenames(rows: [(1, source)])
            let request = "Tap “\(lead)⟦F1⟧”"
            XCTAssertEqual(files.input(source, id: 1), request, source)
            XCTAssertEqual(files.restored(request, id: 1), source, source)
            XCTAssertEqual(files.expanded("⟦F1⟧"), name, source)
            XCTAssertNil(files.restored("点按“⟦F1⟧”", id: 1), source)
        }
    }

    func testEighthReviewCommandsAfterAFileDoNotDependOnCase() {
        for verb in ["print", "Print", "PRINT", "export", "Export", "EXPORT"] {
            for name in ["report.pdf", "Report.pdf", "REPORT.PDF", "My Report.pdf", "annual report.pdf",
                         "Guide to Paris.pdf", "Research and Development.pdf"] {
                let source = "Tap “Open a.pdf and \(verb) \(name)”"
                let request = "Tap “Open ⟦F1⟧ and \(verb) ⟦F2⟧”"
                let files = ScreenFilenames(rows: [(1, source)])
                XCTAssertEqual(files.input(source, id: 1), request, source)
                XCTAssertEqual(files.restored(request, id: 1), source, source)
                let action = verb.lowercased() == "print" ? "打印" : "导出"
                XCTAssertEqual(files.unpaired("点按“打开 ⟦F1⟧ 并\(action) ⟦F2⟧”"), "点按“打开 a.pdf 并\(action) \(name)”", source)
                for bad in ["点按“⟦F1⟧ 和\(action) ⟦F2⟧”", "点按“打开 ⟦F1⟧ 和 ⟦F2⟧”"] {
                    XCTAssertNil(files.restored(bad, id: 1), source)
                    XCTAssertNil(files.unpaired(bad), source)
                }
            }
        }
        for (lead, title) in [("Merge a.pdf with", "Research and Development.pdf"),
                              ("Save a.pdf as", "Print Report.pdf"), ("Merge a.pdf with", "Terms of Service.pdf"),
                              ("Open a.pdf and", "Annual Report.pdf"), ("Open a.pdf and", "My Report.pdf")] {
            let source = "Tap “\(lead) \(title)”"
            let files = ScreenFilenames(rows: [(1, source)])
            XCTAssertEqual(files.input(source, id: 1), "Tap “" + lead.replacingOccurrences(of: "a.pdf", with: "⟦F1⟧") + " ⟦F2⟧”", source)
            XCTAssertEqual(files.expanded("⟦F2⟧"), title, source)
        }
    }

    func testEighthReviewToolDetailCannotSupplyAnotherAction() {
        let source = "Tap “Open report.pdf in Preview, then print it”"
        let two = ScreenFilenames(rows: [(1, source)])
        let one = ScreenFilenames(rows: [(1, "Tap “Open report.pdf in Preview”")])
        for tool in ["使用系统预览", "用系统预览", "使用系統預覽", "用图片查看器", "在预览中", "用 Acrobat"] {
            for good in ["\(tool)，打开 ⟦F1⟧，再打印", "打开 ⟦F1⟧，\(tool)，然后打印",
                         "\(tool)打开 ⟦F1⟧ 并打印", "打开 ⟦F1⟧ 并打印，\(tool)"] {
                XCTAssertNotNil(two.unpaired("点按“\(good)”"), good)
            }
            for action in ["打开", "打印"] {
                for bad in ["\(tool)，\(action) ⟦F1⟧", "\(tool), \(action) ⟦F1⟧",
                            "\(action) ⟦F1⟧，\(tool)", "\(tool)\(action) ⟦F1⟧", "\(action) ⟦F1⟧ \(tool)"] {
                    let reply = "点按“\(bad)”"
                    XCTAssertNil(two.restored(reply, id: 1), reply)
                    XCTAssertNil(two.unpaired(reply), reply)
                    XCTAssertNotNil(one.unpaired(reply), reply)
                }
            }
            let original = "点击“\(tool)，打开报告.pdf”"
            let reverse = ScreenFilenames(rows: [(1, original)])
            XCTAssertEqual(reverse.input(original, id: 1), "点击“\(tool)，打开⟦F1⟧”")
            XCTAssertNotNil(reverse.unpaired("Tap “Open ⟦F1⟧ in Preview”"), original)
        }
    }

    func testEighthReviewJapaneseInflectionsInBothDirections() {
        for (jp, first, second, en, zh, enFirst, enSecond, zhFirst, zhSecond) in [
            ("開いて印刷", "開く", "印刷", "Open ⟦F1⟧ and print", "打开 ⟦F1⟧ 并打印", "Open", "Print", "打开", "打印"),
            ("保存して開く", "保存", "開く", "Save and open ⟦F1⟧", "保存并打开 ⟦F1⟧", "Save", "Open", "保存", "打开"),
            ("ダウンロードして開く", "ダウンロード", "開く", "Download and open ⟦F1⟧", "下载并打开 ⟦F1⟧", "Download", "Open", "下载", "打开"),
            ("選んで印刷", "選ぶ", "印刷", "Select ⟦F1⟧ and print", "选择 ⟦F1⟧ 并打印", "Select", "Print", "选择", "打印"),
            ("閉じて保存", "閉じる", "保存", "Close and save ⟦F1⟧", "关闭并保存 ⟦F1⟧", "Close", "Save", "关闭", "保存"),
            ("開いてから印刷する", "開く", "印刷する", "Open ⟦F1⟧ and print", "打开 ⟦F1⟧ 并打印", "Open", "Print", "打开", "打印")
        ] {
            let japanese = "「⟦F1⟧を\(jp)」をタップ"
            let jSource = japanese.replacingOccurrences(of: "⟦F1⟧", with: "report.pdf")
            let fromJapanese = ScreenFilenames(rows: [(1, jSource)])
            XCTAssertEqual(fromJapanese.input(jSource, id: 1), japanese)
            for (correct, left, right) in [("Tap “\(en)”", enFirst, enSecond), ("点按“\(zh)”", zhFirst, zhSecond)] {
                let original = correct.replacingOccurrences(of: "⟦F1⟧", with: "report.pdf")
                let other = ScreenFilenames(rows: [(1, original)])
                XCTAssertEqual(other.input(original, id: 1), correct, original)
                XCTAssertEqual(other.restored(japanese, id: 1), jSource, original)
                XCTAssertEqual(fromJapanese.unpaired(correct), original, jSource)
                for verb in [left, right] { XCTAssertNil(fromJapanese.unpaired("“\(verb) ⟦F1⟧”"), jSource + verb) }
                for verb in [first, second] { XCTAssertNil(other.unpaired("「⟦F1⟧を\(verb)」をタップ"), original + verb) }
            }
        }
        for single in ["開いてください", "開いています", "まとめて印刷", "プレビューで開く"] {
            let source = "「report.pdfを\(single)」をタップ"
            let files = ScreenFilenames(rows: [(1, source)])
            XCTAssertNotNil(files.unpaired("Tap “Open ⟦F1⟧”"), source)
            let two = ScreenFilenames(rows: [(1, "Tap “Open report.pdf and print”")])
            XCTAssertNil(two.unpaired("「⟦F1⟧を\(single)」をタップ"), source)
        }
    }

    func testEighthReviewBoundariesAcrossMoreThanOneClause() {
        for name in ["Guide to Print Settings.pdf", "Guide to Read Aloud.pdf", "Ways to Save Money.pdf",
                     "Things to do.pdf", "Guide to Install Software.pdf", "Plan to Print.pdf",
                     "ways to save money.pdf", "guide to install software.pdf"] {
            for (lead, planned) in [("Open ", "Open ⟦F1⟧"), ("Open a.pdf and Print ", "Open ⟦F1⟧ and Print ⟦F2⟧")] {
                let line = "Tap “\(lead)\(name)”"
                let request = "Tap “\(planned)”"
                let files = ScreenFilenames(rows: [(1, line)])
                XCTAssertEqual(files.input(line, id: 1), request, line)
                XCTAssertEqual(files.restored(request, id: 1), line, line)
            }
        }
        for (text, request) in [
            ("Tap “Open a.pdf and Print Terms of Service.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧”"),
            ("Tap “Open a.pdf in Preview, then PRINT My Report.pdf”", "Tap “Open ⟦F1⟧ in Preview, then PRINT ⟦F2⟧”"),
            ("Tap “Open a.pdf with Acrobat and Print Annual Report.pdf”", "Tap “Open ⟦F1⟧ with Acrobat and Print ⟦F2⟧”"),
            ("Tap “Open a.pdf and Terms of Service.pdf”", "Tap “Open ⟦F1⟧ and ⟦F2⟧”"),
            ("Tap “Open a.pdf and Notes 2.pdf”", "Tap “Open ⟦F1⟧ and ⟦F2⟧”"),
            ("Tap “Open a.pdf and Print b.pdf and EXPORT Third File.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧ and EXPORT ⟦F3⟧”"),
            ("Tap “Open a.pdf and Print report.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧”"),
            ("Tap “Open a.pdf and Guide to Paris.pdf”", "Tap “Open ⟦F1⟧ and ⟦F2⟧”"),
            ("Tap “Open Guide to Printing Reports.pdf”", "Tap “Open ⟦F1⟧”"),
            ("Tap “Open How to Print Reports.pdf”", "Tap “Open ⟦F1⟧”"),
            ("Tap “Open a.pdf and Print How to Print Reports.pdf”", "Tap “Open ⟦F1⟧ and Print ⟦F2⟧”"),
            ("点击“使用系统预览打开研究和开发.pdf”", "点击“使用系统预览打开⟦F1⟧”"),
            ("点击“用图片查看器打开工作与生活.jpg”", "点击“用图片查看器打开⟦F1⟧”"),
            ("点击“打开操作指南.pdf并打印安装指南.txt”", "点击“打开⟦F1⟧并打印⟦F2⟧”"),
            ("「a.pdfを開いてB.pdfを印刷」", "「⟦F1⟧を開いて⟦F2⟧を印刷」"),
            ("「a.pdfを保存してb.pdfを開く」", "「⟦F1⟧を保存して⟦F2⟧を開く」")
        ] {
            let files = ScreenFilenames(rows: [(1, text)])
            XCTAssertEqual(files.input(text, id: 1), request, text)
            XCTAssertEqual(files.restored(request, id: 1), text, text)
        }
        let double = ScreenFilenames(rows: [(1, "Tap “Open a.pdf in Preview, then print it”")])
        for tool in ["使用系统预览", "用系统预览", "使用系統預覽", "用图片查看器", "在预览中", "用 Acrobat"] {
            for link in ["，", "，然后", "并", "后", "，再"] {
                for body in ["打开 ⟦F1⟧\(link)\(tool)打印", "\(tool)打开\(link)打印 ⟦F1⟧"] {
                    let reply = "点按“\(body)”"
                    XCTAssertNotNil(double.restored(reply, id: 1), reply)
                    XCTAssertNotNil(double.unpaired(reply), reply)
                }
            }
            for link in ["先", "直接", "，先", "，再", "，然后"] {
                for body in ["\(tool)\(link)打开 ⟦F1⟧", "打开 ⟦F1⟧\(link)\(tool)"] {
                    let reply = "点按“\(body)”"
                    XCTAssertNil(double.restored(reply, id: 1), reply)
                    XCTAssertNil(double.unpaired(reply), reply)
                }
            }
        }
        for bad in ["请使用系统预览，打开 ⟦F1⟧", "先使用系统预览，打印 ⟦F1⟧",
                    "打开 ⟦F1⟧，然后使用系统预览", "打开 ⟦F1⟧，使用系统预览",
                    "使用系统预览，先打开 ⟦F1⟧", "用图片查看器，打印 ⟦F1⟧"] {
            XCTAssertNil(double.unpaired("点按“\(bad)”"), bad)
        }
        for jp in ["開いて", "保存して", "選んで"] {
            let text = "「a.pdfを\(jp)b.pdfを印刷」"
            let files = ScreenFilenames(rows: [(1, text)])
            XCTAssertEqual(files.input(text, id: 1), "「⟦F1⟧を\(jp)⟦F2⟧を印刷」")
            XCTAssertNotNil(files.unpaired("“打开 ⟦F1⟧ 并打印 ⟦F2⟧”"), text)
            XCTAssertNil(files.unpaired("“打开 ⟦F1⟧ 和 ⟦F2⟧”"), text)
        }
    }

    func testSeventhReviewToolNamesDoNotHideCommands() {
        for (lead, name) in [
            ("下载并用浏览器打开", "报告.pdf"), ("使用文本编辑器打开", "报告.txt"),
            ("下载并用图片查看器打开", "照片.jpg"), ("使用系统预览打开", "报告.pdf"),
            ("使用系统文本编辑器打开", "季度报告 2.PDF"), ("借助图像查看器加载", "风景照片.jpg"),
            ("使用未知工具合成", "月度简报.pdf"), ("用 WPS Office 打开", "会议纪要.pdf"),
            ("使用解压缩工具解压", "备份文件.tar.gz"), ("打开", "打开方式.pdf"),
            ("在文本编辑器中编辑", "报告.txt"), ("用图片查看器查看", "季度报告.PDF"),
            ("从图片查看器打开", "照片.jpg"), ("使用文件管理器打开", "文档.pdf"),
            ("用媒体播放器播放", "视频.mp4"), ("使用打印助手打印", "合同.pdf"),
            ("使用文本编辑器打开", "2026.txt"), ("下载后打开", "2026.pdf"),
            ("封存并校验", "客户清单.csv"), ("下載並用圖片查看器打開", "照片.jpg")
        ] {
            let source = "点击“\(lead)\(name)”"
            let files = ScreenFilenames(rows: [(1, source)])
            let request = "点击“\(lead)⟦F1⟧”"
            XCTAssertEqual(files.input(source, id: 1), request, source)
            XCTAssertEqual(files.restored(request, id: 1), source, source)
            XCTAssertNil(files.restored("Tap “⟦F1⟧”", id: 1), source)
        }
        for (lead, name) in [("Use Reader to open", "report.pdf"), ("Use Preview to open", "Return Policy.pdf"),
                             ("Print", "2026.pdf"), ("Open", "download history.pdf"),
                             ("Use Adobe Acrobat to print", "Annual Report.pdf"), ("Save as", "Import Log.tar.gz")] {
            let source = "Tap “\(lead) \(name)”"
            let files = ScreenFilenames(rows: [(1, source)])
            let request = "Tap “\(lead) ⟦F1⟧”"
            XCTAssertEqual(files.input(source, id: 1), request, source)
            XCTAssertEqual(files.restored(request, id: 1), source, source)
            XCTAssertNil(files.unpaired("点按“⟦F1⟧”"), source)
        }
    }

    func testSeventhReviewActionAfterToolExplanation() {
        for tail in ["and print", "in Preview, then print it", "with Acrobat and print it",
                     "in Preview then print", "with Adobe Acrobat, print it", "via Reader; print it"] {
            let source = "Tap “Open report.pdf \(tail)”"
            let files = ScreenFilenames(rows: [(1, source)])
            let request = "Tap “Open ⟦F1⟧ \(tail)”"
            XCTAssertEqual(files.input(source, id: 1), request)
            XCTAssertEqual(files.restored(request, id: 1), source)
            for good in ["点按“在预览中打开 ⟦F1⟧，再打印”", "点按“将 ⟦F1⟧ 打开并打印”"] {
                XCTAssertNotNil(files.restored(good, id: 1), source)
                XCTAssertNotNil(files.unpaired(good), source)
            }
            for bad in ["点按“在预览中打开 ⟦F1⟧”", "点按“打印 ⟦F1⟧”",
                        "点按“打开 ⟦F1⟧ 后用图片查看器”", "Tap “⟦F1⟧ in Preview, then print it”"] {
                XCTAssertNil(files.restored(bad, id: 1), source + bad)
                XCTAssertNil(files.unpaired(bad), source + bad)
            }
        }
        let pair = ScreenFilenames(rows: [(1, "Tap “Open a.pdf with Preview and print b.pdf”")])
        XCTAssertNotNil(pair.unpaired("点按“用预览打开 ⟦F1⟧ 并打印 ⟦F2⟧”"))
        XCTAssertNil(pair.unpaired("点按“用预览打开 ⟦F1⟧ 和 ⟦F2⟧”"))
        XCTAssertNil(pair.unpaired("点按“⟦F1⟧ 和打印 ⟦F2⟧”"))
    }

    func testSeventhReviewObjectMarkerCannotReplaceEitherCommand() {
        for (source, first, last) in [("Tap “Download and open report.pdf”", "下载", "打开"),
                                      ("Tap “Open and print report.pdf”", "打开", "打印")] {
            let files = ScreenFilenames(rows: [(1, source)])
            for intro in ["把", "将", "请将", "請將", "请把"] {
                for good in ["点按“\(intro) ⟦F1⟧ \(first)后\(last)”", "点按“\(first) ⟦F1⟧ 后\(last)”"] {
                    XCTAssertNotNil(files.restored(good, id: 1), good)
                    XCTAssertNotNil(files.unpaired(good), good)
                }
                for bad in ["\(intro) ⟦F1⟧ \(last)", "\(intro) ⟦F1⟧ \(first)", "\(intro) ⟦F1⟧ 后\(last)",
                            "\(first) ⟦F1⟧ 后\(intro)", "\(first) ⟦F1⟧ 后文件"] {
                    XCTAssertNil(files.restored("点按“\(bad)”", id: 1), bad)
                    XCTAssertNil(files.unpaired("点按“\(bad)”"), bad)
                }
            }
        }
        let single = ScreenFilenames(rows: [(1, "Tap “Open report.pdf”")])
        for intro in ["把", "将", "请将", "請將", "文件", "请将文件", "把文件", "用图片查看器", "在预览中"] {
            XCTAssertNil(single.unpaired("点按“\(intro) ⟦F1⟧”"), intro)
        }
    }

    func testMenuToolDetailsDoNotConsumeNextCommandOrStandInForOne() {
        for (source, plan, translated, missing) in [
            ("Tap “Open a.pdf with Preview and print b.pdf”", "Tap “Open ⟦F1⟧ with Preview and print ⟦F2⟧”",
             "点按“用预览打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“用预览打开 ⟦F1⟧ 以及 ⟦F2⟧”"),
            ("Tap “Merge a.pdf with Research and Development.pdf”", "Tap “Merge ⟦F1⟧ with ⟦F2⟧”",
             "点按“合并 ⟦F1⟧ 与 ⟦F2⟧”", "点按“⟦F1⟧ 与 ⟦F2⟧”"),
            ("Tap “Open a.pdf with Acrobat and print b.pdf”", "Tap “Open ⟦F1⟧ with Acrobat and print ⟦F2⟧”",
             "点按“用 Acrobat 打开 ⟦F1⟧ 并打印 ⟦F2⟧”", "点按“用 Acrobat 打开 ⟦F1⟧ 以及 ⟦F2⟧”"),
            ("Tap “Open a.pdf in Preview, then print Notes 1.EML”", "Tap “Open ⟦F1⟧ in Preview, then print ⟦F2⟧”",
             "点按“用预览打开 ⟦F1⟧，然后打印 ⟦F2⟧”", "点按“打开 ⟦F1⟧ 或者 ⟦F2⟧”"),
            ("点击“打开报告.pdf 并用邮件发送附件.csv”", "点击“打开⟦F1⟧ 并用邮件发送⟦F2⟧”",
             "Tap “Open ⟦F1⟧ and send ⟦F2⟧ by mail”", "Tap “Open ⟦F1⟧ as well as ⟦F2⟧”"),
            ("「名簿.csvを読み込み、結果.pdfを保存」", "「⟦F1⟧を読み込み、⟦F2⟧を保存」",
             "“导入 ⟦F1⟧，保存 ⟦F2⟧”", "「⟦F1⟧を読み込み、および⟦F2⟧」"),
            ("「a.csvとb.csvをインポート」", "「⟦F1⟧と⟦F2⟧をインポート」",
             "“导入 ⟦F1⟧ 和 ⟦F2⟧”", "“⟦F1⟧ 和 ⟦F2⟧”"),
            ("点击“下载并用浏览器打开报告.pdf”", "点击“下载并用浏览器打开⟦F1⟧”",
             "Tap “Download ⟦F1⟧ then open in your browser”", "Tap “Download ⟦F1⟧ then in your browser”"),
            ("Tap “Download and open the file report.pdf”", "Tap “Download and open the file ⟦F1⟧”",
             "点按“下载 ⟦F1⟧ 后打开”", "点按“下载 ⟦F1⟧ 后用浏览器”"),
            ("Tap “Open contacts.csv and export notes.pdf”", "Tap “Open ⟦F1⟧ and export ⟦F2⟧”",
             "“打开 ⟦F1⟧，导出 ⟦F2⟧”", "“⟦F1⟧ 或者导出 ⟦F2⟧”")
        ] {
            let files = ScreenFilenames(rows: [(1, source)])
            XCTAssertEqual(files.input(source, id: 1), plan, source)
            XCTAssertEqual(files.restored(plan, id: 1), source, source)
            XCTAssertNotNil(files.restored(translated, id: 1), translated)
            XCTAssertNotNil(files.unpaired(translated), translated)
            XCTAssertNil(files.restored(missing, id: 1), missing)
            XCTAssertNil(files.unpaired(missing), missing)
        }
    }

    func testToolAndFileIntroductionsStayInMenuRequest() {
        for (input, expected) in [
            ("点击“下载并用浏览器打开报告.pdf”", "点击“下载并用浏览器打开⟦F1⟧”"),
            ("点击“下载后用系统默认程序打开报告.pdf”", "点击“下载后用系统默认程序打开⟦F1⟧”"),
            ("Tap “Download and open the file report.pdf”", "Tap “Download and open the file ⟦F1⟧”"),
            ("Tap “Open the file named Return Policy.pdf”", "Tap “Open the file named ⟦F1⟧”"),
            ("Tap “Download and use Preview to open the file Annual Report.pdf”", "Tap “Download and use Preview to open the file ⟦F1⟧”"),
            ("点击“打开文件 2.pdf”", "点击“打开⟦F1⟧”"),
            ("Select “Back up the file My Contacts.csv”", "Select “Back up the file ⟦F1⟧”"),
            ("選擇「下載後使用系統預設程式開啟報告.pdf」", "選擇「下載後使用系統預設程式開啟⟦F1⟧」"),
            ("点击“先用 Chrome 打开月报.pdf 并通过邮件发送汇总.csv”", "点击“先用 Chrome 打开⟦F1⟧ 并通过邮件发送⟦F2⟧”"),
            ("点击“下载后使用 Adobe Acrobat 打开文件名为年报 2.pdf”", "点击“下载后使用 Adobe Acrobat 打开文件名为⟦F1⟧”"),
            ("点击“下载后用浏览器预览并打印年度总结.pdf”", "点击“下载后用浏览器预览并打印⟦F1⟧”"),
            ("Tap “Download and then open the document Annual Report.pdf”", "Tap “Download and then open the document ⟦F1⟧”"),
            ("Open “The File Name.pdf”", "Open “⟦F1⟧”"),
            ("Tap “Open The File Name.pdf”", "Tap “Open ⟦F1⟧”"),
            ("Tap “Open the file.pdf”", "Tap “Open ⟦F1⟧”"),
            ("点击“打开文件管理说明.pdf”", "点击“打开⟦F1⟧”"),
            ("打开“用浏览器打开说明.pdf”", "打开“⟦F1⟧”"),
            ("Tap “Open Research and Development.pdf”", "Tap “Open ⟦F1⟧”")
        ] {
            let files = ScreenFilenames(rows: [(1, input)])
            XCTAssertEqual(files.input(input, id: 1), expected, input)
            XCTAssertEqual(files.restored(expected, id: 1), input, input)
        }
    }

    func testPostfixSourceAndTrailingMenuDetailsRequireInsideActions() {
        for (source, expected, good, bad) in [
            ("「contacts.csv をインポート」を選択してください。", "「⟦F1⟧ をインポート」を選択してください。", "请选择“导入 ⟦F1⟧”。", "请选择“⟦F1⟧”。"),
            ("Tap “Open report.pdf in Preview”", "Tap “Open ⟦F1⟧ in Preview”", "点按“用预览打开 ⟦F1⟧”", "点按“⟦F1⟧”"),
            ("Tap “Open Annual Report.pdf with Adobe Acrobat”", "Tap “Open ⟦F1⟧ with Adobe Acrobat”", "点按“用 Acrobat 打开 ⟦F1⟧”", "点按“⟦F1⟧ with Acrobat”"),
            ("Tap “Open report.pdf in Preview”", "Tap “Open ⟦F1⟧ in Preview”", "点按“在预览中打开 ⟦F1⟧”", "点按“⟦F1⟧ in Preview”"),
            ("「月次報告 2.pdfを開く」をタップ", "「⟦F1⟧を開く」をタップ", "Tap “Open ⟦F1⟧”", "Tap “⟦F1⟧”"),
            ("「データ.csvを読み込む」を押す", "「⟦F1⟧を読み込む」を押す", "点按“导入 ⟦F1⟧”", "点按“⟦F1⟧”"),
            ("‘보고서.pdf 열기’를 선택", "‘⟦F1⟧ 열기’를 선택", "Select “Open ⟦F1⟧”", "Select “⟦F1⟧”"),
            ("点击“打开报告.pdf 以继续”", "点击“打开⟦F1⟧ 以继续”", "Tap “Open ⟦F1⟧ to continue”", "Tap “⟦F1⟧”"),
            ("「a.csvを読み込み、b.pdfを開く」", "「⟦F1⟧を読み込み、⟦F2⟧を開く」", "“导入 ⟦F1⟧ 和打开 ⟦F2⟧”", "“导入 ⟦F1⟧ 和 ⟦F2⟧”"),
            ("Tap “Open a.pdf in Preview and print b.pdf”", "Tap “Open ⟦F1⟧ in Preview and print ⟦F2⟧”", "“预览打开 ⟦F1⟧ 和打印 ⟦F2⟧”", "“预览打开 ⟦F1⟧ 和 ⟦F2⟧”")
        ] {
            let files = ScreenFilenames(rows: [(1, source)])
            XCTAssertEqual(files.input(source, id: 1), expected, source)
            XCTAssertNotNil(files.restored(good, id: 1), source)
            XCTAssertNotNil(files.unpaired(good), source)
            for reply in [bad, expected.contains("⟦F2⟧") ? "⟦F1⟧ ⟦F2⟧" : "⟦F1⟧"] {
                XCTAssertNil(files.restored(reply, id: 1), source)
                XCTAssertNil(files.unpaired(reply), source)
            }
        }
    }

    func testMenuActionsMayStraddleFileWithoutReusingSharedGaps() {
        for (source, good, bad) in [
            ("Tap “Download and open report.pdf”", "点按“下载并打开 ⟦F1⟧”", "点按“下载 ⟦F1⟧”"),
            ("Tap “Download and open report.pdf”", "点按“⟦F1⟧ 下载后打开”", "点按“⟦F1⟧ 后打开”"),
            ("Tap “Download and open report.pdf”", "点按“下载 ⟦F1⟧ 后打开”", "点按“打开 ⟦F1⟧”"),
            ("Tap “Open and print report.pdf”", "点按“打开 ⟦F1⟧ 并打印”", "点按“⟦F1⟧ 并打印”"),
            ("点击“下载后用浏览器打开报告.pdf”", "Tap “Download ⟦F1⟧ then open in browser”", "Tap “Download ⟦F1⟧ in browser”"),
            ("Tap “Download report.pdf then open”", "点按“下载 ⟦F1⟧ 后打开”", "点按“下载 ⟦F1⟧”"),
            ("点击“下载后打开报告.pdf”", "Tap “Download the file ⟦F1⟧ and open it”", "Tap “Download the file ⟦F1⟧”"),
            ("Tap “Download and open the file a.pdf”", "“下载 ⟦F1⟧ 后用浏览器打开”", "“下载 ⟦F1⟧ 后用浏览器”"),
            ("Tap “Open and print a.pdf”", "“打开并打印 ⟦F1⟧”", "“⟦F1⟧”"),
            ("Tap “Import a.csv and export b.pdf and print c.txt”", "“导入 ⟦F1⟧，导出 ⟦F2⟧，打印 ⟦F3⟧”",
             "“导入 ⟦F1⟧，⟦F2⟧，打印 ⟦F3⟧”"),
            ("Tap “Import a.csv and export b.pdf”", "点按“导入 ⟦F1⟧，⟦F2⟧ 再导出”", "点按“⟦F1⟧ 导入 ⟦F2⟧”"),
            ("Tap “Open and print a.pdf and import b.csv”", "点按“打开 ⟦F1⟧ 并打印，再导入 ⟦F2⟧”", "点按“打开 ⟦F1⟧ 并打印 ⟦F2⟧”"),
            ("Tap “Open and print a.pdf and import b.csv”", "点按“打开和打印 ⟦F1⟧，导入 ⟦F2⟧”", "点按“打开和打印 ⟦F1⟧，⟦F2⟧”"),
            ("Tap “Open and print a.pdf and b.pdf”", "点按“打开 ⟦F1⟧ 和 ⟦F2⟧ 并打印”", "点按“⟦F1⟧ 和 ⟦F2⟧ 并打印”"),
            ("Tap “Download and open a.pdf”", "「⟦F1⟧をダウンロードして開く」", "「⟦F1⟧を開く」")
        ] {
            let files = ScreenFilenames(rows: [(1, source)])
            XCTAssertNotNil(files.restored(good, id: 1), source)
            XCTAssertNotNil(files.unpaired(good), source)
            XCTAssertNil(files.restored(bad, id: 1), source)
            XCTAssertNil(files.unpaired(bad), source)
        }
    }

    func testLastReviewClearsOnlyResolvedLocalFailure() throws {
        let notes = [TranslationResult.amountWarning, TranslationResult.lowConfidenceNote, "其他提示。"]
        for (recovery, issue) in [(LocalRecovery.pack, LocalIssue.pack(.english, .simplifiedChinese) as Error),
                                   (.changeLanguage, TranslationError.systemLanguageUnsupported as Error)] {
            let rows = [ReadingBlock(id: 1, text: "茶", original: "Tea"),
                        ReadingBlock(id: 2, text: "〔未译〕Water", original: "Water", untranslated: true),
                        ReadingBlock(id: 3, text: "〔未译〕Milk", original: "Milk", untranslated: true)]
            let warning = (notes + ["〔未译〕保留了原文。" + issue.localizedDescription]).joined(separator: "\n")
            let value = TranslationResult(original: "Tea\n\nWater\n\nMilk", translated: rows.map(\.text).joined(separator: "\n\n"),
                sourceLanguages: "英语", target: "中文", elapsed: 1, warning: warning, blocks: rows, localRecovery: recovery)
            let partial = try TranslationReview.replacing(in: value, blockID: 2, with: .init(id: 2, text: "水", original: "Water"))
            XCTAssertEqual(partial.localRecovery, recovery)
            XCTAssertTrue(partial.incomplete)
            XCTAssertEqual(partial.warning, warning)
            let done = try TranslationReview.replacing(in: partial, blockID: 3, with: .init(id: 3, text: "牛奶", original: "Milk"))
            XCTAssertNil(done.localRecovery)
            XCTAssertFalse(done.incomplete)
            XCTAssertEqual(done.warning, notes.joined(separator: "\n"))
            XCTAssertEqual(done.readerCopy(original: false), "茶\n\n水\n\n牛奶")
            var quick = partial
            quick.targetNote = "方向提示\n" + warning
            quick.warning = nil
            let last = try TranslationReview.replacing(in: quick, blockID: 3, with: .init(id: 3, text: "牛奶", original: "Milk"))
            XCTAssertNil(last.localRecovery)
            XCTAssertNil(last.warning)
            XCTAssertEqual(last.targetNote, (["方向提示"] + notes).joined(separator: "\n"))
            var unmarked = value
            unmarked.blocks = [rows[0]]
            let stillBlocked = try TranslationReview.replacing(in: unmarked, blockID: 1, with: rows[0])
            XCTAssertEqual(stillBlocked.localRecovery, recovery)
        }
    }

    func testCompoundMenuVerbsStayOutsideLiteralNames() {
        for (input, expected) in [
            ("Tap “Download and open report.pdf”", "Tap “Download and open ⟦F1⟧”"),
            ("点击“打开并打印报告.pdf”", "点击“打开并打印⟦F1⟧”"),
            ("点击“批量导入联系人.csv”继续。", "点击“批量导入⟦F1⟧”继续。"),
            ("Select “Back up contacts.csv” to continue.", "Select “Back up ⟦F1⟧” to continue."),
            ("Tap “Bulk download and then automatically open My Report.pdf”", "Tap “Bulk download and then automatically open ⟦F1⟧”"),
            ("點擊「批次下載並列印報告.pdf」", "點擊「批次下載並列印⟦F1⟧」"),
            ("点击“先下载再打开然后打印月报.pdf”", "点击“先下载再打开然后打印⟦F1⟧”"),
            ("Tap “Download & open Annual Report.pdf”", "Tap “Download & open ⟦F1⟧”"),
            ("Tap “Open Return Policy.pdf”", "Tap “Open ⟦F1⟧”"),
            ("Open “Return Policy.pdf”", "Open “⟦F1⟧”"),
            ("Open “Notes 1.EML”", "Open “⟦F1⟧”"),
            ("“Return Policy.pdf”", "“⟦F1⟧”"),
            ("Tap “Download, then open My Report.pdf”", "Tap “Download, then open ⟦F1⟧”"),
            ("点击“下载后打开报告.pdf”", "点击“下载后打开⟦F1⟧”"),
            ("点击“打开报告.pdf，然后批量导出联系人.csv”", "点击“打开⟦F1⟧，然后批量导出⟦F2⟧”"),
            ("Select “Please back up My Contacts.csv and then open Return Policy.pdf”",
             "Select “Please back up ⟦F1⟧ and then open ⟦F2⟧”"),
            ("Open “Research & Development.pdf”", "Open “⟦F1⟧”"),
            ("Press “Open and print My Report.pdf”", "Press “Open and print ⟦F1⟧”"),
            ("Tap “Import contacts.csv and then back up Notes 1.EML”", "Tap “Import ⟦F1⟧ and then back up ⟦F2⟧”"),
            ("Open “Design and Review Notes.pdf”", "Open “⟦F1⟧”")
        ] {
            let files = ScreenFilenames(rows: [(1, input)])
            XCTAssertEqual(files.input(input, id: 1), expected, input)
            XCTAssertEqual(files.restored(expected, id: 1), input, input)
        }
    }

    func testEachQuotedActionMustSurviveInsideItsOwnLabel() {
        for (source, good, bad) in [
            ("Select “Import contacts.csv” to continue.", "选择“导入 ⟦F1⟧”以继续。", "选择“⟦F1⟧”以继续。"),
            ("点击“打开报告.pdf”继续。", "Click “Open ⟦F1⟧” to continue.", "Click “⟦F1⟧” to continue."),
            ("Tap “Import a.csv and export b.pdf”", "点按“导入 ⟦F1⟧ 和导出 ⟦F2⟧”", "点按“导入 ⟦F1⟧ 和 ⟦F2⟧”"),
            ("Tap “Import a.csv and export b.pdf”", "点按“导入 ⟦F1⟧，导出 ⟦F2⟧”", "点按“⟦F1⟧，导出 ⟦F2⟧”"),
            ("Tap “Import a.csv” and “Export b.pdf”", "点按「导入 ⟦F1⟧」和「导出 ⟦F2⟧」", "点按「导入 ⟦F1⟧」和「⟦F2⟧」"),
            ("Tap “Import a.csv and b.pdf”", "点按“导入 ⟦F1⟧ 和 ⟦F2⟧”", "点按“⟦F1⟧ 和 ⟦F2⟧”"),
            ("Select \"Open a.pdf\"", "「⟦F1⟧を開く」を選択", "「⟦F1⟧」を選択"),
            ("Tap “Download and open report.pdf”", "点按“下载并打开 ⟦F1⟧”", "点按“下载 ⟦F1⟧”"),
            ("点击“打开并打印报告.pdf”", "Tap “Open and print ⟦F1⟧”", "Tap “Open ⟦F1⟧”"),
            ("点击“打开报告.pdf并发送说明.txt”", "Tap “Open ⟦F1⟧ and send ⟦F2⟧”", "Tap “Open ⟦F1⟧ and ⟦F2⟧”"),
            ("Tap “Import a.csv and b.pdf”", "「⟦F1⟧と⟦F2⟧を読み込む」を選択", "「⟦F1⟧と⟦F2⟧」を選択"),
            ("Tap “Import a.csv”", "选择“导入 ⟦F1⟧”", "选择“• 1 ⟦F1⟧”"),
            ("Tap “Batch import a.csv”", "点按“批量导入 ⟦F1⟧”", "点按“批量 ⟦F1⟧”"),
            ("点击“批量导入联系人.csv”", "Tap “Batch import ⟦F1⟧”", "Tap “Batch ⟦F1⟧”"),
            ("Tap “Download and open a.pdf”", "点按“下载后打开 ⟦F1⟧”", "点按“下载并 ⟦F1⟧”"),
            ("Tap “Import a.csv and export b.pdf”", "点按“导入 ⟦F1⟧，再导出 ⟦F2⟧”", "点按“导入 ⟦F1⟧，接着 ⟦F2⟧”"),
            ("Tap “Open a.pdf”\tTap “Save b.pdf”", "点按“打开 ⟦F1⟧”\t点按“保存 ⟦F2⟧”", "点按“打开 ⟦F1⟧”\t点按“⟦F2⟧”")
        ] {
            let files = ScreenFilenames(rows: [(1, source)])
            XCTAssertNotNil(files.restored(good, id: 1), source)
            XCTAssertNotNil(files.unpaired(good), source)
            XCTAssertNil(files.restored(bad, id: 1), bad)
            XCTAssertNil(files.unpaired(bad), bad)
        }
    }

    func testQuotedMenuActionsAreNotPartOfFilenames() throws {
        let cases = [
            ("import contacts.csv", "import ⟦F1⟧"),
            ("Select “Import contacts.csv” to continue.", "Select “Import ⟦F1⟧” to continue."),
            ("点击“打开报告.pdf”继续。", "点击“打开⟦F1⟧”继续。"),
            ("Open “Notes 1.EML”", "Open “⟦F1⟧”"),
            ("Open “Return Policy.pdf”", "Open “⟦F1⟧”"),
            ("The file named ‘Import Log.csv’", "The file named ‘⟦F1⟧’"),
            ("打开“打开方式.pdf”", "打开“⟦F1⟧”"),
            ("Tap “Import from My Contacts.csv”", "Tap “Import from ⟦F1⟧”"),
            ("Select “Import My Contacts.csv and export Notes 1.EML”", "Select “Import ⟦F1⟧ and export ⟦F2⟧”"),
            ("Press “Save a.pdf as New File.pdf”", "Press “Save ⟦F1⟧ as ⟦F2⟧”"),
            ("点击“打开报告.pdf并发送说明.txt”", "点击“打开⟦F1⟧并发送⟦F2⟧”"),
            ("點擊「匯入檔案 1.csv與聯絡人 2.csv」", "點擊「匯入⟦F1⟧與⟦F2⟧」"),
            ("Press \"Save as My Notes 2.tar.gz\"", "Press \"Save as ⟦F1⟧\""),
            ("Click ‘Upload Final Draft.PDF’", "Click ‘Upload ⟦F1⟧’"),
            ("選擇「匯入聯絡人.csv」", "選擇「匯入⟦F1⟧」"),
            ("打开《年度 报告 2.PDF》", "打开《⟦F1⟧》"),
            ("“Import.csv” and “OpenAI Report.pdf”", "“⟦F1⟧” and “⟦F2⟧”"),
            ("Tap “Import contacts.csv and export notes.pdf”", "Tap “Import ⟦F1⟧ and export ⟦F2⟧”")
        ]
        for (input, expected) in cases {
            let files = ScreenFilenames(rows: [(1, input)])
            XCTAssertEqual(files.input(input, id: 1), expected, input)
            XCTAssertEqual(files.restored(expected, id: 1), input, input)
        }
    }

    func testUntaggedFilenameFallbackRequiresTheWordsOfEachRowAndCell() {
        let single = ScreenFilenames(rows: [(1, "import contacts.csv")])
        for bad in ["⟦F1⟧", "• ⟦F1⟧ 123", "⟦F1⟧ ⟦F1⟧", "导入 ⟦F2⟧"] {
            XCTAssertNil(single.unpaired(bad), bad)
        }
        XCTAssertEqual(single.unpaired("导入 ⟦F1⟧"), "导入 contacts.csv")
        XCTAssertEqual(ScreenFilenames(rows: [(5, "contacts.csv")]).unpaired("⟦F1⟧"), "contacts.csv")
        let rows = ScreenFilenames(rows: [(1, "import contacts.csv"), (2, "open notes.pdf")])
        XCTAssertNil(rows.unpaired("导入 ⟦F1⟧\n⟦F2⟧"))
        XCTAssertNil(rows.unpaired("导入 ⟦F1⟧ ⟦F2⟧"))
        XCTAssertNil(rows.unpaired("打开 ⟦F2⟧\n导入 ⟦F1⟧"))
        XCTAssertEqual(rows.unpaired("导入 ⟦F1⟧\n打开 ⟦F2⟧"), "导入 contacts.csv\n打开 notes.pdf")
        let table = ScreenFilenames(rows: [(1, "import contacts.csv\topen notes.pdf")])
        XCTAssertNil(table.unpaired("导入 ⟦F1⟧\t⟦F2⟧"))
        XCTAssertEqual(table.unpaired("导入 ⟦F1⟧\t打开 ⟦F2⟧"), "导入 contacts.csv\t打开 notes.pdf")
    }

    private func quickMenu(_ inputs: [String], reply: @escaping @Sendable (String) -> String) async throws -> TranslationOutput {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        StubURLProtocol.registry.set { request in
            XCTAssertEqual(request.url?.host, "mock.test")
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
            let messages = try XCTUnwrap(root["messages"] as? [[String: String]])
            let response = reply(try XCTUnwrap(messages.last?["content"]))
            return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": response], "finish_reason": "stop"]]]))
        }
        var settings = AppSettings()
        settings.provider = .custom; settings.mode = .quick; settings.source = .english; settings.target = .simplifiedChinese
        settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
        let blocks = inputs.enumerated().map { block($0 + 1, $1, x: 0.1, y: 0.9 - Double($0) * 0.1, width: 0.8) }
        return try await APIClient(session: session).translate(inputs.joined(separator: "\n\n"), settings: settings,
            apiKey: "fixture", fromImageText: true, preserveBlocks: true, readingBlocks: blocks)
    }

    func testQuickFilenameRepliesWithAndWithoutNumbersKeepActionsOrWarn() async throws {
        let input = "import contacts.csv"
        for prefix in ["[1] ", ""] {
            for action in ["导入 ", ""] {
                let answer = try await quickMenu([input]) { request in
                    XCTAssertEqual(request, "[1] import ⟦F1⟧")
                    return prefix + action + "⟦F1⟧"
                }
                let item = try XCTUnwrap(answer.blocks?.first)
                XCTAssertEqual(item.original, input)
                XCTAssertNotNil(item.sourceBox)
                XCTAssertEqual(item.untranslated == true, action.isEmpty)
                XCTAssertEqual(answer.text, action.isEmpty ? input : "导入 contacts.csv")
                XCTAssertEqual(answer.warning?.contains("保留原文") == true, action.isEmpty)
                let cache = TranslationCache()
                await cache.insert(answer, for: "menu")
                let stats = await cache.statistics()
                XCTAssertEqual(stats.count, action.isEmpty ? 0 : 1)
            }
        }
        let source = [input, "open notes.pdf"]
        for bad in ["打开 ⟦F2⟧\n导入 ⟦F1⟧", "导入 ⟦F1⟧ ⟦F2⟧", "导入 ⟦F1⟧\n打开 ⟦F1⟧"] {
            let answer = try await quickMenu(source) { _ in bad }
            XCTAssertNotNil(answer.warning)
            XCTAssertTrue(answer.blocks?.last?.untranslated == true)
            XCTAssertEqual(answer.blocks?.last?.text, source[1])
            XCTAssertFalse(answer.text.contains("⟦"))
        }
        let partial = try await quickMenu(source) { _ in "导入 ⟦F1⟧\n⟦F2⟧" }
        XCTAssertEqual(partial.blocks?.map(\.untranslated), [nil, true])
        XCTAssertEqual(partial.text, "导入 contacts.csv\n\nopen notes.pdf")
        let ordered = try await quickMenu(source) { _ in "导入 ⟦F1⟧\n打开 ⟦F2⟧" }
        XCTAssertNil(ordered.warning)
        XCTAssertEqual(ordered.text, "导入 contacts.csv\n\n打开 notes.pdf")
    }

    func testQuickFilenameFailureSurvivesUnnumberedRetryAndOtherPlainChunks() async throws {
        for retry in ["⟦F1⟧", "导入 ⟦F1⟧"] {
            let calls = Requests()
            let output = try await quickMenu(["menu", "import contacts.csv"]) { request in
                calls.add(request)
                return request.contains("menu") ? "[1] 菜单\n[2] ⟦F1⟧" : retry
            }
            XCTAssertEqual(calls.all, ["[1] menu\n[2] import ⟦F1⟧", "[1] import ⟦F1⟧"])
            XCTAssertEqual(output.warning != nil, retry == "⟦F1⟧")
            XCTAssertEqual(output.blocks?.last?.untranslated == true, retry == "⟦F1⟧")
            XCTAssertEqual(output.text, retry == "⟦F1⟧" ? "菜单\n\nimport contacts.csv" : "菜单\n\n导入 contacts.csv")
        }
        let long = String(repeating: "Welcome ", count: 520)
        let output = try await quickMenu([long, "import contacts.csv"]) { request in
            request.contains("Welcome") ? "欢迎" : "[1] ⟦F1⟧"
        }
        XCTAssertEqual(output.blocks?.map(\.id), [1, 2])
        XCTAssertEqual(output.blocks?.map(\.untranslated), [nil, true])
        XCTAssertNotNil(output.warning)
        XCTAssertEqual(output.text, "欢迎\n\nimport contacts.csv")
    }

    func testFilenameStreamNeverExposesASplitSlot() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let previews = Requests()
        StubURLProtocol.registry.set { _ in
            let parts = [#"{\"blocks\":[{\"id\":1,\"text\":\"导入 ⟦F"#, #"1⟧\"}]}"#]
            let lines = parts.map { #"data: {"choices":[{"delta":{"content":""# + $0 + #""}}]}"# }
            return (200, Data((lines + ["data: [DONE]", ""]).joined(separator: "\n\n").utf8))
        }
        var settings = AppSettings()
        settings.provider = .custom; settings.mode = .professional; settings.source = .english; settings.target = .simplifiedChinese
        settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
        let input = "import contacts.csv"
        let output = try await APIClient(session: session).translate(input, settings: settings, apiKey: "fixture",
            preserveBlocks: true, readingBlocks: [.init(id: 1, text: input)], onPartial: { previews.add($0) })
        XCTAssertEqual(output.text, "导入 contacts.csv")
        XCTAssertFalse(previews.all.isEmpty)
        XCTAssertTrue(previews.all.allSatisfy { output.text.hasPrefix($0) })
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
        if let screen = layout.screen { return screen.pieces.map { .init(original: $0.original, translation: $0.text) } }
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

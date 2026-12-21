import XCTest
#if canImport(ScreenTranslate)
@testable import ScreenTranslate
#else
@testable import ScreenTranslateCore
#endif

final class StepOneTests: XCTestCase {
    func testPassthroughKeepsPriceTimeWhitespaceAndConditions() throws {
        let keep = [" ", "✨", "※——", "１２３", "8:00~22:00", "￥1,200", "660円", "1,690 日元", "300 JPY"]
        let words = ["仅限 100", "120 元起", "含税", "税抜 20円", "税込", "不得", "不可", "8:00 以降"]
        let input = (keep + words + [words[0]]).joined(separator: "\n")
        let plan = LocalTranslationPlan(input)
        XCTAssertEqual(plan.requests.map(\.text), words)
        XCTAssertEqual(try plan.restored(Dictionary(uniqueKeysWithValues: plan.requests.map { ($0.index, "译") })),
                       (keep + Array(repeating: "译", count: words.count + 1)).joined(separator: "\n"))
        let table = LocalImageTranslationPlan([.init(id: 73, text: "\tお茶\t\t  \t8:00~22:00\t660円\tお茶\t含税\t", kind: .tableRow)])
        XCTAssertEqual(table.requests.map(\.text), ["お茶", "含税"])
        let answers = Dictionary(uniqueKeysWithValues: table.requests.map { ($0.index, $0.text == "お茶" ? "茶" : "税") })
        XCTAssertEqual(try table.restored(answers).first?.text, "\t茶\t\t  \t8:00~22:00\t660円\t茶\t税\t")
    }

    func testDecorativeKanaAloneDoesNotDecideJapanese() {
        XCTAssertNotEqual(LanguageIdentification.quickSource("茶の店", enabled: TargetLanguage.allCases), .japanese)
    }

    func testThreeModulesAreIndependentOfAILayoutAndOverlay() {
        for mode in TranslationMode.allCases {
            var s = AppSettings()
            s.mode = mode
            XCTAssertEqual(s.actionModule(hasAIKey: false).module, .quick)
            for module in AppModule.allCases {
                s.lastModule = module
                s.imageOverlay = false
                XCTAssertEqual(s.actionModule(hasAIKey: true).module, module)
                let decision = s.actionModule(hasAIKey: false)
                XCTAssertEqual(decision.module, module == .ai ? .quick : module)
                XCTAssertEqual(decision.note != nil, module == .ai)
            }
        }
    }
}

extension StepOneTests {
    func testTextImageFallbackDependsOnEngineAndKey() {
        var settings = AppSettings()
        settings.lastModule = .image
        for engine in ImageEngine.allCases {
            settings.imageEngine = engine
            for hasKey in [false, true] {
                let route = settings.textAction(hasAIKey: hasKey)
                XCTAssertEqual(route.module, hasKey && engine == .ai ? .ai : .quick)
                XCTAssertTrue(route.note?.contains("文字") == true)
            }
        }
    }

    func testExternalLabelsManualChoiceAndDisabledLanguage() throws {
        var s = AppSettings()
        let mixed = String(repeating: "首页\n收藏\n搜索\n返回\n", count: 12) + "ご注文を確認してください。"
        XCTAssertEqual(LanguageIdentification.quickSource(mixed, enabled: s.enabledLanguages, origin: .external), .japanese)
        XCTAssertNotEqual(LanguageIdentification.quickSource("親子丼\n牛丼\n天丼", enabled: s.enabledLanguages, origin: .external), .simplifiedChinese)
        s.smartTarget = true
        s.source = .init(target: .english)
        XCTAssertEqual(s.resolvingTarget(for: mixed, origin: .external).settings.source, s.source)
        s.enabledLanguages = [.simplifiedChinese, .english]
        s.source = .automatic
        XCTAssertThrowsError(try LocalLanguage.resolve(mixed, settings: s, origin: .external))
        s.source = .init(target: .japanese)
        XCTAssertThrowsError(try LocalLanguage.resolve("茶", settings: s, origin: .external))
    }

    @MainActor
    func testInterruptedBatchPreservesGoodIDsAndRetriesOnlyMissing() async throws {
        let work = LocalWork("menu", blocks: [.init(id: 90, text: "Tea\t\tCoffee\t100円\tTea\tCake", kind: .tableRow)])
        var singles = [String]()
        let first = try await work.run(batch: { rows, accept in
            XCTAssertEqual(rows.map(\.text), ["Tea", "Coffee", "Cake"])
            accept(rows[2].index, "糕")
            accept(rows[2].index, "忽略")
            accept(777, "忽略")
            accept(rows[0].index, "  ")
            throw URLError(.badServerResponse)
        }, single: { row in
            singles.append(row.text)
            if row.text == "Coffee" { throw URLError(.timedOut) }
            return "茶"
        })
        XCTAssertEqual(singles, ["Tea", "Coffee"])
        XCTAssertEqual(first.retries, 2)
        XCTAssertEqual(first.failures, 1)
        XCTAssertEqual(first.output.blocks?.first?.untranslated, true)
        XCTAssertEqual(first.output.blocks?.first?.original, "Tea\t\tCoffee\t100円\tTea\tCake")
        XCTAssertEqual(first.output.text, "茶\t\t〔未译〕Coffee\t100円\t茶\t糕")
        let cache = TranslationCache()
        await cache.insert(first.output, for: "partial")
        let stats = await cache.statistics()
        XCTAssertEqual(stats.count, 0)
        let next = try await work.run(previous: first.output.blocks, batch: { rows, accept in
            XCTAssertEqual(rows.map(\.text), ["Coffee"])
            accept(rows[0].index, "咖啡")
        }, single: { _ in XCTFail(); return "" })
        XCTAssertEqual(next.output.text, "茶\t\t咖啡\t100円\t茶\t糕")
        XCTAssertEqual(next.failures, 0)
        XCTAssertNil(next.output.blocks?.first?.untranslated)
    }

    @MainActor
    func testNoRetryOnCancelOrUnsupportedAndPlainTextRestores() async throws {
        let work = LocalWork("A\nB\n\nA\n123", blocks: nil)
        for reason: Error in [CancellationError(), TranslationError.systemLanguageUnsupported] {
            do {
                _ = try await work.run(batch: { _, _ in throw reason }, single: { _ in XCTFail(); return "" })
                XCTFail()
            } catch { XCTAssertTrue(error is CancellationError || (error as? TranslationError) == .systemLanguageUnsupported) }
        }
        let partial = try await work.run(batch: { rows, accept in accept(rows[0].index, "甲") }, single: { _ in " " })
        XCTAssertEqual(partial.output.text, "甲\n〔未译〕B\n\n甲\n123")
        let corrected = try await work.run(previous: partial.output.blocks, batch: { rows, accept in
            XCTAssertEqual(rows.map(\.text), ["B"])
            accept(rows[0].index, "乙")
        }, single: { _ in XCTFail(); return "" })
        XCTAssertEqual(corrected.output.text, "甲\n乙\n\n甲\n123")
    }

    func testLegacyBlockAndCacheIdentity() throws {
        let old = try JSONDecoder().decode(ReadingBlock.self, from: Data(#"{"id":7,"text":"茶","kind":"paragraph"}"#.utf8))
        XCTAssertNil(old.untranslated)
        var settings = AppSettings()
        func key(_ image: Bool) throws -> String {
            try TranslationCache.key(text: "Tea", settings: settings, apiKey: "", readingBlocks: nil, fromImageText: image, engine: "AppleTranslation")
        }
        let first = try key(true)
        XCTAssertNotEqual(try key(false), first)
        settings.mode = .visual
        XCTAssertNotEqual(try key(true), first)
    }
}

extension StepOneTests {
    @MainActor
    func testCancelledAfterFirstReplyDoesNotRunSingleOrPublish() async {
        let task = Task { @MainActor in
            try await LocalWork("A\nB", blocks: nil).run(batch: { rows, accept in
                accept(rows[0].index, "甲")
                withUnsafeCurrentTask { $0?.cancel() }
            }, single: { _ in XCTFail("Cancelled requests must never start another call"); return "" })
        }
        do { _ = try await task.value; XCTFail("No completed result after cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    @MainActor
    func testNumericOnlyNeverStartsSessionAndLateUnsupportedStopsSingles() async throws {
        let input = "\t¥1,200\t\t450 yen\r\n8:00~22:00\n　\n—"
        let value = try await LocalWork(input, blocks: nil).run(batch: { _, _ in XCTFail() }, single: { _ in XCTFail(); return "" })
        XCTAssertEqual(value.output.text, input)
        let text = LocalWork("Tea\nCake\nCoffee", blocks: nil)
        let partial = try await text.run(batch: { rows, accept in
            accept(rows[1].index, "蛋糕")
            throw TranslationError.systemLanguageUnsupported
        }, single: { _ in XCTFail(); return "" })
        XCTAssertEqual(partial.successes, 1)
        XCTAssertEqual(partial.retries, 0)
        XCTAssertEqual(partial.failures, 2)
        XCTAssertEqual(partial.output.text, "〔未译〕Tea\n蛋糕\n〔未译〕Coffee")
    }
}

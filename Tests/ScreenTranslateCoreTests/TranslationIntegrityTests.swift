import XCTest
#if canImport(ScreenTranslate)
@testable import ScreenTranslate
#else
@testable import ScreenTranslateCore
#endif

/// All provider responses use the project's URLProtocol stub. No live credentials.
final class TranslationIntegrityTests: XCTestCase {
    private let captionExamples = [
        ("パスワードをお忘れの方", "Forgot password", "忘记密码"),
        ("詳細はこちら", "See details", "查看详情"),
        ("お会計", "Bill", "结账")
    ]

    @MainActor func testBilingualCaptionsWithOneRecognizedLabelKeepBothLocalReplies() async throws {
        let rows = captionExamples.map { "\($0.0) / \($0.1)" }
        let blocks = rows.enumerated().map { ReadingBlock(id: $0.offset + 1, text: $0.element) }
        let work = LocalWork(rows.joined(separator: "\n"), blocks: blocks)
        let plan = ChineseScreen(rows: work.pending(nil), japaneseContext: true)
        XCTAssertEqual(plan.groups[.japanese]?.map(\.text), captionExamples.map { $0.0 })
        XCTAssertEqual(plan.groups[.english]?.map(\.text), captionExamples.map { $0.1 })
        let words = Dictionary(uniqueKeysWithValues: captionExamples.flatMap { [($0.0, $0.2), ($0.1, $0.2)] })
        var replies = [Int: String]()
        for part in plan.groups.values.flatMap({ $0 }) {
            replies[part.index] = try XCTUnwrap(words[part.text])
        }
        let joined = plan.joined(replies)
        let result = try await work.run(retryMissing: false, checkChinese: true, partial: plan.partial(replies),
            batch: { requests, accept in
                for row in requests { if let value = joined[row.index] { accept(row.index, value) } }
            }, single: { _ in XCTFail("Unexpected retry"); return "" })
        XCTAssertEqual(result.failures, 0)
        XCTAssertNil(result.warning)
        XCTAssertEqual(result.output.blocks?.map(\.text), captionExamples.map { "\($0.2) / \($0.2)" })
        for part in plan.groups.values.flatMap({ $0 }) {
            var incomplete = replies
            incomplete[part.index] = nil
            XCTAssertEqual(plan.partial(incomplete).count, 1, part.text)
            XCTAssertEqual(plan.joined(incomplete).count, 2, part.text)
            incomplete[part.index] = part.text
            XCTAssertEqual(plan.joined(incomplete).count, 2, part.text)
        }
    }

    func testPartialLabelVocabularyDoesNotTurnOneCaptionIntoTwoCommands() {
        // Include captions outside the synonym table, with only the English
        // or only the Japanese part known. A table addition must not split them.
        let more = [("本日のデザート", "Desserts", "今日甜点"), ("デザート", "Sweet treats", "甜品"),
                    ("くわしくはこちら", "See details", "详情请见这里"), ("お会計", "Your bill", "您的账单")]
        for (jp, en, zh) in captionExamples + more {
            for source in ["\(jp) / \(en)", "\(en)／\(jp)", "\(jp)/\(en.uppercased())", "\(jp)・\(en)"] {
                for answer in [zh, "\(zh) / \(zh)"] {
                    XCTAssertFalse(ChineseScreen.untranslated(source, answer), "\(source) → \(answer)")
                    let row = ReadingBlock(id: 1, text: answer, original: source)
                    XCTAssertEqual(APIClient.checkedChinese([row]), [row], source)
                }
                XCTAssertTrue(ChineseScreen.untranslated(source, "\(jp) / \(zh)"), source)
                XCTAssertTrue(ChineseScreen.untranslated(source, "\(zh) / \(en)"), source)
            }
        }
        XCTAssertFalse(ChineseScreen.untranslated("パスワードをお忘れの方 / Forgot password?", "忘记密码？"))
        for (source, a, b) in [("注文する / Upload", "订单", "上传"), ("キャンセル / Coffee", "取消", "咖啡"),
                               ("ログイン / Bill", "登录", "结账"), ("お会計 / See details", "结账", "查看详情"),
                               ("詳細はこちら / Forgot password", "查看详情", "忘记密码"),
                               ("パスワードをお忘れの方 / See details", "忘记密码", "查看详情"),
                               ("詳細はこちら / Bill", "查看详情", "结账"),
                               ("お会計 / Bill / Upload", "结账", "上传")] {
            XCTAssertFalse(ChineseScreen.untranslated(source, "\(a) / \(b)"), source)
            for missing in [a, b] {
                XCTAssertTrue(ChineseScreen.untranslated(source, missing), source)
                XCTAssertTrue(ChineseScreen.untranslated(source, "\(missing) / \(missing)"), source)
            }
        }
    }

    func testPastedBilingualCaptionsKeepPerLineCoverage() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        var settings = AppSettings()
        settings.provider = .custom
        settings.configuration.baseURL = "https://mock.test/v1"
        settings.configuration.model = "fixture"
        settings.mode = .quick
        settings.source = .automatic
        settings.target = .simplifiedChinese
        let rows = captionExamples.map { "\($0.0) / \($0.1)" }
        let all = rows.joined(separator: "\n")
        var cases = zip(rows, captionExamples).map { ($0.0, $0.1.2, true) }
        cases.append((all, "忘记密码\n查看详情\n结账", true))
        cases.append((all, "忘记密码 / 忘记密码\n查看详情 / 查看详情\n结账 / 结账", true))
        cases.append((all, "忘记密码\n查看详情\n结账 / Bill", false))
        cases.append((all + "\n注文する / Upload", "忘记密码\n查看详情\n结账\n订单 / 订单", false))
        for (source, response, complete) in cases {
            let calls = RequestCounter()
            StubURLProtocol.registry.set { request in
                calls.increment()
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String:Any])
                let messages = try XCTUnwrap(body["messages"] as? [[String:String]])
                XCTAssertEqual(messages.last?["content"], source)
                let reply = ["choices": [["message": ["content": response], "finish_reason": "stop"]]]
                return (200, try JSONSerialization.data(withJSONObject: reply))
            }
            do {
                let output = try await APIClient(session: session).translate(source, settings: settings, apiKey: "stub")
                XCTAssertTrue(complete, source)
                XCTAssertEqual(output.text, response)
                XCTAssertNil(output.warning)
            } catch TranslationError.unexpectedLanguage {
                XCTAssertFalse(complete, source)
            }
            XCTAssertEqual(calls.value, 1)
        }
    }

    @MainActor func testBilingualButtonsKeepBothLocalTranslationsAndRequireEachReply() async throws {
        let labels = ["購入手続きへ / Checkout", "詳細を見る/ View details"]
        let blocks = labels.enumerated().map { ReadingBlock(id: $0.offset + 1, text: $0.element) }
        let work = LocalWork(labels.joined(separator: "\n"), blocks: blocks)
        let plan = ChineseScreen(rows: work.pending(nil), japaneseContext: true)
        let dictionary = ["購入手続きへ":"去结算", "Checkout":"去结算", "詳細を見る":"查看详情", "View details":"查看详情"]
        XCTAssertEqual(plan.groups[.japanese]?.map(\.text), ["購入手続きへ","詳細を見る"])
        XCTAssertEqual(plan.groups[.english]?.map(\.text), ["Checkout","View details"])
        var answers = [Int:String]()
        for part in plan.groups.values.flatMap({ $0 }) {
            answers[part.index] = try XCTUnwrap(dictionary[part.text])
        }
        let joined = plan.joined(answers)
        let result = try await work.run(retryMissing: false, checkChinese: true, partial: plan.partial(answers),
            batch: { requests, accept in
                for row in requests { if let answer = joined[row.index] { accept(row.index, answer) } }
            }, single: { _ in XCTFail("Unexpected retry"); return "" })
        XCTAssertEqual(result.failures, 0)
        XCTAssertNil(result.warning)
        XCTAssertEqual(result.output.blocks?.map(\.text), ["去结算 / 去结算", "查看详情/ 查看详情"])
        for part in plan.groups.values.flatMap({ $0 }) {
            var damaged = answers
            damaged[part.index] = nil
            XCTAssertEqual(plan.partial(damaged).count, 1)
            XCTAssertEqual(plan.joined(damaged).count, 1)
            damaged[part.index] = part.text
            XCTAssertEqual(plan.joined(damaged).count, 1)
        }
    }

    func testEquivalentButtonsDoNotMaskAnIndependentOperation() {
        XCTAssertFalse(ChineseScreen.untranslated("ログイン状態を保持する/ Keep me signed in", "保持登录"))
        XCTAssertFalse(ChineseScreen.untranslated("パスワードを忘れた場合 / Forgot password?", "忘记密码"))
        for (jp,en,zh) in [("購入手続きへ","Checkout","去结算"), ("詳細を見る","View details","查看详情"),
                           ("レジに進む","Proceed to checkout","前往结账"), ("詳細を表示","See details","查看详细信息"),
                           ("チケットを表示","View tickets","查看车票")] {
            for source in ["\(jp) / \(en)", "\(en)／\(jp)", "\(jp)/ \(en.uppercased())", "\(jp)・\(en)"] {
                for answer in [zh, "\(zh) / \(zh)"] {
                    XCTAssertFalse(ChineseScreen.untranslated(source, answer), source)
                    let row = ReadingBlock(id: 1, text: answer, original: source)
                    XCTAssertEqual(APIClient.checkedChinese([row]), [row], source)
                }
                XCTAssertTrue(ChineseScreen.untranslated(source, "\(zh) / \(en)"), source)
                XCTAssertTrue(ChineseScreen.untranslated(source, "\(jp) / \(zh)"), source)
            }
        }
        for (jp,en,a,b) in [("注文する","Upload","订单","上传"), ("詳細を見る","Checkout","查看详情","去结算"),
                            ("購入手続きへ","View details","结账","查看详细信息"),
                            ("詳細を見る","View tickets","查看详情","查看车票")] {
            for source in ["\(jp) / \(en)", "\(en)／\(jp)", "\(jp) \(en)"] {
                XCTAssertFalse(ChineseScreen.untranslated(source, "\(a) / \(b)"), source)
                for repeated in [a,b] {
                    XCTAssertTrue(ChineseScreen.untranslated(source, repeated), source)
                    XCTAssertTrue(ChineseScreen.untranslated(source, "\(repeated) / \(repeated)"), source)
                }
            }
        }
        let list = "購入手続きへ / Checkout / Upload"
        XCTAssertTrue(ChineseScreen.untranslated(list, "去结算 / 去结算"))
        XCTAssertFalse(ChineseScreen.untranslated(list, "去结算 / 上传"))
    }

    func testPastedShoppingAndTransitLinesCheckButtonsIndividually() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        var settings = AppSettings()
        settings.provider = .custom
        settings.configuration.baseURL = "https://mock.test/v1"
        settings.configuration.model = "fixture"
        settings.mode = .quick
        settings.source = .automatic
        settings.target = .simplifiedChinese
        for (button,answer,complete) in [("購入手続きへ / Checkout","去结算",true),
                                         ("詳細を見る/ View details","查看详情",true),
                                         ("購入手続きへ / Checkout","去结算 / Checkout",false),
                                         ("注文する / Upload","订单 / 订单",false),
                                         ("購入手続きへ / View details","去结算",false)] {
            let original = "数量  2  在庫  7\n\n" + button
            let translated = "数量 2 库存 7\n" + answer
            let calls = RequestCounter()
            StubURLProtocol.registry.set { request in
                calls.increment()
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String:Any])
                let messages = try XCTUnwrap(body["messages"] as? [[String:String]])
                XCTAssertEqual(messages.last?["content"], original)
                let reply = ["choices": [["message": ["content": translated], "finish_reason": "stop"]]]
                return (200, try JSONSerialization.data(withJSONObject: reply))
            }
            do {
                let output = try await APIClient(session: session).translate(original, settings: settings, apiKey: "stub")
                XCTAssertTrue(complete, button)
                XCTAssertEqual(output.text, translated)
                XCTAssertNil(output.warning)
            } catch TranslationError.unexpectedLanguage {
                XCTAssertFalse(complete, button)
            }
            XCTAssertEqual(calls.value, 1)
        }
    }

    @MainActor func testMenuCaptionsKeepBothLocalRepliesWithoutAProductList() async throws {
        // The first three rows use the OCR spacing of JapaneseIntegrationTests.menuImage.
        let pairs = [("ランチメニュー", "Lunch menu", "午餐菜单"), ("コーヒー", "Coffee", "咖啡"),
                     ("紅茶", "Tea", "红茶"), ("カプチーノ", "Cappuccino", "卡布奇诺"),
                     ("パンケーキ", "Pancakes", "松饼")]
        let source = ["ランチメニュー/ Lunch menu", "コーヒー/Coffee", "紅茶/Tea",
                      "Cappuccino ／ カプチーノ", "パンケーキ・Pancakes"]
        let rows = source.enumerated().map { ReadingBlock(id: $0.offset + 1, text: $0.element) }
        let work = LocalWork(source.joined(separator: "\n"), blocks: rows)
        let plan = ChineseScreen(rows: work.pending(nil), japaneseContext: true)
        let dictionary = Dictionary(uniqueKeysWithValues: pairs.flatMap { [($0.0, $0.2), ($0.1, $0.2)] })
        var replies = [Int: String]()
        for row in plan.groups.values.flatMap({ $0 }) {
            replies[row.index] = try XCTUnwrap(dictionary[row.text], row.text)
        }
        let coffee = try XCTUnwrap(plan.groups[.english]?.first { $0.text == "Coffee" }?.index)
        let coffeeRow = try XCTUnwrap(work.pending(nil).first { $0.text == source[1] }?.index)
        let joined = plan.joined(replies)
        let result = try await work.run(retryMissing: false, checkChinese: true, partial: plan.partial(replies),
            batch: { requests, accept in
                for row in requests { if let answer = joined[row.index] { accept(row.index, answer) } }
            }, single: { _ in XCTFail("Unexpected retry"); return "" })
        XCTAssertEqual(result.failures, 0)
        XCTAssertNil(result.warning)
        XCTAssertEqual(result.output.blocks?.map(\.text),
                       ["午餐菜单/ 午餐菜单", "咖啡/咖啡", "红茶/红茶", "卡布奇诺 ／ 卡布奇诺", "松饼・松饼"])
        replies[coffee] = nil
        XCTAssertNil(plan.joined(replies)[coffeeRow])
        XCTAssertEqual(plan.partial(replies)[coffeeRow]?.text, "咖啡/〔未译〕Coffee")
        replies[coffee] = "Coffee"
        XCTAssertNil(plan.joined(replies)[coffeeRow])
        for (jp, en, zh) in pairs {
            for label in ["\(jp)/\(en)", "\(en) ／ \(jp)", "\(jp)・\(en)"] {
                XCTAssertFalse(ChineseScreen.untranslated(label, zh), label)
                XCTAssertFalse(ChineseScreen.untranslated(label, "\(zh) / \(zh)"), label)
                XCTAssertTrue(ChineseScreen.untranslated(label, "\(zh) / \(en)"), label)
            }
        }
        for (source, repeated) in [("注文する / Upload", "订单"), ("ログイン / Download", "登录"),
                                   ("コーヒー / Delete", "咖啡"), ("キャンセル / Coffee", "取消"),
                                   ("予約について / Track order", "预订"), ("コーヒー / Coffee / Upload", "咖啡")] {
            XCTAssertTrue(ChineseScreen.untranslated(source, repeated), source)
            XCTAssertTrue(ChineseScreen.untranslated(source, repeated + " / " + repeated), source)
        }
    }

    func testMergedAndRepeatedMenuLabelsSurviveNumberedAndPlainReplies() async throws {
        let labels = ["ランチメニュー/ Lunch menu", "コーヒー/Coffee", "紅茶/Tea"]
        let rows = labels.enumerated().map { ReadingBlock(id: $0.offset + 1, text: $0.element) }
        for tagged in [true, false] {
            for split in [true, false] {
                let answers = ["午餐菜单","咖啡","红茶"].map { split ? "\($0) / \($0)" : $0 }
                let body = answers.enumerated().map { tagged ? "[\($0.offset + 1)] \($0.element)" : $0.element }
                let (out, calls) = try await concise(rows, replies: [body.joined(separator: "\n")])
                XCTAssertEqual(calls, 1)
                XCTAssertNil(out.warning)
                XCTAssertFalse(out.unverifiedCoverage)
                XCTAssertEqual(out.text, answers.joined(separator: tagged ? "\n\n" : "\n"))
                XCTAssertEqual(out.blocks?.filter { $0.untranslated == true }.count ?? 0, 0)
                let cache = TranslationCache()
                await cache.insert(out, for: "bilingual")
                let cached = await cache.value(for: "bilingual")
                XCTAssertEqual(cached?.text, out.text)
            }
        }
    }

    func testNumberReviewAndMissingLineHaveIndependentCompletionStates() async throws {
        let rows = [ReadingBlock(id: 1, text: "Coffee 450 yen"), ReadingBlock(id: 2, text: "Tea 300 yen")]
        let (out, calls) = try await concise(rows, replies: ["[1] 咖啡 45 日元\n[2]", "[1]"])
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(out.unverifiedCoverage)
        XCTAssertEqual(out.blocks?.map(\.missingLine), [nil,true])
        XCTAssertEqual(out.blocks?.map(\.checkNumbers), [true,nil])
        let initial = TranslationResult(original: rows.map(\.text).joined(separator: "\n\n"), translated: out.text,
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0, warning: out.warning,
            blocks: out.blocks, sourceChoice: .automatic, targetChoice: .simplifiedChinese,
            unverifiedCoverage: out.unverifiedCoverage)
        let price = ReadingBlock(id: 1, text: "咖啡 460 日元", original: "Coffee 460 yen")
        let tea = ReadingBlock(id: 2, text: "茶 300 日元", original: "Tea 300 yen")
        for edits in [[price, tea], [tea, price]] {
            let partial = try TranslationReview.replacing(in: initial, blockID: edits[0].id, with: edits[0])
            XCTAssertTrue(partial.incomplete)
            XCTAssertEqual(partial.hasMissingRows, edits[0].id == 1)
            XCTAssertEqual(partial.unverifiedCoverage == true, edits[0].id == 2)
            XCTAssertEqual(partial.warning, edits[0].id == 1 ? NumberedLines.missingWarning(for: partial.blocks ?? [])
                                                           : ProfessionalLayout.numberMismatchWarning(for: partial.blocks ?? []))
            let restored = try JSONDecoder().decode(TranslationResult.self, from: JSONEncoder().encode(partial))
            let fixed = try TranslationReview.replacing(in: restored, blockID: edits[1].id, with: edits[1])
            XCTAssertFalse(fixed.incomplete)
            XCTAssertNil(fixed.unverifiedCoverage)
            XCTAssertNil(fixed.warning)
            XCTAssertEqual(fixed.original, "Coffee 460 yen\n\nTea 300 yen")
            XCTAssertEqual(fixed.translated, "咖啡 460 日元\n\n茶 300 日元")
        }
        // An independent, unverified mapping must not be cleared by filling a gap.
        var unknown = initial
        unknown.blocks?[0] = price
        let held = try TranslationReview.replacing(in: unknown, blockID: 2, with: tea)
        XCTAssertFalse(held.hasMissingRows)
        XCTAssertTrue(held.incomplete)
        XCTAssertEqual(held.unverifiedCoverage, true)
    }

    func testAmbiguousPricePlaceholdersNeedEveryRowReviewedBeforeSaving() async throws {
        let rows = [ReadingBlock(id: 1, text: "Coffee 450 yen"), ReadingBlock(id: 2, text: "Tea 300 yen")]
        let (out, calls) = try await concise(rows, replies: ["[2] 茶 300 日元\n[1] 咖啡 45 日元"])
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(out.blocks?.map(\.missingLine), [true, true])
        XCTAssertEqual(out.blocks?.map(\.checkNumbers), [nil, nil])
        let cache = TranslationCache()
        await cache.insert(out, for: "pending")
        let cached = await cache.value(for: "pending")
        XCTAssertNil(cached)
        let initial = TranslationResult(original: rows.map(\.text).joined(separator: "\n\n"), translated: out.text,
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0, warning: out.warning,
            blocks: out.blocks, unverifiedCoverage: out.unverifiedCoverage ? true : nil)
        let first = try TranslationReview.replacing(in: initial, blockID: 1,
            with: .init(id: 1, text: "咖啡 460 日元", original: "Coffee 460 yen"))
        XCTAssertTrue(first.incomplete)
        let final = try TranslationReview.replacing(in: first, blockID: 2,
            with: .init(id: 2, text: "茶 300 日元", original: "Tea 300 yen"))
        XCTAssertFalse(final.incomplete)
        XCTAssertNil(final.warning)
        XCTAssertEqual(final.translated, "咖啡 460 日元\n\n茶 300 日元")
    }

    func testNumberedPricesStayUnverifiedAfterAssemblyAndGapRepair() async throws {
        let rows = [ReadingBlock(id: 1, text: "Coffee 450 yen"), ReadingBlock(id: 2, text: "Tea 300 yen")]
        for (replies, ids) in [
            (["[1] 咖啡 300 日元\n[2] 茶 450 日元"], [1,2]),
            (["[1] 咖啡 450 日元\n[2] 茶"], [2]),
            (["[1] 咖啡 450 日元\n[2]", "[1] 茶 30 日元"], [2]),
            (["[1] 咖啡 450 日元\n[2]", "[1] 茶 300 日元"], []),
            (["[1] 咖啡 450 日元\n[2] 茶 300 日元"], [])
        ] {
            let (out, calls) = try await concise(rows, replies: replies)
            XCTAssertEqual(calls, replies.count)
            XCTAssertEqual(out.unverifiedCoverage, !ids.isEmpty)
            XCTAssertEqual(out.blocks?.filter { $0.checkNumbers == true }.map(\.id), ids)
            XCTAssertEqual(out.warning, ProfessionalLayout.numberMismatchWarning(for: out.blocks ?? []))
            let cache = TranslationCache()
            await cache.insert(out, for: "prices")
            let cached = await cache.value(for: "prices")
            XCTAssertEqual(cached != nil, ids.isEmpty)
        }
        let table = [ReadingBlock(id: 1, text: "Tea\t2\t300", kind: .tableRow)]
        let (out, _) = try await concise(table, replies: ["[1] 茶\t300\t2"])
        XCTAssertTrue(out.unverifiedCoverage)
        XCTAssertEqual(out.blocks?.first?.checkNumbers, true)
    }

    func testPlainChunkCannotEraseNumberMismatchInTaggedChunk() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let calls = RequestCounter()
        StubURLProtocol.registry.set { request in
            calls.increment()
            let first = String(decoding: requestBody(request), as: UTF8.self).contains("Coffee 450")
            let text = first ? "[1] 咖啡 45 日元" : "茶 300 日元"
            let body = ["choices": [["message": ["content": text], "finish_reason": "stop"]]]
            return (200, try JSONSerialization.data(withJSONObject: body))
        }
        var settings = AppSettings()
        settings.provider = .custom
        settings.configuration.baseURL = "https://mock.test/v1"
        settings.configuration.model = "fixture"
        settings.mode = .quick
        settings.source = .english
        settings.target = .simplifiedChinese
        let rows = ["Coffee 450 yen","Tea 300 yen"].enumerated().map {
            ReadingBlock(id: $0.offset + 1, text: $0.element + String(repeating: " description", count: 180))
        }
        let out = try await APIClient(session: session).translate(rows.map(\.text).joined(separator: "\n\n"),
            settings: settings, apiKey: "stub", fromImageText: true, preserveBlocks: true, readingBlocks: rows)
        XCTAssertEqual(calls.value, 2)
        XCTAssertTrue(out.unverifiedCoverage)
        XCTAssertEqual(out.blocks?.map(\.checkNumbers), [true, nil])
        XCTAssertEqual(out.blocks?.map(\.text), ["咖啡 45 日元", "茶 300 日元"])
        XCTAssertTrue(out.warning?.contains("第 1 段") == true)
    }

    @MainActor func testLocalDessertsAndUploadUseTheSameCoverageAsWholeCells() async throws {
        let source = ["デザート / Desserts", "注文する / Upload"]
        let rows = source.enumerated().map { ReadingBlock(id: $0.offset + 1, text: $0.element) }
        let work = LocalWork(source.joined(separator: "\n"), blocks: rows)
        let plan = ChineseScreen(rows: work.pending(nil), japaneseContext: true)
        for (order, upload, valid) in [("订单","订单",false), ("上传","上传",false), ("订单","其他说明",false),
                                      ("下单","上传",true), ("订购","上载",true)] {
            let answers = ["デザート":"甜点", "Desserts":"甜点", "注文する":order, "Upload":upload]
            var replies: [Int:String] = [:]
            for requests in plan.groups.values {
                for request in requests { replies[request.index] = try XCTUnwrap(answers[request.text]) }
            }
            XCTAssertEqual(replies.count, 4)
            let joined = plan.joined(replies)
            let result = try await work.run(retryMissing: false, partial: plan.partial(replies), batch: { requests, accept in
                for request in requests {
                    if let text = joined[request.index] { accept(request.index, text) }
                }
            }, single: { _ in XCTFail("Unexpected retry"); return "" })
            XCTAssertEqual(result.failures, valid ? 0 : 1)
            XCTAssertEqual(result.output.blocks?.first?.text, "甜点 / 甜点")
            XCTAssertEqual(result.output.blocks?.last?.untranslated == true, !valid)
            XCTAssertEqual(ChineseScreen.untranslated(source[1], order + " / " + upload), !valid)
            if valid { XCTAssertEqual(result.output.blocks?.last?.text, order + " / " + upload) }
        }
        for separator in [" / ", "・", " ", ""] {
            let caption = "デザート" + separator + "Desserts"
            for answer in ["甜点","甜品","甜点 / 甜点"] {
                XCTAssertFalse(ChineseScreen.untranslated(caption, answer))
            }
            XCTAssertTrue(ChineseScreen.untranslated("Upload" + separator + "注文する", "订单 / 订单"))
            XCTAssertFalse(ChineseScreen.untranslated("Upload" + separator + "注文する", "上传并下单"))
        }
    }

    @MainActor func testExplicitFileToolMayRemainButActionsAndOtherEnglishStillNeedTranslation() async throws {
        for tool in ["Acrobat", "Figma"] {
            let original = "Tap “Open report.pdf with \(tool) and print it”"
            let menu = "Tap “Open ⟦F1⟧ with \(tool) and print it”"
            let complete = "点按“用 \(tool) 打开 ⟦F1⟧ 并打印”"
            let expected = "点按“用 \(tool) 打开 report.pdf 并打印”"
            XCTAssertFalse(ChineseScreen.untranslated(original, expected))
            XCTAssertFalse(ChineseScreen.untranslated(menu, complete))
            XCTAssertTrue(ChineseScreen.untranslated(tool, tool))
            let sources = [ReadingBlock(id: 1, text: original)]
            let work = LocalWork(original, blocks: sources)
            let local = try await work.run(retryMissing: false, checkChinese: true, batch: { rows, accept in
                XCTAssertEqual(rows.map(\.text), [menu])
                for item in rows { accept(item.index, complete) }
            }, single: { _ in XCTFail("Unexpected retry"); return "" })
            XCTAssertEqual(local.failures, 0)
            XCTAssertEqual(local.output.blocks?.first?.text, expected)
            for label in ["", "[1] "] {
                let (valid, _) = try await concise(sources, replies: [label + complete])
                XCTAssertEqual(valid.blocks?.first?.text, expected)
                XCTAssertNil(valid.warning)
                for bad in ["点按“用 \(tool) 打开 ⟦F1⟧”", "点按“用 \(tool) 打印 ⟦F1⟧”"] {
                    let (partial, _) = try await concise(sources, replies: [label + bad])
                    XCTAssertEqual(partial.blocks?.first?.untranslated, true)
                }
            }
        }
        XCTAssertTrue(ChineseScreen.untranslated("Open ⟦F1⟧ with Refund", "用 Refund 打开 ⟦F1⟧"))
        XCTAssertTrue(ChineseScreen.untranslated("Open ⟦F1⟧ with Acrobat and print it", "用 Acrobat 打开 ⟦F1⟧ 并 print"))
        XCTAssertTrue(ChineseScreen.untranslated("Open ⟦F1⟧ with Acrobat", "打开 ⟦F1⟧ Acrobat"))
    }

    func testExplicitEnglishImageRejectsEchoesAndKeepsProperNames() async throws {
        let rows = pieces + [ReadingBlock(id: 4, text: "Apple Intelligence"), ReadingBlock(id: 5, text: "Kenji Tanaka")]
        for tagged in [false, true] {
            for missing in [true, false] {
                let replies = ["入场", missing ? "No refunds" : "不可退款", "每日开放", "Apple Intelligence", "Kenji Tanaka"]
                let body = replies.enumerated().map { tagged ? "[\($0.offset + 1)] \($0.element)" : $0.element }.joined(separator: "\n")
                let (out, calls) = try await concise(rows, replies: [body])
                XCTAssertEqual(calls, 1)
                if missing {
                    let blocks = try XCTUnwrap(out.blocks)
                    XCTAssertEqual(blocks.map(\.text), replies)
                    XCTAssertEqual(blocks.filter { $0.untranslated == true }.map(\.id), [2])
                    XCTAssertEqual(blocks[1].untranslatedCells, [0])
                    XCTAssertTrue(out.warning?.contains(ChineseScreen.missingWarning) == true)
                } else {
                    XCTAssertNil(out.warning)
                    XCTAssertFalse(out.unverifiedCoverage)
                    XCTAssertEqual(out.blocks?.map(\.text), tagged ? replies : nil)
                }
                let cache = TranslationCache()
                await cache.insert(out, for: "image")
                let saved = await cache.value(for: "image")
                XCTAssertEqual(saved == nil, missing)
            }
        }
    }

    func testDifferentControlsCannotShareOneRepeatedTranslation() throws {
        for (jp, en, first, second) in [("ログイン","Sign up","登录","注册"), ("新規登録","Log in","注册","登录"),
                                      ("保存","Delete","保存","删除"), ("削除","Save","删除","保存"),
                                      ("キャンセル","Refund","取消","退款")] {
            for source in ["\(jp) / \(en)", "\(en)・\(jp)", "\(jp) \(en)"] {
                for repeated in [first, second] {
                    for bad in [repeated, "\(repeated) / \(repeated)", "\(repeated)和\(repeated)"] {
                        XCTAssertTrue(ChineseScreen.untranslated(source, bad), "\(source) -> \(bad)")
                        let item = ReadingBlock(id: 1, text: bad, original: source)
                        XCTAssertEqual(APIClient.checkedChinese([item]).first?.untranslatedCells, [0], source)
                    }
                }
                XCTAssertFalse(ChineseScreen.untranslated(source, first + "及" + second), source)
            }
        }
        let actions = ChineseScreen(rows: [.init(index: 2, text: "ログイン / Sign up")], japaneseContext: true)
        let j = try XCTUnwrap(actions.groups[.japanese]?.first?.index)
        let e = try XCTUnwrap(actions.groups[.english]?.first?.index)
        XCTAssertNil(actions.joined([j:"登录",e:"登录"])[2])
        XCTAssertEqual(actions.joined([j:"登录",e:"注册"])[2], "登录 / 注册")
        XCTAssertTrue(ChineseScreen.untranslated("ログイン / Download", "登录 / 登录"))
        XCTAssertTrue(ChineseScreen.untranslated("注文する / Upload", "订单 / 订单"))
        XCTAssertFalse(ChineseScreen.untranslated("ログイン / Sign up", "登入并创建账户"))
        XCTAssertFalse(ChineseScreen.untranslated("保存 / Delete", "存储或移除"))
    }

    func testSnackCaptionCanMergeWithoutLosingAnIndependentLocalAnswer() throws {
        for source in ["おやつ / Snacks", "Snacks・おやつ", "おやつ/Snacks"] {
            for good in ["点心", "零食", "点心 / 点心"] {
                XCTAssertFalse(ChineseScreen.untranslated(source, good), source)
                let row = ReadingBlock(id: 1, text: good, original: source)
                XCTAssertEqual(APIClient.checkedChinese([row]), [row])
            }
            XCTAssertTrue(ChineseScreen.untranslated(source, "点心 / Snacks"))
        }
        // Independently translated, identical local answers need no dictionary entry.
        let plan = ChineseScreen(rows: [.init(index: 9, text: "デザート / Desserts")], japaneseContext: true)
        let j = try XCTUnwrap(plan.groups[.japanese]?.first?.index)
        let e = try XCTUnwrap(plan.groups[.english]?.first?.index)
        XCTAssertEqual(plan.joined([j:"甜点",e:"甜点"])[9], "甜点 / 甜点")
        XCTAssertNil(plan.joined([j:"甜点"])[9])
    }

    func testUntaggedAmountsDatesAndQuantitiesAreCheckedWithinEachRow() async throws {
        let samples: [([String], String, [Int])] = [
            (["Coffee 450 yen", "Tea 300 yen"], "咖啡 450 日元\n茶 300 日元", []),
            (["Coffee 450 yen", "Tea 300 yen"], "咖啡 300 日元\n茶 450 日元", [1,2]),
            (["Coffee 450 yen", "Tea 300 yen"], "咖啡 450 日元\n茶", [2]),
            (["Coffee 1,450 yen", "Tea 2,300 yen"], "咖啡 1450 日元\n茶 2300 日元", []),
            (["Starts 2026/12/25", "Ends 2026/12/31"], "开始 2026/12/31\n结束 2026/12/25", [1,2]),
            (["Adults 3", "Children 2"], "成人 2\n儿童 3", [1,2])
        ]
        for (rows, body, ids) in samples {
            let source = rows.enumerated().map { ReadingBlock(id: $0.offset + 1, text: $0.element) }
            let (out, calls) = try await concise(source, replies: [body])
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(out.unverifiedCoverage, !ids.isEmpty, body)
            XCTAssertEqual(out.blocks?.filter { $0.checkNumbers == true }.map(\.id) ?? [], ids, body)
            if ids.isEmpty {
                XCTAssertNil(out.blocks)
                XCTAssertNil(out.warning, body)
            } else {
                XCTAssertTrue(out.warning?.contains("第 " + ids.map(String.init).joined(separator: "、") + " 段") == true, body)
                XCTAssertFalse(out.warning?.contains("文件名") == true)
            }
            let cache = TranslationCache()
            await cache.insert(out, for: "prices")
            let hit = await cache.value(for: "prices")
            XCTAssertEqual(hit != nil, ids.isEmpty, body)
        }
    }

    @MainActor func testMenuProductsShareAWordWithABrandButStillNeedChinese() async throws {
        let products = ["Apple Soda", "Apple Juice", "Apple Pie", "Apple Cider", "Apple Tart"]
        let names = ["Apple Intelligence", "Apple Watch", "Kenji Tanaka"]
        let rows = ["本日のメニュー"] + products + names
        let expected = ["今日菜单", "苹果汽水", "苹果汁", "苹果派", "苹果酒", "苹果挞"] + names
        let text = rows.joined(separator: "\n\n")
        let blocks = rows.enumerated().map { ReadingBlock(id: $0.offset + 1, text: $0.element) }
        let work = LocalWork(text, blocks: blocks)
        let plan = try XCTUnwrap(ChineseScreen.plan(text, settings: AppSettings().forAction, rows: work.pending(nil)))
        XCTAssertEqual(plan.groups[.english]?.map(\.text), products)
        let vocabulary = Dictionary(uniqueKeysWithValues: zip(rows, expected))
        var answers = [Int:String]()
        for part in plan.groups.values.flatMap({ $0 }) {
            answers[part.index] = try XCTUnwrap(vocabulary[part.text])
        }
        let translated = plan.joined(answers)
        let restored = try await work.run(retryMissing: false, batch: { batch, accept in
            for row in batch { if let value = translated[row.index] { accept(row.index, value) } }
        }, single: { _ in XCTFail("Unexpected retry"); return "" })
        XCTAssertEqual(restored.output.blocks?.map(\.text), expected)
        XCTAssertEqual(restored.failures, 0)
        for word in products {
            XCTAssertTrue(ChineseScreen.untranslated(word, word), word)
            XCTAssertTrue(ChineseScreen.untranslated("おすすめ " + word, "推荐 " + word), word)
        }
        for name in names { XCTAssertFalse(ChineseScreen.untranslated(name, name), name) }
        XCTAssertTrue(ChineseScreen.untranslated("Apple Intelligence Refund", "Apple Intelligence Refund"))
    }

    func testBilingualCaptionsCanBeMergedOrTranslatedIndependently() throws {
        let examples = [("お飲み物", "Drinks", "饮料"), ("ドリンク", "Drinks", "饮品"),
                        ("パスワード", "Password", "密码"), ("ログイン", "Log in", "登录"),
                        ("サインイン", "Sign in", "登录"), ("りんごソーダ", "Apple Soda", "苹果汽水"),
                        ("レモン茶", "Lemon Tea", "柠檬茶"), ("桃のジュース", "Peach Juice", "桃汁")]
        for (jp, en, zh) in examples {
            for source in ["\(jp) / \(en)", "\(en)・\(jp)"] {
                let pair = ChineseScreen(rows: [.init(index: 37, text: source)], japaneseContext: true)
                let j = try XCTUnwrap(pair.groups[.japanese]?.first?.index, source)
                let e = try XCTUnwrap(pair.groups[.english]?.first?.index, source)
                let joined = try XCTUnwrap(pair.joined([j:zh, e:zh])[37], source)
                XCTAssertEqual(joined, source.replacingOccurrences(of: jp, with: zh).replacingOccurrences(of: en, with: zh))
                for answer in [zh, joined] {
                    XCTAssertFalse(ChineseScreen.untranslated(source, answer), source)
                    let block = ReadingBlock(id: 1, text: answer, original: source)
                    XCTAssertEqual(APIClient.checkedChinese([block]), [block])
                }
                XCTAssertNil(pair.joined([j:zh])[37])
                XCTAssertNil(pair.joined([j:zh, e:en])[37])
                XCTAssertTrue(ChineseScreen.untranslated(source, "\(zh) / \(en)"))
            }
        }
        // This caption is intentionally outside the known label pairs.
        let other = "おやつ / Snacks"
        let plan = ChineseScreen(rows: [.init(index: 9, text: other)], japaneseContext: true)
        let j = try XCTUnwrap(plan.groups[.japanese]?.first?.index)
        let e = try XCTUnwrap(plan.groups[.english]?.first?.index)
        XCTAssertEqual(plan.joined([j:"点心", e:"点心"])[9], "点心 / 点心")
        XCTAssertFalse(ChineseScreen.untranslated(other, "点心 / 点心"))
        for incorrect in ["取消", "取消 / 取消", "退款 / 退款", "退款：相关说明"] {
            XCTAssertTrue(ChineseScreen.untranslated("Refund・キャンセルについて", incorrect))
        }
    }

    @MainActor func testTitleCaseFieldsUseLocalTranslationAndRejectProviderEchoes() async throws {
        let fields = ["Breakfast Included", "Credit Card", "Shipping Address", "Delivery Method", "Free Breakfast"]
        let names = ["Kenji Tanaka", "Apple Intelligence"]
        let rows = ["お知らせ"] + fields + names
        let translations = ["通知", "含早餐", "信用卡", "收货地址", "配送方式", "免费早餐"] + names
        let dictionary = Dictionary(uniqueKeysWithValues: zip(rows, translations))
        let blocks = rows.enumerated().map { ReadingBlock(id: $0.offset + 1, text: $0.element) }
        let text = rows.joined(separator: "\n\n")
        let work = LocalWork(text, blocks: blocks)
        let plan = try XCTUnwrap(ChineseScreen.plan(text, settings: AppSettings().forAction, rows: work.pending(nil)))
        XCTAssertEqual(plan.groups[.english]?.map(\.text), fields)
        XCTAssertEqual(plan.groups[.japanese]?.map(\.text), ["お知らせ"])
        var replies: [Int:String] = [:]
        for row in plan.groups.values.flatMap({ $0 }) { replies[row.index] = try XCTUnwrap(dictionary[row.text]) }
        let restored = plan.joined(replies)
        let local = try await work.run(retryMissing: false, batch: { rows, accept in
            for row in rows { if let answer = restored[row.index] { accept(row.index, answer) } }
        }, single: { _ in XCTFail("Unexpected retry"); return "" })
        XCTAssertEqual(local.output.blocks?.map(\.text), translations)
        XCTAssertEqual(local.failures, 0)
        let echoes = rows.enumerated().map { index, word in
            ReadingBlock(id: index + 1, text: index == 0 ? "通知" : word, original: word)
        }
        XCTAssertEqual(APIClient.checkedChinese(echoes).filter { $0.untranslated == true }.compactMap(\.original), fields)
        for field in fields {
            XCTAssertTrue(ChineseScreen.untranslated("Kenji Tanaka \(field)", "Kenji Tanaka \(field)"), field)
        }
    }

    func testDifferentActionsNeedBothMeaningsEvenWithExtraChinesePhrases() throws {
        for separator in ["・", " ", "　", " / ", "  ", ""] {
            let source = "Refund" + separator + "キャンセルについて"
            for answer in ["取消：相关说明", "退款：相关说明", "关于取消", "关于退款", "退款与其他说明", "取消・取消"] {
                XCTAssertTrue(ChineseScreen.untranslated(source, answer), source + " -> " + answer)
                let row = ReadingBlock(id: 1, text: answer, original: source)
                XCTAssertEqual(APIClient.checkedChinese([row]).first?.untranslatedCells, [0])
            }
            for answer in ["关于退款和取消", "关于退费与取消", "取消及退款说明", "退款取消说明"] {
                XCTAssertFalse(ChineseScreen.untranslated(source, answer), source + " -> " + answer)
            }
        }
        XCTAssertFalse(ChineseScreen.untranslated("キャンセル Cancel", "取消"))
        XCTAssertTrue(ChineseScreen.untranslated("返金 Cancel", "取消：其他说明"))
        XCTAssertFalse(ChineseScreen.untranslated("Apple Intelligence を試しました", "试用了 Apple Intelligence"))
        let plan = ChineseScreen(rows: [.init(index: 7, text: "Refund キャンセルについて")], japaneseContext: true)
        let refund = try XCTUnwrap(plan.groups[.english]?.first?.index)
        let cancel = try XCTUnwrap(plan.groups[.japanese]?.first?.index)
        XCTAssertNil(plan.joined([refund:"取消", cancel:"相关说明"])[7])
        XCTAssertEqual(plan.joined([refund:"退款", cancel:"关于取消"])[7], "退款 关于取消")
    }

    func testShortReviewCannotCommitDigitsOrExtraRowsEvenWithoutAnAutomaticSource() throws {
        for (word, good) in [("GO","前往"), ("ON","开"), ("OFF","关")] {
            let before = TranslationResult(original: word, translated: "旧译文", sourceLanguages: "英语",
                target: "中文", engine: "fixture", elapsed: 1, warning: nil, imageMode: .text,
                blocks: [.init(id: 1, text: "旧译文", original: word)], sourceChoice: .english,
                targetChoice: .simplifiedChinese)
            for answer in [good + " 88", good + " ９９", good + "\n附注", good + "\t附注"] {
                let row = ReadingBlock(id: 1, text: answer, original: word)
                let checked = try XCTUnwrap(APIClient.checkedChinese([row]).first)
                XCTAssertEqual(checked.untranslatedCells, [0])
                XCTAssertEqual(checked.text, word)
                XCTAssertThrowsError(try TranslationReview.replacing(in: before, blockID: 1, with: row))
            }
            let saved = try TranslationReview.replacing(in: before, blockID: 1,
                with: .init(id: 1, text: good, original: word))
            XCTAssertEqual(saved.translated, good)
        }
        XCTAssertFalse(ScreenLabels.invalidShortAnswer("ID A102", "编号 A102"))
    }

    func testUntaggedCoverageSurvivesCacheAndHistoryBoundaries() async throws {
        for reply in ["每日开放", "每天开放，入场后不可退款。", "入场\n不可退款\n每日开放",
                      "[1] 入场\n[2] 不可退款\n[3] 每日开放"] {
            let (out, calls) = try await concise(pieces, replies: [reply])
            let uncertain = !reply.contains("\n")
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(out.unverifiedCoverage, uncertain)
            if !reply.hasPrefix("[") {
                XCTAssertNil(out.blocks)
                XCTAssertEqual(out.text, reply)
            }
            let cache = TranslationCache()
            await cache.insert(out, for: "coverage")
            let cached = await cache.value(for: "coverage")
            XCTAssertEqual(cached == nil, uncertain)
            var result = TranslationResult(original: pieces.map(\.text).joined(separator: "\n"), translated: out.text,
                sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 1, warning: out.warning)
            if out.unverifiedCoverage { result.unverifiedCoverage = true }
            let decoded = try JSONDecoder().decode(TranslationResult.self, from: JSONEncoder().encode(result))
            XCTAssertEqual(decoded.incomplete, uncertain)
        }
    }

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

final class ActionTranslationTests: XCTestCase {
    func testVerifiedSpacedFilenameIsLiteralButNearbyEnglishRemainsRetryable() throws {
        let source = "Select “Import My Contacts.csv” to continue."
        let translated = "选择“导入 My Contacts.csv”以继续。"
        let original = ScreenFilenames(rows: [(0, source)])
        let masked = ScreenFilenames(rows: [(0, translated)]).input(translated, id: 0)
        XCTAssertEqual(masked, "选择“导入 ⟦F1⟧”以继续。")
        XCTAssertEqual(original.restored(masked, id: 0), translated)
        XCTAssertNil(original.restored("选择“⟦F1⟧”以继续。", id: 0))
        XCTAssertFalse(ChineseScreen.untranslated(source, translated))
        XCTAssertTrue(ChineseScreen.untranslated(source + " Refund", translated + " Refund"))
        let value = ReadingBlock(id: 1, text: translated, original: source)
        XCTAssertEqual(APIClient.checkedChinese([value]), [value])
        let before = TranslationResult(original: source, translated: translated, sourceLanguages: "英语",
            target: "中文", engine: "fixture", elapsed: 1, imageMode: .text, blocks: [value],
            sourceChoice: .english, targetChoice: .simplifiedChinese)
        XCTAssertEqual(try TranslationReview.replacing(in: before, blockID: 1, with: value).translated, translated)
    }

    func testActionControlsJoinBothLanguagesAndRejectEchoesWithoutTranslatingCodes() throws {
        let labels = ["次へ", "GO", "ON", "OFF", "ID", "PC", "TV", "GPS"]
        let text = labels.joined(separator: "\n")
        let plan = try XCTUnwrap(ChineseScreen.plan(text, settings: AppSettings().forAction))
        XCTAssertEqual(plan.groups[.japanese]?.map(\.text), ["次へ"])
        XCTAssertEqual(plan.groups[.english]?.map(\.text), ["GO", "ON", "OFF"])
        let words = ["次へ":"下一步", "GO":"前往", "ON":"开", "OFF":"关"]
        var answers: [Int:String] = [:]
        for row in plan.groups.values.flatMap({ $0 }) {
            answers[row.index] = try XCTUnwrap(words[row.text])
            XCTAssertTrue(ChineseScreen.untranslated(row.text, row.text))
        }
        let restored = try LocalTranslationPlan(text).restored(plan.joined(answers))
        XCTAssertEqual(restored, "下一步\n前往\n开\n关\nID\nPC\nTV\nGPS")
        let on = try XCTUnwrap(plan.groups[.english]?.first { $0.text == "ON" })
        answers[on.index] = "ON"
        XCTAssertNil(plan.joined(answers)[2])
        XCTAssertEqual(plan.joined(answers)[1], "前往")
        XCTAssertEqual(plan.joined(answers)[3], "关")
    }

    func testMixedCellCatchesEachDroppedLanguageAndKeepsTheOtherCells() throws {
        let original = "Refund・キャンセルについて"
        let source = original + "\tNext\t¥1,280"
        for answer in ["Refund・关于取消", "关于取消", "退款", "退款・キャンセルについて", "退款・", "・关于取消"] {
            let block = ReadingBlock(id: 6, text: answer + "\t下一步\t¥1,280", kind: .tableRow, original: source)
            let row = try XCTUnwrap(APIClient.checkedChinese([block]).first)
            XCTAssertEqual(row.untranslated, true, answer)
            XCTAssertEqual(row.untranslatedCells, [0], answer)
            XCTAssertTrue(row.text.hasSuffix("\t下一步\t¥1,280"), answer)
            XCTAssertTrue(row.text.contains(answer.contains("退款") ? "退款" : "关于取消"), answer)
            if answer == "Refund・关于取消" {
                XCTAssertEqual(Array(try XCTUnwrap(row.translatedFragments).values), ["关于取消"])
                XCTAssertTrue(row.text.contains("〔未译〕Refund"))
            }
        }
        for answer in ["关于退款・取消", "关于退款、取消", "关于退款和取消", "退款 / 关于取消", "退款取消说明"] {
            XCTAssertFalse(ChineseScreen.untranslated(original, answer), answer)
        }
        XCTAssertFalse(ChineseScreen.untranslated("次へ / Next", "下一步"))
        XCTAssertFalse(ChineseScreen.untranslated("ログイン・Sign in", "登录"))
        XCTAssertTrue(ChineseScreen.untranslated(original, "取消・取消"))
        XCTAssertTrue(ChineseScreen.untranslated("次へ / GO / ON / OFF", "下一步、前往、关"))
        XCTAssertFalse(ChineseScreen.untranslated("次へ / GO / ON / OFF", "下一步、前往、开、关"))
        XCTAssertTrue(ChineseScreen.untranslated("予約について / Track order", "关于预订"))
        XCTAssertFalse(ChineseScreen.untranslated("予約について / Track order", "关于预订和跟踪订单"))
        XCTAssertFalse(ChineseScreen.untranslated("Apple Intelligence・お知らせ", "Apple Intelligence 通知"))
    }

    func testRetainedNamesDoNotHideAdjacentCommands() throws {
        for name in ["Kenji Tanaka", "Apple Intelligence", "Mika Suzuki", "Hana Nakamura"] {
            let source = "\(name) @kenji_dev からのお知らせ https://example.jp/help"
            let target = "来自 \(name) @kenji_dev 的通知 https://example.jp/help"
            XCTAssertFalse(ChineseScreen.untranslated(name, name), name)
            XCTAssertFalse(ChineseScreen.untranslated(source, target), name)
            XCTAssertTrue(ChineseScreen.untranslated(source + " Refund", target + " Refund"), name)
            let text = "\(name) Refund\n次へ\nTrack Order"
            let plan = try XCTUnwrap(ChineseScreen.plan(text, settings: AppSettings()))
            XCTAssertEqual(plan.groups[.english]?.map(\.text), ["Refund", "Track Order"], name)
            XCTAssertTrue(ChineseScreen.untranslated("\(name) Refund です", "\(name) Refund 通知"))
        }
        for control in ["Track order", "Track Order", "Refund", "Sign In", "Payment Options", "Change Password"] {
            XCTAssertTrue(ChineseScreen.untranslated(control, control), control)
            let source = TranslationResult(original: control, translated: "旧译文", sourceLanguages: "英语",
                target: "中文", engine: "fixture", elapsed: 1, warning: nil, imageMode: .text,
                blocks: [.init(id: 1, text: "旧译文", original: control)],
                sourceChoice: .automatic, targetChoice: .simplifiedChinese)
            XCTAssertThrowsError(try TranslationReview.replacing(in: source, blockID: 1,
                with: .init(id: 1, text: control, original: control)))
        }
    }

    func testMixedNoticeEndsBeforeAnUnrelatedNumberedRowIsRepaired() throws {
        var numbered = ReadingBlock(id: 2, text: "Next", original: "Next")
        numbered.untranslated = true
        numbered.missingLine = true
        let rows = APIClient.checkedChinese([.init(id: 1, text: "Refund", original: "Refund"), numbered])
        let warning = try XCTUnwrap(ChineseScreen.missingWarning(for: rows))
        let other = try XCTUnwrap(NumberedLines.missingWarning(for: rows))
        let initial = TranslationResult(original: "Refund\nNext", translated: "Refund\nNext", sourceLanguages: "英语",
            target: "中文", engine: "fixture", elapsed: 1, warning: warning + "\n" + other,
            blocks: rows, targetNote: "独立说明\n" + warning,
            sourceChoice: .automatic, targetChoice: .simplifiedChinese)
        let updated = try TranslationReview.replacing(in: initial, blockID: 1,
            with: .init(id: 1, text: "退款", original: "Refund"))
        XCTAssertTrue(updated.incomplete)
        XCTAssertEqual(updated.warning, other)
        XCTAssertEqual(updated.targetNote, "独立说明")
    }

    func testJapaneseAndEnglishAreNeverSentInTheSameBatch() throws {
        let text = "新宿駅で乗り換えてください。\nTake the express train.\n次の電車は 18:40 発です。\nPlatform 3 · A102\n请在柜台取餐"
        let values = ["新宿駅で乗り換えてください":"请在新宿站换乘", "Take the express train":"请乘坐特快列车", "次の電車は":"下一班列车于", "発です":"发车", "Platform":"站台"]
        let plan = try XCTUnwrap(ChineseScreen.plan(text, settings: AppSettings()))
        XCTAssertEqual(plan.languages, [.japanese, .english])
        XCTAssertEqual(plan.groups[.english]?.map(\.text), ["Take the express train", "Platform"])
        var answers: [Int: String] = [:]
        for language in plan.languages.reversed() {
            for row in try XCTUnwrap(plan.groups[language]).reversed() {
                answers[row.index] = try XCTUnwrap(values[row.text], row.text)
            }
        }
        let output = try LocalTranslationPlan(text).restored(plan.joined(answers))
        XCTAssertEqual(output, "请在新宿站换乘。\n请乘坐特快列车.\n下一班列车于 18:40 发车。\n站台 3 · A102\n请在柜台取餐")
    }

    @MainActor func testOneMissingPackLeavesTheOtherLanguageAndTableGeometryIntact() async throws {
        let source = "ドリンク付き\tTax included\t¥1,280"
        let work = LocalWork(source, blocks: [.init(id: 9, text: source)])
        let plan = try XCTUnwrap(ChineseScreen.plan(source, settings: AppSettings(), rows: work.pending(nil)))
        let japanese = try XCTUnwrap(plan.groups[.japanese]?.first)
        let saved = plan.joined([japanese.index:"含饮料"])
        let first = try await work.run(retryMissing: false, batch: { _, accept in
            saved.forEach { accept($0.key, $0.value) }
            throw LocalIssue.pack(.english, .simplifiedChinese)
        }, single: { _ in XCTFail("Do not repeat unavailable pairs"); return "" })
        XCTAssertEqual(first.recovery, .pack)
        XCTAssertEqual(first.output.blocks?.first?.untranslatedCells, [1])
        XCTAssertEqual(work.pending(first.output.blocks).map(\.text), ["Tax included"])
        let final = try await work.run(previous: first.output.blocks, batch: { rows, accept in
            for row in rows { accept(row.index, "已含税") }
        }, single: { _ in XCTFail(); return "" })
        XCTAssertEqual(final.output.text, "含饮料\t已含税\t¥1,280")
        XCTAssertEqual(final.output.blocks?.first?.id, 9)
        XCTAssertEqual(final.failures, 0)
    }

    func testInlineDirectionsDeduplicateWithoutMovingSymbols() throws {
        let text = "ドリンク付き · Tax included\nTax included\nOpen report.pdf\n请在柜台取餐"
        let plan = try XCTUnwrap(ChineseScreen.plan(text, settings: AppSettings()))
        let index = try XCTUnwrap(plan.groups[.english]?.first?.index)
        XCTAssertEqual(plan.groups[.english]?.map(\.text), ["Tax included", "Open"])
        let answers = [index:"已含税", try XCTUnwrap(plan.groups[.japanese]?.first?.index):"含饮料",
                       try XCTUnwrap(plan.groups[.english]?.last?.index):"打开"]
        XCTAssertEqual(plan.joined(answers), [0:"含饮料 · 已含税",1:"已含税",2:"打开 report.pdf",3:"请在柜台取餐"])
    }

    func testFixedTargetSurvivesUpgradeAndManualSourceTakesPriority() throws {
        var s = AppSettings()
        XCTAssertTrue(s.resolvingTarget(for: "你好，今天过得怎么样？", origin: .keyboard).switched)
        s.keepChineseTarget = true
        XCTAssertFalse(s.resolvingTarget(for: "你好，今天过得怎么样？", origin: .keyboard).switched)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertTrue(decoded.keepChineseTarget)
        s.source = .english
        XCTAssertNil(ChineseScreen.plan("こんにちは\nOpen", settings: s))
        s.source = .automatic; s.target = .japanese
        XCTAssertNil(ChineseScreen.plan("こんにちは\nOpen", settings: s))
    }

    func testMixedChinesePageDoesNotReverseItsTarget() throws {
        let text = "第一行是已有的中文说明，请确认屏幕上的信息是否正确。\nご予約\nSettings"
        let s = AppSettings()
        XCTAssertFalse(s.resolvingTarget(for: text, origin: .external).switched)
        XCTAssertEqual(try LocalLanguage.resolve(text, settings: s, origin: .external), .japanese)
        let plan = try XCTUnwrap(ChineseScreen.plan(text, settings: s))
        XCTAssertEqual(plan.joined([:])[0], "第一行是已有的中文说明，请确认屏幕上的信息是否正确。")
    }

    func testResidualEnglishAndJapaneseKeepSuccessfulCells() {
        let blocks: [ReadingBlock] = [
            .init(id: 7, text:"已含税\tSettings\tA102", original:"Tax included\tSettings\tA102"),
            .init(id: 9, text:"次へ", original:"次へ"),
            .init(id: 11, text:"打开 report.pdf · iPhone", original:"Open report.pdf · iPhone")]
        let checked = APIClient.checkedChinese(blocks)
        XCTAssertEqual(checked.map(\.untranslatedCells), [[1],[0],nil])
        XCTAssertEqual(checked.last, blocks.last)
    }

    func testGroupFailureRemainsRetryableButCancellationPropagates() async throws {
        let group = [ReadingBlock(id: 1, text: "Open")]
        let bad = try await APIClient.protectGroup(group) { throw TranslationError.emptyResponse }
        XCTAssertTrue(bad.blocks?.first?.untranslated == true)
        XCTAssertEqual(bad.blocks?.first?.original, "Open")
        XCTAssertTrue(NumberedLines.unanswered(bad.blocks ?? []).isEmpty)
        do { _ = try await APIClient.protectGroup(group) { throw CancellationError() }; XCTFail() }
        catch is CancellationError {}
        do { _ = try await APIClient.protectGroup(group) { throw TranslationError.missingKey }; XCTFail() }
        catch TranslationError.missingKey {}
    }

    func testRefusalFailedAndBlankAreDifferent() {
        for (style, payload, expected) in [
            (APIStyle.chatCompletions, #"{"choices":[{"message":{"refusal":"no"}}]}"#, TranslationError.modelRefused),
            (.anthropicMessages, #"{"stop_reason":"refusal","content":[]}"#, .modelRefused),
            (.responses, #"{"status":"failed","error":{"message":"internal"}}"#, .modelFailed),
            (.chatCompletions, #"{"choices":[{"message":{"content":"   "}}]}"#, .emptyResponse)] {
            XCTAssertThrowsError(try APIClient.parseTranslation(Data(payload.utf8), style: style)) {
                XCTAssertEqual($0 as? TranslationError, expected)
            }
        }
    }
}

extension ActionTranslationTests {
    func testTabReversalStartsAtTheVisibleDividerAndDoesNotReplayTheFadeOnRemeasurement() {
        let forward = TabDividerMotion(from: 237, to: 419, at: 100)
        let positions = [0.0, 0.08, 0.16, 0.24, 0.33].map { forward.position(at: 100 + $0) }
        XCTAssertEqual(positions, positions.sorted())
        XCTAssertEqual(positions.first, 237)
        XCTAssertEqual(positions.last, 419)
        let reverse = TabDividerMotion(from: positions[2], to: 236, at: 100.16)
        XCTAssertEqual(reverse.position(at: 100.16), forward.position(at: 100.16), accuracy: 0.001)
        XCTAssertEqual(reverse.position(at: 100.5), 236)
        let measured = TabDividerMotion(from: positions[2], to: 398, at: 100.16, contentStart: forward.contentStart)
        XCTAssertEqual(measured.opacity(at: 100.16), 1)
        XCTAssertEqual(measured.position(at: 100.6), 398)
    }
}

extension ActionTranslationTests {
    @MainActor func testOneCellTwoLanguagesResumesWithoutRepeatingJapanese() async throws {
        let source = "ドリンク付き · Tax included"
        let work = LocalWork(source, blocks: [.init(id: 12, text: source)])
        let first = try XCTUnwrap(ChineseScreen.plan(source, settings: AppSettings(), rows: work.pending(nil)))
        let jp = try XCTUnwrap(first.groups[.japanese]?.first?.index)
        let partial = first.partial([jp: "含饮料"])
        let result = try await work.run(retryMissing: false, partial: partial, batch: { _, _ in
            throw LocalIssue.pack(.english, .simplifiedChinese)
        }, single: { _ in XCTFail(); return "" })
        XCTAssertEqual(result.output.text, "含饮料 · 〔未译〕Tax included")
        XCTAssertEqual(result.recovery, .pack)
        let old = result.output.blocks
        let second = try XCTUnwrap(ChineseScreen.plan(source, settings: AppSettings(), rows: work.pending(old)))
        var kept = second.previousAnswers(work.retainedFragments(old))
        XCTAssertEqual(kept, [jp: "含饮料"])
        kept[try XCTUnwrap(second.groups[.english]?.first?.index)] = "已含税"
        let replies = second.joined(kept)
        let final = try await work.run(previous: old, batch: { _, accept in
            replies.forEach { accept($0.key, $0.value) }
        }, single: { _ in XCTFail(); return "" })
        XCTAssertEqual(final.output.text, "含饮料 · 已含税")
        XCTAssertNil(final.output.blocks?.first?.translatedFragments)
        XCTAssertEqual(final.failures, 0)
    }

    func testLegacyReplyRequiresUnambiguousLineMapping() throws {
        let source = "お支払い\nSettings\n¥2,300"
        XCTAssertNil(ChineseScreen.legacyRows(source: source, output: "支付 Settings ¥2,300"))
        let rows = try XCTUnwrap(ChineseScreen.legacyRows(source: source, output: "支付\nSettings\n¥2,300"))
        XCTAssertEqual(LocalWork(source, blocks: nil).pending(rows).map(\.text), ["Settings"])
        XCTAssertEqual(rows.first?.text, "支付")
        XCTAssertEqual(rows.last?.text, "¥2,300")
    }

    func testHandlesStayLiteralWithoutHidingAdjacentEnglishControls() throws {
        let names = ["@sakura_biyori", "＠yuki_0412", "#Save", "＃SALE", "example.jp/ramen/2nd"]
        for name in names {
            let original = "さくら日和 " + name
            let translated = "樱花时节 " + name
            XCTAssertFalse(ChineseScreen.untranslated(original, translated), name)
            XCTAssertTrue(ChineseScreen.untranslated(original + " Refund", translated + " Refund"), name)
            let plan = try XCTUnwrap(ChineseScreen.plan(original + "\nRefund", settings: AppSettings()))
            XCTAssertEqual(plan.groups[.english]?.map(\.text), ["Refund"], name)
        }
        let mixed = ChineseScreen.retainedCell("チケット @news Save", "门票 @news Save", id: 0)
        XCTAssertEqual(mixed?.text, "门票 @news 〔未译〕Save")
    }

    func testShortJapaneseAndEnglishControlsAndCJKWithURL() throws {
        let plan = try XCTUnwrap(ChineseScreen.plan("設定\nSave", settings: AppSettings()))
        XCTAssertEqual(plan.languages, [.japanese, .english])
        XCTAssertTrue(ChineseScreen.untranslated("設定","設定"))
        XCTAssertFalse(ChineseScreen.untranslated("Settings","设置"))
        XCTAssertFalse(ChineseScreen.recognizes("这是一段纯中文。\n阅读原文 city.example.cn/winter"))
    }

    func testStreamedRefusalIsNotAnEmptyTranslation() throws {
        var stream = TranslationStreamAccumulator(style: .responses)
        _ = try stream.consume(line: #"data: {"type":"response.refusal.delta","delta":"No"}"#)
        XCTAssertThrowsError(try stream.finish()) { XCTAssertEqual($0 as? TranslationError, .modelRefused) }
    }
}

extension ActionTranslationTests {
    func testMixedUntaggedRowsAreCheckedBeforeLosingTheirPositions() async throws {
        let output = try await shortMenu(["次へ", "GO", "Shipping Address", "Refund キャンセルについて"],
            replies: ["下一步\n前往 ９９\nShipping Address\n取消：相关说明"]) { _, _, _ in }
        XCTAssertEqual(output.blocks?.filter { $0.untranslated == true }.map(\.id), [2,3,4])
        XCTAssertEqual(output.blocks?.first?.text, "下一步")
    }

    private func shortMenu(_ words: [String], replies: [String], target: TargetLanguage = .simplifiedChinese,
                           check: @escaping (Int, String, String) -> Void) async throws -> TranslationOutput {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let calls = RequestCounter()
        StubURLProtocol.registry.set({ request in
            calls.increment()
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
            let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
            check(calls.value, try XCTUnwrap(messages.first?["content"]), try XCTUnwrap(messages.last?["content"]))
            guard calls.value <= replies.count else { XCTFail("Unexpected repeat"); return (503, Data()) }
            let reply = replies[calls.value - 1]
            let bodyOut = ["choices": [["message": ["content": reply], "finish_reason": "stop"]]]
            return (200, try JSONSerialization.data(withJSONObject: bodyOut))
        }, proofreading: true)
        var settings = AppSettings().forAction
        settings.provider = .custom
        settings.configuration.baseURL = "https://mock.test/v1"
        settings.configuration.model = "fixture"
        settings.mode = .quick
        settings.target = target
        let pieces = words.enumerated().map { i, word in
            ReadingBlock(id: i + 1, text: word, sourceBox: .init(x: 0.1, y: 0.85 - 0.1 * Double(i), width: 0.7, height: 0.06))
        }
        let output = try await APIClient(session: session).translate(words.joined(separator: "\n\n"), settings: settings,
            apiKey: "stub", fromImageText: true, preserveBlocks: true, readingBlocks: pieces)
        XCTAssertEqual(calls.value, replies.count)
        XCTAssertEqual(output.blocks?.map(\.sourceBox), pieces.map(\.sourceBox))
        XCTAssertEqual(output.blocks?.map(\.original), words.map { Optional($0) })
        return output
    }

    func testShortMenuOnlyRequestsTheEchoedAndEmptyRowsTogether() async throws {
        let words = ["次へ", "GO", "ON", "OFF", "Track order", "ID A102"]
        let first = "[1] 下一步\n[2] GO\n[3] 开\n[4]\n[5] 跟踪订单\n[6] ID A102"
        let output = try await shortMenu(words, replies: [first, "[1] 前往\n[2] 关"]) { call, prompt, input in
            XCTAssertTrue(prompt.contains(call == 1 ? "2: navigate or proceed" : "1: navigate or proceed"))
            if call == 2 { XCTAssertEqual(input, "[1] GO\n[2] OFF") }
        }
        XCTAssertEqual(output.blocks?.map(\.text), ["下一步", "前往", "开", "关", "跟踪订单", "ID A102"])
        XCTAssertFalse(output.blocks?.contains { $0.untranslated == true } ?? true)
        XCTAssertNil(output.warning)
    }

    func testShortMenuFailedSecondAnswerStaysReviewableAndUncached() async throws {
        let words = ["GO", "ON", "OFF", "次へ"]
        let first = "[1] GO\n[2] 开\n[3] 关\n[4] 下一步"
        for bad in ["[1] GO", "[1] 前往 88", "[1] 前往\n多余一行", " "] {
            let output = try await shortMenu(words, replies: [first, bad]) { call, _, input in
                if call == 2 { XCTAssertEqual(input, "[1] GO") }
            }
            let rows = try XCTUnwrap(output.blocks)
            XCTAssertEqual(rows.map(\.text), ["GO", "开", "关", "下一步"])
            XCTAssertEqual(rows.map(\.untranslatedCells), [[0], nil, nil, nil])
            XCTAssertEqual(output.warning, ChineseScreen.missingWarning)
            let cache = TranslationCache()
            await cache.insert(output, for: "echo")
            let hit = await cache.value(for: "echo")
            XCTAssertNil(hit)
        }
    }

    func testShortMenuRejectsDigitsEvenWhenInventedOnFirstPass() async throws {
        let output = try await shortMenu(["GO", "ON", "OFF", "ID A102"],
            replies: ["[1] 前往 88\n[2] 开\n[3] 关\n[4] ID A102", "[1] 前往 ９９"]) { call, _, input in
                if call == 2 { XCTAssertEqual(input, "[1] GO") }
            }
        XCTAssertEqual(output.blocks?.map(\.text), ["GO", "开", "关", "ID A102"])
        XCTAssertEqual(output.blocks?.first?.untranslatedCells, [0])
        XCTAssertEqual(output.warning, ChineseScreen.missingWarning)
    }

    func testShortMenuIgnoresIdentifiersIsolatedWordsAndOtherTargets() async throws {
        let ready = try await shortMenu(["GO", "ON", "OFF", "ID A102", "GPS"],
            replies: ["[1] 进入\n[2] 开启\n[3] 关闭\n[4] ID A102\n[5] GPS"]) { _, prompt, _ in
            XCTAssertTrue(prompt.contains("UI buttons by ID"))
            XCTAssertFalse(prompt.contains("4: ID"))
        }
        XCTAssertEqual(ready.blocks?.map(\.text), ["进入", "开启", "关闭", "ID A102", "GPS"])
        XCTAssertNil(ready.warning)
        let isolated = try await shortMenu(["Go", "Go", "Go"], replies: ["[1] Go\n[2] Go\n[3] Go"]) { _, prompt, _ in
            XCTAssertFalse(prompt.contains("UI buttons by ID"))
        }
        XCTAssertTrue(isolated.blocks?.allSatisfy { $0.untranslated == true } == true)
        let other = try await shortMenu(["GO", "ON", "OFF"], replies: ["[1] GO\n[2] オン\n[3] オフ"],
                                        target: .japanese) { _, prompt, _ in
            XCTAssertFalse(prompt.contains("UI buttons by ID"))
        }
        XCTAssertEqual(other.blocks?.map(\.text), ["GO", "オン", "オフ"])
    }

    func testLongActionScreenshotBlankGroupKeepsSuccessfulGeometryAndDoesNotResubmit() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let calls = RequestCounter()
        StubURLProtocol.registry.set({ request in
            calls.increment()
            let body = String(decoding: requestBody(request), as: UTF8.self)
            let text = body.contains("MISSING_SECTION") ? "  " : "[1] 本组已翻译"
            let root = ["choices": [["message": ["content": text], "finish_reason": "stop"]]]
            return (200, try JSONSerialization.data(withJSONObject: root))
        }, proofreading: true)
        var s = AppSettings()
        s.provider = .custom
        s.configuration.baseURL = "https://mock.test/v1"
        s.configuration.model = "fixture"
        s.mode = .quick
        let blocks = ["FIRST_SECTION", "MISSING_SECTION"].enumerated().map { i, label in
            ReadingBlock(id: i + 1, text: label + String(repeating: " ticket", count: 310),
                         sourceBox: .init(x: 0.12, y: 0.8 - Double(i) * 0.15, width: 0.68, height: 0.07))
        }
        let input = blocks.map(\.text).joined(separator: "\n\n")
        let output = try await APIClient(session: session).translate(input, settings: s, apiKey: "stub",
            fromImageText: true, preserveBlocks: true, readingBlocks: blocks)
        let rows = try XCTUnwrap(output.blocks)
        XCTAssertEqual(calls.value, 2)
        XCTAssertEqual(rows.map(\.sourceBox), blocks.map(\.sourceBox))
        XCTAssertEqual(rows.map(\.text), ["本组已翻译", blocks[1].text])
        XCTAssertEqual(rows.map(\.untranslated), [nil, true])
        let cache = TranslationCache()
        await cache.insert(output, for: "screen")
        let stats = await cache.statistics()
        XCTAssertEqual(stats.count, 0)
    }
}

import XCTest
import UIKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
@testable import ScreenTranslate

@MainActor
final class TranslationReviewIntegrationTests: XCTestCase {
    func testForgotPasswordCaptionThroughActionAndReopenedHistory() async throws {
        try await checkDrawnCaption("パスワードをお忘れの方", "Forgot password", "忘记密码")
    }

    func testSeeDetailsCaptionThroughActionAndReopenedHistory() async throws {
        try await checkDrawnCaption("詳細はこちら", "See details", "查看详情")
    }

    func testBillCaptionThroughActionAndReopenedHistory() async throws {
        try await checkDrawnCaption("お会計", "Bill", "结账")
    }

    private func checkDrawnCaption(_ japanese: String, _ english: String, _ chinese: String) async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let label = "\(japanese) / \(english)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 44, weight: .medium), .foregroundColor: UIColor.black
        ]
        let size = label.size(withAttributes: attributes)
        let bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 120, height: ceil(size.height) + 120)
        let data = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(bounds)
            label.draw(at: CGPoint(x: 60, y: 60), withAttributes: attributes)
        }
        try await checkButtonImage(data, japanese: japanese, english: english, chinese: chinese)
    }

    func testShoppingCheckoutOCRThroughActionAndReopenedHistory() async throws {
        try await checkBilingualButton("02-shopping-ja-en-dark", japanese: "購入手続きへ", english: "Checkout", chinese: "去结算")
    }

    func testTransitDetailsOCRThroughActionAndReopenedHistory() async throws {
        try await checkBilingualButton("04-transit-ja-en", japanese: "詳細を見る", english: "View details", chinese: "查看详情")
    }

    private func checkBilingualButton(_ name: String, japanese: String, english: String, chinese: String) async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "png"))
        let data = try Data(contentsOf: url)
        try await checkButtonImage(data, japanese: japanese, english: english, chinese: chinese)
    }

    private func checkButtonImage(_ data: Data, japanese: String, english: String, chinese: String) async throws {
        try keepImage(UIImage(data: data), chinese + "-原图")
        let reading = try await OCRService().recognize(data, source: .automatic, mode: .professional)
        let text = XCTAttachment(string: reading.text)
        text.name = chinese + "-实际识字"
        text.lifetime = .keepAlways
        add(text)
        // Keep the spacing, punctuation, block kind and box recognized on device.
        var block = try XCTUnwrap(reading.blocks.first { $0.text.contains(japanese) && $0.text.contains(english) })
        XCTAssertNotNil(block.sourceBox)
        block.id = 1
        let source = block.text
        let recognized = OCRResult(text: source, languages: reading.languages, lowConfidence: false, blocks: [block])
        let suite = "ScreenTranslate.BilingualButton.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let fixture = try actionStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        func reopen() -> SettingsStore { SettingsStore(defaults: defaults, directory: directory, keychain: fixture.keychain) }
        let store = reopen(), (pipeline, session) = pipeline()
        defer { session.invalidateAndCancel() }
        try store.save(fixture.settings, keys: [:])
        func checkSaved(_ result: TranslationResult, _ expected: String, _ label: String) throws {
            let saved = try XCTUnwrap(reopen().history.first)
            XCTAssertEqual(saved, result)
            XCTAssertEqual(saved.original, source)
            XCTAssertEqual(saved.translated, expected)
            XCTAssertFalse(saved.incomplete)
            XCTAssertNil(saved.warning)
            if let rows = saved.blocks {
                XCTAssertEqual(rows.map(\.original), [source])
                XCTAssertEqual(rows.map(\.sourceBox), [block.sourceBox])
                XCTAssertEqual(rows.map(\.text), [expected])
            }
            try keepCard(saved, chinese + "-" + label)
        }

        let work = LocalWork(source, blocks: [block])
        let plan = ChineseScreen(rows: work.pending(nil), japaneseContext: true)
        XCTAssertEqual(plan.groups[.japanese]?.map(\.text), [japanese])
        XCTAssertEqual(plan.groups[.english]?.map(\.text), [english])
        let answers = Dictionary(uniqueKeysWithValues: plan.groups.values.flatMap { $0.map { ($0.index, chinese) } })
        let joined = plan.joined(answers)
        let local = try await work.run(retryMissing: false, checkChinese: true, partial: plan.partial(answers),
            batch: { requests, accept in
                for row in requests { if let answer = joined[row.index] { accept(row.index, answer) } }
            }, single: { _ in XCTFail("Unexpected retry"); return "" })
        XCTAssertEqual(local.failures, 0)
        let system = TranslationResult(original: source, translated: local.output.text, sourceLanguages: reading.languages,
            target: "中文", engine: "系统翻译", elapsed: 0, warning: local.warning, imageMode: .text,
            blocks: try XCTUnwrap(local.output.blocks))
        try store.record(system)
        let localText = source.replacingOccurrences(of: japanese, with: chinese).replacingOccurrences(of: english, with: chinese)
        try checkSaved(system, localText, "本机分译")

        let both = chinese + " / " + chinese
        for format in PriceFormat.allCases {
            try store.change { $0.aiLayout = format == .professional ? .detailed : .concise }
            let (settings, key) = try store.credentials()
            for split in [false, true] {
                let answer = split ? both : chinese
                let calls = format == .professional
                    ? priceReply([answer], format: format, rows: [source])
                    : expectImageReply((format == .numbered ? "[1] " : "") + answer,
                                       source: .automatic, target: .simplifiedChinese, rows: [source])
                var result = try await pipeline.recognizedText(recognized, settings: settings.forAction, key: key, forceRefresh: true)
                result.module = .image
                XCTAssertEqual(calls.value, 1)
                XCTAssertEqual(result.resolvedTarget, .simplifiedChinese)
                XCTAssertEqual(result.sourceChoice, .automatic)
                XCTAssertFalse(result.incomplete)
                XCTAssertNil(result.warning)
                try store.record(result)
                try checkSaved(result, answer, format.rawValue + (split ? "-分译" : "-合译"))
                if format == .plain {
                    XCTAssertNil(result.blocks)
                } else {
                    XCTAssertEqual(result.blocks?.count, 1)
                    let revised = split ? chinese : both
                    let checked = try await reviewAction(result, id: 1, answer: revised, succeeds: true, store: store, pipeline: pipeline)
                    try checkSaved(checked, revised, format.rawValue + (split ? "-核对改合译" : "-核对改分译"))
                }
            }
        }
    }

    func testLunchMenuOCRCaptionsReachLocalAIReviewAndReloadedHistory() async throws {
        let (image, reading) = try await JapaneseIntegrationTests.recognizedLunchMenu()
        try keepImage(UIImage(data: image), "日英午餐菜单原图")
        let names = [("ランチメニュー", "Lunch menu", "午餐菜单"), ("コーヒー", "Coffee", "咖啡"), ("紅茶", "Tea", "红茶")]
        // Use the actual OCR spacing, kinds and boxes for these three rows.
        let labels = try names.enumerated().map { index, name in
            var block = try XCTUnwrap(reading.blocks.first { $0.text.contains(name.0) && $0.text.contains(name.1) })
            XCTAssertNotNil(block.sourceBox)
            block.id = index + 1
            return block
        }
        let rows = labels.map(\.text)
        let source = rows.joined(separator: "\n\n")
        let words = Dictionary(uniqueKeysWithValues: names.flatMap { [($0.0, $0.2), ($0.1, $0.2)] })
        let work = LocalWork(source, blocks: labels)
        let plan = ChineseScreen(rows: work.pending(nil), japaneseContext: true)
        XCTAssertEqual(plan.languages, [.japanese, .english])
        var answers = [Int:String]()
        for request in plan.groups.values.flatMap({ $0 }) {
            answers[request.index] = try XCTUnwrap(words[request.text], request.text)
        }
        let joined = plan.joined(answers)
        let local = try await work.run(retryMissing: false, partial: plan.partial(answers), batch: { requests, accept in
            for request in requests { if let text = joined[request.index] { accept(request.index, text) } }
        }, single: { _ in XCTFail("Unexpected retry"); return "" })
        XCTAssertEqual(local.failures, 0)
        XCTAssertNil(local.warning)
        let localRows = try XCTUnwrap(local.output.blocks)
        XCTAssertEqual(localRows.map(\.text), zip(rows, names).map { row, name in
            row.replacingOccurrences(of: name.0, with: name.2).replacingOccurrences(of: name.1, with: name.2)
        })
        let store = try actionStore(), (pipeline, _) = pipeline()
        let system = TranslationResult(original: source, translated: local.output.text, sourceLanguages: "日语、英语",
            target: "中文", engine: "系统翻译", elapsed: 0, warning: local.warning, imageMode: .text, blocks: localRows)
        try store.record(system)
        store.refreshRecent()
        XCTAssertEqual(store.history.first, system)
        try keepCard(system, "日英菜单本机分译")

        let recognized = OCRResult(text: source, languages: reading.languages, lowConfidence: false, blocks: labels)
        for format in PriceFormat.allCases {
            try store.change { $0.aiLayout = format == .professional ? .detailed : .concise }
            let (settings, key) = try store.credentials()
            for split in [false, true] {
                let values = names.map { split ? "\($0.2) / \($0.2)" : $0.2 }
                let calls: RequestCounter
                if format == .professional {
                    calls = priceReply(values, format: format, rows: rows)
                } else {
                    let reply = values.enumerated().map { format == .numbered ? "[\($0.offset+1)] \($0.element)" : $0.element }
                    calls = expectImageReply(reply.joined(separator: "\n"), source: .automatic,
                                             target: .simplifiedChinese, rows: rows)
                }
                var result = try await pipeline.recognizedText(recognized, settings: settings.forAction, key: key, forceRefresh: true)
                result.module = .image
                XCTAssertEqual(calls.value, 1)
                XCTAssertEqual(result.resolvedTarget, .simplifiedChinese)
                XCTAssertFalse(result.incomplete)
                XCTAssertNil(result.warning)
                XCTAssertEqual(result.translated.split(whereSeparator: \.isNewline).map(String.init), values)
                try store.record(result)
                store.refreshRecent()
                XCTAssertEqual(store.history.first, result)
                try keepCard(result, "日英菜单-" + format.rawValue + (split ? "-分译" : "-合译"))
                if format == .plain {
                    XCTAssertNil(result.blocks)
                } else {
                    XCTAssertEqual(result.blocks?.map(\.sourceBox), labels.map(\.sourceBox))
                    for (i, name) in names.enumerated() {
                        let revised = split ? name.2 : name.2 + " / " + name.2
                        result = try await reviewAction(result, id: i + 1, answer: revised, succeeds: true,
                                                        store: store, pipeline: pipeline)
                        XCTAssertFalse(result.incomplete)
                        XCTAssertEqual(store.history.first, result)
                    }
                    XCTAssertEqual(result.blocks?.compactMap(\.original), rows)
                    try keepCard(result, "日英菜单核对-" + format.rawValue + (split ? "-改合译" : "-改分译"))
                }
            }
        }
    }

    func testPriceFirstThenMissingLinePersistsBothCorrections() async throws {
        try await checkPriceAndGap(order: [1, 2])
    }

    func testMissingLineFirstThenPricePersistsBothCorrections() async throws {
        try await checkPriceAndGap(order: [2, 1])
    }

    private func checkPriceAndGap(order: [Int]) async throws {
        let suite = "ScreenTranslate.PriceGap.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let fixture = try actionStore()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        // Constructing another store reads the file without the first store's pending edits.
        func reopen() -> SettingsStore { SettingsStore(defaults: defaults, directory: directory, keychain: fixture.keychain) }
        let store = reopen(), (pipeline, _) = pipeline()
        var settings = fixture.settings
        settings.aiLayout = .concise
        try store.save(settings, keys: [:])
        let source = ["Coffee 450 yen", "Tea 300 yen"]
        let corrected = ["Coffee 460 yen", "Tea 300 yen"]
        let zh = ["咖啡 460 日元", "茶 300 日元"]
        let prefix = order.first == 1 ? "先改价" : "先补漏行"
        let data = imageInput(source)
        try await insertReading(source, data: data, source: .automatic, into: pipeline, settings: store.settings)
        let calls = RequestCounter()
        StubURLProtocol.registry.set { request in
            calls.increment()
            let first = calls.value == 1
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String:Any])
            let messages = try XCTUnwrap(body["messages"] as? [[String:String]])
            XCTAssertEqual(messages.last?["content"], first ? "[1] Coffee 450 yen\n[2] Tea 300 yen" : "[1] Tea 300 yen")
            let text = first ? "[1] 咖啡 45 日元\n[2]" : "[1]"
            let reply = ["choices": [["message": ["content": text], "finish_reason": "stop"]]]
            return (200, try JSONSerialization.data(withJSONObject: reply))
        }
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        defer { model.cancel() }
        model.open(data, languages: store.settings.actionLanguages)
        try await waitForImage(model)
        let original = try XCTUnwrap(model.result, model.error ?? "")
        XCTAssertEqual(calls.value, 2)
        XCTAssertTrue(original.incomplete)
        XCTAssertEqual(original.unverifiedCoverage, true)
        XCTAssertEqual(original.blocks?.map(\.checkNumbers), [true, nil])
        XCTAssertEqual(original.blocks?.map(\.missingLine), [nil, true])
        XCTAssertTrue(reopen().history.isEmpty)
        let initialCache = await pipeline.cache.statistics()
        XCTAssertEqual(initialCache.count, 0)
        try keepImage(UIImage(data: data), prefix + "-原图")
        try keepCard(original, prefix + "-错价且漏行")
        for (step, id) in order.enumerated() {
            let visible = try XCTUnwrap(model.result)
            let editor = TranslationBlockReviewModel(selection: .init(result: visible, blockID: id),
                imageData: data, pipeline: pipeline)
            XCTAssertEqual(editor.correctedText, source[id - 1])
            editor.drafts = [corrected[id - 1]]
            let requests = RequestCounter()
            StubURLProtocol.registry.set { request in
                requests.increment()
                let (_, document) = try Self.input(request)
                XCTAssertEqual(document.blocks.map(\.text), [corrected[id - 1]])
                return try Self.response([.init(id: 1, text: zh[id - 1])])
            }
            editor.retranslate(using: store) { expected, updated in
                try model.applyReview(updated, expected: expected)
            }
            try await waitUntilIdle(editor)
            XCTAssertTrue(editor.completed, editor.error ?? "")
            XCTAssertNil(editor.error)
            XCTAssertEqual(requests.value, 1)
            let current = try XCTUnwrap(model.result)
            XCTAssertEqual(current.id, original.id)
            XCTAssertEqual(current.hasReviewedSource, true)
            XCTAssertEqual(current.blocks?[id - 1].original, corrected[id - 1])
            XCTAssertEqual(current.blocks?[id - 1].text, zh[id - 1])
            XCTAssertEqual(current.blocks?.map(\.sourceBox), original.blocks?.map(\.sourceBox))
            if step == 0 {
                XCTAssertTrue(current.incomplete)
                XCTAssertEqual(current.hasMissingRows, id == 1)
                XCTAssertEqual(current.unverifiedCoverage == true, id == 2)
                XCTAssertEqual(current.warning, id == 1 ? NumberedLines.missingWarning(for: current.blocks ?? [])
                                                       : ProfessionalLayout.numberMismatchWarning(for: current.blocks ?? []))
                XCTAssertTrue(store.history.isEmpty)
                XCTAssertTrue(reopen().history.isEmpty)
                try keepCard(current, prefix + "-核对第一步")
            } else {
                XCTAssertFalse(current.incomplete)
                XCTAssertNil(current.unverifiedCoverage)
                XCTAssertNil(current.warning)
                XCTAssertEqual(store.history, [current])
                let disk = reopen()
                XCTAssertEqual(disk.history, [current])
                let loaded = try XCTUnwrap(disk.history.first)
                XCTAssertEqual(loaded.blocks?.compactMap(\.original), corrected)
                XCTAssertEqual(loaded.blocks?.map(\.text), zh)
                XCTAssertEqual(loaded.original, corrected.joined(separator: "\n\n"))
                XCTAssertEqual(loaded.translated, zh.joined(separator: "\n\n"))
                XCTAssertEqual(ReaderRetranslation.savedInput(loaded).map(\.text), corrected)
                XCTAssertTrue(loaded.blocks?.allSatisfy { $0.missingLine != true && $0.checkNumbers != true } == true)
                try keepCard(loaded, prefix + "-新建存储重读历史")
                try keepImage(await model.renderedImage(), prefix + "-整图核对完成")
            }
        }
    }

    func testDessertCaptionAndUploadAcrossAIReviewAndHistory() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let rows = ["デザート / Desserts", "注文する / Upload"]
        let good = ["甜点", "下单 / 上传"]
        let saved = try await actionResult(rows, translations: good, store: store, pipeline: pipeline)
        XCTAssertFalse(saved.incomplete)
        try store.record(saved)
        try keepCard(saved, "甜点合译与独立操作")
        let split = try await reviewAction(saved, id: 1, answer: "甜点 / 甜点", succeeds: true,
                                           store: store, pipeline: pipeline)
        try keepCard(split, "甜点分译与独立操作")
        let clean = try await reviewAction(split, id: 1, answer: "甜点", succeeds: true,
                                           store: store, pipeline: pipeline)
        for bad in ["订单 / 订单", "上传 / 上传"] {
            _ = try await reviewAction(clean, id: 2, answer: bad, succeeds: false, store: store, pipeline: pipeline)
            let before = await pipeline.cache.statistics()
            let damaged = try await actionResult(rows, translations: ["甜点 / 甜点",bad], store: store, pipeline: pipeline)
            XCTAssertTrue(damaged.incomplete)
            XCTAssertEqual(damaged.blocks?.filter { $0.untranslated == true }.map(\.id), [2])
            let after = await pipeline.cache.statistics()
            XCTAssertEqual(after, before)
            try store.record(damaged)
            store.refreshRecent()
            XCTAssertEqual(store.history, [clean])
        }
        try store.change { $0.aiLayout = .concise }
        let data = imageInput(rows)
        try await insertReading(rows, data: data, source: .automatic, into: pipeline, settings: store.settings)
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        defer { model.cancel() }
        for tagged in [true, false] {
            for title in ["甜点", "甜点 / 甜点"] {
                func reply(_ second: String) -> RequestCounter {
                    let body = tagged ? "[1] \(title)\n[2] \(second)" : "\(title)\n\(second)"
                    return expectImageReply(body, source: .automatic, target: .simplifiedChinese, rows: rows)
                }
                let ok = reply("下单 / 上传")
                if model.result == nil { model.open(data, languages: store.settings.actionLanguages) }
                else { model.translate(force: true) }
                try await waitForImage(model)
                XCTAssertEqual(ok.value, 1)
                XCTAssertNil(model.error)
                let previous = try XCTUnwrap(model.result)
                XCTAssertFalse(previous.incomplete)
                XCTAssertTrue(previous.translated.contains(title))
                XCTAssertTrue(previous.translated.contains("上传"))
                let history = store.history
                XCTAssertEqual(history.first, previous)
                let cache = await pipeline.cache.statistics()
                for wrong in ["订单 / 订单", "上传 / 上传"] {
                    let calls = reply(wrong)
                    model.translate(force: true)
                    try await waitForImage(model)
                    XCTAssertEqual(calls.value, 1)
                    XCTAssertTrue(model.error?.contains("重试") == true)
                    XCTAssertEqual(model.result, previous)
                    store.refreshRecent()
                    XCTAssertEqual(store.history, history)
                    let after = await pipeline.cache.statistics()
                    XCTAssertEqual(after, cache)
                }
            }
        }
    }

    func testRepeatedRecognitionKeepsNumericFieldsAcrossReflow() {
        func lost(_ old: [String], _ new: [String], override: String? = nil, useBlocks: Bool = true) -> Bool {
            func inputs(_ lines: [String]) -> [ReadingBlock] {
                lines.enumerated().map { ReadingBlock(id: $0.offset + 1, text: $0.element,
                    sourceBox: .init(x: 0.1, y: 0.85 - Double($0.offset) * 0.15, width: 0.8, height: 0.1)) }
            }
            var previous = TranslationResult(original: old.joined(separator: "\n"), translated: "已核对的译文",
                sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0)
            previous.module = .image
            if useBlocks { previous.unpairedSourceBlocks = inputs(old) }
            let candidate = OCRResult(text: override ?? new.joined(separator: "\n"), languages: "英语",
                                      lowConfidence: false, blocks: useBlocks ? inputs(new) : [])
            return ReaderRetranslation.losesSource(previous, candidate: candidate)
        }
        let rows = ["Coffee 450 yen", "Tea 300 yen"]
        let missing = ["Coffee", "Tea 300 yen"]
        XCTAssertTrue(lost(rows, missing))
        XCTAssertTrue(lost(rows, missing, override: rows.joined(separator: "\n")))
        XCTAssertTrue(lost(rows, ["Coffee 45 yen", "Tea 300 yen"]))
        XCTAssertTrue(lost(rows, ["Coffee 300 yen", "Tea 450 yen"]))
        XCTAssertTrue(lost(rows, ["Coffee", "Tea 450 yen 300 yen"]))
        XCTAssertTrue(lost([rows[0]], ["Coffee"]))
        XCTAssertTrue(lost([rows[0]], ["Coffee 45 yen"], useBlocks: false))
        XCTAssertTrue(lost(["Order AB-0019"], ["Order AB-019"]))
        XCTAssertTrue(lost(["Order AB-0019"], ["Order AZ-0019"]))
        XCTAssertTrue(lost(["Order AB19"], ["Order AB18"]))
        XCTAssertTrue(lost(["Order #19, quantity 1"], ["Order #19, quantity"]))
        XCTAssertTrue(lost(["Start 2026/12/03"], ["Start 2026/03/12"]))
        XCTAssertTrue(lost(["Count 2","Amount 2"], ["Count", "Amount 2"]))
        XCTAssertTrue(lost(["Price 4.50"], ["Price 450"]))
        XCTAssertFalse(lost(rows, ["Coffee 450 yen Tea 300 yen"]))
        XCTAssertFalse(lost(rows, ["Coffee", "450 yen", "Tea 300 yen"]))
        XCTAssertFalse(lost(["Coffee 2","450 yen"], ["Coffee 2 450 yen"]))
        XCTAssertFalse(lost(["Coffee 2 450 yen"], ["Coffee 2","450 yen"]))
        XCTAssertFalse(lost(["Coffee 1,450 yen", "Tea 2,300 yen"], ["Coffee 1450 yen Tea 2300 yen"]))
        XCTAssertFalse(lost(["Coffee 1450 yen"], ["Coffee １，４５０ yen"]))
        XCTAssertFalse(lost(["Coffee 1450 yen"], ["Coffee 1 450 yen"]))
        XCTAssertFalse(lost(["Order AB-0019"], ["Order ab-0019"]))
        XCTAssertFalse(lost(["Cofee 450 yen", "Tea 300 yen"], rows))
    }

    func testPictureAndReaderStopLossOfAmountsBeforeAnyRequest() async throws {
        for count in [1, 2] {
            let store = try actionStore(), (pipeline, _) = pipeline()
            try store.change { $0.aiLayout = .concise }
            let rows = Array(["Coffee 450 yen", "Tea 300 yen"].prefix(count))
            let data = imageInput(rows)
            try await insertReading(rows, data: data, source: .automatic, into: pipeline, settings: store.settings)
            let model = ImageModuleModel(store: store, pipeline: pipeline)
            defer { model.cancel() }
            let initial = expectImageReply(count == 1 ? "[1] 咖啡 450 日元" : "[1] 咖啡 450 日元\n[2] 茶 300 日元",
                source: .automatic, target: .simplifiedChinese, rows: rows)
            model.open(data, languages: store.settings.actionLanguages)
            try await waitForImage(model)
            XCTAssertEqual(initial.value, 1)
            let prior = try XCTUnwrap(model.result, model.error ?? "")
            let cache = await pipeline.cache.statistics()
            let blocked = plainReply("不应请求")
            for (i, changed) in ["Coffee", "Coffee 45 yen"].enumerated() {
                var bad = rows
                bad[0] = changed
                for reader in [false,true] {
                    try await insertReading(bad, data: data, source: .english, into: pipeline, settings: store.settings)
                    if reader {
                        do {
                            _ = try await imageRevision(prior, data: data, source: .english, target: .japanese,
                                                       store: store, pipeline: pipeline)
                            XCTFail("Lost an amount")
                        } catch let warning as ReaderRetranslation.Notice {
                            XCTAssertTrue(warning.message.contains("数字"))
                        }
                    } else {
                        model.selectActionLanguages(source: .english, target: .japanese)
                        try await waitForImage(model)
                        XCTAssertTrue(model.error?.contains("数字") == true)
                        XCTAssertTrue(model.error?.contains("保留") == true)
                        XCTAssertTrue(model.error?.contains("重试") == true)
                    }
                    XCTAssertEqual(model.result, prior)
                    XCTAssertEqual(model.languageSettings.source, .automatic)
                    XCTAssertEqual(blocked.value, 0)
                    let remaining = await pipeline.ocrCache.statistics()
                    XCTAssertEqual(remaining.count, 1)
                    store.refreshRecent()
                    XCTAssertEqual(store.history, [prior])
                    let after = await pipeline.cache.statistics()
                    XCTAssertEqual(after, cache)
                }
                try keepImage(await model.renderedImage(), "\(count)行-金额受保护-\(i)")
            }
            try await insertReading(rows, data: data, source: .english, into: pipeline, settings: store.settings)
            let full = expectImageReply(count == 1 ? "[1] コーヒー 450 円" : "[1] コーヒー 450 円\n[2] お茶 300 円",
                                        source: .english, target: .japanese, rows: rows)
            model.retry()
            try await waitForImage(model)
            XCTAssertEqual(full.value, 1)
            XCTAssertNil(model.error)
            XCTAssertEqual(model.languageSettings.target, .japanese)
            XCTAssertEqual(store.history.first?.blocks?.compactMap(\.original), rows)
            XCTAssertEqual(store.history.map(\.id), [prior.id])
            try keepImage(await model.renderedImage(), "\(count)行-完整金额重试")
        }
    }

    private enum PriceFormat: String, CaseIterable {
        case numbered, plain, professional
    }

    private func priceReply(_ lines: [String], format: PriceFormat, rows: [String]) -> RequestCounter {
        if format == .professional {
            let counter = RequestCounter()
            StubURLProtocol.registry.set { request in
                counter.increment()
                let (_, document) = try Self.input(request)
                XCTAssertEqual(document.blocks.map(\.text), rows)
                return try Self.response(lines.enumerated().map { .init(id: $0.offset + 1, text: $0.element) })
            }
            return counter
        }
        let reply = lines.enumerated().map { format == .numbered ? "[\($0.offset+1)] \($0.element)" : $0.element }
        return expectImageReply(reply.joined(separator: "\n"), source: .english, target: .simplifiedChinese, rows: rows)
    }

    func testAllPriceFormatsProtectPictureReaderHistoryAndCache() async throws {
        for format in PriceFormat.allCases {
            let store = try actionStore(), (pipeline, _) = pipeline()
            try store.change { $0.aiLayout = format == .professional ? .detailed : .concise }
            let direction = ActionLanguages(source: .english, target: .simplifiedChinese, smart: false, keepChinese: true)
            let rows = ["Coffee 450 yen", "Tea 300 yen"]
            let correct = ["咖啡 450 日元", "茶 300 日元"]
            let data = imageInput(rows)
            let model = ImageModuleModel(store: store, pipeline: pipeline)
            defer { model.cancel() }
            try await insertReading(rows, data: data, source: .english, into: pipeline, settings: store.settings)
            let initial = priceReply(correct, format: format, rows: rows)
            model.open(data, languages: direction)
            try await waitForImage(model)
            XCTAssertEqual(initial.value, 1)
            let prior = try XCTUnwrap(model.result, model.error ?? "")
            XCTAssertFalse(prior.incomplete)
            let cache = await pipeline.cache.statistics()
            XCTAssertEqual(cache.count, 1)
            let cases = [["咖啡 300 日元", "茶 450 日元"], ["咖啡 450 日元", "茶"]]
            for (i, wrong) in cases.enumerated() {
                let ids = i == 0 ? [1,2] : [2]
                let prompt = i == 0 ? "第 1、2 段" : "第 2 段"
                let calls = priceReply(wrong, format: format, rows: rows)
                model.translate(force: true)
                try await waitForImage(model)
                XCTAssertEqual(calls.value, 1)
                XCTAssertTrue(model.error?.contains(prompt) == true, model.error ?? format.rawValue)
                XCTAssertTrue(model.error?.contains("重试") == true)
                XCTAssertEqual(model.result, prior)
                for withImage in [true, false] {
                    let previous = try XCTUnwrap(withImage ? model.result : store.history.first)
                    let held = try await imageRevision(previous, data: withImage ? data : nil, source: .english,
                                                       target: .simplifiedChinese, store: store, pipeline: pipeline)
                    XCTAssertTrue(held.incomplete)
                    XCTAssertEqual(held.unverifiedCoverage, true)
                    XCTAssertEqual(held.blocks?.filter { $0.checkNumbers == true }.map(\.id), ids)
                    if withImage {
                        XCTAssertThrowsError(try model.applyReview(held, expected: previous))
                    } else {
                        XCTAssertThrowsError(try store.commitRevision(held, replacing: previous)) {
                            XCTAssertTrue($0.localizedDescription.contains(prompt))
                        }
                    }
                    var fixed = held
                    for id in ids {
                        var row = try XCTUnwrap(fixed.blocks?[id-1])
                        row.text = correct[id-1]
                        fixed = try TranslationReview.replacing(in: fixed, blockID: id, with: row)
                        XCTAssertEqual(fixed.incomplete, id != ids.last)
                    }
                    XCTAssertNil(fixed.unverifiedCoverage)
                    XCTAssertNil(fixed.warning)
                }
                XCTAssertEqual(calls.value, 3)
                store.refreshRecent()
                XCTAssertEqual(store.history, [prior])
                XCTAssertEqual(model.result, prior)
                let unchanged = await pipeline.cache.statistics()
                XCTAssertEqual(unchanged, cache)
                try keepCard(prior, format.rawValue + (i == 0 ? "-互换后仍为原价" : "-缺价后仍为原价"))
            }
            let retry = priceReply(correct, format: format, rows: rows)
            model.retry()
            try await waitForImage(model)
            XCTAssertEqual(retry.value, 1)
            XCTAssertNil(model.error)
            XCTAssertEqual(model.result?.id, prior.id)
            XCTAssertEqual(model.result?.incomplete, false)
            XCTAssertEqual(store.history.first, model.result)
            let larger = ["Coffee 1,450 yen", "Tea 2,300 yen"]
            let largeImage = imageInput(larger)
            try await insertReading(larger, data: largeImage, source: .english, into: pipeline, settings: store.settings)
            let grouped = priceReply(["咖啡 1450 日元", "茶 2300 日元"], format: format, rows: larger)
            model.open(largeImage, languages: direction)
            try await waitForImage(model)
            XCTAssertEqual(grouped.value, 1)
            XCTAssertNil(model.error)
            XCTAssertEqual(model.result?.incomplete, false)
            XCTAssertTrue(store.history.first?.translated.contains("1450") == true)
            XCTAssertTrue(store.history.first?.translated.contains("2300") == true)
            let saved = await pipeline.cache.statistics()
            XCTAssertEqual(saved.count, 2)
        }
    }

    private func checkReviewedPicture(action: Bool) async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        try store.change {
            $0.aiLayout = .concise
            if !action { $0.source = .english; $0.target = .simplifiedChinese; $0.smartTarget = false }
        }
        let rows = ["Coffee 450 yen", "Order number 18", "Tea 300 yen"]
        let fixed = ["Coffee 460 yen", "Order number 19", "Tea 300 yen"]
        let zh = ["咖啡 460 日元", "订单号 19", "茶 300 日元"]
        let ja = ["コーヒー 460 円", "注文番号 19", "お茶 300 円"]
        let image = imageInput(rows)
        let prefix = action ? "操作按钮" : "独立识图"
        let source: SourceLanguage = action ? .automatic : .english
        func numbered(_ lines: [String]) -> String {
            lines.enumerated().map { "[\($0.offset + 1)] \($0.element)" }.joined(separator: "\n")
        }
        for language in [SourceLanguage.automatic, .english] {
            try await insertReading(rows, data: image, source: language, into: pipeline, settings: store.settings)
        }
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        defer { model.cancel() }
        let first = expectImageReply("[1] 咖啡 450 日元\n[2] 订单号 18\n[3] 茶 300 日元",
                                     source: source, target: .simplifiedChinese, rows: rows)
        model.open(image, languages: action ? store.settings.actionLanguages : nil)
        try await waitForImage(model)
        XCTAssertEqual(first.value, 1)
        let prior = try XCTUnwrap(model.result, model.error ?? "")
        let boxes = try XCTUnwrap(prior.blocks?.compactMap(\.sourceBox))
        XCTAssertEqual(boxes.count, 3)
        let ocrBefore = await pipeline.ocrCache.statistics()
        try keepImage(UIImage(data: image), prefix + "-核对前原图")
        try keepImage(await model.renderedImage(), prefix + "-核对前译图")
        for index in [0, 1] {
            let visible = try XCTUnwrap(model.result)
            let editor = TranslationBlockReviewModel(selection: .init(result: visible, blockID: index + 1),
                                                     imageData: image, pipeline: pipeline)
            XCTAssertEqual(editor.correctedText, rows[index])
            editor.drafts = [fixed[index]]
            let count = RequestCounter()
            StubURLProtocol.registry.set { request in
                count.increment()
                let (_, input) = try Self.input(request)
                XCTAssertEqual(input.blocks.map(\.text), [fixed[index]])
                return try Self.response([.init(id: 1, text: zh[index])])
            }
            editor.retranslate(using: store) { expected, next in
                if !action && index == 1 {
                    // History detail changed the order number while the picture was open.
                    _ = try store.commitRevision(next, replacing: expected)
                } else {
                    try model.applyReview(next, expected: expected)
                }
            }
            try await waitUntilIdle(editor)
            XCTAssertTrue(editor.completed, editor.error ?? "")
            XCTAssertEqual(count.value, 1)
            store.refreshRecent()
            XCTAssertEqual(store.history.first?.blocks?[index].original, fixed[index])
            XCTAssertEqual(store.history.first?.hasReviewedSource, true)
        }
        func verify(_ result: TranslationResult, _ translated: [String], plain: Bool = false) throws {
            XCTAssertEqual(result.id, prior.id)
            XCTAssertEqual(result.hasReviewedSource, true)
            XCTAssertEqual(result.original, fixed.joined(separator: "\n\n"))
            XCTAssertEqual(result.incomplete, false)
            let input = ReaderRetranslation.savedInput(result)
            XCTAssertEqual(input.map(\.text), fixed)
            XCTAssertEqual(input.compactMap(\.sourceBox), boxes)
            if plain {
                XCTAssertNil(result.blocks)
                XCTAssertEqual(result.translated, translated.joined(separator: "\n"))
            } else {
                XCTAssertEqual(result.blocks?.map(\.text), translated)
                XCTAssertEqual(result.blocks?.compactMap(\.original), fixed)
            }
            store.refreshRecent()
            XCTAssertEqual(store.history.map(\.id), [prior.id])
            XCTAssertEqual(store.history.first, result)
        }
        try verify(try XCTUnwrap(store.history.first), zh)
        if !action {
            let stale = try XCTUnwrap(model.result)
            let calls = plainReply("不应请求")
            do {
                _ = try await imageRevision(stale, data: image, source: .automatic, target: .simplifiedChinese,
                                            store: store, pipeline: pipeline)
                XCTFail("A stale reader must not resubmit the old order number")
            } catch TranslationError.reviewConflict {}
            XCTAssertEqual(calls.value, 0)
        }
        let refresh = expectImageReply(numbered(zh), source: source, target: .simplifiedChinese, rows: fixed)
        model.translate(force: true)
        try await waitForImage(model)
        XCTAssertEqual(refresh.value, 1)
        XCTAssertNil(model.error)
        try verify(try XCTUnwrap(model.result), zh)
        try keepImage(await model.renderedImage(), prefix + "-整图重译")
        let reviewed = try XCTUnwrap(model.result)
        let change = expectImageReply(ja.joined(separator: "\n"), source: .english, target: .japanese, rows: fixed)
        if action {
            model.selectActionLanguages(source: .english, target: .japanese)
            try await waitForImage(model)
        } else {
            let next = try await imageRevision(reviewed, data: image, source: .english, target: .japanese,
                                               store: store, pipeline: pipeline)
            try model.applyReview(next, expected: reviewed)
        }
        XCTAssertEqual(change.value, 1)
        try verify(try XCTUnwrap(model.result), ja, plain: true)
        for step in 1...2 {
            let calls = expectImageReply(numbered(ja), source: .english, target: .japanese, rows: fixed)
            model.translate(force: true)
            try await waitForImage(model)
            XCTAssertEqual(calls.value, 1)
            XCTAssertNil(model.error)
            try verify(try XCTUnwrap(model.result), ja)
            try keepImage(await model.renderedImage(), prefix + "-换日语后重译-\(step)")
        }
        // Reading with the picture and history without it must both reuse the same input.
        for hasImage in [true, false] {
            let old = try XCTUnwrap(store.history.first)
            var pair = ReaderLanguagePair(old, settings: store.settings)
            pair.source = .automatic; pair.target = .simplifiedChinese
            XCTAssertFalse(pair.needsRecognition(old, hasImage: hasImage))
            let calls = expectImageReply(numbered(zh), source: .automatic, target: .simplifiedChinese, rows: fixed)
            let next = try await imageRevision(old, data: hasImage ? image : nil, source: pair.source,
                                               target: pair.target, store: store, pipeline: pipeline)
            XCTAssertEqual(calls.value, 1)
            if hasImage { try model.applyReview(next, expected: old) }
            else { _ = try store.commitRevision(next, replacing: old) }
            try verify(next, zh)
            try keepCard(next, prefix + (hasImage ? "-阅读重译" : "-历史重译"))
        }
        let ocrAfter = await pipeline.ocrCache.statistics()
        XCTAssertEqual(ocrAfter, ocrBefore)
        XCTAssertEqual(store.settings.source, action ? .chinese : .english)
        XCTAssertEqual(store.settings.target, action ? .japanese : .simplifiedChinese)
        // A new opening of the original pixels is independent of this correction.
        let fresh = expectImageReply("[1] 咖啡 450 日元\n[2] 订单号 18\n[3] 茶 300 日元",
                                     source: source, target: .simplifiedChinese, rows: rows)
        model.open(image, languages: action ? store.settings.actionLanguages : nil)
        try await waitForImage(model)
        XCTAssertEqual(fresh.value, 0, "The original complete cached translation is still valid for a new picture")
        XCTAssertEqual(model.result?.blocks?.compactMap(\.original), rows)
        XCTAssertNotEqual(model.result?.id, prior.id)
        XCTAssertEqual(store.history.first(where: { $0.id == prior.id })?.blocks?.compactMap(\.original), fixed)
    }

    func testActionPictureRetainsReviewedPriceAndOrderThroughEveryRetry() async throws {
        try await checkReviewedPicture(action: true)
    }

    func testOpenPicturePicksUpHistoryEditsBeforeRetranslation() async throws {
        try await checkReviewedPicture(action: false)
    }

    private func makeStore() throws -> SettingsStore {
        let suite = "ScreenTranslate.ReviewTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let keychain = KeychainStore(service: suite)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? keychain.write("", provider: .custom)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = SettingsStore(defaults: defaults, directory: directory, keychain: keychain)
        var settings = AppSettings(); settings.provider = .custom; settings.mode = .professional; settings.aiLayout = .detailed
        settings.target = .simplifiedChinese; settings.cacheTranslations = false
        settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "review-fixture"
        try store.save(settings, keys: [AIProvider.custom.rawValue: "fixture-key"])
        return store
    }
    private func result() -> TranslationResult {
        let blocks: [ReadingBlock] = [
            .init(id: 1, text: "菜单", kind: .heading, original: "Menu"),
            .init(id: 2, text: "咖啡 450日元", kind: .field, original: "Coffee 450 yen",
                  sourceBox: .init(x: 0.1, y: 0.3, width: 0.8, height: 0.1)),
            .init(id: 3, text: "不可退款。", kind: .paragraph, original: "No refunds.")]
        return .init(original: blocks.compactMap(\.original).joined(separator: "\n\n"), translated: blocks.map(\.text).joined(separator: "\n\n"),
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 1, mode: .professional, blocks: blocks)
    }
    private func pipeline() -> (TranslationPipeline, URLSession) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        return (TranslationPipeline(client: APIClient(session: session)), session)
    }
    private nonisolated static func response(_ texts: [ProfessionalLayout.Block]) throws -> (Int, Data) {
        let output = String(decoding: try JSONEncoder().encode(ProfessionalLayout.Document(blocks: texts)), as: UTF8.self)
        return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": output], "finish_reason": "stop"]]]))
    }
    private nonisolated static func input(_ request: URLRequest) throws -> (String, ProfessionalLayout.Document) {
        let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
        let messages = body["messages"] as! [[String: Any]]
        let text = messages.last!["content"] as! String
        return (messages.first!["content"] as! String, try JSONDecoder().decode(ProfessionalLayout.Document.self, from: Data(text.utf8)))
    }
    private func waitUntilIdle(_ model: TranslationBlockReviewModel) async throws {
        for _ in 0..<100 where model.busy { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(model.busy)
    }

    private func keepImage(_ image: UIImage?, _ name: String) throws {
        let attachment = XCTAttachment(data: try XCTUnwrap(image?.pngData()), uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func keepCard(_ result: TranslationResult, _ name: String) throws {
        if #available(iOS 26, *) {
            let content = ReaderCardBody(layout: CardReadingLayout(result), reader: ReaderPreferences(), paired: true)
                .padding(16).frame(width: 366).background(Color.white).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            try keepImage(renderer.uiImage, name)
        }
    }

    private func actionStore() throws -> SettingsStore {
        let store = try makeStore()
        try store.change {
            $0.source = .chinese; $0.target = .japanese; $0.actionToChinese = true
            $0.imageEngine = .ai; $0.cacheTranslations = true; $0.saveRecentResult = true
        }
        return store
    }

    private func actionResult(_ rows: [String], translations: [String], store: SettingsStore,
                              pipeline: TranslationPipeline) async throws -> TranslationResult {
        let sources = rows.enumerated().map { index, word in
            ReadingBlock(id: index + 1, text: word,
                sourceBox: .init(x: 0.1, y: 0.85 - Double(index) * 0.12, width: 0.8, height: 0.08))
        }
        StubURLProtocol.registry.set { request in
            let (_, doc) = try Self.input(request)
            XCTAssertEqual(doc.blocks.map(\.text), rows)
            return try Self.response(translations.enumerated().map { .init(id: $0.offset + 1, text: $0.element) })
        }
        let recognized = OCRResult(text: rows.joined(separator: "\n\n"), languages: "日语、英语",
                                   lowConfidence: true, blocks: sources)
        let (settings, key) = try store.credentials()
        var result = try await pipeline.recognizedText(recognized, settings: settings.forAction, key: key, forceRefresh: true)
        result.module = .image
        XCTAssertEqual(result.resolvedTarget, .simplifiedChinese)
        XCTAssertEqual(result.sourceChoice, .automatic)
        return result
    }

    // Drive the same model and commit closure as the review sheet. The
    // editor remains Chinese -> Japanese throughout, including on failure.
    private func reviewAction(_ before: TranslationResult, id: Int, answer: String, succeeds: Bool,
                              store: SettingsStore, pipeline: TranslationPipeline) async throws -> TranslationResult {
        let editor = TranslationBlockReviewModel(selection: .init(result: before, blockID: id), imageData: nil, pipeline: pipeline)
        let text = editor.correctedText
        let history = store.history
        let requests = RequestCounter()
        StubURLProtocol.registry.set { request in
            requests.increment()
            let (prompt, doc) = try Self.input(request)
            XCTAssertTrue(prompt.contains(TargetLanguage.simplifiedChinese.promptName))
            XCTAssertEqual(doc.blocks.map(\.text), [text])
            return try Self.response([.init(id: 1, text: answer)])
        }
        var visible = before, commits = 0
        editor.retranslate(using: store) { expected, updated in
            XCTAssertEqual(expected, before)
            commits += 1
            visible = try store.commitRevision(updated, replacing: expected)
        }
        try await waitUntilIdle(editor)
        store.refreshRecent()
        XCTAssertGreaterThan(requests.value, 0)
        XCTAssertEqual(editor.completed, succeeds, editor.error ?? text)
        XCTAssertEqual(commits, succeeds ? 1 : 0)
        XCTAssertEqual(editor.correctedText, text)
        if succeeds {
            XCTAssertNil(editor.error)
            XCTAssertEqual(visible.blocks?.first { $0.id == id }?.text, answer)
        } else {
            XCTAssertNotNil(editor.error)
            XCTAssertEqual(visible, before)
            XCTAssertEqual(store.history, history)
        }
        XCTAssertEqual(store.settings.source, .chinese)
        XCTAssertEqual(store.settings.target, .japanese)
        XCTAssertFalse(store.settings.keepChineseTarget)
        return visible
    }

    func testFoodNamesCannotBeSavedAsAppleBrands() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let dishes = ["Apple Soda", "Apple Juice", "Apple Pie"]
        let rows = ["今日のメニュー"] + dishes + ["Apple Intelligence"]
        let echoed = try await actionResult(rows, translations: ["今日菜单"] + dishes + ["Apple Intelligence"],
                                            store: store, pipeline: pipeline)
        XCTAssertEqual(echoed.blocks?.filter { $0.untranslated == true }.compactMap(\.original), dishes)
        try store.record(echoed)
        store.refreshRecent()
        XCTAssertTrue(store.history.isEmpty)
        let stats = await pipeline.cache.statistics()
        XCTAssertEqual(stats.count, 0)
        try keepCard(echoed, "菜单商品回显待补")
        let chinese = ["今日菜单", "苹果汽水", "苹果汁", "苹果派", "Apple Intelligence"]
        let translated = try await actionResult(rows, translations: chinese, store: store, pipeline: pipeline)
        XCTAssertFalse(translated.incomplete)
        try store.record(translated)
        store.refreshRecent()
        XCTAssertEqual(store.history.first?.blocks?.map(\.text), chinese)
        try keepCard(translated, "苹果商品与品牌")
    }

    func testBilingualHeadingsCanSaveOneOrBothAnswersWithoutLosingActions() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let titles = ["お飲み物 / Drinks", "ドリンク / Drinks", "パスワード / Password", "ログイン / Login"]
        let labels = ["饮料", "饮品", "密码", "登录"]
        let rows = titles + ["Refund キャンセルについて"]
        for paired in [false, true] {
            let values = labels.map { paired ? $0 + " / " + $0 : $0 } + ["关于退款和取消"]
            let saved = try await actionResult(rows, translations: values, store: store, pipeline: pipeline)
            XCTAssertFalse(saved.incomplete)
            XCTAssertFalse(saved.warning?.contains(ChineseScreen.missingWarning) == true)
            try store.record(saved)
            store.refreshRecent()
            XCTAssertEqual(store.history.first?.blocks?.map(\.text), values)
            try keepCard(saved, paired ? "同义标题分译" : "同义标题合译")
            _ = try await reviewAction(saved, id: 5, answer: "取消 / 取消", succeeds: false, store: store, pipeline: pipeline)
        }
    }

    func testActionTitleCaseEchoesStayPendingButPersonalAndProductNamesAreComplete() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let fields = ["Breakfast Included", "Credit Card", "Shipping Address"]
        let names = ["Kenji Tanaka", "Apple Intelligence"]
        let rows = ["お知らせ"] + fields + names
        let complete = ["通知", "含早餐", "信用卡", "收货地址"] + names
        let pending = try await actionResult(rows, translations: ["通知"] + fields + names, store: store, pipeline: pipeline)
        XCTAssertEqual(pending.blocks?.filter { $0.untranslated == true }.compactMap(\.original), fields)
        XCTAssertTrue(pending.incomplete)
        try store.record(pending)
        store.refreshRecent()
        XCTAssertTrue(store.history.isEmpty)
        let empty = await pipeline.cache.statistics()
        XCTAssertEqual(empty.count, 0)
        try keepCard(pending, "标题原样返回-三项待补")
        let saved = try await actionResult(rows, translations: complete, store: store, pipeline: pipeline)
        XCTAssertFalse(saved.incomplete)
        try store.record(saved)
        store.refreshRecent()
        XCTAssertEqual(store.history.first?.blocks?.map(\.text), complete)
        try keepCard(saved, "标题已译-保留姓名和品牌")
    }

    func testActionDifferentConceptsCannotBeReplacedByExtraPhrases() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let rows = ["Refund・キャンセルについて", "Refund キャンセルについて"]
        let before = try await actionResult(rows, translations: ["退款与取消说明", "退款与取消说明"],
                                            store: store, pipeline: pipeline)
        XCTAssertFalse(before.incomplete)
        try store.record(before)
        let history = store.history
        for answer in ["取消：相关说明", "退款：相关说明", "关于取消", "关于退款"] {
            let damaged = try await actionResult(rows, translations: [answer, answer], store: store, pipeline: pipeline)
            XCTAssertEqual(damaged.blocks?.filter { $0.untranslated == true }.map(\.id), [1, 2])
            try store.record(damaged)
            store.refreshRecent()
            XCTAssertEqual(store.history, history)
            for id in 1...2 {
                _ = try await reviewAction(before, id: id, answer: answer, succeeds: false, store: store, pipeline: pipeline)
            }
            if answer == "取消：相关说明" { try keepCard(damaged, "同格缺退款-标点和空格") }
        }
        let valid = try await reviewAction(before, id: 2, answer: "关于退款和取消", succeeds: true,
                                           store: store, pipeline: pipeline)
        XCTAssertEqual(store.history.map(\.id), [before.id])
        XCTAssertEqual(store.history.first?.translated, valid.translated)
        try keepCard(valid, "同格两项齐全")
    }

    func testActionSingleButtonRejectsInventedDigitsAndLinesBeforeCachingOrCommitting() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let buttons = ["GO", "ON", "OFF"]
        let approved = ["前往", "开启", "关闭"]
        var saved = try await actionResult(buttons, translations: ["进入", "开", "关"], store: store, pipeline: pipeline)
        XCTAssertFalse(saved.incomplete)
        try store.record(saved)
        let id = saved.id
        try keepCard(saved, "单行补译前")
        for (index, word) in buttons.enumerated() {
            let good = approved[index]
            let cache = await pipeline.cache.statistics()
            for suffix in [" 88", " ９９", "\n另一行", "\t附注"] {
                _ = try await reviewAction(saved, id: index + 1, answer: good + suffix,
                                           succeeds: false, store: store, pipeline: pipeline)
                let after = await pipeline.cache.statistics()
                XCTAssertEqual(after.count, cache.count, word + suffix)
                XCTAssertEqual(store.history.first?.translated, saved.translated)
            }
            saved = try await reviewAction(saved, id: index + 1, answer: good, succeeds: true,
                                           store: store, pipeline: pipeline)
            XCTAssertEqual(store.history.map(\.id), [id])
            XCTAssertEqual(store.history.first?.translated, saved.translated)
        }
        XCTAssertEqual(saved.blocks?.map(\.text), approved)
        try keepCard(saved, "单行补译后-三项有效")
    }

    func testActionMenuRetriesOnlyEchoedButtonsBeforeSavingHistory() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let rows = ["操作メニュー", "次へ", "GO", "ON", "OFF", "Track order", "Refund・キャンセルについて", "ID A102"]
        let first = ["操作菜单", "下一步", "GO", "开", "OFF", "跟踪订单", "退款与取消", "ID A102"]
        let sources = rows.enumerated().map { index, word in
            ReadingBlock(id: index + 1, text: word,
                sourceBox: .init(x: 0.05, y: 0.88 - 0.1 * Double(index), width: 0.65, height: 0.05))
        }
        let recognized = OCRResult(text: rows.joined(separator: "\n\n"), languages: "日语、英语",
                                   lowConfidence: true, blocks: sources)
        let (settings, key) = try store.credentials()
        for success in [false, true] {
            let requests = RequestCounter()
            StubURLProtocol.registry.set { request in
                requests.increment()
                let (prompt, doc) = try Self.input(request)
                if requests.value == 1 {
                    XCTAssertEqual(doc.blocks.map(\.text), rows)
                    XCTAssertTrue(prompt.contains("3: navigate or proceed"))
                    return try Self.response(first.enumerated().map { .init(id: $0.offset + 1, text: $0.element) })
                }
                XCTAssertEqual(doc.blocks.map(\.text), ["GO", "OFF"])
                XCTAssertEqual(doc.blocks.map(\.id), [1, 2])
                XCTAssertTrue(prompt.contains("1: navigate or proceed"))
                XCTAssertTrue(prompt.contains("2: switch disabled"))
                if !success { return (503, Data()) }
                return try Self.response([.init(id: 2, text: "关闭"), .init(id: 1, text: "前往")])
            }
            var result = try await pipeline.recognizedText(recognized, settings: settings.forAction, key: key, forceRefresh: true)
            result.module = .image
            let blocks = try XCTUnwrap(result.blocks)
            XCTAssertEqual(requests.value, 2)
            XCTAssertEqual(blocks.map(\.sourceBox), sources.map(\.sourceBox))
            XCTAssertEqual(blocks.map(\.id), sources.map(\.id))
            XCTAssertEqual(blocks.compactMap(\.original), rows)
            XCTAssertEqual(blocks.map(\.text), success ?
                ["操作菜单", "下一步", "前往", "开", "关闭", "跟踪订单", "退款与取消", "ID A102"] : first)
            XCTAssertEqual(blocks.filter { $0.untranslated == true }.map(\.id), success ? [] : [3, 5])
            XCTAssertEqual(result.warning?.contains(ChineseScreen.missingWarning), !success)
            XCTAssertTrue(result.warning?.contains(TranslationResult.lowConfidenceNote) == true)
            XCTAssertEqual(result.incomplete, !success)
            XCTAssertEqual(result.resolvedTarget, .simplifiedChinese)
            XCTAssertEqual(store.settings.source, .chinese)
            XCTAssertEqual(store.settings.target, .japanese)
            try keepCard(result, success ? "菜单短按钮已补回" : "菜单短按钮补译503")
            try store.record(result)
            store.refreshRecent()
            XCTAssertEqual(store.history.count, success ? 1 : 0)
            if success { XCTAssertEqual(store.history.first?.translated, result.translated) }
        }
    }

    func testActionReviewRejectsControlEchoAndBlankOverExistingChinese() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let words = ["Track order", "Refund", "次へ"]
        var visible = try await actionResult(words, translations: ["订单查询", "退费", "下一步"], store: store, pipeline: pipeline)
        XCTAssertFalse(visible.incomplete)
        try store.record(visible)
        for (index, answer) in ["跟踪订单", "退款"].enumerated() {
            for bad in [words[index], "   "] {
                visible = try await reviewAction(visible, id: index + 1, answer: bad, succeeds: false, store: store, pipeline: pipeline)
            }
            visible = try await reviewAction(visible, id: index + 1, answer: answer, succeeds: true, store: store, pipeline: pipeline)
            XCTAssertEqual(store.history.count, 1)
            XCTAssertEqual(store.history.first?.translated, visible.translated)
        }
    }

    func testActionReviewRepairsRealCheckerFlagsAndClearsOnlyTheLastMixedWarning() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let words = ["Track order", "Refund", "次へ"]
        var visible = try await actionResult(words, translations: ["Track order", "Refund", "下一步"], store: store, pipeline: pipeline)
        visible.warning = LanguageIdentification.joined(visible.warning, TranslationResult.amountWarning)
        XCTAssertEqual(visible.blocks?.map(\.untranslatedCells), [[0], [0], nil])
        try keepCard(visible, "缺两行")
        XCTAssertTrue(visible.warning?.contains(ChineseScreen.missingWarning) == true)
        try store.record(visible)
        XCTAssertTrue(store.history.isEmpty)
        for (index, answer) in ["跟踪订单", "退款"].enumerated() {
            for bad in [words[index], " \n "] {
                visible = try await reviewAction(visible, id: index + 1, answer: bad, succeeds: false, store: store, pipeline: pipeline)
                XCTAssertEqual(visible.blocks?[index].untranslated, true)
                XCTAssertTrue(store.history.isEmpty)
            }
            visible = try await reviewAction(visible, id: index + 1, answer: answer, succeeds: true, store: store, pipeline: pipeline)
            XCTAssertEqual(visible.warning?.contains(ChineseScreen.missingWarning), index == 0)
            XCTAssertEqual(visible.cardNotices.inline?.contains(ChineseScreen.missingWarning) == true, index == 0)
            try keepCard(visible, index == 0 ? "剩一行" : "补齐")
            XCTAssertTrue(visible.warning?.contains(TranslationResult.amountWarning) == true)
            XCTAssertTrue(visible.warning?.contains(TranslationResult.lowConfidenceNote) == true)
            XCTAssertEqual(visible.incomplete, index == 0)
            XCTAssertEqual(store.history.count, index)
        }
        store.refreshRecent()
        let saved = try XCTUnwrap(store.history.first)
        XCTAssertEqual(saved.id, visible.id)
        XCTAssertEqual(saved.warning, visible.warning)
        XCTAssertFalse(saved.warning?.contains(ChineseScreen.missingWarning) == true)
        XCTAssertEqual(saved.blocks?.map(\.text), ["跟踪订单", "退款", "下一步"])
    }

    func testActionTimelineNamesCanBeSavedWithoutHidingTheAdjacentRefund() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let rows = ["Kenji Tanaka @kenji_dev", "Apple Intelligence を使ってみました。", "詳細はこちら https://example.jp/help", "Refund"]
        let complete = ["Kenji Tanaka @kenji_dev", "我试用了 Apple Intelligence。", "详情请见 https://example.jp/help", "退款"]
        let result = try await actionResult(rows, translations: complete, store: store, pipeline: pipeline)
        XCTAssertFalse(result.incomplete)
        XCTAssertFalse(result.warning?.contains(ChineseScreen.missingWarning) == true)
        try store.record(result)
        store.refreshRecent()
        XCTAssertEqual(store.history.first?.blocks?.map(\.text), complete)
        try keepCard(result, "专名与正文")
        var echo = complete
        echo[3] = "Refund"
        let failed = try await actionResult(rows, translations: echo, store: store, pipeline: pipeline)
        XCTAssertEqual(failed.blocks?.filter { $0.untranslated == true }.map(\.original), ["Refund"])
        XCTAssertTrue(failed.warning?.contains(ChineseScreen.missingWarning) == true)
        try keepCard(failed, "专名旁漏译")
        try store.record(failed)
        store.refreshRecent()
        XCTAssertEqual(store.history.map(\.id), [result.id])
    }

    func testActionMixedCellCanOnlyBeRepairedByACompleteReply() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let source = "Refund・キャンセルについて"
        let words = ["次へ", "GO", "ON", "OFF", source]
        let short = ["下一步", "前往", "开", "关"]
        for partial in ["Refund・关于取消", "关于取消", "退款"] {
            let first = try await actionResult(words, translations: short + [partial], store: store, pipeline: pipeline)
            XCTAssertEqual(first.blocks?.filter { $0.untranslated == true }.map(\.id), [5])
            XCTAssertEqual(first.blocks?.last?.untranslatedCells, [0])
            XCTAssertTrue(first.blocks?.last?.text.contains(partial.contains("退款") ? "退款" : "关于取消") == true)
            XCTAssertTrue(first.warning?.contains(ChineseScreen.missingWarning) == true)
            try keepCard(first, "同格缺译-" + partial)
            _ = try await reviewAction(first, id: 5, answer: partial, succeeds: false, store: store, pipeline: pipeline)
            let fixed = try await reviewAction(first, id: 5, answer: "关于退款、取消", succeeds: true, store: store, pipeline: pipeline)
            XCTAssertEqual(fixed.blocks?.map(\.text), short + ["关于退款、取消"])
            if partial == "退款" { try keepCard(fixed, "同格补齐") }
            XCTAssertFalse(fixed.incomplete)
            XCTAssertFalse(fixed.warning?.contains(ChineseScreen.missingWarning) == true)
            XCTAssertEqual(store.history.first?.id, fixed.id)
        }
    }

    func testNameNeedsTwoStemsBeforeTheDottedLetterOnAMixedLine() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for (reading, printed) in [("Mika Colins", "Mika Collins"), ("Mika Colins", "Mika Colins"),
                                   ("Mika Collins", "Mika Collins"), ("Kenji Miles", "Kenji Miles")] {
            let suffix = "を紹介します。"
            let rendered = UIGraphicsImageRenderer(size: CGSize(width: 960, height: 128), format: format).image { c in
                UIColor.white.setFill()
                c.fill(CGRect(x: 0, y: 0, width: 960, height: 128))
                ((printed + suffix) as NSString).draw(at: CGPoint(x: 32, y: 32),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 48), .foregroundColor: UIColor.black])
            }
            let image = try XCTUnwrap(rendered.cgImage)
            var line = RecognizedLine(text: reading + suffix, x: 0.03, y: 0.36, width: 0.8, height: 0.39, confidence: 1)
            let original = line
            OCRIsolatedGlyphs.reviewName(&line, image: image)
            XCTAssertEqual(line.text, printed + suffix)
            XCTAssertEqual(line.box, original.box)
            XCTAssertEqual(line.alternatives.contains(original.text), reading != printed)
            let once = line
            OCRIsolatedGlyphs.reviewName(&line, image: image)
            XCTAssertEqual(line, once)
        }
    }

    private func imageInput(_ lines: [String]) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 480, height: 240)).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 240))
            for (index, word) in lines.enumerated() {
                (word as NSString).draw(at: CGPoint(x: 24, y: 24 + index * 58),
                                       withAttributes: [.font: UIFont.systemFont(ofSize: 24), .foregroundColor: UIColor.black])
            }
        }
    }

    private func insertReading(_ lines: [String], data: Data, source: SourceLanguage,
                               into pipeline: TranslationPipeline, settings: AppSettings) async throws {
        let key = try OCRCache.key(data: data, source: source,
            customWords: TextPreparation.recognitionWords(glossary: settings.glossary),
            cleanScreenText: settings.cleanScreenText, mode: .professional, direction: .automatic,
            enabled: settings.enabledLanguages)
        let blocks = lines.enumerated().map { index, word in
            ReadingBlock(id: index + 1, text: word,
                sourceBox: .init(x: 0.05, y: 0.8 - Double(index) * 0.24, width: 0.8, height: 0.1))
        }
        let input = OCRResult(text: lines.joined(separator: "\n\n"), languages: "英语", lowConfidence: false, blocks: blocks)
        await pipeline.ocrCache.insert(input, for: key, generation: await pipeline.ocrCache.generationToken())
    }

    private func waitForImage(_ model: ImageModuleModel) async throws {
        for _ in 0..<300 where model.busy || model.image == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.busy, model.error ?? "")
        XCTAssertNotNil(model.image)
    }

    private func plainReply(_ reply: String, delay: TimeInterval = 0) -> RequestCounter {
        let calls = RequestCounter()
        StubURLProtocol.registry.set { _ in
            calls.increment()
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let chat = ["choices": [["message": ["content": reply], "finish_reason": "stop"]]]
            return (200, try JSONSerialization.data(withJSONObject: chat))
        }
        return calls
    }

    private var admissionRows: [String] { ["Admission", "No refunds", "Open daily"] }

    private func expectImageReply(_ answer: String, source: SourceLanguage, target: TargetLanguage,
                                  rows: [String]? = nil, delay: TimeInterval = 0) -> RequestCounter {
        let calls = RequestCounter()
        let input = (rows ?? admissionRows).enumerated().map { "[\($0.offset + 1)] \($0.element)" }.joined(separator: "\n")
        StubURLProtocol.registry.set { request in
            calls.increment()
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
            let messages = try XCTUnwrap(body["messages"] as? [[String:String]])
            let prompt = try XCTUnwrap(messages.first?["content"])
            XCTAssertTrue(prompt.contains("Translate every part into " + target.promptName))
            XCTAssertTrue(prompt.contains(source == .automatic ? "Detect the language of each part" :
                "The source language is " + source.promptName))
            XCTAssertEqual(messages.last?["content"], input)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let chat = ["choices": [["message": ["content": answer], "finish_reason": "stop"]]]
            return (200, try JSONSerialization.data(withJSONObject: chat))
        }
        return calls
    }

    private func openAdmissionImage(store: SettingsStore, pipeline: TranslationPipeline, reply: String,
                                    japanese: Bool = false) async throws -> ImageModuleModel {
        try store.change { $0.aiLayout = .concise }
        let data = imageInput(admissionRows)
        for source in [SourceLanguage.automatic, .english] {
            try await insertReading(admissionRows, data: data, source: source, into: pipeline, settings: store.settings)
        }
        let languages = japanese ? ActionLanguages(source: .english, target: .japanese, smart: false, keepChinese: false)
            : store.settings.actionLanguages
        let calls = expectImageReply(reply, source: languages.source, target: languages.target)
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        model.open(data, languages: languages)
        try await waitForImage(model)
        XCTAssertEqual(calls.value, 1)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.result?.incomplete, false)
        XCTAssertEqual(store.history.count, 1)
        return model
    }

    private func imageRevision(_ previous: TranslationResult, data: Data?, source: SourceLanguage,
                               target: TargetLanguage, store: SettingsStore, pipeline: TranslationPipeline) async throws -> TranslationResult {
        var pair = ReaderLanguagePair(previous, settings: store.settings)
        pair.source = source
        pair.target = target
        let work = ReaderRetranslation(previous: previous, pair: pair, image: data)
        guard case .translated(let next) = try await work.run(store: store, pipeline: pipeline) else {
            throw TranslationError.incompleteLayout
        }
        return next
    }

    func testUntaggedHistoryPreservesInputAcrossLanguageChangesAndRejectsTruncation() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let model = try await openAdmissionImage(store: store, pipeline: pipeline, reply: "入场\n不可退款\n每日开放")
        defer { model.cancel() }
        store.refreshRecent()
        let original = try XCTUnwrap(store.history.first)
        XCTAssertNil(original.blocks)
        XCTAssertEqual(original.unpairedSourceBlocks?.map(\.text), admissionRows)
        let boxes = try XCTUnwrap(original.unpairedSourceBlocks?.compactMap(\.sourceBox))
        XCTAssertEqual(boxes.count, 3)
        let firstCache = await pipeline.cache.statistics()
        let history = store.history
        func rejectTruncation(_ previous: TranslationResult) async throws {
            let calls = expectImageReply("每日开放", source: .english, target: .japanese)
            let next = try await imageRevision(previous, data: nil, source: .english, target: .japanese,
                                               store: store, pipeline: pipeline)
            XCTAssertEqual(calls.value, 1)
            XCTAssertTrue(next.incomplete)
            XCTAssertTrue(next.unverifiedCoverage == true)
            XCTAssertThrowsError(try store.commitRevision(next, replacing: previous)) { error in
                XCTAssertTrue(error.localizedDescription.contains("重试"))
            }
            store.refreshRecent()
            XCTAssertEqual(store.history, history)
            XCTAssertEqual(store.history.first?.sourceChoice, .automatic)
            XCTAssertEqual(store.history.first?.targetChoice, .simplifiedChinese)
            let cache = await pipeline.cache.statistics()
            XCTAssertEqual(cache, firstCache)
        }
        try await rejectTruncation(original)
        var legacy = original
        legacy.unpairedSourceBlocks = nil
        let legacyData = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding: legacyData, as: UTF8.self).contains("unpairedSourceBlocks"))
        try await rejectTruncation(JSONDecoder().decode(TranslationResult.self, from: legacyData))
        let jp = "入場\n払い戻し不可\n毎日営業"
        let complete = expectImageReply(jp, source: .english, target: .japanese)
        let translated = try await imageRevision(original, data: nil, source: .english, target: .japanese,
                                                 store: store, pipeline: pipeline)
        _ = try store.commitRevision(translated, replacing: original)
        store.refreshRecent()
        let reopened = try XCTUnwrap(store.history.first)
        XCTAssertEqual(complete.value, 1)
        XCTAssertEqual(reopened.translated, jp)
        XCTAssertEqual(reopened.unpairedSourceBlocks?.compactMap(\.sourceBox), boxes)
        XCTAssertNil(reopened.blocks)
        XCTAssertEqual(reopened.sourceChoice, .english)
        XCTAssertEqual(reopened.targetChoice, .japanese)
        try keepCard(reopened, "历史无编号完整换日语")
        let numbered = expectImageReply("[1] 入场须知\n[2] 不可退款\n[3] 每天开放", source: .english, target: .simplifiedChinese)
        let fresh = try await imageRevision(reopened, data: nil, source: .english, target: .simplifiedChinese,
                                           store: store, pipeline: pipeline)
        _ = try store.commitRevision(fresh, replacing: reopened)
        store.refreshRecent()
        XCTAssertEqual(numbered.value, 1)
        XCTAssertEqual(store.history.map(\.id), [original.id])
        XCTAssertEqual(store.history.first?.blocks?.map(\.text), ["入场须知", "不可退款", "每天开放"])
        XCTAssertEqual(store.history.first?.blocks?.compactMap(\.sourceBox), boxes)
        XCTAssertNil(store.history.first?.unpairedSourceBlocks)
        XCTAssertEqual(store.settings.source, .chinese)
        XCTAssertEqual(store.settings.target, .japanese)
        try keepCard(fresh, "历史编号恢复三条原文位置")
    }

    private func verifyImageReaderRefusesPartialChanges(standalone: Bool) async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let model = try await openAdmissionImage(store: store, pipeline: pipeline,
            reply: "[1] 入場\n[2] 払い戻し不可\n[3] 毎日営業", japanese: true)
        defer { model.cancel() }
        let before = try XCTUnwrap(model.result)
        let image = try XCTUnwrap(model.image)
        let snapshot = store.history
        let cache = await pipeline.cache.statistics()
        let name = standalone ? "独立识图" : "翻译页识图"
        let page = standalone ? UIHostingController(rootView: ImageModulePage(model: model, store: store)) : nil
        if let page {
            page.loadViewIfNeeded()
            page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            page.view.layoutIfNeeded()
            XCTAssertTrue(page.rootView.model === model)
        }
        try keepImage(await model.renderedImage(), name + "-阅读前")
        let reader = ResultContent.imageReader(before, model: model, store: store) {
            XCTFail("A language edit must not start a second request")
        }
        let commit = try XCTUnwrap(reader.onLanguageChange)
        XCTAssertEqual(reader.sourceImageData, model.data)
        for (index, reply) in ["每日开放", "入场\n每日开放", "[1] 入场\n[2] No refunds\n[3] 每日开放"].enumerated() {
            let calls = expectImageReply(reply, source: .automatic, target: .simplifiedChinese)
            let next = try await imageRevision(reader.result, data: reader.sourceImageData, source: .automatic,
                target: .simplifiedChinese, store: store, pipeline: pipeline)
            XCTAssertEqual(calls.value, 1)
            XCTAssertTrue(next.incomplete, reply)
            if index == 0 { XCTAssertTrue(next.unverifiedCoverage == true) }
            if index == 2 { XCTAssertEqual(next.blocks?.filter { $0.untranslated == true }.map(\.id), [2]) }
            XCTAssertThrowsError(try commit(before, next)) { error in
                XCTAssertTrue(error.localizedDescription.contains("已保留"))
                XCTAssertTrue(error.localizedDescription.contains("重试"))
            }
            store.refreshRecent()
            XCTAssertEqual(model.result, before)
            XCTAssertTrue(model.image === image)
            XCTAssertEqual(model.languageSettings.source, .english)
            XCTAssertEqual(model.languageSettings.target, .japanese)
            XCTAssertEqual(store.history, snapshot)
            let current = await pipeline.cache.statistics()
            XCTAssertEqual(current, cache)
            try keepImage(await model.renderedImage(), name + "-拒绝残缺-\(index + 1)")
        }
        let retry = expectImageReply("[1] 入场\n[2] 不可退款\n[3] 每日开放", source: .automatic, target: .simplifiedChinese)
        let fixed = try await imageRevision(before, data: reader.sourceImageData, source: .automatic,
            target: .simplifiedChinese, store: store, pipeline: pipeline)
        try commit(before, fixed)
        XCTAssertEqual(retry.value, 1)
        XCTAssertEqual(model.result, fixed)
        XCTAssertEqual(model.languageSettings.source, .automatic)
        XCTAssertEqual(model.languageSettings.target, .simplifiedChinese)
        XCTAssertEqual(store.history.map(\.id), [before.id])
        XCTAssertEqual(store.history.first?.translated, fixed.translated)
        XCTAssertEqual(store.settings.source, .chinese)
        XCTAssertEqual(store.settings.target, .japanese)
        try keepImage(await model.renderedImage(), name + "-重试成功")
    }

    func testInlineImageReaderKeepsConfirmedRevisionAfterIncompleteLanguageChanges() async throws {
        try await verifyImageReaderRefusesPartialChanges(standalone: false)
    }

    func testStandaloneImageReaderKeepsConfirmedRevisionAfterIncompleteLanguageChanges() async throws {
        try await verifyImageReaderRefusesPartialChanges(standalone: true)
    }

    func testReaderCommitsOnlyTheCurrentActionImagePairAcrossTwoRefreshes() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let model = try await openAdmissionImage(store: store, pipeline: pipeline,
            reply: "[1] 入场\n[2] 不可退款\n[3] 每日开放")
        defer { model.cancel() }
        let first = try XCTUnwrap(model.result)
        let history = store.history
        XCTAssertEqual(first.resolvedTarget, .simplifiedChinese)
        try keepImage(await model.renderedImage(), "操作按钮初译中文")
        let reader = ResultContent.imageReader(first, model: model, store: store) {}
        let commit = try XCTUnwrap(reader.onLanguageChange)
        let japanese = "[1] 入場\n[2] 払い戻し不可\n[3] 毎日営業"
        let cancelled = expectImageReply(japanese, source: .english, target: .japanese, delay: 0.3)
        let attempt = Task {
            let value = try await self.imageRevision(first, data: reader.sourceImageData, source: .english,
                target: .japanese, store: store, pipeline: pipeline)
            try Task.checkCancellation()
            try commit(first, value)
        }
        for _ in 0..<150 where cancelled.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(cancelled.value, 1)
        attempt.cancel()
        if case .success = await attempt.result { XCTFail("Cancelled revision was committed") }
        XCTAssertEqual(model.result, first)
        XCTAssertEqual(model.languageSettings.source, .automatic)
        XCTAssertEqual(model.languageSettings.target, .simplifiedChinese)
        XCTAssertEqual(store.history, history)
        let calls = expectImageReply(japanese, source: .english, target: .japanese)
        let change = try await imageRevision(first, data: reader.sourceImageData, source: .english,
            target: .japanese, store: store, pipeline: pipeline)
        try commit(first, change)
        XCTAssertEqual(calls.value, 1)
        for step in 0...2 {
            if step > 0 {
                let refresh = expectImageReply(japanese, source: .english, target: .japanese)
                model.translate(force: true)
                try await waitForImage(model)
                XCTAssertEqual(refresh.value, 1)
            }
            store.refreshRecent()
            XCTAssertNil(model.error)
            XCTAssertEqual(model.result?.blocks?.map(\.text), ["入場", "払い戻し不可", "毎日営業"])
            XCTAssertEqual(model.languageSettings.source, .english)
            XCTAssertEqual(model.languageSettings.target, .japanese)
            XCTAssertFalse(model.languageSettings.keepChineseTarget)
            XCTAssertEqual(model.detectedSourceLanguage, .english)
            XCTAssertEqual(store.history.map(\.id), [first.id])
            XCTAssertEqual(store.history.first?.sourceChoice, .english)
            XCTAssertEqual(store.history.first?.targetChoice, .japanese)
            XCTAssertEqual(store.settings.source, .chinese)
            XCTAssertEqual(store.settings.target, .japanese)
            XCTAssertTrue(store.settings.actionToChinese)
            try keepImage(await model.renderedImage(), "阅读页换日语后-\(step)")
        }
        let newRows = ["Tickets", "No returns", "Open now"]
        let data = imageInput(newRows)
        try await insertReading(newRows, data: data, source: .automatic, into: pipeline, settings: store.settings)
        let fresh = expectImageReply("[1] 门票\n[2] 不可退货\n[3] 营业中", source: .automatic,
                                     target: .simplifiedChinese, rows: newRows)
        model.open(data, languages: store.settings.actionLanguages)
        try await waitForImage(model)
        store.refreshRecent()
        XCTAssertEqual(fresh.value, 1)
        XCTAssertNotEqual(model.result?.id, first.id)
        XCTAssertEqual(model.languageSettings.source, .automatic)
        XCTAssertEqual(model.languageSettings.target, .simplifiedChinese)
        XCTAssertEqual(model.result?.blocks?.map(\.text), ["门票", "不可退货", "营业中"])
        XCTAssertEqual(store.history.map(\.targetChoice), [.simplifiedChinese, .japanese])
        XCTAssertThrowsError(try commit(first, change))
        XCTAssertEqual(model.languageSettings.target, .simplifiedChinese)
        XCTAssertEqual(store.settings.source, .chinese)
        XCTAssertEqual(store.settings.target, .japanese)
        try keepImage(await model.renderedImage(), "下一张操作按钮仍译中文")
    }

    func testExplicitImageChineseRejectsPartialReaderHistoryAndButtonRevisions() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let model = try await openAdmissionImage(store: store, pipeline: pipeline,
            reply: "[1] 入場\n[2] 払い戻し不可\n[3] 毎日営業", japanese: true)
        defer { model.cancel() }
        let before = try XCTUnwrap(model.result)
        let reader = ResultContent.imageReader(before, model: model, store: store) {}
        let commit = try XCTUnwrap(reader.onLanguageChange)
        let history = store.history
        let cache = await pipeline.cache.statistics()
        try keepImage(await model.renderedImage(), "明确英译中-原日译")
        for (n, reply) in ["[1] 入场\n[2] No refunds\n[3] 每日开放", "入场\nNo refunds\n每日开放"].enumerated() {
            for fromHistory in [false, true] {
                let calls = expectImageReply(reply, source: .english, target: .simplifiedChinese)
                let saved = try XCTUnwrap(store.history.first)
                let next = try await imageRevision(fromHistory ? saved : before, data: fromHistory ? nil : reader.sourceImageData,
                    source: .english, target: .simplifiedChinese, store: store, pipeline: pipeline)
                XCTAssertEqual(calls.value, 1)
                XCTAssertTrue(next.incomplete)
                XCTAssertEqual(next.blocks?.filter { $0.untranslated == true }.map(\.id), [2])
                if fromHistory {
                    XCTAssertThrowsError(try store.commitRevision(next, replacing: saved))
                } else {
                    XCTAssertThrowsError(try commit(before, next)) { XCTAssertTrue($0.localizedDescription.contains("重试")) }
                }
            }
            let direct = expectImageReply(reply, source: .english, target: .simplifiedChinese)
            model.selectActionLanguages(source: .english, target: .simplifiedChinese)
            try await waitForImage(model)
            XCTAssertEqual(direct.value, 1)
            XCTAssertTrue(model.error?.contains("已保留原译文") == true, model.error ?? "")
            store.refreshRecent()
            XCTAssertEqual(model.result, before)
            XCTAssertEqual(model.languageSettings.source, .english)
            XCTAssertEqual(model.languageSettings.target, .japanese)
            XCTAssertEqual(store.history, history)
            let rejected = await pipeline.cache.statistics()
            XCTAssertEqual(rejected, cache)
            try keepImage(await model.renderedImage(), "明确英译中-拒绝回显-\(n)")
        }
        let complete = expectImageReply("入场\n不可退款\n每日开放", source: .english, target: .simplifiedChinese)
        let fixed = try await imageRevision(before, data: reader.sourceImageData, source: .english,
            target: .simplifiedChinese, store: store, pipeline: pipeline)
        try commit(before, fixed)
        XCTAssertEqual(complete.value, 1)
        XCTAssertFalse(fixed.incomplete)
        XCTAssertEqual(model.languageSettings.target, .simplifiedChinese)
        XCTAssertEqual(store.history.map(\.id), [before.id])
        XCTAssertEqual(store.history.first?.translated, "入场\n不可退款\n每日开放")
        XCTAssertEqual(store.settings.source, .chinese)
        XCTAssertEqual(store.settings.target, .japanese)
        try keepCard(fixed, "明确英译中-完整无编号")
    }

    private func validateRecognitionCoverage(inReader: Bool) async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let model = try await openAdmissionImage(store: store, pipeline: pipeline,
            reply: "[1] 入场\n[2] 不可退款\n[3] 每日开放")
        defer { model.cancel() }
        let before = try XCTUnwrap(model.result)
        let data = try XCTUnwrap(model.data)
        let original = TranslationReview.sourceBlocks(in: before)
        XCTAssertEqual(original.map(\.text), admissionRows)
        let reader = ResultContent.imageReader(before, model: model, store: store) {}
        let commit = try XCTUnwrap(reader.onLanguageChange)
        let history = store.history
        let cache = await pipeline.cache.statistics()
        let key = try OCRCache.key(data: data, source: .english, customWords: TextPreparation.recognitionWords(glossary: store.settings.glossary),
            cleanScreenText: store.settings.cleanScreenText, mode: .professional, direction: .automatic, enabled: store.settings.enabledLanguages)
        let prefix = inReader ? "阅读重新识字" : "识图重新识字"
        try keepImage(await model.renderedImage(), prefix + "-初译")
        for (n, indexes) in [[2],[0,2]].enumerated() {
            let remaining = indexes.map { original[$0] }
            let partial = OCRResult(text: remaining.map(\.text).joined(separator: "\n\n"), languages: "英语",
                                    lowConfidence: false, blocks: remaining)
            await pipeline.ocrCache.insert(partial, for: key, generation: await pipeline.ocrCache.generationToken())
            let calls = plainReply("[1] 毎日営業")
            let notice: String
            if inReader {
                do {
                    _ = try await imageRevision(before, data: data, source: .english, target: .japanese, store: store, pipeline: pipeline)
                    return XCTFail("Partial OCR reached translation")
                } catch let failure as ReaderRetranslation.Notice { notice = failure.localizedDescription }
            } else {
                model.selectActionLanguages(source: .english, target: .japanese)
                try await waitForImage(model)
                notice = try XCTUnwrap(model.error)
            }
            XCTAssertTrue(notice.contains("识字") && notice.contains("保留") && notice.contains("重试"), notice)
            XCTAssertEqual(calls.value, 0)
            let discarded = await pipeline.ocrCache.value(for: key)
            XCTAssertNil(discarded)
            let remainingOCR = await pipeline.ocrCache.statistics()
            XCTAssertEqual(remainingOCR.count, 1)
            let rejected = await pipeline.cache.statistics()
            XCTAssertEqual(rejected, cache)
            store.refreshRecent()
            XCTAssertEqual(store.history, history)
            XCTAssertEqual(model.result, before)
            XCTAssertEqual(model.languageSettings.source, .automatic)
            XCTAssertEqual(model.languageSettings.target, .simplifiedChinese)
            try keepImage(await model.renderedImage(), prefix + "-拒绝缺行-\(n)")
        }
        try await insertReading(admissionRows, data: data, source: .english, into: pipeline, settings: store.settings)
        let full = expectImageReply("[1] 入場\n[2] 払い戻し不可\n[3] 毎日営業", source: .english, target: .japanese)
        if inReader {
            let good = try await imageRevision(before, data: data, source: .english, target: .japanese, store: store, pipeline: pipeline)
            try commit(before, good)
        } else {
            model.retry()
            try await waitForImage(model)
        }
        XCTAssertEqual(full.value, 1)
        XCTAssertNil(model.error)
        store.refreshRecent()
        XCTAssertEqual(model.languageSettings.source, .english)
        XCTAssertEqual(model.languageSettings.target, .japanese)
        XCTAssertEqual(model.result?.blocks?.map(\.text), ["入場","払い戻し不可","毎日営業"])
        XCTAssertEqual(store.history.map(\.id), [before.id])
        XCTAssertEqual(store.history.first?.blocks?.compactMap(\.original), admissionRows)
        XCTAssertEqual(store.settings.source, .chinese)
        XCTAssertEqual(store.settings.target, .japanese)
        try keepImage(await model.renderedImage(), prefix + "-完整重试")
    }

    func testPictureLanguageChangeProtectsFullSourceBeforeAnyRequest() async throws {
        try await validateRecognitionCoverage(inReader: false)
    }

    func testReaderLanguageChangeProtectsFullSourceBeforeAnyRequest() async throws {
        try await validateRecognitionCoverage(inReader: true)
    }

    func testReRecognizedRowsCanReflowButCannotReplaceAnIndependentBox() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let model = try await openAdmissionImage(store: store, pipeline: pipeline, reply: "入场\n不可退款\n每日开放")
        defer { model.cancel() }
        let previous = try XCTUnwrap(model.result)
        XCTAssertNil(previous.blocks)
        let input = try XCTUnwrap(previous.unpairedSourceBlocks)
        func missing(_ blocks: [ReadingBlock]) -> Bool {
            ReaderRetranslation.losesSource(previous, candidate: OCRResult(text: blocks.map(\.text).joined(separator: "\n"),
                languages: "英语", lowConfidence: false, blocks: blocks))
        }
        XCTAssertTrue(missing([input[2]]))
        XCTAssertTrue(missing([input[0], input[2]]))
        var displaced = input[1]
        displaced.text = "Open daily including holidays"
        displaced.sourceBox = input[2].sourceBox
        XCTAssertTrue(missing([input[0], displaced, input[2]]))
        var corrected = input[1]
        corrected.text = "No refund"
        XCTAssertFalse(missing([input[0], corrected, input[2]]))
        let joined = ReadingBlock(id: 1, text: "Admission   No refunds\nOpen daily")
        XCTAssertFalse(missing([joined]))
        XCTAssertTrue(missing([ReadingBlock(id: 1, text: "Admission Open daily")]))
    }

    func testMixedOperationsAndSnackCaptionAtImageReviewAndHistoryBoundaries() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let rows = ["ログイン / Sign up","保存 / Delete","Refund / キャンセル","おやつ / Snacks"]
        let good = ["登录 / 注册","保存 / 删除","退款 / 取消","点心"]
        let prior = try await actionResult(rows, translations: good, store: store, pipeline: pipeline)
        XCTAssertFalse(prior.incomplete)
        try store.record(prior)
        let history = store.history
        let cache = await pipeline.cache.statistics()
        XCTAssertEqual(cache.count, 1)
        try keepCard(prior, "同格操作完整-点心合译")
        for (i, repeated) in [["登录","保存","退款"],["注册","删除","取消"]].enumerated() {
            let bad = repeated.map { $0 + " / " + $0 } + ["点心 / 点心"]
            let damaged = try await actionResult(rows, translations: bad, store: store, pipeline: pipeline)
            XCTAssertTrue(damaged.incomplete)
            XCTAssertEqual(damaged.blocks?.filter { $0.untranslated == true }.map(\.id), [1,2,3])
            XCTAssertEqual(damaged.blocks?.last?.text, "点心 / 点心")
            try store.record(damaged)
            store.refreshRecent()
            XCTAssertEqual(store.history, history)
            for id in 1...3 {
                _ = try await reviewAction(prior, id: id, answer: bad[id-1], succeeds: false, store: store, pipeline: pipeline)
            }
            let after = await pipeline.cache.statistics()
            XCTAssertEqual(after, cache)
            try keepCard(damaged, "同格操作重复待补-\(i)")
        }
        let corrected = try await reviewAction(prior, id: 1, answer: "登录和注册", succeeds: true, store: store, pipeline: pipeline)
        let split = try await reviewAction(corrected, id: 4, answer: "点心 / 点心", succeeds: true, store: store, pipeline: pipeline)
        XCTAssertFalse(split.incomplete)
        XCTAssertEqual(store.history.map(\.id), [prior.id])
        XCTAssertEqual(store.history.first?.blocks?.map(\.text), ["登录和注册","保存 / 删除","退款 / 取消","点心 / 点心"])
        try keepCard(split, "同格操作修复-点心分译")
        let merged = try await reviewAction(split, id: 4, answer: "点心", succeeds: true, store: store, pipeline: pipeline)
        XCTAssertFalse(merged.incomplete)
        XCTAssertEqual(store.history.first?.blocks?.last?.text, "点心")
    }

    func testUnnumberedPricesCannotCrossRowsInImageReaderOrHistory() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        try store.change { $0.aiLayout = .concise }
        let rows = ["Coffee 450 yen","Tea 300 yen"]
        let data = imageInput(rows)
        for source in [SourceLanguage.automatic, .english] {
            try await insertReading(rows, data: data, source: source, into: pipeline, settings: store.settings)
        }
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        defer { model.cancel() }
        let initial = expectImageReply("[1] 咖啡 450 日元\n[2] 茶 300 日元", source: .automatic, target: .simplifiedChinese, rows: rows)
        model.open(data, languages: store.settings.actionLanguages)
        try await waitForImage(model)
        let prior = try XCTUnwrap(model.result, model.error ?? "")
        XCTAssertEqual(initial.value, 1)
        XCTAssertFalse(prior.incomplete)
        let history = store.history
        let cache = await pipeline.cache.statistics()
        XCTAssertEqual(cache.count, 1)
        try keepImage(UIImage(data: data), "两行价格-英文原图")
        try keepImage(await model.renderedImage(), "两行价格-原中文")
        for (i, reply) in ["咖啡 300 日元\n茶 450 日元", "咖啡 450 日元\n茶"].enumerated() {
            let ids = i == 0 ? [1,2] : [2]
            let reason = i == 0 ? "第 1、2 段" : "第 2 段"
            let direct = expectImageReply(reply, source: .english, target: .simplifiedChinese, rows: rows)
            model.selectActionLanguages(source: .english, target: .simplifiedChinese)
            try await waitForImage(model)
            XCTAssertEqual(direct.value, 1)
            XCTAssertTrue(model.error?.contains(reason) == true, model.error ?? "")
            XCTAssertTrue(model.error?.contains("重试") == true)
            XCTAssertEqual(model.result, prior)
            XCTAssertEqual(model.languageSettings.source, .automatic)
            try keepImage(await model.renderedImage(), "两行价格-拒绝错价-\(i)")
            let calls = expectImageReply(reply, source: .english, target: .simplifiedChinese, rows: rows)
            let next = try await imageRevision(prior, data: nil, source: .english, target: .simplifiedChinese,
                                               store: store, pipeline: pipeline)
            XCTAssertEqual(calls.value, 1)
            XCTAssertTrue(next.incomplete)
            XCTAssertEqual(next.blocks?.filter { $0.checkNumbers == true }.map(\.id), ids)
            XCTAssertThrowsError(try store.commitRevision(next, replacing: prior)) { err in
                XCTAssertTrue(err.localizedDescription.contains(reason))
            }
            XCTAssertThrowsError(try model.applyReview(next, expected: prior))
            store.refreshRecent()
            XCTAssertEqual(store.history, history)
            let after = await pipeline.cache.statistics()
            XCTAssertEqual(after, cache)
            if i == 0 {
                var fixed = next
                for id in [1,2] {
                    var row = try XCTUnwrap(fixed.blocks?[id-1])
                    row.text = id == 1 ? "咖啡 450 日元" : "茶 300 日元"
                    fixed = try TranslationReview.replacing(in: fixed, blockID: id, with: row)
                    XCTAssertEqual(fixed.incomplete, id == 1)
                }
                XCTAssertFalse(fixed.warning?.contains("数字") == true)
            }
        }
        let good = expectImageReply("咖啡 450 日元\n茶 300 日元", source: .english, target: .simplifiedChinese, rows: rows)
        model.retry()
        try await waitForImage(model)
        XCTAssertNil(model.error)
        XCTAssertEqual(good.value, 1)
        XCTAssertEqual(model.languageSettings.source, .english)
        XCTAssertEqual(model.result?.incomplete, false)
        XCTAssertEqual(store.history.map(\.id), [prior.id])
        XCTAssertEqual(store.history.first?.translated, "咖啡 450 日元\n茶 300 日元")
        let accepted = await pipeline.cache.statistics()
        XCTAssertEqual(accepted.count, 2)
        try keepCard(try XCTUnwrap(store.history.first), "两行价格-无编号正确重试")
        let grouped = ["Coffee 1,450 yen","Tea 2,300 yen"]
        let larger = imageInput(grouped)
        try await insertReading(grouped, data: larger, source: .english, into: pipeline, settings: store.settings)
        let formatted = expectImageReply("咖啡 1450 日元\n茶 2300 日元", source: .english,
            target: .simplifiedChinese, rows: grouped)
        model.open(larger, languages: ActionLanguages(source: .english, target: .simplifiedChinese, smart: false, keepChinese: true))
        try await waitForImage(model)
        XCTAssertEqual(formatted.value, 1)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.result?.incomplete, false)
        XCTAssertEqual(store.history.first?.translated, "咖啡 1450 日元\n茶 2300 日元")
        let formattedCache = await pipeline.cache.statistics()
        XCTAssertEqual(formattedCache.count, 3)
        try keepCard(try XCTUnwrap(model.result), "两行价格-千分位等价")
    }

    func testActionUntaggedTruncationCannotReplaceCompleteTextDirectionOrHistory() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        try store.change { $0.aiLayout = .concise }
        let rows = ["Admission", "No refunds", "Open daily"]
        let data = imageInput(rows)
        for source in [SourceLanguage.automatic, .english] {
            try await insertReading(rows, data: data, source: source, into: pipeline, settings: store.settings)
        }
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        defer { model.cancel() }
        let initial = plainReply("[1] 入场\n[2] 不可退款\n[3] 每日开放")
        model.open(data, languages: store.settings.actionLanguages)
        try await waitForImage(model)
        let before = try XCTUnwrap(model.result, model.error ?? "")
        XCTAssertEqual(initial.value, 1)
        XCTAssertEqual(before.mode, .quick)
        XCTAssertEqual(before.blocks?.map(\.text), ["入场", "不可退款", "每日开放"])
        XCTAssertFalse(before.incomplete)
        let history = store.history
        XCTAssertEqual(history.map(\.id), [before.id])
        try keepImage(model.image, "三行英文原图")
        try keepImage(await model.renderedImage(), "三行完整初译")
        for change in [false, true] {
            let truncated = plainReply("每日开放")
            if change { model.selectActionLanguages(source: .english, target: .simplifiedChinese) }
            else { model.translate(force: true) }
            try await waitForImage(model)
            store.refreshRecent()
            XCTAssertEqual(truncated.value, 1)
            XCTAssertEqual(model.result, before)
            XCTAssertEqual(store.history, history)
            XCTAssertEqual(model.languageSettings.source, .automatic)
            XCTAssertEqual(model.languageSettings.target, .simplifiedChinese)
            XCTAssertEqual(store.settings.source, .chinese)
            XCTAssertEqual(store.settings.target, .japanese)
            XCTAssertTrue(model.error?.contains("已保留原译文") == true, model.error ?? "")
            let count = await pipeline.cache.statistics().count
            XCTAssertEqual(count, 1)
        }
        try keepImage(await model.renderedImage(), "仅返回每日开放-保留三行")
        let untagged = plainReply("入场须知\n概不退款\n每天开放")
        model.retry()
        try await waitForImage(model)
        let readable = try XCTUnwrap(model.result, model.error ?? "")
        XCTAssertEqual(untagged.value, 1)
        XCTAssertNil(model.error)
        XCTAssertFalse(readable.incomplete)
        XCTAssertNil(readable.blocks)
        XCTAssertEqual(readable.translated, "入场须知\n概不退款\n每天开放")
        XCTAssertEqual(model.languageSettings.source, .english)
        XCTAssertEqual(store.history.map(\.id), [before.id])
        XCTAssertEqual(store.history.first?.translated, readable.translated)
        try keepCard(readable, "完整无编号三行")
        let numbered = plainReply("[1] 入场须知\n[2] 不接受退款\n[3] 每天开放")
        model.translate(force: true)
        try await waitForImage(model)
        XCTAssertEqual(numbered.value, 1)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.result?.blocks?.map(\.text), ["入场须知", "不接受退款", "每天开放"])
        XCTAssertEqual(store.history.map(\.id), [before.id])
        XCTAssertEqual(store.history.first?.translated, model.result?.translated)
        try keepImage(await model.renderedImage(), "完整编号三行")
    }

    func testFirstUntaggedFragmentIsReadableButNeverCachedOrSaved() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        try store.change { $0.aiLayout = .concise }
        let rows = ["Admission", "No refunds", "Open daily"]
        let data = imageInput(rows)
        try await insertReading(rows, data: data, source: .automatic, into: pipeline, settings: store.settings)
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        defer { model.cancel() }
        let calls = plainReply("每日开放")
        model.open(data, languages: store.settings.actionLanguages)
        try await waitForImage(model)
        let visible = try XCTUnwrap(model.result, model.error ?? "")
        XCTAssertEqual(calls.value, 1)
        XCTAssertTrue(visible.incomplete)
        XCTAssertEqual(visible.translated, "每日开放")
        XCTAssertTrue(visible.warning?.contains("无法逐行对照") == true)
        try store.record(visible)
        store.refreshRecent()
        XCTAssertTrue(store.history.isEmpty)
        let count = await pipeline.cache.statistics().count
        XCTAssertEqual(count, 0)
        try keepCard(visible, "首次仅有单行-可读未入库")
    }

    func testCompleteProvisionalSurvivesASingleUntaggedLineFromThree() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        try store.change { $0.aiLayout = .concise }
        let rows = ["Admission", "No refunds", "Open daily"], values = ["入场", "不可退款", "每日开放"]
        let data = imageInput(rows)
        try await insertReading(rows, data: data, source: .automatic, into: pipeline, settings: store.settings)
        let calls = plainReply("每日开放", delay: 0.35)
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        defer { model.cancel() }
        model.open(data, languages: store.settings.actionLanguages)
        for _ in 0..<150 where calls.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(calls.value, 1)
        let output = SystemTranslationOutput(text: values.joined(separator: "\n\n"),
            preparationSeconds: 0, translationSeconds: 0.1,
            blocks: rows.indices.map { ReadingBlock(id: $0 + 1, text: values[$0], original: rows[$0]) })
        model.applyProvisional(output, for: model.jobID)
        XCTAssertTrue(model.provisional)
        let first = try XCTUnwrap(model.result)
        XCTAssertTrue(store.history.isEmpty)
        try await waitForImage(model)
        XCTAssertFalse(model.provisional)
        XCTAssertFalse(model.upgraded)
        XCTAssertEqual(model.result, first)
        XCTAssertTrue(model.notice?.contains("不完整") == true)
        store.refreshRecent()
        XCTAssertEqual(store.history.map(\.id), [first.id])
        XCTAssertEqual(store.history.first?.blocks?.map(\.text), values)
        let count = await pipeline.cache.statistics().count
        XCTAssertEqual(count, 0)
        try keepCard(first, "系统先到-保留完整三行")
    }

    func testActionLanguageChangeCommitsOnceOnlyAfterCompleteSuccess() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let lines = ["Import contacts.csv", "Track order"]
        let bytes = imageInput(lines)
        try await insertReading(lines, data: bytes, source: .automatic, into: pipeline, settings: store.settings)
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        defer { model.cancel() }
        StubURLProtocol.registry.set { _ in
            try Self.response([.init(id: 1, text: "导入 ⟦F1⟧"), .init(id: 2, text: "跟踪订单")])
        }
        model.open(bytes, languages: store.settings.actionLanguages)
        try await waitForImage(model)
        let old = try XCTUnwrap(model.result, model.error ?? "")
        let image = try XCTUnwrap(model.image)
        try keepImage(image, "原图")
        try keepImage(await model.renderedImage(), "初译")
        XCTAssertFalse(old.incomplete)
        XCTAssertEqual(old.blocks?.map(\.text), ["导入 contacts.csv", "跟踪订单"])
        let history = store.history
        XCTAssertEqual(history.map(\.id), [old.id])
        func unchanged(_ phase: String) {
            store.refreshRecent()
            XCTAssertEqual(model.data, bytes, phase)
            XCTAssertTrue(model.image === image, phase)
            XCTAssertEqual(model.result, old, phase)
            XCTAssertEqual(model.languageSettings.source, .automatic, phase)
            XCTAssertEqual(model.languageSettings.target, .simplifiedChinese, phase)
            XCTAssertTrue(model.languageSettings.keepChineseTarget, phase)
            XCTAssertEqual(store.settings.source, .chinese, phase)
            XCTAssertEqual(store.settings.target, .japanese, phase)
            XCTAssertEqual(store.history, history, phase)
        }
        // Inject an OCR pass without usable characters, then HTTP failures
        // and a real incomplete block (the filename disappeared).
        for phase in ["OCR", "503", "blank", "partial", "cancel"] {
            try await insertReading(phase == "OCR" ? ["  "] : lines, data: bytes, source: .english,
                                    into: pipeline, settings: store.settings)
            let calls = RequestCounter()
            StubURLProtocol.registry.set { _ in
                calls.increment()
                switch phase {
                case "503": return (503, Data(#"{"error":{"message":"busy"}}"#.utf8))
                case "blank": return (200, Data(#"{"choices":[{"message":{"content":"  "},"finish_reason":"stop"}]}"#.utf8))
                case "cancel": Thread.sleep(forTimeInterval: 0.25)
                case "OCR": XCTFail("No request after an empty OCR result")
                default: break
                }
                return try Self.response([.init(id: 1, text: "インポート"), .init(id: 2, text: "注文追跡")])
            }
            model.selectActionLanguages(source: .english, target: .japanese)
            unchanged(phase + " in flight")
            if phase == "cancel" {
                for _ in 0..<100 where calls.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
                model.cancel()
                try await Task.sleep(for: .milliseconds(350))
            }
            try await waitForImage(model)
            XCTAssertEqual(calls.value == 0, phase == "OCR", phase)
            if phase == "partial" { XCTAssertTrue(model.error?.contains("不完整") == true, model.error ?? "") }
            if phase != "cancel" { XCTAssertNotNil(model.error, phase) }
            unchanged(phase)
            try keepImage(await model.renderedImage(), phase)
        }
        // Ordinary retranslation after a failed direction change uses the
        // committed direction. Only the explicit retry repeats the change.
        StubURLProtocol.registry.set { _ in (503, Data(#"{"error":{"message":"busy"}}"#.utf8)) }
        model.selectActionLanguages(source: .english, target: .japanese)
        try await waitForImage(model)
        unchanged("failed direction")
        StubURLProtocol.registry.set { request in
            let (prompt, _) = try Self.input(request)
            XCTAssertTrue(prompt.contains(TargetLanguage.simplifiedChinese.promptName))
            return (503, Data(#"{"error":{"message":"busy"}}"#.utf8))
        }
        model.translate(force: true)
        try await waitForImage(model)
        unchanged("ordinary retranslation")
        StubURLProtocol.registry.set { _ in (503, Data(#"{"error":{"message":"busy"}}"#.utf8)) }
        model.selectActionLanguages(source: .english, target: .japanese)
        try await waitForImage(model)
        unchanged("pending retry")
        let successes = RequestCounter()
        StubURLProtocol.registry.set { request in
            successes.increment()
            let (prompt, _) = try Self.input(request)
            XCTAssertTrue(prompt.contains(TargetLanguage.japanese.promptName))
            return try Self.response([.init(id: 1, text: "⟦F1⟧ をインポート"), .init(id: 2, text: "注文追跡")])
        }
        model.retry()
        unchanged("pending success")
        try await waitForImage(model)
        XCTAssertNil(model.error)
        XCTAssertEqual(successes.value, 1)
        XCTAssertTrue(model.image === image)
        XCTAssertEqual(model.data, bytes)
        XCTAssertEqual(model.languageSettings.source, .english)
        XCTAssertEqual(model.languageSettings.target, .japanese)
        XCTAssertEqual(model.result?.targetChoice, .japanese)
        XCTAssertEqual(model.result?.blocks?.last?.text, "注文追跡")
        try keepImage(await model.renderedImage(), "成功换方向")
        XCTAssertEqual(store.settings.source, .chinese)
        XCTAssertEqual(store.settings.target, .japanese)
        store.refreshRecent()
        XCTAssertEqual(store.history.map(\.id), [old.id])
        XCTAssertEqual(store.history.first?.translated, model.result?.translated)
    }

    func testCompleteProvisionalImageSurvivesAnIncompleteAIResult() async throws {
        let store = try actionStore(), (pipeline, _) = pipeline()
        let words = ["Track order", "Refund"]
        let bytes = imageInput(words)
        try await insertReading(words, data: bytes, source: .automatic, into: pipeline, settings: store.settings)
        let calls = RequestCounter()
        StubURLProtocol.registry.set { _ in
            calls.increment()
            Thread.sleep(forTimeInterval: 0.35)
            return try Self.response([.init(id: 1, text: "跟踪订单"), .init(id: 2, text: "Refund")])
        }
        let model = ImageModuleModel(store: store, pipeline: pipeline)
        defer { model.cancel() }
        model.open(bytes, languages: store.settings.actionLanguages)
        for _ in 0..<150 where calls.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(calls.value, 1)
        let output = SystemTranslationOutput(text: "查看订单\n\n退款", preparationSeconds: 0, translationSeconds: 0.1,
            blocks: [.init(id: 1, text: "查看订单", original: words[0]), .init(id: 2, text: "退款", original: words[1])])
        model.applyProvisional(output, for: model.jobID)
        XCTAssertTrue(model.provisional)
        let first = try XCTUnwrap(model.result)
        XCTAssertTrue(store.history.isEmpty)
        try await waitForImage(model)
        XCTAssertFalse(model.provisional)
        XCTAssertFalse(model.upgraded)
        XCTAssertEqual(model.result, first)
        XCTAssertTrue(model.notice?.contains("不完整") == true)
        try keepCard(first, "系统完整译文保留")
        store.refreshRecent()
        XCTAssertEqual(store.history.map(\.id), [first.id])
        XCTAssertEqual(store.history.first?.translated, first.translated)
    }

    func testOnlySelectedSourceIsSentAndHistoricalTargetIsKept() async throws {
        let (pipeline, _) = pipeline()
        let before = result()
        let counter = RequestCounter()
        StubURLProtocol.registry.set { request in
            counter.increment()
            let (prompt, document) = try Self.input(request)
            XCTAssertTrue(prompt.contains("Simplified Chinese")); XCTAssertFalse(prompt.contains("Translate every part into Japanese"))
            XCTAssertEqual(document.blocks.count, 1); XCTAssertEqual(document.blocks[0].id, 1)
            XCTAssertEqual(document.blocks[0].text, "Coffee 460 yen"); XCTAssertEqual(document.blocks[0].kind, .field)
            XCTAssertFalse(String(decoding: requestBody(request), as: UTF8.self).contains("sourceBox"))
            return try Self.response([.init(id: 1, text: "咖啡 460日元")])
        }
        var settings = AppSettings(); settings.provider = .custom; settings.target = .japanese
        settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "review-fixture"
        let block = try await pipeline.retranslateBlock(in: before, blockID: 2, correctedText: "Coffee 460 yen", settings: settings, key: "fixture-key")
        XCTAssertEqual(block.id, 2); XCTAssertEqual(block.original, "Coffee 460 yen")
        XCTAssertEqual(block.sourceBox, before.blocks?[1].sourceBox)
        XCTAssertNotNil(block.reviewEngine); XCTAssertEqual(counter.value, 1)
        _ = try await pipeline.retranslateBlock(in: before, blockID: 2, correctedText: "Coffee 460 yen", settings: settings, key: "fixture-key")
        XCTAssertEqual(counter.value, 2, "Explicit paragraph retranslation must request fresh output")
        let updated = try TranslationReview.replacing(in: before, blockID: 2, with: block)
        XCTAssertEqual(updated.blocks?[0], before.blocks?[0]); XCTAssertEqual(updated.blocks?[2], before.blocks?[2])
    }

    func testCorrectedSourceIsUsedForNextWholeTranslationAndManualEditsClearMapping() async throws {
        let store = try makeStore()
        let (pipeline, _) = pipeline()
        let counter = RequestCounter()
        StubURLProtocol.registry.set { request in
            counter.increment()
            let (_, document) = try Self.input(request)
            if counter.value == 3 {
                XCTAssertEqual(document.blocks.count, 3)
                XCTAssertTrue(document.blocks.contains { $0.text == "Coffee 460 yen" })
                XCTAssertFalse(document.blocks.contains { $0.text.contains("450") })
            }
            return try Self.response(document.blocks.map { block in
                let value = block.text.replacingOccurrences(of: "Menu", with: "菜单")
                    .replacingOccurrences(of: "Coffee", with: "咖啡").replacingOccurrences(of: "yen", with: "日元")
                    .replacingOccurrences(of: "No refunds.", with: "不可退款。")
                return .init(id: block.id, text: value)
            })
        }
        let model = TranslationViewModel(store: store, pipeline: pipeline)
        try model.acceptImage(DebugFixtures.image())
        model.text = "Menu\n\nCoffee 450 yen\n\nNo refunds."
        model.translate()
        for _ in 0..<100 where model.busy { try await Task.sleep(nanoseconds: 20_000_000) }
        let before = try XCTUnwrap(model.result)
        let block = try await pipeline.retranslateBlock(in: before, blockID: 2, correctedText: "Coffee 460 yen", settings: store.settings, key: "fixture-key")
        let updated = try TranslationReview.replacing(in: before, blockID: 2, with: block)
        try model.applyBlockReview(updated, expected: before)
        XCTAssertEqual(model.result, updated); XCTAssertEqual(model.text, updated.original)
        XCTAssertEqual(store.history.count, 1); XCTAssertEqual(store.history.first, updated)
        XCTAssertNil(model.recognizedOCR)
        model.modeChanged()
        XCTAssertTrue(model.text.contains("460"))
        model.translate()
        for _ in 0..<100 where model.busy { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(model.result?.translated.contains("460") == true)
        XCTAssertEqual(counter.value, 3)
        // Editing the same result from history must also refresh the active editor.
        let active = try XCTUnwrap(model.result)
        let historicalBlock = try await pipeline.retranslateBlock(in: active, blockID: 2, correctedText: "Coffee 480 yen", settings: store.settings, key: "fixture-key")
        let historicalEdit = try TranslationReview.replacing(in: active, blockID: 2, with: historicalBlock)
        XCTAssertTrue(try store.replaceRecordedResult(active, with: historicalEdit))
        model.refreshReviewedResult()
        XCTAssertEqual(model.result, historicalEdit); XCTAssertTrue(model.text.contains("480"))
        XCTAssertThrowsError(try model.applyBlockReview(updated, expected: before))
        model.resetRecognition()
        XCTAssertTrue(model.text.contains("480"), "An attached image must not turn reviewed manual text into automatic OCR")
        model.text = "A different document."
        model.refreshReviewedResult()
        XCTAssertNil(model.result)
    }

    func testCancelledBlockRequestCannotCommitOrChangeHistory() async throws {
        let store = try makeStore()
        let before = result(); try store.record(before)
        let (pipeline, _) = pipeline()
        let started = RequestCounter()
        StubURLProtocol.registry.set { _ in
            started.increment()
            Thread.sleep(forTimeInterval: 0.15)
            return try Self.response([.init(id: 1, text: "咖啡 460日元")])
        }
        let model = TranslationBlockReviewModel(selection: .init(result: before, blockID: 2), imageData: nil, pipeline: pipeline)
        model.drafts = ["Coffee 460 yen"]
        model.retranslate(using: store) { _, _ in XCTFail("A cancelled request must never commit") }
        for _ in 0..<50 where started.value == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(started.value, 1); XCTAssertTrue(model.busy)
        model.cancel()
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertFalse(model.busy); XCTAssertFalse(model.completed)
        XCTAssertEqual(store.history.first, before); XCTAssertEqual(model.selection.result, before)
    }

    func testReviewCompletesPartialSystemResultsAndReopensHistory() async throws {
        let (pipeline, _) = pipeline()
        for (recovery, issue) in [(LocalRecovery.pack, LocalIssue.pack(.english, .simplifiedChinese) as Error),
                                   (.changeLanguage, TranslationError.systemLanguageUnsupported as Error)] {
            for image in [false, true] {
                let name = UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                let fixture = KeychainStore(service: name)
                defer {
                    defaults.removePersistentDomain(forName: name)
                    try? fixture.write("", provider: .custom)
                    try? FileManager.default.removeItem(at: directory)
                }
                func reopen() -> SettingsStore { SettingsStore(defaults: defaults, directory: directory, keychain: fixture) }
                let store = reopen()
                var settings = AppSettings()
                settings.provider = .custom; settings.mode = .professional; settings.aiLayout = .detailed
                settings.saveRecentResult = true; settings.cacheTranslations = false
                settings.configuration.baseURL = "https://mock.test/v1"; settings.configuration.model = "fixture"
                try store.save(settings, keys: [AIProvider.custom.rawValue: "fixture-key"])
                let text = "Tea\n\nWater"
                let source = [ReadingBlock(id: 1, text: "Tea"), ReadingBlock(id: 2, text: "Water")]
                let work = LocalWork(text, blocks: image ? source : nil)
                let result = try await work.run(batch: { rows, accept in
                    XCTAssertEqual(rows.map(\.text), ["Tea", "Water"])
                    accept(rows[0].index, "茶")
                    throw issue
                }, single: { _ in XCTFail(); return "" })
                XCTAssertEqual(result.failures, 1)
                XCTAssertEqual(result.retries, 0)
                XCTAssertEqual(result.recovery, recovery)
                XCTAssertEqual(result.warning, "〔未译〕保留了原文。" + issue.localizedDescription)
                let before = TranslationResult(original: text, translated: result.output.text, sourceLanguages: "英语", target: "中文",
                    engine: "系统翻译", elapsed: 1, warning: image ? result.warning : nil, imageMode: image ? .text : nil,
                    mode: .quick, blocks: result.output.blocks, targetNote: image ? nil : result.warning, module: image ? .image : .quick,
                    sourceChoice: .english, targetChoice: .simplifiedChinese, localRecovery: result.recovery)
                XCTAssertTrue(before.incomplete)
                try store.record(before)
                XCTAssertTrue(reopen().history.isEmpty)
                let id = try XCTUnwrap(before.blocks?.last?.id)
                let model = TranslationBlockReviewModel(selection: .init(result: before, blockID: id), imageData: nil, pipeline: pipeline)
                let calls = RequestCounter()
                StubURLProtocol.registry.set { request in
                    calls.increment()
                    XCTAssertEqual(request.url?.host, "mock.test")
                    let (_, doc) = try Self.input(request)
                    XCTAssertEqual(doc.blocks.map(\.text), ["Water"])
                    return try Self.response([.init(id: 1, text: "水")])
                }
                var accepted: TranslationResult?
                model.retranslate(using: store) { old, new in accepted = try store.commitRevision(new, replacing: old) }
                try await waitUntilIdle(model)
                XCTAssertTrue(model.completed, model.error ?? "")
                XCTAssertEqual(calls.value, 1)
                let done = try XCTUnwrap(accepted)
                XCTAssertFalse(done.incomplete)
                XCTAssertNil(done.localRecovery)
                XCTAssertNil(done.warning)
                XCTAssertNil(done.targetNote)
                XCTAssertEqual(done.id, before.id)
                XCTAssertEqual(done.translated, "茶\n\n水")
                XCTAssertEqual(done.readerCopy(original: false), done.translated)
                XCTAssertEqual(reopen().history, [done])
            }
        }
    }

    func testSingleMenuReviewKeepsDraftAndHistoryUntilInnerActionIsRestored() async throws {
        let store = try makeStore()
        try store.change { $0.saveRecentResult = true }
        let original = "Select “Import contacts.csv” to continue."
        let prior = "选择“导入 contacts.csv”以继续。"
        let before = TranslationResult(original: original, translated: prior, sourceLanguages: "英语", target: "中文",
            engine: "fixture", elapsed: 1, imageMode: .text, mode: .professional,
            blocks: [.init(id: 1, text: prior, original: original)], sourceChoice: .english, targetChoice: .simplifiedChinese)
        try store.record(before)
        let (pipeline, _) = pipeline()
        let model = TranslationBlockReviewModel(selection: .init(result: before, blockID: 1), imageData: nil, pipeline: pipeline)
        let draft = "Select “Import My Contacts.csv” to continue."
        model.drafts = [draft]
        var commits = 0
        for complete in [false, true] {
            let calls = RequestCounter()
            StubURLProtocol.registry.set { request in
                calls.increment()
                let (_, doc) = try Self.input(request)
                XCTAssertEqual(doc.blocks.map(\.text), ["Select “Import ⟦F1⟧” to continue."])
                return try Self.response([.init(id: 1, text: complete ? "选择“导入 ⟦F1⟧”以继续。" : "选择“⟦F1⟧”以继续。")])
            }
            model.retranslate(using: store) { old, new in
                commits += 1
                _ = try store.commitRevision(new, replacing: old)
            }
            try await waitUntilIdle(model)
            store.refreshRecent()
            XCTAssertEqual(calls.value, 1)
            XCTAssertEqual(model.correctedText, draft)
            XCTAssertEqual(model.completed, complete)
            XCTAssertEqual(model.error == nil, complete)
            XCTAssertEqual(commits, complete ? 1 : 0)
            XCTAssertEqual(store.history.map(\.id), [before.id])
            XCTAssertEqual(store.recentResult?.translated, complete ? "选择“导入 My Contacts.csv”以继续。" : prior)
            XCTAssertEqual(store.recentResult?.original, complete ? draft : original)
        }
    }

    func testNetworkFailureAndIncompleteOutputKeepOriginalResultAndDraft() async throws {
        let store = try makeStore()
        let before = result(); try store.record(before)
        let (pipeline, _) = pipeline()
        for incomplete in [false, true] {
            StubURLProtocol.registry.set { _ in
                incomplete ? try Self.response([.init(id: 1, text: "咖啡 450日元")]) : (401, Data())
            }
            let model = TranslationBlockReviewModel(selection: .init(result: before, blockID: 2), imageData: nil, pipeline: pipeline)
            model.drafts = ["Coffee 460 yen"]
            model.retranslate(using: store) { _, _ in XCTFail("A failed request must never commit") }
            try await waitUntilIdle(model)
            XCTAssertNotNil(model.error); XCTAssertFalse(model.completed)
            XCTAssertEqual(model.correctedText, "Coffee 460 yen")
            XCTAssertEqual(store.history.first, before)
        }
    }

    func testHistoryRevisionDoesNotDuplicateReorderOrReviveDeletedRecord() throws {
        let store = try makeStore()
        let before = result(); try store.record(before)
        var newer = result(); newer.original = "Another record"; try store.record(newer)
        var updated = before; updated.warning = "reviewed"
        XCTAssertTrue(try store.replaceRecordedResult(before, with: updated))
        XCTAssertEqual(store.history.map(\.id), [newer.id, before.id]); XCTAssertEqual(store.history.count, 2)
        XCTAssertThrowsError(try store.replaceRecordedResult(before, with: updated)) {
            XCTAssertEqual($0 as? TranslationError, .reviewConflict)
        }
        try store.deleteResult(before.id)
        XCTAssertFalse(try store.replaceRecordedResult(updated, with: before))
        XCTAssertEqual(store.history.map(\.id), [newer.id])
        var settings = store.settings; settings.saveRecentResult = false
        try store.save(settings, keys: [:])
        XCTAssertFalse(try store.replaceRecordedResult(newer, with: newer)); XCTAssertTrue(store.history.isEmpty)
    }

    func testCropsUseBottomLeftCoordinatesAndApplyEXIFOrientation() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 120), format: format).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 200, height: 60))
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 60, width: 200, height: 60))
        }
        let png = try XCTUnwrap(image.pngData())
        let bottom = try XCTUnwrap(SourceImageCrop.png(png, box: .init(x: 0.2, y: 0.05, width: 0.5, height: 0.2)))
        XCTAssertGreaterThan(centerPixel(bottom)[2], 230); XCTAssertLessThan(centerPixel(bottom)[0], 20)
        let rotatedData = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(rotatedData, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image.cgImage!, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let left = try XCTUnwrap(SourceImageCrop.png(rotatedData as Data, box: .init(x: 0.05, y: 0.1, width: 0.25, height: 0.8)))
        XCTAssertGreaterThan(centerPixel(left)[2], 220); XCTAssertLessThan(centerPixel(left)[0], 30)
        XCTAssertNil(SourceImageCrop.png(png, box: .init(x: 4, y: 4, width: 0.1, height: 0.1)))
        XCTAssertNil(SourceImageCrop.png(png, box: .init(x: .nan, y: 0, width: 1, height: 1)))
    }
    private func centerPixel(_ data: Data) -> [UInt8] {
        let image = UIImage(data: data)!.cgImage!
        let center = image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1))!
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel
    }

    func testRealVisionBlockCanBeLocatedAndCroppedWithoutSavingImageToHistory() async throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600), format: format).pngData { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            ("Menu" as NSString).draw(at: CGPoint(x: 60, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 50), .foregroundColor: UIColor.black])
            ("Coffee 450 yen" as NSString).draw(at: CGPoint(x: 60, y: 250), withAttributes: [.font: UIFont.systemFont(ofSize: 36), .foregroundColor: UIColor.black])
        }
        let recognized = try await OCRService().recognize(data, source: .english, mode: .professional)
        let block = try XCTUnwrap(recognized.blocks.first { $0.text.contains("450") })
        let bounds = try XCTUnwrap(block.sourceBox)
        let crop = try XCTUnwrap(SourceImageCrop.png(data, box: bounds))
        let croppedOCR = try await OCRService().recognize(crop, source: .english)
        XCTAssertTrue(croppedOCR.text.contains("450")); XCTAssertFalse(croppedOCR.text.contains("Menu"))
        let encoded = try JSONEncoder().encode(result())
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("imageData"))
        XCTAssertLessThan(encoded.count, 4000)
        let attachment = XCTAttachment(data: crop, uniformTypeIdentifier: UTType.png.identifier)
        attachment.name = "译文核对原图区域-Vision"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testLongScreenshotReviewKeepsTheOCRResolutionForSmallPrint() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 10000), format: format).pngData { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 10000))
            ("Small print 19" as NSString).draw(at: CGPoint(x: 100, y: 5000), withAttributes: [.font: UIFont.systemFont(ofSize: 18), .foregroundColor: UIColor.black])
        }
        let crop = try XCTUnwrap(SourceImageCrop.png(data, box: .init(x: 0.1, y: 0.49, width: 0.8, height: 0.015)))
        XCTAssertGreaterThan(try XCTUnwrap(UIImage(data: crop)?.cgImage).width, 580)
    }

    func testStaleEditorCannotOverwriteAnotherRevision() async throws {
        let store = try makeStore()
        let before = result(); try store.record(before)
        let (pipeline, _) = pipeline()
        StubURLProtocol.registry.set { _ in try Self.response([.init(id: 1, text: "咖啡 460日元")]) }
        var another = before; another.warning = "another revision"
        try store.replaceRecordedResult(before, with: another)
        let model = TranslationBlockReviewModel(selection: .init(result: before, blockID: 2), imageData: nil, pipeline: pipeline)
        model.drafts = ["Coffee 460 yen"]
        model.retranslate(using: store) { expected, updated in
            guard try store.replaceRecordedResult(expected, with: updated) else { throw TranslationError.reviewConflict }
        }
        try await waitUntilIdle(model)
        XCTAssertEqual(model.error, TranslationError.reviewConflict.localizedDescription)
        XCTAssertFalse(model.completed); XCTAssertEqual(store.history.first, another)
    }
}

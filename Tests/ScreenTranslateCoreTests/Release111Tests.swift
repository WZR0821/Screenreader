import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

final class Release111Tests: XCTestCase {
    private func line(_ text: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double = 0.02) -> RecognizedLine {
        .init(text: text, x: x, y: y, width: w, height: h, confidence: 0.95)
    }

    func testUnverifiedInlineCommandsGetAnExplicitReviewEvenOnConfidentLines() throws {
        for sample in ["ファイル一覧は$Is-laで確認", "Use $ git --version now", "运行 % curl -IL",
                       "試す $ ls -la と $ git status --short"] {
            var line = RecognizedLine(text: sample, x: 0.08, y: 0.75, width: 0.78, height: 0.05, confidence: 1)
            let ranges = OCRScriptReview.commandRanges(in: sample)
            XCTAssertEqual(ranges.count, sample.hasPrefix("試す") ? 2 : 1)
            let items = OCRReview.items([line], imageWidth: 900, imageHeight: 1700, japanese: false)
            let item = try XCTUnwrap(items.first)
            XCTAssertEqual(item.text, sample)
            XCTAssertEqual(item.box, line.box)
            for range in ranges {
                XCTAssertTrue(item.reasons.contains { $0.contains("命令") && $0.contains(sample[range]) })
            }
            line.commandsVerified = true
            XCTAssertTrue(OCRReview.items([line], imageWidth: 900, imageHeight: 1700, japanese: false).isEmpty)
        }
        for value in ["$40-60 for lunch", "USD $ 5-10", "50% off-site", "Home $HOME", "git status --short", "support@example.org"] {
            XCTAssertTrue(OCRScriptReview.commandRanges(in: value).isEmpty, value)
        }
    }

    func testCriticalDateAndWrongScriptAreReviewedBeforeOrdinaryLowConfidenceText() {
        var normal = line("普通の説明です。", 0.1, 0.8, 0.5); normal.confidence = 0.2
        let title = line("Booking confirmed / 7*J5₴7", 0.1, 0.6, 0.8)
        let deadline = line("2026110106まで。", 0.1, 0.3, 0.5)
        let amount = line("·4,800", 0.7, 0.4, 0.2)
        let rows = [normal, title, deadline, amount, line("¥980", 0.7, 0.45, 0.15)]
        let order = rows.sorted { OCRRefinementPolicy.priority($0, in: rows, japaneseContext: true)
            < OCRRefinementPolicy.priority($1, in: rows, japaneseContext: true) }
        XCTAssertEqual(order.prefix(4).map(\.text), [deadline.text, title.text, amount.text, normal.text])
        XCTAssertEqual(OCRScriptReview.bilingualRange(in: title.text).map { String(title.text[$0]) }, "7*J5₴7")
        XCTAssertNil(OCRScriptReview.bilingualRange(in: "Booking / 予約完了"))
        XCTAssertNil(OCRScriptReview.bilingualRange(in: "Reference / A17-2046"))
    }

    func testChineseTagsNeedPageEvidenceAndTwoMatchingPixelReadings() {
        var row = line("唖光黑／帯温度汁・数量✕1・自首", 0.05, 0.73, 0.47)
        row.confidence = 0.3
        let anchors = [line("购物车", 0.05, 0.91, 0.17), line("不锈钢手冲壶", 0.05, 0.77, 0.43)]
        XCTAssertTrue(OCRScriptReview.hasChineseContext(anchors + [row]))
        XCTAssertFalse(OCRScriptReview.hasChineseContext([row, anchors[0]]))
        XCTAssertFalse(OCRScriptReview.hasChineseContext(anchors + [line("お知らせ", 0, 0.5, 0.4)]))
        var vertical = row
        vertical.vertical = true
        XCTAssertFalse(OCRScriptReview.hasChineseContext(anchors + [vertical]))
        XCTAssertEqual(OCRScriptReview.chineseLabelRanges(row).map { String(row.text[$0]) }, ["自首", "帯温度汁", "唖光黑"])
        row.text = "象牙白 /1-2人份・数量✕1・包部"
        XCTAssertEqual(OCRScriptReview.chineseLabelRanges(row).map { String(row.text[$0]) }, ["包部"])
        row.confidence = 0.9
        XCTAssertTrue(OCRScriptReview.chineseLabelRanges(row).isEmpty)
        row.confidence = 0.3
        for text in ["在庫あり・発注", "サービス・無料", "编号・A32", "数量・12", "价格・¥249", "日付・2026/10/06"] {
            row.text = text
            XCTAssertTrue(OCRScriptReview.chineseLabelRanges(row).isEmpty, text)
        }
        XCTAssertEqual(OCRScriptReview.chineseLabel(original: "自首", first: "自营", second: "自营"), "自营")
        XCTAssertEqual(OCRScriptReview.chineseLabel(original: "包部", first: "包邮", second: "包邮"), "包邮")
        for wrong in ["包邮2", "包2", "免费", "包", "部長", "送料", "こみ"] {
            XCTAssertNil(OCRScriptReview.chineseLabel(original: "包部", first: wrong, second: wrong))
        }
        XCTAssertNil(OCRScriptReview.chineseLabel(original: "包部", first: "包邮", second: "包部"))
    }

    func testOnlyMatchingLocalInkCanResolveTwoUncertainChineseReads() {
        var row = line("哑光黑／帯温度汁・数量✕1・自营", 0.05, 0.73, 0.47)
        row.confidence = 0.3
        row.alternatives = [row.text]
        let range = (row.text as NSString).range(of: "帯温度汁")
        let label: OCRScriptReview.LabelReadings = (range, ("带温度计", 0.5), ("带温度计", 0.5))
        let corrected = OCRScriptReview.reviewingChineseLabels(row, [label]) { region, old, new in
            region == range && old == "帯温度汁" && new == "带温度计"
        }
        XCTAssertEqual(corrected.text, "哑光黑／带温度计・数量✕1・自营")
        XCTAssertEqual(corrected.confidence, row.confidence)
        XCTAssertEqual(corrected.alternatives, [row.text])
        let uncertain = OCRScriptReview.reviewingChineseLabels(row, [label]) { _, _, _ in false }
        XCTAssertEqual(uncertain.text, row.text)
        XCTAssertEqual(uncertain.alternatives.first, corrected.text)
        for other in [("带温度表", Float(1)), ("带温度计", Float(0.3)), ("带温度计", Float(0.49))] {
            let result = OCRScriptReview.reviewingChineseLabels(row, [(range, label.first, other)]) { _, _, _ in
                XCTFail("Inconsistent or weak crop readings must not promote a candidate")
                return true
            }
            XCTAssertEqual(result.text, row.text)
        }
    }

    func testUncertainChineseLabelsAreOnlySuggestedWithTheOtherCorrectionsIntact() {
        var row = line("唖光黑／帯温度汁・数量✕1・自首", 0.05, 0.73, 0.47)
        row.confidence = 0.3
        row.alternatives = [row.text]
        let labels: [OCRScriptReview.LabelReadings] = [
            ((row.text as NSString).range(of: "自首"), ("自营", 1), ("自营", 1)),
            ((row.text as NSString).range(of: "帯温度汁"), ("带温度计", 0.5), ("带温度计", 0.5)),
            ((row.text as NSString).range(of: "唖光黑"), ("哑光黑", 1), ("哑光黑", 1))
        ]
        let updated = OCRScriptReview.reviewingChineseLabels(row, labels)
        XCTAssertEqual(updated.text, "哑光黑／帯温度汁・数量✕1・自营")
        XCTAssertEqual(updated.confidence, row.confidence)
        XCTAssertEqual(updated.alternatives, ["哑光黑／带温度计・数量✕1・自营", row.text])
        XCTAssertEqual(OCRScriptReview.reviewingChineseLabels(row, labels.reversed()), updated)
        let range = labels[1].range
        for second in [("带温度计", Float(0.3)), ("带温度表", Float(1))] {
            XCTAssertEqual(OCRScriptReview.reviewingChineseLabels(row, [(range, ("带温度计", 1), second)]), row)
        }
        let borderline = OCRScriptReview.reviewingChineseLabels(row, [(range, ("带温度计", 1), ("带温度计", 0.84))])
        XCTAssertEqual(borderline.text, row.text)
        XCTAssertTrue(borderline.alternatives.first?.contains("带温度计") == true)
    }

    func testRealMuseumWebParagraphKeepsWordsAcrossJapaneseWraps() {
        // Geometry from Vision on a real iPhone Safari capture of tnm.jp,
        // modules/r_free_page/index.php?id=167&lang=ja#tokuten (2026-10-07).
        let body = [
            line("会員校の学生・教職員は、本館（日本ギャラリー）、東", 0.058, 0.692, 0.871, 0.021),
            line("洋館（アジアギャラリー）、平成館1階（日本の考古）、", 0.058, 0.658, 0.875, 0.023),
            line("法隆寺宝物館（法隆寺献納宝物）の東博コレクショ", 0.058, 0.627, 0.846, 0.019),
            line("ン展を、会員期間中、何度でも無料でご覧いただけ", 0.058, 0.588, 0.850, 0.023),
            line("ます。", 0.058, 0.554, 0.100, 0.021),
            line("（注）黒田記念館はどなたでも無料でご観覧いただ", 0.058, 0.523, 0.850, 0.019),
            line("けます。", 0.058, 0.485, 0.133, 0.023)
        ]
        let rows = [line("特典", 0.404, 0.825, 0.192, 0.044),
                    line("●東博コレクション展の無料観覧", 0.05, 0.746, 0.575, 0.019)] + body
        let blocks = OCRLayout.readingBlocks(rows)
        XCTAssertEqual(blocks.count, 4, "\(blocks)")
        XCTAssertEqual(blocks.map(\.kind), [.heading, .listItem, .paragraph, .paragraph])
        XCTAssertEqual(blocks[2].text, body.prefix(5).map(\.text).joined())
        XCTAssertEqual(blocks[3].text, body.suffix(2).map(\.text).joined())
        XCTAssertTrue(OCRLayout.assemble(rows).contains("東洋館"))
        XCTAssertTrue(OCRLayout.assemble(rows).contains("コレクション展"))
    }

    func testSilentIconOCRDoesNotBecomeRequiredAndBatteryDoesNotBecomeMinutes() {
        let content = line("所要時間39分。14:53発。", 0.06, 0.7, 0.7)
        let rows = [line("14:53必", 0.11, 0.964, 0.16),
                    line("：！！！の", 0.71, 0.960, 0.11), line("39分", 0.84, 0.960, 0.08), content]
        XCTAssertEqual(OCRLayout.readableLines(rows, aspectRatio: 2796.0 / 1290), [content])
        XCTAssertEqual(OCRLayout.readableLines(rows, aspectRatio: 1.4), rows)
        let document = [rows[0], content]
        XCTAssertEqual(OCRLayout.readableLines(document, aspectRatio: 2.17), document)
    }

    func testRealContentStartingWithTimeIsKeptInTopMargin() {
        let rows = [line("14:53発車", 0.05, 0.95, 0.18), line("39分", 0.84, 0.96, 0.08)]
        XCTAssertEqual(OCRLayout.readableLines(rows, aspectRatio: 2.17), rows)
    }

    func testJapaneseOptionsAndDifferentColumnsAreNotMergedAsProse() {
        let rows = [line("ドリンク / Drinks　必須選択", 0.06, 0.8, 0.85),
                    line("ジンジャーエール / Ginger ale", 0.06, 0.7, 0.70),
                    line("オレンジジュース / Orange juice", 0.06, 0.62, 0.72)]
        XCTAssertEqual(OCRLayout.readingBlocks(rows).map(\.text), rows.map(\.text))
        let columns = [line("こちらの条件が適用される場合には、", 0.03, 0.4, 0.52),
                       line("お申し込みは不要です。", 0.57, 0.365, 0.42)]
        XCTAssertEqual(OCRLayout.readingBlocks(columns).count, 2)
    }

    func testBilingualInstitutionLabelStaysTogether() {
        let rows = [line("東京国立博物館", 0.158, 0.902, 0.296, 0.023),
                    line("TOKYO NATIONAL MUSEUM", 0.158, 0.890, 0.296, 0.012),
                    line("特典", 0.404, 0.825, 0.192, 0.044)]
        let blocks = OCRLayout.readingBlocks(rows)
        XCTAssertEqual(blocks.map(\.text), rows.map(\.text))
        XCTAssertEqual(blocks.map(\.place?.far), [false, false, true], "The two names stay close together")
    }

    func testEnglishHeadingsDoNotHideEntireParagraphsInTheWrongLanguage() {
        let wrong = "Text meaning\n" + String(repeating: "会员学校的学生和教职员工可在会员期间免费参观博物馆。", count: 5) + "\nScene\n这是一张博物馆网页截图。"
        XCTAssertThrowsError(try APIClient.validateOutputLanguage(wrong, target: .english)) {
            XCTAssertEqual($0 as? TranslationError, .unexpectedLanguage)
        }
        XCTAssertNoThrow(try APIClient.validateOutputLanguage(wrong, target: .simplifiedChinese))
        XCTAssertNoThrow(try APIClient.validateOutputLanguage("Visit 東京国立博物館 (Tokyo National Museum). Admission is 1,000 yen.", target: .english))
        XCTAssertNoThrow(try APIClient.validateOutputLanguage("東京国立博物館", target: .english))
    }
}

final class Release111RequestTests: XCTestCase {
    func testProductOptionsUseSingleTranslationRuleOnlyForProductScreenshots() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        var settings = AppSettings()
        settings.provider = .custom
        settings.configuration.baseURL = "https://fixture.invalid/v1"
        settings.configuration.model = "ui-test-model"
        settings.configuration.style = .chatCompletions
        settings.mode = .professional
        settings.target = .english
        let source = "北川 K2／深蓝・数量×2・¥680"
        let translation = "北川 K2 / Navy blue · Quantity ×2 · ¥680"
        for (page, image) in [(ScreenPlace.Page.products, true), (.products, false), (.plain, true)] {
            var block = ReadingBlock(id: 1, text: source)
            block.place = ScreenPlace(row: 0, edge: .left, line: 0, far: false, boxed: false, quiet: true, page: page)
            StubURLProtocol.registry.set { request in
                let body = try JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any]
                let messages = try XCTUnwrap(body?["messages"] as? [[String: String]])
                let prompt = try XCTUnwrap(messages.first?["content"])
                XCTAssertTrue(prompt.contains(ProfessionalLayout.instructions))
                XCTAssertEqual(prompt.contains("translate each attribute once"), image && page == .products)
                let payload = try XCTUnwrap(messages.last?["content"])
                let document = try JSONDecoder().decode(ProfessionalLayout.Document.self, from: Data(payload.utf8))
                XCTAssertEqual(document.blocks.map(\.text), [source])
                let answer = #"{"blocks":[{"id":1,"text":"\#(translation)"}]}"#
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": answer]]]]))
            }
            let output = try await APIClient(session: session).translate(source, settings: settings, apiKey: "fixture",
                fromImageText: image, preserveBlocks: true, readingBlocks: [block])
            XCTAssertEqual(output.blocks?.first?.text, translation)
            XCTAssertEqual(output.blocks?.first?.original, source)
            XCTAssertEqual(output.blocks?.first?.place, block.place)
            XCTAssertNil(output.warning)
        }
    }

    func testDeepSeekProfessionalAndVisionUseDocumentedLowEffortAcrossProtocols() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        for style in APIStyle.allCases {
            for mode in [TranslationMode.professional, .visual] {
                var settings = AppSettings(); settings.provider = .deepSeek; settings.mode = mode
                settings.configuration.style = style
                // 2.2: 精细 turns thinking off (faster, same quality); 看图讲解 keeps it low.
                let think = mode == .visual
                StubURLProtocol.registry.set { request in
                    let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
                    if style == .responses {
                        XCTAssertEqual((body["reasoning"] as? [String: String])?["effort"], think ? "low" : "none")
                        XCTAssertNil(body["thinking"])
                        return (200, Data(#"{"output":[{"type":"message","content":[{"type":"output_text","text":"你好"}]}]}"#.utf8))
                    }
                    XCTAssertEqual((body["thinking"] as? [String: String])?["type"], think ? "enabled" : "disabled")
                    if style == .anthropicMessages {
                        XCTAssertEqual((body["output_config"] as? [String: String])?["effort"], think ? "low" : nil)
                        XCTAssertNil(body["reasoning_effort"])
                        return (200, Data(#"{"content":[{"type":"text","text":"你好"}]}"#.utf8))
                    }
                    XCTAssertEqual(body["reasoning_effort"] as? String, think ? "low" : nil)
                    return (200, Data(#"{"choices":[{"message":{"content":"你好"}}]}"#.utf8))
                }
                _ = try await APIClient(session: session).translate("Hello", settings: settings, apiKey: "fixture-key",
                    imageJPEG: mode == .visual ? Data("fixture".utf8) : nil)
            }
        }
    }
}

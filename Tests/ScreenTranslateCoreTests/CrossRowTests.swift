#if os(iOS)
import UIKit
#else
import ImageIO
#endif
import XCTest
#if canImport(ScreenTranslate)
@testable import ScreenTranslate
#else
@testable import ScreenTranslateCore
#endif
final class CrossRowTests: XCTestCase {
    private struct Line: Codable { var text: String; var x, y, width, height: Double; var confidence: Float; var slope: Double; var box: [Double]? }
    private struct Page: Codable { var width, height: Int; var lines: [Line] }
    private func fixture(_ name: String, _ ext: String) throws -> URL {
        #if os(iOS)
        return try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
        #else
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return folder.appendingPathComponent("Fixtures/screens-v1").appendingPathComponent(name + "." + ext)
        #endif
    }

    func testFirstVisibleCharacterAcrossRows() throws {
        let pages = try JSONDecoder().decode([String: Page].self, from: Data(contentsOf: fixture("pages", "json")))
        let probes: [(String, [String], [Int])] = [
            ("左右错开", ["京都早餐七选","点赞 128","雨天美术馆","点赞 86","初次体验陶艺","点赞 57","离车站五分钟的温泉","点赞 204","冬日动物园","逛旧书店"],[3,4]),
            ("商品参数", ["轻便登山鞋","¥12,800 含税包邮","材质","鞋面：尼龙、人造革","鞋底：橡胶","重量","单只约310克（26厘米）","防水","水深4厘米可防水4小时","尺码","24.0～29.0厘米","每档0.5厘米","产地","越南","质保","收货后一年","加入购物车"],[4,5])
        ]
        for (name, translated, pair) in probes {
            let page = try XCTUnwrap(pages[name])
            let data = try Data(contentsOf: fixture(name, "png"))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let lines = page.lines.map { t in
                var l = RecognizedLine(text: t.text, x: t.x, y: t.y, width: t.width, height: t.height, confidence: t.confidence)
                l.slope = t.slope
                l.textBox = t.box.map { OCRTextBox(x: $0[0], y: t.y, width: $0[1], height: t.height) }
                return l
            }
            let pixelsForArrangement = ScreenPixels(image)
            var blocks = ScreenArrangement.blocks(lines, aspect: Double(page.height) / Double(page.width), pixels: pixelsForArrangement, clean: true).blocks
            guard blocks.count == translated.count else { XCTFail("Unexpected block count: \(blocks.count)"); continue }
            for i in blocks.indices { blocks[i].original = blocks[i].text; blocks[i].text = translated[i] }
            let result = TranslationResult(original: "日本語", translated: translated.joined(separator:"\n"),
                sourceLanguages: "日语", target: "中文", engine: "fixture", elapsed: 0, blocks: blocks)
            let items = ImageTranslationLayout.items(in: result)
            for id in pair {
                let b = try XCTUnwrap(blocks.first(where: { $0.id == id }))
                let item = try XCTUnwrap(items.first(where: { $0.blockID == id }))
                XCTAssertEqual(b.place?.edge, .left)
                XCTAssertEqual(item.alignment, .leading, name+" #\(id)")
            }
        }
    }

    private func column(_ xs: [Double], widths: [Double], page: ScreenPlace.Page = .fields,
                        edge: ScreenPlace.Edge = .left) -> [ImageTranslationLayout.Item] {
        let blocks = xs.enumerated().map { (i, x) -> ReadingBlock in
            ReadingBlock(id: 10 + i, text: "行", kind: i == 0 ? .heading : .paragraph, original: "Line",
                sourceBox: .init(x: x, y: 0.8 - 0.08 * Double(i), width: widths[i], height: 0.04),
                sourceLineHeight: 0.04, sourceLineCount: 1,
                place: .init(row: i, edge: edge, line: 0.3, far: false, boxed: false, order: i,
                             above: i > 0 ? i - 1 : nil, page: page))
        }
        return ImageTranslationLayout.items(in: .init(original: "Line", translated: "行", sourceLanguages: "英语",
            target: "中文", engine: "fixture", elapsed: 0, blocks: Array(blocks.reversed())))
    }

    func testOneColumnCanSpanFontGroupsWithoutJumpingAtTheBoundary() throws {
        let rows = column([129,126.1,122.5,123].map { $0 / 360 }, widths: [0.43,0.59,0.26,0.16])
        XCTAssertEqual(rows.count, 4)
        let edge = try XCTUnwrap(rows.first?.columnLeft)
        for row in rows {
            XCTAssertEqual(row.columnLeft, edge)
            XCTAssertLessThanOrEqual(abs(row.box.x - edge), 0.01201)
            XCTAssertEqual(row.alignment, .leading)
        }
    }

    func testPerspectiveAndDeliberateIndentationAreNotFlattened() {
        let slanted = column([30.5,34.7,36.2,40,40.2].map { $0 / 360 }, widths: [0.33,0.33,0.33,0.28,0.29])
        XCTAssertEqual(slanted.count, 5)
        for row in slanted { XCTAssertEqual(row.columnLeft, row.box.x) }
        XCTAssertTrue(column([0.10,0.18], widths: [0.4,0.2]).allSatisfy { $0.columnLeft == nil })
        XCTAssertTrue(column([0.1,0.1], widths: [0.5,0.3], page: .chat).allSatisfy { $0.columnLeft == nil })
        XCTAssertTrue(column([0.3,0.31], widths: [0.4,0.38], edge: .center).allSatisfy { $0.alignment == .center })
        XCTAssertTrue(column([0.6,0.6], widths: [0.32,0.38], edge: .right).allSatisfy { $0.alignment == .trailing })
    }

    func testBulletOutsideTheWordBoxIsPaintedOnlyOnce() throws {
        var line = RecognizedLine(text: "• Meeting", x: 0.05, y: 0.5, width: 0.4, height: 0.03, confidence: 1)
        line.textBox = .init(x: 0.10, y: 0.5, width: 0.35, height: 0.03)
        func overlay(_ line: RecognizedLine, _ translation: String) throws -> String {
            var block = try XCTUnwrap(ScreenArrangement.blocks([line], aspect: 2, pixels: nil, clean: false).blocks.first)
            block.original = block.text
            block.text = translation
            let result = TranslationResult(original: line.text, translated: translation, sourceLanguages: "英语",
                target: "中文", engine: "fixture", elapsed: 0, blocks: [block])
            return try XCTUnwrap(ImageTranslationLayout.items(in: result).first).text
        }
        XCTAssertEqual(try overlay(line, "• 会议"), "会议")
        XCTAssertEqual(try overlay(line, "1. 会议"), "1. 会议")
        line.textBox = nil
        XCTAssertEqual(try overlay(line, "• 会议"), "• 会议")
    }

    func testLeftAlignedPricePairOverridesTheGenericPriceColumn() throws {
        var rows = [ReadingBlock]()
        for (i, width) in [0.42, 0.17].enumerated() {
            rows.append(ReadingBlock(id: i + 1, text: "原价", original: "3,980円",
                sourceBox: .init(x: 0.405 + Double(i) * 0.004, y: 0.7 - Double(i) * 0.08, width: width, height: 0.05),
                place: .init(row: i, edge: .right, line: 1, far: false, boxed: false, order: i,
                             above: i > 0 ? 0 : nil, page: .menu, price: true)))
        }
        let result = TranslationResult(original: "価格", translated: "价格", sourceLanguages: "日语", target: "中文",
                                       engine: "fixture", elapsed: 0, blocks: rows)
        let pair = ImageTranslationLayout.items(in: result)
        XCTAssertEqual(pair.count, 2)
        let first = try XCTUnwrap(pair.first?.columnLeft)
        XCTAssertEqual(first, pair.last?.columnLeft)
        XCTAssertTrue(pair.allSatisfy { $0.alignment == .leading })
    }

    func testExplicitCheckboxAndCommentKeepTheFullSourceBounds() throws {
        for value in ["[X] Send the report", "[ ] Close the file", "// Retry the request"] {
            var line = RecognizedLine(text: value, x: 0.05, y: 0.75, width: 0.63, height: 0.03, confidence: 1)
            line.textBox = .init(x: 0.11, y: line.y, width: 0.57, height: line.height)
            let item = try XCTUnwrap(ScreenArrangement.blocks([line], aspect: 2, pixels: nil, clean: false).blocks.first)
            XCTAssertEqual(item.sourceBox, line.box, value)
        }
    }

    func testTimelineIncludesTheWordsButLeavesTheDotUntouched() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 600, height: 600, bitsPerComponent: 8,
            bytesPerRow: 2400, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
        context.setFillColor(gray: 0, alpha: 1)
        context.fillEllipse(in: CGRect(x: 60, y: 311, width: 8, height: 8))
        context.fill(CGRect(x: 90, y: 303, width: 130, height: 24))
        let pixels = try XCTUnwrap(ScreenPixels(try XCTUnwrap(context.makeImage())))
        let line = RecognizedLine(text: "・ 配送中", x: 0.1, y: 0.5, width: 0.3, height: 0.05, confidence: 1)
        let body = try XCTUnwrap(pixels.timelineBody(line))
        XCTAssertEqual(body.x, 0.15, accuracy: 0.003)
        XCTAssertEqual(body.x + body.width, line.x + line.width, accuracy: 0.00001)
        var noDot = line
        noDot.x = 0.15
        XCTAssertNil(pixels.timelineBody(noDot))
    }

    func testIsolatedTallOCRBoxDoesNotDoubleNearbyFonts() {
        let items = [0.030,0.031,0.067].enumerated().map { i, h in
            ImageTranslationLayout.Item(blockID: i, cell: 0, text: "示例", original: "short name",
                box: .init(x: 0.1, y: 0.75 - 0.09 * Double(i), width: 0.3, height: h),
                vertical: false, heading: false, lineHeight: h)
        }
        let values = ImageTranslationLayout.placements(for: items, in: .init(width: 360, height: 640), rooms: [])
        XCTAssertLessThan(values[0].line, 22)
        XCTAssertLessThan(values[1].line, 22)
    }

    func testCommentCenteredOnTheScreenKeepsItsCodeIndent() throws {
        let rows = column([0.175, 0.175], widths: [0.64, 0.62], page: .code)
        XCTAssertEqual(rows.count, 2)
        for row in rows {
            XCTAssertEqual(row.alignment, .leading)
            XCTAssertEqual(try XCTUnwrap(row.columnLeft), row.box.x)
        }
    }

    func testShortRepeatedCountersStayBelowTheirTitles() {
        let lines = [
            RecognizedLine(text: "雨の日に行きたい美術館", x: 0.508, y: 0.634, width: 0.414, height: 0.0252, confidence: 1),
            RecognizedLine(text: "いいね86", x: 0.511, y: 0.604, width: 0.136, height: 0.0192, confidence: 1),
            RecognizedLine(text: "はじめての陶芸体験", x: 0.511, y: 0.381, width: 0.339, height: 0.0252, confidence: 1),
            RecognizedLine(text: "いいね 57", x: 0.511, y: 0.351, width: 0.136, height: 0.0204, confidence: 1)
        ]
        let result = ScreenArrangement.blocks(lines, aspect: 1.77, pixels: nil, clean: true)
        XCTAssertEqual(result.blocks.map(\.text), lines.map(\.text))
    }
}

import XCTest
import ImageIO
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// Optional test images stay outside the published fixtures.
enum ScreenTestAssets {
    static let root: URL = {
        if let path = ProcessInfo.processInfo.environment["SCREENS_TEST_ASSETS"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("work/ScreenTestAssets", isDirectory: true)
    }()
    static let privatePages = root.appendingPathComponent("private", isDirectory: true)
}

/// 3.0.0 (54): one set of rules sets the texts of a screen where the screen
/// has them. The pages are stored as Vision read them, so a run never depends
/// on recognition; `screens-v1/expected.json` was checked by eye, page by page.
/// `SCREENS_RECORD=1` writes it again after a rule has changed on purpose.
final class ScreenArrangementTests: XCTestCase {
    private struct Line: Codable { var text: String; var x, y, width, height: Double; var confidence: Float; var slope: Double; var box: [Double]? }
    private struct Page: Codable { var image: String?; var width, height: Int; var lines: [Line] }
    private struct Piece: Codable, Equatable {
        var text: String, edge: String, line: Double, marks: String
        func matches(_ other: Piece) -> Bool { text == other.text && edge == other.edge && marks == other.marks && abs(line - other.line) < 0.015 }
    }
    private struct Expected: Codable { var page: String; var rows: [[Piece]] }

    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    private func image(_ url: URL) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), url.lastPathComponent)
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func arrange(_ page: Page, image: CGImage?) -> ScreenArrangement.Result {
        ScreenArrangement.read(lines(page), aspect: Double(page.height) / Double(page.width), pixels: image.flatMap { ScreenPixels($0) })
    }

    private func lines(_ page: Page) -> [RecognizedLine] {
        page.lines.map { line in
            var value = RecognizedLine(text: line.text, x: line.x, y: line.y, width: line.width, height: line.height, confidence: line.confidence)
            value.slope = line.slope
            value.textBox = line.box.map { OCRTextBox(x: $0[0], y: line.y, width: $0[1], height: line.height) }
            return value
        }
    }

    private func expected(_ result: ScreenArrangement.Result) -> Expected {
        Expected(page: result.page.rawValue, rows: result.rows.map { $0.map { text in
            Piece(text: text.text, edge: text.edge.rawValue, line: (text.line * 1000).rounded() / 1000,
                  marks: (text.far ? "far " : "") + (text.boxed ? "boxed " : "") + (text.quiet ? "quiet " : "") + (text.ruled ? "ruled" : ""))
        } })
    }

    private func compare(_ result: Expected, _ wanted: Expected, _ name: String) {
        XCTAssertEqual(result.page, wanted.page, name)
        XCTAssertEqual(result.rows.map { $0.map(\.text) }, wanted.rows.map { $0.map(\.text) }, name)
        guard result.rows.map(\.count) == wanted.rows.map(\.count) else { return }
        for (piece, other) in zip(result.rows.joined(), wanted.rows.joined()) where !piece.matches(other) {
            XCTFail("\(name): \(piece) instead of \(other)")
        }
    }

    private func check(pages: URL, images: (String, Page) -> URL, expected url: URL) throws {
        let pages = try JSONDecoder().decode([String: Page].self, from: Data(contentsOf: pages))
        XCTAssertGreaterThan(pages.count, 3)
        var results: [String: Expected] = [:]
        for (name, page) in pages { results[name] = expected(arrange(page, image: try image(images(name, page)))) }
        if ProcessInfo.processInfo.environment["SCREENS_RECORD"] == "1" {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(results).write(to: url)
            return
        }
        let wanted = try JSONDecoder().decode([String: Expected].self, from: Data(contentsOf: url))
        XCTAssertEqual(Set(results.keys), Set(wanted.keys))
        for (name, result) in results { if let wanted = wanted[name] { compare(result, wanted, name) } }
    }

    func testEveryStoredPageKeepsItsArrangement() throws {
        let folder = Self.folder.appendingPathComponent("screens-v1")
        try check(pages: folder.appendingPathComponent("pages.json"), images: { Self.folder.appendingPathComponent($1.image ?? $0) },
                  expected: folder.appendingPathComponent("expected.json"))
    }

    /// Screenshots of other people's apps stay out of the public repository.
    func testThePrivatePagesKeepTheirArrangement() throws {
        let folder = ScreenTestAssets.privatePages
        try XCTSkipUnless(FileManager.default.fileExists(atPath: folder.path), "Only on the development Mac")
        try check(pages: folder.appendingPathComponent("pages.json"), images: { folder.appendingPathComponent($1.image ?? $0) },
                  expected: folder.appendingPathComponent("expected.json"))
    }

    /// Writes how a file of pages is arranged beside it, to look a rule over:
    /// `SCREENS_PRINT=file.json swift test --filter testPrint`.
    func testPrintTheArrangementOfAFile() throws {
        guard let path = ProcessInfo.processInfo.environment["SCREENS_PRINT"] else { throw XCTSkip("Only on request") }
        let pages = try JSONDecoder().decode([String: Page].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let kept = ScreenTestAssets.privatePages
        var lines: [String] = []
        for (name, page) in pages.sorted(by: { $0.key < $1.key }) {
            let image = (try? image(Self.folder.appendingPathComponent(page.image ?? name))) ?? (try? image(kept.appendingPathComponent(page.image ?? name)))
            let result = expected(arrange(page, image: image))
            lines.append("## \(name) \(result.page)")
            for row in result.rows { lines.append("    " + row.map { "\($0.text)<\($0.edge.prefix(1))\($0.line) \($0.marks.trimmingCharacters(in: .whitespaces))>" }.joined(separator: " | ")) }
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: path + ".txt", atomically: true, encoding: .utf8)
    }

    // MARK: Placing

    /// On every page and at every width: nothing overlaps or runs off the
    /// page, and texts on one line of the screen stay on one line.
    func testNothingOverlapsAtAnyWidth() throws {
        let pages = try JSONDecoder().decode([String: Page].self,
            from: Data(contentsOf: Self.folder.appendingPathComponent("screens-v1/pages.json")))
        for (name, page) in pages {
            let result = arrange(page, image: nil)
            let texts = result.rows.enumerated().flatMap { row, texts in texts.map { (row, $0) } }
            let flow = ScreenFlow(items: texts.map { .init(row: $0, edge: $1.edge, line: $1.line, far: $1.far, boxed: $1.boxed, above: $1.above, ruled: $1.ruled) },
                                  page: result.page)
            for width in [260.0, 320, 366, 430, 680] {
                for paired in [false, true] {
                    let em = 15.0, natural = texts.map { ScreenArrangement.units($0.1.text) * em * 1.08 + 1 }
                    let spacing = result.page.spacing(em: em, leading: 4, scale: 1, paired: paired)
                    let placement = flow.place(width: width, spacing: spacing, alignsBottoms: paired, natural: natural) { index, width in
                        ceil(natural[index] / width) * em * 1.4
                    }
                    for (index, frame) in placement.frames.enumerated() {
                        XCTAssertGreaterThanOrEqual(frame.x, -0.6, name); XCTAssertLessThanOrEqual(frame.x + frame.width, width + 0.6, name)
                        for (other, second) in placement.frames.enumerated() where other > index {
                            let across = min(frame.x + frame.width, second.x + second.width) - max(frame.x, second.x)
                            let down = min(frame.y + frame.height, second.y + second.height) - max(frame.y, second.y)
                            XCTAssertFalse(across > 0.6 && down > 0.6, "\(name) \(width): \(texts[index].1.text) / \(texts[other].1.text)")
                            // Two texts that share a line of the screen keep it.
                            if texts[index].1.edge == .left, texts[other].1.edge == .left, abs(texts[index].1.line - texts[other].1.line) < 0.0001,
                               !placement.loose.contains(texts[index].0), !placement.loose.contains(texts[other].0) {
                                let alone = { (row: Int) in result.rows[row].count == 1 }
                                if alone(texts[index].0) == alone(texts[other].0) { XCTAssertEqual(frame.x, second.x, accuracy: 0.6, name) }
                            }
                        }
                    }
                    XCTAssertEqual(placement.rules.count, flow.ruleCount, name)
                    // The page's own columns add up to its width.
                    for row in flow.pageRows(placement, width: width, em: em) where !row.columns.isEmpty {
                        XCTAssertLessThanOrEqual(row.columns.reduce(0, +), 100.2, name)
                        XCTAssertTrue(row.columns.allSatisfy { $0 >= -0.001 }, name)
                    }
                }
            }
        }
    }

    // MARK: Blocks

    func testBlocksCarryTheirPlaceAndTheirLines() throws {
        let pages = try JSONDecoder().decode([String: Page].self,
            from: Data(contentsOf: Self.folder.appendingPathComponent("screens-v1/pages.json")))
        let page = try XCTUnwrap(pages["小票"]), lines = lines(page)
        let (blocks, members) = ScreenArrangement.blocks(lines, aspect: Double(page.height) / Double(page.width), pixels: nil, clean: true)
        XCTAssertEqual(blocks.map(\.id), Array(1...blocks.count)); XCTAssertEqual(members.count, blocks.count)
        let total = try XCTUnwrap(blocks.first { $0.text == "合計" }), amount = try XCTUnwrap(blocks.first { $0.text == "¥4,400" })
        XCTAssertEqual(total.place?.row, amount.place?.row); XCTAssertEqual(amount.place?.edge, .right)
        XCTAssertNil(amount.sourceCellBoxes)
        for (block, members) in zip(blocks, members) {
            XCTAssertEqual(block.text, ScreenArrangement.joined(members.map { lines[$0].text }))
        }
        XCTAssertTrue(ScreenArrangement.plainText(blocks).contains("合計  ¥4,400\n"))

        // Saved and read again, and without a place as before 3.0.0 (54).
        let saved = try JSONDecoder().decode([ReadingBlock].self, from: JSONEncoder().encode(blocks))
        XCTAssertEqual(saved, blocks)
        let old = try JSONDecoder().decode(ReadingBlock.self, from: Data(#"{"id":1,"text":"茶","kind":"paragraph"}"#.utf8))
        XCTAssertNil(old.place)

        // A block that is gone leaves the others where they were.
        let layout = try XCTUnwrap(ScreenLayout.make(blocks.filter { $0.text != "消費税（10%）" && $0.id != 3 }))
        XCTAssertEqual(layout.page, .receipt)
        XCTAssertTrue(layout.pieces.indices.allSatisfy { (layout.pieces[$0].place.above ?? -1) < $0 })
    }

    /// A result saved by an earlier version, with names and prices in one block.
    func testOlderResultsUseTheSameRules() throws {
        func block(_ id: Int, _ text: String, _ original: String, x: Double, y: Double, width: Double, kind: ReadingBlock.Kind = .paragraph) -> ReadingBlock {
            ReadingBlock(id: id, text: text, kind: kind, original: original, sourceBox: .init(x: x, y: y, width: width, height: 0.02),
                         sourceLineHeight: 0.02, sourceLineCount: 1)
        }
        var coffee = block(2, "咖啡：¥480", "コーヒー：¥480", x: 0.05, y: 0.8, width: 0.9, kind: .field)
        coffee.sourceCellBoxes = [.init(x: 0.05, y: 0.8, width: 0.2, height: 0.02), .init(x: 0.83, y: 0.8, width: 0.12, height: 0.02)]
        var row = block(3, "茶\t2\t¥900", "お茶\t2\t¥900", x: 0.05, y: 0.74, width: 0.9, kind: .tableRow)
        row.sourceCellBoxes = [.init(x: 0.05, y: 0.74, width: 0.1, height: 0.02), .init(x: 0.5, y: 0.74, width: 0.03, height: 0.02),
                               .init(x: 0.83, y: 0.74, width: 0.12, height: 0.02)]
        let layout = try XCTUnwrap(ScreenLayout.make([block(1, "菜单", "メニュー", x: 0.05, y: 0.9, width: 0.2), coffee, row]))
        XCTAssertEqual(layout.pieces.map(\.text), ["菜单", "咖啡", "¥480", "茶", "2", "¥900"])
        XCTAssertEqual(layout.pieces.map(\.original), ["メニュー", "コーヒー", nil, "お茶", nil, nil])
        XCTAssertEqual(layout.pieces.map(\.place.row), [0, 1, 1, 2, 2, 2])
        XCTAssertEqual(layout.pieces.map(\.leads), [true, true, false, true, false, false])
        XCTAssertEqual(layout.pieces[2].place.edge, .right); XCTAssertEqual(layout.pieces[2].place.line, layout.pieces[5].place.line)
        XCTAssertNil(ScreenLayout.make([ReadingBlock(id: 1, text: "a"), ReadingBlock(id: 2, text: "b")]))
        var vertical = coffee; vertical.sourceVertical = true
        XCTAssertNil(ScreenLayout.make([vertical, row]))
    }

    func testABarWithoutOneOfItsNamesSaysWhereToLook() throws {
        func name(_ text: String, _ middle: Double) -> RecognizedLine {
            RecognizedLine(text: text, x: middle - 0.05, y: 0.04, width: 0.1, height: 0.015, confidence: 1)
        }
        let heading = RecognizedLine(text: "Seasonal Favorites", x: 0.05, y: 0.6, width: 0.5, height: 0.02, confidence: 1)
        let bar = [name("Pay", 0.31), name("Stores", 0.5), name("Order", 0.69), name("Gift", 0.88)]
        let cell = try XCTUnwrap(ScreenArrangement.missingCell(ScreenArrangement.blocks([heading] + bar, aspect: 2.17, pixels: nil, clean: true).blocks, aspect: 2.17))
        XCTAssertEqual(cell.box.x + cell.box.width / 2, 0.12, accuracy: 0.02)
        XCTAssertNil(ScreenArrangement.missingCell(ScreenArrangement.blocks([heading, name("Home", 0.12)] + bar, aspect: 2.17, pixels: nil, clean: true).blocks, aspect: 2.17))
    }

    // MARK: The popup

    func testTheBeginningKeepsWholeRowsAndTheReadersSize() throws {
        let long = String(repeating: "长", count: 500)
        let text = CardReadingLayout(TranslationResult(original: "a", translated: long, sourceLanguages: "", target: "中文", engine: nil, elapsed: 0))
        XCTAssertNil(text.screen); XCTAssertEqual(text.length, 500)
        XCTAssertEqual(text.prefix(letters: 100).rows.first?.blocks.first?.text, String(long.prefix(100)) + "…")
        // 22 letters to a line of 330 points: 500 letters are 23 lines of 20 points.
        XCTAssertEqual(text.letters(filling: 1_000, width: 330, em: 15, line: 20, paired: false), 500)
        XCTAssertEqual(Double(text.letters(filling: 200, width: 330, em: 15, line: 20, paired: false)), 217, accuracy: 25)

        let pages = try JSONDecoder().decode([String: Page].self,
            from: Data(contentsOf: Self.folder.appendingPathComponent("screens-v1/pages.json")))
        let page = try XCTUnwrap(pages["小票"])
        let blocks = ScreenArrangement.blocks(lines(page), aspect: Double(page.height) / Double(page.width), pixels: nil, clean: true).blocks
        let card = CardReadingLayout(TranslationResult(original: "a", translated: "b", sourceLanguages: "", target: "中文", engine: nil, elapsed: 0, blocks: blocks))
        let screen = try XCTUnwrap(card.screen)
        for letters in stride(from: 10, through: 260, by: 10) {
            let count = try XCTUnwrap(card.prefix(letters: letters).screen).pieces.count
            XCTAssertGreaterThan(count, 0)
            if count < screen.pieces.count { XCTAssertNotEqual(screen.pieces[count].place.row, screen.pieces[count - 1].place.row) }
        }
    }

    // MARK: Amounts

    func testNumbersWithAPointAreNotMisreadAmounts() {
        for text in ["12.26（土）", "Ver. 2.0", "4.8", "1.2km", "営業 10.30-18.00", "iOS 26.1"] {
            let line = RecognizedLine(text: text, x: 0.1, y: 0.5, width: 0.3, height: 0.02, confidence: 1)
            let price = RecognizedLine(text: "¥980", x: 0.7, y: 0.8, width: 0.1, height: 0.02, confidence: 1)
            XCTAssertFalse(OCRCurrencyReview.needsReview(line, in: [line, price]), text)
        }
        let dotted = RecognizedLine(text: "·1,280", x: 0.7, y: 0.5, width: 0.1, height: 0.02, confidence: 1)
        let price = RecognizedLine(text: "¥980", x: 0.7, y: 0.8, width: 0.1, height: 0.02, confidence: 1)
        XCTAssertTrue(OCRCurrencyReview.needsReview(dotted, in: [dotted, price]))
        XCTAssertFalse(OCRCurrencyReview.needsReview(dotted, in: [dotted]))
    }

    func testTheSignStandsRightBehindTheAmount() {
        func marked(_ text: String) -> String {
            var value = text; value.insert("⚠", at: OCRCurrencyReview.markPosition(in: text)); return value
        }
        XCTAssertEqual(marked("¥1,280"), "¥1,280⚠")
        XCTAssertEqual(marked("合计 1,280日元（含税）"), "合计 1,280日元⚠（含税）")
        XCTAssertEqual(marked("4,320日元 1,020日元"), "4,320日元 1,020日元⚠")
        XCTAssertEqual(marked("金额不清"), "金额不清⚠")
    }
}

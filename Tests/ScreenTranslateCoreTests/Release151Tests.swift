import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// Older results have boxes but no place: from 3.0.0 (54) the rules for new
/// screenshots are applied to their boxes, so an old record reads the same way.
final class Release151Tests: XCTestCase {
    private func block(_ id: Int, _ text: String, x: Double, y: Double, width: Double, height: Double = 0.02,
                       lines: Int = 1, kind: ReadingBlock.Kind = .paragraph) -> ReadingBlock {
        ReadingBlock(id: id, text: text, kind: kind, sourceBox: .init(x: x, y: y, width: width, height: height),
                     sourceLineHeight: height / Double(lines), sourceLineCount: lines)
    }

    private func line(_ text: String, x: Double, y: Double, width: Double, height: Double = 0.018) -> RecognizedLine {
        RecognizedLine(text: text, x: x, y: y, width: width, height: height, confidence: 1)
    }

    private func rows(_ layout: ScreenLayout) -> [[ScreenLayout.Piece]] {
        Dictionary(grouping: layout.pieces, by: \.place.row).sorted { $0.key < $1.key }.map(\.value)
    }

    // MARK: Older results

    func testPiecesSideBySideShareOneLineRightUnderThePost() throws {
        let blocks = [
            block(1, "今日は久しぶりに鎌倉まで足を延ばしました。紅葉はまだ少し早かったけど。", x: 0.15, y: 0.76, width: 0.8, height: 0.069, lines: 3),
            block(2, "12", x: 0.15, y: 0.728, width: 0.046, height: 0.015),
            block(3, "48", x: 0.354, y: 0.728, width: 0.05, height: 0.015),
            block(4, "1,203", x: 0.563, y: 0.726, width: 0.087, height: 0.017),
            block(5, "3.1万", x: 0.813, y: 0.726, width: 0.079, height: 0.017)
        ]
        let layout = try XCTUnwrap(ScreenLayout.make(blocks))
        XCTAssertEqual(rows(layout).map { $0.map(\.block.id) }, [[1], [2, 3, 4, 5]])
        XCTAssertFalse(layout.pieces.dropFirst().contains { $0.place.far }, "The counts sit right under the post")
    }

    func testTheSidesOfAChatAreKept() throws {
        let blocks = [
            block(1, "山田 由美", x: 0.408, y: 0.90, width: 0.183, height: 0.021),
            block(2, "お疲れさまです！明日の打ち合わせ、10時からで大丈夫ですか？", x: 0.183, y: 0.753, width: 0.558, height: 0.073, lines: 3),
            block(3, "ありがとうございます。会議室は3階の第2会議室を予約しました。", x: 0.183, y: 0.544, width: 0.567, height: 0.077, lines: 3),
            block(4, "了解です！", x: 0.616, y: 0.484, width: 0.184, height: 0.022),
            block(5, "已读", x: 0.779, y: 0.448, width: 0.062, height: 0.015)
        ]
        let layout = try XCTUnwrap(ScreenLayout.make(blocks))
        XCTAssertEqual(rows(layout).map { $0.map(\.block.id) }, [[1], [2], [3], [4], [5]])
        XCTAssertEqual(layout.pieces.map(\.place.edge), [.center, .left, .left, .right, .right])
    }

    func testColumnsStandOnTheSameLines() throws {
        let blocks = [
            block(1, "性能別に選ぶ", x: 0.03, y: 0.70, width: 0.3),
            block(2, "スタンダード\n（中性能）", x: 0.12, y: 0.62, width: 0.2, height: 0.04, lines: 2),
            block(3, "モバイルハイエンド\n（高性能）", x: 0.62, y: 0.62, width: 0.25, height: 0.04, lines: 2),
            block(4, "据え置きハイエンド\n（高性能）", x: 0.12, y: 0.56, width: 0.25, height: 0.04, lines: 2),
            block(5, "超ハイエンド\n（超高性能）", x: 0.64, y: 0.56, width: 0.2, height: 0.04, lines: 2),
            block(6, "用途別に選ぶ", x: 0.03, y: 0.48, width: 0.3)
        ]
        let layout = try XCTUnwrap(ScreenLayout.make(blocks))
        XCTAssertEqual(rows(layout).map { $0.map(\.block.id) }, [[1], [2, 3], [4, 5], [6]], "Cells row by row")
        XCTAssertEqual(layout.pieces[1].place.line, layout.pieces[3].place.line)
        XCTAssertGreaterThan(layout.pieces[2].place.line, 0.5)
    }

    func testThePopupUsesTheSamePiecesWithAndWithoutSourceText() throws {
        var blocks = [
            block(1, "菜单", x: 0.1, y: 0.9, width: 0.2),
            block(2, "咖啡", x: 0.1, y: 0.83, width: 0.2),
            block(3, "茶", x: 0.6, y: 0.83, width: 0.2),
            block(4, "果汁", x: 0.1, y: 0.78, width: 0.2),
            block(5, "汽水", x: 0.6, y: 0.78, width: 0.2),
            block(6, "品名\t数量\t金额", x: 0.1, y: 0.64, width: 0.8, kind: .tableHeader),
            block(7, "茶\t\t100", x: 0.1, y: 0.60, width: 0.8, kind: .tableRow),
            block(8, "12", x: 0.1, y: 0.57, width: 0.1),
            block(9, "48", x: 0.4, y: 0.57, width: 0.1),
            block(10, ">", x: 0.9, y: 0.57, width: 0.04)
        ]
        let sources = ["Menu", "Coffee", "Tea", "Juice", "Soda", "Item\tQty\tPrice", "Tea\t\t100", "12", "48", ">"]
        for index in blocks.indices { blocks[index].original = sources[index] }
        let result = TranslationResult(original: sources.joined(separator: "\n"), translated: blocks.map(\.text).joined(separator: "\n\n"),
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0, blocks: blocks)
        let card = CardReadingLayout(result)
        let screen = try XCTUnwrap(card.screen)
        XCTAssertEqual(screen, try XCTUnwrap(ScreenLayout.make(blocks)))
        XCTAssertTrue(card.canCompare); XCTAssertTrue(card.rows.isEmpty)
        XCTAssertEqual(rows(screen).map { $0.map(\.text) }, [["菜单"], ["咖啡", "茶"], ["果汁", "汽水"], ["品名\t数量\t金额"], ["茶\t\t100"], ["12", "48"]])
        XCTAssertEqual(screen.pieces[1].original, "Coffee"); XCTAssertNil(screen.pieces.last?.original)
    }

    func testLoneSymbolsAreDropped() throws {
        let blocks = [
            block(1, "•", x: 0.02, y: 0.90, width: 0.03),
            block(2, "为你推荐", x: 0.10, y: 0.90, width: 0.2),
            block(3, "東京", x: 0.10, y: 0.80, width: 0.1),
            block(4, "大阪", x: 0.35, y: 0.80, width: 0.1),
            block(5, "=", x: 0.90, y: 0.70, width: 0.04)
        ]
        XCTAssertEqual(rows(try XCTUnwrap(ScreenLayout.make(blocks))).map { $0.map(\.block.id) }, [[2], [3, 4]])
    }

    // MARK: Reading order: bands and cells

    func testATwoLineGridCellIsReadWholeBeforeTheCellBesideIt() {
        let lines = [
            line("Copilot+PC対応", x: 0.05, y: 0.60, width: 0.30),
            line("ノートパソコン", x: 0.08, y: 0.578, width: 0.25),
            line("2in1ノートパソコン", x: 0.55, y: 0.589, width: 0.35),
            line("大画面ノートパソコン", x: 0.06, y: 0.53, width: 0.32),
            line("軽量・モバイル", x: 0.58, y: 0.541, width: 0.25),
            line("ノートパソコン", x: 0.58, y: 0.519, width: 0.25)
        ]
        let texts = OCRLayout.readingBlocks(lines).map(\.text)
        XCTAssertEqual(texts.count, 4, "\(texts)")
        XCTAssertTrue(texts[0].hasPrefix("Copilot+PC対応") && texts[0].hasSuffix("ノートパソコン"), "\(texts)")
        XCTAssertEqual(texts[1], "2in1ノートパソコン")
        XCTAssertEqual(texts[2], "大画面ノートパソコン")
        XCTAssertTrue(texts[3].hasPrefix("軽量・モバイル") && texts[3].hasSuffix("ノートパソコン"), "\(texts)")
    }

    func testASentenceWrappedBesideAnIconIsNotInterrupted() {
        let lines = [
            line("W", x: 0.03, y: 0.80, width: 0.06, height: 0.03),
            line("ウィキペディアにはアプリがあるのに、もっとス", x: 0.2, y: 0.82, width: 0.75, height: 0.016),
            line("ムーズに閲覧したいと思いませんか？", x: 0.2, y: 0.80, width: 0.58, height: 0.016),
            line("インストール", x: 0.3, y: 0.74, width: 0.3, height: 0.016)
        ]
        let texts = OCRLayout.readingBlocks(lines).map(\.text)
        XCTAssertTrue(texts.contains { $0.contains("もっとス") && $0.contains("ムーズに閲覧") }, "\(texts)")
        XCTAssertEqual(texts.last, "インストール")
    }

    func testSideBySideCellsOfOneLineStillReadAsARow() {
        let lines = [
            line("12", x: 0.15, y: 0.728, width: 0.046, height: 0.015),
            line("48", x: 0.354, y: 0.728, width: 0.05, height: 0.015),
            line("1,203", x: 0.563, y: 0.726, width: 0.087, height: 0.017)
        ]
        XCTAssertEqual(OCRLayout.bands(lines).count, 1)
        XCTAssertEqual(OCRLayout.cellRows(lines).count, 1, "A single row is not split into cells")
    }
}

import XCTest
import ImageIO
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// Round 3 Batch 1.3: verifies all 16 new page formats (48+ fixtures covering
/// standard, alternate language/dark, and negative/fallback cases plus partitioned
/// mixed pages), universal formatting rules (a1–a6), code verbatim protection,
/// backward-compatible `ScreenPlace.Page` decoding, and overlap-free flow across
/// widths 320–440 at two font sizes.
final class ScreenPagesV2Tests: XCTestCase {
    private struct Line: Codable { var text: String; var x, y, width, height: Double; var confidence: Float; var slope: Double; var box: [Double]? }
    private struct Page: Codable { var width, height: Int; var lines: [Line] }
    private struct Piece: Codable, Equatable {
        var text: String, edge: String, line: Double, marks: String
        func matches(_ other: Piece) -> Bool {
            text == other.text && edge == other.edge && marks == other.marks && abs(line - other.line) < 0.02
        }
    }
    private struct Expected: Codable { var page: String; var regions: [String]; var rows: [[Piece]] }

    private static let fixturesDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/screens-v2")

    private func lines(_ page: Page) -> [RecognizedLine] {
        page.lines.map { l in
            var value = RecognizedLine(text: l.text, x: l.x, y: l.y, width: l.width, height: l.height, confidence: l.confidence)
            value.slope = l.slope
            value.textBox = l.box.map { OCRTextBox(x: $0[0], y: l.y, width: $0[1], height: l.height) }
            return value
        }
    }

    private func arrange(_ page: Page, pixels: ScreenPixels? = nil) -> ScreenArrangement.Result {
        ScreenArrangement.read(lines(page), aspect: Double(page.height) / Double(page.width), pixels: pixels)
    }

    private func summarize(_ result: ScreenArrangement.Result) -> Expected {
        let regions = Set(result.rows.joined().compactMap { $0.region?.rawValue }).sorted()
        return Expected(
            page: result.page.rawValue,
            regions: regions,
            rows: result.rows.map { row in
                row.map { t in
                    var m: [String] = []
                    if t.far { m.append("far") }
                    if t.quiet { m.append("quiet") }
                    if t.ruled { m.append("ruled") }
                    if t.bold { m.append("bold") }
                    if t.heading { m.append("heading") }
                    if t.pill { m.append("pill") }
                    if t.price { m.append("price") }
                    if t.section { m.append("section") }
                    if t.stanza { m.append("stanza") }
                    if t.monospaced { m.append("mono") }
                    if t.accent { m.append("accent") }
                    if let tl = t.timeline { m.append("tl:\(tl)") }
                    if t.codeVerbatim { m.append("code") }
                    return Piece(text: t.text, edge: t.edge.rawValue, line: (t.line * 1000).rounded() / 1000, marks: m.joined(separator: " "))
                }
            }
        )
    }

    private func loadPages() throws -> [String: Page] {
        let url = Self.fixturesDir.appendingPathComponent("pages.json")
        return try JSONDecoder().decode([String: Page].self, from: Data(contentsOf: url))
    }

    // MARK: - 1. Backward Compatibility (unknown Page -> .plain, optional new fields)

    func testUnknownPageValueDecodesAsPlainAndLegacyScreenPlaceStillLoads() throws {
        let unknownJSON = Data(#""future_unreleased_layout_kind""#.utf8)
        let decoded = try JSONDecoder().decode(ScreenPlace.Page.self, from: unknownJSON)
        XCTAssertEqual(decoded, .plain)

        // Legacy ScreenPlace JSON without any Round 3 optional keys must decode cleanly.
        let legacyPlace = Data(#"{"row":0,"edge":"left","line":0,"far":false,"boxed":false,"order":0,"quiet":false,"ruled":false,"page":"unknown_future"}"#.utf8)
        let place = try JSONDecoder().decode(ScreenPlace.self, from: legacyPlace)
        XCTAssertEqual(place.page, .plain)
        XCTAssertNil(place.bold)
        XCTAssertNil(place.heading)
        XCTAssertNil(place.pill)
        XCTAssertNil(place.price)
        XCTAssertNil(place.section)
        XCTAssertNil(place.stanza)
        XCTAssertNil(place.monospaced)
        XCTAssertNil(place.accent)
        XCTAssertNil(place.timeline)
        XCTAssertNil(place.codeVerbatim)
        XCTAssertNil(place.region)
    }

    // MARK: - 2. All 48+ V2 Fixtures: Page Kinds, Rows, Alignment & Regions

    func testAllV2PagesMatchExpectedTypesRowsAndAlignment() throws {
        let pages = try loadPages()
        XCTAssertGreaterThanOrEqual(pages.count, 48, "Must have at least 48 screens-v2 fixtures (16 types x 3)")

        // Ensure all 16 new types are represented with >= 2 positive samples and >= 1 negative fallback.
        let newTypes: [ScreenPlace.Page] = [
            .steps, .checklist, .tracking, .ticket, .route, .products, .reviews, .dialog,
            .mail, .form, .quiz, .stats, .calendar, .code, .lyrics, .poster
        ]
        var results: [String: Expected] = [:]
        for (name, page) in pages {
            results[name] = summarize(arrange(page, pixels: nil))
        }

        let expectedURL = Self.fixturesDir.appendingPathComponent("expected.json")
        if ProcessInfo.processInfo.environment["SCREENS_V2_RECORD"] == "1" {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try enc.encode(results).write(to: expectedURL)
            return
        }

        let wanted = try JSONDecoder().decode([String: Expected].self, from: Data(contentsOf: expectedURL))
        XCTAssertEqual(Set(results.keys), Set(wanted.keys))

        for type in newTypes {
            let prefix = type.rawValue + "_"
            let group = results.filter { $0.key.hasPrefix(prefix) }
            XCTAssertGreaterThanOrEqual(group.count, 3, "Need at least 3 samples for \(type.rawValue)")
            let positives = group.filter { $0.value.page == type.rawValue }
            let fallbacks = group.filter { $0.key.contains("_neg_") && $0.value.page == ScreenPlace.Page.plain.rawValue }
            XCTAssertGreaterThanOrEqual(positives.count, 2, "Need >= 2 positive samples recognised as \(type.rawValue)")
            XCTAssertGreaterThanOrEqual(fallbacks.count, 1, "Need >= 1 negative sample falling back to plain for \(type.rawValue)")
        }

        for (name, got) in results.sorted(by: { $0.key < $1.key }) {
            let exp = try XCTUnwrap(wanted[name], name)
            XCTAssertEqual(got.page, exp.page, "Page kind mismatch for \(name)")
            XCTAssertEqual(got.regions, exp.regions, "Partition regions mismatch for \(name)")
            XCTAssertEqual(got.rows.map { $0.map(\.text) }, exp.rows.map { $0.map(\.text) }, "Row texts mismatch for \(name)")
            guard got.rows.map(\.count) == exp.rows.map(\.count) else { continue }
            for (g, w) in zip(got.rows.joined(), exp.rows.joined()) {
                XCTAssertTrue(g.matches(w), "\(name): got \(g) expected \(w)")
            }
        }
    }

    // MARK: - 3. Overlap & Bounds Check across Widths 320–440 and Two Font Sizes

    func testNoOverlapAcrossWidths320To440AndTwoFontSizes() throws {
        let pages = try loadPages()
        for (name, page) in pages.sorted(by: { $0.key < $1.key }) {
            let result = arrange(page, pixels: nil)
            let texts = result.rows.enumerated().flatMap { row, items in items.map { (row, $0) } }
            let pieces = texts.enumerated().map { idx, item -> ScreenLayout.Piece in
                let (row, t) = item
                let place = ScreenPlace(
                    row: row, edge: t.edge, line: t.line, far: t.far, boxed: t.boxed, order: idx,
                    above: t.above, quiet: t.quiet, ruled: t.ruled, page: result.page,
                    bold: t.bold ? true : nil, heading: t.heading ? true : nil,
                    pill: t.pill ? true : nil, price: t.price ? true : nil,
                    section: t.section ? true : nil, stanza: t.stanza ? true : nil,
                    monospaced: t.monospaced ? true : nil, accent: t.accent ? true : nil,
                    timeline: t.timeline, codeVerbatim: t.codeVerbatim ? true : nil, region: t.region
                )
                return ScreenLayout.Piece(block: ReadingBlock(id: idx + 1, text: t.text, place: place), text: t.text, original: nil, place: place)
            }
            let layout = ScreenLayout(pieces: pieces)
            for width in [320.0, 366.0, 390.0, 430.0, 440.0] {
                for em in [15.0, 22.0] {
                    for paired in [false, true] {
                        let flow = layout.flow(paired: paired)
                        let natural = texts.map { _, t -> Double in
                            let base = ScreenArrangement.units(t.text) * em * 1.08 + 1
                            let extra = (t.pill ? 28.0 : 0) + (t.timeline != nil ? 16.0 : 0) + (paired ? 8.0 : 0)
                            return base + extra
                        }
                        let spacing = result.page.spacing(em: em, leading: 4, scale: 1, paired: paired)
                        let placement = flow.place(width: width, spacing: spacing, alignsBottoms: false, natural: natural) { idx, w in
                            let t = texts[idx].1
                            let h = ceil(natural[idx] / max(1, w)) * em * 1.45 + (paired ? em * 1.15 + 2 : 0)
                            return t.pill ? max(34, h + 12) : h
                        }
                        for (i, a) in placement.frames.enumerated() {
                            XCTAssertGreaterThanOrEqual(a.x, -0.6, "\(name) w=\(width) em=\(em)")
                            XCTAssertLessThanOrEqual(a.x + a.width, width + 0.6, "\(name) w=\(width) em=\(em)")
                            // Unbroken ASCII words must fit inside their assigned frame width (unless wider than page).
                            let minReq = min(natural[i], min(width, flow.items[i].minWordUnits * em + flow.items[i].extraWidth))
                            if minReq > 0 {
                                XCTAssertGreaterThanOrEqual(a.width + 0.6, minReq, "\(name) word broken in \(texts[i].1.text) at w=\(width)")
                            }
                            for j in (i + 1)..<placement.frames.count {
                                let b = placement.frames[j]
                                let across = min(a.x + a.width, b.x + b.width) - max(a.x, b.x)
                                let down = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
                                XCTAssertFalse(across > 0.6 && down > 0.6,
                                               "Overlap in \(name) w=\(width) em=\(em) paired=\(paired): \(texts[i].1.text) vs \(texts[j].1.text)")
                            }
                        }
                        XCTAssertEqual(placement.rules.count, flow.ruleCount, name)
                        for row in flow.pageRows(placement, width: width, em: em) where !row.columns.isEmpty {
                            XCTAssertLessThanOrEqual(row.columns.reduce(0, +), 100.2, name)
                            XCTAssertTrue(row.columns.allSatisfy { $0 >= -0.001 }, name)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4. Universal Rules (a4 list indent, a5 3-tier spacing, a6 paired) & Code Verbatim

    // Use the same OCR boxes as the parcel sample. Force a gap too wide for
    // the generic paragraph joiner, but still less than one status line.
    private func parcelLines() throws -> (lines: [RecognizedLine], aspect: Double) {
        let page = try XCTUnwrap(loadPages()["tracking_01_std_zh"])
        let aspect = Double(page.height) / Double(page.width)
        var input = lines(page)
        for i in [5, 8] {
            let parent = input[i - 1]
            input[i].height = parent.height * 0.96
            input[i].y = parent.y - parent.height * 0.78 - input[i].height
        }
        return (input, aspect)
    }

    func testTrackingBoldWrapIsOneTranslationBlockWithBothSourceLines() throws {
        let (input, aspect) = try parcelLines()
        let output = ScreenArrangement.blocks(input, aspect: aspect, pixels: nil, clean: true)
        let i = try XCTUnwrap(output.blocks.firstIndex { $0.place?.timeline == "current" })
        XCTAssertEqual(output.blocks[i].text, "快件已到达朝阳望京营业部，快递员正在派送中")
        XCTAssertEqual(output.blocks[i].place?.bold, true)
        XCTAssertEqual(output.blocks[i].place?.quiet, false)
        XCTAssertEqual(output.blocks[i].sourceLineCount, 2)
        XCTAssertEqual(output.lines[i], [4, 5])
        XCTAssertFalse(output.blocks.contains { $0.text == "员正在派送中" })
    }

    func testTrackingDotEnlargesOCRBoxButNotThePrintedCharacters() throws {
        let page = try XCTUnwrap(loadPages()["tracking_01_std_zh"])
        let aspect = Double(page.height) / Double(page.width)
        var input = lines(page)
        // The same sample read afresh by Vision has 79px and 57px boxes.
        // Use the measured ratio without storing another screenshot.
        input[4].height = 79 / Double(page.height)
        input[5].height = 57 / Double(page.height)
        let width = ScreenPixels.width, height = Int(aspect * Double(width))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0, alpha: 1)
        for (i, glyphHeight) in [(4, 22), (5, 21)] {
            let line = input[i]
            let mid = Int((line.y + line.height / 2) * Double(height))
            let left = Int((line.textBox?.x ?? line.x) * Double(width))
            let right = Int((line.x + line.width) * Double(width))
            for x in stride(from: left + 4, to: right - 5, by: 12) {
                context.fill(CGRect(x: x, y: mid - glyphHeight / 2, width: 5, height: glyphHeight))
            }
        }
        let pixels = try XCTUnwrap(ScreenPixels(try XCTUnwrap(context.makeImage())))
        let output = ScreenArrangement.blocks(input, aspect: aspect, pixels: pixels, clean: true)
        let i = try XCTUnwrap(output.blocks.firstIndex { $0.place?.timeline == "current" })
        XCTAssertEqual(output.blocks[i].text, "快件已到达朝阳望京营业部，快递员正在派送中")
        XCTAssertEqual(output.lines[i], [4, 5])
    }

    func testTrackingOrdinaryWrapKeepsOneTimelineNode() throws {
        let (input, aspect) = try parcelLines()
        let output = ScreenArrangement.blocks(input, aspect: aspect, pixels: nil, clean: true)
        let i = try XCTUnwrap(output.blocks.firstIndex { $0.text.hasPrefix("离开北京") })
        XCTAssertEqual(output.blocks[i].text, "离开北京顺义分拨中心，发往望京营业部")
        XCTAssertEqual(output.blocks[i].place?.timeline, "past")
        XCTAssertNotEqual(output.blocks[i].place?.bold, true)
        XCTAssertEqual(output.lines[i], [7, 8])
    }

    private func checkStatus(_ parts: [(String, Double, Double)], expected: String, stacked: Bool,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        func box(_ text: String, _ x: Double, _ y: Double, _ width: Double, _ h: Double = 0.018) -> RecognizedLine {
            RecognizedLine(text: text, x: x, y: y, width: width, height: h, confidence: 1)
        }
        let x = stacked ? 0.27 : 0.36
        var input = [box("Shipment", 0.05, 0.92, 0.32, 0.024)]
        var indices: [Int] = []
        for i in 0..<3 {
            let y = 0.80 - 0.16 * Double(i)
            let date = "12/\(26 - i)"
            input.append(box(stacked ? date : date + " 10:30", 0.05, y, stacked ? 0.12 : 0.23))
            if stacked { input.append(box("10:30", 0.05, y - 0.027, 0.11)) }
            if i == 0 {
                for (j, part) in parts.enumerated() {
                    indices.append(input.count)
                    input.append(box(part.0, part.0.hasPrefix("・") ? x - 0.05 : x, y - 0.027 * Double(j), part.1, part.2))
                }
            } else {
                input.append(box(i == 1 ? "Departed" : "Dispatched", x, y, 0.22))
            }
        }
        let output = ScreenArrangement.blocks(input, aspect: 2.16, pixels: nil, clean: true)
        let i = try XCTUnwrap(output.blocks.firstIndex { $0.place?.timeline == "current" }, file: file, line: line)
        XCTAssertEqual(output.blocks.filter { $0.place?.timeline != nil }.count, 3, file: file, line: line)
        XCTAssertEqual(output.blocks[i].text, expected, file: file, line: line)
        XCTAssertEqual(output.blocks[i].place?.bold, true, file: file, line: line)
        XCTAssertEqual(output.blocks[i].sourceLineCount, parts.count, file: file, line: line)
        XCTAssertEqual(output.lines[i], indices, file: file, line: line)
        if stacked {
            XCTAssertEqual(output.blocks.filter { $0.text == "10:30" && $0.place?.monospaced == true }.count, 3, file: file, line: line)
        }
    }

    func testTrackingWordWrapKeepsTheEntireStatus() throws {
        try checkStatus([("Awaiting internationally", 0.432, 0.021), ("coordinated customs", 0.379, 0.015),
                         ("documentation", 0.279, 0.017)],
                        expected: "Awaiting internationally coordinated customs documentation", stacked: false)
        try checkStatus([("Out for delivery with your", 0.486, 0.019), ("courier, please keep your phone", 0.571, 0.017),
                         ("nearby until the parcel arrives", 0.542, 0.019), ("today", 0.104, 0.015)],
                        expected: "Out for delivery with your courier, please keep your phone nearby until the parcel arrives today", stacked: false)
    }

    func testTrackingStackedClockAndMultipleContinuationLines() throws {
        try checkStatus([("快件已到达朝阳望京营业部，快递员张师", 0.681, 0.027),
                         ("傅正在派送中，请保持电话畅通，如有问", 0.671, 0.023), ("题请联系网点", 0.234, 0.024)],
                        expected: "快件已到达朝阳望京营业部，快递员张师傅正在派送中，请保持电话畅通，如有问题请联系网点", stacked: true)
        try checkStatus([("Departed the Shunyi sorting centre and", 0.684, 0.018),
                         ("is on the way to Wangjing station,", 0.575, 0.021), ("Chaoyang district", 0.305, 0.017)],
                        expected: "Departed the Shunyi sorting centre and is on the way to Wangjing station, Chaoyang district", stacked: true)
    }

    func testTrackingGapStartsBelowBothTheClockAndTheWrappedStatus() throws {
        func box(_ text: String, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> RecognizedLine {
            RecognizedLine(text: text, x: x, y: y, width: width, height: height, confidence: 1)
        }
        // The clock ends one line before the status. There is no extra blank
        // band before the second event and no heading between the events.
        let input = [
            box("包裹物流进度", 0.05, 0.902, 0.338, 0.031),
            box("运单号 SF1234567890", 0.046, 0.863, 0.342, 0.018),
            box("12/26", 0.050, 0.823, 0.096, 0.016), box("09:15", 0.05, 0.804, 0.083, 0.014),
            box("• 快件已到达朝阳望京营业部，快递员张师", 0.213, 0.815, 0.738, 0.027),
            box("傅正在派送中，请保持电话畅通，如有问", 0.271, 0.790, 0.671, 0.023),
            box("题请联系网点", 0.271, 0.767, 0.234, 0.024),
            box("12/25", 0.046, 0.723, 0.096, 0.016), box("22:40", 0.05, 0.706, 0.083, 0.012),
            box("• 离开北京顺义分拨中心，发往朝阳望京营", 0.212, 0.714, 0.734, 0.029),
            box("业部", 0.271, 0.694, 0.083, 0.021),
            box("12/25", 0.05, 0.648, 0.092, 0.016), box("08:12", 0.05, 0.629, 0.083, 0.014),
            box("• 离开上海虹桥集散中心", 0.217, 0.644, 0.433, 0.025),
            box("12/24", 0.046, 0.583, 0.096, 0.018), box("19:05", 0.05, 0.565, 0.084, 0.012),
            box("• 商家已发货", 0.217, 0.581, 0.246, 0.024)
        ]
        let blocks = ScreenArrangement.blocks(input, aspect: 2.16, pixels: nil, clean: true).blocks
        let statuses = blocks.filter { $0.place?.timeline != nil }
        XCTAssertEqual(statuses.map(\.sourceLineCount), [3, 2, 1, 1])
        XCTAssertFalse(statuses.contains { $0.place?.section == true })
        XCTAssertFalse(statuses.contains { $0.place?.heading != true && $0.kind == .heading })
    }

    func testTrackingJapaneseDotIsNotPartOfTheStatus() throws {
        try checkStatus([("・ 東京物流センターを出発し、最寄", 0.617, 0.025), ("りの営業所へ向かっています", 0.483, 0.021)],
                        expected: "東京物流センターを出発し、最寄りの営業所へ向かっています", stacked: false)
        try checkStatus([("・配達中です。ご在宅でお待ちくださいま", 0.726, 0.030), ("すようお願いいたします", 0.412, 0.019)],
                        expected: "配達中です。ご在宅でお待ちくださいますようお願いいたします", stacked: true)
    }

    func testTrackingAdditionalBodyLineSharesInsetWithoutTurningGrey() throws {
        let input = [
            ("2026-12-26", 0.05, 0.85, 0.22), ("● 优化启动速度", 0.31, 0.85, 0.28),
            ("新增深色模式", 0.36, 0.82, 0.23),
            ("2026-12-20", 0.05, 0.74, 0.22), ("○ 支持离线词典", 0.31, 0.74, 0.28),
            ("2026-12-12", 0.05, 0.63, 0.22), ("· 首个版本", 0.31, 0.63, 0.2)
        ].map { RecognizedLine(text: $0.0, x: $0.1, y: $0.2, width: $0.3, height: 0.019, confidence: 1) }
        let output = ScreenArrangement.blocks(input, aspect: 2.16, pixels: nil, clean: true)
        let layout = try XCTUnwrap(ScreenLayout.make(output.blocks))
        XCTAssertEqual(layout.pieces.filter { $0.timeline != nil }.map(\.text), ["优化启动速度", "支持离线词典", "首个版本"])
        let body = try XCTUnwrap(layout.pieces.first { $0.text == "新增深色模式" })
        let parent = try XCTUnwrap(layout.pieces.first { $0.timeline == "current" })
        XCTAssertEqual(body.place.line, parent.place.line)
        XCTAssertFalse(body.rendersQuiet(paired: false))
        XCTAssertEqual(body.extraFlowWidth(paired: false), 16)
    }

    func testTrackingSmallOrFaintNoteStaysGreyWithTheStatusInset() throws {
        let (source, aspect) = try parcelLines()
        var input = source
        input[5].text = "签收人：本人"
        input[5].height = input[4].height * 0.7
        input[5].width = 0.14
        input[5].y = input[4].y - input[5].height * 1.2
        let output = ScreenArrangement.blocks(input, aspect: aspect, pixels: nil, clean: true)
        let layout = try XCTUnwrap(ScreenLayout.make(output.blocks))
        let note = try XCTUnwrap(layout.pieces.first { $0.text == "签收人：本人" })
        let status = try XCTUnwrap(layout.pieces.first { $0.timeline == "current" })
        XCTAssertTrue(note.rendersQuiet(paired: false))
        XCTAssertNil(note.timeline)
        XCTAssertTrue(note.isTimelineNote)
        XCTAssertEqual(note.place.line, status.place.line)
        XCTAssertEqual(note.extraFlowWidth(paired: false), status.extraFlowWidth(paired: false))
        XCTAssertEqual(note.extraFlowWidth(paired: false), 16)

        var texts = ScreenArrangement.texts(input, aspect: aspect)
        let i = try XCTUnwrap(texts.firstIndex { $0.text == "签收人：本人" })
        texts[i].size = input[4].height * aspect
        texts[i].quiet = true
        let faint = ScreenArrangement.arrange(texts, aspect: aspect, pixels: nil)
        XCTAssertEqual(faint.page, .tracking)
        XCTAssertTrue(faint.rows.joined().contains { $0.text == "签收人：本人" && $0.quiet })
    }

    // The second status was recognized as a tall heading with its own left edge.
    // Keep the unequal text lengths: only that column gets squeezed in translation.
    static func stackedTrackingBlocks(latestAtEnd: Bool = false) -> [ReadingBlock] {
        let translated = ["正在派送中。请在家中等待", "已从东京物流中心出发，正前往最近的营业所", "已从大阪分店出发", "已揽收"]
        let original = ["配達中です。ご在宅でお待ちくださいますようお願いいたします",
                        "東京物流センターを出発し、最寄りの営業所へ向かっています", "大阪支店を出発しました", "集荷しました"]
        let dates = ["12/26", "12/25", "12/25", "12/24"], clocks = ["09:15", "22:40", "08:12", "19:05"]
        let lines = [0.24, 0.26117, 0.24190, 0.24]
        var blocks: [ReadingBlock] = []
        for event in translated.indices {
            let i = latestAtEnd ? translated.count - 1 - event : event
            let row = 2 * event, date = blocks.count
            let last = event == translated.count - 1
            let marker = i == 0 ? (last ? "current-last" : "current") : (last ? "last" : "past")
            blocks.append(ReadingBlock(id: date + 1, text: dates[i], place: .init(
                row: row, edge: .left, line: 0, far: event > 0, boxed: false, order: date,
                above: event > 0 ? date - 1 : nil, quiet: true, page: .tracking, monospaced: true)))
            blocks.append(ReadingBlock(id: date + 2, text: translated[i], original: original[i], place: .init(
                row: row, edge: .left, line: lines[i], far: event > 0, boxed: false, order: date + 1,
                above: event > 0 ? date - 2 : nil, page: .tracking, bold: i < 2, heading: i < 2, timeline: marker)))
            blocks.append(ReadingBlock(id: date + 3, text: clocks[i], place: .init(
                row: row + 1, edge: .left, line: 0, far: false, boxed: false, order: date + 2,
                above: date, quiet: true, page: .tracking, monospaced: true)))
        }
        return blocks
    }

    func testStackedTimelineSharesOneGuideAndOnlyEmphasizesTheLatestStatus() throws {
        for latestAtEnd in [false, true] {
            let blocks = Self.stackedTrackingBlocks(latestAtEnd: latestAtEnd)
            let layout = try XCTUnwrap(ScreenLayout.make(blocks))
            XCTAssertEqual(layout.pieces.map(\.block), blocks)
            let nodes = layout.pieces.indices.filter { layout.pieces[$0].timeline != nil }
            XCTAssertEqual(nodes.count, 4)
            let latest = latestAtEnd ? nodes.last : nodes.first
            for i in nodes {
                XCTAssertEqual(layout.pieces[i].isBold, i == latest)
                if i != latest { XCTAssertFalse(layout.pieces[i].isHeading) }
            }
            for paired in [false, true] {
                let flow = layout.flow(paired: paired)
                let spacing = layout.page.spacing(em: 17, leading: 4, scale: 1, paired: paired)
                let natural = layout.pieces.map { piece -> Double in
                    guard piece.timeline != nil else { return 55 }
                    let source = piece.showsOriginal(paired: paired) ? Double(piece.original?.count ?? 0) * 14 : 0
                    return max(Double(piece.text.count) * 17, source) + piece.extraFlowWidth(paired: paired)
                }
                for width in [320.0, 354, 366, 398, 430] {
                    let placement = flow.place(width: width, spacing: spacing, natural: natural) { i, w in
                        ceil(natural[i] / max(1, w)) * 24
                    }
                    XCTAssertTrue(placement.loose.isEmpty)
                    let rows = flow.pageRows(placement, width: width, em: spacing.em)
                    XCTAssertEqual(rows.compactMap { $0.items.last }, nodes)
                    let card = nodes.map { placement.frames[$0].x }
                    let web = rows.map { $0.columns.dropLast().reduce(0, +) * width / 100 }
                    for starts in [card, web] {
                        let span = try XCTUnwrap(starts.max()) - XCTUnwrap(starts.min())
                        XCTAssertLessThanOrEqual(span, 0.5, "width=\(width) paired=\(paired) starts=\(starts)")
                    }
                }
            }
        }
    }

    func testStackedTimeFollowsItsDateRegardlessOfTheStatusHeight() throws {
        var blocks: [ReadingBlock] = []
        for event in 0..<3 {
            let row = 2 * event, date = blocks.count
            blocks.append(ReadingBlock(id: date + 1, text: "12/\(26 - event)", place: .init(
                row: row, edge: .left, line: 0, far: event > 0, boxed: false, order: date,
                above: event > 0 ? date - 1 : nil, quiet: true, page: .tracking, monospaced: true)))
            blocks.append(ReadingBlock(id: date + 2, text: event == 0 ? "Out for delivery" : "Sent",
                original: event == 0 ? "正在派送中" : nil, place: .init(
                    row: row, edge: .left, line: 0.25, far: event > 0, boxed: false, order: date + 1,
                    above: event > 0 ? date - 2 : nil, page: .tracking, timeline: ["current", "past", "last"][event])))
            blocks.append(ReadingBlock(id: date + 3, text: "09:15", place: .init(
                row: row + 1, edge: .left, line: 0, far: false, boxed: false, order: date + 2,
                above: date, quiet: true, page: .tracking, monospaced: true)))
        }
        let layout = try XCTUnwrap(ScreenLayout.make(blocks))
        XCTAssertEqual(layout.stackedClocks, [0: 2, 3: 5, 6: 8])
        XCTAssertTrue(layout.prefix(2).stackedClocks.isEmpty)
        for paired in [false, true] {
            let flow = layout.flow(paired: paired)
            for width in [320.0, 354, 398, 430] {
                let spacing = layout.page.spacing(em: 17, leading: 4, scale: 1, paired: paired)
                let placement = flow.place(width: width, spacing: spacing,
                                           natural: [54, 630, 60, 54, 70, 60, 54, 70, 60]) { i, _ in
                    i == 1 ? (paired ? 212 : 164) : 20
                }
                let frames = placement.frames
                for i in [0, 3, 6] {
                    let date = frames[i], status = frames[i + 1], time = frames[i + 2]
                    XCTAssertEqual(date.y, status.y, accuracy: 0.01)
                    XCTAssertEqual(time.x, date.x, accuracy: 0.01)
                    XCTAssertEqual(time.y - date.y, 24, accuracy: 0.01)
                    XCTAssertEqual(time.width, 60, accuracy: 0.01)
                    XCTAssertLessThanOrEqual(time.x + time.width, status.x)
                }
                XCTAssertEqual(frames[3].y, frames[1].y + frames[1].height + spacing.far, accuracy: 0.01)
                XCTAssertEqual(frames[6].y, frames[5].y + frames[5].height + spacing.far, accuracy: 0.01)
                XCTAssertEqual(placement.height, frames[8].y + frames[8].height, accuracy: 0.01)
                let rows = flow.pageRows(placement, width: width, em: spacing.em)
                XCTAssertEqual(rows.map(\.items), [[0, 1], [3, 4], [6, 7]])
                XCTAssertEqual(rows.last?.above ?? 0, spacing.far / spacing.em, accuracy: 0.001)
            }
        }
    }

    func testLongTimelineNoteTakesRemainingWidthWithoutNarrowingEitherColumn() throws {
        let date = ReadingBlock(id: 1, text: "12/26 09:15", place: ScreenPlace(
            row: 0, edge: .left, line: 0, far: false, boxed: false, order: 0, quiet: true, page: .tracking, monospaced: true))
        let status = ReadingBlock(id: 2, text: "The package has arrived at the Chaoyang branch and is awaiting delivery",
            original: "快件已到达朝阳望京营业部，等待派送", place: ScreenPlace(
                row: 0, edge: .left, line: 0.34, far: false, boxed: false, order: 1, page: .tracking, bold: true, timeline: "current"))
        let note = ReadingBlock(id: 3, text: "Collection point at the East Gate of the residential complex",
            original: "签收点：小区东门菜鸟驿站", place: ScreenPlace(
                row: 1, edge: .left, line: 0.34, far: false, boxed: false, order: 2, above: 1, quiet: true, page: .tracking))
        let plain = try XCTUnwrap(ScreenLayout.make([date, status]))
        let annotated = try XCTUnwrap(ScreenLayout.make([date, status, note]))
        XCTAssertTrue(annotated.pieces[2].isTimelineNote)
        for paired in [false, true] {
            for width in [320.0, 354, 398, 430] {
                let spacing = ScreenPlace.Page.tracking.spacing(em: 17, leading: 4, scale: 1, paired: paired)
                func place(_ layout: ScreenLayout) -> ScreenFlow.Placement {
                    let natural = [119.0, 512, 640].prefix(layout.pieces.count)
                    return layout.flow(paired: paired).place(width: width, spacing: spacing, natural: Array(natural)) { i, w in
                        ceil(natural[i] / max(1, w)) * 24
                    }
                }
                let before = place(plain), after = place(annotated)
                print("TRACKING paired=\(paired) width=\(width) without=\(before.frames) with=\(after.frames)")
                XCTAssertTrue(after.loose.isEmpty)
                XCTAssertEqual(Array(after.frames.prefix(2)), before.frames)
                XCTAssertEqual(after.frames[0].width, 119)
                XCTAssertEqual(after.frames[0].height, 24)
                XCTAssertGreaterThanOrEqual(after.frames[1].width, width - 119 - spacing.em)
                XCTAssertEqual(after.frames[2].x, after.frames[1].x, accuracy: 0.01)
                XCTAssertEqual(after.frames[2].width, width - after.frames[1].x, accuracy: 0.01)
                XCTAssertGreaterThan(after.frames[2].height, 24)
                XCTAssertGreaterThan(after.frames[2].y, after.frames[1].y + after.frames[1].height)
            }
        }
    }

    func testUniversalListMarkersAndThreeTierSpacing() {
        let markers = [
            "• First item", "・日本語の項目", "- Dashed line", "① Circled one",
            "1. Numbered line", "(1) Parenthesized", "☑ Checked task", "☐ Unchecked task", "✓ Done item"
        ]
        for line in markers {
            let parts = ScreenLayout.listParts(of: line)
            XCTAssertNotNil(parts, "Should parse list marker for \(line)")
            XCTAssertFalse(parts?.body.isEmpty ?? true)
        }
        XCTAssertNil(ScreenLayout.listParts(of: "1.5 million users"), "Decimals must not be treated as list markers")
        XCTAssertNil(ScreenLayout.listParts(of: "-10°C tomorrow"), "Negative temperatures must not be list markers")

        let plainSpacing = ScreenPlace.Page.plain.spacing(em: 15, leading: 4, scale: 1, paired: false)
        XCTAssertEqual(plainSpacing.near, 4, accuracy: 0.01)
        XCTAssertEqual(plainSpacing.far, 12, accuracy: 0.01)
        XCTAssertEqual(plainSpacing.section, 20, accuracy: 0.01)

        let pairedSpacing = ScreenPlace.Page.plain.spacing(em: 15, leading: 4, scale: 1, paired: true)
        XCTAssertGreaterThanOrEqual(pairedSpacing.near, 12)
    }

    func testReviewWithoutMiddleRatingKeepsTheSameAuthorStyle() throws {
        let page = try XCTUnwrap(loadPages()["reviews_02_alt_ja_dark"])
        var input = lines(page)
        let stars = input.indices.filter { input[$0].text.contains("★") }
        XCTAssertEqual(stars.count, 3)
        input.remove(at: try XCTUnwrap(stars.dropFirst().first))
        let result = ScreenArrangement.read(input, aspect: Double(page.height) / Double(page.width), pixels: nil)
        XCTAssertEqual(result.page, .reviews)
        let authors = result.rows.filter { $0.count == 2 }.map { $0[0] }
        XCTAssertEqual(authors.count, 3)
        XCTAssertTrue(authors.allSatisfy { $0.bold && !$0.quiet })
        XCTAssertEqual(result.rows.joined().filter { $0.accent }.count, 2)
    }

    func testRepeatedSenderAndProductStylesUseTheMajorityIndependently() {
        func value(_ text: String, _ x: Double) -> ScreenText {
            ScreenText(text: text, x: x, right: x + 0.18, top: 0.2, bottom: 0.24, first: 0.22, size: 0.04, em: 0.03, lastRight: x + 0.18)
        }
        for page in [ScreenPlace.Page.products, .mail] {
            var texts: [ScreenText] = []
            for i in 0..<3 {
                var name = value("Name \(i)", 0.05)
                name.bold = i != 1
                name.quiet = i == 0
                var detail = value(page == .mail ? "10:30" : "¥99", 0.75)
                detail.price = page == .products
                detail.quiet = i != 2
                texts += [name, detail]
            }
            ScreenPages.matchRepeatedStyles(&texts, rows: [[0, 1], [2, 3], [4, 5]], page: page)
            XCTAssertTrue([0, 2, 4].allSatisfy { texts[$0].bold && !texts[$0].quiet })
            XCTAssertTrue([1, 3, 5].allSatisfy { !texts[$0].bold && texts[$0].quiet })
        }
    }

    func testUnpunctuatedChineseAndJapaneseRowsKeepSeparateSourceLines() {
        let lists = [
            ["请在入口处扫码领取语音导览", "展厅内禁止使用闪光灯与三脚架", "大件背包可寄存于一楼服务台",
             "闭馆前三十分钟停止观众入场", "请在出口处归还全部导览设备"],
            ["端末内で文字認識を実行します", "元画像は外部へ自動保存されません", "履歴の消去は設定からいつでも可能",
             "アカウント登録なしで基本利用可能", "言語設定はあとから変更できます"]
        ]
        for list in lists {
            // Similar character advances, but Vision gives alternating rows
            // taller boxes. A near-full row is not a grammatical continuation.
            for gap in [0.013, 0.016, 0.019] {
                var top = 0.82
                var input: [RecognizedLine] = []
                for (i, text) in list.enumerated() {
                    let height = i.isMultiple(of: 2) ? 0.020 : 0.026
                    input.append(RecognizedLine(text: text, x: 0.06, y: top - height,
                        width: ScreenArrangement.units(text) * 0.037, height: height, confidence: 1))
                    top -= height + gap
                }
                let output = ScreenArrangement.blocks(input, aspect: 2, pixels: nil, clean: true)
                XCTAssertEqual(output.blocks.map(\.text), list, "gap \(gap)")
                XCTAssertEqual(output.lines, list.indices.map { [$0] }, "gap \(gap)")
            }
        }
    }

    func testUnevenBoxesStillJoinAtARealContinuation() {
        for (first, second, expected) in [
            ("Visitors should keep their tickets", "until they leave the building.", "Visitors should keep their tickets until they leave the building."),
            ("For entry, please bring your passport or a valid", "International Driving Permit.", "For entry, please bring your passport or a valid International Driving Permit."),
            ("전시장에 입장하기 전에 예약 내역을 확인해", "주세요.", "전시장에 입장하기 전에 예약 내역을 확인해주세요."),
            ("请提前准备身份证件、", "入场券及预约凭证", "请提前准备身份证件、入场券及预约凭证"),
            ("会場受付の持参書類（", "本人確認書類など）", "会場受付の持参書類（本人確認書類など）")
        ] {
            let input = [RecognizedLine(text: first, x: 0.05, y: 0.80, width: ScreenArrangement.units(first) * 0.036, height: 0.016, confidence: 1),
                         RecognizedLine(text: second, x: 0.05, y: 0.76, width: ScreenArrangement.units(second) * 0.036, height: 0.026, confidence: 1)]
            let output = ScreenArrangement.blocks(input, aspect: 2, pixels: nil, clean: true)
            XCTAssertEqual(output.blocks.map(\.text), [expected])
            XCTAssertEqual(output.lines, [[0, 1]])
        }
    }

    func testBuildingNoticeUsingDeviceVisionBoxes() {
        // poster_03_neg_en, 1290 x 2796, iOS 26.3. The two Vision language
        // configurations returned the same 14 boxes, no textBox and no slope.
        // The diagnostic records geometry but not confidence.
        func line(_ text: String, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> RecognizedLine {
            RecognizedLine(text: text, x: x, y: y, width: width, height: height, confidence: 1)
        }
        let input = [
            line("9:41",
                 0.05974842639766746, 0.9636627907677798, 0.0691823914993641, 0.013081395063277547),
            line("Building Maintenance Notice",
                 0.05345913618691832, 0.9040697670929754, 0.7421383406764778, 0.024757128757809777),
            line("Water pressure testing will take place on the east",
                 0.05031449331541612, 0.8604651162950243, 0.8270439680232556, 0.01757494062824827),
            line("wing risers next Tuesday morning.",
                 0.05031446896317247, 0.8357558141187805, 0.5786163566648498, 0.021897977002188873),
            line("Service interruptions are expected to last roughly",
                 0.050314488068336105, 0.7950581396629646, 0.8270439680232557, 0.017531273532152447),
            line("forty minutes between ten and noon.",
                 0.0471698122197823, 0.7703488374533338, 0.6257861706637596, 0.02616279012655498),
            line("Elevators and hallway lighting will continue operating",
                 0.05031446460679266, 0.7296137335922794, 0.8836477826732074, 0.016094420600858417),
            line("normally during this window.",
                 0.050314469890803536, 0.7034883723301333, 0.48427672866703003, 0.026162790126555095),
            line("Please keep balcony drains clear before the",
                 0.05031447252521319, 0.6627324751242987, 0.7327043873395107, 0.018955650929899814),
            line("afternoon inspection begins.",
                 0.050314470697931435, 0.6380543638575029, 0.48427672866703003, 0.02328284513285217),
            line("Residents with questions may contact the",
                 0.050314476055150194, 0.5972818315152455, 0.7075471626695736, 0.017543749747869763),
            line("management desk on the ground floor.",
                 0.05031448067944093, 0.5726037193259805, 0.6540880306746609, 0.016094420600858306),
            line("Thank you for your patience and cooperation.",
                 0.050314489150691914, 0.5318311876168241, 0.7672955653464147, 0.017587416843965475),
            line("5C",
                 0.9528301879497022, 0.9636627907798923, 0.044025157958038186, 0.013081395063277547)
        ]
        let output = ScreenArrangement.blocks(input, aspect: 2796.0 / 1290, pixels: nil, clean: true)
        XCTAssertEqual(output.lines, [[1], [2, 3], [4, 5], [6, 7], [8, 9], [10, 11], [12]])
        XCTAssertTrue(output.blocks.contains { $0.text == "Service interruptions are expected to last roughly forty minutes between ten and noon." })
    }

    func testExtraWordWidthToleranceRequiresAnOpenContinuation() {
        func groups(_ first: String, _ second: String, ratio: Double) -> [[Int]] {
            let em = 0.88 / ScreenArrangement.units(first)
            let lines = [
                RecognizedLine(text: first, x: 0.05, y: 0.80, width: 0.88, height: 0.016, confidence: 1),
                RecognizedLine(text: second, x: 0.05, y: 0.76, width: ScreenArrangement.units(second) * em * ratio,
                               height: 0.026, confidence: 1)
            ]
            return ScreenArrangement.blocks(lines, aspect: 2.16, pixels: nil, clean: true).lines
        }
        let start = "For entry please bring your passport or a valid"
        XCTAssertEqual(groups(start, "international permit.", ratio: 1.14), [[0, 1]])
        XCTAssertEqual(groups(start, "international permit.", ratio: 1.16), [[0], [1]])
        XCTAssertEqual(groups(start, "International Permit.", ratio: 1.09), [[0, 1]])
        XCTAssertEqual(groups(start, "International Permit.", ratio: 1.11), [[0], [1]])
        XCTAssertEqual(groups("신분증과 예약 내역을 확인하고,", "입장해 주세요.", ratio: 1.14), [[0, 1]])
        XCTAssertEqual(groups("请提前准备身份证件、", "入场券及预约凭证", ratio: 1.11), [[0], [1]])
    }

    func testLongPathInstructionsWrapAtTheBodyMargin() {
        for (first, second, expected) in [
            ("依次打开“设置 -> 通用 -> 语言与地", "区”，再选择首选语言", "依次打开“设置 -> 通用 -> 语言与地区”，再选择首选语言"),
            ("端末の「設定 → 一般 → 言語と地", "域」で優先言語を選びます", "端末の「設定 → 一般 → 言語と地域」で優先言語を選びます"),
            ("Open Settings -> General -> Language &", "Region to change the display language",
             "Open Settings -> General -> Language & Region to change the display language")
        ] {
            let em = 0.88 / ScreenArrangement.units(first)
            let input = [first, second].enumerated().map { i, text in
                RecognizedLine(text: text, x: 0.05, y: 0.80 - Double(i) * 0.036,
                               width: ScreenArrangement.units(text) * em, height: 0.024, confidence: 1)
            }
            let output = ScreenArrangement.blocks(input, aspect: 2.16, pixels: nil, clean: true)
            XCTAssertEqual(output.blocks.map(\.text), [expected])
            XCTAssertEqual(output.lines, [[0, 1]])
            XCTAssertTrue(output.blocks.allSatisfy { $0.place?.codeVerbatim != true })
        }
    }

    func testRoutesAndSettingsPathsKeepTheirRowsAndRemainTranslatable() {
        for list in [["渋谷－＞新宿 7分", "山手線内回り", "新宿 -> 中野 5分", "中央線快速", "中野 ->三鷹 12分", "総武線各駅停車"],
                     ["我的->钱包->积分明细", "首页->活动中心 >兑换礼品", "设置=>通知=>到期提醒"]] {
            let input = list.enumerated().map { i, text in
                RecognizedLine(text: text, x: 0.05, y: 0.82 - Double(i) * 0.028,
                               width: ScreenArrangement.units(text) * 0.04, height: 0.02, confidence: 1)
            }
            let output = ScreenArrangement.blocks(input, aspect: 2.16, pixels: nil, clean: true)
            XCTAssertEqual(output.blocks.map(\.text), list)
            XCTAssertEqual(output.lines, list.indices.map { [$0] })
            XCTAssertTrue(output.blocks.allSatisfy { $0.place?.codeVerbatim != true })
        }
    }

    func testSubtitleWithDifferentInkOrSmallerTypeDoesNotJoinTheHeading() throws {
        let first = RecognizedLine(text: "Look up a station", x: 0.05, y: 0.8, width: 0.32, height: 0.020, confidence: 1)
        let second = RecognizedLine(text: "local trains only", x: 0.05, y: 0.772, width: 0.32, height: 0.020, confidence: 1)
        let width = ScreenPixels.width, height = width * 2
        func rendered(_ ink: ThemeRGB, subtitleScale: Double = 1) throws -> [[Int]] {
            var subtitle = second
            subtitle.width *= subtitleScale // Identical OCR heights, different printed sizes.
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            for (line, color, h) in [(first, ThemeRGB.hex(0), 14), (subtitle, ink, Int(14 * subtitleScale))] {
                context.setFillColor(red: color.red, green: color.green, blue: color.blue, alpha: 1)
                let y = Int((line.y + line.height / 2) * Double(height))
                let end = Int((line.x + line.width) * Double(width))
                for x in stride(from: 34, to: end - 5, by: 10) {
                    context.fill(CGRect(x: x, y: y - h / 2, width: 5, height: h))
                }
            }
            let pixels = try XCTUnwrap(ScreenPixels(try XCTUnwrap(context.makeImage())))
            return ScreenArrangement.blocks([first, subtitle], aspect: 2, pixels: pixels, clean: true).lines
        }
        XCTAssertEqual(try rendered(.hex(0)), [[0, 1]])
        XCTAssertEqual(try rendered(.hex(0x818181)), [[0], [1]])
        XCTAssertEqual(try rendered(.hex(0x153DA8)), [[0], [1]])
        XCTAssertEqual(try rendered(.hex(0), subtitleScale: 0.8), [[0], [1]])
        var smaller = second
        smaller.width *= 0.8
        smaller.height *= 0.8
        XCTAssertEqual(ScreenArrangement.blocks([first, smaller], aspect: 2, pixels: nil, clean: true).lines, [[0], [1]])
    }

    func testTranslationKeepsEnglishParagraphsDespiteUnequalVisionHeights() throws {
        let pages = try loadPages()
        for (name, paragraphs) in [
            ("poster_03_neg_en", [
                "Water pressure testing will take place on the east wing risers next Tuesday morning.",
                "Service interruptions are expected to last roughly forty minutes between ten and noon.",
                "Elevators and hallway lighting will continue operating normally during this window.",
                "Please keep balcony drains clear before the afternoon inspection begins.",
                "Residents with questions may contact the management desk on the ground floor.",
                "Thank you for your patience and cooperation."
            ]),
            ("form_03_neg_en", [
                "Type any English or Japanese phrase below to browse offline definitions and example usages.",
                "Search dictionary...",
                "Recent searches are stored locally on your device and can be cleared anytime."
            ])
        ] {
            let page = try XCTUnwrap(pages[name])
            let output = ScreenArrangement.blocks(lines(page), aspect: Double(page.height) / Double(page.width), pixels: nil, clean: true)
            XCTAssertEqual(output.blocks.dropFirst().map(\.text), paragraphs, name)
        }
    }

    func testQuantityAlignedWithDrinkPricesDoesNotCreateAnotherProduct() throws {
        func line(_ text: String, _ x: Double, _ y: Double, _ width: Double) -> RecognizedLine {
            RecognizedLine(text: text, x: x, y: y, width: width, height: 0.02, confidence: 1)
        }
        for (label, value) in [("数量", "0"), ("数量", "1"), ("数量", "12"), ("Quantity", "1"), ("Qty:", "12")] {
            let lines = [
                line("税込価格", 0.06, 0.78, 0.14), line("1,100円", 0.72, 0.78, 0.13),
                line("コーヒー", 0.06, 0.63, 0.18), line("450円", 0.72, 0.63, 0.13),
                line("紅茶", 0.06, 0.57, 0.08), line("400", 0.76, 0.57, 0.09),
                line(label, 0.06, 0.49, 0.16), line(value, 0.83, 0.49, 0.02 * Double(value.count)),
                line("カートに追加する", 0.06, 0.14, 0.28)
            ]
            let page = ScreenArrangement.read(lines, aspect: 2, pixels: nil)
            XCTAssertEqual(page.page, .fields, "\(label) \(value)")
            let pair = try XCTUnwrap(page.rows.first { $0.first?.text == label })
            XCTAssertEqual(pair.map(\.text), [label, value])
            XCTAssertFalse(try XCTUnwrap(pair.last).price, "\(label) \(value)")
            XCTAssertEqual(page.rows.joined().filter(\.price).map(\.text), ["1,100円", "450円", "400"])
        }
    }

    func testOnlyImmediateQuantityValueExcludedFromInferredPrices() {
        let lines = [
            RecognizedLine(text: "¥350", x: 0.82, y: 0.73, width: 0.10, height: 0.02, confidence: 1),
            RecognizedLine(text: "¥600", x: 0.82, y: 0.64, width: 0.10, height: 0.02, confidence: 1),
            RecognizedLine(text: "Qty", x: 0.10, y: 0.49, width: 0.07, height: 0.02, confidence: 1),
            RecognizedLine(text: "420", x: 0.84, y: 0.49, width: 0.08, height: 0.02, confidence: 1),
            RecognizedLine(text: "1,000", x: 0.43, y: 0.49, width: 0.14, height: 0.02, confidence: 1)
        ]
        let page = ScreenArrangement.read(lines, aspect: 2, pixels: nil)
        XCTAssertEqual(page.rows.joined().filter(\.price).map(\.text), ["¥350", "¥600", "420"])
        XCTAssertTrue(page.rows.joined().contains { $0.text == "1,000" && !$0.price })
    }

    func testOrdinaryInstructionsPathsAndPricesRemainTranslatable() {
        let sentences = [
            "Type your message here", "Class schedule for the spring term", "Import photos from your camera",
            "Return within 30 days", "For use in schools", "For sale in Tokyo", "For guests staying in room 305",
            "Let us: a short guide", "Await further instructions", "Throw away used filters", "Switch (on the left side)",
            "If you live in Japan (or visit)", "From Tokyo import fees apply", "-- Anna", "Price = 20 dollars",
            "Home -> Settings", "Shinjuku -> Shibuya 7 min", "Ingredients(serves 4)", "Protocol for visitors",
            "$ 45 per night", "> Read more", "设置 -> 通用 -> 语言与地区", "渋谷 -> 新宿 7分", "Coffee = 450 yen",
            "return within 30 days", "for use in private homes only", "import photos from your camera",
            "下一步;", "서울 -> 부산", "class schedules for the spring", "Read this first;"
        ]
        for sentence in sentences {
            XCTAssertFalse(ScreenPages.looksLikeCodeLine(sentence), sentence)
        }
        for line in ["import Foundation", "return x", "for a in b {", "if ready && valid {", "$ git pull",
                     "let x = 1", "work();", "(n) => n + 1", "if a == b { return }"] {
            XCTAssertTrue(ScreenPages.looksLikeCodeLine(line), line)
        }
        for text in ["设置 -> 通用 -> 语言与地区", "渋谷 -> 新宿 7分", "Coffee = 450 yen"] {
            let lines = ["更改语言", text, text, text].enumerated().map { i, value in
                RecognizedLine(text: value, x: 0.08, y: 0.88 - Double(i) * 0.08, width: 0.6, height: 0.02, confidence: 1)
            }
            let page = ScreenArrangement.read(lines, aspect: 2.1, pixels: nil)
            XCTAssertNotEqual(page.page, .code)
            XCTAssertTrue(page.rows.joined().allSatisfy { !$0.codeVerbatim && !$0.text.hasPrefix("//") })
        }
    }

    func testShortReturnAndImportLabelsStayTranslatableAsWholePages() throws {
        for labels in [["return policy", "return shipping", "return address"],
                       ["return policy", "return shipping", "return address(US only)"],
                       ["return policy", "return shipping", "return address(US)"],
                       ["return policy", "return shipping", "return address (members only)"],
                       ["import photos", "import videos", "import contacts.csv"],
                       ["import data.CSV", "import customers.vcf", "import sales.annual.xlsx"],
                       ["import video.mp4", "return shipping.pdf", "await confirmation.eml"],
                       ["return policy", "return shipping", "return message.EML"],
                       ["import email", "return notes.msg", "throw archive.mbox"],
                       ["await contacts.vcf", "return schedule.ics", "throw draft.emlx"],
                       ["return policy", "return shipping", "return notice.pdf(US)"],
                       ["return report.jsonl", "await notes.md", "throw logs.tar.gz;"],
                       ["throw away(expired)", "await confirmation(by email)", "return address(UK/EU)"],
                       ["import photos", "import backups", "import backup.tar.gz;"],
                       ["return items", "return policy", "return address(30 days)"],
                       ["import photos", "import videos", "import events.ics"],
                       ["import photos", "import videos", "import contacts"],
                       ["import photos...", "import videos", "import contacts"],
                       ["return policy", "return shipping", "return address."],
                       ["import photos;", "return shipping;", "return address;"],
                       ["import photos…", "await confirmation", "throw away;"],
                       ["import media", "return items", "await confirmation", "throw away"]] {
            let lines = labels.enumerated().map { i, label in
                RecognizedLine(text: label, x: 0.08, y: 0.88 - Double(i) * 0.08, width: 0.39, height: 0.02, confidence: 1)
            }
            let blocks = ScreenArrangement.blocks(lines, aspect: 2.1, pixels: nil, clean: true).blocks
            XCTAssertEqual(blocks.map(\.text), labels)
            XCTAssertTrue(blocks.allSatisfy { $0.place?.page != .code && $0.place?.codeVerbatim != true })
            let local = LocalImageTranslationPlan(blocks)
            XCTAssertEqual(local.requests.map(\.text), labels)
            let reply = blocks.map { block in
                let number = block.text.filter(\.isNumber)
                return ProfessionalLayout.Block(id: block.id, text: "译文\(block.id)" + (number.isEmpty ? "" : " · \(number)"))
            }
            let data = try JSONEncoder().encode(ProfessionalLayout.Document(blocks: reply))
            let layout = ProfessionalLayout("", readingBlocks: blocks)
            XCTAssertEqual(try layout.restoreBlocks(String(decoding: data, as: UTF8.self)).map(\.text), reply.map(\.text))
        }
    }

    func testPunctuationDoesNotTurnAProseWrapIntoAStatement() {
        let endings = ["return shipping", "return shipping;", "import photos...", "return shipping."].map { ($0, 0.43) }
        // Keep the longer second lines at the first line's type size.
        let annotated = ["return address(US only)", "import contacts.csv", "await confirmation(by email)",
                         "await message.eml", "return notice.pdf(US)"].map {
            ($0, 0.84 * ScreenArrangement.units($0) / ScreenArrangement.units("Read about how to arrange"))
        }
        for (ending, width) in endings + annotated {
            let lines = [
                RecognizedLine(text: "Read about how to arrange", x: 0.08, y: 0.88, width: 0.84, height: 0.024, confidence: 1),
                RecognizedLine(text: ending, x: 0.08, y: 0.85, width: width, height: 0.024, confidence: 1)
            ]
            XCTAssertEqual(ScreenArrangement.blocks(lines, aspect: 2.1, pixels: nil, clean: true).blocks.map(\.text),
                           [lines[0].text + " " + ending])
        }
        for label in ["import photos...", "return address.", "return address..home", "import contact.;"] {
            XCTAssertFalse(ScreenPages.looksLikeCodeLine(label), label)
        }
        for statement in ["import Foundation", "return x", "import sys.path", "return x.y;", "return .success(x)", "return 0.5"] {
            XCTAssertTrue(ScreenPages.looksLikeCodeLine(statement), statement)
        }
        for action in ["import", "return", "throw", "await"] {
            for file in ["mail.eml", "saved.EML", "draft.emlx", "contract.PDF", "events.ics", "people.vcf",
                         "item.msg", "notes.md", "export.jsonl", "video.mp4", "contacts.csv", "backup.tar.gz;",
                         "sales.annual.xlsx", "notice.pdf(US)"] {
                let label = "\(action) \(file)"
                XCTAssertTrue(ScreenPages.ambiguousStatement(label), label)
                XCTAssertFalse(ScreenPages.confirmsCodeSyntax(label), label)
            }
        }
        for statement in ["return x.value;", "return result.status", "return .success(x)", "return response.json()", "await response.json( )"] {
            XCTAssertTrue(ScreenPages.confirmsCodeSyntax(statement), statement)
        }
        for (rows, isCode) in [(["return policy;", "return shipping.", "return address..."], false),
                               (["import Foundation", "return x", "return x.value;"], true),
                               (["import Foundation", "return x", "return .success(x)"], true),
                               (["import sys.path", "return result.status", "return x"], true),
                               (["return address(US only)", "return shipping", "return address(UK)"], false),
                               (["import contacts.csv", "import photos", "import notes.txt"], false)] {
            let lines = rows.enumerated().map { i, value in
                RecognizedLine(text: value, x: 0.08, y: 0.88 - Double(i) * 0.03, width: 0.48, height: 0.024, confidence: 1)
            }
            let blocks = ScreenArrangement.blocks(lines, aspect: 2.1, pixels: nil, clean: true).blocks
            XCTAssertEqual(blocks.map(\.text), rows)
            XCTAssertEqual(LocalImageTranslationPlan(blocks).requests.map(\.text), isCode ? [] : rows)
            XCTAssertTrue(blocks.allSatisfy { ($0.place?.page == .code) == isCode })
        }
    }

    func testCodeDelimitersNeedConfirmedCodeAndKeepTheirOwnSourceLines() throws {
        let input = ["import Foundation", "func retry() {", "for attempt in 1...3 ‹", "// Stop on success",
                     "let x = 1", "return x", "}", "}"]
        let indents = [0, 0, 1, 2, 2, 2, 1, 0]
        let lines = input.enumerated().map { i, text in
            RecognizedLine(text: text, x: 0.08 + Double(indents[i]) * 0.05, y: 0.88 - Double(i) * 0.04,
                           width: Double(text.count) * 0.018, height: 0.022, confidence: text == "}" ? 0.2 : 1)
        }
        let page = ScreenArrangement.blocks(lines, aspect: 2, pixels: nil, clean: true)
        XCTAssertEqual(page.blocks.map(\.text), input, "A chevron alone is insufficient evidence to change the character")
        XCTAssertEqual(page.lines, input.indices.map { [$0] })
        XCTAssertTrue(page.blocks.allSatisfy { $0.place?.page == .code && $0.place?.monospaced == true })
        XCTAssertEqual(LocalImageTranslationPlan(page.blocks).requests.map(\.text), ["// Stop on success"])
        for i in input.indices {
            let block = try XCTUnwrap(page.blocks.first { $0.id == i + 1 })
            XCTAssertEqual(block.place?.codeVerbatim == true, i != 3)
            XCTAssertEqual(block.sourceBox, lines[i].box)
            let peer = try XCTUnwrap(page.blocks.first { $0.id == indents.firstIndex(of: indents[i])! + 1 })
            XCTAssertEqual(try XCTUnwrap(block.place?.line), try XCTUnwrap(peer.place?.line), accuracy: 0.001)
        }
        let noClosers = ScreenArrangement.blocks(Array(lines.dropLast(2)), aspect: 2, pixels: nil, clean: true)
        XCTAssertEqual(noClosers.blocks.map(\.text), Array(input.dropLast(2)))
        let prose = ScreenArrangement.blocks([lines[3], lines[6], lines[7]], aspect: 2, pixels: nil, clean: true)
        XCTAssertEqual(prose.blocks.map(\.text), [input[3]])
    }

    func testCodePagesKeepCodeVerbatimAndTranslateOnlyComments() throws {
        let pages = try loadPages()
        let codePage = try XCTUnwrap(pages["code_01_std_en"])
        let (blocks, _) = ScreenArrangement.blocks(lines(codePage), aspect: Double(codePage.height) / Double(codePage.width), pixels: nil, clean: true)
        XCTAssertEqual(blocks.first?.place?.page, .code)

        let verbatimBlocks = blocks.filter { $0.place?.codeVerbatim == true }
        let commentBlocks = blocks.filter { ScreenPages.isCodeCommentLine($0.text) }
        XCTAssertGreaterThanOrEqual(verbatimBlocks.count, 3, "Code statements must be marked codeVerbatim")
        XCTAssertGreaterThanOrEqual(commentBlocks.count, 1, "Comment lines must exist")
        XCTAssertTrue(commentBlocks.allSatisfy { $0.place?.codeVerbatim != true }, "Comments must remain translatable")

        // LocalImageTranslationPlan must skip verbatim code lines and only send comments/non-code.
        let plan = LocalImageTranslationPlan(blocks)
        let sentTexts = Set(plan.requests.map(\.text))
        for codeBlock in verbatimBlocks {
            XCTAssertFalse(sentTexts.contains(codeBlock.text), "Code line must not be sent for translation: \(codeBlock.text)")
        }
        for cmt in commentBlocks {
            XCTAssertTrue(sentTexts.contains(cmt.text), "Comment line should be translated: \(cmt.text)")
        }

        // ProfessionalLayout must preserve verbatim code even if the model attempts to translate it.
        let layout = ProfessionalLayout("", readingBlocks: blocks)
        let fakeReplyBlocks = blocks.map { b -> [String: Any] in
            ["id": b.id, "text": b.place?.codeVerbatim == true ? "被误译的代码" : "已翻译的注释"]
        }
        let replyData = try JSONSerialization.data(withJSONObject: ["blocks": fakeReplyBlocks])
        let restored = try layout.restoreBlocks(String(decoding: replyData, as: UTF8.self), strictNumbers: false)
        for (orig, out) in zip(blocks, restored) {
            if orig.place?.codeVerbatim == true {
                XCTAssertEqual(out.text, orig.text, "Verbatim code line must keep original code")
            } else {
                XCTAssertEqual(out.text, "已翻译的注释")
            }
        }
    }

    func testPartitionedPagesFormatMixedRegionsIndependently() throws {
        let pages = try loadPages()
        let p1 = try XCTUnwrap(pages["mixed_01_article_products_en"])
        let r1 = arrange(p1, pixels: nil)
        let regions1 = Set(r1.rows.joined().compactMap(\.region))
        XCTAssertEqual(regions1, [.article, .products], "Article + Products page must partition into two regions")
        XCTAssertTrue(r1.rows.joined().contains(where: \.section), "Partition boundary must carry section break")
        let gearHeading = try XCTUnwrap(r1.rows.joined().first(where: { $0.text == "Recommended Gear" }))
        XCTAssertTrue(gearHeading.bold, "Partition sub-heading 'Recommended Gear' must be bold")
        XCTAssertTrue(gearHeading.heading, "Partition sub-heading 'Recommended Gear' must be marked heading for extra top spacing")

        let p2 = try XCTUnwrap(pages["mixed_02_article_steps_zh"])
        let r2 = arrange(p2, pixels: nil)
        let regions2 = Set(r2.rows.joined().compactMap(\.region))
        XCTAssertEqual(regions2, [.article, .steps], "Article + Steps page must partition into two regions")
        XCTAssertTrue(r2.rows.joined().contains(where: \.section), "Partition boundary must carry section break")
        let stepsHeading = try XCTUnwrap(r2.rows.joined().first(where: { $0.text == "保养步骤" }))
        XCTAssertTrue(stepsHeading.bold, "Partition sub-heading '保养步骤' must be bold")
        XCTAssertTrue(stepsHeading.heading, "Partition sub-heading '保养步骤' must be marked heading for extra top spacing")

        // Verify ScreenFlow adds extra top clearance (section 20pt + heading 6pt = 26pt) above the partition sub-heading.
        let flowItems = r2.rows.enumerated().flatMap { row, items in
            items.map { t in
                ScreenFlow.Item(row: row, edge: t.edge, line: t.line, far: t.far, boxed: t.boxed, above: t.above,
                                ruled: t.ruled, heading: t.heading, section: t.section, stanza: t.stanza, pill: t.pill, timeline: t.timeline)
            }
        }
        let spacing = ScreenPlace.Page.article.spacing(em: 15, leading: 4, scale: 1, paired: false)
        let placed = ScreenFlow(items: flowItems, page: .article).place(
            width: 340,
            spacing: spacing,
            natural: Array(repeating: 200, count: flowItems.count)
        ) { _, _ in 20 }
        let headingIdx = try XCTUnwrap(Array(r2.rows.joined()).firstIndex(where: { $0.text == "保养步骤" }))
        let prevBottom = placed.frames[headingIdx - 1].y + placed.frames[headingIdx - 1].height
        XCTAssertGreaterThanOrEqual(placed.frames[headingIdx].y - prevBottom, spacing.section + 6 - 0.1,
                                    "Partition sub-heading must leave section + heading space above it")
    }

    // MARK: - 5. Round 3 Batch 1 Rework Regression Assertions (Items 1–12)

    private struct V1Page: Codable { var image: String?; var width, height: Int; var lines: [Line] }

    private func loadImage(_ url: URL) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), url.lastPathComponent)
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func arrangeV1(_ page: V1Page, imageURL: URL) throws -> ScreenArrangement.Result {
        let img = try loadImage(imageURL)
        let rec = page.lines.map { l -> RecognizedLine in
            var v = RecognizedLine(text: l.text, x: l.x, y: l.y, width: l.width, height: l.height, confidence: l.confidence)
            v.slope = l.slope
            v.textBox = l.box.map { OCRTextBox(x: $0[0], y: l.y, width: $0[1], height: l.height) }
            return v
        }
        return ScreenArrangement.read(rec, aspect: Double(page.height) / Double(page.width), pixels: ScreenPixels(img))
    }

    /// Single column. Vision's tight boxes can make Latin capitals much shorter than
    /// the Japanese instructions next to them, even with the same point size.
    private func mixedRows(_ samples: [(String, Double, Double)]) -> ScreenArrangement.Result {
        let lines = samples.enumerated().map { index, sample in
            let (text, height, em) = sample
            return Line(text: text, x: 0.05, y: 1 - (90 + 140 * Double(index) + height) / 1400,
                        width: ScreenArrangement.units(text) * em / 1200, height: height / 1400,
                        confidence: 1, slope: 0)
        }
        return arrange(Page(width: 1200, height: 1400, lines: lines))
    }

    func testShortControlLabelsAreNotLyrics() throws {
        let controls = ["Sign in", "SETTINGS", "Notifications", "Privacy", "Help"]
        let samples = [("ご利用案内", 54.0, 54.0)] + controls.map { ($0, 32.0, 44.0) } + [("予約を確認してください。", 42.0, 44.0)]
        let result = mixedRows(samples)
        XCTAssertEqual(result.page, .plain)
        let column = Array(result.rows.joined())
        XCTAssertEqual(column.map(\.text), samples.map { $0.0 })
        let top = try XCTUnwrap(column.first)
        XCTAssertTrue(top.heading && top.bold)
        for item in column {
            XCTAssertFalse(item.stanza)
            XCTAssertEqual(item.edge, .left)
            XCTAssertEqual(item.line, top.line, accuracy: 0.001)
        }
        XCTAssertTrue(column.dropFirst().allSatisfy { !$0.heading && !$0.bold })
    }

    func testShortSwitchAndNavigationMenuKeepsOneLeftEdge() throws {
        let rows: [(String, Double, Double)] = [
            ("操作メニュー", 55, 56), ("次へ", 45, 48), ("GO", 41, 48),
            ("ON", 43, 48), ("OFF", 43, 48), ("Track order", 44, 48),
            ("Refund・キャンセルについて", 43, 48), ("ID A102", 37, 48)
        ]
        let result = mixedRows(rows)
        XCTAssertEqual(result.page, .plain)
        let column = Array(result.rows.joined())
        XCTAssertEqual(column.map(\.text), rows.map { $0.0 })
        let first = try XCTUnwrap(column.first)
        XCTAssertTrue(first.heading && first.bold)
        for item in column {
            XCTAssertEqual(item.edge, .left)
            XCTAssertEqual(item.line, first.line, accuracy: 0.001)
            XCTAssertFalse(item.stanza)
        }
        XCTAssertFalse(ScreenLabels.isControlList(["GO", "Go", "go", "ON", "on", "On"]))
        XCTAssertFalse(ScreenLabels.isControlList(["Go home", "Always on", "Turn off", "Go on", "Go", "Home"]))
    }

    func testRepeatedWordDoesNotTurnVerseIntoAMenu() {
        let verse = ["Home", "Along the road", "Home", "Beneath the moon", "Home", "Beyond the hill", "Home"]
        let result = mixedRows(verse.map { ($0, 40.0, 43.0) })
        XCTAssertEqual(result.page, .lyrics)
        XCTAssertEqual(result.rows.joined().map(\.text), verse)
    }

    func testJapaneseSentencesBetweenLatinRowsAreNotHeadings() throws {
        let entries: [(String, Double, Double)] = [
            ("ご予約の詳細", 54, 55), ("Breakfast included", 32, 44),
            ("朝食は7時からです。", 42, 44), ("Room information", 32, 45),
            ("Free cancellation", 32, 43), ("前日の18時まで変更できます。", 42, 44)
        ]
        let result = mixedRows(entries)
        let column = Array(result.rows.joined())
        XCTAssertEqual(column.map(\.text), entries.map { $0.0 })
        XCTAssertTrue(try XCTUnwrap(column.first).heading)
        for item in column.dropFirst() {
            XCTAssertFalse(item.heading, item.text)
            XCTAssertFalse(item.bold, item.text)
        }
    }

    /// Rework #1: top row of page >= 1.2x body height must always be bold heading.
    func testRework01TopRowTitlesAreAlwaysHeadingAndBold() throws {
        let pages = try loadPages()
        let cases = [
            "products_02_alt_en_dark",
            "reviews_02_alt_ja_dark",
            "stats_01_std_en",
            "stats_02_alt_zh_dark",
            "checklist_02_alt_ko_dark",
            "form_02_alt_ko_dark",
            "calendar_01_std_ja"
        ]
        for name in cases {
            let page = try XCTUnwrap(pages[name], name)
            let result = arrange(page, pixels: nil)
            let top = try XCTUnwrap(result.rows.first?.first, name)
            XCTAssertTrue(top.heading, "Top title must be heading on \(name): \(top.text)")
            XCTAssertTrue(top.bold, "Top title must be bold on \(name): \(top.text)")
        }
    }

    /// Rework #2: ordinary labels must not be marked bold solely due to higher CJK stroke density.
    func testRework02OrdinaryLabelsAreNotFalseBold() throws {
        let fixturesRoot = Self.fixturesDir.deletingLastPathComponent()
        let v1Pages = try JSONDecoder().decode([String: V1Page].self, from: Data(contentsOf: fixturesRoot.appendingPathComponent("screens-v1/pages.json")))

        let settingsPage = try XCTUnwrap(v1Pages["设置页"])
        let settingsRes = try arrangeV1(settingsPage, imageURL: fixturesRoot.appendingPathComponent(settingsPage.image ?? "设置页"))
        let settingsItems = Array(settingsRes.rows.joined())
        XCTAssertTrue(settingsItems.first(where: { $0.text == "設定" })?.heading == true)
        for label in ["電話番号", "言語", "プロフィール", "メールアドレス", "キャッシュ"] {
            let item = try XCTUnwrap(settingsItems.first(where: { $0.text == label }), label)
            XCTAssertFalse(item.bold, "Settings label must not be bold: \(label)")
            XCTAssertFalse(item.heading, "Settings label must not be heading: \(label)")
        }

        let menuPage = try XCTUnwrap(v1Pages["drawn-menu-ja"])
        let menuRes = try arrangeV1(menuPage, imageURL: fixturesRoot.appendingPathComponent(menuPage.image ?? "drawn-menu-ja"))
        let menuItems = Array(menuRes.rows.joined())
        XCTAssertEqual(menuRes.page, .menu)
        let rows = menuRes.rows.map { $0.map(\.text) }
        XCTAssertTrue(rows.contains(["炭火焼きチキンと彩り野菜の玄米弁当 / Garden Rice Box"]))
        let note = try XCTUnwrap(menuItems.first { $0.text.hasPrefix("香味だれ") })
        XCTAssertTrue(note.far, "The small description must start a new paragraph")
        XCTAssertTrue(note.quiet, "Keep the secondary text distinct from the title")
        XCTAssertTrue(rows.contains(["本日のお会計で対象のお弁当を二つ注文すると、追加のお茶を一杯無料でお楽しみいただけます。"]))
        XCTAssertTrue(rows.contains(["数量", "2"]))
        XCTAssertTrue(rows.contains(["お飲み物 / Drinks", "選択必須"]))
        let prices = ["特別価格 1,350円", "通常料金 1,580円", "1,860円"]
        let priceRows = menuRes.rows.filter { row in row.contains { prices.contains($0.text) } }
        XCTAssertEqual(priceRows.map { $0.map(\.text) }, [[prices[0]], ["価格", prices[1]], [prices[2]]])
        XCTAssertTrue(priceRows.allSatisfy { $0.last?.edge == .right })
        XCTAssertEqual(Array(rows.suffix(5)), [["レモン茶 / Lemon Tea"], ["りんごソーダ / Apple Soda"],
                                              ["冷たい紅茶 / Iced Tea"], ["桃のジュース / Peach Juice"], ["注文内容を確認する"]])
        for label in ["数量", "価格"] {
            let item = try XCTUnwrap(menuItems.first(where: { $0.text == label }), label)
            XCTAssertFalse(item.bold, "Menu label must not be bold: \(label)")
            XCTAssertFalse(item.heading, "Menu label must not be heading: \(label)")
        }
    }

    /// Rework #3: photo text, corner badges, and left-aligned labels must not become pill buttons.
    func testRework03NonButtonsAreNotPillsAndTrueButtonsStayPills() throws {
        let fixturesRoot = Self.fixturesDir.deletingLastPathComponent()
        let v1Pages = try JSONDecoder().decode([String: V1Page].self, from: Data(contentsOf: fixturesRoot.appendingPathComponent("screens-v1/pages.json")))

        let loginPage = try XCTUnwrap(v1Pages["03-login-ja-en"])
        let loginRes = try arrangeV1(loginPage, imageURL: fixturesRoot.appendingPathComponent(loginPage.image ?? "03-login-ja-en"))
        let loginItems = Array(loginRes.rows.joined())
        XCTAssertFalse(loginItems.first(where: { $0.text.contains("最低文字数") })?.pill ?? true, "Left-aligned label must not be pill")
        XCTAssertTrue(loginItems.first(where: { $0.text == "ログイン" })?.pill == true, "Real login button must remain pill")

        let menuPage = try XCTUnwrap(v1Pages["drawn-menu-ja"])
        let menuRes = try arrangeV1(menuPage, imageURL: fixturesRoot.appendingPathComponent(menuPage.image ?? "drawn-menu-ja"))
        XCTAssertFalse(menuRes.rows.joined().first(where: { $0.text.contains("月舟キッチン") })?.pill ?? true, "Shop name on translucent navigation must not be pill")

        let formV1 = try XCTUnwrap(v1Pages["登录表单"])
        let formRes = try arrangeV1(formV1, imageURL: fixturesRoot.appendingPathComponent(formV1.image ?? "登录表单"))
        XCTAssertTrue(formRes.rows.joined().first(where: { $0.text == "登録する" })?.pill == true, "Primary submit button must remain pill")

        let privateDir = ScreenTestAssets.privatePages
        if FileManager.default.fileExists(atPath: privateDir.appendingPathComponent("pages.json").path) {
            let privPages = try JSONDecoder().decode([String: V1Page].self, from: Data(contentsOf: privateDir.appendingPathComponent("pages.json")))
            if let mcd = privPages["麦当劳"] {
                let res = try arrangeV1(mcd, imageURL: privateDir.appendingPathComponent(mcd.image ?? "麦当劳"))
                XCTAssertTrue(res.rows.joined().allSatisfy { !$0.pill }, "Photo overlay texts in 麦当劳 must not be pills")
            }
            if let steak = privPages["牛排店"] {
                let res = try arrangeV1(steak, imageURL: privateDir.appendingPathComponent(steak.image ?? "牛排店"))
                XCTAssertFalse(res.rows.joined().first(where: { $0.text.contains("期間限定") })?.pill ?? true, "Corner badge 期間限定 must not be pill")
            }
        }
    }

    /// Rework #4: article & mail paragraph spacing is 12pt (`far`), and lyric stanza breaks are 20pt (`stanza`) without hairlines.
    func testRework04ParagraphSpacingAndLyricsStanzaBreak() throws {
        let pages = try loadPages()

        let mail1 = arrange(try XCTUnwrap(pages["mail_01_std_en"]))
        let mail1Body = Array(mail1.rows.dropFirst(4).joined())
        XCTAssertTrue(mail1Body.allSatisfy(\.far), "All paragraphs in mail_01 body must have 12pt paragraph gap (far)")

        let mail2 = arrange(try XCTUnwrap(pages["mail_02_alt_ja_dark"]))
        let mail2Body = Array(mail2.rows.dropFirst(4).joined())
        XCTAssertTrue(mail2Body.allSatisfy(\.far), "All paragraphs in mail_02 body must have 12pt paragraph gap (far)")

        let mixed1 = arrange(try XCTUnwrap(pages["mixed_01_article_products_en"]))
        let mixed1Paras = mixed1.rows.joined().filter { $0.region == .article && $0.count >= 2 }
        XCTAssertGreaterThanOrEqual(mixed1Paras.count, 2)
        XCTAssertTrue(mixed1Paras.allSatisfy(\.far), "Paragraphs in mixed_01 article zone must have 12pt gap (far)")

        let lyrics2 = arrange(try XCTUnwrap(pages["lyrics_02_alt_en_dark"]))
        let stanzaLine = try XCTUnwrap(lyrics2.rows.joined().first(where: { $0.text.contains("Keep the compass") }))
        XCTAssertTrue(stanzaLine.stanza, "Second stanza start in lyrics_02 must be marked stanza")
        XCTAssertFalse(stanzaLine.section, "Lyrics stanza break must not draw a section hairline")
        XCTAssertFalse(stanzaLine.ruled, "Lyrics stanza break must not draw a hairline")

        let flat = lyrics2.rows.enumerated().flatMap { r, items in items.map { (r, $0) } }
        let flow = ScreenFlow(items: flat.map { r, t in
            .init(row: r, edge: t.edge, line: t.line, far: t.far, boxed: t.boxed, above: t.above, ruled: t.ruled,
                  heading: t.heading, section: t.section, stanza: t.stanza)
        }, page: lyrics2.page)
        let spacing = ScreenPlace.Page.lyrics.spacing(em: 15, leading: 4, scale: 1, paired: false)
        let placement = flow.place(width: 330, spacing: spacing, alignsBottoms: false, natural: flat.map { _ in 200 }) { _, _ in 20 }
        let stanzaIdx = try XCTUnwrap(flat.firstIndex(where: { $0.1.stanza }))
        let prevIdx = stanzaIdx - 1
        let gap = placement.frames[stanzaIdx].y - (placement.frames[prevIdx].y + placement.frames[prevIdx].height)
        XCTAssertEqual(gap, 20, accuracy: 0.5, "Lyrics stanza break must be 20pt")
        XCTAssertTrue(placement.rules.isEmpty, "Lyrics stanza break must not emit any hairline rule")
    }

    /// Rework #5: multi-column rows always align to the top of the first line (even when paired).
    func testRework05MultiColumnRowsTopAlignFirstLine() {
        let items: [ScreenFlow.Item] = [
            .init(row: 0, edge: .left, line: 0, far: false, boxed: false, above: nil, ruled: false),
            .init(row: 0, edge: .left, line: 0.25, far: false, boxed: false, above: nil, ruled: false)
        ]
        let flow = ScreenFlow(items: items, page: .steps)
        let spacing = ScreenPlace.Page.steps.spacing(em: 15, leading: 4, scale: 1, paired: true)
        let placement = flow.place(width: 330, spacing: spacing, alignsBottoms: false, natural: [60, 220]) { idx, _ in
            idx == 0 ? 36 : 96
        }
        XCTAssertEqual(placement.frames[0].y, placement.frames[1].y, accuracy: 0.01, "Short left column must top-align with multi-line right column")
    }

    /// Rework #6: paired list items keep marker in its own column once, with original & translation sharing one left edge.
    func testRework06PairedListPartsSeparateMarkerOnce() {
        let stepPlace = ScreenPlace(row: 2, edge: .left, line: 0, far: true, boxed: false, order: 2, page: .steps)
        let stepPiece = ScreenLayout.Piece(
            block: ReadingBlock(id: 3, text: "1. 将豆仓装到顶部环上", original: "1. Place the hopper firmly onto the top ring", place: stepPlace),
            text: "1. 将豆仓装到顶部环上",
            original: "1. Place the hopper firmly onto the top ring",
            place: stepPlace
        )
        let stepParts = stepPiece.pairedListParts(paired: true)
        XCTAssertEqual(stepParts?.marker, "1.")
        XCTAssertEqual(stepParts?.originalBody, "Place the hopper firmly onto the top ring")
        XCTAssertEqual(stepParts?.translatedBody, "将豆仓装到顶部环上")

        let checkPlace = ScreenPlace(row: 2, edge: .left, line: 0, far: false, boxed: false, order: 2, quiet: true, page: .checklist)
        let checkPiece = ScreenLayout.Piece(
            block: ReadingBlock(id: 3, text: "[X] 最终审核周会资料", original: "[X] 주간 회의 자료 최종 검토", place: checkPlace),
            text: "[X] 最终审核周会资料",
            original: "[X] 주간 회의 자료 최종 검토",
            place: checkPlace
        )
        let checkParts = checkPiece.pairedListParts(paired: true)
        XCTAssertEqual(checkParts?.marker, "[X]")
        XCTAssertEqual(checkParts?.originalBody, "주간 회의 자료 최종 검토")
        XCTAssertEqual(checkParts?.translatedBody, "最终审核周会资料")
    }

    /// Rework #7: rows with >= 5 columns hide original in paired mode, and English words never break mid-word.
    func testRework07FivePlusColumnsHideOriginalAndPreserveWholeEnglishWords() throws {
        let pages = try loadPages()
        let cal2 = arrange(try XCTUnwrap(pages["calendar_02_alt_en_dark"]))
        let flat = cal2.rows.enumerated().flatMap { r, items in items.map { (r, $0) } }
        let pieces = flat.enumerated().map { idx, item -> ScreenLayout.Piece in
            let (r, t) = item
            let place = ScreenPlace(row: r, edge: t.edge, line: t.line, far: t.far, boxed: t.boxed, order: idx, above: t.above, quiet: t.quiet, ruled: t.ruled, page: cal2.page)
            let orig: String? = t.text.rangeOfCharacter(from: .letters) != nil ? t.text : nil
            let tr = orig != nil ? "[英译中] \(t.text)" : t.text
            return ScreenLayout.Piece(block: ReadingBlock(id: idx + 1, text: tr, original: orig, place: place), text: tr, original: orig, place: place)
        }
        let layout = ScreenLayout(pieces: pieces)
        let sunny = try XCTUnwrap(layout.pieces.first(where: { $0.text.contains("Sunny") }))
        XCTAssertEqual(sunny.rowColumnCount, 6)
        XCTAssertFalse(sunny.showsOriginal(paired: true), "Rows with >= 5 columns must not show original in paired mode")
        let title = try XCTUnwrap(layout.pieces.first)
        XCTAssertEqual(title.rowColumnCount, 1)
        XCTAssertTrue(title.showsOriginal(paired: true), "Single-column title still shows original in paired mode")

        // Verify English words ("Sunny", "Cloudy", "Breezy", "Clear") never get a narrower frame than their unbroken word width.
        let singlePieces = flat.enumerated().map { idx, item -> ScreenLayout.Piece in
            let (r, t) = item
            let place = ScreenPlace(row: r, edge: t.edge, line: t.line, far: t.far, boxed: t.boxed, order: idx, above: t.above, quiet: t.quiet, ruled: t.ruled, page: cal2.page)
            return ScreenLayout.Piece(block: ReadingBlock(id: idx + 1, text: t.text, place: place), text: t.text, original: nil, place: place)
        }
        let singleLayout = ScreenLayout(pieces: singlePieces)
        let flow = singleLayout.flow(paired: false)
        let em = 15.0
        let natural = singlePieces.map { ScreenArrangement.units($0.text) * em * 1.08 + 1 }
        let spacing = ScreenPlace.Page.calendar.spacing(em: em, leading: 4, scale: 1, paired: false)
        for width in [260.0, 320.0, 366.0, 430.0] {
            let placement = flow.place(width: width, spacing: spacing, alignsBottoms: false, natural: natural) { _, _ in 20 }
            for (i, piece) in singlePieces.enumerated() where ["Sunny", "Cloudy", "Breezy", "Clear"].contains(piece.text) {
                let wordW = ScreenLayout.estimatedLatinWordUnits(piece.text) * em
                XCTAssertGreaterThanOrEqual(placement.frames[i].width + 0.6, min(natural[i], wordW),
                                            "\(piece.text) frame too narrow at width=\(width)")
            }
        }
    }

    /// Rework #8: secondary/quiet text with no original stays grey in paired mode.
    func testRework08UntranslatedQuietTextStaysGreyWhenPaired() throws {
        let pages = try loadPages()
        let imgV2Dir = ScreenTestAssets.root.appendingPathComponent("img-v2")
        let check1ImgURL = imgV2Dir.appendingPathComponent("checklist_01_std_zh.png")
        let check1Pixels: ScreenPixels? = FileManager.default.fileExists(atPath: check1ImgURL.path)
            ? ScreenPixels(try loadImage(check1ImgURL)) : nil
        let check1 = arrange(try XCTUnwrap(pages["checklist_01_std_zh"]), pixels: check1Pixels)
        let doneItem = try XCTUnwrap(check1.rows.joined().first(where: { $0.text.contains("护照") }))
        XCTAssertTrue(doneItem.quiet, "Checked checklist item must be quiet")
        let donePlace = ScreenPlace(row: 2, edge: doneItem.edge, line: doneItem.line, far: doneItem.far, boxed: false, order: 2, quiet: doneItem.quiet, page: .checklist)
        let donePiece = ScreenLayout.Piece(block: ReadingBlock(id: 3, text: doneItem.text, original: nil, place: donePlace), text: doneItem.text, original: nil, place: donePlace)
        XCTAssertTrue(donePiece.rendersQuiet(paired: true), "Untranslated quiet checklist item must stay grey in paired mode")
        if check1Pixels != nil {
            let progress = try XCTUnwrap(check1.rows.joined().first(where: { $0.text.contains("已完成") }))
            XCTAssertTrue(progress.quiet, "Grey progress line must be quiet with image pixels")
            let progPlace = ScreenPlace(row: 1, edge: progress.edge, line: progress.line, far: progress.far, boxed: false, order: 1, quiet: progress.quiet, page: .checklist)
            let progPiece = ScreenLayout.Piece(block: ReadingBlock(id: 2, text: progress.text, original: nil, place: progPlace), text: progress.text, original: nil, place: progPlace)
            XCTAssertTrue(progPiece.rendersQuiet(paired: true), "已完成 2/5 项 without original must stay grey when paired")
        }

        let prod1 = arrange(try XCTUnwrap(pages["products_01_std_zh"]))
        let spec = try XCTUnwrap(prod1.rows.joined().first(where: { $0.text.contains("象牙白") }))
        XCTAssertTrue(spec.quiet)
        let specPlace = ScreenPlace(row: 2, edge: spec.edge, line: spec.line, far: spec.far, boxed: false, order: 2, quiet: spec.quiet, page: .products)
        let specPiece = ScreenLayout.Piece(block: ReadingBlock(id: 3, text: spec.text, original: nil, place: specPlace), text: spec.text, original: nil, place: specPlace)
        XCTAssertTrue(specPiece.rendersQuiet(paired: true), "Untranslated product specs must stay grey in paired mode")

        // When an original IS shown above quiet text, the translation adopts primary ink to contrast with grey original.
        let pairedSpec = ScreenLayout.Piece(block: ReadingBlock(id: 4, text: "象牙白", original: "Ivory", place: specPlace), text: "象牙白", original: "Ivory", place: specPlace)
        XCTAssertTrue(pairedSpec.showsOriginal(paired: true))
        XCTAssertFalse(pairedSpec.rendersQuiet(paired: true))
    }

    /// Rework #9: ticket origin -> destination row always draws a grey centered arrow.
    func testRework09TicketHasGreyCenteredArrow() throws {
        let pages = try loadPages()
        for (name, from, to) in [("ticket_01_std_en", "HND", "SFO"), ("ticket_02_alt_ja_dark", "東京", "京都")] {
            let res = arrange(try XCTUnwrap(pages[name]))
            XCTAssertEqual(res.page, .ticket)
            let routeRow = try XCTUnwrap(res.rows.first(where: { $0.first?.text == from && $0.last?.text == to }), name)
            XCTAssertEqual(routeRow.count, 3, "Route row on \(name) must contain origin, arrow, destination")
            let arrow = routeRow[1]
            XCTAssertEqual(arrow.text, "→")
            XCTAssertEqual(arrow.edge, .center)
            XCTAssertTrue(arrow.quiet, "Ticket arrow must be grey (quiet)")
            XCTAssertFalse(arrow.bold, "Ticket arrow must not be bold")
            XCTAssertTrue(arrow.codeVerbatim, "Ticket arrow must stay verbatim")
        }
    }

    /// Rework #10: stats KPI numbers (including bpm) and captions align centered on the same column axis.
    func testRework10StatsMetricsAlignCenteredWithCaptions() throws {
        let pages = try loadPages()
        let stats1 = arrange(try XCTUnwrap(pages["stats_01_std_en"]))
        XCTAssertEqual(stats1.page, .stats)
        let all = Array(stats1.rows.joined())
        let cal = try XCTUnwrap(all.first(where: { $0.text == "1,840" }))
        let calLabel = try XCTUnwrap(all.first(where: { $0.text == "Active kcal" }))
        let goal = try XCTUnwrap(all.first(where: { $0.text == "94%" }))
        let bpm = try XCTUnwrap(all.first(where: { $0.text == "62 bpm" }))
        let hrLabel = try XCTUnwrap(all.first(where: { $0.text == "Resting HR" }))

        XCTAssertTrue(cal.bold && bpm.bold && goal.bold, "All stats metric numbers must be bold")
        XCTAssertEqual(cal.edge, .center, "1,840 must be centered, not right-aligned")
        XCTAssertEqual(calLabel.edge, .center)
        XCTAssertEqual(cal.line, calLabel.line, accuracy: 0.005, "1,840 and Active kcal must share the exact column center")
        XCTAssertEqual(cal.line, goal.line, accuracy: 0.005, "Lower and upper KPI columns must share the same column center")
        XCTAssertEqual(bpm.edge, .center)
        XCTAssertEqual(bpm.line, hrLabel.line, accuracy: 0.005)
    }

    /// Rework #11: every line inside a code block uses monospaced font.
    func testRework11AllCodeBlockLinesAreMonospaced() throws {
        let pages = try loadPages()
        let code1 = arrange(try XCTUnwrap(pages["code_01_std_en"]))
        XCTAssertEqual(code1.page, .code)
        let forLoop = try XCTUnwrap(code1.rows.joined().first(where: { $0.text.contains("for attempt") }))
        XCTAssertTrue(forLoop.monospaced, "for attempt line must be monospaced")
        XCTAssertTrue(forLoop.codeVerbatim, "for attempt line must stay codeVerbatim")
        // Every row after the filename header ("retry.swift") belongs to the code block.
        let bodyLines = Array(code1.rows.dropFirst().joined())
        XCTAssertGreaterThanOrEqual(bodyLines.count, 7)
        for line in bodyLines {
            XCTAssertTrue(line.monospaced, "Code block line must be monospaced: \(line.text)")
            if !ScreenPages.isCodeCommentLine(line.text) {
                XCTAssertTrue(line.codeVerbatim, "Non-comment code line must be codeVerbatim: \(line.text)")
            }
        }
    }

    /// Rework #12: checklist normalizes leading OCR-misread "V", "v", "レ" to "✓".
    func testRework12ChecklistNormalizesMisreadCheckmarks() throws {
        let pages = try loadPages()
        let check1 = arrange(try XCTUnwrap(pages["checklist_01_std_zh"]))
        XCTAssertEqual(check1.page, .checklist)
        let items = Array(check1.rows.joined())
        let passport = try XCTUnwrap(items.first(where: { $0.text.contains("护照") }))
        let roaming = try XCTUnwrap(items.first(where: { $0.text.contains("国际漫游") }))
        XCTAssertTrue(passport.text.hasPrefix("✓ "), "Leading V must be normalized to ✓ : \(passport.text)")
        XCTAssertTrue(roaming.text.hasPrefix("✓ "), "Leading V must be normalized to ✓ : \(roaming.text)")
        XCTAssertTrue(passport.quiet && roaming.quiet)
        XCTAssertEqual(ScreenLayout.listParts(of: passport.text)?.marker, "✓")
        XCTAssertEqual(ScreenLayout.listParts(of: passport.text)?.checked, true)

        // Synthetic check for lowercase "v" and katakana "レ".
        let synthetic = [
            RecognizedLine(text: "買い物リスト", x: 0.05, y: 0.85, width: 0.4, height: 0.032, confidence: 1),
            RecognizedLine(text: "v 牛乳を買う", x: 0.05, y: 0.76, width: 0.4, height: 0.022, confidence: 1),
            RecognizedLine(text: "レ パンを買う", x: 0.05, y: 0.70, width: 0.4, height: 0.022, confidence: 1),
            RecognizedLine(text: "☐ 卵を買う", x: 0.05, y: 0.64, width: 0.4, height: 0.022, confidence: 1),
            RecognizedLine(text: "☐ バターを買う", x: 0.05, y: 0.58, width: 0.4, height: 0.022, confidence: 1)
        ]
        let synthRes = ScreenArrangement.read(synthetic, aspect: 2.17, pixels: nil)
        XCTAssertEqual(synthRes.page, .checklist)
        let synthTexts = synthRes.rows.joined().map(\.text)
        XCTAssertTrue(synthTexts.contains("✓ 牛乳を買う"), "Lowercase v must become ✓")
        XCTAssertTrue(synthTexts.contains("✓ パンを買う"), "Katakana レ must become ✓")
    }
}

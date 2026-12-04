import XCTest
import CoreGraphics
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 2.3: 识图 lifts the source text off the picture instead of covering it
/// with a box, lets a longer translation run on into empty background, and
/// every translation asks the model for as little thinking as it allows.
final class Release230Tests: XCTestCase {
    /// A picture drawn by `paint` in a top-left coordinate space.
    private func pixels(width: Int = 400, height: Int = 200,
                        _ paint: (CGContext) -> Void) throws -> ImageOverlayPalette.Pixels {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
        paint(context)
        return try XCTUnwrap(ImageOverlayPalette.Pixels(image: try XCTUnwrap(context.makeImage())))
    }

    /// Glyph-like bars inside `rect` (top-left pixels).
    private func glyphs(_ context: CGContext, in rect: CGRect, color: CGColor) {
        context.setFillColor(color)
        var x = rect.minX
        while x + 4 <= rect.maxX {
            context.fill(CGRect(x: x, y: rect.minY + 2, width: 3, height: rect.height - 4))
            context.fill(CGRect(x: x, y: rect.midY - 1, width: 8, height: 2))
            x += 11
        }
    }

    /// Normalised Vision box for a top-left pixel rectangle.
    private func box(_ rect: CGRect, width: Double = 400, height: Double = 200) -> OCRTextBox {
        OCRTextBox(x: rect.minX / width, y: 1 - rect.maxY / height, width: rect.width / width, height: rect.height / height)
    }

    private func patchColor(_ result: ImageTextEraser.Result, x: Int, y: Int) -> (Int, Int, Int, Int) {
        let o = (y * result.width + x) * 4
        return (Int(result.patch[o]), Int(result.patch[o + 1]), Int(result.patch[o + 2]), Int(result.patch[o + 3]))
    }

    func testTextOnAFlatBackgroundIsLiftedToThatExactColour() throws {
        let text = CGRect(x: 40, y: 60, width: 200, height: 30)
        let picture = try pixels { context in
            context.setFillColor(CGColor(srgbRed: 0.12, green: 0.23, blue: 0.54, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
            glyphs(context, in: text, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        }
        let result = ImageTextEraser.erase(picture, regions: [.init(box: box(text), line: 30.0 / 200, vertical: false)])
        let surface = try XCTUnwrap(result.surfaces[0])
        XCTAssertEqual(surface.fill, .flat)
        XCTAssertFalse(surface.busy)
        XCTAssertGreaterThan(result.erasedPixels, 1_000)
        // A former stroke now has the navy of the background.
        let stroke = patchColor(result, x: 41, y: 75)
        XCTAssertEqual(stroke.3, 255)
        XCTAssertLessThanOrEqual(abs(stroke.0 - 31) + abs(stroke.1 - 59) + abs(stroke.2 - 138), 6)
        XCTAssertEqual(surface.ink.red, 1, accuracy: 0.05)
        // Far from the text nothing changes.
        XCTAssertEqual(patchColor(result, x: 350, y: 180).3, 0)
        XCTAssertNotNil(result.image())
    }

    func testAGradientComesBackAsAGradient() throws {
        let text = CGRect(x: 60, y: 80, width: 260, height: 32)
        let picture = try pixels { context in
            for x in 0..<400 {
                let t = CGFloat(x) / 399
                context.setFillColor(CGColor(srgbRed: 0.2 + 0.6 * t, green: 0.4, blue: 0.8 - 0.6 * t, alpha: 1))
                context.fill(CGRect(x: x, y: 0, width: 1, height: 200))
            }
            glyphs(context, in: text, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        }
        let result = ImageTextEraser.erase(picture, regions: [.init(box: box(text), line: 32.0 / 200, vertical: false)])
        XCTAssertEqual(result.surfaces[0]?.fill, .gradient)
        for x in [61, 160, 280] {
            let filled = patchColor(result, x: x, y: 96)
            XCTAssertEqual(filled.3, 255, "x \(x) was a stroke")
            let t = Double(x) / 399
            XCTAssertEqual(Double(filled.0), (0.2 + 0.6 * t) * 255, accuracy: 10, "red at \(x)")
            XCTAssertEqual(Double(filled.2), (0.8 - 0.6 * t) * 255, accuracy: 10, "blue at \(x)")
        }
    }

    func testAPhotoGetsABlendAndAHalo() throws {
        let text = CGRect(x: 80, y: 70, width: 220, height: 36)
        var seed: UInt64 = 7
        func next() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 40) / CGFloat(1 << 24) }
        let picture = try pixels { context in
            for y in stride(from: 0, to: 200, by: 4) {
                for x in stride(from: 0, to: 400, by: 4) {
                    context.setFillColor(CGColor(srgbRed: 0.3 + 0.5 * next(), green: 0.3 + 0.5 * next(), blue: 0.2 + 0.4 * next(), alpha: 1))
                    context.fill(CGRect(x: x, y: y, width: 4, height: 4))
                }
            }
            glyphs(context, in: text, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        }
        let result = ImageTextEraser.erase(picture, regions: [.init(box: box(text), line: 36.0 / 200, vertical: false)])
        let surface = try XCTUnwrap(result.surfaces[0])
        XCTAssertEqual(surface.fill, .blended)
        XCTAssertTrue(surface.busy, "Text on a photo gets an outline to stay readable")
        // The white strokes are gone: what replaces them is the photo's colour range.
        let filled = patchColor(result, x: 81, y: 88)
        XCTAssertEqual(filled.3, 255)
        XCTAssertLessThan(min(filled.0, filled.1, filled.2), 220)
    }

    func testANeighbouringLineIsNeitherErasedNorBorrowed() throws {
        let first = CGRect(x: 30, y: 40, width: 160, height: 26), second = CGRect(x: 30, y: 76, width: 160, height: 26)
        let picture = try pixels { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
            glyphs(context, in: first, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            glyphs(context, in: second, color: CGColor(srgbRed: 0.8, green: 0, blue: 0, alpha: 1))
        }
        let result = ImageTextEraser.erase(picture, regions: [.init(box: box(first), line: 26.0 / 200, vertical: false)])
        // The first line is white again; the second keeps its red strokes.
        let lifted = patchColor(result, x: 31, y: 53)
        XCTAssertEqual(lifted.3, 255); XCTAssertGreaterThan(min(lifted.0, lifted.1, lifted.2), 245)
        XCTAssertEqual(patchColor(result, x: 31, y: 92).3, 0)
    }

    func testRoomStopsAtTheNextLineAndAtAnIcon() throws {
        let label = CGRect(x: 20, y: 40, width: 80, height: 24)
        let value = CGRect(x: 300, y: 40, width: 80, height: 24)
        let white = ThemeRGB.hex(0xFFFFFF)
        let picture = try pixels { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        }
        let sources = [ImageOverlayRoom.Source(box: box(label), line: 24.0 / 200, alignment: .leading, vertical: false, background: white),
                       ImageOverlayRoom.Source(box: box(value), line: 24.0 / 200, alignment: .trailing, vertical: false, background: white)]
        let rooms = ImageOverlayRoom.rooms(for: sources, pixels: picture)
        // The label may run right, short of the value; the value may run left, short of the label.
        XCTAssertGreaterThan(rooms[0].right * 400, 120)
        XCTAssertLessThan(100 + rooms[0].right * 400, 300)
        XCTAssertGreaterThan(rooms[1].left * 400, 120)
        XCTAssertEqual(rooms[0].left, 0); XCTAssertEqual(rooms[1].right, 0)

        // An icon right of the label stops it there.
        let blocked = try pixels { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
            context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1)); context.fill(CGRect(x: 150, y: 40, width: 24, height: 24))
        }
        let room = ImageOverlayRoom.room(for: 0, in: [sources[0]], pixels: blocked)
        XCTAssertLessThanOrEqual(100 + room.right * 400, 151)
        // Nothing below: up to two more lines.
        XCTAssertGreaterThan(room.down * 200, 24)
        XCTAssertLessThanOrEqual(room.down * 200, 24 * 1.3 * 2 + 0.5)
        // Vertical columns stay in their box.
        var column = sources[0]; column.vertical = true
        XCTAssertEqual(ImageOverlayRoom.room(for: 0, in: [column], pixels: picture), .none)
    }

    func testTextTheTranslationCopiesKeepsItsPixels() throws {
        let price = CGRect(x: 40, y: 60, width: 90, height: 28), name = CGRect(x: 40, y: 120, width: 160, height: 28)
        let picture = try pixels { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
            glyphs(context, in: price, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            glyphs(context, in: name, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        }
        let items = [
            ImageTranslationLayout.Item(blockID: 1, cell: 0, text: "¥ 450", original: "¥450", box: box(price), vertical: false, heading: false,
                                        lineHeight: 28.0 / 200),
            ImageTranslationLayout.Item(blockID: 2, cell: 0, text: "早餐菜单", original: "Breakfast menu", box: box(name), vertical: false,
                                        heading: false, lineHeight: 28.0 / 200)]
        let scene = ImageOverlayScene.prepare(pixels: picture, items: items)
        XCTAssertEqual(scene.unchanged, [true, false])
        XCTAssertNil(scene.surfaces[0]); XCTAssertNotNil(scene.surfaces[1])
        let patch = try XCTUnwrap(scene.patch)
        XCTAssertEqual(patch.width, 400)
        // Without pixels nothing is lifted and nothing grows.
        let bare = ImageOverlayScene.prepare(pixels: nil, items: items)
        XCTAssertNil(bare.patch); XCTAssertEqual(bare.rooms, [.none, .none])
    }

    func testEveryTranslationAsksForTheLeastThinking() {
        func body(_ provider: AIProvider, model: String, style: APIStyle, mode: TranslationMode) -> [String: Any] {
            var settings = AppSettings(); settings.provider = provider; settings.mode = mode
            settings.configuration.model = model; settings.configuration.style = style
            var body: [String: Any] = ["model": model]
            APIClient.applyReasoning(to: &body, settings: settings, configuration: settings.configuration, model: model)
            return body
        }
        for mode in [TranslationMode.quick, .professional] {
            XCTAssertEqual(body(.openAI, model: "gpt-6.1-sol", style: .responses, mode: mode)["reasoning"] as? [String: String], ["effort": "low"])
            XCTAssertEqual(body(.claude, model: "claude-opus-5-5", style: .anthropicMessages, mode: mode)["output_config"] as? [String: String], ["effort": "low"])
            XCTAssertEqual(body(.gemini, model: "gemini-3.8-flash", style: .chatCompletions, mode: mode)["reasoning_effort"] as? String, "minimal")
            XCTAssertEqual((body(.deepSeek, model: "deepseek-flash", style: .chatCompletions, mode: mode)["thinking"] as? [String: String])?["type"], "disabled")
        }
        // 看图讲解 keeps the model's own depth (DeepSeek: low).
        XCTAssertNil(body(.openAI, model: "gpt-6.1-sol", style: .responses, mode: .visual)["reasoning"])
        XCTAssertNil(body(.claude, model: "claude-opus-5-5", style: .anthropicMessages, mode: .visual)["output_config"])
        XCTAssertEqual(body(.deepSeek, model: "deepseek-flash", style: .chatCompletions, mode: .visual)["reasoning_effort"] as? String, "low")
    }

    func testAnOverlayRequestAsksForTranslationsThatFitThePicture() throws {
        var settings = AppSettings(); settings.mode = .quick
        let blocks = [ReadingBlock(id: 1, text: "Save", sourceBox: .init(x: 0.1, y: 0.5, width: 0.2, height: 0.04))]
        let plain = try TranslationCache.key(text: "Save", settings: settings, apiKey: "k", readingBlocks: blocks, fromImageText: true)
        settings.imageOverlay = true
        let overlay = try TranslationCache.key(text: "Save", settings: settings, apiKey: "k", readingBlocks: blocks, fromImageText: true)
        XCTAssertNotEqual(plain, overlay, "A cached plain translation is not reused for the picture")
        XCTAssertTrue(NumberedLines.overlayInstructions.contains("about as long as its source"))
    }

    /// A box that reaches past its card: the card's edge and what lies
    /// beyond it stay as they were, and the fill keeps the card's colour.
    func testACardEdgeTheBoxReachesIntoStays() throws {
        let text = CGRect(x: 40, y: 60, width: 200, height: 40)
        let picture = try pixels { context in
            context.setFillColor(CGColor(srgbRed: 0.05, green: 0.08, blue: 0.3, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
            context.setFillColor(CGColor(srgbRed: 0.95, green: 0.9, blue: 0.82, alpha: 1)); context.fill(CGRect(x: 20, y: 40, width: 300, height: 56))
            context.setFillColor(CGColor(srgbRed: 0.5, green: 0.3, blue: 0.2, alpha: 1)); context.fill(CGRect(x: 20, y: 94, width: 300, height: 2))
            glyphs(context, in: CGRect(x: 44, y: 62, width: 190, height: 26), color: CGColor(srgbRed: 0.1, green: 0.05, blue: 0.05, alpha: 1))
        }
        // Vision's box runs 4 pixels past the card's bottom edge.
        let result = ImageTextEraser.erase(picture, regions: [.init(box: box(text), line: 40.0 / 200, vertical: false)])
        let surface = try XCTUnwrap(result.surfaces[0])
        // A stroke became cream.
        let stroke = patchColor(result, x: 45, y: 75)
        XCTAssertEqual(stroke.3, 255)
        XCTAssertGreaterThan(min(stroke.0, stroke.1), 200)
        // The edge line and the navy below it are not painted over.
        for x in [30, 150, 300] {
            XCTAssertEqual(patchColor(result, x: x, y: 95).3, 0, "edge at \(x)")
            XCTAssertEqual(patchColor(result, x: x, y: 99).3, 0, "beyond the card at \(x)")
        }
        XCTAssertGreaterThan(surface.background.red, 0.85)
    }

    /// Thicker strokes weigh more, whatever their share of the box.
    func testBoldStrokesWeighMore() throws {
        func weight(bar: CGFloat) throws -> Double {
            let text = CGRect(x: 40, y: 60, width: 220, height: 36)
            let picture = try pixels { context in
                context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
                context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
                var x = text.minX + 2
                while x + bar <= text.maxX - 2 {
                    context.fill(CGRect(x: x, y: text.minY + 4, width: bar, height: text.height - 8)); x += bar * 4
                }
            }
            let result = ImageTextEraser.erase(picture, regions: [.init(box: box(text), line: 36.0 / 200, vertical: false)])
            return try XCTUnwrap(result.surfaces[0]).weight
        }
        let regular = try weight(bar: 2), bold = try weight(bar: 5)
        XCTAssertGreaterThan(bold, regular * 1.6)
        XCTAssertLessThan(regular, 0.105)
        XCTAssertGreaterThan(bold, 0.105)
    }

    /// Against the letters' own height a label weighs the same in a tall box
    /// (a button's) as in a snug one; against the box it looked lighter, and
    /// the bold "Add to cart" came out regular.
    func testLetterWeightIgnoresATallBox() throws {
        func weights(boxHeight: CGFloat) throws -> (box: Double, letters: Double) {
            let letters = CGRect(x: 40, y: 80, width: 220, height: 22)
            let text = CGRect(x: 40, y: letters.midY - boxHeight / 2, width: 220, height: boxHeight)
            let picture = try pixels { context in
                context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
                context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
                var x = letters.minX + 2
                while x + 4 <= letters.maxX - 2 { context.fill(CGRect(x: x, y: letters.minY, width: 4, height: letters.height)); x += 16 }
            }
            let result = ImageTextEraser.erase(picture, regions: [.init(box: box(text), line: Double(boxHeight) / 200, vertical: false)])
            let surface = try XCTUnwrap(result.surfaces[0])
            return (surface.weight, surface.letterWeight)
        }
        let snug = try weights(boxHeight: 24), tall = try weights(boxHeight: 38)
        XCTAssertLessThan(tall.box, snug.box * 0.75)
        XCTAssertEqual(tall.letters, snug.letters, accuracy: snug.letters * 0.1)
        XCTAssertGreaterThan(tall.letters, 0.15)
    }
}

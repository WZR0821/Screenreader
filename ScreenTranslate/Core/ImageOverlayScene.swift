import Foundation
import CoreGraphics

/// 2.3: what 识图 reads from the picture before it draws a translation on it:
/// the source text lifted off the background (`ImageTextEraser`), the colour
/// and weight of each line, and the empty background each translation may
/// run on into (`ImageOverlayRoom`). Computed once per picture and result,
/// off the main thread; drawing never touches the pixels.
struct ImageOverlayScene: @unchecked Sendable {
    /// The erased strokes, transparent elsewhere, the size of the pixels read.
    var patch: CGImage?
    /// One per item.
    var surfaces: [ImageTextEraser.Surface?]
    var rooms: [ImageOverlayRoom.Room]
    /// The source line is set heavier than most text in the picture.
    var bold: [Bool]
    /// The translation is the source itself (a number, a name): the picture
    /// keeps its own pixels there and nothing is drawn.
    var unchanged: [Bool]

    static let empty = ImageOverlayScene(patch: nil, surfaces: [], rooms: [], bold: [], unchanged: [])

    var isEmpty: Bool { surfaces.isEmpty }

    static func prepare(pixels: ImageOverlayPalette.Pixels?, items: [ImageTranslationLayout.Item]) -> ImageOverlayScene {
        guard !items.isEmpty else { return .empty }
        let unchanged = items.map { Self.isUnchanged($0) }
        // Until the picture has been read, each translation keeps to its box
        // on a tile of the system colour, as before 2.3.
        guard let pixels else {
            return .init(patch: nil, surfaces: items.map { _ in nil }, rooms: items.map { _ in .none },
                         bold: items.map(\.heading), unchanged: unchanged)
        }
        // Text that stays as it is keeps its pixels: only the rest is lifted.
        let erasing = items.indices.filter { !unchanged[$0] }
        let erased = ImageTextEraser.erase(pixels, regions: erasing.map {
            .init(box: items[$0].box, line: items[$0].lineHeight, vertical: items[$0].vertical)
        })
        var surfaces = [ImageTextEraser.Surface?](repeating: nil, count: items.count)
        for (offset, index) in erasing.enumerated() { surfaces[index] = erased.surfaces[offset] }
        let sources = items.indices.map { index in
            ImageOverlayRoom.Source(box: items[index].box, line: items[index].lineHeight, alignment: items[index].alignment,
                                    vertical: items[index].vertical, background: surfaces[index]?.background)
        }
        // Weight: stroke thickness against the line, compared with the rest
        // of this picture (a short round word covers more of its box without
        // being any bolder).
        // Heavier than most text in this picture, or plainly heavy. Stroke
        // widths of regular and semibold type overlap from one screen to the
        // next, so a line is only set bold when it clearly stands out.
        // Measured twice, against the recognised box and against the letters'
        // own height: each catches bold type the other misses (a button's
        // box runs past its label; a mixed-script title fills its box). On
        // the 18 lab pictures the second set some 35 bold lines right that
        // the first missed, and one small grey line wrongly.
        func calls(_ measure: (ImageTextEraser.Surface) -> Double) -> [Bool] {
            let weights = surfaces.compactMap { $0.map(measure) }.filter { $0 > 0 }.sorted()
            let median = weights.isEmpty ? 0 : weights[weights.count / 2]
            // A heading is bold unless its strokes are plainly regular: a larger
            // title in regular type stays regular, and a short row of a list that
            // reading the layout took for a heading is not made heavier.
            return items.indices.map { index in
                let weight = surfaces[index].map(measure) ?? 0
                let heading = items[index].heading && (weight == 0 || weights.count < 3 || weight >= median * 1.12)
                return heading || weight >= 0.15 || (weights.count >= 3 && weight >= 0.09 && weight > median * 1.35)
            }
        }
        let byBox = calls(\.weight), byLetters = calls(\.letterWeight)
        let bold = items.indices.map { byBox[$0] || byLetters[$0] }
        return .init(patch: erased.image(), surfaces: surfaces, rooms: ImageOverlayRoom.rooms(for: sources, pixels: pixels),
                     bold: bold, unchanged: unchanged)
    }

    /// Numbers, prices, handles and names the translation copies unchanged.
    static func isUnchanged(_ item: ImageTranslationLayout.Item) -> Bool {
        func folded(_ text: String) -> String {
            text.components(separatedBy: .whitespacesAndNewlines).joined().lowercased()
        }
        let text = folded(item.text)
        return !text.isEmpty && text == folded(item.original)
    }
}

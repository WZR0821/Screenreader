import Foundation

/// 2.3: where a translation may run on past its source box. A longer
/// translation used to shrink inside the box down to 11 points and then end
/// in "•••"; manga translators instead let the text grow into the empty
/// background around it. This finds that empty background: to the side the
/// line is aligned away from, then downwards, stopping at other text, at
/// anything that is not the line's own background (an icon, a card edge, a
/// photo) and at the picture's margin.
enum ImageOverlayRoom {
    /// Extra room in normalised units of the picture, measured from the
    /// source box.
    struct Room: Equatable, Sendable {
        var left: Double = 0
        var right: Double = 0
        var down: Double = 0
        static let none = Room()
    }

    struct Source: Equatable, Sendable {
        var box: OCRTextBox
        /// One source line in normalised height.
        var line: Double?
        var alignment: ImageTranslationLayout.Alignment
        var vertical: Bool
        /// The colour behind the text, when known.
        var background: ThemeRGB?
    }

    /// - Parameter pixels: without them only the other boxes and the margin
    ///   limit the room.
    static func rooms(for sources: [Source], pixels: ImageOverlayPalette.Pixels?) -> [Room] {
        sources.indices.map { room(for: $0, in: sources, pixels: pixels) }
    }

    static func room(for index: Int, in sources: [Source], pixels: ImageOverlayPalette.Pixels?) -> Room {
        let item = sources[index]
        // Vertical columns keep their place; a translation set across stays in the box.
        guard !item.vertical, item.box.isValid else { return .none }
        // Work in a picture-shaped space: x in widths, y from the top in heights.
        let left = item.box.x, right = item.box.x + item.box.width
        let top = 1 - item.box.y - item.box.height, bottom = 1 - item.box.y
        let line = min(item.box.height, item.line.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? item.box.height)
        let aspect = pixels.map { Double($0.height) / Double(max(1, $0.width)) } ?? 2
        // Horizontal distances in widths: a line height expressed across.
        let lineAcross = line * aspect
        let gap = max(0.006, lineAcross * 0.45), margin = 0.03
        let others = sources.indices.filter { $0 != index && sources[$0].box.isValid }.map { sources[$0].box }

        func overlapsRows(_ box: OCRTextBox) -> Bool {
            let otherTop = 1 - box.y - box.height, otherBottom = 1 - box.y
            return min(bottom, otherBottom) - max(top, otherTop) > min(bottom - top, otherBottom - otherTop) * 0.25
        }
        // Each side, as far as the next text on the same rows or the margin.
        var rightLimit = 1 - margin, leftLimit = margin
        for box in others where overlapsRows(box) {
            if box.x >= right - lineAcross * 0.3 { rightLimit = min(rightLimit, box.x - gap) }
            if box.x + box.width <= left + lineAcross * 0.3 { leftLimit = max(leftLimit, box.x + box.width + gap) }
        }
        var room = Room()
        switch item.alignment {
        case .leading: room.right = max(0, rightLimit - right)
        case .trailing: room.left = max(0, left - leftLimit)
        case .center:
            let each = max(0, min(rightLimit - right, left - leftLimit))
            room.left = each; room.right = each
        }
        // Only background: walk out in steps of half a line and stop at the
        // first strip that holds something else.
        if let pixels, let background = item.background {
            let step = max(lineAcross * 0.5, 2 / Double(pixels.width))
            if room.right > 0 {
                var reach = 0.0
                while reach + step <= room.right,
                      plain(pixels, x0: right + reach, x1: right + reach + step, y0: top, y1: bottom, background: background) { reach += step }
                room.right = reach
            }
            if room.left > 0 {
                var reach = 0.0
                while reach + step <= room.left,
                      plain(pixels, x0: left - reach - step, x1: left - reach, y0: top, y1: bottom, background: background) { reach += step }
                room.left = reach
            }
            if item.alignment == .center { room.left = min(room.left, room.right); room.right = room.left }
        }
        // Downwards, under the box and its side room: at most two more lines.
        let spanLeft = left - room.left, spanRight = right + room.right
        let pitch = line * 1.3
        var downLimit = min(1 - margin * 0.5 - bottom, pitch * 2)
        for box in others {
            let otherTop = 1 - box.y - box.height
            let across = min(spanRight, box.x + box.width) - max(spanLeft, box.x)
            guard across > 0, otherTop >= bottom - line * 0.3 else { continue }
            // Leave both lines' normal 12% padding clear. Count the last
            // quarter-line only when the background can be checked below.
            let separation = pixels != nil && item.background != nil ? 0.25 : 0.35
            downLimit = min(downLimit, otherTop - bottom - line * separation)
        }
        room.down = max(0, downLimit)
        if let pixels, let background = item.background, room.down > 0 {
            let step = max(line * 0.25, 1 / Double(pixels.height))
            var reach = 0.0
            while reach + step <= room.down,
                  plain(pixels, x0: spanLeft, x1: spanRight, y0: bottom + reach, y1: bottom + reach + step, background: background) { reach += step }
            // A final partial strip can be the difference between one and two
            // lines at the minimum font size. Check it with the same pixel test.
            if room.down > reach, room.down - reach < step,
               plain(pixels, x0: spanLeft, x1: spanRight, y0: bottom + reach, y1: bottom + room.down, background: background) {
                reach = room.down
            }
            room.down = reach
        }
        return room
    }

    /// Nearly every pixel in the strip is the background colour.
    static func plain(_ pixels: ImageOverlayPalette.Pixels, x0: Double, x1: Double, y0: Double, y1: Double,
                      background: ThemeRGB) -> Bool {
        let width = Double(pixels.width), height = Double(pixels.height)
        let left = max(0, Int((x0 * width).rounded(.down))), right = min(pixels.width, Int((x1 * width).rounded(.up)))
        let top = max(0, Int((y0 * height).rounded(.down))), bottom = min(pixels.height, Int((y1 * height).rounded(.up)))
        guard right > left, bottom > top else { return false }
        let red = Int((background.red * 255).rounded()), green = Int((background.green * 255).rounded())
        let blue = Int((background.blue * 255).rounded())
        let step = max(1, Int((Double((right - left) * (bottom - top)) / 1_500).squareRoot()))
        var total = 0, unlike = 0
        for y in stride(from: top, to: bottom, by: step) {
            for x in stride(from: left, to: right, by: step) {
                let offset = (y * pixels.width + x) * 4
                let r = Int(pixels.bytes[offset]) - red, g = Int(pixels.bytes[offset + 1]) - green, b = Int(pixels.bytes[offset + 2]) - blue
                total += 1
                if r * r + g * g + b * b > 30 * 30 { unlike += 1 }
            }
        }
        return total > 0 && Double(unlike) / Double(total) <= 0.03
    }
}

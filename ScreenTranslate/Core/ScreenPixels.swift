import CoreGraphics

/// The screenshot reduced to 600 pixels across: enough to see where a button,
/// a bubble, a card or a dividing line ends, too little to read. Distances are
/// in screen widths, from the top left.
struct ScreenPixels {
    typealias RGB = (Int, Int, Int)
    static let width = 600
    let height: Int
    private let data: [UInt8]
    /// Finer, for the colour of thin letters.
    private let colors: ImageOverlayPalette.Pixels?

    init?(_ image: CGImage) {
        guard image.width > 0, image.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = Self.width, height = max(1, image.height * width / image.width)
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.height = height; data = buffer
        colors = ImageOverlayPalette.Pixels(image: image)
    }

    private func palette(of text: ScreenText) -> ImageOverlayPalette? {
        guard let colors else { return nil }
        let aspect = Double(height) / Double(Self.width)
        let box = OCRTextBox(x: text.x, y: 1 - text.bottom / aspect, width: text.right - text.x, height: (text.bottom - text.top) / aspect)
        return ImageOverlayPalette.sample(colors, box: box, line: text.size / aspect, vertical: false)
    }

    /// A change of style should be visible across the lines and at the
    /// break. A link can span two lines, and punctuation alone is a poor
    /// sample of the colour of the whole line.
    func differentInk(_ first: ScreenText, _ second: ScreenText) -> Bool {
        guard inkChanges(first, second) else { return false }
        var tail = first, head = second
        if first.count > 1 {
            tail.top = 2 * first.last - first.bottom
            tail.size = first.bottom - tail.top
            tail.right = first.lastRight
        }
        tail.x = max(tail.x, tail.right - 4 * tail.em)
        head.right = min(head.right, head.x + 4 * head.em)
        return inkChanges(tail, head)
    }

    private func inkChanges(_ first: ScreenText, _ second: ScreenText) -> Bool {
        guard let a = palette(of: first), let b = palette(of: second) else { return false }
        let x = a.ink.contrast(with: a.background), y = b.ink.contrast(with: b.background)
        if min(x, y) < 6.5, min(x, y) < 0.55 * max(x, y) { return true }
        // A change in hue, ignoring a uniform shift from antialiasing.
        let r = a.ink.red - b.ink.red, g = a.ink.green - b.ink.green, blue = a.ink.blue - b.ink.blue
        return max(r, g, blue) - min(r, g, blue) > 0.24
    }

    /// How strongly a text stands out from its ground (1 to 21), or nil when
    /// it has a colour of its own, or stands on one.
    func contrast(of text: ScreenText) -> Double? {
        guard let palette = palette(of: text) else { return nil }
        func colored(_ color: ThemeRGB) -> Bool {
            let channels = [color.red, color.green, color.blue]
            return channels.max()! - channels.min()! > 0.16
        }
        let ink = palette.ink
        guard !colored(ink), !colored(palette.background) else { return nil }
        return ink.contrast(with: palette.background)
    }

    private func at(_ x: Int, _ y: Int) -> RGB {
        let i = (min(max(y, 0), height - 1) * Self.width + min(max(x, 0), Self.width - 1)) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    private func differs(_ a: RGB, _ b: RGB, by limit: Int) -> Bool {
        max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2)) > limit
    }

    /// A shipping status can start with a coloured dot recognised as part
    /// of the sentence. Locate the gap after the dot, including when Vision
    /// gave the whole line instead of separate bounds for its words.
    func timelineBody(_ line: RecognizedLine) -> OCRTextBox? {
        guard line.box.isValid, line.x >= 0, line.x < 1, line.y >= 0,
              line.y + line.height <= 1, line.width <= 1 else { return nil }
        let width = Double(Self.width), scale = Double(height)
        let top = Int((1 - line.y - line.height) * scale), bottom = Int((1 - line.y) * scale)
        let h = bottom - top
        guard (8...110).contains(h) else { return nil }
        let start = max(1, Int(line.x * width) - 2)
        let end = min(Self.width - 1, Int((line.x + line.width) * width), start + h * 3)
        guard end > start + h else { return nil }
        let bg = at(start, top - 2)
        func ink(_ x: Int) -> Bool { (top..<bottom).contains { differs(at(x, $0), bg, by: 42) } }
        guard let first = (start..<end).first(where: ink), first - start <= h / 2,
              let gap = (first..<end).first(where: { !ink($0) }), gap - first <= h * 2 / 3,
              let body = (gap..<end).first(where: ink), body - gap >= max(3, h / 5) else { return nil }
        let x = Double(body - 1) / width
        guard x > line.x, line.x + line.width - x > line.height * scale / width * 0.5 else { return nil }
        return OCRTextBox(x: x, y: line.y, width: line.x + line.width - x, height: line.height)
    }

    /// Measures ink stroke fill ratio inside a line's tight glyph columns (0–1),
    /// used to distinguish bold short lines from regular body text of similar height.
    func inkDensity(of text: ScreenText) -> Double? {
        inkMeasurements(of: text)?.density
    }

    /// Actual glyph height inside the OCR rectangle, in sampled pixels.
    /// ScreenText.x excludes a leading list marker or timeline dot.
    func inkHeight(of text: ScreenText) -> Double? {
        inkMeasurements(of: text)?.height
    }

    private func inkMeasurements(of text: ScreenText) -> (density: Double, height: Double)? {
        let s = Double(Self.width)
        let x0 = max(1, Int((text.x * s).rounded(.down)))
        let x1 = min(Self.width - 2, Int((text.right * s).rounded(.up)))
        let y0 = max(1, Int((text.top * s).rounded(.down)))
        let y1 = min(height - 2, Int((text.bottom * s).rounded(.up)))
        let w = x1 - x0, h = y1 - y0
        guard w >= 8, h >= 6, h <= 80 else { return nil }
        // Sample background just outside the four edges of the line.
        let topY = max(0, y0 - 2), botY = min(height - 1, y1 + 2)
        let leftX = max(0, x0 - 2), rightX = min(Self.width - 1, x1 + 2)
        var ring: [RGB] = []
        for i in 0..<5 {
            let rx = x0 + w * i / 4
            ring.append(at(rx, topY)); ring.append(at(rx, botY))
        }
        ring.append(at(leftX, (y0 + y1) / 2)); ring.append(at(rightX, (y0 + y1) / 2))
        guard let bg = ring.first(where: { c in ring.filter { !differs($0, c, by: 16) }.count >= 7 }) else { return nil }
        var activeCols = 0, inkPixels = 0
        var first = y1, last = y0
        for x in x0..<x1 {
            var colInk = 0
            for y in y0..<y1 where differs(at(x, y), bg, by: 30) {
                colInk += 1
                first = min(first, y)
                last = max(last, y)
            }
            if colInk > 0 { activeCols += 1; inkPixels += colInk }
        }
        guard activeCols >= 4 else { return nil }
        return (Double(inkPixels) / Double(activeCols * h), Double(last - first + 1))
    }

    /// Detects a genuine button / pill: solid uniform fill or complete closed border,
    /// symmetric horizontal margins, vertically centered text, and clean non-photo surroundings.
    /// Rejects text over photos, product corner badges, and left-aligned label rows.
    func buttonBox(x: Double, right: Double, top: Double, bottom: Double, line: Double) -> (left: Double, right: Double, filled: Bool)? {
        let s = Double(Self.width), size = line * s
        let x0 = Int(x * s), x1 = Int(right * s), y0 = Int(top * s), y1 = Int(bottom * s)
        guard x1 > x0, y1 > y0 else { return nil }
        let margin = max(2, Int(size * 0.16)), mid = (y0 + y1) / 2
        let ring = [at(x0 - margin, mid), at(x1 + margin, mid), at((x0 + x1) / 2, y0 - 1), at((x0 + x1) / 2, y1 + 1),
                    at(x0 + 4, y0 - 1), at(x1 - 4, y1 + 1), at(x0 + 4, y1 + 1), at(x1 - 4, y0 - 1)]
        guard let ground = ring.first(where: { c in ring.filter { !differs($0, c, by: 10) }.count >= 6 }) else { return nil }

        let ys = [mid - Int(size * 0.2), mid, mid + Int(size * 0.2)]
        let xs = [x0 + (x1 - x0) / 4, (x0 + x1) / 2, x1 - (x1 - x0) / 4]
        let vLimit = Int(size * 2.0) + 4
        let hLimitLeft = min(max(margin, x0 - 2), Int(0.46 * s))
        let hLimitRight = min(max(margin, Self.width - 1 - x1 - 2), Int(0.46 * s))

        /// Returns true when the pixels just outside the candidate box are smooth UI background
        /// rather than noisy photographic texture (food photos, packaging, etc.).
        func hasCleanSurroundings(boxL: Int, boxR: Int, boxT: Int, boxB: Int) -> Bool {
            var pairs = 0, noisy = 0
            func checkSpan(_ coords: [(Int, Int)]) {
                for (a, b) in zip(coords, coords.dropFirst()) {
                    pairs += 1
                    if differs(at(a.0, a.1), at(b.0, b.1), by: 10) { noisy += 1 }
                }
            }
            let stepX = max(2, (boxR - boxL) / 14)
            let stepY = max(2, (boxB - boxT) / 6)
            for offset in [4, 8] {
                if boxT - offset >= 0 {
                    checkSpan(stride(from: boxL, through: boxR, by: stepX).map { ($0, boxT - offset) })
                }
                if boxB + offset < height {
                    checkSpan(stride(from: boxL, through: boxR, by: stepX).map { ($0, boxB + offset) })
                }
                if boxL - offset >= 0 {
                    checkSpan(stride(from: boxT, through: boxB, by: stepY).map { (boxL - offset, $0) })
                }
                if boxR + offset < Self.width {
                    checkSpan(stride(from: boxT, through: boxB, by: stepY).map { (boxR + offset, $0) })
                }
            }
            guard pairs >= 12 else { return false }
            return noisy * 100 <= pairs * 20
        }

        /// Verifies the interior padding strips around the text have a flat, solid fill (no photo/gradient noise).
        func hasUniformInterior(boxL: Int, boxR: Int, boxT: Int, boxB: Int) -> Bool {
            var samples: [RGB] = []
            if x0 - boxL >= 6 {
                for frac in [0.3, 0.55, 0.8] {
                    let sx = boxL + Int(Double(x0 - boxL) * frac)
                    samples.append(at(sx, mid))
                    samples.append(at(sx, y0))
                    samples.append(at(sx, y1))
                }
            }
            if boxR - x1 >= 6 {
                for frac in [0.2, 0.45, 0.7] {
                    let sx = x1 + Int(Double(boxR - x1) * frac)
                    samples.append(at(sx, mid))
                    samples.append(at(sx, y0))
                    samples.append(at(sx, y1))
                }
            }
            let topMidY = (boxT + y0) / 2, botMidY = (y1 + boxB) / 2
            for frac in [0.2, 0.5, 0.8] {
                let sx = x0 + Int(Double(x1 - x0) * frac)
                samples.append(at(sx, topMidY))
                samples.append(at(sx, botMidY))
            }
            guard !samples.isEmpty else { return false }
            let matching = samples.filter { !differs($0, ground, by: 10) }.count
            return matching * 10 >= samples.count * 9
        }

        func meetsButtonGeometry(l: Int, r: Int, t: Int, b: Int, boxL: Int, boxR: Int, boxT: Int, boxB: Int) -> Bool {
            let boxW = boxR - boxL, boxH = boxB - boxT
            // Reject cramped badges / corner tags (e.g. "期間限定") and non-centered label boxes.
            guard t >= 4, b >= 4, l >= 8, r >= 8 else { return false }
            guard boxH >= max(24, Int(size * 1.55)), boxW >= max(44, (x1 - x0) + 18) else { return false }
            let horizCentered = abs(Double(l - r)) <= max(8.0, Double(boxW) * 0.16)
            let vertCentered = abs(Double(t - b)) <= max(5.0, Double(boxH) * 0.25)
            return horizCentered && vertCentered
        }

        // 1. Solid filled button (allows wide horizontal padding up to full width).
        func walkSolid(_ limit: Int, _ sample: (Int) -> [RGB]) -> Int? {
            guard limit >= margin else { return nil }
            var changed = 0
            for distance in margin...limit {
                if sample(distance).filter({ differs($0, ground, by: 10) }).count >= 2 {
                    changed += 1
                    if changed == 2 { return distance - 1 }
                } else { changed = 0 }
            }
            return nil
        }
        if let l = walkSolid(hLimitLeft, { d in ys.map { at(x0 - d, $0) } }),
           let r = walkSolid(hLimitRight, { d in ys.map { at(x1 + d, $0) } }),
           let t = walkSolid(vLimit, { d in xs.map { at($0, y0 - d) } }),
           let b = walkSolid(vLimit, { d in xs.map { at($0, y1 + d) } }) {
            let boxL = max(0, x0 - l), boxR = min(Self.width - 1, x1 + r)
            let boxT = max(0, y0 - t), boxB = min(height - 1, y1 + b)
            if meetsButtonGeometry(l: l, r: r, t: t, b: b, boxL: boxL, boxR: boxR, boxT: boxT, boxB: boxB) {
                let across = (0..<12).map { boxL + (boxR - boxL) * (2 * $0 + 1) / 24 }
                let down = (0..<6).map { boxT + (boxB - boxT) * (2 * $0 + 1) / 12 }
                let sides = [across.map { at($0, boxT - 2) }, across.map { at($0, boxB + 2) },
                             down.map { at(boxL - 2, $0) }, down.map { at(boxR + 2, $0) }]
                if sides.allSatisfy({ side in side.filter { differs($0, ground, by: 8) }.count * 10 >= side.count * 7 }),
                   hasUniformInterior(boxL: boxL, boxR: boxR, boxT: boxT, boxB: boxB),
                   hasCleanSurroundings(boxL: boxL, boxR: boxR, boxT: boxT, boxB: boxB) {
                    let outsideSamples = sides[0] + sides[1]
                    let outAvgR = outsideSamples.map(\.0).reduce(0, +) / max(1, outsideSamples.count)
                    let outAvgG = outsideSamples.map(\.1).reduce(0, +) / max(1, outsideSamples.count)
                    let outAvgB = outsideSamples.map(\.2).reduce(0, +) / max(1, outsideSamples.count)
                    let bgDiff = max(abs(ground.0 - outAvgR), abs(ground.1 - outAvgG), abs(ground.2 - outAvgB))
                    if bgDiff >= 18 {
                        return (Double(boxL) / s, Double(boxR) / s, true)
                    }
                }
            }
        }

        // 2. Outlined / stroked button (complete closed 1–2px border on uniform background).
        func walkBorder(_ limit: Int, _ sample: (Int) -> [RGB]) -> Int? {
            guard limit >= margin else { return nil }
            for distance in margin...limit {
                if sample(distance).filter({ differs($0, ground, by: 12) }).count >= 2 {
                    return distance
                }
            }
            return nil
        }
        if let l = walkBorder(hLimitLeft, { d in ys.map { at(x0 - d, $0) } }),
           let r = walkBorder(hLimitRight, { d in ys.map { at(x1 + d, $0) } }),
           let t = walkBorder(vLimit, { d in xs.map { at($0, y0 - d) } }),
           let b = walkBorder(vLimit, { d in xs.map { at($0, y1 + d) } }) {
            let boxL = max(0, x0 - l), boxR = min(Self.width - 1, x1 + r)
            let boxT = max(0, y0 - t), boxB = min(height - 1, y1 + b)
            if meetsButtonGeometry(l: l, r: r, t: t, b: b, boxL: boxL, boxR: boxR, boxT: boxT, boxB: boxB) {
                let across = (1..<11).map { boxL + (boxR - boxL) * $0 / 12 }
                let down = (1..<5).map { boxT + (boxB - boxT) * $0 / 6 }
                let hasStroke: ([RGB]) -> Bool = { side in side.filter { differs($0, ground, by: 10) }.count * 10 >= side.count * 7 }
                if hasStroke(across.map { at($0, boxT) }) && hasStroke(across.map { at($0, boxB) })
                    && hasStroke(down.map { at(boxL, $0) }) && hasStroke(down.map { at(boxR, $0) })
                    && hasUniformInterior(boxL: boxL, boxR: boxR, boxT: boxT, boxB: boxB)
                    && hasCleanSurroundings(boxL: boxL, boxR: boxR, boxT: boxT, boxB: boxB) {
                    return (Double(boxL) / s, Double(boxR) / s, false)
                }
            }
        }
        return nil
    }

    /// Detects a bordered or distinctly filled single-line text input field around left-aligned text.
    func inputBox(x: Double, right: Double, top: Double, bottom: Double, line: Double) -> Bool {
        let s = Double(Self.width), size = line * s
        let x0 = Int(x * s), x1 = Int(right * s), y0 = Int(top * s), y1 = Int(bottom * s)
        guard x1 > x0, y1 > y0 else { return false }
        let margin = max(2, Int(size * 0.16)), mid = (y0 + y1) / 2
        let ring = [at(x0 - margin, mid), at(x1 + margin, mid), at((x0 + x1) / 2, y0 - 1), at((x0 + x1) / 2, y1 + 1)]
        guard let ground = ring.first(where: { c in ring.filter { !differs($0, c, by: 14) }.count >= 3 }) else { return false }
        let vLimit = Int(size * 1.5) + 4
        let hLimitLeft = min(max(margin, x0 - 2), Int(size * 2.5) + 8)
        let hLimitRight = min(max(margin, Self.width - 1 - x1 - 2), Int(0.85 * s))
        let xs = [x0 + (x1 - x0) / 4, (x0 + x1) / 2, x1 - (x1 - x0) / 4]
        let ys = [mid - Int(size * 0.2), mid, mid + Int(size * 0.2)]
        func findBorder(_ limit: Int, _ sample: (Int) -> [RGB]) -> Int? {
            guard limit >= margin else { return nil }
            for d in margin...limit {
                if sample(d).filter({ differs($0, ground, by: 18) }).count >= 2 { return d }
            }
            return nil
        }
        guard let t = findBorder(vLimit, { d in xs.map { at($0, y0 - d) } }),
              let b = findBorder(vLimit, { d in xs.map { at($0, y1 + d) } }),
              let l = findBorder(hLimitLeft, { d in ys.map { at(x0 - d, $0) } }),
              let r = findBorder(hLimitRight, { d in ys.map { at(x1 + d, $0) } }) else { return false }
        let boxL = max(0, x0 - l), boxR = min(Self.width - 1, x1 + r)
        let boxT = max(0, y0 - t), boxB = min(height - 1, y1 + b)
        // Input fields are noticeably wide single-line boxes (at least 45% of screen width).
        guard Double(boxR - boxL) >= 0.45 * s, Double(boxB - boxT) <= max(size * 3.8, 44) else { return false }
        let across = (1..<11).map { boxL + (boxR - boxL) * $0 / 12 }
        let down = (1..<5).map { boxT + (boxB - boxT) * $0 / 6 }
        let topEdge = across.filter { differs(at($0, boxT), ground, by: 16) }.count
        let botEdge = across.filter { differs(at($0, boxB), ground, by: 16) }.count
        let leftEdge = down.filter { differs(at(boxL, $0), ground, by: 16) }.count
        let rightEdge = down.filter { differs(at(boxR, $0), ground, by: 16) }.count
        return topEdge >= 7 && botEdge >= 7 && leftEdge >= 3 && rightEdge >= 3
    }

    /// The left and right edge of the button, bubble or label drawn around a
    /// text, when there is a snug one.
    func container(x: Double, right: Double, top: Double, bottom: Double, line: Double) -> (left: Double, right: Double)? {
        let s = Double(Self.width), size = line * s
        let x0 = Int(x * s), x1 = Int(right * s), y0 = Int(top * s), y1 = Int(bottom * s)
        // The ground just outside the letters, on all four sides.
        let margin = max(2, Int(size * 0.16)), mid = (y0 + y1) / 2
        let ring = [at(x0 - margin, mid), at(x1 + margin, mid), at((x0 + x1) / 2, y0 - 1), at((x0 + x1) / 2, y1 + 1),
                    at(x0 + 4, y0 - 1), at(x1 - 4, y1 + 1)]
        guard let ground = ring.first(where: { c in ring.filter { !differs($0, c, by: 14) }.count >= 4 }) else { return nil }
        // Walk outwards until the ground changes and stays changed.
        func walk(_ limit: Int, _ sample: (Int) -> [RGB]) -> Int? {
            guard limit >= margin else { return nil }
            var changed = 0
            for distance in margin...limit {
                if sample(distance).filter({ differs($0, ground, by: 9) }).count >= 2 {
                    changed += 1
                    if changed == 2 { return distance - 1 }
                } else { changed = 0 }
            }
            return nil
        }
        let ys = [mid - Int(size * 0.2), mid, mid + Int(size * 0.2)]
        let xs = [x0 + (x1 - x0) / 4, (x0 + x1) / 2, x1 - (x1 - x0) / 4]
        guard let l = walk(Int(size * 3.4), { d in ys.map { at(x0 - d, $0) } }),
              let r = walk(Int(size * 3.4), { d in ys.map { at(x1 + d, $0) } }),
              let t = walk(Int(size * 1.6) + 2, { d in xs.map { at($0, y0 - d) } }),
              let b = walk(Int(size * 1.6) + 2, { d in xs.map { at($0, y1 + d) } }) else { return nil }
        // Every side has to be an edge along most of its length.
        let across = (0..<12).map { x0 + (x1 - x0) * (2 * $0 + 1) / 24 }, down = (0..<6).map { y0 + (y1 - y0) * (2 * $0 + 1) / 12 }
        let sides = [across.map { at($0, y0 - t - 2) }, across.map { at($0, y1 + b + 2) },
                     down.map { at(x0 - l - 2, $0) }, down.map { at(x1 + r + 2, $0) }]
        guard sides.allSatisfy({ side in side.filter { differs($0, ground, by: 6) }.count * 10 >= side.count * 6 }) else { return nil }
        return (max(0, Double(x0 - l) / s), min(1, Double(x1 + r) / s))
    }

    enum Divider { case none, line, edge }

    /// What lies between two heights: a hairline, or the edge of a card or a
    /// picture, where the ground changes and changes again.
    func divider(from top: Double, to bottom: Double, left: Double, right: Double) -> Divider {
        let s = Double(Self.width), y0 = Int(top * s) + 2, y1 = Int(bottom * s) - 2
        guard y1 - y0 > 3 else { return .none }
        let xs = (0..<14).map { Int((left + (right - left) * (Double($0) + 0.5) / 14) * s) }
        func changes(_ a: Int, _ b: Int) -> Bool { xs.filter { differs(at($0, a), at($0, b), by: 3) }.count >= 12 }
        var edges = 0, last = -9, line = false
        for y in y0..<y1 where changes(y, y + 2) {
            if y - last > 2 { edges += 1 }
            last = y
            // A hairline: another colour for a pixel or two, then the same ground again.
            if y >= y0 + 2, changes(y, y - 2) || changes(y, y - 3) {
                if changes(y - 4, y + 4) { edges = max(edges, 2) } else { line = true }
            }
        }
        return line && edges <= 1 ? .line : edges >= 2 ? .edge : .none
    }

    /// Counts individual star glyphs on a star-rating row from pixels, distinguishing
    /// filled (`★`) from hollow/unfilled (`☆`) stars. Returns `nil` when the glyphs
    /// cannot be counted unambiguously so callers omit the row rather than showing a wrong rating.
    func countStars(x: Double, right: Double, top: Double, bottom: Double, line: Double) -> (filled: Int, empty: Int)? {
        let s = Double(Self.width)
        let y0 = max(1, Int((top * s).rounded(.down)) - 2)
        let y1 = min(height - 2, Int((bottom * s).rounded(.up)) + 2)
        let h = y1 - y0
        guard h >= 5, h <= 64 else { return nil }

        let x0 = max(1, Int((x * s).rounded(.down)) - 2)
        let ocrRight = min(Self.width - 2, Int((right * s).rounded(.up)) + 2)
        let maxScanX = min(Self.width - 2, max(ocrRight, x0 + Int((Double(h) * 7.2).rounded(.up))))
        guard maxScanX > x0 + 4 else { return nil }

        // Sample uniform background directly above and below the star strip.
        let topSampleY = max(0, y0 - 2)
        let botSampleY = min(height - 1, y1 + 2)
        var ring: [RGB] = []
        let sampleEnd = min(maxScanX, x0 + max(16, ocrRight - x0))
        for i in 0..<6 {
            let sx = x0 + (sampleEnd - x0) * i / 5
            ring.append(at(sx, topSampleY))
            ring.append(at(sx, botSampleY))
        }
        ring.append(at(max(0, x0 - 2), (y0 + y1) / 2))
        guard let bg = ring.first(where: { c in ring.filter { !differs($0, c, by: 14) }.count >= 8 }) else {
            return nil
        }

        struct Blob {
            let l: Int, r: Int, topY: Int, botY: Int
            let ink: Int, centerInk: Int, avgDist: Double, avgSat: Double
            var w: Int { r - l + 1 }
            var h: Int { botY - topY + 1 }
            var centerX: Double { Double(l + r) / 2.0 }
            var fillRatio: Double { Double(ink) / Double(max(1, w * h)) }
        }

        let maxGapStop = max(8, Int((Double(h) * 1.15).rounded(.up)))
        var blobs: [Blob] = []
        var curStart: Int? = nil
        var blankRun = 0

        func closeBlob(l: Int, r: Int) -> Bool {
            var minY = y1, maxY = y0
            var ink = 0, totalDist = 0, totalSat = 0
            for px in l...r {
                for py in y0...y1 {
                    let c = at(px, py)
                    let dist = max(abs(c.0 - bg.0), abs(c.1 - bg.1), abs(c.2 - bg.2))
                    if dist > 20 {
                        ink += 1
                        totalDist += dist
                        totalSat += max(c.0, c.1, c.2) - min(c.0, c.1, c.2)
                        if py < minY { minY = py }
                        if py > maxY { maxY = py }
                    }
                }
            }
            guard ink >= 4, maxY >= minY else { return true }
            let bw = r - l + 1, bh = maxY - minY + 1
            // Ignore tiny specks.
            if bw < max(3, Int(Double(h) * 0.28)) || bh < max(3, Int(Double(h) * 0.32)) {
                return true
            }
            // A wide blob (> 1.55x tall) means joined glyphs or non-star words: abort if not yet 5 stars.
            if Double(bw) > Double(bh) * 1.55 {
                return false
            }
            let cx = (l + r) / 2
            let cy = (minY + maxY) / 2
            var centerInk = 0
            for dx in -1...1 {
                for dy in -1...1 {
                    let c = at(cx + dx, cy + dy)
                    if differs(c, bg, by: 20) { centerInk += 1 }
                }
            }
            blobs.append(Blob(
                l: l, r: r, topY: minY, botY: maxY,
                ink: ink, centerInk: centerInk,
                avgDist: Double(totalDist) / Double(ink),
                avgSat: Double(totalSat) / Double(ink)
            ))
            return true
        }

        for px in x0...maxScanX {
            var colHasInk = false
            for py in y0...y1 where differs(at(px, py), bg, by: 20) {
                colHasInk = true
                break
            }
            if colHasInk {
                if curStart == nil { curStart = px }
                blankRun = 0
            } else {
                if let start = curStart {
                    if !closeBlob(l: start, r: px - 1) {
                        if blobs.count == 5 { break }
                        return nil
                    }
                    curStart = nil
                }
                if !blobs.isEmpty {
                    blankRun += 1
                    if blankRun >= maxGapStop { break }
                }
            }
        }
        if let start = curStart {
            if !closeBlob(l: start, r: maxScanX), blobs.count != 5 { return nil }
        }

        // Standard star ratings show 3–5 stars (usually 5 with filled + empty, or 3–5 filled-only).
        guard blobs.count >= 3, blobs.count <= 5 else { return nil }

        let widths = blobs.map(\.w).sorted()
        let heights = blobs.map(\.h).sorted()
        let medW = Double(widths[widths.count / 2])
        let medH = Double(heights[heights.count / 2])
        guard medH > 0, (medW / medH) >= 0.62, (medW / medH) <= 1.55 else { return nil }

        // Every star must match median size closely.
        for b in blobs {
            if abs(Double(b.w) - medW) > medW * 0.40 || abs(Double(b.h) - medH) > medH * 0.40 {
                return nil
            }
        }

        // Even center-to-center spacing catches skipped/unreadable stars in the middle.
        let steps = zip(blobs, blobs.dropFirst()).map { $1.centerX - $0.centerX }
        if let minStep = steps.min(), let maxStep = steps.max() {
            guard minStep > 0, maxStep / minStep <= 1.45, maxStep <= medW * 2.25 else { return nil }
        }

        // Classify each star as filled (★) vs empty (☆):
        // Case 1: outlined hollow stars have a hollow center (centerInk <= 3).
        let hasHollowCenter = blobs.contains { $0.centerInk <= 3 }
        let hasSolidCenter = blobs.contains { $0.centerInk >= 5 }
        let maxSat = blobs.map(\.avgSat).max() ?? 0
        let minSat = blobs.map(\.avgSat).min() ?? 0
        let maxDist = blobs.map(\.avgDist).max() ?? 0
        let minDist = blobs.map(\.avgDist).min() ?? 0
        let hasColorTier = (maxSat >= 38 && minSat <= 22) || (minDist > 0 && maxDist >= minDist * 1.55)

        var states: [Bool] = []
        for b in blobs {
            if hasHollowCenter && hasSolidCenter {
                states.append(b.centerInk >= 5)
            } else if hasHollowCenter && !hasSolidCenter {
                return nil // All hollow with zero filled is ambiguous
            } else if hasColorTier {
                if maxSat >= 38 && minSat <= 22 {
                    states.append(b.avgSat >= (maxSat + minSat) * 0.5)
                } else {
                    states.append(b.avgDist >= (maxDist + minDist) * 0.5)
                }
            } else {
                states.append(true)
            }
        }

        // Filled stars must form a non-empty contiguous prefix followed by empty stars.
        var seenEmpty = false
        for isFilled in states {
            if !isFilled {
                seenEmpty = true
            } else if seenEmpty {
                return nil
            }
        }
        let filledCount = states.filter { $0 }.count
        let emptyCount = states.count - filledCount
        guard filledCount >= 1 else { return nil }
        return (filledCount, emptyCount)
    }
}

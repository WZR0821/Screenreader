import Foundation
import CoreGraphics

/// 2.3: lifts the source text off the picture, so 识图 draws the translation
/// straight onto the original background instead of a flat box over every
/// line. Open-source image translators work this way (manga-image-translator,
/// BallonsTranslator, comic-translate): build a mask of the text strokes,
/// fill the masked pixels from what is around them, then typeset.
///
/// No model is involved. The mask is every pixel near the text box that is
/// clearly unlike the background colour, grown by a few pixels to take the
/// antialiased edges. The fill is chosen in layers, as Koharu and
/// comic-translate do: a background that is one colour around the text gets
/// exactly that colour (its median); a gradient gets a fitted plane; anything
/// else (a photo, a pattern) gets push–pull (Gortler et al., 1996), where the
/// known pixels around the text are averaged into a pyramid and pulled back
/// down, a soft continuation with no visible edge.
enum ImageTextEraser {
    struct Region: Equatable, Sendable {
        /// The source text, normalised with Vision's bottom-left origin.
        var box: OCRTextBox
        /// One source line across the reading direction, in the same units.
        var line: Double?
        var vertical: Bool
    }

    /// How a region's background was rebuilt.
    enum Fill: Equatable, Sendable { case flat, gradient, blended }

    /// What erasing one region found out about it.
    struct Surface: Equatable, Sendable {
        /// The colour the text now sits on (the fill's average under it).
        var background: ThemeRGB
        /// The source text colour.
        var ink: ThemeRGB
        /// The surroundings vary a lot (a photo, a pattern): the translation
        /// gets a soft outline in the background colour to stay readable.
        var busy: Bool
        /// Share of the text box the strokes cover.
        var coverage: Double
        var fill: Fill = .flat
        /// How thick the strokes are against the line height (2.3): bold
        /// type has thicker strokes whatever the word, where coverage also
        /// depends on the letters.
        var weight: Double = 0
        /// The same strokes against the height of the letters themselves
        /// (2.3): steadier where the recognised box runs past the text.
        var letterWeight: Double = 0
        /// The source text was taken off the picture here. Where nothing
        /// could be told apart from the background the line keeps its text,
        /// and its translation needs a backing of its own.
        var lifted = true
    }

    struct Result: Sendable {
        let width: Int
        let height: Int
        /// RGBA8 premultiplied, top row first: opaque over erased strokes,
        /// fading over the few pixels around them, transparent elsewhere.
        let patch: [UInt8]
        /// One per region, nil where no background could be read.
        let surfaces: [Surface?]
        let erasedPixels: Int

        /// The patch as an image the size of the pixels it was read from.
        func image() -> CGImage? {
            guard erasedPixels > 0, width > 0, height > 0,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let provider = CGDataProvider(data: Data(patch) as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                           space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    /// A rectangle of whole pixels, half-open.
    struct Span: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int
        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }
        var isEmpty: Bool { x1 <= x0 || y1 <= y0 }
        func inset(by amount: Int, within limit: Span) -> Span {
            Span(x0: max(limit.x0, x0 - amount), y0: max(limit.y0, y0 - amount),
                 x1: min(limit.x1, x1 + amount), y1: min(limit.y1, y1 + amount))
        }
    }

    private struct Plan {
        var index: Int
        /// The source text box.
        var text: Span
        /// The box and its margin: the background the text sits on is read here.
        var core: Span
        /// Where strokes may be erased: a little further, since Vision's boxes
        /// can be tighter than the glyphs.
        var area: Span
        var line: Double
        var grow: Int
        var background: (Int, Int, Int)
        /// Squared distance from the background of a clear stroke pixel.
        var limit: Int
        var ink: ThemeRGB
        var busy: Bool
        var coverage: Double
        var weight: Double
        var letterWeight: Double
        var lifted: Bool
    }

    static func erase(_ pixels: ImageOverlayPalette.Pixels, regions: [Region]) -> Result {
        let width = pixels.width, height = pixels.height
        let whole = Span(x0: 0, y0: 0, x1: width, y1: height)
        var mask = [UInt8](repeating: 0, count: width * height)
        var plans: [Plan] = []
        var surfaces = [Surface?](repeating: nil, count: regions.count)
        let bytes = pixels.bytes

        @inline(__always) func distance(_ offset: Int, _ color: (Int, Int, Int)) -> Int {
            let r = Int(bytes[offset]) - color.0, g = Int(bytes[offset + 1]) - color.1, b = Int(bytes[offset + 2]) - color.2
            return r * r + g * g + b * b
        }

        // Pass 1: one mask for every region, so no fill ever borrows the
        // strokes of a neighbouring line.
        for (index, region) in regions.enumerated() {
            guard let palette = ImageOverlayPalette.sample(pixels, box: region.box, line: region.line, vertical: region.vertical),
                  let text = span(region.box, width: width, height: height) else { continue }
            let across = Double(region.vertical ? text.width : text.height)
            let known = region.line.map { $0 * Double(region.vertical ? width : height) }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let line = max(2, min(across, known ?? 0.025 * Double(max(width, height))))
            // The same margin the 2.2 tile covered: antialiased edges and
            // Vision's slightly tight boxes.
            let pad = Int(max(2, (line * 0.18).rounded(.up)))
            let core = text.inset(by: pad, within: whole)
            let area = text.inset(by: max(pad, Int((line * 0.45).rounded())), within: whole)
            guard !core.isEmpty, !area.isEmpty else { continue }
            let background = (Int((palette.background.red * 255).rounded()), Int((palette.background.green * 255).rounded()),
                              Int((palette.background.blue * 255).rounded()))
            let ink = (Int((palette.ink.red * 255).rounded()), Int((palette.ink.green * 255).rounded()),
                       Int((palette.ink.blue * 255).rounded()))
            let contrast = Double((ink.0 - background.0) * (ink.0 - background.0) + (ink.1 - background.1) * (ink.1 - background.1)
                                  + (ink.2 - background.2) * (ink.2 - background.2)).squareRoot()
            // A stroke pixel: well away from the background colour. A fifth of
            // the way to the ink colour takes most of the antialiasing.
            let limit = Int(pow(max(26, contrast * 0.2), 2))
            // ...and moved towards the ink, not some other way: on a photo the
            // leaves and shadows round light text differ from the background
            // too, but not towards the text colour.
            // Both measured from the background where the pixel is: on a
            // gradient that is the plane fitted to the margin round the box.
            let directed = contrast >= 60
            let plane = Self.surroundingPlane(bytes, imageWidth: width, core: core, within: whole)
            let candidates = Self.candidates(bytes, imageWidth: width, area: area) { x, y, offset in
                let local = plane?(x, y) ?? background
                guard distance(offset, local) >= limit else { return false }
                guard directed else { return true }
                let axis = (ink.0 - local.0, ink.1 - local.1, ink.2 - local.2)
                let axisLength = max(1, axis.0 * axis.0 + axis.1 * axis.1 + axis.2 * axis.2)
                let along = (Int(bytes[offset]) - local.0) * axis.0 + (Int(bytes[offset + 1]) - local.1) * axis.1
                    + (Int(bytes[offset + 2]) - local.2) * axis.2
                return along * 20 >= axisLength * 3
            }
            var (local, raw, kept) = Self.strokes(candidates, area: area, text: text, line: line)
            // Some of what stood out was set aside: on a busy photo, letters
            // join up with bright or dark patches that run off the box. Look
            // again inside what was set aside, at only the pixels close to
            // the text colour itself, and keep the letters found there.
            if directed, kept < raw {
                let close = Int(pow(contrast * 0.4, 2))
                let firstPass = local
                let tight = Self.candidates(bytes, imageWidth: width, area: area) { x, y, offset in
                    let i = (y - area.y0) * area.width + x - area.x0
                    return firstPass[i] == 0 && candidates[i] == 1 && distance(offset, ink) <= close
                }
                let second = Self.strokes(tight, area: area, text: text, line: line)
                if second.kept > 0 {
                    for i in local.indices where second.0[i] == 1 { local[i] = 1 }
                    kept += second.kept
                }
            }
            let textPixels = Double(max(1, text.width * text.height))
            let coverage = Double(kept) / textPixels
            let grow = max(1, Int((line * 0.1 + 1).rounded()))
            // Strokes that cannot be told from the background (text over a
            // photo or a pattern, where everything joins up and runs off the
            // box): clear the box and let the fill blend it. Where the strokes
            // do stand out, only they go, and the picture round them stays.
            let crowded = Double(raw) / textPixels
            let solid = (crowded > 0.55 && coverage < 0.15) || (crowded > 0.3 && coverage < 0.04)
            // Busy: much of the background around the box is unlike its main colour.
            let surround = core.inset(by: Int(line.rounded()), within: whole)
            var around = 0, unlike = 0
            let step = max(1, Int((Double(surround.width * surround.height) / 6_000).squareRoot()))
            for y in stride(from: surround.y0, to: surround.y1, by: step) {
                for x in stride(from: surround.x0, to: surround.x1, by: step)
                    where x < core.x0 || x >= core.x1 || y < core.y0 || y >= core.y1 {
                    around += 1
                    if distance((y * width + x) * 4, background) >= 32 * 32 { unlike += 1 }
                }
            }
            let textured = around >= 12 && Double(unlike) / Double(around) > 0.3
            if solid {
                let cleared = text.inset(by: max(1, pad / 2), within: whole)
                for y in cleared.y0..<cleared.y1 { for x in cleared.x0..<cleared.x1 { mask[y * width + x] = 1 } }
            } else {
                // Grow the strokes over their soft edges and any shadow or glow
                // round them: about 0.1 of a line plus a pixel (between
                // comic-translate's ~6 px and a hair), then up to a third of a
                // line for the fainter pixels next to a stroke (antialiasing, a
                // glow, a soft shadow; on a photo only as far again as the
                // first growth, or it takes the picture), so the text leaves no ghost
                // while a rule or icon a little way off survives.
                let reach = textured ? grow * 2 : max(grow * 2, Int((line * 0.3).rounded()))
                let near = dilate(local, width: area.width, height: area.height, radius: reach)
                // On a clean surface even faint ringing round the letters shows
                // as an outline once they are gone.
                let soft = textured ? Int(pow(max(16, contrast * 0.08), 2)) : Int(pow(max(10, contrast * 0.04), 2))
                var grown = dilate(local, width: area.width, height: area.height, radius: grow)
                for y in 0..<area.height {
                    for x in 0..<area.width {
                        let i = y * area.width + x
                        // Not part of something set aside (a rule, a band, the next line).
                        guard grown[i] == 0, near[i] == 1, candidates[i] == 0 || local[i] == 1 else { continue }
                        let local = plane?(area.x0 + x, area.y0 + y) ?? background
                        if distance(((area.y0 + y) * width + area.x0 + x) * 4, local) >= soft { grown[i] = 1 }
                    }
                }
                for y in 0..<area.height {
                    let target = (area.y0 + y) * width + area.x0
                    for x in 0..<area.width where grown[y * area.width + x] == 1 { mask[target + x] = 1 }
                }
            }
            let busy = solid || textured
            // Stroke width: twice the stroke area over its outline, counting
            // only the pixels at least half way to the ink colour, so the
            // antialiased edges (wider for light text on dark) do not count.
            var strokeArea = 0, outline = 0, inkHeight = 0.0
            if !solid {
                let w = area.width, h = area.height
                let half = Int(pow(contrast * 0.5, 2))
                var heart = [UInt8](repeating: 0, count: w * h)
                for y in 0..<h {
                    for x in 0..<w where local[y * w + x] == 1 {
                        let offset = ((area.y0 + y) * width + area.x0 + x) * 4
                        if distance(offset, plane?(area.x0 + x, area.y0 + y) ?? background) >= half { heart[y * w + x] = 1 }
                    }
                }
                // How tall the letters of one line really are: the longest run
                // of rows with ink, small gaps (the dot of an i) bridged.
                var run = 0, gap = 0, current = 0
                let bridge = max(1, Int((line * 0.15).rounded()))
                for y in max(0, text.y0 - area.y0)..<min(h, text.y1 - area.y0) {
                    var inked = false
                    for x in max(0, text.x0 - area.x0)..<min(w, text.x1 - area.x0) where heart[y * w + x] == 1 {
                        strokeArea += 1; inked = true
                        if x == 0 || y == 0 || x == w - 1 || y == h - 1 || heart[y * w + x - 1] == 0 || heart[y * w + x + 1] == 0
                            || heart[(y - 1) * w + x] == 0 || heart[(y + 1) * w + x] == 0 { outline += 1 }
                    }
                    if inked {
                        current = current == 0 ? 1 : current + gap + 1; gap = 0
                        run = max(run, current)
                    } else if current > 0 {
                        gap += 1
                        if gap > bridge { current = 0; gap = 0 }
                    }
                }
                inkHeight = Double(run)
            }
            let stroke = outline < 8 ? 0 : 2 * Double(strokeArea) / Double(outline)
            // Also against the letters' own height: a button's box runs well
            // past its text, which made a bold label (Add to cart) look as
            // light as body text.
            let letterWeight = inkHeight >= line * 0.4 ? stroke / min(line, inkHeight) : stroke / line
            plans.append(Plan(index: index, text: text, core: core, area: area, line: line, grow: grow, background: background,
                              limit: limit, ink: palette.ink, busy: busy, coverage: coverage, weight: stroke / line,
                              letterWeight: letterWeight, lifted: solid || coverage >= 0.01))
        }

        // Pass 2: rebuild each region's background from the known pixels around it.
        var patch = [UInt8](repeating: 0, count: width * height * 4)
        var erased = 0
        for plan in plans {
            let margin = max(6, Int((plan.line * 0.6).rounded()))
            let window = plan.area.inset(by: margin, within: whole)
            let rebuilt = rebuild(bytes, mask: mask, imageWidth: width, core: plan.core, window: window, background: plan.background)
            let filled = rebuilt.filled
            var sum = (0, 0, 0), count = 0
            for y in plan.area.y0..<plan.area.y1 {
                for x in plan.area.x0..<plan.area.x1 where mask[y * width + x] == 1 {
                    let source = ((y - window.y0) * window.width + x - window.x0) * 3
                    let target = (y * width + x) * 4
                    if patch[target + 3] == 0 { erased += 1 }
                    patch[target] = filled[source]; patch[target + 1] = filled[source + 1]; patch[target + 2] = filled[source + 2]
                    patch[target + 3] = 255
                    if x >= plan.text.x0, x < plan.text.x1, y >= plan.text.y0, y < plan.text.y1 {
                        sum.0 += Int(filled[source]); sum.1 += Int(filled[source + 1]); sum.2 += Int(filled[source + 2]); count += 1
                    }
                }
            }
            // A soft edge, so the rebuilt area melts into the picture: the
            // faint pixels just outside the strokes (leftover antialiasing,
            // the outer glow) are drawn part of the way towards the rebuilt
            // background, less with every pixel out. Clear detail (an icon's
            // edge, a rule) is left alone.
            let feather = rebuilt.fill == .flat ? 2 : max(2, min(3, plan.grow / 2))
            let local = Span(x0: 0, y0: 0, x1: plan.area.width, y1: plan.area.height)
            var inside = [UInt8](repeating: 0, count: plan.area.width * plan.area.height)
            for y in 0..<plan.area.height {
                for x in 0..<plan.area.width where mask[(plan.area.y0 + y) * width + plan.area.x0 + x] == 1 { inside[y * plan.area.width + x] = 1 }
            }
            var reached = inside
            for step in 1...feather {
                let next = dilate(inside, width: local.width, height: local.height, radius: step)
                let strength = 0.75 * Double(feather + 1 - step) / Double(feather + 1)
                for y in 0..<local.height {
                    for x in 0..<local.width {
                        let i = y * local.width + x
                        guard next[i] == 1, reached[i] == 0 else { continue }
                        reached[i] = 1
                        let px = plan.area.x0 + x, py = plan.area.y0 + y
                        let target = (py * width + px) * 4
                        guard patch[target + 3] == 0 else { continue }
                        let source = ((py - window.y0) * window.width + px - window.x0) * 3
                        let model = (Int(rebuilt.smooth[source]), Int(rebuilt.smooth[source + 1]), Int(rebuilt.smooth[source + 2]))
                        guard distance(target, model) < plan.limit else { continue }
                        let alpha = Int((strength * 255).rounded())
                        // Premultiplied.
                        patch[target] = UInt8(model.0 * alpha / 255); patch[target + 1] = UInt8(model.1 * alpha / 255)
                        patch[target + 2] = UInt8(model.2 * alpha / 255); patch[target + 3] = UInt8(alpha)
                    }
                }
            }
            let background = count == 0
                ? ThemeRGB(red: Double(plan.background.0) / 255, green: Double(plan.background.1) / 255, blue: Double(plan.background.2) / 255)
                : ThemeRGB(red: Double(sum.0) / Double(count) / 255, green: Double(sum.1) / Double(count) / 255,
                           blue: Double(sum.2) / Double(count) / 255)
            var ink = plan.ink
            if ink.contrast(with: background) < 3 { ink = ink.accessible(on: background) }
            // A halo only where the background under the translation varies:
            // text near a card's edge reads as busy around it but sits on one
            // colour, and a halo there only makes the strokes look heavier.
            surfaces[plan.index] = Surface(background: background, ink: ink, busy: plan.busy && rebuilt.fill != .flat || rebuilt.fill == .blended,
                                           coverage: plan.coverage, fill: rebuilt.fill, weight: plan.weight,
                                           letterWeight: plan.letterWeight, lifted: plan.lifted)
        }
        return Result(width: width, height: height, patch: patch, surfaces: surfaces, erasedPixels: erased)
    }

    /// 1 for every pixel of `area` the test (x, y, byte offset) picks out.
    static func candidates(_ bytes: [UInt8], imageWidth: Int, area: Span, _ test: (Int, Int, Int) -> Bool) -> [UInt8] {
        var value = [UInt8](repeating: 0, count: area.width * area.height)
        for y in area.y0..<area.y1 {
            let row = (y - area.y0) * area.width
            for x in area.x0..<area.x1 where test(x, y, (y * imageWidth + x) * 4) { value[row + x - area.x0] = 1 }
        }
        return value
    }

    /// The background round a box as a plane per channel, fitted by least
    /// squares to a thin band just outside `core`; nil when one colour
    /// describes it (the palette's) or when nothing smooth does (a photo).
    static func surroundingPlane(_ bytes: [UInt8], imageWidth: Int, core: Span, within whole: Span) -> ((Int, Int) -> (Int, Int, Int))? {
        let band = core.inset(by: 3, within: whole)
        guard band.width > core.width || band.height > core.height else { return nil }
        let step = max(1, (band.width + band.height) / 200)
        var points: [(Double, Double, [Double])] = []
        func add(_ x: Int, _ y: Int) {
            let o = (y * imageWidth + x) * 4
            points.append((Double(x), Double(y), [Double(bytes[o]), Double(bytes[o + 1]), Double(bytes[o + 2])]))
        }
        for x in stride(from: band.x0, to: band.x1, by: step) {
            if band.y0 < core.y0 { add(x, band.y0) }
            if band.y1 > core.y1 { add(x, band.y1 - 1) }
        }
        for y in stride(from: band.y0, to: band.y1, by: step) {
            if band.x0 < core.x0 { add(band.x0, y) }
            if band.x1 > core.x1 { add(band.x1 - 1, y) }
        }
        guard points.count >= 12 else { return nil }
        // Centre the coordinates so the sums stay small.
        let cx = Double(core.x0 + core.x1) / 2, cy = Double(core.y0 + core.y1) / 2
        var coefficients: [[Double]] = []
        var spread = 0.0, slope = 0.0
        for c in 0..<3 {
            var n = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0, syy = 0.0, sv = 0.0, sxv = 0.0, syv = 0.0
            for p in points {
                let x = p.0 - cx, y = p.1 - cy, v = p.2[c]
                n += 1; sx += x; sy += y; sxx += x * x; sxy += x * y; syy += y * y; sv += v; sxv += x * v; syv += y * v
            }
            let m = [[n, sx, sy], [sx, sxx, sxy], [sy, sxy, syy]], rhs = [sv, sxv, syv]
            func det(_ a: [[Double]]) -> Double {
                a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                    + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
            }
            let d = det(m)
            guard abs(d) > 1e-6 else { return nil }
            var k: [Double] = []
            for column in 0..<3 {
                var replaced = m
                for row in 0..<3 { replaced[row][column] = rhs[row] }
                k.append(det(replaced) / d)
            }
            coefficients.append(k)
            spread += points.reduce(0) { $0 + abs($1.2[c] - (k[0] + k[1] * ($1.0 - cx) + k[2] * ($1.1 - cy))) } / n
            slope = max(slope, abs(k[1]) * Double(core.width) + abs(k[2]) * Double(core.height))
        }
        // Smooth enough to be a gradient, and changing enough to matter.
        guard spread / 3 < 8, slope >= 24 else { return nil }
        return { x, y in
            let u = Double(x) - cx, v = Double(y) - cy
            func value(_ k: [Double]) -> Int { Int(max(0, min(255, (k[0] + k[1] * u + k[2] * v).rounded()))) }
            return (value(coefficients[0]), value(coefficients[1]), value(coefficients[2]))
        }
    }

    /// The candidate pixels that belong to the text: pieces (8-connected)
    /// lying mostly inside the text box. Set aside: a container edge, rule or
    /// band of another colour the padded box reaches into, which runs along
    /// the padding's edge or right across the box, and anything entirely in
    /// the padding (an ornament under a title). Returns the kept strokes and
    /// how many candidate and kept pixels fall inside the text box.
    static func strokes(_ candidates: [UInt8], area: Span, text: Span, line: Double) -> ([UInt8], raw: Int, kept: Int) {
        let w = area.width, h = area.height
        var labels = [Int32](repeating: -1, count: w * h)
        var output = [UInt8](repeating: 0, count: w * h)
        var raw = 0, kept = 0
        var stack: [Int] = [], members: [Int] = []
        let tx0 = text.x0 - area.x0, ty0 = text.y0 - area.y0, tx1 = text.x1 - area.x0, ty1 = text.y1 - area.y0
        let edgeRun = max(2, Int((line * 0.6).rounded()))
        var next: Int32 = 0
        for start in 0..<(w * h) where candidates[start] == 1 && labels[start] < 0 {
            labels[start] = next; stack = [start]; members.removeAll(keepingCapacity: true)
            var inside = 0, edge = 0
            var minX = w, maxX = -1, minY = h, maxY = -1
            var left = false, right = false
            while let i = stack.popLast() {
                members.append(i)
                let x = i % w, y = i / w
                if x >= tx0, x < tx1, y >= ty0, y < ty1 { inside += 1 }
                if x == 0 || y == 0 || x == w - 1 || y == h - 1 { edge += 1 }
                if x == 0 { left = true }
                if x == w - 1 { right = true }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < h else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < w else { continue }
                        let n = ny * w + nx
                        if candidates[n] == 1 && labels[n] < 0 { labels[n] = next; stack.append(n) }
                    }
                }
            }
            next += 1
            raw += inside
            let top = minY == 0, bottom = maxY == h - 1
            let rule = (left && right && Double(maxY - minY + 1) <= max(2, line * 0.2))
                || (top && bottom && Double(maxX - minX + 1) <= max(2, line * 0.2))
            guard inside * 2 >= members.count, edge <= edgeRun, !rule else { continue }
            kept += inside
            for i in members { output[i] = 1 }
        }
        return (output, raw, kept)
    }

    /// The box in whole pixels, top-left origin.
    static func span(_ box: OCRTextBox, width: Int, height: Int) -> Span? {
        guard box.isValid else { return nil }
        let value = Span(x0: max(0, Int((box.x * Double(width)).rounded(.down))),
                         y0: max(0, Int(((1 - box.y - box.height) * Double(height)).rounded(.down))),
                         x1: min(width, Int(((box.x + box.width) * Double(width)).rounded(.up))),
                         y1: min(height, Int(((1 - box.y) * Double(height)).rounded(.up))))
        return value.isEmpty ? nil : value
    }

    /// A square maximum filter, done as two passes.
    static func dilate(_ mask: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        guard radius > 0, width > 0, height > 0 else { return mask }
        var across = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<height {
            let row = y * width
            var last = -radius - 1
            // Distance to the nearest set pixel on the left, then on the right.
            for x in 0..<width {
                if mask[row + x] == 1 { last = x }
                if x - last <= radius { across[row + x] = 1 }
            }
            last = width + radius + 1
            for x in stride(from: width - 1, through: 0, by: -1) {
                if mask[row + x] == 1 { last = x }
                if last - x <= radius { across[row + x] = 1 }
            }
        }
        var output = [UInt8](repeating: 0, count: mask.count)
        for x in 0..<width {
            var last = -radius - 1
            for y in 0..<height {
                if across[y * width + x] == 1 { last = y }
                if y - last <= radius { output[y * width + x] = 1 }
            }
            last = height + radius + 1
            for y in stride(from: height - 1, through: 0, by: -1) {
                if across[y * width + x] == 1 { last = y }
                if last - y <= radius { output[y * width + x] = 1 }
            }
        }
        return output
    }

    struct Rebuilt {
        /// RGB8 for every pixel of the window: known pixels unchanged, masked
        /// ones rebuilt.
        var filled: [UInt8]
        /// RGB8 for every pixel of the window: the background alone, without
        /// the fine detail of the known pixels — what the soft edge blends to.
        var smooth: [UInt8]
        var fill: Fill
    }

    /// Rebuilds the masked pixels of `window` in layers: one colour, a
    /// gradient with the local detail around it, or a blend of whatever is
    /// around. Which layer is read from the known pixels in and just around
    /// `core` — the gaps between the strokes and the margin, the background
    /// the text really sits on (a little further out may already be past a
    /// card's edge).
    static func rebuild(_ bytes: [UInt8], mask: [UInt8], imageWidth: Int, core: Span, window: Span,
                        background: (Int, Int, Int)) -> Rebuilt {
        let ring = Span(x0: max(window.x0, core.x0 - 1), y0: max(window.y0, core.y0 - 1),
                        x1: min(window.x1, core.x1 + 1), y1: min(window.y1, core.y1 + 1))
        var samples: [(x: Double, y: Double, r: Int, g: Int, b: Int)] = []
        let step = max(1, Int((Double(ring.width * ring.height) / 4_000).squareRoot()))
        // Plane coordinates: 0...1 across the core.
        func u(_ x: Int) -> Double { Double(x - core.x0) / Double(max(1, core.width)) }
        func v(_ y: Int) -> Double { Double(y - core.y0) / Double(max(1, core.height)) }
        for y in stride(from: ring.y0, to: ring.y1, by: step) {
            for x in stride(from: ring.x0, to: ring.x1, by: step) where mask[y * imageWidth + x] == 0 {
                let o = (y * imageWidth + x) * 4
                samples.append((u(x), v(y), Int(bytes[o]), Int(bytes[o + 1]), Int(bytes[o + 2])))
            }
        }
        // Known pixels like the background count fully, others (an edge, a
        // shadow, the next card) hardly at all, so a fill keeps to the surface
        // the text sat on — unless the background colour is not what is
        // around the text at all (a photo), when everything counts the same.
        // Judged by the pixels right next to the erased strokes: the margin
        // may already reach past the card the text is on.
        var touching = 0, touchingLike = 0
        for y in core.y0..<core.y1 {
            for x in core.x0..<core.x1 where mask[y * imageWidth + x] == 0 {
                let next = (x > 0 && mask[y * imageWidth + x - 1] == 1) || (x + 1 < imageWidth && mask[y * imageWidth + x + 1] == 1)
                    || (y > 0 && mask[(y - 1) * imageWidth + x] == 1) || ((y + 1) * imageWidth + x < mask.count && mask[(y + 1) * imageWidth + x] == 1)
                guard next else { continue }
                let o = (y * imageWidth + x) * 4
                let r = Int(bytes[o]) - background.0, g = Int(bytes[o + 1]) - background.1, b = Int(bytes[o + 2]) - background.2
                touching += 1
                if r * r + g * g + b * b <= 48 * 48 { touchingLike += 1 }
            }
        }
        let likeCount = samples.filter {
            let r = $0.r - background.0, g = $0.g - background.1, b = $0.b - background.2
            return r * r + g * g + b * b <= 48 * 48
        }.count
        let selective = touching >= 16 ? touchingLike * 2 >= touching
            : samples.isEmpty || Double(likeCount) >= Double(samples.count) * 0.5
        guard samples.count >= 16 else {
            let blended = pushPull(bytes, mask: mask, imageWidth: imageWidth, window: window, base: nil, background: background,
                                   selective: selective)
            return Rebuilt(filled: blended.filled, smooth: blended.smooth, fill: .blended)
        }
        // Flat: the median, when nearly every sample is within 16 of it
        // (Koharu's first layer; a few stray pixels of an icon are allowed).
        // Exactly one colour, so an app's flat surfaces stay flat.
        func median(_ values: [Int]) -> Int { let sorted = values.sorted(); return sorted[sorted.count / 2] }
        let middle = (median(samples.map(\.r)), median(samples.map(\.g)), median(samples.map(\.b)))
        let near = samples.filter { abs($0.r - middle.0) <= 16 && abs($0.g - middle.1) <= 16 && abs($0.b - middle.2) <= 16 }.count
        if Double(near) >= Double(samples.count) * 0.97 {
            // One colour around the text, but with grain, or a glow or soft
            // shadow right next to the strokes: the strokes would come back as
            // a flat ghost inside it, so the local tone is carried in too.
            var edge = 0, off = 0
            for y in core.y0..<core.y1 {
                for x in core.x0..<core.x1 where mask[y * imageWidth + x] == 0 {
                    let touching = (x > 0 && mask[y * imageWidth + x - 1] == 1) || (x + 1 < imageWidth && mask[y * imageWidth + x + 1] == 1)
                        || (y > 0 && mask[(y - 1) * imageWidth + x] == 1) || ((y + 1) * imageWidth + x < mask.count && mask[(y + 1) * imageWidth + x] == 1)
                    guard touching else { continue }
                    let o = (y * imageWidth + x) * 4
                    edge += 1
                    off += abs(Int(bytes[o]) - middle.0) + abs(Int(bytes[o + 1]) - middle.1) + abs(Int(bytes[o + 2]) - middle.2)
                }
            }
            let grain = samples.reduce(0) { $0 + abs($1.r - middle.0) + abs($1.g - middle.1) + abs($1.b - middle.2) }
            if Double(grain) / Double(samples.count) > 7.5 || (edge >= 16 && Double(off) / Double(edge) > 24) {
                let flat = (Float(middle.0), Float(middle.1), Float(middle.2))
                let result = pushPull(bytes, mask: mask, imageWidth: imageWidth, window: window, base: { _, _ in flat },
                                      background: background, selective: true)
                return Rebuilt(filled: result.filled, smooth: result.smooth, fill: .flat)
            }
            var filled = [UInt8](repeating: 0, count: window.width * window.height * 3)
            var smooth = filled
            for y in window.y0..<window.y1 {
                for x in window.x0..<window.x1 {
                    let i = ((y - window.y0) * window.width + x - window.x0) * 3, o = (y * imageWidth + x) * 4
                    smooth[i] = UInt8(middle.0); smooth[i + 1] = UInt8(middle.1); smooth[i + 2] = UInt8(middle.2)
                    if mask[y * imageWidth + x] == 1 {
                        filled[i] = UInt8(middle.0); filled[i + 1] = UInt8(middle.1); filled[i + 2] = UInt8(middle.2)
                    } else {
                        filled[i] = bytes[o]; filled[i + 1] = bytes[o + 1]; filled[i + 2] = bytes[o + 2]
                    }
                }
            }
            return Rebuilt(filled: filled, smooth: smooth, fill: .flat)
        }
        // A gradient: one plane per channel, by least squares; the detail
        // around it (a glow, paper grain) is then carried in by push-pull, so
        // the fill matches the pixels right next to it.
        var plane: [[Double]] = []
        var fits = true
        for channel in 0..<3 {
            func value(_ s: (x: Double, y: Double, r: Int, g: Int, b: Int)) -> Double { Double(channel == 0 ? s.r : (channel == 1 ? s.g : s.b)) }
            var sxx = 0.0, sxy = 0.0, syy = 0.0, sx = 0.0, sy = 0.0, n = 0.0, sv = 0.0, sxv = 0.0, syv = 0.0
            for s in samples {
                let v = value(s)
                sxx += s.x * s.x; sxy += s.x * s.y; syy += s.y * s.y; sx += s.x; sy += s.y; n += 1
                sv += v; sxv += s.x * v; syv += s.y * v
            }
            // Solve [n sx sy; sx sxx sxy; sy sxy syy] [a b c] = [sv sxv syv] by Cramer's rule.
            let m = [[n, sx, sy], [sx, sxx, sxy], [sy, sxy, syy]], rhs = [sv, sxv, syv]
            func det(_ a: [[Double]]) -> Double {
                a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                    + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
            }
            let d = det(m)
            guard abs(d) > 1e-9 else { fits = false; break }
            var coefficients: [Double] = []
            for column in 0..<3 {
                var replaced = m
                for row in 0..<3 { replaced[row][column] = rhs[row] }
                coefficients.append(det(replaced) / d)
            }
            let deviations = samples.map { abs(value($0) - (coefficients[0] + coefficients[1] * $0.x + coefficients[2] * $0.y)) }
            let within = deviations.filter { $0 <= 16 }.count
            if deviations.reduce(0, +) / Double(deviations.count) >= 10 || Double(within) < Double(samples.count) * 0.95 { fits = false; break }
            plane.append(coefficients)
        }
        if fits {
            let base: (Int, Int) -> (Float, Float, Float) = { x, y in
                let a = u(x), b = v(y)
                return (Float(plane[0][0] + plane[0][1] * a + plane[0][2] * b), Float(plane[1][0] + plane[1][1] * a + plane[1][2] * b),
                        Float(plane[2][0] + plane[2][1] * a + plane[2][2] * b))
            }
            let result = pushPull(bytes, mask: mask, imageWidth: imageWidth, window: window, base: base, background: background,
                                  selective: true)
            return Rebuilt(filled: result.filled, smooth: result.smooth, fill: .gradient)
        }
        let blended = pushPull(bytes, mask: mask, imageWidth: imageWidth, window: window, base: nil, background: background,
                               selective: selective)
        return Rebuilt(filled: blended.filled, smooth: blended.smooth, fill: .blended)
    }

    /// Push–pull (Gortler et al., 1996) over one window: the known pixels are
    /// averaged into a pyramid and pulled back down into the masked ones, a
    /// soft continuation with no visible edge. With a `base` (a fitted
    /// gradient) only the difference from it is carried, so the gradient
    /// stays exact and the detail around it carries on.
    /// - Parameter selective: known pixels unlike the background (or, with a
    ///   base, far from it) count only where nothing else is near, so a hole
    ///   on a card is filled from the card and not from what lies past its
    ///   edge or a speck left inside a letter.
    static func pushPull(_ bytes: [UInt8], mask: [UInt8], imageWidth: Int, window: Span,
                         base: ((Int, Int) -> (Float, Float, Float))?, background: (Int, Int, Int),
                         selective: Bool) -> (filled: [UInt8], smooth: [UInt8]) {
        let w0 = window.width, h0 = window.height
        guard w0 > 0, h0 > 0 else { return ([], []) }
        var bases = [Float](repeating: 0, count: base == nil ? 0 : w0 * h0 * 3)
        if let base {
            for y in 0..<h0 {
                for x in 0..<w0 {
                    let value = base(window.x0 + x, window.y0 + y), i = (y * w0 + x) * 3
                    bases[i] = value.0; bases[i + 1] = value.1; bases[i + 2] = value.2
                }
            }
        }
        // Each level: premultiplied value and a weight capped at 1.
        var widths = [w0], heights = [h0]
        var colors: [[Float]] = [], weights: [[Float]] = []
        var color = [Float](repeating: 0, count: w0 * h0 * 3), weight = [Float](repeating: 0, count: w0 * h0)
        for y in 0..<h0 {
            for x in 0..<w0 {
                let source = (window.y0 + y) * imageWidth + window.x0 + x
                guard mask[source] == 0 else { continue }
                let i = y * w0 + x
                var r = Float(bytes[source * 4]), g = Float(bytes[source * 4 + 1]), b = Float(bytes[source * 4 + 2])
                let like: Bool
                if base != nil {
                    r -= bases[i * 3]; g -= bases[i * 3 + 1]; b -= bases[i * 3 + 2]
                    like = r * r + g * g + b * b <= 48 * 48
                } else {
                    let dr = r - Float(background.0), dg = g - Float(background.1), db = b - Float(background.2)
                    like = dr * dr + dg * dg + db * db <= 48 * 48
                }
                let counted: Float = !selective || like ? 1 : 0.000_001
                weight[i] = counted
                color[i * 3] = r * counted; color[i * 3 + 1] = g * counted; color[i * 3 + 2] = b * counted
            }
        }
        colors.append(color); weights.append(weight)
        // Pull: average down until one pixel is left.
        while widths.last! > 1 || heights.last! > 1 {
            let fw = widths.last!, fh = heights.last!
            let cw = (fw + 1) / 2, ch = (fh + 1) / 2
            let fine = colors.last!, fineWeight = weights.last!
            var coarse = [Float](repeating: 0, count: cw * ch * 3), coarseWeight = [Float](repeating: 0, count: cw * ch)
            for y in 0..<ch {
                for x in 0..<cw {
                    var r: Float = 0, g: Float = 0, b: Float = 0, total: Float = 0
                    for dy in 0..<2 where y * 2 + dy < fh {
                        for dx in 0..<2 where x * 2 + dx < fw {
                            let i = (y * 2 + dy) * fw + x * 2 + dx
                            r += fine[i * 3]; g += fine[i * 3 + 1]; b += fine[i * 3 + 2]; total += fineWeight[i]
                        }
                    }
                    let i = y * cw + x
                    guard total > 0 else { continue }
                    let kept = min(1, total)
                    // Premultiplied by the capped weight.
                    coarse[i * 3] = r / total * kept; coarse[i * 3 + 1] = g / total * kept; coarse[i * 3 + 2] = b / total * kept
                    coarseWeight[i] = kept
                }
            }
            colors.append(coarse); weights.append(coarseWeight); widths.append(cw); heights.append(ch)
        }
        // The top: a window with nothing known takes the background colour
        // (or, with a base, the base itself).
        let top = colors.count - 1
        if weights[top][0] < 1 {
            let missing = 1 - weights[top][0]
            if base == nil {
                colors[top][0] += missing * Float(background.0); colors[top][1] += missing * Float(background.1)
                colors[top][2] += missing * Float(background.2)
            }
            weights[top][0] = 1
        }
        // Push: fill each level from the one above, bilinearly. Level 0 also
        // keeps what came from above for every pixel: the smooth background.
        var smoothValues = [Float](repeating: 0, count: w0 * h0 * 3)
        for level in stride(from: top - 1, through: 0, by: -1) {
            let fw = widths[level], fh = heights[level], cw = widths[level + 1], ch = heights[level + 1]
            let coarse = colors[level + 1]
            for y in 0..<fh {
                let cy = max(0, min(Float(ch - 1), (Float(y) + 0.5) / 2 - 0.5))
                let y0 = Int(cy), y1 = min(ch - 1, y0 + 1), ty = cy - Float(y0)
                for x in 0..<fw {
                    let i = y * fw + x
                    let w = weights[level][i]
                    guard w < 1 || level == 0 else { continue }
                    let cx = max(0, min(Float(cw - 1), (Float(x) + 0.5) / 2 - 0.5))
                    let x0 = Int(cx), x1 = min(cw - 1, x0 + 1), tx = cx - Float(x0)
                    for c in 0..<3 {
                        let a = coarse[(y0 * cw + x0) * 3 + c] * (1 - tx) + coarse[(y0 * cw + x1) * 3 + c] * tx
                        let b = coarse[(y1 * cw + x0) * 3 + c] * (1 - tx) + coarse[(y1 * cw + x1) * 3 + c] * tx
                        let above = a * (1 - ty) + b * ty
                        if level == 0 { smoothValues[i * 3 + c] = above }
                        if w < 1 { colors[level][i * 3 + c] += (1 - w) * above }
                    }
                    weights[level][i] = 1
                }
            }
        }
        if top == 0 { for c in 0..<3 { smoothValues[c] = colors[0][c] } }
        var filled = [UInt8](repeating: 0, count: w0 * h0 * 3), smooth = filled
        for y in 0..<h0 {
            for x in 0..<w0 {
                let source = (window.y0 + y) * imageWidth + window.x0 + x
                let i = (y * w0 + x) * 3
                for c in 0..<3 {
                    let offset = bases.isEmpty ? 0 : bases[i + c]
                    smooth[i + c] = UInt8(max(0, min(255, (smoothValues[i + c] + offset).rounded())))
                    // Known pixels stay exactly as they were, however little they counted.
                    filled[i + c] = mask[source] == 0 ? bytes[source * 4 + c]
                        : UInt8(max(0, min(255, (colors[0][i + c] + offset).rounded())))
                }
            }
        }
        return (filled, smooth)
    }
}

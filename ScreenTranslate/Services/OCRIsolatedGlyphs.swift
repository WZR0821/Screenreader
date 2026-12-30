import CoreGraphics
import CoreText
import Foundation

/// Check isolated marks against visible ink. Do not balance brackets or
/// supply default field values from text alone.
enum OCRIsolatedGlyphs {
    private struct Glyph {
        let box: CGRect
        let ink: [Bool]
        var middleInk = 0
        var aspect: Double { box.width / box.height }

        /// A zero has two sides and a continuous open centre. A loop
        /// ending halfway down a 6, 8 or 9 cannot match that outline.
        var hasTallCounter: Bool {
            (9...22).allSatisfy { y in
                let row = y * 20
                return ink[row..<(row + 8)].contains(true)
                    && !ink[(row + 8)..<(row + 12)].contains(true)
                    && ink[(row + 12)..<(row + 20)].contains(true)
            }
        }

        var isSlash: Bool {
            guard (0.3...0.75).contains(aspect) else { return false }
            return (2...29).allSatisfy { y in
                let row = (0..<20).filter { ink[y * 20 + $0] }
                guard let left = row.first, let right = row.last, right - left < 8 else { return false }
                return abs(Double(left + right) / 2 - (17.5 - Double(y) * 0.52)) < 3
            }
        }

        // Two tilted strokes can overlap in their column projections.
        // Require a strip of background between them on every scanline.
        var separatedStrokes: [CGRect]? {
            guard (0.7...1.6).contains(aspect) else { return nil }
            var left = 0, right = 20
            for y in 0..<32 {
                let runs = (0..<20).split { !ink[y * 20 + $0] }
                guard runs.count == 2, runs[1].startIndex - runs[0].endIndex >= 2,
                      abs(runs[0].count - runs[1].count) <= 3 else { return nil }
                left = max(left, runs[0].endIndex)
                right = min(right, runs[1].startIndex)
            }
            guard left <= 11, right >= 9 else { return nil }
            let scale = box.width / 20
            return [CGRect(x: box.minX, y: box.minY, width: CGFloat(left) * scale, height: box.height),
                    CGRect(x: box.minX + CGFloat(right) * scale, y: box.minY,
                           width: CGFloat(20 - right) * scale, height: box.height)]
        }

        var slantedStroke: Bool {
            guard (0.25...0.75).contains(aspect) else { return false }
            func center(_ row: Int) -> Int? {
                let dots = (0..<20).filter { ink[row * 20 + $0] }
                guard let a = dots.first, let b = dots.last, dots.count == b - a + 1 else { return nil }
                return a + b
            }
            guard let top = center(3), let bottom = center(28) else { return false }
            return top - bottom >= 8
        }

        func similarity(to other: Glyph) -> Double {
            guard abs(log(aspect / other.aspect)) < 0.24 else { return 0 }
            var common = 0, total = 0
            for i in ink.indices where ink[i] || other.ink[i] {
                total += 1
                if ink[i] && other.ink[i] { common += 1 }
            }
            return Double(common) / Double(max(1, total))
        }
    }

    /// Runs of nonempty columns. The label and any neighbouring rows are
    /// outside the region, so adjacent digits remain separate. Reject busy
    /// backgrounds and clipped strokes instead of interpreting them as text.
    private static func glyphs(_ image: CGImage, in rect: CGRect, threshold: Int = 96,
                               measureStems: Bool = false, separateDisconnected: Bool = false) -> [Glyph] {
        let area = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard !area.isNull, area.width >= 4, area.height >= 8, area.width <= 2048, area.height <= 256,
              let crop = image.cropping(to: area) else { return [] }
        let w = crop.width, h = crop.height
        var pixels = [UInt8](repeating: 0, count: w * h)
        let rendered = pixels.withUnsafeMutableBytes { data -> Bool in
            guard let ctx = CGContext(data: data.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard rendered else { return [] }
        let border = (pixels.prefix(w) + pixels.suffix(w)).sorted()
        let bg = Int(border[w])
        guard Int(border[w + w / 2]) - Int(border[w / 2]) <= 18 else { return [] }
        func dark(_ x: Int, _ y: Int) -> Bool { abs(Int(pixels[y * w + x]) - bg) >= threshold }
        var output: [Glyph] = []
        var start = 0, top = h, bottom = -1
        for x in 0...w {
            var columnTop = h, columnBottom = -1
            var connected = !separateDisconnected || start == x
            if x < w {
                for y in 0..<h where dark(x, y) {
                    columnTop = min(columnTop, y)
                    columnBottom = y
                    // A period and the crossbar of the next letter can
                    // occupy adjacent columns but be many rows apart.
                    if !connected, x > 0 {
                        connected = dark(x - 1, y) || (y > 0 && dark(x - 1, y - 1))
                            || (y + 1 < h && dark(x - 1, y + 1))
                    }
                }
            }
            let occupied = columnBottom >= columnTop
            if occupied && connected {
                top = min(top, columnTop)
                bottom = max(bottom, columnBottom)
                continue
            }
            if x - start >= 2, bottom >= top {
                let box = CGRect(x: start, y: top, width: x - start, height: bottom - top + 1)
                var ink: [Bool] = []
                for j in 0..<32 {
                    let row = top + (2 * j + 1) * (bottom - top + 1) / 64
                    for i in 0..<20 { ink.append(dark(start + (2 * i + 1) * (x - start) / 40, row)) }
                }
                var glyph = Glyph(box: box.offsetBy(dx: area.minX, dy: area.minY), ink: ink)
                if measureStems, box.width < box.height * 0.2 {
                    // Count the antialiased edges too. Two stems can have
                    // identical integer bounds yet different stroke weights.
                    for j in max(0, start - 1)..<min(w, x + 1) {
                        glyph.middleInk += abs(Int(pixels[(top + bottom) / 2 * w + j]) - bg)
                    }
                }
                output.append(glyph)
            }
            start = occupied ? x : x + 1
            top = columnTop
            bottom = columnBottom
        }
        return output
    }

    private static func reference(_ character: Character, font: CTFont, threshold: Int = 145) -> Glyph? {
        var code = character.utf16.first!, glyph = CGGlyph()
        guard CTFontGetGlyphsForCharacters(font, &code, &glyph, 1),
              let context = CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 320,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
        context.setFillColor(gray: 0, alpha: 1)
        var point = CGPoint(x: 10, y: 20)
        CTFontDrawGlyphs(font, &glyph, &point, 1, context)
        guard let image = context.makeImage() else { return nil }
        return glyphs(image, in: CGRect(x: 0, y: 0, width: 80, height: 80), threshold: threshold).first
    }

    /// Check an inline shell fragment without classifying its surrounding
    /// sentence as code. Vision's substring box can include part of the next
    /// word, so anchor the run at the prompt and crop to complete glyphs.
    static func inlineCommand(_ original: String, image: CGImage, in rect: CGRect,
                              joinedLeft: Bool = false, joinedRight: Bool = false,
                              readings: (CGImage) throws -> [Set<String>]) rethrows -> String? {
        let letters = Array(original.filter { !$0.isWhitespace })
        guard (4...48).contains(letters.count), let prompt = letters.first, "$%".contains(prompt),
              (16...100).contains(rect.height), rect.width < 1150 else { return nil }
        let area = rect.insetBy(dx: -rect.height, dy: -rect.height * 0.2)
        func locate(_ threshold: Int) -> (marks: [Glyph], spaceBefore: Bool, spaceAfter: Bool)? {
            let all = glyphs(image, in: area, threshold: threshold, measureStems: true)
            let starts = all.indices.filter { i in
                let mark = all[i]
                guard abs(mark.box.minX - rect.minX) <= rect.height * 0.6,
                      i + letters.count <= all.count, (0.5...1.25).contains(mark.box.height / rect.height),
                      abs(mark.box.midY - rect.midY) < rect.height * 0.23 else { return false }
                let last = all[i + letters.count - 1].box
                guard abs(last.maxX - rect.maxX) <= rect.height * 0.95 else { return false }
                guard let system = CTFontCreateUIFontForLanguage(.system, 42, nil) else { return false }
                guard let sample = reference(prompt, font: system) else { return false }
                return mark.similarity(to: sample) >= 0.68
            }
            guard starts.count == 1, let start = starts.first else { return nil }
            let end = start + letters.count
            let space = all[start].box.height * 0.34
            return (Array(all[start..<end]),
                    start > 0 && all[start].box.minX - all[start-1].box.maxX >= space,
                    end < all.count && all[end].box.minX - all[end-1].box.maxX >= space)
        }
        guard let light = locate(85), let dark = locate(145) else { return nil }
        let first = light.marks, second = dark.marks
        guard zip(first, second).allSatisfy({ abs($0.box.midX - $1.box.midX) < 1.6 && abs($0.box.midY - $1.box.midY) < 1.6 })
        else { return nil }
        let bounds = first.reduce(CGRect.null) { $0.union($1.box) }
        let em = first[0].box.height
        guard bounds.width <= 800, bounds.height <= 115, em >= 15,
              let crop = image.cropping(to: bounds.insetBy(dx: -0.20 * em, dy: -0.45 * em).integral) else { return nil }
        // No insertion, spelling correction or command dictionary. Both
        // local reads must include the same non-space characters. A capital
        // I can only become a lowercase l when another printed lowercase l
        // in this same fragment confirms its shape, baseline and height.
        let votes = try readings(crop)
        guard votes.count == 2 else { return nil }
        var result = ""
        for i in letters.indices {
            var c = letters[i]
            if c == "I" {
                // Option and subcommand case is significant. Never case-fold a flag.
                guard i == 1 else { return nil }
                let matches = letters.indices.contains { j in
                    guard letters[j] == "l" else { return false }
                    return [first, second].allSatisfy { marks in
                        let a = marks[i].box, b = marks[j].box
                        // The same weight can differ by a few grey levels
                        // from pixel rounding at the two edges.
                        return marks[i].middleInk > 0 && abs(marks[i].middleInk - marks[j].middleInk) <= 4
                            && a.height >= 20 && a.width < a.height * 0.2
                            && abs(a.minY - b.minY) < 1 && abs(a.maxY - b.maxY) < 1
                            && abs(a.width - b.width) <= 1 && marks[i].ink.filter { $0 }.count >= 540
                            && marks[j].ink.filter { $0 }.count >= 540
                    }
                }
                guard matches else { return nil }
                c = "l"
            }
            if i > 0 {
                let gaps = [first, second].map { ($0[i].box.minX - $0[i - 1].box.maxX) / $0[0].box.height }
                if gaps.allSatisfy({ (0.34...1.1).contains($0) }) {
                    result.append(" ")
                } else if i == 1 || !gaps.allSatisfy({ $0 < 0.27 }) { return nil }
                if c == "-", ![first, second].allSatisfy({ $0[i].box.width > 2.4 * $0[i].box.height }) { return nil }
            }
            result.append(c)
        }
        let compact = result.filter { !$0.isWhitespace }
        guard votes.allSatisfy({ $0.contains(compact) }) else { return nil }
        if joinedLeft && light.spaceBefore && dark.spaceBefore { result = " " + result }
        if joinedRight && light.spaceAfter && dark.spaceAfter { result += " " }
        return result
    }



    /// Resolve only differences between the line read and two agreeing crop
    /// reads. Require separate, square glyphs in the original image. A match
    /// must survive two ink thresholds and beat the old shape at both.
    static func confirmsLabel(original: String, candidate: String, image: CGImage, in rect: CGRect) -> Bool {
        guard original != candidate, (2...8).contains(original.count), original.count == candidate.count,
              rect.height >= 18, rect.height <= 55 else { return false }
        let area = rect.insetBy(dx: -2, dy: -4)
        let light = glyphs(image, in: area, threshold: 45)
        let dark = glyphs(image, in: area, threshold: 65)
        guard light.count == original.count, dark.count == light.count else { return false }
        for (i, pair) in zip(original, candidate).enumerated() where pair.0 != pair.1 {
            let samples = [light[i], dark[i]]
            guard samples.allSatisfy({ $0.box.height >= 16 && (0.75...1.25).contains($0.aspect)
                && (0.65...1.12).contains($0.box.height / rect.height)
                && abs($0.box.midY - rect.midY) < 0.18 * rect.height }) else { return false }
            // The visible ink of a square Han glyph is a little smaller than
            // its em square. Allow for grid fitting at nearby raster sizes.
            let size = Int((light[i].box.height / 0.92).rounded())
            let fonts = ((size - 2)...(size + 2)).map {
                CTFontCreateWithName("PingFangSC-Regular" as CFString, CGFloat($0), nil)
            }
            func shapes(_ character: Character) -> [Glyph] {
                fonts.flatMap { font in [80, 120, 160].compactMap { reference(character, font: font, threshold: $0) } }
            }
            let before = shapes(pair.0), after = shapes(pair.1)
            for glyph in samples {
                guard let old = before.map({ glyph.similarity(to: $0) }).max(),
                      let new = after.map({ glyph.similarity(to: $0) }).max(),
                      new >= 0.85, new - old >= 0.12 else { return false }
            }
        }
        return true
    }

    private static let digits: [(Character, [Glyph])] = {
        // Grid fitting can shift a narrow stroke by a whole pixel. Compare
        // against several raster sizes, keeping one vote per digit.
        let fonts = [24, 28, 32, 36, 40].compactMap { CTFontCreateUIFontForLanguage(.system, CGFloat($0), nil) }
        return "0123456789".map { c in
            (c, fonts.flatMap { font in [85, 145].compactMap { reference(c, font: font, threshold: $0) } })
        }
    }()

    private static func digit(_ glyph: Glyph) -> Character? {
        let tallCounter = glyph.hasTallCounter
        let scores = digits.map { c, samples in
            (c, samples.filter { $0.hasTallCounter == tallCounter }.map { glyph.similarity(to: $0) }.max() ?? 0)
        }.sorted { $0.1 > $1.1 }
        guard scores.count == 10, scores[0].1 >= 0.72, scores[0].1 - scores[1].1 >= 0.12 else { return nil }
        return scores[0].0
    }

    /// In mixed Han / Latin labels Vision can read the same angled pair
    /// as one straight and one curly quote. Require both pairs in the ink.
    private static func reviewSlantedQuotes(_ line: inout RecognizedLine, image: CGImage,
                                            area: inout CGRect, em: CGFloat) {
        let text = line.text
        let closed = text.last == "\"" || text.last == "”"
        guard (closed && text.contains("\"")) || (!closed && text.last?.isLetter == true && text.contains(".")) else { return }
        let quotes = text.indices.filter { text[$0] == "\"" || text[$0] == "“" || text[$0] == "”" }
        guard quotes.count == (closed ? 2 : 1), text[quotes[0]] != "”",
              text[..<quotes[0]].contains(where: { $0.isLetter && ScreenArrangement.isCJK($0) })
        else { return }
        // A clipped observation can stop one letter before the closing
        // strokes. Extend only the search, never the recorded line box.
        var search = area
        if !closed { search.size.width += em }
        let marks = glyphs(image, in: search, threshold: 135)
        let strokes = marks.filter {
            $0.box.maxY < area.midY && (0.12...0.36).contains($0.box.height / em) && $0.slantedStroke
        }.map(\.box)
        guard strokes.count == 4, strokes[2].minX - strokes[1].maxX > em,
              abs(strokes[3].maxX - (area.maxX - em * 0.25)) < em * (closed ? 0.55 : 1) else { return }
        for i in [0, 2] {
            let a = strokes[i], b = strokes[i + 1]
            guard b.minX - a.maxX < em * 0.16, abs(a.midY - b.midY) < em * 0.07,
                  abs(a.height - b.height) < em * 0.08 else { return }
        }
        if !closed {
            guard marks.suffix(2).map(\.box) == Array(strokes.suffix(2)), let last = marks.dropLast(2).last,
                  last.box.height > em * 0.32, strokes[2].minX - last.box.maxX < em * 0.18 else { return }
            area = search
        }
        let end = closed ? quotes[1] : text.endIndex
        line.text = text[..<quotes[0]] + "“" + text[text.index(after: quotes[0])..<end] + "”"
    }

    /// On a mixed Japanese line Vision can merge two narrow stems before
    /// a dotted i. Require both full stems and the separate dot in the
    /// source pixels. Do not infer the spelling of a name from a dictionary.
    static func reviewName(_ line: inout RecognizedLine, image: CGImage) {
        let text = line.text
        guard !line.vertical, abs(line.slope) < 0.03, text.contains("li"),
              let name = text.range(of: #"^(?:[A-Z][a-z]+ ){1,3}[A-Z][a-z]+(?=\s*[\p{Han}\p{Hiragana}\p{Katakana}]|$)"#,
                                    options: .regularExpression),
              let pair = text[name].range(of: "li"), pair.lowerBound > text.startIndex,
              text[text.index(before: pair.lowerBound)] != "l" else { return }
        let em = line.height * Double(image.height)
        guard (20...112).contains(em), text[name].count < 48 else { return }
        let rect = CGRect(x: line.x * Double(image.width), y: (1 - line.y - line.height) * Double(image.height),
                          width: line.width * Double(image.width), height: em)
        let marks = glyphs(image, in: rect.insetBy(dx: -em * 0.2, dy: -em * 0.25))
        let index = text[..<pair.lowerBound].filter { !$0.isWhitespace }.count
        let count = text[name].filter { !$0.isWhitespace }.count + 1
        guard marks.count >= count, index + 2 < count else { return }
        let a = marks[index], b = marks[index + 1], dotted = marks[index + 2]
        func emptyRows(_ mark: Glyph) -> Int {
            (0..<32).filter { !mark.ink[($0 * 20)..<($0 * 20 + 20)].contains(true) }.count
        }
        guard [a, b, dotted].allSatisfy({ $0.aspect < 0.23 && $0.box.height >= em * 0.53 }),
              abs(a.box.minY - b.box.minY) <= 2, abs(a.box.maxY - b.box.maxY) <= 2,
              abs(a.box.maxY - dotted.box.maxY) <= 2, a.similarity(to: b) >= 0.82,
              b.box.minX - a.box.maxX < em * 0.23, dotted.box.minX - b.box.maxX < em * 0.23,
              emptyRows(a) == 0, emptyRows(b) == 0, (2...10).contains(emptyRows(dotted)) else { return }
        if !line.alternatives.contains(text) { line.alternatives.append(text) }
        line.text.insert("l", at: pair.lowerBound)
    }

    /// Mixed-script OCR sometimes leaves a space after a period, joins
    /// the extension to a Han character or loses a letter next to a quote.
    /// Keep the first pass unless there is a unique, tightly set baseline
    /// dot and the ink of every character of a supported extension agrees.
    static func reviewFilename(_ line: inout RecognizedLine, image: CGImage) {
        guard !line.vertical, abs(line.slope) < 0.03, line.text.utf8.count < 512,
              line.text.contains(where: { $0.isASCII && $0.isLetter }) else { return }
        let em = CGFloat(line.height) * CGFloat(image.height)
        guard (18...128).contains(em) else { return }
        let middle = CGFloat(1 - line.y - line.height / 2) * CGFloat(image.height)
        var area = CGRect(x: line.x * Double(image.width), y: middle - em * 0.8,
                          width: line.width * Double(image.width), height: em * 1.6).insetBy(dx: -em * 0.25, dy: 0)
        reviewSlantedQuotes(&line, image: image, area: &area, em: em)
        let text = line.text
        let labels = ScreenFilenames.quotedLabel.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard labels.count == 1, let range = Range(labels[0].range, in: text) else { return }
        let body = text[range].dropFirst().dropLast()
        let runs = body.split { !$0.isSymbol && (!$0.isASCII || !$0.isLetter && !$0.isNumber) }
        struct Candidate {
            let span: Range<String.Index>
            let name: String
            var replaced: (offset: Int, letter: Character)?
        }
        var candidates: [Candidate] = []
        for run in runs where run.count >= 2 {
            let left = body[..<run.startIndex]
            let right = body[run.endIndex...]
            guard let last = left.lastIndex(where: { !$0.isWhitespace }), last > body.startIndex else { continue }
            let punctuation = body[last].isPunctuation
            let split = body[last] == "." && left.last?.isWhitespace == true
            let terminal = right.allSatisfy(\.isWhitespace)
            guard body[last] == "." || (terminal && (punctuation || ScreenArrangement.isCJK(body[last]))) else { continue }
            let start = punctuation ? last : run.startIndex
            let ext = run.lowercased()
            if ScreenPages.fileExtensions.contains(ext) {
                guard split || left.last != "." else { continue }
                candidates.append(Candidate(span: start..<run.endIndex, name: String(run)))
                continue
            }
            if left.last == ".", run.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                // One substituted character is only a hypothesis. Require
                // a distinctively better shape than the original below.
                for name in ScreenPages.fileExtensions where name.count == run.count {
                    let changes = zip(ext, name).enumerated().filter { $0.element.0 != $0.element.1 }
                    guard changes.count == 1, let change = changes.first else { continue }
                    var fixed = Array(run)
                    let old = fixed[change.offset], new = change.element.1
                    fixed[change.offset] = old.isUppercase ? Character(new.uppercased()) : new
                    candidates.append(Candidate(span: start..<run.endIndex, name: String(fixed),
                                                replaced: (change.offset, old)))
                }
            }
            if terminal {
                // A symbol in place of a letter is uncertain. Verify it
                // and any missing last letter separately against the ink.
                let prefix = run.prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }
                guard !prefix.isEmpty, run.count - prefix.count <= 1 else { continue }
                for name in ScreenPages.fileExtensions where name.count == ext.count + 1 && name.hasPrefix(prefix.lowercased()) {
                    let tail = String(name.dropFirst(prefix.count))
                    let fixed = String(prefix) + (prefix.last?.isUppercase == true ? tail.uppercased() : tail)
                    candidates.append(Candidate(span: start..<body.endIndex, name: fixed))
                }
            }
        }
        guard !candidates.isEmpty else { return }
        let marks = glyphs(image, in: area, separateDisconnected: true)
        let dots = marks.indices.dropFirst().dropLast().filter { i in
            let dot = marks[i].box, previous = marks[i - 1].box
            return (0.06...0.2).contains(dot.height / em) && (0.72...1.35).contains(marks[i].aspect)
                && dot.midY > middle + 0.08 * em && dot.midY < middle + 0.48 * em
                && previous.height > 0.32 * em && dot.minX - previous.maxX < 0.20 * em
        }
        guard !dots.isEmpty else { return }
        let periods = text.indices.filter { text[$0] == "." }
        // Grid fitting matters on narrow ascenders. Reuse each reference
        // across the hypotheses, including the original character.
        let fonts = [32, 42, 48, 55, 64].compactMap { CTFontCreateUIFontForLanguage(.system, CGFloat($0), nil) }
        var shapes: [Character: [Glyph]] = [:]
        func score(_ character: Character, at letter: Glyph) -> Double {
            if shapes[character] == nil {
                shapes[character] = fonts.flatMap { font in
                    [85, 145].compactMap { reference(character, font: font, threshold: $0) }
                }
            }
            return shapes[character]?.map { letter.similarity(to: $0) }.max() ?? 0
        }
        let matches = candidates.filter { candidate in
            // Multiple files can share the very same extension. Match the
            // dots in reading order, never borrow the other file's letters.
            let dot: Int
            if periods.count == dots.count, let index = periods.firstIndex(of: candidate.span.lowerBound) {
                dot = dots[index]
            } else if periods.isEmpty && dots.count == 1 {
                dot = dots[0]
            } else { return false }
            let name = candidate.name
            let end = dot + 1 + name.count
            guard end < marks.count else { return false }
            let next = marks[end].box
            guard next.minX - marks[end - 1].box.maxX > 0.21 * em || next.maxY < middle else { return false }
            for (i, c) in zip((dot + 1)..<end, name) {
                let letter = marks[i]
                guard letter.box.minX - marks[i - 1].box.maxX < 0.18 * em,
                      (0.32...1.06).contains(letter.box.height / em) else { return false }
                let confidence = score(c, at: letter)
                guard confidence >= 0.80 else { return false }
                if let old = candidate.replaced, i == dot + 1 + old.offset {
                    guard confidence >= 0.85, confidence - score(old.letter, at: letter) >= 0.12 else { return false }
                }
            }
            return true
        }
        guard matches.count == 1, let match = matches.first else { return }
        line.text.replaceSubrange(match.span, with: "." + match.name)
    }

    /// Vision can read the two raised strokes of a double quote as both
    /// the quote and a parenthesis. Look beyond the reported line end so
    /// a real closing parenthesis, even on a wrapped line, remains intact.
    static func reviewClosingQuote(_ line: inout RecognizedLine, image: CGImage) {
        guard !line.vertical, abs(line.slope) < 0.03,
              line.text.last == "）" || line.text.last == ")",
              !line.text.contains(where: { $0 == "(" || $0 == "（" }) else { return }
        let body = line.text.dropLast()
        guard let last = body.last, last == "”" || last == "\"",
              body.dropLast().contains(last == "”" ? "“" : "\"") else { return }
        let em = CGFloat(line.height) * CGFloat(image.height)
        let right = CGFloat(line.x + line.width) * CGFloat(image.width)
        let middle = CGFloat(1 - line.y - line.height / 2) * CGFloat(image.height)
        guard (18...128).contains(em), right + em < CGFloat(image.width) else { return }
        let area = CGRect(x: right - 3 * em, y: middle - em * 0.8, width: 4.5 * em, height: 1.6 * em)
        for threshold in [35, 135] {
            let end = glyphs(image, in: area, threshold: threshold).suffix(3)
            var marks = end.map(\.box)
            if let pair = end.last?.separatedStrokes, let stem = end.dropLast().last {
                marks = [stem.box] + pair
            }
            guard marks.count == 3 else { return }
            let stem = marks[0], a = marks[1], b = marks[2]
            guard stem.height >= em * 0.5, abs(stem.midY - middle) < em * 0.25,
                  abs(b.maxX - right) < em * 0.65,
                  a.minX - stem.maxX < em * 0.45, b.minX - a.maxX < em * 0.16,
                  abs(a.midY - b.midY) < em * 0.07, abs(a.height - b.height) < em * 0.08 else { return }
            for mark in [a, b] {
                let relativeHeight = mark.height / stem.height
                guard (0.12...0.46).contains(relativeHeight), mark.width <= mark.height,
                      mark.maxY < stem.midY, abs(mark.minY - stem.minY) < em * 0.2 else { return }
            }
        }
        line.text = String(body)
    }

    static func quantities(in lines: inout [RecognizedLine], image: CGImage) {
        let w = Double(image.width), h = Double(image.height)
        for label in lines where !label.vertical && ScreenArrangement.isQuantityLabel(label.text) {
            let mid = label.y + label.height / 2, start = label.x + label.width
            let peers = lines.indices.filter {
                lines[$0].x >= start && abs(lines[$0].y + lines[$0].height / 2 - mid) < 0.8 * max(lines[$0].height, label.height)
            }
            guard peers.isEmpty || (peers.count == 1 && ["I", "l", "|", "!", "丨"].contains(lines[peers[0]].text)) else { continue }
            let em = label.height * h
            let region = CGRect(x: start * w + 0.15 * em, y: (1 - mid) * h - 0.75 * em,
                                width: (1 - start) * w - 0.15 * em, height: 1.5 * em)
            let first = glyphs(image, in: region, threshold: 85)
            guard (1...3).contains(first.count), first.allSatisfy({
                (0.5...1.12).contains($0.box.height / em) && abs($0.box.midY - region.midY) < 0.22 * em
            }), zip(first, first.dropFirst()).allSatisfy({ $1.box.minX - $0.box.maxX < 0.38 * em }) else { continue }
            let second = glyphs(image, in: region, threshold: 145)
            let a = first.compactMap(digit), b = second.compactMap(digit)
            guard first.count == second.count, a.count == first.count, b.count == second.count,
                  let value = OCRFieldReview.agreedValue(String(a), String(b)) else { continue }
            let box = first.reduce(CGRect.null) { $0.union($1.box) }
            let number = RecognizedLine(text: value, x: box.minX / w, y: 1 - box.maxY / h,
                                        width: box.width / w, height: box.height / h, confidence: 0.8)
            if let index = peers.first { lines[index] = number } else { lines.append(number) }
        }
    }

    /// In monospaced Latin code a gap of one cell is different from a space.
    /// Only align characters to ink when every non-space has its own run.
    private static func verifiedStatement(_ text: String, marks: [Glyph]) -> String {
        let letters = text.filter { !$0.isWhitespace }
        if text.hasPrefix("$ "), marks.count == letters.count + 1,
           let dash = text.range(of: #" (?=-[a-zA-Z])"#, options: .regularExpression)?.upperBound {
            let i = text[..<dash].filter { !$0.isWhitespace }.count
            let a = marks[i].box, b = marks[i+1].box
            // Two separate short horizontal strokes, not a single long dash.
            if a.width > a.height * 3, b.width > b.height * 3, abs(a.midY - b.midY) < 1.5,
               abs(a.width - b.width) < 2, b.minX - a.maxX < a.width / 2 {
                return String(text[..<dash]) + "-" + text[dash...]
            }
        }
        guard marks.count == letters.count, marks.count >= 5,
              text.allSatisfy(\.isASCII), !text.contains("\""), !text.contains("'") else { return text }
        let steps = zip(marks, marks.dropFirst()).map { $1.box.midX - $0.box.midX }.sorted()
        let cell = steps[steps.count / 2]
        guard steps.filter({ (0.76...1.24).contains($0 / cell) }).count * 2 > steps.count else { return text }
        var result = "", index = 0
        for c in text {
            if c.isWhitespace {
                if result.last == ".", index > 1, index < marks.count,
                   result.dropLast().last?.isLetter == true,
                   marks[index].box.midX - marks[index-1].box.midX < 1.35 * cell { continue }
                result.append(c); continue
            }
            let ink = marks[index]
            defer { index += 1 }
            // Only change case within an identifier when the lowercase
            // outline cannot explain a tall glyph and the capital matches.
            if "acemnorsuvwxz".contains(c), result.last?.isLetter == true,
               ink.box.height > 1.13 * cell, let upper = c.uppercased().first {
                let font = CTFontCreateWithName("Menlo" as CFString, 36, nil)
                if let cap = reference(upper, font: font), let lower = reference(c, font: font),
                   ink.similarity(to: cap) >= 0.78, ink.similarity(to: lower) < 0.4 {
                    result.append(upper); continue
                }
            }
            result.append(c)
        }
        return result
    }

    static func code(in lines: inout [RecognizedLine], image: CGImage,
                     blocks: [ReadingBlock], members: [[Int]]) -> Bool {
        guard blocks.first?.place?.page == .code, blocks.count == members.count else { return false }
        let code = blocks.indices.filter { blocks[$0].place?.monospaced == true && members[$0].count == 1 }
            .map { members[$0][0] }
        let width = Double(image.width), height = Double(image.height)
        func rect(_ i: Int) -> CGRect {
            let l = lines[i]
            return CGRect(x: l.x * width, y: (1 - l.y - l.height) * height, width: l.width * width, height: l.height * height)
        }
        func lastGlyph(_ i: Int) -> Glyph? {
            let box = rect(i)
            let area = CGRect(x: box.maxX - box.height, y: box.minY - box.height * 0.12,
                              width: box.height * 1.3, height: box.height * 1.24)
            return glyphs(image, in: area).last
        }
        var changed = false
        for i in code where !ScreenPages.isCodeCommentLine(lines[i].text) {
            let box = rect(i)
            let marks = glyphs(image, in: box.insetBy(dx: -0.15 * box.height, dy: -0.12 * box.height))
            let fixed = verifiedStatement(lines[i].text, marks: marks)
            if fixed != lines[i].text { lines[i].text = fixed; changed = true }
        }
        // Vision sometimes includes both slashes in the observation box
        // but reports only one (or none). Check the actual first two
        // strokes at the indentation of the following statement.
        for j in blocks.indices.dropLast() where blocks[j].place?.monospaced != true && members[j].count == 1
            && blocks[j+1].place?.codeVerbatim == true && members[j+1].count == 1 {
            let k = members[j][0], next = rect(members[j+1][0]), body = rect(k)
            guard (1...2.6).contains((next.midY - body.midY) / body.height),
                  (-0.4...2.3).contains((body.minX - next.minX) / body.height),
                  let comment = ScreenPages.recoveredCodeComment(from: lines[k].text) else { continue }
            let margin = CGRect(x: next.minX - body.height * 0.2, y: body.minY - body.height * 0.1,
                                width: body.height * 2.5, height: body.height * 1.2)
            let pair = glyphs(image, in: margin)
            guard pair.count >= 2, pair[0].isSlash, pair[1].isSlash,
                  pair[0].similarity(to: pair[1]) >= 0.78, pair[0].box.height >= body.height * 0.55,
                  abs(pair[0].box.midY - pair[1].box.midY) < 2,
                  abs(pair[0].box.minX - next.minX) < body.height * 0.4 else { continue }
            lines[k].text = comment
            lines[k].x = pair[0].box.minX / width
            lines[k].width = (body.maxX - pair[0].box.minX) / width
            lines[k].textBox = nil
            changed = true
        }
        // Use an actual brace from this screen as the font sample. A
        // recognised closing brace also accounts for asymmetric hinting.
        guard let sample = code.compactMap({ i -> Glyph? in
            guard lines[i].text.hasSuffix("{"), !ScreenPages.isCodeCommentLine(lines[i].text),
                  let g = lastGlyph(i), (0.25...0.75).contains(g.aspect),
                  g.box.height >= 0.6 * rect(i).height else { return nil }
            return g
        }).first else { return changed }
        let mirrored = Glyph(box: sample.box, ink: sample.ink.indices.map { sample.ink[$0 / 20 * 20 + 19 - $0 % 20] })
        let closing = code.compactMap { i -> Glyph? in
            guard lines[i].text.contains("{"), lines[i].text.hasSuffix("}"), let g = lastGlyph(i),
                  g.similarity(to: mirrored) > g.similarity(to: sample) * 2 else { return nil }
            return g
        }.first ?? mirrored
        let steps = zip(code, code.dropFirst()).map { rect($1).midY - rect($0).midY }
            .filter { (1.1...2.8).contains($0 / sample.box.height) }.sorted()
        guard steps.count >= 2, let left = code.map({ rect($0).minX }).min() else { return changed }
        let pitch = steps[steps.count / 2]
        for (offset, i) in code.enumerated() {
            let box = rect(i), line = lines[i].text
            if let end = line.last, "<‹".contains(end), ScreenPages.looksLikeCodeLine(line),
               let g = lastGlyph(i), g.similarity(to: sample) >= 0.78 {
                lines[i].text = String(line.dropLast()) + "{"
                changed = true
            }
            let limit = offset + 1 < code.count ? rect(code[offset + 1]).midY - pitch * 0.6 : height
            for step in 1...8 {
                let y = box.midY + Double(step) * pitch
                guard y < limit, y < height else { break }
                let area = CGRect(x: max(0, left - pitch * 0.4), y: y - pitch * 0.46,
                                  width: width - max(0, left - pitch * 0.4), height: pitch * 0.92)
                let found = glyphs(image, in: area)
                guard found.count == 1, let g = found.first, g.similarity(to: closing) >= 0.78,
                      abs(g.box.height - sample.box.height) < sample.box.height * 0.15,
                      abs(g.box.midY - y) < pitch * 0.2, g.box.minX <= box.minX + pitch * 0.4,
                      !lines.contains(where: { abs((1 - $0.y - $0.height / 2) * height - y) < pitch * 0.4 }) else { break }
                lines.append(RecognizedLine(text: "}", x: g.box.minX / width, y: 1 - g.box.maxY / height,
                                            width: g.box.width / width, height: g.box.height / height, confidence: 0.8))
                changed = true
            }
        }
        return changed
    }
}

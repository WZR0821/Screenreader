import Foundation

/// Sets the texts of a screen on a page of any width. Every text stays on the
/// line it stood on, and the lines keep their order. When something does not
/// fit, the lines give way first; only then does the longest text wrap. The
/// popup, the app and the full page all use this one calculation.
struct ScreenFlow {
    struct Item: Equatable {
        var row: Int
        var edge: ScreenPlace.Edge
        /// 0–1 across the page.
        var line: Double
        var far = false
        var boxed = false
        /// The text above it in its own column.
        var above: Int?
        /// A thin line above its row.
        var ruled = false
        /// Prominent heading line: extra 6pt top space.
        var heading = false
        /// Major section break: 20pt space plus 10% hairline.
        var section = false
        /// Lyric stanza break: 20pt blank gap without a hairline.
        var stanza = false
        /// Outlined pill / button.
        var pill = false
        /// Tracking timeline marker ("current", "past", "last").
        var timeline: String? = nil
        /// A separate line below the status in `above`. It follows the status guide.
        var isTimelineNote = false
        /// Minimum width in `em` units required to keep the longest ASCII word unbroken (excluding extra padding).
        var minWordUnits: Double = 0
        /// Additional fixed horizontal padding in points (bubbles, pills, timelines, list markers).
        var extraWidth: Double = 0

        fileprivate var share: Double { edge == .left ? 0 : edge == .right ? 1 : 0.5 }
        static let guidesPerWidth = 250.0
        fileprivate var key: Int { (edge == .left ? 0 : edge == .right ? 1_000 : 2_000) + Int((line * Self.guidesPerWidth).rounded()) }
    }

    struct Frame: Equatable {
        var x = 0.0
        var y = 0.0
        var width = 0.0
        var height = 0.0
    }

    /// Distances in points. `near` is between rows that belong together (4), `far`
    /// between separate groups (12), and `section` between distinct page zones (20).
    struct Spacing: Equatable {
        var em: Double, near: Double, far: Double, section: Double
        /// Extra leading inside a multi-line cell, independent of the gap between pairs.
        var leading: Double
        /// The least space for a thin line between two rows.
        var ruled: Double

        init(em: Double, near: Double, far: Double, section: Double? = nil, ruled: Double, leading: Double = 0) {
            self.em = em; self.near = near; self.far = far
            self.leading = leading
            self.section = section ?? max(far, 20)
            self.ruled = ruled
        }
    }

    struct Placement: Equatable {
        var frames: [Frame]
        /// Rows whose texts could not keep their lines and follow each other instead.
        var loose: Set<Int> = []
        /// Heights of the thin lines.
        var rules: [Double] = []
        var height = 0.0
    }

    var items: [Item]
    var page: ScreenPlace.Page = .plain
    var stackedClocks: [Int: Int] = [:]

    private var rows: [[Int]] {
        var rows: [[Int]] = []
        let clocks = Set(stackedClocks.values)
        for index in items.indices where !clocks.contains(index) {
            if let last = rows.last?.first, items[last].row == items[index].row {
                rows[rows.count - 1].append(index)
            } else {
                rows.append([index])
            }
        }
        return rows
    }

    /// How many thin lines the page has.
    var ruleCount: Int { rows.dropFirst().filter { row in row.contains { items[$0].ruled || items[$0].section } }.count }

    /// - Parameter alignsBottoms: with the source above each translation, the
    ///   translations of a row share a line rather than the sources.
    func place(width: Double, spacing: Spacing, alignsBottoms: Bool = false,
               natural: [Double], minWidths: [Double]? = nil, height: (Int, Double) -> Double) -> Placement {
        let rows = self.rows
        // A long note can fill the rest of the row, but it must not set the
        // rightmost possible start of the status column. Keep its guide (a
        // stacked clock can stand beside it) with no horizontal demand.
        var requested = natural
        for i in items.indices where items[i].isTimelineNote { requested[i] = 0 }
        for (date, time) in stackedClocks { requested[date] = max(natural[date], natural[time]) }
        var (frames, loose) = columns(rows, width: width, em: spacing.em, natural: requested, minWidths: minWidths)
        var y = 0.0, rules: [Double] = []
        for (number, row) in rows.enumerated() {
            var top = number == 0 ? 0 : y + spacing.near
            for index in row {
                if items[index].isTimelineNote, let parent = items[index].above, parent >= 0, parent < index {
                    // The parent has already been placed, even on a loose row.
                    let start = frames[parent].x
                    frames[index].x = start
                    frames[index].width = min(natural[index], max(0, width - start))
                    if let clock = row.first, clock != index, frames[clock].x + frames[clock].width > start {
                        loose.insert(number)
                    }
                }
                frames[index].height = height(index, frames[index].width)
                if let clock = stackedClocks[index] {
                    // Measure the left cell as a unit while fitting the row.
                    let width = frames[index].width
                    let clockHeight = height(clock, width)
                    frames[clock] = Frame(width: width, height: clockHeight)
                    frames[index].height += spacing.leading + clockHeight
                }
                if items[index].far, let above = items[index].above, above < index {
                    top = max(top, frames[above].y + frames[above].height + spacing.far)
                }
            }
            let isSection = number > 0 && row.contains(where: { items[$0].section })
            let isStanza = number > 0 && row.contains(where: { items[$0].stanza })
            let isRuled = number > 0 && row.contains(where: { items[$0].ruled })
            let isHeading = number > 0 && row.contains(where: { items[$0].heading })
            if isSection || isStanza {
                top = max(top, y + spacing.section)
            } else if isRuled {
                top = max(top, y + spacing.ruled)
            }
            if isHeading {
                top += 6
            }
            if isSection || isRuled {
                rules.append((y + top) / 2)
            }
            if loose.contains(number) {
                // One after another, and on to the next line when it is full.
                var x = 0.0, line = 0.0
                for index in row {
                    if x > 0, x + frames[index].width > width + 0.5 { x = 0; top += line + spacing.near; line = 0 }
                    frames[index].x = x; frames[index].y = top
                    x += frames[index].width + spacing.em
                    line = max(line, frames[index].height)
                }
                y = top + line
            } else {
                let tallest = row.map { frames[$0].height }.max() ?? 0
                for index in row { frames[index].y = alignsBottoms ? top + tallest - frames[index].height : top }
                y = top + tallest
            }
            // Split the left cell back into the two original subviews. The
            // next event starts below both the clock and the whole status.
            for date in row {
                guard let clock = stackedClocks[date] else { continue }
                let cell = frames[date]
                frames[clock].x = cell.x
                frames[clock].y = cell.y + cell.height - frames[clock].height
                frames[date].height = cell.height - frames[clock].height - spacing.leading
            }
        }
        return Placement(frames: frames, loose: loose, rules: rules, height: y)
    }

    // MARK: Left to right

    private struct Guide {
        var at: Double, low = 0.0, high: Double
        var x: Double?
        /// The guides beside it in some row, and how far off they have to stay.
        var before: [(Int, Double)] = [], after: [(Int, Double)] = []
    }

    private func columns(_ rows: [[Int]], width: Double, em: Double, natural: [Double], minWidths: [Double]? = nil) -> ([Frame], Set<Int>) {
        // Minimum width per item so no English word is ever broken mid-word.
        var floorW: [Double] = items.indices.map { i in
            let computed = items[i].minWordUnits > 0 ? items[i].minWordUnits * em + items[i].extraWidth : 0
            let explicit = minWidths?[i] ?? 0
            let req = max(computed, explicit)
            return min(natural[i], min(width, req))
        }
        // A date and its time are one label. Wrap the status first.
        for row in rows where row.count == 2 && items[row[1]].timeline != nil {
            floorW[row[0]] = min(width, natural[row[0]])
        }
        let minCol = page == .calendar ? em * 1.6 : em * 3
        let minGap = page == .calendar ? em * 0.35 : em * 0.6

        var loose = Set<Int>()
        for (number, row) in rows.enumerated() where row.count > 1 {
            let keys = Set(row.map { items[$0].key })
            let least = row.reduce(0) { $0 + max(floorW[$1], min(natural[$1], minCol)) } + Double(row.count - 1) * minGap
            // Calendar rows exceeding 7 columns or any row whose unbroken words cannot fit wrap gracefully into two lines.
            if keys.count < row.count || least > width + 0.5 || (page == .calendar && row.count > 7) { loose.insert(number) }
        }
        let shared = Set(rows.enumerated().filter { $0.element.count > 1 }.flatMap { $0.element.map { items[$0].key } })
        // A small indent stays small, whatever the page's width (except code blocks which preserve indentation).
        let positions = items.map { item -> Double in
            let at = item.line * width
            if page == .code { return min(at, width * 0.45) }
            return item.edge == .left && item.line > 0 && item.line < 0.3 && page != .chat && !shared.contains(item.key) ? min(at, em * 1.2) : at
        }
        func attempt(_ limit: Double, gap: Double, loose: Set<Int>) -> [Frame]? {
            var guides: [Int: Guide] = [:], widths = natural.map { min($0, width) }
            for (number, row) in rows.enumerated() where !loose.contains(number) {
                for index in row {
                    let item = items[index], at = positions[index]
                    let room: Double
                    if row.count > 1 { room = max(limit, floorW[index]) }
                    else if page == .chat { room = width * 0.8 }
                    else {
                        switch item.edge {
                        case .left: room = max(width - at, width * 0.42)
                        case .right: room = max(at, width * 0.42)
                        case .center: room = width * 0.9
                        }
                    }
                    widths[index] = min(natural[index], min(width, max(room, floorW[index])))
                    var guide = guides[item.key] ?? Guide(at: at, high: width)
                    guide.low = max(guide.low, item.share * widths[index])
                    guide.high = min(guide.high, width - (1 - item.share) * widths[index])
                    guides[item.key] = guide
                }
            }
            for (number, row) in rows.enumerated() where !loose.contains(number) {
                for (left, right) in zip(row, row.dropFirst()) {
                    let a = items[left], b = items[right]
                    let distance = (1 - a.share) * widths[left] + gap + b.share * widths[right]
                    guides[b.key]?.before.append((a.key, distance)); guides[a.key]?.after.append((b.key, distance))
                }
            }
            let order = guides.keys.sorted { (guides[$0]!.at, $0) < (guides[$1]!.at, $1) }
            for _ in order {
                var changed = false
                for key in order {
                    for (other, distance) in guides[key]!.before where guides[other]!.low + distance > guides[key]!.low + 0.01 {
                        guides[key]!.low = guides[other]!.low + distance; changed = true
                    }
                }
                for key in order.reversed() {
                    for (other, distance) in guides[key]!.after where guides[other]!.high - distance < guides[key]!.high - 0.01 {
                        guides[key]!.high = guides[other]!.high - distance; changed = true
                    }
                }
                if !changed { break }
            }
            guard guides.values.allSatisfy({ $0.low <= $0.high + 0.5 }) else { return nil }
            for key in order {
                var low = guides[key]!.low
                for (other, distance) in guides[key]!.before { if let x = guides[other]!.x { low = max(low, x + distance) } }
                guides[key]!.x = min(guides[key]!.high, max(low, guides[key]!.at))
            }
            return items.indices.map { index in
                let item = items[index]
                return Frame(x: max(0, (guides[item.key]?.x ?? 0) - item.share * widths[index]), width: widths[index])
            }
        }
        func solve(_ loose: Set<Int>) -> [Frame]? {
            let gaps = page == .calendar ? [em * 0.65, em * 0.35] : [em, em * 0.6]
            for gap in gaps {
                // The largest share for each text beside others that still fits.
                var limit = width
                while limit >= minCol {
                    if let frames = attempt(limit, gap: gap, loose: loose) { return frames }
                    limit -= 4
                }
            }
            return nil
        }
        if let frames = solve(loose) { return (frames, loose) }
        // Relax only the tightest multi-column rows first so other aligned rows keep their columns.
        let candidates = rows.indices.filter { rows[$0].count > 1 && !loose.contains($0) }.sorted { a, b in
            let demandA = rows[a].reduce(0.0) { $0 + max(floorW[$1], min(natural[$1], minCol)) } + Double(rows[a].count - 1) * minGap
            let demandB = rows[b].reduce(0.0) { $0 + max(floorW[$1], min(natural[$1], minCol)) } + Double(rows[b].count - 1) * minGap
            return demandA > demandB
        }
        var relaxed = loose
        for number in candidates {
            relaxed.insert(number)
            if let frames = solve(relaxed) { return (frames, relaxed) }
        }
        // Fallback: all multi-column rows follow the words instead.
        loose = Set(rows.indices.filter { rows[$0].count > 1 })
        return (solve(loose) ?? natural.map { Frame(width: min($0, width)) }, loose)
    }
}

extension ScreenFlow {
    /// One row for the full page, which is drawn by its CSS alone: columns in
    /// shares of the page's width, space and text in turn, so the texts keep
    /// their lines at any width.
    struct PageRow: Equatable {
        var items: [Int]
        /// Percentages: the space before the first text, the text, the space
        /// after it, the next text, and so on. Empty when the texts follow each other.
        var columns: [Double]
        /// Space above, in letters.
        var above: Double
        var ruled: Bool
    }

    func pageRows(_ placement: Placement, width: Double, em: Double) -> [PageRow] {
        var result: [PageRow] = [], bottom = 0.0, number = 0
        for row in rows {
            defer { number += 1 }
            let top = row.map { placement.frames[$0].y }.min() ?? bottom
            let above = max(0, top - bottom) / em
            bottom = row.map { index -> Double in
                let last = placement.frames[stackedClocks[index] ?? index]
                return last.y + last.height
            }.max() ?? bottom
            guard !placement.loose.contains(number) else {
                result.append(PageRow(items: row, columns: [], above: above, ruled: number > 0 && row.contains { items[$0].ruled || items[$0].section }))
                continue
            }
            // Fonts measure a little differently on the page. Let each text
            // reach into the free space on the side its line leaves open.
            var starts = row.map { placement.frames[$0].x }, ends = row.map { placement.frames[$0].x + placement.frames[$0].width }
            var room = (0...row.count).map { gap -> Double in
                let left = gap == 0 ? 0 : ends[gap - 1], right = gap == row.count ? width : starts[gap]
                return max(0, right - left - (gap == 0 || gap == row.count ? 0 : em * 0.5))
            }
            for gap in 1..<max(1, row.count) where items[row[gap - 1]].edge != .right && items[row[gap]].edge != .left { room[gap] /= 2 }
            for (position, index) in row.enumerated() {
                switch items[index].edge {
                case .left: ends[position] += room[position + 1]
                case .right: starts[position] -= room[position]
                case .center:
                    let both = min(room[position], room[position + 1])
                    starts[position] -= both; ends[position] += both
                }
            }
            var columns: [Double] = [], x = 0.0
            for position in row.indices {
                columns.append(max(0, starts[position] - x)); columns.append(ends[position] - starts[position]); x = ends[position]
            }
            result.append(PageRow(items: row, columns: columns.map { $0 / width * 100 }, above: above, ruled: number > 0 && row.contains { items[$0].ruled || items[$0].section }))
        }
        return result
    }
}

extension ScreenPlace.Page {
    /// Three-tier vertical spacing (near 4 / far 12 / section 20), plus paired mode
    /// (pair-to-pair 12). Scaled by the reader's paragraph spacing preference.
    func spacing(em: Double, leading: Double, scale: Double, paired: Bool) -> ScreenFlow.Spacing {
        if paired {
            let near = max(12.0, leading + 8.0) * scale
            let far = max(16.0, near + 4.0 * scale)
            let section = max(22.0, far + 6.0 * scale)
            return .init(em: em, near: near, far: far, section: section, ruled: max(16.0 * scale, far), leading: leading)
        }
        let near = 4.0 * scale
        let far = 12.0 * scale
        let section = 20.0 * scale
        return .init(em: em, near: near, far: far, section: section, ruled: max(12.0 * scale, far), leading: leading)
    }
}

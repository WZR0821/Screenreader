import Foundation
import CoreGraphics

/// Pure layout calculations for the dividing orange line and typography across
/// every iPhone screen size (375×812 through 440×956, plus 375×667 SE).
enum SplitLineMetrics {
    /// Reference mockup metrics on 430×932.
    static let referenceHeight: CGFloat = 932
    static let bottomActionHeight: CGFloat = 58
    static let bottomActionGapAboveBar: CGFloat = 10
    static let bottomTextMarginAboveActions: CGFloat = 10
    static let sourceHeaderHeight: CGFloat = 44
    static let sourceTextGapBelowLine: CGFloat = 32
    static let targetHeaderOffsetBelowLine: CGFloat = 24
    static let targetHeaderHeight: CGFloat = 44
    static let targetTextOffsetBelowLine: CGFloat = 72

    /// Top origin for the header row below the status bar / Dynamic Island.
    static func headerTop(topInset: CGFloat) -> CGFloat {
        // On 430×932 (topInset ≈ 59) keep the header neatly right under the status bar.
        max(topInset, 20)
    }

    /// Bottom Y of the translation bottom action bar (measured from screen top).
    static func bottomActionBottom(height: CGFloat, bottomInset: CGFloat) -> CGFloat {
        height - max(bottomInset, 12) - bottomActionGapAboveBar
    }

    /// Top Y of the translation bottom action bar (measured from screen top).
    static func bottomActionTop(height: CGFloat, bottomInset: CGFloat) -> CGFloat {
        bottomActionBottom(height: height, bottomInset: bottomInset) - bottomActionHeight
    }

    /// Translation resting line Y so that the source text region and translation
    /// text region share the exact same height on every iPhone model.
    ///
    /// Source text spans `[headerTop + 48, lineY - 32]`.
    /// Target text spans `[lineY + 72, bottomActionTop - 10]`.
    static func translateY(height: CGFloat, topInset: CGFloat, bottomInset: CGFloat, keyboardHeight: CGFloat = 0) -> CGFloat {
        let topTextTop = headerTop(topInset: topInset) + sourceHeaderHeight + 4
        let minimumInset: CGFloat = height < 500 ? 16 : 80
        let effectiveBottomInset = keyboardHeight > 0 ? keyboardHeight : max(bottomInset, minimumInset)
        let actionTop = height - effectiveBottomInset - bottomActionGapAboveBar - bottomActionHeight
        let bottomTextBottom = actionTop - bottomTextMarginAboveActions
        // Equal text heights: (y - 32) - topTextTop == bottomTextBottom - (y + 72)
        // => 2y == topTextTop + bottomTextBottom - 40
        let equalY = (topTextTop + bottomTextBottom - 40) / 2
        let range = translateDragRange(height: height, topInset: topInset, bottomInset: effectiveBottomInset)
        return min(range.upperBound, max(range.lowerBound, equalY.rounded()))
    }

    /// Drag bounds for the translation knob (226...620 on 430×932).
    static func translateDragRange(height: CGFloat, topInset: CGFloat, bottomInset: CGFloat) -> ClosedRange<CGFloat> {
        let top = headerTop(topInset: topInset)
        if height < 500 {
            // In phone landscape the portrait minimum can push the first
            // translated line behind the action row. Reserve both text views'
            // minimum height before spending any space on the source gap.
            let minimumTextHeight: CGFloat = 44
            let first = top + sourceHeaderHeight + 4 + minimumTextHeight
            let actionTop = bottomActionTop(height: height, bottomInset: max(16, bottomInset))
            let last = actionTop - bottomTextMarginAboveActions - targetTextOffsetBelowLine - minimumTextHeight
            return first...max(first, last)
        }
        let minY = top + 168
        let maxCandidate = height - max(bottomInset, 80) - bottomActionGapAboveBar - bottomActionHeight - 150
        let maxY = max(minY + 40, maxCandidate)
        return minY...maxY
    }

    /// Image translation mode resting line Y (top bar bottom + 4, ~106 on 430×932).
    static func imageTopY(topInset: CGFloat) -> CGFloat {
        headerTop(topInset: topInset) + sourceHeaderHeight + 4
    }

    /// Image translation drag range from top bar down to just above bottom controls.
    static func imageDragRange(height: CGFloat, topInset: CGFloat, bottomInset: CGFloat, toolbarHeight: CGFloat = 0) -> ClosedRange<CGFloat> {
        let minY = imageTopY(topInset: topInset)
        let maxY = max(minY + 40, bottomActionTop(height: height, bottomInset: bottomInset) - toolbarHeight - 26)
        return minY...maxY
    }

    /// Dictionary line Y when idle with no query (236 on 430×932 where headerTop = 59).
    static func dictionaryIdleY(topInset: CGFloat) -> CGFloat {
        headerTop(topInset: topInset) + 177
    }

    /// Dictionary line Y when keyboard is open or showing multiple hits (177 on 430×932).
    static func dictionaryCollapsedY(topInset: CGFloat) -> CGFloat {
        // Header + search bar compact layout: 118 below headerTop (59 + 118 = 177)
        headerTop(topInset: topInset) + 118
    }

    /// Dictionary line Y when displaying a single matched entry (~310 on 430×932).
    static func dictionaryExpandedY(topInset: CGFloat, measuredBottom: CGFloat? = nil) -> CGFloat {
        if let measuredBottom {
            return max(dictionaryIdleY(topInset: topInset) + 20, measuredBottom + 26)
        }
        return headerTop(topInset: topInset) + 256
    }

    /// Reader / translated-detail expanded header line Y (232 on 430×932).
    static func readerExpandedY(topInset: CGFloat) -> CGFloat {
        headerTop(topInset: topInset) + 173
    }

    /// Standard subpage (Favorites, History, Settings subpages) expanded header line Y (200 on 430×932).
    static func subpageExpandedY(topInset: CGFloat) -> CGFloat {
        headerTop(topInset: topInset) + 141
    }

    /// Preview subpage (Reader Display settings) expanded header line Y (300 on 430×932).
    static func previewHeaderExpandedY(topInset: CGFloat) -> CGFloat {
        headerTop(topInset: topInset) + 241
    }

    /// Width of each bottom icon button on the translation action row:
    /// `min(58, (availableWidth - 32 - 118 - spacing * 4) / 4)` so the 4 icons + primary button (>= 118) always fit.
    static func bottomIconWidth(availableWidth: CGFloat, spacing: CGFloat = 8) -> CGFloat {
        let raw = floor((availableWidth - 32 - 118 - spacing * 4) / 4)
        return max(42, min(58, raw))
    }

    /// Entry detail page line Y (~268 without context sentence; grows with sentence).
    static func entryDetailY(topInset: CGFloat, measuredBottom: CGFloat? = nil) -> CGFloat {
        let base = headerTop(topInset: topInset) + 214
        if let measuredBottom {
            return max(base, measuredBottom + 24)
        }
        return base
    }

    /// Settings page line Y (~236 on 430×932; scales slightly on shorter screens so all 9 rows fit one screen).
    static func settingsY(height: CGFloat, topInset: CGFloat, measuredBottom: CGFloat? = nil) -> CGFloat {
        let compact = height <= 820
        let fallback = headerTop(topInset: topInset) + (compact ? 168 : 178)
        if let measuredBottom {
            return max(headerTop(topInset: topInset) + 148, measuredBottom + 12)
        }
        return fallback
    }

    /// Favorites and Full-text page line Y (112 on 430×932 where topInset = 59).
    static func compactHeaderY(topInset: CGFloat) -> CGFloat {
        headerTop(topInset: topInset) + 53
    }

    /// Manual translation font size slider range (3.1): 16...40 pt, step 1.
    static let translationTextSizeRange: ClosedRange<Double> = 16...40

    /// Line height for any manual translation font size: `round(fontSize * 1.6)`.
    static func manualLineHeight(for fontSize: CGFloat) -> CGFloat {
        (fontSize * 1.6).rounded()
    }

    /// Adaptive translation text size (section 4.4) with optional manual override (3.1):
    /// - When `manualSize` is set, clamps to 16...40 (integer) and lineHeight = round(size * 1.6).
    /// - When `manualSize` is nil (automatic):
    ///   ≤ ~70 Han-equivalent units -> 26pt (line height 42),
    ///   ≤ 160 -> 22pt (line height 35),
    ///   longer -> 19pt (line height 30).
    /// Both source and target always share the exact same font size and line height.
    static func translationTextMetrics(
        source: String,
        target: String,
        manualSize: Double? = nil
    ) -> (fontSize: CGFloat, lineHeight: CGFloat) {
        if let manualSize, manualSize.isFinite {
            let clamped = CGFloat(min(translationTextSizeRange.upperBound, max(translationTextSizeRange.lowerBound, manualSize.rounded())))
            return (clamped, manualLineHeight(for: clamped))
        }
        func weightedLength(_ text: String) -> Double {
            var total = 0.0
            for scalar in text.unicodeScalars {
                if scalar.properties.isIdeographic || (0x3040...0x30FF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value) {
                    total += 1.0
                } else if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    total += 0.55
                } else {
                    total += 0.3
                }
            }
            return total
        }
        let length = max(weightedLength(source), weightedLength(target))
        if length <= 70 { return (26, 42) }
        if length <= 160 { return (22, 35) }
        return (19, 30)
    }

    /// Dictionary headword font size (section 6):
    /// ≤ 8 chars -> 46, 9...13 -> 35, > 13 -> 26.
    static func dictionaryHeadwordSize(for word: String) -> CGFloat {
        let count = word.count
        if count > 13 { return 26 }
        if count > 8 { return 35 }
        return 46
    }
}

import Foundation
import CoreGraphics
#if canImport(SwiftUI)
import SwiftUI
#endif

// MARK: - 3.2 StageWords Catalog, Cycle & Sizing (Core — shared across App, Extensions & Tests)

enum StageWordsAction: Equatable, Sendable {
    case translating
    case readingText
    case preparingImage
    case understandingImage
    case dictionaryLookup
}

enum StageWordsCatalog {
    /// Returns the localized stage phrase for each of the 9 supported languages (3.2).
    static func phrase(for action: StageWordsAction, language: TargetLanguage) -> String {
        switch action {
        case .translating:
            switch language {
            case .simplifiedChinese: return "正在翻译"
            case .traditionalChinese: return "正在翻譯"
            case .english: return "Translating"
            case .japanese: return "翻訳しています"
            case .korean: return "번역하고 있어요"
            case .french: return "Traduction"
            case .german: return "Übersetze"
            case .spanish: return "Traduciendo"
            case .russian: return "Перевожу"
            }
        case .readingText:
            switch language {
            case .simplifiedChinese: return "正在识别文字"
            case .traditionalChinese: return "正在識別文字"
            case .english: return "Reading text"
            case .japanese: return "文字を読んでいます"
            case .korean: return "글자를 읽고 있어요"
            case .french: return "Lecture du texte"
            case .german: return "Lese Text"
            case .spanish: return "Leyendo el texto"
            case .russian: return "Читаю текст"
            }
        case .preparingImage:
            return "正在准备图片"
        case .understandingImage:
            return "正在理解图片"
        case .dictionaryLookup:
            return "正在查"
        }
    }

    /// Resolves the upper (source-language, orange) and lower (UI/target-language, cream) pair.
    /// When the source language is unknown or action is Chinese-only, both layers use UI language.
    static func pair(
        for action: StageWordsAction,
        sourceLanguage: TargetLanguage?,
        uiLanguage: TargetLanguage = .simplifiedChinese
    ) -> (upper: String, lower: String) {
        let lower = phrase(for: action, language: uiLanguage)
        switch action {
        case .translating, .readingText:
            let upper = sourceLanguage.map { phrase(for: action, language: $0) } ?? lower
            return (upper, lower)
        case .preparingImage, .understandingImage, .dictionaryLookup:
            return (lower, lower)
        }
    }
}

/// Exact 2.4s sweep schedule for `StageWords`:
/// - 0.0...1.0s: line rests at top (0.0 -> full lower/UI text visible)
/// - 1.0...1.5s: 0.5s smooth sweep down to bottom (0.0 -> 1.0)
/// - 1.5...1.9s: 0.4s pause at bottom (1.0 -> full upper/source text visible)
/// - 1.9...2.4s: 0.5s smooth sweep back to top (1.0 -> 0.0)
enum StageWordsCycle {
    static let topHold: TimeInterval = 1.0
    static let downSweep: TimeInterval = 0.5
    static let bottomHold: TimeInterval = 0.4
    static let upSweep: TimeInterval = 0.5
    static let cycleDuration: TimeInterval = topHold + downSweep + bottomHold + upSweep // 2.4s

    /// Do not flash StageWords if a request finishes in under 0.35s.
    static let appearDelay: TimeInterval = 0.35
    /// Once shown, keep StageWords on screen for at least 0.50s before handing off to the sweep.
    static let minimumVisibleDuration: TimeInterval = 0.50
    /// Fade-out duration when the user taps Stop.
    static let stopFadeDuration: TimeInterval = 0.20

    static func lineFraction(elapsed: TimeInterval) -> CGFloat {
        guard elapsed.isFinite else { return 0 }
        let mod = elapsed.truncatingRemainder(dividingBy: cycleDuration)
        let t = mod < 0 ? mod + cycleDuration : mod
        if t < topHold {
            return 0
        }
        let t1 = t - topHold
        if t1 < downSweep {
            return easeInOut(CGFloat(t1 / downSweep))
        }
        let t2 = t1 - downSweep
        if t2 < bottomHold {
            return 1
        }
        let t3 = t2 - bottomHold
        return 1 - easeInOut(CGFloat(min(1, t3 / upSweep)))
    }

    private static func easeInOut(_ x: CGFloat) -> CGFloat {
        let clamped = min(1, max(0, x))
        return clamped * clamped * (3 - 2 * clamped)
    }
}

/// Pure gating helper for the 0.35s show delay and 0.50s minimum display dwell.
struct StageWordsTimingGate: Equatable, Sendable {
    var startedAt: TimeInterval?
    var shownAt: TimeInterval?

    mutating func begin(at now: TimeInterval) {
        startedAt = now
        shownAt = nil
    }

    /// Returns whether StageWords should become visible at `now`.
    mutating func shouldShow(at now: TimeInterval) -> Bool {
        if shownAt != nil { return true }
        guard let startedAt else { return false }
        if now - startedAt >= StageWordsCycle.appearDelay {
            shownAt = now
            return true
        }
        return false
    }

    /// Remaining dwell time (0 if StageWords never appeared or has already stayed >= 0.50s).
    func remainingMinimumDwell(at now: TimeInterval) -> TimeInterval {
        guard let shownAt else { return 0 }
        return max(0, StageWordsCycle.minimumVisibleDuration - (now - shownAt))
    }

    mutating func reset() {
        startedAt = nil
        shownAt = nil
    }
}

/// Deterministic font-size solver: prefers 54pt heavy, shrinks linearly to fit `maxWidth`
/// down to a floor of 36pt without wrapping onto two lines.
enum StageWordsSizing {
    static let defaultPreferredSize: CGFloat = 54
    static let defaultMinSize: CGFloat = 36

    /// Approximate single-line width ratio per character for heavy system font (CJK ~1.02em, Latin ~0.60em).
    static func estimatedUnits(for text: String) -> CGFloat {
        var total: CGFloat = 0
        for scalar in text.unicodeScalars {
            if scalar.properties.isIdeographic
                || (0x3040...0x30FF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value) {
                total += 1.04
            } else if CharacterSet.whitespaces.contains(scalar) {
                total += 0.32
            } else {
                total += 0.62
            }
        }
        return max(1, total)
    }

    static func resolvedFontSize(
        for text: String,
        maxWidth: CGFloat,
        preferredSize: CGFloat = defaultPreferredSize,
        minSize: CGFloat = defaultMinSize
    ) -> CGFloat {
        guard maxWidth > 0 else { return minSize }
        let units = estimatedUnits(for: text)
        let neededAtPreferred = units * preferredSize
        if neededAtPreferred <= maxWidth {
            return preferredSize
        }
        let fitted = floor(maxWidth / units)
        return max(minSize, min(preferredSize, fitted))
    }
}

// MARK: - SwiftUI Views (App + Extensions)

#if canImport(SwiftUI)
private extension Color {
    init(themeRGB: ThemeRGB) {
        let v = themeRGB.normalized
        self.init(red: v.red, green: v.green, blue: v.blue)
    }
}

/// Animated sweeping-line bilingual stage headline (3.2).
/// Above the orange line reveals the source-language phrase in orange;
/// below the orange line reveals the UI-language phrase in warm white (or configured lower color).
struct StageWords: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    let upperText: String
    let lowerText: String
    var preferredSize: CGFloat = StageWordsSizing.defaultPreferredSize
    var minSize: CGFloat = StageWordsSizing.defaultMinSize
    var upperColor: Color = Color(themeRGB: .splitScanLine)
    var lowerColor: Color = Color(themeRGB: .splitUpperText)
    var lineColor: Color = Color(themeRGB: .splitScanLine)
    var animated: Bool = true
    var reduceMotionOverride: Bool? = nil
    /// Fixed line position (0...1) used when `animated == false` or Reduce Motion is on.
    var staticFraction: CGFloat = 0.5
    var startDate: Date = Date()
    var accessibilityAnnouncement: String? = nil

    private var effectiveReduceMotion: Bool {
        reduceMotionOverride ?? systemReduceMotion
    }

    private var lineBoxHeight: CGFloat {
        (preferredSize * 1.19).rounded()
    }

    var body: some View {
        let shouldAnimate = animated && !effectiveReduceMotion
        Group {
            if shouldAnimate {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startDate))
                    let f = StageWordsCycle.lineFraction(elapsed: elapsed)
                    splitHeadline(fraction: f)
                }
            } else {
                splitHeadline(fraction: min(1, max(0, staticFraction)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityAnnouncement ?? lowerText)
    }

    private func splitHeadline(fraction: CGFloat) -> some View {
        let f = min(1, max(0, fraction))
        let h = lineBoxHeight
        let scaleFloor = min(1, max(0.5, minSize / max(1, preferredSize)))

        return ZStack(alignment: .leading) {
            // Lower (UI language) revealed below the sweeping line
            Text(lowerText)
                .font(.system(size: preferredSize, weight: .heavy))
                .tracking(-0.6)
                .lineLimit(1)
                .minimumScaleFactor(scaleFloor)
                .foregroundStyle(lowerColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: h, alignment: .center)
                .mask(alignment: .bottom) {
                    Rectangle().frame(height: max(0, h * (1 - f)))
                }

            // Upper (source language) revealed above the sweeping line
            Text(upperText)
                .font(.system(size: preferredSize, weight: .heavy))
                .tracking(-0.6)
                .lineLimit(1)
                .minimumScaleFactor(scaleFloor)
                .foregroundStyle(upperColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: h, alignment: .center)
                .mask(alignment: .top) {
                    Rectangle().frame(height: max(0, h * f))
                }

            // Sweeping 2.5pt glowing orange scan line
            Rectangle()
                .fill(lineColor)
                .frame(height: 2.5)
                .shadow(color: lineColor.opacity(0.8), radius: 10, x: 0, y: 0)
                .offset(y: (f - 0.5) * h)
                .allowsHitTesting(false)
        }
        .frame(height: h)
        .clipped()
    }
}

/// Three-stage progress bar: 「识别 / 翻译 / 排版」 (mockup #5).
struct StageProgressSegments: View {
    let stages: [String]
    /// Active segment index (0 = 识别, 1 = 翻译, 2 = 排版).
    let activeIndex: Int
    var activeColor: Color = Color(themeRGB: .splitScanLine)
    var activeTextColor: Color = Color(themeRGB: .splitUpperText)
    var inactiveTrackColor: Color = Color(themeRGB: .splitUpperText).opacity(0.25)
    var inactiveTextColor: Color = Color(themeRGB: .splitUpperText).opacity(0.70)

    init(
        stages: [String] = ["识别", "翻译", "排版"],
        activeIndex: Int,
        activeColor: Color = Color(themeRGB: .splitScanLine),
        activeTextColor: Color = Color(themeRGB: .splitUpperText),
        inactiveTrackColor: Color = Color(themeRGB: .splitUpperText).opacity(0.25),
        inactiveTextColor: Color = Color(themeRGB: .splitUpperText).opacity(0.70)
    ) {
        self.stages = stages
        self.activeIndex = activeIndex
        self.activeColor = activeColor
        self.activeTextColor = activeTextColor
        self.inactiveTrackColor = inactiveTrackColor
        self.inactiveTextColor = inactiveTextColor
    }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(stages.enumerated()), id: \.offset) { index, title in
                let isCurrent = index == activeIndex
                let isCompleted = index < activeIndex
                VStack(alignment: .leading, spacing: 9) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(isCurrent ? activeColor : (isCompleted ? activeColor.opacity(0.65) : inactiveTrackColor))
                        .frame(height: 4)
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isCurrent ? activeTextColor : inactiveTextColor)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stages.indices.contains(activeIndex) ? "当前阶段：\(stages[activeIndex])" : "处理中")
    }
}

/// Three varying-width skeleton bars swept by an orange highlight (3.2 dictionary & AI tiles).
struct OrangeShimmerSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var widths: [CGFloat] = [0.48, 1.0, 0.78]
    var lineHeight: CGFloat = 14
    var spacing: CGFloat = 12
    var baseColor: Color = Color.primary.opacity(0.08)
    var sweepColor: Color = Color(themeRGB: .splitScanLine)
    var reduceMotionOverride: Bool? = nil

    private var effectiveReduceMotion: Bool {
        reduceMotionOverride ?? systemReduceMotion
    }

    var body: some View {
        Group {
            if effectiveReduceMotion {
                bars(progress: nil)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                    bars(progress: CGFloat(t))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func bars(progress: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(widths.enumerated()), id: \.offset) { _, ratio in
                GeometryReader { geo in
                    let barW = max(24, geo.size.width * ratio)
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: lineHeight / 2, style: .continuous)
                            .fill(baseColor)
                            .frame(width: barW, height: lineHeight)

                        if let progress {
                            let travel = barW + 90
                            let x = -45 + travel * progress
                            LinearGradient(
                                colors: [
                                    sweepColor.opacity(0),
                                    sweepColor.opacity(0.32),
                                    sweepColor.opacity(0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 90, height: lineHeight)
                            .offset(x: x)
                            .mask(
                                RoundedRectangle(cornerRadius: lineHeight / 2, style: .continuous)
                                    .frame(width: barW, height: lineHeight)
                            )
                        }
                    }
                }
                .frame(height: lineHeight)
            }
        }
    }
}

/// Strictly static 28pt split headline + orange dividing line + 3-stage bar for system Intent popups.
/// Contains ZERO animations, ZERO TimelineView, ZERO glassEffect.
struct StaticPopupStageWords: View {
    let upperText: String
    let lowerText: String
    let activeStageIndex: Int
    let lineColor: Color
    let textColor: Color
    let secondaryColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .leading) {
                Text(lowerText)
                    .font(.system(size: 28, weight: .heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .foregroundStyle(textColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 36, alignment: .center)
                    .mask(alignment: .bottom) {
                        Rectangle().frame(height: 18)
                    }

                Text(upperText)
                    .font(.system(size: 28, weight: .heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .foregroundStyle(lineColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 36, alignment: .center)
                    .mask(alignment: .top) {
                        Rectangle().frame(height: 18)
                    }

                Rectangle()
                    .fill(lineColor)
                    .frame(height: 2)
            }
            .frame(height: 36)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(lowerText)

            StageProgressSegments(
                activeIndex: activeStageIndex,
                activeColor: lineColor,
                activeTextColor: textColor,
                inactiveTrackColor: secondaryColor.opacity(0.25),
                inactiveTextColor: secondaryColor
            )
        }
    }
}
#endif

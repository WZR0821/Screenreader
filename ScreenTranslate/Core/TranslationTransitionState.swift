import Foundation

/// Pure state machine coordinating the full-screen `StageWords` transition and
/// dividing-line recovery across AI, Quick (with/without image), errors, stop,
/// clear, mode switch, history open, and tab switching.
struct TranslationTransitionState: Equatable, Sendable {
    enum EndReason: Equatable, Sendable {
        case completedWithReveal
        case completedWithoutReveal
        case failed
        case stopped
        case cleared
        case switchedModule
        case openedHistory
    }

    enum Action: Equatable, Sendable {
        case none
        case lowerToFullScreenDark
        case sweepToRest
        case restoreToRest(fadeWords: Bool)
        case recordRestInBackground
    }

    private(set) var showStageWords: Bool = false
    private(set) var stageWordsGate: StageWordsTimingGate = StageWordsTimingGate()
    private(set) var stageWordsStartDate: Date? = nil
    private(set) var pendingQuickSweep: Bool = false
    private(set) var aiSweepTriggeredForJob: Bool = false
    private(set) var showKnob: Bool = true
    private(set) var preferDarkTabBar: Bool = false
    private(set) var lineLoweredToBottom: Bool = false

    init() {}

    /// The text pane owns the dark style only while visible, including the
    /// squeeze at the beginning of a stop. A pending job alone has no effect.
    func usesDarkTabBar(imageActive: Bool, fadingHeadline: Bool) -> Bool {
        preferDarkTabBar || imageActive || fadingHeadline
    }

    /// Marks the start of a new translation or OCR job.
    mutating func beginJob(at now: TimeInterval, date: Date = Date(), isQuick: Bool = false) {
        stageWordsGate.begin(at: now)
        showStageWords = false
        stageWordsStartDate = nil
        aiSweepTriggeredForJob = false
        if isQuick { pendingQuickSweep = true }
    }

    mutating func markQuickSweepPending() {
        pendingQuickSweep = true
    }

    mutating func clearQuickSweepPending() {
        pendingQuickSweep = false
    }

    mutating func markAISweepTriggered() {
        aiSweepTriggeredForJob = true
    }

    /// Invoked once the 0.35s gate elapses while the job is still running.
    mutating func activateStageWordsIfReady(
        at now: TimeInterval,
        date: Date = Date(),
        isOnTranslateTab: Bool,
        reduceMotion: Bool
    ) -> Action {
        guard stageWordsGate.shouldShow(at: now) else { return .none }
        if stageWordsStartDate == nil {
            stageWordsStartDate = date
        }
        showStageWords = true
        if isOnTranslateTab {
            preferDarkTabBar = true
            if !reduceMotion {
                showKnob = false
                lineLoweredToBottom = true
                return .lowerToFullScreenDark
            }
        } else {
            preferDarkTabBar = false
        }
        return .none
    }

    /// Remaining minimum dwell time before revealing a completed result.
    func remainingMinimumDwell(at now: TimeInterval, reduceMotion: Bool) -> TimeInterval {
        guard showStageWords, !reduceMotion else { return 0 }
        return stageWordsGate.remainingMinimumDwell(at: now)
    }

    /// User switched away from the Translate tab.
    mutating func handleLeftTranslateTab() {
        // Never leak the dark full-screen tab bar appearance onto Dictionary or Settings.
        preferDarkTabBar = false
    }

    /// User returned to the Translate tab.
    /// - If a job is still running and past the 0.35s threshold (or was already showing),
    ///   re-enters full-screen dark + stage words while keeping the original `stageWordsStartDate`
    ///   so elapsed seconds continue seamlessly.
    /// - If no job is running, guarantees all transition leftovers are cleaned and any displaced
    ///   line is restored.
    mutating func handleReturnedToTranslateTab(
        isBusy: Bool,
        isImageTransitionBusy: Bool,
        at now: TimeInterval,
        date: Date = Date(),
        reduceMotion: Bool,
        isLineDisplaced: Bool
    ) -> Action {
        if isImageTransitionBusy {
            showStageWords = false
            stageWordsGate.reset()
            stageWordsStartDate = nil
            lineLoweredToBottom = false
            preferDarkTabBar = true
            return .none
        }
        if isBusy {
            if showStageWords || stageWordsGate.shouldShow(at: now) {
                if stageWordsStartDate == nil {
                    stageWordsStartDate = date
                }
                showStageWords = true
                preferDarkTabBar = true
                if !reduceMotion {
                    showKnob = false
                    lineLoweredToBottom = true
                    return .lowerToFullScreenDark
                }
            }
            return .none
        }
        // Not busy: scrub any leftover state and recover the line if displaced.
        return finish(
            reason: .completedWithoutReveal,
            isOnTranslateTab: true,
            reduceMotion: reduceMotion,
            isLineDisplaced: isLineDisplaced || lineLoweredToBottom
        )
    }

    /// Single unified exit point for every end-of-transition path:
    /// AI completion, Quick completion (text or image), error, user stop, clear,
    /// module switch, or loading a history item.
    mutating func finish(
        reason: EndReason,
        isOnTranslateTab: Bool,
        reduceMotion: Bool,
        isLineDisplaced: Bool
    ) -> Action {
        let hadLineAtBottom = lineLoweredToBottom || isLineDisplaced
        let hadStageWords = showStageWords

        stageWordsGate.reset()
        stageWordsStartDate = nil
        pendingQuickSweep = false
        preferDarkTabBar = false
        lineLoweredToBottom = false

        if !isOnTranslateTab {
            showStageWords = false
            showKnob = true
            return .recordRestInBackground
        }

        if reason == .completedWithReveal {
            if reduceMotion {
                showStageWords = false
                showKnob = true
                return .restoreToRest(fadeWords: false)
            }
            showKnob = false
            return .sweepToRest
        }

        showStageWords = false
        showKnob = true
        if hadLineAtBottom || hadStageWords {
            return .restoreToRest(fadeWords: hadStageWords)
        }
        return .none
    }

    /// Called after the 0.85s upward reveal sweep finishes.
    mutating func completeSweepCleanup() {
        showStageWords = false
        stageWordsGate.reset()
        stageWordsStartDate = nil
        lineLoweredToBottom = false
        preferDarkTabBar = false
        showKnob = true
    }

    mutating func setShowKnob(_ visible: Bool) {
        showKnob = visible
    }
}

/// Sample one timeline for both text and picture stops. The pane geometry
/// stays independent of the short stroke, so controls can be used immediately.
struct StopLineMotion: Equatable {
    static let squeeze = 0.18
    static let vibration = 0.42
    static let recovery = 0.22
    static let duration = squeeze + vibration + recovery

    let start: Date
    let originY: CGFloat
    let buttonY: CGFloat
    let restY: CGFloat

    struct Frame: Equatable {
        var width: CGFloat
        var y: CGFloat
        var amplitude: CGFloat
        var wordsOpacity: Double
    }

    func frame(at elapsed: TimeInterval, width: CGFloat, reduceMotion: Bool = false) -> Frame {
        let t = reduceMotion || !elapsed.isFinite ? Self.duration : max(0, elapsed)
        let short = min(width, 72)
        func ease(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }
        if t < Self.squeeze {
            let p = ease(t / Self.squeeze)
            return Frame(width: width + (short - width) * p, y: originY + (buttonY - originY) * p,
                         amplitude: 0, wordsOpacity: 1 - p)
        }
        if t < Self.squeeze + Self.vibration {
            let p = (t - Self.squeeze) / Self.vibration
            return Frame(width: short, y: buttonY, amplitude: 6 * (1 - p) * sin(4 * .pi * p), wordsOpacity: 0)
        }
        let p = ease(min(1, (t - Self.squeeze - Self.vibration) / Self.recovery))
        return Frame(width: short + (width - short) * p, y: buttonY + (restY - buttonY) * p,
                     amplitude: 0, wordsOpacity: 0)
    }
}

/// OCR uses image coordinates (0 at the top). Vision boxes have their origin
/// at the bottom. Finish the current pass concurrently with translation.
struct OCRScan: Equatable {
    static let pass = 1.6
    static let trail: CGFloat = 90
    static let lightUp = 0.12
    static let finish = 0.70
    static let travel = finish - lightUp
    let start: Date
    var recognized: Date?

    struct Position: Equatable {
        let fraction: Double
        let downward: Bool
    }

    private func reading(at date: Date) -> Position {
        let phase = (max(0, date.timeIntervalSince(start)) / Self.pass).truncatingRemainder(dividingBy: 2)
        return Position(fraction: phase < 1 ? phase : 2 - phase, downward: phase < 1)
    }

    func position(at date: Date) -> Position {
        guard let recognized, date >= recognized else { return reading(at: date) }
        let origin = reading(at: recognized)
        let end = origin.downward ? 1.0 : 0.0
        let progress = min(1, date.timeIntervalSince(recognized) / Self.travel)
        return Position(fraction: origin.fraction + (end - origin.fraction) * progress, downward: origin.downward)
    }

    /// Boxes behind the line light immediately. The last one has 120 ms
    /// left to fade in before the translating label takes over.
    func delay(for box: OCRTextBox) -> TimeInterval {
        guard let recognized else { return 0 }
        let p = reading(at: recognized)
        let y = 1 - box.y - box.height / 2
        let remaining = p.downward ? 1 - p.fraction : p.fraction
        let delta = p.downward ? y - p.fraction : p.fraction - y
        return Self.travel * min(1, max(0, delta / max(remaining, 0.000001)))
    }

    static func rows(_ boxes: [OCRTextBox]) -> [OCRTextBox] {
        guard boxes.count > 60 else { return boxes }
        var rows: [OCRTextBox] = []
        for box in boxes.sorted(by: { $0.y + $0.height / 2 > $1.y + $1.height / 2 }) {
            if let last = rows.last,
               abs((last.y + last.height / 2) - (box.y + box.height / 2)) <= min(last.height, box.height) * 0.5 {
                rows[rows.count - 1] = last.union(box)
            } else {
                rows.append(box)
            }
        }
        return rows
    }
}

/// A tab can first appear halfway through another tab's movement. Use one
/// monotonic clock for both surfaces, the stroke, its handle and the masks.
struct TabDividerMotion: Equatable, Sendable {
    static let duration: TimeInterval = 0.33
    static let fade: TimeInterval = 0.15
    let from: CGFloat
    let to: CGFloat
    let start: TimeInterval
    let contentStart: TimeInterval
    let localDuration: TimeInterval?

    init(from: CGFloat, to: CGFloat, at start: TimeInterval, contentStart: TimeInterval? = nil,
         localDuration: TimeInterval? = nil) {
        self.localDuration = localDuration
        self.from = from
        self.to = to
        self.start = start
        self.contentStart = contentStart ?? start
    }

    func position(at time: TimeInterval) -> CGFloat {
        let t = CGFloat(min(1, max(0, (time - start) / (localDuration ?? Self.duration))))
        if localDuration != nil {
            guard t > 0, t < 1 else { return t == 0 ? from : to }
            // Sample the existing keyboard timing curve (0.45, 0, 0.55, 1).
            // Invert its time axis before reading its position.
            var lo: CGFloat = 0, hi: CGFloat = 1
            for _ in 0..<14 {
                let u = (lo + hi) / 2
                let x = u * (1.35 + u * (-1.05 + 0.70 * u))
                if x < t { lo = u } else { hi = u }
            }
            let u = (lo + hi) / 2
            return from + (to - from) * u * u * (3 - 2 * u)
        }
        return from + (to - from) * (1 - (1 - t) * (1 - t) * (1 - t))
    }

    func opacity(at time: TimeInterval) -> Double {
        if localDuration != nil { return 1 }
        let t = min(1, max(0, (time - contentStart) / Self.fade))
        return t * (2 - t)
    }
}

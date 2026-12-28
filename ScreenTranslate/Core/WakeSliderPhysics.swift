import Foundation
import CoreGraphics

/// Haptic events fired by `WakeSlider` (injectable callback for deterministic testing).
enum WakeSliderHapticEvent: Equatable, Sendable {
    /// Fired each time the slider crosses into a new discrete step.
    case step
    /// Fired as an extra tactile notch when crossing onto or past the automatic value.
    case passedAuto
}

/// Pure wave & quantization engine for `WakeSlider` (inspired by bencho.dev wake-slider).
/// Kept in `ScreenTranslateCore` so both unit tests and SwiftUI views share exact math.
struct WakeSliderWaveEngine: Equatable, Sendable {
    static let defaultBarCount: Int = 37
    static let baseHeight: CGFloat = 18
    static let peakHeight: CGFloat = 32
    static let barWidth: CGFloat = 3
    static let activeBarWidth: CGFloat = 3.5
    static let barCornerRadius: CGFloat = 2
    /// Trailing wake bars settle completely back to `baseHeight` within 0.45s.
    static let decayDuration: TimeInterval = 0.45
    /// Entry stagger per bar when swapping in the bottom bar (0.006s * index).
    static let entryStaggerPerBar: TimeInterval = 0.006

    struct Impulse: Equatable, Sendable {
        var amplitude: CGFloat
        var timestamp: TimeInterval
    }

    let barCount: Int
    private(set) var impulses: [Int: Impulse] = [:]
    private var lastPosition: Double?
    private var lastSampleTime: TimeInterval?

    init(barCount: Int = defaultBarCount) {
        self.barCount = max(3, barCount)
    }

    /// Maps a continuous value in `range` to a discrete bar index `0 ..< barCount`.
    static func barIndex(for value: Double, in range: ClosedRange<Double>, barCount: Int = defaultBarCount) -> Int {
        let span = max(0.0001, range.upperBound - range.lowerBound)
        let norm = min(1, max(0, (value - range.lowerBound) / span))
        return Int((norm * Double(max(1, barCount - 1))).rounded())
    }

    /// Maps normalized drag progress `0...1` to a quantized value snapped to `step`.
    static func quantizedValue(normalized: Double, in range: ClosedRange<Double>, step: Double = 1) -> Double {
        let clamped = min(1, max(0, normalized))
        let raw = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
        guard step > 0 else { return raw }
        let snapped = (raw / step).rounded() * step
        return min(range.upperBound, max(range.lowerBound, snapped))
    }

    /// Computes which haptic events should fire when stepping from `oldValue` to `newValue`.
    static func hapticsTriggered(
        from oldValue: Double,
        to newValue: Double,
        autoValue: Double?,
        epsilon: Double = 0.001
    ) -> [WakeSliderHapticEvent] {
        guard abs(newValue - oldValue) > epsilon else { return [] }
        var events: [WakeSliderHapticEvent] = [.step]
        if let autoValue {
            let landedOnAuto = abs(newValue - autoValue) <= epsilon
            let crossedAuto = (oldValue < autoValue - epsilon && newValue > autoValue + epsilon)
                || (oldValue > autoValue + epsilon && newValue < autoValue - epsilon)
            if landedOnAuto || crossedAuto {
                events.append(.passedAuto)
            }
        }
        return events
    }

    /// Records a drag sample at `normalizedPosition` (0...1) and raises trailing bars behind
    /// the finger proportionally to drag speed, up to `peakHeight` (32pt).
    mutating func registerDrag(
        normalizedPosition: Double,
        at now: TimeInterval,
        overrideSpeedBarsPerSecond: Double? = nil
    ) {
        let pos = min(1, max(0, normalizedPosition)) * Double(barCount - 1)
        let dt = lastSampleTime.map { max(0.008, now - $0) } ?? 0.016
        let deltaBars = lastPosition.map { pos - $0 } ?? 0
        let rawSpeed = overrideSpeedBarsPerSecond ?? abs(deltaBars) / dt
        // Direction of movement: positive = dragging right, so wake trails to the left (-1).
        let direction: Double = deltaBars == 0 ? 1 : (deltaBars > 0 ? 1 : -1)

        lastPosition = pos
        lastSampleTime = now

        // Speed factor: slow drag yields subtle wake (~0.35), brisk swipe hits full 1.0 (32pt).
        let speedFactor = min(1.0, max(0.28, rawSpeed / 42.0))
        let maxLift = Self.peakHeight - Self.baseHeight
        let headIndex = Int(pos.rounded())

        // Wake trails behind the pointer across up to 7 bars, plus slight bleed on 1 bar ahead.
        let trailLength = 7
        for step in 0...trailLength {
            let idx = headIndex - Int(direction) * step
            guard idx >= 0, idx < barCount else { continue }
            let falloff = pow(max(0, 1.0 - Double(step) / Double(trailLength + 1)), 1.35)
            let lift = maxLift * CGFloat(speedFactor * falloff)
            guard lift > 0.35 else { continue }
            let current = decayedAmplitude(for: idx, at: now)
            if lift >= current {
                impulses[idx] = Impulse(amplitude: min(maxLift, lift), timestamp: now)
            }
        }

        // Also touch any skipped bars during fast swipes so the wake looks continuous.
        if let prev = lastPosition.map({ $0 - deltaBars }) {
            let lo = max(0, Int(min(prev, pos).rounded()))
            let hi = min(barCount - 1, Int(max(prev, pos).rounded()))
            if hi - lo > 1 {
                for idx in lo...hi {
                    let lift = maxLift * CGFloat(speedFactor * 0.82)
                    let current = decayedAmplitude(for: idx, at: now)
                    if lift >= current {
                        impulses[idx] = Impulse(amplitude: min(maxLift, lift), timestamp: now)
                    }
                }
            }
        }
    }

    mutating func endDrag() {
        lastPosition = nil
        lastSampleTime = nil
    }

    /// Removes impulses whose `decayDuration` (0.45s) has fully elapsed.
    mutating func pruneExpired(at now: TimeInterval) {
        impulses = impulses.filter { now - $0.value.timestamp < Self.decayDuration }
    }

    /// True while any bar is still settling back to `baseHeight`.
    func hasActiveWave(at now: TimeInterval) -> Bool {
        impulses.values.contains { now - $0.timestamp < Self.decayDuration }
    }

    /// Current height for bar `index` at timestamp `now`.
    /// - Active pointer bar is always `peakHeight` (32pt).
    /// - Other bars settle smoothly back to `baseHeight` (18pt) within `decayDuration` (0.45s).
    func height(forBar index: Int, activeBarIndex: Int, at now: TimeInterval) -> CGFloat {
        if index == activeBarIndex {
            return Self.peakHeight
        }
        return min(Self.peakHeight, Self.baseHeight + decayedAmplitude(for: index, at: now))
    }

    private func decayedAmplitude(for index: Int, at now: TimeInterval) -> CGFloat {
        guard let impulse = impulses[index] else { return 0 }
        let elapsed = now - impulse.timestamp
        if elapsed <= 0 { return impulse.amplitude }
        if elapsed >= Self.decayDuration { return 0 }
        let progress = elapsed / Self.decayDuration
        let remaining = pow(1.0 - progress, 2.2)
        return impulse.amplitude * CGFloat(remaining)
    }
}

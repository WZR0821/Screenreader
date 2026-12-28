import SwiftUI
import UIKit

/// Reusable wake-wave bar slider (3.1, inspired by bencho.dev `wake-slider`, pure SwiftUI).
///
/// Used across:
/// - Translation bottom bar (16...40 pt, 37 bars, swaps in place of the 58pt bottom bar)
/// - Settings › 外观与阅读 › 译文显示 (both translation size 16...40 and reader size 12...30)
/// - Dictionary › 字号 popover & settings page (DictionaryTextStep.range)
struct WakeSlider: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var barCount: Int = WakeSliderWaveEngine.defaultBarCount
    /// Value representing the automatic preset (used for the extra haptic notch when crossed).
    var autoValue: Double? = nil
    /// Whether the slider is currently in automatic mode.
    var isAuto: Bool = false
    /// Invoked when double-tapping the readout number or tapping the leading 「自动」 button.
    var onResetToAuto: (() -> Void)? = nil
    /// Displays the 42×42 confirm ✓ button on the trailing edge (translation page bar).
    var showConfirmButton: Bool = false
    var onConfirm: (() -> Void)? = nil
    /// Whether to display the leading 「A」 / 「自动」 indicator inside the slider row.
    var showLeadingAccessory: Bool = true
    /// Whether to display the trailing numeric readout inside the slider row.
    var showTrailingReadout: Bool = true
    /// Custom formatted readout shown on the right of the bars (defaults to integer value).
    var valueText: ((Double, Bool) -> String)? = nil
    /// Staggers bar heights left-to-right (0.006s/bar) on initial appearance.
    var staggerOnAppear: Bool = false
    /// Optional visual preview wave trigger (used for deterministic screenshot states).
    var previewWavePosition: Double? = nil
    var accessibilityLabelText: String
    var accessibilityValueFormatter: ((Double, Bool) -> String)? = nil
    var accessibilityID: String
    /// Optional override for haptic events (defaults to system UIImpactFeedbackGenerator).
    var onHaptic: ((WakeSliderHapticEvent) -> Void)? = nil

    @State private var wave: WakeSliderWaveEngine
    @State private var isDragging = false
    @State private var barsRevealed = false
    @State private var lastEmittedValue: Double?
    @State private var waveDecayTask: Task<Void, Never>?
    @State private var waveActive = false

    private let stepFeedback = UIImpactFeedbackGenerator(style: .light)
    private let autoFeedback = UIImpactFeedbackGenerator(style: .medium)

    init(
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1,
        barCount: Int = WakeSliderWaveEngine.defaultBarCount,
        autoValue: Double? = nil,
        isAuto: Bool = false,
        onResetToAuto: (() -> Void)? = nil,
        showConfirmButton: Bool = false,
        onConfirm: (() -> Void)? = nil,
        showLeadingAccessory: Bool = true,
        showTrailingReadout: Bool = true,
        valueText: ((Double, Bool) -> String)? = nil,
        staggerOnAppear: Bool = false,
        previewWavePosition: Double? = nil,
        accessibilityLabelText: String,
        accessibilityValueFormatter: ((Double, Bool) -> String)? = nil,
        accessibilityID: String,
        onHaptic: ((WakeSliderHapticEvent) -> Void)? = nil
    ) {
        self._value = value
        self.range = range
        self.step = step
        self.barCount = barCount
        self.autoValue = autoValue
        self.isAuto = isAuto
        self.onResetToAuto = onResetToAuto
        self.showConfirmButton = showConfirmButton
        self.onConfirm = onConfirm
        self.showLeadingAccessory = showLeadingAccessory
        self.showTrailingReadout = showTrailingReadout
        self.valueText = valueText
        self.staggerOnAppear = staggerOnAppear
        self.previewWavePosition = previewWavePosition
        self.accessibilityLabelText = accessibilityLabelText
        self.accessibilityValueFormatter = accessibilityValueFormatter
        self.accessibilityID = accessibilityID
        self.onHaptic = onHaptic
        self._wave = State(initialValue: WakeSliderWaveEngine(barCount: barCount))
    }

    private var activeBarIndex: Int {
        WakeSliderWaveEngine.barIndex(for: value, in: range, barCount: barCount)
    }

    private var leftBarColor: Color {
        colorScheme == .dark ? theme.lowerAccent : theme.upperBackground
    }

    private var rightBarColor: Color {
        theme.lowerText.opacity(0.22)
    }

    private var formattedValue: String {
        if let valueText { return valueText(value, isAuto) }
        return "\(Int(value.rounded()))"
    }

    private var formattedAccessibilityValue: String {
        if let accessibilityValueFormatter { return accessibilityValueFormatter(value, isAuto) }
        let base = "\(Int(value.rounded()))"
        return isAuto ? "\(base)，自动" : base
    }

    var body: some View {
        HStack(spacing: 10) {
            // Leading: 「自动」 quick reset when manual and resettable, else small 「A」
            if showLeadingAccessory {
                if !isAuto, let onResetToAuto {
                    Button {
                        triggerAutoReset(onResetToAuto)
                    } label: {
                        Text("自动")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.lowerAccent)
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                            .background(theme.lowerAccent.opacity(0.12), in: Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("恢复自动字号")
                    .accessibilityIdentifier("\(accessibilityID)-auto")
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                } else {
                    Text(verbatim: "A")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(theme.lowerText)
                        .frame(minWidth: 14)
                        .accessibilityHidden(true)
                }
            }

            // Center: 37 vertical wake bars (TimelineView runs ONLY while dragging or decaying)
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !(isDragging || waveActive) || reduceMotion)) { context in
                let now = context.date.timeIntervalSinceReferenceDate
                barTrack(at: now)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .accessibilityHidden(true)
            .background {
                WakeSliderAccessibilityBridge(
                    identifier: accessibilityID,
                    label: accessibilityLabelText,
                    accessibilityValueText: formattedAccessibilityValue,
                    value: value,
                    range: range,
                    onIncrement: { adjustBy(step) },
                    onDecrement: { adjustBy(-step) },
                    onDirectSet: { raw in
                        let clamped = min(range.upperBound, max(range.lowerBound, (raw / max(0.001, step)).rounded() * step))
                        let events = WakeSliderWaveEngine.hapticsTriggered(from: value, to: clamped, autoValue: autoValue)
                        if abs(clamped - value) >= 0.001 {
                            value = clamped
                            if !events.isEmpty { emit(events) }
                        }
                    }
                )
            }

            // Trailing readout number (20pt bold, double-tap resets to automatic)
            if showTrailingReadout {
                Text(formattedValue)
                    .font(.system(size: 20, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(theme.lowerText)
                    .frame(minWidth: 28, alignment: .trailing)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if let onResetToAuto {
                            triggerAutoReset(onResetToAuto)
                        }
                    }
                    .accessibilityLabel("\(accessibilityLabelText)数值 \(formattedAccessibilityValue)")
                    .accessibilityHint(onResetToAuto != nil ? "轻点两下恢复自动" : "")
                    .accessibilityIdentifier("\(accessibilityID)-value")
            }

            if showConfirmButton, let onConfirm {
                Button(action: onConfirm) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(theme.upperText)
                        .frame(width: 42, height: 42)
                        .background(theme.upperBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.92))
                .accessibilityLabel("完成调节")
                .accessibilityIdentifier("\(accessibilityID)-confirm")
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isAuto)
        .onAppear {
            stepFeedback.prepare()
            autoFeedback.prepare()
            if staggerOnAppear && !reduceMotion {
                barsRevealed = false
                DispatchQueue.main.async {
                    barsRevealed = true
                }
            } else {
                barsRevealed = true
            }
            if let previewPos = previewWavePosition {
                let now = Date().timeIntervalSinceReferenceDate
                wave.registerDrag(normalizedPosition: previewPos, at: now, overrideSpeedBarsPerSecond: 48)
                waveActive = true
            }
        }
        .onDisappear {
            waveDecayTask?.cancel()
            waveDecayTask = nil
        }
    }

    private func barTrack(at now: TimeInterval) -> some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let active = activeBarIndex
            HStack(spacing: 0) {
                ForEach(0..<barCount, id: \.self) { index in
                    let isActive = index == active
                    let targetHeight = reduceMotion
                        ? (isActive ? WakeSliderWaveEngine.peakHeight : WakeSliderWaveEngine.baseHeight)
                        : wave.height(forBar: index, activeBarIndex: active, at: now)
                    let revealed = barsRevealed || !staggerOnAppear || reduceMotion
                    let barColor: Color = isActive ? theme.scanLine : (index < active ? leftBarColor : rightBarColor)

                    RoundedRectangle(cornerRadius: WakeSliderWaveEngine.barCornerRadius, style: .continuous)
                        .fill(barColor)
                        .frame(
                            width: isActive ? WakeSliderWaveEngine.activeBarWidth : WakeSliderWaveEngine.barWidth,
                            height: targetHeight
                        )
                        .scaleEffect(x: 1, y: revealed ? 1 : 0.12, anchor: .bottom)
                        .opacity(revealed ? 1 : 0)
                        .animation(
                            staggerOnAppear && !reduceMotion
                                ? .spring(response: 0.28, dampingFraction: 0.78).delay(Double(index) * WakeSliderWaveEngine.entryStaggerPerBar)
                                : nil,
                            value: barsRevealed
                        )

                    if index < barCount - 1 {
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { drag in
                        let normalized = min(1, max(0, Double(drag.location.x / width)))
                        handleDragChanged(normalized: normalized)
                    }
                    .onEnded { _ in
                        handleDragEnded()
                    }
            )
        }
    }

    private func handleDragChanged(normalized: Double) {
        let now = Date().timeIntervalSinceReferenceDate
        if !isDragging {
            isDragging = true
            lastEmittedValue = value
            stepFeedback.prepare()
            autoFeedback.prepare()
        }
        waveDecayTask?.cancel()
        waveDecayTask = nil

        if !reduceMotion {
            wave.registerDrag(normalizedPosition: normalized, at: now)
            waveActive = true
        }

        let next = WakeSliderWaveEngine.quantizedValue(normalized: normalized, in: range, step: step)
        let previous = lastEmittedValue ?? value
        let events = WakeSliderWaveEngine.hapticsTriggered(from: previous, to: next, autoValue: autoValue)
        if !events.isEmpty {
            lastEmittedValue = next
            value = next
            emit(events)
        }
    }

    private func handleDragEnded() {
        isDragging = false
        lastEmittedValue = nil
        wave.endDrag()

        guard !reduceMotion else {
            waveActive = false
            return
        }
        waveDecayTask?.cancel()
        waveDecayTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int((WakeSliderWaveEngine.decayDuration * 1000).rounded()) + 40))
            guard !Task.isCancelled else { return }
            let now = Date().timeIntervalSinceReferenceDate
            wave.pruneExpired(at: now)
            if !isDragging && !wave.hasActiveWave(at: now) {
                waveActive = false
            }
        }
    }

    private func adjustBy(_ delta: Double) {
        let next = min(range.upperBound, max(range.lowerBound, ((value + delta) / max(0.001, step)).rounded() * step))
        let events = WakeSliderWaveEngine.hapticsTriggered(from: value, to: next, autoValue: autoValue)
        guard !events.isEmpty else { return }
        value = next
        emit(events)
    }

    private func triggerAutoReset(_ reset: () -> Void) {
        reset()
        emit([.passedAuto])
    }

    private func emit(_ events: [WakeSliderHapticEvent]) {
        for event in events {
            if let onHaptic {
                onHaptic(event)
            } else {
                switch event {
                case .step:
                    stepFeedback.impactOccurred(intensity: 0.72)
                case .passedAuto:
                    autoFeedback.impactOccurred(intensity: 0.92)
                }
            }
        }
    }
}

/// Real UISlider accessibility bridge so VoiceOver, XCUITest (`app.sliders[...]`),
/// and UIKit accessibility inspection all see a native `.adjustable` slider with exact
/// label, formatted value, identifier, and normalized adjustment — without rendering any
/// visual UISlider chrome or intercepting touch/drag gestures on the SwiftUI wake track.
private struct WakeSliderAccessibilityBridge: UIViewRepresentable {
    let identifier: String
    let label: String
    let accessibilityValueText: String
    let value: Double
    let range: ClosedRange<Double>
    let onIncrement: () -> Void
    let onDecrement: () -> Void
    let onDirectSet: (Double) -> Void

    final class AccessibleTrackSlider: UISlider {
        var onIncrement: (() -> Void)?
        var onDecrement: (() -> Void)?
        var onDirectSet: ((Double) -> Void)?
        var customAccessibilityValue: String = ""

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            minimumTrackTintColor = .clear
            maximumTrackTintColor = .clear
            thumbTintColor = .clear
            setThumbImage(UIImage(), for: .normal)
            setMinimumTrackImage(UIImage(), for: .normal)
            setMaximumTrackImage(UIImage(), for: .normal)
            isUserInteractionEnabled = false
            isAccessibilityElement = true
            accessibilityTraits = .adjustable
            addTarget(self, action: #selector(handleValueChanged), for: .valueChanged)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var accessibilityValue: String? {
            get { customAccessibilityValue }
            set { if let newValue { customAccessibilityValue = newValue } }
        }

        override func accessibilityIncrement() {
            onIncrement?()
        }

        override func accessibilityDecrement() {
            onDecrement?()
        }

        @objc private func handleValueChanged() {
            onDirectSet?(Double(value))
        }
    }

    func makeUIView(context: Context) -> AccessibleTrackSlider {
        let slider = AccessibleTrackSlider()
        updateUIView(slider, context: context)
        return slider
    }

    func updateUIView(_ uiView: AccessibleTrackSlider, context: Context) {
        uiView.accessibilityIdentifier = identifier
        uiView.accessibilityLabel = label
        uiView.customAccessibilityValue = accessibilityValueText
        uiView.minimumValue = Float(range.lowerBound)
        uiView.maximumValue = Float(range.upperBound)
        if abs(Double(uiView.value) - value) > 0.01 {
            uiView.value = Float(value)
        }
        uiView.onIncrement = onIncrement
        uiView.onDecrement = onDecrement
        uiView.onDirectSet = onDirectSet
    }
}

import SwiftUI

/// Pieces of 2.2's motion. Every one is plain SwiftUI and steps aside when
/// 减弱动态效果 is on.

// MARK: - One way in (2.4)

/// The app's motion in one place (Docs/SPEC_2.4.0.md section 4): springs of
/// 0.2 to 0.45 seconds that leave the page usable while they run. With
/// 减弱动态效果 on, what moves or grows only fades.
enum Motion {
    /// Most changes: a state that comes or goes, a card that changes height.
    static let standard: Animation = .snappy(duration: 0.3)
    /// A change of place or size the eye should follow, such as a card turning.
    static let gentle: Animation = .smooth(duration: 0.38)
    /// Small things: a button's press, a symbol.
    static let quick: Animation = .snappy(duration: 0.2)
    /// What every motion becomes with 减弱动态效果.
    static let fade: Animation = .easeInOut(duration: 0.2)

    /// For `withAnimation` in an action, where the environment is not at hand.
    @MainActor static func animation(_ base: Animation = standard) -> Animation {
        UIAccessibility.isReduceMotionEnabled || EnvironmentValues.reducedFixture ? fade : base
    }
}

/// Disable implicit animation with 减弱动态效果.
private struct MotionAnimation<Value: Equatable>: ViewModifier {
    @Environment(\.readerReduceMotion) private var reduceMotion
    var animation: Animation
    var value: Value

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// Animate value changes only when motion is enabled.
    func motion<Value: Equatable>(_ animation: Animation = Motion.standard, value: Value) -> some View {
        modifier(MotionAnimation(animation: animation, value: value))
    }
}

/// Comes in fading and rising a few points (or growing a little); goes the
/// same way. With 减弱动态效果 it only fades.
struct LiftTransition: Transition {
    var y: CGFloat = 8
    var scale: CGFloat = 1
    var anchor: UnitPoint = .center

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(LiftEffect(active: !phase.isIdentity, y: y, scale: scale, anchor: anchor))
    }
}

private struct LiftEffect: ViewModifier {
    @Environment(\.readerReduceMotion) private var reduceMotion
    var active: Bool
    var y: CGFloat
    var scale: CGFloat
    var anchor: UnitPoint

    func body(content: Content) -> some View {
        let moves = active && !reduceMotion
        content
            .opacity(active ? 0 : 1)
            .scaleEffect(moves ? scale : 1, anchor: anchor)
            .offset(y: moves ? y : 0)
    }
}

extension Transition where Self == LiftTransition {
    /// Fades in rising 8 points.
    static var lift: LiftTransition { LiftTransition() }
    /// Fades in from `y` points lower and `scale` times the size.
    static func lift(y: CGFloat = 8, scale: CGFloat = 1, anchor: UnitPoint = .center) -> LiftTransition {
        LiftTransition(y: y, scale: scale, anchor: anchor)
    }
}

/// A button the app draws itself: a little smaller and dimmer while pressed,
/// and dimmed while disabled, as the `.plain` buttons it replaced were.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    /// The button is a piece of interactive glass from iOS 26, which answers
    /// the touch itself; it then takes no press of its own there.
    var glass = false

    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration, scale: scale, glass: glass && LiquidGlass.isActive)
    }

    private struct PressableBody: View {
        @Environment(\.readerReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        let configuration: ButtonStyleConfiguration
        let scale: CGFloat
        let glass: Bool

        var body: some View {
            // Interactive glass shows the touch itself.
            let pressed = configuration.isPressed && !glass
            configuration.label
                .opacity(isEnabled ? (pressed ? 0.72 : 1) : 0.4)
                .scaleEffect(pressed && !reduceMotion ? scale : 1)
                .animation(reduceMotion ? nil : Motion.quick, value: configuration.isPressed)
        }
    }
}

/// Fades a part of a page in, rising a few points, `index` steps after the
/// first, the first time it appears: a word's page builds up headword,
/// meanings and the AI tiles one after another in under 0.45 seconds.
private struct Reveal: ViewModifier {
    @Environment(\.readerReduceMotion) private var reduceMotion
    /// Nil: shown at once.
    var index: Int?
    @State private var shown = false

    func body(content: Content) -> some View {
        if let index, !reduceMotion {
            content
                .opacity(shown ? 1 : 0)
                .offset(y: shown || reduceMotion ? 0 : 10)
                .onAppear {
                    guard !shown else { return }
                    withAnimation((reduceMotion ? Motion.fade : .smooth(duration: 0.3)).delay(Double(min(index, 3)) * 0.05)) {
                        shown = true
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    /// See `Reveal`. Nil leaves the view as it is.
    func reveal(_ index: Int?) -> some View { modifier(Reveal(index: index)) }
}

/// Streamed text that arrives line by line: each new line fades and rises in,
/// instead of characters popping in one by one.
struct StreamingLinesText: View {
    @Environment(\.readerReduceMotion) private var reduceMotion
    let text: String
    var font: Font = .body
    var lineSpacing: CGFloat = 4

    var body: some View {
        let lines = text.components(separatedBy: "\n")
        VStack(alignment: .leading, spacing: lineSpacing) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line).font(line.isEmpty ? .caption2 : font)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 6)))
            }
        }
        .textSelection(.enabled)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: lines.count)
        .accessibilityElement(children: .combine)
    }
}

/// Grey lines that breathe while an answer is on its way, in place of a spinner.
struct LoadingLines: View {
    @Environment(\.readerReduceMotion) private var reduceMotion
    var widths: [CGFloat] = [1, 0.86, 0.58]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                GeometryReader { proxy in
                    Capsule().fill(Color(uiColor: .tertiarySystemFill)).frame(width: proxy.size.width * width)
                }.frame(height: 11)
            }
        }
        .phaseAnimator(reduceMotion ? [true] : [false, true]) { content, bright in
            content.opacity(bright ? 1 : 0.4)
        } animation: { _ in .easeInOut(duration: 0.85) }
        .accessibilityElement().accessibilityLabel("正在生成").accessibilityIdentifier("aiLoadingLines")
    }
}

/// A faint moving edge in the colours of Apple Intelligence while the AI model works.
struct AIWorkingGlow: ViewModifier {
    @Environment(\.readerReduceMotion) private var reduceMotion
    var active: Bool
    var cornerRadius: CGFloat
    @State private var turn = false

    func body(content: Content) -> some View {
        content.overlay {
            if active && !reduceMotion {
                GeometryReader { proxy in
                    let side = hypot(proxy.size.width, proxy.size.height)
                    AngularGradient(colors: [.purple, .blue, .cyan, .mint, .orange, .pink, .purple], center: .center)
                        .frame(width: side, height: side)
                        .rotationEffect(.degrees(turn && !reduceMotion ? 360 : 0))
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                        .mask(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(lineWidth: 1.5))
                        .opacity(0.6)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
                .transition(.opacity)
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.linear(duration: 2.8).repeatForever(autoreverses: false)) { turn = true }
                }
                .onDisappear { turn = false }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: active)
    }
}

extension View {
    func aiWorkingGlow(_ active: Bool, cornerRadius: CGFloat) -> some View {
        modifier(AIWorkingGlow(active: active, cornerRadius: cornerRadius))
    }
}

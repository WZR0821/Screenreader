import SwiftUI

/// Pieces of 2.2's motion. Every one is plain SwiftUI and steps aside when
/// 减弱动态效果 is on.

/// Streamed text that arrives line by line: each new line fades and rises in,
/// instead of characters popping in one by one.
struct StreamingLinesText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var active: Bool
    var cornerRadius: CGFloat
    @State private var turn = false

    func body(content: Content) -> some View {
        content.overlay {
            if active {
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
        .animation(.easeInOut(duration: 0.35), value: active)
    }
}

extension View {
    func aiWorkingGlow(_ active: Bool, cornerRadius: CGFloat) -> some View {
        modifier(AIWorkingGlow(active: active, cornerRadius: cornerRadius))
    }
}

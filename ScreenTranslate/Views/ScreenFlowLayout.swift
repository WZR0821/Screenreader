import SwiftUI

/// Places the texts of a screenshot where `ScreenFlow` puts them. The
/// subviews are the texts in reading order, then one divider for each thin line.
struct ScreenFlowLayout: Layout {
    var flow: ScreenFlow
    var spacing: ScreenFlow.Spacing
    var alignsBottoms = false

    struct Cache {
        var natural: [Double]
        var width: Double?
        var placement: ScreenFlow.Placement?
    }

    func makeCache(subviews: Subviews) -> Cache {
        // A point to spare: a text set exactly as wide as it measures can wrap.
        Cache(natural: subviews.prefix(flow.items.count).map { ceil($0.sizeThatFits(.unspecified).width) + 1 })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = makeCache(subviews: subviews) }

    private func placement(width: Double, subviews: Subviews, cache: inout Cache) -> ScreenFlow.Placement {
        if let placement = cache.placement, cache.width == width { return placement }
        let placement = flow.place(width: width, spacing: spacing, alignsBottoms: alignsBottoms, natural: cache.natural) { index, width in
            Double(subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        }
        cache.width = width; cache.placement = placement
        return placement
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320
        return CGSize(width: width, height: placement(width: max(1, width), subviews: subviews, cache: &cache).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let placement = placement(width: max(1, bounds.width), subviews: subviews, cache: &cache)
        for (index, frame) in placement.frames.enumerated() where subviews.indices.contains(index) {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.x, y: bounds.minY + frame.y), anchor: .topLeading,
                                  proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
        for (index, y) in placement.rules.enumerated() where subviews.indices.contains(flow.items.count + index) {
            subviews[flow.items.count + index].place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), anchor: .leading,
                                                     proposal: ProposedViewSize(width: bounds.width, height: 1))
        }
    }
}

/// The pieces of a screen on its own lines: bubbles where it is a chat, thin
/// lines where it has them, outlined capsules for buttons, and timeline nodes
/// for tracking pages. `content` draws one piece; the popup and the app use
/// different text views.
struct ScreenFlowView<Content: View>: View {
    let layout: ScreenLayout
    /// The size of the text, the space between its lines, and the reader's paragraph spacing.
    let em: Double, leading: Double, spacingScale: Double
    let paired: Bool
    var accent: Color = .accentColor
    @ViewBuilder let content: (Int, ScreenLayout.Piece) -> Content

    var body: some View {
        let flow = layout.flow(paired: paired)
        ScreenFlowLayout(flow: flow, spacing: layout.page.spacing(em: em, leading: leading, scale: spacingScale, paired: paired),
                         alignsBottoms: false) {
            ForEach(Array(layout.pieces.enumerated()), id: \.offset) { index, piece in
                content(index, piece)
                    .multilineTextAlignment(piece.edge.text)
                    .padding(.leading, piece.hasTimelineInset ? 16 : 0)
                    .overlay(alignment: .leading) {
                        if let marker = piece.timeline {
                            timelineRail(marker: marker)
                        }
                    }
                    .padding(.horizontal, piece.isBubble ? em * 0.8 : (piece.isPill ? 14 : 0))
                    .padding(.vertical, piece.isBubble ? em * 0.45 : (piece.isPill ? 6 : 0))
                    .frame(minHeight: piece.isPill ? 34 : nil)
                    .background {
                        if piece.isBubble {
                            RoundedRectangle(cornerRadius: em * 1.1, style: .continuous)
                                .fill(Color.primary.opacity(piece.place.edge == .right ? 0.13 : 0.06))
                        } else if piece.isPill {
                            RoundedRectangle(cornerRadius: 17, style: .continuous)
                                .strokeBorder(accent.opacity(0.45), lineWidth: 1)
                        }
                    }
            }
            ForEach(0..<flow.ruleCount, id: \.self) { _ in
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 0.5)
            }
        }
    }

    private func timelineRail(marker: String) -> some View {
        let isCurrent = marker == "current" || marker == "current-last"
        let isLast = marker == "last" || marker == "current-last"
        let dotY = paired ? 4.5 : 6.0
        return GeometryReader { geo in
            ZStack(alignment: .top) {
                if !isLast {
                    Rectangle()
                        .fill(Color.primary.opacity(0.18))
                        .frame(width: 1.5, height: max(0, geo.size.height + 10))
                        .offset(y: dotY + 3)
                }
                Circle()
                    .fill(isCurrent ? accent : Color.secondary.opacity(0.55))
                    .frame(width: isCurrent ? 7 : 5.5, height: isCurrent ? 7 : 5.5)
                    .offset(y: dotY)
            }
            .frame(width: 10, alignment: .center)
        }
        .frame(width: 10)
    }
}

extension ScreenPlace.Edge {
    var text: TextAlignment { self == .left ? .leading : self == .right ? .trailing : .center }
    var horizontal: HorizontalAlignment { self == .left ? .leading : self == .right ? .trailing : .center }
    var uiText: NSTextAlignment { self == .left ? .natural : self == .right ? .right : .center }
}

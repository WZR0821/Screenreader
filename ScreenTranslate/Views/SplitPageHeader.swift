import SwiftUI
import UIKit

// MARK: - Round 3 Batch 2.1 Shared SplitPageHeader & Collapsible Scroll Stage
// Reference dimensions measured on 430×932 (headerTop = 59):
// - Dictionary idle: line 236 (headerTop + 177), title 46 bold @ 68, search 58 @ 150
// - Dictionary compact: line 177 (headerTop + 118), title 28 bold, search 54 @ 106
// - Reader page: line 232 (headerTop + 173), title 40 bold @ 112 + 16pt meta, language pills 46 @ 172
// - Favorites / History / Settings subpages: line 200 (headerTop + 141), title 40 bold, subtitle 17
// - Preview settings subpage (Reader Display): line 300 (headerTop + 241), title 40 bold + live preview
// - Collapsed on scroll: line 112 (headerTop + 53), title 18 centered, snap to ends in 0.32s

enum SplitHeaderPreset {
    /// Standard subpage: 200 -> 112
    case standard
    /// Translated-detail reader page: 232 -> 112
    case reader
    /// Preview subpage (e.g. Reader Display settings): 300 -> 112
    case preview
    /// Custom offset above headerTop
    case custom(CGFloat)

    func expandedY(topInset: CGFloat) -> CGFloat {
        switch self {
        case .standard: return SplitLineMetrics.subpageExpandedY(topInset: topInset)
        case .reader: return SplitLineMetrics.readerExpandedY(topInset: topInset)
        case .preview: return SplitLineMetrics.previewHeaderExpandedY(topInset: topInset)
        case .custom(let delta): return SplitLineMetrics.headerTop(topInset: topInset) + delta
        }
    }
}

// MARK: - Interactive Edge-Swipe Pop Enabler (Restores native swipe-back when hiding system back button)

private final class InteractivePopDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var navigationController: UINavigationController?

    init(navigationController: UINavigationController) {
        self.navigationController = navigationController
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        (navigationController?.viewControllers.count ?? 0) > 1
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}

private struct InteractivePopBridge: UIViewControllerRepresentable {
    var enabled: Bool = true

    final class Coordinator {
        var delegate: InteractivePopDelegate?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        Controller(enabled: enabled, coordinator: context.coordinator)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        if let vc = uiViewController as? Controller {
            vc.enabled = enabled
            vc.apply()
        }
    }

    private final class Controller: UIViewController {
        var enabled: Bool
        weak var coordinator: Coordinator?

        init(enabled: Bool, coordinator: Coordinator) {
            self.enabled = enabled
            self.coordinator = coordinator
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        func apply() {
            guard let nav = navigationController, let gesture = nav.interactivePopGestureRecognizer else { return }
            if enabled {
                let delegate = InteractivePopDelegate(navigationController: nav)
                coordinator?.delegate = delegate
                gesture.delegate = delegate
                gesture.isEnabled = true
            } else {
                gesture.isEnabled = false
            }
        }
    }
}

extension View {
    func enableInteractivePopGesture(_ enabled: Bool = true) -> some View {
        background(InteractivePopBridge(enabled: enabled).frame(width: 0, height: 0))
    }
}

// MARK: - SplitPageHeader View (Dark upper region + animated collapsing title + orange line)

/// Places `SplitPageHeader`'s title and optional inline metadata tightly together:
/// - Metadata sits 10pt after the title on the first text baseline when it fits (scaling down to 0.75 if needed).
/// - If still too tight (e.g. long title or AX5), metadata drops cleanly onto the line below the title,
///   never getting pushed off-screen or clipped at the right edge.
private struct SplitHeaderTitleLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let titleView = subviews.first else { return .zero }
        let maxW = proposal.width ?? 360
        let titleIdeal = titleView.sizeThatFits(.unspecified)
        guard subviews.count >= 2 else {
            let fitted = titleView.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
            return CGSize(width: min(maxW, fitted.width), height: fitted.height)
        }
        let metaView = subviews[1]
        let metaIdeal = metaView.sizeThatFits(.unspecified)
        let titleFitsOneLine = titleIdeal.width <= maxW
        if titleFitsOneLine {
            let remaining = maxW - titleIdeal.width - spacing
            if remaining >= metaIdeal.width * 0.75 && remaining >= 24 {
                let metaW = min(metaIdeal.width, remaining)
                let metaFitted = metaView.sizeThatFits(ProposedViewSize(width: metaW, height: nil))
                return CGSize(width: min(maxW, titleIdeal.width + spacing + metaFitted.width),
                              height: max(titleIdeal.height, metaFitted.height))
            }
        }
        let titleFitted = titleView.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
        let metaFitted = metaView.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
        return CGSize(width: max(titleFitted.width, metaFitted.width),
                      height: titleFitted.height + lineSpacing + metaFitted.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let titleView = subviews.first else { return }
        let maxW = bounds.width
        let titleIdeal = titleView.sizeThatFits(.unspecified)
        guard subviews.count >= 2 else {
            let fitted = titleView.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
            titleView.place(at: bounds.origin, anchor: .topLeading,
                            proposal: ProposedViewSize(width: min(maxW, fitted.width), height: fitted.height))
            return
        }
        let metaView = subviews[1]
        let metaIdeal = metaView.sizeThatFits(.unspecified)
        if titleIdeal.width <= maxW {
            let remaining = maxW - titleIdeal.width - spacing
            if remaining >= metaIdeal.width * 0.75 && remaining >= 24 {
                let metaW = min(metaIdeal.width, remaining)
                let metaFitted = metaView.sizeThatFits(ProposedViewSize(width: metaW, height: nil))
                titleView.place(at: bounds.origin, anchor: .topLeading,
                                proposal: ProposedViewSize(width: titleIdeal.width, height: titleIdeal.height))
                // Align meta near the title's baseline (bottom-ish of 40pt bold title).
                let metaY = bounds.minY + max(0, titleIdeal.height - metaFitted.height - 5)
                metaView.place(at: CGPoint(x: bounds.minX + titleIdeal.width + spacing, y: metaY), anchor: .topLeading,
                               proposal: ProposedViewSize(width: metaW, height: metaFitted.height))
                return
            }
        }
        let titleFitted = titleView.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
        let metaFitted = metaView.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
        titleView.place(at: bounds.origin, anchor: .topLeading,
                        proposal: ProposedViewSize(width: min(maxW, titleFitted.width), height: titleFitted.height))
        metaView.place(at: CGPoint(x: bounds.minX, y: bounds.minY + titleFitted.height + lineSpacing), anchor: .topLeading,
                       proposal: ProposedViewSize(width: min(maxW, metaFitted.width), height: metaFitted.height))
    }
}

struct SplitPageHeader<Trailing: View, Subtitle: View>: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    let title: String
    var inlineMeta: String? = nil
    let topInset: CGFloat
    let width: CGFloat
    let expandedY: CGFloat
    let collapsedY: CGFloat
    /// 0 = fully expanded, 1 = fully collapsed (112pt on 430×932).
    let collapseProgress: CGFloat
    var backIcon: String = "chevron.left"
    var backAccessibilityLabel: String = "返回"
    var backIdentifier: String = "splitHeaderBack"
    var showBackButton: Bool = true
    var bottomAlignedSubtitle: Bool = false
    var onBack: (() -> Void)? = nil
    var extraTitleHeight: CGFloat = 0
    var onExtraTitleHeightChange: ((CGFloat) -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var subtitleContent: () -> Subtitle

    @State private var measuredTitleWidth: CGFloat = 120

    private var headerTop: CGFloat { SplitLineMetrics.headerTop(topInset: topInset) }
    private var p: CGFloat { min(1, max(0, collapseProgress)) }
    private var currentHeight: CGFloat { expandedY - (expandedY - collapsedY) * p }

    var body: some View {
        let clampedP = p
        // C2: Never shrink expanded title below 40pt even at AX5; wrap onto 2 lines when needed and push the orange line down.
        let titleExpandedSize: CGFloat = 40
        let titleCollapsedSize: CGFloat = 18
        let titleSize = titleExpandedSize + (titleCollapsedSize - titleExpandedSize) * clampedP
        let isExpandedPhase = clampedP < 0.35

        // Expanded title sits at headerTop + 53 (112 on 430×932);
        // collapsed title centers vertically alongside the 48pt top buttons (headerTop + 12).
        let expandedTitleY = headerTop + 53
        let collapsedTitleY = headerTop + 12
        let titleY = expandedTitleY + (collapsedTitleY - expandedTitleY) * clampedP

        // Smooth linear horizontal glide from left margin (20pt) to exact horizontal center.
        let collapsedMaxTitleW = max(120, width - 160)
        let currentMaxTitleW = (width - 40) + (collapsedMaxTitleW - (width - 40)) * clampedP
        let effectiveTitleW = min(measuredTitleWidth, currentMaxTitleW)
        let centerStartX = max(20, (width - effectiveTitleW) / 2)
        let titleX = 20 + (centerStartX - 20) * clampedP

        // Fade out inline meta & lower subtitle content cleanly during the first 65% of collapse.
        let detailOpacity = max(0, 1 - clampedP * 1.65)
        let detailShiftY = -12 * clampedP
        let titleWrapPush = extraTitleHeight * (1 - clampedP)

        ZStack(alignment: .topLeading) {
            theme.upperBackground

            // Top bar: back circular button (48pt) + trailing controls
            HStack(spacing: 8) {
                if showBackButton, let onBack {
                    Button(action: onBack) {
                        Image(systemName: backIcon)
                    }
                    .buttonStyle(LineCircleButtonStyle(onDarkSurface: true, diameter: 48, iconSize: 20))
                    .accessibilityLabel(backAccessibilityLabel)
                    .accessibilityIdentifier(backIdentifier)
                }

                Spacer(minLength: 8)

                trailing()
            }
            .padding(.horizontal, 16)
            .offset(y: max(topInset - 1, headerTop - 1))

            // Animated title: stays >= 40pt bold left-aligned when expanded (wraps if needed), shrinks to 18pt centered on collapse.
            // #5a: inlineMeta stays tightly 10pt after title on same baseline (scaling down to 0.75, or wrapping underneath), never pushed off-screen.
            SplitHeaderTitleLayout(spacing: 10, lineSpacing: 4) {
                Text(title)
                    .font(.system(size: titleSize, weight: clampedP > 0.65 ? .semibold : .bold))
                    .tracking(clampedP > 0.5 ? 0 : -0.5)
                    .foregroundStyle(theme.upperText)
                    .lineLimit(isExpandedPhase ? 2 : 1)
                    .minimumScaleFactor(isExpandedPhase ? 1.0 : 0.78)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("splitHeaderTitle")

                if let inlineMeta, !inlineMeta.isEmpty, detailOpacity > 0.01 {
                    Text(inlineMeta)
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(theme.upperSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .opacity(detailOpacity)
                }
            }
            .frame(maxWidth: currentMaxTitleW, alignment: .leading)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            measuredTitleWidth = geo.size.width
                            if isExpandedPhase {
                                let extra = max(0, ceil(geo.size.height - 52))
                                onExtraTitleHeightChange?(extra)
                            }
                        }
                        .onChange(of: geo.size) { _, newSize in
                            measuredTitleWidth = newSize.width
                            if isExpandedPhase {
                                let extra = max(0, ceil(newSize.height - 52))
                                onExtraTitleHeightChange?(extra)
                            }
                        }
                }
            )
            .offset(x: titleX, y: titleY)
            .allowsHitTesting(false)

            // Subtitle / pills / preview row below title (fades out on scroll)
            if detailOpacity > 0.01 {
                if bottomAlignedSubtitle {
                    let slotTop = headerTop + 106 + titleWrapPush
                    let slotHeight = max(24, expandedY - slotTop)
                    VStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 0)
                        subtitleContent()
                    }
                    .frame(width: max(1, width - 32), height: slotHeight, alignment: .bottomLeading)
                    .clipped()
                    .padding(.horizontal, 16)
                    .offset(y: slotTop + detailShiftY)
                    .opacity(detailOpacity)
                    .allowsHitTesting(detailOpacity > 0.45)
                } else {
                    subtitleContent()
                        .padding(.horizontal, 16)
                        .offset(y: headerTop + 108 + titleWrapPush + detailShiftY)
                        .opacity(detailOpacity)
                        .allowsHitTesting(detailOpacity > 0.45)
                }
            }
        }
        .frame(width: width, height: max(collapsedY, currentHeight), alignment: .topLeading)
        .clipped()
    }
}

// MARK: - Complete Collapsible Split Page Container

private struct SplitScrollMetrics: Equatable {
    let offset: CGFloat
    let maxOffset: CGFloat
}

/// Full-screen subpage container combining `SplitPageHeader`, the orange line,
/// a flicker-free scrolling body, snap-to-ends on release (0.32s), and native
/// interactive edge-swipe back navigation.
struct SplitCollapsiblePage<Trailing: View, HeaderSubtitle: View, Content: View>: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerReduceMotion) private var reduceMotion

    let title: String
    var inlineMeta: String? = nil
    var preset: SplitHeaderPreset = .standard
    var backIcon: String = "chevron.left"
    var backAccessibilityLabel: String = "返回"
    var backIdentifier: String = "splitHeaderBack"
    var showBackButton: Bool = true
    var bottomAlignedSubtitle: Bool = false
    var enableSwipeBack: Bool = true
    var scrollIdentifier: String? = nil
    var onBack: (() -> Void)? = nil
    var toastBottomOffset: CGFloat = 112
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var headerSubtitle: () -> HeaderSubtitle
    @ViewBuilder var content: (_ bottomInset: CGFloat, _ width: CGFloat) -> Content

    @State private var scrollOffset: CGFloat = 0
    @State private var maxScrollOffset: CGFloat = 0
    @State private var scrollPosition = ScrollPosition(edge: .top)
    // true while rows are temporarily hidden, false on undo, nil on commit.
    private var scrollPause: Bool? = nil
    @State private var pausedOffset: CGFloat?
    @State private var isSnapping = false
    @State private var isGlowing = false
    @State private var extraTitleHeight: CGFloat = 0

    init(
        title: String,
        inlineMeta: String? = nil,
        preset: SplitHeaderPreset = .standard,
        backIcon: String = "chevron.left",
        backAccessibilityLabel: String = "返回",
        backIdentifier: String = "splitHeaderBack",
        showBackButton: Bool = true,
        bottomAlignedSubtitle: Bool = false,
        enableSwipeBack: Bool = true,
        scrollIdentifier: String? = nil,
        scrollPause: Bool? = nil,
        onBack: (() -> Void)? = nil,
        toastBottomOffset: CGFloat = 112,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder headerSubtitle: @escaping () -> HeaderSubtitle,
        @ViewBuilder content: @escaping (_ bottomInset: CGFloat, _ width: CGFloat) -> Content
    ) {
        self.title = title
        self.inlineMeta = inlineMeta
        self.preset = preset
        self.backIcon = backIcon
        self.backAccessibilityLabel = backAccessibilityLabel
        self.backIdentifier = backIdentifier
        self.showBackButton = showBackButton
        self.bottomAlignedSubtitle = bottomAlignedSubtitle
        self.enableSwipeBack = enableSwipeBack
        self.scrollIdentifier = scrollIdentifier
        self.scrollPause = scrollPause
        self.onBack = onBack
        self.toastBottomOffset = toastBottomOffset
        self.trailing = trailing
        self.headerSubtitle = headerSubtitle
        self.content = content
    }

    var body: some View {
        GeometryReader { proxy in
            let safeTop = proxy.safeAreaInsets.top
            let safeBottom = proxy.safeAreaInsets.bottom
            let fullHeight = proxy.size.height + safeTop + safeBottom
            let width = proxy.size.width

            let collapsedY = SplitLineMetrics.compactHeaderY(topInset: safeTop)
            let expandedY = max(collapsedY + 24, preset.expandedY(topInset: safeTop) + extraTitleHeight)
            let collapseDistance = max(1, expandedY - collapsedY)
            let progress = min(1, max(0, scrollOffset / collapseDistance))
            let currentLineY = expandedY - collapseDistance * progress

            ZStack(alignment: .top) {
                theme.lowerBackground.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: expandedY)
                            .accessibilityHidden(true)

                        content(max(safeBottom, 92), width)
                            .frame(maxWidth: .infinity, alignment: .topLeading)

                        // #17: Guarantee trailing controls on every SplitCollapsiblePage scroll cleanly above the floating tab bar.
                        Color.clear
                            .frame(height: max(safeBottom, 92) + 16)
                            .accessibilityHidden(true)
                    }
                    .frame(width: width, alignment: .topLeading)
                }
                .scrollPosition($scrollPosition)
                .onChange(of: scrollPause) { _, paused in
                    if paused == true {
                        pausedOffset = scrollOffset
                    } else {
                        if paused == false, let offset = pausedOffset {
                            scrollPosition.scrollTo(y: offset)
                        }
                        pausedOffset = nil
                    }
                }
                .accessibilityIdentifier(scrollIdentifier ?? "")
                .onScrollGeometryChange(for: SplitScrollMetrics.self) { geo in
                    let offset = max(0, geo.contentOffset.y + geo.contentInsets.top)
                    let maxOff = max(0, geo.contentSize.height + geo.contentInsets.top + geo.contentInsets.bottom - geo.containerSize.height)
                    return SplitScrollMetrics(offset: offset, maxOffset: maxOff)
                } action: { _, metrics in
                    scrollOffset = metrics.offset
                    maxScrollOffset = metrics.maxOffset
                }
                .onScrollPhaseChange { oldPhase, newPhase in
                    isGlowing = (newPhase == .interacting || newPhase == .decelerating) && progress > 0.01 && progress < 0.99
                    guard newPhase == .idle, oldPhase != .idle, !isSnapping else { return }
                    guard progress > 0.02, progress < 0.98 else { return }
                    let canCollapseFully = maxScrollOffset >= collapseDistance - 1
                    let targetOffset: CGFloat = (canCollapseFully && progress >= 0.5) ? collapseDistance : 0
                    isSnapping = true
                    if reduceMotion {
                        scrollPosition.scrollTo(y: targetOffset)
                        isSnapping = false
                    } else {
                        withAnimation(SplitStageCoordinator.lineAnimation(duration: 0.32)) {
                            scrollPosition.scrollTo(y: targetOffset)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
                            isSnapping = false
                        }
                    }
                }

                SplitPageHeader(
                    title: title,
                    inlineMeta: inlineMeta,
                    topInset: safeTop,
                    width: width,
                    expandedY: expandedY,
                    collapsedY: collapsedY,
                    collapseProgress: progress,
                    backIcon: backIcon,
                    backAccessibilityLabel: backAccessibilityLabel,
                    backIdentifier: backIdentifier,
                    showBackButton: showBackButton,
                    bottomAlignedSubtitle: bottomAlignedSubtitle,
                    onBack: onBack ?? { dismiss() },
                    extraTitleHeight: extraTitleHeight,
                    onExtraTitleHeightChange: { next in
                        if abs(extraTitleHeight - next) > 1 { extraTitleHeight = next }
                    },
                    trailing: trailing,
                    subtitleContent: headerSubtitle
                )

                SplitOrangeLine(glowing: isGlowing)
                    .accessibilityIdentifier("splitOrangeLine")
                    .reportLayoutFrame("localSplitOrangeLine")
                    .padding(.top, max(0, currentLineY - 1))
                    .allowsHitTesting(false)
            }
            .frame(width: width, height: fullHeight, alignment: .top)
            .ignoresSafeArea()
        }
        .navigationBarBackButtonHidden(true)
        .splitDarkStatusBar()
        .enableInteractivePopGesture(enableSwipeBack)
        .lineToastHost(bottomOffset: toastBottomOffset)
    }
}

/// Convenience initializer for standard subpages with a single 17pt subtitle string.
extension SplitCollapsiblePage where HeaderSubtitle == AnyView {
    init(
        title: String,
        subtitle: String?,
        preset: SplitHeaderPreset = .standard,
        backIcon: String = "chevron.left",
        backAccessibilityLabel: String = "返回",
        backIdentifier: String = "splitHeaderBack",
        showBackButton: Bool = true,
        enableSwipeBack: Bool = true,
        scrollIdentifier: String? = nil,
        scrollPause: Bool? = nil,
        onBack: (() -> Void)? = nil,
        toastBottomOffset: CGFloat = 112,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder content: @escaping (_ bottomInset: CGFloat, _ width: CGFloat) -> Content
    ) {
        self.init(
            title: title,
            inlineMeta: nil,
            preset: preset,
            backIcon: backIcon,
            backAccessibilityLabel: backAccessibilityLabel,
            backIdentifier: backIdentifier,
            showBackButton: showBackButton,
            enableSwipeBack: enableSwipeBack,
            scrollIdentifier: scrollIdentifier,
            scrollPause: scrollPause,
            onBack: onBack,
            toastBottomOffset: toastBottomOffset,
            trailing: trailing,
            headerSubtitle: {
                AnyView(SplitHeaderSubtitleText(text: subtitle))
            },
            content: content
        )
    }
}

extension SplitCollapsiblePage where Trailing == EmptyView, HeaderSubtitle == AnyView {
    init(
        title: String,
        subtitle: String?,
        preset: SplitHeaderPreset = .standard,
        backIcon: String = "chevron.left",
        backAccessibilityLabel: String = "返回",
        backIdentifier: String = "splitHeaderBack",
        showBackButton: Bool = true,
        enableSwipeBack: Bool = true,
        scrollIdentifier: String? = nil,
        onBack: (() -> Void)? = nil,
        toastBottomOffset: CGFloat = 112,
        @ViewBuilder content: @escaping (_ bottomInset: CGFloat, _ width: CGFloat) -> Content
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            preset: preset,
            backIcon: backIcon,
            backAccessibilityLabel: backAccessibilityLabel,
            backIdentifier: backIdentifier,
            showBackButton: showBackButton,
            enableSwipeBack: enableSwipeBack,
            scrollIdentifier: scrollIdentifier,
            onBack: onBack,
            toastBottomOffset: toastBottomOffset,
            trailing: { EmptyView() },
            content: content
        )
    }
}

struct SplitHeaderSubtitleText: View {
    @Environment(\.appTheme) private var theme
    let text: String?

    var body: some View {
        if let text, !text.isEmpty {
            Text(text)
                .scaledFont(size: 17, relativeTo: .body, maxSize: 22)
                .foregroundStyle(theme.upperSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.leading, 4)
        }
    }
}

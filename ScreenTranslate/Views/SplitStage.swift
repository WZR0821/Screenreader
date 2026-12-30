import SwiftUI

#if DEBUG
/// Lightweight opt-in frame collector for unit tests verifying exact layout bounds
/// (e.g. verifying no control clips behind the tab bar or overlaps headers).
/// Keyed by an Environment token so test windows never collide with the host app's window.
private struct LayoutProbeTokenKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    var layoutProbeToken: UUID? {
        get { self[LayoutProbeTokenKey.self] }
        set { self[LayoutProbeTokenKey.self] = newValue }
    }
}

@MainActor
enum LayoutProbeRegistry {
    static var buckets: [UUID: [String: CGRect]] = [:]

    static func frames(for token: UUID) -> [String: CGRect] {
        buckets[token] ?? [:]
    }

    static func clear(_ token: UUID) {
        buckets.removeValue(forKey: token)
    }
}

private struct LayoutFrameReporter: ViewModifier {
    @Environment(\.layoutProbeToken) private var token
    let id: String

    func body(content: Content) -> some View {
        if let token {
            content.background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { LayoutProbeRegistry.buckets[token, default: [:]][id] = proxy.frame(in: .global) }
                        .onChange(of: proxy.frame(in: .global)) { _, rect in
                            LayoutProbeRegistry.buckets[token, default: [:]][id] = rect
                        }
                }
            )
        } else {
            content
        }
    }
}
#endif

// MARK: - Scaled Font Helper (Dynamic Type & Dictionary Text Size)

/// Scales a base point size smoothly with the current environment's `dynamicTypeSize`
/// (both system Accessibility text sizes and `.dictionaryTextSize()`).
struct ScaledFontModifier: ViewModifier {
    @ScaledMetric private var scaledSize: CGFloat
    let weight: Font.Weight
    let design: Font.Design
    let maxSize: CGFloat?

    init(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default, relativeTo style: Font.TextStyle = .body, maxSize: CGFloat? = nil) {
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
        self.design = design
        self.maxSize = maxSize
    }

    func body(content: Content) -> some View {
        let finalSize = maxSize.map { min(scaledSize, $0) } ?? scaledSize
        content.font(.system(size: finalSize, weight: weight, design: design))
    }
}

extension View {
    func scaledFont(
        size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default,
        relativeTo style: Font.TextStyle = .body,
        maxSize: CGFloat? = nil
    ) -> some View {
        modifier(ScaledFontModifier(size: size, weight: weight, design: design, relativeTo: style, maxSize: maxSize))
    }
}

// MARK: - Shared Dividing Line Coordinator (Single Source of Truth)

/// Holds the single dividing-line position shared across 词典, 翻译 and 设置
/// so switching tabs animates one continuous line instead of jumping.
@MainActor
final class SplitStageCoordinator: ObservableObject {
    static let shared = SplitStageCoordinator()

    @Published var lineY: CGFloat = 412
    @Published var isGlowing: Bool = false
    /// When non-nil, the lower pane stays anchored at this Y while `lineY` sweeps
    /// past it (the 0.85s translation sweep where translated text reveals in place).
    @Published var holdLowerAtY: CGFloat? = nil
    @Published var screenSize: CGSize = CGSize(width: 430, height: 932)
    @Published var topInset: CGFloat = 54
    @Published var bottomInset: CGFloat = 88
    /// Requested system style. The glass can start changing before the text pane moves.
    @Published var preferDarkTabBar: Bool = false

    // Each tab remembers its desired resting line Y so switching tabs can start
    // animating immediately without waiting for the destination view to measure.
    private var desiredY: [AppRouter.Tab: CGFloat] = [:]
    private var hasReceivedRealGeometry = false
    private var visibleTab: AppRouter.Tab?
    @Published private(set) var tabMotion: TabDividerMotion?
    private var tabCompletion: Task<Void, Never>?
    private(set) var pendingTabStart: TimeInterval?
    @Published private(set) var localMotion: TabDividerMotion?
    var visibleMotion: TabDividerMotion? { tabMotion ?? localMotion }
    var displayedY: CGFloat {
        visibleMotion?.position(at: pendingTabStart ?? ProcessInfo.processInfo.systemUptime) ?? lineY
    }

    /// TabView can keep the departing pane on screen during the handoff.
    /// Both panes follow one divider. Keyboard motion belongs only to its tab.
    func motion(for tab: AppRouter.Tab, activeTab: AppRouter.Tab, reduceMotion: Bool) -> TabDividerMotion? {
        guard !reduceMotion else { return nil }
        return tabMotion ?? (tab == activeTab ? localMotion : nil)
    }

    func lowerPane(for tab: AppRouter.Tab, activeTab: AppRouter.Tab, divider: CGFloat) -> (top: CGFloat, clip: CGFloat) {
        // Keep the list under the opaque header on departure and re-entry.
        // A quick reversal can otherwise leave the new header at rest while
        // its rows are still offset by the previous tab's much taller pane.
        if tab != .translate && (tab != activeTab || tabMotion != nil) {
            let edge = min(targetY(for: tab), divider)
            return (edge, edge)
        }
        return (holdLowerAtY ?? divider, divider)
    }

    private func interruptTabMotion() {
        tabCompletion?.cancel()
        tabCompletion = nil
        guard visibleMotion != nil else { return }
        lineY = displayedY
        pendingTabStart = nil
        localMotion = nil
        tabMotion = nil
    }

    private func travel(to destination: CGFloat, reduceMotion: Bool, remeasure: Bool = false) {
        let time = ProcessInfo.processInfo.systemUptime
        let start = visibleMotion?.position(at: pendingTabStart ?? time) ?? lineY
        localMotion = nil
        let fadeStart = remeasure && pendingTabStart == nil ? tabMotion?.contentStart : nil
        pendingTabStart = nil
        tabCompletion?.cancel()
        tabCompletion = nil
        cancelGlowTask()
        isSweeping = false
        holdLowerAtY = nil
        // The model stores the destination. A view mounted mid-switch samples
        // the same curve instead of animating from its own default frame.
        lineY = destination
        guard !reduceMotion, abs(destination - start) > 0.5 else {
            tabMotion = nil
            return
        }
        // Laying out a tab for the first time can take longer than the
        // transition. Hold both panes at the last visible point until the
        // selected pane is mounted. A remeasurement during travel keeps time.
        if fadeStart == nil { pendingTabStart = time }
        let motion = TabDividerMotion(from: start, to: destination, at: time, contentStart: fadeStart)
        tabMotion = motion
        if pendingTabStart == nil { finishAfterTravel(motion) }
    }

    func startPresentedTravel(for tab: AppRouter.Tab, stamp: TimeInterval) {
        guard visibleTab == tab, pendingTabStart == stamp,
              let queued = tabMotion, queued.start == stamp else { return }
        pendingTabStart = nil
        let motion = TabDividerMotion(from: queued.from, to: queued.to, at: ProcessInfo.processInfo.systemUptime)
        tabMotion = motion
        finishAfterTravel(motion)
    }

    private func finishAfterTravel(_ motion: TabDividerMotion) {
        tabCompletion = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(TabDividerMotion.duration)) } catch { return }
            guard let self, self.tabMotion == motion else { return }
            self.tabMotion = nil
            self.tabCompletion = nil
        }
    }
    private var isSweeping = false
    private var glowTask: Task<Void, Never>?
    private var persistentGlowReasons: Set<String> = []

    /// Symmetrical ease-in-out curve matching the mockup's quadratic ease.
    static func lineAnimation(duration: Double) -> Animation {
        .timingCurve(0.45, 0.0, 0.55, 1.0, duration: duration)
    }

    func defaultY(for tab: AppRouter.Tab) -> CGFloat {
        switch tab {
        case .translate:
            return SplitLineMetrics.translateY(height: screenSize.height, topInset: topInset, bottomInset: bottomInset)
        case .dictionary:
            return SplitLineMetrics.dictionaryIdleY(topInset: topInset)
        case .settings:
            return SplitLineMetrics.settingsY(height: screenSize.height, topInset: topInset)
        }
    }

    func targetY(for tab: AppRouter.Tab) -> CGFloat {
        desiredY[tab] ?? defaultY(for: tab)
    }

    /// Returns true if the live dividing line is currently away from `expectedY` or holding a lower pane offset.
    func isLineDisplaced(from expectedY: CGFloat) -> Bool {
        abs(lineY - expectedY) > 1.0 || holdLowerAtY != nil
    }

    func updateGeometry(size: CGSize, topInset: CGFloat, bottomInset: CGFloat, activeTab: AppRouter.Tab) {
        guard size.width > 0, size.height > 0 else { return }
        let changed = abs(screenSize.width - size.width) > 0.5 ||
            abs(screenSize.height - size.height) > 0.5 ||
            abs(self.topInset - topInset) > 0.5 ||
            (bottomInset > 0 && abs(self.bottomInset - bottomInset) > 0.5)
        if changed {
            screenSize = size
            self.topInset = topInset
            if bottomInset > 0 { self.bottomInset = bottomInset }
        }
        // Keep the line aligned with the real device safe-area insets on launch and rotation
        // so the opening position never lags behind by a few points (fix #10).
        if visibleTab == nil { visibleTab = activeTab }
        guard visibleTab == activeTab else { return }
        if (!hasReceivedRealGeometry || changed), !isSweeping, persistentGlowReasons.isEmpty {
            hasReceivedRealGeometry = true
            let resolved = targetY(for: activeTab)
            if abs(lineY - resolved) > 0.5 {
                if tabMotion != nil {
                    travel(to: resolved, reduceMotion: false, remeasure: true)
                    return
                }
                localMotion = nil
                holdLowerAtY = nil
                lineY = resolved
            }
        }
    }

    /// Records a tab's resting position without disturbing another active tab on screen (fix #7).
    func recordDesiredY(_ y: CGFloat?, for tab: AppRouter.Tab) {
        desiredY[tab] = y
    }

    func setDesiredY(_ y: CGFloat, for tab: AppRouter.Tab, activeTab: AppRouter.Tab, animated: Bool = false, duration: Double = 0.32, reduceMotion: Bool = false) {
        desiredY[tab] = y
        guard tab == activeTab, visibleTab == nil || visibleTab == tab else { return }
        guard abs(lineY - y) > 0.5 || holdLowerAtY != nil else { return }
        if tab == .translate && persistentGlowReasons.contains("translating") && holdLowerAtY != nil {
            holdLowerAtY = y
            return
        }
        if tabMotion != nil {
            travel(to: y, reduceMotion: reduceMotion, remeasure: true)
            return
        }
        if animated && !reduceMotion {
            move(to: y, for: tab, activeTab: activeTab, duration: duration, glow: true, reduceMotion: false)
        } else {
            cancelGlowTask()
            localMotion = nil
            isSweeping = false
            holdLowerAtY = nil
            lineY = y
        }
    }

    func resumeBusyTranslation(rest: CGFloat, reduceMotion: Bool) {
        desiredY[.translate] = rest
        setPersistentGlow(true, reason: "translating")
        // The child's tab callback and the root's callback can arrive in either order.
        guard visibleTab == .translate else { return }
        if lineY != screenSize.height {
            travel(to: screenSize.height, reduceMotion: reduceMotion, remeasure: true)
        }
        holdLowerAtY = rest
    }

    func switchTab(to tab: AppRouter.Tab, reduceMotion: Bool) {
        visibleTab = tab
        if tab == .translate, persistentGlowReasons.contains("translating"), !reduceMotion {
            let rest = targetY(for: tab)
            travel(to: screenSize.height, reduceMotion: false)
            holdLowerAtY = rest
        } else {
            travel(to: targetY(for: tab), reduceMotion: reduceMotion)
        }
    }

    /// Sets the line immediately only when `tab` is active; otherwise only updates `desiredY[tab]` if `rememberAsDesired`.
    func setImmediate(
        _ y: CGFloat,
        for tab: AppRouter.Tab,
        activeTab: AppRouter.Tab,
        rememberAsDesired: Bool = true,
        holdLowerAt: CGFloat? = nil
    ) {
        if rememberAsDesired { desiredY[tab] = y }
        guard tab == activeTab else { return }
        // An explicit placement already owns the on-screen line, even if
        // the root tab callback is still pending. Stop must be able to
        // release the held pane before that callback arrives.
        visibleTab = tab
        interruptTabMotion()
        cancelGlowTask()
        isSweeping = false
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            holdLowerAtY = holdLowerAt
            lineY = y
        }
    }

    /// Sweeps the line from `startY` to `restY` (0.85s translation / 0.90s image reveal),
    /// always saving `restY` (never `startY`) as the tab's resting position (fix #10) and
    /// leaving other tabs untouched if the user navigated away (fix #7).
    func sweep(
        from startY: CGFloat,
        to restY: CGFloat,
        for tab: AppRouter.Tab,
        activeTab: AppRouter.Tab,
        duration: Double,
        holdLower: Bool,
        reduceMotion: Bool
    ) {
        desiredY[tab] = restY
        guard tab == activeTab else { return }
        interruptTabMotion()
        if reduceMotion || duration <= 0 {
            cancelGlowTask()
            isSweeping = false
            holdLowerAtY = nil
            lineY = restY
            return
        }
        isSweeping = true
        holdLowerAtY = holdLower ? restY : nil
        lineY = startY
        move(to: restY, for: tab, activeTab: activeTab, duration: duration, glow: true, holdLowerAt: holdLower ? restY : nil, reduceMotion: false)
    }

    func move(
        to y: CGFloat,
        for tab: AppRouter.Tab,
        activeTab: AppRouter.Tab,
        duration: Double = 0.42,
        glow: Bool = true,
        holdLowerAt: CGFloat? = nil,
        reduceMotion: Bool = false
    ) {
        desiredY[tab] = y
        guard tab == activeTab else { return }
        interruptTabMotion()
        cancelGlowTask()
        if reduceMotion || duration <= 0 {
            isSweeping = false
            holdLowerAtY = nil
            lineY = y
            refreshGlow()
            return
        }
        holdLowerAtY = holdLowerAt
        if glow {
            isGlowing = true
        }
        if isSweeping {
            withAnimation(Self.lineAnimation(duration: duration)) { lineY = y }
        } else {
            // The model already holds the destination while the keyboard
            // moves. Use the same clock for rendering and for tab handoff.
            localMotion = TabDividerMotion(from: lineY, to: y, at: ProcessInfo.processInfo.systemUptime,
                                           localDuration: duration)
            lineY = y
        }
        glowTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(Int(duration * 1000))) } catch { return }
            guard let self else { return }
            self.glowTask = nil
            self.localMotion = nil
            self.isSweeping = false
            self.holdLowerAtY = nil
            self.refreshGlow()
        }
    }

    func setPersistentGlow(_ active: Bool, reason: String) {
        if active {
            persistentGlowReasons.insert(reason)
        } else {
            persistentGlowReasons.remove(reason)
        }
        refreshGlow()
    }

    private func cancelGlowTask() {
        glowTask?.cancel()
        glowTask = nil
        refreshGlow()
    }

    private func refreshGlow() {
        isGlowing = glowTask != nil || !persistentGlowReasons.isEmpty
    }
}

// MARK: - Orange Dividing Line View

private struct StoppingOrangeLine: View {
    @Environment(\.appTheme) private var theme
    let motion: StopLineMotion

    var body: some View {
        TimelineView(.animation) { tick in
            Canvas { context, size in
                let frame = motion.frame(at: tick.date.timeIntervalSince(motion.start), width: size.width)
                let left = (size.width - frame.width) / 2
                var path = Path()
                path.move(to: CGPoint(x: left, y: frame.y))
                for i in 1...48 {
                    let p = CGFloat(i) / 48
                    path.addLine(to: CGPoint(x: left + p * frame.width,
                                             y: frame.y + frame.amplitude * sin(2 * .pi * p)))
                }
                context.stroke(path, with: .color(theme.scanLine), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

struct SplitOrangeLine: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    var glowing: Bool

    var body: some View {
        Rectangle()
            .fill(theme.scanLine)
            .frame(height: 2)
            .shadow(color: glowing && !reduceMotion ? theme.scanLine.opacity(0.60) : .clear, radius: 16, x: 0, y: 0)
            .shadow(color: glowing && !reduceMotion ? theme.scanLine.opacity(0.45) : .clear, radius: 6, x: 0, y: 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: glowing)
    }
}

// MARK: - Split Glass Surface Helpers (App pages only, never in system popups)

struct SplitGlassSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    var fallbackFill: Color
    var tint: Color?
    var interactive: Bool
    var strokeColor: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), LiquidGlass.isActive, !reduceTransparency, contrast != .increased {
            content
                .background(tint == nil ? fallbackFill.opacity(0.22) : .clear, in: shape)
                .clipShape(shape)
                .glassEffect(GlassCardSurface<S, EmptyView>.glass(tint: tint, interactive: interactive), in: shape)
        } else {
            solid(content)
        }
        #else
        solid(content)
        #endif
    }

    private func solid(_ content: Content) -> some View {
        content
            .background(fallbackFill, in: shape)
            .overlay {
                shape.strokeBorder(
                    strokeColor ?? theme.lowerSeparator,
                    lineWidth: contrast == .increased ? 1 : 0.7
                )
            }
    }
}

/// Liquid Glass tuned specifically for controls sitting on the dark upper half
/// (dictionary search field, circular header buttons). Forces dark glass appearance
/// and tints with the deepened upper surface so `#F6F2EA` text keeps >= 4.5 contrast
/// in both light and dark modes (fix #4).
struct SplitUpperGlassSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    var interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), LiquidGlass.isActive, !reduceTransparency, contrast != .increased {
            // C1: Apply `.dark` colorScheme ONLY to the glass backdrop layer so foreground
            // TextFields keep the app's true colorScheme (light keyboard in light mode).
            content
                .background {
                    shape
                        .fill(theme.upperControlFill)
                        .glassEffect(
                            GlassCardSurface<S, EmptyView>.glass(tint: theme.upperBackground.opacity(0.62), interactive: interactive),
                            in: shape
                        )
                        .environment(\.colorScheme, .dark)
                }
                .clipShape(shape)
        } else {
            solid(content)
        }
        #else
        solid(content)
        #endif
    }

    private func solid(_ content: Content) -> some View {
        content
            .background(theme.upperControlFill, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(theme.upperText.opacity(0.35), lineWidth: 1)
                }
            }
    }
}

extension View {
    /// Applies Liquid Glass on iOS 26+ when allowed, falling back to a crisp solid surface.
    func splitGlass<S: InsettableShape>(
        _ shape: S,
        fallback: Color,
        tint: Color? = nil,
        interactive: Bool = true,
        stroke: Color? = nil
    ) -> some View {
        modifier(SplitGlassSurface(shape: shape, fallbackFill: fallback, tint: tint, interactive: interactive, strokeColor: stroke))
    }

    /// Dark-tuned Liquid Glass for controls placed on the dark upper half (fix #4).
    func splitUpperGlass<S: InsettableShape>(_ shape: S, interactive: Bool = true) -> some View {
        modifier(SplitUpperGlassSurface(shape: shape, interactive: interactive))
    }

    /// Reports global-space frame to `LayoutProbeRegistry` only when tests opt in via `.environment(\.layoutProbeToken, ...)`.
    @ViewBuilder
    func reportLayoutFrame(_ id: String) -> some View {
        #if DEBUG
        modifier(LayoutFrameReporter(id: id))
        #else
        self
        #endif
    }

    /// Keeps the navigation bar transparent while forcing white status bar text over the dark upper half.
    func splitDarkStatusBar() -> some View {
        self
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

// MARK: - Shared Root Split Stage (Used by 词典 / 翻译 / 设置)

/// Extend the pane touching the top of the tab bar all the way to the bottom.
/// The crossing is evaluated at the animated position, including on reversal.
struct TextStageUpperSurface: Shape {
    var lineY: CGFloat
    let bottomInset: CGFloat

    var animatableData: CGFloat {
        get { lineY }
        set { lineY = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let height = lineY >= rect.height - bottomInset ? rect.height : max(0, lineY)
        return Path(CGRect(origin: rect.origin, size: CGSize(width: rect.width, height: height)))
    }
}

extension TabDividerMotion {
    /// TabView already crossfades the two pages. Keep incoming text readable
    /// even if a cold layout holds the divider at its origin for several frames.
    func paneOpacity(at time: TimeInterval) -> Double {
        0.8 + 0.2 * opacity(at: time)
    }
}

/// Renders the two-tone screen split by the shared orange line.
struct SplitStageView<Upper: View, Lower: View, Overlay: View>: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @ObservedObject var stage = SplitStageCoordinator.shared
    @ObservedObject private var router = AppRouter.shared

    let tab: AppRouter.Tab
    var customSplitLayer: Bool = false
    var stopMotion: StopLineMotion? = nil
    @ViewBuilder var upper: (_ metrics: SplitStageGeometry) -> Upper
    @ViewBuilder var lower: (_ metrics: SplitStageGeometry) -> Lower
    @ViewBuilder var overlay: (_ metrics: SplitStageGeometry) -> Overlay

    private var isTextStage: Bool { tab == .translate && !customSplitLayer }

    var body: some View {
        GeometryReader { proxy in
            let safeTop = proxy.safeAreaInsets.top
            let safeBottom = proxy.safeAreaInsets.bottom
            // The content width already excludes both sensor insets. Only the
            // surfaces and divider should fill the edge-to-edge canvas.
            let canvasWidth = proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
            let fullSize = CGSize(
                width: proxy.size.width,
                height: proxy.size.height + safeTop + safeBottom
            )
            let selected = router.tab == tab
            let hasBounds = proxy.size.width > 0 && proxy.size.height > 0
            let motion = stage.motion(for: tab, activeTab: router.tab, reduceMotion: reduceMotion)
            let pending = stage.pendingTabStart
            // Resolve ordinary tab layouts at the two endpoints. SwiftUI
            // interpolates their frames, masks and offsets in one transaction
            // without rebuilding both editors and all settings rows every tick.
            // Image clipping and keyboard movement still need live coordinates.
            let nativeTravel = !customSplitLayer && !reduceMotion && stage.tabMotion != nil
            let presentedStart = nativeTravel && pending == nil ? motion?.start : nil
            // Linear time, cubic ease-out for motion and quadratic for opacity.
            // These are exactly the curves sampled by TabDividerMotion when
            // reversing direction or interrupting a trip with a drag.
            let travelCurve: Animation? = presentedStart == nil ? nil :
                .timingCurve(1.0 / 3, 1, 2.0 / 3, 1, duration: TabDividerMotion.duration)
            let fadeCurve: Animation? = presentedStart == nil ? nil :
                .timingCurve(1.0 / 3, 2.0 / 3, 2.0 / 3, 1, duration: TabDividerMotion.fade)
            TimelineView(.animation(paused: motion == nil || pending != nil || nativeTravel)) { _ in
                let now = pending ?? ProcessInfo.processInfo.systemUptime
                let lineY = presentedStart != nil ? stage.lineY : (motion?.position(at: now) ?? stage.lineY)
                // The system already fades the outgoing pane. Fading it in
                // again would flash its content over the incoming pane.
                let opacity = selected && presentedStart == nil ? (motion?.paneOpacity(at: now) ?? 1) : 1
                let pane = stage.lowerPane(for: tab, activeTab: router.tab, divider: lineY)
                let lowerTop = pane.top
                let metrics = SplitStageGeometry(
                    size: fullSize,
                    topInset: safeTop,
                    bottomInset: safeBottom,
                    lineY: lineY,
                    lowerTopY: lowerTop
                )

                ZStack(alignment: .top) {
                    // Reduced motion leaves the divider at rest even while showing stage words.
                    ((!isTextStage || reduceMotion) && stage.preferDarkTabBar ? theme.upperBackground : theme.lowerBackground)
                        .ignoresSafeArea()

                    lower(metrics)
                        .animation(fadeCurve) { $0.opacity(opacity) }
                        .frame(width: fullSize.width, height: max(0, fullSize.height - lowerTop), alignment: .top)
                        .clipped()
                        .offset(y: lowerTop)
                        .mask(alignment: .top) {
                            Rectangle()
                                .frame(width: fullSize.width, height: max(0, fullSize.height - pane.clip))
                                .offset(y: pane.clip)
                        }

                    if customSplitLayer {
                        if canvasWidth > fullSize.width {
                            theme.upperBackground
                                .frame(height: SplitLineMetrics.imageTopY(topInset: safeTop))
                                .allowsHitTesting(false)
                        }
                        upper(metrics).opacity(opacity)
                    } else {
                        if isTextStage {
                            TextStageUpperSurface(lineY: lineY, bottomInset: safeBottom)
                                .fill(theme.upperBackground)
                                .allowsHitTesting(false)
                        }
                        ZStack(alignment: .top) {
                            if !isTextStage { theme.upperBackground }
                            upper(metrics).animation(fadeCurve) { $0.opacity(opacity) }
                        }
                        .frame(width: canvasWidth, height: max(0, lineY), alignment: .top)
                        .clipped()
                    }

                    Group {
                        if let stopMotion {
                            StoppingOrangeLine(motion: stopMotion)
                                .transition(.identity)
                        } else {
                            let divider = SplitOrangeLine(glowing: stage.isGlowing)
                                .offset(y: lineY - 1)
                                .transition(.identity)
                            if isTextStage {
                                // Keep the stroke and its glow out of the glass sampling area.
                                divider.frame(height: max(0, fullSize.height - safeBottom), alignment: .top)
                                    .clipped()
                            } else {
                                divider
                            }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("splitOrangeLine")

                    overlay(metrics)
                        .zIndex(10)
                }
                .animation(travelCurve, value: presentedStart)
                // A new hosting window can grow from zero width in the same
                // transaction as a tab change. Only interpolate the divider,
                // never the initial canvas or its half-width handle position.
                .transaction(value: canvasWidth) { transaction in
                    if nativeTravel {
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                }
                .frame(width: canvasWidth, height: fullSize.height, alignment: .top)
                .ignoresSafeArea()
            }
            .onChange(of: selected && hasBounds ? pending : nil, initial: true) { _, stamp in
                guard let stamp, router.tab == tab else { return }
                stage.startPresentedTravel(for: tab, stamp: stamp)
            }
            .onAppear {
                guard router.tab == tab else { return }
                stage.updateGeometry(size: fullSize, topInset: safeTop, bottomInset: safeBottom, activeTab: router.tab)
            }
            .onChange(of: fullSize) { _, newSize in
                guard router.tab == tab else { return }
                stage.updateGeometry(size: newSize, topInset: safeTop, bottomInset: safeBottom, activeTab: router.tab)
            }
            .onChange(of: safeTop) { _, newTop in
                guard router.tab == tab else { return }
                stage.updateGeometry(size: fullSize, topInset: newTop, bottomInset: safeBottom, activeTab: router.tab)
            }
            .onChange(of: safeBottom) { _, newBottom in
                guard router.tab == tab else { return }
                stage.updateGeometry(size: fullSize, topInset: safeTop, bottomInset: newBottom, activeTab: router.tab)
            }
        }
        .splitDarkStatusBar()
        .toolbarColorScheme((colorScheme == .dark || stage.preferDarkTabBar) ? .dark : .light, for: .tabBar)
        .background {
            TabBarStyleBridge(preferDark: stage.preferDarkTabBar)
                .frame(width: 0, height: 0)
        }
    }
}

/// Switches the actual `UITabBar.overrideUserInterfaceStyle` to `.dark` during full-screen dark
/// transitions (`StageWords` / image recognition) so iOS 26 Liquid Glass renders a true dark
/// tab bar even in light mode, then restores `.unspecified` the instant the line rises or stops.
private struct TabBarStyleBridge: UIViewControllerRepresentable {
    let preferDark: Bool

    func makeUIViewController(context: Context) -> Controller {
        Controller(preferDark: preferDark)
    }

    func updateUIViewController(_ uiViewController: Controller, context: Context) {
        uiViewController.preferDark = preferDark
        uiViewController.apply()
    }

    final class Controller: UIViewController {
        var preferDark: Bool

        init(preferDark: Bool) {
            self.preferDark = preferDark
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            apply()
        }

        func apply() {
            let target: UIUserInterfaceStyle = preferDark ? .dark : .unspecified
            if let tabBar = findTabBar() {
                if tabBar.overrideUserInterfaceStyle != target {
                    tabBar.overrideUserInterfaceStyle = target
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, let tabBar = self.findTabBar() else { return }
                let desired: UIUserInterfaceStyle = self.preferDark ? .dark : .unspecified
                if tabBar.overrideUserInterfaceStyle != desired {
                    tabBar.overrideUserInterfaceStyle = desired
                }
            }
        }

        private func findTabBar() -> UITabBar? {
            if let tb = tabBarController?.tabBar { return tb }
            var cursor = parent
            while let p = cursor {
                if let tb = p.tabBarController?.tabBar { return tb }
                if let tbc = p as? UITabBarController { return tbc.tabBar }
                cursor = p.parent
            }
            func search(_ view: UIView) -> UITabBar? {
                if let tb = view as? UITabBar { return tb }
                for sub in view.subviews {
                    if let found = search(sub) { return found }
                }
                return nil
            }
            if let window = view.window {
                return search(window)
            }
            return nil
        }
    }
}

struct SplitStageGeometry: Equatable {
    let size: CGSize
    let topInset: CGFloat
    let bottomInset: CGFloat
    let lineY: CGFloat
    let lowerTopY: CGFloat

    var headerTop: CGFloat { SplitLineMetrics.headerTop(topInset: topInset) }
}

// MARK: - Local Split Stage (For Pushed Entry Detail, Favorites, Full Reader)

struct LocalSplitStageView<Upper: View, Lower: View>: View {
    @Environment(\.appTheme) private var theme
    let lineY: CGFloat
    var glowing: Bool = false
    @ViewBuilder var upper: (_ topInset: CGFloat, _ width: CGFloat) -> Upper
    @ViewBuilder var lower: (_ bottomInset: CGFloat, _ width: CGFloat) -> Lower

    var body: some View {
        GeometryReader { proxy in
            let safeTop = proxy.safeAreaInsets.top
            let safeBottom = proxy.safeAreaInsets.bottom
            let fullHeight = proxy.size.height + safeTop + safeBottom
            let clampedY = min(max(lineY, safeTop + 50), max(safeTop + 60, fullHeight - 160))

            ZStack(alignment: .top) {
                theme.lowerBackground
                    .ignoresSafeArea()

                lower(safeBottom, proxy.size.width)
                    .frame(width: proxy.size.width, height: max(0, fullHeight - clampedY), alignment: .top)
                    .clipped()
                    .offset(y: clampedY)

                ZStack(alignment: .top) {
                    theme.upperBackground
                    upper(safeTop, proxy.size.width)
                }
                .frame(width: proxy.size.width, height: clampedY, alignment: .top)
                .clipped()

                SplitOrangeLine(glowing: glowing)
                    .accessibilityIdentifier("splitOrangeLine")
                    .reportLayoutFrame("localSplitOrangeLine")
                    .padding(.top, max(0, clampedY - 1))
                    .allowsHitTesting(false)
            }
            .frame(width: proxy.size.width, height: fullHeight, alignment: .top)
            .ignoresSafeArea()
        }
        .navigationBarBackButtonHidden(true)
        .splitDarkStatusBar()
    }
}

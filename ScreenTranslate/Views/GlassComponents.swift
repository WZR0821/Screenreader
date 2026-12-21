import SwiftUI

// MARK: - Liquid Glass (2.4.0, Docs/SPEC_2.4.0.md section 3)

/// iOS 26 Liquid Glass. Every iOS 26 check lives in this file; the rest of the
/// app asks these helpers and never writes `glassEffect` itself. On iOS 18, or
/// when built with an SDK older than iOS 26, everything draws as 2.3.1 did.
///
/// The rules: system parts change with the SDK by themselves; the controls and
/// cards the app draws become `.regular` glass (never `.clear`); text on glass
/// keeps a wash of the card colour under it; no glass inside glass, so buttons
/// in a glass card stay filled. The system glass follows 降低透明度 and
/// 增强对比度 by itself; what the app draws around it reads them too and turns
/// opaque, with a clear edge, when they are on.
enum LiquidGlass {
    /// The system draws Liquid Glass. Worked out once: it cannot change while the app runs.
    static let isActive: Bool = {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--fixture-no-glass") { return false }
            #endif
            return Bundle.main.object(forInfoDictionaryKey: "UIDesignRequiresCompatibility") as? Bool != true
        }
        #endif
        return false
    }()

    /// How much of the card colour lies under text on a glass card, so the page
    /// behind does not run through the words. DEBUG builds read
    /// `--screenreader-glass-card-tint=<0...0.6>` so screenshots can compare.
    @MainActor static var cardReadability: Double {
        #if DEBUG
        if let cardOverride { return cardOverride }
        let prefix = "--screenreader-glass-card-tint="
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }),
           let value = Double(argument.dropFirst(prefix.count)) {
            return min(max(value, 0), 0.6)
        }
        #endif
        return 0.25
    }

    /// How strongly the theme colour glows behind the pages: 1 as designed,
    /// smaller to fade it, 0 to leave the plain grouped background.
    @MainActor static var backdropStrength: Double {
        #if DEBUG
        if let backdropOverride { return backdropOverride }
        #endif
        return 1
    }

    #if DEBUG
    /// For tests that read pixels off the page: 0 draws the plain background.
    @MainActor static var backdropOverride: Double?
    /// For tests that read pixels off the page: 1 makes the card colour under
    /// a glass card opaque. A window snapshot does not draw the glass itself,
    /// so the card's edge would not show.
    @MainActor static var cardOverride: Double?
    #endif

    /// The corner radius of a card on glass: the system's own grouped lists
    /// are this round on iOS 26.
    static let cardRadius: CGFloat = 26
}

extension View {
    /// A row of the dictionary's system lists. On glass a little of the page
    /// comes through it, unless Reduce Transparency or Increase Contrast is on;
    /// before iOS 26 it is the system's row.
    func glassListRow() -> some View { modifier(GlassListRow()) }
}

private struct GlassListRow: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if LiquidGlass.isActive {
            content.listRowBackground(reduceTransparency || contrast == .increased ? Theme.card : Theme.card.opacity(0.74))
        } else {
            content
        }
    }
}

// MARK: Cards

/// A card in `shape`: `.regular` glass from iOS 26, with a light wash of the
/// card colour under its text; before iOS 26, whatever `otherwise` draws (the
/// card as it was). With 降低透明度 the glass gives way to the opaque card
/// colour and a hairline edge; with 增强对比度 the glass keeps an edge you can see.
struct GlassCardSurface<S: InsettableShape, Fallback: View>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    /// A colour the glass takes on, for a selected tile.
    var tint: Color?
    var interactive: Bool
    /// Whether text lies on the card: it then gets the card colour under it.
    var readable: Bool
    let otherwise: (AnyView) -> Fallback

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), LiquidGlass.isActive {
            if reduceTransparency {
                content
                    .background(tint ?? .clear, in: shape)
                    .background(Theme.card, in: shape)
                    .overlay { shape.strokeBorder(Color(uiColor: .separator), lineWidth: contrast == .increased ? 1 : 0.5) }
            } else {
                content
                    .background(readable && tint == nil ? Theme.card.opacity(LiquidGlass.cardReadability) : .clear, in: shape)
                    .clipShape(shape)
                    .glassEffect(Self.glass(tint: tint, interactive: interactive), in: shape)
                    .overlay {
                        if contrast == .increased {
                            shape.strokeBorder(Color.primary.opacity(0.5), lineWidth: 1).allowsHitTesting(false)
                        }
                    }
            }
        } else {
            otherwise(AnyView(content))
        }
        #else
        otherwise(AnyView(content))
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    static func glass(tint: Color?, interactive: Bool) -> Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
    #endif
}

extension View {
    /// A glass card from iOS 26; before, `otherwise` draws the card as it was.
    func glassCard<S: InsettableShape, Fallback: View>(
        _ shape: S, tint: Color? = nil, interactive: Bool = false, readable: Bool = true,
        @ViewBuilder otherwise: @escaping (AnyView) -> Fallback
    ) -> some View {
        modifier(GlassCardSurface(shape: shape, tint: tint, interactive: interactive, readable: readable, otherwise: otherwise))
    }

    /// A glass card from iOS 26; before, `fallback` filled in `shape`.
    func glassCard<S: InsettableShape>(_ shape: S, fallback: Color, tint: Color? = nil,
                                       interactive: Bool = false, readable: Bool = true) -> some View {
        glassCard(shape, tint: tint, interactive: interactive, readable: readable) { $0.background(fallback, in: shape) }
    }

    /// Draws the glass shapes inside as one group from iOS 26, as Apple asks
    /// for neighbouring glass: they render together and blend where they come
    /// within `spacing` of each other.
    @ViewBuilder
    func glassGroup(spacing: CGFloat = 8) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), LiquidGlass.isActive {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Gives a glass shape an identity in `namespace`, so that it flows from
    /// one place to another as the identity moves (iOS 26). No-op before.
    @ViewBuilder
    func glassIdentity<ID: Hashable & Sendable>(_ id: ID?, in namespace: Namespace.ID) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), LiquidGlass.isActive {
            glassEffectID(id, in: namespace)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

// MARK: Buttons

extension View {
    /// The system glass button from iOS 26 (`prominent`: tinted with the
    /// theme colour); before, whatever `otherwise` makes of it.
    @ViewBuilder
    func glassButton<Fallback: View>(prominent: Bool = false, @ViewBuilder otherwise: (Self) -> Fallback) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), LiquidGlass.isActive {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            otherwise(self)
        }
        #else
        otherwise(self)
        #endif
    }
}

// MARK: Bars and sheets

/// A bar that floats over the bottom of a page: glass with a margin on each
/// side from iOS 26; before, the system bar material edge to edge.
struct FloatingBar: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    var cornerRadius: CGFloat = 28

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), LiquidGlass.isActive {
            Group {
                if reduceTransparency {
                    content.background(Theme.card, in: shape)
                        .overlay { shape.strokeBorder(Color(uiColor: .separator), lineWidth: contrast == .increased ? 1 : 0.5) }
                } else {
                    content.glassEffect(.regular, in: shape)
                        .overlay {
                            if contrast == .increased { shape.strokeBorder(Color.primary.opacity(0.5), lineWidth: 1).allowsHitTesting(false) }
                        }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 6)
        } else {
            content.background(.bar)
        }
        #else
        content.background(.bar)
        #endif
    }
}

/// A notice that sits at the top of a page, under the navigation bar: a glass
/// strip from iOS 26 (the page scrolls under it); before, the page colour.
struct TopNoticeBar: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if LiquidGlass.isActive {
            content.glassCard(RoundedRectangle(cornerRadius: 20, style: .continuous), fallback: Theme.background)
                .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 6)
        } else {
            content.background(Theme.background)
        }
    }
}

extension View {
    /// A bottom bar that floats on glass from iOS 26, the system bar before.
    func floatingBar(cornerRadius: CGFloat = 28) -> some View { modifier(FloatingBar(cornerRadius: cornerRadius)) }

    /// A notice strip at the top of a page.
    func topNoticeBar() -> some View { modifier(TopNoticeBar()) }

    /// A sheet's background: `color` and a corner radius of 28 before iOS 26.
    /// From iOS 26 a sheet at half height is the system's glass, and turns
    /// opaque by itself as it is pulled to full height; a colour would cover it.
    @ViewBuilder
    func sheetSurface(_ color: Color = Theme.background) -> some View {
        if LiquidGlass.isActive {
            self
        } else {
            presentationCornerRadius(28).presentationBackground(color)
        }
    }

    /// A sheet's corners: 28 before iOS 26; from iOS 26 the system's own.
    @ViewBuilder
    func sheetCorners() -> some View {
        if LiquidGlass.isActive { self } else { presentationCornerRadius(28) }
    }

    /// From iOS 26 the tab bar shrinks while a page scrolls down, as in the
    /// system apps. Pages that fit one screen never scroll, so they keep it whole.
    @ViewBuilder
    func tabBarMinimizesOnScroll() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), LiquidGlass.isActive {
            tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// The page's background: `color` before iOS 26; from iOS 26 the grouped
    /// background with the theme colour glowing faintly through, so the glass
    /// on the page has something to show.
    /// - Parameter backdrop: false keeps `color` on glass too.
    @ViewBuilder
    func pageBackground(_ color: Color = Theme.background, backdrop: Bool = true) -> some View {
        if LiquidGlass.isActive && backdrop {
            background { GlassBackdrop() }
        } else {
            background(color)
        }
    }
}

// MARK: Backdrop

/// The grouped background with two or three soft glows of the theme colour,
/// like a wallpaper's colour coming faintly through (section 3.4). It does not
/// move: glass over a moving backdrop redraws every frame on every page. With
/// 降低透明度 or 增强对比度 it is the plain grouped background.
struct GlassBackdrop: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// The glow's colour: the theme's own, or a cool grey for 石墨, whose
    /// near-black would only darken the page.
    private var glow: Color {
        let settings = theme.settings
        if settings.accentTheme == .graphite { return Color(red: 0.52, green: 0.58, blue: 0.68) }
        return theme.accent
    }

    var body: some View {
        ZStack {
            Theme.background
            if !reduceTransparency, contrast != .increased, LiquidGlass.backdropStrength > 0 {
                GeometryReader { proxy in
                    let width = proxy.size.width, height = proxy.size.height
                    let strength = (scheme == .dark ? 0.22 : 0.13) * LiquidGlass.backdropStrength
                    spot(at: CGPoint(x: width * 0.08, y: height * 0.04), radius: width * 0.95, opacity: strength)
                    spot(at: CGPoint(x: width * 1.02, y: height * 0.46), radius: width * 0.8, opacity: strength * 0.7)
                    spot(at: CGPoint(x: width * 0.22, y: height * 0.98), radius: width * 0.9, opacity: strength * 0.8)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func spot(at center: CGPoint, radius: CGFloat, opacity: Double) -> some View {
        Circle()
            .fill(RadialGradient(colors: [glow.opacity(opacity), glow.opacity(opacity * 0.45), glow.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: radius))
            .frame(width: radius * 2, height: radius * 2)
            .position(center)
    }
}

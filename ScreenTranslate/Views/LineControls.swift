import SwiftUI
import UIKit

// MARK: - Round 3 Batch 2.2 Shared Controls (Orange Dividing Line Language)
// Every interactive control carries a segment of the signature orange line
// that animates on press or appearance (respecting Reduce Motion).
// NOTE: System popups (ReaderIntents) must NEVER use glassEffect or animations;
//       all controls here are for in-app screens only.

// MARK: - 1. Primary & Secondary Buttons (58pt / 52pt, orange sweep on press)

struct LinePrimaryButtonStyle: ButtonStyle {
    enum Variant {
        case primary
        case secondary
        case destructive
        case subtle
    }

    var height: CGFloat = 58
    var cornerRadius: CGFloat = 20
    var fontSize: CGFloat = 19
    var variant: Variant = .primary
    var minWidth: CGFloat? = nil
    var fullWidth: Bool = true
    var useGlass: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            height: height,
            cornerRadius: cornerRadius,
            fontSize: fontSize,
            variant: variant,
            minWidth: minWidth,
            fullWidth: fullWidth,
            useGlass: useGlass
        )
    }

    private struct BodyView: View {
        @Environment(\.appTheme) private var theme
        @Environment(\.readerReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled

        let configuration: Configuration
        let height: CGFloat
        let cornerRadius: CGFloat
        let fontSize: CGFloat
        let variant: Variant
        let minWidth: CGFloat?
        let fullWidth: Bool
        let useGlass: Bool

        private var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        }

        private var backgroundColor: Color {
            switch variant {
            case .primary: return theme.upperBackground
            case .secondary: return theme.lowerCard
            case .destructive: return Color.red
            case .subtle: return theme.lowerBackground
            }
        }

        private var foregroundColor: Color {
            switch variant {
            case .primary: return theme.upperText
            case .secondary, .subtle: return theme.lowerText
            case .destructive: return Color.white
            }
        }

        var body: some View {
            let pressed = configuration.isPressed && isEnabled
            let sweepOffset: CGFloat = pressed ? -(height - 16) : 0

            configuration.label
                .scaledFont(size: fontSize, weight: .semibold, relativeTo: .body, maxSize: fontSize + 7)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .foregroundStyle(foregroundColor)
                .padding(.horizontal, 16)
                .frame(minWidth: minWidth, maxWidth: fullWidth ? .infinity : nil, minHeight: height)
                .contentShape(shape)
                .background {
                    if useGlass && variant == .primary {
                        Color.clear.splitGlass(
                            shape,
                            fallback: theme.upperBackground,
                            tint: theme.upperBackground.opacity(0.88),
                            interactive: true,
                            stroke: .clear
                        )
                    } else if useGlass && variant == .secondary {
                        Color.clear.splitGlass(
                            shape,
                            fallback: theme.lowerCard,
                            interactive: true
                        )
                    } else {
                        shape.fill(backgroundColor)
                            .overlay {
                                if variant == .secondary {
                                    shape.strokeBorder(theme.lowerSeparator, lineWidth: 0.7)
                                }
                            }
                    }
                }
                .overlay {
                    // Orange wash swept behind the rising line on primary press.
                    if variant == .primary {
                        GeometryReader { proxy in
                            let h = proxy.size.height
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                Rectangle()
                                    .fill(theme.scanLine.opacity(pressed ? 0.18 : 0))
                                    .frame(height: pressed ? max(0, h - 8) : 0)
                            }
                        }
                        .clipShape(shape)
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    if variant == .primary {
                        Capsule()
                            .fill(theme.scanLine)
                            .frame(height: 2.5)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 7)
                            .offset(y: reduceMotion ? 0 : sweepOffset)
                            .shadow(color: pressed && !reduceMotion ? theme.scanLine.opacity(0.55) : .clear, radius: 6)
                            .allowsHitTesting(false)
                    }
                }
                .shadow(
                    color: variant == .secondary ? Color.black.opacity(0.06) : .clear,
                    radius: 3,
                    x: 0,
                    y: 1
                )
                .opacity(isEnabled ? (pressed && reduceMotion ? 0.78 : 1) : 0.42)
                .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: pressed)
        }
    }
}

// MARK: - 2. Bottom Icon Button (58pt height, 18pt radius, 22pt icon, growing bottom orange line)

struct LineBottomIconButtonStyle: ButtonStyle {
    var width: CGFloat = 58
    var height: CGFloat = SplitLineMetrics.bottomActionHeight
    var isActive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, width: width, height: height, isActive: isActive)
    }

    private struct BodyView: View {
        @Environment(\.appTheme) private var theme
        @Environment(\.readerReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled

        let configuration: Configuration
        let width: CGFloat
        let height: CGFloat
        let isActive: Bool

        private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        var body: some View {
            let pressed = configuration.isPressed && isEnabled
            let showLine = pressed || isActive

            configuration.label
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(isActive ? theme.lowerAccent : theme.lowerText)
                .frame(width: width, height: height)
                .contentShape(shape)
                .overlay(alignment: .bottom) {
                    Capsule()
                        .fill(theme.scanLine)
                        .frame(width: max(18, width * 0.46), height: 2.5)
                        .scaleEffect(x: showLine ? 1 : 0.01, y: 1, anchor: .center)
                        .opacity(showLine ? 1 : 0)
                        .padding(.bottom, 5)
                        .allowsHitTesting(false)
                }
                .splitGlass(shape, fallback: theme.lowerCard, interactive: true)
                .shadow(color: Color.black.opacity(0.06), radius: 3, x: 0, y: 1)
                .opacity(isEnabled ? 1 : 0.42)
                .scaleEffect(pressed && !reduceMotion ? 0.95 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: showLine)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: pressed)
        }
    }
}

// MARK: - 3. Circle Icon Button (48pt diameter, 20pt icon, expanding orange ring on press)

struct LineCircleButtonStyle: ButtonStyle {
    var onDarkSurface: Bool = true
    var diameter: CGFloat = 48
    var iconSize: CGFloat = 20

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, onDarkSurface: onDarkSurface, diameter: diameter, iconSize: iconSize)
    }

    private struct BodyView: View {
        @Environment(\.appTheme) private var theme
        @Environment(\.readerReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled

        let configuration: Configuration
        let onDarkSurface: Bool
        let diameter: CGFloat
        let iconSize: CGFloat

        var body: some View {
            let pressed = configuration.isPressed && isEnabled

            configuration.label
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(onDarkSurface ? theme.upperText : theme.lowerText)
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
                .background {
                    if onDarkSurface {
                        Color.clear.splitUpperGlass(Circle(), interactive: true)
                    } else {
                        Color.clear.splitGlass(Circle(), fallback: theme.lowerCard, interactive: true)
                    }
                }
                .overlay {
                    Circle()
                        .strokeBorder(theme.scanLine, lineWidth: 2)
                        .scaleEffect(pressed ? 1.0 : (reduceMotion ? 1.0 : 0.28))
                        .opacity(pressed ? 0.92 : 0)
                        .allowsHitTesting(false)
                }
                .opacity(isEnabled ? 1 : 0.42)
                .scaleEffect(pressed && !reduceMotion ? 0.94 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: pressed)
        }
    }
}

// MARK: - 4. Pill Button & Pill Selector (46pt height, 17pt semibold, sliding orange underline)

struct LinePillButtonStyle: ButtonStyle {
    var onDarkSurface: Bool = true
    var isSelected: Bool = false
    var height: CGFloat = 46
    var horizontalPadding: CGFloat = 18
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            onDarkSurface: onDarkSurface,
            isSelected: isSelected,
            height: height,
            horizontalPadding: horizontalPadding,
            fullWidth: fullWidth
        )
    }

    private struct BodyView: View {
        @Environment(\.appTheme) private var theme
        @Environment(\.readerReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled

        let configuration: Configuration
        let onDarkSurface: Bool
        let isSelected: Bool
        let height: CGFloat
        let horizontalPadding: CGFloat
        let fullWidth: Bool

        var body: some View {
            let pressed = configuration.isPressed && isEnabled
            let showLine = isSelected || pressed

            configuration.label
                .scaledFont(size: 17, weight: .semibold, relativeTo: .body, maxSize: 22)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(onDarkSurface ? theme.upperText : (isSelected ? theme.lowerAccent : theme.lowerText))
                .padding(.horizontal, horizontalPadding)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
                .contentShape(Capsule())
                .background {
                    if onDarkSurface {
                        Color.clear.splitUpperGlass(Capsule(), interactive: true)
                    } else {
                        Color.clear.splitGlass(
                            Capsule(),
                            fallback: isSelected ? theme.lowerCard : theme.lowerCard.opacity(0.92),
                            interactive: true
                        )
                    }
                }
                .overlay(alignment: .bottom) {
                    Capsule()
                        .fill(theme.scanLine)
                        .frame(height: 2.5)
                        .padding(.horizontal, fullWidth ? 12 : 16)
                        .padding(.bottom, 5)
                        .scaleEffect(x: showLine ? 1 : 0.01, y: 1, anchor: .center)
                        .opacity(showLine ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .opacity(isEnabled ? 1 : 0.42)
                .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: showLine)
        }
    }
}

/// Horizontal group of selectable 46pt pills where the orange underline glides
/// smoothly between selections using matchedGeometryEffect.
struct LinePillPicker<Option: Hashable>: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @Namespace private var pillLineNamespace

    let options: [Option]
    @Binding var selection: Option
    var onDarkSurface: Bool = false
    var accessibilityID: String? = nil
    var title: (Option) -> String
    var identifier: ((Option) -> String)? = nil

    private func stepSelection(_ delta: Int) {
        guard let index = options.firstIndex(of: selection) else { return }
        let next = min(max(0, index + delta), options.count - 1)
        guard next != index else { return }
        if reduceMotion { selection = options[next] }
        else { withAnimation(.snappy(duration: 0.28)) { selection = options[next] } }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(options, id: \.self) { option in
                    let selected = option == selection
                    Button {
                        if reduceMotion {
                            selection = option
                        } else {
                            withAnimation(.snappy(duration: 0.28)) {
                                selection = option
                            }
                        }
                    } label: {
                        Text(title(option))
                            .scaledFont(size: 17, weight: .semibold, relativeTo: .body, maxSize: 22)
                            .foregroundStyle(onDarkSurface ? theme.upperText : (selected ? theme.lowerText : theme.lowerSecondary))
                            .padding(.horizontal, 18)
                            .frame(minHeight: 46)
                            .background {
                                if onDarkSurface {
                                    Color.clear.splitUpperGlass(Capsule(), interactive: true)
                                } else {
                                    Capsule()
                                        .fill(theme.lowerCard)
                                        .overlay {
                                            Capsule().strokeBorder(theme.lowerSeparator, lineWidth: 0.7)
                                        }
                                }
                            }
                            .overlay(alignment: .bottom) {
                                if selected {
                                    Capsule()
                                        .fill(theme.scanLine)
                                        .frame(height: 2.5)
                                        .padding(.horizontal, 16)
                                        .padding(.bottom, 5)
                                        .matchedGeometryEffect(id: "activePillLine", in: pillLineNamespace)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier(identifier?(option) ?? "")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(title(selection))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: stepSelection(1)
            case .decrement: stepSelection(-1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier(accessibilityID ?? "")
    }
}

// MARK: - 5. Input / Search Field Container (58pt height, 19pt radius, 20pt text, center-out orange line)

struct LineInputFieldModifier: ViewModifier {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion

    var isFocused: Bool
    var onDarkSurface: Bool = false
    var height: CGFloat = 58
    var cornerRadius: CGFloat = 19
    var multiline: Bool = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    func body(content: Content) -> some View {
        content
            .tint(theme.scanLine)
            .padding(.horizontal, 16)
            .frame(minHeight: height, maxHeight: multiline ? nil : height)
            .background {
                if onDarkSurface {
                    Color.clear.splitUpperGlass(shape, interactive: false)
                } else {
                    shape
                        .fill(theme.lowerCard)
                        .overlay {
                            shape.strokeBorder(theme.lowerSeparator, lineWidth: 0.8)
                        }
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(theme.scanLine)
                    .frame(height: 2.5)
                    .scaleEffect(x: isFocused ? 1 : 0.001, y: 1, anchor: .center)
                    .opacity(isFocused ? 1 : 0)
                    .shadow(color: isFocused && !reduceMotion ? theme.scanLine.opacity(0.6) : .clear, radius: 8, x: 0, y: 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isFocused)
                    .allowsHitTesting(false)
            }
            .clipShape(shape)
    }
}

extension View {
    func lineInputField(
        isFocused: Bool,
        onDarkSurface: Bool = false,
        height: CGFloat = 58,
        cornerRadius: CGFloat = 19,
        multiline: Bool = false
    ) -> some View {
        modifier(LineInputFieldModifier(isFocused: isFocused, onDarkSurface: onDarkSurface, height: height, cornerRadius: cornerRadius, multiline: multiline))
    }
}

// MARK: - 6. Feature Tile (78pt height, 24pt icon, 16pt text, expanding bottom orange line)

struct LineFeatureTileStyle: ButtonStyle {
    var isSelected: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, isSelected: isSelected)
    }

    private struct BodyView: View {
        @Environment(\.appTheme) private var theme
        @Environment(\.readerReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled

        let configuration: Configuration
        let isSelected: Bool

        private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        var body: some View {
            let pressed = configuration.isPressed && isEnabled
            let showLine = isSelected || pressed

            configuration.label
                .frame(maxWidth: .infinity, minHeight: 78)
                .padding(.vertical, 6)
                .padding(.horizontal, 6)
                .background(
                    shape.fill(isSelected ? theme.lowerCard : theme.lowerCard.opacity(0.95))
                )
                .overlay {
                    shape.strokeBorder(
                        isSelected ? theme.scanLine.opacity(0.45) : theme.lowerSeparator,
                        lineWidth: isSelected ? 1 : 0.7
                    )
                }
                .overlay(alignment: .bottom) {
                    Capsule()
                        .fill(theme.scanLine)
                        .frame(height: 2.5)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 5)
                        .scaleEffect(x: showLine ? 1 : 0.001, y: 1, anchor: .center)
                        .opacity(showLine ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: showLine)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: pressed)
        }
    }
}

// MARK: - 7. Segmented Control (48pt height, 17pt text, sliding orange underline)

struct LineSegmentedControl<Option: Hashable>: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var segmentNamespace

    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var accessibilityID: String? = nil

    private func stepSelection(_ delta: Int) {
        guard let index = options.firstIndex(of: selection) else { return }
        let next = min(max(0, index + delta), options.count - 1)
        guard next != index else { return }
        if reduceMotion { selection = options[next] }
        else { withAnimation(.snappy(duration: 0.28)) { selection = options[next] } }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    if reduceMotion {
                        selection = option
                    } else {
                        withAnimation(.snappy(duration: 0.28)) {
                            selection = option
                        }
                    }
                } label: {
                    Text(title(option))
                        .scaledFont(size: 17, weight: selected ? .semibold : .regular, relativeTo: .body, maxSize: 22)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(selected ? theme.lowerText : theme.lowerSecondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 6)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(theme.lowerCard)
                                    .shadow(color: Color.black.opacity(0.06), radius: 2, x: 0, y: 1)
                                    .matchedGeometryEffect(id: "segmentBg", in: segmentNamespace)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if selected {
                                Capsule()
                                    .fill(theme.scanLine)
                                    .frame(height: 2.5)
                                    .padding(.horizontal, 14)
                                    .padding(.bottom, 3)
                                    .matchedGeometryEffect(id: "segmentLine", in: segmentNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .frame(minHeight: 48)
        .background(theme.lowerSeparator.opacity(0.75), in: shape)
        .accessibilityElement(children: .contain)
        .accessibilityValue(title(selection))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: stepSelection(1)
            case .decrement: stepSelection(-1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier(accessibilityID ?? "")
    }
}

// MARK: - 8. List Row & Card Container (58pt min height, 18pt title, 15pt detail, 3pt left orange bar on press)

struct LineListRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration)
    }

    private struct BodyView: View {
        @Environment(\.appTheme) private var theme
        @Environment(\.readerReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled

        let configuration: Configuration

        var body: some View {
            let pressed = configuration.isPressed && isEnabled

            configuration.label
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                .contentShape(Rectangle())
                .background(pressed ? theme.lowerSeparator.opacity(0.5) : Color.clear)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(theme.scanLine)
                        .frame(width: 3)
                        .padding(.vertical, 8)
                        .scaleEffect(x: 1, y: pressed ? 1 : 0.15, anchor: .center)
                        .opacity(pressed ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .opacity(isEnabled ? 1 : 0.45)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: pressed)
        }
    }
}

/// Rounded card grouping rows on `theme.lowerCard` with 0.7pt separators.
struct LineCard<Content: View>: View {
    @Environment(\.appTheme) private var theme
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct LineDivider: View {
    @Environment(\.appTheme) private var theme
    var leadingInset: CGFloat = 18

    var body: some View {
        Rectangle()
            .fill(theme.lowerSeparator)
            .frame(height: 0.7)
            .padding(.leading, leadingInset)
    }
}

struct LineSectionHeader: View {
    @Environment(\.appTheme) private var theme
    let title: String

    var body: some View {
        Text(title)
            .scaledFont(size: 15, weight: .semibold, relativeTo: .footnote, maxSize: 20)
            .foregroundStyle(theme.lowerSecondary)
            .padding(.horizontal, 4)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

struct LineSectionFooter: View {
    @Environment(\.appTheme) private var theme
    let text: String

    var body: some View {
        Text(text)
            .scaledFont(size: 15, relativeTo: .footnote, maxSize: 20)
            .foregroundStyle(theme.lowerSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

/// Standard 58pt navigation/action row inside a `LineCard`.
struct LineRowLabel: View {
    @Environment(\.appTheme) private var theme

    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var systemImage: String? = nil
    var showChevron: Bool = false
    var showDropdownArrow: Bool = false
    var isDestructive: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(isDestructive ? Color.red : theme.lowerAccent)
                    .frame(width: 28, alignment: .center)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .scaledFont(size: 18, weight: .regular, relativeTo: .body, maxSize: 24)
                    .foregroundStyle(isDestructive ? Color.red : theme.lowerText)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .scaledFont(size: 15, relativeTo: .footnote, maxSize: 20)
                        .foregroundStyle(theme.lowerSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if let value, !value.isEmpty {
                HStack(spacing: 4) {
                    Text(value)
                        .scaledFont(size: 16, relativeTo: .callout, maxSize: 21)
                        .foregroundStyle(theme.lowerSecondary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                    if showDropdownArrow {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.lowerSecondary)
                            .accessibilityHidden(true)
                    }
                }
            } else if showDropdownArrow {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.lowerSecondary)
                    .accessibilityHidden(true)
            }

            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.lowerSecondary.opacity(0.6))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 9. Themed Toggle Row (System Toggle tinted with AppTheme accent)

struct LineToggleRow: View {
    @Environment(\.appTheme) private var theme

    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var identifier: String? = nil

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .scaledFont(size: 18, relativeTo: .body, maxSize: 24)
                    .foregroundStyle(theme.lowerText)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .scaledFont(size: 15, relativeTo: .footnote, maxSize: 20)
                        .foregroundStyle(theme.lowerSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(theme.lowerAccent)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(minHeight: 58, alignment: .leading)
        .accessibilityIdentifier(identifier ?? "")
    }
}

// MARK: - 10. Human-Readable Error Presentation & LineErrorView (22pt bold + 16pt detail + 52pt buttons + 4pt orange bar)

struct HumanErrorInfo: Equatable {
    var title: String
    var explanation: String
    var technicalDetail: String?
    var primaryActionTitle: String?
    var suggestsSettings: Bool
    var suggestsRetry: Bool

    /// Converts raw error strings or `TranslationError` descriptions into plain-language
    /// title + cause, hiding raw provider quotes inside "详细".
    static func from(message: String, providerName: String? = nil, disabledLanguage: TargetLanguage? = nil) -> HumanErrorInfo {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let provider = providerName ?? "AI 服务"

        // Prefer the language carried by TranslationError. Callers with only a
        // localized description may mention a script before the language name.
        if let language = disabledLanguage ?? TargetLanguage.allCases.first(where: {
            TranslationError.languageNotEnabled($0).localizedDescription == trimmed
        }) {
            return HumanErrorInfo(title: "还没开启\(language.title)", explanation: trimmed,
                                  technicalDetail: nil, primaryActionTitle: nil,
                                  suggestsSettings: false, suggestsRetry: false)
        }

        // Separate provider raw detail if wrapped in parentheses or "服务商返回："
        var rawDetail: String? = nil
        if let range = trimmed.range(of: "服务商返回：") {
            rawDetail = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let range = trimmed.range(of: "（HTTP") ?? trimmed.range(of: "(HTTP") {
            rawDetail = String(trimmed[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let mentionsKey = lower.contains("密钥") || lower.contains("api key") || lower.contains("apikey") || lower.contains("token")
        if (mentionsKey && (lower.contains("不对") || lower.contains("无效") || lower.contains("过期") || lower.contains("权限")))
            || lower.contains("401") || lower.contains("403") {
            let gap = provider.last?.isASCII == true ? " " : ""
            return HumanErrorInfo(
                title: "密钥不对，没有译成",
                explanation: "\(provider)\(gap)说这个密钥无效或已过期。",
                technicalDetail: rawDetail ?? (trimmed != "\(provider)\(gap)说这个密钥无效或已过期。" ? trimmed : nil),
                primaryActionTitle: "去看密钥",
                suggestsSettings: true,
                suggestsRetry: true
            )
        }
        if lower.contains("未填写") || lower.contains("没有填写") || lower.contains("请先填写") || lower.contains("缺少") && lower.contains("密钥") || lower.contains("未配置") && lower.contains("api") {
            return HumanErrorInfo(
                title: "还没有填好密钥",
                explanation: "填上 AI 服务的密钥后就能用 AI 翻译了。",
                technicalDetail: rawDetail,
                primaryActionTitle: "去填密钥",
                suggestsSettings: true,
                suggestsRetry: false
            )
        }
        if lower.contains("余额") || lower.contains("402") || lower.contains("quota") || lower.contains("insufficient") {
            return HumanErrorInfo(
                title: "余额不够，没有译成",
                explanation: "\(provider)提示当前账户余额不足或额度已用完。",
                technicalDetail: rawDetail ?? trimmed,
                primaryActionTitle: "去看服务商",
                suggestsSettings: true,
                suggestsRetry: false
            )
        }
        if lower.contains("429") || lower.contains("太忙") || lower.contains("频繁") || lower.contains("rate limit") {
            return HumanErrorInfo(
                title: "服务这会儿太忙",
                explanation: "\(provider)请求太频繁，稍等几秒再试就好。",
                technicalDetail: rawDetail ?? trimmed,
                primaryActionTitle: nil,
                suggestsSettings: false,
                suggestsRetry: true
            )
        }
        if lower.contains("超时") || lower.contains("太慢") || lower.contains("timeout") || lower.contains("408") {
            return HumanErrorInfo(
                title: "等得太久，没有收到回复",
                explanation: "网络偏慢或\(provider)响应超时，可以再试一次。",
                technicalDetail: rawDetail ?? trimmed,
                primaryActionTitle: nil,
                suggestsSettings: false,
                suggestsRetry: true
            )
        }
        if lower.contains("网络") || lower.contains("连不上") || lower.contains("离线") || lower.contains("offline") {
            return HumanErrorInfo(
                title: "连不上网络",
                explanation: "检查一下手机网络，或先换到离线快速翻译。",
                technicalDetail: rawDetail ?? trimmed,
                primaryActionTitle: nil,
                suggestsSettings: false,
                suggestsRetry: true
            )
        }
        if lower.contains("语言包") {
            return HumanErrorInfo(
                title: "还缺离线语言包",
                explanation: trimmed,
                technicalDetail: nil,
                primaryActionTitle: "去下载语言包",
                suggestsSettings: true,
                suggestsRetry: false
            )
        }
        // #9: Explicit unsupported or disabled language headlines ("暂不支持泰语", "还没开启韩语")
        if let disabledLang = extractLanguage(from: trimmed, pattern: #"识别到([^，,。、\s]+?)，.*?(?:还没有开启|未开启)"#)
            ?? extractLanguage(from: trimmed, pattern: #"([^，,。、\s（(]+?)还没有开启"#) {
            return HumanErrorInfo(
                title: "还没开启\(disabledLang)",
                explanation: trimmed,
                technicalDetail: nil,
                primaryActionTitle: nil,
                suggestsSettings: false,
                suggestsRetry: false
            )
        }
        if let unsupportedLang = extractLanguage(from: trimmed, pattern: #"识别到([^，,。、\s]+?)，\s*暂不支持"#) {
            return HumanErrorInfo(
                title: "暂不支持\(unsupportedLang)",
                explanation: trimmed,
                technicalDetail: nil,
                primaryActionTitle: nil,
                suggestsSettings: false,
                suggestsRetry: false
            )
        }
        if lower.contains("暂不支持此语言组合") || lower.contains("暂不支持本机翻译") {
            return HumanErrorInfo(
                title: "暂不支持此语言组合",
                explanation: trimmed,
                technicalDetail: nil,
                primaryActionTitle: nil,
                suggestsSettings: false,
                suggestsRetry: false
            )
        }
        if lower.contains("404") || lower.contains("找不到") && lower.contains("模型") {
            return HumanErrorInfo(
                title: "找不到这个模型",
                explanation: "\(provider)里没有这个模型名称，去设置换一个试试。",
                technicalDetail: rawDetail ?? trimmed,
                primaryActionTitle: "去看模型",
                suggestsSettings: true,
                suggestsRetry: false
            )
        }

        // Split multi-line message into title + explanation cleanly.
        let lines = trimmed.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count >= 2 {
            return HumanErrorInfo(
                title: lines[0],
                explanation: lines.dropFirst().joined(separator: " "),
                technicalDetail: rawDetail,
                primaryActionTitle: nil,
                suggestsSettings: false,
                suggestsRetry: false
            )
        }
        return HumanErrorInfo(
            title: "没有顺利完成",
            explanation: trimmed,
            technicalDetail: rawDetail,
            primaryActionTitle: nil,
            suggestsSettings: false,
            suggestsRetry: false
        )
    }

    private static func extractLanguage(from text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let name = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

struct LineErrorAction: Identifiable {
    let id = UUID()
    let title: String
    var isPrimary: Bool = false
    var identifier: String? = nil
    let action: () -> Void
}

/// Prominent editorial error / notice callout matching mockup #8:
/// - 4pt orange vertical bar draws top-to-bottom in 0.3s
/// - Content fades in rising 12pt
/// - 22pt bold title, 16pt explanation, optional collapsible "详细", and 52pt action buttons
struct LineErrorView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion

    let title: String
    let explanation: String
    var technicalDetail: String? = nil
    var actions: [LineErrorAction] = []
    var accessibilityID: String? = "errorBanner"

    @State private var appeared = false
    @State private var showDetail = false

    init(
        title: String,
        explanation: String,
        technicalDetail: String? = nil,
        actions: [LineErrorAction] = [],
        accessibilityID: String? = "errorBanner"
    ) {
        self.title = title
        self.explanation = explanation
        self.technicalDetail = technicalDetail
        self.actions = actions
        self.accessibilityID = accessibilityID
    }

    init(
        message: String,
        providerName: String? = nil,
        actions: [LineErrorAction] = [],
        accessibilityID: String? = "errorBanner"
    ) {
        let info = HumanErrorInfo.from(message: message, providerName: providerName)
        self.title = info.title
        self.explanation = info.explanation
        self.technicalDetail = info.technicalDetail
        self.actions = actions
        self.accessibilityID = accessibilityID
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(theme.scanLine)
                .frame(width: 4)
                .scaleEffect(x: 1, y: appeared || reduceMotion ? 1 : 0.01, anchor: .top)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: appeared)

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .scaledFont(size: 22, weight: .bold, relativeTo: .title3, maxSize: 28)
                        .foregroundStyle(theme.lowerText)
                        .fixedSize(horizontal: false, vertical: true)

                    if !explanation.isEmpty {
                        Text(explanation)
                            .scaledFont(size: 16, relativeTo: .body, maxSize: 21)
                            .foregroundStyle(theme.lowerSecondary)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(technicalDetail.map { "\(title)。\(explanation)（\($0)）" } ?? "\(title)。\(explanation)")
                .accessibilityIdentifier(accessibilityID ?? "")

                if let technicalDetail, !technicalDetail.isEmpty {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                            showDetail.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(showDetail ? "收起详细" : "详细")
                            Image(systemName: showDetail ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .scaledFont(size: 14, weight: .medium, relativeTo: .footnote, maxSize: 18)
                        .foregroundStyle(theme.lowerSecondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)

                    if showDetail {
                        Text(technicalDetail)
                            .scaledFont(size: 13, design: .monospaced, relativeTo: .caption, maxSize: 17)
                            .foregroundStyle(theme.lowerSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }
                }

                if !actions.isEmpty {
                    HStack(spacing: 12) {
                        ForEach(actions) { item in
                            Button(item.title, action: item.action)
                                .buttonStyle(
                                    LinePrimaryButtonStyle(
                                        height: 52,
                                        cornerRadius: 18,
                                        fontSize: 18,
                                        variant: item.isPrimary ? .primary : .secondary,
                                        minWidth: item.isPrimary ? 128 : 88,
                                        fullWidth: false
                                    )
                                )
                                .accessibilityIdentifier(item.identifier ?? "")
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(appeared || reduceMotion ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 12)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: appeared)
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            guard !appeared else { return }
            appeared = true
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 11. Light Toast (54pt dark capsule, 18pt text, bottom orange line sweep, 1.6s + light haptic)

struct LineToastPayload: Identifiable {
    let id: UUID
    let message: String
    let systemImage: String?
    let duration: TimeInterval
    let deadline: ContinuousClock.Instant
    let buttonTitle: String?
    let action: (() -> Void)?

    var remainingFraction: CGFloat {
        let parts = ContinuousClock.now.duration(to: deadline).components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        return max(0, min(1, seconds / max(0.001, duration)))
    }
}

@MainActor
final class LineToastCenter: ObservableObject {
    static let shared = LineToastCenter()

    @Published private(set) var current: LineToastPayload?
    private var dismissTask: Task<Void, Never>?

    @discardableResult
    func show(_ message: String, systemImage: String? = "checkmark", duration: TimeInterval = 1.6,
              id: UUID = UUID(), buttonTitle: String? = nil, action: (() -> Void)? = nil) -> UUID {
        // A copy/stop acknowledgement must never displace an active undo.
        guard current?.action == nil || action != nil else { return id }
        dismissTask?.cancel()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let deadline = ContinuousClock.now.advanced(by: .seconds(duration))
        current = LineToastPayload(id: id, message: message, systemImage: systemImage, duration: duration,
                                   deadline: deadline, buttonTitle: buttonTitle, action: action)
        dismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.dismiss(id: id)
        }
        return id
    }

    func dismiss(id: UUID) {
        guard current?.id == id else { return }
        dismissTask?.cancel()
        dismissTask = nil
        current = nil
    }

    func clearHistory(in store: SettingsStore) {
        let voiceOver = UIAccessibility.isVoiceOverRunning
        guard let pending = store.beginHistoryClear(voiceOver: voiceOver, ended: { [weak self] id, failed in
            self?.dismiss(id: id)
            if failed { self?.show("清空失败，记录已保留", systemImage: "exclamationmark.triangle") }
        }) else { return }
        let id = pending.id
        let message = "已清空 \(pending.rows.count) 条"
        show(message, systemImage: nil, duration: pending.duration, id: id, buttonTitle: "撤销") { [weak store] in
            store?.undoHistoryClear(id)
        }
        if voiceOver { UIAccessibility.post(notification: .announcement, argument: message + "，可撤销") }
    }
}

struct LineToastPill: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion

    let payload: LineToastPayload
    @State private var sweepProgress: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage = payload.systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .bold))
            }
            Text(payload.message)
                .scaledFont(size: 18, weight: .semibold, relativeTo: .body, maxSize: 22)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let title = payload.buttonTitle, let action = payload.action {
                Button(title, action: action)
                    .buttonStyle(.plain)
                    .scaledFont(size: 18, weight: .bold, relativeTo: .body, maxSize: 22)
                    .foregroundStyle(theme.upperText)
                    .frame(minWidth: 54, minHeight: 44)
                    .background(theme.upperControlFill, in: Capsule())
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("undoClearHistory")
            }
        }
        .foregroundStyle(theme.upperText)
        .padding(.horizontal, 24)
        .frame(minHeight: 54)
        .background(theme.upperBackground, in: Capsule())
        .overlay(alignment: .bottom) {
            GeometryReader { proxy in
                let trackWidth = max(40, proxy.size.width - 56)
                Group {
                    if payload.action != nil && !reduceMotion {
                        // Read the deadline again when a sheet takes over the toast.
                        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                            Capsule().fill(theme.scanLine)
                                .frame(width: trackWidth * payload.remainingFraction, height: 2.5)
                        }
                    } else {
                        Capsule().fill(theme.scanLine)
                            .frame(width: reduceMotion ? trackWidth : max(8, trackWidth * sweepProgress), height: 2.5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
            }
            .frame(height: 2.5)
            .padding(.bottom, 6)
        }
        .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 6)
        .onAppear {
            guard !reduceMotion, payload.action == nil else { return }
            sweepProgress = 0
            withAnimation(.linear(duration: 1.45)) { sweepProgress = 1 }
        }
        .accessibilityElement(children: payload.action == nil ? .combine : .contain)
        .accessibilityLabel(Text(payload.message), isEnabled: payload.action == nil)
        .accessibilityIdentifier("lineToastPill")
    }
}

struct LineToastHostModifier: ViewModifier {
    @ObservedObject private var center = LineToastCenter.shared
    @Environment(\.readerReduceMotion) private var reduceMotion
    var bottomOffset: CGFloat

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let payload = center.current {
                LineToastPill(payload: payload)
                    .id(payload.id)
                    .padding(.bottom, bottomOffset)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: 12)).combined(with: .scale(scale: 0.94))
                    )
                    .allowsHitTesting(payload.action != nil)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: center.current?.id)
    }
}

extension View {
    /// Displays `LineToastCenter.shared` toasts hovering `bottomOffset` above the bottom edge.
    func lineToastHost(bottomOffset: CGFloat = 158) -> some View {
        modifier(LineToastHostModifier(bottomOffset: bottomOffset))
    }
}

// MARK: - 12. Bottom Confirmation Panel (26pt title, 17pt message, 58pt buttons, center-out top orange line)

struct LineConfirmSheetModifier: ViewModifier {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion

    @Binding var isPresented: Bool
    let title: String
    let message: String
    let cancelTitle: String
    let confirmTitle: String
    let isDestructive: Bool
    let confirmIdentifier: String?
    let secondaryActionTitle: String?
    let secondaryActionIdentifier: String?
    let onSecondaryAction: (() -> Void)?
    let onConfirm: () -> Void

    @State private var lineExpanded = false
    @State private var measuredHeight: CGFloat = 212

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            VStack(alignment: .leading, spacing: 0) {
                Capsule()
                    .fill(theme.scanLine)
                    .frame(height: 2.5)
                    .padding(.horizontal, 40)
                    .padding(.top, 14)
                    .scaleEffect(x: lineExpanded || reduceMotion ? 1 : 0.01, y: 1, anchor: .center)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: lineExpanded)

                Text(title)
                    .scaledFont(size: 26, weight: .bold, relativeTo: .title2, maxSize: 32)
                    .foregroundStyle(theme.lowerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 22)

                if !message.isEmpty {
                    Text(message)
                        .scaledFont(size: 17, relativeTo: .body, maxSize: 22)
                        .foregroundStyle(theme.lowerSecondary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                }

                VStack(spacing: 12) {
                    // #15: Optional primary action button (e.g. "保存" on PromptSettingsView exit)
                    if let secondaryActionTitle, let onSecondaryAction {
                        Button(secondaryActionTitle) {
                            // #6: Execute action BEFORE dismissing sheet so state bindings never clear early
                            onSecondaryAction()
                            isPresented = false
                        }
                        .buttonStyle(
                            LinePrimaryButtonStyle(
                                height: 58,
                                cornerRadius: 20,
                                fontSize: 19,
                                variant: .primary,
                                fullWidth: true,
                                useGlass: true
                            )
                        )
                        .accessibilityIdentifier(secondaryActionIdentifier ?? "confirmSheetSecondary")
                    }

                    HStack(spacing: 14) {
                        Button(cancelTitle) {
                            isPresented = false
                        }
                        .buttonStyle(
                            LinePrimaryButtonStyle(
                                height: 58,
                                cornerRadius: 20,
                                fontSize: 19,
                                variant: .subtle,
                                fullWidth: true,
                                useGlass: false
                            )
                        )
                        .accessibilityIdentifier("lineConfirmCancel")

                        Button(confirmTitle) {
                            // #6: Run confirmation callback BEFORE closing sheet so Binding(get:set:) never wipes state first
                            onConfirm()
                            isPresented = false
                        }
                        .buttonStyle(
                            LinePrimaryButtonStyle(
                                height: 58,
                                cornerRadius: 20,
                                fontSize: 19,
                                variant: isDestructive ? .destructive : .primary,
                                fullWidth: true,
                                useGlass: !isDestructive
                            )
                        )
                        .accessibilityIdentifier(confirmIdentifier ?? "confirmSheetConfirm")
                    }
                }
                .padding(.top, 24)
                .padding(.bottom, 16)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { proxy in
                ceil(proxy.size.height)
            } action: { newHeight in
                if newHeight > 80 { measuredHeight = newHeight }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(theme.lowerCard.ignoresSafeArea())
            .presentationBackground(theme.lowerCard)
            .presentationDetents([.height(max(160, measuredHeight))])
            .presentationCornerRadius(30)
            .presentationDragIndicator(.hidden)
            .interactiveDismissDisabled(false)
            .onAppear {
                lineExpanded = false
                DispatchQueue.main.async {
                    lineExpanded = true
                }
            }
            .onDisappear {
                lineExpanded = false
            }
        }
    }
}

extension View {
    func lineConfirmSheet(
        isPresented: Binding<Bool>,
        title: String,
        message: String,
        cancelTitle: String = "先不清",
        confirmTitle: String,
        isDestructive: Bool = true,
        confirmIdentifier: String? = nil,
        secondaryActionTitle: String? = nil,
        secondaryActionIdentifier: String? = nil,
        onSecondaryAction: (() -> Void)? = nil,
        onConfirm: @escaping () -> Void
    ) -> some View {
        modifier(
            LineConfirmSheetModifier(
                isPresented: isPresented,
                title: title,
                message: message,
                cancelTitle: cancelTitle,
                confirmTitle: confirmTitle,
                isDestructive: isDestructive,
                confirmIdentifier: confirmIdentifier,
                secondaryActionTitle: secondaryActionTitle,
                secondaryActionIdentifier: secondaryActionIdentifier,
                onSecondaryAction: onSecondaryAction,
                onConfirm: onConfirm
            )
        )
    }
}

// MARK: - 13. Translation Primary Split Button (58pt, >=118pt wide, 19pt semibold, rising orange line sweep)

private struct PressReportingButtonStyle: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                isPressed = pressed
            }
    }
}

struct SplitPrimaryControl: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion

    let shape: RoundedRectangle
    let isTranslatingNow: Bool
    let primaryActionTitle: String
    let stageStart: Date
    let stepLabel: String
    let showModePopover: Bool
    let onPrimaryTap: () -> Void
    let onSwitchModeTap: () -> Void

    @State private var primaryPressed = false
    @State private var switchPressed = false

    var body: some View {
        let pressed = primaryPressed || switchPressed
        let height = SplitLineMetrics.bottomActionHeight

        HStack(spacing: 0) {
            Button(action: onPrimaryTap) {
                Group {
                    if isTranslatingNow {
                        TimelineView(.periodic(from: stageStart, by: 1)) { context in
                            let seconds = max(0, Int(context.date.timeIntervalSince(stageStart)))
                            VStack(spacing: 1) {
                                Text("停止")
                                    .scaledFont(size: 16, weight: .semibold, relativeTo: .body, maxSize: 20)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                                Text("\(stepLabel) \(seconds)s")
                                    .scaledFont(size: 11, weight: .medium, relativeTo: .caption2, maxSize: 15)
                                    .foregroundStyle(theme.upperSecondary)
                                    .monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            }
                        }
                    } else {
                        Text(primaryActionTitle)
                            .scaledFont(size: 19, weight: .semibold, relativeTo: .body, maxSize: 24)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .foregroundStyle(theme.upperText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .padding(.bottom, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressReportingButtonStyle(isPressed: $primaryPressed))
            .accessibilityIdentifier(isTranslatingNow ? "cancelTranslation" : "translateButton")
            .accessibilityLabel(isTranslatingNow ? "停止翻译" : primaryActionTitle)

            Rectangle()
                .fill(theme.upperText.opacity(0.22))
                .frame(width: 1, height: 26)

            Button(action: onSwitchModeTap) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.upperText)
                    .rotationEffect(.degrees(showModePopover ? 180 : 0))
                    .frame(width: 36, height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressReportingButtonStyle(isPressed: $switchPressed))
            .accessibilityLabel("换一种方式")
            .accessibilityIdentifier("switchModuleButton")
        }
        .frame(minWidth: 118, maxWidth: .infinity)
        .frame(height: height)
        .overlay {
            GeometryReader { proxy in
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(theme.scanLine.opacity(primaryPressed ? 0.18 : 0))
                        .frame(height: primaryPressed ? max(0, proxy.size.height - 8) : 0)
                }
            }
            .clipShape(shape)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            Capsule()
                .fill(theme.scanLine)
                .frame(height: 2.5)
                .padding(.horizontal, 16)
                .padding(.bottom, 7)
                .offset(y: (primaryPressed && !reduceMotion) ? -(height - 16) : 0)
                .shadow(color: primaryPressed && !reduceMotion ? theme.scanLine.opacity(0.55) : .clear, radius: 6)
                .allowsHitTesting(false)
        }
        .splitGlass(shape, fallback: theme.upperBackground, tint: theme.upperBackground, interactive: true, stroke: .clear)
        .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: primaryPressed)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: switchPressed)
    }
}


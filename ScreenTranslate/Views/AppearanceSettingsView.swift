import SwiftUI

/// 2.3 #5: 外观与颜色 — SplitCollapsiblePage + 6 mini split-screen theme cards
/// (dark top, orange line, light lower, orange border on selected card).
struct AppearanceSettingsView: View {
    @ObservedObject var store: SettingsStore
    @Environment(\.appTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.readerReduceMotion) private var reduceMotion
    @State private var error: String?
    @State private var colorTask: Task<Void, Never>?
    @State private var draftColor: ThemeRGB?

    private var columns: [GridItem] {
        let count = typeSize.isAccessibilitySize ? 2 : 3
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    var body: some View {
        SplitCollapsiblePage(
            title: "外观与颜色",
            subtitle: "\(store.settings.appearance.title) · \(store.settings.accentTheme.title)",
            preset: .standard,
            backIdentifier: "appearanceSettingsBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }

                // Appearance mode (System / Light / Dark)
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "显示方式")
                    LineCard {
                        LineSegmentedControl(
                            options: AppAppearance.allCases,
                            selection: Binding(get: { store.settings.appearance }, set: { appearance in
                                update { $0.appearance = appearance }
                            }),
                            title: { $0.title },
                            accessibilityID: "appearancePicker"
                        )
                        .padding(14)
                    }
                }

                // 6 theme cards (dark top / orange line / light bottom, orange outer ring when selected)
                VStack(alignment: .leading, spacing: 10) {
                    LineSectionHeader(title: "主题色")

                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(AccentTheme.allCases) { palette in
                            themeCard(palette)
                        }
                    }

                    if store.settings.accentTheme == .custom {
                        LineCard {
                            ColorPicker(
                                "选择自定义颜色",
                                selection: Binding(
                                    get: { Color(uiColor: UIColor(rgb: draftColor ?? store.settings.customAccent)) },
                                    set: { color in
                                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                                        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
                                        draftColor = .init(red: Double(r), green: Double(g), blue: Double(b))
                                        colorTask?.cancel()
                                        colorTask = Task {
                                            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                                            flushColor()
                                        }
                                    }
                                ),
                                supportsOpacity: false
                            )
                            .scaledFont(size: 18, relativeTo: .body, maxSize: 22)
                            .foregroundStyle(theme.lowerText)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 58)
                            .accessibilityIdentifier("customColorPicker")
                        }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }

                    LineSectionFooter(text: "颜色用于上半深色区、按钮和选中状态，即选即保存。过浅或过深的颜色会自动调深以保证字迹清晰。")
                }

                // Live button & text preview
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "阅读预览")
                    LineCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("让内容成为主角。")
                                .scaledFont(size: 20, weight: .semibold, relativeTo: .title3, maxSize: 26)
                                .foregroundStyle(theme.lowerText)
                            Text("清晰阅读，轻松翻译。")
                                .scaledFont(size: 16, relativeTo: .body, maxSize: 21)
                                .foregroundStyle(theme.lowerSecondary)
                            Button("翻译") {}
                                .buttonStyle(LinePrimaryButtonStyle(height: 52, cornerRadius: 18, fontSize: 18, variant: .primary))
                                .disabled(false)
                                .allowsHitTesting(false)
                                .accessibilityLabel("翻译按钮颜色预览")
                        }
                        .padding(18)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
            .animation(reduceMotion ? nil : Motion.standard, value: store.settings.accentTheme == .custom)
        }
        .onDisappear { colorTask?.cancel(); flushColor() }
    }

    private func themeCard(_ palette: AccentTheme) -> some View {
        let selected = store.settings.accentTheme == palette
        let rawRGB = palette == .custom ? (draftColor ?? store.settings.customAccent) : palette.color
        let upperColor = Color(uiColor: UIColor(rgb: rawRGB.upperSurface))
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return Button {
            update { $0.accentTheme = palette }
        } label: {
            VStack(spacing: 0) {
                // Dark upper half miniature
                ZStack(alignment: .topTrailing) {
                    VStack(alignment: .leading, spacing: 5) {
                        Capsule()
                            .fill(theme.upperText.opacity(0.85))
                            .frame(width: 40, height: 4.5)
                        Capsule()
                            .fill(theme.upperText.opacity(0.42))
                            .frame(width: 26, height: 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 10)

                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(theme.scanLine)
                            .padding(8)
                    } else if palette == .custom {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.upperSecondary)
                            .padding(9)
                    }
                }
                .frame(height: 44)
                .frame(maxWidth: .infinity)
                .background(upperColor)

                // Signature orange line
                Rectangle()
                    .fill(theme.scanLine)
                    .frame(height: 2)

                // Lower half with palette title
                Text(palette.title)
                    .scaledFont(size: 15, weight: selected ? .bold : .medium, relativeTo: .callout, maxSize: 20)
                    .foregroundStyle(theme.lowerText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(theme.lowerCard)
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    selected ? theme.scanLine : theme.lowerSeparator,
                    lineWidth: selected ? 2.5 : 0.8
                )
            }
            .shadow(color: selected ? theme.scanLine.opacity(0.24) : Color.black.opacity(0.05), radius: selected ? 6 : 2, y: 2)
            .scaleEffect(selected && !reduceMotion ? 1.02 : 1.0)
            .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(palette.title)
        .accessibilityValue(selected ? "已选" : "未选")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("accent-\(palette.rawValue)")
    }

    private func flushColor() {
        guard let draftColor else { return }
        update { $0.customAccent = draftColor }
        self.draftColor = nil
    }

    private func update(_ change: (inout AppSettings) -> Void) {
        var settings = store.settings
        change(&settings)
        do { try store.save(settings, keys: [:]); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

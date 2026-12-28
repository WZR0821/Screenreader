import SwiftUI

/// 设置 → 翻译偏好 → 语言优先级: SplitCollapsiblePage + reorder controls + effect preview.
struct LanguagePriorityView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @ObservedObject var store: SettingsStore
    @State private var error: String?

    private var order: [TargetLanguage] {
        AppSettings.normalizedPriority(store.settings.languagePriority, enabled: store.settings.enabledLanguages)
    }

    var body: some View {
        SplitCollapsiblePage(
            title: "语言优先级",
            subtitle: store.settings.smartTarget ? order.map(\.title).joined(separator: " › ") : "自动改译已关闭",
            preset: .standard,
            backIdentifier: "languagePriorityBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }

                VStack(alignment: .leading, spacing: 8) {
                    LineCard {
                        LineToggleRow(
                            title: "自动改译",
                            subtitle: "原文已经是目标语言时，改译成优先顺序里的下一种",
                            isOn: Binding(get: { store.settings.smartTarget }, set: { value in change { $0.smartTarget = value } }),
                            identifier: "smartTargetToggle"
                        )
                    }
                    LineSectionFooter(text: "原文语言选“自动识别”时生效。")
                }

                if store.settings.smartTarget {
                    VStack(alignment: .leading, spacing: 8) {
                        LineSectionHeader(title: "优先顺序")
                        LineCard {
                            ForEach(Array(order.enumerated()), id: \.element) { index, language in
                                HStack(spacing: 12) {
                                    HStack(spacing: 12) {
                                        Text("\(index + 1)")
                                            .scaledFont(size: 16, weight: .bold, relativeTo: .callout, maxSize: 20)
                                            .monospacedDigit()
                                            .foregroundStyle(index == 0 ? theme.upperText : theme.lowerSecondary)
                                            .frame(width: 28, height: 28)
                                            .background(index == 0 ? theme.upperBackground : theme.lowerBackground, in: Circle())

                                        Text(language.title)
                                            .scaledFont(size: 18, relativeTo: .body, maxSize: 24)
                                            .foregroundStyle(theme.lowerText)
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel("第 \(index + 1) 位：\(language.title)")
                                    .accessibilityIdentifier("languagePriorityRow-\(index + 1)")
                                    .accessibilityValue(language.title)

                                    Spacer()

                                    HStack(spacing: 4) {
                                        Button {
                                            moveItem(from: index, offset: -1)
                                        } label: {
                                            Image(systemName: "chevron.up")
                                                .font(.system(size: 18, weight: .semibold))
                                                .frame(width: 46, height: 46)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(index > 0 ? theme.lowerAccent : theme.lowerSecondary.opacity(0.3))
                                        .disabled(index == 0)
                                        .accessibilityLabel("上移\(language.title)")

                                        Button {
                                            moveItem(from: index, offset: 1)
                                        } label: {
                                            Image(systemName: "chevron.down")
                                                .font(.system(size: 18, weight: .semibold))
                                                .frame(width: 46, height: 46)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(index < order.count - 1 ? theme.lowerAccent : theme.lowerSecondary.opacity(0.3))
                                        .disabled(index >= order.count - 1)
                                        .accessibilityLabel("下移\(language.title)")
                                    }
                                }
                                .padding(.horizontal, 18)
                                .frame(minHeight: 58)

                                if index < order.count - 1 {
                                    LineDivider()
                                }
                            }
                        }
                        LineSectionFooter(text: "全是汉字、分不出是中文还是日语的输入，按排在前面的那种处理。")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        LineSectionHeader(title: "当前效果")
                        LineCard {
                            ForEach(Array(order.enumerated()), id: \.element) { idx, language in
                                LineRowLabel(
                                    title: "原文和目标都是\(language.title)",
                                    value: "译为\(store.settings.fallbackTarget(for: language).title)"
                                )
                                .accessibilityIdentifier("languagePriorityEffect-\(language.languageCode)")

                                if idx < order.count - 1 {
                                    LineDivider()
                                }
                            }
                        }
                        LineSectionFooter(text: "截图、照片、识图和操作按钮按画面的主要内容判断；主要内容是\(order[0].title)时，要整张都是\(order[0].title)才改译，以免漏译夹在里面的外语。")
                            .accessibilityIdentifier("languagePriorityScreenNote")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
            .animation(reduceMotion ? nil : Motion.standard, value: store.settings.smartTarget)
        }
    }

    private func moveItem(from index: Int, offset: Int) {
        let target = index + offset
        guard order.indices.contains(index), order.indices.contains(target) else { return }
        var moved = order
        moved.swapAt(index, target)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
            change { $0.languagePriority = moved }
        }
    }

    private func change(_ edit: (inout AppSettings) -> Void) {
        do { try store.change(edit); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

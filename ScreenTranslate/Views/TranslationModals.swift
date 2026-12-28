import SwiftUI

// MARK: - Mode Switcher Popover (03翻译页-换方式.png)

/// Floating popover rising from the split-button chevron (scale 0.86 → 1 in 0.19s).
struct TranslationModePopover: View {
    @Environment(\.appTheme) private var theme
    let selected: AppModule
    let aiModelName: String
    let hasAIKey: Bool
    let onSelect: (AppModule) -> Void

    private var options: [(module: AppModule, title: String, subtitle: String)] {
        [
            (.quick, "快速", "系统翻译，不用大模型"),
            (.ai, "AI", hasAIKey ? "\(aiModelName)，译得更顺" : "\(aiModelName)（未填密钥）"),
            (.image, "识图", "译文盖在原图上")
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.element.module) { index, item in
                let active = item.module == selected
                Button {
                    onSelect(item.module)
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(active ? theme.lowerAccent : theme.lowerText)
                            Text(item.subtitle)
                                .font(.footnote)
                                .foregroundStyle(theme.lowerSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if active {
                            Circle()
                                .fill(theme.scanLine)
                                .frame(width: 9, height: 9)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 18)
                    .frame(minHeight: 58)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("moduleOption-\(item.module.rawValue)")
                .accessibilityAddTraits(active ? .isSelected : [])

                if index < options.count - 1 {
                    Rectangle()
                        .fill(theme.lowerSeparator)
                        .frame(height: 0.7)
                }
            }
        }
        .frame(width: 238)
        .splitGlass(
            RoundedRectangle(cornerRadius: 20, style: .continuous),
            fallback: theme.lowerCard,
            interactive: false
        )
        .shadow(color: .black.opacity(0.18), radius: 20, x: 0, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("translationModePopover")
    }
}

// MARK: - Recent Translations Sheet (3.3 mockup #6: 12 mini split cards, 30pt title, 82% sheet)

/// Bottom sheet listing up to 12 recent translations as mini split cards with 「查看全部」 leading to full history.
struct RecentTranslationsSheet: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore

    let onSelectPlain: (TranslationResult) -> Void
    let onSelectFullReader: (UUID) -> Void
    let onViewAll: () -> Void
    var onRetranslate: ((TranslationResult) -> Void)? = nil

    private var recentItems: [TranslationResult] {
        Array(store.history.prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("最近翻译")
                    .scaledFont(size: 30, weight: .bold, relativeTo: .title, maxSize: 36)
                    .foregroundStyle(theme.lowerText)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("查看全部") {
                    dismiss()
                    onViewAll()
                }
                .scaledFont(size: 17, weight: .semibold, relativeTo: .body, maxSize: 22)
                .foregroundStyle(theme.lowerAccent)
                .accessibilityIdentifier("viewAllRecentTranslations")
            }
            .padding(.horizontal, 20)
            .padding(.top, 26)

            if recentItems.isEmpty {
                VStack(spacing: 8) {
                    Text(store.settings.saveRecentResult ? "还没有翻译记录" : "已关闭保存最近翻译")
                        .font(.body.weight(.medium))
                        .foregroundStyle(theme.lowerText)
                    Text(store.settings.saveRecentResult ? "翻译后的内容会留在这里。" : "可在“设置 → 缓存与记录”重新开启。")
                        .font(.subheadline)
                        .foregroundStyle(theme.lowerSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .padding(.horizontal, 20)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("recentTranslationsEmpty")
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(recentItems.enumerated()), id: \.element.id) { index, item in
                            SwipeToDeleteRow(cornerRadius: 20, includeDeleteContextMenu: false, onDelete: {
                                try? store.deleteResult(item.id)
                            }, onOpen: {
                                dismiss()
                                if hasStructuredLayout(item) {
                                    onSelectFullReader(item.id)
                                } else {
                                    onSelectPlain(item)
                                }
                            }) { open in
                                Button(action: open) {
                                    HistoryMiniSplitCard(result: item)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("recentRow-\(index)")
                                .historyCardContextMenu(
                                    result: item,
                                    onRetranslate: onRetranslate.map { handler in
                                        { chosen in
                                            dismiss()
                                            handler(chosen)
                                        }
                                    },
                                    onDelete: {
                                        try? store.deleteResult(item.id)
                                    }
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
        }
        .background(theme.lowerBackground.ignoresSafeArea())
        .lineToastHost(bottomOffset: 24)
    }

    private func hasStructuredLayout(_ item: TranslationResult) -> Bool {
        if item.imageMode == .visual || item.mode == .visual || item.module == .image { return true }
        guard let blocks = item.blocks, !blocks.isEmpty else { return false }
        if blocks.contains(where: { $0.tableCells != nil || $0.sourceBox != nil || $0.fieldParts != nil }) {
            return true
        }
        return blocks.count > 2
    }
}

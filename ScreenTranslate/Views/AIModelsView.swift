import SwiftUI

/// 设置 › AI 大模型: SplitCollapsiblePage + LineCard + LineControls.
struct AIModelsView: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var store: SettingsStore
    @State private var showSwitcher = false
    @State private var showAdd = false
    @State private var showHelp = false
    @State private var notice: String?
    @State private var error: String?

    private var settings: AppSettings { store.settings }
    private var activeModel: String { settings.configuration.model.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        SplitCollapsiblePage(
            title: "AI 大模型",
            subtitle: "\(settings.displayName(for: settings.activeID)) · \(activeModel.isEmpty ? "未选模型" : activeModel)",
            preset: .standard,
            backIdentifier: "aiModelsBack"
        ) {
            Button { showHelp = true } label: {
                Image(systemName: "questionmark")
            }
            .buttonStyle(LineCircleButtonStyle(onDarkSurface: true, diameter: 48, iconSize: 19))
            .accessibilityLabel("说明")
            .accessibilityIdentifier("aiHelpButton")
        } content: { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }
                if let notice {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .scaledFont(size: 16, weight: .semibold, relativeTo: .subheadline, maxSize: 20)
                        .foregroundStyle(theme.lowerAccent)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("settingsNotice")
                }

                // Active model card
                VStack(alignment: .leading, spacing: 8) {
                    LineCard {
                        ProviderHeader(
                            provider: settings.provider,
                            name: settings.configuration.name,
                            caption: "读屏正在用",
                            title: activeModel.isEmpty ? "还没有选模型" : activeModel,
                            detail: settings.displayName(for: settings.activeID)
                        )
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .accessibilityIdentifier("activeModelCard")

                        LineDivider()

                        Button { showSwitcher = true } label: {
                            LineRowLabel(title: "换模型", systemImage: "arrow.triangle.2.circlepath", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("switchModelButton")
                    }
                    activeFooter
                        .padding(.horizontal, 4)
                }

                // Providers list
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "供应商")
                    LineCard {
                        ForEach(Array(store.listedProviderIDs.enumerated()), id: \.element) { idx, id in
                            NavigationLink { ProviderDetailView(store: store, entryID: id) } label: {
                                HStack {
                                    providerLabel(id)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(theme.lowerSecondary.opacity(0.6))
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .frame(minHeight: 62)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(LineListRowButtonStyle())
                            .accessibilityIdentifier("provider-" + id)

                            LineDivider()
                        }

                        Button { showAdd = true } label: {
                            HStack(spacing: 13) {
                                Image(systemName: "plus")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(theme.lowerAccent)
                                    .frame(width: 34, height: 34)
                                    .background(theme.lowerAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .accessibilityHidden(true)
                                Text("添加供应商")
                                    .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                                    .foregroundStyle(theme.lowerText)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.lowerSecondary.opacity(0.6))
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .frame(minHeight: 60)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("addProviderButton")
                    }
                    LineSectionFooter(text: "密钥、地址和模型按供应商分开保存。用量及费用以供应商账单为准。")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .sheet(isPresented: $showSwitcher) {
            ModelSwitcherView(store: store) {
                notice = $0; error = nil
                LineToastCenter.shared.show("已切换模型", systemImage: "checkmark")
            }.imageHandoffPresentation()
        }
        .sheet(isPresented: $showAdd) {
            AddProviderView(store: store) {
                notice = $0; error = nil
                LineToastCenter.shared.show("已添加供应商", systemImage: "checkmark")
            }.imageHandoffPresentation(editor: true)
        }
        .sheet(isPresented: $showHelp) { AIHelpView().imageHandoffPresentation() }
        .onAppear { store.refreshKeys() }
    }

    @ViewBuilder private var activeFooter: some View {
        if store.keychainUnavailable {
            Label("钥匙串暂时无法读取，请解锁设备后再试。", systemImage: "lock")
                .scaledFont(size: 15, relativeTo: .footnote, maxSize: 19)
                .foregroundStyle(theme.lowerSecondary)
        } else if !store.keyedIDs.contains(settings.activeID) {
            Label("这个供应商还没有填 API Key，填好后才能翻译。", systemImage: "exclamationmark.circle")
                .scaledFont(size: 15, weight: .medium, relativeTo: .footnote, maxSize: 19)
                .foregroundStyle(theme.scanLine)
                .accessibilityIdentifier("missingKeyHint")
        } else {
            Text("密钥已保存。点供应商和模型可测试连接。快速翻译只用本机语言包。")
                .scaledFont(size: 15, relativeTo: .footnote, maxSize: 19)
                .foregroundStyle(theme.lowerSecondary)
        }
    }

    private func providerLabel(_ id: String) -> some View {
        let keyed = store.keyedIDs.contains(id)
        let count = settings.savedModels(for: id).count
        return ProviderRowLabel(
            provider: AIProvider.kind(of: id),
            name: settings.configurations[id]?.name,
            title: settings.displayName(for: id),
            detail: keyed ? "\(count) 个模型" : "\(count) 个模型 · 未填密钥",
            detailColor: keyed ? theme.lowerSecondary : theme.scanLine,
            tag: id == settings.activeID ? "正在用" : nil
        )
    }
}

/// 换模型: every kept model of every provider; one tap puts it in use.
struct ModelSwitcherView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore
    var onSwitch: (String) -> Void
    @State private var error: String?

    var body: some View {
        SplitCollapsiblePage(
            title: "换模型",
            subtitle: "点选一个模型立即生效",
            preset: .standard,
            backIcon: "xmark",
            backAccessibilityLabel: "关闭",
            backIdentifier: "closeModelSwitcher",
            enableSwipeBack: false,
            onBack: { dismiss() }
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }

                ForEach(store.listedProviderIDs, id: \.self) { id in
                    section(id)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .onAppear { store.refreshKeys() }
    }

    private func section(_ id: String) -> some View {
        let kind = AIProvider.kind(of: id)
        let keyed = store.keyedIDs.contains(id)
        let models = store.settings.savedModels(for: id)
        return VStack(alignment: .leading, spacing: 8) {
            LineSectionHeader(title: store.settings.displayName(for: id))
            LineCard {
                if models.isEmpty {
                    Text("还没有模型，到这个供应商的页面里添加。")
                        .scaledFont(size: 16, relativeTo: .subheadline, maxSize: 20)
                        .foregroundStyle(theme.lowerSecondary)
                        .padding(18)
                } else {
                    ForEach(Array(models.enumerated()), id: \.element.id) { idx, model in
                        Button { choose(id, model.id) } label: {
                            HStack {
                                ModelLabel(
                                    id: model.id,
                                    detail: kind.models.first { $0.id == model.id }.map { $0.title + " · " + $0.detail },
                                    dimmed: !keyed
                                )
                                Spacer()
                                if store.settings.isInUse(model: model.id, of: id) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(theme.scanLine)
                                        .accessibilityLabel("正在用")
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .frame(minHeight: 58)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .disabled(!keyed)
                        .accessibilityIdentifier("switch-\(id)-\(model.id)")

                        if idx < models.count - 1 { LineDivider() }
                    }
                }
            }
            if !keyed {
                LineSectionFooter(text: "还没有填 API Key，暂时不能选。")
            }
        }
    }

    private func choose(_ id: String, _ model: String) {
        do {
            try store.change { $0.activate(id, model: model) }
            onSwitch("已换成 \(store.settings.displayName(for: id)) 的 \(model)。")
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct AIHelpView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SplitCollapsiblePage(
            title: "关于 AI 大模型",
            subtitle: "供应商、密钥与隐私说明",
            preset: .standard,
            backIcon: "xmark",
            backAccessibilityLabel: "关闭",
            backIdentifier: "closeAIHelp",
            enableSwipeBack: false,
            onBack: { dismiss() }
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 14) {
                LineCard {
                    item("供应商是什么", "提供大模型接口的服务商，比如 Claude、ChatGPT、DeepSeek。读屏自己不提供模型：你在服务商那里申请 API Key 填到这里，翻译时由读屏直接向它发请求，费用由服务商按用量收取。")
                    LineDivider()
                    item("怎么添加", "点“添加供应商”，选一家，填上 API Key 就可以。列表里没有的服务用“自定义”，填它的 API 地址、接口格式和模型 ID。")
                    LineDivider()
                    item("安全和费用", "API Key 只保存在本机钥匙串里，不经过读屏的服务器。请求直接发往你填写的服务商地址，用量与账单以服务商为准。")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
    }

    private func item(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .scaledFont(size: 18, weight: .semibold, relativeTo: .headline, maxSize: 23)
                .foregroundStyle(theme.lowerText)
            Text(detail)
                .scaledFont(size: 15, relativeTo: .subheadline, maxSize: 20)
                .foregroundStyle(theme.lowerSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
    }
}

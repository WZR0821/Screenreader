import SwiftUI

/// 设置 › 语言: SplitCollapsiblePage + LineCard + LineToggleRow.
struct LanguagesSettingsView: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var store: SettingsStore
    @State private var error: String?

    var body: some View {
        let enabled = store.settings.enabledLanguages
        SplitCollapsiblePage(
            title: "语言",
            subtitle: "已开启 \(enabled.count) 种",
            preset: .standard,
            backIdentifier: "languagesSettingsBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }

                VStack(alignment: .leading, spacing: 8) {
                    LineCard {
                        ForEach(Array(TargetLanguage.allCases.enumerated()), id: \.element.id) { idx, language in
                            let locked = isInUse(language)
                            let disabled = enabled.contains(language) && (locked || enabled.count <= 2)
                            LineToggleRow(
                                title: language.cardTitle,
                                subtitle: locked ? "\(language.nativeName) · 正在使用" : language.nativeName,
                                isOn: Binding(get: { enabled.contains(language) }, set: { on in set(language, on: on) }),
                                identifier: "languageToggle-" + language.languageCode
                            )
                            .disabled(disabled)
                            .opacity(disabled ? 0.55 : 1)

                            if idx < TargetLanguage.allCases.count - 1 {
                                LineDivider()
                            }
                        }
                    }
                    LineSectionFooter(text: "至少开启两种。正在用作原文或目标语言的不能关闭，先在“翻译偏好”里换掉。只开常用语言能让自动识别更快更准。")
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "自动选向与离线翻译")
                    LineCard {
                        NavigationLink { LanguagePriorityView(store: store) } label: {
                            LineRowLabel(
                                title: "语言优先级",
                                value: store.settings.smartTarget
                                    ? store.settings.languagePriority.map(\.title).joined(separator: " › ")
                                    : "关闭",
                                showChevron: true
                            )
                        }
                        .buttonStyle(LineListRowButtonStyle())

                        LineDivider()

                        NavigationLink {
                            LanguagePacksView(source: store.settings.source, target: store.settings.target, languages: enabled)
                        } label: {
                            LineRowLabel(title: "本机语言包", systemImage: "arrow.down.circle", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "说明")
                    LineCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("法语、意大利语这类用拉丁字母的语言一律照常翻译，结果里注明像是哪种语言；韩语、俄语没开启时，读屏会给出“开启并翻译”。")
                                .scaledFont(size: 15, relativeTo: .footnote, maxSize: 19)
                                .foregroundStyle(theme.lowerSecondary)
                            Text("手动选择优先。使用自动识别时，按已开启的语言和优先级判断。")
                                .scaledFont(size: 15, relativeTo: .footnote, maxSize: 19)
                                .foregroundStyle(theme.lowerSecondary)
                        }
                        .padding(18)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
    }

    private func isInUse(_ language: TargetLanguage) -> Bool {
        store.settings.target == language || store.settings.source.targetLanguage == language
    }

    private func set(_ language: TargetLanguage, on: Bool) {
        do {
            try store.change { settings in
                if on { if !settings.enabledLanguages.contains(language) { settings.enabledLanguages.append(language) } }
                else { settings.enabledLanguages.removeAll { $0 == language } }
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

/// 设置 › 词典: SplitCollapsiblePage + LineCard + LineConfirmSheet.
struct DictionarySettingsView: View {
    @Environment(\.appTheme) private var theme
    @State private var clearHistory = false
    @State private var clearAI = false
    @ObservedObject var dictionary = DictionaryService.shared
    @ObservedObject var store: SettingsStore = .shared
    @State private var error: String?

    var body: some View {
        SplitCollapsiblePage(
            title: "词典",
            subtitle: "收藏 \(dictionary.wordbook.count) 个 · 最近查过 \(dictionary.history.count) 条",
            preset: .standard,
            backIdentifier: "dictionarySettingsBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let message = dictionary.storageError { ErrorBanner(message: message) }
                if let error { ErrorBanner(message: error) }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "本机词库")
                    LineCard {
                        LineRowLabel(title: "英汉", value: dictionary.store.languages.contains(.english) ? "已安装" : "未安装")
                        LineDivider()
                        LineRowLabel(title: "日汉", value: dictionary.store.languages.contains(.japanese) ? "已安装" : "未安装")
                        LineDivider()
                        NavigationLink { WordbookView() } label: {
                            LineRowLabel(title: "收藏", value: "\(dictionary.wordbook.count) 个词", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                    }
                    LineSectionFooter(text: "查词、读音、词性、基本释义和变形都在本机，不联网；详解、例句、近义词与 AI 查词点了才请求 AI 并存在本机。")
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "AI")
                    LineCard {
                        Menu {
                            Button {
                                modelChoice.wrappedValue = ""
                            } label: {
                                if modelChoice.wrappedValue.isEmpty { Label("跟随翻译", systemImage: "checkmark") }
                                else { Text("跟随翻译") }
                            }
                            ForEach(otherModels, id: \.self) { m in
                                Button {
                                    modelChoice.wrappedValue = m
                                } label: {
                                    if modelChoice.wrappedValue == m { Label(m, systemImage: "checkmark") }
                                    else { Text(m) }
                                }
                            }
                        } label: {
                            LineRowLabel(
                                title: "查词用的模型",
                                value: modelChoice.wrappedValue.isEmpty ? "跟随翻译" : modelChoice.wrappedValue,
                                showDropdownArrow: true
                            )
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("dictionaryModelPicker")
                    }
                    LineSectionFooter(text: "AI 查词、详解、例句和近义词用这个模型\(followNote)。选更快更便宜的小模型查词会更快。")
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "清理缓存")
                    LineCard {
                        Button { clearHistory = true } label: {
                            LineRowLabel(title: "清除最近查过", value: "\(dictionary.history.count) 条", systemImage: "clock.arrow.circlepath", isDestructive: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .disabled(dictionary.history.isEmpty)
                        .accessibilityLabel("清除最近查过")
                        .accessibilityValue("\(dictionary.history.count) 条")
                        .accessibilityIdentifier("清除最近查过")

                        LineDivider()

                        Button { clearAI = true } label: {
                            LineRowLabel(title: "清除 AI 写的内容", systemImage: "sparkles", isDestructive: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .disabled(!dictionary.hasAIContent)
                        .accessibilityLabel("清除 AI 写的内容")
                        .accessibilityIdentifier("清除 AI 写的内容")
                    }
                    LineSectionFooter(text: "清除最近查过和 AI 内容均保留收藏、离线词库和密钥。")
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "词库来源与许可")
                    LineCard {
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("英汉：ECDICT")
                                    .scaledFont(size: 16, weight: .semibold, relativeTo: .subheadline, maxSize: 20)
                                    .foregroundStyle(theme.lowerText)
                                Text("作者 skywind3000 及贡献者，MIT 许可。读屏收录常用词，保留音标、词性、释义和词形变化。")
                                    .scaledFont(size: 14, relativeTo: .footnote, maxSize: 18)
                                    .foregroundStyle(theme.lowerSecondary)
                            }
                            LineDivider(leadingInset: 0)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("日汉：基于 JMdict")
                                    .scaledFont(size: 16, weight: .semibold, relativeTo: .subheadline, maxSize: 20)
                                    .foregroundStyle(theme.lowerText)
                                Text("基于 JMdict（© EDRDG），经 jmdict-simplified 转换（3.6.2），收常用词 22,671 条。中文释义按 CC BY-SA 4.0 提供。")
                                    .scaledFont(size: 14, relativeTo: .footnote, maxSize: 18)
                                    .foregroundStyle(theme.lowerSecondary)
                            }
                        }
                        .padding(18)

                        LineDivider()

                        Link(destination: URL(string: "https://www.edrdg.org/edrdg/licence.html")!) {
                            LineRowLabel(title: "JMdict 与 EDRDG 许可说明", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        LineDivider()
                        Link(destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!) {
                            LineRowLabel(title: "CC BY-SA 4.0 许可", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        LineDivider()
                        Link(destination: URL(string: "https://github.com/skywind3000/ECDICT")!) {
                            LineRowLabel(title: "ECDICT 项目", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .lineConfirmSheet(
            isPresented: $clearHistory,
            title: "清除最近查过？",
            message: "最近查过的搜索记录会被删掉，收藏不会受影响。",
            cancelTitle: "先不清",
            confirmTitle: "确认清除",
            isDestructive: true
        ) {
            dictionary.clearHistory()
            LineToastCenter.shared.show("已清除最近查过", systemImage: "checkmark")
        }
        .lineConfirmSheet(
            isPresented: $clearAI,
            title: "清除全部 AI 查词和详解？",
            message: "缓存的 AI 词条、详解、例句和近义词会被清空，收藏不受影响。",
            cancelTitle: "先不清",
            confirmTitle: "确认清除",
            isDestructive: true
        ) {
            if dictionary.clearNotes() {
                LineToastCenter.shared.show("已清除 AI 内容", systemImage: "checkmark")
            }
        }
    }

    private var followNote: String {
        let model = store.settings.configuration.model
        return modelChoice.wrappedValue.isEmpty && !model.isEmpty ? "（跟随翻译，现在是 \(model)）" : ""
    }

    private var otherModels: [String] {
        let current = store.settings.configuration.model
        return store.settings.savedModels(for: store.settings.activeID).map(\.id).filter { $0 != current }
    }

    private var modelChoice: Binding<String> {
        Binding(get: { otherModels.contains(store.settings.dictionaryModel) ? store.settings.dictionaryModel : "" },
                set: { value in
                    var updated = store.settings
                    updated.dictionaryModel = value
                    do { try store.save(updated, keys: [:]); error = nil }
                    catch { self.error = error.localizedDescription }
                })
    }
}

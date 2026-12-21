import SwiftUI

/// 设置 › 语言: which languages 读屏 translates. A language that is off is
/// left out of the menus and of what 自动识别 reads.
struct LanguagesSettingsView: View {
    @ObservedObject var store: SettingsStore
    @State private var error: String?

    var body: some View {
        let enabled = store.settings.enabledLanguages
        Form {
            if let error { Section { ErrorBanner(message: error) } }
            Section {
                ForEach(TargetLanguage.allCases) { language in
                    let locked = isInUse(language)
                    Toggle(isOn: Binding(get: { enabled.contains(language) }, set: { on in set(language, on: on) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(language.cardTitle)
                            Text(locked ? "\(language.nativeName) · 正在使用" : language.nativeName)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(enabled.contains(language) && (locked || enabled.count <= 2))
                    .accessibilityIdentifier("languageToggle-" + language.languageCode)
                }
            } footer: {
                Text("至少开启两种。正在用作原文或目标语言的不能关闭，先在“翻译偏好”里换掉。原文选“自动识别”时，每多开一种语言，识字就要多比对一种文字，会慢一点，也更容易认错，所以只开常用的就好。")
            }
            Section {
                Text("法语、意大利语这类用拉丁字母的语言一律照常翻译，结果里注明像是哪种语言；没开启的，开启后识字更准。韩语、俄语没开启时，读屏会说明并给出“开启并翻译”；读屏读不了的文字（如泰语、阿拉伯语）只说明是哪种语言，不发出请求。")
                Text("手动选择优先。使用自动识别时，按已开启的语言和优先级判断。")
            } header: { Text("说明").sectionTitle() }.font(ReaderDesign.caption)
            Section {
                NavigationLink("语言优先级") { LanguagePriorityView(store: store) }
                NavigationLink("本机语言包") {
                    LanguagePacksView(source: store.settings.source, target: store.settings.target, languages: enabled)
                }
            } header: { Text("自动选向与离线翻译").sectionTitle() }
        }
        .settingsList()
        .navigationTitle("语言").navigationBarTitleDisplayMode(.inline)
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

/// 设置 › 词典: where the words come from, and what is kept on the phone.
struct DictionarySettingsView: View {
    @State private var clearHistory = false
    @State private var clearAI = false
    @ObservedObject var dictionary = DictionaryService.shared
    @ObservedObject var store: SettingsStore = .shared
    @State private var notice: String?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("英汉", value: dictionary.store.languages.contains(.english) ? "已安装" : "未安装")
                LabeledContent("日汉", value: dictionary.store.languages.contains(.japanese) ? "已安装" : "未安装")
                NavigationLink { WordbookView() } label: { LabeledContent("生词本", value: "\(dictionary.wordbook.count) 个词") }
            } header: { Text("本机词库").sectionTitle() } footer: {
                Text("查词、读音、词性、基本释义和变形都在本机，不联网；输入中文能查到对应的英语和日语词。详解、例句和近义词点了才请 AI 补充；本机词库里没有的词可以用“AI 查词”。AI 写的内容存在本机，同一个问题不会再问，想换个说法可以点“重新生成”。")
            }
            Section {
                Picker("查词用的模型", selection: modelChoice) {
                    Text("跟随翻译").tag("")
                    ForEach(otherModels, id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier("dictionaryModelPicker")
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            } header: { Text("AI").sectionTitle() } footer: {
                Text("AI 查词、详解、例句和近义词用这个模型\(followNote)。选一个更快、更便宜的小模型，查词会快一些。这里列出“设置 › AI 大模型”里正在用的服务商已有的模型；换了服务商会自动跟随翻译。")
            }
            Section {
                Button("清除最近查过", role: .destructive) { clearHistory = true }
                    .disabled(dictionary.history.isEmpty)
                    .confirmationDialog("清除最近查过？", isPresented: $clearHistory) {
                        Button("确认清除", role: .destructive) { dictionary.clearHistory(); notice = "已清除最近查过。" }
                    }
                Button("清除 AI 写的内容", role: .destructive) { clearAI = true }
                    .disabled(!dictionary.hasAIContent)
                    .confirmationDialog("清除全部 AI 查词和详解？", isPresented: $clearAI) {
                        Button("确认清除", role: .destructive) {
                            notice = nil
                            if dictionary.clearNotes() { notice = "已清除 AI 补充的内容和 AI 查词的结果。" }
                        }
                    }
                if let message = dictionary.storageError { ErrorBanner(message: message) }
                if let notice { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.green).font(.footnote) }
            } footer: {
                Text("清除最近查过只移除搜索记录。清除 AI 内容会移除缓存的查词和详解。两项都保留生词本、离线词库和密钥。")
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("英汉：ECDICT").font(.subheadline.weight(.medium))
                    Text("作者 skywind3000 及贡献者，MIT 许可。读屏收录了其中的常用词，保留音标、词性、释义和词形变化。")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("日汉：基于 JMdict").font(.subheadline.weight(.medium))
                    Text("日汉词典数据基于 JMdict（© Electronic Dictionary Research and Development Group），经 jmdict-simplified 转换（版本 3.6.2，2026-11-30），收常用词 22,671 条。只保留每词前三个义项，去掉了仅供检索的写法。中文释义：Jerry Wong & Claude（依据 JMdict 英文释义由 AI 生成）。本词典数据按 CC BY-SA 4.0 提供。")
                }
                Link("JMdict 与 EDRDG 许可说明", destination: URL(string: "https://www.edrdg.org/edrdg/licence.html")!)
                Link("CC BY-SA 4.0 许可", destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!)
                Link("ECDICT 项目", destination: URL(string: "https://github.com/skywind3000/ECDICT")!)
            } header: { Text("词库来源与许可").sectionTitle() }.font(.footnote)
        }
        .settingsList()
        .navigationTitle("词典").navigationBarTitleDisplayMode(.inline)
    }

    /// “（跟随翻译，现在是 deepseek-chat）” when no model of its own is chosen.
    private var followNote: String {
        let model = store.settings.configuration.model
        return modelChoice.wrappedValue.isEmpty && !model.isEmpty ? "（跟随翻译，现在是 \(model)）" : ""
    }

    /// The provider's other models; the one translating stands as 跟随翻译.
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

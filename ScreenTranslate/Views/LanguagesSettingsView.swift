import SwiftUI

/// 设置 › 语言: which languages 读屏 translates. A language that is off is
/// left out of the menus and of what 自动识别 reads.
struct LanguagesSettingsView: View {
    @ObservedObject var store: SettingsStore
    @State private var error: String?

    var body: some View {
        let enabled = store.settings.enabledLanguages
        Form {
            Section {
                ForEach(TargetLanguage.allCases) { language in
                    let locked = isInUse(language)
                    Toggle(isOn: Binding(get: { enabled.contains(language) }, set: { on in set(language, on: on) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(language.title)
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
                Text("自动识别到没有开启的语言时，读屏会告诉你是哪种语言，并给出“开启并翻译”。识别到读屏还不支持的语言（如意大利语、泰语、阿拉伯语）时，只说明是哪种语言，不发出请求。")
                Text("快速模块用的系统翻译，第一次翻译某种语言时要按系统提示下载语言包。")
            } header: { Text("说明").sectionTitle() }.font(.footnote)
            if let error { Section { ErrorBanner(message: error) } }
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
    @ObservedObject var dictionary = DictionaryService.shared
    @State private var notice: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("英汉", value: dictionary.store.languages.contains(.english) ? "已安装" : "未安装")
                LabeledContent("日汉", value: dictionary.store.languages.contains(.japanese) ? "已安装" : "未安装")
                NavigationLink { WordbookView() } label: { LabeledContent("生词本", value: "\(dictionary.wordbook.count) 个词") }
            } header: { Text("本机词库").sectionTitle() } footer: {
                Text("查词、读音、词性和基本释义都在本机，不联网。变形、详解、例句和近义词点了才请 AI 补充；本机词库里没有的词可以用“AI 查词”。AI 写的内容存在本机，同一个问题不会再问。")
            }
            Section {
                Button("清除最近查过") { dictionary.clearHistory(); notice = "已清除最近查过。" }
                Button("清除 AI 写的内容") { dictionary.clearNotes(); notice = "已清除 AI 补充的内容和 AI 查词的结果。" }
                if let notice { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.green).font(.footnote) }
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
}

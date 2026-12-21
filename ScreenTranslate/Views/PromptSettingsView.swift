import SwiftUI

struct PromptSettingsView: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var store: SettingsStore
    @State private var selectedMode: TranslationMode = .quick
    @State private var drafts: [String: String] = [:]
    @State private var loaded = false
    @State private var notice: String?
    @State private var error: String?
    @FocusState private var editing: Bool
    @State private var undoDraft: [String: String] = [:]

    private func replaceDraft(with text: String) {
        guard text != prompt.wrappedValue else { return }
        editing = false
        undoDraft[selectedMode.rawValue] = prompt.wrappedValue
        drafts[selectedMode.rawValue] = text
        notice = nil
    }

    private var hasChanges: Bool {
        TranslationMode.allCases.contains { (drafts[$0.rawValue] ?? "") != store.settings.prompt(for: $0) }
    }
    private var prompt: Binding<String> {
        Binding(get: { drafts[selectedMode.rawValue] ?? "" }, set: {
            if drafts[selectedMode.rawValue] != $0 { undoDraft[selectedMode.rawValue] = nil }
            drafts[selectedMode.rawValue] = $0; notice = nil
        })
    }
    var body: some View {
        Form {
            Section {
                Picker("排版", selection: $selectedMode) {
                    ForEach(TranslationMode.allCases) { Text($0.title).tag($0) }
                }.modifier(AdaptivePickerStyle()).accessibilityIdentifier("promptModePicker")
                Text("AI 模块的简洁排版、精细排版和看图讲解各有一套默认要求，可以分别自定义。快速模块用系统翻译，不使用提示词。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                ZStack(alignment: .topLeading) {
                    if prompt.wrappedValue.isEmpty {
                        Text("填写“\(selectedMode.title)”的翻译要求…")
                            .foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 4)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: prompt).frame(minHeight: 180).focused($editing)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("customPromptEditor")
                }
                HStack {
                    Text("\(prompt.wrappedValue.count) / 8000").font(.caption.monospacedDigit())
                        .foregroundStyle(prompt.wrappedValue.count > 8000 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    Spacer()
                    if let old = undoDraft[selectedMode.rawValue] {
                        Button("撤销") {
                            prompt.wrappedValue = old
                            undoDraft[selectedMode.rawValue] = nil
                        }.accessibilityIdentifier("undoPromptReplacement")
                    }
                    Button("示例") { replaceDraft(with: TextPreparation.promptExample(for: selectedMode)) }
                        .font(.caption).frame(minHeight: 44).accessibilityIdentifier("insertPromptExampleButton")
                    Button("恢复默认") { replaceDraft(with: "") }
                        .font(.caption).frame(minHeight: 44).accessibilityIdentifier("resetPromptButton")
                }.buttonStyle(.borderless)
            } header: { Text("\(selectedMode.title)的要求").sectionTitle() } footer: {
                Text("留空即使用默认要求。可调整措辞与术语，事实、目标语言和排版结构仍会保留。保存时不会发送请求。翻译时只发送本次使用的提示词，看图讲解还会发送图片。")
            }
            Section {
                DisclosureGroup("可用变量") {
                    token("{source_language}", "原文语言")
                    token("{target_language}", "目标语言")
                    token("{tone}", "表达风格")
                    token("{glossary}", "术语表")
                }
            }
        }
        .settingsList()
        .navigationTitle("模式提示词").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            // Only when there is something to say: an empty strip would show as glass.
            if error != nil || notice != nil {
                VStack {
                    if let error { ErrorBanner(message: error) }
                    if let notice {
                        Label(notice, systemImage: "checkmark.circle.fill").font(.subheadline)
                            .foregroundStyle(theme.accent).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12).accessibilityIdentifier("promptSavedNotice")
                    }
                }.padding(.horizontal, 16).topNoticeBar()
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("保存") { save() }.fontWeight(.semibold).disabled(!hasChanges)
                    .accessibilityIdentifier("savePromptButton")
            }
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { editing = false } }
        }
        .modifier(UnsavedChangesGuard(hasChanges: hasChanges, save: save))
        .onChange(of: selectedMode) { _, _ in editing = false; notice = nil; error = nil }
        .onAppear {
            guard !loaded else { return }
            drafts = store.settings.modePrompts; selectedMode = store.settings.mode; loaded = true
        }
    }
    @discardableResult
    private func save() -> Bool {
        editing = false
        var settings = store.settings
        for mode in TranslationMode.allCases { settings.setPrompt(drafts[mode.rawValue] ?? "", for: mode) }
        do { try store.save(settings, keys: [:]); undoDraft.removeAll(); error = nil; notice = "三套提示词已保存。"; return true }
        catch { self.error = error.localizedDescription; notice = nil; return false }
    }
    private func token(_ token: String, _ label: String) -> some View {
        LabeledContent(label) { Text(token).font(.caption.monospaced()).foregroundStyle(theme.accent) }
    }
}

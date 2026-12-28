import SwiftUI

struct PromptSettingsView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore
    @State private var selectedMode: TranslationMode = .quick
    @State private var drafts: [String: String] = [:]
    @State private var loaded = false
    @State private var notice: String?
    @State private var error: String?
    @State private var confirmDiscard = false
    @State private var showVars = false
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
        SplitCollapsiblePage(
            title: "模式提示词",
            subtitle: hasChanges ? "有尚未保存的更改" : (store.settings.modePrompts.isEmpty ? "使用默认提示词" : "已自定义"),
            preset: .standard,
            backIdentifier: hasChanges ? "discardChangesButton" : "promptSettingsBack",
            enableSwipeBack: !hasChanges,
            onBack: {
                if hasChanges { confirmDiscard = true } else { dismiss() }
            }
        ) {
            Button("保存") { save() }
                .buttonStyle(LinePillButtonStyle(onDarkSurface: true, isSelected: hasChanges, height: 46))
                .disabled(!hasChanges)
                .accessibilityIdentifier("savePromptButton")
        } content: { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }
                if let notice {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .scaledFont(size: 16, weight: .semibold, relativeTo: .subheadline, maxSize: 20)
                        .foregroundStyle(theme.lowerAccent)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("promptSavedNotice")
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineCard {
                        VStack(alignment: .leading, spacing: 12) {
                            LineSegmentedControl(
                                options: TranslationMode.allCases,
                                selection: $selectedMode,
                                title: { $0.title },
                                accessibilityID: "promptModePicker"
                            )
                            Text("AI 模块的简洁排版、精细排版和看图讲解各有一套默认要求，可以分别自定义。快速模块用系统翻译，不使用提示词。")
                                .scaledFont(size: 15, relativeTo: .footnote, maxSize: 19)
                                .foregroundStyle(theme.lowerSecondary)
                        }
                        .padding(16)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "\(selectedMode.title)的要求")
                    ZStack(alignment: .topLeading) {
                        if prompt.wrappedValue.isEmpty {
                            Text("填写“\(selectedMode.title)”的翻译要求…")
                                .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                                .foregroundStyle(theme.lowerSecondary.opacity(0.6))
                                .padding(.top, 14)
                                .padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: prompt)
                            .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                            .foregroundStyle(theme.lowerText)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 190)
                            .padding(.vertical, 6)
                            .focused($editing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("customPromptEditor")
                    }
                    .lineInputField(isFocused: editing, onDarkSurface: false, height: 200, cornerRadius: 19, multiline: true)

                    HStack(spacing: 12) {
                        Text("\(prompt.wrappedValue.count) / 8000")
                            .scaledFont(size: 14, relativeTo: .caption, maxSize: 18)
                            .monospacedDigit()
                            .foregroundStyle(prompt.wrappedValue.count > 8000 ? Color.red : theme.lowerSecondary)
                        Spacer()
                        if let old = undoDraft[selectedMode.rawValue] {
                            Button("撤销") {
                                prompt.wrappedValue = old
                                undoDraft[selectedMode.rawValue] = nil
                            }
                            .scaledFont(size: 15, weight: .semibold, relativeTo: .footnote, maxSize: 19)
                            .foregroundStyle(theme.lowerAccent)
                            .accessibilityIdentifier("undoPromptReplacement")
                        }
                        Button("示例") { replaceDraft(with: TextPreparation.promptExample(for: selectedMode)) }
                            .scaledFont(size: 15, weight: .semibold, relativeTo: .footnote, maxSize: 19)
                            .foregroundStyle(theme.lowerAccent)
                            .frame(minHeight: 40)
                            .accessibilityIdentifier("insertPromptExampleButton")
                        Button("恢复默认") { replaceDraft(with: "") }
                            .scaledFont(size: 15, weight: .semibold, relativeTo: .footnote, maxSize: 19)
                            .foregroundStyle(theme.lowerSecondary)
                            .frame(minHeight: 40)
                            .accessibilityIdentifier("resetPromptButton")
                    }
                    .padding(.horizontal, 4)

                    LineSectionFooter(text: "留空即使用默认要求。保存时不会发送请求，翻译时只发送本次使用的提示词。")
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineCard {
                        Button {
                            withAnimation(Motion.animation()) { showVars.toggle() }
                        } label: {
                            HStack {
                                Text("可用变量")
                                    .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                                    .foregroundStyle(theme.lowerText)
                                Spacer()
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.lowerSecondary)
                                    .rotationEffect(.degrees(showVars ? 180 : 0))
                            }
                            .padding(.horizontal, 18)
                            .frame(minHeight: 58)
                        }
                        .buttonStyle(LineListRowButtonStyle())

                        if showVars {
                            LineDivider()
                            token("{source_language}", "原文语言")
                            LineDivider()
                            token("{target_language}", "目标语言")
                            LineDivider()
                            token("{tone}", "表达风格")
                            LineDivider()
                            token("{glossary}", "术语表")
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { editing = false } }
        }
        .lineConfirmSheet(
            isPresented: $confirmDiscard,
            title: "有尚未保存的更改",
            message: "放弃离开后，刚刚修改的提示词不会保存。",
            cancelTitle: "继续编辑",
            confirmTitle: "放弃更改",
            isDestructive: true,
            confirmIdentifier: "confirmDiscardPrompt",
            secondaryActionTitle: "保存",
            secondaryActionIdentifier: "confirmSavePrompt",
            onSecondaryAction: {
                if save() { dismiss() }
            }
        ) {
            dismiss()
        }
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
        do {
            try store.save(settings, keys: [:])
            undoDraft.removeAll()
            error = nil
            notice = "三套提示词已保存。"
            LineToastCenter.shared.show("提示词已保存", systemImage: "checkmark")
            return true
        } catch {
            self.error = error.localizedDescription
            notice = nil
            return false
        }
    }

    private func token(_ token: String, _ label: String) -> some View {
        HStack {
            Text(label)
                .scaledFont(size: 16, relativeTo: .subheadline, maxSize: 21)
                .foregroundStyle(theme.lowerText)
            Spacer()
            Text(token)
                .scaledFont(size: 14, design: .monospaced, relativeTo: .caption, maxSize: 18)
                .foregroundStyle(theme.lowerAccent)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 48)
    }
}

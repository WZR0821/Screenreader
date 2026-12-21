import SwiftUI

struct SettingsView: View {
    @ObservedObject private var dictionary = DictionaryService.shared
    @ObservedObject var store: SettingsStore
    // Every page here applies a change as soon as it is made.
    @State private var glossary = ""
    @State private var latestSpeed = SpeedLog.all().first
    @State private var notice: String?
    @State private var error: String?
    @State private var historyChange: HistoryChange?
    @State private var cacheStats = TranslationCache.Statistics(count: 0, bytes: 0, hits: 0, misses: 0)
    @State private var ocrCacheStats = OCRCache.Statistics(count: 0, hits: 0, bytes: 0)
    @FocusState private var editing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Changes that delete saved records ask first.
    private enum HistoryChange: Equatable {
        case clearAll, disable, limit(Int)
    }

    /// The home page fills one screen exactly: its rows share whatever height a
    /// taller phone leaves over, so nothing scrolls and no gap is left above the
    /// tab bar. A system list cannot do that, so the groups are drawn here to
    /// look like one. Large text or a short screen still scrolls.
    var body: some View {
        NavigationStack {
            OneScreenPage(identifier: "settingsAccessibleScroll") { size in
                // The margin the system gives a grouped list at this width.
                let margin: CGFloat = size.width >= 400 ? 20 : 16
                // 2.0: the brand card gave its room to the 语言 and 词典 rows;
                // the name and version stay at the foot of the page.
                FillStack {
                    Group {
                        groupTitle("翻译与阅读")
                        group(rows: 4) {
                            // 2.3: 操作按钮 is how most translations start, so it leads the page.
                            overviewLink("操作按钮", value: store.settings.actionModule(hasAIKey: hasAIKey).module.title, icon: "button.programmable", color: .gray, id: "fullScreenShortcutLink", position: .first, edge: margin) { ShortcutGuideContent() }
                            overviewLink("翻译偏好", value: "\(store.settings.source.title) → \(store.settings.target.title)", icon: "character.bubble.fill", color: .blue, id: "basicSettingsLink", position: .middle, edge: margin) { basicSettings }
                            overviewLink("语言", value: "已开启 \(store.settings.enabledLanguages.count) 种", icon: "globe", color: .teal, id: "languagesSettingsLink", position: .middle, edge: margin) { LanguagesSettingsView(store: store) }
                            overviewLink("外观与阅读", icon: "textformat.size", color: .indigo, id: "displaySettingsLink", position: .last, edge: margin) { displaySettings }
                        }
                    }
                    Group {
                        groupTitle("AI 配置")
                        group(rows: 2) {
                            overviewLink("AI 大模型", value: store.settings.displayName(for: store.settings.activeID), icon: "sparkles", color: .green, id: "apiSettingsLink", position: .first, edge: margin) { AIModelsView(store: store) }
                            overviewLink("模式提示词", value: store.settings.modePrompts.isEmpty ? "默认" : "已自定义", icon: "text.bubble.fill", color: .purple, id: "promptSettingsLink", position: .last, edge: margin) { PromptSettingsView(store: store) }
                        }
                    }
                    Group {
                        groupTitle("数据与帮助")
                        group(rows: 3) {
                            overviewLink("缓存与记录", value: store.settings.saveRecentResult ? "\(store.history.count) 条" : "已关闭", icon: "clock.fill", color: .orange, id: "dataSettingsLink", position: .first, edge: margin) { dataSettings }
                            overviewLink("词典", value: "生词 \(dictionary.wordbook.count) 个", icon: "character.book.closed.fill", color: .brown, id: "dictionarySettingsLink", position: .middle, edge: margin) { DictionarySettingsView(store: store) }
                            overviewLink("使用说明", icon: "questionmark", color: .blue, id: "usageGuideLink", position: .last, edge: margin) { UsageGuideView() }
                        }
                    }
                    credit
                }
                .padding(.horizontal, margin)
            }
            .pageBackground()
            .navigationTitle("设置").navigationBarTitleDisplayMode(.large)
        }
    }

    /// One group of rows. Before iOS 26 each row draws its part of the group
    /// and takes its share of spare height itself. From iOS 26 the group is
    /// one piece of glass, which takes the rows' shares and splits them evenly.
    @ViewBuilder
    private func group<Rows: View>(rows count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        if LiquidGlass.isActive {
            VStack(spacing: 0) { rows() }
                .glassCard(RoundedRectangle(cornerRadius: LiquidGlass.cardRadius, style: .continuous), fallback: Theme.card)
                // As many shares of the spare height as it has rows, so rows
                // come out the same height in groups of two, three or four.
                .stretch(22 * CGFloat(count), weight: CGFloat(count))
        } else {
            rows()
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title).font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            // On iOS 26 the bars leave the page a little less room: 3 points
            // less above each title keep a 375 × 812 phone at one screen.
            .padding(.horizontal, 20).padding(.top, LiquidGlass.isActive ? 18 : 21).padding(.bottom, 5)
            .accessibilityAddTraits(.isHeader)
    }

    private var credit: some View {
        VStack(spacing: 5) {
            Text("Jerry Wong").font(.footnote.weight(.medium)).accessibilityIdentifier("developerCredit")
            Text("读屏 · Screenreader  \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.caption).accessibilityIdentifier("appVersionLabel")
        }
        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 12).padding(.bottom, 8)
    }

    /// A row in the style of the system Settings app: colored icon, title, and
    /// the current value on the trailing side.
    /// - Parameter edge: the space after the chevron, which follows the page margin as in a system list.
    private func overviewLink<Destination: View>(_ title: String, value: String? = nil, icon: String, color: Color,
        id: String, position: GroupPosition, edge: CGFloat, @ViewBuilder destination: () -> Destination) -> some View {
        // Large text puts the value under the title instead of squeezing both onto one line.
        let text = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
        return NavigationLink(destination: destination()) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                text {
                    Text(title).foregroundStyle(Color.primary).layoutPriority(1)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    if let value { Text(value).foregroundStyle(Color.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .tertiaryLabel)).accessibilityHidden(true)
            }
            .padding(.leading, 16).padding(.trailing, edge).padding(.vertical, 6)
            // The row takes whatever height the page hands it.
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(GroupedRowStyle(position: position, separatorInset: 62))
        .accessibilityIdentifier(id)
        .stretch(22)
    }

    private var displaySettings: some View {
        Form {
            Section {
                NavigationLink { ReaderSettingsView(store: store) } label: {
                    LabeledContent("译文显示", value: store.settings.reader.font.title)
                }.accessibilityIdentifier("readerSettingsLink")
                NavigationLink { AppearanceSettingsView(store: store) } label: {
                    LabeledContent("外观与颜色", value: "\(store.settings.appearance.title) · \(store.settings.accentTheme.title)")
                }.accessibilityIdentifier("appearanceSettingsLink")
                // 2.4: the dictionary's own text size, also under the 字号 button on its pages.
                NavigationLink { DictionaryTextSizeSettingsView() } label: {
                    LabeledContent("词典字号", value: DictionaryTextStep.title(store.settings.dictionaryTextStep))
                }.accessibilityIdentifier("dictionaryTextSizeSettingsLink")
            } footer: {
                Text("译文显示可调整字体、字号、间距和日语注音；外观与颜色可选择深浅色和主题色；词典字号只改变词典里的文字。")
            }
        }.settingsList()
            .navigationTitle("外观与阅读").navigationBarTitleDisplayMode(.inline)
    }

    private var dataSettings: some View {
        Form {
            if let issue = store.storageWarning {
                Section {
                    ErrorBanner(message: issue)
                    if store.historyUnavailable {
                        Button("重读翻译记录") { store.refreshRecent() }
                    }
                }
            }
            Section {
                Toggle("复用近期译文与识字", isOn: Binding(get: { store.settings.cacheTranslations }, set: { on in
                    guard apply({ $0.cacheTranslations = on }), !on else { return }
                    Task { await TranslationPipeline.clearCaches(); await refreshCacheStats() }
                })).accessibilityIdentifier("translationCacheToggle")
                LabeledContent("译文缓存", value: "\(cacheStats.count) 条 · \(cacheStats.bytes / 1024) KB")
                LabeledContent("识字缓存", value: "\(ocrCacheStats.count) 条 · 约 \(ocrCacheStats.bytes / 1024) KB")
                LabeledContent("本次复用", value: "译文 \(cacheStats.hits) 次 · 识字 \(ocrCacheStats.hits) 次")
                Button("清除临时缓存") {
                    Task {
                        await TranslationPipeline.clearCaches()
                        await refreshCacheStats()
                        notice = "临时缓存已清除。"
                    }
                }.accessibilityIdentifier("clearTranslationCache")
            } header: { Text("翻译速度").sectionTitle() } footer: {
                Text("相同条件下可复用 20 分钟，识字缓存最多 8 条。关闭或清除只移除内存中的译文和识字结果，保留历史、生词本和密钥。查词记录和 AI 查词缓存请到“词典”设置管理。")
            }
            Section {
                NavigationLink { SpeedLogView() } label: {
                    LabeledContent("速度记录", value: speedLogSummary)
                }.accessibilityIdentifier("speedLogLink")
            } footer: {
                Text("速度记录按阶段计时。翻译诊断只记请求次数、耗时和错误类别，两者可分别清除。")
            }
            Section {
                Toggle("保存翻译记录", isOn: Binding(get: { store.settings.saveRecentResult }, set: { on in
                    if !on && !store.history.isEmpty { historyChange = .disable }
                    else { apply { $0.saveRecentResult = on } }
                })).accessibilityIdentifier("saveRecentToggle")
                Picker("保留条数", selection: Binding(get: { store.settings.historyLimit }, set: { limit in
                    if limit < store.settings.historyLimit { historyChange = .limit(limit) }
                    else { apply { $0.historyLimit = limit } }
                })) {
                    ForEach([10, 30, 100], id: \.self) { Text("\($0) 条").tag($0) }
                }.disabled(!store.settings.saveRecentResult).accessibilityIdentifier("historyLimitPicker")
                Button("清空翻译记录", role: .destructive) { historyChange = .clearAll }.disabled(store.history.isEmpty)
            } header: { Text("翻译记录 · 已保存 \(store.history.count) 条").sectionTitle() } footer: {
                Text("文字仅保存在本机，不保存截图。达到上限时移除最早的记录。删除记录前会先确认。")
            }
        }.settingsList()
            .navigationTitle("缓存与记录").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top, spacing: 0) { feedback }
            .alert(historyChangeTitle, isPresented: Binding(get: { historyChange != nil }, set: { if !$0 { historyChange = nil } }),
                                presenting: historyChange) { change in
                Button("取消", role: .cancel) {}
                switch change {
                case .clearAll:
                    Button("清空记录", role: .destructive) {
                        do { try store.clearRecent(); notice = "记录已清空。"; error = nil }
                        catch { self.error = error.localizedDescription }
                    }
                case .disable:
                    Button("关闭并清空", role: .destructive) {
                        if apply({ $0.saveRecentResult = false }) { notice = "已关闭翻译记录。" }
                    }
                case .limit(let limit):
                    Button(store.history.count > limit ? "删除较早的 \(store.history.count - limit) 条" : "确认调整", role: store.history.count > limit ? .destructive : nil) {
                        apply { $0.historyLimit = limit }
                    }
                }
            } message: { change in
                Text(historyChangeMessage(change))
            }
            .onAppear { notice = nil; error = nil; latestSpeed = SpeedLog.all().first }
            .onReceive(NotificationCenter.default.publisher(for: SpeedLog.changed).receive(on: RunLoop.main)) { _ in
                latestSpeed = SpeedLog.all().first
            }
            .task { await refreshCacheStats() }
    }

    private var historyChangeTitle: String {
        switch historyChange {
        case .disable: return "关闭翻译记录？"
        case .limit(let limit): return "只保留最近 \(limit) 条？"
        case .clearAll, nil: return "清空全部翻译记录？"
        }
    }

    private func historyChangeMessage(_ change: HistoryChange) -> String {
        let count = store.history.count
        switch change {
        case .clearAll: return "已保存的 \(count) 条记录会被删除，无法恢复。"
        case .disable: return "关闭后不再保存新的翻译，已保存的 \(count) 条记录也会被删除，无法恢复。"
        case .limit(let limit): return count > limit ? "较早的 \(count - limit) 条记录会被删除，无法恢复。" : "现有记录都将保留，超过新上限时才会删除最早的记录。"
        }
    }

    private var basicSettings: some View {
        let enabled = store.settings.enabledLanguages
        return Form {
            Section {
                Picker("原文语言", selection: setting(\.source)) {
                    ForEach(SourceLanguage.allCases.filter { $0 == .automatic || $0 == store.settings.source || $0.targetLanguage.map(enabled.contains) == true }) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("settingsSourceLanguagePicker")
                Picker("目标语言", selection: setting(\.target)) {
                    ForEach(TargetLanguage.allCases.filter { enabled.contains($0) || $0 == store.settings.target }) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("settingsTargetLanguagePicker")
                NavigationLink { LanguagePriorityView(store: store) } label: {
                    LabeledContent("语言优先级", value: store.settings.smartTarget
                        ? store.settings.languagePriority.map(\.title).joined(separator: " › ") : "关闭")
                }.accessibilityIdentifier("languagePriorityLink")
                NavigationLink { LanguagesSettingsView(store: store) } label: {
                    LabeledContent("开启的语言", value: enabled.map(\.title).joined(separator: "、"))
                }.accessibilityIdentifier("languagesLink")
            } header: { Text("语言").sectionTitle() } footer: {
                Text("自动识别到原文已经是目标语言时，按语言优先级改译成另一种语言。用拉丁字母的语言一律照常翻译；韩文、泰文这类没开启或读不了的文字，读屏会说明，不发出请求。")
            }
            Section {
                Picker("当前模块", selection: currentModule) {
                    ForEach(AppModule.allCases) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("defaultModulePicker")
                LabeledContent("操作按钮", value: actionButtonSummary)
                    .accessibilityIdentifier("actionButtonFollowsSummary")
            } header: { Text("模块").sectionTitle() } footer: {
                Text("翻译页记住上次选的模块，下次打开还是它。“读屏弹窗”和旧版“读屏”都跟随本次选择。具体绑定以系统设置为准。")
            }
            Section {
                Toggle("AI 每次运行时选择排版", isOn: setting(\.askModeInShortcuts))
                    .accessibilityIdentifier("askModeInShortcutsToggle")
                Toggle("全文窗口附带原图直译", isOn: setting(\.imageOverlay))
                    .accessibilityIdentifier("imageOverlayToggle")
            } header: { Text("操作按钮").sectionTitle() } footer: {
                Text("旧版“读屏”可在“操作按钮”里改成通知显示。“读屏弹窗”始终在当前应用上方显示 AI 结果。开启附带原图直译后，窗口里也能看译文盖在截图上的样子，打开会慢一点。")
            }
            Section {
                NavigationLink { LanguagePacksView(source: store.settings.source, target: store.settings.target, languages: store.settings.enabledLanguages) } label: {
                    Label("本机语言包", systemImage: "arrow.down.circle")
                }.accessibilityIdentifier("languagePacksLink")
            } header: { Text("快速").sectionTitle() } footer: {
                Text("快速用苹果的系统翻译，在本机翻译、不联网，边输边出。语言包第一次使用时按系统提示下载。")
            }
            Section {
                Picker("排版精细度", selection: setting(\.aiLayout)) {
                    ForEach(AILayoutPreference.allCases) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("aiLayoutPicker")
                Picker("表达风格", selection: setting(\.tone)) {
                    ForEach(TranslationTone.allCases) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("tonePicker")
                Toggle("识字不清时看图校对", isOn: setting(\.visualProofread))
                    .accessibilityIdentifier("visualProofreadToggle")
                Toggle("过滤屏幕控件", isOn: setting(\.cleanScreenText))
                    .accessibilityIdentifier("cleanScreenTextToggle")
            } header: { Text("AI").sectionTitle() } footer: {
                Text("自动：有表格、价格或多段正文时用精细排版，聊天和短句用简洁排版。看图校对只在本机识字没把握时，把截图和识字结果交给能看图的模型核对，会多用一次额度。")
            }
            Section {
                Picker("翻译引擎", selection: setting(\.imageEngine)) {
                    ForEach(ImageEngine.allCases) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("imageEnginePicker")
            } header: { Text("识图").sectionTitle() } footer: {
                Text("识图把译文盖在原图上。选 AI 大模型时，没填模型或请求失败会改用系统翻译，并在页面上注明。")
            }
            Section {
                TextField("例如：checkout → payment", text: $glossary, axis: .vertical)
                    .lineLimit(3...7).focused($editing).accessibilityIdentifier("glossaryField")
                Text("\(glossary.count) / 4000 字符").font(.caption.monospacedDigit())
                    .foregroundStyle(glossary.count > 4_000 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            } header: { Text("术语表").sectionTitle() } footer: {
                Text("AI 和识图使用。收起键盘或离开本页时自动保存。")
            }
        }
        .settingsList()
        .navigationTitle("翻译偏好").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) { feedback }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { editing = false } }
        }
        .onChange(of: editing) { _, focused in if !focused { commitGlossary() } }
        .onAppear { glossary = store.settings.glossary; notice = nil; error = nil }
        .modifier(UnsavedChangesGuard(hasChanges: glossary.count > 4_000, save: { apply { $0.glossary = glossary } }))
        .onDisappear { if glossary.count <= 4_000 { commitGlossary() } }
    }

    private var feedback: some View { SettingsFeedback(error: error, notice: notice) }

    private var speedLogSummary: String {
        guard let latest = latestSpeed else { return "暂无" }
        return "上次 \(SpeedRecord.format(latest.total))"
    }

    private var hasAIKey: Bool { !store.apiKey(for: store.settings.activeID).isEmpty }

    /// 2.2: the module the translation page and the 读屏 shortcut use.
    private var currentModule: Binding<AppModule> {
        Binding(get: { store.settings.openingModule(hasAIKey: hasAIKey) },
                set: { value in apply { $0.lastModule = value } })
    }

    private var actionButtonSummary: String {
        let action = store.settings.actionModule(hasAIKey: hasAIKey)
        return action.note == nil ? action.module.title : "快速（AI 还没设置）"
    }

    /// Binding that saves the setting as soon as it changes.
    private func setting<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(get: { store.settings[keyPath: keyPath] }, set: { value in apply { $0[keyPath: keyPath] = value } })
    }

    @discardableResult
    private func apply(_ change: (inout AppSettings) -> Void) -> Bool {
        var value = store.settings
        change(&value)
        guard value != store.settings else { return true }
        do { try store.save(value, keys: [:]); error = nil; return true }
        catch { self.error = error.localizedDescription; notice = nil; return false }
    }

    private func commitGlossary() {
        guard glossary != store.settings.glossary else { return }
        apply { $0.glossary = glossary }
    }

    private func refreshCacheStats() async {
        cacheStats = await TranslationCache.shared.statistics()
        ocrCacheStats = await OCRCache.shared.statistics()
    }
}

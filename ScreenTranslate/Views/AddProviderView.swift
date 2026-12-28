import SwiftUI

/// 添加供应商: SplitCollapsiblePage + LineSegmentedControl + LineCard.
struct AddProviderView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore
    var onAdded: (String) -> Void
    @State private var mode = Mode.preset
    @State private var customDraft = ProviderSetupForm.Draft()
    @State private var connecting = false
    @State private var showHelp = false
    @State private var finished = false
    @State private var selectedPreset: AIProvider? = nil

    private enum Mode: String, CaseIterable, Identifiable {
        case preset = "预设", custom = "自定义"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            if mode == .preset {
                SplitCollapsiblePage(
                    title: "添加供应商",
                    subtitle: "选一家预设，或切到自定义服务",
                    preset: .standard,
                    backIcon: "xmark",
                    backAccessibilityLabel: "取消",
                    backIdentifier: "cancelAddProvider",
                    enableSwipeBack: false,
                    onBack: { dismiss() }
                ) {
                    Button { showHelp = true } label: {
                        Image(systemName: "questionmark")
                    }
                    .buttonStyle(LineCircleButtonStyle(onDarkSurface: true, diameter: 48, iconSize: 19))
                    .accessibilityLabel("说明")
                } content: { bottomInset, _ in
                    VStack(alignment: .leading, spacing: 18) {
                        LineCard {
                            LineSegmentedControl(
                                options: Mode.allCases,
                                selection: $mode,
                                title: { $0.rawValue },
                                accessibilityID: "addProviderMode"
                            )
                            .disabled(connecting)
                            .padding(14)
                        }

                        presetsList
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, max(bottomInset, 24) + 24)
                }
                .navigationDestination(item: $selectedPreset) { provider in
                    ProviderSetupForm(store: store, kind: provider, finish: finish)
                }
            } else {
                ProviderSetupForm(
                    store: store,
                    kind: .custom,
                    finish: finish,
                    saved: $customDraft,
                    connecting: $connecting,
                    modePicker: AnyView(
                        LineCard {
                            LineSegmentedControl(
                                options: Mode.allCases,
                                selection: $mode,
                                title: { $0.rawValue },
                                accessibilityID: "addProviderMode"
                            )
                            .disabled(connecting)
                            .padding(14)
                        }
                    ),
                    onCancelSheet: { dismiss() }
                )
            }
        }
        .sheet(isPresented: $showHelp) { AIHelpView().imageHandoffPresentation() }
        .onAppear { store.refreshKeys() }
    }

    private func isSetUp(_ provider: AIProvider) -> Bool {
        let id = provider.rawValue
        return store.listedProviderIDs.contains(id)
            && (store.keyedIDs.contains(id) || store.settings.configurations[id] != nil)
    }

    private var presetsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            LineCard {
                ForEach(Array(AIProvider.presets.enumerated()), id: \.element.id) { idx, provider in
                    if isSetUp(provider) {
                        HStack {
                            ProviderRowLabel(provider: provider, title: provider.title, detail: provider.subtitle)
                            Spacer()
                            Text("已添加")
                                .scaledFont(size: 15, relativeTo: .subheadline, maxSize: 19)
                                .foregroundStyle(theme.lowerSecondary)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .frame(minHeight: 62)
                        .opacity(0.55)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("preset-" + provider.rawValue)
                    } else {
                        Button { selectedPreset = provider } label: {
                            HStack {
                                ProviderRowLabel(provider: provider, title: provider.title, detail: provider.subtitle,
                                                 tag: provider.isRecommended ? "推荐" : nil)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.lowerSecondary.opacity(0.6))
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .frame(minHeight: 62)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("preset-" + provider.rawValue)
                    }

                    if idx < AIProvider.presets.count - 1 { LineDivider() }
                }
            }
            LineSectionFooter(text: "选一家，填上它的 API Key。没有列出的服务，用上面的“自定义”添加。")
        }
    }

    private func finish(_ message: String) {
        guard !finished else { return }
        finished = true
        onAdded(message)
        dismiss()
    }
}

/// Key, models and address for one new provider.
struct ProviderSetupForm: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore
    let kind: AIProvider
    var finish: (String) -> Void
    struct Draft {
        var name = "", key = "", address = "", model = ""
        var style = APIStyle.chatCompletions
    }
    var saved: Binding<Draft>? = nil
    var connecting: Binding<Bool>? = nil
    var modePicker: AnyView? = nil
    var onCancelSheet: (() -> Void)? = nil

    @State private var name = ""
    @State private var key = ""
    @State private var baseURL = ""
    @State private var style = APIStyle.chatCompletions
    @State private var chosen: Set<String> = []
    @State private var modelID = ""
    @State private var fetched: [String] = []
    @State private var showFetched = false
    @State private var advanced = false
    @State private var submitted = false
    @State private var loaded = false
    @State private var busy = false
    @State private var notice: String?
    @State private var error: String?
    @State private var job: Task<Void, Never>?
    @State private var jobID = UUID()
    @FocusState private var editing: Bool

    private var isCustom: Bool { kind == .custom }
    private var modelIDs: [String] {
        if isCustom {
            let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? [] : [id]
        }
        return kind.models.map(\.id).filter(chosen.contains)
    }
    private var canAdd: Bool {
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !modelIDs.isEmpty
            && !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var draft: ProviderConfiguration {
        var value = ProviderConfiguration(provider: kind)
        value.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        value.style = style
        value.reasoning = nil
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.name = isCustom && !label.isEmpty ? label : nil
        value.models = modelIDs.map { SavedModel(id: $0, style: style) }
        value.model = modelIDs.first ?? ""
        return value
    }

    var body: some View {
        SplitCollapsiblePage(
            title: isCustom ? "添加供应商" : kind.title,
            subtitle: isCustom ? "填写自定义 OpenAI / Anthropic 兼容接口" : kind.subtitle,
            preset: .standard,
            backIcon: onCancelSheet != nil ? "xmark" : "chevron.left",
            backAccessibilityLabel: onCancelSheet != nil ? "取消" : "返回",
            backIdentifier: onCancelSheet != nil ? "cancelAddProvider" : "providerSetupBack",
            enableSwipeBack: onCancelSheet == nil,
            onBack: { if let onCancelSheet { onCancelSheet() } else { dismiss() } }
        ) {
            Button("添加") { add() }
                .buttonStyle(LinePillButtonStyle(onDarkSurface: true, isSelected: canAdd && !busy, height: 46))
                .disabled(busy || !canAdd)
                .accessibilityIdentifier("confirmAddProviderButton")
        } content: { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let modePicker { modePicker }

                if busy {
                    LineCard {
                        HStack {
                            ProgressView()
                            Text("正在连接…")
                                .scaledFont(size: 16, relativeTo: .subheadline, maxSize: 20)
                                .foregroundStyle(theme.lowerText)
                            Spacer()
                            Button("取消") { stopConnection() }
                                .scaledFont(size: 15, weight: .semibold, relativeTo: .footnote, maxSize: 19)
                                .foregroundStyle(theme.lowerAccent)
                        }
                        .padding(16)
                    }
                }
                if let error { ErrorBanner(message: error) }
                if let notice {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .scaledFont(size: 16, weight: .semibold, relativeTo: .subheadline, maxSize: 20)
                        .foregroundStyle(theme.lowerAccent)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("settingsNotice")
                }

                if isCustom { customFields } else { presetFields }

                VStack(alignment: .leading, spacing: 8) {
                    Button("测试连接") { testConnection() }
                        .buttonStyle(LinePrimaryButtonStyle(height: 54, cornerRadius: 18, fontSize: 18, variant: .secondary))
                        .disabled(busy)
                        .accessibilityIdentifier("testConnectionButton")
                    LineSectionFooter(text: "仅发送测试文字“Hello.”，不发送图片或历史。费用以供应商账单为准。")
                }

                if !isCustom {
                    LineCard {
                        Link(destination: kind.documentationURL) {
                            LineRowLabel(title: "\(kind.title) 官方文档", systemImage: "safari", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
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
        .sheet(isPresented: $showFetched) {
            FetchedModelPicker(models: fetched) { modelID = $0 }.imageHandoffPresentation()
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            baseURL = kind.defaultURL; style = kind.defaultStyle
            chosen = Set(kind.models.map(\.id))
            if let draft = saved?.wrappedValue {
                name = draft.name; key = draft.key; modelID = draft.model
                baseURL = draft.address; style = draft.style
            }
        }
        .onChange(of: busy) { _, value in connecting?.wrappedValue = value }
        .onDisappear {
            saved?.wrappedValue = Draft(name: name, key: key, address: baseURL, model: modelID, style: style)
            stopConnection()
        }
        .interactiveDismissDisabled(busy || !key.isEmpty || !name.isEmpty || !modelID.isEmpty || baseURL != kind.defaultURL || style != kind.defaultStyle)
        .onChange(of: draft) { _, _ in notice = nil; error = nil }
        .onChange(of: key) { _, _ in notice = nil; error = nil }
    }

    @ViewBuilder private var presetFields: some View {
        LineCard {
            ProviderHeader(provider: kind, title: kind.title, detail: kind.subtitle)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
        }

        VStack(alignment: .leading, spacing: 8) {
            LineSectionHeader(title: "API Key")
            APIKeyField(key: $key, focus: $editing)
                .lineInputField(isFocused: editing, onDarkSurface: false, height: 58, cornerRadius: 19)
            if let keyURL = kind.keyURL {
                LineCard {
                    Link(destination: keyURL) {
                        LineRowLabel(title: "去 \(kind.title) 控制台申请密钥", systemImage: "safari", showChevron: true)
                    }
                    .buttonStyle(LineListRowButtonStyle())
                }
            }
            LineSectionFooter(text: "密钥只保存在本机钥匙串中。")
        }
        .disabled(busy)

        VStack(alignment: .leading, spacing: 8) {
            LineSectionHeader(title: "模型")
            LineCard {
                ForEach(Array(kind.models.enumerated()), id: \.element.id) { idx, model in
                    Button { toggle(model.id) } label: {
                        HStack {
                            ModelLabel(id: model.id, detail: model.title + " · " + model.detail)
                            Spacer()
                            Image(systemName: chosen.contains(model.id) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22))
                                .foregroundStyle(chosen.contains(model.id) ? theme.lowerAccent : theme.lowerSecondary.opacity(0.4))
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .frame(minHeight: 58)
                    }
                    .buttonStyle(LineListRowButtonStyle())
                    .accessibilityIdentifier("model-" + model.id)
                    .accessibilityAddTraits(chosen.contains(model.id) ? .isSelected : [])

                    if idx < kind.models.count - 1 { LineDivider() }
                }
            }
            LineSectionFooter(text: "勾上的模型会一起加入，排在最前的那个先用。")
        }
        .disabled(busy)

        VStack(alignment: .leading, spacing: 8) {
            LineCard {
                Button {
                    withAnimation(Motion.animation()) { advanced.toggle() }
                } label: {
                    HStack {
                        Text("高级")
                            .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                            .foregroundStyle(theme.lowerText)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.lowerSecondary)
                            .rotationEffect(.degrees(advanced ? 180 : 0))
                    }
                    .padding(.horizontal, 18)
                    .frame(minHeight: 58)
                }
                .buttonStyle(LineListRowButtonStyle())
                .accessibilityIdentifier("disclosure-高级")

                if advanced {
                    LineDivider()
                    VStack(spacing: 12) {
                        addressField
                        stylePickerRow
                    }
                    .padding(14)
                }
            }
            LineSectionFooter(text: kind.setupNote)
        }
        .disabled(busy)
    }

    @ViewBuilder private var customFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            LineSectionHeader(title: "服务")
            TextField("名称（可不填）", text: $name)
                .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                .foregroundStyle(theme.lowerText)
                .autocorrectionDisabled()
                .focused($editing)
                .accessibilityIdentifier("providerNameField")
                .lineInputField(isFocused: editing, onDarkSurface: false, height: 58, cornerRadius: 19)
            addressField
            LineCard { stylePickerRow }
            LineSectionFooter(text: "填服务商文档里的 API 地址，一般以 /v1 结尾，必须是 HTTPS。")
        }
        .disabled(busy)

        VStack(alignment: .leading, spacing: 8) {
            LineSectionHeader(title: "API Key")
            APIKeyField(key: $key, focus: $editing)
                .lineInputField(isFocused: editing, onDarkSurface: false, height: 58, cornerRadius: 19)
            LineSectionFooter(text: "密钥只保存在本机钥匙串中。")
        }
        .disabled(busy)

        VStack(alignment: .leading, spacing: 8) {
            LineSectionHeader(title: "模型")
            TextField("模型 ID", text: $modelID)
                .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                .foregroundStyle(theme.lowerText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($editing)
                .accessibilityIdentifier("modelField")
                .lineInputField(isFocused: editing, onDarkSurface: false, height: 58, cornerRadius: 19)
            Button("获取可用模型") { fetchModels() }
                .buttonStyle(LinePrimaryButtonStyle(height: 52, cornerRadius: 18, fontSize: 17, variant: .secondary))
                .accessibilityIdentifier("fetchModelsButton")
            LineSectionFooter(text: "直接填模型 ID，或在填好地址和密钥后从服务返回的列表里选。")
        }
        .disabled(busy)
    }

    private var addressField: some View {
        TextField("https://…", text: $baseURL)
            .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
            .foregroundStyle(theme.lowerText)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($editing)
            .accessibilityLabel("API 地址")
            .accessibilityIdentifier("apiURLField")
            .lineInputField(isFocused: editing, onDarkSurface: false, height: 58, cornerRadius: 19)
    }

    private var stylePickerRow: some View {
        Menu {
            ForEach(APIStyle.allCases) { s in
                Button { style = s } label: {
                    if style == s { Label(s.displayName, systemImage: "checkmark") }
                    else { Text(s.displayName) }
                }
            }
        } label: {
            LineRowLabel(title: "接口格式", value: style.displayName, showDropdownArrow: true)
        }
        .buttonStyle(LineListRowButtonStyle())
        .accessibilityIdentifier("apiStylePicker")
    }

    private func toggle(_ id: String) {
        if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
    }

    private func add() {
        guard !busy, !submitted, canAdd else { return }
        editing = false
        let value = draft
        do {
            let title = isCustom ? (value.name ?? kind.title) : kind.title
            let result = try store.addProvider(kind, configuration: value, key: key)
            submitted = true
            finish(result.activated ? "已添加 \(title)，现在用它翻译。" : "已添加 \(title)。要用它，点“换模型”。")
        } catch { self.error = error.localizedDescription; notice = nil }
    }

    private func stopConnection() {
        jobID = UUID(); job?.cancel(); job = nil; busy = false
    }

    private func fetchModels() {
        guard !busy else { return }
        let id = UUID(); jobID = id
        editing = false; busy = true; error = nil; notice = nil
        let value = draft, apiKey = key
        job = Task {
            defer { if jobID == id { busy = false } }
            do {
                let models = try await TranslationPipeline().client.models(configuration: value, apiKey: apiKey)
                try Task.checkCancellation()
                guard jobID == id else { return }
                fetched = models; showFetched = true
            } catch is CancellationError {} catch { if jobID == id { self.error = error.localizedDescription } }
        }
    }

    private func testConnection() {
        guard !busy else { return }
        let id = UUID(); jobID = id
        editing = false; busy = true; error = nil; notice = nil
        let value = draft, apiKey = key, base = store.settings
        job = Task {
            defer { if jobID == id { busy = false } }
            do {
                guard !value.model.isEmpty else { throw TranslationError.missingModel }
                let seconds = try await ConnectionCheck.run(settings: base, entryID: kind.rawValue,
                                                            configuration: value, apiKey: apiKey)
                guard jobID == id else { return }
                notice = String(format: "连接正常，用时 %.1f 秒。点“添加”保存。", seconds)
            } catch is CancellationError {} catch { if jobID == id { self.error = error.localizedDescription } }
        }
    }
}

/// Model ids returned by the service, with search.
struct FetchedModelPicker: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    var models: [String]
    var kept: Set<String> = []
    var choose: (String) -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var shown: [String] {
        query.isEmpty ? models : models.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        SplitCollapsiblePage(
            title: "选择模型",
            subtitle: "账户返回的 \(models.count) 个模型",
            preset: .standard,
            backIcon: "xmark",
            backAccessibilityLabel: "取消",
            backIdentifier: "closeFetchedModels",
            enableSwipeBack: false,
            onBack: { dismiss() }
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(theme.lowerSecondary)
                    TextField("搜索模型", text: $query)
                        .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                        .foregroundStyle(theme.lowerText)
                        .focused($searchFocused)
                }
                .lineInputField(isFocused: searchFocused, onDarkSurface: false, height: 54, cornerRadius: 18)

                LineCard {
                    if shown.isEmpty {
                        Text(query.isEmpty ? "服务没有返回可用模型" : "没有匹配的模型")
                            .scaledFont(size: 16, relativeTo: .subheadline, maxSize: 20)
                            .foregroundStyle(theme.lowerSecondary)
                            .padding(18)
                    } else {
                        ForEach(Array(shown.enumerated()), id: \.element) { idx, model in
                            Button { choose(model); dismiss() } label: {
                                LineRowLabel(title: model, value: kept.contains(model) ? "已添加" : nil)
                                    .opacity(kept.contains(model) ? 0.5 : 1)
                            }
                            .buttonStyle(LineListRowButtonStyle())
                            .disabled(kept.contains(model))
                            .accessibilityIdentifier("model-" + model)

                            if idx < shown.count - 1 { LineDivider() }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
    }
}

import SwiftUI

/// One provider: SplitCollapsiblePage + LineCard + LineConfirmSheet.
struct ProviderDetailView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore
    let entryID: String
    @State private var showCredentials = false
    @State private var showAddModel = false
    @State private var confirmDelete = false
    @State private var notice: String?
    @State private var error: String?

    private var kind: AIProvider { AIProvider.kind(of: entryID) }
    private var configuration: ProviderConfiguration { store.settings.configuration(for: entryID) }
    private var displayName: String { store.settings.displayName(for: entryID) }
    private var isActive: Bool { store.settings.activeID == entryID }
    private var hasKey: Bool { store.keyedIDs.contains(entryID) }
    private var host: String {
        let text = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return URLComponents(string: text)?.host ?? (text.isEmpty ? "未填写" : text)
    }

    var body: some View {
        SplitCollapsiblePage(
            title: displayName,
            subtitle: hasKey ? "\(store.settings.savedModels(for: entryID).count) 个模型 · 密钥已填写" : "尚未填写 API Key",
            preset: .standard,
            backIdentifier: "providerDetailBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }
                if let notice {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .scaledFont(size: 16, weight: .semibold, relativeTo: .subheadline, maxSize: 20)
                        .foregroundStyle(theme.lowerAccent)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("settingsNotice")
                }

                LineCard {
                    ProviderHeader(provider: kind, name: configuration.name, title: displayName,
                                   detail: kind == .custom ? host : kind.subtitle)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "密钥与地址")
                    LineCard {
                        Button { showCredentials = true } label: {
                            LineRowLabel(title: "API Key", value: hasKey ? "已填写" : "未填写", systemImage: "key", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("editCredentialsButton")

                        LineDivider()

                        Button { showCredentials = true } label: {
                            LineRowLabel(title: "API 地址", value: host, systemImage: "network", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("editAddressButton")
                    }
                    LineSectionFooter(text: kind == .custom ? "点一下修改名称、密钥或地址。" : kind.setupNote)
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "模型")
                    LineCard {
                        let models = store.settings.savedModels(for: entryID)
                        ForEach(Array(models.enumerated()), id: \.element.id) { _, model in
                            NavigationLink {
                                ModelDetailView(store: store, entryID: entryID, modelID: model.id)
                            } label: {
                                HStack {
                                    modelLabel(model)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(theme.lowerSecondary.opacity(0.6))
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .frame(minHeight: 58)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(LineListRowButtonStyle())
                            .accessibilityIdentifier("model-" + model.id)

                            LineDivider()
                        }

                        Button { showAddModel = true } label: {
                            LineRowLabel(title: "添加模型", systemImage: "plus.circle", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("addModelButton")
                    }
                    LineSectionFooter(text: "点开模型可改接口格式、思考强度，或设为正在用。")
                }

                LineCard {
                    Link(destination: kind.documentationURL) {
                        LineRowLabel(
                            title: kind == .custom ? "OpenAI 兼容接口说明" : "\(kind.title) 官方文档",
                            systemImage: "safari",
                            showChevron: true
                        )
                    }
                    .buttonStyle(LineListRowButtonStyle())
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineCard {
                        Button { confirmDelete = true } label: {
                            LineRowLabel(title: "删除这个供应商", systemImage: "trash", isDestructive: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .disabled(isActive)
                        .accessibilityIdentifier("deleteProviderButton")
                    }
                    if isActive {
                        LineSectionFooter(text: "正在用的供应商不能删除。先用“换模型”换到别的供应商。")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .sheet(isPresented: $showCredentials) {
            ProviderCredentialsEditor(store: store, entryID: entryID) {
                notice = $0; error = nil
                LineToastCenter.shared.show("已保存密钥与地址", systemImage: "checkmark")
            }.imageHandoffPresentation(editor: true)
        }
        .sheet(isPresented: $showAddModel) {
            AddModelView(store: store, entryID: entryID) {
                notice = $0; error = nil
                LineToastCenter.shared.show("已添加模型", systemImage: "checkmark")
            }.imageHandoffPresentation(editor: true)
        }
        .lineConfirmSheet(
            isPresented: $confirmDelete,
            title: "删除 \(displayName)？",
            message: "它的 API Key、地址和模型设置都会从本机移除，无法恢复。",
            cancelTitle: "先不删",
            confirmTitle: "删除",
            isDestructive: true,
            confirmIdentifier: "confirmDeleteProvider"
        ) {
            remove()
        }
        .onAppear { store.refreshKeys() }
    }

    private func modelLabel(_ model: SavedModel) -> some View {
        let preset = kind.models.first { $0.id == model.id }
        var parts: [String] = []
        if let preset { parts.append(preset.title + " · " + preset.detail) }
        parts.append(model.style.displayName)
        if let reasoning = model.reasoning { parts.append("思考" + reasoning.title) }
        return ModelLabel(id: model.id, detail: parts.joined(separator: " · "),
                          tag: store.settings.isInUse(model: model.id, of: entryID) ? "正在用" : nil)
    }

    private func remove() {
        do { try store.removeProvider(entryID); dismiss() }
        catch { self.error = error.localizedDescription; notice = nil }
    }
}

/// Edits a provider's key and address. Nothing changes until 保存.
struct ProviderCredentialsEditor: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore
    let entryID: String
    var onSaved: (String) -> Void
    @State private var name = ""
    @State private var key = ""
    @State private var baseURL = ""
    @State private var loaded = false
    @State private var error: String?
    @FocusState private var editing: Bool

    private var kind: AIProvider { AIProvider.kind(of: entryID) }
    private var saved: ProviderConfiguration { store.settings.configuration(for: entryID) }
    @State private var originalKey: String?
    private var changed: Bool {
        originalKey != nil && (key != originalKey || baseURL != saved.baseURL || name != (saved.name ?? ""))
    }

    var body: some View {
        SplitCollapsiblePage(
            title: "密钥与地址",
            subtitle: store.settings.displayName(for: entryID),
            preset: .standard,
            backIcon: "xmark",
            backAccessibilityLabel: "取消",
            backIdentifier: "cancelCredentialsButton",
            enableSwipeBack: false,
            onBack: { dismiss() }
        ) {
            Button("保存") { save() }
                .buttonStyle(LinePillButtonStyle(onDarkSurface: true, isSelected: changed, height: 46))
                .disabled(!changed)
                .accessibilityIdentifier("saveCredentialsButton")
        } content: { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }

                if kind == .custom {
                    VStack(alignment: .leading, spacing: 8) {
                        LineSectionHeader(title: "名称")
                        TextField("自定义 API", text: $name)
                            .scaledFont(size: 20, relativeTo: .body, maxSize: 25)
                            .foregroundStyle(theme.lowerText)
                            .autocorrectionDisabled()
                            .focused($editing)
                            .accessibilityIdentifier("providerNameField")
                            .lineInputField(isFocused: editing, onDarkSurface: false, height: 58, cornerRadius: 19)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "API Key")
                    APIKeyField(key: $key, focus: $editing)
                        .lineInputField(isFocused: editing, onDarkSurface: false, height: 58, cornerRadius: 19)
                    LineSectionFooter(text: "密钥只保存在本机钥匙串中。清空后保存会删除已存的密钥。")
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "API 地址")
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

                    if kind != .custom, baseURL != kind.defaultURL {
                        Button("恢复官方地址") { baseURL = kind.defaultURL }
                            .buttonStyle(LinePrimaryButtonStyle(height: 50, cornerRadius: 16, fontSize: 17, variant: .secondary, fullWidth: false))
                    }
                    LineSectionFooter(text: kind == .custom ? "服务商文档里的 API 地址，必须是 HTTPS。" : kind.setupNote)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { editing = false } }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            name = saved.name ?? ""; baseURL = saved.baseURL
            do {
                key = try store.keychain.read(account: entryID)
                originalKey = key
            } catch { self.error = error.localizedDescription }
        }
        .interactiveDismissDisabled(loaded && changed)
    }

    private func save() {
        editing = false
        var address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty { address = kind.defaultURL }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = store.settings
        value.updateConfiguration(for: entryID) {
            $0.baseURL = address
            if kind == .custom { $0.name = label.isEmpty ? nil : label }
        }
        do {
            _ = try APIClient.endpoint(configuration: value.configuration(for: entryID))
            guard let originalKey, try store.keychain.read(account: entryID) == originalKey else {
                throw TranslationError.credentialUnavailable
            }
            try store.save(value, keys: key == originalKey ? [:] : [entryID: key])
            onSaved("已保存。")
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Adds a model to a provider: a preset, one the account can use, or a typed id.
struct AddModelView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore
    let entryID: String
    var onAdded: (String) -> Void
    @State private var modelID = ""
    @State private var fetched: [String] = []
    @State private var showFetched = false
    @State private var selectedModel: String?
    @State private var submitted = false
    @State private var busy = false
    @State private var error: String?
    @State private var job: Task<Void, Never>?
    @State private var jobID: UUID?
    @FocusState private var editing: Bool

    private var kind: AIProvider { AIProvider.kind(of: entryID) }
    private var kept: Set<String> { Set(store.settings.savedModels(for: entryID).map(\.id)) }
    private var typed: String { modelID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var presets: [ModelPreset] { kind.models.filter { !kept.contains($0.id) } }

    var body: some View {
        SplitCollapsiblePage(
            title: "添加模型",
            subtitle: store.settings.displayName(for: entryID),
            preset: .standard,
            backIcon: "xmark",
            backAccessibilityLabel: "取消",
            backIdentifier: "cancelAddModel",
            enableSwipeBack: false,
            onBack: { dismiss() }
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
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

                if !presets.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        LineSectionHeader(title: "常用模型")
                        LineCard {
                            ForEach(Array(presets.enumerated()), id: \.element.id) { idx, preset in
                                Button { add(preset.id) } label: {
                                    HStack {
                                        ModelLabel(id: preset.id, detail: preset.title + " · " + preset.detail)
                                        Spacer()
                                        Image(systemName: "plus.circle.fill")
                                            .font(.system(size: 20))
                                            .foregroundStyle(theme.lowerAccent)
                                    }
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 12)
                                    .frame(minHeight: 58)
                                }
                                .buttonStyle(LineListRowButtonStyle())
                                .accessibilityIdentifier("model-" + preset.id)

                                if idx < presets.count - 1 { LineDivider() }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "手动填写")
                    TextField("模型 ID", text: $modelID)
                        .scaledFont(size: 20, relativeTo: .body, maxSize: 25)
                        .foregroundStyle(theme.lowerText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editing)
                        .accessibilityIdentifier("modelField")
                        .lineInputField(isFocused: editing, onDarkSurface: false, height: 58, cornerRadius: 19)

                    Button("添加这个模型") { add(typed) }
                        .buttonStyle(LinePrimaryButtonStyle(height: 56, cornerRadius: 18, fontSize: 18, variant: .primary))
                        .disabled(typed.isEmpty || kept.contains(typed) || busy)
                        .accessibilityIdentifier("addTypedModelButton")

                    LineSectionFooter(text: kept.contains(typed) ? "这个模型已经在列表里了。" : "照服务商文档里的模型 ID 填写。")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Button("获取可用模型") { fetchModels() }
                        .buttonStyle(LinePrimaryButtonStyle(height: 54, cornerRadius: 18, fontSize: 18, variant: .secondary))
                        .disabled(busy)
                        .accessibilityIdentifier("fetchModelsButton")
                    LineSectionFooter(text: "用已保存的密钥向服务商查询这个账户能用的模型。")
                }
            }
            .disabled(busy)
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { editing = false } }
        }
        .sheet(isPresented: $showFetched, onDismiss: {
            if let id = selectedModel { selectedModel = nil; add(id) }
        }) {
            FetchedModelPicker(models: fetched, kept: kept) { selectedModel = $0 }.imageHandoffPresentation()
        }
        .interactiveDismissDisabled(busy || !typed.isEmpty)
        .onDisappear { stopConnection() }
    }

    private func add(_ id: String) {
        editing = false
        guard !busy, !submitted, !id.isEmpty, !kept.contains(id) else { return }
        do {
            try store.change {
                $0.updateConfiguration(for: entryID) { configuration in
                    configuration.upsert(SavedModel(id: id, style: configuration.style), provider: kind)
                }
            }
            submitted = true
            onAdded("已添加 \(id)。")
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func stopConnection() {
        guard jobID != nil else { return }
        jobID = nil
        job?.cancel()
        job = nil
        busy = false
    }

    private func fetchModels() {
        guard !busy else { return }
        let id = UUID(); jobID = id
        editing = false; busy = true; error = nil
        let configuration = store.settings.configuration(for: entryID)
        job = Task {
            defer { if jobID == id { busy = false; job = nil; jobID = nil } }
            do {
                let apiKey = try store.keychain.read(account: entryID)
                let models = try await TranslationPipeline().client.models(configuration: configuration, apiKey: apiKey)
                try Task.checkCancellation()
                guard jobID == id else { return }
                fetched = models; showFetched = true
            } catch is CancellationError {} catch { if jobID == id { self.error = error.localizedDescription } }
        }
    }
}

/// One model: SplitCollapsiblePage + LineCard + LineConfirmSheet.
struct ModelDetailView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: SettingsStore
    let entryID: String
    let modelID: String
    @State private var advanced = true
    @State private var testing = false
    @State private var outcome: Outcome?
    @State private var job: Task<Void, Never>?
    @State private var jobID: UUID?
    @State private var confirmDelete = false
    @State private var error: String?

    private enum Outcome: Equatable {
        case passed(TimeInterval), failed(String)
    }

    private var kind: AIProvider { AIProvider.kind(of: entryID) }
    private var model: SavedModel? { store.settings.savedModels(for: entryID).first { $0.id == modelID } }
    private var inUse: Bool { store.settings.isInUse(model: modelID, of: entryID) }
    private var hasKey: Bool { store.keyedIDs.contains(entryID) }

    var body: some View {
        SplitCollapsiblePage(
            title: "模型",
            subtitle: "\(store.settings.displayName(for: entryID)) · \(modelID)",
            preset: .standard,
            backIdentifier: "modelDetailBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }

                LineCard {
                    ProviderHeader(provider: kind, name: store.settings.configurations[entryID]?.name,
                                   title: modelID, detail: store.settings.displayName(for: entryID))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "接口格式")
                    LineCard {
                        Menu {
                            ForEach(APIStyle.allCases) { s in
                                Button { style.wrappedValue = s } label: {
                                    if style.wrappedValue == s { Label(s.displayName, systemImage: "checkmark") }
                                    else { Text(s.displayName) }
                                }
                            }
                        } label: {
                            LineRowLabel(title: "接口格式", value: style.wrappedValue.displayName, showDropdownArrow: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("apiStylePicker")
                    }
                    LineSectionFooter(text: "照服务商文档里写的格式选；测试连接通了就对。")
                }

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
                            Menu {
                                Button { reasoning.wrappedValue = nil } label: {
                                    if reasoning.wrappedValue == nil { Label("自动", systemImage: "checkmark") }
                                    else { Text("自动") }
                                }
                                ForEach(kind.reasoningOptions) { opt in
                                    Button { reasoning.wrappedValue = opt } label: {
                                        if reasoning.wrappedValue == opt { Label(opt.title, systemImage: "checkmark") }
                                        else { Text(opt.title) }
                                    }
                                }
                            } label: {
                                LineRowLabel(title: "思考强度", value: reasoning.wrappedValue?.title ?? "自动", showDropdownArrow: true)
                            }
                            .buttonStyle(LineListRowButtonStyle())
                            .accessibilityIdentifier("reasoningPicker")
                        }
                    }
                    if advanced {
                        LineSectionFooter(text: kind.reasoningNote + "强度越高越慢、费用越高。")
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineCard {
                        Button { test() } label: {
                            HStack {
                                Text("测试连接")
                                    .scaledFont(size: 18, weight: .medium, relativeTo: .body, maxSize: 23)
                                    .foregroundStyle(theme.lowerAccent)
                                Spacer()
                                if testing { ProgressView() }
                            }
                            .padding(.horizontal, 18)
                            .frame(minHeight: 58)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .disabled(testing)
                        .accessibilityIdentifier("testConnectionButton")

                        if testing {
                            LineDivider()
                            Button { stopTesting() } label: {
                                LineRowLabel(title: "停止测试", isDestructive: true)
                            }
                            .buttonStyle(LineListRowButtonStyle())
                        }

                        LineDivider()
                        testStatus
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                    }
                    LineSectionFooter(text: "仅发送测试文字“Hello.”，不发送图片或历史。费用以供应商账单为准。")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Button { activate() } label: {
                        HStack(spacing: 8) {
                            if inUse { Image(systemName: "checkmark") }
                            Text(inUse ? "正在使用" : "设为正在用")
                        }
                    }
                    .buttonStyle(LinePrimaryButtonStyle(height: 58, cornerRadius: 20, fontSize: 19, variant: inUse ? .secondary : .primary))
                    .disabled(inUse || !hasKey)
                    .accessibilityIdentifier("setActiveModelButton")

                    if !hasKey {
                        LineSectionFooter(text: "这个供应商还没有填 API Key，填好后才能设为正在用。")
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    LineCard {
                        Button { confirmDelete = true } label: {
                            LineRowLabel(title: "删除这个模型", systemImage: "trash", isDestructive: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .disabled(inUse)
                        .accessibilityIdentifier("deleteModelButton")
                    }
                    if inUse {
                        LineSectionFooter(text: "正在用的模型不能删除，先换到别的模型。")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .lineConfirmSheet(
            isPresented: $confirmDelete,
            title: "删除 \(modelID)？",
            message: "只是从这个供应商的列表里移除，以后可以再添加。",
            cancelTitle: "先不删",
            confirmTitle: "删除",
            isDestructive: true,
            confirmIdentifier: "confirmDeleteModel"
        ) {
            remove()
        }
        .onAppear { store.refreshKeys() }
        .onDisappear { stopTesting() }
    }

    @ViewBuilder private var testStatus: some View {
        switch outcome {
        case .passed(let seconds):
            Label(String(format: "连接正常，用时 %.1f 秒", seconds), systemImage: "checkmark.circle.fill")
                .scaledFont(size: 16, weight: .semibold, relativeTo: .subheadline, maxSize: 20)
                .foregroundStyle(theme.lowerAccent)
                .accessibilityIdentifier("connectionResult")
        case .failed(let message):
            LineErrorView(
                message: message,
                providerName: store.settings.displayName(for: entryID),
                accessibilityID: "connectionResult"
            )
        case nil:
            Text(testing ? "正在等服务商回复…" : "还没有测试过")
                .scaledFont(size: 16, relativeTo: .subheadline, maxSize: 20)
                .foregroundStyle(theme.lowerSecondary)
                .accessibilityIdentifier("connectionResult")
        }
    }

    private var style: Binding<APIStyle> {
        Binding(get: { model?.style ?? .chatCompletions }, set: { value in update { $0.style = value } })
    }

    private var reasoning: Binding<ReasoningEffort?> {
        Binding(get: { model?.reasoning }, set: { value in update { $0.reasoning = value } })
    }

    private func update(_ change: (inout SavedModel) -> Void) {
        guard var item = model else { return }
        change(&item)
        guard item != model else { return }
        do {
            try store.change { $0.updateConfiguration(for: entryID) { $0.upsert(item, provider: kind) } }
            error = nil; outcome = nil
        } catch { self.error = error.localizedDescription }
    }

    private func activate() {
        do {
            try store.change { $0.activate(entryID, model: modelID) }
            error = nil
            LineToastCenter.shared.show("已设为正在用", systemImage: "checkmark")
        } catch { self.error = error.localizedDescription }
    }

    private func remove() {
        do {
            try store.change { $0.updateConfiguration(for: entryID) { $0.removeModel(modelID, provider: kind) } }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func stopTesting() {
        guard jobID != nil else { return }
        jobID = nil
        job?.cancel()
        job = nil
        testing = false
    }

    private func test() {
        guard !testing, let item = model else { return }
        let id = UUID(); jobID = id
        testing = true; outcome = nil; error = nil
        var configuration = store.settings.configuration(for: entryID)
        configuration.model = item.id; configuration.style = item.style; configuration.reasoning = item.reasoning
        let base = store.settings
        job = Task {
            defer { if id == jobID { testing = false; job = nil; jobID = nil } }
            do {
                let apiKey = try store.keychain.read(account: entryID)
                let seconds = try await ConnectionCheck.run(settings: base, entryID: entryID,
                                                            configuration: configuration, apiKey: apiKey)
                if id == jobID { outcome = .passed(seconds) }
            } catch is CancellationError {} catch { if id == jobID { outcome = .failed(error.localizedDescription) } }
        }
    }
}

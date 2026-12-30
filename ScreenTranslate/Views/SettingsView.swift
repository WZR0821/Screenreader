import SwiftUI

struct SettingsView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var dictionary = DictionaryService.shared
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject var stage = SplitStageCoordinator.shared
    @ObservedObject var store: SettingsStore

    // Every page here applies a change as soon as it is made.
    @State private var glossary = ""
    @State private var latestSpeed = SpeedLog.all().first
    @State private var notice: String?
    @State private var error: String?
    @State private var historyChange: HistoryChange?
    @State private var showHistoryConfirm = false
    @State private var cacheStats = TranslationCache.Statistics(count: 0, bytes: 0, hits: 0, misses: 0)
    @State private var ocrCacheStats = OCRCache.Statistics(count: 0, hits: 0, bytes: 0)
    @State private var pushLanguages = false
    @FocusState private var editing: Bool

    @State private var flowBottom: CGFloat?

    /// Disabling history and lowering its limit still require confirmation.
    private enum HistoryChange: Equatable {
        case disable, limit(Int)
    }

    private var resolvedAction: (module: AppModule, note: String?) {
        store.settings.actionModule(hasAIKey: hasAIKey)
    }

    private var actionNodeTitle: String {
        if store.settings.actionToChinese && store.settings.enabledLanguages.contains(.simplifiedChinese) { return "自动译中" }
        if store.settings.lastModule != nil { return "跟随翻译页" }
        switch resolvedAction.module {
        case .quick: return "快速"
        case .ai: return "AI 翻译"
        case .image: return "识图"
        }
    }

    private var engineNodeUsesModel: Bool {
        switch resolvedAction.module {
        case .quick: return false
        case .ai: return hasAIKey
        case .image: return store.settings.imageEngine == .ai && hasAIKey
        }
    }

    private var engineNodeTitle: String {
        engineNodeUsesModel ? store.settings.displayName(for: store.settings.activeID) : "系统翻译"
    }

    private var targetTitle: String {
        store.settings.target == .simplifiedChinese ? "简体中文" : store.settings.target.title
    }

    private var fixedChinese: Bool {
        store.settings.source == .automatic && store.settings.target == .simplifiedChinese && store.settings.keepChineseTarget
    }

    var body: some View {
        NavigationStack {
            SplitStageView(stage: stage, tab: .settings) { metrics in
                settingsUpper(metrics)
            } lower: { metrics in
                settingsLower(metrics)
            } overlay: { _ in EmptyView() }
            .navigationDestination(isPresented: $pushLanguages) {
                LanguagesSettingsView(store: store)
            }
            .onAppear {
                store.refreshKeys()
                updateSettingsLine(animated: false)
                consumePendingLanguagesJump()
            }
            .onChange(of: settingsLineY) { _, _ in
                updateSettingsLine(animated: false)
            }
            .onChange(of: router.openLanguagesInSettings) { _, open in
                if open { consumePendingLanguagesJump() }
            }
            .onChange(of: router.tab) { _, newTab in
                if newTab == .settings {
                    updateSettingsLine(animated: false)
                    consumePendingLanguagesJump()
                }
            }
            .lineToastHost(bottomOffset: 112)
        }
    }

    private func consumePendingLanguagesJump() {
        guard router.openLanguagesInSettings, router.tab == .settings else { return }
        router.openLanguagesInSettings = false
        pushLanguages = true
    }

    private var settingsLineY: CGFloat {
        let normal = SplitLineMetrics.settingsY(height: stage.screenSize.height, topInset: stage.topInset)
        guard let flowBottom else { return normal }
        // The two-point divider is centred on lineY. Leave 12pt above its top edge.
        return max(normal, SplitLineMetrics.settingsY(height: stage.screenSize.height, topInset: stage.topInset,
                                                     measuredBottom: flowBottom.rounded(.up) + 1))
    }

    private func updateSettingsLine(animated: Bool) {
        stage.setDesiredY(settingsLineY, for: .settings, activeTab: router.tab, animated: animated, duration: 0.35, reduceMotion: reduceMotion)
    }

    // Direct links use the same destinations as the rows below. The action
    // summary describes the app's preference, never the iPhone's actual binding.
    private func settingsUpper(_ metrics: SplitStageGeometry) -> some View {
        let compact = metrics.size.height <= 820
        let headerTop = metrics.headerTop
        return VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            // Keep the idle dictionary and settings titles on the same baseline.
            HStack(spacing: 12) {
                Text("设置")
                    .font(.system(size: 46, weight: .bold))
                    .tracking(-0.5)
                    .padding(.leading, 2)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Picker("外观", selection: setting(\.appearance)) {
                        ForEach(AppAppearance.allCases) { item in Text(item.title).tag(item) }
                    }
                } label: {
                    Label(store.settings.appearance.title, systemImage: "circle.lefthalf.filled")
                        .scaledFont(size: 14, weight: .medium, maxSize: 20)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(theme.upperControlFill, in: Capsule())
                        .frame(minHeight: 44)
                }
                .tint(theme.upperText)
                .accessibilityLabel("外观，" + store.settings.appearance.title)
                .accessibilityIdentifier("settingsAppearanceMenu")
            }
            .frame(minHeight: 44)
            .padding(.top, 9)

            NavigationLink { basicSettings } label: {
                HStack(spacing: 12) {
                    Text(store.settings.source.title)
                    HStack(spacing: -4) {
                        Circle().frame(width: 6, height: 6)
                        Rectangle().frame(height: 1.5)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(theme.scanLine)
                    .accessibilityHidden(true)
                    .frame(minWidth: 20, maxWidth: .infinity)
                    .layoutPriority(-1)
                    Text(targetTitle)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.upperSecondary)
                }
                .scaledFont(size: compact ? 21 : 23, weight: .semibold, relativeTo: .title3, maxSize: 29)
                .lineLimit(1).minimumScaleFactor(0.72)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(store.settings.source.title)译成\(targetTitle)，翻译偏好")
            .accessibilityIdentifier("settingsFlowNode-target")

            NavigationLink { ShortcutGuideContent() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "button.programmable").accessibilityHidden(true)
                    Text("操作按钮").foregroundStyle(theme.upperSecondary)
                    Text(actionNodeTitle + " · " + engineNodeTitle)
                        .fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(theme.upperSecondary)
                }
                .scaledFont(size: 14, relativeTo: .callout, maxSize: 20)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看操作按钮的安装与绑定方法")
            .accessibilityIdentifier("settingsFlowNode-action")
        }
        .foregroundStyle(theme.upperText)
        .padding(.horizontal, 20)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            headerTop + proxy.size.height
        } action: { flowBottom = $0 }
        .frame(width: metrics.size.width, height: max(0, metrics.lineY), alignment: .topLeading)
        .offset(y: headerTop)
    }

    // MARK: - Lower Half

    @ScaledMetric(relativeTo: .footnote) private var sectionSize: CGFloat = 13.5
    @ScaledMetric(relativeTo: .footnote) private var creditSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption) private var versionSize: CGFloat = 12.5

    private func settingsLower(_ metrics: SplitStageGeometry) -> some View {
        // TabView keeps the departing page alive. The destination can be
        // another tab, so its divider must never decide our row heights or
        // swap our static stack for a scroll view during a quick reversal.
        let lowerHeight = max(0, metrics.size.height - settingsLineY)
        let bottom = max(metrics.bottomInset, metrics.size.height >= 760 ? 84 : 20)
        let usableHeight = max(0, lowerHeight - bottom)
        let compact = usableHeight < 550
        // On compact phones keep all nine 44pt hit areas by putting the
        // two short credit strings beside each other when they fit.
        let inlineCredit = usableHeight < 510 && metrics.size.width >= 360 && typeSize <= .large
        let titleTop: CGFloat = inlineCredit ? 2 : (compact ? 3 : 7)
        let titleBottom: CGFloat = compact ? 1 : 3
        // The three headers and footer scale with Dynamic Type, the separators don't.
        func textHeight(_ points: CGFloat) -> CGFloat { ceil(UIFont.systemFont(ofSize: points).lineHeight) }
        let titles = 3 * (titleTop + titleBottom + textHeight(min(sectionSize, 22)))
        let credits = textHeight(min(creditSize, 24))
            + (inlineCredit ? 5 : textHeight(min(versionSize, 22)) + (compact ? 8 : 11))
        let available = usableHeight - titles - credits - 6 * 0.7 - 4
        let needsScroll = metrics.size.height < 760 || typeSize.isAccessibilitySize || available < 9 * 44
        let rowHeight: CGFloat = needsScroll ? 58 : min(58, (available / 9).rounded(.down))

        let content = VStack(alignment: .leading, spacing: 0) {
            sectionLabel("翻译与阅读", top: titleTop, bottom: titleBottom)
            settingsCard {
                settingsRow("操作按钮", value: store.settings.actionToChinese && store.settings.enabledLanguages.contains(.simplifiedChinese) ? "自动识别 → 简体中文" : resolvedAction.module.title, icon: "button.programmable", id: "fullScreenShortcutLink", height: rowHeight) {
                    ShortcutGuideContent()
                }
                rowSeparator
                settingsRow("翻译偏好", value: fixedChinese ? "固定为简体中文" : "\(store.settings.source.title) → \(store.settings.target.title)", icon: "bubble.left", id: "basicSettingsLink", height: rowHeight) {
                    basicSettings
                }
                rowSeparator
                settingsRow("语言", value: "已开启 \(store.settings.enabledLanguages.count) 种", icon: "globe", id: "languagesSettingsLink", height: rowHeight) {
                    LanguagesSettingsView(store: store)
                }
                rowSeparator
                settingsRow("外观与阅读", value: store.settings.appearance.title, icon: "textformat.size", id: "displaySettingsLink", height: rowHeight) {
                    displaySettings
                }
            }

            sectionLabel("AI 配置", top: titleTop, bottom: titleBottom)
            settingsCard {
                settingsRow("AI 大模型", value: store.settings.displayName(for: store.settings.activeID), icon: "sparkles", id: "apiSettingsLink", height: rowHeight) {
                    AIModelsView(store: store)
                }
                rowSeparator
                settingsRow("模式提示词", value: store.settings.modePrompts.isEmpty ? "默认" : "已自定义", icon: "doc.text", id: "promptSettingsLink", height: rowHeight) {
                    PromptSettingsView(store: store)
                }
            }

            sectionLabel("数据与帮助", top: titleTop, bottom: titleBottom)
            settingsCard {
                settingsRow("缓存与记录", value: store.settings.saveRecentResult ? "\(store.history.count) 条" : "已关闭", icon: "clock", id: "dataSettingsLink", height: rowHeight) {
                    dataSettings
                }
                rowSeparator
                settingsRow("词典", value: "收藏 \(dictionary.wordbook.count) 个", icon: "book", id: "dictionarySettingsLink", height: rowHeight) {
                    DictionarySettingsView(store: store)
                }
                rowSeparator
                settingsRow("使用说明", icon: "questionmark.circle", id: "usageGuideLink", height: rowHeight) {
                    UsageGuideView()
                }
            }

            credit(compact: compact, inline: inlineCredit)
        }
        .padding(.horizontal, 16)
        .transaction { transaction in
            // Animate the pane and its clip as one unit. Don't independently
            // move row labels, icons or credits as the tab bar settles.
            if stage.tabMotion != nil || router.tab != .settings { transaction.animation = nil }
        }
        return Group {
            if needsScroll {
                ScrollView(showsIndicators: false) {
                    content.padding(.bottom, bottom + 18)
                }
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityIdentifier("settingsAccessibleScroll")
            } else {
                // Slide a stable layout behind the divider without compressing
                // the last rows or the version as the visible pane changes.
                content
                    .frame(maxWidth: .infinity, alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("settingsAccessibleScroll")
            }
        }
    }

    private func sectionLabel(_ title: String, top: CGFloat, bottom: CGFloat) -> some View {
        Text(title)
            .scaledFont(size: 13.5, weight: .semibold, relativeTo: .footnote, maxSize: 22)
            .foregroundStyle(theme.lowerSecondary)
            .padding(.horizontal, 4)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .accessibilityAddTraits(.isHeader)
    }

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var rowSeparator: some View {
        Rectangle()
            .fill(theme.lowerSeparator)
            .frame(height: 0.7)
            .padding(.leading, 58)
    }

    private func credit(compact: Bool, inline: Bool) -> some View {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let versionLine = buildNumber.isEmpty
            ? "读屏 · Screenreader  \(shortVersion)"
            : "读屏 · Screenreader  \(shortVersion)（\(buildNumber)）"

        let layout = inline ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 1))
        return layout {
            Text("Jerry Wong")
                .scaledFont(size: 14, weight: .semibold, relativeTo: .footnote, maxSize: 24)
                .foregroundStyle(theme.lowerText)
                .accessibilityIdentifier("developerCredit")
                .reportLayoutFrame("developerCredit")
            Text(versionLine)
                .scaledFont(size: 12.5, relativeTo: .caption, maxSize: 22)
                .foregroundStyle(theme.lowerSecondary)
                .accessibilityIdentifier("appVersionLabel")
                .reportLayoutFrame("appVersionLabel")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, inline ? 3 : (compact ? 5 : 8))
        .padding(.bottom, 2)
    }

    private func settingsRow<Destination: View>(
        _ title: String,
        value: String? = nil,
        icon: String,
        id: String,
        height: CGFloat,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        let textLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))

        return NavigationLink(destination: destination()) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(theme.lowerAccent)
                    .frame(width: 30, height: 30)
                    .background(theme.lowerAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)

                textLayout {
                    Text(title)
                        .scaledFont(size: 18, relativeTo: .body, maxSize: 26)
                        .foregroundStyle(theme.lowerText)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .layoutPriority(1)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                    if let value {
                        Text(value)
                            .scaledFont(size: 16, relativeTo: .callout, maxSize: 22)
                            .foregroundStyle(theme.lowerSecondary)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.lowerSecondary.opacity(0.65))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, typeSize.isAccessibilitySize ? 8 : 0)
            .frame(minHeight: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsCompactRowPressStyle())
        .accessibilityIdentifier(id)
        .reportLayoutFrame(id)
    }

    // MARK: - Subpage: 外观与阅读

    private var displaySettings: some View {
        SplitCollapsiblePage(
            title: "外观与阅读",
            subtitle: "\(store.settings.appearance.title) · \(store.settings.accentTheme.title) · \(store.settings.reader.font.title)",
            preset: .standard,
            backIdentifier: "displaySettingsBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 14) {
                LineCard {
                    NavigationLink { ReaderSettingsView(store: store) } label: {
                        LineRowLabel(
                            title: "译文显示",
                            value: "\(store.settings.reader.font.title) · \(Int(store.settings.reader.fontSize)) 点",
                            systemImage: "textformat.size",
                            showChevron: true
                        )
                    }
                    .buttonStyle(LineListRowButtonStyle())
                    .accessibilityIdentifier("readerSettingsLink")

                    LineDivider()

                    NavigationLink { AppearanceSettingsView(store: store) } label: {
                        LineRowLabel(
                            title: "外观与颜色",
                            value: "\(store.settings.appearance.title) · \(store.settings.accentTheme.title)",
                            systemImage: "paintpalette",
                            showChevron: true
                        )
                    }
                    .buttonStyle(LineListRowButtonStyle())
                    .accessibilityIdentifier("appearanceSettingsLink")

                    LineDivider()

                    NavigationLink { DictionaryTextSizeSettingsView() } label: {
                        LineRowLabel(
                            title: "词典字号",
                            value: DictionaryTextStep.title(store.settings.dictionaryTextStep),
                            systemImage: "character.book.closed",
                            showChevron: true
                        )
                    }
                    .buttonStyle(LineListRowButtonStyle())
                    .accessibilityIdentifier("dictionaryTextSizeSettingsLink")
                }

                LineSectionFooter(text: "译文显示可调整字体、字号、间距和日语注音；外观与颜色可选择深浅色和主题色；词典字号只改变词典里的文字。")
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
    }

    // MARK: - Subpage: 缓存与记录 (2.3 #7: proportional bar + 28pt numbers)

    private var dataSettings: some View {
        let totalItems = cacheStats.count + ocrCacheStats.count + store.history.count
        let subtitle = store.settings.saveRecentResult
            ? "译文 \(cacheStats.count) · 识字 \(ocrCacheStats.count) · 记录 \(store.history.count) 条"
            : "译文 \(cacheStats.count) · 识字 \(ocrCacheStats.count) · 记录已关闭"

        return SplitCollapsiblePage(
            title: "缓存与记录",
            subtitle: subtitle,
            preset: .standard,
            backIdentifier: "dataSettingsBack",
            // This page has no bottom action row. Keep Undo below the
            // storage note in the scroll view's existing bottom margin.
            toastBottomOffset: store.clearingHistory ? 20 : 112
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }
                if let issue = store.storageWarning {
                    ErrorBanner(
                        message: issue,
                        actions: store.historyUnavailable ? [
                            LineErrorAction(title: "重读翻译记录", isPrimary: true) { store.refreshRecent() }
                        ] : []
                    )
                }

                // 2.3 #7: Proportional storage overview bar with 28pt numbers
                LineCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            storageMetric(title: "译文缓存", count: cacheStats.count, detail: "\(cacheStats.bytes / 1024) KB", color: theme.upperBackground)
                            storageMetric(title: "识字缓存", count: ocrCacheStats.count, detail: "\(ocrCacheStats.bytes / 1024) KB", color: theme.scanLine)
                            storageMetric(title: "翻译记录", count: store.history.count, detail: "上限 \(store.settings.historyLimit)", color: theme.lowerSecondary)
                        }

                        GeometryReader { geo in
                            let w = max(1, geo.size.width)
                            if totalItems == 0 {
                                Capsule()
                                    .fill(theme.lowerSeparator)
                            } else {
                                let tShare = CGFloat(cacheStats.count) / CGFloat(totalItems)
                                let oShare = CGFloat(ocrCacheStats.count) / CGFloat(totalItems)
                                let hShare = CGFloat(store.history.count) / CGFloat(totalItems)
                                HStack(spacing: 2) {
                                    if cacheStats.count > 0 {
                                        Rectangle().fill(theme.upperBackground).frame(width: max(8, w * tShare - 2))
                                    }
                                    if ocrCacheStats.count > 0 {
                                        Rectangle().fill(theme.scanLine).frame(width: max(8, w * oShare - 2))
                                    }
                                    if store.history.count > 0 {
                                        Rectangle().fill(theme.lowerSecondary).frame(width: max(8, w * hShare - 2))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .clipShape(Capsule())
                            }
                        }
                        .frame(height: 12)

                        Text("本次复用：译文 \(cacheStats.hits) 次 · 识字 \(ocrCacheStats.hits) 次")
                            .scaledFont(size: 15, relativeTo: .footnote, maxSize: 19)
                            .foregroundStyle(theme.lowerSecondary)
                    }
                    .padding(18)
                }

                // 翻译速度
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "翻译速度")
                    LineCard {
                        LineToggleRow(
                            title: "复用近期译文与识字",
                            subtitle: "相同条件下可复用 20 分钟",
                            isOn: Binding(get: { store.settings.cacheTranslations }, set: { on in
                                guard apply({ $0.cacheTranslations = on }), !on else { return }
                                Task { await TranslationPipeline.clearCaches(); await refreshCacheStats() }
                            }),
                            identifier: "translationCacheToggle"
                        )
                        LineDivider()
                        Button {
                            Task {
                                await TranslationPipeline.clearCaches()
                                await refreshCacheStats()
                                LineToastCenter.shared.show("临时缓存已清除", systemImage: "checkmark")
                            }
                        } label: {
                            LineRowLabel(title: "清除临时缓存", systemImage: "trash")
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("clearTranslationCache")
                    }
                    LineSectionFooter(text: "关闭或清除只移除内存中的译文和识字结果，保留历史、收藏和密钥。")
                }

                // 速度记录
                VStack(alignment: .leading, spacing: 8) {
                    LineCard {
                        NavigationLink { SpeedLogView() } label: {
                            LineRowLabel(title: "速度记录", value: speedLogSummary, systemImage: "gauge.with.dots.needle.33percent", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("speedLogLink")
                    }
                    LineSectionFooter(text: "速度记录按阶段计时。翻译诊断只记请求次数、耗时和错误类别，两者可分别清除。")
                }

                // 翻译记录
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "翻译记录 · 已保存 \(store.history.count) 条")
                    LineCard {
                        LineToggleRow(
                            title: "保存翻译记录",
                            isOn: Binding(get: { store.settings.saveRecentResult }, set: { on in
                                if !on && store.storedHistoryCount > 0 { presentHistoryConfirm(.disable) }
                                else { apply { $0.saveRecentResult = on } }
                            }),
                            identifier: "saveRecentToggle"
                        )
                        LineDivider()
                        VStack(alignment: .leading, spacing: 10) {
                            Text("保留条数")
                                .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                                .foregroundStyle(theme.lowerText)
                            LineSegmentedControl(
                                options: [10, 30, 100],
                                selection: Binding(get: { store.settings.historyLimit }, set: { limit in
                                    if limit < store.settings.historyLimit { presentHistoryConfirm(.limit(limit)) }
                                    else { apply { $0.historyLimit = limit } }
                                }),
                                title: { "\($0) 条" },
                                accessibilityID: "historyLimitPicker"
                            )
                            .disabled(!store.settings.saveRecentResult || store.clearingHistory)
                            .opacity(store.settings.saveRecentResult ? 1 : 0.45)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)

                        LineDivider()

                        Button {
                            error = nil
                            LineToastCenter.shared.clearHistory(in: store)
                        } label: {
                            LineRowLabel(title: "清空翻译记录", systemImage: "trash", isDestructive: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .disabled(store.history.isEmpty)
                        .accessibilityIdentifier("clearAllRecentRecords")
                    }
                    LineSectionFooter(text: "文字仅保存在本机，不保存截图。达到上限时移除最早的记录。")
                        .accessibilityIdentifier("historyStorageNotice")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .lineConfirmSheet(
            isPresented: $showHistoryConfirm,
            title: historyChangeTitle,
            message: historyChange.map(historyChangeMessage) ?? "",
            cancelTitle: "先不清",
            confirmTitle: historyChangeConfirmTitle,
            isDestructive: true,
            confirmIdentifier: "confirmHistoryChange"
        ) {
            if let change = historyChange {
                performHistoryChange(change)
            }
            historyChange = nil
        }
        .onChange(of: showHistoryConfirm) { _, presented in
            if !presented { historyChange = nil }
        }
        .onAppear { notice = nil; error = nil; latestSpeed = SpeedLog.all().first }
        .onReceive(NotificationCenter.default.publisher(for: SpeedLog.changed).receive(on: RunLoop.main)) { _ in
            latestSpeed = SpeedLog.all().first
        }
        .task { await refreshCacheStats() }
    }

    private func storageMetric(title: String, count: Int, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .scaledFont(size: 14, relativeTo: .footnote, maxSize: 18)
                    .foregroundStyle(theme.lowerSecondary)
                    .lineLimit(1)
            }
            Text("\(count)")
                .scaledFont(size: 28, weight: .bold, relativeTo: .title2, maxSize: 34)
                .monospacedDigit()
                .foregroundStyle(theme.lowerText)
            Text(detail)
                .scaledFont(size: 13, relativeTo: .caption, maxSize: 17)
                .foregroundStyle(theme.lowerSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func presentHistoryConfirm(_ change: HistoryChange) {
        historyChange = change
        showHistoryConfirm = true
    }

    private func performHistoryChange(_ change: HistoryChange) {
        switch change {
        case .disable:
            if apply({ $0.saveRecentResult = false }) {
                LineToastCenter.shared.show("已关闭翻译记录", systemImage: "checkmark")
            }
        case .limit(let limit):
            apply { $0.historyLimit = limit }
        }
    }

    private var historyChangeTitle: String {
        switch historyChange {
        case .disable: return "关闭翻译记录？"
        case .limit(let limit): return "只保留最近 \(limit) 条？"
        case nil: return ""
        }
    }

    private var historyChangeConfirmTitle: String {
        switch historyChange {
        case .disable: return "关闭并清空"
        case .limit(let limit): return store.history.count > limit ? "删除较早的 \(store.history.count - limit) 条" : "确认调整"
        case nil: return ""
        }
    }

    private func historyChangeMessage(_ change: HistoryChange) -> String {
        let count = store.storedHistoryCount
        switch change {
        case .disable: return "关闭后不再保存新的翻译，已保存的 \(count) 条记录也会被删掉。"
        case .limit(let limit): return count > limit ? "较早的 \(count - limit) 条记录会被删掉，无法恢复。" : "现有记录都将保留，超过新上限时才会移除最早的记录。"
        }
    }

    // MARK: - Subpage: 翻译偏好

    private var basicSettings: some View {
        let enabled = store.settings.enabledLanguages
        return SplitCollapsiblePage(
            title: "翻译偏好",
            subtitle: "\(store.settings.source.title) → \(store.settings.target.title) · \(resolvedAction.module.title)",
            preset: .standard,
            backIdentifier: "basicSettingsBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let error { ErrorBanner(message: error) }

                // 语言
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "语言")
                    LineCard {
                        Menu {
                            ForEach(SourceLanguage.allCases.filter { $0 == .automatic || $0 == store.settings.source || $0.targetLanguage.map(enabled.contains) == true }) { lang in
                                Button {
                                    setting(\.source).wrappedValue = lang
                                } label: {
                                    if store.settings.source == lang { Label(lang.title, systemImage: "checkmark") }
                                    else { Text(lang.title) }
                                }
                            }
                        } label: {
                            LineRowLabel(title: "原文语言", value: store.settings.source.title, showDropdownArrow: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("settingsSourceLanguagePicker")

                        LineDivider()

                        Menu {
                            ForEach(TargetLanguage.allCases.filter { enabled.contains($0) || $0 == store.settings.target }) { lang in
                                Button {
                                    setting(\.target).wrappedValue = lang
                                } label: {
                                    if store.settings.target == lang { Label(lang.title, systemImage: "checkmark") }
                                    else { Text(lang.title) }
                                }
                            }
                        } label: {
                            LineRowLabel(title: "目标语言", value: store.settings.target.title, showDropdownArrow: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("settingsTargetLanguagePicker")

                        LineDivider()

                        if store.settings.source == .automatic && store.settings.target == .simplifiedChinese {
                            LineToggleRow(title: "固定译成简体中文",
                                subtitle: "日语和英语分别翻译。开启后，全中文页面也保留原文。",
                                isOn: setting(\.keepChineseTarget), identifier: "fixedChineseTarget")
                            LineDivider()
                        }

                        NavigationLink { LanguagePriorityView(store: store) } label: {
                            LineRowLabel(
                                title: "语言优先级",
                                value: fixedChinese ? "已固定中文" : store.settings.smartTarget
                                    ? store.settings.languagePriority.map(\.title).joined(separator: " › ")
                                    : "关闭",
                                showChevron: true
                            )
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("languagePriorityLink")

                        LineDivider()

                        NavigationLink { LanguagesSettingsView(store: store) } label: {
                            LineRowLabel(title: "开启的语言", value: enabled.map(\.title).joined(separator: "、"), showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("languagesLink")
                    }
                    LineSectionFooter(text: fixedChinese ? "切换到其他目标语言后，仍沿用原来的语言优先级。" : "自动识别到原文已经是目标语言时，按语言优先级改译成另一种语言。")
                }

                // 模块
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "模块")
                    LineCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("当前模块")
                                .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                                .foregroundStyle(theme.lowerText)
                            LineSegmentedControl(
                                options: AppModule.allCases,
                                selection: currentModule,
                                title: { $0.title },
                                accessibilityID: "defaultModulePicker"
                            )
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)

                        LineDivider()

                        LineRowLabel(title: "操作按钮", value: actionButtonSummary)
                            .accessibilityIdentifier("actionButtonFollowsSummary")
                    }
                    LineSectionFooter(text: "操作按钮跟随翻译模块。截图翻译方向可在“设置 → 操作按钮”单独选择。")
                }

                // 操作按钮选项
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "操作按钮")
                    LineCard {
                        LineToggleRow(title: "AI 每次运行时选择排版", isOn: setting(\.askModeInShortcuts), identifier: "askModeInShortcutsToggle")
                        LineDivider()
                        LineToggleRow(title: "全文窗口附带原图直译", isOn: setting(\.imageOverlay), identifier: "imageOverlayToggle")
                    }
                }

                // 快速
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "快速")
                    LineCard {
                        NavigationLink {
                            LanguagePacksView(source: store.settings.source, target: store.settings.target, languages: enabled)
                        } label: {
                            LineRowLabel(title: "本机语言包", systemImage: "arrow.down.circle", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("languagePacksLink")
                    }
                    LineSectionFooter(text: "快速用苹果的系统翻译，在本机翻译、不联网，边输边出。")
                }

                // AI
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "AI")
                    LineCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("排版精细度")
                                .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                                .foregroundStyle(theme.lowerText)
                            LineSegmentedControl(
                                options: AILayoutPreference.allCases,
                                selection: setting(\.aiLayout),
                                title: { $0.title },
                                accessibilityID: "aiLayoutPicker"
                            )
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)

                        LineDivider()

                        Menu {
                            ForEach(TranslationTone.allCases) { tone in
                                Button {
                                    setting(\.tone).wrappedValue = tone
                                } label: {
                                    if store.settings.tone == tone { Label(tone.title, systemImage: "checkmark") }
                                    else { Text(tone.title) }
                                }
                            }
                        } label: {
                            LineRowLabel(title: "表达风格", value: store.settings.tone.title, showDropdownArrow: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("tonePicker")

                        LineDivider()

                        LineToggleRow(title: "识字不清时看图校对", isOn: setting(\.visualProofread), identifier: "visualProofreadToggle")
                        LineDivider()
                        LineToggleRow(title: "过滤屏幕控件", isOn: setting(\.cleanScreenText), identifier: "cleanScreenTextToggle")
                    }
                    LineSectionFooter(text: "自动：有表格、价格或多段正文时用精细排版，聊天和短句用简洁排版。")
                }

                // 识图
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "识图")
                    LineCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("翻译引擎")
                                .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                                .foregroundStyle(theme.lowerText)
                            LineSegmentedControl(
                                options: ImageEngine.allCases,
                                selection: setting(\.imageEngine),
                                title: { $0.title },
                                accessibilityID: "imageEnginePicker"
                            )
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                    }
                }

                // 术语表
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "术语表")
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("例如：checkout → payment", text: $glossary, axis: .vertical)
                            .scaledFont(size: 18, relativeTo: .body, maxSize: 24)
                            .foregroundStyle(theme.lowerText)
                            .lineLimit(3...7)
                            .focused($editing)
                            .padding(.vertical, 12)
                            .accessibilityIdentifier("glossaryField")
                    }
                    .lineInputField(isFocused: editing, onDarkSurface: false, height: 96, cornerRadius: 18, multiline: true)

                    HStack {
                        Text("\(glossary.count) / 4000 字符")
                            .scaledFont(size: 14, relativeTo: .caption, maxSize: 18)
                            .monospacedDigit()
                            .foregroundStyle(glossary.count > 4_000 ? Color.red : theme.lowerSecondary)
                        Spacer()
                        if editing {
                            Button("完成") { editing = false }
                                .scaledFont(size: 15, weight: .semibold, relativeTo: .footnote, maxSize: 19)
                                .foregroundStyle(theme.lowerAccent)
                        }
                    }
                    .padding(.horizontal, 4)

                    LineSectionFooter(text: "AI 和识图使用。收起键盘或离开本页时自动保存。")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .onChange(of: editing) { _, focused in if !focused { commitGlossary() } }
        .onAppear { glossary = store.settings.glossary; notice = nil; error = nil }
        .onDisappear { if glossary.count <= 4_000 { commitGlossary() } }
    }

    private var speedLogSummary: String {
        guard let latest = latestSpeed else { return "暂无" }
        return "上次 \(SpeedRecord.format(latest.total))"
    }

    private var hasAIKey: Bool { store.keyedIDs.contains(store.settings.activeID) }

    private var currentModule: Binding<AppModule> {
        Binding(get: { store.settings.openingModule(hasAIKey: hasAIKey) },
                set: { value in apply { $0.lastModule = value } })
    }

    private var actionButtonSummary: String {
        let action = store.settings.actionModule(hasAIKey: hasAIKey)
        return action.note == nil ? action.module.title : "快速（AI 还没设置）"
    }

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

private struct SettingsCompactRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration)
    }

    private struct BodyView: View {
        @Environment(\.appTheme) private var theme
        @Environment(\.readerReduceMotion) private var reduceMotion
        let configuration: Configuration

        var body: some View {
            configuration.label
                .background(configuration.isPressed ? theme.lowerSeparator.opacity(0.45) : Color.clear)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(theme.scanLine)
                        .frame(width: 3)
                        .padding(.vertical, 6)
                        .scaleEffect(x: 1, y: configuration.isPressed ? 1 : 0.15, anchor: .center)
                        .opacity(configuration.isPressed ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isPressed)
        }
    }
}

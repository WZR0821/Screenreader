import SwiftUI

/// 2.3 #6: 设置 › 操作按钮 — SplitCollapsiblePage + 3-step visual flow
/// ("按一下 → 识别屏幕 → 弹出译文") + concise max-2-line summaries with collapsible "了解更多".
struct ShortcutGuideContent: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @ObservedObject var store: SettingsStore = .shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationsDenied = false
    @State private var bannersAllowed = true
    @State private var saveError: String?
    @State private var expandedMore: Set<String> = []
    @State private var expandedFAQ: Set<String> = []

    // A re-signer can omit extensions. Show only routes present in this install.
    private let hasProvider = Bundle.main.url(forResource: "TranslateProvider", withExtension: "appex", subdirectory: "Extensions") != nil
    private let hasShare = Bundle.main.url(forResource: "TranslateShare", withExtension: "appex", subdirectory: "PlugIns") != nil

    private struct Card: Identifiable {
        let id: String
        let file: String
        let title: String
        let icon: String
        let summary: String
    }

    private let cards = [
        Card(id: "importFullShortcut", file: "读屏全文", title: "读屏全文 · AI", icon: "sparkles",
             summary: "总是用 AI 翻译，在系统窗口里看全文。"),
        Card(id: "importQuickShortcut", file: "读屏快速", title: "读屏快速 · 系统翻译", icon: "bolt",
             summary: "总是在本机识字，用系统翻译，不花额度。"),
        Card(id: "importImageShortcut", file: "读屏识图", title: "读屏识图 · 原图上看", icon: "photo.on.rectangle.angled",
             summary: "总是打开识图页，译文盖在原文位置上。")
    ]

    private var action: (module: AppModule, note: String?) {
        store.settings.actionModule(hasAIKey: store.activeKeyConfigured)
    }

    private var actionDirectionNote: String {
        guard store.settings.enabledLanguages.contains(.simplifiedChinese) else {
            return "请先在“设置 → 语言”开启简体中文。当前跟随翻译页。"
        }
        if store.settings.actionToChinese {
            return "截图和“读屏文字”自动识别 → 简体中文。日英混排分别翻译，已有中文保留原文。App 内仍用你选的语言。"
        }
        return "跟随翻译页，当前为\(store.settings.source.title) → \(store.settings.target.title)，使用翻译页的语言优先级。"
    }

    private var behavior: String {
        switch action.module {
        case .quick: return "快速 · 当前应用上方弹窗"
        case .ai: return "AI · 当前应用上方弹窗"
        case .image: return "识图 · 打开原图页"
        }
    }

    var body: some View {
        SplitCollapsiblePage(
            title: "操作按钮",
            subtitle: behavior,
            preset: .standard,
            backIdentifier: "shortcutGuideBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                // 2.3 #6: Three-step flow banner ("按一下 → 识别屏幕 → 弹出译文")
                threeStepBanner

                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "操作按钮翻译方向")
                    LineCard {
                        LineToggleRow(title: "操作按钮固定译成简体中文",
                            subtitle: actionDirectionNote,
                            isOn: Binding(get: {
                                store.settings.actionToChinese && store.settings.enabledLanguages.contains(.simplifiedChinese)
                            }, set: { value in
                                do { try store.change { $0.actionToChinese = value } }
                                catch { saveError = error.localizedDescription }
                            }), identifier: "actionToChineseToggle")
                            .disabled(!store.settings.enabledLanguages.contains(.simplifiedChinese))
                    }
                }

                // 推荐入口
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: isIOS26 ? "推荐入口" : "当前模块")
                    LineCard {
                        if #available(iOS 26, *), let file = Bundle.main.url(forResource: "读屏弹窗", withExtension: "shortcut") {
                            ShareLink(item: file) {
                                LineRowLabel(title: "安装“读屏弹窗” · 推荐", systemImage: "rectangle.on.rectangle", showChevron: true)
                            }
                            .buttonStyle(LineListRowButtonStyle())
                            .accessibilityIdentifier("importCardShortcut")
                            LineDivider()
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("翻译模块跟随翻译页")
                                .scaledFont(size: 14, relativeTo: .caption, maxSize: 18)
                                .foregroundStyle(theme.lowerSecondary)
                            Text(isIOS26 ? behavior : action.module.title)
                                .scaledFont(size: 19, weight: .semibold, relativeTo: .headline, maxSize: 24)
                                .foregroundStyle(theme.lowerText)
                            if let note = action.note {
                                Text(note)
                                    .scaledFont(size: 14, relativeTo: .caption, maxSize: 18)
                                    .foregroundStyle(theme.lowerSecondary)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("actionButtonCurrentModule")
                    }
                    if isIOS26 {
                        conciseFooter(
                            id: "recommended",
                            brief: "已绑定“读屏弹窗”可继续使用，快速缺包时点“查看详情”即可准备。",
                            more: "识图会直接打开本次截图。实际操作按钮绑定以 iPhone 系统设置中为准。"
                        )
                    }
                }

                // 原有入口 · 读屏
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "原有入口 · 读屏")
                    LineCard {
                        if let file = Bundle.main.url(forResource: "读屏", withExtension: "shortcut") {
                            ShareLink(item: file) {
                                LineRowLabel(title: "安装“读屏”", systemImage: "square.and.arrow.down", showChevron: true)
                            }
                            .buttonStyle(LineListRowButtonStyle())
                            .accessibilityIdentifier("importMainShortcut")
                            LineDivider()
                        }

                        LineToggleRow(title: "用通知显示结果", isOn: notificationBinding, identifier: "actionNotificationToggle")
                        LineDivider()
                        LineToggleRow(
                            title: "先在系统卡片选语言（iOS 26）",
                            isOn: Binding(get: { store.settings.actionLanguagePicker }, set: { on in
                                do { try store.change { $0.actionLanguagePicker = on } }
                                catch { saveError = error.localizedDescription }
                            }),
                            identifier: "actionLanguageToggle"
                        )
                        .disabled(store.settings.actionNotification)
                        .opacity(store.settings.actionNotification ? 0.45 : 1)
                    }
                    conciseFooter(
                        id: "legacy",
                        brief: "这两个开关仅供旧版“读屏”使用，不影响“读屏弹窗”。",
                        more: legacyFullExplanation
                    )
                }

                // 独立入口
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "独立入口")
                    LineCard {
                        if #available(iOS 26, *), let file = Bundle.main.url(forResource: "读屏文字", withExtension: "shortcut") {
                            ShareLink(item: file) {
                                LineRowLabel(title: "安装“读屏文字” · 剪贴板", systemImage: "doc.on.clipboard", showChevron: true)
                            }
                            .buttonStyle(LineListRowButtonStyle())
                            .accessibilityIdentifier("importTextCardShortcut")
                            LineDivider()
                        }
                        if #available(iOS 18.4, *), hasProvider, let settings = URL(string: UIApplication.openDefaultApplicationsSettingsURLString) {
                            Link(destination: settings) {
                                LineRowLabel(title: "选择默认翻译 App", systemImage: "character.bubble", showChevron: true)
                            }
                            .buttonStyle(LineListRowButtonStyle())
                            .accessibilityIdentifier("defaultTranslationSettings")
                            LineDivider()
                        }
                        ForEach(Array(cards.enumerated()), id: \.element.id) { idx, card in
                            if let file = Bundle.main.url(forResource: card.file, withExtension: "shortcut") {
                                ShareLink(item: file) {
                                    LineRowLabel(title: "安装“\(card.file)”", subtitle: card.summary, systemImage: card.icon, showChevron: true)
                                }
                                .buttonStyle(LineListRowButtonStyle())
                                .accessibilityIdentifier(card.id)
                                .accessibilityLabel(card.title)
                                if idx < cards.count - 1 { LineDivider() }
                            }
                        }
                    }
                    conciseFooter(
                        id: "standalone",
                        brief: "全文、快速、识图各有固定用途，可绑到轻点背面或控制中心。",
                        more: "路径：设置 → 辅助功能 → 触控 → 轻点背面。已经在用的无需重装，更新 App 后照常能用。"
                    )
                }

                // 安装与绑定
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "安装与绑定")
                    LineCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("点“安装” → 选择“快捷指令” → “添加快捷指令” → “完成”。")
                                .scaledFont(size: 16, relativeTo: .body, maxSize: 21)
                                .foregroundStyle(theme.lowerText)
                            Text(isIOS26
                                 ? "打开 iPhone“设置” → “操作按钮” → “快捷指令”，选择“读屏弹窗”。"
                                 : "打开 iPhone“设置” → “操作按钮” → “快捷指令”，选择“读屏”。")
                                .scaledFont(size: 16, relativeTo: .body, maxSize: 21)
                                .foregroundStyle(theme.lowerSecondary)
                        }
                        .padding(18)
                    }
                    conciseFooter(
                        id: "bind",
                        brief: "分享菜单里找不到“快捷指令”时，可先存储到“文件”再打开。",
                        more: isIOS26 ? "旧版“读屏”或“读屏快速”如果停在系统“翻译文本”这一步，读屏无法接收识别结果。请在系统设置中改绑“读屏弹窗”。" : ""
                    )
                }

                // 常见问题
                VStack(alignment: .leading, spacing: 8) {
                    LineSectionHeader(title: "常见问题")
                    LineCard {
                        faqRow(id: "ai-fallback", q: "选了 AI，按下却用了快速？",
                               answers: ["还没在“设置 › AI 大模型”填好模型和密钥时，AI 用不了，读屏会改用快速并在窗口里说明。填好后就会用 AI。"])
                        LineDivider()
                        faqRow(id: "mixed-translation", q: "同一张图的日语和英语怎么都译成中文？",
                               answers: ["开启本页的“操作按钮固定译成简体中文”，在“设置 → 语言”里开启日语和英语。快速翻译需要相应的本机语言包。翻译页可以单独选中文译日语。"])
                        LineDivider()
                        faqRow(id: "quick-lang", q: "快速译成了别的语言？",
                               answers: ["旧版快捷指令里的“翻译文本”可能默认译成手机的系统语言。点开这一步，检查“目标语言”。",
                                         "开启“操作按钮固定译成简体中文”时，选“简体中文”。关闭后，选和翻译页相同的目标语言。",
                                         "读屏会核对收到的译文。如果系统提前停止翻译，iOS 26 及以上可改用“读屏弹窗”。"])
                        LineDivider()
                        faqRow(id: "close-stop", q: "原文、关闭与停止",
                               answers: ["全文窗口按截图原版式排布，点窗口里的“对照原文”可在每行译文上方显示原文。关闭键在窗口顶部，运行中可在灵动岛停止。"])
                        LineDivider()
                        faqRow(id: "no-screenshot", q: "不能截屏时怎么翻译？",
                               answers: noScreenshotAnswerLines)
                        LineDivider()
                        faqRow(id: "island", q: "灵动岛上的“读屏”什么时候收起？",
                               answers: ["读屏会把进度留在灵动岛上，“读屏弹窗”和“读屏文字”在你点完成或查看详情时收起。旧版“读屏”在关闭快速查看或开启通知后收起。"])
                        LineDivider()
                        faqRow(id: "ai-layout", q: "AI 的排版",
                               answers: ["在“设置 › 翻译偏好”的“排版精细度”可切自动、简洁排版或精细排版；也可以开启每次运行时手动选择。"])
                        LineDivider()
                        faqRow(id: "unsupported-lang", q: "识别到没开启或不支持的语言",
                               answers: ["快速会停下并提示开启对应语言；AI 会按“设置 › 语言”已开启的语言处理，未开启的语言可以一键开启并翻译。"])
                        LineDivider()
                        faqRow(id: "cant-find-app", q: "找不到 App，或总让选图片？",
                               answers: ["先打开一次读屏 App，让系统刷新快捷指令列表；若总让选图片，请在快捷指令里确认“拍摄截屏”步骤连接到了读屏动作。"])
                        LineDivider()
                        Link(destination: URL(string: "shortcuts://")!) {
                            LineRowLabel(title: "打开快捷指令", systemImage: "arrow.up.forward.app", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                        .accessibilityIdentifier("openShortcutsFromGuide")
                        LineDivider()
                        Link(destination: URL(string: "https://support.apple.com/guide/shortcuts/apdfea15680b/ios")!) {
                            LineRowLabel(title: "Apple 官方：为操作按钮设置快捷指令", systemImage: "safari", showChevron: true)
                        }
                        .buttonStyle(LineListRowButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .task(id: scenePhase) { guard scenePhase == .active else { return }; bannersAllowed = await ResultNotifications.canShow() }
        .alert("读屏不能发通知", isPresented: $notificationsDenied) {
            Button("去设置") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("好", role: .cancel) {}
        } message: {
            Text("请在 iPhone“设置 › 通知 › 读屏”打开“允许通知”和“横幅”，并选“立即递送”，再回来开启。")
        }
        .alert("没能保存", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(saveError ?? "") }
    }

    private var isIOS26: Bool {
        if #available(iOS 26, *) { return true }
        return false
    }

    /// 2.3 #6: Visual 3-step banner ("按一下 → 识别屏幕 → 弹出译文")
    private var threeStepBanner: some View {
        LineCard {
            HStack(spacing: 6) {
                stepNode(step: "1", icon: "button.programmable", title: "按一下")
                Image(systemName: "arrow.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(theme.scanLine)
                stepNode(step: "2", icon: "viewfinder", title: "识别屏幕")
                Image(systemName: "arrow.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(theme.scanLine)
                stepNode(step: "3", icon: "rectangle.on.rectangle", title: "弹出译文")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("使用流程：按一下，识别屏幕，弹出译文")
    }

    private func stepNode(step: String, icon: String, title: String) -> some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(theme.upperBackground)
                    .frame(width: 52, height: 52)
                    .overlay {
                        Image(systemName: icon)
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(theme.upperText)
                    }
                    .overlay(alignment: .bottom) {
                        Capsule()
                            .fill(theme.scanLine)
                            .frame(width: 24, height: 2)
                            .padding(.bottom, 5)
                    }
                Text(step)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(theme.highlightText)
                    .frame(width: 17, height: 17)
                    .background(theme.scanLine, in: Circle())
                    .offset(x: -4, y: -4)
            }
            Text(title)
                .scaledFont(size: 15, weight: .semibold, relativeTo: .footnote, maxSize: 19)
                .foregroundStyle(theme.lowerText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    /// Shows at most 2 lines of explanation by default; hides the rest behind "了解更多".
    private func conciseFooter(id: String, brief: String, more: String) -> some View {
        let isOpen = expandedMore.contains(id)
        return VStack(alignment: .leading, spacing: 6) {
            Text(brief)
                .scaledFont(size: 15, relativeTo: .footnote, maxSize: 19)
                .foregroundStyle(theme.lowerSecondary)
                .lineLimit(isOpen ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)

            if !more.isEmpty {
                if isOpen {
                    Text(more)
                        .scaledFont(size: 15, relativeTo: .footnote, maxSize: 19)
                        .foregroundStyle(theme.lowerSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
                Button(isOpen ? "收起" : "了解更多") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                        if isOpen { expandedMore.remove(id) } else { expandedMore.insert(id) }
                    }
                }
                .scaledFont(size: 14, weight: .semibold, relativeTo: .footnote, maxSize: 18)
                .foregroundStyle(theme.lowerAccent)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
    }

    private func faqRow(id: String, q: String, answers: [String]) -> some View {
        let isOpen = expandedFAQ.contains(id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    if isOpen { expandedFAQ.remove(id) } else { expandedFAQ.insert(id) }
                }
            } label: {
                HStack(spacing: 12) {
                    Text(q)
                        .scaledFont(size: 17, weight: .medium, relativeTo: .body, maxSize: 22)
                        .foregroundStyle(theme.lowerText)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.lowerSecondary)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(minHeight: 58)
            }
            .buttonStyle(LineListRowButtonStyle())
            .accessibilityLabel(q)
            .accessibilityValue(isOpen ? "已展开" : "已收起")

            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(answers, id: \.self) { line in
                        Text(line)
                            .scaledFont(size: 15, relativeTo: .footnote, maxSize: 20)
                            .foregroundStyle(theme.lowerSecondary)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
                .transition(.opacity)
            }
        }
    }

    private var legacyFullExplanation: String {
        var lines = [notificationFooter]
        if store.settings.actionNotification {
            lines.append("点开已保存的通知结果，可在读屏里选语言重译。")
        } else if isIOS26 {
            lines.append("全文顶部默认有“切换语言”。开启前置卡片开关后，AI 全文会先显示系统卡片可直接重译。")
        } else {
            lines.append("全文顶部默认有“切换语言”，点目标语言打开读屏重译。")
        }
        return lines.joined(separator: "\n")
    }

    private var noScreenshotAnswerLines: [String] {
        var parts: [String] = []
        if hasShare { parts.append("选中文字后点共享 → 读屏。") }
        if isIOS26 { parts.append("复制文字后运行“读屏文字”，无需截屏。") }
        else { parts.append("复制文字后在读屏翻译页粘贴。") }
        if #available(iOS 18.4, *), hasProvider {
            parts.append("也可在系统设置 → App → 默认 App → 翻译中选择读屏。")
        }
        return parts
    }

    private var notificationBinding: Binding<Bool> {
        Binding(get: { store.settings.actionNotification }, set: { on in
            guard on else { saveNotification(false); return }
            Task { @MainActor in
                if await ResultNotifications.requestPermission() {
                    bannersAllowed = true
                    saveNotification(true)
                } else {
                    notificationsDenied = true
                }
            }
        })
    }

    private func saveNotification(_ on: Bool) {
        var value = store.settings
        value.actionNotification = on
        guard value != store.settings else { return }
        do { try store.save(value, keys: [:]) } catch { saveError = error.localizedDescription }
    }

    private var notificationFooter: String {
        guard store.settings.actionNotification else {
            return "关闭时，快速和 AI 的结果在系统窗口里显示，关掉窗口后灵动岛上的“读屏”才收起。"
        }
        let base = "快速和 AI 的结果改用通知显示：横幅几秒后自己收起，点按打开读屏里的这条记录。识图照旧打开读屏。"
        return bannersAllowed ? base : base + " 请到系统通知设置开启允许通知和横幅。"
    }
}

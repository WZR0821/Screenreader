import SwiftUI

/// 2.3 #8: 使用说明 — SplitCollapsiblePage + SwiftUI-drawn miniature illustration for every topic.
struct UsageGuideView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @State private var expanded: Set<String> = ["modes"]

    private struct Topic: Identifiable {
        let id: String
        let title: String
        let brief: String
        let details: [String]
        let illustration: GuideIllustration.Kind
    }

    private let topics: [Topic] = [
        Topic(
            id: "modes",
            title: "三种翻译方式",
            brief: "在底部主按钮右侧点向上箭头，随时切快速、AI 和识图。",
            details: [
                "快速：苹果的系统翻译，在本机翻译、不联网，输入停一下译文即出现在下半部分。",
                "AI：大模型翻译，保留标题、段落、列表、表格和价格关系；点译文右上角展开按钮可进“译文”页看完整排版。",
                "识图：译文直接盖在原图上，按住橙线上的圆钮往下拖就能露出原图对照，支持双指缩放与单块核对。"
            ],
            illustration: .modes
        ),
        Topic(
            id: "wordPair",
            title: "点词、选语言与长按查词",
            brief: "橙线上下 1:1 分屏，点词两边同步亮，长按可查词典。",
            details: [
                "按住橙线上的圆钮上下拖动调整两半高度，轻点一下对调两种语言。",
                "点原文或译文任意一词，对应词同步亮橙；没有单独对应词时会把对应句子淡淡标出。",
                "点文字旁的空白处继续编辑原文；长按选字菜单里的“查词典”会带上所在原句打开词条。"
            ],
            illustration: .wordPair
        ),
        Topic(
            id: "languages",
            title: "语言",
            brief: "支持中文、英语、日语等 9 种语言，其余可在设置里开启。",
            details: [
                "读屏支持中文、英语、日语、韩语、法语、德语、西班牙语、俄语和繁体中文。默认开启中文、英语和日语，其他的在“设置 → 语言”里开启。",
                "原文选“自动识别”时，拉丁字母语言一律照常翻译并注明语种；韩语、俄语未开启时会给出“开启并翻译”。",
                "原文已经是目标语言时，按“语言优先级”自动改译成另一种语言。"
            ],
            illustration: .languages
        ),
        Topic(
            id: "dictionary",
            title: "词典与收藏",
            brief: "离线查英日汉词库，精准单条自动放大，星标收进收藏。",
            details: [
                "英语变形（went、children）与日语活用（食べられなかった）会自动还原；输入中文反查英日词汇。",
                "本机词库没有的词可点“用 AI 查”；点词条右上星标即可加入按日期分组的收藏并支持导出 CSV。"
            ],
            illustration: .dictionary
        ),
        Topic(
            id: "media",
            title: "文字与图片",
            brief: "底部一排按钮支持选照片、拍照、粘贴和打开最近翻译。",
            details: [
                "底部一排按钮支持选照片、拍照、粘贴和打开最近翻译。选好图片后，原文右上角显示缩略图，点开可查看原图、切换文字方向（自动/横排/竖排）或发图给 AI 讲解。",
                "在译文页或识图里点按任意段落或译文块，可核对对应原文并局部重译。"
            ],
            illustration: .media
        ),
        Topic(
            id: "history",
            title: "阅读与记录",
            brief: "底部时钟速览最近翻译，支持按天搜索、注音和速度记录。",
            details: [
                "点翻译页底部时钟按钮看最近翻译，“查看全部”打开可搜索的完整记录，可在“缓存与记录”设保留上限。",
                "“速度记录”按阶段展示每次翻译耗时，日语译文旁可随时开关假名注音。"
            ],
            illustration: .history
        ),
        Topic(
            id: "privacy",
            title: "提示词与隐私",
            brief: "在“模式提示词”分别设置简洁、精细和看图讲解的要求。",
            details: [
                "在“模式提示词”分别设置简洁、精细和看图讲解的要求。快速模式用系统翻译，不使用提示词或术语表。",
                "API 密钥只保存在本机钥匙串，历史只存文字不存截图。只有看图讲解和看图校对会上传压缩后的截图，费用按服务商账单计算。"
            ],
            illustration: .privacy
        )
    ]

    var body: some View {
        SplitCollapsiblePage(
            title: "使用说明",
            subtitle: "上手读屏的 7 个要点",
            preset: .standard,
            backIdentifier: "usageGuideBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 14) {
                LineCard {
                    NavigationLink { ShortcutGuideContent() } label: {
                        LineRowLabel(
                            title: "操作按钮 · 读屏快捷指令",
                            subtitle: "按一下截屏识字，当前应用上方弹出译文",
                            systemImage: "button.programmable",
                            showChevron: true
                        )
                    }
                    .buttonStyle(LineListRowButtonStyle())
                    .accessibilityIdentifier("actionButtonInstructionsLink")
                }

                LineSectionHeader(title: "日常使用")

                ForEach(topics) { topic in
                    topicCard(topic)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
    }

    private func topicCard(_ topic: Topic) -> some View {
        let isOpen = expanded.contains(topic.id)
        return LineCard {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.26)) {
                        if isOpen { expanded.remove(topic.id) } else { expanded.insert(topic.id) }
                    }
                } label: {
                    HStack(alignment: .center, spacing: 14) {
                        GuideIllustration(kind: topic.illustration)
                            .frame(width: 72, height: 54)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(topic.title)
                                .scaledFont(size: 18, weight: .semibold, relativeTo: .body, maxSize: 23)
                                .foregroundStyle(theme.lowerText)
                            Text(topic.brief)
                                .scaledFont(size: 14.5, relativeTo: .footnote, maxSize: 19)
                                .foregroundStyle(theme.lowerSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }

                        Spacer(minLength: 4)

                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.lowerSecondary)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(LineListRowButtonStyle())
                .accessibilityLabel(topic.title)
                .accessibilityValue(isOpen ? "已展开" : "已收起")

                if isOpen {
                    LineDivider(leadingInset: 14)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(topic.details, id: \.self) { line in
                            Text(line)
                                .scaledFont(size: 15, relativeTo: .footnote, maxSize: 20)
                                .foregroundStyle(theme.lowerSecondary)
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .transition(.opacity)
                }
            }
        }
    }
}

/// Pure SwiftUI miniature diagrams for each Usage Guide entry (2.3 #8 — no image assets).
private struct GuideIllustration: View {
    enum Kind {
        case modes, wordPair, languages, dictionary, media, history, privacy
    }

    @Environment(\.appTheme) private var theme
    let kind: Kind

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            shape.fill(theme.lowerBackground)
            switch kind {
            case .modes:
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        miniChip("快", active: false)
                        miniChip("AI", active: true)
                        miniChip("图", active: false)
                    }
                    Capsule().fill(theme.scanLine).frame(width: 46, height: 2.5)
                }
            case .wordPair:
                VStack(spacing: 0) {
                    ZStack {
                        theme.upperBackground
                        HStack(spacing: 4) {
                            Capsule().fill(theme.upperText.opacity(0.45)).frame(width: 16, height: 4)
                            RoundedRectangle(cornerRadius: 3).fill(theme.scanLine).frame(width: 18, height: 8)
                            Capsule().fill(theme.upperText.opacity(0.45)).frame(width: 12, height: 4)
                        }
                    }
                    Rectangle().fill(theme.scanLine).frame(height: 2)
                    ZStack {
                        theme.lowerCard
                        HStack(spacing: 4) {
                            Capsule().fill(theme.lowerSecondary.opacity(0.4)).frame(width: 12, height: 4)
                            RoundedRectangle(cornerRadius: 3).fill(theme.scanLine).frame(width: 18, height: 8)
                            Capsule().fill(theme.lowerSecondary.opacity(0.4)).frame(width: 16, height: 4)
                        }
                    }
                }
                .clipShape(shape)
            case .languages:
                HStack(spacing: 4) {
                    Text("日")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(theme.upperText)
                        .frame(width: 24, height: 26)
                        .background(theme.upperBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.scanLine)
                    Text("中")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(theme.lowerText)
                        .frame(width: 24, height: 26)
                        .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.lowerSeparator, lineWidth: 0.7))
                }
            case .dictionary:
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Aa")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(theme.upperText)
                        Capsule().fill(theme.upperText.opacity(0.45)).frame(width: 30, height: 3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.horizontal, 9)
                    .background(theme.upperBackground)
                    Rectangle().fill(theme.scanLine).frame(height: 2)
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 3).fill(theme.lowerSeparator).frame(height: 10)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(theme.lowerCard)
                }
                .clipShape(shape)
            case .media:
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.upperBackground.opacity(0.88))
                        .padding(6)
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3).fill(theme.lowerCard.opacity(0.92)).frame(width: 38, height: 8)
                        RoundedRectangle(cornerRadius: 3).fill(theme.scanLine).frame(width: 28, height: 2.5)
                        RoundedRectangle(cornerRadius: 3).fill(theme.lowerCard.opacity(0.92)).frame(width: 32, height: 8)
                    }
                }
            case .history:
                VStack(spacing: 5) {
                    ForEach(0..<2, id: \.self) { idx in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 1.5).fill(idx == 0 ? theme.scanLine : theme.upperBackground).frame(width: 3, height: 14)
                            VStack(alignment: .leading, spacing: 3) {
                                Capsule().fill(theme.lowerText.opacity(0.7)).frame(width: idx == 0 ? 40 : 32, height: 3.5)
                                Capsule().fill(theme.lowerSecondary.opacity(0.45)).frame(width: 26, height: 3)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                    }
                }
            case .privacy:
                ZStack {
                    Circle()
                        .fill(theme.upperBackground)
                        .frame(width: 38, height: 38)
                        .overlay(Circle().strokeBorder(theme.scanLine, lineWidth: 2))
                    Image(systemName: "lock.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.upperText)
                }
            }
        }
        .overlay { shape.strokeBorder(theme.lowerSeparator, lineWidth: 0.8) }
    }

    private func miniChip(_ text: String, active: Bool) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(active ? theme.upperText : theme.lowerSecondary)
            .frame(width: 19, height: 22)
            .background(active ? theme.upperBackground : theme.lowerCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

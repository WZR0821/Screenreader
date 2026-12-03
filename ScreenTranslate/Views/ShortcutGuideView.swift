import SwiftUI

/// 设置 › 操作按钮. 2.2: one shortcut, “读屏”, follows the module chosen on the
/// translation page; the three shortcuts of 2.0 stay for 轻点背面 or 控制中心.
/// Laid out like the system Settings: values in rows, explanations in footers.
struct ShortcutGuideContent: View {
    @ObservedObject var store: SettingsStore = .shared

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
        store.settings.actionModule(hasAIKey: !store.apiKey(for: store.settings.activeID).isEmpty)
    }

    private func detail(_ module: AppModule) -> String {
        switch module {
        case .quick: return "快速：在本机识字，用系统翻译，弹窗看原文和译文。最快，不花额度。"
        case .ai: return "AI：用 AI 大模型翻译，弹窗看全文，保留段落和表格。最准确。"
        case .image: return "识图：打开读屏，译文盖在截图原来的位置上。看得最清楚。"
        }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("现在按下会用") {
                    Text(action.module.title).contentTransition(.numericText())
                }
                .accessibilityIdentifier("actionButtonCurrentModule")
                if let file = Bundle.main.url(forResource: "读屏", withExtension: "shortcut") {
                    ShareLink(item: file) { Label("安装“读屏”", systemImage: "square.and.arrow.down") }
                        .accessibilityIdentifier("importMainShortcut")
                }
            } header: {
                Text("读屏 · 跟着 App 走").sectionTitle()
            } footer: {
                Text((action.note ?? detail(action.module)) + "\n在读屏的翻译页选快速、AI 或识图，按操作按钮就用哪一个，不用换快捷指令。推荐绑到操作按钮。")
            }
            Section {
                ForEach(cards) { card in
                    if let file = Bundle.main.url(forResource: card.file, withExtension: "shortcut") {
                        ShareLink(item: file) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("安装“\(card.file)”")
                                    Text(card.summary).font(.footnote).foregroundStyle(Color(uiColor: .secondaryLabel))
                                }
                            } icon: { Image(systemName: card.icon) }
                        }
                        .accessibilityIdentifier(card.id)
                        .accessibilityLabel(card.title)
                    }
                }
            } header: {
                Text("单独的快捷指令").sectionTitle()
            } footer: {
                Text("这三个各管一种用法，不跟着 App 走，可以绑到“轻点背面”（设置 → 辅助功能 → 触控 → 轻点背面）或放进控制中心。已经在用的不用重装，更新 App 后照常能用。")
            }
            Section {
                Text("点“安装” → 选择“快捷指令” → “添加快捷指令” → “完成”。分享菜单里找不到“快捷指令”时，先存储到“文件”，再打开该文件。")
                Text("然后打开 iPhone“设置” → “操作按钮” → 滑到“快捷指令” → 选择“读屏”。")
            } header: { Text("安装与绑定").sectionTitle() }
            Section {
                DisclosureGroup("选了 AI，按下却用了快速？") {
                    Text("还没在“设置 › AI 大模型”填好模型和密钥时，AI 用不了，读屏会改用快速，并在窗口里说明。填好后就会用 AI。")
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("快速译成了别的语言？") {
                    Text("系统的“翻译文本”默认译成手机的系统语言。想换语言，在快捷指令里点开这一步，把“目标语言”改掉即可。第一次用某种语言时，按系统提示下载语言包。")
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("原文、关闭与停止") {
                    Text("全文窗口按截图的行紧凑排列译文。按窗口里的“对照原文”，每一行译文上方会显示对应的原文，再按一下收起。窗口最下面写着这次各步用了多久。关闭键是系统画的，在窗口顶部（“完成”或“×”）。运行中要停下，用系统的停止方式（例如灵动岛里的停止键）。")
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("AI 的排版") {
                    Text("走 AI 时按“设置 → 翻译偏好 → AI → 排版精细度”翻译；开启“AI 每次运行时选择排版”后，每次可选简洁、精细或看图讲解。")
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("识别到没开启或不支持的语言") {
                    Text("AI 会在窗口里说明识别到的语言；快速会停下并提示。没开启的语言可以在“设置 → 语言”里开启。")
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("找不到 App，或总让选图片？") {
                    Text("先打开一次读屏，检查读屏那一步的图片输入是否为“截屏”。若重签名改变了应用标识，请重新安装“读屏”快捷指令。")
                        .foregroundStyle(.secondary)
                }
                Link(destination: URL(string: "shortcuts://")!) {
                    Label("打开快捷指令", systemImage: "arrow.up.forward.app")
                }.accessibilityIdentifier("openShortcutsFromGuide")
                Link("Apple 官方：为操作按钮设置快捷指令", destination: URL(string: "https://support.apple.com/guide/shortcuts/apdfea15680b/ios")!)
            } header: { Text("常见问题").sectionTitle() }
        }.settingsList()
            .navigationTitle("操作按钮").navigationBarTitleDisplayMode(.inline)
    }
}

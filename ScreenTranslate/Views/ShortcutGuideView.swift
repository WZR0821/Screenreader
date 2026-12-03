import SwiftUI

/// 设置 › 操作按钮: one card for each of the three shortcuts.
struct ShortcutGuideContent: View {
    private struct Card: Identifiable {
        let id: String
        let file: String
        let title: String
        let icon: String
        let summary: String
        let steps: String
    }

    private let cards = [
        Card(id: "importFullShortcut", file: "读屏全文", title: "读屏全文 · AI", icon: "sparkles",
             summary: "截屏后用 AI 翻译，在系统窗口里看全文，不打开 App。最常用，适合绑操作按钮。",
             steps: "截屏 → 读屏：翻译截图全文 → 快速查看"),
        Card(id: "importQuickShortcut", file: "读屏快速", title: "读屏快速 · 系统翻译", icon: "bolt",
             summary: "截屏后在本机识字，用苹果的系统翻译翻成手机的系统语言，弹窗显示原文和译文。不用大模型，不花额度。",
             steps: "截屏 → 读屏：识别截图文字 → 翻译文本 → 读屏：排版快速译文 → 快速查看"),
        Card(id: "importImageShortcut", file: "读屏识图", title: "读屏识图 · 原图上看", icon: "photo.on.rectangle.angled",
             summary: "截屏后打开读屏的识图页，译文直接盖在截图原来的位置上。",
             steps: "截屏 → 读屏：在原图上翻译")
    ]

    var body: some View {
        List {
            Section {
                Text("三个快捷指令各管一种用法。操作按钮只能绑一个，另外两个可以绑到“轻点背面”（设置 → 辅助功能 → 触控 → 轻点背面）或放进控制中心。")
                Text("已经在用“读屏全文”或“屏译全文”的，不用重装：更新 App 后原来的快捷指令和按钮绑定照常能用。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(cards) { card in
                Section {
                    Text(card.summary)
                    if let file = Bundle.main.url(forResource: card.file, withExtension: "shortcut") {
                        ShareLink(item: file) { Label("安装“\(card.file)”", systemImage: "square.and.arrow.down") }
                            .accessibilityIdentifier(card.id)
                    }
                    Text(card.steps).font(.caption).foregroundStyle(.secondary)
                } header: { Label(card.title, systemImage: card.icon).sectionTitle() }
            }
            Section {
                Text("点“安装” → 选择“快捷指令” → “添加快捷指令” → “完成”。分享菜单里找不到“快捷指令”时，先存储到“文件”，再打开该文件。")
                Text("然后打开 iPhone“设置” → “操作按钮” → 滑到“快捷指令” → 选择要绑的那一个。")
            } header: { Text("安装与绑定").sectionTitle() }
            Section {
                DisclosureGroup("读屏快速译成了别的语言？") {
                    Text("系统的“翻译文本”默认译成手机的系统语言。想换语言，在快捷指令里点开这一步，把“目标语言”改掉即可。第一次用某种语言时，按系统提示下载语言包。")
                }
                DisclosureGroup("原文、关闭与停止") {
                    Text("全文窗口按截图的行紧凑排列译文。按窗口里的“对照原文”，每一行译文上方会显示对应的原文，再按一下收起。关闭键是系统画的，在窗口顶部（“完成”或“×”）。运行中要停下，用系统的停止方式（例如灵动岛里的停止键）。")
                }
                DisclosureGroup("选择翻译方式") {
                    Text("“读屏全文”默认按“设置 → 翻译偏好 → AI → 排版精细度”翻译；开启“每次运行时选择翻译方式”后，每次可选简洁、精细或看图讲解。")
                }
                DisclosureGroup("识别到没开启或不支持的语言") {
                    Text("读屏全文会在窗口里说明识别到的语言；读屏快速会停下并提示。没开启的语言可以在“设置 → 语言”里开启。")
                }
                DisclosureGroup("找不到 App，或总让选图片？") {
                    Text("先打开一次读屏，检查读屏那一步的图片输入是否为“截屏”。若重签名改变了应用标识，请重新添加当前安装版本的读屏操作。")
                }
                Link(destination: URL(string: "shortcuts://")!) {
                    Label("打开快捷指令", systemImage: "arrow.up.forward.app")
                }.accessibilityIdentifier("openShortcutsFromGuide")
                Link("Apple 官方：为操作按钮设置快捷指令", destination: URL(string: "https://support.apple.com/guide/shortcuts/apdfea15680b/ios")!)
            } header: { Text("常见问题").sectionTitle() }
        }.settingsList().font(.subheadline)
            .navigationTitle("操作按钮").navigationBarTitleDisplayMode(.inline)
    }
}

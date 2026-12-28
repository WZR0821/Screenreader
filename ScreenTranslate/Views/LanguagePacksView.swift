import SwiftUI
@preconcurrency import Translation

struct LanguagePacksView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @State private var source: TargetLanguage = .japanese
    @State private var target: TargetLanguage = .simplifiedChinese
    @State private var status: LanguageAvailability.Status?
    @State private var checking = false
    @State private var refreshID = UUID()
    @State private var preparing = false
    @State private var notice: String?
    @State private var failure: String?
    @State private var configuration: TranslationSession.Configuration?
    private var pair: String { source.rawValue + target.rawValue }
    /// The languages switched on under 设置 › 语言.
    var languages: [TargetLanguage] = TargetLanguage.allCases

    init(source: SourceLanguage = .automatic, target: TargetLanguage = .simplifiedChinese,
         languages: [TargetLanguage] = TargetLanguage.allCases) {
        self.languages = languages
        _source = State(initialValue: source.targetLanguage ?? (target == .japanese ? .english : .japanese))
        _target = State(initialValue: target)
    }

    var body: some View {
        SplitCollapsiblePage(
            title: "本机语言包",
            subtitle: "\(source.title) → \(target.title) · \(statusText)",
            preset: .standard,
            backIdentifier: "languagePacksBack"
        ) { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if let failure { ErrorBanner(message: failure) }

                LineCard {
                    Menu {
                        ForEach(TargetLanguage.allCases.filter { languages.contains($0) || $0 == source }) { lang in
                            Button { source = lang } label: {
                                if source == lang { Label(lang.title, systemImage: "checkmark") } else { Text(lang.title) }
                            }
                        }
                    } label: {
                        LineRowLabel(title: "原文语言", value: source.title, showDropdownArrow: true)
                    }
                    .buttonStyle(LineListRowButtonStyle())
                    .accessibilityIdentifier("languagePackSourcePicker")

                    LineDivider()

                    Menu {
                        ForEach(TargetLanguage.allCases.filter { languages.contains($0) || $0 == target }) { lang in
                            Button { target = lang } label: {
                                if target == lang { Label(lang.title, systemImage: "checkmark") } else { Text(lang.title) }
                            }
                        }
                    } label: {
                        LineRowLabel(title: "目标语言", value: target.title, showDropdownArrow: true)
                    }
                    .buttonStyle(LineListRowButtonStyle())
                    .accessibilityIdentifier("languagePackTargetPicker")

                    LineDivider()

                    LineRowLabel(title: "状态", value: statusText)
                        .accessibilityIdentifier("languagePackStatus")
                }
                .disabled(preparing)

                if checking || preparing {
                    ReaderLoading(title: preparing ? "正在准备语言包…" : "正在检查…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }

                if status == .supported && source != target {
                    Button("下载语言包") {
                        failure = nil; notice = nil; preparing = true
                        configuration = .init(source: .init(identifier: source.languageCode), target: .init(identifier: target.languageCode))
                    }
                    .buttonStyle(LinePrimaryButtonStyle(height: 58, cornerRadius: 20, fontSize: 19, variant: .primary))
                    .disabled(preparing)
                    .accessibilityIdentifier("downloadLanguagePacks")
                }

                Button("刷新状态") { Task { await refresh() } }
                    .buttonStyle(LinePrimaryButtonStyle(height: 54, cornerRadius: 18, fontSize: 18, variant: .secondary))
                    .disabled(checking || preparing)

                if let notice {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .scaledFont(size: 15, weight: .medium, relativeTo: .footnote, maxSize: 19)
                        .foregroundStyle(theme.lowerAccent)
                        .padding(.horizontal, 4)
                }

                LineSectionFooter(text: "语言包安装后可在本机离线快速翻译。下载由 iOS 提供，需要按系统提示确认，不会发送文字或图片到 AI 服务。")
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
        }
        .task(id: pair) { notice = nil; failure = nil; await refresh() }
        .onChange(of: scenePhase) { _, value in if value == .active && !checking && !preparing { Task { await refresh() } } }
        .translationTask(configuration) { session in
            do {
                try await session.prepareTranslation()
                try Task.checkCancellation()
                notice = "语言包已准备好。"
                LineToastCenter.shared.show("语言包已准备好", systemImage: "checkmark")
            } catch is CancellationError {
            } catch { failure = "语言包未准备完成：\(error.localizedDescription)。可稍后重试。" }
            preparing = false; configuration = nil
            await refresh()
        }
    }

    private var statusText: String {
        #if targetEnvironment(simulator)
        return "请在 iPhone 真机检查"
        #else
        if source == target { return "相同语言，无需翻译" }
        switch status {
        case .installed: return "已安装 · 可离线使用"
        case .supported: return "尚需下载"
        case .unsupported: return "暂不支持此语言组合"
        default: return "检查中"
        }
        #endif
    }

    @MainActor private func refresh() async {
        #if !targetEnvironment(simulator)
        let id = UUID(); refreshID = id
        defer { if refreshID == id { checking = false } }
        guard source != target else { status = nil; checking = false; return }
        let requestedPair = pair
        checking = true; status = nil
        let value = await LanguageAvailability().status(from: .init(identifier: source.languageCode), to: .init(identifier: target.languageCode))
        guard !Task.isCancelled, refreshID == id, requestedPair == pair else { return }
        status = value; checking = false
        #endif
    }
}

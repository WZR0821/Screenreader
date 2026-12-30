import SwiftUI
@preconcurrency import Translation

struct SystemTranslationRequest: Identifiable {
    let id: UUID
    let text: String
    let settings: AppSettings
    let started: Date
    let warning: String?
    let recognitionSeconds: TimeInterval?
    var cacheGeneration: Int = 0
    var readingBlocks: [ReadingBlock]? = nil
    /// Set when 语言优先级 changed the target; shown with the result.
    var targetNote: String? = nil
    var origin: LanguageGuess.Origin = .external
    var route: TranslationDiagnostic.Route = .reader
    var previous: [ReadingBlock]? = nil
    var preparePack = false
    var recognition: OCRResult? = nil
    var language: TargetLanguage? {
        (try? LocalLanguage.resolve(text, settings: settings, origin: origin)) ??
            settings.source.targetLanguage ?? LanguageIdentification.quickSource(text, enabled: settings.enabledLanguages, origin: origin)
    }
    var source: Locale.Language? {
        language.map { Locale.Language(identifier: $0.languageCode) }
    }
    var target: Locale.Language {
        Locale.Language(identifier: settings.target.languageCode)
    }
}

struct SystemTranslationOutput {
    var text: String
    var preparationSeconds: TimeInterval
    var translationSeconds: TimeInterval
    var blocks: [ReadingBlock]? = nil
    var warning: String? = nil
    var recovery: LocalRecovery? = nil
}

/// Keep Apple's session anchored to this visible view for its entire lifetime.
struct SystemTranslationView: View {
    let request: SystemTranslationRequest
    let completed: (UUID, Result<SystemTranslationOutput, Error>) -> Void
    let cancel: () -> Void
    @State private var stage = "检查本机语言包"
    @State private var needsPreparation = false
    @State private var allowPreparation = false
    @State private var configuration: TranslationSession.Configuration?
    @State private var pass: LocalSystem.Next?
    @State private var completedParts = 0
    @State private var totalParts = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var simulatedProgress: Bool {
        #if DEBUG
        return DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-system-progress")
        #else
        return false
        #endif
    }

    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(spacing: 16) {
                if needsPreparation {
                    Button("准备语言包并续译") {
                        needsPreparation = false
                        allowPreparation = true
                        configuration?.invalidate()
                    }
                    .buttonStyle(LinePrimaryButtonStyle(height: 54, cornerRadius: 18, fontSize: 18, variant: .primary, fullWidth: false))
                } else { ProgressView() }
                Text(stage).font(.headline).accessibilityIdentifier("systemStage")
                if totalParts > 1 { Text("已完成 \(completedParts) / \(totalParts) 段").font(.caption).monospacedDigit().accessibilityIdentifier("systemParts") }
                Text("首次使用请按系统提示准备语言包。翻译完成后自动显示译文。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(28).frame(maxWidth: .infinity)
            }.background(Theme.background)
                .navigationTitle("快速 · 系统翻译").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel).accessibilityIdentifier("cancelSystemTranslation") } }
                .task {
                    if simulatedProgress {
                        stage = "正在本机翻译"; totalParts = 3; completedParts = 1
                        return
                    }
                    if LocalWork(request.text, blocks: request.readingBlocks).requests.isEmpty ||
                        (try? LocalLanguage.resolve(request.text, settings: request.settings, origin: request.origin)) == nil {
                        await run(nil)
                    } else {
                        stage = "检查语言包 · \(request.language?.title ?? "自动")→\(request.settings.target.title)"
                        configuration = .init(source: request.source, target: request.target)
                    }
                }
                .translationTask(configuration) { session in await run(session) }
        }.interactiveDismissDisabled()
            .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }

    @MainActor private func run(_ session: TranslationSession?) async {
        do {
            let output = try await LocalSystem.translate(request, session: session, prepare: allowPreparation || request.preparePack, continuing: pass,
                stage: { stage = $0 }, progress: { done, total, _ in completedParts = done; totalParts = total })
            try Task.checkCancellation()
            completed(request.id, .success(output))
        } catch let next as LocalSystem.Next {
            guard next.id == request.id, !Task.isCancelled else { return }
            pass = next
            configuration = next.configuration
        } catch LocalIssue.pack(let from, let to) {
            stage = "\(from.title)→\(to.title) 需要本机语言包，取消后仍保留原文。"
            needsPreparation = true
        } catch { completed(request.id, .failure(error)) }
    }
}

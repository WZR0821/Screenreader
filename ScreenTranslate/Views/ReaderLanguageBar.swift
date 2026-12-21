import SwiftUI

struct ReaderLanguageBar: View {
    let result: TranslationResult
    @ObservedObject var store: SettingsStore
    let image: Data?
    let direction: OCRTextDirection
    let refresh: Int
    var session: ReaderSession? = nil
    var selectionID: UUID? = nil
    @State private var conflict = false
    @State private var sameLanguage = false
    @Binding var working: Bool
    let commit: (TranslationResult, TranslationResult) throws -> Void
    let viewOriginal: () -> Void

    @State private var draft: ReaderLanguagePair?
    @State private var error: String?
    @State private var job: Task<Void, Never>?
    @State private var active: UUID?
    @State private var system: SystemTranslationRequest?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var current: ReaderLanguagePair { .init(result, settings: store.settings) }
    private var selection: ReaderLanguagePair { draft ?? current }
    private var problem: String? { selection.problem(result, settings: store.settings) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 6) { pickers }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { pickers }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 6) { pickers }
                }
            }
            if draft == nil && !working && result.incomplete && result.localRecovery != .changeLanguage {
                Button(result.needsLanguagePack ? "准备语言包并续译" : (result.hasMissingRows ? "重试未译部分" : "重试本机翻译")) { start() }
                    .accessibilityIdentifier("retryLocalTranslation")
            }
            if draft != nil || working || error != nil {
                Text(error ?? problem ?? selection.hint(result, hasImage: image != nil))
                    .font(.caption).foregroundStyle(error != nil || problem != nil ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("readerLanguageMessage")
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    if working {
                        ProgressView()
                        Button("停止重译") { stop() }.accessibilityIdentifier("readerStop")
                    } else {
                        if problem != nil || sameLanguage {
                            if !result.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && ((result.mode != .visual && result.imageMode != .visual) || result.visualOCR == true) {
                                Button("查看原文", action: viewOriginal).accessibilityIdentifier("readerShowOriginal")
                            }
                        } else {
                            Button(error == nil ? "重新翻译" : "重试") { start() }
                                .buttonStyle(.borderedProminent).accessibilityIdentifier("readerApply")
                        }
                        Button("取消") { reset() }.accessibilityIdentifier("readerDiscard")
                    }
                }.buttonStyle(.bordered).font(.subheadline)
            }
        }
        .onChange(of: result) { _, _ in
            if conflict { conflict = false; draft = nil } else { reset() }
        }
        .onChange(of: selectionID, initial: true) { _, id in
            guard let id, let request = session?.consume(id) else { return }
            choose(request.pair)
            if request.apply && draft != nil && problem == nil { start() }
        }
        .onChange(of: refresh) { _, _ in start() }
        .onDisappear {
            if system == nil, working {
                stop()
                error = "重译已停止，可重新尝试。"
            }
        }
        .sheet(item: $system, onDismiss: { if system == nil && active != nil { stop() } }) { request in
            SystemTranslationView(request: request, completed: { id, outcome in
                guard id == system?.id, let active else { return }
                do {
                    let work = ReaderRetranslation(previous: result, pair: selection, image: image, direction: direction)
                    let value = work.completed(request, output: try outcome.get())
                    try finish(value, id: active)
                    if session?.resultCard == true, store.settings.cacheTranslations {
                        Task { await request.cacheCardRevision(value) }
                    }
                } catch { fail(error, id: active) }
            }, cancel: { reset() }).imageHandoffPresentation()
        }
    }

    @ViewBuilder private var pickers: some View {
        Menu {
            option(.automatic)
            ForEach(store.settings.enabledLanguages) { language in option(SourceLanguage(target: language)) }
        } label: { label("原文", selection.sourceTitle(result)) }
        .accessibilityLabel("原文语言").accessibilityValue(selection.sourceTitle(result))
        .accessibilityIdentifier("readerSource")
        Menu {
            ForEach(store.settings.enabledLanguages) { language in
                Button {
                    var next = selection
                    next.target = language
                    choose(next)
                } label: {
                    if selection.target == language { Label(language.title, systemImage: "checkmark") }
                    else { Text(language.title) }
                }.accessibilityIdentifier("readerTarget-" + language.languageCode)
            }
        } label: { label("译文", selection.target.title) }
        .accessibilityLabel("译文语言").accessibilityValue(selection.target.title)
        .accessibilityIdentifier("readerTarget")
    }

    private func option(_ language: SourceLanguage) -> some View {
        Button {
            var next = selection
            next.source = language
            choose(next)
        } label: {
            if selection.source == language { Label(language.title, systemImage: "checkmark") }
            else { Text(language.title) }
        }.accessibilityIdentifier("readerSource-" + language.rawValue)
    }

    private func label(_ title: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(.secondary)
            Text(value).fontWeight(.medium)
            Image(systemName: "chevron.down").font(.caption2)
        }.font(.subheadline).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(.quaternary, in: Capsule())
    }

    private func choose(_ next: ReaderLanguagePair) {
        stop()
        error = nil; conflict = false; sameLanguage = false
        draft = next == current ? nil : next
    }

    private func reset() { stop(); draft = nil; error = nil; conflict = false; sameLanguage = false }

    private func stop() {
        active = nil
        job?.cancel()
        job = nil
        system = nil
        working = false
    }

    private func start() {
        stop()
        conflict = false; sameLanguage = false
        draft = selection
        error = nil
        guard problem == nil else { return }
        let id = UUID()
        let work = ReaderRetranslation(previous: result, pair: selection, image: image, direction: direction)
        active = id
        working = true
        job = Task { @MainActor in
            do {
                let outcome = try await work.run(store: store)
                try Task.checkCancellation()
                guard active == id else { return }
                switch outcome {
                case .translated(let next): try finish(next, id: id)
                case .system(let request):
                    // A visible translationTask can prepare a missing pack and continue this exact request.
                    system = request
                }
            } catch { fail(error, id: id) }
        }
    }

    private func finish(_ next: TranslationResult, id: UUID) throws {
        guard active == id else { return }
        try commit(result, next)
        reset()
    }

    private func fail(_ failure: Error, id: UUID) {
        guard active == id else { return }
        stop()
        if case TranslationError.reviewConflict = failure { conflict = true; draft = nil }
        sameLanguage = failure is ReaderRetranslation.SameLanguage
        if !(failure is CancellationError) { error = failure.localizedDescription }
    }
}

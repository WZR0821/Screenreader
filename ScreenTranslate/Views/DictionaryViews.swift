import SwiftUI
import AVFoundation
@preconcurrency import Translation

/// Lays its children out in rows, wrapping like text.
struct FlowLayout: Layout {
    var spacing: CGFloat = 0
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0, x + size.width > width { y += line + lineSpacing; x = 0; line = 0 }
            x += size.width + spacing; line = max(line, size.height); widest = max(widest, x)
        }
        return CGSize(width: width.isFinite ? width : widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX { y += line + lineSpacing; x = bounds.minX; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing; line = max(line, size.height)
        }
    }
}

/// Reads a word aloud with the system voice, offline, and says which entry
/// is being read so its button can show it (2.2).
@MainActor
final class Pronunciation: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Pronunciation()
    @Published private(set) var speaking: String?
    private let synthesizer = AVSpeechSynthesizer()

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    static func speak(_ entry: DictionaryEntry) { shared.speak(entry) }

    func speak(_ entry: DictionaryEntry) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: entry.language == .japanese ? (entry.reading ?? entry.headword) : entry.headword)
        utterance.voice = AVSpeechSynthesisVoice(language: DictionaryAILookup.voiceLanguage(entry))
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        speaking = entry.id
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    private func finished() {
        if !synthesizer.isSpeaking { speaking = nil }
    }
}

/// One request to the AI model for the dictionary, with the model chosen for
/// 词典 (or the translation model) and the user's key, streamed.
@MainActor
enum DictionaryAIRequest {
    static let missingModel = "需要先在“设置 › AI 大模型”填好模型和密钥。词库里的读音和释义不受影响。"

    /// Partial text of one try; a retry starts again from nothing.
    typealias Progress = @Sendable (_ attempt: Int, _ text: String) -> Void

    static func credentials(_ store: SettingsStore) -> (AppSettings, String)? {
        guard let (settings, key) = try? store.credentials() else { return nil }
        return (settings.forDictionary, key)
    }

    /// One answer. A try that fails in a way a second try can fix (a dropped
    /// connection, a busy server, a reply cut short to a lone "•") is made
    /// once more; a slow model is not asked twice.
    static func run(_ input: String, instructions: String, credentials: (AppSettings, String),
                    accept: @escaping @Sendable (String) -> Bool = { DictionaryReplyCheck.isUsable($0) },
                    onPartial: Progress? = nil) async throws -> String {
        var attempt = 0
        while true {
            let current = attempt
            do {
                let reply = try await once(input, instructions: instructions, credentials: credentials,
                                           onPartial: onPartial.map { handler in { @Sendable text in handler(current, text) } })
                guard accept(reply) else { throw DictionaryAIError.incomplete }
                return reply
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                guard attempt == 0, DictionaryReplyCheck.isRetryable(error),
                      error as? TranslationError != .timeout else { throw error }
                attempt += 1
                try await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private static func once(_ input: String, instructions: String, credentials: (AppSettings, String),
                             onPartial: APIClient.PartialHandler?) async throws -> String {
        let client: APIClient
        #if DEBUG
        client = DebugFixtures.enabled ? DebugFixtures.client() : APIClient()
        #else
        client = APIClient()
        #endif
        let reply = try await client.ask(input, instructions: instructions, settings: credentials.0, apiKey: credentials.1,
                                         timeout: 45, onPartial: onPartial)
        try Task.checkCancellation()
        return reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A reading as shown: IPA in slashes for English, kana and pinyin as they are.
func dictionaryReading(_ reading: String, english: Bool) -> String {
    english && !reading.hasPrefix("/") ? "/\(reading)/" : reading
}

/// One dictionary entry: headword, reading, meanings grouped by part of
/// speech, where they come from, and on request what an AI model adds.
struct DictionaryEntryCard: View {
    @Environment(\.readerReduceMotion) private var reducedMotion
    @Environment(\.appTheme) private var theme
    @ObservedObject var dictionary = DictionaryService.shared
    @ObservedObject private var voice = Pronunciation.shared
    let entry: DictionaryEntry
    /// The sentence the word was tapped in, for 在这句话里的意思 and 生词本.
    var context: String? = nil
    var store: SettingsStore? = nil

    private var saved: Bool { dictionary.isSaved(entry) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if LiquidGlass.isActive {
                // 2.4: the entry on a glass card, the AI tiles below it on the page.
                entryBody.padding(ReaderDesign.inset).frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(RoundedRectangle(cornerRadius: LiquidGlass.cardRadius, style: .continuous), fallback: Theme.card)
                    .reveal(0)
                DictionaryAISection(entry: entry, context: context, store: store ?? SettingsStore.shared)
                    .padding(.top, 14)
                    .reveal(2)
            } else {
                entryBody
                DictionaryAISection(entry: entry, context: context, store: store ?? SettingsStore.shared)
                    .padding(.top, 22)
                    .reveal(2)
            }
        }
    }

    @ViewBuilder private var entryBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            // On glass the whole card comes in instead.
            header.reveal(LiquidGlass.isActive ? nil : 0)
            if let message = dictionary.storageError { ErrorBanner(message: message) }
            if let note = entry.note {
                Label(note, systemImage: "arrow.uturn.backward").font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .accessibilityIdentifier("dictionaryFormNote")
            }
            if !entry.otherForms.isEmpty {
                Text("也写作 " + entry.otherForms.prefix(4).joined(separator: "、")).font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            senses.padding(.top, 16).accessibilityIdentifier("dictionarySenses").reveal(1)
            if !entry.tags.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(entry.tags, id: \.self) { tag in
                        Text(tag).font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                }.padding(.top, 12)
            }
            source.padding(.top, 14)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(entry.headword).font(.title.bold()).textSelection(.enabled)
                    .accessibilityIdentifier("dictionaryHeadword")
                if let reading = entry.reading, !reading.isEmpty, reading != entry.headword {
                    Text(dictionaryReading(reading, english: entry.language == .english))
                        .font(.title3).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            Button { Pronunciation.speak(entry) } label: {
                Image(systemName: "speaker.wave.2").font(.title3)
                    .symbolEffect(.variableColor.iterative, isActive: !reducedMotion && voice.speaking == entry.id)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.foregroundStyle(theme.accent).accessibilityLabel("朗读").accessibilityIdentifier("dictionarySpeak")
            Button { withAnimation(Motion.animation()) { dictionary.toggleSaved(entry, sentence: context) } } label: {
                Image(systemName: saved ? "star.fill" : "star").font(.title3)
                    .contentTransition(reducedMotion ? .identity : .symbolEffect(.replace))
                    .symbolEffect(.bounce, value: !reducedMotion && saved)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.foregroundStyle(saved ? theme.scanLine : theme.accent).accessibilityLabel(saved ? "移出收藏" : "加入收藏")
                .accessibilityIdentifier("dictionarySaveWord")
                .sensoryFeedback(.impact(weight: .light), trigger: saved)
                .padding(.trailing, -10)
        }.buttonStyle(.plain)
    }

    /// Meanings under their part of speech, as a printed dictionary sets
    /// them: "动词" once, then its numbered meanings.
    private var senses: some View {
        let groups = DictionarySenseGroup.groups(entry.senses)
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 7) {
                    if !group.pos.isEmpty {
                        posLabel(group.pos)
                    }
                    ForEach(Array(group.senses.enumerated()), id: \.offset) { index, sense in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if group.senses.count > 1 {
                                Text("\(index + 1)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                    .frame(width: 18, alignment: .leading)
                            }
                            Text(sense.text.isEmpty ? sense.english.joined(separator: "; ") : sense.text)
                                .font(.body).lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func posLabel(_ pos: String) -> some View {
        let english = entry.language == .english && pos.unicodeScalars.allSatisfy(\.isASCII)
        return Text(pos).font(.subheadline.weight(.semibold)).italic(english).foregroundStyle(.secondary)
    }

    /// Where the entry comes from, in one quiet line.
    @ViewBuilder private var source: some View {
        if entry.isAIEntry {
            Label("由 AI 查得，仅供参考", systemImage: "sparkles")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("dictionaryAIEntryNote")
        } else if entry.generatedGlosses {
            Label("JMdict · 中文释义由 AI 依据英文释义生成，仅供参考", systemImage: "books.vertical")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Label("ECDICT 英汉词库", systemImage: "books.vertical")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Senses in runs of the same part of speech.
struct DictionarySenseGroup {
    var pos: String
    var senses: [DictionarySense]

    static func groups(_ senses: [DictionarySense]) -> [DictionarySenseGroup] {
        var groups: [DictionarySenseGroup] = []
        for sense in senses {
            if let last = groups.last, last.pos == sense.pos { groups[groups.count - 1].senses.append(sense) }
            else { groups.append(DictionarySenseGroup(pos: sense.pos, senses: [sense])) }
        }
        return groups
    }
}

/// The boxes the AI writes into: rounder on glass, as the cards around them.
private enum AIBox {
    static var radius: CGFloat { LiquidGlass.isActive ? 20 : 14 }
}

/// What the miss page shows under the word, for its motion.
private struct MissState: Equatable {
    var refusal: String?, unformatted: String?, failure: String?, translation: String?
}

/// An AI tile's surface. From iOS 26 each tile is a piece of glass and the
/// chosen one is tinted with the theme colour; the tint flows from tile to
/// tile, as one glass shape moving between them. Before, a filled tile with
/// the highlight sliding across.
private struct TileSurface: ViewModifier {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    static let radius: CGFloat = 18
    var selected: Bool
    var id: String
    var accent: Color
    var selection: Namespace.ID

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        content
            .background(selected ? theme.upperBackground : theme.lowerCard, in: shape)
            .overlay {
                if !selected {
                    shape.strokeBorder(theme.lowerSeparator, lineWidth: 0.7)
                }
            }
            .overlay(alignment: .bottom) {
                Capsule()
                    .fill(theme.scanLine)
                    .frame(height: 2.5)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 5)
                    .scaleEffect(x: selected ? 1 : 0.001, y: 1, anchor: .center)
                    .opacity(selected ? 1 : 0)
                    .shadow(color: selected && !reduceMotion ? theme.scanLine.opacity(0.45) : .clear, radius: 5)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: selected)
                    .allowsHitTesting(false)
            }
    }
}

/// 变形, 详解, 例句, 近义词 (and 在这句话里 when the word came from a
/// sentence). 变形 is made on the phone when the word's forms are known;
/// the rest are asked only when pressed, streamed, checked and kept, with a
/// retry when an answer fails and 重新生成 for one kept before.
/// Report the minimum width for equal columns to ViewThatFits. Padding
/// stays fixed when a label shrinks. The other candidate is a real VStack.
private struct TileRow: Layout {
    static let minimumScale: CGFloat = 0.72
    static let inset: CGFloat = 6
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let count = CGFloat(subviews.count)
        let gaps = spacing * (count - 1)
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let minimum = (widest - 2 * Self.inset) * Self.minimumScale + 2 * Self.inset
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? (minimum * count + gaps)
        let share = max(0, width - gaps) / count
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: share, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let share = max(0, bounds.width - spacing * CGFloat(subviews.count - 1)) / CGFloat(subviews.count)
        for (index, child) in subviews.enumerated() {
            child.place(at: CGPoint(x: bounds.minX + CGFloat(index) * (share + spacing), y: bounds.minY),
                        anchor: .topLeading, proposal: ProposedViewSize(width: share, height: bounds.height))
        }
    }
}

struct DictionaryAISection: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.readerReduceMotion) private var reducedMotion
    @ObservedObject var dictionary = DictionaryService.shared
    let entry: DictionaryEntry
    let context: String?
    @ObservedObject var store: SettingsStore
    @Namespace private var selection
    @State private var open: DictionaryAIKind?
    @State private var text = ""
    @State private var attempt = 0
    @State private var working = false
    @State private var failure: String?
    @State private var canRetry = false
    @State private var kept = false
    @State private var engine = ""
    /// Each request has its own number; an answer to an older one is dropped
    /// (2.1 let a cancelled request clear the state of the next one).
    @State private var request = UUID()
    @State private var task: Task<Void, Never>?
    @State private var forms: [DictionaryFormRow]?
    @State private var formsLoaded = false

    private var kinds: [DictionaryAIKind] {
        DictionaryAIKind.allCases.filter { kind in
            switch kind {
            case .inContext: return context?.isEmpty == false
            case .forms: return entry.language != .chinese
            default: return true
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                if typeSize < .accessibility2 {
                    TileRow { ForEach(kinds) { tile($0, stacked: false) } }
                }
                VStack(spacing: 8) { ForEach(kinds) { tile($0, stacked: true) } }
            }
            .glassGroup(spacing: 8)
            if let open {
                panel(open)
                    .transition(.lift(y: -6, scale: 0.98, anchor: .top))
            }
        }
        .motion(.timingCurve(0.3, 0.8, 0.2, 1.0, duration: 0.26), value: open)
        .sensoryFeedback(.selection, trigger: open)
        .onDisappear { stop() }
        .task(id: entry.id) {
            stop(); open = nil; text = ""; failure = nil; forms = nil; formsLoaded = false
            let found = await dictionary.localForms(for: entry)
            guard !Task.isCancelled else { return }
            forms = found; formsLoaded = true
        }
    }

    private func tile(_ kind: DictionaryAIKind, stacked: Bool) -> some View {
        let selected = open == kind
        let layout = stacked
            ? AnyLayout(HStackLayout(spacing: 10))
            : AnyLayout(VStackLayout(spacing: 6))
        return Button {
            dictionary.noteLookup(entry)
            show(kind)
        } label: {
            layout {
                Image(systemName: kind.systemImage)
                    .scaledFont(size: 24, weight: .medium, relativeTo: .title3, maxSize: 28)
                    .frame(height: stacked ? nil : 28, alignment: .center)
                    .foregroundStyle(selected ? theme.upperText : theme.lowerAccent)
                Text(kind.title)
                    .scaledFont(size: 16, weight: .semibold, relativeTo: .callout, maxSize: 24)
                    .lineLimit(1)
                    .minimumScaleFactor(TileRow.minimumScale)
                if stacked { Spacer(minLength: 0) }
            }
            .padding(.horizontal, stacked ? 14 : TileRow.inset)
            .padding(.vertical, stacked ? 6 : 10)
            .frame(maxWidth: .infinity, minHeight: stacked ? 50 : 78)
            .foregroundStyle(selected ? theme.upperText : theme.lowerText)
            .modifier(TileSurface(selected: selected, id: kind.rawValue, accent: theme.upperBackground, selection: selection))
            .contentShape(RoundedRectangle(cornerRadius: TileSurface.radius, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.96, glass: true))
        .accessibilityLabel(kind.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("dictionaryAI-" + kind.rawValue)
    }

    private var aiFootnote: some View {
        Text(kept ? "由 AI 生成 · 存在本机" : "由 AI 生成 · \(engine)")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    private func regenerateButton(_ kind: DictionaryAIKind) -> some View {
        Button { ask(kind, force: true) } label: {
            Label("重新生成", systemImage: "arrow.clockwise").font(.caption.weight(.medium))
        }
        .buttonStyle(.borderless).tint(theme.accent).fixedSize()
        .accessibilityIdentifier("dictionaryAIRegenerate")
    }

    @ViewBuilder private func panel(_ kind: DictionaryAIKind) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if kind == .forms, let forms {
                DictionaryFormsTable(rows: forms)
                Label(DictionaryForms.source(for: entry), systemImage: "iphone")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                if working { Button("停止") { stop() }.accessibilityIdentifier("stopDictionaryDetail") }
                if working && text.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(kind.loadingTitle)
                            .scaledFont(size: 20, weight: .semibold, relativeTo: .headline, maxSize: 24)
                            .foregroundStyle(theme.lowerText)
                            .accessibilityIdentifier("dictionaryAILoadingTitle")
                        OrangeShimmerSkeleton(
                            widths: [0.55, 1.0, 0.78],
                            baseColor: theme.lowerSeparator,
                            sweepColor: theme.scanLine,
                            reduceMotionOverride: reducedMotion
                        )
                    }
                    .padding(.vertical, 6)
                }
                if !text.isEmpty {
                    StreamingLinesText(text: text)
                        .accessibilityIdentifier("dictionaryAIText")
                }
                if let failure {
                    VStack(alignment: .leading, spacing: 10) {
                        Label { Text(failure).foregroundStyle(.primary) } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("dictionaryAIFailure")
                            .transition(.lift)
                        if canRetry {
                            Button { ask(kind, force: true) } label: {
                                Label("重试", systemImage: "arrow.clockwise").font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.bordered).tint(theme.accent).controlSize(.small)
                            .accessibilityIdentifier("dictionaryAIRetry")
                        }
                    }
                }
                if !working && failure == nil && !text.isEmpty {
                    // A long model name moves the button below instead of running into it.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 8) {
                            aiFootnote
                            Spacer(minLength: 8)
                            regenerateButton(kind)
                        }
                        VStack(alignment: .leading, spacing: 6) { aiFootnote; regenerateButton(kind) }
                    }
                }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
        .motion(.easeInOut(duration: 0.25), value: failure)
        .motion(.timingCurve(0.3, 0.8, 0.2, 1.0, duration: 0.26), value: text.isEmpty)
    }

    private func show(_ kind: DictionaryAIKind) {
        if open == kind {
            // A second press closes it; while an answer is coming it waits.
            guard !working else { return }
            stop(); open = nil; return
        }
        stop()
        open = kind
        ask(kind, force: false)
    }

    private func stop() {
        task?.cancel(); task = nil
        request = UUID()
        working = false
    }

    private func ask(_ kind: DictionaryAIKind, force: Bool) {
        task?.cancel()
        let id = UUID()
        request = id
        failure = nil; canRetry = false; text = ""; kept = false; attempt = 0
        task = Task { await load(kind, force: force, id: id) }
    }

    private func load(_ kind: DictionaryAIKind, force: Bool, id: UUID) async {
        if kind == .forms && !force {
            if !formsLoaded {
                let found = await dictionary.localForms(for: entry)
                guard request == id else { return }
                forms = found; formsLoaded = true
            }
            if forms != nil { return }
        }
        let key = DictionaryService.noteKey(entry, kind: kind, context: context)
        if !force, let saved = dictionary.note(for: key) {
            text = saved; kept = true; return
        }
        guard let credentials = DictionaryAIRequest.credentials(store) else {
            failure = DictionaryAIRequest.missingModel; canRetry = false; return
        }
        var language = credentials.0.target
        // A word is not explained in its own language (an AI entry says which language it is).
        let english = entry.language == .english && (entry.aiLanguage ?? "English").lowercased().hasPrefix("english")
        if (english && language == .english) || (entry.language == .japanese && language == .japanese) {
            language = .simplifiedChinese
        }
        let instructions = DictionaryPrompts.instructions(kind, entry: entry, language: language)
        let input = DictionaryPrompts.input(kind, entry: entry, context: context)
        engine = credentials.0.engineLabel
        working = true
        do {
            var reply = try await DictionaryAIRequest.run(input, instructions: instructions, credentials: credentials,
                                                          onPartial: { attempt, partial in
                Task { @MainActor in progress(partial, attempt: attempt, id: id) }
            })
            guard request == id else { return }
            if kind == .examples {
                reply = DictionaryReplyCheck.examples(reply, entry: entry, forms: forms?.map(\.form) ?? [])
            }
            text = reply
            dictionary.saveNote(reply, for: key)
        } catch {
            guard request == id, !(error is CancellationError) else { return }
            text = ""
            failure = DictionaryReplyCheck.message(error)
            // A missing key or model is fixed in 设置, not by asking again.
            let setup: [TranslationError] = [.missingKey, .missingModel, .credentialUnavailable]
            canRetry = !((error as? TranslationError).map(setup.contains) ?? false)
        }
        if request == id { working = false }
    }

    /// Streamed text of the request under way. A lone "•" (how a list starts)
    /// waits for the first words, and a retry replaces what came before.
    private func progress(_ partial: String, attempt: Int, id: UUID) {
        guard request == id, working, DictionaryReplyCheck.isUsable(partial) else { return }
        if attempt > self.attempt { self.attempt = attempt; text = partial }
        else if attempt == self.attempt, partial.count >= text.count { text = partial }
    }
}

/// 变形 made on the phone: each form beside its name, the reading under a
/// form with kanji, and the irregular ones marked.
private struct DictionaryFormsTable: View {
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.readerReduceMotion) private var reduceMotion
    let rows: [DictionaryFormRow]
    @State private var appeared = false

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 9) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if size.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name).font(.subheadline).foregroundStyle(.secondary)
                        form(row); reading(row); tag(row)
                    }.gridCellColumns(2).accessibilityElement(children: .combine)
                        .opacity(appeared || reduceMotion ? 1 : 0)
                        .offset(y: appeared || reduceMotion ? 0 : 8)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.24).delay(Double(min(index, 12)) * 0.045), value: appeared)
                } else {
                GridRow {
                    Text(row.name).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    // The reading beside the form; under it only when the row is too narrow.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) { form(row); reading(row); tag(row) }
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) { form(row); tag(row) }
                            reading(row)
                        }
                    }
                    .gridColumnAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .opacity(appeared || reduceMotion ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 8)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.24).delay(Double(min(index, 12)) * 0.045), value: appeared)
                }
            }
        }
        .onAppear { appeared = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dictionaryFormsTable")
    }

    private func form(_ row: DictionaryFormRow) -> some View {
        Text(row.form).font(.body.weight(.medium)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func reading(_ row: DictionaryFormRow) -> some View {
        if let reading = row.reading, reading != row.form {
            Text(reading).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func tag(_ row: DictionaryFormRow) -> some View {
        if row.irregular {
            Text("不规则").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// When the bundled dictionaries have no entry: AI 查词 writes one (kept on
/// the phone), with the system translation and dictionary beside it.
private struct DictionaryMissView: View {
    @Environment(\.readerReduceMotion) private var reducedMotion
    @Environment(\.appTheme) private var theme
    @ObservedObject var dictionary = DictionaryService.shared
    let word: String
    var context: String?
    /// Ask at once: the user already chose AI 查词 on the 词典 page.
    var startAI = false
    /// The bundled dictionaries have the word, but the user asked AI anyway.
    var inDictionary = false
    /// When embedded inside `DictionaryWordPage`'s split stage, the page owns the dark headword
    /// block above the orange line and switches directly to `DictionarySplitEntryBody` once resolved (E4).
    var embedInSplitPage = false
    var onResolvedEntry: ((DictionaryEntry) -> Void)? = nil
    @ObservedObject var store: SettingsStore
    @State private var aiEntry: DictionaryEntry?
    @State private var refusal: String?
    /// The word the refusal names as the one meant, when it is a real word.
    @State private var suggestion: String?
    /// The model answered, but not as a dictionary entry: shown as it is.
    @State private var unformatted: String?
    @State private var failure: String?
    @State private var working = false
    @State private var task: Task<Void, Never>?
    @State private var translation: String?
    @State private var configuration: TranslationSession.Configuration?
    @State private var showSystem = false
    /// The word this page has set up for: coming back from a page pushed on
    /// top (查“receive”) keeps the answer instead of asking again.
    @State private var prepared: String?
    @State private var requestID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let aiEntry {
                if embedInSplitPage {
                    DictionarySplitEntryBody(entry: aiEntry, context: context, store: store)
                        .transition(.lift)
                } else {
                    DictionaryEntryCard(entry: aiEntry, context: context, store: store)
                        .transition(.lift)
                }
            } else {
                if !embedInSplitPage {
                    Text(word).font(.title.bold()).textSelection(.enabled)
                }
                Text(inDictionary ? "让 AI 再查一遍这个词。" : "本机词库里没有这个词。").font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, embedInSplitPage ? 0 : 4)
                if let refusal {
                    Text(refusal).font(.body).fixedSize(horizontal: false, vertical: true)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .glassCard(RoundedRectangle(cornerRadius: AIBox.radius, style: .continuous), fallback: Color(uiColor: .tertiarySystemFill))
                        .padding(.top, 16)
                        .transition(.lift)
                        .accessibilityIdentifier("dictionaryAIRefusal")
                    // “seperate” is a misspelling of “separate”: one tap to the word meant.
                    if let suggestion {
                        NavigationLink { DictionaryWordPage(word: suggestion, ai: .ifMissing, store: store) } label: {
                            Label("查“\(suggestion)”", systemImage: "arrow.right.circle.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        .tint(theme.accent).padding(.top, 12)
                        .transition(.lift)
                        .accessibilityIdentifier("dictionaryAISuggestion")
                    }
                }
                if let unformatted {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("AI 没有按词典的格式写，下面是它的原话：").font(.caption).foregroundStyle(.secondary)
                        Text(unformatted).font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(RoundedRectangle(cornerRadius: AIBox.radius, style: .continuous), fallback: Color(uiColor: .tertiarySystemFill))
                    .padding(.top, 16)
                    .transition(.lift)
                    .accessibilityIdentifier("dictionaryAIUnformatted")
                }
                if working {
                    // 3.2: Below the dark headword, 34pt StageWords 「正在查」 + 3 varying-width orange-shimmer skeleton bars.
                    VStack(alignment: .leading, spacing: 16) {
                        StageWords(
                            upperText: "正在查",
                            lowerText: "正在查",
                            preferredSize: 34,
                            minSize: 26,
                            upperColor: theme.scanLine,
                            lowerColor: theme.lowerText,
                            lineColor: theme.scanLine,
                            reduceMotionOverride: reducedMotion,
                            accessibilityAnnouncement: "正在查\(word)"
                        )
                        OrangeShimmerSkeleton(
                            widths: [0.45, 1.0, 0.78],
                            baseColor: theme.lowerSeparator,
                            sweepColor: theme.scanLine,
                            reduceMotionOverride: reducedMotion
                        )
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: AIBox.radius, style: .continuous))
                    .padding(.top, 16)
                    .transition(.lift(y: 6, scale: 0.98))
                    .accessibilityIdentifier("dictionaryAILookupWorking")
                } else {
                    Button { lookUp() } label: {
                        Label(refusal == nil && unformatted == nil && failure == nil ? "AI 查词" : "再查一次", systemImage: "sparkles")
                    }
                    .buttonStyle(LinePrimaryButtonStyle(height: 58, cornerRadius: 20, fontSize: 19, variant: .primary, fullWidth: true))
                    .padding(.top, 20).accessibilityIdentifier("dictionaryAILookup")
                    .transition(.lift(y: 6, scale: 0.98))
                }
                if let failure {
                    Label { Text(failure).foregroundStyle(.primary) } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                        .transition(.lift)
                        .accessibilityIdentifier("dictionaryAIFailure")
                }
                if let translation {
                    LabeledContent("系统翻译", value: translation).font(.subheadline).padding(.top, 20)
                        .transition(.lift)
                        .accessibilityIdentifier("dictionaryMachineTranslation")
                }
                if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: word) {
                    Button { showSystem = true } label: { Label("查系统词典", systemImage: "character.book.closed") }
                        .font(.subheadline).tint(theme.accent).padding(.top, 14)
                }
            }
        }
        .motion(Motion.standard, value: working)
        .motion(Motion.standard, value: MissState(refusal: refusal, unformatted: unformatted, failure: failure, translation: translation))
        .task(id: word) {
            guard prepared != word else { return }
            prepared = word
            requestID = UUID(); task?.cancel(); working = false; configuration = nil
            refusal = nil; suggestion = nil; unformatted = nil; failure = nil; translation = nil
            aiEntry = dictionary.aiEntry(for: word)
            if let aiEntry {
                dictionary.noteLookup(aiEntry)
                onResolvedEntry?(aiEntry)
                return
            }
            if startAI { lookUp() }
            #if !targetEnvironment(simulator)
            configuration = .init(source: nil, target: Locale.Language(identifier: store.settings.target == .english ? "zh-Hans" : store.settings.target.languageCode))
            #endif
        }
        .onDisappear { requestID = UUID(); task?.cancel(); working = false; prepared = nil }
        .translationTask(configuration) { session in
            guard let response = try? await session.translate(word) else { return }
            await MainActor.run { if !Task.isCancelled && prepared == word { translation = response.targetText } }
        }
        .sheet(isPresented: $showSystem) { SystemDictionaryView(term: word).ignoresSafeArea().imageHandoffPresentation() }
    }

    private func lookUp() {
        guard !working else { return }
        failure = nil; unformatted = nil
        guard let credentials = DictionaryAIRequest.credentials(store) else { failure = DictionaryAIRequest.missingModel; return }
        let language = DictionaryAILookup.readerLanguage(for: word, target: credentials.0.target)
        let query = word
        let id = UUID(); requestID = id
        working = true
        task = Task {
            do {
                var instructions = DictionaryAILookup.instructions(language: language)
                // "NONE: …" is short but a whole answer.
                let accept: @Sendable (String) -> Bool = { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                var reply = try await DictionaryAIRequest.run(DictionaryAILookup.input(query), instructions: instructions,
                                                              credentials: credentials, accept: accept)
                guard requestID == id, !Task.isCancelled else { return }
                var parsed = DictionaryAILookup.parse(reply, query: query)
                if parsed == nil {
                    // Asked once more, reminded of the format.
                    instructions += "\n" + DictionaryAILookup.formatReminder
                    reply = try await DictionaryAIRequest.run(DictionaryAILookup.input(query), instructions: instructions,
                                                              credentials: credentials, accept: accept)
                    parsed = DictionaryAILookup.parse(reply, query: query)
                }
                guard requestID == id, !Task.isCancelled else { return }
                switch parsed {
                case .entry(let entry)?:
                    dictionary.saveAIEntry(reply, query: query, entry: entry)
                    dictionary.noteLookup(entry)
                    refusal = nil
                    withAnimation(Motion.animation()) { aiEntry = entry }
                    onResolvedEntry?(entry)
                case .notAWord(let reason)?:
                    let store = dictionary.store
                    let match = await Task.detached(priority: .userInitiated) {
                        DictionaryAILookup.suggestion(in: reason, query: query) { !store.lookup($0).isEmpty }
                    }.value
                    guard requestID == id, !Task.isCancelled else { return }
                    suggestion = match
                    refusal = reason
                case nil:
                    if DictionaryReplyCheck.isUsable(reply) { unformatted = reply }
                    else { failure = DictionaryReplyCheck.message(DictionaryAIError.incomplete) }
                }
            } catch is CancellationError {
            } catch { if requestID == id { failure = DictionaryReplyCheck.message(error) } }
            if requestID == id { working = false }
        }
    }
}

private struct SystemDictionaryView: UIViewControllerRepresentable {
    let term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController { UIReferenceLibraryViewController(term: term) }
    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}

/// Every entry a word gives, or what to do when there is none.
struct DictionaryResultsView: View {
    let word: String
    let entries: [DictionaryEntry]
    var context: String? = nil
    var ai: DictionaryAIStart = .never
    var store: SettingsStore = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if entries.isEmpty || ai == .always {
                DictionaryMissView(word: word, context: context, startAI: ai != .never, inDictionary: !entries.isEmpty, store: store)
            } else {
                ForEach(Array(entries.prefix(4).enumerated()), id: \.element.id) { index, entry in
                    if index > 0 && !LiquidGlass.isActive { Divider() }
                    DictionaryEntryCard(entry: entry, context: context, store: store)
                }
            }
        }
    }
}

/// 查词 from a translation: the source text as tappable words, and the entry
/// of the word tapped.
struct DictionaryLookupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @ObservedObject var dictionary = DictionaryService.shared
    let text: String
    var store: SettingsStore = .shared
    @State private var selected: Range<Int>?
    @State private var entries: [DictionaryEntry] = []
    @State private var word = ""
    @State private var looking = false
    @State private var lookupTask: Task<Void, Never>?
    @State private var lookupID = UUID()

    private var tokens: [DictionaryText.Token] { DictionaryText.tokens(String(text.prefix(3_000))) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("点按原文里的词").font(.caption).foregroundStyle(.secondary)
                    FlowLayout {
                        ForEach(tokens) { token in
                            if token.text.contains("\n") {
                                Color.clear.frame(width: 2000, height: 1)
                            } else if token.isWord {
                                Text(token.text).font(.title3)
                                    .padding(.vertical, 2)
                                    .background(isSelected(token) ? theme.accent.opacity(0.22) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 4))
                                    .onTapGesture { tap(token) }
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityIdentifier("dictionaryToken-\(token.range.lowerBound)")
                            } else {
                                Text(token.text).font(.title3).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .motion(.easeOut(duration: 0.18), value: selected)
                    .padding(14)
                    .glassCard(RoundedRectangle(cornerRadius: LiquidGlass.isActive ? 22 : 16, style: .continuous), fallback: Theme.card)
                    if looking { ProgressView().frame(maxWidth: .infinity).transition(.opacity) }
                    else if selected != nil {
                        // On glass each entry is a card of its own; one card around them would be glass on glass.
                        if LiquidGlass.isActive {
                            DictionaryResultsView(word: word, entries: entries, context: sentence, store: store)
                                .id(word)
                                .transition(.lift)
                        } else {
                            DictionaryResultsView(word: word, entries: entries, context: sentence, store: store)
                                .padding(16).background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .id(word)
                                .transition(.lift)
                        }
                    }
                }
                .motion(Motion.standard, value: word)
                .motion(Motion.quick, value: looking)
                .onDisappear { lookupTask?.cancel(); lookupID = UUID(); looking = false }
                .padding(20)
                .dictionaryTextSize()
            }.pageBackground()
                .navigationTitle("查词").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { DictionaryTextSizeButton() }
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
                .sensoryFeedback(.selection, trigger: selected)
        }
    }

    private func isSelected(_ token: DictionaryText.Token) -> Bool {
        guard let selected else { return false }
        return selected.overlaps(token.range)
    }

    /// The sentence around the selected word, for the AI explanation.
    private var sentence: String? {
        guard let selected else { return nil }
        let characters = Array(text)
        let stops: Set<Character> = ["。", "！", "？", ".", "!", "?", "\n"]
        var start = min(selected.lowerBound, characters.count), end = min(selected.upperBound, characters.count)
        while start > 0, !stops.contains(characters[start - 1]) { start -= 1 }
        while end < characters.count, !stops.contains(characters[end]) { end += 1 }
        if end < characters.count { end += 1 }
        return String(characters[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tap(_ token: DictionaryText.Token) {
        looking = true
        lookupTask?.cancel()
        let id = UUID(); lookupID = id
        lookupTask = Task {
            let found = await dictionary.lookup(in: String(text.prefix(3_000)), at: token.range.lowerBound)
            guard lookupID == id, !Task.isCancelled else { return }
            selected = found?.range ?? token.range
            entries = found?.entries ?? []
            let characters = Array(text)
            let range = selected ?? token.range
            word = String(characters[range.clamped(to: 0..<characters.count)])
            if let first = entries.first { dictionary.noteLookup(first) }
            looking = false
        }
    }
}

// MARK: - Split-Line Dictionary Headword & Body Components (3.0.0 (55))

/// Large headword, reading, pronunciation button, animated star bookmark, and optional
/// underlined context sentence rendered on the dark upper surface (09 & 11).
struct DictionaryDarkHeadwordBlock: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @ObservedObject var dictionary = DictionaryService.shared
    @ObservedObject private var voice = Pronunciation.shared

    let entry: DictionaryEntry
    var context: String? = nil
    var highlightWord: String? = nil
    var searchTerm: String = ""

    @State private var starScale: CGFloat = 1.0

    private var saved: Bool { dictionary.isSaved(entry) }

    var body: some View {
        let size = SplitLineMetrics.dictionaryHeadwordSize(for: entry.headword)
        let hit = DictionaryHit.find(searchTerm, headword: entry.headword, reading: entry.reading, language: entry.language)
        let partial = !hit.headword.isEmpty && hit.headword.first != (entry.headword.startIndex..<entry.headword.endIndex)
        VStack(alignment: .leading, spacing: 6) {
            Text(DictionaryHit.styled(entry.headword, ranges: partial ? hit.headword : [],
                                      base: partial ? theme.upperSecondary : theme.upperText, emphasis: theme.upperText))
                .scaledFont(size: size, weight: partial ? .regular : .semibold, relativeTo: .title, maxSize: 58)
                .transaction { $0.animation = nil }
                .foregroundStyle(theme.upperText)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .textSelection(.enabled)
                .accessibilityIdentifier("dictionaryHeadword")
                .reportLayoutFrame("dictionaryHeadword")

            HStack(spacing: 10) {
                if let reading = entry.reading, !reading.isEmpty, reading != entry.headword {
                    Text(DictionaryHit.styled(dictionaryReading(reading, english: entry.language == .english),
                                              ranges: hit.reading, base: theme.upperSecondary, emphasis: theme.upperText))
                        .scaledFont(size: 16, relativeTo: .body, maxSize: 28)
                        .transaction { $0.animation = nil }
                        .foregroundStyle(theme.upperSecondary)
                        .textSelection(.enabled)
                }
                Button {
                    dictionary.noteLookup(entry)
                    Pronunciation.speak(entry)
                } label: {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 17, weight: .medium))
                        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion && voice.speaking == entry.id)
                        .foregroundStyle(theme.upperText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("朗读")
                .accessibilityIdentifier("dictionarySpeak")
                .reportLayoutFrame("dictionarySpeak")

                Spacer(minLength: 8)

                Button {
                    dictionary.noteLookup(entry)
                    let willSave = !saved
                    dictionary.toggleSaved(entry, sentence: context)
                    animateStar()
                    LineToastCenter.shared.show(willSave ? "已收藏" : "已移出收藏", systemImage: willSave ? "star.fill" : "star")
                } label: {
                    Image(systemName: saved ? "star.fill" : "star")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(saved ? theme.scanLine : theme.upperText)
                        .scaleEffect(starScale)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(saved ? "移出收藏" : "加入收藏")
                .accessibilityIdentifier("dictionarySaveWord")
                .reportLayoutFrame("dictionarySaveWord")
                .sensoryFeedback(.impact(weight: .light), trigger: saved)
            }
            .frame(minHeight: 44)

            if let context, !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                highlightedContextText(context)
                    .scaledFont(size: 16.5, relativeTo: .body, maxSize: 28)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .accessibilityIdentifier("dictionaryContextSentence")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func animateStar() {
        guard !reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.13)) { starScale = 1.28 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(130))
            withAnimation(.easeIn(duration: 0.13)) { starScale = 1.0 }
        }
    }

    private func highlightedContextText(_ sentence: String) -> Text {
        let targets = [highlightWord, entry.headword].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var attributed = AttributedString(sentence)
        attributed.foregroundColor = theme.upperSecondary
        for target in targets {
            if let range = attributed.range(of: target, options: [.caseInsensitive]) {
                attributed[range].foregroundColor = theme.upperText
                attributed[range].underlineStyle = .single
                attributed[range].underlineColor = theme.scanLineUIColor
                break
            }
        }
        return Text(attributed)
    }
}

/// Lower half content of a dictionary entry: senses grouped by part of speech,
/// four/five action tiles (变形/详解/例句/近义词/+在这句话里), and source footnote.
struct DictionarySplitEntryBody: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var dictionary = DictionaryService.shared
    let entry: DictionaryEntry
    var context: String? = nil
    var store: SettingsStore = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message = dictionary.storageError {
                ErrorBanner(message: message).padding(.bottom, 12)
            }
            if let note = entry.note {
                Label(note, systemImage: "arrow.uturn.backward")
                    .font(.subheadline)
                    .foregroundStyle(theme.lowerSecondary)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("dictionaryFormNote")
            }
            if !entry.otherForms.isEmpty {
                Text("也写作 " + entry.otherForms.prefix(4).joined(separator: "、"))
                    .font(.subheadline)
                    .foregroundStyle(theme.lowerSecondary)
                    .padding(.bottom, 8)
            }

            let groups = DictionarySenseGroup.groups(entry.senses)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    VStack(alignment: .leading, spacing: 4) {
                        if !group.pos.isEmpty {
                            let english = entry.language == .english && group.pos.unicodeScalars.allSatisfy(\.isASCII)
                            Text(group.pos)
                                .scaledFont(size: 14, weight: .semibold, relativeTo: .subheadline, maxSize: 24)
                                .italic(english)
                                .foregroundStyle(theme.lowerAccent)
                        }
                        ForEach(Array(group.senses.enumerated()), id: \.offset) { index, sense in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if group.senses.count > 1 {
                                    Text("\(index + 1)")
                                        .scaledFont(size: 15, relativeTo: .subheadline, maxSize: 24)
                                        .monospacedDigit()
                                        .foregroundStyle(theme.lowerSecondary)
                                        .frame(minWidth: 20, alignment: .leading)
                                }
                                Text(sense.text.isEmpty ? sense.english.joined(separator: "; ") : sense.text)
                                    .scaledFont(size: 20, relativeTo: .title3, maxSize: 34)
                                    .foregroundStyle(theme.lowerText)
                                    .lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 16)
            .accessibilityIdentifier("dictionarySenses")

            DictionaryAISection(entry: entry, context: context, store: store)

            if !entry.tags.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(entry.tags, id: \.self) { tag in
                        Text(tag).font(.caption).foregroundStyle(theme.lowerSecondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(theme.lowerSeparator, in: Capsule())
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 12)
            }

            sourceLine
                .padding(.horizontal, 6)
                .padding(.top, 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var sourceLine: some View {
        if entry.isAIEntry {
            Text("由 AI 查得，仅供参考")
                .scaledFont(size: 12.5, relativeTo: .caption, maxSize: 20)
                .foregroundStyle(theme.lowerSecondary)
                .accessibilityIdentifier("dictionaryAIEntryNote")
                .reportLayoutFrame("dictionaryAIEntryNote")
        } else if entry.generatedGlosses {
            Text("JMdict · 中文释义由 AI 依据英文释义生成，仅供参考")
                .scaledFont(size: 12.5, relativeTo: .caption, maxSize: 20)
                .foregroundStyle(theme.lowerSecondary)
        } else {
            Text("ECDICT 英汉词库")
                .scaledFont(size: 12.5, relativeTo: .caption, maxSize: 20)
                .foregroundStyle(theme.lowerSecondary)
        }
    }
}

/// A word looked up by its text (11词条-从译文进来.png).
struct DictionaryWordPage: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var dictionary = DictionaryService.shared
    let word: String
    var context: String? = nil
    var ai: DictionaryAIStart = .never
    var store: SettingsStore = .shared
    @State private var entries: [DictionaryEntry]?
    @State private var resolvedAIEntry: DictionaryEntry?
    @State private var measuredHeadHeight: CGFloat = 0

    private var primaryEntry: DictionaryEntry? {
        if let resolvedAIEntry { return resolvedAIEntry }
        guard ai != .always else { return nil }
        return entries?.first
    }

    var body: some View {
        GeometryReader { proxy in
            let safeTop = proxy.safeAreaInsets.top
            let headTop = SplitLineMetrics.headerTop(topInset: safeTop) + 60
            let lineY: CGFloat = {
                if measuredHeadHeight > 0 {
                    if primaryEntry != nil {
                        return SplitLineMetrics.entryDetailY(topInset: safeTop, measuredBottom: headTop + measuredHeadHeight)
                    }
                    // E4: While AI is looking up a word, place the orange line neatly below the dark headword.
                    return max(SplitLineMetrics.compactHeaderY(topInset: safeTop) + 46, headTop + measuredHeadHeight + 24)
                }
                if primaryEntry != nil {
                    return SplitLineMetrics.entryDetailY(topInset: safeTop)
                }
                return SplitLineMetrics.compactHeaderY(topInset: safeTop) + 84
            }()

            LocalSplitStageView(lineY: lineY) { topInset, _ in
                ZStack(alignment: .topLeading) {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(LineCircleButtonStyle(onDarkSurface: true, diameter: 48, iconSize: 20))
                        .accessibilityLabel("返回")
                        .accessibilityIdentifier("dictionaryDetailBack")

                        Spacer()

                        DictionaryTextSizeButton(onDarkSurface: true)
                    }
                    .padding(.horizontal, 16)
                    .offset(y: SplitLineMetrics.headerTop(topInset: topInset))

                    Group {
                        if let primary = primaryEntry {
                            DictionaryDarkHeadwordBlock(dictionary: dictionary, entry: primary, context: context, highlightWord: word)
                        } else {
                            // E4: Show the queried word above the orange line while AI lookup runs.
                            VStack(alignment: .leading, spacing: 6) {
                                Text(word)
                                    .scaledFont(size: SplitLineMetrics.dictionaryHeadwordSize(for: word), weight: .semibold, relativeTo: .title, maxSize: 58)
                                    .foregroundStyle(theme.upperText)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.75)
                                    .textSelection(.enabled)
                                    .accessibilityIdentifier("dictionaryPendingHeadword")
                                if let context, !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(context)
                                        .scaledFont(size: 16.5, relativeTo: .body, maxSize: 28)
                                        .foregroundStyle(theme.upperSecondary)
                                        .lineSpacing(6)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.top, 4)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .dictionaryTextSize()
                    .padding(.horizontal, 22)
                    .background {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { measuredHeadHeight = geo.size.height }
                                .onChange(of: geo.size.height) { _, h in measuredHeadHeight = h }
                        }
                    }
                    .offset(y: SplitLineMetrics.headerTop(topInset: topInset) + 60)
                }
            } lower: { bottomInset, _ in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        if let resolvedAIEntry {
                            DictionarySplitEntryBody(dictionary: dictionary, entry: resolvedAIEntry, context: context, store: store)
                        } else if let entries {
                            if entries.isEmpty || ai == .always {
                                DictionaryMissView(
                                    dictionary: dictionary,
                                    word: word,
                                    context: context,
                                    startAI: ai != .never,
                                    inDictionary: !entries.isEmpty,
                                    embedInSplitPage: true,
                                    onResolvedEntry: { entry in
                                        withAnimation(Motion.animation()) { resolvedAIEntry = entry }
                                    },
                                    store: store
                                )
                            } else {
                                DictionarySplitEntryBody(dictionary: dictionary, entry: entries[0], context: context, store: store)
                                ForEach(Array(entries.dropFirst().prefix(3))) { extra in
                                    Rectangle().fill(theme.lowerSeparator).frame(height: 0.7)
                                    DictionaryEntryCard(dictionary: dictionary, entry: extra, context: context, store: store)
                                }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 16) {
                                StageWords(
                                    upperText: "正在查",
                                    lowerText: "正在查",
                                    preferredSize: 34,
                                    minSize: 26,
                                    upperColor: theme.scanLine,
                                    lowerColor: theme.lowerText,
                                    lineColor: theme.scanLine,
                                    accessibilityAnnouncement: "正在查\(word)"
                                )
                                OrangeShimmerSkeleton(
                                    widths: [0.48, 1.0, 0.76],
                                    baseColor: theme.lowerSeparator,
                                    sweepColor: theme.scanLine
                                )
                            }
                            .padding(.top, 24)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
                    .padding(.bottom, max(bottomInset, 24) + 24)
                    .dictionaryTextSize()
                }
            }
        }
        .enableInteractivePopGesture(true)
        .lineToastHost(bottomOffset: 112)
        .task(id: word) {
            resolvedAIEntry = nil
            let found = await dictionary.lookup(word)
            entries = found
            if ai != .always, let first = found.first {
                dictionary.noteLookup(first)
            } else if let cached = dictionary.aiEntry(for: word) {
                resolvedAIEntry = cached
                dictionary.noteLookup(cached)
            }
        }
    }
}

struct DictionaryEntryPage: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var dictionary = DictionaryService.shared
    let entry: DictionaryEntry
    var context: String? = nil
    var store: SettingsStore = .shared
    @State private var measuredHeadHeight: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let safeTop = proxy.safeAreaInsets.top
            let headTop = SplitLineMetrics.headerTop(topInset: safeTop) + 60
            let lineY = measuredHeadHeight > 0
                ? SplitLineMetrics.entryDetailY(topInset: safeTop, measuredBottom: headTop + measuredHeadHeight)
                : SplitLineMetrics.entryDetailY(topInset: safeTop)

            LocalSplitStageView(lineY: lineY) { topInset, _ in
                ZStack(alignment: .topLeading) {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(LineCircleButtonStyle(onDarkSurface: true, diameter: 48, iconSize: 20))
                        .accessibilityLabel("返回")
                        .accessibilityIdentifier("dictionaryDetailBack")

                        Spacer()

                        DictionaryTextSizeButton(onDarkSurface: true)
                    }
                    .padding(.horizontal, 16)
                    .offset(y: SplitLineMetrics.headerTop(topInset: topInset))

                    DictionaryDarkHeadwordBlock(entry: entry, context: context)
                        .dictionaryTextSize()
                        .padding(.horizontal, 22)
                        .background {
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear { measuredHeadHeight = geo.size.height }
                                    .onChange(of: geo.size.height) { _, h in measuredHeadHeight = h }
                            }
                        }
                        .offset(y: SplitLineMetrics.headerTop(topInset: topInset) + 60)
                }
            } lower: { bottomInset, _ in
                ScrollView(showsIndicators: false) {
                    DictionarySplitEntryBody(entry: entry, context: context, store: store)
                        .padding(.horizontal, 16)
                        .padding(.top, 18)
                        .padding(.bottom, max(bottomInset, 24) + 24)
                        .dictionaryTextSize()
                }
            }
        }
        .enableInteractivePopGesture(true)
        .lineToastHost(bottomOffset: 112)
        .onAppear { dictionary.noteLookup(entry) }
    }
}

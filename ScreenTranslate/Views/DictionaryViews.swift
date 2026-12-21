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
            }.foregroundStyle(theme.accent).accessibilityLabel(saved ? "移出生词本" : "加入生词本")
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
    static var radius: CGFloat { LiquidGlass.isActive ? 16 : 12 }
    var selected: Bool
    var id: String
    var accent: Color
    var selection: Namespace.ID

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        if LiquidGlass.isActive {
            content
                .glassCard(shape, tint: selected ? accent : nil, interactive: true, readable: false) {
                    $0.background(selected ? accent : Color(uiColor: .tertiarySystemFill), in: shape)
                }
                .glassIdentity(selected ? "selectedTile" : id, in: selection)
        } else {
            content.background {
                ZStack {
                    shape.fill(Color(uiColor: .tertiarySystemFill))
                    if selected {
                        // The highlight slides from the last tile to this one.
                        shape.fill(accent).matchedGeometryEffect(id: "selectedTile", in: selection)
                    }
                }
            }
        }
    }
}

/// 变形, 详解, 例句, 近义词 (and 在这句话里 when the word came from a
/// sentence). 变形 is made on the phone when the word's forms are known;
/// the rest are asked only when pressed, streamed, checked and kept, with a
/// retry when an answer fails and 重新生成 for one kept before.
/// The AI tiles: side by side in equal shares, or one under another when a
/// title would not fit its share even at the 0.7 its text may shrink to (five
/// tiles with 在这句话里 at 很大 on a 375-point phone).
private struct TileRow: Layout {
    var stacked: Bool
    var spacing: CGFloat = 8
    /// The tile's padding, which does not shrink with its title.
    private let inset: CGFloat = 12

    private func isStacked(_ width: CGFloat?, _ subviews: Subviews) -> Bool {
        guard !stacked else { return true }
        guard let width, width.isFinite, !subviews.isEmpty else { return false }
        let share = (width - spacing * CGFloat(subviews.count - 1)) / CGFloat(subviews.count)
        return subviews.contains { ($0.sizeThatFits(.unspecified).width - inset) * 0.7 + inset > share + 0.5 }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +)
        let gaps = spacing * CGFloat(max(subviews.count - 1, 0))
        if isStacked(proposal.width, subviews) {
            let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
            return CGSize(width: width, height: heights.reduce(0, +) + gaps)
        }
        let share = (width - gaps) / CGFloat(max(subviews.count, 1))
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: share, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if isStacked(bounds.width, subviews) {
            var y = bounds.minY
            for child in subviews {
                let height = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
                child.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
                y += height + spacing
            }
        } else {
            let share = (bounds.width - spacing * CGFloat(max(subviews.count - 1, 0))) / CGFloat(max(subviews.count, 1))
            var x = bounds.minX
            for child in subviews {
                child.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: share, height: bounds.height))
                x += share + spacing
            }
        }
    }
}

private struct DictionaryAISection: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var dictionary = DictionaryService.shared
    let entry: DictionaryEntry
    let context: String?
    @ObservedObject var store: SettingsStore
    @Namespace private var selection
    @ScaledMetric(relativeTo: .body) private var symbolHeight: CGFloat = 22
    @ScaledMetric(relativeTo: .caption) private var tileHeight: CGFloat = 56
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
            // One row while every title fits its share (it may shrink to 0.7);
            // otherwise, and from the second accessibility size, one under another.
            TileRow(stacked: typeSize >= .accessibility2) { ForEach(kinds) { tile($0) } }.glassGroup(spacing: 8)
            if let open {
                panel(open)
                    .transition(.lift(y: -6, scale: 0.98, anchor: .top))
            }
        }
        .motion(.snappy(duration: 0.32), value: open)
        .sensoryFeedback(.selection, trigger: open)
        .onDisappear { stop() }
        .task(id: entry.id) {
            stop(); open = nil; text = ""; failure = nil; forms = nil; formsLoaded = false
            let found = await dictionary.localForms(for: entry)
            guard !Task.isCancelled else { return }
            forms = found; formsLoaded = true
        }
    }

    private func tile(_ kind: DictionaryAIKind) -> some View {
        let selected = open == kind
        return Button { show(kind) } label: {
            VStack(spacing: 4) {
                // One height for every symbol, so the titles line up.
                Image(systemName: kind.systemImage).font(.body.weight(.medium)).frame(height: symbolHeight)
                Text(kind.title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: tileHeight)
            .foregroundStyle(selected ? theme.onAccent : theme.accent)
            .modifier(TileSurface(selected: selected, id: kind.rawValue, accent: theme.accent, selection: selection))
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
                if working && text.isEmpty { LoadingLines() }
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
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(RoundedRectangle(cornerRadius: AIBox.radius, style: .continuous), fallback: Color(uiColor: .tertiarySystemFill))
        .aiWorkingGlow(working, cornerRadius: AIBox.radius)
        .motion(.easeInOut(duration: 0.25), value: failure)
        .motion(Motion.standard, value: text.isEmpty)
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
    let rows: [DictionaryFormRow]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 9) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                if size.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name).font(.subheadline).foregroundStyle(.secondary)
                        form(row); reading(row); tag(row)
                    }.gridCellColumns(2).accessibilityElement(children: .combine)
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
                }
            }
        }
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
                DictionaryEntryCard(entry: aiEntry, context: context, store: store)
                    .transition(.lift)
            } else {
                Text(word).font(.title.bold()).textSelection(.enabled)
                Text(inDictionary ? "让 AI 再查一遍这个词。" : "本机词库里没有这个词。").font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 4)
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
                    // The entry being written: a card in its place, instead of a greyed-out button.
                    VStack(alignment: .leading, spacing: 14) {
                        Label("AI 正在查“\(word)”", systemImage: "sparkles")
                            .font(.subheadline.weight(.medium)).foregroundStyle(theme.accent)
                            .symbolEffect(.pulse, options: .repeating, isActive: !reducedMotion)
                        LoadingLines(widths: [0.45, 1, 0.8])
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(RoundedRectangle(cornerRadius: AIBox.radius, style: .continuous), fallback: Color(uiColor: .tertiarySystemFill))
                    .aiWorkingGlow(true, cornerRadius: AIBox.radius)
                    .padding(.top, 20)
                    .transition(.lift(y: 6, scale: 0.98))
                    .accessibilityIdentifier("dictionaryAILookupWorking")
                } else {
                    Button { lookUp() } label: {
                        Label(refusal == nil && unformatted == nil && failure == nil ? "AI 查词" : "再查一次", systemImage: "sparkles")
                            .font(.headline).foregroundStyle(theme.onAccent).frame(maxWidth: .infinity)
                    }
                    .glassButton(prominent: true) { $0.buttonStyle(.borderedProminent).buttonBorderShape(.roundedRectangle(radius: 14)) }
                    .controlSize(.large).tint(theme.accent)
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
            if let aiEntry { dictionary.noteLookup(aiEntry); return }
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

/// A word looked up by its text.
struct DictionaryWordPage: View {
    @ObservedObject var dictionary = DictionaryService.shared
    let word: String
    var context: String? = nil
    var ai: DictionaryAIStart = .never
    var store: SettingsStore = .shared
    @State private var entries: [DictionaryEntry]?

    var body: some View {
        ScrollView {
            Group {
                // 2.4: the entry builds up part by part (`reveal`) as the spinner fades.
                if let entries { DictionaryResultsView(word: word, entries: entries, context: context, ai: ai, store: store) }
                else { ProgressView().frame(maxWidth: .infinity).padding(.top, 40).transition(.opacity) }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
                .motion(Motion.quick, value: entries == nil)
                .dictionaryTextSize()
        }.pageBackground(Theme.canvas).navigationTitle(word).navigationBarTitleDisplayMode(.inline)
            // The headword is right below; the bar does not repeat it.
            .toolbar {
                ToolbarItem(placement: .principal) { Text("") }
                ToolbarItem(placement: .topBarTrailing) { DictionaryTextSizeButton() }
            }
            .task(id: word) {
                let found = await dictionary.lookup(word)
                entries = found
                // With AI 查词 the model's entry goes into 最近查过 instead.
                if ai != .always, let first = found.first { dictionary.noteLookup(first) }
            }
    }
}

struct DictionaryEntryPage: View {
    @ObservedObject var dictionary = DictionaryService.shared
    let entry: DictionaryEntry
    var store: SettingsStore = .shared
    var body: some View {
        ScrollView {
            DictionaryEntryCard(entry: entry, store: store).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
                .dictionaryTextSize()
        }.pageBackground(Theme.canvas).navigationTitle(entry.headword).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Text("") }
                ToolbarItem(placement: .topBarTrailing) { DictionaryTextSizeButton() }
            }
            .onAppear { dictionary.noteLookup(entry) }
    }
}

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
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += line + lineSpacing; x = 0; line = 0 }
            x += size.width + spacing; line = max(line, size.height); widest = max(widest, x)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += line + lineSpacing; x = bounds.minX; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing; line = max(line, size.height)
        }
    }
}

/// Reads a word aloud with the system voice, offline.
@MainActor
enum Pronunciation {
    private static let synthesizer = AVSpeechSynthesizer()
    static func speak(_ entry: DictionaryEntry) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: entry.language == .japanese ? (entry.reading ?? entry.headword) : entry.headword)
        utterance.voice = AVSpeechSynthesisVoice(language: DictionaryAILookup.voiceLanguage(entry))
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        synthesizer.speak(utterance)
    }
}

/// One request to the AI model for the dictionary, with the user's model
/// and key, streamed.
@MainActor
enum DictionaryAIRequest {
    static let missingModel = "需要先在“设置 › AI 大模型”填好模型和密钥。词库里的读音和释义不受影响。"

    static func credentials(_ store: SettingsStore) -> (AppSettings, String)? { try? store.credentials() }

    static func run(_ input: String, instructions: String, credentials: (AppSettings, String),
                    onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let client: APIClient
        #if DEBUG
        client = DebugFixtures.enabled ? DebugFixtures.client() : APIClient()
        #else
        client = APIClient()
        #endif
        let reply = try await client.ask(input, instructions: instructions, settings: credentials.0, apiKey: credentials.1,
                                         timeout: 45, onPartial: onPartial)
        try Task.checkCancellation()
        let clean = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw TranslationError.emptyResponse }
        return clean
    }
}

/// A reading as shown: IPA in slashes for English, kana as it is.
func dictionaryReading(_ reading: String, english: Bool) -> String {
    english && !reading.hasPrefix("/") ? "/\(reading)/" : reading
}

/// One dictionary entry: headword, reading, meanings, and on request what an
/// AI model adds about it.
struct DictionaryEntryCard: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var dictionary = DictionaryService.shared
    let entry: DictionaryEntry
    /// The sentence the word was tapped in, for 在这句话里的意思 and 生词本.
    var context: String? = nil
    var store: SettingsStore? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(entry.headword).font(.title.bold()).textSelection(.enabled)
                        .accessibilityIdentifier("dictionaryHeadword")
                    if let reading = entry.reading, !reading.isEmpty {
                        Text(dictionaryReading(reading, english: entry.language == .english))
                            .font(.title3).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                Spacer(minLength: 0)
                Button { Pronunciation.speak(entry) } label: {
                    Image(systemName: "speaker.wave.2").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
                }.foregroundStyle(theme.accent).accessibilityLabel("朗读").accessibilityIdentifier("dictionarySpeak")
                Button { dictionary.toggleSaved(entry, sentence: context) } label: {
                    Image(systemName: dictionary.isSaved(entry) ? "star.fill" : "star").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
                }.foregroundStyle(theme.accent).accessibilityLabel(dictionary.isSaved(entry) ? "移出生词本" : "加入生词本")
                    .accessibilityIdentifier("dictionarySaveWord")
                    .padding(.trailing, -10)
            }.buttonStyle(.plain)
            if let note = entry.note {
                Label(note, systemImage: "arrow.uturn.backward").font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .accessibilityIdentifier("dictionaryFormNote")
            }
            if !entry.otherForms.isEmpty {
                Text("也写作 " + entry.otherForms.prefix(4).joined(separator: "、")).font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(entry.senses.enumerated()), id: \.offset) { index, sense in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if entry.senses.count > 1 {
                            Text("\(index + 1)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 18, alignment: .leading)
                        }
                        senseText(sense).font(.body).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }.padding(.top, 16).accessibilityIdentifier("dictionarySenses")
            if !entry.tags.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(entry.tags, id: \.self) { tag in
                        Text(tag).font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                }.padding(.top, 12)
            }
            if entry.generatedGlosses {
                Text("中文释义由 AI 依据 JMdict 英文释义生成，仅供参考。").font(.caption).foregroundStyle(.tertiary)
                    .padding(.top, 12)
            }
            if entry.isAIEntry {
                Label("以上词条由 AI 查得，仅供参考。", systemImage: "sparkles")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 12)
                    .accessibilityIdentifier("dictionaryAIEntryNote")
            }
            DictionaryAISection(entry: entry, context: context, store: store ?? SettingsStore.shared)
                .padding(.top, 24)
        }
    }

    /// Part of speech and meaning on one line: "vt. 以…打赌；对付".
    private func senseText(_ sense: DictionarySense) -> Text {
        let meaning = Text(sense.text.isEmpty ? sense.english.joined(separator: "; ") : sense.text)
        guard !sense.pos.isEmpty else { return meaning }
        var pos = Text(sense.pos).font(.subheadline).foregroundStyle(.secondary)
        if entry.language == .english && sense.pos.unicodeScalars.allSatisfy(\.isASCII) { pos = pos.italic() }
        return pos + Text("  ") + meaning
    }
}

/// A tile that dims while pressed, like the action tiles at the top of a contact.
private struct DictionaryTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// 变形, 详解, 例句, 近义词 (and 在这句话里 when the word came from a
/// sentence): requested only when pressed, streamed, and kept so the same
/// question is not asked twice.
private struct DictionaryAISection: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var dictionary = DictionaryService.shared
    let entry: DictionaryEntry
    let context: String?
    @ObservedObject var store: SettingsStore
    @State private var open: DictionaryAIKind?
    @State private var text = ""
    @State private var working = false
    @State private var failure: String?
    @State private var task: Task<Void, Never>?

    private var kinds: [DictionaryAIKind] {
        DictionaryAIKind.allCases.filter { $0 != .inContext || context?.isEmpty == false }
    }

    var body: some View {
        let tiles = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 12) {
            tiles {
                ForEach(kinds) { kind in
                    let selected = open == kind
                    Button { show(kind) } label: {
                        VStack(spacing: 4) {
                            // One height for every symbol, so the titles line up.
                            Image(systemName: kind.systemImage).font(.body.weight(.medium)).frame(height: 22)
                            Text(kind.title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .foregroundStyle(selected ? theme.onAccent : theme.accent)
                        .background(selected ? theme.accent : Color(uiColor: .tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }.buttonStyle(DictionaryTileStyle())
                        .accessibilityLabel(kind.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("dictionaryAI-" + kind.rawValue)
                }
            }
            if open != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if working && text.isEmpty { ProgressView().controlSize(.small) }
                    if !text.isEmpty {
                        Text(text).font(.body).lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .accessibilityIdentifier("dictionaryAIText")
                    }
                    if let failure { Text(failure).font(.subheadline).foregroundStyle(.orange) }
                    if !working && failure == nil && !text.isEmpty {
                        Text("由 AI 生成 · \(store.settings.engineLabel)").font(.caption).foregroundStyle(.tertiary)
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
            .onDisappear { task?.cancel() }
            .onChange(of: entry.id) { _, _ in task?.cancel(); open = nil; text = ""; failure = nil; working = false }
    }

    private func show(_ kind: DictionaryAIKind) {
        task?.cancel()
        if open == kind && !working { open = nil; return }
        open = kind; failure = nil
        let key = DictionaryService.noteKey(entry, kind: kind, context: context)
        if let saved = dictionary.note(for: key) { text = saved; working = false; return }
        text = ""
        guard let credentials = DictionaryAIRequest.credentials(store) else { failure = DictionaryAIRequest.missingModel; return }
        var language = credentials.0.target
        // A word is not explained in its own language (an AI entry says which language it is).
        let english = entry.language == .english && (entry.aiLanguage ?? "English").lowercased().hasPrefix("english")
        if (english && language == .english) || (entry.language == .japanese && language == .japanese) {
            language = .simplifiedChinese
        }
        let instructions = DictionaryPrompts.instructions(kind, entry: entry, language: language)
        let input = DictionaryPrompts.input(kind, entry: entry, context: context)
        working = true
        task = Task {
            do {
                let reply = try await DictionaryAIRequest.run(input, instructions: instructions, credentials: credentials) { partial in
                    Task { @MainActor in if open == kind && working && partial.count >= text.count { text = partial } }
                }
                text = reply
                dictionary.saveNote(reply, for: key)
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
            working = false
        }
    }
}

/// When the bundled dictionaries have no entry: AI 查词 writes one (kept on
/// the phone), with the system translation and dictionary beside it.
private struct DictionaryMissView: View {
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
    @State private var failure: String?
    @State private var working = false
    @State private var task: Task<Void, Never>?
    @State private var translation: String?
    @State private var configuration: TranslationSession.Configuration?
    @State private var showSystem = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let aiEntry {
                DictionaryEntryCard(entry: aiEntry, context: context, store: store)
            } else {
                Text(word).font(.title.bold()).textSelection(.enabled)
                Text(inDictionary ? "让 AI 再查一遍这个词。" : "本机词库里没有这个词。").font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 4)
                if let refusal {
                    Text(refusal).font(.body).fixedSize(horizontal: false, vertical: true)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.top, 16)
                        .accessibilityIdentifier("dictionaryAIRefusal")
                }
                Button { lookUp() } label: {
                    HStack(spacing: 8) {
                        if working { ProgressView().tint(theme.onAccent) } else { Image(systemName: "sparkles") }
                        Text(working ? "AI 正在查…" : (refusal == nil ? "AI 查词" : "再查一次"))
                    }.font(.headline).foregroundStyle(theme.onAccent).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).tint(theme.accent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .disabled(working).padding(.top, 20).accessibilityIdentifier("dictionaryAILookup")
                if let failure { Text(failure).font(.subheadline).foregroundStyle(.orange).padding(.top, 10) }
                if let translation {
                    LabeledContent("系统翻译", value: translation).font(.subheadline).padding(.top, 20)
                        .accessibilityIdentifier("dictionaryMachineTranslation")
                }
                if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: word) {
                    Button { showSystem = true } label: { Label("查系统词典", systemImage: "character.book.closed") }
                        .font(.subheadline).tint(theme.accent).padding(.top, 14)
                }
            }
        }
        .task(id: word) {
            task?.cancel(); refusal = nil; failure = nil; translation = nil
            aiEntry = dictionary.aiEntry(for: word)
            if let aiEntry { dictionary.noteLookup(aiEntry); return }
            if startAI { lookUp() }
            #if !targetEnvironment(simulator)
            configuration = .init(source: nil, target: Locale.Language(identifier: store.settings.target == .english ? "zh-Hans" : store.settings.target.languageCode))
            #endif
        }
        .onDisappear { task?.cancel() }
        .translationTask(configuration) { session in
            guard let response = try? await session.translate(word) else { return }
            await MainActor.run { translation = response.targetText }
        }
        .sheet(isPresented: $showSystem) { SystemDictionaryView(term: word).ignoresSafeArea() }
    }

    private func lookUp() {
        guard !working else { return }
        failure = nil
        guard let credentials = DictionaryAIRequest.credentials(store) else { failure = DictionaryAIRequest.missingModel; return }
        let language = DictionaryAILookup.readerLanguage(for: word, target: credentials.0.target)
        let query = word
        working = true
        task = Task {
            do {
                let reply = try await DictionaryAIRequest.run(DictionaryAILookup.input(query),
                    instructions: DictionaryAILookup.instructions(language: language), credentials: credentials)
                switch DictionaryAILookup.parse(reply, query: query) {
                case .entry(let entry)?:
                    dictionary.saveAIEntry(reply, query: query, entry: entry)
                    dictionary.noteLookup(entry)
                    refusal = nil
                    withAnimation(.snappy) { aiEntry = entry }
                case .notAWord(let reason)?:
                    refusal = reason
                case nil:
                    failure = "AI 的回答没有按词典格式写，请再试一次。"
                }
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
            working = false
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
                    if index > 0 { Divider() }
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
                    }.padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    if looking { ProgressView().frame(maxWidth: .infinity) }
                    else if selected != nil {
                        DictionaryResultsView(word: word, entries: entries, context: sentence, store: store)
                            .padding(16).background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }.padding(20)
            }.background(Theme.background)
                .navigationTitle("查词").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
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
        Task {
            let found = await dictionary.lookup(in: String(text.prefix(3_000)), at: token.range.lowerBound)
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

/// When a word's page starts AI 查词 by itself.
enum DictionaryAIStart: String, Hashable {
    /// Only when the button is pressed.
    case never
    /// Return in the search field: when the bundled dictionaries have nothing.
    case ifMissing
    /// The user chose AI 查词 (or opened a word AI looked up before).
    case always
}

/// Where the 词典 page goes next: a word looked up by its text.
struct DictionaryRoute: Hashable, Identifiable {
    var word: String
    var ai: DictionaryAIStart = .never
    var id: String { word + "|" + ai.rawValue }
}

/// The 词典 tab, first in the tab bar: a large search field, what it finds,
/// and 最近查过 underneath, quieter than the field.
struct DictionaryTabView: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var dictionary = DictionaryService.shared
    @ObservedObject var store: SettingsStore
    @State private var query = ""
    @State private var results: [DictionaryEntry] = []
    @State private var searching = false
    @State private var route: DictionaryRoute?
    @FocusState private var focused: Bool
    @ScaledMetric(relativeTo: .title3) private var fieldHeight: CGFloat = 54

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    field.padding(.top, 24)
                    if dictionary.store.languages.isEmpty {
                        Text("词库没有装好，请重新安装读屏。").font(.footnote).foregroundStyle(.secondary).padding(.top, 12)
                    }
                    if term.isEmpty { history } else { found }
                }.padding(.horizontal, 20).padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            .navigationTitle("词典")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { WordbookView() } label: { Image(systemName: "star") }
                        .tint(theme.accent)
                        .accessibilityLabel("生词本").accessibilityIdentifier("openWordbook")
                }
            }
            .navigationDestination(item: $route) { route in
                DictionaryWordPage(word: route.word, ai: route.ai, store: store)
            }
            .task(id: term) {
                guard !term.isEmpty else { results = []; searching = false; return }
                searching = true
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                let found = await dictionary.search(term)
                guard !Task.isCancelled else { return }
                results = found; searching = false
            }
        }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.title3.weight(.medium)).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("输入英语或日语单词", text: $query)
                .font(.title3).focused($focused).submitLabel(.search).tint(theme.accent)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .onSubmit(submit)
                .accessibilityIdentifier("dictionarySearchField")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.tertiary).padding(.trailing, -10).accessibilityLabel("清除输入")
            }
        }
        .padding(.horizontal, 16).frame(minHeight: fieldHeight)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle()).onTapGesture { focused = true }
    }

    /// Return: the word's own page; with nothing in the dictionary, AI 查词.
    private func submit() {
        guard !term.isEmpty else { return }
        focused = false
        route = DictionaryRoute(word: term, ai: .ifMissing)
    }

    private func position(_ index: Int, of count: Int) -> GroupPosition {
        count == 1 ? .only : (index == 0 ? .first : (index == count - 1 ? .last : .middle))
    }

    @ViewBuilder private var found: some View {
        if searching && results.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 32)
        } else if results.isEmpty {
            ContentUnavailableView {
                Label("没有“\(term)”", systemImage: "magnifyingglass")
            } description: {
                Text("本机词库里没有这个词，可以让 AI 查。")
            } actions: {
                Button { focused = false; route = DictionaryRoute(word: term, ai: .always) } label: {
                    Label("AI 查词", systemImage: "sparkles").font(.headline).foregroundStyle(theme.onAccent)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).tint(theme.accent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .accessibilityIdentifier("dictionaryAISearch")
            }.padding(.top, 12)
        } else {
            let shown = Array(results.prefix(30))
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                    NavigationLink { DictionaryEntryPage(entry: entry, store: store) } label: {
                        DictionaryRow(headword: entry.headword, reading: entry.reading, meaning: entry.summary,
                                      language: entry.language, viaAI: false)
                    }.buttonStyle(GroupedRowStyle(position: position(index, of: shown.count), separatorInset: 16))
                        .accessibilityIdentifier("dictionaryResult-" + entry.id)
                }
            }.padding(.top, 20)
            Button { focused = false; route = DictionaryRoute(word: term, ai: .always) } label: {
                HStack {
                    Label("没有想找的？用 AI 查“\(term)”", systemImage: "sparkles").font(.body).foregroundStyle(theme.accent)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 16).frame(minHeight: 52)
            }.buttonStyle(GroupedRowStyle(position: .only, separatorInset: 16))
                .padding(.top, 20)
                .accessibilityIdentifier("dictionaryAISearch")
        }
    }

    /// 最近查过: one row a word, quieter than the field above it.
    @ViewBuilder private var history: some View {
        if !dictionary.history.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text("最近查过").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("清除") { dictionary.clearHistory() }.font(.footnote).tint(theme.accent)
                    .accessibilityIdentifier("clearDictionaryHistory")
            }.padding(.horizontal, 16).padding(.top, 28).padding(.bottom, 6)
            let items = dictionary.history
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    // An AI row opens what the model wrote (kept on the phone), not the bundled entry.
                    NavigationLink { DictionaryWordPage(word: item.headword, ai: item.viaAI ? .always : .never, store: store) } label: {
                        DictionaryRow(headword: item.headword, reading: item.reading, meaning: item.meaning,
                                      language: DictionaryStore.isJapaneseOrKanji(item.headword) ? .japanese : .english,
                                      viaAI: item.viaAI)
                    }.buttonStyle(GroupedRowStyle(position: position(index, of: items.count), separatorInset: 16))
                        .contextMenu { Button("从最近查过中删除", systemImage: "trash", role: .destructive) { dictionary.removeHistory(item.id) } }
                        .accessibilityIdentifier("dictionaryHistory-" + item.headword)
                }
            }
        }
    }
}

/// A word on one row, like a row of a system list: headword and reading,
/// then its meaning.
private struct DictionaryRow: View {
    let headword: String
    let reading: String?
    let meaning: String
    /// For the reading's style: IPA in slashes for English.
    let language: DictionaryLanguage
    let viaAI: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(headword).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    if let reading, !reading.isEmpty, reading != headword {
                        Text(dictionaryReading(reading, english: language == .english))
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if viaAI {
                        Image(systemName: "sparkles").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("由 AI 查得")
                    }
                }
                if !meaning.isEmpty {
                    Text(meaning).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .tertiaryLabel))
        }
        .padding(.leading, 16).padding(.trailing, 20).padding(.vertical, 11)
        .contentShape(Rectangle())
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
                if let entries { DictionaryResultsView(word: word, entries: entries, context: context, ai: ai, store: store) }
                else { ProgressView() }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }.background(Theme.canvas).navigationTitle(word).navigationBarTitleDisplayMode(.inline)
            // The headword is right below; the bar does not repeat it.
            .toolbar { ToolbarItem(placement: .principal) { Text("") } }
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
        }.background(Theme.canvas).navigationTitle(entry.headword).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .principal) { Text("") } }
            .onAppear { dictionary.noteLookup(entry) }
    }
}

struct WordbookView: View {
    @ObservedObject var dictionary = DictionaryService.shared
    @State private var failure: String?

    var body: some View {
        List {
            if let failure { ErrorBanner(message: failure) }
            ForEach(dictionary.wordbook) { word in
                NavigationLink { DictionaryWordPage(word: word.headword, context: word.sentence, ai: word.id.hasPrefix("ai:") ? .always : .never) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(word.headword).font(.body.weight(.medium))
                            if let reading = word.reading, !reading.isEmpty, reading != word.headword {
                                Text(dictionaryReading(reading, english: !DictionaryStore.isJapaneseOrKanji(word.headword)))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            if word.id.hasPrefix("ai:") {
                                Image(systemName: "sparkles").font(.caption).foregroundStyle(.secondary).accessibilityLabel("由 AI 查得")
                            }
                        }
                        Text(word.meaning).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        if let sentence = word.sentence { Text(sentence).font(.footnote).foregroundStyle(.tertiary).lineLimit(1) }
                    }.padding(.vertical, 4)
                }
            }.onDelete { offsets in dictionary.remove(offsets.map { dictionary.wordbook[$0].id }) }
        }
        .overlay {
            if dictionary.wordbook.isEmpty {
                ContentUnavailableView("生词本是空的", systemImage: "star", description: Text("在词典卡上点星标，就会收进这里。"))
            }
        }
        .settingsList().navigationTitle("生词本").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !dictionary.wordbook.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let csv = try? dictionary.export(anki: false) {
                            ShareLink(item: csv) { Label("导出 CSV", systemImage: "tablecells") }
                        }
                        if let anki = try? dictionary.export(anki: true) {
                            ShareLink(item: anki) { Label("导出给 Anki", systemImage: "rectangle.stack") }
                        }
                    } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("导出生词本")
                }
            }
        }
    }
}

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
    static func speak(_ text: String, language: DictionaryLanguage) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language == .english ? "en-US" : "ja-JP")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        synthesizer.speak(utterance)
    }
}

/// One dictionary entry: headword, reading, meanings, and on request what an
/// AI model adds about usage.
struct DictionaryEntryCard: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var dictionary = DictionaryService.shared
    let entry: DictionaryEntry
    /// The sentence the word was tapped in, for 在这句话里的意思 and 生词本.
    var context: String? = nil
    var store: SettingsStore? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(entry.headword).font(.title2.weight(.semibold)).textSelection(.enabled)
                    .accessibilityIdentifier("dictionaryHeadword")
                if let reading = entry.reading, !reading.isEmpty {
                    Text(entry.language == .english ? "/\(reading)/" : reading)
                        .font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Button { Pronunciation.speak(entry.language == .japanese ? (entry.reading ?? entry.headword) : entry.headword, language: entry.language) } label: {
                    Image(systemName: "speaker.wave.2").frame(width: 36, height: 36)
                }.accessibilityLabel("朗读").accessibilityIdentifier("dictionarySpeak")
                Button { dictionary.toggleSaved(entry, sentence: context) } label: {
                    Image(systemName: dictionary.isSaved(entry) ? "star.fill" : "star").frame(width: 36, height: 36)
                }.accessibilityLabel(dictionary.isSaved(entry) ? "移出生词本" : "加入生词本")
                    .accessibilityIdentifier("dictionarySaveWord")
            }.buttonStyle(.plain).foregroundStyle(theme.accent)
            if let note = entry.note {
                Label(note, systemImage: "arrow.uturn.backward").font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("dictionaryFormNote")
            }
            if !entry.otherForms.isEmpty {
                Text("也写作 " + entry.otherForms.prefix(4).joined(separator: "、")).font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(entry.senses.enumerated()), id: \.offset) { index, sense in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if entry.senses.count > 1 { Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary) }
                        VStack(alignment: .leading, spacing: 2) {
                            if !sense.pos.isEmpty { Text(sense.pos).font(.caption).foregroundStyle(.secondary) }
                            Text(sense.text.isEmpty ? sense.english.joined(separator: "; ") : sense.text)
                                .font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                }
            }.accessibilityIdentifier("dictionarySenses")
            if !entry.tags.isEmpty {
                Text(entry.tags.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
            }
            if entry.generatedGlosses {
                Text("中文释义由 AI 依据 JMdict 英文释义生成，仅供参考。").font(.caption2).foregroundStyle(.tertiary)
            }
            DictionaryAISection(entry: entry, context: context, store: store ?? SettingsStore.shared)
        }
    }
}

/// 例句与用法, 在这句话里的意思, 近义词辨析: requested only when pressed,
/// streamed, and kept so the same question is not asked twice.
private struct DictionaryAISection: View {
    @Environment(\.appTheme) private var theme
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(kinds) { kind in
                    Button { show(kind) } label: {
                        Label(kind.title, systemImage: kind.systemImage).font(.caption.weight(.medium))
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(open == kind ? theme.accent.opacity(0.16) : Theme.background, in: Capsule())
                    }.buttonStyle(.plain).foregroundStyle(theme.accent)
                        .accessibilityIdentifier("dictionaryAI-" + kind.rawValue)
                }
            }
            if open != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if working && text.isEmpty { ProgressView().controlSize(.small) }
                    if !text.isEmpty {
                        Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .accessibilityIdentifier("dictionaryAIText")
                    }
                    if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
                    if !working && failure == nil && !text.isEmpty {
                        Text("由 AI 生成 · \(store.settings.engineLabel)").font(.caption2).foregroundStyle(.tertiary)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }.padding(.top, 4)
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
        let credentials: (AppSettings, String)
        do { credentials = try store.credentials() } catch {
            failure = "需要先在“设置 › AI 大模型”填好模型和密钥。词库里的读音和释义不受影响。"; return
        }
        var language = credentials.0.target
        if (entry.language == .english && language == .english) || (entry.language == .japanese && language == .japanese) { language = .simplifiedChinese }
        let instructions = DictionaryPrompts.instructions(kind, entry: entry, language: language)
        let input = DictionaryPrompts.input(kind, entry: entry, context: context)
        working = true
        let client: APIClient
        #if DEBUG
        client = DebugFixtures.enabled ? DebugFixtures.client() : APIClient()
        #else
        client = APIClient()
        #endif
        task = Task {
            do {
                let reply = try await client.ask(input, instructions: instructions, settings: credentials.0, apiKey: credentials.1,
                                                 timeout: 45, onPartial: { partial in
                    Task { @MainActor in if open == kind && working && partial.count >= text.count { text = partial } }
                })
                try Task.checkCancellation()
                let clean = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { throw TranslationError.emptyResponse }
                text = clean
                dictionary.saveNote(clean, for: key)
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
            working = false
        }
    }
}

/// When the bundled dictionary has no entry: a machine translation of the
/// word, the phone's own dictionary, and the AI model.
private struct DictionaryMissView: View {
    let word: String
    var context: String?
    @ObservedObject var store: SettingsStore
    @State private var translation: String?
    @State private var configuration: TranslationSession.Configuration?
    @State private var showSystem = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(word).font(.title2.weight(.semibold))
            Text("词库里没有这个词。").font(.subheadline).foregroundStyle(.secondary)
            if let translation {
                LabeledContent("系统翻译", value: translation).font(.subheadline).accessibilityIdentifier("dictionaryMachineTranslation")
                Text("机器翻译，仅供参考。").font(.caption2).foregroundStyle(.tertiary)
            }
            if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: word) {
                Button { showSystem = true } label: { Label("查系统词典", systemImage: "character.book.closed") }
            }
            DictionaryAISection(entry: DictionaryEntry(id: "word:" + word, language: DictionaryStore.isJapaneseOrKanji(word) ? .japanese : .english,
                                                       headword: word, senses: []), context: context, store: store)
        }
        .task(id: word) {
            translation = nil
            #if !targetEnvironment(simulator)
            configuration = .init(source: nil, target: Locale.Language(identifier: store.settings.target == .english ? "zh-Hans" : store.settings.target.languageCode))
            #endif
        }
        .translationTask(configuration) { session in
            guard let response = try? await session.translate(word) else { return }
            await MainActor.run { translation = response.targetText }
        }
        .sheet(isPresented: $showSystem) { SystemDictionaryView(term: word).ignoresSafeArea() }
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
    var store: SettingsStore = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if entries.isEmpty {
                DictionaryMissView(word: word, context: context, store: store)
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

/// The 词典 tab.
struct DictionaryTabView: View {
    @ObservedObject var dictionary = DictionaryService.shared
    @ObservedObject var store: SettingsStore
    @State private var query = ""
    @State private var results: [DictionaryEntry] = []
    @State private var searching = false

    var body: some View {
        NavigationStack {
            List {
                if dictionary.store.languages.isEmpty {
                    Text("词库没有装好，请重新安装读屏。").foregroundStyle(.secondary)
                }
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section {
                        NavigationLink { WordbookView() } label: {
                            LabeledContent("生词本", value: "\(dictionary.wordbook.count) 个词")
                        }.accessibilityIdentifier("openWordbook")
                    }
                    if !dictionary.recents.isEmpty {
                        Section {
                            ForEach(dictionary.recents, id: \.self) { word in
                                NavigationLink(word) { DictionaryWordPage(word: word, store: store) }
                            }
                        } header: {
                            HStack { Text("最近查过").sectionTitle(); Spacer(); Button("清除") { dictionary.clearRecents() }.font(.caption) }
                        }
                    }
                    Section {
                        Text("英汉约 5.8 万词，日汉为常用词。读音、词性和基本释义都在本机；例句、用法和近义词辨析点了才请 AI 补充。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    if searching && results.isEmpty { ProgressView() }
                    ForEach(results) { entry in
                        NavigationLink { DictionaryEntryPage(entry: entry, store: store) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(entry.headword).font(.body.weight(.medium))
                                    if let reading = entry.reading, entry.language == .japanese { Text(reading).font(.caption).foregroundStyle(.secondary) }
                                }
                                Text(entry.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.accessibilityIdentifier("dictionaryResult-" + entry.id)
                    }
                    if !searching && results.isEmpty {
                        NavigationLink { DictionaryWordPage(word: query.trimmingCharacters(in: .whitespaces), store: store) } label: {
                            Text("词库里没有“\(query)”，看看系统翻译和 AI").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "英语或日语单词")
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .task(id: query) {
                let term = query.trimmingCharacters(in: .whitespaces)
                guard !term.isEmpty else { results = []; return }
                searching = true
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                let found = await dictionary.search(term)
                guard !Task.isCancelled else { return }
                results = found; searching = false
            }
            .settingsList()
            .navigationTitle("词典")
        }
    }
}

/// A word looked up by its text.
struct DictionaryWordPage: View {
    @ObservedObject var dictionary = DictionaryService.shared
    let word: String
    var context: String? = nil
    var store: SettingsStore = .shared
    @State private var entries: [DictionaryEntry]?

    var body: some View {
        ScrollView {
            Group {
                if let entries { DictionaryResultsView(word: word, entries: entries, context: context, store: store) }
                else { ProgressView() }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }.background(Theme.background).navigationTitle(word).navigationBarTitleDisplayMode(.inline)
            .task(id: word) {
                let found = await dictionary.lookup(word)
                entries = found
                if let first = found.first { dictionary.noteLookup(first) }
            }
    }
}

struct DictionaryEntryPage: View {
    @ObservedObject var dictionary = DictionaryService.shared
    let entry: DictionaryEntry
    var store: SettingsStore = .shared
    var body: some View {
        ScrollView {
            DictionaryEntryCard(entry: entry, store: store).frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }.background(Theme.background).navigationTitle(entry.headword).navigationBarTitleDisplayMode(.inline)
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
                NavigationLink { DictionaryWordPage(word: word.headword, context: word.sentence) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(word.headword).font(.body.weight(.medium))
                            if let reading = word.reading { Text(reading).font(.caption).foregroundStyle(.secondary) }
                        }
                        Text(word.meaning).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if let sentence = word.sentence { Text(sentence).font(.caption2).foregroundStyle(.tertiary).lineLimit(1) }
                    }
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

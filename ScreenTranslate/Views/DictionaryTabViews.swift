import SwiftUI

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
/// and 最近查过 underneath, as a system list (swipe a row to delete it).
/// Chinese finds the English and Japanese words that mean it (2.2).
struct DictionaryTabView: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var dictionary = DictionaryService.shared
    @ObservedObject var store: SettingsStore
    @State private var query = ""
    @State private var results = DictionarySearchResults()
    @State private var searching = false
    @State private var route: DictionaryRoute?
    @FocusState private var focused: Bool
    @ScaledMetric(relativeTo: .title3) private var fieldHeight: CGFloat = 54

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    field
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    if dictionary.store.languages.isEmpty {
                        Text("词库没有装好，请重新安装读屏。").font(.footnote).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                }
                .listSectionSpacing(8)
                if term.isEmpty { history } else { found }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .scrollDismissesKeyboard(.interactively)
            .animation(.snappy(duration: 0.28), value: results)
            .animation(.snappy(duration: 0.28), value: dictionary.history)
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
                guard !term.isEmpty else { results = DictionarySearchResults(); searching = false; return }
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
            TextField("输入英语、日语或中文", text: $query)
                .font(.title3).focused($focused).submitLabel(.search).tint(theme.accent)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .onSubmit(submit)
                .accessibilityIdentifier("dictionarySearchField")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.tertiary).padding(.trailing, -10).accessibilityLabel("清除输入")
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .animation(.snappy(duration: 0.2), value: query.isEmpty)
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

    @ViewBuilder private var found: some View {
        if searching && results.isEmpty {
            Section { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        } else if results.isEmpty {
            Section {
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
                }
                .listRowBackground(Color.clear)
            }
        } else {
            let meaning = !results.english.isEmpty || !results.japanese.isEmpty
            if !results.direct.isEmpty {
                Section {
                    ForEach(results.direct.prefix(30)) { entry in resultRow(entry, highlight: .headword) }
                } header: {
                    if meaning { Text("词条") }
                }
            }
            if !results.english.isEmpty {
                Section {
                    ForEach(results.english) { entry in resultRow(entry, highlight: .meaning) }
                } header: { Text("英语 · 意思是“\(term)”") }
            }
            if !results.japanese.isEmpty {
                Section {
                    ForEach(results.japanese) { entry in resultRow(entry, highlight: .meaning) }
                } header: { Text("日语 · 意思是“\(term)”") }
            }
            Section {
                Button { focused = false; route = DictionaryRoute(word: term, ai: .always) } label: {
                    Label("没有想找的？用 AI 查“\(term)”", systemImage: "sparkles").foregroundStyle(theme.accent)
                        .lineLimit(1)
                }
                .accessibilityIdentifier("dictionaryAISearch")
            }
        }
    }

    private func resultRow(_ entry: DictionaryEntry, highlight: DictionaryRow.Highlight) -> some View {
        NavigationLink { DictionaryEntryPage(entry: entry, store: store) } label: {
            DictionaryRow(headword: entry.headword, reading: entry.reading, meaning: entry.summary,
                          language: entry.language, viaAI: false, term: term, highlight: highlight)
        }
        .accessibilityIdentifier("dictionaryResult-" + entry.id)
    }

    /// 最近查过: one row a word; swipe or hold a row to delete it.
    @ViewBuilder private var history: some View {
        if !dictionary.history.isEmpty {
            Section {
                ForEach(dictionary.history) { item in
                    // An AI row opens what the model wrote (kept on the phone), not the bundled entry.
                    NavigationLink { DictionaryWordPage(word: item.headword, ai: item.viaAI ? .always : .never, store: store) } label: {
                        DictionaryRow(headword: item.headword, reading: item.reading, meaning: item.meaning,
                                      language: DictionaryStore.isJapaneseOrKanji(item.headword) ? .japanese : .english,
                                      viaAI: item.viaAI)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { dictionary.removeHistory(item.id) } label: { Label("删除", systemImage: "trash") }
                    }
                    .contextMenu { Button("从最近查过中删除", systemImage: "trash", role: .destructive) { dictionary.removeHistory(item.id) } }
                    .accessibilityIdentifier("dictionaryHistory-" + item.headword)
                }
            } header: {
                HStack(alignment: .firstTextBaseline) {
                    Text("最近查过")
                    Spacer()
                    Button("清除") { dictionary.clearHistory() }.font(.footnote).tint(theme.accent).textCase(nil)
                        .accessibilityIdentifier("clearDictionaryHistory")
                }
            }
        }
    }
}

/// A word on one row of a system list: headword and reading, then its
/// meaning. In search results the part that matches what was typed stands out.
struct DictionaryRow: View {
    enum Highlight { case none, headword, meaning }

    let headword: String
    let reading: String?
    let meaning: String
    /// For the reading's style: IPA in slashes for English.
    let language: DictionaryLanguage
    let viaAI: Bool
    var term = ""
    var highlight: Highlight = .none

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                headwordText.foregroundStyle(.primary).lineLimit(1)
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
                meaningText.font(.subheadline).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    /// The typed prefix in bold, the rest lighter, as Spotlight shows it.
    private var headwordText: Text {
        guard highlight == .headword, !term.isEmpty,
              let range = headword.range(of: term, options: [.caseInsensitive, .anchored, .diacriticInsensitive]),
              range.upperBound < headword.endIndex else {
            return Text(headword).font(.body.weight(.medium))
        }
        return Text(headword[..<range.upperBound]).font(.body.weight(.semibold))
            + Text(headword[range.upperBound...]).font(.body)
    }

    /// For a word found by its Chinese meaning: that meaning in the text colour.
    private var meaningText: Text {
        guard highlight == .meaning, !term.isEmpty, let range = meaning.range(of: term) else {
            return Text(meaning).foregroundStyle(.secondary)
        }
        return Text(meaning[..<range.lowerBound]).foregroundStyle(.secondary)
            + Text(meaning[range]).foregroundStyle(.primary).fontWeight(.medium)
            + Text(meaning[range.upperBound...]).foregroundStyle(.secondary)
    }
}

/// 生词本, newest first and grouped by the day each word was added, with a
/// review in cards.
struct WordbookView: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var dictionary = DictionaryService.shared
    @State private var deck: ReviewDeck?

    private struct Day: Identifiable {
        var id: Date
        var title: String
        var words: [WordbookEntry]
    }

    private var days: [Day] {
        let calendar = Calendar.current
        var days: [Day] = []
        for word in dictionary.wordbook {
            let day = calendar.startOfDay(for: word.added)
            if let index = days.firstIndex(where: { $0.id == day }) { days[index].words.append(word) }
            else { days.append(Day(id: day, title: Self.title(for: day, calendar: calendar), words: [word])) }
        }
        return days
    }

    private static func title(for day: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(day) { return "今天" }
        if calendar.isDateInYesterday(day) { return "昨天" }
        let sameYear = calendar.isDate(day, equalTo: Date(), toGranularity: .year)
        return day.formatted(sameYear ? .dateTime.month().day() : .dateTime.year().month().day())
    }

    var body: some View {
        List {
            if dictionary.wordbook.count >= 2 {
                Section {
                    Button { deck = ReviewDeck(words: dictionary.wordbook.shuffled()) } label: {
                        Label("复习 \(dictionary.wordbook.count) 个词", systemImage: "rectangle.on.rectangle.angled")
                            .foregroundStyle(theme.accent)
                    }
                    .accessibilityIdentifier("wordbookReview")
                } footer: {
                    Text("一张卡一个词，点按翻面看读音和释义。")
                }
            }
            ForEach(days) { day in
                Section {
                    ForEach(day.words) { word in
                        NavigationLink { DictionaryWordPage(word: word.headword, context: word.sentence, ai: word.id.hasPrefix("ai:") ? .always : .never) } label: {
                            row(word)
                        }
                    }.onDelete { offsets in dictionary.remove(offsets.map { day.words[$0].id }) }
                } header: { Text("\(day.title) · \(day.words.count) 个") }
            }
        }
        .overlay {
            if dictionary.wordbook.isEmpty {
                ContentUnavailableView("生词本是空的", systemImage: "star", description: Text("在词典卡上点星标，就会收进这里。"))
            }
        }
        .animation(.snappy(duration: 0.28), value: dictionary.wordbook)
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
        .fullScreenCover(item: $deck) { deck in FlashcardReviewView(words: deck.words) }
    }

    private func row(_ word: WordbookEntry) -> some View {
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
}

private struct ReviewDeck: Identifiable {
    var words: [WordbookEntry]
    var id: String { words.map(\.id).joined(separator: ",") }
}

/// 复习生词: one card a word, tapped to turn it over. 记住了 moves on;
/// 还不熟 puts the card at the back of the pile.
struct FlashcardReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pile: [WordbookEntry]
    @State private var flipped = false
    @State private var remembered = 0
    @State private var round = 0
    @State private var entries: [String: DictionaryEntry] = [:]
    private let total: Int

    init(words: [WordbookEntry]) {
        _pile = State(initialValue: words)
        total = words.count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let word = pile.first {
                    VStack(spacing: 6) {
                        ProgressView(value: Double(remembered), total: Double(max(total, 1))).tint(theme.accent)
                        Text("记住 \(remembered) / \(total)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    card(word)
                        .id("\(word.id)-\(round)")
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)))
                    HStack(spacing: 12) {
                        Button { next(remember: false) } label: { Text("还不熟").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered).controlSize(.large).tint(theme.accent)
                            .accessibilityIdentifier("reviewAgain")
                        Button { next(remember: true) } label: {
                            Text("记住了").fontWeight(.semibold).foregroundStyle(theme.onAccent).frame(maxWidth: .infinity)
                        }
                            .buttonStyle(.borderedProminent).controlSize(.large).tint(theme.accent)
                            .accessibilityIdentifier("reviewRemembered")
                    }
                } else {
                    Spacer()
                    ContentUnavailableView {
                        Label("复习完了", systemImage: "checkmark.seal.fill")
                    } description: {
                        Text("这一轮 \(total) 个词都记住了。")
                    } actions: {
                        Button { dismiss() } label: { Text("完成").foregroundStyle(theme.onAccent) }
                            .buttonStyle(.borderedProminent).tint(theme.accent)
                    }
                    Spacer()
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .navigationTitle("复习生词").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .sensoryFeedback(.selection, trigger: flipped)
            .task(id: pile.first?.id) {
                // The card's own senses, laid out as on the entry page; the next card's ahead of time.
                await load(pile.first)
                if pile.count > 1 { await load(pile[1]) }
            }
            .sensoryFeedback(.success, trigger: pile.isEmpty) { _, empty in empty }
        }
    }

    private func card(_ word: WordbookEntry) -> some View {
        ZStack {
            face {
                VStack(spacing: 14) {
                    Text(word.headword).font(.largeTitle.bold()).multilineTextAlignment(.center)
                        .minimumScaleFactor(0.5)
                    Text("点按翻面").font(.footnote).foregroundStyle(.tertiary)
                }
            }
            .opacity(flipped ? 0 : 1)
            face {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(word.headword).font(.title.bold())
                        if let reading = word.reading, !reading.isEmpty, reading != word.headword {
                            Text(dictionaryReading(reading, english: !DictionaryStore.isJapaneseOrKanji(word.headword)))
                                .font(.title3).foregroundStyle(.secondary)
                        }
                    }
                    meaning(word)
                    if let sentence = word.sentence {
                        Text(sentence).font(.subheadline).foregroundStyle(.secondary).italic()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(flipped ? 1 : 0)
            .rotation3DEffect(.degrees(reduceMotion ? 0 : 180), axis: (x: 0, y: 1, z: 0))
        }
        .rotation3DEffect(.degrees(flipped && !reduceMotion ? 180 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.15), value: flipped)
        .contentShape(Rectangle())
        .onTapGesture { flipped.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(flipped ? "" : "点按显示读音和释义")
        .accessibilityIdentifier("reviewCard")
    }

    /// The senses by part of speech, as on the entry page; the word book's
    /// one-line meaning while the entry is looked up, or when it is gone.
    @ViewBuilder private func meaning(_ word: WordbookEntry) -> some View {
        if let entry = entries[word.id], !entry.senses.isEmpty {
            let groups = DictionarySenseGroup.groups(Array(entry.senses.prefix(5)))
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    VStack(alignment: .leading, spacing: 5) {
                        if !group.pos.isEmpty {
                            Text(group.pos).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        ForEach(Array(group.senses.enumerated()), id: \.offset) { index, sense in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if group.senses.count > 1 {
                                    Text("\(index + 1)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                        .frame(width: 18, alignment: .leading)
                                }
                                Text(sense.text.isEmpty ? sense.english.prefix(3).joined(separator: "; ") : sense.text)
                                    .font(.body).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        } else {
            Text(word.meaning).font(.body).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func load(_ word: WordbookEntry?) async {
        guard let word, entries[word.id] == nil else { return }
        let dictionary = DictionaryService.shared
        if word.id.hasPrefix("ai:") {
            if let entry = dictionary.aiEntry(for: word.headword) { entries[word.id] = entry }
        } else if let entry = await dictionary.lookup(word.headword).first(where: { $0.id == word.id }) {
            entries[word.id] = entry
        }
    }

    private func face<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The shadow on the card's shape only: on the whole face it haloed every line of text.
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Theme.card)
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4))
    }

    private func next(remember: Bool) {
        guard let first = pile.first else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.35)) {
            flipped = false
            pile.removeFirst()
            if remember { remembered += 1 } else { pile.append(first) }
            round += 1
        }
    }
}

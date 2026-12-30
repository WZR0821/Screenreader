import SwiftUI
import UIKit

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
    var context: String? = nil
    var sourceID: String? = nil
    var id: String { word + "|" + ai.rawValue + "|" + (sourceID ?? "") }
}

/// Destination for pushing a bundled entry with zoom transition.
private struct EntryRoute: Hashable, Identifiable {
    let entry: DictionaryEntry
    let sourceID: String
    var id: String { entry.id + "|" + sourceID }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// The redesigned 词典 tab (3.0.0 (55), 08–10):
/// - Shared orange dividing line (172 when idle or listing multiple results;
///   smoothly shifts down to ~310 when a single entry matches after a 0.4s pause).
/// - Dictionary only: search, entry detail, recent lookups, and 收藏 (no review/Anki/word-of-day).
struct DictionaryTabView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.readerReduceMotion) private var reduceMotion
    @ObservedObject var dictionary = DictionaryService.shared
    @ObservedObject var store: SettingsStore
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject var stage = SplitStageCoordinator.shared

    @State private var query = ""
    @State private var results = DictionarySearchResults()
    @State private var searching = false
    @State private var expandedEntry: DictionaryEntry? = nil
    @State private var measuredHeadHeight: CGFloat = 0
    @State private var headwordRevealed = false
    @State private var wordRoute: DictionaryRoute? = nil
    @State private var entryRoute: EntryRoute? = nil
    @State private var showFavorites = false
    @State private var clearRecents = false
    @State private var keyboardHeight: CGFloat = 0
    @FocusState private var focused: Bool
    @Namespace private var zoomNamespace

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isCompactHeader: Bool { focused || keyboardHeight > 0 || !term.isEmpty }

    /// Exact single match in `results.direct` (headword, reading, alternate form, or inflected form).
    private var exactSingleMatch: DictionaryEntry? {
        guard !term.isEmpty else { return nil }
        let lower = term.lowercased()
        let exact = results.direct.filter { entry in
            entry.headword.lowercased() == lower
                || (entry.language == .japanese && entry.reading == term)
                || entry.otherForms.contains { $0.lowercased() == lower }
                || entry.note != nil
        }
        if exact.count == 1 { return exact[0] }
        return nil
    }

    /// Remaining direct matches when `expandedEntry` is already hoisted above the line.
    private var similarMatches: [DictionaryEntry] {
        guard let expandedEntry else { return Array(results.direct.prefix(30)) }
        return Array(results.direct.filter { $0.id != expandedEntry.id }.prefix(12))
    }

    var body: some View {
        NavigationStack {
            SplitStageView(stage: stage, tab: .dictionary) { metrics in
                upperContent(metrics)
            } lower: { metrics in
                lowerContent(metrics)
            } overlay: { _ in
                EmptyView()
            }
            .onDisappear {
                focused = false
                keyboardHeight = 0
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                guard router.tab == .dictionary, let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let overlap = max(0, UIScreen.main.bounds.height - frame.minY)
                if abs(keyboardHeight - overlap) > 1 { keyboardHeight = overlap }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                if keyboardHeight != 0 { keyboardHeight = 0 }
            }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focused = false }
                        .accessibilityIdentifier("dismissDictionaryKeyboard")
                }
            }
            .navigationDestination(item: $wordRoute) { route in
                zoomedDestination(sourceID: route.sourceID) {
                    DictionaryWordPage(word: route.word, context: route.context, ai: route.ai, store: store)
                }
            }
            .navigationDestination(item: $entryRoute) { route in
                zoomedDestination(sourceID: route.sourceID) {
                    DictionaryEntryPage(entry: route.entry, store: store)
                }
            }
            .navigationDestination(isPresented: $showFavorites) {
                zoomedDestination(sourceID: "favorites-button") {
                    WordbookView(store: store)
                }
            }
            .task(id: term) {
                await runSearch(for: term)
            }
            .onAppear {
                updateLinePosition(animated: false)
            }
            .onChange(of: focused) { _, _ in
                updateLinePosition(animated: true, duration: 0.32)
            }
            .onChange(of: keyboardHeight > 0) { _, _ in
                updateLinePosition(animated: true, duration: 0.32)
            }
            .onChange(of: measuredHeadHeight) { _, _ in
                if expandedEntry != nil {
                    updateLinePosition(animated: true, duration: 0.32)
                }
            }
            .onChange(of: router.tab) { _, newTab in
                if newTab == .dictionary {
                    updateLinePosition(animated: false)
                }
            }
            .lineConfirmSheet(
                isPresented: $clearRecents,
                title: "清除最近查过？",
                message: "最近查过的词会被清空，不会影响已收藏的词。",
                cancelTitle: "先不清",
                confirmTitle: "清除",
                isDestructive: true,
                confirmIdentifier: "confirmClearDictionaryHistory"
            ) {
                dictionary.clearHistory()
                LineToastCenter.shared.show("已清除最近查过", systemImage: "checkmark")
            }
            .lineToastHost(bottomOffset: 112)
        }
    }

    @ViewBuilder
    private func zoomedDestination<Content: View>(sourceID: String?, @ViewBuilder content: () -> Content) -> some View {
        if let sourceID, !reduceMotion {
            content().navigationTransition(.zoom(sourceID: sourceID, in: zoomNamespace))
        } else {
            content()
        }
    }

    // MARK: - Upper Dark Half

    private func upperContent(_ metrics: SplitStageGeometry) -> some View {
        let headerTop = metrics.headerTop
        let compact = isCompactHeader
        let titleSize: CGFloat = compact ? 28 : 46
        let titleTop: CGFloat = compact ? headerTop + 6 : headerTop + 9
        let buttonsTop: CGFloat = compact ? headerTop - 2 : headerTop + 13
        let searchTop: CGFloat = compact ? headerTop + 51 : headerTop + 91
        let searchHeight: CGFloat = compact ? 54 : 58
        let headTop: CGFloat = searchTop + searchHeight + 14

        return ZStack(alignment: .topLeading) {
            // Title (46pt bold idle -> 28pt bold compact) + two 48pt circular buttons
            HStack(alignment: .center, spacing: 8) {
                Text("词典")
                    .font(.system(size: titleSize, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(theme.upperText)
                    .padding(.leading, 6)
                    .accessibilityAddTraits(.isHeader)

                Spacer()
            }
            .offset(y: titleTop)
            .padding(.horizontal, 16)
            .animation(reduceMotion ? nil : SplitStageCoordinator.lineAnimation(duration: 0.32), value: compact)

            HStack(spacing: 8) {
                Spacer()
                DictionaryTextSizeButton(onDarkSurface: true)

                Button {
                    focused = false
                    showFavorites = true
                } label: {
                    Image(systemName: "star")
                }
                .buttonStyle(LineCircleButtonStyle(onDarkSurface: true, diameter: 48, iconSize: 20))
                .matchedTransitionSource(id: "favorites-button", in: zoomNamespace)
                .accessibilityLabel("收藏")
                .accessibilityIdentifier("openWordbook")
            }
            .padding(.horizontal, 18)
            .offset(y: buttonsTop)
            .animation(reduceMotion ? nil : SplitStageCoordinator.lineAnimation(duration: 0.32), value: compact)

            // Search bar (58pt idle / 54pt compact, corner radius 19, 20pt text, orange focus line)
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(theme.upperText.opacity(0.80))
                    .accessibilityHidden(true)

                TextField(
                    "",
                    text: $query,
                    prompt: Text("输入英语、日语或中文").foregroundStyle(theme.upperText.opacity(0.75))
                )
                .scaledFont(size: 20, relativeTo: .body, maxSize: 26)
                .foregroundStyle(theme.upperText)
                .tint(theme.scanLine)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit(submit)
                .accessibilityIdentifier("dictionarySearchField")

                if !query.isEmpty {
                    Button {
                        query = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(theme.upperSecondary)
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除输入")
                    .accessibilityIdentifier("clearDictionarySearch")
                }
            }
            .lineInputField(isFocused: focused, onDarkSurface: true, height: searchHeight, cornerRadius: 19)
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .padding(.horizontal, 16)
            .offset(y: searchTop)
            .animation(reduceMotion ? nil : SplitStageCoordinator.lineAnimation(duration: 0.32), value: compact)

            // Hoisted single-match headword block (09词典-查到就显示.png)
            if let entry = expandedEntry {
                DictionaryDarkHeadwordBlock(entry: entry, searchTerm: term)
                    .dictionaryTextSize()
                    .padding(.horizontal, 22)
                    .background {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { measuredHeadHeight = geo.size.height }
                                .onChange(of: geo.size.height) { _, h in measuredHeadHeight = h }
                        }
                    }
                    .opacity(headwordRevealed || reduceMotion ? 1 : 0)
                    .offset(y: headTop + (headwordRevealed || reduceMotion ? 0 : 10))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: headwordRevealed)
            }
        }
        .frame(width: metrics.size.width, height: max(0, metrics.lineY), alignment: .topLeading)
    }

    // MARK: - Lower Surface Half

    private func lowerContent(_ metrics: SplitStageGeometry) -> some View {
        // Round 3 1.2: keyboardFrameEnd already includes the keyboard accessory toolbar ("完成"),
        // so only add 8pt breathing room instead of subtracting an extra 56pt.
        let keyboardClearance: CGFloat = keyboardHeight > 0 ? keyboardHeight + 8 : 0
        let availableHeight = max(80, metrics.size.height - metrics.lowerTopY - keyboardClearance)
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if dictionary.store.languages.isEmpty {
                    Text("词库没有装好，请重新安装读屏。")
                        .font(.footnote)
                        .foregroundStyle(theme.lowerSecondary)
                        .padding(.top, 16)
                }

                if term.isEmpty {
                    recentHistorySection
                } else {
                    searchResultsSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, keyboardHeight > 0 ? 16 : max(metrics.bottomInset, 24) + 32)
            .dictionaryTextSize()
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, maxHeight: keyboardHeight > 0 ? availableHeight : .infinity, alignment: .top)
        .clipped()
    }

    // MARK: - Recent Lookups (08词典-最近查过.png)

    @ViewBuilder
    private var recentHistorySection: some View {
        if dictionary.history.isEmpty {
            Text("查过的词会留在这里。")
                .font(.subheadline)
                .foregroundStyle(theme.lowerSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
                .accessibilityIdentifier("dictionaryEmptyHistory")
        } else {
            HStack {
                Text("最近查过")
                    .scaledFont(size: 14, relativeTo: .footnote, maxSize: 22)
                    .foregroundStyle(theme.lowerSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("清除") {
                    clearRecents = true
                }
                .scaledFont(size: 15, weight: .semibold, relativeTo: .footnote, maxSize: 22)
                .foregroundStyle(theme.lowerAccent)
                .accessibilityIdentifier("clearDictionaryHistory")
            }
            .padding(.horizontal, 4)
            .padding(.top, 16)
            .padding(.bottom, 7)

            VStack(spacing: 0) {
                ForEach(Array(dictionary.history.enumerated()), id: \.element.id) { index, item in
                    let sourceID = "recent-\(item.id)"
                    let lang: DictionaryLanguage = item.id.hasPrefix("ja:") || DictionaryStore.isJapaneseOrKanji(item.headword) ? .japanese : .english
                    let parsed = HistoryFormatting.splitPartOfSpeech(from: item.meaning, explicitPOS: item.partOfSpeech, maxSenses: 3)
                    let saved = dictionary.wordbook.contains { $0.id == item.id || $0.headword == item.headword }
                    SwipeToDeleteRow(onDelete: { dictionary.removeHistory(item.id) }, onOpen: {
                        focused = false
                        wordRoute = DictionaryRoute(word: item.headword, ai: item.viaAI ? .always : .never, sourceID: sourceID)
                    }) { open in
                        Button(action: open) {
                            DictionarySplitRow(
                                language: lang,
                                headword: item.headword,
                                reading: item.reading,
                                partOfSpeech: parsed.pos,
                                meaning: parsed.body,
                                viaAI: item.viaAI,
                                isSaved: saved,
                                timeText: item.date.map { HistoryFormatting.relativeTime($0) }
                            )
                        }
                        .buttonStyle(.plain)
                        .matchedTransitionSource(id: sourceID, in: zoomNamespace)
                        .accessibilityIdentifier("dictionaryHistory-" + item.headword)
                    }

                    if index < dictionary.history.count - 1 {
                        Rectangle().fill(theme.lowerSeparator).frame(height: 0.7)
                    }
                }
            }
            .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    // MARK: - Search Results (09 & 10)

    @ViewBuilder
    private var searchResultsSection: some View {
        if searching && results.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                StageWords(
                    upperText: "正在查",
                    lowerText: "正在查",
                    preferredSize: 34,
                    minSize: 26,
                    upperColor: theme.scanLine,
                    lowerColor: theme.lowerText,
                    lineColor: theme.scanLine,
                    reduceMotionOverride: reduceMotion,
                    accessibilityAnnouncement: "正在查词"
                )
                OrangeShimmerSkeleton(
                    widths: [0.48, 1.0, 0.76],
                    baseColor: theme.lowerSeparator,
                    sweepColor: theme.scanLine,
                    reduceMotionOverride: reduceMotion
                )
            }
            .padding(.horizontal, 4)
            .padding(.top, 28)
            .accessibilityIdentifier("dictionarySearchWorking")
        } else if results.isEmpty {
            VStack(spacing: 14) {
                Text("词库里没有「\(term)」")
                    .font(.headline)
                    .foregroundStyle(theme.lowerText)
                Text("可以让 AI 查这个词的读音和释义。")
                    .font(.subheadline)
                    .foregroundStyle(theme.lowerSecondary)
                Button {
                    focused = false
                    wordRoute = DictionaryRoute(word: term, ai: .always)
                } label: {
                    Label("AI 查词", systemImage: "sparkles")
                }
                .buttonStyle(LinePrimaryButtonStyle(height: 58, cornerRadius: 20, fontSize: 19, variant: .primary, fullWidth: true))
                .accessibilityIdentifier("dictionaryAISearch")
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.top, 42)
        } else {
            let hoistAI = results.shouldHoistAILookup(for: term)

            // Round 3 1.2: Only hoist 「用 AI 查『…』」 to the first row when there are at most
            // 2 hits and no exact/inflected match (so long prefix lists like "reserv" don't jump).
            if hoistAI {
                aiLookupRow(title: "用 AI 查「\(term)」", topPadding: 14)
            }

            if let expanded = expandedEntry {
                DictionarySplitEntryBody(entry: expanded, store: store)
                    .padding(.top, 16)
                    .padding(.bottom, 8)
            }

            let directList = similarMatches
            if !directList.isEmpty {
                sectionHeader(expandedEntry != nil ? "相近的词" : "词条")
                entriesCard(directList, query: nil, prefix: "direct")
            }

            if !results.english.isEmpty {
                sectionHeader("英语 · 意思是「\(term)」")
                entriesCard(results.english, query: term, prefix: "rev-en")
            }

            if !results.japanese.isEmpty {
                sectionHeader("日语 · 意思是「\(term)」")
                entriesCard(results.japanese, query: term, prefix: "rev-ja")
            }

            // When an exact/inflected match exists or there are >2 prefix hits, keep AI lookup at the bottom.
            if !hoistAI {
                aiLookupRow(title: "没有想找的？用 AI 查「\(term)」", topPadding: 16)
            }
        }
    }

    private func aiLookupRow(title: String, topPadding: CGFloat) -> some View {
        Button {
            focused = false
            wordRoute = DictionaryRoute(word: term, ai: .always)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                Text(title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.lowerSecondary)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(theme.lowerAccent)
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
            .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.top, topPadding)
        .accessibilityIdentifier("dictionaryAISearch")
        .reportLayoutFrame("dictionaryAISearch")
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .scaledFont(size: 14, relativeTo: .footnote, maxSize: 22)
            .foregroundStyle(theme.lowerSecondary)
            .padding(.horizontal, 4)
            .padding(.top, 16)
            .padding(.bottom, 7)
            .accessibilityAddTraits(.isHeader)
    }

    private func entriesCard(_ entries: [DictionaryEntry], query: String?, prefix: String) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let sourceID = "\(prefix)-\(entry.id)"
                let formatted = HistoryFormatting.dictionaryRowMeaning(for: entry, query: query, maxSenses: 3)
                Button {
                    focused = false
                    entryRoute = EntryRoute(entry: entry, sourceID: sourceID)
                } label: {
                    DictionarySplitRow(
                        language: entry.language,
                        headword: entry.headword,
                        reading: entry.reading,
                        partOfSpeech: formatted.pos,
                        meaning: formatted.body,
                        viaAI: entry.isAIEntry,
                        isSaved: dictionary.isSaved(entry),
                        searchTerm: term,
                        reverseLookup: query != nil
                    )
                }
                .buttonStyle(.plain)
                .matchedTransitionSource(id: sourceID, in: zoomNamespace)
                .accessibilityIdentifier("dictionaryResult-" + entry.id)

                if index < entries.count - 1 {
                    Rectangle().fill(theme.lowerSeparator).frame(height: 0.7)
                }
            }
        }
        .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func shortMeaning(_ raw: String) -> String {
        var stripped = raw.replacingOccurrences(
            of: #"^(?:[a-z]{1,6}\.(?:\s*&\s*[a-z]{1,6}\.)?|\[[^\]]{1,6}\])\s*"#,
            with: "",
            options: .regularExpression
        )
        // Strip Japanese Chinese-language POS chains such as 「名词 · する动词 · 自动词 停业」
        stripped = stripped.replacingOccurrences(
            of: #"^(?:(?:名词|动词|形容词|副词|连词|助词|叹词|代词|数词|量词|接头词?|接尾词?|惯用语?|自动词|他动词|一段动词|五段动词|する动词|な形容词|い形容词|サ变动词|カ变动词|表达|短语|专有名词|代名词|接续词|感动词)(?:\s*·\s*)?)+\s+"#,
            with: "",
            options: .regularExpression
        )
        let first = stripped.components(separatedBy: CharacterSet(charactersIn: ";；,，、"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return first ?? raw
    }

    // MARK: - Search & Line Animation

    private func submit() {
        focused = false
        guard !term.isEmpty else { return }
        if let expandedEntry {
            dictionary.noteLookup(expandedEntry)
            return
        }
        wordRoute = DictionaryRoute(word: term, ai: .ifMissing)
    }

    private func runSearch(for currentTerm: String) async {
        guard !currentTerm.isEmpty else {
            results = DictionarySearchResults()
            searching = false
            collapseExpanded(animated: true, duration: 0.30)
            return
        }
        searching = true
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let found = await dictionary.search(currentTerm)
        guard !Task.isCancelled else { return }
        results = found
        searching = false

        let candidate = exactSingleMatch
        guard let candidate else {
            collapseExpanded(animated: true, duration: 0.26)
            return
        }

        // Wait ~0.4s after typing pauses before hoisting the lone entry above the line (section 3).
        // Do not record into 最近查过 yet so half-typed words never pollute history (fix #14).
        if expandedEntry == nil {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
        }
        headwordRevealed = false
        expandedEntry = candidate
        updateLinePosition(animated: true, duration: 0.32)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.26)) {
            headwordRevealed = true
        }
    }

    private func collapseExpanded(animated: Bool, duration: Double) {
        if expandedEntry != nil {
            expandedEntry = nil
            headwordRevealed = false
            measuredHeadHeight = 0
        }
        updateLinePosition(animated: animated, duration: duration)
    }

    private func updateLinePosition(animated: Bool, duration: Double = 0.30) {
        let topInset = stage.topInset
        let targetY: CGFloat
        if expandedEntry != nil {
            let headTop = SplitLineMetrics.headerTop(topInset: topInset) + 47 + 54 + 14
            targetY = measuredHeadHeight > 0
                ? SplitLineMetrics.dictionaryExpandedY(topInset: topInset, measuredBottom: headTop + measuredHeadHeight)
                : SplitLineMetrics.dictionaryExpandedY(topInset: topInset)
        } else if isCompactHeader {
            targetY = SplitLineMetrics.dictionaryCollapsedY(topInset: topInset)
        } else {
            targetY = SplitLineMetrics.dictionaryIdleY(topInset: topInset)
        }
        stage.setDesiredY(targetY, for: .dictionary, activeTab: router.tab, animated: animated, duration: duration, reduceMotion: reduceMotion)
    }
}

// MARK: - Shared List Row (08 & 10)

/// Arranges headword (+ optional AI sparkle) and Japanese reading on one horizontal line when
/// both fit inside the proposed width; wraps the reading neatly onto a second line below the
/// headword when narrow screens or large dictionary text sizes would otherwise truncate it (B).
private struct DictionaryLeadingLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let head = subviews[0].sizeThatFits(.unspecified)
        guard subviews.count >= 2 else {
            let maxW = proposal.width ?? head.width
            return CGSize(width: min(head.width, maxW), height: head.height)
        }
        let sub = subviews[1].sizeThatFits(.unspecified)
        let inlineWidth = head.width + spacing + sub.width
        if let maxW = proposal.width, inlineWidth > maxW + 0.5 {
            let stackedW = min(maxW, max(head.width, sub.width))
            return CGSize(width: stackedW, height: head.height + lineSpacing + sub.height)
        }
        return CGSize(width: inlineWidth, height: max(head.height, sub.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let head = subviews[0].sizeThatFits(.unspecified)
        guard subviews.count >= 2 else {
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: min(head.width, bounds.width), height: head.height)
            )
            return
        }
        let sub = subviews[1].sizeThatFits(.unspecified)
        let inlineWidth = head.width + spacing + sub.width
        if inlineWidth <= bounds.width + 0.5 {
            // Single line, visually aligned near the baseline.
            let headY = bounds.midY
            let subY = bounds.midY + (head.height - sub.height) * 0.22
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: headY),
                anchor: .leading,
                proposal: ProposedViewSize(width: head.width, height: head.height)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX + head.width + spacing, y: subY),
                anchor: .leading,
                proposal: ProposedViewSize(width: sub.width, height: sub.height)
            )
        } else {
            // Stacked: headword on top, full reading underneath so neither truncates.
            let totalH = head.height + lineSpacing + sub.height
            let startY = bounds.midY - totalH / 2
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: startY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(head.width, bounds.width), height: head.height)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: startY + head.height + lineSpacing),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(sub.width, bounds.width), height: sub.height)
            )
        }
    }
}

/// Horizontal row layout for dictionary entries (B):
/// - Badge takes its natural size.
/// - Trailing meaning takes only its actual natural width up to `maxMeaningWidth` (165pt),
///   never reserving empty space when short.
/// - Leading headword + reading get priority so long words and Japanese readings stay intact;
///   when single-line leading + meaning overflows, first lets leading stack reading under headword
///   so headword, reading, and meaning all fit cleanly; only if still tight does meaning shrink
///   first (keeping at least `minMeaningWidth`), and only after that does leading shrink.
private struct DictionarySplitRowLayout: Layout {
    let badgeSpacing: CGFloat
    let minGap: CGFloat
    let maxMeaningWidth: CGFloat
    let minMeaningWidth: CGFloat

    private func allocate(totalWidth: CGFloat, subviews: Subviews) -> (badgeW: CGFloat, leadW: CGFloat, meanW: CGFloat) {
        guard !subviews.isEmpty else { return (0, 0, 0) }
        let badgeW = subviews[0].sizeThatFits(.unspecified).width
        let available = max(0, totalWidth - badgeW - badgeSpacing)
        guard subviews.count >= 2 else { return (badgeW, 0, 0) }
        let leadIdeal = subviews[1].sizeThatFits(.unspecified).width
        guard subviews.count >= 3 else {
            return (badgeW, min(leadIdeal, available), 0)
        }
        let meanIdeal = subviews[2].sizeThatFits(.unspecified).width
        let meanCap = min(meanIdeal, maxMeaningWidth)

        if leadIdeal + minGap + meanCap <= available {
            // Everything fits cleanly on a single line at natural width.
            return (badgeW, leadIdeal, meanCap)
        }
        // Check if leading can stack (e.g. Japanese headword + reading) so neither headword nor reading truncates.
        if leadIdeal > 2 {
            let leadInlineH = subviews[1].sizeThatFits(.unspecified).height
            let stackedProbe = subviews[1].sizeThatFits(ProposedViewSize(width: leadIdeal - 1, height: nil))
            if stackedProbe.height > leadInlineH + 2 {
                let stackedW = stackedProbe.width
                if stackedW + minGap + meanCap <= available {
                    return (badgeW, stackedW, meanCap)
                }
                let reservedMean = min(meanCap, minMeaningWidth)
                let leadW = min(stackedW, max(0, available - minGap - reservedMean))
                let meanW = min(meanCap, max(0, available - leadW - minGap))
                return (badgeW, leadW, meanW)
            }
        }
        // Tight row (single-item leading): preserve headword first while keeping at least minMeaningWidth for meaning.
        let reservedMean = min(meanCap, minMeaningWidth)
        let leadW = min(leadIdeal, max(0, available - minGap - reservedMean))
        let meanW = min(meanCap, max(0, available - leadW - minGap))
        return (badgeW, leadW, meanW)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 340
        let (badgeW, leadW, meanW) = allocate(totalWidth: width, subviews: subviews)
        var height: CGFloat = 0
        if subviews.count >= 1 {
            height = max(height, subviews[0].sizeThatFits(ProposedViewSize(width: badgeW, height: nil)).height)
        }
        if subviews.count >= 2 {
            height = max(height, subviews[1].sizeThatFits(ProposedViewSize(width: leadW, height: nil)).height)
        }
        if subviews.count >= 3 {
            height = max(height, subviews[2].sizeThatFits(ProposedViewSize(width: meanW, height: nil)).height)
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (badgeW, leadW, meanW) = allocate(totalWidth: bounds.width, subviews: subviews)
        if subviews.count >= 1 {
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: badgeW, height: bounds.height)
            )
        }
        if subviews.count >= 2 {
            subviews[1].place(
                at: CGPoint(x: bounds.minX + badgeW + badgeSpacing, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: leadW, height: bounds.height)
            )
        }
        if subviews.count >= 3 && meanW > 0 {
            subviews[2].place(
                at: CGPoint(x: bounds.maxX, y: bounds.midY),
                anchor: .trailing,
                proposal: ProposedViewSize(width: meanW, height: bounds.height)
            )
        }
    }
}

/// 3.3 Two-row dictionary entry list item (mockup #1, ~84pt tall):
/// - Row 1: headword 21pt bold + reading 14pt (never truncated; wraps under headword if needed) + optional star + time 13pt
/// - Row 2: accented part-of-speech + up to 3 senses (16pt, max 2 lines)
/// Top-row header layout for `DictionarySplitRow`:
/// - Subview 0: headword (+ optional AI sparkle)
/// - Subview 1: reading (or 0-width spacer when absent)
/// - Subview 2: trailing star & time metadata (or 0-width spacer when absent)
/// Keeps headword + reading + trailing on one line when all fit cleanly; otherwise
/// keeps headword + trailing on line 1 and drops reading cleanly to line 2 across the
/// full row width so star/time never squeeze reading into ellipsis.
private struct DictionaryHeaderRowLayout: Layout {
    let spacing: CGFloat
    let trailingSpacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count >= 3 else {
            let maxW = proposal.width ?? 340
            let h = subviews.map { $0.sizeThatFits(proposal).height }.max() ?? 0
            return CGSize(width: maxW, height: h)
        }
        let maxW = proposal.width ?? 340
        let head = subviews[0].sizeThatFits(.unspecified)
        let reading = subviews[1].sizeThatFits(.unspecified)
        let trailing = subviews[2].sizeThatFits(.unspecified)
        let headW = ceil(head.width)
        let readW = reading.width > 0.5 ? ceil(reading.width) : 0
        let trailW = trailing.width > 0.5 ? ceil(trailing.width) : 0
        let readGap: CGFloat = readW > 0 ? spacing : 0
        let trailGap: CGFloat = trailW > 0 ? trailingSpacing : 0

        if readW == 0 {
            let line1MaxHead = max(40, maxW - trailW - trailGap)
            let h1 = max(subviews[0].sizeThatFits(ProposedViewSize(width: min(headW, line1MaxHead), height: nil)).height, trailing.height)
            return CGSize(width: maxW, height: h1)
        }
        if headW + readGap + readW + trailGap + trailW <= maxW {
            return CGSize(width: maxW, height: max(head.height, max(reading.height, trailing.height)))
        }
        let line1MaxHead = max(40, maxW - trailW - trailGap)
        let h1 = max(subviews[0].sizeThatFits(ProposedViewSize(width: min(headW, line1MaxHead), height: nil)).height, trailing.height)
        let readFitW = min(readW, maxW)
        let h2 = subviews[1].sizeThatFits(ProposedViewSize(width: readFitW, height: nil)).height
        return CGSize(width: maxW, height: h1 + lineSpacing + h2)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 3 else { return }
        let maxW = bounds.width
        let head = subviews[0].sizeThatFits(.unspecified)
        let reading = subviews[1].sizeThatFits(.unspecified)
        let trailing = subviews[2].sizeThatFits(.unspecified)
        let headW = ceil(head.width)
        let readW = reading.width > 0.5 ? ceil(reading.width) : 0
        let trailW = trailing.width > 0.5 ? ceil(trailing.width) : 0
        let readGap: CGFloat = readW > 0 ? spacing : 0
        let trailGap: CGFloat = trailW > 0 ? trailingSpacing : 0

        if readW == 0 {
            let line1MaxHead = max(40, maxW - trailW - trailGap)
            let headFitted = subviews[0].sizeThatFits(ProposedViewSize(width: min(headW, line1MaxHead), height: nil))
            let midY = bounds.midY
            subviews[0].place(at: CGPoint(x: bounds.minX, y: midY), anchor: .leading,
                              proposal: ProposedViewSize(width: min(headW, line1MaxHead), height: headFitted.height))
            subviews[1].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: 0, height: 0))
            if trailW > 0 {
                subviews[2].place(at: CGPoint(x: bounds.maxX, y: midY), anchor: .trailing,
                                  proposal: ProposedViewSize(width: trailW, height: trailing.height))
            } else {
                subviews[2].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: 0, height: 0))
            }
            return
        }

        if headW + readGap + readW + trailGap + trailW <= maxW {
            let lineH = max(head.height, max(reading.height, trailing.height))
            let midY = bounds.minY + lineH / 2
            subviews[0].place(at: CGPoint(x: bounds.minX, y: midY), anchor: .leading,
                              proposal: ProposedViewSize(width: headW, height: head.height))
            subviews[1].place(at: CGPoint(x: bounds.minX + headW + readGap, y: midY + (head.height - reading.height) * 0.2), anchor: .leading,
                              proposal: ProposedViewSize(width: readW, height: reading.height))
            if trailW > 0 {
                subviews[2].place(at: CGPoint(x: bounds.maxX, y: midY), anchor: .trailing,
                                  proposal: ProposedViewSize(width: trailW, height: trailing.height))
            } else {
                subviews[2].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: 0, height: 0))
            }
        } else {
            let line1MaxHead = max(40, maxW - trailW - trailGap)
            let headFitted = subviews[0].sizeThatFits(ProposedViewSize(width: min(headW, line1MaxHead), height: nil))
            let line1H = max(headFitted.height, trailing.height)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY + line1H / 2), anchor: .leading,
                              proposal: ProposedViewSize(width: min(headW, line1MaxHead), height: headFitted.height))
            if trailW > 0 {
                subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.minY + line1H / 2), anchor: .trailing,
                                  proposal: ProposedViewSize(width: trailW, height: trailing.height))
            } else {
                subviews[2].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: 0, height: 0))
            }
            let readFittedW = min(readW, maxW)
            let readFittedH = subviews[1].sizeThatFits(ProposedViewSize(width: readFittedW, height: nil)).height
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + line1H + lineSpacing), anchor: .topLeading,
                              proposal: ProposedViewSize(width: readFittedW, height: readFittedH))
        }
    }
}

extension DictionaryHit {
    static func styled(_ text: String, ranges: [Range<String.Index>], base: Color, emphasis: Color) -> AttributedString {
        var result = AttributedString()
        var start = text.startIndex
        for range in ranges {
            var plain = AttributedString(String(text[start..<range.lowerBound]))
            plain.foregroundColor = base
            result += plain
            var hit = AttributedString(String(text[range]))
            hit.foregroundColor = emphasis
            hit.inlinePresentationIntent = .stronglyEmphasized
            result += hit
            start = range.upperBound
        }
        var tail = AttributedString(String(text[start...]))
        tail.foregroundColor = base
        result += tail
        return result
    }
}

struct DictionarySplitRow: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let language: DictionaryLanguage
    let headword: String
    let reading: String?
    var partOfSpeech: String? = nil
    let meaning: String
    var viaAI: Bool = false
    var isSaved: Bool = false
    var timeText: String? = nil
    var searchTerm: String = ""
    var reverseLookup = false

    private var visibleReading: String? {
        guard let reading, !reading.isEmpty, reading != headword else { return nil }
        return reading
    }

    private var parsedMeaning: (pos: String?, body: String) {
        HistoryFormatting.splitPartOfSpeech(from: meaning, explicitPOS: partOfSpeech, maxSenses: 3)
    }

    var body: some View {
        let detail = parsedMeaning
        let hit = DictionaryHit.find(searchTerm, headword: headword, reading: visibleReading, language: language,
                                     reverseMeaning: reverseLookup ? detail.body : nil)
        let unchanged = hit.headword.isEmpty || hit.headword.first == (headword.startIndex..<headword.endIndex)
        VStack(alignment: .leading, spacing: 5) {
            // Top layer: headword (21pt bold) + reading (14pt) + trailing star & time (13pt)
            DictionaryHeaderRowLayout(spacing: 8, trailingSpacing: 8, lineSpacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(DictionaryHit.styled(headword, ranges: hit.headword,
                                              base: unchanged ? theme.lowerText : theme.lowerSecondary, emphasis: theme.lowerText))
                        .scaledFont(size: 21, weight: unchanged ? .bold : .regular, relativeTo: .title3, maxSize: 32)
                        .transaction { $0.animation = nil }
                        .foregroundStyle(theme.lowerText)
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .layoutPriority(2)
                        .reportLayoutFrame("dictRowHeadword-\(headword)")
                    if viaAI { aiSparkle }
                }

                if let visibleReading {
                    Text(DictionaryHit.styled(visibleReading, ranges: hit.reading, base: theme.lowerSecondary, emphasis: theme.lowerText))
                        .scaledFont(size: 14, relativeTo: .footnote, maxSize: 22)
                        .transaction { $0.animation = nil }
                        .foregroundStyle(theme.lowerSecondary)
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .layoutPriority(2)
                        .reportLayoutFrame("dictRowReading-\(headword)")
                } else {
                    Color.clear.frame(width: 0, height: 0)
                }

                if isSaved || (timeText != nil && !(timeText?.isEmpty ?? true)) {
                    HStack(spacing: 4) {
                        if isSaved {
                            Image(systemName: "star.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(theme.scanLine)
                                .accessibilityLabel("已收藏")
                        }
                        if let timeText, !timeText.isEmpty {
                            Text(timeText)
                                .scaledFont(size: 13, relativeTo: .caption, maxSize: 18)
                                .foregroundStyle(theme.lowerSecondary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize()
                                .accessibilityIdentifier("dictRowTime-\(headword)")
                        }
                    }
                } else {
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Second layer: accented part-of-speech + up to 3 senses (16pt, max 2 lines)
            if !detail.body.isEmpty || detail.pos != nil {
                meaningText(pos: detail.pos, body: detail.body, ranges: hit.meaning)
                    .transaction { $0.animation = nil }
                    .scaledFont(size: 16, relativeTo: .body, maxSize: 24)
                    .lineSpacing(3)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .reportLayoutFrame("dictRowMeaning-\(headword)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func meaningText(pos: String?, body: String, ranges: [Range<String.Index>]) -> Text {
        let gloss = DictionaryHit.styled(body, ranges: ranges, base: theme.lowerSecondary, emphasis: theme.lowerText)
        guard let pos, !pos.isEmpty else { return Text(gloss) }
        var prefix = AttributedString(pos + (body.isEmpty ? "" : " "))
        prefix.foregroundColor = theme.lowerAccent
        prefix.inlinePresentationIntent = .stronglyEmphasized
        return Text(prefix + gloss)
    }

    private var aiSparkle: some View {
        Image(systemName: "sparkles")
            .font(.caption2)
            .foregroundStyle(theme.lowerSecondary)
            .accessibilityLabel("由 AI 查得")
    }
}

/// Reject vertical motion *before* recognizing a drag. Ignoring it in
/// onChanged is too late if a fast swipe already cancelled the parent scroll.
private struct RowSwipePan: UIGestureRecognizerRepresentable {
    let canClose: Bool
    let action: (UIPanGestureRecognizer) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canClose = false

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return (canClose || velocity.x < 0) && abs(velocity.x) > abs(velocity.y) * 1.35
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.canClose = canClose
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        action(recognizer)
    }
}

/// Lightweight swipe-left-to-delete row wrapper for card lists outside `List`.
struct SwipeToDeleteRow<Content: View>: View {
    var cornerRadius: CGFloat = 0
    var includeDeleteContextMenu: Bool = true
    let onDelete: () -> Void
    let onOpen: () -> Void
    @ViewBuilder var content: (@escaping () -> Void) -> Content
    @Environment(\.readerReduceMotion) private var reduceMotion
    @State private var offsetX: CGFloat = 0
    @State private var revealed = false
    @State private var swiping = false

    private let deleteWidth: CGFloat = 76

    private func settle(open: Bool) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            revealed = open
            offsetX = open ? -deleteWidth : 0
        }
    }

    private func activate() {
        // A drag and Button can both end on the same touch-up.
        guard !swiping else { return }
        if revealed { settle(open: false) } else { onOpen() }
    }

    private func swipe(_ pan: UIPanGestureRecognizer) {
        let dx = pan.translation(in: nil).x
        let base: CGFloat = revealed ? -deleteWidth : 0
        switch pan.state {
        case .began, .changed:
            swiping = true
            offsetX = min(0, max(-deleteWidth - 20, base + dx))
            return
        case .ended:
            let rate = UIScrollView.DecelerationRate.normal.rawValue
            let projected = dx + pan.velocity(in: nil).x / 1000 * rate / (1 - rate)
            settle(open: base + dx < -deleteWidth * 0.45 || projected < -60)
        case .cancelled, .failed:
            guard swiping else { return }
            settle(open: revealed)
        default:
            return
        }
        // Keep the release consumed through both callbacks, in either order.
        DispatchQueue.main.async { swiping = false }
    }

    var body: some View {
        let base = ZStack(alignment: .trailing) {
            if offsetX < -2 || revealed {
                Button(role: .destructive) {
                    settle(open: false)
                    onDelete()
                } label: {
                    Text("删除")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: deleteWidth)
                        .frame(maxHeight: .infinity)
                        .background(Color.red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除")
            }

            content(activate)
                .offset(x: offsetX)
                .gesture(RowSwipePan(canClose: revealed, action: swipe))
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

        if includeDeleteContextMenu {
            base.contextMenu {
                Button("删除", systemImage: "trash", role: .destructive, action: onDelete)
            }
        } else {
            base
        }
    }
}

// MARK: - 收藏 (Favorites; formerly 生词本, preserves wordbook.json untouched)

/// Saved words page (section 6): view saved words, delete words, and export CSV table.
/// Flashcard review and Anki export have been removed; existing `wordbook.json` entries remain intact.
struct WordbookView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var dictionary = DictionaryService.shared
    var store: SettingsStore = .shared
    @State private var exportFile: ExportFile?
    @State private var exportError: String?
    @State private var selectedRoute: DictionaryRoute?

    private struct ExportFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    private struct ExportSheet: UIViewControllerRepresentable {
        let file: URL
        func makeUIViewController(context: Context) -> UIActivityViewController {
            UIActivityViewController(activityItems: [file], applicationActivities: nil)
        }
        func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
    }

    private func exportTable() {
        do {
            exportFile = ExportFile(url: try dictionary.exportCSV())
            exportError = nil
        } catch {
            exportError = "导出失败，请检查可用空间后重试。\n" + error.localizedDescription
        }
    }

    var body: some View {
        SplitCollapsiblePage(
            title: "收藏",
            subtitle: dictionary.wordbook.isEmpty ? "还没有收藏的词" : "\(dictionary.wordbook.count) 个词",
            preset: .standard,
            backIdentifier: "favoritesBack",
            onBack: { dismiss() }
        ) {
            HStack(spacing: 8) {
                DictionaryTextSizeButton(onDarkSurface: true)
                if !dictionary.wordbook.isEmpty {
                    Button { exportTable() } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(LineCircleButtonStyle(onDarkSurface: true, diameter: 48, iconSize: 19))
                    .accessibilityLabel("导出表格")
                    .accessibilityIdentifier("exportFavoritesCSV")
                }
            }
        } content: { bottomInset, _ in
            VStack(alignment: .leading, spacing: 16) {
                if let message = dictionary.storageError {
                    ErrorBanner(message: message)
                }

                if dictionary.wordbook.isEmpty {
                    Text("点词条右边的星，词就收在这里。")
                        .scaledFont(size: 16, relativeTo: .subheadline, maxSize: 22)
                        .foregroundStyle(theme.lowerSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 52)
                        .accessibilityIdentifier("favoritesEmptyState")
                } else {
                    ForEach(groupedFavorites, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title)
                                .scaledFont(size: 15, weight: .semibold, relativeTo: .footnote, maxSize: 20)
                                .foregroundStyle(theme.lowerSecondary)
                                .padding(.leading, 4)
                                .accessibilityAddTraits(.isHeader)

                            VStack(spacing: 0) {
                                ForEach(Array(group.words.enumerated()), id: \.element.id) { index, word in
                                    SwipeToDeleteRow(onDelete: { dictionary.remove([word.id]) }, onOpen: {
                                        selectedRoute = DictionaryRoute(
                                            word: word.headword,
                                            ai: word.id.hasPrefix("ai:") ? .always : .never,
                                            context: word.sentence
                                        )
                                    }) { open in
                                        Button(action: open) {
                                            let parsed = HistoryFormatting.splitPartOfSpeech(from: word.meaning, maxSenses: 3)
                                            DictionarySplitRow(
                                                language: DictionaryStore.isJapaneseOrKanji(word.headword) ? .japanese : .english,
                                                headword: word.headword,
                                                reading: word.reading,
                                                partOfSpeech: parsed.pos,
                                                meaning: parsed.body,
                                                viaAI: word.id.hasPrefix("ai:"),
                                                isSaved: true,
                                                timeText: HistoryFormatting.relativeTime(word.added)
                                            )
                                        }
                                        .buttonStyle(LineListRowButtonStyle())
                                        .accessibilityIdentifier("favoriteWord-" + word.id)
                                    }

                                    if index < group.words.count - 1 {
                                        Rectangle().fill(theme.lowerSeparator).frame(height: 0.7)
                                    }
                                }
                            }
                            .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
            .dictionaryTextSize()
        }
        .navigationDestination(item: $selectedRoute) { route in
            DictionaryWordPage(word: route.word, context: route.context, ai: route.ai, store: store)
        }
        .sheet(item: $exportFile) { item in ExportSheet(file: item.url).imageHandoffPresentation() }
        .alert("未能导出收藏", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("好") { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    struct FavoriteDateGroup: Equatable {
        let day: Date
        let title: String
        let words: [WordbookEntry]
    }

    static func groupByDate(_ entries: [WordbookEntry], now: Date = Date(), calendar: Calendar = .current) -> [FavoriteDateGroup] {
        let nowYear = calendar.component(.year, from: now)
        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart)
        let buckets = Dictionary(grouping: entries) { entry in
            calendar.startOfDay(for: entry.added)
        }
        return buckets.keys.sorted(by: >).map { day in
            let title: String
            if day == todayStart {
                title = "今天"
            } else if let yesterdayStart, day == yesterdayStart {
                title = "昨天"
            } else {
                let comps = calendar.dateComponents([.year, .month, .day], from: day)
                let m = comps.month ?? 1
                let d = comps.day ?? 1
                if let y = comps.year, y != nowYear {
                    title = "\(y)年\(m)月\(d)日"
                } else {
                    title = "\(m)月\(d)日"
                }
            }
            let sortedWords = (buckets[day] ?? []).sorted { lhs, rhs in
                lhs.added > rhs.added
            }
            return FavoriteDateGroup(day: day, title: title, words: sortedWords)
        }
    }

    private var groupedFavorites: [FavoriteDateGroup] {
        Self.groupByDate(dictionary.wordbook)
    }

    private func shortMeaning(_ raw: String) -> String {
        var stripped = raw.replacingOccurrences(
            of: #"^(?:[a-z]{1,6}\.(?:\s*&\s*[a-z]{1,6}\.)?|\[[^\]]{1,6}\])\s*"#,
            with: "",
            options: .regularExpression
        )
        // Strip Japanese Chinese-language POS chains such as 「名词 · する动词 · 自动词 停业」
        stripped = stripped.replacingOccurrences(
            of: #"^(?:(?:名词|动词|形容词|副词|连词|助词|叹词|代词|数词|量词|接头词?|接尾词?|惯用语?|自动词|他动词|一段动词|五段动词|する动词|な形容词|い形容词|サ变动词|カ变动词|表达|短语|专有名词|代名词|接续词|感动词)(?:\s*·\s*)?)+\s+"#,
            with: "",
            options: .regularExpression
        )
        let first = stripped.components(separatedBy: CharacterSet(charactersIn: ";；,，、"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return first ?? raw
    }
}

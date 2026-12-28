import Foundation

/// Filter categories for 翻译记录 (3.3).
enum HistoryFilterKind: String, CaseIterable, Identifiable, Equatable, Sendable {
    case all
    case quick
    case ai
    case image

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .quick: return "快速"
        case .ai: return "AI"
        case .image: return "识图"
        }
    }
}

/// Shared formatting helpers for 3.3 History cards & Dictionary recent/favorite rows.
enum HistoryFormatting {
    /// Joins non-empty lines for multi-line history cards:
    /// - When a line already ends with sentence punctuation (`。！？.!?`), avoids inserting `" · "`:
    ///   adjacent CJK joins directly with no space, while Latin joins with a single space.
    /// - Otherwise joins with `" · "`.
    static func joinedMultiline(_ text: String) -> String {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard lines.count > 1 else { return lines[0] }

        func isCJKCharacter(_ ch: Character?) -> Bool {
            guard let scalar = ch?.unicodeScalars.first else { return false }
            return scalar.properties.isIdeographic
                || (0x3000...0x30FF).contains(scalar.value)
                || (0xFF00...0xFFEF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
        }

        var output = lines[0]
        for next in lines.dropFirst() {
            if let last = output.last, "。！？.!?".contains(last) {
                if "。！？".contains(last) || isCJKCharacter(output.dropLast().last) || isCJKCharacter(next.first) {
                    output += next
                } else {
                    output += " " + next
                }
            } else {
                output += " · " + next
            }
        }
        return output
    }

    /// Classifies a `TranslationResult` into 快速 / AI / 识图.
    static func category(for result: TranslationResult) -> HistoryFilterKind {
        if result.module == .image
            || result.imageMode == .visual
            || result.mode == .visual
            || (result.blocks?.contains(where: { $0.sourceBox != nil }) == true) {
            return .image
        }
        if result.module == .quick || (result.module == nil && result.engine == "系统翻译") {
            return .quick
        }
        return .ai
    }

    static func matches(_ result: TranslationResult, filter: HistoryFilterKind) -> Bool {
        filter == .all || category(for: result) == filter
    }

    /// Short single-character language label matching mockup #6 (日 / 英 / 中 / 繁 / 韩 / 法 / 德 / 西 / 俄).
    static func shortLanguageLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "文" }
        // If multiple languages like "英语、日语", take the primary one first.
        let primary = trimmed.split(whereSeparator: { $0 == "、" || $0 == "," || $0 == "/" }).first.map(String.init) ?? trimmed
        let lower = primary.lowercased()
        if lower.contains("日") || lower.contains("japan") { return "日" }
        if lower.contains("英") || lower.contains("english") { return "英" }
        if lower.contains("繁") || lower.contains("trad") { return "繁" }
        if lower.contains("中") || lower.contains("汉") || lower.contains("chinese") { return "中" }
        if lower.contains("韩") || lower.contains("朝") || lower.contains("korean") { return "韩" }
        if lower.contains("法") || lower.contains("french") { return "法" }
        if lower.contains("德") || lower.contains("german") { return "德" }
        if lower.contains("西") || lower.contains("spanish") { return "西" }
        if lower.contains("俄") || lower.contains("russian") { return "俄" }
        return String(primary.prefix(1))
    }

    /// Relative timestamp for history cards and dictionary rows:
    /// today -> "1:19", yesterday -> "昨天", same year -> "12/24", other year -> "2025/12/24".
    static func relativeTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            let h = calendar.component(.hour, from: date)
            let m = calendar.component(.minute, from: date)
            return String(format: "%d:%02d", h, m)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天"
        }
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let nowYear = calendar.component(.year, from: now)
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        if let y = comps.year, y != nowYear {
            return "\(y)/\(m)/\(d)"
        }
        return "\(m)/\(d)"
    }

    /// Footer metadata line for a history mini-card (mockup #6):
    /// e.g. `"日 → 中 · AI · 1:19"` or `"日 → 中 · 识图 · 15 段 · 昨天"`.
    static func metaLine(
        for result: TranslationResult,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let srcSource = result.sourceChoice?.targetLanguage?.title ?? result.sourceLanguages
        let src = shortLanguageLabel(srcSource)
        let tgt = shortLanguageLabel(result.targetChoice?.title ?? result.target)
        let cat = category(for: result)
        let time = relativeTime(result.date, now: now, calendar: calendar)
        var parts = ["\(src) → \(tgt)", cat.title]
        if cat == .image, let count = result.blocks?.count, count > 0 {
            parts.append("\(count) 段")
        }
        parts.append(time)
        return parts.joined(separator: " · ")
    }

    /// Splits an inline part-of-speech prefix (e.g. `"vt. 放弃；抛弃"` or `"名 营业时间"`)
    /// into `(partOfSpeech, meaning)` and limits senses to at most `maxSenses` (default 3).
    static func splitPartOfSpeech(from rawMeaning: String, explicitPOS: String? = nil, maxSenses: Int = 3) -> (pos: String?, body: String) {
        let trimmed = rawMeaning.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicitPOS = explicitPOS?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitPOS.isEmpty {
            let cleanedBody = limitSenses(stripLeadingPOS(explicitPOS, from: trimmed), maxSenses: maxSenses)
            return (explicitPOS, cleanedBody)
        }
        guard !trimmed.isEmpty else { return (nil, "") }

        // Pattern 1: ASCII POS like "n. ...", "vt. ...", "adj. ...", "vi. ...", "adv. ...", "prep. ..."
        if let spaceIdx = trimmed.firstIndex(of: " ") {
            let head = String(trimmed[..<spaceIdx])
            let rest = String(trimmed[trimmed.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespaces)
            let isEnglishPOS = head.hasSuffix(".") && head.count <= 6 && head.dropLast().allSatisfy(\.isASCII)
            let isChinesePOS = ["名", "动", "形", "副", "叹", "连", "代", "助", "名词", "动词", "形容词", "副词", "一段动词", "五段动词", "サ变动词", "自动词", "他动词", "惯用语"].contains(head)
            if !rest.isEmpty && (isEnglishPOS || isChinesePOS) {
                return (head, limitSenses(rest, maxSenses: maxSenses))
            }
        }
        return (nil, limitSenses(trimmed, maxSenses: maxSenses))
    }

    /// Formats a `DictionaryEntry`'s senses (up to 3) into `(pos, body)`.
    /// #7: When searching in Chinese or reverse-matching a meaning, promotes the matched
    /// sense (and matched semicolon sub-sense) to first place, capped at `maxSenses`.
    static func dictionaryRowMeaning(for entry: DictionaryEntry, query: String? = nil, maxSenses: Int = 3) -> (pos: String?, body: String) {
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lowerQuery = trimmedQuery.lowercased()
        let hasMeaningQuery = !trimmedQuery.isEmpty && (
            trimmedQuery.unicodeScalars.contains { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) }
            || !entry.headword.lowercased().contains(lowerQuery)
        )

        let orderedSenses: [DictionarySense]
        if hasMeaningQuery {
            let matchingIndices = Set(entry.senses.indices.filter { idx in
                let sense = entry.senses[idx]
                return sense.text.localizedCaseInsensitiveContains(trimmedQuery)
                    || sense.english.contains { $0.localizedCaseInsensitiveContains(trimmedQuery) }
            })
            if !matchingIndices.isEmpty {
                let matching = entry.senses.indices.filter { matchingIndices.contains($0) }.map { entry.senses[$0] }
                let rest = entry.senses.indices.filter { !matchingIndices.contains($0) }.map { entry.senses[$0] }
                orderedSenses = matching + rest
            } else {
                orderedSenses = entry.senses
            }
        } else {
            orderedSenses = entry.senses
        }

        let firstPOS = orderedSenses.first?.pos.trimmingCharacters(in: .whitespacesAndNewlines)
        let pos = (firstPOS?.isEmpty == false) ? firstPOS : nil

        var allSubSenses: [String] = []
        for sense in orderedSenses {
            let raw = sense.text.isEmpty ? sense.english.prefix(2).joined(separator: "; ") : sense.text
            let pieces = raw
                .replacingOccurrences(of: ";", with: "；")
                .split(separator: "；")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            allSubSenses.append(contentsOf: pieces)
        }

        var deduplicated: [String] = []
        for item in allSubSenses where !deduplicated.contains(item) {
            deduplicated.append(item)
        }

        if hasMeaningQuery {
            let matchedSub = deduplicated.filter { $0.localizedCaseInsensitiveContains(trimmedQuery) }
            if !matchedSub.isEmpty {
                let otherSub = deduplicated.filter { !$0.localizedCaseInsensitiveContains(trimmedQuery) }
                deduplicated = matchedSub + otherSub
            }
        }

        let body = deduplicated.isEmpty ? entry.summary(matching: query) : deduplicated.prefix(maxSenses).joined(separator: "；")
        return (pos, limitSenses(body, maxSenses: maxSenses))
    }

    private static func stripLeadingPOS(_ pos: String, from text: String) -> String {
        if text.hasPrefix(pos + " ") {
            return String(text.dropFirst(pos.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    private static func limitSenses(_ text: String, maxSenses: Int) -> String {
        let pieces = text
            .components(separatedBy: "；")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if pieces.count <= maxSenses {
            return pieces.joined(separator: "；")
        }
        return pieces.prefix(maxSenses).joined(separator: "；")
    }
}

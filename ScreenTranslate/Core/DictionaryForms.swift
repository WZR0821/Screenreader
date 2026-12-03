import Foundation

/// 变形 without asking an AI model (2.2). English forms come from the forms
/// ECDICT records for the word; Japanese verbs and adjectives are conjugated
/// by rule from JMdict's part of speech. Both are instant and exact, which the
/// model's lists were not (it once listed "they" and "them" as forms of "the").
/// A word neither covers (an AI 查词 entry, a word without recorded forms, a
/// part of speech with no rule here) still goes to the model.
struct DictionaryFormRow: Equatable, Sendable, Identifiable {
    /// ます形, 过去式…
    var name: String
    var form: String
    /// The reading in hiragana when the form has kanji.
    var reading: String? = nil
    var irregular = false
    var id: String { name + "|" + form }
}

enum DictionaryForms {
    /// What the 变形 button shows for an entry, or nil when the model has to answer.
    /// - Parameter englishForms: the (form, kind) rows ECDICT has for an English entry.
    static func rows(for entry: DictionaryEntry, englishForms: [(form: String, kind: String)] = []) -> [DictionaryFormRow]? {
        guard !entry.isAIEntry else { return nil }
        switch entry.language {
        case .english: return english(entry.headword, forms: englishForms)
        case .japanese: return JapaneseConjugation.rows(headword: entry.headword, reading: entry.reading, codes: entry.posCodes ?? [])
        case .chinese: return nil
        }
    }

    /// The caption under the list.
    static func source(for entry: DictionaryEntry) -> String {
        entry.language == .english ? "变形取自 ECDICT 词库，在本机生成" : "按词性规则在本机生成"
    }

    // MARK: English

    private static let englishOrder = ["third", "past", "participle", "ing", "plural", "comparative", "superlative"]
    private static let englishNames = ["third": "第三人称单数", "past": "过去式", "participle": "过去分词", "ing": "现在分词",
                                       "plural": "复数", "comparative": "比较级", "superlative": "最高级"]

    static func english(_ headword: String, forms: [(form: String, kind: String)]) -> [DictionaryFormRow]? {
        var rows: [DictionaryFormRow] = []
        for kind in englishOrder {
            for item in forms where item.kind == kind {
                guard let name = englishNames[kind], !rows.contains(where: { $0.name == name && $0.form == item.form }) else { continue }
                rows.append(DictionaryFormRow(name: name, form: item.form,
                                              irregular: !regularEnglish(headword.lowercased(), kind: kind).contains(item.form.lowercased())))
            }
        }
        return rows.isEmpty ? nil : rows
    }

    /// The spellings the usual rules give, to tell an irregular form (went) from a regular one (walked, stopped).
    static func regularEnglish(_ word: String, kind: String) -> [String] {
        guard let last = word.last else { return [] }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        let beforeLast = word.dropLast().last
        let consonantY = last == "y" && beforeLast.map { !vowels.contains($0) } == true
        let doubled = word + String(last)
        switch kind {
        case "third", "plural":
            var list = [word + "s"]
            if ["s", "x", "z", "o"].contains(last) || word.hasSuffix("ch") || word.hasSuffix("sh") { list.append(word + "es") }
            if consonantY { list.append(String(word.dropLast()) + "ies") }
            if kind == "plural" {
                if word.hasSuffix("fe") { list.append(String(word.dropLast(2)) + "ves") }
                if last == "f" { list.append(String(word.dropLast()) + "ves") }
                list.append(doubled + "es")
            }
            return list
        case "past", "participle":
            if last == "e" { return [word + "d"] }
            if consonantY { return [String(word.dropLast()) + "ied", word + "ed"] }
            return [word + "ed", doubled + "ed"] + (last == "c" ? [word + "ked"] : [])
        case "ing":
            if word.hasSuffix("ie") { return [String(word.dropLast(2)) + "ying"] }
            if last == "e", !word.hasSuffix("ee"), !word.hasSuffix("ye"), !word.hasSuffix("oe") {
                return [String(word.dropLast()) + "ing", word + "ing"]
            }
            return [word + "ing", doubled + "ing"] + (last == "c" ? [word + "king"] : [])
        case "comparative", "superlative":
            let ending = kind == "comparative" ? "er" : "est"
            if last == "e" { return [word + String(ending.dropFirst()), "more " + word, "most " + word] }
            var list = [word + ending, doubled + ending, "more " + word, "most " + word]
            if consonantY { list.append(String(word.dropLast()) + "i" + ending) }
            return list
        default: return []
        }
    }
}

/// Japanese verbs and adjectives conjugated by rule, the kanji form and its
/// reading side by side.
enum JapaneseConjugation {
    /// The godan row of each dictionary-form ending: i, a, e and o sounds,
    /// then the て and た endings.
    private static let godan: [Character: (i: String, a: String, e: String, o: String, te: String, ta: String)] = [
        "う": ("い", "わ", "え", "お", "って", "った"), "く": ("き", "か", "け", "こ", "いて", "いた"),
        "ぐ": ("ぎ", "が", "げ", "ご", "いで", "いだ"), "す": ("し", "さ", "せ", "そ", "して", "した"),
        "つ": ("ち", "た", "て", "と", "って", "った"), "ぬ": ("に", "な", "ね", "の", "んで", "んだ"),
        "ぶ": ("び", "ば", "べ", "ぼ", "んで", "んだ"), "む": ("み", "ま", "め", "も", "んで", "んだ"),
        "る": ("り", "ら", "れ", "ろ", "って", "った")
    ]

    /// Rows for the first part of speech that conjugates; nil for a word that does not.
    static func rows(headword: String, reading: String?, codes: [String]) -> [DictionaryFormRow]? {
        let kana = reading ?? headword
        for code in codes {
            if let rows = rows(headword: headword, kana: kana, code: code) { return rows }
        }
        return nil
    }

    private static func rows(headword: String, kana: String, code: String) -> [DictionaryFormRow]? {
        switch code {
        case "v1", "v1-s": return ichidan(headword, kana, kureru: code == "v1-s")
        case "vk": return kuru(headword, kana)
        case "vs":
            // A noun that takes する: 勉強 → 勉強する.
            guard !headword.hasSuffix("する") else { return suru(String(headword.dropLast(2)), String(kana.dropLast(2))) }
            return suru(headword, kana)
        case "vs-i":
            guard headword.hasSuffix("する") || headword.hasSuffix("為る"), kana.hasSuffix("する") else { return nil }
            return suru(String(headword.dropLast(2)), String(kana.dropLast(2)))
        case "vs-s": return suruS(headword, kana)
        case "adj-i": return adjectiveI(headword, kana)
        case "adj-ix":
            // いい conjugates from よい: よくない. 良い keeps its kanji: 良くない.
            func yoi(_ value: String) -> String { value.hasSuffix("いい") ? String(value.dropLast(2)) + "よい" : value }
            return adjectiveI(yoi(headword), yoi(kana))
        case "adj-na": return adjectiveNa(headword, kana)
        default:
            guard code.hasPrefix("v5") else { return nil }
            return godanVerb(headword, kana, code: code)
        }
    }

    private struct Builder {
        let headword: String, kana: String
        var rows: [DictionaryFormRow] = []
        /// `cut` characters come off the end of both forms before `ending` is added.
        mutating func add(_ name: String, cut: Int, _ ending: String, irregular: Bool = false) {
            add(name, String(headword.dropLast(cut)) + ending, String(kana.dropLast(cut)) + ending, irregular: irregular)
        }
        mutating func add(_ name: String, _ form: String, _ reading: String, irregular: Bool = false) {
            rows.append(DictionaryFormRow(name: name, form: form, reading: form == reading ? nil : reading, irregular: irregular))
        }
    }

    static let verbNames = ["ます形", "て形", "た形", "ない形", "可能形", "受身形", "使役形", "意向形", "命令形", "ば形"]

    private static func godanVerb(_ headword: String, _ kana: String, code: String) -> [DictionaryFormRow]? {
        guard let last = headword.last, kana.last == last, let row = godan[last] else { return nil }
        var b = Builder(headword: headword, kana: kana)
        let aru = code == "v5aru"                  // くださる → ください, くださいます
        let iku = code == "v5k-s"                  // 行く → 行って
        let tou = code == "v5u-s"                  // 問う → 問うて
        let ari = code == "v5r-i"                  // ある → ない
        b.add("ます形", cut: 1, (aru ? "い" : row.i) + "ます", irregular: aru)
        b.add("て形", cut: iku ? 1 : (tou ? 0 : 1), iku ? "って" : (tou ? "て" : row.te), irregular: iku || tou)
        b.add("た形", cut: iku ? 1 : (tou ? 0 : 1), iku ? "った" : (tou ? "た" : row.ta), irregular: iku || tou)
        if ari { b.add("ない形", "ない", "ない", irregular: true) } else { b.add("ない形", cut: 1, row.a + "ない") }
        // ある has no potential (あれる) and no passive in use.
        if !ari {
            b.add("可能形", cut: 1, row.e + "る")
            b.add("受身形", cut: 1, row.a + "れる")
        }
        b.add("使役形", cut: 1, row.a + "せる")
        b.add("意向形", cut: 1, row.o + "う")
        b.add("命令形", cut: 1, aru ? "い" : row.e, irregular: aru)
        b.add("ば形", cut: 1, row.e + "ば")
        return b.rows
    }

    private static func ichidan(_ headword: String, _ kana: String, kureru: Bool) -> [DictionaryFormRow]? {
        guard headword.hasSuffix("る"), kana.hasSuffix("る") else { return nil }
        var b = Builder(headword: headword, kana: kana)
        b.add("ます形", cut: 1, "ます"); b.add("て形", cut: 1, "て"); b.add("た形", cut: 1, "た"); b.add("ない形", cut: 1, "ない")
        b.add("可能形", cut: 1, "られる"); b.add("受身形", cut: 1, "られる"); b.add("使役形", cut: 1, "させる")
        b.add("意向形", cut: 1, "よう")
        if kureru { b.add("命令形", cut: 1, "", irregular: true) } else { b.add("命令形", cut: 1, "ろ") }
        b.add("ば形", cut: 1, "れば")
        return b.rows
    }

    /// 来る: the kanji stays, its reading changes (き, こ, く).
    private static func kuru(_ headword: String, _ kana: String) -> [DictionaryFormRow]? {
        guard kana.hasSuffix("くる"), headword.hasSuffix("る") else { return nil }
        let stem = String(headword.dropLast(headword.hasSuffix("くる") ? 2 : 1)), kanaStem = String(kana.dropLast(2))
        let written = !headword.hasSuffix("くる")   // 来る, not くる
        var b = Builder(headword: headword, kana: kana)
        func add(_ name: String, _ sound: String, _ ending: String) {
            b.add(name, stem + (written ? "" : sound) + ending, kanaStem + sound + ending, irregular: true)
        }
        add("ます形", "き", "ます"); add("て形", "き", "て"); add("た形", "き", "た"); add("ない形", "こ", "ない")
        add("可能形", "こ", "られる"); add("受身形", "こ", "られる"); add("使役形", "こ", "させる"); add("意向形", "こ", "よう")
        add("命令形", "こ", "い"); add("ば形", "く", "れば")
        return b.rows
    }

    /// する after a noun (勉強), or する itself.
    private static func suru(_ stem: String, _ kanaStem: String) -> [DictionaryFormRow] {
        var b = Builder(headword: stem, kana: kanaStem)
        let forms = [("ます形", "します"), ("て形", "して"), ("た形", "した"), ("ない形", "しない"), ("可能形", "できる"),
                     ("受身形", "される"), ("使役形", "させる"), ("意向形", "しよう"), ("命令形", "しろ"), ("ば形", "すれば")]
        for (name, ending) in forms { b.add(name, stem + ending, kanaStem + ending, irregular: true) }
        return b.rows
    }

    /// 愛する, 訳する: する that also conjugates like a す verb.
    private static func suruS(_ headword: String, _ kana: String) -> [DictionaryFormRow]? {
        guard headword.hasSuffix("する"), kana.hasSuffix("する") else { return nil }
        var b = Builder(headword: headword, kana: kana)
        let forms = [("ます形", "します"), ("て形", "して"), ("た形", "した"), ("ない形", "さない"), ("可能形", "せる"),
                     ("受身形", "される"), ("使役形", "させる"), ("意向形", "そう"), ("命令形", "せよ"), ("ば形", "すれば")]
        for (name, ending) in forms { b.add(name, cut: 2, ending, irregular: true) }
        return b.rows
    }

    static let adjectiveNames = ["否定", "过去", "过去否定", "て形", "副词形", "ば形"]

    private static func adjectiveI(_ headword: String, _ kana: String) -> [DictionaryFormRow]? {
        guard headword.hasSuffix("い"), kana.hasSuffix("い") else { return nil }
        var b = Builder(headword: headword, kana: kana)
        b.add("否定", cut: 1, "くない"); b.add("过去", cut: 1, "かった"); b.add("过去否定", cut: 1, "くなかった")
        b.add("て形", cut: 1, "くて"); b.add("副词形", cut: 1, "く"); b.add("ば形", cut: 1, "ければ")
        return b.rows
    }

    private static func adjectiveNa(_ headword: String, _ kana: String) -> [DictionaryFormRow] {
        var b = Builder(headword: headword, kana: kana)
        b.add("否定", cut: 0, "ではない"); b.add("过去", cut: 0, "だった"); b.add("过去否定", cut: 0, "ではなかった")
        b.add("て形", cut: 0, "で"); b.add("副词形", cut: 0, "に"); b.add("修饰名词", cut: 0, "な")
        return b.rows
    }
}

/// What can go wrong with a dictionary answer besides the request itself.
enum DictionaryAIError: Error, Equatable {
    /// Too short to be an answer: a lone "•" or "." from a cut-off stream.
    case incomplete
}

/// Checks on what the model writes for the dictionary.
enum DictionaryReplyCheck {
    /// A failure a second try can fix: a slow or dropped connection, a busy
    /// or failing server, a reply cut short. A wrong key or model is not.
    static func isRetryable(_ error: Error) -> Bool {
        if error is DictionaryAIError { return true }
        if let error = error as? URLError { return error.code != .cancelled }
        guard let error = error as? TranslationError else { return false }
        switch error {
        case .timeout, .network, .emptyResponse, .incompleteTranslation, .streamFailure: return true
        case .http(let status), .httpDetail(let status, _): return status == 408 || status == 429 || (500...599).contains(status)
        default: return false
        }
    }

    /// What the 词典 says when the model could not answer, in its own words
    /// rather than the translation page's.
    static func message(_ error: Error) -> String {
        if error is DictionaryAIError || error as? TranslationError == .emptyResponse || error as? TranslationError == .incompleteTranslation {
            return "AI 这次的回答不完整，没有保存。可以再试一次。"
        }
        if error is URLError { return "连不上 AI 服务，请检查网络后再试。" }
        guard let error = error as? TranslationError else { return error.localizedDescription }
        switch error {
        case .timeout: return "AI 回得太慢，没等到结果。可以再试一次，或在“设置 › 词典”换个更快的模型。"
        case .network: return "连不上 AI 服务，请检查网络后再试。"
        case .streamFailure: return "AI 服务写到一半出错了，没有保存。可以再试一次。"
        case .missingKey, .missingModel, .credentialUnavailable:
            return "需要先在“设置 › AI 大模型”填好模型和密钥。词库里的读音和释义不受影响。"
        case .http(let status), .httpDetail(let status, _):
            switch status {
            case 401, 403: return "AI 大模型的密钥不对或没有权限，请到“设置 › AI 大模型”检查。"
            case 402: return "AI 服务的余额不足，请到服务商那里充值。"
            case 404: return "找不到这个模型，请到“设置 › 词典”或“设置 › AI 大模型”换一个。"
            case 408, 429: return "AI 服务这会儿太忙，稍等一会儿再试。"
            case 500...599: return "AI 服务暂时出了问题，稍后再试。"
            default: return error.localizedDescription
            }
        default: return error.localizedDescription
        }
    }

    /// A reply worth showing and keeping: some words, not a lone "•" or "."
    /// (what the first piece of a cut-off stream looks like).
    static func isUsable(_ reply: String) -> Bool {
        reply.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count >= 4
    }

    /// 例句: drops a pair whose sentence does not use the word at all, as
    /// long as at least two pairs remain. Pairs are separated by blank lines;
    /// the first line of each is the sentence.
    static func examples(_ reply: String, entry: DictionaryEntry, forms: [String] = []) -> String {
        let pairs = reply.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard pairs.count >= 3 else { return reply }
        let keys = keys(for: entry, forms: forms)
        guard !keys.isEmpty else { return reply }
        let kept = pairs.filter { pair in
            let sentence = (pair.components(separatedBy: "\n").first ?? pair).lowercased()
            return keys.contains { sentence.contains($0) }
        }
        return kept.count >= 2 && kept.count < pairs.count ? kept.joined(separator: "\n\n") : reply
    }

    /// Pieces of the word that any of its forms contains: the headword, its
    /// reading, and for a word that conjugates the part before the ending.
    static func keys(for entry: DictionaryEntry, forms: [String]) -> [String] {
        var keys: [String] = []
        func add(_ value: String?) {
            guard let value = value?.lowercased().trimmingCharacters(in: .whitespaces), !value.isEmpty, !keys.contains(value) else { return }
            keys.append(value)
        }
        let word = entry.headword
        add(word)
        for form in forms { add(form) }
        if entry.language == .english {
            // run → running, ran is in the forms; walk → walked.
            if word.count >= 4 { add(String(word.dropLast())) }
            // A phrase (touch grass → touched grass): any of its longer words.
            let parts = word.split(separator: " ").map(String.init)
            if parts.count > 1 {
                for part in parts where part.count >= 3 { add(part.count >= 5 ? String(part.dropLast()) : part) }
            }
        } else if entry.language == .japanese {
            let conjugates = (entry.posCodes ?? []).contains { $0.hasPrefix("v") || $0 == "adj-i" || $0 == "adj-ix" }
            if conjugates {
                if word.count >= 2 { add(String(word.dropLast())) }
                if let reading = entry.reading, reading.count >= 3 { add(String(reading.dropLast())) }
            } else { add(entry.reading) }
            for form in entry.otherForms { add(form) }
        }
        return keys
    }
}

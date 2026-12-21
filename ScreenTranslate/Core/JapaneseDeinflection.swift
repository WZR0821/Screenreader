import Foundation

/// Takes a conjugated Japanese word back to the forms a dictionary lists:
/// 食べられなかった → 食べる, 書きたい → 書く, 高すぎる → 高い, 勉強しました → 勉強.
///
/// The rules only propose candidates. Each one is kept only when the
/// dictionary has it with a fitting part of speech, so a rule that also
/// matches some other word does no harm.
enum JapaneseDeinflection {
    enum Kind: Equatable, Sendable {
        /// The word as written, or after removing a copula.
        case any
        /// A verb in its dictionary form.
        case verb
        /// An い adjective.
        case adjective
        /// A noun that takes する.
        case suru

        func accepts(_ codes: [String]) -> Bool {
            switch self {
            case .any: return true
            case .verb: return codes.contains { $0.hasPrefix("v") && $0 != "vs" }
                || codes.contains("vs-i") || codes.contains("vs-s")
            case .adjective: return codes.contains { $0.hasPrefix("adj-i") }
            case .suru: return codes.contains { $0.hasPrefix("vs") }
            }
        }
    }

    struct Candidate: Equatable, Sendable {
        var term: String
        var kind: Kind
        /// What was undone, in order: 过去式, 否定形….
        var reasons: [String]
    }

    private struct Rule {
        var from: String, to: String, kind: Kind, reason: String
    }

    private static let godan: [(stem: String, base: String)] = [("い", "う"), ("き", "く"), ("ぎ", "ぐ"), ("し", "す"), ("ち", "つ"),
                                                                ("に", "ぬ"), ("び", "ぶ"), ("み", "む"), ("り", "る")]
    private static let godanA: [(String, String)] = [("わ", "う"), ("か", "く"), ("が", "ぐ"), ("さ", "す"), ("た", "つ"),
                                                     ("な", "ぬ"), ("ば", "ぶ"), ("ま", "む"), ("ら", "る")]
    private static let godanE: [(String, String)] = [("え", "う"), ("け", "く"), ("げ", "ぐ"), ("せ", "す"), ("て", "つ"),
                                                     ("ね", "ぬ"), ("べ", "ぶ"), ("め", "む"), ("れ", "る")]
    private static let godanO: [(String, String)] = [("お", "う"), ("こ", "く"), ("ご", "ぐ"), ("そ", "す"), ("と", "つ"),
                                                     ("の", "ぬ"), ("ぼ", "ぶ"), ("も", "む"), ("ろ", "る")]

    private static let rules: [Rule] = {
        var list: [Rule] = []
        func add(_ from: String, _ to: String, _ kind: Kind, _ reason: String) { list.append(Rule(from: from, to: to, kind: kind, reason: reason)) }
        // Polite forms reduce to ます, which reduces to the dictionary form.
        for (from, reason) in [("ました", "过去式"), ("ません", "否定形"), ("ませんでした", "过去否定形"), ("ましょう", "意志形"), ("まして", "て形")] {
            add(from, "ます", .verb, reason)
        }
        add("ます", "る", .verb, "敬体")
        for (stem, base) in godan { add(stem + "ます", base, .verb, "敬体") }
        // Negative.
        add("ない", "る", .verb, "否定形")
        for (stem, base) in godanA { add(stem + "ない", base, .verb, "否定形") }
        add("こない", "くる", .verb, "否定形"); add("しない", "する", .verb, "否定形")
        for (from, reason) in [("なかった", "过去否定形"), ("なくて", "否定て形"), ("なければ", "否定假定形"), ("なきゃ", "否定假定形"),
                               ("なくちゃ", "否定假定形"), ("ないで", "否定て形"), ("ず", "否定形")] {
            add(from, "ない", .verb, reason)
        }
        // Past and て form.
        for (ending, reason) in [("た", "过去式"), ("て", "て形")] {
            let voiced = ending == "た" ? "だ" : "で"
            add(ending, "る", .verb, reason)
            add("い" + ending, "く", .verb, reason); add("い" + voiced, "ぐ", .verb, reason)
            add("し" + ending, "す", .verb, reason)
            for base in ["う", "つ", "る"] { add("っ" + ending, base, .verb, reason) }
            for base in ["ぬ", "ぶ", "む"] { add("ん" + voiced, base, .verb, reason) }
            add("き" + ending, "くる", .verb, reason); add("来" + ending, "来る", .verb, reason)
            add("行っ" + ending, "行く", .verb, reason); add("いっ" + ending, "いく", .verb, reason)
        }
        // Continuing and finished actions go back to the て form.
        for (from, reason) in [("ている", "进行体"), ("てる", "进行体"), ("ていた", "进行体"), ("てた", "进行体"), ("ています", "进行体"),
                               ("ていない", "进行体"), ("てしまう", "完成体"), ("てしまった", "完成体"), ("ちゃう", "完成体"),
                               ("ちゃった", "完成体"), ("てください", "请求"), ("てくれる", "授受"), ("てもらう", "授受"),
                               ("てある", "存续体"), ("ておく", "准备体")] {
            add(from, "て", .verb, reason)
        }
        for (from, reason) in [("でいる", "进行体"), ("でる", "进行体"), ("でいた", "进行体"), ("でいます", "进行体"),
                               ("じゃう", "完成体"), ("じゃった", "完成体"), ("でください", "请求")] {
            add(from, "で", .verb, reason)
        }
        // Wishes go through the ます stem.
        add("たい", "ます", .verb, "愿望形")
        for (from, reason) in [("たかった", "愿望形"), ("たくない", "愿望形"), ("たくて", "愿望形")] { add(from, "たい", .verb, reason) }
        // Passive, potential, causative.
        add("られる", "る", .verb, "被动/可能形")
        for (stem, base) in godanA { add(stem + "れる", base, .verb, "被动形") }
        for (stem, base) in godanE { add(stem + "る", base, .verb, "可能形") }
        add("させる", "る", .verb, "使役形")
        for (stem, base) in godanA { add(stem + "せる", base, .verb, "使役形") }
        add("られた", "られる", .verb, "过去式"); add("られない", "られる", .verb, "否定形")
        // Conditional, volitional, imperative.
        for (stem, base) in godanE { add(stem + "ば", base, .verb, "假定形") }
        add("たら", "た", .verb, "假定形"); add("だら", "だ", .verb, "假定形")
        add("よう", "る", .verb, "意志形")
        for (stem, base) in godanO { add(stem + "う", base, .verb, "意志形") }
        add("ろ", "る", .verb, "命令形")
        // い adjectives.
        for (from, reason) in [("かった", "过去式"), ("くない", "否定形"), ("くなかった", "过去否定形"), ("くて", "て形"), ("ければ", "假定形"),
                               ("く", "连用形"), ("さ", "名词化"), ("そう", "样态"), ("すぎる", "过度"), ("かったら", "假定形")] {
            add(from, "い", .adjective, reason)
        }
        // Nouns and な adjectives with a copula.
        for (from, reason) in [("です", "敬体"), ("でした", "过去式"), ("だ", ""), ("だった", "过去式"), ("じゃない", "否定形"),
                               ("ではない", "否定形"), ("な", "连体形"), ("に", "副词用法")] {
            add(from, "", .any, reason)
        }
        // Nouns that take する.
        for (from, reason) in [("する", ""), ("します", "敬体"), ("しました", "过去式"), ("した", "过去式"), ("して", "て形"),
                               ("しない", "否定形"), ("される", "被动形"), ("させる", "使役形"), ("できる", "可能形"),
                               ("しています", "进行体"), ("している", "进行体")] {
            add(from, "", .suru, reason)
        }
        return list
    }()

    /// The word itself first, then shallower guesses before deeper ones.
    static func candidates(_ word: String, depth: Int = 4) -> [Candidate] {
        var result = [Candidate(term: word, kind: .any, reasons: [])]
        if depth > 0, let base = ["した":"する", "して":"する", "します":"する", "きます":"くる"][word] {
            result.append(Candidate(term: base, kind: .verb, reasons: [word == "した" ? "过去式" : word == "して" ? "て形" : "敬体"]))
        }
        var frontier = result
        var seen: Set<String> = [word]
        for _ in 0..<depth {
            var next: [Candidate] = []
            for candidate in frontier {
                for rule in rules where candidate.term.hasSuffix(rule.from) && candidate.term.count > rule.from.count - (rule.to.isEmpty ? 0 : 1) {
                    let stem = String(candidate.term.dropLast(rule.from.count))
                    let term = stem + rule.to
                    guard !term.isEmpty, term != candidate.term else { continue }
                    // A rule that ends in the ます or て form keeps going; the
                    // kind it reaches is the one that must match.
                    let reasons = rule.reason.isEmpty ? candidate.reasons : [rule.reason] + candidate.reasons
                    let found = Candidate(term: term, kind: rule.kind, reasons: reasons)
                    let key = term + "|" + "\(rule.kind)"
                    guard seen.insert(key).inserted else { continue }
                    next.append(found)
                }
            }
            result += next
            frontier = next
            if frontier.isEmpty { break }
        }
        return result
    }
}

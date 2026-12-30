import Foundation
import NaturalLanguage

enum LocalRecovery: String, Codable { case changeLanguage, pack, retry }

enum LocalIssue: LocalizedError {
    case same, ambiguous, pack(TargetLanguage, TargetLanguage)
    var errorDescription: String? {
        switch self {
        case .same: return "两种语言相同，已保留原文。请改选语言。"
        case .ambiguous: return "未能确定原文语言，已保留原文。请选择原文语言。"
        case .pack(let from, let to): return "\(from.title)→\(to.title) 尚未下载语言包。请在「查看详情」中准备语言包并续译。"
        }
    }
}

enum LocalLanguage {
    static func resolve(_ text: String, settings: AppSettings, origin: LanguageGuess.Origin) throws -> TargetLanguage {
        let enabled = settings.enabledLanguages
        guard enabled.contains(settings.target) else { throw TranslationError.languageNotEnabled(settings.target) }
        if let plan = ChineseScreen.plan(text, settings: settings) {
            if let primary = plan.languages.first(where: enabled.contains) { return primary }
            if let first = plan.languages.first { throw TranslationError.languageNotEnabled(first) }
            throw LocalIssue.same
        }
        if settings.source == .automatic { try LanguageIdentification.check(text, origin: origin, enabled: enabled) }
        guard let source = settings.source.targetLanguage ??
            LanguageIdentification.quickSource(text, enabled: enabled, origin: origin) else { throw LocalIssue.ambiguous }
        guard settings.source == .automatic ? LanguageIdentification.covers(source, enabled: enabled) : enabled.contains(source)
        else { throw TranslationError.languageNotEnabled(source) }
        guard source != settings.target else { throw LocalIssue.same }
        return source
    }
}

/// IDs belong to the original request, including when only the missing cells are resubmitted.
struct LocalWork {
    typealias Request = LocalTranslationPlan.Request
    static let missingWarning = "标有〔未译〕的内容保留了原文，可只重试未译部分。"
    static let partialWarningPrefix = "〔未译〕保留了原文。"
    struct Result {
        var output: TranslationOutput
        var successes: Int
        var retries: Int
        var failures: Int
        var error: Error?

        var recovery: LocalRecovery? {
            guard failures > 0, let error else { return nil }
            if case TranslationError.systemLanguageUnsupported = error { return .changeLanguage }
            if case TranslationError.languageNotEnabled = error { return .changeLanguage }
            if case LocalIssue.pack = error { return .pack }
            return nil
        }

        var warning: String? {
            guard recovery != nil, let error else { return output.warning }
            return LanguageIdentification.joined(LocalWork.partialWarningPrefix + error.localizedDescription,
                ProfessionalLayout.numberMismatchWarning(for: output.blocks ?? []))
        }
    }
    let text: LocalTranslationPlan
    let image: LocalImageTranslationPlan?
    var requests: [Request] { image?.requests ?? text.requests }
    var total: Int { image?.cellIDs.reduce(0) { $0 + $1.count } ?? text.parts.count }
    var passthrough: Int { total - slots.count }
    private var slots: [Int] { image?.cellIDs.flatMap { $0.compactMap { $0 } } ?? Array(text.sourceIndices.values) }

    init(_ input: String, blocks: [ReadingBlock]?) {
        text = LocalTranslationPlan(input)
        image = blocks.flatMap { $0.isEmpty ? nil : LocalImageTranslationPlan($0) }
    }

    private struct Retained {
        var replies: [Int: String] = [:]
        // A repeated source cell shares a request ID, but its previous
        // translation can differ by position (e.g. an AI-translated table).
        var cells: [Int: [Int: String]] = [:]
    }

    private func retained(_ previous: [ReadingBlock]?) -> Retained {
        var saved = Retained()
        guard let previous else { return saved }
        if let image {
            guard previous.count == image.blocks.count else { return saved }
            var pending = Set<Int>()
            for (i, block) in previous.enumerated() {
                guard block.id == image.blocks[i].id, block.original == image.blocks[i].text else { return Retained() }
                let values = LocalImageTranslationPlan.cells(block.text)
                let ids = image.cellIDs[i]
                let missing = Set(block.untranslatedCells ?? [])
                // AI validation marks a whole block. Only a nonempty, valid
                // list of cell positions can narrow that request.
                let whole = values.count != ids.count || (block.untranslated == true &&
                    (missing.isEmpty || !missing.allSatisfy { ids.indices.contains($0) && ids[$0] != nil }))
                for (j, key) in ids.enumerated() {
                    guard let key else { continue }
                    guard !whole, !missing.contains(j), !values[j].allSatisfy(\.isWhitespace) else {
                        pending.insert(key)
                        continue
                    }
                    saved.cells[i, default: [:]][j] = values[j]
                    saved.replies[key] = values[j]
                }
            }
            for key in pending { saved.replies[key] = nil }
        } else {
            for block in previous where block.untranslated != true {
                guard let key = text.sourceIndices[block.id], block.original == text.parts[block.id].text else { continue }
                saved.replies[key] = block.text
            }
        }
        return saved
    }

    func pending(_ previous: [ReadingBlock]?) -> [Request] {
        let saved = retained(previous)
        return (image?.translationRequests ?? requests).filter { saved.replies[$0.index] == nil }
    }

    func retainedFragments(_ previous: [ReadingBlock]?) -> [String: String] {
        guard let previous else { return [:] }
        var words: [String: String] = [:]
        for (index, block) in previous.enumerated() where block.untranslated == true {
            if let image {
                guard image.blocks.indices.contains(index), image.blocks[index].id == block.id,
                      image.blocks[index].text == block.original else { continue }
            } else {
                guard text.parts.indices.contains(block.id), text.parts[block.id].text == block.original else { continue }
            }
            if let kept = block.translatedFragments { words.merge(kept) { first, _ in first } }
        }
        return words
    }

    @MainActor
    func run(previous: [ReadingBlock]? = nil, retryMissing: Bool = true, retryLimit: Int = .max,
             checkChinese: Bool = false, partial: [Int: ChineseScreen.Partial] = [:],
             progress: @escaping @MainActor (Int, [Int: String]) -> Void = { _, _ in },
             batch: @MainActor ([Request], @MainActor (Int, String) -> Void) async throws -> Void,
             single: @MainActor (Request) async throws -> String) async throws -> Result {
        try Task.checkCancellation()
        let saved = retained(previous)
        var replies = saved.replies, retries = 0, failure: Error?
        let rows = (image?.translationRequests ?? requests).filter { replies[$0.index] == nil }
        let sources = Dictionary(uniqueKeysWithValues: rows.map { ($0.index, $0.text) })
        func accept(_ id: Int, _ value: String) {
            guard let original = sources[id], replies[id] == nil,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !checkChinese || !ChineseScreen.untranslated(original, value) else { return }
            if let image {
                guard let restored = image.filenames.restored(value, id: id) else { return }
                replies[id] = restored
            } else {
                replies[id] = value
            }
            progress(replies.count, replies)
        }
        func handle(_ error: Error) throws -> Bool {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            failure = error
            if case TranslationError.systemLanguageUnsupported = error { return false }
            if case LocalIssue.pack = error { return false }
            return true
        }
        var retry = true
        if !rows.isEmpty {
            do { try await batch(rows, accept) }
            catch { retry = try handle(error) }
        }
        if retry && retryMissing {
            for row in rows where replies[row.index] == nil {
                guard retries < retryLimit else { break }
                try Task.checkCancellation()
                retries += 1
                do { accept(row.index, try await single(row)) }
                catch { if try !handle(error) { retry = false; break } }
            }
        }
        try Task.checkCancellation()
        if !retry, replies.isEmpty, partial.isEmpty, let failure { throw failure }
        let missing = Set(requests.lazy.map(\.index)).subtracting(replies.keys)
        let output = try render(replies, missing: missing, kept: saved.cells, partial: partial)
        let failed = image == nil ? slots.filter { missing.contains($0) }.count :
            (output.blocks ?? []).reduce(0) { $0 + ($1.untranslatedCells?.count ?? 0) }
        return Result(output: output, successes: slots.count - failed, retries: retries, failures: failed, error: failure)
    }

    private func render(_ responses: [Int: String], missing: Set<Int>, kept: [Int: [Int: String]], partial: [Int: ChineseScreen.Partial]) throws -> TranslationOutput {
        var answers = responses
        for row in requests where missing.contains(row.index) { answers[row.index] = partial[row.index]?.text ?? ("〔未译〕" + row.text) }
        let warning = missing.isEmpty ? nil : Self.missingWarning
        if let image {
            let restored = partial.compactMapValues { image.filenames.restored($0.text, id: $0.id) }
            var blocks = try image.restored(answers, missing: missing, kept: kept, partial: restored)
            for i in blocks.indices {
                let cells = image.cellIDs[i].indices.filter { kept[i]?[$0] == nil && image.cellIDs[i][$0].map(missing.contains) == true }
                blocks[i].untranslated = cells.isEmpty ? nil : true
                blocks[i].untranslatedCells = cells.isEmpty ? nil : cells
                var saved: [String: String] = [:]
                for column in cells {
                    if let key = image.cellIDs[i][column], let entry = partial[key] {
                        saved.merge(entry.words) { first, _ in first }
                    }
                }
                blocks[i].translatedFragments = saved.isEmpty ? nil : saved
                blocks[i].checkNumbers = ProfessionalLayout.hasNumberMismatch(blocks[i]) ? true : nil
            }
            let notes = LanguageIdentification.joined(warning, ProfessionalLayout.numberMismatchWarning(for: blocks))
            return .init(text: blocks.map(\.text).joined(separator: "\n\n"), warning: notes, blocks: blocks)
        }
        let blocks: [ReadingBlock]? = missing.isEmpty ? nil : text.parts.enumerated().map { i, part in
            let id = text.sourceIndices[i]
            return ReadingBlock(id: i, text: id.flatMap { answers[$0] } ?? part.text, original: part.text,
                                untranslated: id.map(missing.contains) == true ? true : nil,
                                translatedFragments: id.flatMap { partial[$0]?.words })
        }
        return .init(text: try text.restored(answers), warning: warning, blocks: blocks)
    }
}

/// Shared by OCR layout and translation. Match whole labels, not words inside prose.
enum ScreenLabels {
    // Whole UI commands that can otherwise look like acronyms. These are
    // roles for the provider, not replacement translations.
    static let shortActions = ["go": "navigate or proceed", "on": "switch enabled", "off": "switch disabled",
                               "ok": "confirm", "yes": "affirmative choice", "no": "negative choice"]

    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    // A single button cannot acquire a quantity, a column or another line.
    // Its neighbours help decide whether to retry, never whether it is safe.
    static func invalidShortAnswer(_ source: String, _ answer: String) -> Bool {
        guard shortActions[normalized(source)] != nil else { return false }
        return answer.rangeOfCharacter(from: .decimalDigits) != nil ||
            answer.contains { $0.isNewline || $0 == "\t" }
    }

    static func isControlList(_ rows: [String]) -> Bool {
        guard rows.count >= 3 else { return false }
        let labels = rows.map(normalized).filter { english.contains($0) || shortActions[$0] != nil }
        return labels.count * 2 >= rows.count && Set(labels).count >= 3
    }

    static let english: Set<String> = ["sale","news","tickets","ticket","refund","returns","refunds","returns policy","book","booking","cart","sort","shop","join","exit","info","buy now","more info","help center","sign out","log out","sold out","open","close","next","back","save","cancel","done","apply","settings","search","login","sign in","sign up","log in","edit","confirm","continue","retry","download","upload","delete","copy","paste","share","update","install","start","stop","play","home","help","menu","details","more","skip","send","tax included","platform","free","price","total","add","remove","new","yes","no","buy","pay","checkout","allow","deny","preview","reset","restore","account","privacy","language","notifications","order","track order","select","view","read","finish","welcome","ok"]
}

/// Partition only a Chinese-bound, automatically detected screen. A fragment ID
/// is independent of the OCR block ID and survives a change of TranslationSession.
struct ChineseScreen {
    static let missingWarning = "部分日语或英语未译出，已保留原文，可单独补译。"

    static func missingWarning(for blocks: [ReadingBlock]) -> String? {
        blocks.contains { $0.untranslated == true && $0.untranslatedCells?.isEmpty == false } ? missingWarning : nil
    }

    typealias Request = LocalTranslationPlan.Request
    private struct Piece {
        let text: String
        let id: Int?
    }
    private var entries: [(Int, [Piece])] = []
    private(set) var groups: [TargetLanguage: [Request]] = [:]
    var languages: [TargetLanguage] { [.japanese, .english].filter { groups[$0] != nil } }
    var title: String { languages.isEmpty ? "中文" : languages.map(\.title).joined(separator: "、") }

    private static let kana = try! NSRegularExpression(pattern: #"[\p{Hiragana}\p{Katakana}]"#)
    private static let han = try! NSRegularExpression(pattern: #"\p{Han}"#)
    private static let latin = try! NSRegularExpression(pattern: #"[A-Za-z]{2,}"#)
    private static let other = try! NSRegularExpression(pattern: #"[\p{Hangul}\p{Cyrillic}\p{Arabic}\p{Thai}\p{Devanagari}]"#)
    // Isolate literal runs before interpreting the neighbouring words. Keep
    // punctuation and whitespace outside translated fragments. Mentions
    // and Latin hashtags stay whole in both planning and reply checks,
    // including full-width markers returned by OCR.
    private static let token = try! NSRegularExpression(pattern:
        #"https?://[^\s]+|[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}|[@＠#＃][A-Za-z0-9_]+|⟦F\d+⟧|(?:[A-Za-z0-9_-]+\.)+[A-Za-z]{2,}(?:/[A-Za-z0-9._~:/?#@!$&()*+,;=%-]*)?|(?:[A-Za-z]+-?\d[A-Za-z0-9_-]*|\d+[A-Za-z][A-Za-z0-9_-]*)|[¥￥$€£]?\d+(?:[.,:]\d+)*(?:円|元|%|％)?|[A-Za-z]+(?:['’-][A-Za-z]+)*(?: (?![A-Za-z0-9_+.-]*(?:\.[A-Za-z]{2,}|[@:/\d_]))[A-Za-z]+(?:['’-][A-Za-z]+)*)*|[\p{Han}\p{Hiragana}\p{Katakana}ー々〆]+|[^\p{L}\d]|."#)
    private static let japaneseLabels: Set<String> = ["設定", "購入", "検索", "確認", "注文", "詳細", "料金", "予約", "変更", "削除", "登録", "決済", "乗換", "税込", "定休日", "新着", "利用規約"]
    private static let literals: Set<String> = ["TV","PC","RAM","ROM","NFC","GPS","SIM","eSIM","USB-C","SMS","MMS","VIP","FAQ","ID","URL","HTML","HTTP","HTTPS","LTE","HD","UHD","HDR","JPG","PNG","GIF","JPEG","MP3","MP4","GMT","UTC","JR","iOS","iPhone","iPad","macOS","Apple","Google","Microsoft","YouTube","GitHub","OpenAI","ChatGPT","WiFi","Wi-Fi","AirPods","Tokyo","Amazon","Android","Visa","Mastercard","PayPal","JR East","USD","CNY","RMB","JPY","EUR","GB","MB","KB","TB","AM","PM","PDF","USB","CPU","GPU","AI","API"]
    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func hasJapaneseLabel(_ text: String) -> Bool {
        text.split { !$0.isLetter }.contains { japaneseLabels.contains(String($0)) }
    }

    static func hasEnglish(_ text: String) -> Bool {
        matches(latin, LanguageGuess.withoutAddresses(text, fullScreen: true))
    }

    static func recognizes(_ text: String) -> Bool {
        guard !matches(other, text) else { return false }
        let isJapanese = matches(kana, text)
        if !isJapanese && !matches(han, text) { return false }
        if hasEnglish(text) {
            if isJapanese || hasJapaneseLabel(text) || LanguageGuess.cjkLanguage(text) == .japanese { return true }
            if text.contains("\n") || text.contains("\t") || text.contains("·") || text.contains("|") { return true }
            if text.split(whereSeparator: \.isWhitespace).contains(where: { ScreenLabels.english.contains($0.lowercased()) }) { return true }
        }
        return isJapanese && text.components(separatedBy: .newlines).contains {
            !matches(kana, $0) && LanguageGuess.cjkLanguage($0) == .simplifiedChinese
        }
    }

    static func plan(_ text: String, settings: AppSettings, rows: [Request]? = nil) -> ChineseScreen? {
        guard settings.target == .simplifiedChinese, settings.source == .automatic,
              recognizes(text) || (settings.keepChineseTarget && matches(han, text) && !matches(other, text))
        else { return nil }
        return ChineseScreen(rows: rows ?? LocalTranslationPlan(text).requests,
                             japaneseContext: matches(kana, text) || hasJapaneseLabel(text) || LanguageGuess.cjkLanguage(text) == .japanese)
    }

    init(rows: [Request], japaneseContext: Bool) {
        var known: [TargetLanguage: [String: Int]] = [:]
        var nextID = 0
        for row in rows {
            let s = row.text
            var parts: [Piece] = []
            for word in Self.tokens(in: s) {
                var language: TargetLanguage?
                if Self.matches(Self.kana, word) {
                    language = .japanese
                } else if Self.matches(Self.han, word) {
                    let guess = LanguageGuess.cjkLanguage(word)
                    if !LocalTranslationPlan.passthrough(word) &&
                        (guess == .japanese || Self.japaneseLabels.contains(word) || (guess == nil && japaneseContext && word.count >= 2)) {
                        language = .japanese
                    }
                } else if Self.isEnglish(word) { language = .english }
                guard let language else { parts.append(Piece(text: word, id: nil)); continue }
                let id: Int
                if let prior = known[language]?[word] { id = prior }
                else {
                    id = nextID; nextID += 1
                    known[language, default: [:]][word] = id
                    groups[language, default: []].append(.init(index: id, text: word))
                }
                parts.append(Piece(text: word, id: id))
            }
            entries.append((row.index, parts))
        }
    }

    // Keep command words translatable even in title case, including when
    // OCR has joined a person's name and the neighbouring button with a space.
    private static let controls = ScreenLabels.english.union(ScreenLabels.shortActions.keys).union([
        "track", "change", "check", "learn", "manage", "choose", "show",
        "hide", "get", "try", "turn", "enable", "disable", "connect", "password", "payment",
        "options", "status", "mode", "sign", "log", "out", "contact", "support", "now",
        "address", "shipping", "billing", "delivery", "method", "card", "included", "required",
        "optional", "quantity", "size", "color", "date", "name", "number", "fee", "amount"
    ])

    private static func tokens(in text: String) -> [String] {
        token.matches(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { match -> [String] in
            guard let range = Range(match.range, in: text) else { return [] }
            let word = String(text[range])
            guard word.contains(" ") else { return [word] }
            let words = word.split(separator: " ")
            guard (3...7).contains(words.count) else { return [word] }
            // Split only a recognizable name/command boundary. Ordinary
            // English sentences still go to the system as a single phrase.
            for i in 1..<words.count {
                let left = words[..<i].joined(separator: " ")
                let right = words[i...].joined(separator: " ")
                if (controls.contains(left.lowercased()) && isName(right)) ||
                    (isName(left) && controls.contains(right.lowercased())) {
                    return [left, " ", right]
                }
            }
            return [word]
        }
    }

    // Name tagging resources vary by device. Also recognize a pair of
    // Japanese romanized names with a familiar family-name ending.
    private static let romanized = try! NSRegularExpression(pattern:
        #"(?i)^(?:(?:[kgsztdnhbpmrywfjv]|sh|ch|ts|[kgnhbpmr]y)?[aeiou]|n){2,}$"#)
    private static let familyEnding = try! NSRegularExpression(pattern:
        #"(?i)(?:yama|kawa|gawa|mura|naka|moto|saki|zaki|zuki|hashi|shita|mori|matsu|da|ta|ka)$"#)

    // A brand can also be an ingredient or a location. Only keep the
    // complete product name, never every title beginning with that word.
    private static let productNames: Set<String> = [
        "Apple Intelligence", "Apple Watch", "Apple Pencil", "Apple Music", "Apple Pay",
        "Apple TV", "Apple Store", "Apple ID", "Apple Wallet", "Google Maps", "Google Pay",
        "Google Drive", "Microsoft Office", "Microsoft Teams", "Amazon Prime"
    ]

    private static func isName(_ word: String) -> Bool {
        if productNames.contains(word) || literals.contains(word) { return true }
        let words = word.split(separator: " ")
        guard (2...4).contains(words.count), !controls.contains(word.lowercased()) else { return false }
        guard words.allSatisfy({ part in
            !controls.contains(part.lowercased()) &&
            (literals.contains(String(part)) ||
             (part.count >= 2 && part.first?.isUppercase == true && part.dropFirst().allSatisfy(\.isLowercase)))
        }) else { return false }
        guard !literals.contains(String(words[0])) else { return false }
        if words.count == 2, words.allSatisfy({ matches(romanized, String($0)) }),
           words.contains(where: { matches(familyEnding, String($0)) }) { return true }
        // Title case alone is common on menus. Require a named entity
        // spanning the full phrase, not merely the first capitalized word.
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = word
        let range = word.startIndex..<word.endIndex
        tagger.setLanguage(.english, range: range)
        var wholeName = false
        tagger.enumerateTags(in: range, unit: .word, scheme: .nameType, options: [.joinNames]) { tag, span in
            wholeName = span == range && (tag == .personalName || tag == .organizationName || tag == .placeName)
            return false
        }
        return wholeName
    }

    private static func isEnglish(_ word: String) -> Bool {
        guard !literals.contains(word), word.count > 1,
              word.allSatisfy({ $0.isASCII && ($0.isLetter || " '-".contains($0)) || $0 == "’" }),
              matches(latin, word) else { return false }
        return controls.contains(word.lowercased()) || (!isName(word) && (word != word.uppercased() || word.count > 2))
    }

    // Equivalent bilingual captions may be expressed once. These are
    // concepts, not substitutions: never generate a translation here.
    private static let pairedLabels: [String: String] = [
        "次へ":"下一步", "next":"下一步", "戻る":"返回", "back":"返回",
        "お飲み物":"饮料", "お飲物":"饮料", "飲み物":"饮料", "飲料":"饮料", "ドリンク":"饮料",
        "drinks":"饮料", "drink":"饮料", "beverages":"饮料", "beverage":"饮料",
        "パスワード":"密码", "password":"密码", "サインイン":"登录", "log in":"登录",
        "おやつ":"点心", "スナック":"点心", "snack":"点心", "snacks":"点心",
        "デザート":"甜点", "dessert":"甜点", "desserts":"甜点",
        "注文":"下单", "注文する":"下单", "order":"下单", "place order":"下单",
        "アップロード":"上传", "アップロードする":"上传", "upload":"上传",
        "購入手続き":"结算", "購入手続きへ":"结算", "購入手続きへ進む":"结算", "購入手続きに進む":"结算",
        "レジへ":"结算", "レジに進む":"结算", "レジへ進む":"结算", "お会計":"结算",
        "checkout":"结算", "check out":"结算", "go to checkout":"结算", "proceed to checkout":"结算", "bill":"结算",
        "詳細":"详情", "details":"详情", "チケット":"票券", "tickets":"票券",
        "ログイン状態を保持する":"保持登录", "keep me signed in":"保持登录", "stay signed in":"保持登录",
        "パスワードを忘れた場合":"忘记密码", "パスワードをお忘れの方":"忘记密码",
        "forgot password":"忘记密码", "forgot your password":"忘记密码",
        "登録":"注册", "新規登録":"注册", "会員登録":"注册", "サインアップ":"注册",
        "sign up":"注册", "sign-up":"注册", "signup":"注册", "register":"注册", "create account":"注册",
        "保存":"保存", "保存する":"保存", "save":"保存", "削除":"删除", "削除する":"删除", "delete":"删除",
        "レモン茶":"柠檬茶", "lemon tea":"柠檬茶", "りんごソーダ":"苹果汽水", "apple soda":"苹果汽水",
        "冷たい紅茶":"冰茶", "iced tea":"冰茶", "桃のジュース":"桃汁", "peach juice":"桃汁",
        "ログイン":"登录", "sign in":"登录", "login":"登录", "検索":"搜索", "search":"搜索",
        "設定":"设置", "settings":"设置", "予約":"预订", "booking":"预订",
        "キャンセル":"取消", "cancel":"取消", "返金":"退款", "refund":"退款",
        "オン":"开启", "on":"开启", "オフ":"关闭", "off":"关闭", "go":"前往"
    ]

    private static let equivalents: [String: [String]] = [
        "下一步":["下一页", "下一个", "继续"], "返回":["后退", "上一步", "回退"],
        "登录":["登入", "登陆"], "搜索":["查找", "检索", "搜寻"], "设置":["设定"],
        "注册":["创建账号", "创建账户", "开户", "登记"], "保存":["存储", "储存", "存档"],
        "删除":["删掉", "移除", "清除"], "点心":["小吃", "零食", "茶点"],
        "甜点":["甜品", "甜食", "点心"], "下单":["订单", "订购", "点餐", "点单", "订餐"],
        "上传":["上载"],
        "结算":["结账", "结帐", "买单", "账单", "付款", "支付", "购买手续"], "详情":["详细信息", "详细内容", "明细"],
        "票券":["车票", "门票", "票务", "票据"], "保持登录":["保持登入", "保持登陆", "记住我"],
        "忘记密码":["忘记了密码", "忘记您的密码", "找回密码", "忘了密码"],
        "预订":["预定", "预约", "订购"], "取消":["撤销", "撤消", "退订", "作废"],
        "退款":["退费", "退钱", "返款", "退还款", "退回款", "退还费用", "退回费用"],
        "开启":["打开", "启用", "已开"], "关闭":["关掉", "停用", "禁用", "已关"],
        "前往":["进入", "跳转", "转到", "出发", "前进", "开始", "继续"]
    ]

    private static func containsConcept(_ concept: String, in output: String) -> Bool {
        if output.contains(concept) || equivalents[concept]?.contains(where: { output.contains($0) }) == true {
            return true
        }
        guard concept == "开启" || concept == "关闭" else { return false }
        return output.split { !$0.isLetter }.contains(concept == "开启" ? "开" : "关")
    }

    // A bilingual button describes one action. Match the object as well as
    // the verb: viewing tickets and viewing details are different actions.
    // Do not drop verbs from arbitrary controls (e.g. delete an order).
    private static func labelConcept(_ part: String) -> String? {
        let key = part.hasSuffix("について") ? String(part.dropLast("について".count)) : part
        if let concept = pairedLabels[key] { return concept }
        for prefix in ["view ", "show ", "see "] where key.hasPrefix(prefix) {
            let object = String(key.dropFirst(prefix.count))
            if object == "details" || object == "tickets" { return pairedLabels[object] }
        }
        for suffix in ["を見る", "を表示", "を表示する", "を確認", "はこちら"] where key.hasSuffix(suffix) {
            let object = String(key.dropLast(suffix.count))
            if object == "詳細" || object == "チケット" { return pairedLabels[object] }
        }
        return nil
    }

    // An unmatched standalone command still needs its own translation
    // (e.g. キャンセル / Coffee). Keep this separate from the names table:
    // learning a new name on only one side is not evidence of two actions.
    private static let japaneseCommands: Set<String> = [
        "キャンセル", "ログイン", "サインイン", "サインアップ", "アップロード", "オン", "オフ"
    ]

    // Infer a caption only from two bare names and one separator.
    private static func isCaptionPair(_ source: String, parts: [String]) -> Bool {
        guard parts.count == 2,
              let english = parts.first(where: { matches(latin, $0) }),
              let japanese = parts.first(where: { matches(kana, $0) }),
              let first = english.split(separator: " ").first,
              !controls.contains(english), !controls.contains(String(first)),
              !japaneseLabels.contains(japanese), !japaneseCommands.contains(japanese),
              !["する", "します", "して", "ください", "について", "へ"].contains(where: japanese.hasSuffix)
        else { return false }
        let names = source.split(omittingEmptySubsequences: false) { "/／・·".contains($0) }
        return names.count == 2 && names.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } == parts
    }

    // A single OCR cell can contain several independent labels. Removing
    // one entirely leaves no foreign characters for the residual check.
    // Count only translatable parts, never a price, handle or product name.
    private static func lostPart(_ source: String, _ output: String) -> Bool {
        let dividers = "・·/／|｜、"
        guard matches(kana, source) || matches(han, source), matches(latin, source) else { return false }
        let explicitList = source.contains { dividers.contains($0) }
        guard explicitList || !source.contains(where: \.isNewline) else { return false }
        // An unnumbered but line-aligned reply is also checked as a whole.
        // Do not count translations across unrelated rows as one list.
        if source.contains(where: \.isNewline) {
            let rows = source.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
            let values = output.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
            if rows.count > 1, rows.count == values.count {
                return zip(rows, values).contains { lostPart(String($0), String($1)) }
            }
        }
        var japanese = false, english = false
        var parts = [String]()
        var current = ""
        for word in tokens(in: source) {
            if word.count == 1, dividers.contains(word) || word.allSatisfy(\.isWhitespace) {
                if !current.isEmpty { parts.append(current); current = "" }
                continue
            }
            if matches(kana, word) || japaneseLabels.contains(word) || (pairedLabels[word] != nil && matches(han, word)) {
                japanese = true
            }
            else if isEnglish(word) { english = true }
            else { continue }
            // OCR may consume the only space at a script boundary.
            if !current.isEmpty, matches(latin, current) != matches(latin, word) {
                parts.append(current)
                current = ""
            }
            current += word.lowercased()
        }
        if !current.isEmpty { parts.append(current) }
        guard japanese && english && parts.count > 1 else { return false }
        let concepts = parts.compactMap(labelConcept)
        // Spaces also separate scripts in prose. Infer a list from spaces
        // only when the labels themselves establish that interpretation.
        guard explicitList || parts.count == concepts.count else { return false }
        // With a partial vocabulary match, apply the same structural test
        // as with no match. A fully identified pair must agree in meaning.
        if concepts.count < parts.count, isCaptionPair(source, parts: parts) { return false }
        let distinct = Set(concepts)
        let expected = parts.count - concepts.count + distinct.count
        guard expected > 1 else { return false }
        if distinct.contains(where: { !containsConcept($0, in: output) }) { return true }
        // A bilingual caption only needs one meaning. For independent
        // controls, two reply IDs alone cannot establish both meanings.
        if parts.count == concepts.count { return false }
        let separators = dividers + "，,；;：:。&＆+＋和与及或并"
        let translated = output.split { separators.contains($0) || $0.isWhitespace }
        return Set(translated.filter { matches(han, String($0)) }).count < expected
    }

    // In file menus an application name may be the tool used to perform
    // the command. Require that role on both sides of the file placeholder.
    // ScreenFilenames checks the filename and the actions independently.
    private static func isFileTool(_ word: String, original: String, translated: String) -> Bool {
        guard original.contains("⟦F"), translated.contains("⟦F"),
              !controls.contains(word.lowercased()),
              word.split(separator: " ").allSatisfy({ $0.first?.isUppercase == true &&
                  !controls.contains($0.lowercased()) }) else { return false }
        let name = NSRegularExpression.escapedPattern(for: word)
        return original.range(of: #"(?i:\b(?:with|using|in)\s+)"# + name + #"\b"#, options: .regularExpression) != nil &&
            translated.range(of: #"(?:用|通过|在|借助)\s*"# + name + #"(?![A-Za-z])"#, options: .regularExpression) != nil
    }

    static func untranslated(_ source: String, _ output: String) -> Bool {
        if ScreenLabels.invalidShortAnswer(source, output) { return true }
        let value = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let original = source.trimmingCharacters(in: .whitespacesAndNewlines)
        // After the API restores filenames a space in a literal such as
        // “My Contacts.csv” would leave “My” looking like an English label.
        // Only mask names if the existing file and action checks round-trip.
        if original.contains("."), original.contains(" "), value.contains(".") {
            let files = ScreenFilenames(rows: [(0, original)])
            if !files.isEmpty {
                let masked = ScreenFilenames(rows: [(0, value)]).input(value, id: 0)
                if masked != value, files.restored(masked, id: 0) == value {
                    return untranslated(files.input(original, id: 0), masked)
                }
            }
        }
        if matches(kana, value) && (matches(kana, source) || isEnglish(original) || matches(han, original)) { return true }
        if !matches(han, value) && (matches(kana, original) || isEnglish(original) || hasJapaneseLabel(original)) {
            return true
        }
        if lostPart(original, value) { return true }
        guard matches(latin, value) || hasJapaneseLabel(value) else { return false }
        return tokens(in: value).contains { word in
            if japaneseLabels.contains(word) && source.contains(word) { return true }
            guard isEnglish(word) else { return false }
            if isFileTool(word, original: original, translated: value) { return false }
            return controls.contains(word.lowercased()) || source.localizedCaseInsensitiveContains(word)
        }
    }

    struct Partial {
        var id: Int
        var text: String
        var words: [String: String]
    }

    func previousAnswers(_ saved: [String: String]) -> [Int: String] {
        guard !saved.isEmpty else { return [:] }
        var answers: [Int: String] = [:]
        for (language, rows) in groups {
            for row in rows { answers[row.index] = saved[language.languageCode + ":" + row.text] }
        }
        return answers
    }

    /// Preserve translated phrases even when another language inside the
    /// same OCR cell is missing. Never infer offsets from translated text.
    func partial(_ replies: [Int: String]) -> [Int: Partial] {
        var result: [Int: Partial] = [:]
        let keys = Dictionary(uniqueKeysWithValues: groups.flatMap { language, rows in
            rows.map { ($0.index, language.languageCode + ":" + $0.text) }
        })
        for (row, pieces) in entries {
            var entry = Partial(id: row, text: "", words: [:])
            var missing = false
            for piece in pieces {
                guard let key = piece.id else { entry.text += piece.text; continue }
                if let answer = replies[key], let name = keys[key], !Self.untranslated(piece.text, answer) {
                    entry.words[name] = answer
                    entry.text += answer.trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    entry.text += "〔未译〕" + piece.text
                    missing = true
                }
            }
            if missing && !entry.words.isEmpty { result[row] = entry }
        }
        return result
    }

    func joined(_ replies: [Int: String]) -> [Int: String] {
        var result: [Int: String] = [:]
        for (id, pieces) in entries {
            var text = ""
            for piece in pieces {
                if let key = piece.id {
                    guard let translated = replies[key], !Self.untranslated(piece.text, translated) else { text = ""; break }
                    text += translated.trimmingCharacters(in: .whitespacesAndNewlines)
                } else { text += piece.text }
            }
            guard !text.isEmpty else { continue }
            if pieces.count > 1, Self.lostPart(pieces.map(\.text).joined(), text) { continue }
            result[id] = text
        }
        return result
    }
}

extension ChineseScreen {
    static func retainedText(_ value: String, fallback: String) -> String {
        // If the provider changed punctuation, keep the readable part on
        // screen but do not reuse it under an unverified fragment ID.
        matches(han, value) && !ScreenLabels.invalidShortAnswer(fallback, value) ? value : fallback
    }

    /// Reuse only phrases that can be located without guessing. Literal
    /// separators must still be present, in order, on both sides of the row.
    static func retainedCell(_ source: String, _ output: String, id: Int) -> Partial? {
        let plan = ChineseScreen(rows: [.init(index: id, text: source)], japaneseContext: true)
        guard let pieces = plan.entries.first?.1, pieces.filter({ $0.id != nil }).count > 1,
              matches(han, output) else { return nil }
        var cursor = output.startIndex
        var answers: [Int: String] = [:]
        for (i, piece) in pieces.enumerated() {
            guard let key = piece.id else {
                guard output[cursor...].hasPrefix(piece.text) else { return nil }
                cursor = output.index(cursor, offsetBy: piece.text.count)
                continue
            }
            let after = pieces.dropFirst(i + 1)
            let separator = after.prefix(while: { $0.id == nil }).map(\.text).joined()
            let end: String.Index
            if after.isEmpty { end = output.endIndex }
            else if !separator.isEmpty, let boundary = output[cursor...].range(of: separator) {
                end = boundary.lowerBound
            } else if separator.isEmpty, let next = after.first,
                      let boundary = output[cursor...].range(of: next.text) {
                end = boundary.lowerBound
            } else { return nil }
            let value = String(output[cursor..<end]).trimmingCharacters(in: .whitespaces)
            if matches(han, value), !untranslated(piece.text, value),
               ProfessionalLayout.equivalentNumbersMatch(source: piece.text, translated: value) {
                answers[key] = value
            }
            cursor = end
        }
        guard cursor == output.endIndex else { return nil }
        return plan.partial(answers)[id]
    }

    struct LegacyReview {
        let incomplete: Bool
        let rows: [ReadingBlock]?
    }

    /// An external action has no row IDs. Do not accept a missing row just
    /// because no Japanese or English remains in the returned text.
    static func reviewLegacy(source: String, output: String, chinese: Bool) -> LegacyReview {
        let plan = LocalTranslationPlan(source)
        let values = LocalTranslationPlan(output).parts
        guard plan.parts.count == values.count,
              zip(plan.parts, values).allSatisfy({ $0.separator == $1.separator }) else {
            return .init(incomplete: true, rows: nil)
        }
        var rows: [ReadingBlock] = []
        for (i, part) in plan.parts.enumerated() {
            let value = values[i].text
            let numbersMatch = ProfessionalLayout.equivalentNumbersMatch(source: part.text, translated: value)
            if plan.sourceIndices[i] == nil {
                guard numbersMatch, part.text.allSatisfy(\.isWhitespace) == value.allSatisfy(\.isWhitespace)
                else { return .init(incomplete: true, rows: nil) }
                rows.append(ReadingBlock(id: i, text: part.text, original: part.text))
                continue
            }
            let missing = value.allSatisfy(\.isWhitespace) || !numbersMatch ||
                (chinese && (untranslated(part.text, value) ||
                    (matches(han, part.text) && !matches(han, value))))
            var row = ReadingBlock(id: i, text: value, original: part.text)
            if missing {
                let kept = chinese && numbersMatch ? retainedCell(part.text, value, id: i) : nil
                let original = "〔未译〕" + part.text
                row.text = kept?.text ?? (chinese && numbersMatch ? retainedText(value, fallback: original) : original)
                row.translatedFragments = kept?.words
                row.untranslated = true
            }
            rows.append(row)
        }
        let missing = rows.contains { $0.untranslated == true }
        return .init(incomplete: missing, rows: missing ? rows : nil)
    }

    static func legacyRows(source: String, output: String) -> [ReadingBlock]? {
        reviewLegacy(source: source, output: output, chinese: true).rows
    }
}

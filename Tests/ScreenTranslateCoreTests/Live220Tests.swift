import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 2.2 against DeepSeek, run by hand on the Mac only:
///
///     SCREENREADER_LIVE=1 SCREENREADER_LIVE_OUT=/path swift test --filter Live220Tests
///
/// The key is read from ~/.config/deepseek/api_key and never printed.
final class Live220Tests: XCTestCase {
    private var key = ""
    private var output: URL?
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let store = DictionaryStore(
        english: root.appendingPathComponent("ScreenTranslate/Resources/Dictionary/en-zh.sqlite"),
        japanese: root.appendingPathComponent("ScreenTranslate/Resources/Dictionary/ja-zh.sqlite"))

    override func setUpWithError() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["SCREENREADER_LIVE"] == "1", "live model checks run only on request")
        let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/deepseek/api_key")
        key = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        try XCTSkipIf(key.isEmpty, "no key")
        output = environment["SCREENREADER_LIVE_OUT"].map { URL(fileURLWithPath: $0) }
    }

    private func settings(layout: AILayoutPreference = .automatic, reasoning: ReasoningEffort? = nil) -> AppSettings {
        var value = AppSettings()
        value.activate(AIProvider.deepSeek.rawValue)
        value.configuration.model = "deepseek-flash"
        value.configuration.reasoning = reasoning
        value.target = .simplifiedChinese; value.source = .automatic; value.aiLayout = layout
        value.enabledLanguages = TargetLanguage.allCases
        return value
    }

    private func save(_ name: String, _ text: String) {
        guard let output else { return }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: output.appendingPathComponent(name + ".txt"))
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock(); private var first: Date?; private var pieces = 0
        func partial(_ text: String) { lock.lock(); if first == nil, !text.isEmpty { first = Date() }; pieces += 1; lock.unlock() }
        var firstAt: Date? { lock.lock(); defer { lock.unlock() }; return first }
        var count: Int { lock.lock(); defer { lock.unlock() }; return pieces }
    }

    /// One dictionary request as the app makes it: streamed, checked, asked
    /// again once when a second try can fix it.
    private func ask(_ input: String, instructions: String, accept: (String) -> Bool = DictionaryReplyCheck.isUsable) async -> (reply: String?, seconds: Double, first: Double?, tries: Int, error: String?) {
        let started = Date()
        var tries = 0
        var lastError: String?
        while tries < 2 {
            tries += 1
            let clock = Clock()
            do {
                let reply = try await APIClient().ask(input, instructions: instructions, settings: settings(), apiKey: key,
                                                      timeout: 45, onPartial: { clock.partial($0) })
                let clean = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                if accept(clean) {
                    return (clean, Date().timeIntervalSince(started), clock.firstAt.map { $0.timeIntervalSince(started) }, tries, nil)
                }
                lastError = "unusable: \(clean.debugDescription)"
            } catch {
                lastError = "\(error)"
                guard DictionaryReplyCheck.isRetryable(error), error as? TranslationError != .timeout else { break }
            }
        }
        return (nil, Date().timeIntervalSince(started), nil, tries, lastError)
    }

    /// Words of every kind through AI 查词 (when the dictionary lacks them)
    /// and one AI button each.
    func testDictionaryOverManyWords() async throws {
        let allWords = [
            // Common English in the dictionary.
            "run", "take", "beautiful", "information", "children", "mice", "better", "set", "light", "went",
            // Slang and new words.
            "rizz", "ghosting", "doomscrolling", "situationship", "delulu", "gaslighting", "ick", "touch grass", "FOMO", "break the ice",
            // Misspelled.
            "recieve", "definately", "seperate", "qwzxkv",
            // Japanese inflected forms and plain words.
            "食べた", "行って", "読まない", "静かな", "高かった", "勉強した", "来られる", "見せて",
            // Japanese slang.
            "エモい", "ググる", "ガチ", "推し活", "草",
            // Chinese.
            "内卷", "躺平", "打工人", "苹果", "电脑", "学习"
        ]
        // SCREENREADER_LIVE_WORDS="内卷,学习" checks only those.
        let chosen = ProcessInfo.processInfo.environment["SCREENREADER_LIVE_WORDS"]?.split(separator: ",").map(String.init)
        let words = chosen ?? allWords
        let kinds: [DictionaryAIKind] = [.explain, .examples, .synonyms, .inContext]
        var report = "| 词 | 来源 | 按钮 | 用时 | 首字 | 次数 | 结果 |\n|---|---|---|---|---|---|---|\n"
        var details = ""
        var failures = 0, retried = 0, calls = 0, lookups = 0, lookupOK = 0, reminder = 0
        for (index, word) in words.enumerated() {
            var entry = Self.store.lookup(word).first
            var source = "词库"
            if entry == nil || DictionaryStore.isHanOnly(word) && entry?.language == .japanese && ["内卷", "躺平", "打工人"].contains(word) {
                source = "AI 查词"
                lookups += 1; calls += 1
                let language = DictionaryAILookup.readerLanguage(for: word, target: .simplifiedChinese)
                var result = await ask(DictionaryAILookup.input(word), instructions: DictionaryAILookup.instructions(language: language),
                                       accept: { !$0.isEmpty })
                var parsed = result.reply.flatMap { DictionaryAILookup.parse($0, query: word) }
                if result.reply != nil && parsed == nil {
                    reminder += 1; calls += 1
                    result = await ask(DictionaryAILookup.input(word),
                                       instructions: DictionaryAILookup.instructions(language: language) + "\n" + DictionaryAILookup.formatReminder,
                                       accept: { !$0.isEmpty })
                    parsed = result.reply.flatMap { DictionaryAILookup.parse($0, query: word) }
                }
                if result.tries > 1 { retried += 1 }
                details += "## \(word) · AI 查词 \(String(format: "%.1f", result.seconds)) 秒\n\(result.reply ?? "失败：\(result.error ?? "")")\n"
                switch parsed {
                case .entry(let found)?:
                    lookupOK += 1
                    entry = found
                    details += "→ \(found.headword) \(found.reading ?? "-") [\(found.language.rawValue)] \(found.senses.map { $0.pos + " " + $0.text }.joined(separator: " / "))\n\n"
                case .notAWord(let reason)?:
                    lookupOK += 1
                    report += "| \(word) | AI 查词 | — | \(String(format: "%.1f", result.seconds)) | | \(result.tries) | 不是词：\(reason) |\n"
                    details += "\n"
                    continue
                case nil:
                    failures += 1
                    report += "| \(word) | AI 查词 | — | \(String(format: "%.1f", result.seconds)) | | \(result.tries) | **失败** \(result.error ?? "格式不对") |\n"
                    details += "\n"
                    continue
                }
            }
            guard let entry else { continue }
            let kind = kinds[index % kinds.count]
            let context = kind == .inContext ? sentence(for: entry) : nil
            var language = TargetLanguage.simplifiedChinese
            if entry.language == .chinese { language = .simplifiedChinese }
            calls += 1
            let result = await ask(DictionaryPrompts.input(kind, entry: entry, context: context),
                                   instructions: DictionaryPrompts.instructions(kind, entry: entry, language: language))
            if result.tries > 1 { retried += 1 }
            var reply = result.reply ?? ""
            if kind == .examples, !reply.isEmpty {
                let forms = (DictionaryForms.rows(for: entry, englishForms: Self.store.englishForms(of: entry)) ?? []).map(\.form)
                let checked = DictionaryReplyCheck.examples(reply, entry: entry, forms: forms)
                if checked != reply { details += "（例句检查去掉了不含该词的句子）\n" }
                reply = checked
            }
            if result.reply == nil { failures += 1 }
            let shown = result.reply == nil ? "**失败** \(result.error ?? "")" : "\(reply.count) 字" + (reply.contains("**") ? " 含 Markdown" : "")
            report += "| \(word) | \(source) | \(kind.title) | \(String(format: "%.1f", result.seconds)) | \(result.first.map { String(format: "%.1f", $0) } ?? "") | \(result.tries) | \(shown) |\n"
            details += "## \(entry.headword)（\(word)）· \(kind.title) · \(String(format: "%.1f", result.seconds)) 秒\n\(reply)\n\n"
        }
        let summary = "共 \(words.count) 个词，\(calls) 次请求；AI 查词 \(lookups) 次（成功 \(lookupOK)，用格式提醒重问 \(reminder) 次）；自动重试 \(retried) 次；最终失败 \(failures) 次。\n\n"
        save(chosen == nil ? "2.2-dictionary-words" : "2.2-dictionary-words-again", summary + report + "\n\n" + details)
        XCTAssertEqual(failures, 0, summary)
    }

    private func sentence(for entry: DictionaryEntry) -> String {
        switch entry.language {
        case .english: return "I didn't expect to \(entry.headword) into him at the station this morning."
        case .japanese: return "昨日、友達と\(entry.headword)の話をしました。"
        case .chinese: return "现在很多年轻人都在说\(entry.headword)。"
        }
    }

    /// A3: 精细 with DeepSeek's low thinking (自动) against thinking off. Speed
    /// and the text itself are written out to compare by reading.
    func testDetailedLayoutWithAndWithoutThinking() async throws {
        let texts: [(String, String)] = [
            ("menu", "ランチメニュー\n\nA セット　ハンバーグ定食　1,100円（税込）\nB セット　焼き魚定食　980円（税込）\nドリンク付きは +200円\n\n※ ライスの大盛りは無料です。\n※ 14時以降はご注文いただけません。"),
            ("notice", "Your package could not be delivered because no one was available to sign for it. We will try again tomorrow between 9 a.m. and 1 p.m.\n\nYou can also pick it up at the nearest post office after 4 p.m. today. Bring a photo ID and this notice."),
            ("terms", "Subscription\nPlan\tPrice\tRenewal\nMonthly\t$9.99\tEvery month\nAnnual\t$99.99\tEvery year\n\nYou can cancel at any time in Settings. Refunds are not provided for partial periods."),
            ("news", "大雨の影響で、市内の地下鉄の一部区間は午前中運転を見合わせています。午後3時ごろの再開を見込んでいますが、状況によって遅れる可能性があります。\n\nお出かけの際は最新の運行情報をご確認ください。"),
            ("app", "Storage almost full\nYou have 1.2 GB left. Photos and videos will stop backing up when storage is full.\n\nManage storage\nUpgrade to 200 GB for $2.99/month"),
            ("mail", "Hi team,\n\nQuick reminder that the quarterly review moved to Thursday at 3 PM. Please send me your slides by Wednesday noon so I can merge them.\n\nThanks,\nAnna")
        ]
        let client = APIClient()
        var report = "| 样例 | 思考（自动·低） | 不思考 |\n|---|---|---|\n"
        var details = ""
        var onTotal = 0.0, offTotal = 0.0
        for (name, text) in texts {
            var row = "| \(name) |"
            for reasoning in [nil, ReasoningEffort.off] {
                let chosen = settings(layout: .detailed, reasoning: reasoning).forAI(text: text, blocks: nil)
                let started = Date()
                do {
                    let result = try await client.translate(text, settings: chosen, apiKey: key, timeout: 90, preserveBlocks: true)
                    let seconds = Date().timeIntervalSince(started)
                    if reasoning == nil { onTotal += seconds } else { offTotal += seconds }
                    row += " \(String(format: "%.1f", seconds)) 秒 |"
                    details += "## \(name) · \(reasoning == nil ? "思考" : "不思考") · \(String(format: "%.1f", seconds)) 秒\n\(result.text)\n\n"
                } catch {
                    row += " 失败 |"
                    details += "## \(name) · \(reasoning == nil ? "思考" : "不思考") 失败：\(error)\n\n"
                }
            }
            report += row + "\n"
        }
        report += "| 合计 | \(String(format: "%.1f", onTotal)) 秒 | \(String(format: "%.1f", offTotal)) 秒 |\n"
        save("2.2-detailed-thinking", report + "\n\n" + details)
    }
}

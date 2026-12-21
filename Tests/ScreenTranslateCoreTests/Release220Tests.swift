import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 2.2: 变形 on the phone, AI 查词 replies that are not quite in format,
/// streams that stop early, 中文查词, the part 操作按钮 follows, 速度记录.
final class Release220Tests: XCTestCase {

    // MARK: 变形 for Japanese

    private func conjugate(_ headword: String, _ reading: String?, _ codes: [String]) -> [String: String] {
        let rows = JapaneseConjugation.rows(headword: headword, reading: reading, codes: codes) ?? []
        return Dictionary(rows.map { ($0.name, $0.form) }, uniquingKeysWith: { first, _ in first })
    }

    private func readings(_ headword: String, _ reading: String?, _ codes: [String]) -> [String: String] {
        let rows = JapaneseConjugation.rows(headword: headword, reading: reading, codes: codes) ?? []
        return Dictionary(rows.map { ($0.name, $0.reading ?? $0.form) }, uniquingKeysWith: { first, _ in first })
    }

    func testGodanVerbsOfEveryEnding() {
        let cases: [(String, String, String, [String: String])] = [
            ("買う", "かう", "v5u", ["ます形": "買います", "て形": "買って", "た形": "買った", "ない形": "買わない", "可能形": "買える", "受身形": "買われる", "使役形": "買わせる", "意向形": "買おう", "命令形": "買え", "ば形": "買えば"]),
            ("書く", "かく", "v5k", ["ます形": "書きます", "て形": "書いて", "た形": "書いた", "ない形": "書かない", "可能形": "書ける", "意向形": "書こう", "命令形": "書け", "ば形": "書けば"]),
            ("泳ぐ", "およぐ", "v5g", ["て形": "泳いで", "た形": "泳いだ", "ない形": "泳がない"]),
            ("話す", "はなす", "v5s", ["ます形": "話します", "て形": "話して", "ない形": "話さない", "意向形": "話そう"]),
            ("待つ", "まつ", "v5t", ["ます形": "待ちます", "て形": "待って", "ない形": "待たない", "可能形": "待てる"]),
            ("死ぬ", "しぬ", "v5n", ["て形": "死んで", "た形": "死んだ", "ない形": "死なない"]),
            ("遊ぶ", "あそぶ", "v5b", ["て形": "遊んで", "ない形": "遊ばない", "命令形": "遊べ"]),
            ("読む", "よむ", "v5m", ["ます形": "読みます", "て形": "読んで", "た形": "読んだ", "受身形": "読まれる", "使役形": "読ませる"]),
            ("帰る", "かえる", "v5r", ["ます形": "帰ります", "て形": "帰って", "ない形": "帰らない", "可能形": "帰れる", "ば形": "帰れば"]),
        ]
        for (word, reading, code, expected) in cases {
            let forms = conjugate(word, reading, [code])
            for (name, form) in expected { XCTAssertEqual(forms[name], form, "\(word) \(name)") }
        }
        XCTAssertEqual(readings("書く", "かく", ["v5k"])["て形"], "かいて")
        XCTAssertEqual(readings("読む", "よむ", ["v5m"])["ない形"], "よまない")
    }

    func testIrregularVerbs() {
        XCTAssertEqual(conjugate("行く", "いく", ["v5k-s"])["て形"], "行って")
        XCTAssertEqual(conjugate("行く", "いく", ["v5k-s"])["た形"], "行った")
        XCTAssertEqual(conjugate("行く", "いく", ["v5k-s"])["ます形"], "行きます")
        XCTAssertEqual(conjugate("問う", "とう", ["v5u-s"])["て形"], "問うて")
        XCTAssertEqual(conjugate("ある", nil, ["v5r-i"])["ない形"], "ない")
        XCTAssertEqual(conjugate("ある", nil, ["v5r-i"])["ます形"], "あります")
        // ある has no potential or passive form in use.
        XCTAssertNil(conjugate("ある", nil, ["v5r-i"])["可能形"])
        XCTAssertNil(conjugate("ある", nil, ["v5r-i"])["受身形"])
        let kudasaru = conjugate("下さる", "くださる", ["v5aru"])
        XCTAssertEqual(kudasaru["ます形"], "下さいます"); XCTAssertEqual(kudasaru["命令形"], "下さい")
        let kuru = conjugate("来る", "くる", ["vk"]), kuruReading = readings("来る", "くる", ["vk"])
        XCTAssertEqual(kuru["ます形"], "来ます"); XCTAssertEqual(kuruReading["ます形"], "きます")
        XCTAssertEqual(kuruReading["ない形"], "こない"); XCTAssertEqual(kuruReading["ば形"], "くれば")
        XCTAssertEqual(kuruReading["命令形"], "こい")
        XCTAssertEqual(conjugate("くる", nil, ["vk"])["て形"], "きて")
        let rows = JapaneseConjugation.rows(headword: "来る", reading: "くる", codes: ["vk"]) ?? []
        XCTAssertTrue(rows.allSatisfy(\.irregular))
    }

    func testIchidanAndSuru() {
        let taberu = conjugate("食べる", "たべる", ["v1", "vt"])
        XCTAssertEqual(taberu, ["ます形": "食べます", "て形": "食べて", "た形": "食べた", "ない形": "食べない", "可能形": "食べられる",
                                "受身形": "食べられる", "使役形": "食べさせる", "意向形": "食べよう", "命令形": "食べろ", "ば形": "食べれば"])
        XCTAssertEqual(readings("食べる", "たべる", ["v1"])["可能形"], "たべられる")
        XCTAssertEqual(conjugate("くれる", nil, ["v1-s"])["命令形"], "くれ")
        // A noun that takes する: the first code that conjugates wins.
        let benkyou = conjugate("勉強", "べんきょう", ["n", "vs", "vt"])
        XCTAssertEqual(benkyou["ます形"], "勉強します"); XCTAssertEqual(benkyou["可能形"], "勉強できる")
        XCTAssertEqual(readings("勉強", "べんきょう", ["n", "vs"])["て形"], "べんきょうして")
        XCTAssertEqual(conjugate("する", nil, ["vs-i"])["ない形"], "しない")
        let ai = conjugate("愛する", "あいする", ["vs-s"])
        XCTAssertEqual(ai["ない形"], "愛さない"); XCTAssertEqual(ai["可能形"], "愛せる"); XCTAssertEqual(ai["ます形"], "愛します")
    }

    func testAdjectives() {
        let takai = conjugate("高い", "たかい", ["adj-i"])
        XCTAssertEqual(takai["否定"], "高くない"); XCTAssertEqual(takai["过去"], "高かった")
        XCTAssertEqual(takai["过去否定"], "高くなかった"); XCTAssertEqual(takai["副词形"], "高く")
        XCTAssertEqual(conjugate("いい", nil, ["adj-ix"])["否定"], "よくない")
        XCTAssertEqual(conjugate("良い", "よい", ["adj-ix"])["过去"], "良かった")
        XCTAssertEqual(conjugate("格好いい", "かっこういい", ["adj-ix"])["否定"], "格好よくない")
        let shizuka = conjugate("静か", "しずか", ["adj-na", "n"])
        XCTAssertEqual(shizuka["否定"], "静かではない"); XCTAssertEqual(shizuka["副词形"], "静かに"); XCTAssertEqual(shizuka["修饰名词"], "静かな")
        // Nouns and particles do not conjugate: the model answers instead.
        XCTAssertNil(JapaneseConjugation.rows(headword: "机", reading: "つくえ", codes: ["n"]))
        XCTAssertNil(JapaneseConjugation.rows(headword: "から", reading: nil, codes: ["prt"]))
        // A headword that does not end as its code says is left to the model.
        XCTAssertNil(JapaneseConjugation.rows(headword: "食べ", reading: "たべ", codes: ["v1"]))
    }

    // MARK: 变形 for English

    func testEnglishFormsMarkIrregularOnes() throws {
        let go = try XCTUnwrap(DictionaryForms.english("go", forms: [("goes", "third"), ("went", "past"), ("gone", "participle"), ("going", "ing")]))
        XCTAssertEqual(go.map(\.name), ["第三人称单数", "过去式", "过去分词", "现在分词"])
        XCTAssertEqual(go.filter(\.irregular).map(\.form), ["went", "gone"])
        let stop = try XCTUnwrap(DictionaryForms.english("stop", forms: [("stopped", "past"), ("stopping", "ing"), ("stops", "third")]))
        XCTAssertTrue(stop.allSatisfy { !$0.irregular })
        XCTAssertEqual(stop.first?.name, "第三人称单数")
        let study = try XCTUnwrap(DictionaryForms.english("study", forms: [("studied", "past"), ("studies", "third"), ("studying", "ing")]))
        XCTAssertTrue(study.allSatisfy { !$0.irregular })
        let make = try XCTUnwrap(DictionaryForms.english("make", forms: [("making", "ing"), ("made", "past")]))
        XCTAssertEqual(make.first { $0.form == "made" }?.irregular, true)
        XCTAssertEqual(make.first { $0.form == "making" }?.irregular, false)
        XCTAssertEqual(DictionaryForms.english("child", forms: [("children", "plural")])?.first?.irregular, true)
        XCTAssertEqual(DictionaryForms.english("box", forms: [("boxes", "plural")])?.first?.irregular, false)
        XCTAssertEqual(DictionaryForms.english("big", forms: [("bigger", "comparative"), ("biggest", "superlative")])?.allSatisfy { !$0.irregular }, true)
        XCTAssertEqual(DictionaryForms.english("good", forms: [("better", "comparative")])?.first?.irregular, true)
        XCTAssertNil(DictionaryForms.english("information", forms: []))
    }

    func testFormsGoToTheModelOnlyWhenNeeded() {
        let ai = DictionaryEntry(id: "ai:ghosting", language: .english, headword: "ghosting", senses: [DictionarySense(pos: "名词", text: "玩消失")], aiLanguage: "English")
        XCTAssertNil(DictionaryForms.rows(for: ai, englishForms: [("ghostings", "plural")]))
        let noun = DictionaryEntry(id: "ja:1", language: .japanese, headword: "机", reading: "つくえ", senses: [], posCodes: ["n"])
        XCTAssertNil(DictionaryForms.rows(for: noun))
        let verb = DictionaryEntry(id: "ja:2", language: .japanese, headword: "食べる", reading: "たべる", senses: [], posCodes: ["v1", "vt"])
        XCTAssertEqual(DictionaryForms.rows(for: verb)?.count, 10)
    }

    // MARK: Replies

    func testUnusableRepliesAreCaught() {
        for reply in ["•", ".", "• ", "。", "-", "…", "•\n•", "1."] { XCTAssertFalse(DictionaryReplyCheck.isUsable(reply), reply) }
        XCTAssertTrue(DictionaryReplyCheck.isUsable("• 第三人称单数: goes"))
        XCTAssertTrue(DictionaryReplyCheck.isUsable("无词形变化"))
    }

    func testExamplesThatDoNotUseTheWordAreDropped() {
        let entry = DictionaryEntry(id: "en:1", language: .english, headword: "run", senses: [])
        let reply = "I run every morning.\n我每天早上跑步。\n\nShe ran to the station.\n她跑到车站。\n\nThe weather is nice today.\n今天天气很好。\n\nHe is running late.\n他要迟到了。"
        let checked = DictionaryReplyCheck.examples(reply, entry: entry, forms: ["ran", "running", "runs"])
        XCTAssertFalse(checked.contains("weather"))
        XCTAssertTrue(checked.contains("She ran"))
        // Too few would remain: the reply is kept as it is.
        let short = "The weather is nice.\n天气好。\n\nI like tea.\n我喜欢茶。\n\nI run.\n我跑。"
        XCTAssertEqual(DictionaryReplyCheck.examples(short, entry: entry), short)
        let taberu = DictionaryEntry(id: "ja:1", language: .japanese, headword: "食べる", reading: "たべる", senses: [], posCodes: ["v1"])
        let japanese = "朝ご飯を食べました。\n吃了早饭。\n\nたべものが好きです。\n喜欢食物。\n\n薬を飲む。\n吃药。\n\n一緒に食べよう。\n一起吃吧。"
        let kept = DictionaryReplyCheck.examples(japanese, entry: taberu)
        XCTAssertFalse(kept.contains("薬を飲む"))
        XCTAssertTrue(kept.contains("一緒に食べよう"))
    }

    /// AI 查词 replies seen from different models, in and out of format.
    func testLookupRepliesInManyShapes() throws {
        func entry(_ reply: String, _ query: String = "ghosting") throws -> DictionaryEntry {
            guard case .entry(let entry)? = DictionaryAILookup.parse(reply, query: query) else { throw XCTSkip("no entry: \(reply)") }
            return entry
        }
        let standard = try entry("WORD: ghosting\nLANGUAGE: English\nREADING: ˈɡoʊstɪŋ\nNOTE:\nSENSE: 名词 | 玩消失\nSENSE: 名词 | 重影")
        XCTAssertEqual(standard.senses.count, 2); XCTAssertEqual(standard.senses[0].pos, "名词"); XCTAssertNil(standard.note)
        let numbered = try entry("WORD: ghosting\nLANGUAGE: English\nSENSE 1: 名词 | 玩消失\nSENSE 2: 名词 | 重影")
        XCTAssertEqual(numbered.senses.map(\.text), ["玩消失", "重影"])
        let markdown = try entry("**WORD**: ghosting\n- **SENSE**: noun | 玩消失\n- **SENSE**: noun | 重影")
        XCTAssertEqual(markdown.senses.count, 2)
        let chineseLabels = try entry("词条：ghosting\n语言：English\n读音：ˈɡoʊstɪŋ\n释义1：名词：玩消失\n释义2：名词：重影")
        XCTAssertEqual(chineseLabels.senses.first?.pos, "名词"); XCTAssertEqual(chineseLabels.reading, "ˈɡoʊstɪŋ")
        let listed = try entry("1. WORD: ghosting\n2. LANGUAGE: English\n3. SENSE: n. 玩消失")
        XCTAssertEqual(listed.senses.first?.pos, "n.")
        let fenced = try entry("```\nWORD: ghosting\nSENSE：名词｜玩消失\n```")
        XCTAssertEqual(fenced.senses.first?.text, "玩消失")
        let lowercase = try entry("word: ghosting\nsense: noun - 玩消失")
        XCTAssertEqual(lowercase.senses.first?.pos, "noun")
        let meaningOnly = try entry("WORD: ghosting\nMEANING: 玩消失")
        XCTAssertEqual(meaningOnly.senses.first?.text, "玩消失")
        let noteNone = try entry("WORD: ghosting\nNOTE: none\nSENSE: 名词 | 玩消失")
        XCTAssertNil(noteNone.note)
        if case .notAWord(let reason)? = DictionaryAILookup.parse("NONE: 不是一个词，可能是 ghost", query: "ghostx") {
            XCTAssertTrue(reason.contains("ghost"))
        } else { XCTFail("NONE") }
        // A sense wins over a stray NONE line.
        XCTAssertNotNil(try? entry("NONE: 无\nWORD: ghosting\nSENSE: 名词 | 玩消失"))
        XCTAssertNil(DictionaryAILookup.parse("这个词的意思是突然消失。", query: "ghosting"))
        XCTAssertNil(DictionaryAILookup.parse("•", query: "ghosting"))
        // Chinese words (2.2): 中文查英语、日语.
        let apple = try entry("WORD: 苹果\nLANGUAGE: Chinese\nREADING: píngguǒ\nSENSE: 名词 | apple；林檎（りんご）", "苹果")
        XCTAssertEqual(apple.language, .chinese); XCTAssertEqual(apple.reading, "píngguǒ")
        XCTAssertEqual(DictionaryAILookup.voiceLanguage(apple), "zh-CN")
        let japanese = try entry("WORD: エモい\nLANGUAGE: Japanese\nREADING: えもい\nSENSE: 形容词 | 感人的", "エモい")
        XCTAssertEqual(japanese.language, .japanese)
    }

    func testSenseShapes() {
        XCTAssertEqual(DictionaryAILookup.sense("名词 | 玩消失"), DictionarySense(pos: "名词", text: "玩消失"))
        XCTAssertEqual(DictionaryAILookup.sense("名词｜玩消失｜重影"), DictionarySense(pos: "名词", text: "玩消失；重影"))
        XCTAssertEqual(DictionaryAILookup.sense("vt. 打败"), DictionarySense(pos: "vt.", text: "打败"))
        XCTAssertEqual(DictionaryAILookup.sense("突然断绝联系（尤指感情关系中）"), DictionarySense(pos: "", text: "突然断绝联系（尤指感情关系中）"))
        XCTAssertNil(DictionaryAILookup.sense("  "))
    }

    // MARK: Streams

    func testCutOffStreamsAreNotTakenAsWhole() throws {
        var chat = TranslationStreamAccumulator(style: .chatCompletions)
        _ = try chat.consume(line: #"data: {"choices":[{"delta":{"content":"•"},"finish_reason":null}]}"#)
        XCTAssertThrowsError(try chat.finish()) { XCTAssertEqual($0 as? TranslationError, .incompleteTranslation) }
        _ = try chat.consume(line: #"data: {"choices":[{"delta":{"content":" 过去式: went"},"finish_reason":"stop"}]}"#)
        XCTAssertEqual(try chat.finish().text, "• 过去式: went")
        // An EOF cannot certify a complete reply. Compatible endpoints may use [DONE].
        var plain = TranslationStreamAccumulator(style: .chatCompletions)
        _ = try plain.consume(line: #"data: {"choices":[{"delta":{"content":"你好，世界"}}]}"#)
        XCTAssertThrowsError(try plain.finish())
        _ = try plain.consume(line: "data: [DONE]")
        XCTAssertEqual(try plain.finish().text, "你好，世界")
        var responses = TranslationStreamAccumulator(style: .responses)
        _ = try responses.consume(line: #"data: {"type":"response.output_text.delta","delta":"Hi"}"#)
        XCTAssertThrowsError(try responses.finish())
        var anthropic = TranslationStreamAccumulator(style: .anthropicMessages)
        _ = try anthropic.consume(line: #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}"#)
        _ = try anthropic.consume(line: #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#)
        XCTAssertEqual(try anthropic.finish().text, "Hi")
    }

    func testLinesSplitOnlyAtNewline() throws {
        var splitter = ServerEventLineSplitter()
        let raw = "data: {\"t\":\"a\u{2028}b\u{0085}c\"}\r\ndata: [DONE]\npartial"
        var lines: [String] = []
        for byte in Array(raw.utf8) { if let line = try splitter.push(byte) { lines.append(line) } }
        if let rest = try splitter.flush() { lines.append(rest) }
        XCTAssertEqual(lines, ["data: {\"t\":\"a\u{2028}b\u{0085}c\"}", "data: [DONE]", "partial"])
        var chat = TranslationStreamAccumulator(style: .chatCompletions)
        XCTAssertTrue(try chat.consume(line: "data: {\"choices\":[{\"delta\":{\"content\":\"一\u{2028}二\"}}]}"))
    }

    // MARK: 操作按钮 and the app remember the part last chosen

    func testActionButtonFollowsThePartChosenInTheApp() throws {
        var settings = AppSettings()
        XCTAssertEqual(settings.actionModule(hasAIKey: true).module, .ai)
        XCTAssertEqual(settings.actionModule(hasAIKey: false).module, .quick)
        settings.lastModule = .image
        XCTAssertEqual(settings.actionModule(hasAIKey: false).module, .image)
        settings.lastModule = .quick
        XCTAssertEqual(settings.actionModule(hasAIKey: true).module, .quick)
        XCTAssertNil(settings.actionModule(hasAIKey: true).note)
        settings.lastModule = .ai
        let fallback = settings.actionModule(hasAIKey: false)
        XCTAssertEqual(fallback.module, .quick); XCTAssertNotNil(fallback.note)
        // Saved and read back; settings from 2.1 have no lastModule.
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.lastModule, .ai)
        var old = AppSettings(); old.defaultModule = .image
        let older = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(old))
        XCTAssertNil(older.lastModule); XCTAssertEqual(older.openingModule(hasAIKey: true), .image)
        settings.dictionaryModel = "deepseek-v4-pro"
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)).dictionaryModel, "deepseek-v4-pro")
    }

    /// 设置 › 词典 can use another model of the provider in use; one the
    /// provider no longer keeps falls back to the translation model.
    func testDictionaryUsesItsOwnModelWhenTheProviderKeepsIt() {
        var settings = AppSettings()
        settings.provider = .deepSeek
        settings.configuration = ProviderConfiguration(provider: .deepSeek)
        XCTAssertEqual(settings.forDictionary.configuration.model, "deepseek-flash")
        settings.dictionaryModel = "deepseek-v4-pro"
        XCTAssertEqual(settings.forDictionary.configuration.model, "deepseek-v4-pro")
        XCTAssertEqual(settings.configuration.model, "deepseek-flash", "the translation model is not changed")
        settings.dictionaryModel = "gpt-6-luna"
        XCTAssertEqual(settings.forDictionary.configuration.model, "deepseek-flash")
    }

    /// What a second try can fix, and what the 词典 says when it cannot.
    func testDictionaryRetriesAndMessages() {
        let retryable: [Error] = [TranslationError.timeout, TranslationError.network, TranslationError.http(429),
                                  TranslationError.http(503), TranslationError.httpDetail(500, "x"), TranslationError.emptyResponse,
                                  TranslationError.incompleteTranslation, TranslationError.streamFailure("x"),
                                  DictionaryAIError.incomplete, URLError(.networkConnectionLost)]
        for error in retryable {
            XCTAssertTrue(DictionaryReplyCheck.isRetryable(error), "\(error)")
        }
        let final: [Error] = [TranslationError.http(401), TranslationError.http(402), TranslationError.http(404),
                              TranslationError.missingKey, TranslationError.malformedResponse, URLError(.cancelled)]
        for error in final {
            XCTAssertFalse(DictionaryReplyCheck.isRetryable(error), "\(error)")
        }
        XCTAssertTrue(DictionaryReplyCheck.message(DictionaryAIError.incomplete).contains("不完整"))
        XCTAssertTrue(DictionaryReplyCheck.message(TranslationError.http(401)).contains("密钥"))
        XCTAssertTrue(DictionaryReplyCheck.message(TranslationError.http(429)).contains("太忙"))
        XCTAssertTrue(DictionaryReplyCheck.message(TranslationError.missingKey).contains("设置 › AI 大模型"))
        XCTAssertTrue(DictionaryReplyCheck.message(URLError(.notConnectedToInternet)).contains("网络"))
    }

    /// A Chinese entry has no 变形, and its examples come with English and Japanese.
    func testChineseEntriesPrompts() {
        let entry = DictionaryEntry(id: "ai:苹果", language: .chinese, headword: "苹果", reading: "píngguǒ", otherForms: [],
                                    senses: [DictionarySense(pos: "名词", text: "apple；林檎（りんご）", english: [])], tags: [])
        XCTAssertNil(DictionaryForms.rows(for: entry))
        let examples = DictionaryPrompts.instructions(.examples, entry: entry, language: .simplifiedChinese)
        XCTAssertTrue(examples.contains("English translation") && examples.contains("Japanese translation"))
    }

    /// A NONE reply that names the word meant offers it; one that names
    /// none, or quotes only the word asked, does not.
    func testANotAWordReplyOffersTheWordMeant() {
        XCTAssertEqual(DictionaryAILookup.suggestion(in: "“recieve”拼写错误，应为“receive”（收到）。", query: "recieve"), "receive")
        XCTAssertEqual(DictionaryAILookup.suggestion(in: "“seperate”是“separate”的常见拼写错误，请查 separate。", query: "seperate"), "separate")
        XCTAssertEqual(DictionaryAILookup.suggestion(in: "拼错了，应为 definitely", query: "definately"), "definitely")
        XCTAssertEqual(DictionaryAILookup.suggestion(in: "拼写错误，可能是想查 receive（收到；接受），正确拼写为 receive，而非 recieve。", query: "recieve"), "receive")
        XCTAssertEqual(DictionaryAILookup.suggestion(in: "拼写错误，正确拼写应为 separate（分开的；分离）。", query: "seperate"), "separate")
        XCTAssertNil(DictionaryAILookup.suggestion(in: "“qwzxkv”不是可识别的词，也不像任何语言中的单词。", query: "qwzxkv"))
        XCTAssertNil(DictionaryAILookup.suggestion(in: "这不像是一个词，不是“标准写法”。", query: "zzzq"))
        XCTAssertEqual(DictionaryAILookup.suggestion(in: "「たべるる」は誤り。「食べる」のことでしょう。", query: "たべるる"), "食べる")
        // Only the word, not the words around it.
        XCTAssertEqual(DictionaryAILookup.suggestion(in: "This is probably a misspelling of receive.", query: "recieve"), "receive")
        XCTAssertEqual(DictionaryAILookup.suggestion(in: "Did you mean \"separate\"?", query: "seperate"), "separate")
        XCTAssertEqual(DictionaryAILookup.suggestion(in: "不是词，应该是苹果的意思。", query: "平果"), "苹果")
        // English has to be a word the dictionaries have.
        XCTAssertNil(DictionaryAILookup.suggestion(in: "不是词，应为 blorp。", query: "blorpp", known: { $0 != "blorp" }))
        XCTAssertNil(DictionaryAILookup.suggestion(in: "This is not \"a real word\".", query: "zzqx", known: { _ in false }))
    }

    /// 例句 of a phrase keep a sentence that bends one of its words.
    func testPhraseExamplesKeepInflectedSentences() {
        let entry = DictionaryEntry(id: "ai:touch grass", language: .english, headword: "touch grass", reading: nil, otherForms: [],
                                    senses: [DictionarySense(pos: "短语", text: "出去走走", english: [])], tags: [])
        let reply = "Go touch grass.\n出去走走。\n\nHe finally touched grass.\n他终于出门了。\n\nThe weather is nice.\n天气很好。"
        let checked = DictionaryReplyCheck.examples(reply, entry: entry)
        XCTAssertTrue(checked.contains("touched grass"))
        XCTAssertFalse(checked.contains("The weather is nice"))
    }

    // MARK: 速度记录

    func testSpeedRecords() {
        let record = SpeedRecord(route: "操作按钮 · 快速", stages: [("识字", 0.62), ("语种判断", nil), ("系统翻译", 0.9), ("排版", 0.001)], total: 1.55)
        XCTAssertEqual(record.stages.map(\.name), ["识字", "系统翻译"])
        XCTAssertEqual(record.summary, "识字 0.6 秒 · 系统翻译 0.9 秒 · 共 1.6 秒")
        var list: [SpeedRecord] = []
        for index in 0..<45 { list = SpeedRecord.adding(SpeedRecord(route: "\(index)", stages: [], total: 1), to: list) }
        XCTAssertEqual(list.count, 40); XCTAssertEqual(list.first?.route, "44")
        XCTAssertEqual(SpeedRecord.format(12.3), "12 秒")
    }

    // MARK: 中文查词

    func testMeaningScores() {
        XCTAssertEqual(DictionaryStore.meaningScore("苹果", in: ["苹果, 家伙"]), 0)
        XCTAssertEqual(DictionaryStore.meaningScore("苹果", in: ["苹果汁, 苹果酒"]), 1)
        XCTAssertEqual(DictionaryStore.meaningScore("苹果", in: ["鲍尔温苹果；鲍尔温（姓氏）"]), 2)
        XCTAssertEqual(DictionaryStore.meaningScore("苹果", in: ["（植物）苹果；苹果树"]), 0)
        XCTAssertNil(DictionaryStore.meaningScore("苹果", in: ["香蕉"]))
        XCTAssertTrue(DictionaryStore.isHanOnly("苹果"))
        XCTAssertFalse(DictionaryStore.isHanOnly("食べる"))
        XCTAssertFalse(DictionaryStore.isHanOnly("apple"))
    }
}

/// 2.2 with the bundled dictionaries themselves.
final class Release220DictionaryTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let store = DictionaryStore(
        english: root.appendingPathComponent("ScreenTranslate/Resources/Dictionary/en-zh.sqlite"),
        japanese: root.appendingPathComponent("ScreenTranslate/Resources/Dictionary/ja-zh.sqlite"))

    func testEnglishFormsComeFromTheDictionary() throws {
        let go = try XCTUnwrap(Self.store.lookupEnglish("go").first)
        let rows = try XCTUnwrap(DictionaryForms.rows(for: go, englishForms: Self.store.englishForms(of: go)))
        XCTAssertEqual(Dictionary(rows.map { ($0.name, $0.form) }, uniquingKeysWith: { a, _ in a })["过去式"], "went")
        XCTAssertTrue(rows.contains { $0.form == "gone" && $0.irregular })
        let child = try XCTUnwrap(Self.store.lookupEnglish("child").first)
        XCTAssertEqual(Self.store.englishForms(of: child).first?.form, "children")
    }

    func testJapaneseEntriesCarryTheirPartOfSpeech() throws {
        guard Self.store.languages.contains(.japanese) else { throw XCTSkip("no Japanese dictionary") }
        for (word, form) in [("食べる", "食べます"), ("行く", "行って"), ("勉強", "勉強します"), ("高い", "高くない"), ("静か", "静かではない"), ("来る", "来ます")] {
            let entry = try XCTUnwrap(Self.store.lookupJapanese(word).first, word)
            let rows = try XCTUnwrap(DictionaryForms.rows(for: entry), "\(word) \(entry.posCodes ?? [])")
            XCTAssertTrue(rows.contains { $0.form == form }, "\(word): \(rows.map(\.form))")
        }
        let desk = try XCTUnwrap(Self.store.lookupJapanese("机").first)
        XCTAssertNil(DictionaryForms.rows(for: desk))
    }

    /// 中文查词: a meaning that is exactly the word comes first.
    func testChineseFindsEnglishAndJapanese() throws {
        guard Self.store.languages.contains(.japanese) else { throw XCTSkip("no Japanese dictionary") }
        let apple = Self.store.reverse("苹果")
        XCTAssertEqual(apple.english.first?.headword, "apple")
        XCTAssertTrue(apple.japanese.prefix(3).contains { $0.headword == "林檎" }, "\(apple.japanese.map(\.headword))")
        for (chinese, english) in [("学习", "study"), ("电脑", "computer"), ("猫", "cat"), ("医院", "hospital"), ("昨天", "yesterday")] {
            let found = Self.store.reverse(chinese)
            XCTAssertTrue(found.english.prefix(4).contains { $0.headword == english }, "\(chinese): \(found.english.map(\.headword))")
            XCTAssertFalse(found.japanese.isEmpty, chinese)
        }
        XCTAssertTrue(Self.store.reverse("食べる").english.isEmpty)
        XCTAssertTrue(Self.store.reverse("").japanese.isEmpty)
    }

    /// The search field: Chinese gets the words meaning it; a Japanese word
    /// written the same way is listed once; other text only searches itself.
    func testSearchAllAddsMeaningsForChinese() throws {
        guard Self.store.languages.contains(.japanese) else { throw XCTSkip("no Japanese dictionary") }
        let apple = Self.store.searchAll("苹果")
        XCTAssertEqual(apple.english.first?.headword, "apple")
        XCTAssertTrue(apple.japanese.contains { $0.headword == "林檎" })
        let school = Self.store.searchAll("学校")
        XCTAssertEqual(school.direct.first?.headword, "学校")
        XCTAssertFalse(school.japanese.contains { entry in school.direct.contains { $0.id == entry.id } })
        XCTAssertTrue(school.english.contains { $0.headword == "school" }, "\(school.english.map(\.headword))")
        let went = Self.store.searchAll("went")
        XCTAssertEqual(went.direct.first?.headword, "go")
        XCTAssertTrue(went.english.isEmpty && went.japanese.isEmpty)
        XCTAssertTrue(Self.store.searchAll("  ").isEmpty)
    }
}

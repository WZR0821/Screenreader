import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 2.0: three parts (快速, AI, 识图), more languages that can be switched on,
/// and naming a language 读屏 does not translate instead of sending it off.
final class Release200Tests: XCTestCase {
    // MARK: Settings

    func testSettingsFromBeforeTwoPointZeroBecomeTheNewParts() throws {
        func decode(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }
        let system = try decode(#"{"mode":"quick","translationService":"system"}"#)
        XCTAssertEqual(system.defaultModule, .quick)
        XCTAssertEqual(system.translationService, .api, "the AI part always uses the API")
        let overlay = try decode(#"{"mode":"quick","translationService":"api","imageOverlay":true}"#)
        XCTAssertEqual(overlay.defaultModule, .image)
        XCTAssertTrue(overlay.imageOverlay, "the 读屏全文 window keeps showing the overlay")
        let professional = try decode(#"{"mode":"professional","translationService":"api"}"#)
        XCTAssertEqual(professional.defaultModule, .automatic)
        XCTAssertEqual(professional.aiLayout, .detailed)
        let quick = try decode(#"{"mode":"quick","translationService":"api"}"#)
        XCTAssertEqual(quick.aiLayout, .automatic)
        XCTAssertEqual(quick.enabledLanguages, TargetLanguage.defaultEnabled)
        // Saved by 2.0: no migration on the way back in.
        var value = AppSettings(); value.defaultModule = .ai; value.aiLayout = .concise; value.imageEngine = .system
        value.visualProofread = false
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(value)), value)
    }

    func testANewSourceLanguageIsInvisibleToOlderVersions() throws {
        var value = AppSettings()
        value.enabledLanguages = [.simplifiedChinese, .english, .japanese, .korean]
        value.source = .korean
        let data = try JSONEncoder().encode(value)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["source"] as? String, "auto", "1.x drops every setting on a source it does not know")
        XCTAssertEqual(json["sourceLanguage"] as? String, "ko")
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data).source, .korean)
        // Versions before 2.0 read the target as a string and fall back to Chinese.
        value.target = .french
        let target = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])["target"] as? String
        XCTAssertFalse(["简体中文", "English", "日本語"].contains { $0 == target })
    }

    func testEnabledLanguagesKeepTwoAndTheOnesInUse() {
        XCTAssertEqual(AppSettings.normalizedLanguages([.korean]), [.simplifiedChinese, .korean])
        XCTAssertEqual(AppSettings.normalizedLanguages([.german, .french, .german], keeping: [.russian]), [.french, .german, .russian])
        var value = AppSettings()
        value.enabledLanguages = [.english, .korean]
        value.target = .simplifiedChinese; value.source = .japanese
        value.normalizePreferences()
        XCTAssertEqual(value.enabledLanguages, [.simplifiedChinese, .english, .japanese, .korean])
        XCTAssertEqual(value.languagePriority, [.simplifiedChinese, .japanese, .english, .korean])
    }

    func testPriorityFollowsTheEnabledLanguages() {
        XCTAssertEqual(AppSettings.normalizedPriority([.english]), [.english, .simplifiedChinese, .japanese])
        XCTAssertEqual(AppSettings.normalizedPriority([.korean, .english], enabled: [.simplifiedChinese, .english, .korean]),
                       [.korean, .english, .simplifiedChinese])
        var value = AppSettings()
        value.enabledLanguages = [.simplifiedChinese, .english, .korean]
        value.languagePriority = [.korean, .simplifiedChinese, .english]
        value.normalizePreferences()
        XCTAssertEqual(value.fallbackTarget(for: .korean), .simplifiedChinese)
        // Korean text with Korean selected goes to the next language in the order.
        value.target = .korean
        let resolution = value.resolvingTarget(for: "오늘 회의는 오후 세 시에 시작합니다. 자료를 미리 확인해 주세요.", origin: .keyboard)
        XCTAssertTrue(resolution.switched)
        XCTAssertEqual(resolution.settings.target, .simplifiedChinese)
        XCTAssertEqual(resolution.settings.source, .korean)
    }

    func testDefaultModuleOpensOnAIOnlyWhenAModelIsSetUp() {
        XCTAssertEqual(DefaultModule.automatic.resolved(hasAIKey: true), .ai)
        XCTAssertEqual(DefaultModule.automatic.resolved(hasAIKey: false), .quick)
        XCTAssertEqual(DefaultModule.image.resolved(hasAIKey: false), .image)
    }

    func testResultsSayWhichPartMadeThem() {
        var result = TranslationResult(original: "a", translated: "b", sourceLanguages: "英语", target: "中文", engine: "系统翻译", elapsed: 0)
        result.mode = .quick
        XCTAssertEqual(result.displayMode, "快速", "1.x system translations")
        result.engine = "DeepSeek · deepseek-flash"
        XCTAssertEqual(result.displayMode, "AI · 简洁")
        result.mode = .professional
        XCTAssertEqual(result.displayMode, "AI · 精细")
        result.module = .image
        XCTAssertEqual(result.displayMode, "识图")
    }

    // MARK: Languages

    func testRecognitionAddsOnlyTheLanguagesSwitchedOn() {
        XCTAssertEqual(SourceLanguage.automatic.recognitionLanguages, ["ja-JP", "en-US", "zh-Hans", "zh-Hant"])
        XCTAssertEqual(SourceLanguage.automatic.recognitionLanguages(enabled: [.simplifiedChinese, .english, .korean, .russian]),
                       ["ja-JP", "en-US", "zh-Hans", "zh-Hant", "ko-KR", "ru-RU"])
        XCTAssertEqual(SourceLanguage.korean.recognitionLanguages(enabled: []), ["ko-KR", "en-US"])
        for language in TargetLanguage.allCases {
            XCTAssertEqual(SourceLanguage(target: language).targetLanguage, language)
            XCTAssertFalse(VisualReadingLayout.headings(for: language).text.isEmpty)
        }
    }

    func testIdentificationNamesClearLanguagesOnly() {
        func identify(_ text: String, _ origin: LanguageGuess.Origin = .keyboard) -> LanguageIdentification.Result? {
            LanguageIdentification.identify(text, origin: origin)
        }
        XCTAssertEqual(identify("안녕하세요. 오늘 날씨가 정말 좋네요. 같이 산책할까요?"), .supported(.korean))
        XCTAssertEqual(identify("Bonjour, je voudrais réserver une table pour deux personnes ce soir."), .supported(.french))
        XCTAssertEqual(identify("Guten Morgen, wir haben heute leider keine freien Zimmer mehr."), .supported(.german))
        XCTAssertEqual(identify("Hola, ¿a qué hora abre la tienda mañana por la mañana?"), .supported(.spanish))
        XCTAssertEqual(identify("Здравствуйте! Поезд прибывает на станцию в десять часов утра."), .supported(.russian))
        XCTAssertEqual(identify("The train to the airport leaves every fifteen minutes from platform two."), .supported(.english))
        XCTAssertEqual(identify("明日の会議は午後三時から始まります。資料を確認してください。"), .supported(.japanese))
        XCTAssertEqual(identify("明天的会议下午三点开始，请提前确认资料。"), .supported(.simplifiedChinese))
        XCTAssertEqual(identify("明天的會議下午三點開始，請提前確認資料與議程。"), .supported(.traditionalChinese))
        let italian = identify("Buongiorno, vorrei prenotare un tavolo per due persone per questa sera alle otto.")
        XCTAssertEqual(italian, .unsupported("it"))
        XCTAssertEqual(italian?.name, "意大利语")
        XCTAssertEqual(identify("สวัสดีครับ วันนี้อากาศดีมาก เราไปเดินเล่นกันไหม")?.name, "泰语")
        // Too little to go on, or two languages in equal measure.
        XCTAssertNil(identify("OK"))
        XCTAssertNil(identify("iPhone 16 Pro"))
        XCTAssertNil(identify("Bonjour 你好世界今天天气很好我们一起去公园散步吧 Bonjour monsieur madame"))
    }

    func testAScreenshotGoesByItsMainText() {
        // The phone's own short labels in Chinese around an Italian article.
        let screen = """
        返回
        分享
        Il treno regionale per Firenze è in ritardo di circa venti minuti a causa di un guasto tecnico.
        I passeggeri sono pregati di attendere sul binario tre e di seguire gli annunci.
        已读
        """
        XCTAssertEqual(LanguageIdentification.identify(screen, origin: .external), .unsupported("it"))
    }

    func testAILayoutKeepsStructureAndSendsChatsConcise() {
        XCTAssertEqual(AILayoutChooser.mode(for: .automatic, text: "好的，明天见！", blocks: nil), .quick)
        let menu = "Coffee 450円\nTea 400円\nCake 600円"
        XCTAssertEqual(AILayoutChooser.mode(for: .automatic, text: menu, blocks: nil), .professional)
        XCTAssertEqual(AILayoutChooser.mode(for: .concise, text: menu, blocks: nil), .quick)
        XCTAssertEqual(AILayoutChooser.mode(for: .detailed, text: "hi", blocks: nil), .professional)
        let table = [ReadingBlock(id: 1, text: "Item\tPrice", kind: .tableHeader), ReadingBlock(id: 2, text: "Tea\t300", kind: .tableRow)]
        XCTAssertEqual(AILayoutChooser.mode(for: .automatic, text: "", blocks: table), .professional)
        let chat = [ReadingBlock(id: 1, text: "お疲れさまです！明日の打ち合わせ、10時からで大丈夫ですか？"),
                    ReadingBlock(id: 2, text: "はい、大丈夫です。")]
        XCTAssertEqual(AILayoutChooser.mode(for: .automatic, text: "", blocks: chat), .quick)
    }

    func testOutputLanguageCheckCoversTheNewTargets() {
        let chinese = String(repeating: "这是一段没有按要求翻译成目标语言的中文回复。", count: 6)
        XCTAssertThrowsError(try APIClient.validateOutputLanguage(chinese, target: .korean))
        XCTAssertThrowsError(try APIClient.validateOutputLanguage(chinese, target: .russian))
        XCTAssertThrowsError(try APIClient.validateOutputLanguage(chinese + "。！", target: .french))
        XCTAssertNoThrow(try APIClient.validateOutputLanguage("오늘 회의는 오후 세 시에 시작합니다. 東京駅 앞에서 만나요.", target: .korean))
        XCTAssertNoThrow(try APIClient.validateOutputLanguage("Поезд прибывает в 10:00. iPhone 16 Pro", target: .russian))
        XCTAssertEqual(TranslationError.unsupportedLanguage("意大利语").localizedDescription.hasPrefix("识别到意大利语，暂不支持"), true)
        XCTAssertTrue(TranslationError.languageNotEnabled(.korean).localizedDescription.contains("设置 › 语言"))
    }

    func testAutomaticSourceStopsOnlyForLanguagesThatAreOffOrUnsupported() {
        let enabled = TargetLanguage.defaultEnabled
        XCTAssertThrowsError(try LanguageIdentification.check("오늘은 날씨가 정말 좋네요. 같이 산책하러 갈까요?", origin: .keyboard, enabled: enabled)) {
            XCTAssertEqual(($0 as? TranslationError)?.disabledLanguage, .korean)
        }
        XCTAssertNoThrow(try LanguageIdentification.check("오늘은 날씨가 정말 좋네요. 같이 산책하러 갈까요?", origin: .keyboard,
                                                          enabled: enabled + [.korean]))
        XCTAssertThrowsError(try LanguageIdentification.check("วันนี้อากาศดีมาก เราไปเดินเล่นกันไหม", origin: .keyboard, enabled: enabled)) {
            XCTAssertEqual(($0 as? TranslationError)?.isLanguageNotice, true)
            XCTAssertNil(($0 as? TranslationError)?.disabledLanguage)
        }
        // Traditional Chinese text goes through when simplified Chinese is on.
        XCTAssertNoThrow(try LanguageIdentification.check("這個問題我們應該怎麼處理？請儘快回覆。", origin: .keyboard, enabled: enabled))
        // Too short to tell: translated as selected.
        XCTAssertNoThrow(try LanguageIdentification.check("ok", origin: .keyboard, enabled: enabled))
    }

    func testASecondLookOnlyWhenTheFirstReadingWasPoor() {
        let enabled = TargetLanguage.defaultEnabled
        XCTAssertTrue(LanguageIdentification.shouldProbe("ab", lowConfidence: false, enabled: enabled))
        XCTAssertTrue(LanguageIdentification.shouldProbe("A long and clear English sentence.", lowConfidence: true, enabled: enabled))
        XCTAssertFalse(LanguageIdentification.shouldProbe("A long and clear English sentence.", lowConfidence: false, enabled: enabled))
        XCTAssertFalse(LanguageIdentification.shouldProbe("ab", lowConfidence: true, enabled: TargetLanguage.allCases))
    }

    func testQuickGuessesASourceForShortText() {
        let enabled = TargetLanguage.defaultEnabled
        XCTAssertEqual(LanguageIdentification.quickSource("hello", enabled: enabled), .english)
        XCTAssertEqual(LanguageIdentification.quickSource("ありがとう", enabled: enabled), .japanese)
        XCTAssertEqual(LanguageIdentification.quickSource("你好", enabled: enabled), .simplifiedChinese)
        XCTAssertEqual(LanguageIdentification.quickSource("안녕", enabled: enabled), .korean)
        XCTAssertNil(LanguageIdentification.quickSource("12345", enabled: enabled))
    }

    func testAILayoutIsChosenPerRequest() {
        var settings = AppSettings(); settings.aiLayout = .automatic
        XCTAssertEqual(settings.forAI(text: "Thanks, see you tomorrow!", blocks: nil).mode, .quick)
        XCTAssertEqual(settings.forAI(text: "Coffee ¥450\nTea ¥400\nCake ¥600", blocks: nil).mode, .professional)
        settings.aiLayout = .detailed
        XCTAssertEqual(settings.forAI(text: "Thanks!", blocks: nil).mode, .professional)
        settings.mode = .visual
        XCTAssertEqual(settings.forAI(text: "Thanks!", blocks: nil).mode, .visual, "看图讲解 stays as asked")
    }

    func testProofreadingAcceptsSmallFixesOnly() {
        let lines = ["税込価格 1,100円", "ドリンク（必須選択）", "Coffee 450 yen"]
        XCTAssertTrue(OCRProofreading.input(lines).hasPrefix("0\t税込価格"))
        let reply = """
        0\t税込価格 1,100円
        1\tドリンク（必須選択）です。これは完全に違う長い文章になっています
        2\tCoffee 450 yen.
        7\tnothing
        """
        let fixes = OCRProofreading.corrections(reply, lines: lines)
        XCTAssertEqual(fixes, [2: "Coffee 450 yen."], "unchanged, rewritten and unknown lines are ignored")
        XCTAssertTrue(OCRProofreading.corrections("NONE", lines: lines).isEmpty)
        XCTAssertEqual(OCRProofreading.corrections("1: ドリンク（必須選択)", lines: lines), [1: "ドリンク（必須選択)"])
        XCTAssertFalse(OCRProofreading.canCheck(Array(repeating: "x", count: 200)))
    }
}

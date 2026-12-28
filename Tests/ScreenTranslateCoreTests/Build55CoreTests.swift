import XCTest
#if canImport(ScreenTranslate)
@testable import ScreenTranslate
#else
@testable import ScreenTranslateCore
#endif

// The former early-request window is a reference for the timing tests only.
// Compare it with the style the view actually requests during that window.
private extension TranslationTransitionState {
    func shouldPrepareDarkTabBar(isTextBusy: Bool, reduceMotion: Bool) -> Bool {
        isTextBusy && !reduceMotion && stageWordsGate.startedAt != nil && !showStageWords && !aiSweepTriggeredForJob
    }
}

final class Build55CoreTests: XCTestCase {

    // MARK: - 1. Theme colour & automatic upper-half darkening

    func testBlueThemeUpdatedToDeepBlueKeepingRawValue() throws {
        XCTAssertEqual(AccentTheme.blue.rawValue, "blue")
        XCTAssertEqual(AccentTheme.blue.title, "深蓝")
        XCTAssertEqual(AccentTheme.blue.color, .hex(0x294A63))

        // Legacy saved settings with "blue" decode directly into 深蓝.
        let legacy = Data(#"{"accentTheme":"blue"}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacy)
        XCTAssertEqual(decoded.accentTheme, .blue)
    }

    func testUpperSurfaceGuaranteesSecondaryContrastAcrossAllThemesAndBrightCustomColors() {
        let presets = AccentTheme.allCases.map(\.color)
        let brightCustoms: [ThemeRGB] = [
            .hex(0xFFFFFF), .hex(0xFFEE00), .hex(0x00FF00),
            .hex(0xFF99CC), .hex(0x66FFFF), .hex(0xFFAA33), .hex(0x000000)
        ]
        for color in presets + brightCustoms {
            let darkened = color.upperSurface
            XCTAssertGreaterThanOrEqual(darkened.upperSecondaryContrast, 4.5,
                "Secondary 70% #F6F2EA text must have >= 4.5 contrast on darkened surface")
        }
        // Deep blue and graphite already pass 4.5 and should stay exact.
        XCTAssertEqual(AccentTheme.blue.color.upperSurface, .hex(0x294A63))
        XCTAssertEqual(AccentTheme.graphite.color.upperSurface, .hex(0x343432))
        // Terracotta and olive must darken beyond their raw colour to meet 4.5.
        XCTAssertLessThan(AccentTheme.terracotta.color.upperSecondaryContrast, 4.5)
        XCTAssertGreaterThanOrEqual(AccentTheme.terracotta.color.upperSurface.upperSecondaryContrast, 4.5)
        XCTAssertLessThan(AccentTheme.olive.color.upperSecondaryContrast, 4.5)
        XCTAssertGreaterThanOrEqual(AccentTheme.olive.color.upperSurface.upperSecondaryContrast, 4.5)
    }

    // MARK: - 2. WordPairs: parsing, fallback without AI, sentences, and long-text scoping

    func testWordPairsParsesAIResponseAcrossLanguagesAndDiscontinuousSpans() {
        let source = "本日はご来店いただき、誠にありがとうございます。年末年始は12月31日から1月3日まで休業いたします。"
        let target = "感谢您今日光临本店。年末年始期间，12月31日至1月3日休息。"
        let reply = """
        本日は=今日
        ご来店いただき=光临本店
        誠にありがとうございます=感谢您
        年末年始＝年末年始
        12月31日=12月31日
        1月3日=1月3日
        休業いたします=休息
        不存在的词=不存在
        """
        let pairs = WordPairs(reply: reply, source: source, target: target)
        XCTAssertEqual(pairs.groups.count, 7)

        let nsSource = source as NSString
        let nsTarget = target as NSString
        let closedRange = nsSource.range(of: "休業いたします")
        let hit = pairs.group(at: closedRange.location + 1, on: .source)
        XCTAssertNotNil(hit)
        let targetText = hit!.target.map { nsTarget.substring(with: NSRange($0)) }.joined()
        XCTAssertEqual(targetText, "休息")

        // Tap from the target side resolves back to source.
        let restRange = nsTarget.range(of: "休息")
        let reverseHit = pairs.group(at: restRange.location, on: .target)
        XCTAssertEqual(reverseHit, hit)

        // Particle 「から」 has no individual group.
        let karaRange = nsSource.range(of: "から")
        XCTAssertNil(pairs.group(at: karaRange.location, on: .source))
    }

    func testWordPairsWithoutAIPairsNumbersDatesAndAlikeWords() {
        let source = "年末年始は12月31日から1月3日まで。料金は2,900円、9:30開始、圖書館とiPhoneで受付。"
        let target = "年末年始期间12月31日至1月3日。费用2,900日元，9:30开始，图书馆和iPhone办理。"
        let pairs = WordPairs(alikeIn: source, and: target)
        let nsSource = source as NSString
        let nsTarget = target as NSString

        let matchedSource = pairs.groups.map { $0.source.map { nsSource.substring(with: NSRange($0)) }.joined() }
        let matchedTarget = pairs.groups.map { $0.target.map { nsTarget.substring(with: NSRange($0)) }.joined() }

        XCTAssertTrue(matchedSource.contains("年末年始"))
        XCTAssertTrue(matchedSource.contains("12月31日"))
        XCTAssertTrue(matchedSource.contains("1月3日"))
        XCTAssertTrue(matchedSource.contains("2,900"))
        XCTAssertTrue(matchedSource.contains("9:30"))
        XCTAssertTrue(matchedSource.contains("圖書館"))
        XCTAssertTrue(matchedTarget.contains("图书馆"))
        XCTAssertTrue(matchedSource.contains("iPhone"))
        XCTAssertTrue(matchedTarget.contains("iPhone"))
    }

    func testWordPairsWithoutAIDoesNotFalseMatchSingleKanji() {
        let source = "日本の本を買いました。"
        let target = "买了日本的书本。"
        let pairs = WordPairs(alikeIn: source, and: target)
        let nsSource = source as NSString
        let matched = pairs.groups.map { $0.source.map { nsSource.substring(with: NSRange($0)) }.joined() }
        XCTAssertTrue(matched.contains("日本"))
        XCTAssertFalse(matched.contains("本"), "Single kanji alone should not be auto-paired")
    }

    func testWordPairsLongTextScopeSlicesByMatchingLineOrSentence() {
        // Build multi-line texts longer than 500 UTF-16 units with equal line count.
        let sourceLines = (1...20).map { "Line \($0): Breakfast special number \($0) served fresh every morning." }
        let targetLines = (1...20).map { "第\($0)行：每天早晨新鲜现做的第\($0)号早餐特惠套餐，欢迎选购。" }
        let source = sourceLines.joined(separator: "\n")
        let target = targetLines.joined(separator: "\n")
        XCTAssertGreaterThan((source as NSString).length, 500)

        let line10Offset = (source as NSString).range(of: "Line 10:").location + 2
        let scope = WordPairs.scope(source: source, target: target, offset: line10Offset, on: .source)
        XCTAssertNotNil(scope)
        let sourceSlice = (source as NSString).substring(with: NSRange(scope!.source))
        let targetSlice = (target as NSString).substring(with: NSRange(scope!.target))
        XCTAssertTrue(sourceSlice.hasPrefix("Line 10:"))
        XCTAssertTrue(targetSlice.hasPrefix("第10行："))
        XCTAssertLessThanOrEqual(scope!.source.count, 500)

        // Verify `moved` maps slice offsets accurately back to the full text.
        let slicePairs = WordPairs(reply: "Breakfast=早餐", source: sourceSlice, target: targetSlice)
        let shifted = slicePairs.moved(source: scope!.source.lowerBound, target: scope!.target.lowerBound)
        let breakfastPos = (source as NSString).range(of: "Line 10: Breakfast").location + 9
        let group = shifted.group(at: breakfastPos, on: .source)
        XCTAssertNotNil(group)
        XCTAssertEqual((target as NSString).substring(with: NSRange(group!.target[0])), "早餐")
    }

    func testWordPairsSentencesHandlesDecimalsAndMultilingualPunctuation() {
        let text = "Version 2.0 is out. Pay 4.80 dollars! Are you ready?"
        let sentences = WordPairs.sentences(in: text)
        XCTAssertEqual(sentences.count, 3)

        let ja = "本日はご来店いただき、誠にありがとうございます。年末年始は休みます。"
        XCTAssertEqual(WordPairs.sentences(in: ja).count, 2)

        let ko = "오늘 매장을 찾아 주셔서 감사합니다. 내일은 쉽니다."
        XCTAssertEqual(WordPairs.sentences(in: ko).count, 2)
    }

    // MARK: - 3. Chinese reverse lookup summary picks the matching sense

    func testDictionaryEntrySummaryMatchingQueryPicksMatchingChineseGloss() {
        let reservation = DictionaryEntry(
            id: "en:reservation",
            language: .english,
            headword: "reservation",
            reading: "ˌrezəˈveɪʃən",
            senses: [
                DictionarySense(pos: "n.", text: "保留；保留意见；保留地"),
                DictionarySense(pos: "n.", text: "预约；预订")
            ]
        )
        // Without query: default summary stays first gloss.
        XCTAssertTrue(reservation.summary.contains("保留"))
        // With Chinese reverse query 「预约」: surfaces 「预约」 instead of 「保留」.
        XCTAssertEqual(reservation.summary(matching: "预约"), "预约")

        let booking = DictionaryEntry(
            id: "en:booking",
            language: .english,
            headword: "booking",
            reading: "ˈbʊkɪŋ",
            senses: [
                DictionarySense(pos: "n.", text: "记账；预约演出合同；预订座位")
            ]
        )
        XCTAssertEqual(booking.summary(matching: "预约"), "预约演出合同")
    }

    // MARK: - 4. SplitLineMetrics across 8 iPhone sizes & typography scaling

    func testSplitLinePositionsKeepEqualSourceAndTargetHeightsAcrossEightIPhones() {
        let phones: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("16ProMax", 956, 62, 83),
            ("15ProMax", 932, 59, 83),
            ("14Plus", 926, 47, 83),
            ("11", 896, 48, 83),
            ("16Pro", 874, 62, 83),
            ("15", 852, 59, 83),
            ("14", 844, 47, 83),
            ("13mini", 812, 50, 83)
        ]
        for (name, height, top, bottom) in phones {
            let lineY = SplitLineMetrics.translateY(height: height, topInset: top, bottomInset: bottom)
            let range = SplitLineMetrics.translateDragRange(height: height, topInset: top, bottomInset: bottom)
            XCTAssertTrue(range.contains(lineY), "\(name) lineY \(lineY) must stay in drag range \(range)")

            let topTextTop = SplitLineMetrics.headerTop(topInset: top) + 48
            let sourceHeight = lineY - 32 - topTextTop
            let bottomTextBottom = SplitLineMetrics.bottomActionTop(height: height, bottomInset: bottom) - 10
            let targetHeight = bottomTextBottom - (lineY + 72)
            XCTAssertEqual(sourceHeight, targetHeight, accuracy: 1.5, "\(name) source and target text heights should match")

            // Keyboard lifts the dividing line cleanly upward.
            let kbLineY = SplitLineMetrics.translateY(height: height, topInset: top, bottomInset: bottom, keyboardHeight: 310)
            XCTAssertLessThan(kbLineY, lineY, "\(name) keyboard must push line up")

            // Other screens stay ordered logically.
            let imageY = SplitLineMetrics.imageTopY(topInset: top)
            let dictY = SplitLineMetrics.dictionaryCollapsedY(topInset: top)
            let dictExpandedY = SplitLineMetrics.dictionaryExpandedY(topInset: top)
            let settingsY = SplitLineMetrics.settingsY(height: height, topInset: top)
            let compactY = SplitLineMetrics.compactHeaderY(topInset: top)
            XCTAssertLessThan(imageY, dictY)
            XCTAssertLessThan(dictY, dictExpandedY)
            XCTAssertGreaterThan(settingsY, dictY)
            XCTAssertGreaterThan(compactY, top)
        }
    }

    func testLandscapeTranslationKeepsBothTextViewsAboveActions() {
        for height: CGFloat in [375, 390, 402, 430, 440] {
            let bottom: CGFloat = 64
            let line = SplitLineMetrics.translateY(height: height, topInset: 0, bottomInset: bottom)
            let bounds = SplitLineMetrics.translateDragRange(height: height, topInset: 0, bottomInset: bottom)
            let actions = SplitLineMetrics.bottomActionTop(height: height, bottomInset: bottom)
            XCTAssertTrue(bounds.contains(line))
            for y in [bounds.lowerBound, line, bounds.upperBound] {
                let sourceTop = SplitLineMetrics.headerTop(topInset: 0) + 48
                let targetTop = y + SplitLineMetrics.targetTextOffsetBelowLine
                XCTAssertGreaterThanOrEqual(y - sourceTop, 44)
                XCTAssertGreaterThanOrEqual(actions - targetTop - 44, 10)
            }
            let editing = SplitLineMetrics.translateY(height: height, topInset: 0, bottomInset: bottom, keyboardHeight: 208)
            XCTAssertLessThan(editing, line)
        }
    }

    func testTranslationAdaptiveTypographyMatchesLengthTiers() {
        let short = String(repeating: "漢", count: 40)
        let medium = String(repeating: "漢", count: 120)
        let long = String(repeating: "漢", count: 220)

        XCTAssertEqual(SplitLineMetrics.translationTextMetrics(source: short, target: "短").fontSize, 26)
        XCTAssertEqual(SplitLineMetrics.translationTextMetrics(source: short, target: "短").lineHeight, 42)
        XCTAssertEqual(SplitLineMetrics.translationTextMetrics(source: medium, target: "短").fontSize, 22)
        XCTAssertEqual(SplitLineMetrics.translationTextMetrics(source: short, target: long).fontSize, 19)

        XCTAssertEqual(SplitLineMetrics.dictionaryHeadwordSize(for: "休業"), 46)
        XCTAssertEqual(SplitLineMetrics.dictionaryHeadwordSize(for: "reservation"), 35)
        XCTAssertEqual(SplitLineMetrics.dictionaryHeadwordSize(for: "internationalization"), 26)
    }

    // MARK: - 5. Round 2 QA E1: Number mismatch preserves whole-text translation with warning

    /// E1 / Round 3 1.1: 3-block Japanese power outage notice where 「1人暮らしの方」 translates to 「独居人士」
    /// (standalone 1 before 人 is naturally absorbed in translation). Whole-text translation (`strictNumbers: false`)
    /// keeps the translation with NO false warning, while default `strictNumbers: true` still throws `.incompleteLayout`.
    func testRound2E1JapaneseNoticeWithHitorigurashiPreservesTranslationAndWarnsBlock3() async throws {
        let source = """
        お知らせ

        1月5日（月）は午後1時から午後6時まで停電します。

        ご不明な点は管理室（内線203）までお問い合わせください。1人暮らしの方もご確認ください。
        """
        let layout = ProfessionalLayout(source)
        XCTAssertEqual(layout.blocks.count, 3)

        let reply12h = #"{"blocks":[{"id":1,"text":"通知"},{"id":2,"text":"1月5日（周一）下午1点至6点停电。"},{"id":3,"text":"如有疑问，请联系管理室（内线203）。独居人士也请确认。"}]}"#
        let blocks = try layout.restoreBlocks(reply12h, strictNumbers: false)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[0].text, "通知")
        XCTAssertNil(blocks[0].checkNumbers)
        XCTAssertNil(blocks[1].checkNumbers, "下午1点至6点 matches 午後1時から午後6時まで")
        XCTAssertNil(blocks[2].checkNumbers, "Standalone 1 in 1人暮らし -> 独居人士 must not produce a false warning")
        XCTAssertNil(ProfessionalLayout.numberMismatchWarning(for: blocks))

        // 24-hour translation of block 2 must also avoid a false warning.
        let reply24h = #"{"blocks":[{"id":1,"text":"通知"},{"id":2,"text":"1月5日（周一）13:00至18:00停电。"},{"id":3,"text":"如有疑问，请联系管理室（内线203）。独居人士也请确认。"}]}"#
        let blocks24h = try layout.restoreBlocks(reply24h, strictNumbers: false)
        XCTAssertNil(blocks24h[1].checkNumbers, "13:00至18:00 is equivalent to 午後1時から午後6時まで")
        XCTAssertNil(blocks24h[2].checkNumbers)
        XCTAssertNil(ProfessionalLayout.numberMismatchWarning(for: blocks24h))

        // Default strictNumbers == true preserves single-block review & legacy error behavior.
        XCTAssertThrowsError(try layout.restoreBlocks(reply12h)) { error in
            XCTAssertEqual(error as? TranslationError, .incompleteLayout)
        }

        // End-to-end APIClient path uses strictNumbers: false and emits no warning when translation is accurate.
        E1StubURLProtocol.setReply(reply24h)
        defer { E1StubURLProtocol.setReply(nil) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [E1StubURLProtocol.self]
        let client = APIClient(session: URLSession(configuration: config))
        var settings = AppSettings()
        settings.mode = .professional
        settings.target = .simplifiedChinese
        settings.provider = .custom
        settings.configuration.baseURL = "https://e1-test.invalid/v1"
        settings.configuration.model = "test-model"

        let output = try await client.translate(
            source,
            settings: settings,
            apiKey: "test-key",
            preserveBlocks: true
        )
        XCTAssertTrue(output.text.contains("独居人士"))
        XCTAssertEqual(output.blocks?.count, 3)
        XCTAssertNil(output.blocks?[2].checkNumbers)
        XCTAssertNil(output.warning)
    }

    // MARK: - 6. Round 3 Batch 1.1: Semantic number matching table

    func testRound3Batch11EquivalentNumbersNoFalseWarnings() {
        let shouldNotWarn: [(String, String)] = [
            // Dates & English months
            ("1月16日", "January 16"),
            ("1月16日", "Jan. 16"),
            ("1月16日", "16 January"),
            ("12月30日", "Dec. 30"),
            ("1月5日（月）", "Monday, January 5"),
            // Magnitudes & formatting
            ("10,000", "1万"),
            ("1.5 million", "150万"),
            ("150万", "1.5 million"),
            ("2亿", "200 million"),
            ("3万5000円", "35,000 yen"),
            ("5k", "5000"),
            ("3.50", "3.5"),
            ("1,100", "1100"),
            // Ordinals & number words
            ("第2杯", "second cup"),
            ("2人", "two people"),
            ("2nd floor", "二楼"),
            ("3rd", "第三"),
            ("1回目", "首次"),
            ("1回目", "第一次"),
            // Discounts & fractions
            ("20% off", "8折"),
            ("20%OFF", "八折"),
            ("10%OFF", "9折"),
            ("50%", "半价"),
            ("5割", "半額"),
            ("50%", "half price"),
            // Clock expressions
            ("12:30", "12点半"),
            ("12:30", "half past 12"),
            ("Open 1 to 6 p.m.", "13:00至18:00"),
            ("午後1時から6時", "13:00至18:00"),
            ("午前0時", "半夜12点"),
            ("午前0時", "midnight"),
            ("12 p.m.", "中午12点"),
            ("12 p.m.", "noon"),
            // Japanese imperial eras
            ("令和7年", "2025年"),
            ("平成30年", "2018年"),
            ("昭和64年", "1989年"),
            // Standalone 1 exemption
            ("1人暮らし", "独居"),
            ("1 person", "每人"),
            ("每人1张", "one"),
            ("每人1张", "a"),
            // English spelled-out numbers coverage
            ("12 eggs", "a dozen eggs"),
            ("25 people", "twenty-five people"),
            ("300", "three hundred"),
            ("4,000", "four thousand"),
            ("90%", "ninety percent"),
            ("11th", "eleventh"),
            ("0.5 cup", "half cup"),
            // Bidirectional month <-> N月 equivalence (must remain warning-free)
            ("1月5日", "January 5"),
            ("January 5", "1月5日"),
            ("Jan. 5", "1月5日"),
            ("1月5日", "Jan. 5"),
            ("一月5日", "January 5")
        ]
        for (source, translated) in shouldNotWarn {
            XCTAssertTrue(
                ProfessionalLayout.equivalentNumbersMatch(source: source, translated: translated),
                "Expected NO warning for \(source) -> \(translated)"
            )
        }
    }

    func testRound3Batch11RealMismatchesStillWarn() {
        let shouldWarn: [(String, String)] = [
            ("1,100 yen", "1,200日元"),
            ("Room 201", "房间202"),
            ("Gate 14", "41号"),
            ("$15", "50美元"),
            ("Take 2 pills", "服用药片"),
            ("5:30 p.m.", "16:30"),
            // Month mismatches (month "1" in English month names or N月 must never be omitted)
            ("January 5", "2月5日"),
            ("Jan. 5", "2月5日"),
            ("January 1", "2月1日"),
            ("January 1", "1月2日"),
            ("1月5日", "2月5日"),
            ("1月5日", "February 5"),
            ("一月5日", "2月5日"),
            ("May 5", "6月5日"),
            ("March 10", "4月10日"),
            // Protected standalone 1 cases (currency or %, 円, 元, 時, 時間, 点, 月, 日)
            ("$1", "免费"),
            ("1%", "免费"),
            ("1円", "免费"),
            ("1元", "免费"),
            ("1時間", "半小时"),
            ("1月16日", "February 16"),
            ("2月1日", "February 2"),
            ("1点", "两点"),
            // Ambiguous English word 'may' must not falsely satisfy 5
            ("Take 5 pills", "You may take pills"),
            // Wrong discount or era
            ("20% off", "7折"),
            ("令和7年", "2024年")
        ]
        for (source, translated) in shouldWarn {
            XCTAssertFalse(
                ProfessionalLayout.equivalentNumbersMatch(source: source, translated: translated),
                "Expected warning for \(source) -> \(translated)"
            )
        }
    }

    /// E1: Equivalent time formats (5:30 p.m. <-> 17:30) and Chinese numerals (under 6 <-> 六岁以下)
    /// must produce full translation with NO warning.
    func testRound2E1EquivalentTimeAndChineseNumeralsProduceNoWarning() throws {
        let source = """
        Doors open at 5:30 p.m.

        Children under 6 enter free.
        """
        let layout = ProfessionalLayout(source)
        let reply = #"{"blocks":[{"id":1,"text":"17:30开始入场。"},{"id":2,"text":"六岁以下儿童免费入场。"}]}"#
        let blocks = try layout.restoreBlocks(reply, strictNumbers: false)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0].text, "17:30开始入场。")
        XCTAssertEqual(blocks[1].text, "六岁以下儿童免费入场。")
        XCTAssertNil(blocks[0].checkNumbers)
        XCTAssertNil(blocks[1].checkNumbers)
        XCTAssertNil(ProfessionalLayout.numberMismatchWarning(for: blocks))
    }

    /// E1: A real price discrepancy (1,100 -> 1,200) keeps the translation and warns the user;
    /// multiple mismatching blocks format as 「第 2、5 段的数字和原文不完全一样，请核对。」.
    func testRound2E1PriceMismatchAndMultiBlockWarning() throws {
        let priceSource = "Lunch set: 1,100 yen."
        let priceLayout = ProfessionalLayout(priceSource)
        let priceReply = #"{"blocks":[{"id":1,"text":"午餐套餐：1,200日元。"}]}"#
        let priceBlocks = try priceLayout.restoreBlocks(priceReply, strictNumbers: false)
        XCTAssertEqual(priceBlocks.count, 1)
        XCTAssertEqual(priceBlocks[0].text, "午餐套餐：1,200日元。")
        XCTAssertEqual(priceBlocks[0].checkNumbers, true)
        XCTAssertEqual(ProfessionalLayout.numberMismatchWarning(for: priceBlocks), "第 1 段的数字和原文不完全一样，请核对。")

        let multiSource = "Title\n\nRoom 201\n\nNormal text\n\nFloor 4\n\nFee: 1,100 yen"
        let multiLayout = ProfessionalLayout(multiSource)
        let multiReply = #"{"blocks":[{"id":1,"text":"标题"},{"id":2,"text":"房间202"},{"id":3,"text":"普通段落"},{"id":4,"text":"4楼"},{"id":5,"text":"费用：1,200日元"}]}"#
        let multiBlocks = try multiLayout.restoreBlocks(multiReply, strictNumbers: false)
        XCTAssertEqual(multiBlocks.filter { $0.checkNumbers == true }.map(\.id), [2, 5])
        XCTAssertEqual(ProfessionalLayout.numberMismatchWarning(for: multiBlocks), "第 2、5 段的数字和原文不完全一样，请核对。")
    }

    /// E1: Structural errors (missing a block) must still throw `.incompleteLayout` even with `strictNumbers: false`.
    func testRound2E1MissingBlockStillThrowsIncompleteLayout() {
        let source = "First block\n\nSecond block\n\nThird block"
        let layout = ProfessionalLayout(source)
        let missingReply = #"{"blocks":[{"id":1,"text":"第一段"},{"id":2,"text":"第二段"}]}"#
        XCTAssertThrowsError(try layout.restoreBlocks(missingReply, strictNumbers: false)) { error in
            XCTAssertEqual(error as? TranslationError, .incompleteLayout)
        }
    }

    // MARK: - 7. Round 3 Batch 1.2: Dictionary exact/inflection match detection for AI row placement

    func testRound3Batch12DictionaryExactMatchDeterminesAILookupPlacement() {
        let rizzo = DictionaryEntry(
            id: "en:1",
            language: .english,
            headword: "Rizzo",
            reading: nil,
            senses: [DictionarySense(pos: "n.", text: "里佐（人名）")]
        )
        let onlyPrefix = DictionarySearchResults(direct: [rizzo])
        XCTAssertFalse(onlyPrefix.hasExactMatch(for: "rizz"), "Partial prefix hit Rizzo must hoist AI lookup for rizz")
        XCTAssertTrue(onlyPrefix.shouldHoistAILookup(for: "rizz"), "<= 2 non-exact hits hoist AI lookup to top")

        let twoPrefixes = DictionarySearchResults(direct: [
            rizzo,
            DictionaryEntry(id: "en:1b", language: .english, headword: "rizzle", reading: nil, senses: [])
        ])
        XCTAssertTrue(twoPrefixes.shouldHoistAILookup(for: "rizz"), "2 non-exact hits still hoist AI lookup to top")

        // Round 3 Batch 2 supplement: > 2 prefix hits (e.g. typing "reserv") keep AI lookup at bottom to avoid jumping.
        let manyPrefixes = DictionarySearchResults(direct: [
            DictionaryEntry(id: "en:r1", language: .english, headword: "reserve", reading: nil, senses: []),
            DictionaryEntry(id: "en:r2", language: .english, headword: "reservation", reading: nil, senses: []),
            DictionaryEntry(id: "en:r3", language: .english, headword: "reservoir", reading: nil, senses: [])
        ])
        XCTAssertFalse(manyPrefixes.hasExactMatch(for: "reserv"))
        XCTAssertFalse(manyPrefixes.shouldHoistAILookup(for: "reserv"), "> 2 prefix hits must keep AI lookup at bottom")

        let exactWord = DictionarySearchResults(direct: [rizzo])
        XCTAssertTrue(exactWord.hasExactMatch(for: "rizzo"), "Case-insensitive exact headword keeps AI lookup at bottom")
        XCTAssertFalse(exactWord.shouldHoistAILookup(for: "rizzo"), "Exact hit never hoists AI lookup")

        let inflected = DictionaryEntry(
            id: "en:2",
            language: .english,
            headword: "go",
            reading: "/ɡəʊ/",
            senses: [DictionarySense(pos: "v.", text: "去")],
            note: "went 是 go 的过去式"
        )
        XCTAssertTrue(DictionarySearchResults(direct: [inflected]).hasExactMatch(for: "went"), "Inflected form hit keeps AI lookup at bottom")

        let jpWord = DictionaryEntry(
            id: "ja:1",
            language: .japanese,
            headword: "休業",
            reading: "きゅうぎょう",
            otherForms: ["休业"],
            senses: [DictionarySense(pos: "名词", text: "停业")]
        )
        XCTAssertTrue(DictionarySearchResults(direct: [jpWord]).hasExactMatch(for: "きゅうぎょう"))
        XCTAssertTrue(DictionarySearchResults(direct: [jpWord]).hasExactMatch(for: "休业"))
        XCTAssertFalse(DictionarySearchResults(direct: [jpWord]).hasExactMatch(for: "きゅう"))

        let reverseHit = DictionaryEntry(
            id: "en:3",
            language: .english,
            headword: "reservation",
            reading: nil,
            senses: [DictionarySense(pos: "n.", text: "保留；预约")]
        )
        XCTAssertTrue(DictionarySearchResults(english: [reverseHit]).hasExactMatch(for: "预约"))
    }

    // MARK: - 8. Round 3 Batch 2: SplitPageHeader & LineControls metrics

    func testRound3Batch2HeaderAndControlMetricsOn430AndNarrowWidths() {
        let top430: CGFloat = 59
        XCTAssertEqual(SplitLineMetrics.bottomActionHeight, 58)
        XCTAssertEqual(SplitLineMetrics.dictionaryIdleY(topInset: top430), 236)
        XCTAssertEqual(SplitLineMetrics.dictionaryCollapsedY(topInset: top430), 177)
        XCTAssertEqual(SplitLineMetrics.readerExpandedY(topInset: top430), 232)
        XCTAssertEqual(SplitLineMetrics.subpageExpandedY(topInset: top430), 200)
        XCTAssertEqual(SplitLineMetrics.previewHeaderExpandedY(topInset: top430), 300)
        XCTAssertEqual(SplitLineMetrics.compactHeaderY(topInset: top430), 112)

        for width in [CGFloat(375), 390, 402, 430, 440] {
            let gap: CGFloat = width < 390 ? 6 : 8
            let iconW = SplitLineMetrics.bottomIconWidth(availableWidth: width, spacing: gap)
            XCTAssertLessThanOrEqual(iconW, 58)
            let primaryW = (width - 32) - iconW * 4 - gap * 4
            XCTAssertGreaterThanOrEqual(primaryW, 118, "Primary button must be >= 118pt wide on \(width)pt screen")
        }
    }

    // MARK: - 9. Round 3 Batch 3: WakeSlider (3.1), StageWords (3.2), History (3.3)

    func testRound3Batch31AppSettingsLegacyDecodingAndManualTranslationTextSize() throws {
        // Legacy settings JSON without `translationTextSize` must decode cleanly as nil (auto).
        let legacyJSON = #"{"target":"Simplified Chinese","mode":"quick","appearance":"system"}"#
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.translationTextSize, "Legacy settings without translationTextSize must stay automatic (nil)")

        // Manual sizes 16, 26, 40 round-trip cleanly and produce exact round(size * 1.6) line heights.
        for (size, expectedLH) in [(16.0, CGFloat(26)), (26.0, CGFloat(42)), (40.0, CGFloat(64))] {
            var s = AppSettings()
            s.translationTextSize = size
            let encoded = try JSONEncoder().encode(s)
            let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)
            XCTAssertEqual(decoded.translationTextSize, size)

            let m = SplitLineMetrics.translationTextMetrics(source: "Hello", target: "你好", manualSize: decoded.translationTextSize)
            XCTAssertEqual(m.fontSize, CGFloat(size))
            XCTAssertEqual(m.lineHeight, expectedLH)
        }

        // Out-of-bounds and non-finite sizes normalize safely.
        var clampedLow = AppSettings(); clampedLow.translationTextSize = 8
        clampedLow.normalizePreferences()
        XCTAssertEqual(clampedLow.translationTextSize, 16)

        var clampedHigh = AppSettings(); clampedHigh.translationTextSize = 72
        clampedHigh.normalizePreferences()
        XCTAssertEqual(clampedHigh.translationTextSize, 40)

        var nanSize = AppSettings(); nanSize.translationTextSize = .nan
        nanSize.normalizePreferences()
        XCTAssertNil(nanSize.translationTextSize)
    }

    func testRound3Batch31WakeSliderWaveDecayWithin045sAndHapticCallbacks() {
        var engine = WakeSliderWaveEngine(barCount: 37)
        let t0: TimeInterval = 100.0
        // Brisk swipe right across bars
        engine.registerDrag(normalizedPosition: 0.25, at: t0, overrideSpeedBarsPerSecond: 18)
        engine.registerDrag(normalizedPosition: 0.50, at: t0 + 0.02, overrideSpeedBarsPerSecond: 52)
        let activeBar = WakeSliderWaveEngine.barIndex(for: 28, in: 16...40, barCount: 37)

        // Trailing bars behind pointer lift above baseHeight (18) up to peakHeight (32)
        let trailIdx = max(0, activeBar - 1)
        let peakAtDrag = engine.height(forBar: trailIdx, activeBarIndex: activeBar, at: t0 + 0.02)
        XCTAssertGreaterThan(peakAtDrag, WakeSliderWaveEngine.baseHeight)
        XCTAssertLessThanOrEqual(peakAtDrag, WakeSliderWaveEngine.peakHeight)
        XCTAssertEqual(engine.height(forBar: activeBar, activeBarIndex: activeBar, at: t0 + 0.02), WakeSliderWaveEngine.peakHeight)
        XCTAssertTrue(engine.hasActiveWave(at: t0 + 0.20))

        // After 0.45s decay duration, EVERY non-active bar must settle completely back to baseHeight (18pt)
        let afterDecay = t0 + 0.02 + WakeSliderWaveEngine.decayDuration + 0.001
        XCTAssertFalse(engine.hasActiveWave(at: afterDecay), "Wave must stop within 0.45s so TimelineView pauses")
        for idx in 0..<engine.barCount where idx != activeBar {
            XCTAssertEqual(
                engine.height(forBar: idx, activeBarIndex: activeBar, at: afterDecay),
                WakeSliderWaveEngine.baseHeight,
                accuracy: 0.001,
                "Bar \(idx) must decay back to 18pt within 0.45s"
            )
        }

        // Stepping across discrete values fires `.step` per change and `.passedAuto` when crossing/landing on autoValue.
        XCTAssertEqual(WakeSliderWaveEngine.hapticsTriggered(from: 24, to: 25, autoValue: 26), [.step])
        XCTAssertEqual(WakeSliderWaveEngine.hapticsTriggered(from: 25, to: 26, autoValue: 26), [.step, .passedAuto])
        XCTAssertEqual(WakeSliderWaveEngine.hapticsTriggered(from: 24, to: 28, autoValue: 26), [.step, .passedAuto])
        XCTAssertTrue(WakeSliderWaveEngine.hapticsTriggered(from: 26, to: 26, autoValue: 26).isEmpty)
    }

    func testRound3Batch32StageWordsNineLanguagesSizingCycleAndTimingGate() {
        let expected: [(TargetLanguage, String, String)] = [
            (.simplifiedChinese, "正在翻译", "正在识别文字"),
            (.traditionalChinese, "正在翻譯", "正在識別文字"),
            (.english, "Translating", "Reading text"),
            (.japanese, "翻訳しています", "文字を読んでいます"),
            (.korean, "번역하고 있어요", "글자를 읽고 있어요"),
            (.french, "Traduction", "Lecture du texte"),
            (.german, "Übersetze", "Lese Text"),
            (.spanish, "Traduciendo", "Leyendo el texto"),
            (.russian, "Перевожу", "Читаю текст")
        ]
        XCTAssertEqual(expected.count, 9)
        for (lang, translating, reading) in expected {
            XCTAssertEqual(StageWordsCatalog.phrase(for: .translating, language: lang), translating)
            XCTAssertEqual(StageWordsCatalog.phrase(for: .readingText, language: lang), reading)
        }

        // Unknown source language uses UI language on both layers
        let unknownPair = StageWordsCatalog.pair(for: .translating, sourceLanguage: nil)
        XCTAssertEqual(unknownPair.upper, "正在翻译")
        XCTAssertEqual(unknownPair.lower, "正在翻译")

        // Image preparation & understanding use Chinese on both layers
        XCTAssertEqual(StageWordsCatalog.pair(for: .preparingImage, sourceLanguage: .english).upper, "正在准备图片")
        XCTAssertEqual(StageWordsCatalog.pair(for: .understandingImage, sourceLanguage: .japanese).upper, "正在理解图片")

        // 54pt preferred; shrinks when constrained without ever falling below 36pt
        XCTAssertEqual(StageWordsSizing.resolvedFontSize(for: "正在翻译", maxWidth: 390), 54)
        let shrunk = StageWordsSizing.resolvedFontSize(for: "文字を読んでいます", maxWidth: 340)
        XCTAssertLessThan(shrunk, 54)
        XCTAssertGreaterThanOrEqual(shrunk, 36)
        let floorClamped = StageWordsSizing.resolvedFontSize(for: "Leyendo el texto largo", maxWidth: 200)
        XCTAssertEqual(floorClamped, 36)

        // 2.4s cycle: 0..1.0 top (0), 1.0..1.5 sweep down, 1.5..1.9 bottom (1), 1.9..2.4 sweep up
        XCTAssertEqual(StageWordsCycle.lineFraction(elapsed: 0.0), 0, accuracy: 0.001)
        XCTAssertEqual(StageWordsCycle.lineFraction(elapsed: 0.9), 0, accuracy: 0.001)
        XCTAssertEqual(StageWordsCycle.lineFraction(elapsed: 1.25), 0.5, accuracy: 0.02)
        XCTAssertEqual(StageWordsCycle.lineFraction(elapsed: 1.6), 1, accuracy: 0.001)
        XCTAssertEqual(StageWordsCycle.lineFraction(elapsed: 2.15), 0.5, accuracy: 0.02)
        XCTAssertEqual(StageWordsCycle.lineFraction(elapsed: 2.4), 0, accuracy: 0.001)

        // Timing gate: < 0.35s does NOT show; >= 0.35s shows and requires >= 0.50s minimum dwell
        var gate = StageWordsTimingGate()
        gate.begin(at: 10.0)
        XCTAssertFalse(gate.shouldShow(at: 10.20), "Replies finishing in < 0.35s must not flash StageWords")
        XCTAssertEqual(gate.remainingMinimumDwell(at: 10.25), 0)
        XCTAssertTrue(gate.shouldShow(at: 10.36))
        XCTAssertEqual(gate.remainingMinimumDwell(at: 10.50), 0.36, accuracy: 0.01)
        XCTAssertEqual(gate.remainingMinimumDwell(at: 10.90), 0, accuracy: 0.001)
    }

    func testRound3Batch33HistoryMultilineJoiningMetaAndLegacyDictionaryHistoryWithoutDate() throws {
        // Multi-line content joins with " · " instead of keeping only the first line
        let multiline = "第一行标题\n\n第二行价格 1,100円\n第三行说明"
        XCTAssertEqual(HistoryFormatting.joinedMultiline(multiline), "第一行标题 · 第二行价格 1,100円 · 第三行说明")

        // Filter categories & metadata line (including image block counts)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 15, minute: 0)))
        let today119 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 1, minute: 19)))
        let yesterday = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12, minute: 0)))

        var aiResult = TranslationResult(
            original: "本日はご来店いただき", translated: "感谢您今天光临本店",
            sourceLanguages: "日语", target: "中文", engine: "DeepSeek", elapsed: 1.5,
            mode: .quick, module: .ai, sourceChoice: .japanese, targetChoice: .simplifiedChinese
        )
        aiResult.date = today119
        XCTAssertEqual(HistoryFormatting.category(for: aiResult), .ai)
        XCTAssertEqual(HistoryFormatting.metaLine(for: aiResult, now: now, calendar: cal), "日 → 中 · AI · 1:19")

        var imgResult = TranslationResult(
            original: "ランチメニュー", translated: "午餐菜单",
            sourceLanguages: "日语", target: "中文", engine: "DeepSeek", elapsed: 2.0,
            mode: .professional, module: .image, sourceChoice: .japanese, targetChoice: .simplifiedChinese
        )
        imgResult.date = yesterday
        imgResult.blocks = (1...15).map { ReadingBlock(id: $0, text: "段\($0)") }
        XCTAssertEqual(HistoryFormatting.category(for: imgResult), .image)
        XCTAssertEqual(HistoryFormatting.metaLine(for: imgResult, now: now, calendar: cal), "日 → 中 · 识图 · 15 段 · 昨天")

        // Legacy dictionary history JSON without `date` or `partOfSpeech` must decode with zero dropped entries
        let legacyHistoryJSON = """
        [
          {"id":"en:abandon","headword":"abandon","reading":"/əˈbændən/","meaning":"vt. 放弃；抛弃；离弃；使沉溺于","viaAI":false},
          {"id":"ja:予約","headword":"予約","reading":"よやく","meaning":"名 预约，预订","viaAI":false}
        ]
        """
        let decoded = try JSONDecoder().decode([DictionaryHistoryItem].self, from: Data(legacyHistoryJSON.utf8))
        XCTAssertEqual(decoded.count, 2, "Legacy dictionary history without timestamps must not drop entries")
        XCTAssertNil(decoded[0].date, "Missing timestamp decodes as nil so UI hides time")
        XCTAssertNil(decoded[1].date)

        let split0 = HistoryFormatting.splitPartOfSpeech(from: decoded[0].meaning, explicitPOS: decoded[0].partOfSpeech, maxSenses: 3)
        XCTAssertEqual(split0.pos, "vt.")
        XCTAssertEqual(split0.body, "放弃；抛弃；离弃")

        // Newly recorded items capture timestamp + partOfSpeech + up to 3 senses
        let freshEntry = DictionaryEntry(
            id: "en:reservation", language: .english, headword: "reservation", reading: "/ˌrezərˈveɪʃn/",
            senses: [
                DictionarySense(pos: "n.", text: "预订"),
                DictionarySense(pos: "n.", text: "保留意见"),
                DictionarySense(pos: "n.", text: "保留地"),
                DictionarySense(pos: "n.", text: "第四义项应被截去")
            ]
        )
        let freshItem = DictionaryHistoryItem(freshEntry, date: today119)
        XCTAssertEqual(freshItem.date, today119)
        XCTAssertEqual(freshItem.partOfSpeech, "n.")
        XCTAssertEqual(freshItem.meaning, "预订；保留意见；保留地")
    }

    // MARK: - Round 3 Final Rework A1 / A2 / A3

    func testPreparingTabBarDoesNotAdvanceStageWordsOrSurviveAnExit() {
        for quick in [false, true] {
            var state = TranslationTransitionState()
            func preparing() -> Bool {
                state.shouldPrepareDarkTabBar(isTextBusy: true, reduceMotion: false)
            }
            XCTAssertFalse(preparing())
            state.beginJob(at: 10, isQuick: quick)
            XCTAssertTrue(preparing())
            XCTAssertFalse(state.shouldPrepareDarkTabBar(isTextBusy: false, reduceMotion: false))
            XCTAssertFalse(state.shouldPrepareDarkTabBar(isTextBusy: true, reduceMotion: true))
            XCTAssertEqual(state.activateStageWordsIfReady(at: 10.30, isOnTranslateTab: true, reduceMotion: false), .none)
            XCTAssertFalse(state.showStageWords)
            XCTAssertFalse(state.lineLoweredToBottom)
            XCTAssertNil(state.stageWordsGate.shownAt)
            _ = state.finish(reason: .completedWithReveal, isOnTranslateTab: true, reduceMotion: false, isLineDisplaced: false)
            XCTAssertFalse(preparing())
            state.completeSweepCleanup()

            state.beginJob(at: 11, isQuick: quick)
            XCTAssertEqual(state.activateStageWordsIfReady(at: 11.40, isOnTranslateTab: true, reduceMotion: false), .lowerToFullScreenDark)
            XCTAssertFalse(preparing())
            XCTAssertTrue(state.preferDarkTabBar)
            _ = state.finish(reason: .stopped, isOnTranslateTab: true, reduceMotion: false, isLineDisplaced: true)
            XCTAssertFalse(preparing())
            state.beginJob(at: 11.50, isQuick: quick)
            XCTAssertTrue(preparing())
            _ = state.finish(reason: .failed, isOnTranslateTab: true, reduceMotion: false, isLineDisplaced: false)
            XCTAssertFalse(preparing())
        }
    }

    func testDarkTabBarWaitsForTheTextPaneAndSurvivesStopAndRetry() {
        for quick in [false, true] {
            var state = TranslationTransitionState()
            func dark() -> Bool { state.usesDarkTabBar(imageActive: false, fadingHeadline: false) }
            for start in [10.0, 11.0] {
                state.beginJob(at: start, isQuick: quick)
                XCTAssertTrue(state.shouldPrepareDarkTabBar(isTextBusy: true, reduceMotion: false))
                XCTAssertFalse(dark())
                XCTAssertEqual(state.activateStageWordsIfReady(at: start + 0.30, isOnTranslateTab: true, reduceMotion: false), .none)
                XCTAssertFalse(dark())
                XCTAssertEqual(state.activateStageWordsIfReady(at: start + 0.40, isOnTranslateTab: true, reduceMotion: false), .lowerToFullScreenDark)
                XCTAssertTrue(dark())
                _ = state.finish(reason: .stopped, isOnTranslateTab: true, reduceMotion: false, isLineDisplaced: true)
                XCTAssertTrue(state.usesDarkTabBar(imageActive: false, fadingHeadline: true))
                XCTAssertFalse(dark())
            }
            state.beginJob(at: 12, isQuick: quick)
            _ = state.finish(reason: .completedWithReveal, isOnTranslateTab: true, reduceMotion: false, isLineDisplaced: false)
            XCTAssertFalse(dark())
            XCTAssertTrue(state.usesDarkTabBar(imageActive: true, fadingHeadline: false))
        }
    }

    func testReworkA1TabSwitchCompletionErrorAndReturnWhileStillBusy() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)

        // 1) Switch away -> completes in background -> switch back: all transition state cleared
        var s1 = TranslationTransitionState()
        s1.beginJob(at: 100.0, date: start)
        let lower1 = s1.activateStageWordsIfReady(at: 100.40, date: start, isOnTranslateTab: true, reduceMotion: false)
        XCTAssertEqual(lower1, .lowerToFullScreenDark)
        XCTAssertTrue(s1.showStageWords)
        XCTAssertTrue(s1.preferDarkTabBar)

        s1.handleLeftTranslateTab()
        XCTAssertFalse(s1.preferDarkTabBar, "Dark tab bar must not leak onto Dictionary/Settings")

        let finishBg = s1.finish(reason: .completedWithReveal, isOnTranslateTab: false, reduceMotion: false, isLineDisplaced: false)
        XCTAssertEqual(finishBg, .recordRestInBackground)
        XCTAssertFalse(s1.showStageWords)
        XCTAssertFalse(s1.preferDarkTabBar)
        XCTAssertTrue(s1.showKnob)
        XCTAssertFalse(s1.lineLoweredToBottom)
        XCTAssertNil(s1.stageWordsGate.startedAt)

        let backAfterDone = s1.handleReturnedToTranslateTab(
            isBusy: false, isImageTransitionBusy: false, at: 102.0, reduceMotion: false, isLineDisplaced: false
        )
        XCTAssertEqual(backAfterDone, .none)
        XCTAssertFalse(s1.showStageWords)
        XCTAssertTrue(s1.showKnob)
        XCTAssertFalse(s1.preferDarkTabBar)

        // 2) Switch away -> fails in background -> switch back: clean state, zero leftovers
        var s2 = TranslationTransitionState()
        s2.beginJob(at: 200.0, date: start)
        _ = s2.activateStageWordsIfReady(at: 200.40, date: start, isOnTranslateTab: true, reduceMotion: false)
        s2.handleLeftTranslateTab()
        let failBg = s2.finish(reason: .failed, isOnTranslateTab: false, reduceMotion: false, isLineDisplaced: false)
        XCTAssertEqual(failBg, .recordRestInBackground)
        XCTAssertFalse(s2.showStageWords)
        XCTAssertFalse(s2.preferDarkTabBar)
        XCTAssertTrue(s2.showKnob)

        // 3) Switch away -> come back while still translating: re-enter full-screen dark + keep original startDate
        var s3 = TranslationTransitionState()
        s3.beginJob(at: 300.0, date: start)
        _ = s3.activateStageWordsIfReady(at: 300.40, date: start, isOnTranslateTab: true, reduceMotion: false)
        let originalStartDate = s3.stageWordsStartDate
        XCTAssertNotNil(originalStartDate)

        s3.handleLeftTranslateTab()
        XCTAssertFalse(s3.preferDarkTabBar)

        let returnBusy = s3.handleReturnedToTranslateTab(
            isBusy: true, isImageTransitionBusy: false, at: 302.5, date: start.addingTimeInterval(2.1), reduceMotion: false, isLineDisplaced: false
        )
        XCTAssertEqual(returnBusy, .lowerToFullScreenDark, "Returning while still busy must re-enter full-screen dark")
        XCTAssertTrue(s3.showStageWords)
        XCTAssertTrue(s3.preferDarkTabBar)
        XCTAssertFalse(s3.showKnob)
        XCTAssertEqual(s3.stageWordsStartDate, originalStartDate, "Elapsed seconds must continue from original start date")
    }

    func testReworkA2UnifiedFinishRestoresLineAcrossQuickImageAIErrorStopClearSwitchHistory() {
        let reasons: [TranslationTransitionState.EndReason] = [
            .completedWithoutReveal, .failed, .stopped, .cleared, .switchedModule, .openedHistory
        ]
        for reason in reasons {
            var state = TranslationTransitionState()
            state.beginJob(at: 10.0, isQuick: true)
            let lowered = state.activateStageWordsIfReady(at: 10.50, isOnTranslateTab: true, reduceMotion: false)
            XCTAssertEqual(lowered, .lowerToFullScreenDark)

            let action = state.finish(reason: reason, isOnTranslateTab: true, reduceMotion: false, isLineDisplaced: true)
            XCTAssertEqual(action, .restoreToRest(fadeWords: true), "End reason \(reason) must lift the dividing line back from the bottom")
            XCTAssertFalse(state.showStageWords)
            XCTAssertFalse(state.preferDarkTabBar)
            XCTAssertFalse(state.lineLoweredToBottom)
            XCTAssertFalse(state.pendingQuickSweep)
            XCTAssertTrue(state.showKnob)
        }

        // Quick image completion with reveal performs the upward sweep and restores clean state after cleanup
        var quickImage = TranslationTransitionState()
        quickImage.beginJob(at: 50.0, isQuick: true)
        _ = quickImage.activateStageWordsIfReady(at: 50.5, isOnTranslateTab: true, reduceMotion: false)
        let reveal = quickImage.finish(reason: .completedWithReveal, isOnTranslateTab: true, reduceMotion: false, isLineDisplaced: true)
        XCTAssertEqual(reveal, .sweepToRest)
        XCTAssertFalse(quickImage.preferDarkTabBar, "Tab bar switches back to light once upward sweep starts")
        quickImage.completeSweepCleanup()
        XCTAssertFalse(quickImage.showStageWords)
        XCTAssertTrue(quickImage.showKnob)
        XCTAssertFalse(quickImage.lineLoweredToBottom)
    }

    func testReworkA3ListContinuationWrappingAndShortListProtection() {
        let aspect = 2796.0 / 1290.0
        func makeLine(_ text: String, x: Double, y: Double, w: Double, h: Double = 0.017, box: (Double, Double)? = nil) -> RecognizedLine {
            var r = RecognizedLine(text: text, x: x, y: y, width: w, height: h, confidence: 1)
            if let box { r.textBox = OCRTextBox(x: box.0, y: y, width: box.1, height: h) }
            return r
        }

        // 1) English bullet list with wrapped continuations (both bullet-aligned and hanging body-aligned)
        let enBullet = ScreenArrangement.read([
            makeLine("Meeting room guidelines", x: 0.05, y: 0.88, w: 0.56, h: 0.025),
            makeLine("• Please silence all phones and tablets before", x: 0.05, y: 0.82, w: 0.86, box: (0.075, 0.835)),
            makeLine("entering the quiet study area.", x: 0.054, y: 0.794, w: 0.48),
            makeLine("• Return borrowed power adapters to the front", x: 0.05, y: 0.752, w: 0.85, box: (0.075, 0.825)),
            makeLine("desk before closing.", x: 0.075, y: 0.726, w: 0.34),
        ], aspect: aspect, pixels: nil)
        let enTexts = enBullet.rows.flatMap { $0 }.map(\.text)
        XCTAssertEqual(enTexts.count, 3, "English wrapped bullet items must merge into 2 list rows plus heading: \(enTexts)")
        XCTAssertTrue(enTexts[1].contains("before entering the quiet study area."))
        XCTAssertTrue(enTexts[2].contains("front desk before closing."))

        // 2) Japanese 「・」 list with wrapped continuation
        let jaDot = ScreenArrangement.read([
            makeLine("ご利用時の注意事項", x: 0.05, y: 0.88, w: 0.48, h: 0.025),
            makeLine("・館内では携帯電話をマナーモードに設定して", x: 0.05, y: 0.82, w: 0.86),
            makeLine("ご利用ください。", x: 0.078, y: 0.794, w: 0.32),
            makeLine("・飲み物はふた付きの容器に限り持ち込みが", x: 0.05, y: 0.752, w: 0.84),
            makeLine("可能です。", x: 0.05, y: 0.726, w: 0.20),
        ], aspect: aspect, pixels: nil)
        let jaTexts = jaDot.rows.flatMap { $0 }.map(\.text)
        XCTAssertEqual(jaTexts.count, 3, "Japanese ・ wrapped items must merge cleanly: \(jaTexts)")
        XCTAssertEqual(jaTexts[1], "・館内では携帯電話をマナーモードに設定してご利用ください。")
        XCTAssertEqual(jaTexts[2], "・飲み物はふた付きの容器に限り持ち込みが可能です。")

        // 3) Numbered list with wrapped continuation
        let numbered = ScreenArrangement.read([
            makeLine("Setup instructions", x: 0.05, y: 0.88, w: 0.44, h: 0.025),
            makeLine("1. Connect the receiver cable firmly into the", x: 0.05, y: 0.82, w: 0.86),
            makeLine("rear port.", x: 0.088, y: 0.794, w: 0.18),
            makeLine("2. Hold the power button for three seconds until", x: 0.05, y: 0.752, w: 0.87),
            makeLine("the indicator turns green.", x: 0.052, y: 0.726, w: 0.44),
        ], aspect: aspect, pixels: nil)
        let numTexts = numbered.rows.flatMap { $0 }.map(\.text)
        XCTAssertEqual(numTexts.count, 3, "Numbered wrapped items must merge cleanly: \(numTexts)")
        XCTAssertTrue(numTexts[1].contains("into the rear port."))
        XCTAssertTrue(numTexts[2].contains("until the indicator turns green."))

        // 4) Short real list (must NOT merge distinct short items, even if one misses a marker)
        let shortList = ScreenArrangement.read([
            makeLine("Shopping list", x: 0.05, y: 0.88, w: 0.36, h: 0.025),
            makeLine("• Milk", x: 0.05, y: 0.82, w: 0.14, box: (0.075, 0.115)),
            makeLine("• Bread", x: 0.05, y: 0.794, w: 0.16, box: (0.075, 0.135)),
            makeLine("• Eggs", x: 0.05, y: 0.768, w: 0.14, box: (0.075, 0.115)),
            makeLine("Butter", x: 0.05, y: 0.742, w: 0.14),
        ], aspect: aspect, pixels: nil)
        let shortTexts = shortList.rows.flatMap { $0 }.map(\.text)
        XCTAssertEqual(shortTexts.count, 5, "Short distinct list items must never merge together: \(shortTexts)")
    }

    // MARK: - Round 3 Final Rework B1–B6 (Popup Layout & Real-OCR Tolerance)

    func testReworkB1RatingsDoNotTriggerCurrencyReviewWarning() {
        let priceLine = RecognizedLine(text: "$89", x: 0.86, y: 0.84, width: 0.08, height: 0.018, confidence: 1)
        let ratingWithReviews = RecognizedLine(text: "• 4.8 (312 reviews) • Free shipping", x: 0.05, y: 0.81, width: 0.55, height: 0.018, confidence: 1)
        let ratingCN = RecognizedLine(text: "• 4.8 (312 条评论) · 免运费", x: 0.05, y: 0.78, width: 0.50, height: 0.018, confidence: 1)
        let ratingJP = RecognizedLine(text: "* 4.9 (96 件)", x: 0.05, y: 0.75, width: 0.30, height: 0.018, confidence: 1)
        let ratingBare = RecognizedLine(text: "• 4.6", x: 0.05, y: 0.72, width: 0.12, height: 0.018, confidence: 1)
        let realMissingYen = RecognizedLine(text: "• 249", x: 0.85, y: 0.70, width: 0.10, height: 0.018, confidence: 1)
        let realDecimalPrice = RecognizedLine(text: "• 19.99", x: 0.84, y: 0.66, width: 0.11, height: 0.018, confidence: 1)
        let all = [priceLine, ratingWithReviews, ratingCN, ratingJP, ratingBare, realMissingYen, realDecimalPrice]

        XCTAssertFalse(OCRCurrencyReview.needsReview(ratingWithReviews, in: all))
        XCTAssertFalse(OCRCurrencyReview.needsReview(ratingCN, in: all))
        XCTAssertFalse(OCRCurrencyReview.needsReview(ratingJP, in: all))
        XCTAssertFalse(OCRCurrencyReview.needsReview(ratingBare, in: all))
        XCTAssertTrue(OCRCurrencyReview.needsReview(realMissingYen, in: all), "Real price missing ¥ must still warn")
        XCTAssertTrue(OCRCurrencyReview.needsReview(realDecimalPrice, in: all), "Two-decimal price missing symbol must still warn")
    }

    func testReworkB2ProductsWithMissingYenSymbolsStayProductsAndDoNotGlueSpec() {
        let aspect = 2796.0 / 1290.0
        func line(_ text: String, x: Double, y: Double, w: Double, h: Double = 0.019) -> RecognizedLine {
            RecognizedLine(text: text, x: x, y: y, width: w, height: h, confidence: 1)
        }
        // Only the first price keeps ¥; the other two lost ¥ during real-device OCR.
        let result = ScreenArrangement.read([
            line("购物车", x: 0.05, y: 0.90, w: 0.18, h: 0.030),
            line("陶瓷手冲咖啡滤杯 V60", x: 0.05, y: 0.84, w: 0.40),
            line("¥128", x: 0.854, y: 0.84, w: 0.104),
            line("象牙白/1-2人份•数量×1•包邮", x: 0.05, y: 0.814, w: 0.47, h: 0.017),
            line("不锈钢细口手冲壶 600ml", x: 0.05, y: 0.76, w: 0.44),
            line("249", x: 0.870, y: 0.76, w: 0.088),
            line("哑光黑 / 带温度计 • 数量×1 • 自营", x: 0.05, y: 0.734, w: 0.48, h: 0.017),
            line("埃塞俄比亚耶加雪菲咖啡豆", x: 0.05, y: 0.68, w: 0.45),
            line("86", x: 0.892, y: 0.68, w: 0.066),
            line("浅烘 250g/全豆•数量×2•现货", x: 0.05, y: 0.654, w: 0.48, h: 0.017),
            line("去结算", x: 0.44, y: 0.57, w: 0.12),
        ], aspect: aspect, pixels: nil)

        XCTAssertEqual(result.page, .products, "Products with only 1 explicit ¥ and 2 aligned bare prices must remain .products")
        let flat = result.rows.flatMap { $0 }
        let bare249 = flat.first { $0.text == "249" }
        let bare86 = flat.first { $0.text == "86" }
        XCTAssertEqual(bare249?.price, true, "Bare aligned price must be marked as price for layout")
        XCTAssertEqual(bare86?.price, true)
        XCTAssertEqual(bare249?.text, "249", "Layout must never fabricate a ¥ symbol on the user's behalf")
        XCTAssertTrue(flat.contains { $0.text == "不锈钢细口手冲壶 600ml" }, "Product title must stay separated from its spec line")
    }

    func testReworkB3StarPixelCountingAndAmbiguousOmission() throws {
        // Build a synthetic 600x300 RGB image containing:
        // Row A (y = 50..70): 3 solid amber stars + 2 hollow outlined stars -> should read ★★★☆☆
        // Row B (y = 140..160): 4 solid amber stars + 1 pale grey star -> should read ★★★★☆
        // Row C (y = 220..240): smudged/merged single wide bar (ambiguous) -> countStars returns nil & row omitted
        let w = 600, h = 300
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to allocate bitmap context")
            return
        }
        // CGContext uses bottom-left origin; white background
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        func drawStarRow(topY: Int, count: Int, filled: Int, hollowStyle: Bool) {
            let cgY = CGFloat(h - topY - 18) // height 18
            for i in 0..<count {
                let rx = CGFloat(36 + i * 24)
                let rect = CGRect(x: rx, y: cgY, width: 16, height: 16)
                if i < filled {
                    ctx.setFillColor(red: 0.95, green: 0.62, blue: 0.12, alpha: 1)
                    ctx.fill(rect)
                } else if hollowStyle {
                    ctx.setStrokeColor(red: 0.80, green: 0.55, blue: 0.15, alpha: 1)
                    ctx.setLineWidth(2)
                    ctx.stroke(rect.insetBy(dx: 1, dy: 1))
                } else {
                    ctx.setFillColor(red: 0.84, green: 0.84, blue: 0.84, alpha: 1)
                    ctx.fill(rect)
                }
            }
        }
        drawStarRow(topY: 50, count: 5, filled: 3, hollowStyle: true)
        drawStarRow(topY: 140, count: 5, filled: 4, hollowStyle: false)
        // Row C: one wide smudged blob
        ctx.setFillColor(red: 0.90, green: 0.60, blue: 0.15, alpha: 1)
        ctx.fill(CGRect(x: 36, y: CGFloat(h - 220 - 18), width: 110, height: 16))

        let cgImage = try XCTUnwrap(ctx.makeImage())
        let pixels = try XCTUnwrap(ScreenPixels(cgImage))

        // Even when OCR only saw "★★" (covering just the first 2 stars), pixel counter recovers all 5 stars!
        let countA = pixels.countStars(x: 36.0 / 600.0, right: 80.0 / 600.0, top: 50.0 / 600.0, bottom: 68.0 / 600.0, line: 18.0 / 600.0)
        XCTAssertEqual(countA?.filled, 3)
        XCTAssertEqual(countA?.empty, 2)

        let countB = pixels.countStars(x: 36.0 / 600.0, right: 80.0 / 600.0, top: 140.0 / 600.0, bottom: 158.0 / 600.0, line: 18.0 / 600.0)
        XCTAssertEqual(countB?.filled, 4)
        XCTAssertEqual(countB?.empty, 1)

        let countC = pixels.countStars(x: 36.0 / 600.0, right: 146.0 / 600.0, top: 220.0 / 600.0, bottom: 238.0 / 600.0, line: 18.0 / 600.0)
        XCTAssertNil(countC, "Ambiguous merged stars must return nil so the row is omitted")

        // Verify ScreenArrangement rewrites Row A to ★★★☆☆ and omits Row C
        let aspect = Double(h) / Double(w)
        let lines = [
            RecognizedLine(text: "Hannah Lin", x: 0.06, y: 1.0 - 40.0 / Double(h), width: 0.25, height: 16.0 / Double(h), confidence: 1),
            RecognizedLine(text: "★★", x: 36.0 / 600.0, y: 1.0 - 68.0 / Double(h), width: 44.0 / 600.0, height: 18.0 / Double(h), confidence: 0.7),
            RecognizedLine(text: "Marcus Reid", x: 0.06, y: 1.0 - 210.0 / Double(h), width: 0.25, height: 16.0 / Double(h), confidence: 1),
            RecognizedLine(text: "★★", x: 36.0 / 600.0, y: 1.0 - 238.0 / Double(h), width: 110.0 / 600.0, height: 18.0 / Double(h), confidence: 0.7),
        ]
        let arranged = ScreenArrangement.read(lines, aspect: aspect, pixels: pixels)
        let texts = arranged.rows.flatMap { $0 }.map(\.text)
        XCTAssertTrue(texts.contains("★★★☆☆"), "Partial OCR ★★ must be corrected to exact pixel count ★★★☆☆: \(texts)")
        XCTAssertFalse(texts.contains("★★"), "Ambiguous ★★ must be omitted rather than rendered inaccurately: \(texts)")
    }

    func testReworkB4B5B6ReviewsWithoutStarsDialogButtonNotLyricsAndCodeCommentRecovery() {
        let aspect = 2796.0 / 1290.0
        func line(_ text: String, x: Double, y: Double, w: Double, h: Double = 0.017) -> RecognizedLine {
            RecognizedLine(text: text, x: x, y: y, width: w, height: h, confidence: 1)
        }

        // B4: reviews_01 with ALL star rows dropped by OCR still classifies as .reviews (not .fields)
        let reviewsNoStars = ScreenArrangement.read([
            line("Customer reviews", x: 0.05, y: 0.90, w: 0.45, h: 0.022),
            line("Hannah Lin", x: 0.05, y: 0.84, w: 0.20),
            line("2026-12-18", x: 0.74, y: 0.84, w: 0.21),
            line("Quiet motor and consistent grind size across every", x: 0.05, y: 0.79, w: 0.82),
            line("pour-over batch I tested this week.", x: 0.05, y: 0.765, w: 0.56),
            line("Marcus Reid", x: 0.05, y: 0.70, w: 0.22),
            line("2026-12-11", x: 0.74, y: 0.70, w: 0.21),
            line("Solid metal housing and easy to clean every day.", x: 0.05, y: 0.65, w: 0.85),
            line("Sofia Gomez", x: 0.05, y: 0.58, w: 0.22),
            line("2026-12-03", x: 0.74, y: 0.58, w: 0.21),
            line("Compact footprint on a small kitchen counter.", x: 0.05, y: 0.53, w: 0.80),
        ], aspect: aspect, pixels: nil)
        XCTAssertEqual(reviewsNoStars.page, .reviews, "Repeated name + date + body groups must still be .reviews without star rows")

        // B5: page with an action button must never be misclassified as .lyrics or .poster
        let buttonPage = ScreenArrangement.read([
            line("プライバシー設定について", x: 0.16, y: 0.88, w: 0.68, h: 0.028),
            line("端末内で文字認識を実行します", x: 0.20, y: 0.82, w: 0.60),
            line("元画像は外部へ自動保存されません", x: 0.18, y: 0.78, w: 0.64),
            line("履歴の消去は設定からいつでも可能", x: 0.18, y: 0.74, w: 0.64),
            line("アカウント登録なしで基本利用可能", x: 0.18, y: 0.70, w: 0.64),
            line("通信エラー時も本文は画面に残ります", x: 0.16, y: 0.66, w: 0.68),
            line("言語設定はあとから変更できます", x: 0.20, y: 0.62, w: 0.60),
            line("同意して続ける", x: 0.36, y: 0.55, w: 0.28),
        ], aspect: aspect, pixels: nil)
        XCTAssertNotEqual(buttonPage.page, .lyrics, "A page containing an action button must never be .lyrics")
        XCTAssertNotEqual(buttonPage.page, .poster, "A page containing an action button must never be .poster")

        // B6: code_01 where "//" was misread as "I" or dropped recovers "// " comment and marks translatable
        let codeMisread = ScreenArrangement.read([
            line("retry.swift", x: 0.05, y: 0.91, w: 0.16, h: 0.016),
            line("I Retry an async request with exponential backoff", x: 0.08, y: 0.86, w: 0.84, h: 0.016),
            line("func fetchWithRetry(url: URL) async throws {", x: 0.08, y: 0.836, w: 0.75, h: 0.016),
            line("var delay = 1.0", x: 0.13, y: 0.812, w: 0.26, h: 0.016),
            line("for attempt in 1...3 {", x: 0.13, y: 0.788, w: 0.38, h: 0.016),
            line("Wait before the next retry attempt", x: 0.17, y: 0.764, w: 0.60, h: 0.016),
            line("let result = try await load(url)", x: 0.17, y: 0.740, w: 0.55, h: 0.016),
            line("if result.status == 200 { return }", x: 0.17, y: 0.716, w: 0.58, h: 0.016),
            line("delay = delay * 2.0", x: 0.17, y: 0.692, w: 0.33, h: 0.016),
        ], aspect: aspect, pixels: nil)
        XCTAssertEqual(codeMisread.page, .code)
        let codeFlat = codeMisread.rows.flatMap { $0 }
        let c1 = codeFlat.first { $0.text.contains("Retry an async request") }
        let c2 = codeFlat.first { $0.text.contains("Wait before the next retry") }
        XCTAssertEqual(c1?.text, "// Retry an async request with exponential backoff")
        XCTAssertEqual(c1?.codeVerbatim, false, "Recovered comment must be translated, not kept verbatim")
        XCTAssertEqual(c2?.text, "// Wait before the next retry attempt")
        XCTAssertEqual(c2?.codeVerbatim, false)
    }

    func testReworkC6HistoryMultilineJoinsPunctuatedLinesWithoutRedundantMiddleDot() {
        // CJK sentence ending: join directly without " · " or extra space
        XCTAssertEqual(
            HistoryFormatting.joinedMultiline("本日はご来店いただき、誠にありがとうございます。\n年末年始は12月31日から休業いたします。"),
            "本日はご来店いただき、誠にありがとうございます。年末年始は12月31日から休業いたします。"
        )
        XCTAssertEqual(
            HistoryFormatting.joinedMultiline("准备好了吗？\n马上出发！\n终点见"),
            "准备好了吗？马上出发！终点见"
        )
        // English sentence ending: single space instead of " · "
        XCTAssertEqual(
            HistoryFormatting.joinedMultiline("The train arrives at 10.\nPlatform 3 is on the left."),
            "The train arrives at 10. Platform 3 is on the left."
        )
        // Non-punctuated lines (e.g. menu items / headings): keep " · "
        XCTAssertEqual(
            HistoryFormatting.joinedMultiline("第一行标题\n第二行价格 1,100円\n第三行说明"),
            "第一行标题 · 第二行价格 1,100円 · 第三行说明"
        )
    }

    func testReworkSupplement7ChineseReverseLookupPromotesMatchedSenseFirst() {
        let entry = DictionaryEntry(
            id: "en:reservation",
            language: .english,
            headword: "reservation",
            reading: "/ˌrezərˈveɪʃn/",
            senses: [
                DictionarySense(pos: "n.", text: "保留；预定；保留品；预约；保留地"),
                DictionarySense(pos: "n.", text: "保留意见；疑虑")
            ]
        )
        let row = HistoryFormatting.dictionaryRowMeaning(for: entry, query: "预约", maxSenses: 3)
        XCTAssertEqual(row.pos, "n.")
        XCTAssertTrue(row.body.hasPrefix("预约"), "Chinese query match must appear first: \(row.body)")
        XCTAssertEqual(row.body.components(separatedBy: "；").count, 3, "Must cap displayed senses at 3")

        // When matched sense sits in the second DictionarySense, it is still hoisted first.
        let row2 = HistoryFormatting.dictionaryRowMeaning(for: entry, query: "疑虑", maxSenses: 3)
        XCTAssertTrue(row2.body.hasPrefix("疑虑"), "Matched sense from later entry must be promoted first: \(row2.body)")
        XCTAssertLessThanOrEqual(row2.body.components(separatedBy: "；").count, 3)
    }
}

private final class E1StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var replyContent: String?

    static func setReply(_ content: String?) {
        lock.lock()
        replyContent = content
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let content = Self.replyContent ?? ""
        Self.lock.unlock()

        let payload: [String: Any] = [
            "choices": [["message": ["content": content]]]
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://e1-test.invalid/v1/chat/completions")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension Build55CoreTests {
    func testStopLineSqueezesVibratesTwiceAndReturnsToRest() {
        for width: CGFloat in [375, 440] {
            for rest: CGFloat in [106, 423] {
                let motion = StopLineMotion(start: Date(), originY: 550, buttonY: 755, restY: rest)
                let start = motion.frame(at: 0, width: width)
                XCTAssertEqual(start.width, width)
                XCTAssertEqual(start.y, 550)
                XCTAssertEqual(start.wordsOpacity, 1)
                let mid = motion.frame(at: 0.09, width: width)
                XCTAssertEqual(mid.width, (width + 72) / 2, accuracy: 0.001)
                XCTAssertEqual(mid.wordsOpacity, 0.5, accuracy: 0.001)
                let squeezed = motion.frame(at: 0.18, width: width)
                XCTAssertEqual(squeezed.width, 72)
                XCTAssertEqual(squeezed.y, 755)
                XCTAssertEqual(squeezed.wordsOpacity, 0)
                for step in 0..<4 {
                    let phase = (Double(step) + 0.5) / 4
                    let sample = motion.frame(at: 0.18 + 0.42 * phase, width: width)
                    XCTAssertEqual(sample.amplitude, (step.isMultiple(of: 2) ? 6 : -6) * (1 - phase), accuracy: 0.001)
                    XCTAssertEqual(sample.width, 72)
                }
                XCTAssertEqual(motion.frame(at: 0.60, width: width).amplitude, 0, accuracy: 0.001)
                XCTAssertEqual(motion.frame(at: 0.71, width: width).width, (width + 72) / 2, accuracy: 0.001)
                let end = motion.frame(at: 0.83, width: width)
                XCTAssertEqual(end.width, width)
                XCTAssertEqual(end.y, rest)
                XCTAssertEqual(end, motion.frame(at: 0, width: width, reduceMotion: true))
            }
        }
        XCTAssertEqual(StopLineMotion.duration, 0.82, accuracy: 0.0001)
    }

    func testOCRScanReversesAndFinishesFromBothDirectionsWithin700ms() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let scan = OCRScan(start: start)
        XCTAssertEqual(OCRScan.trail, 90)
        XCTAssertEqual(scan.position(at: start).fraction, 0)
        XCTAssertEqual(scan.position(at: start.addingTimeInterval(1.6)).fraction, 1)
        XCTAssertEqual(scan.position(at: start.addingTimeInterval(3.2)).fraction, 0)
        let upper = OCRTextBox(x: 0, y: 0.7, width: 1, height: 0.1)
        let lower = OCRTextBox(x: 0, y: 0.2, width: 1, height: 0.1)
        for offset in [0.8, 2.4] {
            let found = start.addingTimeInterval(offset)
            let finish = OCRScan(start: start, recognized: found)
            let down = offset < 1.6
            XCTAssertEqual(finish.position(at: found), scan.position(at: found))
            XCTAssertEqual(finish.delay(for: down ? upper : lower), 0)
            XCTAssertEqual(finish.delay(for: down ? lower : upper), 0.29, accuracy: 0.001)
            XCTAssertEqual(finish.position(at: found.addingTimeInterval(0.29)).fraction, down ? 0.75 : 0.25, accuracy: 0.001)
            XCTAssertEqual(finish.position(at: found.addingTimeInterval(0.58)).fraction, down ? 1 : 0, accuracy: 0.001)
        }
        XCTAssertEqual(OCRScan.lightUp, 0.12)
        XCTAssertEqual(OCRScan.travel + OCRScan.lightUp, 0.7, accuracy: 0.0001)
    }

    func testOCRScanGroupsDenseRowsOnlyAboveSixtyBoxes() {
        let boxes = (0..<63).map { index in
            OCRTextBox(x: Double(index % 21) * 0.04, y: Double(index / 21) * 0.3,
                       width: 0.03, height: 0.04)
        }
        XCTAssertEqual(OCRScan.rows(Array(boxes.prefix(60))), Array(boxes.prefix(60)))
        let rows = OCRScan.rows(boxes)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first?.y, 0.6)
        XCTAssertEqual(rows.first?.width ?? 0, 0.83, accuracy: 0.001)
    }

    func testSearchHighlightsEnglishAndAccentsOnOriginalGraphemes() {
        let word = "Reservation"
        let hit = DictionaryHit.find(" ReSeRv ", headword: word, reading: nil, language: .english)
        XCTAssertEqual(hit.headword.map { String(word[$0]) }, ["Reserv"])
        let accents = "caf\u{65}\u{301} Café"
        XCTAssertEqual(DictionaryHit.ranges("CAFÉ", in: accents).map { String(accents[$0]) }, ["café", "Café"])
        XCTAssertTrue(DictionaryHit.ranges("e", in: "é").isEmpty)
        XCTAssertEqual(DictionaryHit.find(" \n", headword: word, reading: nil, language: .english), DictionaryHit())
        XCTAssertEqual(DictionaryHit.find("went", headword: "go", reading: "went", language: .english), DictionaryHit())
    }

    func testSearchHighlightsKanaKanjiRomajiAndConfirmedStemsOnly() {
        let word = "食べる", sound = "たべる"
        func match(_ query: String) -> DictionaryHit {
            DictionaryHit.find(query, headword: word, reading: sound, language: .japanese)
        }
        XCTAssertEqual(match("食").headword.map { String(word[$0]) }, ["食"])
        for query in ["たべ", "タベ", "tabe", "たべた"] {
            XCTAssertEqual(match(query).reading.map { String(sound[$0]) }, ["たべ"], query)
            XCTAssertTrue(match(query).headword.isEmpty)
        }
        XCTAssertEqual(match("食べた").headword.map { String(word[$0]) }, ["食べ"])
        XCTAssertEqual(match("食事"), DictionaryHit())
        XCTAssertEqual(match("zzzz"), DictionaryHit())
        XCTAssertEqual(match(""), DictionaryHit())
    }

    func testReverseSearchHighlightsOnlyMatchingGloss() {
        for lang in [DictionaryLanguage.english, .japanese] {
            let gloss = "预订；预约，预约座位"
            let match = DictionaryHit.find("预约", headword: "预约", reading: nil, language: lang, reverseMeaning: gloss)
            XCTAssertTrue(match.headword.isEmpty)
            XCTAssertTrue(match.reading.isEmpty)
            XCTAssertEqual(match.meaning.map { String(gloss[$0]) }, ["预约", "预约"])
        }
    }
}

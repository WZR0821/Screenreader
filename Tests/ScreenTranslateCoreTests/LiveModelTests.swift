import XCTest
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// Real requests to DeepSeek, run by hand on the Mac only:
///
///     SCREENREADER_LIVE=1 swift test --filter LiveModelTests
///
/// The key is read from ~/.config/deepseek/api_key and never printed. Every
/// reply is written to $SCREENREADER_LIVE_OUT (a folder) for reading.
final class LiveModelTests: XCTestCase {
    private var key = ""
    private var output: URL?

    override func setUpWithError() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["SCREENREADER_LIVE"] == "1", "live model checks run only on request")
        let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/deepseek/api_key")
        key = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        try XCTSkipIf(key.isEmpty, "no key")
        output = environment["SCREENREADER_LIVE_OUT"].map { URL(fileURLWithPath: $0) }
    }

    private func settings(target: TargetLanguage, layout: AILayoutPreference = .automatic, model: String = "deepseek-flash") -> AppSettings {
        var value = AppSettings()
        value.activate(AIProvider.deepSeek.rawValue)
        value.configuration.model = model
        value.target = target; value.source = .automatic; value.aiLayout = layout
        value.enabledLanguages = TargetLanguage.allCases
        return value
    }

    private func save(_ name: String, _ text: String) {
        guard let output else { return }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: output.appendingPathComponent(name + ".txt"))
    }

    /// The two manual reader directions missing from the automatic-language fixtures.
    func testManualReaderDirectionsKeepReferenceAndTime() async throws {
        let cases: [(SourceLanguage, TargetLanguage, String)] = [
            (.english, .japanese, "The train leaves at 09:30. Keep your booking reference A17-2046 until you arrive."),
            (.japanese, .english, "列車は09:30に出発します。到着するまで予約番号A17-2046を保管してください。")
        ]
        var report = ""
        for (source, target, text) in cases {
            var selected = settings(target: target, layout: .concise)
            selected.source = source
            selected.smartTarget = false
            selected.mode = .quick
            let result = try await APIClient().translate(text, settings: selected, apiKey: key, timeout: 60)
            XCTAssertTrue(result.text.contains("A17-2046"), result.text)
            XCTAssertTrue(result.text.contains("09:30") || result.text.contains("9:30"), result.text)
            XCTAssertEqual(LanguageIdentification.quickSource(result.text, enabled: TargetLanguage.allCases), target)
            report += "\(source.title) → \(target.title)\n\(text)\n\(result.text)\n\n"
        }
        save("reader-directions", report)
    }

    /// Text into each language, as the AI part sends it.
    func testTranslationsIntoEveryLanguage() async throws {
        let cases: [(String, String, TargetLanguage)] = [
            ("chat-ja-zh", "明日の打ち合わせ、10分くらい遅れそうです。先に始めててください！", .simplifiedChinese),
            ("menu-ja-zh", "ランチメニュー\n\nA セット　ハンバーグ定食　1,100円（税込）\nB セット　焼き魚定食　980円（税込）\nドリンク付きは +200円\n\n※ ライスの大盛りは無料です。\n※ 14時以降はご注文いただけません。", .simplifiedChinese),
            ("notice-en-ko", "Your package could not be delivered because no one was available to sign for it. We will try again tomorrow between 9 a.m. and 1 p.m. You can also pick it up at the nearest post office after 4 p.m. today.", .korean),
            ("notice-en-fr", "Please keep your ticket until the end of your journey. Inspectors may ask to see it at any time.", .french),
            ("news-zh-de", "受强降雨影响，市内多条地铁线路今天上午暂停运营，预计下午三点恢复。请市民合理安排出行。", .german),
            ("app-ja-es", "設定を保存しました。変更は次回の起動時に反映されます。", .spanish),
            ("mail-en-ru", "Thank you for your order. Your invoice is attached. Payment is due within 14 days.", .russian),
            ("guide-en-zhHant", "Turn off the power before cleaning the machine. Do not use water on the control panel.", .traditionalChinese),
            ("chat-ko-zh", "오늘 회의는 3시로 미뤄졌어요. 자료는 메일로 보내 드릴게요.", .simplifiedChinese)
        ]
        let client = APIClient()
        var report = ""
        for (name, text, target) in cases {
            let chosen = settings(target: target).forAI(text: text, blocks: nil)
            let started = Date()
            do {
                let result = try await client.translate(text, settings: chosen, apiKey: key, timeout: 90,
                                                        preserveBlocks: chosen.mode == .professional)
                let seconds = Date().timeIntervalSince(started)
                report += "## \(name) → \(target.title) · \(chosen.mode.title) · \(String(format: "%.1f", seconds)) 秒\n\(text)\n---\n\(result.text)\n"
                if let warning = result.warning { report += "[提示] \(warning)\n" }
                report += "\n"
            } catch {
                report += "## \(name) → \(target.title) 失败：\(error.localizedDescription)\n\n"
                XCTFail("\(name): \(error.localizedDescription)")
            }
        }
        save("translations", report)
    }

    /// 看图校对 with a picture model: OCR lines with misread characters are
    /// fixed against the picture, and correct lines are left alone.
    func testProofreadingFixesMisreadLines() async throws {
        // Line 2 can only be put right by looking: 930 reads as well as 980.
        let lines = ["ランチメニュー", "ハンバーグ定食 1,100円", "焼き魚定食 980円", "14時以降はご注文いただけません。", "ドリンク付きは +200円"]
        let misread = ["ランチメニユー", "ハンバーグ定食 1,10O円", "焼き魚定食 930円", "14時以降はご注文いただけまぜん。", "ドリンク付きは +200円"]
        let image = try render(lines)
        let started = Date()
        let reply = try await APIClient().ask(OCRProofreading.input(misread), instructions: OCRProofreading.instructions,
                                              settings: settings(target: .simplifiedChinese), apiKey: key, timeout: 60, imageJPEG: image)
        let fixes = OCRProofreading.corrections(reply, lines: misread)
        save("proofreading", "用时 \(String(format: "%.1f", Date().timeIntervalSince(started))) 秒\n回复：\n\(reply)\n\n采用：\(fixes)")
        XCTAssertNil(fixes[4], "a correct line stays")
        XCTAssertEqual(fixes[2], lines[2], "the price is taken from the picture")
        XCTAssertGreaterThanOrEqual(fixes.count, 3, reply)
        for (index, text) in fixes { XCTAssertEqual(text, lines[index], "line \(index)") }
    }

    /// The dictionary's AI notes keep the entry's reading.
    func testDictionaryNotes() async throws {
        let entry = DictionaryEntry(id: "ja:1358280", language: .japanese, headword: "食べる", reading: "たべる",
                                    senses: [DictionarySense(pos: "一段动词 · 他动词", text: "吃；食用")])
        var report = ""
        for kind in DictionaryAIKind.allCases {
            let reply = try await APIClient().ask(DictionaryPrompts.input(kind, entry: entry, context: "朝ごはんを食べないで出かけた。"),
                                                  instructions: DictionaryPrompts.instructions(kind, entry: entry, language: .simplifiedChinese),
                                                  settings: settings(target: .simplifiedChinese), apiKey: key, timeout: 60)
            report += "## \(kind.title)\n\(reply)\n\n"
            XCTAssertFalse(reply.contains("**"), "plain text only")
        }
        save("dictionary", report)
    }

    /// AI 查词 for words the bundled dictionaries lack, then 变形 and 例句 on
    /// the entry it wrote.
    func testAILookup() async throws {
        var report = ""
        // SCREENREADER_LIVE_WORDS="ghosting" asks for fewer words.
        let chosen = ProcessInfo.processInfo.environment["SCREENREADER_LIVE_WORDS"]?.split(separator: ",").map(String.init)
        for word in chosen ?? ["ググる", "エモい", "ghosting", "doomscrolling", "qwzxkv"] {
            let reply = try await APIClient().ask(DictionaryAILookup.input(word),
                instructions: DictionaryAILookup.instructions(language: DictionaryAILookup.readerLanguage(for: word, target: .simplifiedChinese)),
                settings: settings(target: .simplifiedChinese), apiKey: key, timeout: 60)
            report += "## \(word)\n\(reply)\n"
            let parsed = DictionaryAILookup.parse(reply, query: word)
            if word == "qwzxkv" {
                if case .notAWord? = parsed {} else { XCTFail("not a word: \(reply)") }
                continue
            }
            guard case .entry(let entry)? = parsed else { XCTFail("no entry for \(word): \(reply)"); continue }
            report += "→ \(entry.headword) \(entry.reading ?? "-") [\(entry.aiLanguage ?? "")] \(entry.senses.map { $0.pos + " " + $0.text }.joined(separator: " / "))\n"
            if word == "ググる" || word == "ghosting" {
                for kind in [DictionaryAIKind.forms, .explain, .examples, .synonyms] {
                    let note = try await APIClient().ask(DictionaryPrompts.input(kind, entry: entry, context: nil),
                        instructions: DictionaryPrompts.instructions(kind, entry: entry, language: .simplifiedChinese),
                        settings: settings(target: .simplifiedChinese), apiKey: key, timeout: 60)
                    report += "### \(kind.title)\n\(note)\n"
                    XCTAssertFalse(note.contains("**"), "plain text only")
                }
            }
            report += "\n"
        }
        save("ai-lookup", report)
    }

    private func render(_ lines: [String]) throws -> Data {
        let width = 900, height = 120 + lines.count * 90
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Hiragino Sans" as CFString, 40, nil)
        for (index, line) in lines.enumerated() {
            let text = NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1)])
            context.textPosition = CGPoint(x: 40, y: CGFloat(height - 90 - index * 90))
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

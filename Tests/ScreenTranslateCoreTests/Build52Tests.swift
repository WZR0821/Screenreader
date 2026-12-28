import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 3.0.0 (52): routine remarks no longer sit above the translation.
final class Build52Tests: XCTestCase {
    func testRoutineRemarksWaitInMore() {
        var result = TranslationResult(original: "お茶", translated: "茶", sourceLanguages: "日语", target: "中文",
                                       engine: "fixture", elapsed: 0)
        XCTAssertNil(result.cardNotices.note); XCTAssertNil(result.cardNotices.inline); XCTAssertNil(result.cardNotices.more)
        result.uncertainOCR = true
        XCTAssertEqual(result.cardNotices.more, TranslationResult.lowConfidenceNote)
        let switched = "原文是日语，已按语言优先级改译为中文。", guess = "原文像是荷兰语，读屏没有专门适配这种语言，已照常翻译，译文仅供参考。"
        let proofread = "部分文字不清晰，已让 AI 对照截图校正 3 处，仍可核对原文。"
        result.targetNote = guess + "\n" + switched
        result.warning = [proofread, TranslationResult.reviewTimedOutNote, "译文已生成，但翻译记录保存失败。",
                          TranslationResult.amountWarning].joined(separator: "\n")
        XCTAssertEqual(result.cardNotices.note, guess)
        XCTAssertEqual(result.cardNotices.inline, "译文已生成，但翻译记录保存失败。\n" + TranslationResult.amountWarning)
        XCTAssertEqual(result.cardNotices.more, [switched, proofread, TranslationResult.reviewTimedOutNote].joined(separator: "\n"))
    }

    func testTheRealNotesAreRecognised() {
        // The text is matched, so it must stay what the resolution writes.
        for (requested, target) in [(TargetLanguage.simplifiedChinese, TargetLanguage.japanese), (.japanese, .english)] {
            var settings = AppSettings(); settings.target = target
            var result = TranslationResult(original: "a", translated: "b", sourceLanguages: "", target: "", engine: nil, elapsed: 0)
            result.targetNote = TargetResolution(settings: settings, requested: requested).note
            XCTAssertNotNil(result.targetNote)
            XCTAssertNil(result.cardNotices.note); XCTAssertEqual(result.cardNotices.more, result.targetNote)
        }
    }
}

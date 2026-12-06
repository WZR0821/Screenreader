import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 2.3.1: an English browser warning was named Dutch and could not be
/// translated at all. The four tabs at the top read "Privacy en", and one
/// recognizer over the whole page judges it almost only by its first lines.
/// The lines now vote, and a guess among Latin or Cyrillic languages never
/// stops a translation: it only adds a note.
final class Release231Tests: XCTestCase {
    private let enabled = TargetLanguage.defaultEnabled

    /// The text 识图 read from the reported screenshot, with the three ways
    /// the cut-off tab titles come out.
    private func certificateWarning(tabs: String) -> String {
        """
        19:06
        云端浏览器
        点击证书页后输入绕过口令
        \(Array(repeating: "Privacy \(tabs)", count: 4).joined(separator: " "))
        Privac x +
        Not secure
        https://animate-onlineshop.jp
        Your connection is not private
        Attackers might be trying to steal your information from animate-onlineshop.jp (for example, passwords, messages, or credit cards). Learn more about this warning
        NET::ERR_CERT_COMMON_NAME_INVALID
        Hide advanced
        Reload
        animate-onlineshop.jp normally uses encryption to protect your information. When Chromium tried to connect to animate-onlineshop.jp this time, the website
        """
    }

    func testTheReportedEnglishPageIsEnglish() throws {
        for tabs in ["en", "er", "err"] {
            let text = certificateWarning(tabs: tabs)
            for origin in [LanguageGuess.Origin.external, .keyboard] {
                XCTAssertEqual(LanguageIdentification.identify(text, origin: origin), .supported(.english), "\(tabs) \(origin)")
                XCTAssertNil(try LanguageIdentification.check(text, origin: origin, enabled: enabled), "\(tabs) \(origin)")
            }
        }
    }

    func testOneShortLineFirstDoesNotDecideThePage() {
        let text = "Dit is een test\nThis page explains how to reset your password when you can no longer sign in to your account."
        XCTAssertEqual(LanguageIdentification.identify(text, origin: .keyboard), .supported(.english))
    }

    func testOtherLatinLanguagesAreStillNamed() {
        let dutch = "De trein naar Amsterdam Centraal vertrekt vandaag later door een storing aan het spoor.\nReizigers worden verzocht de borden op het perron in de gaten te houden."
        XCTAssertEqual(LanguageIdentification.identify(dutch, origin: .external), .unsupported("nl"))
        let italian = "Buongiorno, vorrei prenotare un tavolo per due persone per questa sera alle otto."
        XCTAssertEqual(LanguageIdentification.identify(italian, origin: .keyboard), .unsupported("it"))
        XCTAssertEqual(LanguageIdentification.identify("Le train régional pour Lyon a environ vingt minutes de retard en raison d'une panne technique.",
                                                       origin: .keyboard), .supported(.french))
    }

    func testAGuessAmongLatinLanguagesNeverStops() throws {
        let dutch = "De trein naar Amsterdam Centraal vertrekt vandaag later door een storing aan het spoor.\nReizigers worden verzocht de borden op het perron in de gaten te houden."
        let note = try XCTUnwrap(try LanguageIdentification.check(dutch, origin: .external, enabled: enabled))
        XCTAssertTrue(note.contains("荷兰语") && note.contains("已照常翻译"), note)
        // A Latin language that is off: translated, with a hint to turn it on.
        let french = "Le train régional pour Lyon a environ vingt minutes de retard en raison d'une panne technique."
        let hint = try XCTUnwrap(try LanguageIdentification.check(french, origin: .keyboard, enabled: enabled))
        XCTAssertTrue(hint.contains("法语") && hint.contains("设置 › 语言"), hint)
        XCTAssertNil(try LanguageIdentification.check(french, origin: .keyboard, enabled: enabled + [.french]))
    }

    func testScriptsReadOnlyWithTheirLanguageStillStop() {
        // Korean and Thai are told by their script, not guessed.
        XCTAssertThrowsError(try LanguageIdentification.check("오늘은 날씨가 정말 좋네요. 같이 산책하러 갈까요?", origin: .keyboard, enabled: enabled)) {
            XCTAssertEqual(($0 as? TranslationError)?.disabledLanguage, .korean)
        }
        XCTAssertThrowsError(try LanguageIdentification.check("วันนี้อากาศดีมาก เราไปเดินเล่นกันไหม", origin: .keyboard, enabled: enabled))
        // Cyrillic needs Russian on to be read; then which Cyrillic language is only a guess.
        let ukrainian = "Потяг до Львова затримується приблизно на двадцять хвилин через технічну несправність."
        XCTAssertThrowsError(try LanguageIdentification.check("Здравствуйте! Поезд прибывает на станцию в десять часов утра.",
                                                              origin: .keyboard, enabled: enabled)) {
            XCTAssertEqual(($0 as? TranslationError)?.disabledLanguage, .russian)
        }
        XCTAssertNoThrow(try LanguageIdentification.check(ukrainian, origin: .keyboard, enabled: enabled + [.russian]))
        // Whatever Cyrillic language is guessed, the way forward is turning Russian on.
        XCTAssertThrowsError(try LanguageIdentification.check(ukrainian, origin: .keyboard, enabled: enabled)) {
            XCTAssertEqual(($0 as? TranslationError)?.disabledLanguage, .russian)
            XCTAssertTrue($0.localizedDescription.contains("西里尔字母"), $0.localizedDescription)
        }
        XCTAssertTrue(TranslationError.languageNotEnabled(.korean).localizedDescription.hasPrefix("识别到韩语"))
    }

    func testLinksAndCodesDoNotVote() {
        XCTAssertEqual(LanguageIdentification.latinWords("Visit https://example.nl/info or mail info@example.nl, ERR_CERT 404 animate-onlineshop.jp now."),
                       ["Visit", "or", "mail", "now"])
        XCTAssertEqual(LanguageIdentification.latinWords("(for example, passwords, don't) 你好"), ["for", "example", "passwords", "don't"])
        XCTAssertTrue(LanguageIdentification.readsAsEnglish(LanguageIdentification.latinWords(
            "Attackers might be trying to steal your information from this site. Learn more about this warning")))
        XCTAssertFalse(LanguageIdentification.readsAsEnglish(LanguageIdentification.latinWords(
            "De trein naar Amsterdam Centraal vertrekt vandaag later door een storing aan het spoor.")))
    }

    func testNotesJoin() {
        XCTAssertNil(LanguageIdentification.joined(nil, nil))
        XCTAssertEqual(LanguageIdentification.joined("a", nil), "a")
        XCTAssertEqual(LanguageIdentification.joined("a", "", "b"), "a\nb")
    }
}

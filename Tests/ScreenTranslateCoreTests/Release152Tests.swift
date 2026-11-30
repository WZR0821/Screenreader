import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 1.5.2: 对照原文 is a button on the page and on the result card that starts
/// off; the setting only decides whether it starts pressed (默认对照原文),
/// under a new key so the old 逐行对照原文 choice does not carry over.
final class Release152Tests: XCTestCase {
    func testDefaultOriginalUsesANewKeyAndStartsOff() throws {
        XCTAssertFalse(ReaderPreferences().showOriginal)
        var reader = ReaderPreferences(); reader.showOriginal = true
        let json = String(decoding: try JSONEncoder().encode(reader), as: UTF8.self)
        XCTAssertTrue(json.contains("\"showOriginalByDefault\":true"), json)
        XCTAssertFalse(json.contains("\"showOriginal\":"), json)
        XCTAssertEqual(try JSONDecoder().decode(ReaderPreferences.self, from: Data(json.utf8)), reader)
    }

    func testTheOldChoiceDoesNotCarryOver() throws {
        let old = try JSONDecoder().decode(ReaderPreferences.self, from: Data(#"{"showOriginal":true,"font":"serif"}"#.utf8))
        XCTAssertFalse(old.showOriginal)
        XCTAssertEqual(old.font, .serif, "Other reader choices stay")
    }
}

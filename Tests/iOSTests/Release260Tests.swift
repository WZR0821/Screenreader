import XCTest
import UIKit
import SwiftUI
@testable import ScreenTranslate

@MainActor
final class Release260Tests: XCTestCase {
    func testCardKeepsShortTextAtChosenSizeAndFitsLongTextOnThreeTimesDisplays() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive cards require iOS 26") }
        func height(lines: Int, points: Double) -> CGFloat {
            let content = Array(repeating: "一行译文", count: lines).joined(separator: "\n")
            let result = TranslationResult(original: "Source", translated: content, sourceLanguages: "英语",
                                           target: "中文", engine: "fixture", elapsed: 0)
            let reader = ReaderPreferences(spacing: .relaxed, customFontSize: points)
            let card = ReaderCardBody(layout: CardReadingLayout(result), reader: reader, paired: true)
                .environment(\.displayScale, 3).dynamicTypeSize(.large)
            return UIHostingController(rootView: card).sizeThatFits(in: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude)).height
        }
        XCTAssertGreaterThan(height(lines: 3, points: 24), height(lines: 3, points: 16))
        let long = height(lines: 88, points: 24)
        XCTAssertGreaterThan(long, 1300, "长文仍应完整呈现")
        XCTAssertLessThan(long, 2400)
        XCTAssertLessThan(height(lines: 500, points: 24), 2400)
    }

    @available(iOS 26, *)
    private func visibleLines(_ session: ReaderSession) -> [OriginalPairing.Pair] {
        let snippet = ReaderSnippet(session: session)
        guard let layout = snippet.reading else { return [] }
        return layout.rows.flatMap { $0.blocks }.flatMap { layout.lines(for: $0, paired: snippet.original == true) }
    }

    func testCardKeepsEntireTextAndLineBreaks() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive cards require iOS 26") }
        let id = UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        let store = SettingsStore(defaults: defaults, keychain: KeychainStore(service: id))
        for input in ["", String(repeating: "👨‍👩‍👧‍👧ひらがな · école\n\n", count: 25),
                      String(repeating: "long unbroken line", count: 300), "\n\n\n\n\n\n"] {
            let value = TranslationResult(original: "Original", translated: input,
                sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0)
            let session = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
            defer { session.close() }
            XCTAssertEqual(visibleLines(session), [.init(original: nil, translation: input)])
            await session.select("flip")
            XCTAssertEqual(visibleLines(session), [.init(original: "Original", translation: input)])
            XCTAssertEqual(session.result, value)
            await session.select("flip")
            XCTAssertEqual(visibleLines(session), [.init(original: nil, translation: input)])
        }
    }

    func testCardShowsWholeRevisionAndIsolatesSessions() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive cards require iOS 26") }
        let id = UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        let store = SettingsStore(defaults: defaults, keychain: KeychainStore(service: id))
        let value = TranslationResult(original: "Hello", translated: String(repeating: "译文。", count: 100),
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0)
        let old = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
        await old.select("flip")
        XCTAssertTrue(old.originalVisible)
        XCTAssertEqual(visibleLines(old), [.init(original: "Hello", translation: value.translated)])
        var revision = value
        revision.translated = String(repeating: "重译后的全文。", count: 100)
        try old.commit(value, revision)
        XCTAssertTrue(old.originalVisible)
        XCTAssertEqual(visibleLines(old), [.init(original: "Hello", translation: revision.translated)])
        let next = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
        defer { next.close() }
        await old.select("flip")
        XCTAssertNil(ReaderSession.find(old.id.uuidString))
        XCTAssertFalse(next.originalVisible)
        XCTAssertEqual(visibleLines(next), [.init(original: nil, translation: value.translated)])
        XCTAssertTrue(store.history.isEmpty)
    }

    func testCardStartsWithReaderPreferenceAndToggleIsLocal() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive cards require iOS 26") }
        let id = UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        let store = SettingsStore(defaults: defaults, keychain: KeychainStore(service: id))
        var settings = store.settings
        settings.reader = .init(textSize: .large, spacing: .relaxed, showOriginal: true, font: .serif, emphasized: true)
        try store.save(settings, keys: [:])
        let value = TranslationResult(original: "Tea\nCoffee", translated: "茶\n咖啡",
            sourceLanguages: "英语", target: "中文", engine: "fixture", elapsed: 0)
        let session = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
        let expected: [OriginalPairing.Pair] = [.init(original: "Tea", translation: "茶"), .init(original: "Coffee", translation: "咖啡")]
        XCTAssertEqual(ReaderSnippet(session: session).reader, settings.reader)
        XCTAssertEqual(visibleLines(session), expected)
        await session.select("flip")
        XCTAssertEqual(visibleLines(session), [.init(original: nil, translation: value.translated)])
        XCTAssertTrue(store.settings.reader.showOriginal)
        let next = ReaderSession.begin(value, image: nil, store: store, resultCard: true)
        defer { next.close() }
        XCTAssertEqual(visibleLines(next), expected)
        XCTAssertNil(ReaderSnippet(session: nil).original)
    }

    func testEmbeddedSelectionExtensionsAndSignedShortcuts() throws {
        let app = Bundle.main.bundleURL
        for name in ["读屏弹窗", "读屏文字"] {
            let bytes = try Data(contentsOf: app.appendingPathComponent(name + ".shortcut"))
            XCTAssertEqual(String(decoding: bytes.prefix(4), as: UTF8.self), "AEA1")
        }
        let share = try XCTUnwrap(Bundle(url: app.appendingPathComponent("PlugIns/TranslateShare.appex")))
        let info = try XCTUnwrap(share.infoDictionary?["NSExtension"] as? [String:Any])
        XCTAssertEqual(info["NSExtensionPointIdentifier"] as? String, "com.apple.share-services")
        let provider = try XCTUnwrap(Bundle(url: app.appendingPathComponent("Extensions/TranslateProvider.appex")))
        let attributes = try XCTUnwrap(provider.infoDictionary?["EXAppExtensionAttributes"] as? [String:String])
        XCTAssertEqual(attributes["EXExtensionPointIdentifier"], "com.apple.public.translation-ui-provider")
        XCTAssertEqual(Bundle.main.infoDictionary?["com.apple.developer.translation-ui-provider.network-access"] as? Bool, true)
    }
}

extension Release260Tests {
    func testCardControlsDoNotChangeDefaultsOrTranslateAgain() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive cards require iOS 26") }
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults, keychain: KeychainStore(service: name))
        var settings = store.settings
        settings.imageOverlay = true
        settings.reader.showJapaneseFurigana = false
        try store.save(settings, keys: [:])
        let text = "今日、学校で日本語の文章を読みます。"
        let value = TranslationResult(original: "Today", translated: text, sourceLanguages: "英语", target: "日语",
            engine: "fixture", elapsed: 0.7, imageMode: .text, mode: .professional,
            blocks: [.init(id: 1, text: text, original: "Today", sourceBox: .init(x: 0.1, y: 0.6, width: 0.7, height: 0.1))])
        let session = ReaderSession.begin(value, image: Data([0]), store: store, resultCard: true, timing: "共 0.7 秒")
        defer { session.close() }
        XCTAssertEqual(session.timing, "共 0.7 秒")
        await session.select("flip")
        await session.select("ruby")
        XCTAssertTrue(session.reader.showJapaneseFurigana)
        XCTAssertNotEqual(JapaneseFurigana.inlineReading(text), text)
        await session.select("picture")
        XCTAssertEqual(session.presentation, .translatedImage)
        await session.select("compare-picture")
        XCTAssertEqual(session.presentation, .sourceImage)
        await session.select("read")
        XCTAssertEqual(session.presentation, .reading)
        XCTAssertTrue(session.originalVisible)
        XCTAssertFalse(store.settings.reader.showJapaneseFurigana)
        XCTAssertEqual(session.result, value)
        XCTAssertTrue(store.history.isEmpty)
        await session.select("source")
        await session.select("flip")
        XCTAssertTrue(session.originalVisible)
        XCTAssertEqual(session.page, .source)
    }
}

import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 2.3 against DeepSeek, run by hand on the Mac only:
///
///     SCREENREADER_LIVE=1 SCREENREADER_LIVE_OUT=/path swift test --filter Live230Tests
///
/// 识图 asks the model to read the pieces as one picture and keep each
/// translation about as long as its source. This sends the same pieces with
/// and without that request and writes both answers side by side.
/// The key is read from ~/.config/deepseek/api_key and never printed.
final class Live230Tests: XCTestCase {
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

    private func settings(overlay: Bool) -> AppSettings {
        var value = AppSettings()
        value.activate(AIProvider.deepSeek.rawValue)
        value.configuration.model = "deepseek-flash"
        value.target = .simplifiedChinese; value.source = .automatic
        value.enabledLanguages = TargetLanguage.allCases
        value.imageOverlay = overlay
        return value
    }

    /// Pieces one under another, as 识图 reads them off a screenshot.
    private func blocks(_ texts: [String]) -> [ReadingBlock] {
        texts.enumerated().map { index, text in
            let y = 0.92 - Double(index) * 0.06
            return ReadingBlock(id: index + 1, text: text, original: text,
                                sourceBox: OCRTextBox(x: 0.06, y: y, width: min(0.88, 0.02 * Double(text.count) + 0.08), height: 0.025),
                                sourceLineHeight: 0.025, sourceLineCount: 1)
        }
    }

    private static let scenes: [(name: String, pieces: [String])] = [
        ("菜单", ["Breakfast menu", "Freshly made every morning.", "Served until noon.", "Drinks", "Coffee", "Tea",
                 "Orange juice", "Soda", "Quantity", "Information", "Order before 11:30.", "Add to cart"]),
        ("登录页", ["Welcome back", "Email", "Password", "Forgot password?", "Sign in", "Continue with Apple",
                  "Don't have an account? Sign up", "By continuing, you agree to our Terms and Privacy Policy."]),
        ("购物页", ["カートに入れる", "送料無料", "在庫あり", "ポイント10倍", "レビューを書く", "お気に入りに追加",
                  "あと1点", "今すぐ購入", "お届け予定：明日"]),
        ("设置页", ["Settings", "Notifications", "Allow notifications", "Sounds", "Badges", "Show previews",
                  "When unlocked", "Notification grouping", "Automatic"]),
    ]

    func testOverlayWordingFitsThePicture() async throws {
        var report = "识图提示词开 / 关，同一批片段（DeepSeek deepseek-flash，思考按 2.3 默认）\n"
        var shorter = 0, total = 0
        for scene in Self.scenes {
            let pieces = blocks(scene.pieces)
            let text = scene.pieces.joined(separator: "\n")
            var answers: [Bool: (blocks: [String], seconds: Double)] = [:]
            for overlay in [false, true] {
                let chosen = settings(overlay: overlay).forAI(text: text, blocks: pieces)
                let started = Date()
                let result = try await APIClient().translate(text, settings: chosen, apiKey: key, timeout: 60, fromImageText: true,
                                                             preserveBlocks: true, readingBlocks: pieces)
                let translated = try XCTUnwrap(result.blocks, "\(scene.name) overlay \(overlay): no pieces")
                answers[overlay] = (translated.map(\.text), Date().timeIntervalSince(started))
            }
            let off = answers[false]!, on = answers[true]!
            XCTAssertEqual(on.blocks.count, off.blocks.count, scene.name)
            let offLength = off.blocks.joined().count, onLength = on.blocks.joined().count
            total += 1; if onLength <= offLength { shorter += 1 }
            report += "\n## \(scene.name)：关 \(offLength) 字 \(String(format: "%.1f", off.seconds)) 秒 · 开 \(onLength) 字 \(String(format: "%.1f", on.seconds)) 秒\n"
            for index in 0..<max(off.blocks.count, on.blocks.count) {
                let source = index < scene.pieces.count ? scene.pieces[index] : "—"
                let a = index < off.blocks.count ? off.blocks[index] : "—", b = index < on.blocks.count ? on.blocks[index] : "—"
                report += "- \(source) → 关：\(a) ｜ 开：\(b)\n"
            }
        }
        report += "\n开提示词后总字数不多于关的场景：\(shorter)/\(total)\n"
        if let output {
            try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try Data(report.utf8).write(to: output.appendingPathComponent("overlay-wording.md"))
        }
        print(report)
    }
}

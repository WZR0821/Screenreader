#if DEBUG
import notify
import Foundation
import Security
import SwiftUI
import UIKit

/// Deterministic UI-test transport. This code is excluded from Release builds.
enum DebugFixtures {
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--ui-test") }
    static var mode: String {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--fixture-error") ? "error" : "success"
    }

    @MainActor static func makeDictionary() -> DictionaryService {
        let suite = "ScreenTranslate.UITest.Dictionary"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenTranslate.UITest.Dictionary")
        try? FileManager.default.removeItem(at: directory)
        return DictionaryService(directory: directory, defaults: defaults)
    }

    @MainActor static func makeStore() -> SettingsStore {
        let suite = "ScreenTranslate.UITest"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        // A system snippet can retry several network calls internally. Keep
        // replying with blanks until the UI test has seen the retry button.
        if ProcessInfo.processInfo.arguments.contains("--fixture-card-empty") {
            var token: Int32 = -1
            notify_register_dispatch("com.raydon.ScreenTranslate.uitest.card.resume", &token, .main) { _ in
                UserDefaults(suiteName: "ScreenTranslate.UITest")?.set(true, forKey: "resumeCardReplies")
            }
        }
        Task { await TranslationPipeline.clearCaches() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenTranslate.UITest")
        try? FileManager.default.removeItem(at: directory)
        let keychain = KeychainStore(service: suite)
        // Keys left by an earlier run must not show up as providers in this one.
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: suite] as CFDictionary)
        let store = SettingsStore(defaults: defaults, directory: directory, keychain: keychain)
        var settings = AppSettings()
        settings.target = .simplifiedChinese // Keep deterministic fixture output in Chinese.
        if ProcessInfo.processInfo.arguments.contains("--fixture-swap-stream") || batchedQuick { settings.source = .english }
        if ProcessInfo.processInfo.arguments.contains("--fixture-defaults") { return store }
        settings.provider = .custom
        settings.configuration.baseURL = "https://fixture.invalid/v1"
        settings.configuration.model = "ui-test-model"
        settings.actionLanguagePicker = ProcessInfo.processInfo.arguments.contains("--fixture-language-card")
        settings.askModeInShortcuts = ProcessInfo.processInfo.arguments.contains("--fixture-askmode")
        // The long fixture answers in Chinese whatever it is asked. Its test takes a
        // screenshot of a Chinese screen, which 语言优先级 would send to Japanese.
        if ProcessInfo.processInfo.arguments.contains("--fixture-long") { settings.smartTarget = false }
        // The fixture answers each protocol differently: keep the layout fixed
        // instead of letting 自动 choose by the text.
        settings.aiLayout = .concise
        if ProcessInfo.processInfo.arguments.contains("--fixture-layout") { settings.mode = .professional; settings.aiLayout = .detailed }
        // 总是精细 with the ordinary fixture replies (第N块).
        if ProcessInfo.processInfo.arguments.contains("--fixture-detailed") { settings.mode = .professional; settings.aiLayout = .detailed }
        settings.imageOverlay = ProcessInfo.processInfo.arguments.contains("--fixture-image-overlay")
        if ProcessInfo.processInfo.arguments.contains("--fixture-japanese") {
            settings.mode = .professional; settings.aiLayout = .detailed; settings.source = .japanese
        }
        settings.visualProofread = ProcessInfo.processInfo.arguments.contains("--fixture-proofread")
        if ProcessInfo.processInfo.arguments.contains("--fixture-reader") {
            settings.reader = .init(textSize: .large, spacing: .relaxed, showOriginal: true)
            settings.appearance = .light; settings.accentTheme = .blue
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-dark") { settings.appearance = .dark }
        // 2.4: a theme colour to look at the glass with, e.g. --fixture-accent=graphite.
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--fixture-accent=") }),
           let accent = AccentTheme(rawValue: String(argument.dropFirst("--fixture-accent=".count))) {
            settings.accentTheme = accent
        }
        // 2.3.1: 识图 through the system translation, which the fixture answers on the simulator.
        if ProcessInfo.processInfo.arguments.contains("--fixture-image-system") { settings.imageEngine = .system }
        if ProcessInfo.processInfo.arguments.contains("--fixture-reader-collapsed") { settings.reader.showOriginal = false }
        if ProcessInfo.processInfo.arguments.contains("--fixture-furigana") {
            settings.target = .japanese
            settings.reader.customFontSize = 24
            settings.reader.customLineSpacing = 7
        }
        try? store.save(settings, keys: [AIProvider.custom.rawValue: "ui-test-key"])
        if ProcessInfo.processInfo.arguments.contains("--fixture-furigana") {
            let blocks: [ReadingBlock] = [
                .init(id: 1, text: "日本語の読み方", kind: .heading),
                .init(id: 2, text: "今日、学校で日本語の文章を読みます。食べ物の取り扱い方法を確認してください。", kind: .paragraph),
                .init(id: 3, text: "• 新しい言葉を覚える。", kind: .listItem),
                .init(id: 4, text: "商品\t料金\t説明", kind: .tableHeader),
                .init(id: 5, text: "紅茶\t三百円\t温かい飲み物", kind: .tableRow),
                .init(id: 6, text: "図書\t無料\t日本語の本", kind: .tableRow),
                .init(id: 7, text: "最後の段落まで読むことができます。", kind: .paragraph)
            ]
            try? store.record(TranslationResult(original: "Japanese reading sample", translated: blocks.map(\.text).joined(separator: "\n\n"),
                sourceLanguages: "英语", target: "日语", engine: "UI fixture", elapsed: 0.2, mode: .professional, blocks: blocks))
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-history-limit") {
            for index in 1...12 {
                try? store.record(TranslationResult(original: "Entry \(index)", translated: "示例 \(index)",
                    sourceLanguages: "英语", target: "中文", engine: "UI fixture", elapsed: 0.2, mode: .quick))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-history") {
            for (original, translated) in [("Coffee is ready.", "咖啡煮好了。"), ("The train arrives at 10.", "列车十点到达。"), ("Open the window.", "请打开窗户。")] {
                try? store.record(TranslationResult(original: original, translated: translated,
                    sourceLanguages: "英语", target: "中文", engine: "UI fixture", elapsed: 0.2, mode: .quick))
            }
        }
        // 速度记录 lives beside the test settings, never in the real defaults.
        SpeedLog.defaults = defaults
        if ProcessInfo.processInfo.arguments.contains("--fixture-speedlog") {
            let now = Date()
            let samples: [(String, [(String, Double?)], Double, Double)] = [
                ("操作按钮 · 快速", [("识字", 0.42), ("系统翻译", 0.61)], 1.08, 40),
                ("App · AI", [("识字", 0.55), ("首字", 0.9), ("AI 翻译", 2.7)], 3.31, 300),
                ("操作按钮 · 快速", [("识字", 0.38), ("系统翻译", 0.57)], 0.98, 900),
                ("App · 识图", [("识字", 0.6), ("系统翻译（先显示）", 0.7), ("AI 翻译", 3.4)], 4.1, 3_600),
                ("操作按钮 · AI", [("识字", 0.5), ("AI 翻译", 3.9)], 4.5, 7_200)
            ]
            for sample in samples.reversed() {
                SpeedLog.add(SpeedRecord(route: sample.0, stages: sample.1, total: sample.2, date: now.addingTimeInterval(-sample.3)))
            }
        }
        return store
    }

    static func client() -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DebugFixtureURLProtocol.self]
        return APIClient(session: URLSession(configuration: configuration))
    }

    /// 快速 in UI tests: the simulator has no system translation.
    static func quickTranslation(_ text: String, target: TargetLanguage) -> String {
        "［\(target.title)］" + text
    }

    // Use the same batch reducer and preview as the system session. The
    // test arms a single touch to release the outstanding responses, so a
    // slow simulator cannot move completion outside the press.
    static let batchedQuick = enabled && ProcessInfo.processInfo.arguments.contains("--fixture-quick-batch")
    @MainActor private static var quickRequests = 0
    @MainActor private static var releaseQuick: CheckedContinuation<Void, Never>?
    @MainActor private static var quickToken: Int32 = -1

    @MainActor static func quickDividerDown() {
        guard let waiting = releaseQuick else { return }
        var armed: Int32 = 0
        guard notify_check(quickToken, &armed) == 0, armed != 0 else { return }
        releaseQuick = nil
        waiting.resume()
    }

    static func quickCompletedDuringPress() {
        notify_post("com.raydon.ScreenTranslate.uitest.quick.held")
    }

    @MainActor static func quickBatch(_ job: QuickTranslator.Job,
                                     progress: @escaping @MainActor (Int, [Int: String]) -> Void) async throws -> TranslationOutput {
        quickRequests += 1
        notify_post("com.raydon.ScreenTranslate.uitest.quick.request")
        let forward = quickRequests == 1
        let english = ["Red.", "Blue.", "Green."]
        let chinese = ["红色。", "蓝色。", "绿色。"]
        let input = forward ? english : chinese
        let output = forward ? chinese : english
        guard quickRequests <= 2, job.text == input.joined(separator: "\n"),
              job.source == (forward ? .english : .simplifiedChinese),
              job.target == (forward ? .simplifiedChinese : .english) else {
            throw TranslationError.incompleteSystemTranslation
        }
        let work = LocalWork(job.text, blocks: nil)
        guard work.requests.map(\.text) == input else { throw TranslationError.incompleteSystemTranslation }
        let reply = try await work.run(progress: progress, batch: { rows, accept in
            if forward {
                var initial: Int32 = 0
                guard notify_register_check("com.raydon.ScreenTranslate.uitest.quick.arm", &quickToken) == 0 else {
                    throw TranslationError.incompleteSystemTranslation
                }
                defer { notify_cancel(quickToken); quickToken = -1 }
                notify_check(quickToken, &initial)
                accept(rows[0].index, output[0])
                await withCheckedContinuation { releaseQuick = $0 }
            } else {
                accept(rows[0].index, output[0])
            }
            accept(rows[2].index, output[2])
            accept(rows[1].index, output[1])
        }, single: { _ in throw TranslationError.incompleteSystemTranslation })
        return reply.output
    }

    /// 2.3: the breakfast menu on the surfaces a real screen has — a gradient
    /// banner, a photo, a cream card, a dark list, a tinted band and a red
    /// button — for lifting the text off the picture (`--fixture-scene`, and
    /// the Quick Look test).
    @MainActor static func sceneImage() -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1800), format: format).pngData { context in
            let cg = context.cgContext
            UIColor(white: 0.97, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 1800))
            func text(_ value: String, _ x: Double, _ y: Double, _ size: Double, _ color: UIColor, bold: Bool = false) {
                let shadow = NSShadow(); shadow.shadowColor = UIColor(white: 0, alpha: color == .white ? 0.45 : 0)
                shadow.shadowBlurRadius = 3; shadow.shadowOffset = CGSize(width: 0, height: 1)
                (value as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                    .font: bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size),
                    .foregroundColor: color, .shadow: shadow])
            }
            let space = CGColorSpaceCreateDeviceRGB()
            let banner = CGGradient(colorsSpace: space, colors: [UIColor(red: 0.13, green: 0.36, blue: 0.78, alpha: 1).cgColor,
                                                                 UIColor(red: 0.55, green: 0.24, blue: 0.70, alpha: 1).cgColor] as CFArray, locations: nil)!
            cg.saveGState(); cg.clip(to: CGRect(x: 0, y: 60, width: 900, height: 120))
            cg.drawLinearGradient(banner, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 900, y: 0), options: []); cg.restoreGState()
            text("Breakfast menu", 50, 90, 48, .white, bold: true)
            // A “photo”: warm blotches of light and shade.
            var seed: UInt64 = 11
            func next() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 40) / CGFloat(1 << 24) }
            UIColor(red: 0.45, green: 0.30, blue: 0.20, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 180, width: 900, height: 120))
            for _ in 0..<160 {
                UIColor(red: 0.45 + 0.35 * next(), green: 0.28 + 0.25 * next(), blue: 0.15 + 0.15 * next(), alpha: 0.55).setFill()
                let size = 20 + 50 * next()
                UIBezierPath(ovalIn: CGRect(x: next() * 900 - 20, y: 180 + next() * 120 - size / 2, width: size, height: size)).fill()
            }
            text("Freshly made every morning.", 50, 200, 30, .white)
            text("Served until noon.", 50, 240, 30, .white)
            let cream = UIBezierPath(roundedRect: CGRect(x: 30, y: 360, width: 840, height: 100), cornerRadius: 14)
            UIColor(red: 0.98, green: 0.93, blue: 0.84, alpha: 1).setFill(); cream.fill()
            UIColor(red: 0.62, green: 0.42, blue: 0.28, alpha: 1).setStroke(); cream.lineWidth = 3; cream.stroke()
            text("Drinks", 50, 380, 44, UIColor(red: 0.36, green: 0.22, blue: 0.12, alpha: 1), bold: true)
            UIColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 30, y: 480, width: 840, height: 420), cornerRadius: 18).fill()
            UIColor(white: 0.32, alpha: 1).setFill()
            for y in [585.0, 695, 805] { context.fill(CGRect(x: 50, y: y, width: 800, height: 2)) }
            text("Coffee", 50, 500, 32, .white); text("450 yen", 680, 500, 32, UIColor(red: 1, green: 0.78, blue: 0.35, alpha: 1))
            text("Tea", 50, 610, 32, .white); text("Orange juice", 50, 720, 32, .white); text("Soda", 50, 830, 32, .white)
            text("Quantity", 50, 960, 32, .darkGray); text("1", 760, 960, 32, .darkGray)
            UIColor(red: 0.88, green: 0.93, blue: 0.99, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 1080, width: 900, height: 90))
            text("Information", 50, 1100, 44, UIColor(red: 0.07, green: 0.22, blue: 0.45, alpha: 1), bold: true)
            text("Order before 11:30.", 50, 1200, 30, .gray)
            text("Offer ends on 2026/10/06.", 50, 1240, 30, .gray)
            UIColor(red: 0.80, green: 0.10, blue: 0.14, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 30, y: 1500, width: 840, height: 84), cornerRadius: 42).fill()
            text("Add to cart", 50, 1520, 34, .white, bold: true)
        }
    }

    /// 2.3.1: the page that was named Dutch. A browser's certificate warning
    /// in English under four tabs cut to "Privacy en" (en is Dutch for "and").
    @MainActor static func certificateWarningImage() -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1800), format: format).pngData { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 1800))
            func text(_ value: String, _ x: Double, _ y: Double, _ size: Double, _ color: UIColor = .darkGray, bold: Bool = false) {
                (value as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                    .font: bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size), .foregroundColor: color])
            }
            UIColor.black.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 230))
            text("19:06", 60, 40, 34, .white, bold: true)
            text("云端浏览器", 360, 120, 34, .white, bold: true)
            text("点击证书页后输入绕过口令", 300, 170, 24, .lightGray)
            UIColor(white: 0.92, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 230, width: 900, height: 80))
            for (index, x) in [24.0, 180, 336, 492].enumerated() {
                text("Privacy en", x, 252, 26, .gray)
                if index < 3 { UIColor(red: 0.55, green: 0.70, blue: 0.95, alpha: 1).setFill(); context.fill(CGRect(x: x + 140, y: 255, width: 3, height: 30)) }
            }
            text("Privac  ×  +", 650, 252, 26, .black)
            text("Not secure", 240, 335, 26, UIColor(red: 0.80, green: 0.15, blue: 0.12, alpha: 1))
            text("https://animate-onlineshop.jp", 400, 335, 26, .darkGray)
            UIColor(red: 0.85, green: 0.20, blue: 0.17, alpha: 1).setFill()
            let warning = UIBezierPath(); warning.move(to: CGPoint(x: 160, y: 560)); warning.addLine(to: CGPoint(x: 220, y: 660))
            warning.addLine(to: CGPoint(x: 100, y: 660)); warning.close(); warning.fill()
            text("Your connection is not private", 100, 760, 42, .black)
            for (index, line) in ["Attackers might be trying to steal your information from",
                                  "animate-onlineshop.jp (for example, passwords,",
                                  "messages, or credit cards). Learn more about this",
                                  "warning"].enumerated() {
                text(line, 100, 850 + Double(index) * 46, 28, .darkGray)
            }
            text("NET::ERR_CERT_COMMON_NAME_INVALID", 100, 1080, 24, .gray)
            text("Hide advanced", 130, 1230, 28, .darkGray)
            UIColor(red: 0.10, green: 0.45, blue: 0.91, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 620, y: 1210, width: 170, height: 76), cornerRadius: 38).fill()
            text("Reload", 660, 1230, 28, .white)
            for (index, line) in ["animate-onlineshop.jp normally uses encryption to",
                                  "protect your information. When Chromium tried to",
                                  "connect to animate-onlineshop.jp this time, the website"].enumerated() {
                text(line, 100, 1360 + Double(index) * 46, 28, .darkGray)
            }
        }
    }

    /// 2.3.1: a notice in Dutch, a language 读屏 has no setting for.
    @MainActor static func dutchNoticeImage() -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1800), format: format).pngData { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 1800))
            func text(_ value: String, _ y: Double, _ size: Double, bold: Bool = false) {
                (value as NSString).draw(at: CGPoint(x: 60, y: y), withAttributes: [
                    .font: bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size), .foregroundColor: UIColor.black])
            }
            text("Storing op het spoor", 120, 44, bold: true)
            for (index, line) in ["De trein naar Amsterdam Centraal vertrekt vandaag",
                                  "later door een storing aan het spoor bij Utrecht.",
                                  "Reizigers worden verzocht de borden op het perron",
                                  "in de gaten te houden en de omroepberichten te volgen.",
                                  "Wij bieden onze excuses aan voor het ongemak."].enumerated() {
                text(line, 230 + Double(index) * 50, 30)
            }
        }
    }

    @MainActor static func menuImage(japanese: Bool, quantity: String = "1") -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1800), format: format).pngData { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 1800))
            func text(_ value: String, _ x: Double, _ y: Double, _ size: Double) {
                (value as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size), .foregroundColor: UIColor.black])
            }
            if japanese {
                text("ランチメニュー", 50, 100, 48)
                text("いずれかを抜く場合、ソースなしになります。", 50, 200, 28)
                text("あらかじめご了承ください。", 50, 242, 28)
                text("税込価格", 50, 350, 32); text("1,100円", 650, 350, 32)
                text("ドリンク（必須選択）", 50, 500, 42)
                text("コーヒー / Coffee", 50, 630, 32); text("450円（税込）", 650, 630, 30)
                text("紅茶 / Tea", 50, 730, 32); text("400円（税込）", 650, 730, 30)
                text("数量", 50, 880, 32); text(quantity, 760, 880, 32)
                text("ご利用条件", 50, 1050, 42)
                text("会員のみ利用可能。", 50, 1150, 30)
                text("クーポンは併用できません。", 50, 1192, 30)
                text("カートに追加する", 50, 1510, 34)
            } else {
                text("Breakfast menu", 50, 100, 48)
                text("Freshly made every morning.", 50, 200, 30)
                text("Served until noon.", 50, 240, 30)
                text("Drinks", 50, 380, 44)
                text("Coffee", 50, 500, 32); text("450 yen", 680, 500, 32)
                text("Tea", 50, 610, 32); text("Orange juice", 50, 720, 32); text("Soda", 50, 830, 32)
                text("Quantity", 50, 960, 32); text(quantity, 760, 960, 32)
                text("Information", 50, 1100, 44)
                text("Order before 11:30.", 50, 1200, 30)
                text("Offer ends on 2026/10/06.", 50, 1240, 30)
                text("Add to cart", 50, 1520, 34)
            }
        }
    }

    @MainActor private static var cardImageIndex = 0

    @MainActor static func image() -> Data {
        if ProcessInfo.processInfo.arguments.contains("--fixture-card-layout") {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 1350), format: format).pngData { context in
                UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1000, height: 1350))
                func row(_ cells: [String], y: Int) {
                    for (column, cell) in cells.enumerated() {
                        (cell as NSString).draw(at: CGPoint(x: 55 + column * 930 / cells.count, y: y),
                            withAttributes: [.font: UIFont.systemFont(ofSize: 36), .foregroundColor: UIColor.black])
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("--fixture-card-series") {
                    let pages = [["Breakfast menu", "Freshly made every morning."],
                                 ["Drinks", "Orange juice"], ["Information", "Order before 11:30."]]
                    let page = pages[cardImageIndex % pages.count]
                    cardImageIndex += 1
                    row([page[0]], y: 90)
                    row([page[1]], y: 170)
                    return
                }
                row(["Breakfast menu"], y: 90)
                row(["Freshly made every morning."], y: 155)
                row(["Drinks", "Quantity", "Information"], y: 290)
                row(["Coffee", "Tea"], y: 420)
                row(["Orange juice", "Soda"], y: 510)
                row(["Item", "Quantity", "Price"], y: 700)
                row(["Coffee", "2", "450 yen"], y: 790)
                row(["Tea", "1", "300 yen"], y: 880)
                row(["Order before 11:30."], y: 1100)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-cert") { return certificateWarningImage() }
        if ProcessInfo.processInfo.arguments.contains("--fixture-dutch") { return dutchNoticeImage() }
        if ProcessInfo.processInfo.arguments.contains("--fixture-review-table") {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 800), format: format).pngData { context in
                UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 800))
                for (row, cells) in [["Item", "Quantity", "Price"], ["Coffee", "2", "450 yen"], ["Tea", "1", "300 yen"]].enumerated() {
                    for (column, cell) in cells.enumerated() {
                        (cell as NSString).draw(at: CGPoint(x: 45 + column * 280, y: 100 + row * 90),
                            withAttributes: [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: UIColor.black])
                    }
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-vertical") {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 820), format: format).pngData { context in
                UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 600, height: 820))
                for (index, text) in ["日本語の縦書きです", "文字を確認します"].enumerated() {
                    for (row, glyph) in text.enumerated() {
                        (String(glyph) as NSString).draw(at: CGPoint(x: 420 - index * 180, y: 70 + row * 60),
                            withAttributes: [.font: UIFont.systemFont(ofSize: 40), .foregroundColor: UIColor.black])
                    }
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-japanese") {
            return menuImage(japanese: true)
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-chat") {
            // A chat screen: centred title and times, bubbles on both sides,
            // wrapped lines inside the bubbles, a small 已读 on the right.
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 804, height: 1748), format: format).pngData { context in
                UIColor(white: 0.93, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 804, height: 1748))
                func text(_ value: String, _ x: Double, _ y: Double, _ size: Double, gray: Bool = false, bold: Bool = false, right: Bool = false, center: Bool = false) {
                    let font = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
                    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: gray ? UIColor.gray : UIColor.black]
                    let width = (value as NSString).size(withAttributes: attributes).width
                    (value as NSString).draw(at: CGPoint(x: center ? 402 - width / 2 : (right ? x - width : x), y: y), withAttributes: attributes)
                }
                func bubble(_ lines: [String], y: Double, right: Bool) {
                    let size = 30.0
                    let widths = lines.map { ($0 as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size)]).width }
                    let width = (widths.max() ?? 0) + 40, height = Double(lines.count) * 44 + 28
                    let x = right ? 690 - width : 114
                    (right ? UIColor(red: 0.58, green: 0.92, blue: 0.42, alpha: 1) : UIColor.white).setFill()
                    UIBezierPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: 12).fill()
                    UIColor(red: right ? 0.53 : 0.88, green: right ? 0.66 : 0.6, blue: right ? 0.8 : 0.65, alpha: 1).setFill()
                    context.fill(CGRect(x: right ? 710 : 24, y: y, width: 72, height: 72))
                    for (index, line) in lines.enumerated() { text(line, x + 20, y + 14 + Double(index) * 44, size) }
                }
                text("山田 由美", 0, 90, 34, bold: true, center: true)
                text("昨天 下午 3:20", 0, 190, 22, gray: true, center: true)
                bubble(["お疲れさまです！明日の打ち合", "わせ、10時からで大丈夫ですか？"], y: 250, right: false)
                bubble(["はい、大丈夫です。", "資料は今夜中に送りますね。"], y: 420, right: true)
                bubble(["ありがとうございます。会議室は", "3階の第2会議室を予約しました。"], y: 590, right: false)
                bubble(["了解です！"], y: 760, right: true)
                text("已读", 690, 860, 20, gray: true, right: true)
                text("下午 6:02", 0, 930, 22, gray: true, center: true)
                bubble(["あと、駅前のカフェで少し早めに", "集まりませんか？"], y: 990, right: false)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-scene") { return sceneImage() }
        if ProcessInfo.processInfo.arguments.contains("--fixture-layout") || ProcessInfo.processInfo.arguments.contains("--fixture-lines") {
            return menuImage(japanese: false)
        }
        return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800)).pngData { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
            ("青いカップ / Blue cup" as NSString).draw(at: CGPoint(x: 40, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 34), .foregroundColor: UIColor.black])
            UIColor.systemBlue.setFill(); context.fill(CGRect(x: 180, y: 240, width: 200, height: 220))
        }
    }
}

private final class FixtureRequestCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
}

private final class DebugFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    private static let requests = FixtureRequestCount()
    private static let dictionaryRequests = FixtureRequestCount()
    private var delivery: DispatchWorkItem?
    private var preview: DispatchWorkItem?
    private var finishToken: Int32 = -1
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var status = DebugFixtures.mode == "error" ? 401 : 200
        let text: String
        if request.url?.path.hasSuffix("/models") == true { text = #"{"data":[{"id":"ui-test-model"}]}"# }
        else {
            let count = Self.requests.next()
            if count > 1, ProcessInfo.processInfo.arguments.contains("--fixture-retry-error") { status = 503 }
            let body = requestBodyForFixture()
            if ProcessInfo.processInfo.arguments.contains("--fixture-swap-stream") {
                notify_post("com.raydon.ScreenTranslate.uitest.swap.request")
                // Only the original request can receive the stream. A second
                // request must reverse both the complete text and the pair.
                let messages = body?["messages"] as? [[String: Any]]
                let instruction = messages?.first?["content"] as? String ?? ""
                let input = messages?.last?["content"] as? String
                let first = count == 1
                let pair = first ? "Simplified Chinese. The source language is English;"
                                 : "English. The source language is Chinese;"
                let expected = first ? "Two rivers meet in this town." : "小镇在两条河流交汇处，河边有一座老磨坊。"
                if count > 2 || input != expected || !instruction.contains("Translate every part into " + pair)
                    || body?["stream"] as? Bool != true {
                    status = 400
                } else if first {
                    // XCTest releases the final delta after it has inspected
                    // the drag. UI automation must not race a wall clock.
                    sendStreamingTranslation(holdPreview: true)
                    notify_register_dispatch("com.raydon.ScreenTranslate.uitest.swap.finish", &finishToken, .main) { [weak self] _ in
                        self?.delivery?.perform()
                    }
                    return
                }
            }
            let switching = ProcessInfo.processInfo.arguments.contains("--fixture-switch-stream")
            if switching && count > 2 { status = 503 }
            if ProcessInfo.processInfo.arguments.contains("--fixture-streaming") || (switching && count == 1),
               body?["stream"] as? Bool == true, request.url?.path.hasSuffix("/chat/completions") == true {
                sendStreamingTranslation(holdPreview: switching)
                return
            }
            let prompt = (body?["instructions"] as? String)
                ?? ((body?["messages"] as? [[String: Any]])?.first?["content"] as? String ?? "")
            var translated = prompt.contains("Translate every part into Japanese") || prompt.contains("scene in Japanese") ? "こんにちは、世界。これは確認用の翻訳です。"
                : prompt.contains("Translate every part into English") || prompt.contains("scene in English") ? "Hello, world. This is a verified translation."
                : "你好，世界。这是一次经过验证的翻译。"
            if ProcessInfo.processInfo.arguments.contains("--fixture-checkout-paste") {
                let input = (body?["messages"] as? [[String: Any]])?.last?["content"] as? String
                if input == "数量  2  在庫  7\n\n購入手続きへ / Checkout",
                   prompt.contains("Translate every part into Simplified Chinese"),
                   prompt.contains("Detect the language of each part") {
                    translated = "数量 2 库存 7\n去结算"
                } else { status = 400 }
            }
            if ProcessInfo.processInfo.arguments.contains("--fixture-caption-paste") {
                let captions = ["パスワードをお忘れの方 / Forgot password": "忘记密码",
                                "詳細はこちら / See details": "查看详情", "お会計 / Bill": "结账"]
                if let input = (body?["messages"] as? [[String: Any]])?.last?["content"] as? String,
                   let reply = captions[input],
                   prompt.contains("Translate every part into Simplified Chinese"),
                   prompt.contains("Detect the language of each part") {
                    translated = reply
                } else { status = 400 }
            }
            if prompt.contains("VISION MODE:") { translated = "蓝色杯子。\n\n画面大意：白色背景上放着一个蓝色杯子。" }
            if prompt.contains("VISION MODE:"), ProcessInfo.processInfo.arguments.contains("--fixture-japanese") {
                translated = "文字大意\n午餐菜单，套餐含税价1,100日元。\n• 咖啡：450日元（含税）\n• 红茶：400日元（含税）\n\n数量1。仅限会员使用，优惠券不可叠加。如需去除其中任一种配料，将不加酱汁。\n\n画面大意\n餐饮下单页面，可选择饮料和数量，然后加入购物车。"
            }
            // 词典 (2.2): the first answer cut to a lone "•", as 2.1 once kept,
            // or every answer failing, for the retry and its message.
            if prompt.contains("concise learner's dictionary") {
                let number = Self.dictionaryRequests.next()
                if ProcessInfo.processInfo.arguments.contains("--fixture-dictionary-dot"), number == 1 { translated = "•" }
                if ProcessInfo.processInfo.arguments.contains("--fixture-dictionary-fail") { status = 503 }
            }
            if prompt.contains("列出两段互译文字里词和词的对应") {
                if ProcessInfo.processInfo.arguments.contains("--fixture-pair-fail") { status = 503 }
                let input = (body?["input"] as? String)
                    ?? ((body?["messages"] as? [[String: Any]])?.last?["content"] as? String ?? "")
                let lines = input.components(separatedBy: "\n")
                let left = lines.first(where: { $0.hasPrefix("左：") }).map { String($0.dropFirst(2)) } ?? ""
                let right = lines.first(where: { $0.hasPrefix("右：") }).map { String($0.dropFirst(2)) } ?? ""
                translated = Self.fixtureWordPairs(source: left, target: right)
            }
            if prompt.contains(DictionaryAILookup.marker) {
                let input = (body?["input"] as? String)
                    ?? ((body?["messages"] as? [[String: Any]])?.last?["content"] as? String ?? "")
                let word = input.replacingOccurrences(of: "Word: ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                translated = word.contains("zzz") ? "NONE: 这不像是一个词。"
                    : word == "recieve" ? "NONE: 拼写错误，正确拼写应为 receive（收到）。"
                    : DictionaryStore.isJapaneseOrKanji(word)
                    ? "WORD: \(word)\nLANGUAGE: Japanese\nREADING: ぐぐる\nNOTE:\nSENSE: 五段动词 | 用谷歌搜索；上网查\nSENSE: 名词 | 测试用的第二个释义"
                    : "WORD: \(word)\nLANGUAGE: English\nREADING: rɪz\nNOTE:\nSENSE: n. | 魅力；撩人的本事（俚语）"
            }
            if ProcessInfo.processInfo.arguments.contains("--fixture-long") && !translated.hasPrefix("こんにちは") {
                translated = (1...24).map { "第\($0)段。这是一段完整保留的译文，商品重量 16g，价格 ¥3,980，数字与标点需要保留。" }.joined(separator: "\n\n\n\n") + "\n\n全文结束：最后一段可以读到。"
            }
            if prompt.contains("PROFESSIONAL OUTPUT PROTOCOL") {
                let input = (body?["input"] as? String)
                    ?? ((body?["messages"] as? [[String: Any]])?.last?["content"] as? String ?? "")
                if ProcessInfo.processInfo.arguments.contains("--fixture-review-error"), input.contains("REVIEW_FAIL") { status = 401 }
                if let data = input.data(using: .utf8),
                   let document = try? JSONDecoder().decode(ProfessionalLayout.Document.self, from: data) {
                    let blocks = document.blocks.map { block -> ProfessionalLayout.Block in
                        ProfessionalLayout.Block(id: block.id, text: fixtureText(id: block.id, source: block.text,
                            isLast: block.id == document.blocks.last?.id, translated: translated))
                    }
                    translated = String(decoding: try! JSONEncoder().encode(ProfessionalLayout.Document(blocks: blocks)), as: UTF8.self)
                }
            }
            // Quick mode's numbered lines. Without one of these fixtures, or
            // with --fixture-plain-reply, the reply ignores the tags, as a
            // careless model might, and the app falls back to plain text.
            let answersLines = ["--fixture-lines", "--fixture-layout", "--fixture-chat", "--fixture-long", "--fixture-japanese"]
                .contains(where: ProcessInfo.processInfo.arguments.contains)
                && !ProcessInfo.processInfo.arguments.contains("--fixture-plain-reply")
            if prompt.contains("NUMBERED LINE PROTOCOL"), answersLines {
                let input = (body?["input"] as? String)
                    ?? ((body?["messages"] as? [[String: Any]])?.last?["content"] as? String ?? "")
                var pieces: [(Int, String)] = []
                for line in input.components(separatedBy: "\n") {
                    if line.hasPrefix("["), let close = line.firstIndex(of: "]"), let id = Int(line[line.index(after: line.startIndex)..<close]) {
                        pieces.append((id, String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)))
                    } else if !pieces.isEmpty { pieces[pieces.count - 1].1 += "\n" + line }
                }
                translated = pieces.map { id, source in
                    "[\(id)] " + fixtureText(id: id, source: source, isLast: id == pieces.last?.0, translated: translated)
                }.joined(separator: "\n")
            }
            if ProcessInfo.processInfo.arguments.contains("--fixture-card-empty"),
               UserDefaults(suiteName: "ScreenTranslate.UITest")?.bool(forKey: "resumeCardReplies") != true {
                translated = "  "
            }
            let data = try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": translated], "finish_reason": "stop"]]])
            text = String(decoding: data, as: UTF8.self)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        let output = Data(text.utf8)
        let send = { [weak self] in
            guard let self else { return }
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: output)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-delayed") {
            let work = DispatchWorkItem(block: send); delivery = work
            DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: work)
        } else { send() }
    }
    // Exercise the interval between the first displayed token and completion.
    // The ordinary delayed response has no cancellable preview.
    private func sendStreamingTranslation(holdPreview: Bool) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let first = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // A long preview fills the scrollable target pane before Stop.
            let text = ProcessInfo.processInfo.arguments.contains("--fixture-long")
                ? String(repeating: "河边的老磨坊曾昼夜运转。", count: 20)
                : "小镇在两条河流交汇处，"
            let event = #"data: {"choices":[{"delta":{"content":"\#(text)"}}]}"#
            self.client?.urlProtocol(self, didLoad: Data((event + "\n\n").utf8))
        }
        let last = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let event = #"data: {"choices":[{"delta":{"content":"河边有一座老磨坊。"},"finish_reason":"stop"}]}"#
            self.client?.urlProtocol(self, didLoad: Data((event + "\n\ndata: [DONE]\n\n").utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        preview = first
        delivery = last
        let now = DispatchTime.now()
        let queue = DispatchQueue(label: "ScreenTranslate.UITest.Stream")
        queue.asyncAfter(deadline: now + 0.7, execute: first)
        // The normal stop/retry stream is timed.
        if !holdPreview { queue.asyncAfter(deadline: now + 6, execute: last) }
    }

    override func stopLoading() {
        if finishToken >= 0 { notify_cancel(finishToken); finishToken = -1 }
        preview?.cancel(); preview = nil
        delivery?.cancel(); delivery = nil
    }

    /// The fixture's answer for one numbered piece (professional JSON block or
    /// quick numbered line).
    private func fixtureText(id: Int, source: String, isLast: Bool, translated: String) -> String {
        var text = "\(translated)（第\(id)块）\n\(source)"
        if ProcessInfo.processInfo.arguments.contains("--fixture-long") && translated.hasPrefix("こんにちは") {
            return (isLast ? "最後の段落まで読めます。" : "日本語の訳文です。") + "\n" + source
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-long") {
            // Give the scrolling fixture one distinct ending and keep each region
            // small enough to fit on screen when it reaches the viewport.
            if isLast {
                text = "全文结束：最后一段可以读到。\n\(source)"
            } else {
                text = "第\(id)段。\n"
                    + String(repeating: "这段译文用于核验系统窗口能否滚动到底。\n",
                             count: ProcessInfo.processInfo.arguments.contains("--fixture-card-fits") ? 1 : 4)
                    + source
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-layout") || ProcessInfo.processInfo.arguments.contains("--fixture-lines") {
            text = source
            if ProcessInfo.processInfo.arguments.contains("--fixture-card-layout") {
                text = text.replacingOccurrences(of: "Item", with: "商品").replacingOccurrences(of: "Price", with: "价格")
            }
            for (source, target) in [("Breakfast menu", "早餐菜单"), ("Freshly made every morning.", "每天早上新鲜制作。"),
                ("Served until noon.", "供应至中午。"), ("Drinks", "饮料"), ("Coffee", "咖啡"), ("450 yen", "450 日元"),
                ("Tea", "茶"), ("Orange juice", "橙汁"), ("Soda", "苏打水"), ("Quantity", "数量"),
                ("Information", "说明"), ("Order before 11:30.", "请在11:30前下单。"),
                ("Offer ends on 2026/10/06.", "优惠截至2026/10/06。"), ("Add to cart", "加入购物车")] {
                text = text.replacingOccurrences(of: source, with: target)
            }
            text = text.replacingOccurrences(of: " yen", with: " 日元")
            text = text.replacingOccurrences(of: "Order number", with: "订单号")
            if translated.hasPrefix("こんにちは") {
                text = source
                for (original, japanese) in [("Breakfast menu", "朝食メニュー"), ("Freshly made every morning.", "毎朝作りたて。"),
                    ("Served until noon.", "正午まで提供。"), ("Drinks", "飲み物"), ("Coffee", "コーヒー"), ("Tea", "紅茶"),
                    ("Orange juice", "オレンジジュース"), ("Soda", "ソーダ"), ("Quantity", "数量"), ("Information", "ご案内"),
                    ("Order before 11:30.", "11:30までにご注文ください。"), ("Offer ends on 2026/10/06.", "2026/10/06まで。"),
                    ("Add to cart", "カートに追加"), (" yen", "円")] {
                    text = text.replacingOccurrences(of: original, with: japanese)
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-japanese") {
            text = source
            for (source, target) in [("ランチメニュー", "午餐菜单"), ("いずれかを抜く場合、ソースなしになります。", "如需去除其中任一种配料，将不加酱汁。"),
                ("あらかじめご了承ください。", "敬请理解。"), ("税込価格", "含税价格"), ("ドリンク", "饮料"),
                ("必須選択", "必选"), ("コーヒー", "咖啡"), ("紅茶", "红茶"), ("税込", "含税"), ("円", "日元"),
                ("/ Coffee", ""), ("/Coffee", ""), ("/ Tea", ""), ("/Tea", ""),
                ("ご利用条件", "使用条件"), ("会員のみ利用可能。", "仅限会员使用。"),
                ("クーポンは併用できません。", "优惠券不可叠加。"), ("カートに追加する", "加入购物车")] {
                text = text.replacingOccurrences(of: source, with: target)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-chat") {
            text = source
            for (source, target) in [("お疲れさまです！", "辛苦了！"), ("明日の打ち合わせ、", "明天的会，"), ("明日の打ち合", "明天的会"),
                ("わせ、", ""), ("10時からで大丈夫ですか？", "从10点开始可以吗？"), ("はい、大丈夫です。", "好的，没问题。"),
                ("資料は今夜中に送りますね。", "资料我今晚发给你。"), ("ありがとうございます。", "谢谢。"), ("会議室は", "会议室"),
                ("3階の第2会議室を予約しました。", "订了3楼的第2会议室。"), ("了解です！", "明白！"), ("あと、", "另外，"),
                ("駅前のカフェで少し早めに", "要不要早点在车站前的咖啡馆"), ("集まりませんか？", "碰头？")] {
                text = text.replacingOccurrences(of: source, with: target)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-vertical") {
            text = source.replacingOccurrences(of: "日本語の縦書きです", with: "这是日语的竖排文字")
                .replacingOccurrences(of: "文字を確認します", with: "请核对文字内容")
        }
        return text
    }

    private static func fixtureWordPairs(source: String, target: String) -> String {
        var pairs: [String] = []
        let known: [(String, String)] = [
            ("本日はご来店いただき", "感谢您今日光临本店"),
            ("年末年始", "年末年始"),
            ("12月31日", "12月31日"),
            ("1月3日", "1月3日"),
            ("休業いたします", "休息"),
            ("Breakfast", "早餐"),
            ("menu", "菜单"),
            ("Coffee", "咖啡"),
            ("Hello", "你好"),
            ("world", "世界"),
            ("こんにちは", "你好"),
            ("世界", "世界"),
            ("日本語", "日语")
        ]
        for (l, r) in known where source.contains(l) && target.contains(r) {
            pairs.append("\(l)=\(r)")
        }
        if pairs.isEmpty {
            let leftWords = WordPairs.words(in: source)
            let rightWords = WordPairs.words(in: target)
            let leftNS = source as NSString
            let rightNS = target as NSString
            for index in 0..<min(leftWords.count, rightWords.count, 8) {
                let l = leftNS.substring(with: NSRange(leftWords[index]))
                let r = rightNS.substring(with: NSRange(rightWords[index]))
                if !l.isEmpty, !r.isEmpty { pairs.append("\(l)=\(r)") }
            }
        }
        return pairs.joined(separator: "\n")
    }

    private func requestBodyForFixture() -> [String: Any]? {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(buffer, count: count)
            }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
#endif

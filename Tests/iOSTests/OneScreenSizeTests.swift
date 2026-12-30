import XCTest
import SwiftUI
import UIKit
@testable import ScreenTranslate

/// 3.0.0 (55): both 翻译 and 设置 pages across all eight iPhone portrait sizes
/// (375×812 through 440×956) plus iPhone SE (375×667).
///
/// On every full-screen phone (375×812 … 440×956), both 翻译 and 设置 fit on
/// exactly one screen with no outer page scrolling, every control/row and footer
/// credit sits cleanly above the tab bar without clipping or overlap, and the
/// rendered snapshot is verified non-blank. On SE (375×667), 翻译 still fits one
/// screen while 设置 scrolls cleanly.
@MainActor
final class OneScreenSizeTests: XCTestCase {
    private var activeProbeToken: UUID?

    override func setUp() async throws {
        LiquidGlass.backdropOverride = 0
        LiquidGlass.cardOverride = 1
    }
    override func tearDown() async throws {
        LiquidGlass.backdropOverride = nil
        LiquidGlass.cardOverride = nil
        if let token = activeProbeToken {
            LayoutProbeRegistry.clear(token)
            activeProbeToken = nil
        }
    }

    private struct Phone {
        var name: String, width: CGFloat, height: CGFloat, top: CGFloat, bottom: CGFloat
    }

    private let phones = [
        Phone(name: "16ProMax-440x956", width: 440, height: 956, top: 62, bottom: 34),
        Phone(name: "15ProMax-430x932", width: 430, height: 932, top: 59, bottom: 34),
        Phone(name: "14Plus-428x926", width: 428, height: 926, top: 47, bottom: 34),
        Phone(name: "11-414x896", width: 414, height: 896, top: 48, bottom: 34),
        Phone(name: "16Pro-402x874", width: 402, height: 874, top: 62, bottom: 34),
        Phone(name: "15-393x852", width: 393, height: 852, top: 59, bottom: 34),
        Phone(name: "14-390x844", width: 390, height: 844, top: 47, bottom: 34),
        Phone(name: "13mini-375x812", width: 375, height: 812, top: 50, bottom: 34)
    ]

    private let short = ["咖啡煮好了。", "列车十点到达。"]

    private let settingsRowIDs = [
        "fullScreenShortcutLink", "basicSettingsLink", "languagesSettingsLink",
        "displaySettingsLink", "apiSettingsLink", "promptSettingsLink",
        "dataSettingsLink", "dictionarySettingsLink", "usageGuideLink"
    ]

    func testTheSettingsPageFillsEveryPhone() throws {
        for phone in phones {
            try with(records: short) { store in
                try check(phone, page: 1, store: store, name: "settings")
            }
        }
    }

    func testTheTranslationPageFillsEveryPhone() throws {
        for phone in phones {
            try with(records: short) { store in
                try check(phone, page: 0, store: store, name: "translation")
            }
        }
    }

    func testShortSEScreenKeepsTranslationOneScreenAndScrollsSettings() throws {
        let phone = Phone(name: "SE-375x667", width: 375, height: 667, top: 20, bottom: 0)
        try with(records: short) { store in
            let transWindow = try show(phone, page: 0, store: store)
            defer { transWindow.isHidden = true; transWindow.rootViewController = nil }
            XCTAssertNil(outerPageScroll(in: transWindow), "SE translation page itself never scrolls")
            let transBar = try XCTUnwrap(views(in: transWindow, UITabBar.self).first, "SE translation tab bar")
            let transBarTop = transBar.convert(transBar.bounds, to: transWindow).minY
            try assertTranslationControlsAboveTabBar(in: transWindow, phone: phone, barTop: transBarTop, label: "SE translation")
            let transImage = picture(of: transWindow)
            try assertSnapshotRendered(transImage, label: "SE translation")
            attach(transImage, "3.0-size-\(phone.name)-translation")

            let settingsWindow = try show(phone, page: 1, store: store)
            defer { settingsWindow.isHidden = true; settingsWindow.rootViewController = nil }
            let scroll = try XCTUnwrap(outerPageScroll(in: settingsWindow), "SE settings page must scroll")
            XCTAssertGreaterThan(scroll.contentSize.height, room(of: scroll) + 1, "SE settings overflows cleanly into scroll")
            let settingsImage = picture(of: settingsWindow)
            try assertSnapshotRendered(settingsImage, label: "SE settings")
            attach(settingsImage, "3.0-size-\(phone.name)-settings")
        }
    }

    func testAccessibilitySizeSettingsScrollsWithoutClipping() throws {
        let phone = try XCTUnwrap(phones.first { $0.name.hasPrefix("13mini-") })
        try with(records: short) { store in
            let window = try show(phone, page: 1, store: store, contentSizeCategory: .accessibilityExtraExtraLarge)
            defer { window.isHidden = true; window.rootViewController = nil }
            let scroll = try XCTUnwrap(outerPageScroll(in: window), "Large accessibility text enables scrolling on settings")
            XCTAssertGreaterThan(scroll.contentSize.height, 200)
            let image = picture(of: window)
            try assertSnapshotRendered(image, label: "a11y settings")
            attach(image, "3.0-a11y-\(phone.name)-settings")
        }
    }

    // MARK: - Helpers

    private func with(records: [String], _ body: (SettingsStore) throws -> Void) throws {
        let suite = "ScreenTranslate.OneScreenSizeTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = SettingsStore(defaults: defaults, directory: directory, keychain: KeychainStore(service: suite))
        for text in records {
            try store.record(TranslationResult(original: "Original", translated: text, sourceLanguages: "英语",
                                               target: "中文", engine: "Test", elapsed: 0.2, mode: .quick))
        }
        try body(store)
    }

    private func check(_ phone: Phone, page: Int, store: SettingsStore, name: String) throws {
        let window = try show(phone, page: page, store: store)
        defer { window.isHidden = true; window.rootViewController = nil }
        let label = "\(phone.name) \(name)"
        XCTAssertNil(outerPageScroll(in: window), "\(label): full-screen phone must fit in one screen without outer scrolling")

        let bar = try XCTUnwrap(views(in: window, UITabBar.self).first, label)
        let barTop = bar.convert(bar.bounds, to: window).minY
        XCTAssertEqual(barTop, phone.height - phone.bottom - 49, accuracy: 2.0, "\(label): tab bar position")

        if page == 0 {
            try assertTranslationControlsAboveTabBar(in: window, phone: phone, barTop: barTop, label: label)
        } else if page == 1 {
            try assertSettingsRowsAboveTabBar(in: window, phone: phone, barTop: barTop, label: label)
        }

        let image = picture(of: window)
        try assertSnapshotRendered(image, label: label, settingsRows: page == 1 ? accessibilityFrames(in: window) : nil)
        attach(image, "3.0-size-\(phone.name)-\(name)")
    }

    private func assertTranslationControlsAboveTabBar(
        in window: UIWindow,
        phone: Phone,
        barTop: CGFloat,
        label: String
    ) throws {
        let frames = accessibilityFrames(in: window)
        for id in ["choosePhoto", "takePhoto", "recentTranslationsButton", "translateButton"] {
            let rect = try XCTUnwrap(frames[id], "\(label): missing bottom control \(id)")
            XCTAssertGreaterThan(rect.width, 20, "\(label): \(id) collapsed horizontally")
            XCTAssertGreaterThan(rect.height, 20, "\(label): \(id) collapsed vertically")
            XCTAssertLessThanOrEqual(rect.maxY, barTop + 1.5, "\(label): \(id) overlaps tab bar (\(rect.maxY) > \(barTop))")
            XCTAssertLessThanOrEqual(rect.maxX, phone.width + 1.5, "\(label): \(id) overflows right edge")
        }
        // Also verify the real UIKit UIPasteControl stays cleanly above the tab bar.
        let pasteControls = views(in: window, UIPasteControl.self)
        let paste = try XCTUnwrap(pasteControls.first, "\(label): missing UIPasteControl")
        let pasteFrame = paste.convert(paste.bounds, to: window)
        XCTAssertGreaterThan(pasteFrame.height, 20, "\(label): paste control height")
        XCTAssertLessThanOrEqual(pasteFrame.maxY, barTop + 1.5, "\(label): paste control overlaps tab bar")
    }

    private func assertSettingsRowsAboveTabBar(
        in window: UIWindow,
        phone: Phone,
        barTop: CGFloat,
        label: String
    ) throws {
        let frames = accessibilityFrames(in: window)
        var previousMaxY: CGFloat = 0
        for id in settingsRowIDs {
            let rect = try XCTUnwrap(frames[id], "\(label): missing settings row \(id)")
            XCTAssertGreaterThan(rect.width, 120, "\(label): row \(id) width too narrow")
            XCTAssertGreaterThan(rect.height, 24, "\(label): row \(id) height too small")
            XCTAssertLessThanOrEqual(rect.maxY, barTop + 1.5, "\(label): row \(id) clipped by tab bar (\(rect.maxY) > \(barTop))")
            XCTAssertGreaterThanOrEqual(rect.minY, previousMaxY - 1.5, "\(label): row \(id) overlaps previous row")
            previousMaxY = rect.maxY
        }
        for footerID in ["appVersionLabel", "developerCredit"] {
            let rect = try XCTUnwrap(frames[footerID], "\(label): missing footer \(footerID)")
            XCTAssertGreaterThan(rect.height, 8, "\(label): footer \(footerID) collapsed")
            XCTAssertLessThanOrEqual(rect.maxY, barTop + 1.5, "\(label): footer \(footerID) clipped by tab bar (\(rect.maxY) > \(barTop))")
        }
    }

    private func show(
        _ phone: Phone,
        page: Int,
        store: SettingsStore,
        contentSizeCategory: UIContentSizeCategory? = nil
    ) throws -> UIWindow {
        if let old = activeProbeToken { LayoutProbeRegistry.clear(old) }
        let token = UUID()
        activeProbeToken = token
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: phone.width, height: phone.height)
        let plain = UIViewController()
        window.rootViewController = plain
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let own = plain.view.safeAreaInsets
        let controller = UIHostingController(
            rootView: RootView(store: store, selection: page).environment(\.layoutProbeToken, token)
        )
        if let contentSizeCategory {
            controller.traitOverrides.preferredContentSizeCategory = contentSizeCategory
        }
        controller.additionalSafeAreaInsets = UIEdgeInsets(
            top: phone.top - own.top, left: 0,
            bottom: phone.bottom - own.bottom, right: 0
        )
        window.rootViewController = controller
        let deadline = Date().addingTimeInterval(1.2)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            window.layoutIfNeeded()
        }
        XCTAssertEqual(controller.view.bounds.size, CGSize(width: phone.width, height: phone.height), phone.name)
        return window
    }

    private func views<Kind: UIView>(in view: UIView, _ kind: Kind.Type) -> [Kind] {
        ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(in: $0, kind) }
    }

    private func accessibilityFrames(in window: UIWindow) -> [String: CGRect] {
        guard let token = activeProbeToken else { return [:] }
        var result: [String: CGRect] = [:]
        for (id, globalRect) in LayoutProbeRegistry.frames(for: token) {
            guard !globalRect.isNull, !globalRect.isEmpty, globalRect.width > 0.5, globalRect.height > 0.5 else { continue }
            result[id] = window.convert(globalRect, from: nil)
        }
        return result
    }

    private func outerPageScroll(in window: UIWindow) -> UIScrollView? {
        views(in: window, UIScrollView.self)
            .filter { !($0 is UITextView) && $0.bounds.height > 300 }
            .max { $0.bounds.height < $1.bounds.height }
    }

    private func room(of scroll: UIScrollView) -> CGFloat {
        scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
    }

    /// Uses `drawHierarchy(afterScreenUpdates:)` so SwiftUI split stages, glass surfaces,
    /// and hosted UITextViews actually appear in the captured image (fixing blank snapshots).
    private func picture(of window: UIWindow) -> UIImage {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2; format.opaque = true
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { context in
            UIColor.systemBackground.setFill(); context.fill(window.bounds)
            if !window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) {
                window.layer.render(in: context.cgContext)
            }
        }
    }

    /// Verifies that the snapshot actually rendered both dark upper half and light lower half
    /// (not a blank single-color fallback).
    private func assertSnapshotRendered(_ image: UIImage, label: String, settingsRows: [String: CGRect]? = nil) throws {
        let cg = try XCTUnwrap(image.cgImage, "\(label): missing cgImage")
        let width = cg.width, height = cg.height
        XCTAssertGreaterThan(width, 100)
        XCTAssertGreaterThan(height, 100)
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("\(label): could not inspect pixels")
            return
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        func luminance(x: Int, y: Int) -> Double {
            let offset = (y * width + x) * 4
            let r = Double(rgba[offset]) / 255.0
            let g = Double(rgba[offset + 1]) / 255.0
            let b = Double(rgba[offset + 2]) / 255.0
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }

        // Layout probes report the unmasked frames. Also inspect actual ink
        // where each row title should be, so an overlaid upper pane, an empty
        // card or a clipped first row cannot pass a coordinates-only check.
        if let settingsRows {
            for id in settingsRowIDs {
                let row = try XCTUnwrap(settingsRows[id], "\(label): missing pixels for \(id)")
                let x0 = max(0, Int((row.minX + 50) * image.scale))
                let x1 = min(width, Int((row.minX + 108) * image.scale))
                let y0 = max(0, Int((row.midY - 10) * image.scale))
                let y1 = min(height, Int((row.midY + 10) * image.scale))
                guard x1 > x0, y1 > y0 else { return XCTFail("\(label): \(id) title off screen") }
                var paper = 0
                var ink = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let level = luminance(x: x, y: y)
                        if level > 0.75 { paper += 1 }
                        if level < 0.4 { ink += 1 }
                    }
                }
                XCTAssertGreaterThan(paper, (x1 - x0) * (y1 - y0) / 2, "\(label): \(id) covered by upper pane")
                XCTAssertGreaterThan(ink, 20, "\(label): \(id) missing title")
            }
        }

        // Sample dark upper half near top margin (avoiding centered light icons on Settings)
        // and lower warm light half (y ~ 72%).
        let topY = Int(Double(height) * 0.08)
        let topLum = min(
            luminance(x: width / 6, y: topY),
            luminance(x: width / 2, y: topY),
            luminance(x: width * 5 / 6, y: topY)
        )
        let botLum = max(
            luminance(x: width / 6, y: Int(Double(height) * 0.72)),
            luminance(x: width / 2, y: Int(Double(height) * 0.72))
        )
        XCTAssertLessThan(topLum, 0.35, "\(label): upper dark half looks blank (luminance=\(topLum))")
        XCTAssertGreaterThan(botLum, 0.75, "\(label): lower light half looks wrong (luminance=\(botLum))")
    }

    private func attach(_ image: UIImage, _ name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }
}

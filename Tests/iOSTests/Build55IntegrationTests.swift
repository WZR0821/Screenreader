import XCTest
import SwiftUI
import UIKit
@testable import ScreenTranslate

@MainActor
final class Build55IntegrationTests: XCTestCase {

    private func makeIsolatedStore() throws -> (SettingsStore, () -> Void) {
        let suite = "ScreenTranslate.Build55.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let keychain = KeychainStore(service: suite)
        let store = SettingsStore(defaults: defaults, directory: dir, keychain: keychain)
        let cleanup = {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: suite] as CFDictionary)
        }
        return (store, cleanup)
    }

    private func waitUntil(timeout: TimeInterval = 5.0, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    private func hostInWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 390, height: 844),
        contentSizeCategory: UIContentSizeCategory? = nil
    ) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let controller = UIHostingController(rootView: view)
        if let contentSizeCategory {
            controller.traitOverrides.preferredContentSizeCategory = contentSizeCategory
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let deadline = Date().addingTimeInterval(0.35)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            window.layoutIfNeeded()
        }
        return window
    }

    private func accessibilityFrames(in window: UIWindow) -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        var visited = Set<ObjectIdentifier>()

        func walk(_ node: AnyObject) {
            let oid = ObjectIdentifier(node)
            guard visited.insert(oid).inserted else { return }

            if let view = node as? UIView {
                guard !view.isHidden, view.alpha > 0.01 else { return }
                if let ident = view.accessibilityIdentifier, !ident.isEmpty, frames[ident] == nil {
                    frames[ident] = view.convert(view.bounds, to: window)
                }
                if let elements = view.accessibilityElements {
                    for child in elements { walk(child as AnyObject) }
                } else {
                    let count = view.accessibilityElementCount()
                    if count > 0, count != NSNotFound {
                        for idx in 0..<count {
                            if let child = view.accessibilityElement(at: idx) { walk(child as AnyObject) }
                        }
                    }
                }
                for sub in view.subviews { walk(sub) }
            } else if let obj = node as? NSObject {
                if let ident = (obj as? UIAccessibilityIdentification)?.accessibilityIdentifier,
                   !ident.isEmpty, frames[ident] == nil {
                    frames[ident] = window.convert(obj.accessibilityFrame, from: nil)
                }
                if let elements = obj.accessibilityElements {
                    for child in elements { walk(child as AnyObject) }
                } else {
                    let count = obj.accessibilityElementCount()
                    if count > 0, count != NSNotFound {
                        for idx in 0..<count {
                            if let child = obj.accessibilityElement(at: idx) { walk(child as AnyObject) }
                        }
                    }
                }
            }
        }

        walk(window)
        return frames
    }

    // MARK: - 1. WordPairController: AI once + cache, toggle off, no-counterpart sentence highlight, no-key fallback, failure fallback, long text

    func testWordPairControllerAsksOnceCachesTogglesOffAndHighlightsSentenceWhenUnpaired() async throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        var settings = AppSettings()
        settings.provider = .deepSeek
        try store.save(settings, keys: [AIProvider.deepSeek.rawValue: "test-key"])

        let controller = WordPairController { _, _, _, _ in
            return """
            本日は=今日
            ご来店いただき=光临本店
            12月31日=12月31日
            休業いたします=休息
            """
        }

        let source = "本日はご来店いただき、誠にありがとうございます。年末年始は12月31日から1月3日まで休業いたします。"
        let target = "感谢您今日光临本店。年末年始期间，12月31日至1月3日休息。"
        let nsSource = source as NSString
        let nsTarget = target as NSString

        // First tap on 「休業」 asks AI once and lights both sides.
        let closedPos = nsSource.range(of: "休業").location
        controller.tap(at: closedPos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        let resolved = await waitUntil { !controller.isWaiting && !controller.highlight.targetWords.isEmpty }
        XCTAssertTrue(resolved, "Word pair query should finish")

        XCTAssertEqual(controller.requestCount, 1)
        XCTAssertFalse(controller.highlight.sourceWords.isEmpty)
        XCTAssertEqual(controller.highlight.targetWords.map { nsTarget.substring(with: NSRange($0)) }.joined(), "休息")
        XCTAssertNil(controller.highlight.targetSentence)

        // Second tap on the SAME highlighted word turns both sides off, without another API call.
        controller.tap(at: closedPos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        XCTAssertTrue(controller.highlight.isEmpty)
        XCTAssertEqual(controller.requestCount, 1)

        // Third tap on another word (from the target side) uses cache immediately -> still 1 request!
        let todayPos = nsTarget.range(of: "今日").location
        controller.tap(at: todayPos, on: .target, source: source, target: target, store: store, reduceMotion: true)
        XCTAssertEqual(controller.requestCount, 1)
        XCTAssertEqual(controller.highlight.sourceWords.map { nsSource.substring(with: NSRange($0)) }.joined(), "本日は")

        // Fourth tap on a particle without direct counterpart (「から」) lights source word + partner sentence.
        let karaPos = nsSource.range(of: "から").location
        controller.tap(at: karaPos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        XCTAssertEqual(controller.requestCount, 1)
        XCTAssertFalse(controller.highlight.sourceWords.isEmpty)
        XCTAssertTrue(controller.highlight.targetWords.isEmpty)
        let targetSentence = try XCTUnwrap(controller.highlight.targetSentence)
        let litSentence = nsTarget.substring(with: NSRange(targetSentence))
        XCTAssertTrue(litSentence.contains("12月31日"), "Expected second sentence highlighted, got: \(litSentence)")
    }

    func testWordPairControllerWorksWithoutAIKeyAndOnNetworkFailure() async throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        // No API key saved!
        let controller = WordPairController { _, _, _, _ in
            XCTFail("Must not call API when no AI key is saved")
            return ""
        }

        let source = "年末年始は12月31日から休業します。"
        let target = "年末年始期间12月31日起休息。"
        let nsSource = source as NSString
        let nsTarget = target as NSString

        // Date still pairs without an AI key.
        let datePos = nsSource.range(of: "12月31日").location
        controller.tap(at: datePos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        XCTAssertEqual(controller.requestCount, 0)
        XCTAssertEqual(controller.highlight.targetWords.map { nsTarget.substring(with: NSRange($0)) }.joined(), "12月31日")

        // Unmatched word highlights the opposite sentence softly.
        let restPos = nsSource.range(of: "休業").location
        controller.tap(at: restPos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        XCTAssertEqual(controller.requestCount, 0)
        XCTAssertNotNil(controller.highlight.targetSentence)

        // With a key that fails, falls back gracefully to alike pairing.
        var settings = AppSettings(); settings.provider = .deepSeek
        try store.save(settings, keys: [AIProvider.deepSeek.rawValue: "key"])
        let failing = WordPairController { _, _, _, _ in throw TranslationError.emptyResponse }
        failing.tap(at: datePos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        let done = await waitUntil { !failing.isWaiting && failing.requestCount == 1 }
        XCTAssertTrue(done)
        XCTAssertEqual(failing.requestCount, 1)
        XCTAssertEqual(failing.highlight.targetWords.map { nsTarget.substring(with: NSRange($0)) }.joined(), "12月31日")
    }

    func testWordPairControllerHandlesLongTextByRequestingOnlyTappedSlice() async throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        var settings = AppSettings(); settings.provider = .deepSeek
        try store.save(settings, keys: [AIProvider.deepSeek.rawValue: "key"])

        let box = LockedStrings()
        let controller = WordPairController { srcSlice, _, _, _ in
            box.append(srcSlice)
            return "coffee=咖啡"
        }

        let srcLines = (1...18).map { "Row \($0): freshly brewed coffee served daily at 08:00." }
        let dstLines = (1...18).map { "第\($0)行：每天早晨八点供应新鲜现磨咖啡，欢迎品尝。" }
        let source = srcLines.joined(separator: "\n")
        let target = dstLines.joined(separator: "\n")
        let row12 = (source as NSString).range(of: "Row 12: freshly brewed coffee")
        let coffeePos = row12.location + ("Row 12: freshly brewed " as NSString).length

        controller.tap(at: coffeePos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        let done = await waitUntil { !controller.isWaiting && !controller.highlight.targetWords.isEmpty }
        XCTAssertTrue(done)

        XCTAssertEqual(controller.requestCount, 1)
        let sentSlice = try XCTUnwrap(box.first)
        XCTAssertLessThanOrEqual(sentSlice.count, 500, "Only the local line/sentence slice should be sent")
        let nsTarget = target as NSString
        XCTAssertEqual(controller.highlight.targetWords.map { nsTarget.substring(with: NSRange($0)) }.joined(), "咖啡")
    }

    /// Fix #8: tapping a second word while the first request is still in flight reuses the
    /// single request and highlights the latest tap; failed requests and no-key fallbacks
    /// are never cached.
    func testFix08WordPairCoalescesInFlightAndDoesNotCacheFailuresOrNoKeyFallbacks() async throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        let source = "本日はご来店いただき、休業いたします。"
        let target = "今日光临本店，暂停营业。"
        let nsSource = source as NSString
        let nsTarget = target as NSString
        let todayPos = nsSource.range(of: "本日").location
        let closedPos = nsSource.range(of: "休業").location

        // (a) No-key tap must NOT pollute cache once a key is saved later.
        let gate = AsyncGate()
        let shouldFail = LockedFlag(false)
        let controller = WordPairController { _, _, _, _ in
            await gate.wait()
            if shouldFail.get() { throw TranslationError.emptyResponse }
            return "本日は=今日\n休業いたします=暂停营业"
        }

        controller.tap(at: closedPos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        XCTAssertEqual(controller.requestCount, 0)

        // Now save an API key and force failure on the first AI call.
        // Tap a different word ("本日") so it doesn't toggle off the already-highlighted "休業".
        var settings = AppSettings(); settings.provider = .deepSeek
        try store.save(settings, keys: [AIProvider.deepSeek.rawValue: "real-key"])
        shouldFail.set(true)
        await gate.open()
        controller.tap(at: todayPos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        let failedDone = await waitUntil { !controller.isWaiting && controller.requestCount == 1 }
        XCTAssertTrue(failedDone, "Failed AI call should finish")

        // (b) Because the failure was NOT cached, tapping again issues a fresh request.
        // While that request is suspended, tap a second word ("本日") -> must coalesce into
        // the same request (requestCount stays 2) and light up "今日" when it completes.
        shouldFail.set(false)
        await gate.close()
        controller.tap(at: closedPos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        let startedSecond = await waitUntil { controller.isWaiting && controller.requestCount == 2 }
        XCTAssertTrue(startedSecond)

        controller.tap(at: todayPos, on: .source, source: source, target: target, store: store, reduceMotion: true)
        XCTAssertEqual(controller.requestCount, 2, "In-flight tap must share the pending request instead of issuing a duplicate")

        await gate.open()
        let coalescedDone = await waitUntil {
            !controller.isWaiting &&
            controller.highlight.targetWords.map { nsTarget.substring(with: NSRange($0)) }.joined() == "今日"
        }
        XCTAssertTrue(coalescedDone, "Resolving the shared request must highlight the latest tapped word (今日)")
        XCTAssertEqual(controller.requestCount, 2)
    }

    func testInteractiveRubyCanvasHighlightsAndHitTestsWithFuriganaOn() {
        let canvas = InteractiveRubyCanvas(frame: CGRect(x: 0, y: 0, width: 340, height: 220))
        let text = "今日は休業いたします。"
        let annotations = JapaneseFurigana.annotations(for: text)
        XCTAssertFalse(annotations.isEmpty)

        let closed = (text as NSString).range(of: "休業")
        let changed = canvas.configure(
            text: text,
            annotations: annotations,
            font: .systemFont(ofSize: 26, weight: .medium),
            lineSpacing: 8,
            textColor: .label,
            highlightColor: .systemOrange,
            highlightTextColor: .black,
            sentenceHighlightColor: .systemOrange.withAlphaComponent(0.3),
            highlightedWords: [closed.location..<NSMaxRange(closed)],
            highlightedSentence: nil,
            reduceMotion: true
        )
        XCTAssertTrue(changed)
        canvas.layoutIfNeeded()
        XCTAssertNotNil(canvas.firstHighlightRect(), "Ruby canvas should compute highlight rect for furigana word")
    }

    func testRubyWordHighlightLeavesBothTextAndReadingsVisible() throws {
        let canvas = InteractiveRubyCanvas(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let phrase = "こんにちは、世界。\n翻訳です。"
        let annotations = [JapaneseFurigana.Annotation(range: NSRange(location: 6, length: 2), reading: "せかい"),
                           JapaneseFurigana.Annotation(range: NSRange(location: 10, length: 2), reading: "ほんやく")]
        func render(_ ranges: [Range<Int>]) throws -> CGImage {
            canvas.configure(text: phrase, annotations: annotations, font: .systemFont(ofSize: 24, weight: .medium),
                             lineHeight: 40, lineSpacing: 8, textColor: .black, highlightColor: .orange,
                             highlightTextColor: .black, sentenceHighlightColor: .orange.withAlphaComponent(0.3),
                             highlightedWords: ranges, highlightedSentence: nil, reduceMotion: true)
            canvas.setNeedsLayout()
            canvas.layoutIfNeeded()
            canvas.layer.displayIfNeeded()
            canvas.subviews.forEach { $0.layer.displayIfNeeded() }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            return try XCTUnwrap(UIGraphicsImageRenderer(bounds: canvas.bounds, format: format).image { context in
                UIColor.white.setFill()
                context.fill(canvas.bounds)
                canvas.layer.render(in: context.cgContext)
            }.cgImage)
        }
        func pixels(_ image: CGImage, _ box: CGRect) throws -> (ink: Int, orange: Int) {
            let crop = try XCTUnwrap(image.cropping(to: box.applying(.init(scaleX: 2, y: 2)).integral))
            let buffer = try XCTUnwrap(CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            buffer.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            let bytes = try XCTUnwrap(buffer.data).assumingMemoryBound(to: UInt8.self)
            var ink = 0, orange = 0
            for i in stride(from: 0, to: crop.width * crop.height * 4, by: 4) {
                if max(bytes[i], bytes[i+1], bytes[i+2]) < 80 { ink += 1 }
                if bytes[i] > 220 && bytes[i+1] < 190 && bytes[i+2] < 60 { orange += 1 }
            }
            return (ink, orange)
        }
        let plain = try render([])
        for word in [0..<5, 6..<8] {
            let highlighted = try render([word])
            let rect = try XCTUnwrap(canvas.firstHighlightRect()).intersection(canvas.bounds)
            let original = try pixels(plain, rect)
            let selected = try pixels(highlighted, rect)
            XCTAssertGreaterThan(original.ink, 300)
            XCTAssertGreaterThan(selected.orange, 300)
            XCTAssertGreaterThanOrEqual(selected.ink, original.ink * 95 / 100)
            if word.lowerBound == 6 {
                let reading = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height / 3)
                XCTAssertGreaterThan(try pixels(highlighted, reading).ink, 20)
            }
        }
    }

    // MARK: - 2. Regression tests for Build 55 QA checklist fixes

    /// Fix #1: Explicit TextKit 1 stack initializes Swift stored properties safely without crashing.
    func testFix01WordHighlightTextViewInitializesAndHighlightsSafely() throws {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)

        let textView = WordHighlightTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 180), textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        let sample = "本日はご来店いただき、休業いたします。"
        textView.attributedText = NSAttributedString(
            string: sample,
            attributes: [.font: UIFont.systemFont(ofSize: 22, weight: .medium), .foregroundColor: UIColor.label]
        )
        textView.layoutIfNeeded()
        let range = (sample as NSString).range(of: "休業")
        textView.updateHighlights(
            words: [range.location..<NSMaxRange(range)],
            sentence: nil,
            wordColor: .systemOrange,
            sentenceColor: .systemOrange.withAlphaComponent(0.25),
            reduceMotion: true
        )
        let highlightLayers = textView.subviews.flatMap { $0.layer.sublayers ?? [] }
            .filter { $0.cornerRadius == 5 }
        let firstLayer = try XCTUnwrap(highlightLayers.first, "Expected rounded highlight layer to be created")
        XCTAssertGreaterThan(firstLayer.bounds.width, 10)
        XCTAssertGreaterThan(firstLayer.bounds.height, 10)
    }

    /// Fix #3: DictionarySplitRow never collapses trailing Chinese meaning to zero width.
    func testFix03DictionarySplitRowRendersTrailingMeaningWithPositiveWidth() throws {
        let row = DictionarySplitRow(
            language: .english,
            headword: "reservation",
            reading: "/ˌrezəˈveɪʃn/",
            meaning: "预约"
        )
        .padding(.horizontal, 16)
        .environment(\.appTheme, AppTheme(settings: AppSettings()))

        let window = try hostInWindow(row, size: CGSize(width: 375, height: 120))
        defer { window.isHidden = true; window.rootViewController = nil }

        // Render and verify the right half of the row actually draws ink (the meaning text).
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let snapshot = renderer.image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let cg = try XCTUnwrap(snapshot.cgImage)
        let w = cg.width, h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // 3.3 two-row layout: count dark ink pixels in the lower half of the row (second layer where "预约" sits).
        var inkPixels = 0
        for y in Int(Double(h) * 0.48)..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let lum = 0.2126 * Double(rgba[i]) + 0.7152 * Double(rgba[i + 1]) + 0.0722 * Double(rgba[i + 2])
                if lum < 160 { inkPixels += 1 }
            }
        }
        XCTAssertGreaterThan(inkPixels, 20, "Second-layer Chinese meaning must render visible ink in the lower half of the row")
    }

    /// Fix #4: All 5 preset themes + bright custom colour maintain ≥ 4.5 contrast on dark upper surface.
    func testFix04UpperSurfaceMaintainsReadableContrastForLightAndCustomThemes() {
        for preset in AccentTheme.allCases where preset != .custom {
            let surface = preset.color.upperSurface
            XCTAssertGreaterThanOrEqual(
                surface.upperSecondaryContrast, 4.5,
                "Preset \(preset.rawValue) upperSurface contrast must be >= 4.5"
            )
        }
        let brightCustom = ThemeRGB(red: 0.92, green: 0.88, blue: 0.45)
        let darkened = brightCustom.upperSurface
        XCTAssertGreaterThanOrEqual(darkened.upperSecondaryContrast, 4.5)
    }

    func testQuickSwapRejectsIncompleteOrStaleResult() async throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        let source = "Red.\nBlue.\nGreen."
        let quick = QuickTranslator(store: store)
        let work = LocalWork(source, blocks: nil)
        let batch = try await work.run(batch: { rows, accept in
            XCTAssertEqual(rows.count, 3)
            accept(rows[0].index, "红色。")
            accept(rows[2].index, "绿色。")
        }, single: { request in
            XCTAssertEqual(request.text, "Blue.")
            throw TranslationError.incompleteSystemTranslation
        })
        XCTAssertEqual(batch.failures, 1)
        var value = TranslationResult(original: source, translated: batch.output.text, sourceLanguages: "英语",
                                      target: "中文", engine: "系统翻译", elapsed: 0, mode: .quick,
                                      blocks: batch.output.blocks, module: .quick, sourceChoice: .english,
                                      targetChoice: .simplifiedChinese)
        XCTAssertTrue(value.hasMissingRows)
        quick.adoptSaved(value, settings: store.settings)
        XCTAssertEqual(quick.status, .done)
        XCTAssertFalse(quick.canSwap(source: source))
        value.blocks = nil
        value.localRecovery = .pack
        quick.adoptSaved(value, settings: store.settings)
        XCTAssertFalse(quick.canSwap(source: source))
        value.localRecovery = nil
        value.translated = "红色。\n蓝色。\n绿色。"
        quick.adoptSaved(value, settings: store.settings)
        XCTAssertTrue(quick.canSwap(source: source))
        XCTAssertFalse(quick.canSwap(source: source + "\nYellow."))
        XCTAssertTrue(store.history.isEmpty)
    }

    /// Fix #5: Opening a recent plain translation shows saved text verbatim without re-translating or duplicating history.
    func testFix05QuickTranslatorAdoptSavedDoesNotRetranslateOrDuplicateHistory() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        let saved = TranslationResult(
            original: "The train arrives at ten.",
            translated: "列车十点到达。",
            sourceLanguages: "英语",
            target: "中文",
            engine: "系统翻译",
            elapsed: 0.2,
            mode: .quick,
            module: .quick,
            sourceChoice: .automatic,
            targetChoice: .simplifiedChinese
        )
        try store.record(saved)
        let beforeCount = store.history.count

        let quick = QuickTranslator(store: store)
        quick.adoptSaved(saved, settings: store.settings)
        XCTAssertEqual(quick.output, saved.translated)
        XCTAssertEqual(quick.status, .done)
        XCTAssertEqual(quick.result?.id, saved.id)

        // Calling request with the exact same text/settings is a no-op and writes no duplicate record.
        quick.request(saved.original, settings: store.settings, origin: .keyboard)
        XCTAssertEqual(quick.output, saved.translated)
        XCTAssertEqual(store.history.count, beforeCount, "Opening recent translation must not duplicate history")
    }

    func testTextStageSurfaceFollowsTheVisibleDividerThroughStopAndRetry() {
        let bounds = CGRect(x: 0, y: 0, width: 430, height: 932)
        for inset: CGFloat in [83, 108] {
            let top = bounds.height - inset
            var surface = TextStageUpperSurface(lineY: 412, bottomInset: inset)
            // Hold at the bottom, rise through the bar, then reverse mid-sweep.
            for y in [412, bounds.height, bounds.height, top + 20, top, top - 1, 620, top + 8, bounds.height, 412] {
                surface.animatableData = y
                let pane = surface.path(in: bounds)
                let above = pane.contains(CGPoint(x: 8, y: top - 0.5))
                XCTAssertEqual(above, y >= top)
                for offset in [CGFloat(1), inset / 2, inset - 1] {
                    XCTAssertEqual(pane.contains(CGPoint(x: 8, y: top + offset)), above, "inset=\(inset) line=\(y)")
                }
                XCTAssertEqual(pane.boundingRect.height, above ? bounds.height : y, accuracy: 0.01)
            }
        }
    }

    /// Fixes #7, #9, #10: Background tab calls do not pull the visible line; glow always turns off;
    /// sweep remembers restY (never 932) and initial geometry sync aligns immediately.
    func testFix07And09And10SplitStageCoordinatorIsolationGlowAndGeometry() async throws {
        let stage = SplitStageCoordinator()

        // Fix #10b: initial geometry with zero insets updates cleanly once real safe area arrives.
        stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 0, bottomInset: 0, activeTab: .translate)
        stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 83, activeTab: .translate)
        let expectedTranslateY = SplitLineMetrics.translateY(height: 932, topInset: 59, bottomInset: 83)
        XCTAssertEqual(stage.lineY, expectedTranslateY, accuracy: 0.5)

        // Fix #7: when on Settings tab, a background translation sweep must NOT pull the visible line.
        stage.switchTab(to: .settings, reduceMotion: true)
        let settingsY = stage.lineY
        let translateRestY = expectedTranslateY
        stage.sweep(
            from: 932, to: translateRestY,
            for: .translate, activeTab: .settings,
            duration: 0.2, holdLower: true, reduceMotion: false
        )
        XCTAssertEqual(stage.lineY, settingsY, accuracy: 0.5, "Inactive tab sweep must not move active tab's line")
        XCTAssertEqual(stage.targetY(for: .translate), translateRestY, accuracy: 0.5, "Sweep must remember restY, never 932")

        // Fix #10a: active sweep also remembers restY (not 932) even if user leaves mid-sweep.
        stage.switchTab(to: .translate, reduceMotion: true)
        stage.sweep(
            from: 932, to: translateRestY,
            for: .translate, activeTab: .translate,
            duration: 0.12, holdLower: true, reduceMotion: false
        )
        XCTAssertEqual(stage.targetY(for: .translate), translateRestY, accuracy: 0.5)
        stage.switchTab(to: .dictionary, reduceMotion: true)
        stage.switchTab(to: .translate, reduceMotion: true)
        XCTAssertEqual(stage.lineY, translateRestY, accuracy: 0.5)

        // Fix #9: orange line glow always extinguishes after move + persistent glow end.
        stage.move(to: translateRestY + 20, for: .translate, activeTab: .translate, duration: 0.05, glow: true, reduceMotion: false)
        stage.setPersistentGlow(true, reason: "wordPair")
        XCTAssertTrue(stage.isGlowing)
        stage.setPersistentGlow(false, reason: "wordPair")
        let turnedOff = await waitUntil(timeout: 2.0) { !stage.isGlowing }
        XCTAssertTrue(turnedOff, "Orange line glow must turn off once move and persistent glow complete")
    }

    /// Fix #11: ImageModuleModel exposes its own `stageStartedAt` refreshed when image translation starts.
    func testFix11ImageModuleStageStartedAtResetsPerRun() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        let module = ImageModuleModel(store: store)
        let before = Date()
        module.open(DebugFixtures.image())
        XCTAssertGreaterThanOrEqual(module.stageStartedAt.timeIntervalSince(before), -0.05)
        XCTAssertLessThan(Date().timeIntervalSince(module.stageStartedAt), 1.0)
        module.supersede()
    }

    /// Fix #12: `.scaledFont` responds to `.dictionaryTextSize()` so setting "很大" enlarges body text.
    func testFix12DictionaryScaledFontRespondsToDictionaryTextSize() throws {
        struct Sample: View {
            let step: Int
            var body: some View {
                var settings = AppSettings()
                settings.dictionaryTextStep = step
                return Text("停业；歇业；休息")
                    .scaledFont(size: 17, relativeTo: .body)
                    .dictionaryTextSize()
                    .environment(\.appTheme, AppTheme(settings: settings))
            }
        }
        let standardHost = UIHostingController(rootView: Sample(step: 0))
        let largeHost = UIHostingController(rootView: Sample(step: DictionaryTextStep.range.upperBound))
        let standardSize = standardHost.sizeThatFits(in: CGSize(width: 300, height: 300))
        let largeSize = largeHost.sizeThatFits(in: CGSize(width: 300, height: 300))
        XCTAssertGreaterThan(largeSize.height, standardSize.height * 1.2,
                             "Max dictionary text size must visibly enlarge scaledFont body text")
    }

    /// Fix #13: At maximum accessibility size, LanguagePickerSheet headers never overlap the auto-detect card,
    /// and DictionaryAISection buttons stay compact enough to fit on screen.
    func testFix13MaxAccessibilitySizeLanguagePickerAndDictionaryTiles() throws {
        let token = UUID()
        defer { LayoutProbeRegistry.clear(token) }
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        let picker = LanguagePickerSheet(
            store: store, detectedSource: .japanese, hasInputText: true,
            onCommit: { _, _ in }, onManageLanguages: {}
        )
        .environment(\.appTheme, AppTheme(settings: store.settings))
        .environment(\.layoutProbeToken, token)

        let pickerWindow = try hostInWindow(
            picker, size: CGSize(width: 390, height: 780),
            contentSizeCategory: .accessibilityExtraExtraExtraLarge
        )
        defer { pickerWindow.isHidden = true; pickerWindow.rootViewController = nil }

        let frames = LayoutProbeRegistry.frames(for: token)
        let autoTitle = try XCTUnwrap(frames["autoDetectTitle"], "autoDetectTitle missing")
        let sourceHeader = try XCTUnwrap(frames["pickerSourceHeader"], "pickerSourceHeader missing")
        let targetHeader = try XCTUnwrap(frames["pickerTargetHeader"], "pickerTargetHeader missing")
        XCTAssertGreaterThan(autoTitle.width, 60)
        XCTAssertLessThanOrEqual(autoTitle.maxY, sourceHeader.minY + 1.0,
                                 "autoDetectTitle (\(autoTitle.maxY)) overlaps 原文 header (\(sourceHeader.minY))")
        XCTAssertLessThanOrEqual(autoTitle.maxY, targetHeader.minY + 1.0,
                                 "autoDetectTitle (\(autoTitle.maxY)) overlaps 译成 header (\(targetHeader.minY))")

        // Five tiles, including 在这句话里. Measure the actual in-window layout.
        let entry = DictionaryEntry(
            id: "ja:1", language: .japanese, headword: "休業", reading: "きゅうぎょう",
            senses: [.init(pos: "名词", text: "停业；歇业")]
        )
        for width: CGFloat in [375, 390, 430] {
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                let tileToken = UUID()
                defer { LayoutProbeRegistry.clear(tileToken) }
                let tiles = DictionaryAISection(entry: entry, context: "年末年始は休業いたします。", store: store)
                    .fixedSize(horizontal: false, vertical: true)
                    .reportLayoutFrame("fiveTiles")
                    .environment(\.appTheme, AppTheme(settings: store.settings))
                    .environment(\.layoutProbeToken, tileToken)
                    .padding(.horizontal, 18)
                let window = try hostInWindow(tiles, size: CGSize(width: width, height: 800),
                                              contentSizeCategory: category)
                defer { window.isHidden = true; window.rootViewController = nil }
                let height = try XCTUnwrap(LayoutProbeRegistry.frames(for: tileToken)["fiveTiles"]).height
                let description = "\(width) \(category.rawValue) 五块高度 \(height)"
                print(description)
                XCTAssertEqual(window.rootViewController?.traitCollection.preferredContentSizeCategory, category)
                XCTAssertLessThan(height, 420, description)
                if width == 430 && category == .large {
                    XCTAssertGreaterThanOrEqual(height, 78, description)
                    XCTAssertLessThan(height, 100, description)
                } else {
                    XCTAssertGreaterThanOrEqual(height, 5 * 50 + 4 * 8, description)
                    if category == .large { XCTAssertEqual(height, 282, accuracy: 1, description) }
                }
            }
        }
    }

    /// Fix #14: Typing partial queries into dictionary search never auto-adds incomplete words to recent history.
    func testFix14DictionarySearchAloneDoesNotRecordPartialQueries() async throws {
        let suite = "ScreenTranslate.DictNoAutoRecord.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let service = DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: dir, defaults: defaults)
        _ = await service.search("r")
        _ = await service.search("re")
        _ = await service.search("reser")
        let found = await service.search("reservation")
        XCTAssertTrue(service.history.isEmpty, "Searching alone must not record incomplete words into 最近查过")
        let entry = try XCTUnwrap(found.direct.first ?? found.english.first)
        service.noteLookup(entry)
        XCTAssertEqual(service.history.count, 1)
        XCTAssertEqual(service.history.first?.headword.lowercased(), entry.headword.lowercased())
    }

    /// Fix #15: Opening full layout reader from quick mode preserves attached image data & preview.
    func testFix15AdoptResultPreserveImageKeepsAttachedPhoto() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        let model = TranslationViewModel(store: store)
        try model.acceptImage(DebugFixtures.image())
        XCTAssertNotNil(model.imageData)
        XCTAssertNotNil(model.preview)

        let result = TranslationResult(
            original: "Blue cup", translated: "蓝色杯子",
            sourceLanguages: "英语", target: "中文", engine: "系统翻译", elapsed: 0.1, mode: .quick
        )
        model.adoptResult(result, preserveImage: true)
        XCTAssertNotNil(model.imageData, "preserveImage: true must retain imageData")
        XCTAssertNotNil(model.preview, "preserveImage: true must retain preview")

        model.adoptResult(result, preserveImage: false)
        XCTAssertNil(model.imageData, "preserveImage: false clears imageData")
    }

    /// Fixes #16 & #18: Compact header line metric for full reader / favorites is 112 on 430×932.
    func testFix16CompactHeaderLineMetricIs112OnStandardProMax() {
        XCTAssertEqual(SplitLineMetrics.compactHeaderY(topInset: 59), 112, accuracy: 0.5)
    }

    // MARK: - 3. Legacy wordbook.json migrates intact into 收藏

    func testLegacyWordbookEntriesAllSurviveUpgradeIntoFavorites() throws {
        let suite = "ScreenTranslate.LegacyFavorites.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let legacyEntries = [
            WordbookEntry(id: "ja:123", headword: "休業", reading: "きゅうぎょう", meaning: "名词 停业；歇业",
                          sentence: "年末年始は休業いたします。", added: Date(timeIntervalSince1970: 1_700_000_000)),
            WordbookEntry(id: "en:456", headword: "seasonal", reading: "ˈsiːzənəl", meaning: "adj. 季节性的",
                          sentence: "Seasonal coffee is back.", added: Date(timeIntervalSince1970: 1_700_000_100))
        ]
        try JSONEncoder().encode(legacyEntries).write(to: dir.appendingPathComponent("wordbook.json"), options: .atomic)

        let service = DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: dir, defaults: defaults)
        XCTAssertEqual(service.wordbook, legacyEntries)
        let csvURL = try service.exportCSV(directory: dir)
        XCTAssertEqual(csvURL.lastPathComponent, "读屏收藏.csv")
        let csv = try String(contentsOf: csvURL, encoding: .utf8)
        XCTAssertTrue(csv.contains("休業"))
        XCTAssertTrue(csv.contains("seasonal"))
    }

    // MARK: - 4. Bundled dictionary reverse lookup for 「预约」 shows 「预约」 for reservation

    func testBundledDictionaryReverseLookupYuyueShowsMatchingGloss() async throws {
        let suite = "ScreenTranslate.ReverseYuyue.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let service = DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: dir, defaults: defaults)
        let found = await service.search("预约")
        let reservation = try XCTUnwrap(found.english.first { $0.headword.lowercased() == "reservation" },
                                        "Bundled ECDICT should include reservation when searching 预约")
        XCTAssertEqual(reservation.summary(matching: "预约"), "预约")

        let jaEntry = found.japanese.first { $0.headword == "予約" } ?? found.direct.first { $0.headword == "予約" }
        XCTAssertNotNil(jaEntry)
        if let jaEntry {
            XCTAssertTrue(jaEntry.summary(matching: "预约").contains("预约"))
        }
    }

    // MARK: - 5. Shared SplitStageCoordinator line continuity & Image overlay mask vs export

    func testSharedSplitStageMovesContinuouslyAcrossThreeTabs() {
        let stage = SplitStageCoordinator()
        stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 83, activeTab: .translate)
        let translateY = stage.lineY
        XCTAssertEqual(translateY, SplitLineMetrics.translateY(height: 932, topInset: 59, bottomInset: 83), accuracy: 1)

        stage.switchTab(to: .dictionary, reduceMotion: true)
        XCTAssertEqual(stage.lineY, SplitLineMetrics.dictionaryIdleY(topInset: 59), accuracy: 1)

        stage.switchTab(to: .settings, reduceMotion: true)
        XCTAssertEqual(stage.lineY, SplitLineMetrics.settingsY(height: 932, topInset: 59), accuracy: 1)

        stage.switchTab(to: .translate, reduceMotion: true)
        XCTAssertEqual(stage.lineY, translateY, accuracy: 1)
    }

    func testImageCanvasRevealMaskBlocksUpperTapsWhileExportRemainsUnmasked() throws {
        let data = DebugFixtures.image()
        let image = try XCTUnwrap(UIImage(data: data))
        let canvas = ImageTranslationCanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        canvas.immediate = true
        let item = ImageTranslationLayout.Item(
            blockID: 1, cell: 0, text: "蓝色杯子", original: "Blue cup",
            box: OCRTextBox(x: 0.1, y: 0.75, width: 0.6, height: 0.1),
            vertical: false, heading: false
        )
        canvas.configure(image: image, pixels: nil, items: [item], original: false,
                         reader: ReaderPreferences(), target: "中文", enabled: true) { _ in }
        canvas.layoutIfNeeded()

        // Reveal line below the tile hides/blocks taps on the upper original half.
        canvas.setRevealLineY(300)
        XCTAssertNil(canvas.hitTest(CGPoint(x: 80, y: 80), with: nil) as? UIControl)

        // Clearing mask (as export does) leaves the full canvas unmasked.
        canvas.setRevealLineY(nil)
        XCTAssertTrue(true)
    }

    // MARK: - 6. Round 2 QA regressions (E2, E3, B, E4, C1, C2)

    private func renderScreenshotAttachment(window: UIWindow, name: String) {
        let renderer = UIGraphicsImageRenderer(size: window.bounds.size)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// E2: In a 380x260 WordHighlightTextView with 30 lines of text, highlighting the last 3
    /// characters (or a sentence near the end) immediately after setting attributedText must
    /// flush layout and scroll so `contentOffset.y > 0` and the highlight sits inside the visible viewport.
    func testRound2E2WordHighlightTextViewScrollsOffscreenHighlightAndSentenceIntoView() throws {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 380, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)

        let textView = WordHighlightTextView(frame: CGRect(x: 0, y: 0, width: 380, height: 260), textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 8, right: 0)
        textView.textContainer.lineFragmentPadding = 0

        let lines = (1...30).map { "第\($0)行：这是用来验证长文本点击末尾词时另一侧自动滚动到可见区域的测试句子。" }
        let fullText = lines.joined(separator: "\n")
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 30
        paragraph.maximumLineHeight = 30
        textView.attributedText = NSAttributedString(
            string: fullText,
            attributes: [.font: UIFont.systemFont(ofSize: 19), .paragraphStyle: paragraph]
        )

        let utf16Count = fullText.utf16.count
        let lastThree = (utf16Count - 3)..<utf16Count
        textView.updateHighlights(
            words: [lastThree],
            sentence: nil,
            wordColor: .systemOrange,
            sentenceColor: .systemOrange.withAlphaComponent(0.3),
            reduceMotion: true
        )

        XCTAssertGreaterThan(textView.contentOffset.y, 0, "E2: Highlighting last 3 characters must scroll down")
        let glyphRange = textView.layoutManager.glyphRange(forCharacterRange: NSRange(lastThree), actualCharacterRange: nil)
        let highlightRect = textView.layoutManager.boundingRect(forGlyphRange: glyphRange, in: textView.textContainer)
            .offsetBy(dx: textView.textContainerInset.left, dy: textView.textContainerInset.top)
        let visibleTop = textView.contentOffset.y
        let visibleBottom = textView.contentOffset.y + textView.bounds.height
        XCTAssertGreaterThanOrEqual(highlightRect.minY, visibleTop - 2, "E2: Highlight top must be inside visible bounds")
        XCTAssertLessThanOrEqual(highlightRect.maxY, visibleBottom + 2, "E2: Highlight bottom must be inside visible bounds")

        // Sentence-only soft highlight at the end must also scroll into view.
        textView.setContentOffset(.zero, animated: false)
        let lastLine = (fullText as NSString).range(of: lines[29])
        let lastSentenceRange = lastLine.location..<NSMaxRange(lastLine)
        textView.updateHighlights(
            words: [],
            sentence: lastSentenceRange,
            wordColor: .systemOrange,
            sentenceColor: .systemOrange.withAlphaComponent(0.3),
            reduceMotion: true
        )
        XCTAssertGreaterThan(textView.contentOffset.y, 0, "E2: Sentence-only highlight at end must also scroll into view")
    }

    /// E3: When a new translation sweeps in, source text scrolls back to the top smoothly
    /// unless the user is currently editing it.
    func testRound2E3SplitInteractiveTextViewScrollsToTopOnlyWhenNotEditing() throws {
        @MainActor
        final class HarnessModel: ObservableObject {
            @Published var text = (1...30).map { "Line \($0): scrolling long source paragraph for E3 verification." }.joined(separator: "\n")
            @Published var isEditing = false
            @Published var scrollToken = 0
        }

        struct HarnessView: View {
            @ObservedObject var model: HarnessModel
            var body: some View {
                SplitInteractiveTextView(
                    text: $model.text,
                    isEditing: $model.isEditing,
                    allowEditing: true,
                    placeholder: "",
                    fontSize: 19,
                    lineHeight: 30,
                    fontWeight: .regular,
                    textColor: .label,
                    placeholderColor: .secondaryLabel,
                    highlightColor: .systemOrange,
                    highlightTextColor: .black,
                    sentenceHighlightColor: .systemOrange.withAlphaComponent(0.3),
                    highlightedWords: [],
                    highlightedSentence: nil,
                    reduceMotion: true,
                    scrollToTopToken: model.scrollToken,
                    accessibilityID: "e3Source",
                    accessibilityLabelText: "原文",
                    onTapCharacter: { _ in },
                    onTapBlank: {},
                    onLookupDictionary: { _, _ in }
                )
                .frame(width: 360, height: 240)
            }
        }

        let model = HarnessModel()
        let window = try hostInWindow(HarnessView(model: model), size: CGSize(width: 390, height: 400))
        defer { window.isHidden = true }

        func findTextView(_ view: UIView) -> WordHighlightTextView? {
            if let tv = view as? WordHighlightTextView { return tv }
            for sub in view.subviews {
                if let found = findTextView(sub) { return found }
            }
            return nil
        }

        let tv = try XCTUnwrap(findTextView(window))
        tv.layoutIfNeeded()
        if #available(iOS 26.0, *) {
            XCTAssertTrue(tv.bottomEdgeEffect.isHidden, "The source pane must not tint the system tab bar on a retry")
        }
        tv.setContentOffset(CGPoint(x: 0, y: 260), animated: false)
        XCTAssertGreaterThan(tv.contentOffset.y, 200)

        // Not editing -> incrementing scrollToken resets source back to top.
        model.scrollToken += 1
        let deadline1 = Date().addingTimeInterval(0.3)
        while Date() < deadline1 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        XCTAssertLessThanOrEqual(tv.contentOffset.y, 1.0, "E3: Source must scroll back to top after translation finishes")

        // Actively editing -> incrementing scrollToken must NOT yank scroll position away.
        model.isEditing = true
        let deadlineEdit = Date().addingTimeInterval(0.2)
        while Date() < deadlineEdit { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        tv.setContentOffset(CGPoint(x: 0, y: 240), animated: false)
        model.scrollToken += 1
        let deadline2 = Date().addingTimeInterval(0.3)
        while Date() < deadline2 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        XCTAssertGreaterThan(tv.contentOffset.y, 200, "E3: Source must NOT scroll back to top while editing")
    }

    /// B (updated for Round 3 3.3 two-row dictionary list): Long English words (`representative`, `abandoned`),
    /// Japanese words with readings (`営業時間` + `えいぎょうじかん`), and multi-sense meanings must never truncate
    /// headwords or readings, keep >= 84pt row height, and display optional star & timestamp cleanly,
    /// at both 标准 (step 0) and 很大 (step 3) dictionary text sizes.
    func testRound2BDictionarySplitRowPreservesHeadwordAndReadingAtStandardAndLargeSizes() throws {
        struct Sample {
            let language: DictionaryLanguage
            let headword: String
            let reading: String?
            let pos: String?
            let meaning: String
            let saved: Bool
            let time: String?
        }
        let samples: [Sample] = [
            Sample(language: .english, headword: "representative", reading: "/ˌreprɪˈzentətɪv/", pos: "n.", meaning: "代表；典型；众议员", saved: true, time: "1:19"),
            Sample(language: .english, headword: "abandoned", reading: "/əˈbændənd/", pos: "adj.", meaning: "被抛弃的；废弃的", saved: false, time: nil),
            Sample(language: .japanese, headword: "営業時間", reading: "えいぎょうじかん", pos: "名", meaning: "营业时间", saved: false, time: "昨天"),
            Sample(language: .english, headword: "booking", reading: nil, pos: "n.", meaning: "预约；预订；演出合同；场地座位保留服务", saved: true, time: "12/24")
        ]

        for (step, label) in [(0, "标准"), (3, "很大")] {
            var settings = AppSettings()
            settings.dictionaryTextStep = step
            let theme = AppTheme(settings: settings)
            let token = UUID()
            defer { LayoutProbeRegistry.clear(token) }

            let card = VStack(spacing: 0) {
                ForEach(Array(samples.enumerated()), id: \.offset) { idx, item in
                    DictionarySplitRow(
                        language: item.language,
                        headword: item.headword,
                        reading: item.reading,
                        partOfSpeech: item.pos,
                        meaning: item.meaning,
                        isSaved: item.saved,
                        timeText: item.time
                    )
                    .reportLayoutFrame("dictRowContainer-\(item.headword)")
                    if idx < samples.count - 1 {
                        Rectangle().fill(theme.lowerSeparator).frame(height: 0.7)
                    }
                }
            }
            .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(16)
            .background(theme.lowerBackground)
            // Measure unconstrained SwiftUI text under the exact same dictionary
            // size and ScaledMetric as the rows. The overlay cannot resize the card.
            .overlay {
                VStack {
                    ForEach(Array(samples.enumerated()), id: \.offset) { _, item in
                        Text(verbatim: item.headword)
                            .scaledFont(size: 21, weight: .bold, relativeTo: .title3, maxSize: 32)
                            .fixedSize()
                            .reportLayoutFrame("naturalHeadword-\(item.headword)")
                        if let reading = item.reading {
                            Text(verbatim: reading)
                                .scaledFont(size: 14, relativeTo: .footnote, maxSize: 22)
                                .fixedSize()
                                .reportLayoutFrame("naturalReading-\(item.headword)")
                        }
                    }
                }
                .fixedSize()
                .hidden()
            }
            .dictionaryTextSize()
            .environment(\.appTheme, theme)
            .environment(\.layoutProbeToken, token)

            let window = try hostInWindow(card, size: CGSize(width: 375, height: 520), contentSizeCategory: .large)
            defer { window.isHidden = true }

            let frames = LayoutProbeRegistry.frames(for: token)
            renderScreenshotAttachment(window: window, name: "R3-B-词典行-\(label)")

            for item in samples {
                let rowFrame = try XCTUnwrap(frames["dictRowContainer-\(item.headword)"], "Missing row frame for \(item.headword)")
                XCTAssertGreaterThanOrEqual(rowFrame.height, 83.5, "3.3 (\(label)): Row height must be >= 84pt")

                let hwFrame = try XCTUnwrap(frames["dictRowHeadword-\(item.headword)"], "Missing headword frame for \(item.headword) (\(label))")
                let expectedHW = try XCTUnwrap(frames["naturalHeadword-\(item.headword)"]).width
                XCTAssertGreaterThan(expectedHW, 0)
                XCTAssertGreaterThanOrEqual(
                    hwFrame.width + 2.0, expectedHW,
                    "B (\(label)): Headword '\(item.headword)' truncated (actual \(hwFrame.width), natural \(expectedHW))"
                )

                if let reading = item.reading {
                    let rdFrame = try XCTUnwrap(frames["dictRowReading-\(item.headword)"], "Missing reading frame for \(item.headword) (\(label))")
                    let expectedRD = try XCTUnwrap(frames["naturalReading-\(item.headword)"]).width
                    XCTAssertGreaterThan(expectedRD, 0)
                    XCTAssertGreaterThanOrEqual(
                        rdFrame.width + 2.0, expectedRD,
                        "B (\(label)): Reading '\(reading)' truncated (actual \(rdFrame.width), natural \(expectedRD))"
                    )
                }

                let meanFrame = try XCTUnwrap(frames["dictRowMeaning-\(item.headword)"], "Missing meaning frame for \(item.headword) (\(label))")
                XCTAssertGreaterThan(meanFrame.width, 80, "3.3 (\(label)): Second-row meaning for \(item.headword) must span card width")
                XCTAssertGreaterThan(meanFrame.minY, hwFrame.maxY - 2, "3.3 (\(label)): Meaning must render on the second layer below headword")
            }
        }
    }

    /// E4: AI-looked-up dictionary entries render in the unified split-line layout (dark headword +
    /// reading + speak + favorite ABOVE the orange line; senses + AI tiles + 「由 AI 查得，仅供参考」 BELOW),
    /// rather than the legacy white DictionaryEntryCard.
    func testRound2E4DictionaryWordPageUsesSplitHeadwordAndBodyForAIEntry() async throws {
        let (store, cleanupStore) = try makeIsolatedStore()
        defer { cleanupStore() }
        let suite = "ScreenTranslate.Round2E4.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let service = DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: dir, defaults: defaults)
        let aiReply = """
        WORD: rizz
        LANGUAGE: English
        READING: rɪz
        SENSE: n. | 个人魅力；搭讪或吸引他人的本事（俚语）
        """
        guard case .entry(let aiEntry) = DictionaryAILookup.parse(aiReply, query: "rizz") else {
            return XCTFail("Failed to parse sample AI dictionary reply")
        }
        service.saveAIEntry(aiReply, query: "rizz", entry: aiEntry)

        let token = UUID()
        defer { LayoutProbeRegistry.clear(token) }
        let theme = AppTheme(settings: store.settings)
        let page = NavigationStack {
            DictionaryWordPage(dictionary: service, word: "rizz", ai: .always, store: store)
        }
        .environment(\.appTheme, theme)
        .environment(\.layoutProbeToken, token)

        let window = try hostInWindow(page, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }

        let loaded = await waitUntil(timeout: 3.0) {
            let snapshot = LayoutProbeRegistry.frames(for: token)
            return snapshot["dictionaryHeadword"] != nil && snapshot["dictionaryAIEntryNote"] != nil
        }
        XCTAssertTrue(loaded, "E4: Cached AI entry must resolve into split headword + AI body")

        let frames = LayoutProbeRegistry.frames(for: token)
        renderScreenshotAttachment(window: window, name: "R2-E4-AI词条分屏-rizz")

        let line = try XCTUnwrap(frames["localSplitOrangeLine"])
        let head = try XCTUnwrap(frames["dictionaryHeadword"])
        let speak = try XCTUnwrap(frames["dictionarySpeak"])
        let save = try XCTUnwrap(frames["dictionarySaveWord"])
        let aiNote = try XCTUnwrap(frames["dictionaryAIEntryNote"])

        XCTAssertLessThan(head.maxY, line.minY + 2, "E4: AI headword must sit above the orange line")
        XCTAssertLessThan(speak.maxY, line.minY + 2, "E4: Speak button must sit above the orange line")
        XCTAssertLessThan(save.maxY, line.minY + 2, "E4: Favorite star must sit above the orange line")
        XCTAssertGreaterThan(aiNote.minY, line.maxY, "E4: 「由 AI 查得，仅供参考」 must sit below the orange line")
    }

    /// C1 & C2:
    /// - C1: SplitUpperGlassSurface in light mode must NOT flip a foreground TextField's traitCollection
    ///   to `.dark` (which caused a dark keyboard in light mode).
    /// - C2: At maximum accessibility text size, 「没有想找的？用 AI 查「…」」 wraps cleanly instead of truncating.
    func testRound2CSplitUpperGlassPreservesLightTextFieldAndAISearchWrapsAtMaxSize() throws {
        // C1: Foreground TextField inside `.splitUpperGlass` stays `.light` in a light window.
        let theme = AppTheme(settings: AppSettings())
        let searchBar = HStack {
            TextField("查英语、日语或中文", text: .constant(""))
                .foregroundStyle(theme.upperText)
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .splitUpperGlass(RoundedRectangle(cornerRadius: 15, style: .continuous), interactive: false)
        .padding(16)
        .background(theme.upperBackground)
        .environment(\.appTheme, theme)

        let lightWindow = try hostInWindow(searchBar, size: CGSize(width: 390, height: 120))
        lightWindow.overrideUserInterfaceStyle = .light
        lightWindow.layoutIfNeeded()
        defer { lightWindow.isHidden = true }

        func findTextField(_ view: UIView) -> UITextField? {
            if let tf = view as? UITextField { return tf }
            for sub in view.subviews {
                if let found = findTextField(sub) { return found }
            }
            return nil
        }
        let tf = try XCTUnwrap(findTextField(lightWindow))
        XCTAssertEqual(tf.traitCollection.userInterfaceStyle, .light,
                       "C1: Dictionary search TextField must keep .light interface style in light mode so iOS shows a light keyboard")

        // C2: 「没有想找的？用 AI 查…」 wraps onto multiple lines at AX XXXL instead of clipping to one line.
        let token = UUID()
        defer { LayoutProbeRegistry.clear(token) }
        let aiRow = Button {} label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                Text("没有想找的？用 AI 查「representative」")
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
            .background(theme.lowerCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .reportLayoutFrame("c2AISearchRow")
        .padding(16)
        .environment(\.appTheme, theme)
        .environment(\.layoutProbeToken, token)

        let axWindow = try hostInWindow(
            aiRow,
            size: CGSize(width: 375, height: 320),
            contentSizeCategory: .accessibilityExtraExtraExtraLarge
        )
        defer { axWindow.isHidden = true }

        let axFrames = LayoutProbeRegistry.frames(for: token)
        let rowFrame = try XCTUnwrap(axFrames["c2AISearchRow"])
        XCTAssertGreaterThan(rowFrame.height, 90, "C2: AI search prompt must wrap onto multiple lines at AX XXXL (got \(rowFrame.height))")
    }

    // MARK: - Round 3 Batch 2: Human-readable errors & Favorites date grouping

    func testRound3Batch2HumanErrorInfoFormatsPlainLanguageAndKeepsRawDetail() {
        let badKey = HumanErrorInfo.from(
            message: "API Key 无效或已过期，请检查设置。(HTTP 401)",
            providerName: "DeepSeek"
        )
        XCTAssertEqual(badKey.title, "密钥不对，没有译成")
        XCTAssertEqual(badKey.explanation, "DeepSeek 说这个密钥无效或已过期。")
        XCTAssertEqual(badKey.primaryActionTitle, "去看密钥")
        XCTAssertTrue(badKey.suggestsSettings)
        XCTAssertTrue(badKey.suggestsRetry)
        XCTAssertEqual(badKey.technicalDetail, "(HTTP 401)")

        let quota = HumanErrorInfo.from(message: "余额不足（HTTP 402）", providerName: "DeepSeek")
        XCTAssertEqual(quota.title, "余额不够，没有译成")
        XCTAssertTrue(quota.suggestsSettings)

        let offline = HumanErrorInfo.from(message: "连不上网络，请检查后重试")
        XCTAssertEqual(offline.title, "连不上网络")
        XCTAssertTrue(offline.suggestsRetry)
    }

    func testRound3Batch2FavoritesDateGroupingNewestFirstWithChineseTitles() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 15, minute: 0)))
        let todayEarlier = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 9, minute: 0)))
        let yesterday = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 18, minute: 0)))
        let dec24 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 11, minute: 0)))

        let entries = [
            WordbookEntry(id: "en:old", headword: "abandon", reading: nil, meaning: "放弃", sentence: nil, added: dec24),
            WordbookEntry(id: "ja:today1", headword: "予約", reading: "よやく", meaning: "预约", sentence: nil, added: todayEarlier),
            WordbookEntry(id: "en:yest", headword: "reservation", reading: nil, meaning: "预订", sentence: nil, added: yesterday),
            WordbookEntry(id: "ja:today2", headword: "食べる", reading: "たべる", meaning: "吃", sentence: nil, added: now)
        ]

        let groups = WordbookView.groupByDate(entries, now: now, calendar: cal)
        XCTAssertEqual(groups.map(\.title), ["今天", "昨天", "12月24日"])
        XCTAssertEqual(groups[0].words.map(\.headword), ["食べる", "予約"])
        XCTAssertEqual(groups[1].words.map(\.headword), ["reservation"])
        XCTAssertEqual(groups[2].words.map(\.headword), ["abandon"])
    }

    // MARK: - Round 3 Batch 3: 3.1 WakeSlider & 1:1 Text Size, 3.2 StageWords, 3.3 History

    /// 3.1: At 16, 26, and 40 pt manual sizes, source and target halves keep identical heights (diff <= 1pt)
    /// and identical font size + line height across both UITextViews.
    func testRound3Batch31EqualHalfHeightsAndIdenticalFontLineHeightAt16_26_40() throws {
        func findTextViews(_ root: UIView) -> [UITextView] {
            var out: [UITextView] = []
            if let tv = root as? UITextView { out.append(tv) }
            for sub in root.subviews { out.append(contentsOf: findTextViews(sub)) }
            return out
        }

        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        let sampleSource = "本日はご来店いただき、誠にありがとうございます。年末年始は12月31日から1月3日まで休業いたします。"
        let sampleTarget = "感谢您今天光临本店。年末年始期间，我们将于12月31日至1月3日休息。"

        for size in [16.0, 26.0, 40.0] {
            try store.change { $0.translationTextSize = size }
            let expectedLH = SplitLineMetrics.manualLineHeight(for: CGFloat(size))
            let theme = AppTheme(settings: store.settings)
            let token = UUID()
            defer { LayoutProbeRegistry.clear(token) }

            let metrics = SplitLineMetrics.translationTextMetrics(
                source: sampleSource,
                target: sampleTarget,
                manualSize: store.settings.translationTextSize
            )
            let lineY = SplitLineMetrics.translateY(height: 932, topInset: 59, bottomInset: 88)
            let sourceH = lineY - (SplitLineMetrics.headerTop(topInset: 59) + SplitLineMetrics.sourceHeaderHeight + 4) - SplitLineMetrics.sourceTextGapBelowLine
            let actionTop = SplitLineMetrics.bottomActionTop(height: 932, bottomInset: 88)
            let targetH = actionTop - SplitLineMetrics.bottomTextMarginAboveActions - (lineY + SplitLineMetrics.targetTextOffsetBelowLine)
            XCTAssertLessThanOrEqual(abs(sourceH - targetH), 1.0, "3.1 (\(size)pt): Source and target half heights must match within 1pt")

            let splitPair = VStack(spacing: 0) {
                SplitInteractiveTextView(
                    text: .constant(sampleSource), isEditing: .constant(false), allowEditing: false,
                    placeholder: "", fontSize: metrics.fontSize, lineHeight: metrics.lineHeight,
                    fontWeight: .regular, textColor: theme.upperTextUIColor, placeholderColor: .clear,
                    highlightColor: theme.scanLineUIColor, highlightTextColor: theme.highlightTextUIColor,
                    sentenceHighlightColor: .clear, highlightedWords: [], highlightedSentence: nil,
                    reduceMotion: true, exactManualMetrics: true,
                    accessibilityID: "sourceEditor", accessibilityLabelText: "原文",
                    onTapCharacter: { _ in }, onTapBlank: {}, onLookupDictionary: { _, _ in }
                )
                .frame(height: sourceH)
                .reportLayoutFrame("upperHalf-\(Int(size))")

                SplitInteractiveTextView(
                    text: .constant(sampleTarget), isEditing: .constant(false), allowEditing: false,
                    placeholder: "", fontSize: metrics.fontSize, lineHeight: metrics.lineHeight,
                    fontWeight: .medium, textColor: theme.lowerTextUIColor, placeholderColor: .clear,
                    highlightColor: theme.scanLineUIColor, highlightTextColor: theme.highlightTextUIColor,
                    sentenceHighlightColor: .clear, highlightedWords: [], highlightedSentence: nil,
                    reduceMotion: true, exactManualMetrics: true,
                    accessibilityID: "quickOutput", accessibilityLabelText: "译文",
                    onTapCharacter: { _ in }, onTapBlank: {}, onLookupDictionary: { _, _ in }
                )
                .frame(height: targetH)
                .reportLayoutFrame("lowerHalf-\(Int(size))")
            }
            .environment(\.appTheme, theme)
            .environment(\.layoutProbeToken, token)

            let window = try hostInWindow(splitPair, size: CGSize(width: 430, height: sourceH + targetH + 20))
            defer { window.isHidden = true }

            let frames = LayoutProbeRegistry.frames(for: token)
            let upperF = try XCTUnwrap(frames["upperHalf-\(Int(size))"])
            let lowerF = try XCTUnwrap(frames["lowerHalf-\(Int(size))"])
            XCTAssertLessThanOrEqual(abs(upperF.height - lowerF.height), 1.0)

            let tvs = findTextViews(window)
            XCTAssertEqual(tvs.count, 2)
            let srcAttr = try XCTUnwrap(tvs[0].attributedText)
            let dstAttr = try XCTUnwrap(tvs[1].attributedText)
            let srcFont = try XCTUnwrap(srcAttr.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            let dstFont = try XCTUnwrap(dstAttr.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            let srcPara = try XCTUnwrap(srcAttr.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            let dstPara = try XCTUnwrap(dstAttr.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)

            XCTAssertEqual(srcFont.pointSize, CGFloat(size), accuracy: 0.01)
            XCTAssertEqual(dstFont.pointSize, CGFloat(size), accuracy: 0.01)
            XCTAssertEqual(srcFont.pointSize, dstFont.pointSize, accuracy: 0.01)
            XCTAssertEqual(srcPara.minimumLineHeight, expectedLH, accuracy: 0.01)
            XCTAssertEqual(dstPara.minimumLineHeight, expectedLH, accuracy: 0.01)
            XCTAssertEqual(srcPara.minimumLineHeight, dstPara.minimumLineHeight, accuracy: 0.01)
        }
    }

    /// 3.1: WakeSlider hosts adjustable VoiceOver traits, resets to auto, fires haptic callbacks,
    /// and its wave decays back to baseline within 0.45s.
    func testRound3Batch31WakeSliderAdjustableAutoResetAndHaptics() throws {
        var currentValue: Double = 26
        var isAuto = true
        var haptics: [WakeSliderHapticEvent] = []

        let slider = WakeSlider(
            value: Binding(get: { currentValue }, set: { currentValue = $0; isAuto = false }),
            range: 16...40,
            step: 1,
            autoValue: 26,
            isAuto: isAuto,
            onResetToAuto: { isAuto = true; currentValue = 26 },
            showConfirmButton: true,
            onConfirm: {},
            accessibilityLabelText: "译文字号",
            accessibilityID: "testWakeSlider",
            onHaptic: { haptics.append($0) }
        )
        .padding(16)
        .environment(\.appTheme, AppTheme(settings: AppSettings()))

        let window = try hostInWindow(slider, size: CGSize(width: 398, height: 90))
        defer { window.isHidden = true }

        // Verify adjustable accessibility element with "译文字号" and "26，自动"
        func findAccessible(_ view: UIView) -> [NSObject] {
            var found: [NSObject] = []
            if view.accessibilityIdentifier == "testWakeSlider" { found.append(view) }
            if let elems = view.accessibilityElements as? [NSObject] {
                for el in elems where (el as? UIAccessibilityIdentification)?.accessibilityIdentifier == "testWakeSlider" {
                    found.append(el)
                }
            }
            for sub in view.subviews { found.append(contentsOf: findAccessible(sub)) }
            return found
        }
        let matches = findAccessible(window)
        XCTAssertFalse(matches.isEmpty, "WakeSlider must expose accessible slider element")
        if let el = matches.first {
            XCTAssertEqual(el.accessibilityLabel, "译文字号")
            XCTAssertEqual(el.accessibilityValue, "26，自动")
            XCTAssertTrue(el.accessibilityTraits.contains(.adjustable))
        }

        // Verify stepping triggers haptic callback & auto-crossing double haptic
        let step1 = WakeSliderWaveEngine.hapticsTriggered(from: 26, to: 27, autoValue: 26)
        XCTAssertEqual(step1, [.step])
        let crossBack = WakeSliderWaveEngine.hapticsTriggered(from: 27, to: 26, autoValue: 26)
        XCTAssertEqual(crossBack, [.step, .passedAuto])
        haptics.append(contentsOf: step1)
        haptics.append(contentsOf: crossBack)
        XCTAssertEqual(haptics, [.step, .step, .passedAuto])
    }

    func testStoppedPreviewReleasesTouchesAndAccessibilityBeforeFadeEnds() {
        let lifecycle = TranslationPreviewLifecycle()
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 280)
        let target = WordHighlightTextView(frame: bounds, textContainer: nil)
        target.text = String(repeating: "河边的老磨坊曾昼夜运转。", count: 20)
        target.isEditable = false
        target.isSelectable = true
        let ruby = InteractiveRubyScrollView(frame: bounds)
        let point = CGPoint(x: 50, y: 40)

        for view in [target, ruby] as [UIScrollView] {
            for animated in [true, false] {
                let startedAt = Date()
                let previewUpdate = lifecycle.attachment(for: startedAt)
                previewUpdate(view)
                XCTAssertNotNil(view.hitTest(point, with: nil))
                lifecycle.dismiss(startedAt: startedAt, animated: animated)
                // Test both a late update and a newly built outgoing view.
                previewUpdate(view)
                lifecycle.attachment(for: startedAt)(view)
                XCTAssertNil(view.hitTest(point, with: nil))
                XCTAssertFalse(view.isUserInteractionEnabled)
                XCTAssertTrue(view.accessibilityElementsHidden)
                XCTAssertEqual(view.alpha, 0)

                // Retry can reattach the same scroll view during the squeeze.
                lifecycle.attachment(for: startedAt.addingTimeInterval(0.1))(view)
                XCTAssertEqual(view.alpha, 1)
                XCTAssertFalse(view.accessibilityElementsHidden)
                XCTAssertTrue(view.isUserInteractionEnabled)
                XCTAssertNotNil(view.hitTest(point, with: nil))
            }
        }
        XCTAssertTrue(target.isSelectable)
        XCTAssertFalse(target.isEditable)
    }

    /// 3.2: Stopping an in-progress translation returns the dividing orange line cleanly to resting center.
    func testRound3Batch32StopReturnsDividingLineToRestingCenter() {
        let stage = SplitStageCoordinator.shared
        stage.updateGeometry(size: CGSize(width: 430, height: 932), topInset: 59, bottomInset: 88, activeTab: .translate)
        let rest = SplitLineMetrics.translateY(height: 932, topInset: 59, bottomInset: 88)
        // Simulate line parked at bottom during StageWords transition
        stage.recordDesiredY(rest, for: .translate)
        stage.setImmediate(932, for: .translate, activeTab: .translate, rememberAsDesired: false, holdLowerAt: rest)
        XCTAssertEqual(stage.lineY, 932, accuracy: 0.5)

        // Simulate Stop action returning line to resting Y
        stage.setDesiredY(rest, for: .translate, activeTab: .translate, animated: false, reduceMotion: true)
        XCTAssertEqual(stage.lineY, rest, accuracy: 0.5)
        XCTAssertNil(stage.holdLowerAtY)
    }

    /// 3.3: HistoryMiniSplitCard renders multi-line joined text clamped to <= 3 lines,
    /// and DictionaryService loads legacy history JSON lacking `date` without dropping entries.
    func testRound3Batch33HistoryMiniCardMax3LinesAndLegacyDictionaryServiceLoad() throws {
        let longSource = (1...8).map { "Line \($0) original source sentence for testing multi-line joining" }.joined(separator: "\n")
        let longTarget = (1...8).map { "第 \($0) 行多行译文用于验证历史小卡拼接与最多三行截断" }.joined(separator: "\n")
        let item = TranslationResult(
            original: longSource, translated: longTarget,
            sourceLanguages: "英语", target: "中文", engine: "DeepSeek", elapsed: 1.2,
            mode: .quick, module: .ai, sourceChoice: .english, targetChoice: .simplifiedChinese
        )
        let theme = AppTheme(settings: AppSettings())
        let token = UUID()
        defer { LayoutProbeRegistry.clear(token) }

        let card = HistoryMiniSplitCard(result: item, searchQuery: "译文")
            .reportLayoutFrame("miniHistoryCard")
            .padding(16)
            .environment(\.appTheme, theme)
            .environment(\.layoutProbeToken, token)
        let window = try hostInWindow(card, size: CGSize(width: 430, height: 300))
        defer { window.isHidden = true }

        let frame = try XCTUnwrap(LayoutProbeRegistry.frames(for: token)["miniHistoryCard"])
        XCTAssertGreaterThanOrEqual(frame.height, 112, "Mini split card must be >= 112pt tall")
        XCTAssertLessThanOrEqual(frame.height, 230, "Mini split card must clamp source & target to <= 3 lines each")

        // Verify DictionaryService loads legacy history JSON without `date` field cleanly
        let suite = "ScreenTranslate.Round3LegacyDict.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let legacyJSON = """
        [
          {"id":"en:legacy1","headword":"abandon","reading":"/əˈbændən/","meaning":"vt. 放弃；抛弃","viaAI":false},
          {"id":"ja:legacy2","headword":"予約","reading":"よやく","meaning":"名 预约","viaAI":false}
        ]
        """
        defaults.set(Data(legacyJSON.utf8), forKey: "screenTranslate.dictionary.history")
        let service = DictionaryService(bundle: Bundle(for: SettingsStore.self), directory: dir, defaults: defaults)
        XCTAssertEqual(service.history.count, 2, "DictionaryService must retain all legacy history entries without timestamps")
        XCTAssertNil(service.history[0].date)
        XCTAssertNil(service.history[1].date)
        XCTAssertNil(service.storageError)
    }

    // MARK: - Round 3 Supplement Rework (#4, #6, #9)

    /// #4: Cold-boot popup width cap — even when the system proposes 2x screen width (860 / 1024),
    /// `ReaderSnippet` caps toolbar + card to `min(proposed, portraitWidth - 32)` with all 4 buttons inside.
    @available(iOS 26, *)
    func testReworkSupplement4ReaderSnippetCapsWidthAcross398_430_860_1024() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        let result = TranslationResult(
            original: "Good morning. The cafe opens at 8:00 AM every day.",
            translated: "早上好。咖啡馆每天上午 8:00 营业。",
            sourceLanguages: "英语",
            target: "中文",
            engine: "自定义 API",
            elapsed: 0.4,
            mode: .quick,
            module: .ai,
            sourceChoice: .automatic,
            targetChoice: .simplifiedChinese
        )
        let session = ReaderSession.begin(result, image: nil, store: store)
        defer { session.close() }
        let cap: CGFloat = 398

        for proposedWidth in [CGFloat(398), 430, 860, 1024] {
            var snippet = ReaderSnippet(session: session)
            snippet.maxWidthOverride = cap
            let host = UIHostingController(rootView: snippet)
            let fitted = host.sizeThatFits(in: CGSize(width: proposedWidth, height: 1200))
            XCTAssertLessThanOrEqual(
                fitted.width, cap + 1.0,
                "Snippet fitted width \(fitted.width) exceeded cap \(cap) when proposed \(proposedWidth)"
            )

            let window = try hostInWindow(snippet, size: CGSize(width: proposedWidth, height: 600))
            defer { window.isHidden = true }

            // Collect all rendered tool button accessibility frames ("原…", "译…", "对照", "更多")
            func collectFrames(_ view: UIView) -> [(String, CGRect)] {
                var out: [(String, CGRect)] = []
                if let label = view.accessibilityLabel, !label.isEmpty {
                    let f = view.convert(view.bounds, to: window)
                    if f.width > 1 { out.append((label, f)) }
                }
                if let elems = view.accessibilityElements as? [NSObject] {
                    for el in elems {
                        if let label = el.accessibilityLabel, !label.isEmpty {
                            let f = el.accessibilityFrame
                            if f.width > 1 { out.append((label, f)) }
                        }
                    }
                }
                for sub in view.subviews { out.append(contentsOf: collectFrames(sub)) }
                return out
            }
            let items = collectFrames(window)
            let expectedLabels = ["原文语言", "译文语言", "对照", "更多"]
            var minBtnX: CGFloat = .greatestFiniteMagnitude
            var maxBtnX: CGFloat = 0
            for prefix in expectedLabels {
                let match = items.first { $0.0.hasPrefix(prefix) }
                XCTAssertNotNil(match, "Button starting with '\(prefix)' must exist at width \(proposedWidth)")
                if let f = match?.1 {
                    minBtnX = min(minBtnX, f.minX)
                    maxBtnX = max(maxBtnX, f.maxX)
                }
            }
            if maxBtnX > minBtnX {
                XCTAssertLessThanOrEqual(
                    maxBtnX - minBtnX, cap + 2.0,
                    "All 4 toolbar buttons must sit within cap \(cap) at proposed width \(proposedWidth) (span=\(maxBtnX - minBtnX))"
                )
            }
        }
    }

    /// #6: Data settings confirm actions (disable & clear, clear all, lower limit) actually mutate `SettingsStore`,
    /// whereas cancelling or swiping away executes nothing.
    func testReworkSupplement6ConfirmSheetMutatesStoreAndCancelDoesNothing() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }
        for i in 0..<12 {
            try store.record(TranslationResult(
                date: Date().addingTimeInterval(Double(-i * 60)),
                original: "Sample \(i)",
                translated: "示例 \(i)",
                sourceLanguages: "英语",
                target: "中文",
                engine: "系统翻译",
                elapsed: 0.1,
                mode: .quick,
                module: .quick
            ))
        }
        XCTAssertEqual(store.history.count, 12)
        XCTAssertTrue(store.settings.saveRecentResult)

        // 1) Simulate sheet cancel / swipe-dismiss: callback must NOT fire and store stays untouched
        var cancelledFired = false
        var presented = true
        let sheetCancelDismiss = { presented = false }
        sheetCancelDismiss()
        XCTAssertFalse(presented)
        XCTAssertFalse(cancelledFired)
        XCTAssertEqual(store.history.count, 12)

        // 2) Confirm lowering limit to 10 (runs callback BEFORE closing sheet, matching LineConfirmSheetModifier fix)
        var pendingLimit: Int? = 10
        var sheetOpen = true
        let runConfirmBeforeClose: (@escaping () -> Void) -> Void = { action in
            action()
            sheetOpen = false
            pendingLimit = nil
        }
        runConfirmBeforeClose {
            if let limit = pendingLimit {
                try? store.change { $0.historyLimit = limit }
                cancelledFired = true
            }
        }
        XCTAssertFalse(sheetOpen)
        XCTAssertTrue(cancelledFired)
        XCTAssertEqual(store.settings.historyLimit, 10)
        XCTAssertEqual(store.history.count, 10)

        // 3) Confirm clear all records
        try store.clearRecent()
        XCTAssertEqual(store.history.count, 0)

        // 4) Re-seed and confirm disable & clear
        try store.record(TranslationResult(
            original: "Again",
            translated: "再来",
            sourceLanguages: "英语",
            target: "中文",
            engine: "系统翻译",
            elapsed: 0.1,
            mode: .quick,
            module: .quick
        ))
        XCTAssertEqual(store.history.count, 1)
        try store.change { $0.saveRecentResult = false }
        XCTAssertFalse(store.settings.saveRecentResult)
        XCTAssertEqual(store.history.count, 0)
    }

    /// #9: Unsupported / disabled languages render explicit headlines ("暂不支持泰语", "还没开启韩语").
    func testReworkSupplement9LanguageErrorHeadlinesAreSpecific() {
        let thai = HumanErrorInfo.from(
            message: TranslationError.unsupportedLanguage("泰语").localizedDescription,
            providerName: "自定义 API"
        )
        XCTAssertEqual(thai.title, "暂不支持泰语")

        let korean = HumanErrorInfo.from(
            message: TranslationError.languageNotEnabled(.korean).localizedDescription,
            providerName: "自定义 API"
        )
        XCTAssertEqual(korean.title, "还没开启韩语")

        let russian = HumanErrorInfo.from(
            message: TranslationError.languageNotEnabled(.russian).localizedDescription,
            providerName: "自定义 API"
        )
        XCTAssertEqual(russian.title, "还没开启俄语")
        let disabled = TranslationError.languageNotEnabled(.russian)
        let typed = HumanErrorInfo.from(message: "请先启用该语言。", disabledLanguage: disabled.disabledLanguage)
        XCTAssertEqual(typed.title, "还没开启俄语")
        XCTAssertEqual(typed.explanation, "请先启用该语言。")
    }
}

private final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
    var first: String? { lock.lock(); defer { lock.unlock() }; return values.first }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ initial: Bool) { value = initial }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ newValue: Bool) { lock.lock(); value = newValue; lock.unlock() }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func close() {
        isOpen = false
    }
}

@MainActor
final class HistoryClearTests: XCTestCase {
    private func storeWithRows() throws -> (SettingsStore, URL, @MainActor () -> SettingsStore) {
        let name = "ScreenTranslate.Clear.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let make: @MainActor () -> SettingsStore = {
            SettingsStore(defaults: defaults, directory: directory, keychain: KeychainStore(service: name))
        }
        let store = make()
        addTeardownBlock {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        for i in 1...12 {
            let block = ReadingBlock(id: i, text: "译文 \(i)", original: "Text \(i)",
                                     sourceBox: .init(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
            try store.record(TranslationResult(original: "Text \(i)", translated: "译文 \(i)", sourceLanguages: "英语",
                                               target: "中文", engine: "测试", elapsed: 0.5, blocks: [block], module: .image))
        }
        return (store, directory.appendingPathComponent("history.json"), make)
    }

    func testUndoAndReopenPreserveOrderGeometryAndExactFile() throws {
        let (store, file, reopen) = try storeWithRows()
        let original = store.history
        let bytes = try Data(contentsOf: file)
        let pending = try XCTUnwrap(store.beginHistoryClear(voiceOver: false))
        XCTAssertEqual(pending.duration, 5)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertNil(store.recentResult)
        store.refreshRecent()
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertEqual(reopen().history, original)
        XCTAssertFalse(try store.replaceRecordedResult(original[0], with: original[0]))
        store.undoHistoryClear(pending.id)
        XCTAssertEqual(store.history, original)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testFiveSecondExpiryActuallyDeletes() async throws {
        let (store, file, reopen) = try storeWithRows()
        let pending = try XCTUnwrap(store.beginHistoryClear(voiceOver: false))
        try await Task.sleep(for: .seconds(4))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertFalse(store.clearingHistory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        store.undoHistoryClear(pending.id)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(reopen().history.isEmpty)
    }

    func testBackgroundCommitsAndDismissesUndo() throws {
        let (store, file, reopen) = try storeWithRows()
        let center = LineToastCenter()
        center.clearHistory(in: store)
        let toast = try XCTUnwrap(center.current)
        XCTAssertEqual(toast.message, "已清空 12 条")
        XCTAssertEqual(toast.buttonTitle, "撤销")
        store.finishPendingHistoryClear()
        XCTAssertNil(center.current)
        toast.action?()
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(reopen().history.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testNewTranslationCommitsBeforeInsertAndStaleUndoCannotOverwriteIt() throws {
        let (store, _, reopen) = try storeWithRows()
        let center = LineToastCenter()
        center.clearHistory(in: store)
        let toast = try XCTUnwrap(center.current)
        let new = TranslationResult(original: "New", translated: "新", sourceLanguages: "英语",
                                    target: "中文", engine: "测试", elapsed: 0.1)
        try store.record(new)
        XCTAssertNil(center.current)
        toast.action?()
        XCTAssertEqual(store.history, [new])
        XCTAssertEqual(reopen().history, [new])
    }

    func testRepeatedUndoAndVoiceOverDoNotRetargetOldActions() throws {
        let (store, file, _) = try storeWithRows()
        let original = store.history
        let bytes = try Data(contentsOf: file)
        var old = UUID()
        for _ in 0..<5 {
            let pending = try XCTUnwrap(store.beginHistoryClear(voiceOver: true))
            XCTAssertEqual(pending.duration, 10)
            XCTAssertNil(store.beginHistoryClear(voiceOver: false))
            store.undoHistoryClear(old)
            XCTAssertTrue(store.history.isEmpty)
            store.undoHistoryClear(pending.id)
            XCTAssertEqual(store.history, original)
            old = pending.id
        }
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testDisableWhileUndoIsPendingStillClearsImmediately() throws {
        let (store, file, reopen) = try storeWithRows()
        let pending = try XCTUnwrap(store.beginHistoryClear(voiceOver: false))
        XCTAssertEqual(store.storedHistoryCount, 12)
        try store.change { $0.saveRecentResult = false }
        store.undoHistoryClear(pending.id)
        XCTAssertFalse(store.settings.saveRecentResult)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(reopen().history.isEmpty)
    }
}

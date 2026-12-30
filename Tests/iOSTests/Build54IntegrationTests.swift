import XCTest
import SwiftUI
import WebKit
@testable import ScreenTranslate

/// 3.0.0 (54): the popup, the full page and the app's reader set a screen's
/// texts where the screen has them. The pages are stored as Vision read them
/// (Tests/Fixtures/screens-v1); every one is drawn on all three.
@MainActor
final class Build54IntegrationTests: XCTestCase {
    private struct Line: Codable { var text: String; var x, y, width, height: Double; var confidence: Float; var slope: Double; var box: [Double]? }
    private struct Page: Codable { var image: String?; var width, height: Int; var lines: [Line] }

    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// The stored pages, and on the development Mac those that stay out of the repository.
    private func results() throws -> [(name: String, result: TranslationResult)] {
        var found: [(String, TranslationResult)] = []
        let own = Self.fixtures.appendingPathComponent("screens-v1")
        let kept = ScreenTestAssets.privatePages
        for (folder, images) in [(own, Self.fixtures), (kept, kept)] {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("pages.json")) else { continue }
            let pages = try JSONDecoder().decode([String: Page].self, from: data)
            let chinese = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: folder.appendingPathComponent("zh.json")))
            for (name, page) in pages {
                let lines = page.lines.map { line -> RecognizedLine in
                    var value = RecognizedLine(text: line.text, x: line.x, y: line.y, width: line.width, height: line.height, confidence: line.confidence)
                    value.slope = line.slope
                    value.textBox = line.box.map { OCRTextBox(x: $0[0], y: line.y, width: $0[1], height: line.height) }
                    return value
                }
                let picture = UIImage(contentsOfFile: images.appendingPathComponent(page.image ?? name).path)?.cgImage
                let blocks = ScreenArrangement.blocks(lines, aspect: Double(page.height) / Double(page.width),
                                                      pixels: picture.flatMap { ScreenPixels($0) }, clean: true).blocks.map { block -> ReadingBlock in
                    var value = block
                    value.original = block.text; value.text = chinese[block.text] ?? block.text
                    return value
                }
                var result = TranslationResult(original: ScreenArrangement.plainText(blocks), translated: blocks.map(\.text).joined(separator: "\n"),
                    sourceLanguages: "日语", target: "中文", engine: "DeepSeek · deepseek-chat", elapsed: 2.1, blocks: blocks)
                if let amount = result.blocks?.lastIndex(where: { ScreenArrangement.hasPrice($0.text) }), name == "小票" { result.blocks?[amount].checkAmount = true }
                found.append((name, result))
            }
        }
        return found.sorted { $0.0 < $1.0 }
    }

    private func store() -> SettingsStore {
        let name = "ScreenTranslate.Build54.\(UUID())", defaults = UserDefaults(suiteName: name)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: folder) }
        return SettingsStore(defaults: defaults, directory: folder, keychain: KeychainStore(service: name))
    }

    /// Drawn in a window of the app, as on the phone.
    private func picture<V: View>(_ view: V, width: CGFloat, dark: Bool = false) throws -> UIImage {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = UIHostingController(rootView: view.dynamicTypeSize(.large))
        controller.safeAreaRegions = []
        let size = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.frame = CGRect(x: 0, y: 0, width: width, height: min(size.height, 2600)); window.rootViewController = controller
        window.isHidden = false; window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        defer { window.isHidden = true; window.rootViewController = nil }
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
    }

    private func attach(_ image: UIImage, _ name: String) {
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testEveryPageInThePopup() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive cards require iOS 26") }
        let store = store(), pages = try results()
        XCTAssertGreaterThan(pages.count, 20)
        for (name, result) in pages {
            let session = ReaderSession.begin(result, image: nil, store: store, resultCard: true)
            defer { session.close() }
            for (paired, dark) in [(false, false), (true, true)] {
                if paired { await session.select("flip") }
                let card = ReaderSnippet(session: session).padding(4).background(Color(white: dark ? 0.25 : 0.82))
                let image = try picture(card, width: 380, dark: dark)
                XCTAssertGreaterThan(image.size.height, 80, name)
                XCTAssertLessThan(image.size.height * 3, 8192, name)
                attach(image, "弹窗-\(name)\(paired ? "-对照" : "")")
            }
        }
    }

    func testEveryPageInTheReader() throws {
        for (name, result) in try results() {
            let layout = try XCTUnwrap(ScreenLayout.make(try XCTUnwrap(result.blocks)), name)
            for pairs in [false, true] {
                let page = ScreenLayoutReading(layout: layout, result: result, reader: .init(), textScale: 1, pairs: pairs)
                    .padding(16).background(Color(.systemBackground))
                attach(try picture(page, width: 402, dark: pairs), "阅读页-\(name)\(pairs ? "-对照" : "")")
            }
        }
    }

    func testEveryPageInTheFullPage() async throws {
        var settings = AppSettings(); settings.reader.showOriginal = false
        // One web view on the screen for all: off the screen it draws nothing.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), web = WKWebView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let observer = Build54PageObserver()
        web.navigationDelegate = observer
        window.frame = web.frame; window.rootViewController = UIViewController(); window.rootViewController?.view.addSubview(web); window.isHidden = false
        defer { web.navigationDelegate = nil; web.removeFromSuperview(); window.isHidden = true; window.rootViewController = nil }
        for (name, result) in try results() {
            let html = String(decoding: TranslationDocument.html(result, settings: settings, readerID: UUID(), inPlace: true), as: UTF8.self)
            let loaded = expectation(description: name)
            observer.finished = { loaded.fulfill() }
            web.frame.size.height = 874; web.loadHTMLString(html, baseURL: nil)
            await fulfillment(of: [loaded], timeout: 15)
            for paired in [false, true] {
                if paired {
                    guard try await web.evaluateJavaScript("document.querySelector('label[for=show-original]') !== null") as! Bool else { continue }
                    _ = try await web.evaluateJavaScript("document.querySelector('label[for=show-original]').click(); true")
                }
                let facts = try await web.evaluateJavaScript("""
                (() => { const all = s => Array.from(document.querySelectorAll(s)), box = e => e.getBoundingClientRect(), main = box(document.querySelector('main'));
                  const cells = all('main .cell').map(e => ({box: box(e), text: e.innerText}));
                  const clash = []; cells.forEach((a, i) => cells.slice(i + 1).forEach(b => {
                    if (Math.min(a.box.right, b.box.right) - Math.max(a.box.left, b.box.left) > 1 && Math.min(a.box.bottom, b.box.bottom) - Math.max(a.box.top, b.box.top) > 1)
                      clash.push(a.text + ' / ' + b.text); }));
                  return {clash, outside: cells.filter(c => c.box.left < main.left - 1 || c.box.right > main.right + 1).map(c => c.text),
                    sizes: new Set(all('main .cell').map(e => getComputedStyle(e).fontSize)).size, width: document.documentElement.scrollWidth, cells: cells.length,
                    signs: all('main [aria-label="请核对本行金额"]').length, height: document.querySelector('main').getBoundingClientRect().bottom + scrollY}; })()
                """) as! [String: Any]
                XCTAssertEqual(facts["clash"] as? [String], [], name); XCTAssertEqual(facts["outside"] as? [String], [], name)
                XCTAssertEqual(facts["sizes"] as? Int, 1, name); XCTAssertLessThanOrEqual(facts["width"] as! Double, 402, name)
                XCTAssertEqual(facts["cells"] as? Int, ScreenLayout.make(try XCTUnwrap(result.blocks))?.pieces.count, name)
                XCTAssertEqual(facts["signs"] as? Int, name == "小票" ? 1 : 0, name)
                web.frame.size.height = min(2400, facts["height"] as! Double + 90)
                try await Task.sleep(nanoseconds: 250_000_000)
                attach(try await web.takeSnapshot(configuration: nil), "全文页-\(name)\(paired ? "-对照" : "")")
                if name == "drawn-menu-ja", !paired {
                    // Keep the early snapshot above. The last rows fade in after the first ones.
                    let visible = try await web.callAsyncJavaScript("""
                    const main = document.querySelector('main');
                    await Promise.all(main.getAnimations({subtree: true}).map(a => a.finished));
                    return Array.from(main.children).every(e => getComputedStyle(e).opacity === '1')
                        ? main.innerText : '';
                    """, contentWorld: .defaultClient)
                    let text = try XCTUnwrap(visible as? String)
                    for token in ["1,350", "1,580", "1,860", "Lemon Tea", "Apple Soda", "Iced Tea", "Peach Juice", "确认订单内容"] {
                        XCTAssertTrue(text.contains(token), token)
                    }
                }
                // Retain the early frame and also capture every page after
                // its last row has finished fading in, including paired text.
                attach(try await web.readerSnapshotAfterFade(), "全文页-\(name)\(paired ? "-对照" : "")-淡入完成")
            }
        }
    }

    func testStackedAndSingleLineTrackingDatesInTheFullPage() async throws {
        var blocks: [ReadingBlock] = []
        for event in 0..<3 {
            let row = 2 * event, date = blocks.count
            let label = event == 2 ? "12/24 09:15" : "12/\(26 - event)"
            blocks.append(ReadingBlock(id: date + 1, text: label, place: .init(
                row: row, edge: .left, line: 0, far: event > 0, boxed: false, order: date,
                quiet: true, page: .tracking, monospaced: true)))
            let status = event == 0 ? "Out for delivery with your courier. Please keep your phone nearby until the parcel arrives today." : "Sent"
            blocks.append(ReadingBlock(id: date + 2, text: status, original: event == 0 ? "派件中，请保持电话畅通" : nil,
                place: .init(row: row, edge: .left, line: 0.3, far: event > 0, boxed: false, order: date + 1,
                             page: .tracking, timeline: ["current", "past", "last"][event])))
            if event < 2 {
                blocks.append(ReadingBlock(id: date + 3, text: "09:15", place: .init(
                    row: row + 1, edge: .left, line: 0, far: false, boxed: false, order: date + 2, above: date,
                    quiet: true, page: .tracking, monospaced: true)))
            }
        }
        let result = TranslationResult(original: "物流", translated: "Tracking", sourceLanguages: "中文",
                                       target: "英语", engine: nil, elapsed: 0, blocks: blocks)
        let html = String(decoding: TranslationDocument.html(result), as: UTF8.self)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), observer = Build54PageObserver()
        window.rootViewController = UIViewController()
        let web = WKWebView(frame: window.bounds)
        web.navigationDelegate = observer
        window.rootViewController?.view.addSubview(web)
        window.isHidden = false
        defer { web.navigationDelegate = nil; web.removeFromSuperview(); window.isHidden = true }
        for width in [320, 402, 430] {
            web.frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: 800)
            let loaded = expectation(description: "tracking \(width)")
            observer.finished = { loaded.fulfill() }
            web.loadHTMLString(html, baseURL: nil)
            await fulfillment(of: [loaded], timeout: 15)
            for paired in [false, true] {
                if paired { _ = try await web.evaluateJavaScript("document.querySelector('label[for=show-original]').click(); true") }
                let values = try await web.evaluateJavaScript("""
                (() => {
                    const box = e => e.getBoundingClientRect();
                    const rows = [...document.querySelectorAll('main .row')];
                    const dates = rows.map(r => [...r.querySelectorAll('.mono .tr')]);
                    const status = rows.map(r => box(r.querySelector('.tl')));
                    const height = e => parseFloat(getComputedStyle(e).lineHeight);
                    const t = dates[2][0];
                    return [rows.length, box(t).height / height(t), status[2].left - box(t).right,
                            box(document.querySelector('main')).right - status[2].right,
                            ...[0, 1].flatMap(i => {
                        const [day, clock] = dates[i].map(box);
                        return [clock.left - day.left, clock.top - day.bottom, day.top - status[i].top,
                                box(rows[i+1]).top - Math.max(status[i].bottom, clock.bottom),
                                status[i].left - clock.right, status[i].height - (clock.bottom - day.top)];
                    })];
                })()
                """)
                let m = try XCTUnwrap(values as? [Double])
                print("TRACKING dates width=\(width) paired=\(paired) measurement=\(m)")
                XCTAssertEqual(m[0], 3)
                XCTAssertEqual(m[1], 1, accuracy: 0.05)
                XCTAssertGreaterThan(m[2], 0)
                XCTAssertEqual(m[3], 0, accuracy: 0.5)
                for i in [4, 10] {
                    XCTAssertEqual(m[i], 0, accuracy: 0.5)
                    XCTAssertEqual(m[i + 1], 0, accuracy: 0.5)
                    XCTAssertEqual(m[i + 2], 0, accuracy: 0.5)
                    XCTAssertGreaterThan(m[i + 3], 0)
                    XCTAssertGreaterThan(m[i + 4], 0)
                }
                XCTAssertGreaterThan(m[9], 0)
                XCTAssertLessThan(m[15], 0)
            }
        }
    }

    func testStackedTimelineDotsRailsAndStatusTextInTheFullPage() async throws {
        let blocks = ScreenPagesV2Tests.stackedTrackingBlocks()
        let result = TranslationResult(original: "配送状況", translated: "物流", sourceLanguages: "日语",
                                       target: "中文", engine: nil, elapsed: 0, blocks: blocks)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), observer = Build54PageObserver()
        window.rootViewController = UIViewController()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 402, height: 800))
        web.navigationDelegate = observer
        window.rootViewController?.view.addSubview(web)
        window.isHidden = false
        defer { web.navigationDelegate = nil; web.removeFromSuperview(); window.isHidden = true }
        let loaded = expectation(description: "stacked timeline")
        observer.finished = { loaded.fulfill() }
        web.loadHTMLString(String(decoding: TranslationDocument.html(result), as: UTF8.self), baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        for paired in [false, true] {
            if paired { _ = try await web.evaluateJavaScript("document.querySelector('label[for=show-original]').click(); true") }
            let values = try await web.evaluateJavaScript("""
            (() => {
                const dots = [], rails = [], text = [], sources = [], weights = [];
                const start = e => {
                    const style = getComputedStyle(e);
                    return e.getBoundingClientRect().left + parseFloat(style.borderLeftWidth) + parseFloat(style.paddingLeft);
                };
                for (const cell of document.querySelectorAll('main .tl')) {
                    const center = style => cell.getBoundingClientRect().left + parseFloat(style.left) + parseFloat(style.width) / 2;
                    const dot = getComputedStyle(cell, '::before'), rail = getComputedStyle(cell, '::after');
                    if (dot.display !== 'none') dots.push(center(dot));
                    if (rail.display !== 'none') rails.push(center(rail));
                    const tr = cell.querySelector('.tr'), src = cell.querySelector('.src');
                    text.push(start(tr));
                    if (src && src.getClientRects().length) sources.push(start(src));
                    weights.push(Number(getComputedStyle(tr).fontWeight));
                }
                return [dots, rails, text, sources, weights];
            })()
            """)
            let m = try XCTUnwrap(values as? [[Double]])
            print("TRACKING paired=\(paired) [dots, rails, text, sources, weights]=\(m)")
            guard m.map(\.count) == [4, 3, 4, paired ? 4 : 0, 4] else { return XCTFail("Missing timeline elements: \(m)") }
            XCTAssertEqual(m[4], [600, 400, 400, 400])
            for starts in [m[0] + m[1], m[2], m[3]] where !starts.isEmpty {
                let span = try XCTUnwrap(starts.max()) - XCTUnwrap(starts.min())
                XCTAssertLessThanOrEqual(span, 0.5, "paired=\(paired) starts=\(starts)")
            }
        }
    }

    func testLocalizedTrackingDateUsesOneLineInTheFullPage() async throws {
        // u3: WebKit on the iOS 26 simulator can display missing-glyph boxes
        // for 月 and 日 in a monospace cell, forcing the clock to the next line.
        let blocks = [
            ReadingBlock(id: 1, text: "12月26日 09:15", original: "Dec 26, 09:15", place: .init(
                row: 0, edge: .left, line: 0, far: false, boxed: false, order: 0,
                quiet: true, page: .tracking, monospaced: true)),
            ReadingBlock(id: 2, text: "货件已由快递员派送中", original: "Shipment is out with courier for delivery",
                place: .init(row: 0, edge: .left, line: 0.38, far: false, boxed: false, order: 1,
                             page: .tracking, timeline: "current-last"))
        ]
        let result = TranslationResult(original: "Shipment", translated: "货件", sourceLanguages: "英语",
                                       target: "中文", engine: nil, elapsed: 0, blocks: blocks)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), observer = Build54PageObserver()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        web.navigationDelegate = observer
        window.isHidden = false
        defer { web.navigationDelegate = nil; web.removeFromSuperview(); window.isHidden = true }
        let loaded = expectation(description: "localized tracking date")
        observer.finished = { loaded.fulfill() }
        web.loadHTMLString(String(decoding: TranslationDocument.html(result), as: UTF8.self), baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        for paired in [false, true] {
            if paired { _ = try await web.evaluateJavaScript("document.querySelector('label[for=show-original]').click(); true") }
            let values = try await web.evaluateJavaScript("""
            (() => {
                const label = document.querySelector('main .mono .tr'), style = getComputedStyle(label);
                const text = document.createRange();
                text.selectNodeContents(label);
                return [label.getBoundingClientRect().height / parseFloat(style.lineHeight),
                        document.querySelector('main .tl').getBoundingClientRect().left - text.getBoundingClientRect().right,
                        document.querySelector('main .mono .src').getBoundingClientRect().height];
            })()
            """)
            let m = try XCTUnwrap(values as? [Double])
            print("TRACKING localized paired=\(paired) measurement=\(m)")
            XCTAssertEqual(m[0], 1, accuracy: 0.05)
            XCTAssertGreaterThan(m[1], 0)
            XCTAssertEqual(m[2] > 0, paired)
        }
    }

    func testTrackingNoteKeepsTheSameDateAndStatusColumnsInTheFullPage() async throws {
        let blocks = [
            ReadingBlock(id: 1, text: "12/26 09:15", place: .init(row: 0, edge: .left, line: 0, far: false,
                boxed: false, order: 0, quiet: true, page: .tracking, monospaced: true)),
            ReadingBlock(id: 2, text: "The parcel has arrived at the Chaoyang branch and is awaiting delivery",
                original: "快件已到达朝阳望京营业部，等待派送", place: .init(row: 0, edge: .left, line: 0.34,
                    far: false, boxed: false, order: 1, page: .tracking, bold: true, timeline: "current")),
            ReadingBlock(id: 3, text: "Delivery point: the collection station at the east gate of the residential complex",
                original: "签收点：小区东门菜鸟驿站", place: .init(row: 1, edge: .left, line: 0.34,
                    far: false, boxed: false, order: 2, above: 1, quiet: true, page: .tracking))
        ]
        let annotated = try XCTUnwrap(ScreenLayout.make(blocks))
        let plain = annotated.prefix(2)
        let result = TranslationResult(original: "包裹物流进度", translated: "Tracking", sourceLanguages: "中文",
                                       target: "英语", engine: nil, elapsed: 0, blocks: blocks)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 430, height: 932)
        let web = WKWebView(frame: window.bounds), observer = Build54PageObserver()
        web.navigationDelegate = observer
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(web)
        window.isHidden = false
        defer { web.navigationDelegate = nil; web.removeFromSuperview(); window.isHidden = true }
        let loaded = expectation(description: "tracking page")
        observer.finished = { loaded.fulfill() }
        web.loadHTMLString(String(decoding: TranslationDocument.html(result), as: UTF8.self), baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        for paired in [false, true] {
            let before = TranslationDocument.pageRows(plain, reader: .init(), paired: paired)
            let after = TranslationDocument.pageRows(annotated, reader: .init(), paired: paired)
            XCTAssertEqual(after.first?.columns, before.first?.columns)
            if paired { _ = try await web.evaluateJavaScript("document.querySelector('label[for=show-original]').click(); true") }
            let values = try await web.evaluateJavaScript("""
            (() => {
                const cell = s => document.querySelector('main .cell.' + s);
                const date = cell('mono').querySelector('.tr'), status = cell('tl'), note = cell('tl-note');
                const rect = e => e.getBoundingClientRect(), line = e => parseFloat(getComputedStyle(e).lineHeight);
                const text = e => e.querySelector('.tr');
                return [rect(date).height / line(date), rect(text(status)).left, rect(text(note)).left,
                        rect(status).width, rect(note).width, rect(text(note)).height / line(text(note)),
                        rect(document.querySelector('main')).right - rect(note).right,
                        rect(status.querySelector('.src')).height];
            })()
            """)
            let measurements = try XCTUnwrap(values as? [Double])
            print("TRACKING html paired=\(paired) columns=\(after.map(\.columns)) measurement=\(measurements)")
            XCTAssertEqual(measurements[0], 1, accuracy: 0.05)
            XCTAssertEqual(measurements[1], measurements[2], accuracy: 0.5)
            XCTAssertEqual(measurements[3], measurements[4], accuracy: 0.5)
            XCTAssertGreaterThan(measurements[5], 1.5)
            XCTAssertEqual(measurements[6], 0, accuracy: 0.5)
            XCTAssertEqual(measurements[7] > 0, paired)
        }
    }

    /// What Vision on this system makes of the stored pictures, kept with the
    /// results: the rules are checked against it on the Mac.
    func testTheStoredPicturesAreReadHere() async throws {
        for (folder, images) in [(Self.fixtures.appendingPathComponent("screens-v1"), Self.fixtures),
                                 (ScreenTestAssets.privatePages, ScreenTestAssets.privatePages)] {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("pages.json")) else { continue }
            var pages = try JSONDecoder().decode([String: Page].self, from: data)
            for (name, page) in pages {
                let result = try await OCRService().recognize(Data(contentsOf: images.appendingPathComponent(page.image ?? name)), source: .automatic, mode: .quick)
                XCTAssertGreaterThan(result.blocks.count, 3, name)
                pages[name]?.lines = result.lines.map { line in
                    Line(text: line.text, x: line.x, y: line.y, width: line.width, height: line.height, confidence: line.confidence,
                         slope: line.slope, box: line.textBox.map { [$0.x, $0.width] })
                }
            }
            let attachment = XCTAttachment(data: try JSONEncoder().encode(pages), uniformTypeIdentifier: "public.json")
            attachment.name = "识字结果-\(folder.lastPathComponent)"; attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    /// Vision on the simulator, from the picture to the popup's blocks: the
    /// bar's first name is only read again in one colour channel.
    func testABarsMissingNameIsReadAgain() async throws {
        let url = ScreenTestAssets.privatePages.appendingPathComponent("星巴克.jpg")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("Only on the development Mac") }
        let result = try await OCRService().recognize(data, source: .automatic, mode: .quick)
        XCTAssertTrue(result.blocks.contains { $0.text == "Home" }, result.text)
        XCTAssertEqual(Set(result.blocks.filter { ["Home", "Stores"].contains($0.text) }.compactMap(\.place?.row)).count, 1, result.text)
    }

    /// Long results keep the reader's size and say where the rest is.
    func testALongResultShowsItsBeginning() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Interactive cards require iOS 26") }
        let blocks = (0..<160).map { index in
            ReadingBlock(id: index + 1, text: "第 \(index + 1) 段：这里是比较长的一段译文，用来看弹窗放不下时怎么收尾。", original: "段落 \(index + 1)",
                         sourceBox: .init(x: 0.05, y: 1 - Double(index + 1) * 0.006, width: 0.9, height: 0.003), sourceLineHeight: 0.003, sourceLineCount: 1)
        }
        let result = TranslationResult(original: "a", translated: blocks.map(\.text).joined(separator: "\n"), sourceLanguages: "日语", target: "中文",
                                       engine: "fixture", elapsed: 1, blocks: blocks)
        let session = ReaderSession.begin(result, image: nil, store: store(), resultCard: true)
        defer { session.close() }
        let start = Date()
        let image = try picture(ReaderSnippet(session: session).padding(4).background(Color(white: 0.82)), width: 380)
        print("BUILD54_LONG_CARD", Date().timeIntervalSince(start))
        attach(image, "弹窗-长内容")
        XCTAssertGreaterThan(image.size.height, 1700); XCTAssertLessThan(image.size.height * 3, 8192)
        // Plain text, many short lines.
        let plain = TranslationResult(original: "a", translated: String(repeating: "最后的内容。\n", count: 450), sourceLanguages: "日语", target: "中文",
                                      engine: "fixture", elapsed: 1)
        let second = ReaderSession.begin(plain, image: nil, store: store(), resultCard: true)
        defer { second.close() }
        let again = Date(), text = try picture(ReaderSnippet(session: second).padding(4), width: 380)
        print("BUILD54_LONG_TEXT", Date().timeIntervalSince(again))
        XCTAssertGreaterThan(text.size.height, 1700); XCTAssertLessThan(text.size.height * 3, 8192)
    }
}

private final class Build54PageObserver: NSObject, WKNavigationDelegate {
    var finished: () -> Void = {}
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished() }
}

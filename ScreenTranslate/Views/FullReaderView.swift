import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The same self-contained document used by 读屏全文. Keep the last successful
/// page on screen during a language change. Only the local page has session links.
struct FullReaderView: View {
    @ObservedObject var session: ReaderSession
    @ObservedObject var store: SettingsStore
    @State private var page: ReaderPage?
    @State private var adjusting = false
    @State private var working = false
    @State private var showSource = 0
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            if adjusting {
                HStack(alignment: .top) {
                    ReaderLanguageBar(result: session.result, store: store, image: session.image,
                        direction: .automatic, refresh: 0, session: session, selectionID: session.pending?.id,
                        working: $working, commit: session.commit) {
                            session.setReadingOptions(original: true, presentation: .reading)
                            adjusting = false
                            showSource += 1
                        }
                    if !working {
                        Button { adjusting = false } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                            .foregroundStyle(.secondary).accessibilityLabel("收起语言选择")
                    }
                }.padding(.horizontal, 18).padding(.vertical, 8)
                Divider()
            }
            if let page {
                ReaderDocumentView(page: page, session: session, working: working, showSource: showSource, loaded: $loaded)
                    .overlay { if !loaded { ReaderLoading(title: "正在排版…") } }
            } else {
                ReaderLoading(title: "正在排版…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: session.pending?.id, initial: true) { _, id in if id != nil { adjusting = true } }
        .onChange(of: session.result, initial: true) { _, result in adjusting = result.incomplete }
        .task(id: session.result) { await makePage() }
        .onChange(of: session.image == nil) { _, released in
            if released && page?.image != nil {
                page = nil
                Task { await makePage() }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    if let page {
                        ShareLink(item: page.forSharing(session), preview: SharePreview("读屏译文")) {
                            Label(page.image == nil ? "分享全文文稿（含原文）" : "分享全文文稿（含原图和原文）",
                                  systemImage: "doc.richtext")
                        }
                    }
                    if let original = session.result.readerCopy(original: true) {
                        Button { UIPasteboard.general.string = original } label: { Label("复制原文", systemImage: "doc.on.doc") }
                    }
                    ShareLink(item: session.result.readerCopy(original: false) ?? "") { Label("分享译文", systemImage: "square.and.arrow.up") }
                    Button {
                        UIPasteboard.general.string = session.result.readerCopy(original: false)
                    } label: { Label("复制译文", systemImage: "doc.on.doc") }
                } label: { Image(systemName: "square.and.arrow.up") }
                .accessibilityLabel("分享与复制").accessibilityIdentifier("readerShare")
                .disabled(working || page?.result != session.result)
            }
        }
    }

    private func makePage() async {
        guard page?.result != session.result else { return }
        let result = session.result, timing = session.timing, id = session.id
        var settings = store.settings
        settings.reader = session.reader
        settings.reader.showOriginal = session.originalVisible
        let reading = session.presentation == .reading
        let compare = session.presentation == .sourceImage
        let data = session.supportsImage ? session.image : nil
        let previous = page?.image
        let next = await Task.detached(priority: .userInitiated) {
            let image = data.flatMap { previous ?? SourceImagePresentation.prepare($0) }
            return ReaderPage(result: result, settings: settings, image: image, timing: timing, id: id,
                              readingFirst: reading, compareImage: compare)
        }.value
        guard !Task.isCancelled, !session.closed, session.result == result else { return }
        if next.image != nil && session.image == nil {
            await makePage()
            return
        }
        page = next
    }
}

struct ReaderPage: Transferable {
    let result: TranslationResult
    private var settings: AppSettings
    let image: SourceImagePresentation?
    let timing: String
    private var readingFirst: Bool
    private var compareImage: Bool
    let html: Data
    let revision = UUID()

    init(result: TranslationResult, settings: AppSettings, image: SourceImagePresentation?, timing: String,
         id: UUID, readingFirst: Bool, compareImage: Bool) {
        self.result = result
        self.settings = settings
        self.image = image
        self.timing = timing
        self.readingFirst = readingFirst
        self.compareImage = compareImage
        html = TranslationDocument.html(result, settings: settings, image: image, footer: timing, readerID: id,
            inPlace: true, readingFirst: readingFirst, compareImage: compareImage)
    }

    @MainActor func forSharing(_ session: ReaderSession) -> Self {
        var copy = self
        copy.settings.reader.showOriginal = session.originalVisible
        copy.settings.reader.showJapaneseFurigana = session.furiganaVisible
        copy.readingFirst = session.presentation == .reading
        copy.compareImage = session.presentation == .sourceImage
        return copy
    }

    func sharedHTML() -> Data {
        TranslationDocument.html(result, settings: settings, image: image, footer: timing,
            inPlace: true, readingFirst: readingFirst, compareImage: compareImage)
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .html) { page in page.sharedHTML() }
            .suggestedFileName("读屏译文.html")
    }
}

enum ReaderPosition {
    // Installed only in WKContentWorld.defaultClient, never embedded in the shared HTML.
    static let script = """
    (() => {
        history.scrollRestoration = 'manual'
        const nodes = Array.from(document.querySelectorAll('main [data-block-id]'))
        const send = value => window.webkit.messageHandlers.readingOptions.postMessage(value)
        function top(node) {
            const source = node.matches('tr') ? node.previousElementSibling : null
            return (source?.matches('tr.src') && source.getClientRects().length ? source : node)
                .getBoundingClientRect().top
        }
        let saved = null
        function current() {
            if (window.scrollY < 1) return null
            const node = nodes.find(item => {
                const box = item.getBoundingClientRect()
                return box.height > 0 && box.bottom > 0 && top(item) < innerHeight
            })
            return node ? {id:node.dataset.blockId, offset:top(node)} : null
        }
        function remember() {
            if (document.getElementById('presentation-image')?.checked) return
            saved = current()
            send({anchor:saved})
        }
        function restore(anchor) {
            if (!anchor) return
            const node = nodes.find(item => item.dataset.blockId === anchor.id)
            if (!node || !node.getClientRects().length) return
            const y = top(node)
            const offset = Math.max(anchor.offset, y - node.getBoundingClientRect().bottom + 1)
            window.scrollBy(0, y - offset)
            remember()
        }
        window.readerPosition = { current, restore }
        window.addEventListener('scroll', remember, {passive:true})
        document.addEventListener('click', event => {
            if (event.target.closest('label')) remember()
        }, true)
        document.addEventListener('change', event => {
            const input = event.target
            if (input.id === 'toggle-lang') return
            send({id: input.id, checked: input.checked})
            if (input.id === 'presentation-image' || input.id === 'image-original') return
            restore(saved)
        })
    })()
    """
}

/// No web content can execute scripts or navigate off the local document.
/// The isolated listener reads only the reader's checkboxes and radio buttons.
struct ReaderDocumentView: UIViewRepresentable {
    let page: ReaderPage
    let session: ReaderSession
    let working: Bool
    let showSource: Int
    @Binding var loaded: Bool

    func makeCoordinator() -> Coordinator { Coordinator(session: session, loaded: $loaded) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let controls = configuration.userContentController
        controls.add(context.coordinator, contentWorld: .defaultClient, name: "readingOptions")
        controls.addUserScript(WKUserScript(source: ReaderPosition.script, injectionTime: .atDocumentEnd,
                                            forMainFrameOnly: true, in: .defaultClient))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsLinkPreview = false
        view.accessibilityIdentifier = "fullReaderDocument"
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.working = working
        if coordinator.revision != page.revision {
            coordinator.revision = page.revision
            coordinator.showSource = showSource
            coordinator.navigation = view.loadHTMLString(String(decoding: page.html, as: UTF8.self), baseURL: nil)
        } else if coordinator.showSource != showSource {
            coordinator.showSource = showSource
            coordinator.evaluate("""
            document.getElementById('presentation-reading')?.click()
            const box = document.getElementById('show-original')
            if (box && !box.checked) box.click()
            """, in: view)
        }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let session: ReaderSession
        var revision: UUID?
        var navigation: WKNavigation?
        var anchor: [String: Any]?
        var working = false
        var showSource = 0
        @Binding var loaded: Bool

        init(session: ReaderSession, loaded: Binding<Bool>) {
            self.session = session
            _loaded = loaded
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard self.navigation === navigation else { return }
            guard let anchor else {
                self.navigation = nil
                loaded = true
                return
            }
            // Ignore teardown and initial scroll events until the replacement page has laid out.
            webView.callAsyncJavaScript("""
                await document.fonts.ready
                await new Promise(done => setTimeout(done, 0))
                window.readerPosition.restore(position)
                return window.readerPosition.current()
                """, arguments: ["position": anchor], in: nil, in: .defaultClient) { [weak self] result in
                guard let self, self.navigation === navigation else { return }
                if case let .success(value) = result, let restored = value as? [String: Any] {
                    self.anchor = restored
                }
                self.navigation = nil
                self.loaded = true
            }
        }

        func evaluate(_ script: String, in view: WKWebView) {
            view.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !session.closed, message.frameInfo.isMainFrame, let change = message.body as? [String: Any] else { return }
            if change.keys.contains("anchor") {
                if navigation == nil { anchor = change["anchor"] as? [String: Any] }
                return
            }
            guard let id = change["id"] as? String, let checked = change["checked"] as? Bool else { return }
            switch id {
            case "show-original": session.setReadingOptions(original: checked)
            case "show-furigana": session.setReadingOptions(furigana: checked)
            case "presentation-reading": session.setReadingOptions(presentation: .reading)
            case "presentation-image": session.setReadingOptions(presentation: .translatedImage)
            case "image-original": session.setReadingOptions(presentation: checked ? .sourceImage : .translatedImage)
            default: break
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let url = navigationAction.request.url
            if navigationAction.navigationType == .other, url?.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            guard !working, !session.closed, navigationAction.navigationType == .linkActivated,
                  navigationAction.sourceFrame.isMainFrame, let url,
                  ReaderSession.latest === session, ReaderSession.from(url: url) === session else { return }
            evaluate("document.getElementById('toggle-lang').checked = false", in: webView)
        }
    }
}

import SwiftUI

@main
struct ScreenTranslateApp: App {
    @StateObject private var store = SettingsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var leftApp = false
    #endif
    /// 2.3: banners from the 读屏 shortcut, and opening them.
    @UIApplicationDelegateAdaptor(NotificationRouting.self) private var notifications

    var body: some Scene {
        WindowGroup {
            RootView(store: store, stage: .shared)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { store.finishPendingHistoryClear() }
                    if phase == .active { store.refreshRecent() }
                    #if DEBUG
                    if DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-handoff") {
                        if phase == .background { leftApp = true }
                        if phase == .active && leftApp {
                            leftApp = false
                            try? AppRouter.shared.openImage(DebugFixtures.image())
                        }
                    }
                    #endif
                }
        }
    }
}

/// The three tabs (词典 first since 2.1), with the user's theme applied.
struct RootView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject private var router = AppRouter.shared
    // Only the three tabs in this host share geometry. A newly mounted
    // window must not inherit the previous window's in-flight divider or mask.
    @StateObject private var splitStage: SplitStageCoordinator
    @Environment(\.readerReduceMotion) private var reduceMotion

    init(store: SettingsStore, stage: SplitStageCoordinator? = nil) {
        self.store = store
        _splitStage = StateObject(wrappedValue: stage ?? SplitStageCoordinator())
    }

    /// For tests: 0 is 翻译, 1 is 设置, 2 is 词典.
    init(store: SettingsStore, selection: Int) {
        self.init(store: store)
        AppRouter.shared.tab = selection == 1 ? .settings : (selection == 2 ? .dictionary : .translate)
    }

    var body: some View {
        TabView(selection: $router.tab) {
            DictionaryTabView(store: store, stage: splitStage)
                .tabItem { Label("词典", systemImage: "book") }.tag(AppRouter.Tab.dictionary)
            TranslationView(store: store, stage: splitStage)
                .tabItem { Label("翻译", systemImage: "doc.text") }.tag(AppRouter.Tab.translate)
            SettingsView(stage: splitStage, store: store)
                .tabItem { Label("设置", systemImage: "slider.horizontal.3") }.tag(AppRouter.Tab.settings)
        }
        .onChange(of: router.tab) { _, newTab in
            splitStage.switchTab(to: newTab, reduceMotion: reduceMotion)
        }
        // 2.4: pages that scroll shrink the tab bar on iOS 26.
        .tabBarMinimizesOnScroll()
        .onOpenURL { url in
            if let session = ReaderSession.from(url: url) { router.openReader(session) }
            else if url.scheme == "screenreader-translate" { router.invalidReaderLink = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            ReaderSession.releaseImages()
        }
        .alert("这次翻译已过期", isPresented: $router.invalidReaderLink) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请重新截屏翻译，并在五分钟内打开最新结果。")
        }
        .alert("截图已过期，请重新读屏", isPresented: $router.imageExpired) { Button("好") {} }
        .sheet(item: $router.reader) { session in
            ReaderPopup(session: session, store: store).imageHandoffPresentation()
        }
        #if DEBUG
        .task {
            if DebugFixtures.enabled && ProcessInfo.processInfo.arguments.contains("--fixture-popup") && router.reader == nil {
                var result = TranslationResult(original: "The train arrives at ten.", translated: "列车十点到达。",
                    sourceLanguages: "英语", target: "中文", engine: "系统翻译", elapsed: 0.2,
                    mode: .quick, module: .quick, sourceChoice: .automatic, targetChoice: .simplifiedChinese)
                if ProcessInfo.processInfo.arguments.contains("--fixture-popup-block") {
                    result.mode = .professional; result.module = .ai; result.engine = "UI fixture"
                    result.blocks = [ReadingBlock(id: 1, text: result.translated, original: result.original)]
                }
                let overlay = ProcessInfo.processInfo.arguments.contains("--fixture-image-overlay")
                if overlay {
                    result.mode = .professional; result.module = .ai; result.engine = "UI fixture"
                    result.translated = String(repeating: "列车十点到达。", count: 40)
                    result.blocks = [ReadingBlock(id: 1, text: result.translated, original: result.original,
                        sourceBox: OCRTextBox(x: 0.15, y: 0.70, width: 0.34, height: 0.05))]
                }
                let session = ReaderSession.begin(result, image: overlay ? DebugFixtures.image() : nil, store: store,
                    resultCard: ProcessInfo.processInfo.arguments.contains("--fixture-full-reader"))
                if ProcessInfo.processInfo.arguments.contains("--fixture-popup-japanese"),
                   let url = URL(string: "screenreader-translate://reader/\(session.id.uuidString)?target=ja&go=1") {
                    _ = ReaderSession.from(url: url)
                }
                router.openReader(session)
            }
        }
        #endif
        .environment(\.appTheme, AppTheme(settings: store.settings))
        .tint(AppTheme(settings: store.settings).accent)
        .preferredColorScheme(AppTheme(settings: store.settings).colorScheme)
    }
}

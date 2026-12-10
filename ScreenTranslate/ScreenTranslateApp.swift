import SwiftUI

@main
struct ScreenTranslateApp: App {
    @StateObject private var store = SettingsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    /// 2.3: banners from the 读屏 shortcut, and opening them.
    @UIApplicationDelegateAdaptor(NotificationRouting.self) private var notifications

    var body: some Scene {
        WindowGroup {
            RootView(store: store)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { store.refreshRecent() }
                }
        }
    }
}

/// The three tabs (词典 first since 2.1), with the user's theme applied.
struct RootView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject private var router = AppRouter.shared

    init(store: SettingsStore) { self.store = store }

    /// For tests: 0 is 翻译, 1 is 设置, 2 is 词典.
    init(store: SettingsStore, selection: Int) {
        self.store = store
        AppRouter.shared.tab = selection == 1 ? .settings : (selection == 2 ? .dictionary : .translate)
    }

    var body: some View {
        TabView(selection: $router.tab) {
            DictionaryTabView(store: store)
                .tabItem { Label("词典", systemImage: "character.book.closed.fill") }.tag(AppRouter.Tab.dictionary)
            TranslationView(store: store)
                .tabItem { Label("翻译", systemImage: "character.bubble.fill") }.tag(AppRouter.Tab.translate)
            SettingsView(store: store)
                .tabItem { Label("设置", systemImage: "gearshape.fill") }.tag(AppRouter.Tab.settings)
        }
        // 2.4: pages that scroll shrink the tab bar on iOS 26.
        .tabBarMinimizesOnScroll()
        .environment(\.appTheme, AppTheme(settings: store.settings))
        .tint(AppTheme(settings: store.settings).accent)
        .preferredColorScheme(AppTheme(settings: store.settings).colorScheme)
    }
}

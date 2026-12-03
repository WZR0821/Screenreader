import Foundation
import Combine

/// Hands work from the 读屏识图 shortcut to the running app.
@MainActor
final class AppRouter: ObservableObject {
    static let shared = AppRouter()
    enum Tab: Hashable { case translate, dictionary, settings }
    /// 2.1: the app opens on 词典.
    @Published var tab = AppRouter.firstTab

    static var firstTab: Tab {
        #if DEBUG
        // UI tests written for the 翻译 page start there; --fixture-dictionary-home starts as users do.
        if DebugFixtures.enabled && !ProcessInfo.processInfo.arguments.contains("--fixture-dictionary-home") { return .translate }
        #endif
        return .dictionary
    }
    /// A screenshot to open on the 识图 page.
    @Published var pendingImage: Data?

    func openImage(_ data: Data) {
        tab = .translate
        pendingImage = data
    }
}

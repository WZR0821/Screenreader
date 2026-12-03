import Foundation
import Combine

/// Hands work from the 读屏识图 shortcut to the running app.
@MainActor
final class AppRouter: ObservableObject {
    static let shared = AppRouter()
    enum Tab: Hashable { case translate, dictionary, settings }
    @Published var tab = Tab.translate
    /// A screenshot to open on the 识图 page.
    @Published var pendingImage: Data?

    func openImage(_ data: Data) {
        tab = .translate
        pendingImage = data
    }
}

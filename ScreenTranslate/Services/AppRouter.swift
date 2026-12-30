import Foundation
import Combine
import SwiftUI

struct PendingImageHandoff: Identifiable {
    let requestID = UUID()
    var id: UUID { requestID }
    let data: Data
    let expires: Date
    var actionLanguages: ActionLanguages? = nil
    var screenshotTicket: UUID? = nil
}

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
    // The foreground intent receives only the UUID. The image never enters a URL, defaults or history.
    private var staged: PendingImageHandoff?
    private var expiry: Task<Void, Never>?
    @Published private(set) var pendingImage: PendingImageHandoff?
    @Published private var presentations: [(id: UUID, editor: Bool)] = []
    @Published var imageExpired = false

    func stageImage(_ data: Data, now: Date = Date(), languages: ActionLanguages? = nil,
                    ticket: UUID? = nil) throws -> UUID {
        try ReaderSession.requireScreenshot(ticket)
        expiry?.cancel()
        staged = nil
        pendingImage = nil
        imageExpired = false
        guard !data.isEmpty else { throw TranslationError.invalidImage }
        guard data.count <= 25 * 1024 * 1024 else { throw TranslationError.imageTooLarge }
        let request = PendingImageHandoff(data: data, expires: now.addingTimeInterval(120), actionLanguages: languages, screenshotTicket: ticket)
        let id = request.id
        staged = request
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.expire(id)
        }
        return id
    }

    private func expire(_ id: UUID) {
        if staged?.id == id { staged = nil }
        if pendingImage?.id == id { pendingImage = nil; imageExpired = true }
    }

    func activateImage(_ id: UUID, now: Date = Date()) -> Bool {
        guard let image = staged, image.id == id else { return false }
        staged = nil
        guard image.expires > now, ReaderSession.isCurrent(image.screenshotTicket) else { return false }
        pendingResult = nil
        invalidReaderLink = false
        pendingImage = image
        routeIfReady()
        return true
    }

    func presented(_ id: UUID, editor: Bool) {
        if !presentations.contains(where: { $0.id == id }) { presentations.append((id, editor)) }
    }

    func dismissed(_ id: UUID) {
        presentations.removeAll { $0.id == id }
        routeIfReady()
    }

    private func routeIfReady() {
        guard pendingImage != nil, presentations.isEmpty else { return }
        tab = .translate
    }

    var hasEditor: Bool { presentations.contains { $0.editor } }
    var dismissForImage: UUID? {
        guard pendingImage != nil, !hasEditor else { return nil }
        return presentations.last?.id
    }
    var readyImage: UUID? {
        guard presentations.isEmpty, reader == nil, tab == .translate else { return nil }
        return pendingImage?.id
    }
    func consumeImage(_ id: UUID, now: Date = Date()) -> PendingImageHandoff? {
        guard readyImage == id, let image = pendingImage else { return nil }
        guard image.expires > now, ReaderSession.isCurrent(image.screenshotTicket) else { expire(id); return nil }
        pendingImage = nil
        expiry?.cancel()
        return image
    }
    @Published var reader: ReaderSession?
    @Published var invalidReaderLink = false

    func openReader(_ session: ReaderSession) {
        guard ReaderSession.find(session.id.uuidString) === session else { return }
        tab = .translate
        reader = session
    }

    func openImage(_ data: Data, languages: ActionLanguages? = nil, ticket: UUID? = nil) throws {
        let id = try stageImage(data, languages: languages, ticket: ticket)
        _ = activateImage(id)
    }

    /// 2.3: a result to open from its notification. Without one (the
    /// history is off, or it was a notice) the translation page opens.
    @Published var pendingResult: UUID?
    /// 3.0.0 (55): "管理语言" in the language picker opens 设置 › 语言.
    @Published var openLanguagesInSettings = false

    func openLanguagesSettings() {
        openLanguagesInSettings = true
        tab = .settings
    }

    func openResult(_ id: UUID?) {
        reader = nil
        tab = .translate
        pendingResult = id
    }
}

/// Register the actual sheet content. Only the frontmost non-editing sheet
/// dismisses. Its disappearance releases the next presenter, never a timer.
private struct ImageHandoffPresentation: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var router = AppRouter.shared
    @State private var id = UUID()
    let editor: Bool

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top) {
                if editor && router.pendingImage != nil {
                    Text("已暂存最新截图。结束编辑后自动打开，截图保留两分钟。")
                        .font(ReaderDesign.caption).padding(8).background(Theme.card)
                        .accessibilityIdentifier("pendingImageEditor")
                }
            }
            .onAppear { router.presented(id, editor: editor) }
            .onChange(of: router.dismissForImage, initial: true) { _, active in
                if !editor && active == id { dismiss() }
            }
            .onDisappear { router.dismissed(id) }
    }
}

extension View {
    func imageHandoffPresentation(editor: Bool = false) -> some View {
        modifier(ImageHandoffPresentation(editor: editor))
    }
}

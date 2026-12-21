import SwiftUI

struct ReaderPopup: View {
    @ObservedObject var session: ReaderSession
    @ObservedObject var store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var review: TranslationReviewSelection?

    var body: some View {
        NavigationStack {
            Group {
                if session.resultCard {
                    FullReaderView(session: session, store: store)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                NavigationLink {
                                    details.navigationTitle("译文详情").navigationBarTitleDisplayMode(.inline)
                                } label: { Image(systemName: "ellipsis.circle") }
                                .accessibilityLabel("译文详情与核对").accessibilityIdentifier("readerMore")
                            }
                        }
                } else { details }
            }
                .navigationTitle(session.resultCard ? "读屏全文" : "读屏 · 译文").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { session.close(); dismiss() }.accessibilityIdentifier("closeReaderPopup")
                    }
                }
        }
        .sheet(item: $review) { selection in
            TranslationBlockReviewView(selection: selection, imageData: session.image, store: store,
                commit: session.commit).readerSheet().imageHandoffPresentation(editor: true)
        }
        .onChange(of: session.closed, initial: true) { _, _ in dismissExpired() }
        .onChange(of: review?.id) { _, _ in dismissExpired() }
        .onDisappear { if AppRouter.shared.reader !== session { session.close() } }
    }

    private var details: some View {
        ScrollView {
            ResultContent(result: session.result, store: store, compactHeading: true,
                onReview: { review = $0 }, sourceImageData: session.image,
                allowsImageOverlay: store.settings.imageOverlay, onLanguageChange: session.commit, readerSession: session)
                .padding(18)
        }.accessibilityIdentifier("readerPopupScroll")
    }

    private func dismissExpired() {
        if session.closed, review == nil, AppRouter.shared.reader === session { dismiss() }
    }
}

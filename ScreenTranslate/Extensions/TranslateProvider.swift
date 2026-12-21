import SwiftUI
import TranslationUIProvider

@main
@MainActor
struct TranslateProvider: @preconcurrency TranslationUIProviderExtension {
    var body: some TranslationUIProviderExtensionScene {
        TranslationUIProviderSelectedTextScene { context in
            ProviderContent(context: context)
        }
    }
}

private struct ProviderContent: View {
    let context: any TranslationUIProviderContext
    var body: some View {
        let text = String((context.inputText ?? "").characters)
        SelectionView(text: text, allowsReplacement: context.allowsReplacement, systemHeader: true) { replacement in
            context.finish(translation: replacement.map { AttributedString($0) })
        }
        .id(text)
        .onAppear { context.expandSheet() }
    }
}

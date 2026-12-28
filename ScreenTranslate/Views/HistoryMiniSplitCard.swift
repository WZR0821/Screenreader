import SwiftUI
import UIKit

/// 3.3 Mini translation-page history card (mockup #6):
/// - Upper dark half: source text (16pt, <= 3 lines, multi-line joined with " · ")
/// - 2pt signature orange dividing line
/// - Lower light card half: translation (18pt medium, <= 3 lines) + 13pt metadata footer
/// - Corner radius 20, natural height ~112–170pt, search highlights in orange.
struct HistoryMiniSplitCard: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    let result: TranslationResult
    var searchQuery: String = ""

    private var isImageResult: Bool {
        HistoryFormatting.category(for: result) == .image
    }

    private var sourceDisplay: String {
        let joined = HistoryFormatting.joinedMultiline(result.original)
        if isImageResult && !joined.isEmpty {
            return "▣ " + joined
        }
        return joined
    }

    private var translatedDisplay: String {
        HistoryFormatting.joinedMultiline(result.translated)
    }

    private var metaText: String {
        HistoryFormatting.metaLine(for: result)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            // Upper dark source half
            if !sourceDisplay.isEmpty {
                Text(highlighted(sourceDisplay, baseColor: theme.upperText.opacity(0.97), highlightColor: theme.scanLine))
                    .scaledFont(size: 16, weight: .regular, relativeTo: .callout, maxSize: 22)
                    .lineSpacing(3.5)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 12)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 11)
                    .background(theme.upperBackground)
            }

            // 2pt orange dividing line
            Rectangle()
                .fill(theme.scanLine)
                .frame(height: 2)

            // Lower light translation + metadata half
            VStack(alignment: .leading, spacing: 7) {
                Text(highlighted(translatedDisplay, baseColor: theme.lowerText, highlightColor: theme.scanLine))
                    .scaledFont(size: 18, weight: .medium, relativeTo: .body, maxSize: 24)
                    .lineSpacing(4)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(metaText)
                    .scaledFont(size: 13, weight: .regular, relativeTo: .footnote, maxSize: 18)
                    .foregroundStyle(theme.lowerSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.top, 11)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.lowerCard)
        }
        .clipShape(shape)
        .overlay {
            if colorScheme == .dark {
                shape.strokeBorder(theme.lowerSeparator, lineWidth: 0.7)
            }
        }
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.08), radius: 4, x: 0, y: 1)
        .contentShape(shape)
    }

    private func highlighted(_ text: String, baseColor: Color, highlightColor: Color) -> AttributedString {
        var attr = AttributedString(text)
        attr.foregroundColor = baseColor
        let term = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return attr }

        var searchRange = attr.startIndex..<attr.endIndex
        while let found = attr[searchRange].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            attr[found].foregroundColor = highlightColor
            attr[found].inlinePresentationIntent = .stronglyEmphasized
            searchRange = found.upperBound..<attr.endIndex
        }
        return attr
    }
}

/// Reusable context menu for history mini-cards (复制译文、复制原文、重新翻译、删除).
struct HistoryCardContextMenu: ViewModifier {
    let result: TranslationResult
    var onRetranslate: ((TranslationResult) -> Void)?
    let onDelete: () -> Void

    func body(content: Content) -> some View {
        content.contextMenu {
            Button("复制译文", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = result.translated
                LineToastCenter.shared.show("已复制译文", systemImage: "checkmark")
            }
            if !result.original.isEmpty {
                Button("复制原文", systemImage: "doc.plaintext") {
                    UIPasteboard.general.string = result.original
                    LineToastCenter.shared.show("已复制原文", systemImage: "checkmark")
                }
            }
            if let onRetranslate {
                Button("重新翻译", systemImage: "arrow.clockwise") {
                    onRetranslate(result)
                }
            }
            Button("删除", systemImage: "trash", role: .destructive) {
                onDelete()
            }
        }
    }
}

extension View {
    func historyCardContextMenu(
        result: TranslationResult,
        onRetranslate: ((TranslationResult) -> Void)? = nil,
        onDelete: @escaping () -> Void
    ) -> some View {
        modifier(HistoryCardContextMenu(result: result, onRetranslate: onRetranslate, onDelete: onDelete))
    }
}

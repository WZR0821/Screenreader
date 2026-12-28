import SwiftUI

/// The in-app counterpart of the popup and the full-text page: the same
/// arrangement (`ScreenLayout`), with each piece's source right above it when
/// 对照原文 is on, and a button to check a piece against the screenshot.
struct ScreenLayoutReading: View {
    @Environment(\.appTheme) private var theme
    let layout: ScreenLayout
    let result: TranslationResult
    let reader: ReaderPreferences
    let textScale: Double
    let pairs: Bool
    var onReviewBlock: ((Int) -> Void)? = nil
    var isWorking = false

    private var em: Double { reader.fontSize * textScale }

    var body: some View {
        ScreenFlowView(layout: layout, em: em, leading: reader.lineSpacing * textScale, spacingScale: reader.spacingScale,
                       paired: pairs, accent: theme.accent) { index, piece in
            self.piece(piece, index: index)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func piece(_ piece: ScreenLayout.Piece, index: Int) -> some View {
        let edge = piece.edge
        let showOrig = piece.showsOriginal(paired: pairs)
        let quiet = piece.rendersQuiet(paired: pairs)
        if let list = piece.pairedListParts(paired: pairs) {
            let hasListOrig = list.originalBody != nil
            let stepMark = piece.isStepNumber
            HStack(alignment: hasListOrig ? .top : .firstTextBaseline, spacing: hasListOrig ? 8 : 6) {
                Text(verbatim: list.marker)
                    .font(reader.displayFont(scale: textScale, heading: false))
                    .fontWeight(stepMark || piece.isBold ? .semibold : (reader.emphasized ? .medium : .regular))
                    .monospacedDigit()
                    .foregroundStyle(stepMark || piece.isAccent ? AnyShapeStyle(theme.accent) : (quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)))
                    .frame(minWidth: em * (stepMark && list.marker.count > 2 ? 2.6 : 1.15), alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    if let srcBody = list.originalBody {
                        Text(srcBody).font(reader.displayFont(scale: textScale * 0.82)).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("translationSource-\(index)")
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        JapaneseTranslationText(text: list.translatedBody, target: result.target, reader: reader, textScale: textScale,
                                                semibold: piece.isBold, quiet: quiet, alignment: piece.edge.uiText, checksAmount: piece.checksAmount)
                            .monospacedDigit()
                            .accessibilityAddTraits(piece.isHeading || piece.block.kind == .heading ? .isHeader : [])
                            .accessibilityIdentifier(index == 0 ? "translationResult" : "translationParagraph-\(index)")
                            .overlay(alignment: .leading) {
                                if hasListOrig {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(theme.accent.opacity(0.35))
                                        .frame(width: 2)
                                        .padding(.vertical, 2)
                                        .offset(x: -5)
                                }
                            }
                        button(piece)
                    }
                }
            }
        } else {
            VStack(alignment: edge.horizontal, spacing: 2) {
                if showOrig, let source = piece.original {
                    Text(source).font(reader.displayFont(scale: textScale * 0.82)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("translationSource-\(index)")
                }
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    // The button stands on the side where the text does not line up.
                    if edge == .right { button(piece) }
                    if edge == .center { button(piece).hidden().accessibilityHidden(true) }
                    pieceBody(piece, index: index, quiet: quiet)
                        .padding(.leading, showOrig ? 8 : 0)
                        .overlay(alignment: .leading) {
                            if showOrig {
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(theme.accent.opacity(0.35))
                                    .frame(width: 2)
                                    .padding(.vertical, 2)
                            }
                        }
                    if edge != .right { button(piece) }
                }
            }
        }
    }

    @ViewBuilder private func pieceBody(_ piece: ScreenLayout.Piece, index: Int, quiet: Bool) -> some View {
        if piece.isMonospaced && !piece.isPrice {
            Text(verbatim: piece.text)
                .font(.system(size: em, weight: piece.isBold ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(piece.isAccent ? AnyShapeStyle(theme.accent) : (quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)))
                .lineSpacing(reader.lineSpacing * textScale)
                .multilineTextAlignment(piece.edge.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(index == 0 ? "translationResult" : "translationParagraph-\(index)")
        } else {
            JapaneseTranslationText(text: piece.text, target: result.target, reader: reader, textScale: textScale,
                                    semibold: piece.isBold, quiet: quiet, alignment: piece.edge.uiText, checksAmount: piece.checksAmount)
                .monospacedDigit()
                .foregroundStyle(piece.isAccent ? AnyShapeStyle(theme.accent) : (quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)))
                .accessibilityAddTraits(piece.isHeading || piece.block.kind == .heading ? .isHeader : [])
                .accessibilityIdentifier(index == 0 ? "translationResult" : "translationParagraph-\(index)")
        }
    }

    @ViewBuilder private func button(_ piece: ScreenLayout.Piece) -> some View {
        // Counts and other bare numbers have nothing to correct, and pieces
        // left as they were (names, times, the phone's own labels) would only
        // fill the screen with buttons.
        let block = piece.block
        let untranslated = block.original != nil && OriginalPairing.original(of: block) == nil
        if let onReviewBlock, piece.leads, !untranslated || piece.checksAmount, block.text.contains(where: \.isLetter) || piece.checksAmount,
           TranslationReview.canReview(result, blockID: block.id) {
            TranslationReviewButton(block: block) { onReviewBlock(block.id) }
                .disabled(isWorking).padding(.vertical, -12).padding(.horizontal, -10)
        }
    }
}

/// Header button for 对照原文: shows each piece's source above its
/// translation for the result on screen. It does not change the settings;
/// the next result opens as 默认对照原文 says (off by default).
struct OriginalPairsToggleButton: View {
    @Environment(\.appTheme) private var theme
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: {
            Text("原文").font(.caption.weight(.medium))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .glassCard(Capsule(), tint: isOn ? theme.accent.opacity(0.22) : nil, interactive: true, readable: false) {
                    $0.background(isOn ? theme.accent.opacity(0.10) : Theme.background, in: Capsule())
                }
                .frame(minWidth: 44, minHeight: 44)
        }.buttonStyle(PressableStyle(scale: 0.94, glass: true))
            .motion(Motion.quick, value: isOn)
            .foregroundStyle(isOn ? theme.accent : .secondary)
            .accessibilityLabel("对照原文").accessibilityValue(isOn ? "开启" : "关闭")
            .accessibilityHint("在每段译文上方显示对应的原文，只对这次结果有效，不需要重新翻译")
            .accessibilityIdentifier("originalPairsToggle")
    }
}

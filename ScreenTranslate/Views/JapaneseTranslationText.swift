import SwiftUI
import CoreText

/// SwiftUI Text discards Core Text ruby attributes; use the same typesetter for measurement and drawing.
struct JapaneseTranslationText: View {
    let text: String
    let target: String
    let reader: ReaderPreferences
    var textScale: Double = 1
    var heading = false
    var semibold = false
    var medium = false
    var quiet = false
    var alignment: NSTextAlignment = .natural
    /// The amount in it may have been misread: a sign right behind it.
    var checksAmount = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var readings: [JapaneseFurigana.Annotation] = []
    @State private var annotatedText = ""
    private var enabled: Bool { reader.showJapaneseFurigana && JapaneseFurigana.isJapanese(target: target) }

    var body: some View {
        Group {
            if enabled, annotatedText == text, !readings.isEmpty {
                let content = RubyTextLayout.attributed(text, annotations: readings,
                    reader: reader, scale: textScale, heading: heading, semibold: semibold, medium: medium,
                    quiet: quiet, alignment: alignment, dark: colorScheme == .dark, checksAmount: checksAmount)
                RubyTextRepresentable(content: content)
                    .alignmentGuide(.firstTextBaseline) { [input = RubyBaseline(content)] dimensions in
                        input.baseline(width: dimensions.width)
                    }
                    .accessibilityLabel(checksAmount ? text + "，" + AmountSign.label : text).accessibilityValue("假名注音已开启")
                    .contextMenu { Button("复制这段译文", systemImage: "doc.on.doc") { UIPasteboard.general.string = text } }
            } else {
                AmountSign.text(text, checks: checksAmount).font(reader.displayFont(scale: textScale, heading: heading))
                    .fontWeight(semibold ? .semibold : (heading ? .semibold : (reader.emphasized || medium ? .medium : .regular)))
                    .foregroundStyle(quiet ? .secondary : .primary)
                    .lineSpacing(reader.lineSpacing * textScale)
                    .multilineTextAlignment(alignment == .right ? .trailing : (alignment == .center ? .center : .leading))
                    .textSelection(.enabled)
            }
        }.fixedSize(horizontal: false, vertical: true)
            // Warm up readings off the main actor while the Japanese text is visible.
            .task(id: JapaneseFurigana.isJapanese(target: target) ? text : nil) {
                guard JapaneseFurigana.isJapanese(target: target) else { return }
                let snapshot = text
                let value = await Task.detached(priority: .userInitiated) { JapaneseFurigana.annotations(for: snapshot) }.value
                guard !Task.isCancelled else { return }
                readings = value; annotatedText = snapshot
            }
    }
}

// The attributed layout is immutable once built. Only an immutable snapshot
// crosses the alignment closure. Never share a mutable attributed string.
private struct RubyBaseline: @unchecked Sendable {
    private let content: NSAttributedString
    init(_ content: NSAttributedString) { self.content = NSAttributedString(attributedString: content) }
    func baseline(width: CGFloat) -> CGFloat { RubyTextLayout.firstBaseline(content, width: width) }
}

enum RubyTextLayout {
    static func firstBaseline(_ content: NSAttributedString, width: CGFloat) -> CGFloat {
        let setter = CTFramesetterCreateWithAttributedString(content)
        let width = max(1, width.isFinite ? width : 10_000)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: width, height: 10_000_000), nil)
        let height = ceil(size.height)
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(x: 0, y: 0, width: width, height: max(1, height)), transform: nil), nil)
        guard CFArrayGetCount(CTFrameGetLines(frame)) > 0 else { return 0 }
        var origin = CGPoint.zero
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 1), &origin)
        return height - origin.y + 2
    }

    static func font(_ reader: ReaderPreferences, size: Double, weight: UIFont.Weight? = nil) -> UIFont {
        let design: UIFontDescriptor.SystemDesign = reader.font == .serif ? .serif : (reader.font == .rounded ? .rounded : .default)
        let base = UIFont.systemFont(ofSize: size, weight: weight ?? (reader.emphasized ? .medium : .regular))
        return UIFont(descriptor: base.fontDescriptor.withDesign(design) ?? base.fontDescriptor, size: size)
    }

    static func attributed(_ text: String, annotations: [JapaneseFurigana.Annotation], reader: ReaderPreferences,
                           scale: Double = 1, heading: Bool = false, semibold: Bool = false, medium: Bool = false,
                           quiet: Bool = false, alignment: NSTextAlignment = .natural, dark: Bool = false, checksAmount: Bool = false) -> NSAttributedString {
        let size = (reader.fontSize + (heading ? 3 : 0)) * scale
        let font = font(reader, size: size, weight: heading || semibold ? .semibold : (reader.emphasized || medium ? .medium : .regular))
        let color = (quiet ? UIColor.secondaryLabel : .label).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = reader.lineSpacing * scale; paragraph.alignment = alignment
        let value = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph,
            NSAttributedString.Key(kCTLanguageAttributeName as String): "ja"])
        for annotation in annotations where NSMaxRange(annotation.range) <= value.length {
            let ruby = CTRubyAnnotationCreateWithAttributes(.center, .none, .before, annotation.reading as CFString,
                [kCTRubyAnnotationSizeFactorAttributeName: 0.5, kCTForegroundColorAttributeName: color.cgColor] as CFDictionary)
            value.addAttribute(NSAttributedString.Key(kCTRubyAnnotationAttributeName as String), value: ruby, range: annotation.range)
        }
        if checksAmount {
            let at = NSRange(OCRCurrencyReview.markPosition(in: text)..., in: text).location
            value.insert(NSAttributedString(string: " \u{26A0}\u{FE0E}", attributes: [.font: font, .foregroundColor: UIColor.systemOrange,
                                                                                      .paragraphStyle: paragraph]), at: at)
        }
        return value
    }
}

private struct RubyTextRepresentable: UIViewRepresentable {
    let content: NSAttributedString
    func makeUIView(context: Context) -> RubyTextCanvas { RubyTextCanvas() }
    func updateUIView(_ uiView: RubyTextCanvas, context: Context) { uiView.setContent(content) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: RubyTextCanvas, context: Context) -> CGSize? {
        uiView.measuredSize(width: proposal.width ?? 10_000)
    }
}

final class RubyTextCanvas: UIView {
    private(set) var content = NSAttributedString(string: "")
    private var framesetter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: ""))
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false; backgroundColor = .clear; isAccessibilityElement = true; accessibilityTraits = .staticText
        contentMode = .redraw
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func setContent(_ content: NSAttributedString) {
        guard !self.content.isEqual(to: content) else { return }
        self.content = content; framesetter = CTFramesetterCreateWithAttributedString(content)
        accessibilityLabel = content.string
        invalidateIntrinsicContentSize(); setNeedsDisplay()
    }
    func measuredSize(width: CGFloat) -> CGSize {
        let width = max(1, width.isFinite ? width : 10_000)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), nil,
            CGSize(width: width, height: 10_000_000), nil)
        return CGSize(width: min(width, max(1, ceil(size.width))), height: ceil(size.height) + 4)
    }
    func textFrame(size: CGSize) -> CTFrame {
        CTFramesetterCreateFrame(framesetter, CFRange(),
            CGPath(rect: CGRect(x: 0, y: 2, width: max(1, size.width), height: max(1, size.height - 4)), transform: nil), nil)
    }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState(); context.textMatrix = .identity
        context.translateBy(x: 0, y: bounds.height); context.scaleBy(x: 1, y: -1)
        CTFrameDraw(textFrame(size: bounds.size), context)
        context.restoreGState()
    }
}

/// The sign behind an amount that may have been misread (3.0.0 (54)); it was
/// a line of its own above the text, which moved everything below it.
enum AmountSign {
    static let label = "请核对本行金额"

    static func text(_ value: String, checks: Bool) -> Text {
        guard checks else { return Text(verbatim: value) }
        let at = OCRCurrencyReview.markPosition(in: value)
        let sign = Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(.orange).accessibilityLabel(label)
        return Text(verbatim: String(value[..<at]) + "\u{2009}") + sign + Text(verbatim: String(value[at...]))
    }
}

struct FuriganaToggleButton: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var store: SettingsStore
    @State private var error: String?
    var body: some View {
        Button {
            var settings = store.settings; settings.reader.showJapaneseFurigana.toggle()
            do { try store.save(settings, keys: [:]) } catch { self.error = error.localizedDescription }
        } label: {
            Text("注音").font(.caption.weight(.medium))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .glassCard(Capsule(), tint: store.settings.reader.showJapaneseFurigana ? theme.accent.opacity(0.22) : nil,
                           interactive: true, readable: false) {
                    $0.background(store.settings.reader.showJapaneseFurigana ? theme.accent.opacity(0.10) : Theme.background,
                                  in: Capsule())
                }
                .frame(minWidth: 44, minHeight: 44)
        }.buttonStyle(PressableStyle(scale: 0.94, glass: true))
            .motion(Motion.quick, value: store.settings.reader.showJapaneseFurigana)
            .foregroundStyle(store.settings.reader.showJapaneseFurigana ? theme.accent : .secondary)
            .accessibilityLabel("日语假名注音").accessibilityValue(store.settings.reader.showJapaneseFurigana ? "开启" : "关闭")
            .accessibilityHint("切换日语译文汉字上方的假名，不需要重新翻译")
            .accessibilityIdentifier("translationFuriganaToggle")
            .alert("未能保存设置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
    }
}

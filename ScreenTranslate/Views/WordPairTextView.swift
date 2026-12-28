import SwiftUI
import UIKit
import CoreText

// MARK: - Interactive Split Text View (Source & Target)

/// SwiftUI can retain the outgoing scroll view until the divider finishes its
/// sweep. Stop must retire its selection, hit area and VoiceOver contents now.
@MainActor
final class TranslationPreviewLifecycle {
    private weak var current: UIScrollView?
    private weak var retiring: UIScrollView?
    private var cancelledStart: Date?

    // The outgoing view can be rebuilt during removal. Its request start
    // stays the same until a retry, even when SwiftUI recreates the closure.
    func attachment(for previewStart: Date?) -> @MainActor (UIScrollView) -> Void {
        { view in
            if let previewStart, previewStart == self.cancelledStart { return }
            self.current = previewStart == nil ? nil : view
            guard self.retiring === view else { return }
            self.retiring = nil
            view.layer.removeAnimation(forKey: "opacity")
            view.alpha = 1
            view.accessibilityElementsHidden = false
            view.isUserInteractionEnabled = true
        }
    }

    func dismiss(startedAt: Date, animated: Bool) {
        cancelledStart = startedAt
        guard let view = current else { return }
        current = nil
        retiring = view
        view.endEditing(true)
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        UIView.animate(withDuration: animated ? StopLineMotion.squeeze : 0,
                       delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            view.alpha = 0
        }
    }
}

/// Renders source or target text in the split translation screen.
///
/// Key behaviours (sections 4.1, 4.3, 4.4 & 9):
/// - Uses TextKit 1 (`usingTextLayoutManager: false`) for exact UTF-16 glyph hit-testing
///   and multi-line rounded-5 highlight rects.
/// - When not editing, `isEditable = false, isSelectable = true`:
///   - Long-press selects text natively and adds 「查词典」 to the system edit menu.
///   - Tapping a character fires `onTapCharacter(utf16Offset)` to pair-highlight.
///   - Tapping blank space fires `onTapBlank()` (clears highlight, or enters keyboard editing on source).
/// - When `isEditing` is true (source only), `isEditable = true` so tapping moves the cursor normally.
/// - Highlights sweep left-to-right over 0.28s with corner radius 5 and turn highlighted text `#16222B`.
struct SplitInteractiveTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isEditing: Bool
    let allowEditing: Bool
    let placeholder: String
    let fontSize: CGFloat
    let lineHeight: CGFloat
    let fontWeight: UIFont.Weight
    let textColor: UIColor
    let placeholderColor: UIColor
    let highlightColor: UIColor
    let highlightTextColor: UIColor
    let sentenceHighlightColor: UIColor
    let highlightedWords: [Range<Int>]
    let highlightedSentence: Range<Int>?
    let reduceMotion: Bool
    var exactManualMetrics: Bool = false
    var scrollToTopToken: Int = 0
    let accessibilityID: String
    let accessibilityLabelText: String
    var attachPreview: (@MainActor (UIScrollView) -> Void)? = nil
    var onTapCharacter: (Int) -> Void
    var onTapBlank: () -> Void
    var onLookupDictionary: (_ word: String, _ sentence: String?) -> Void
    var onPinchScale: ((CGFloat, UIGestureRecognizer.State) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WordHighlightTextView {
        // Explicit TextKit 1 stack so Swift calls the subclass's designated init(frame:textContainer:).
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        let view = WordHighlightTextView(frame: .zero, textContainer: container)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isScrollEnabled = true
        // Both text panes already have their own clipping and fade. Neither
        // one scrolls behind the system tab bar, even during a split sweep.
        if #available(iOS 26.0, *) { view.bottomEdgeEffect.isHidden = true }
        view.alwaysBounceVertical = false
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 8, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        view.keyboardDismissMode = .interactive
        view.tintColor = highlightColor
        view.accessibilityIdentifier = accessibilityID
        view.accessibilityLabel = accessibilityLabelText

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        context.coordinator.tapGesture = tap

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        pinch.cancelsTouchesInView = false
        pinch.delegate = context.coordinator
        view.addGestureRecognizer(pinch)
        context.coordinator.pinchGesture = pinch
        context.coordinator.textView = view

        applyState(to: view, context: context)
        return view
    }

    func updateUIView(_ view: WordHighlightTextView, context: Context) {
        context.coordinator.parent = self
        applyState(to: view, context: context)
    }

    private func applyState(to view: WordHighlightTextView, context: Context) {
        attachPreview?(view)
        let shouldEdit = allowEditing && isEditing
        let becameEditable = shouldEdit && !view.isEditable
        let leftEditable = !shouldEdit && view.isEditable

        view.tintColor = highlightColor
        view.accessibilityIdentifier = accessibilityID
        view.accessibilityLabel = accessibilityLabelText
        view.placeholderLabel.text = placeholder
        view.placeholderLabel.textColor = placeholderColor
        view.placeholderLabel.font = scaledFont
        view.placeholderLabel.isHidden = !text.isEmpty

        view.alwaysBounceVertical = shouldEdit
        if shouldEdit {
            view.isEditable = true
            view.isSelectable = true
            if !view.isFirstResponder {
                DispatchQueue.main.async {
                    guard view.window != nil, view.isEditable, !view.isFirstResponder else { return }
                    view.becomeFirstResponder()
                }
            }
        } else if leftEditable {
            // End only the current composition when leaving the editor. No
            // marked range should be inherited by the next editing session.
            if view.markedTextRange != nil { view.unmarkText() }
            if view.isFirstResponder { view.resignFirstResponder() }
            view.isEditable = false
            view.isSelectable = true
        } else {
            view.isEditable = false
            view.isSelectable = true
        }

        // Preserve IME composition while the user is typing.
        let isComposing = shouldEdit && view.markedTextRange != nil
        if !isComposing {
            let activeWords = shouldEdit ? [] : highlightedWords
            let activeSentence = shouldEdit ? nil : highlightedSentence
            let signature = RenderSignature(
                text: text,
                fontSize: scaledFont.pointSize,
                lineHeight: scaledLineHeight,
                weightRaw: fontWeight.rawValue,
                colorKey: colorSignature(textColor),
                words: activeWords,
                sentence: activeSentence
            )
            if context.coordinator.lastSignature != signature {
                let previous = context.coordinator.lastSignature
                let fontMetricsChanged = previous != nil
                    && previous?.text == text
                    && (previous?.fontSize != signature.fontSize || previous?.lineHeight != signature.lineHeight)

                // Preserve the currently visible reading line when adjusting font size (3.1).
                var anchorCharIndex: Int? = nil
                var anchorOffsetInLine: CGFloat = 0
                if fontMetricsChanged, view.contentOffset.y > 2, !text.isEmpty {
                    let lm = view.layoutManager
                    let tc = view.textContainer
                    lm.ensureLayout(for: tc)
                    let probePoint = CGPoint(x: 4, y: view.contentOffset.y + view.textContainerInset.top + 2)
                    let glyphIdx = lm.glyphIndex(for: probePoint, in: tc)
                    if glyphIdx < lm.numberOfGlyphs {
                        let lineRect = lm.lineFragmentRect(forGlyphAt: glyphIdx, effectiveRange: nil)
                        anchorCharIndex = lm.characterIndexForGlyph(at: glyphIdx)
                        anchorOffsetInLine = max(0, probePoint.y - lineRect.minY)
                    }
                }

                context.coordinator.lastSignature = signature
                let selected = view.selectedRange
                let offset = view.contentOffset
                view.attributedText = buildAttributedText(words: activeWords)
                if shouldEdit {
                    let clampedLocation = min(selected.location, (text as NSString).length)
                    let clampedLength = min(selected.length, max(0, (text as NSString).length - clampedLocation))
                    view.selectedRange = NSRange(location: clampedLocation, length: clampedLength)
                }

                if let anchorCharIndex, anchorCharIndex < (text as NSString).length {
                    let lm = view.layoutManager
                    let tc = view.textContainer
                    lm.ensureLayout(for: tc)
                    let newGlyph = lm.glyphIndexForCharacter(at: anchorCharIndex)
                    if newGlyph < lm.numberOfGlyphs {
                        let newLineRect = lm.lineFragmentRect(forGlyphAt: newGlyph, effectiveRange: nil)
                        let desiredY = newLineRect.minY + anchorOffsetInLine - view.textContainerInset.top
                        let maxY = max(0, view.contentSize.height - view.bounds.height)
                        view.setContentOffset(CGPoint(x: 0, y: min(maxY, max(0, desiredY))), animated: false)
                    } else {
                        view.setContentOffset(offset, animated: false)
                    }
                } else {
                    view.setContentOffset(offset, animated: false)
                }

                view.updateHighlights(
                    words: activeWords,
                    sentence: activeSentence,
                    wordColor: highlightColor,
                    sentenceColor: sentenceHighlightColor,
                    reduceMotion: reduceMotion
                )
            }
            // An empty attributed string has no run to inherit on the first
            // keystroke. Restore after selection updates, outside marked text.
            if shouldEdit && (becameEditable || (view.typingAttributes[.font] as? UIFont) != scaledFont) {
                view.typingAttributes = baseAttributes
            }
        }

        // E3: Scroll source back to the top when a new translation finishes sweeping in
        // (skipped while the user is actively editing).
        if scrollToTopToken != context.coordinator.lastScrollToTopToken {
            context.coordinator.lastScrollToTopToken = scrollToTopToken
            if !shouldEdit, view.contentOffset.y > 0.5 {
                view.setContentOffset(.zero, animated: !reduceMotion)
            }
        }
    }

    private var scaledFont: UIFont {
        let base = UIFont.systemFont(ofSize: fontSize, weight: fontWeight)
        if exactManualMetrics { return base }
        let metrics = UIFontMetrics(forTextStyle: .title2)
        // Cap dynamic scaling moderately so 8 screen sizes stay balanced while honoring accessibility text.
        return metrics.scaledFont(for: base, maximumPointSize: fontSize * 1.45)
    }

    private var scaledLineHeight: CGFloat {
        if exactManualMetrics { return lineHeight.rounded() }
        let ratio = scaledFont.pointSize / max(1, fontSize)
        return (lineHeight * ratio).rounded()
    }

    private var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = scaledLineHeight
        paragraph.maximumLineHeight = scaledLineHeight
        paragraph.lineBreakMode = .byWordWrapping

        let font = scaledFont
        let baselineOffset = max(0, (scaledLineHeight - font.lineHeight) / 4)
        return [.font: font, .foregroundColor: textColor,
                .paragraphStyle: paragraph, .baselineOffset: baselineOffset]
    }

    private func buildAttributedText(words: [Range<Int>]) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: text, attributes: baseAttributes)
        let totalLength = attributed.length
        for range in words where range.lowerBound >= 0 && range.upperBound <= totalLength {
            attributed.addAttribute(.foregroundColor, value: highlightTextColor, range: NSRange(range))
        }
        return attributed
    }

    private func colorSignature(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%.3f-%.3f-%.3f-%.3f", r, g, b, a)
    }

    fileprivate struct RenderSignature: Equatable {
        let text: String
        let fontSize: CGFloat
        let lineHeight: CGFloat
        let weightRaw: CGFloat
        let colorKey: String
        let words: [Range<Int>]
        let sentence: Range<Int>?
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: SplitInteractiveTextView
        weak var textView: WordHighlightTextView?
        weak var tapGesture: UITapGestureRecognizer?
        weak var pinchGesture: UIPinchGestureRecognizer?
        fileprivate var lastSignature: RenderSignature?
        var lastScrollToTopToken: Int = 0

        init(parent: SplitInteractiveTextView) {
            self.parent = parent
        }

        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            parent.onPinchScale?(recognizer.scale, recognizer.state)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            guard let textView, scrollView === textView,
                  parent.allowEditing, parent.isEditing, textView.isFirstResponder,
                  textView.contentOffset.y <= -textView.adjustedContentInset.top + 1,
                  textView.panGestureRecognizer.velocity(in: textView).y > 0 else { return }
            parent.isEditing = false
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isEditing {
                parent.isEditing = true
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isEditing {
                parent.isEditing = false
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            let current = textView.text ?? ""
            if current != parent.text {
                parent.text = current
            }
            if let highlightView = textView as? WordHighlightTextView {
                highlightView.placeholderLabel.isHidden = !current.isEmpty
            }
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard range.length > 0 else { return UIMenu(children: suggestedActions) }
            let ns = (textView.text ?? "") as NSString
            guard range.location >= 0, NSMaxRange(range) <= ns.length else { return UIMenu(children: suggestedActions) }
            let selected = ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selected.isEmpty, selected.count <= 48 else { return UIMenu(children: suggestedActions) }

            let sentence = WordPairController.sentence(containing: range, in: textView.text ?? "")
            let lookup = UIAction(title: "查词典", image: UIImage(systemName: "book")) { [weak self] _ in
                textView.selectedRange = NSRange(location: range.location, length: 0)
                self?.parent.onLookupDictionary(selected, sentence)
            }
            // Place 「查词典」 right alongside Copy (standardEdit).
            var items = suggestedActions
            if let editIndex = items.firstIndex(where: { ($0 as? UIMenu)?.identifier == .standardEdit }) {
                items.insert(lookup, at: editIndex + 1)
            } else {
                items.insert(lookup, at: 0)
            }
            return UIMenu(children: items)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Do not compete with long-press selection handles.
            if otherGestureRecognizer is UILongPressGestureRecognizer { return false }
            return true
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let textView else { return }
            // While typing, tapping only moves the cursor.
            guard !textView.isEditable else { return }
            // If a selection menu is currently up, dismiss selection first without firing word-tap.
            if textView.selectedRange.length > 0 {
                textView.selectedRange = NSRange(location: 0, length: 0)
                return
            }
            let text = textView.text ?? ""
            guard !text.isEmpty else {
                parent.onTapBlank()
                return
            }

            let location = recognizer.location(in: textView)
            let containerPoint = CGPoint(
                x: location.x - textView.textContainerInset.left,
                y: location.y - textView.textContainerInset.top
            )
            let layoutManager = textView.layoutManager
            let container = textView.textContainer
            layoutManager.ensureLayout(for: container)

            let usedRect = layoutManager.usedRect(for: container)
            guard containerPoint.y >= -6, containerPoint.y <= usedRect.maxY + 8 else {
                parent.onTapBlank()
                return
            }

            var fraction: CGFloat = 0
            let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: container, fractionOfDistanceThroughGlyph: &fraction)
            guard glyphIndex < layoutManager.numberOfGlyphs else {
                parent.onTapBlank()
                return
            }

            // Confirm the tap actually landed on the glyph rather than trailing whitespace on the line.
            let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
            if glyphRect.insetBy(dx: -5, dy: -6).contains(containerPoint) {
                let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
                if charIndex < (text as NSString).length {
                    parent.onTapCharacter(charIndex)
                    return
                }
            }
            parent.onTapBlank()
        }
    }
}

/// Custom UITextView that hosts animated left-to-right rounded-5 highlight blocks
/// underneath the rendered glyphs, scrolling naturally with the text.
final class WordHighlightTextView: UITextView {
    let placeholderLabel = UILabel()
    private let highlightHost = UIView()
    private var lastWords: [Range<Int>] = []
    private var lastSentence: Range<Int>?
    private var lastWordColor: UIColor = .systemOrange
    private var lastSentenceColor: UIColor = .systemOrange.withAlphaComponent(0.3)
    private var lastReduceMotion = false
    private var lastBoundsWidth: CGFloat = 0

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        setupOverlayViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupOverlayViews()
    }

    private func setupOverlayViews() {
        highlightHost.backgroundColor = .clear
        highlightHost.isUserInteractionEnabled = false
        insertSubview(highlightHost, at: 0)

        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // C4: If editing was requested while popping back from a navigation destination,
        // become first responder as soon as the text view rejoins the window.
        if window != nil && isEditable && !isFirstResponder {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.isEditable, !self.isFirstResponder else { return }
                self.becomeFirstResponder()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        highlightHost.frame = CGRect(origin: .zero, size: CGSize(width: bounds.width, height: max(bounds.height, contentSize.height)))
        sendSubviewToBack(highlightHost)
        let inset = textContainerInset
        let width = max(1, bounds.width - inset.left - inset.right)
        let size = placeholderLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        placeholderLabel.frame = CGRect(x: inset.left, y: inset.top + 4, width: width, height: size.height)

        if abs(bounds.width - lastBoundsWidth) > 0.5 {
            lastBoundsWidth = bounds.width
            rebuildHighlightLayers(animated: false)
        }
    }

    func updateHighlights(
        words: [Range<Int>],
        sentence: Range<Int>?,
        wordColor: UIColor,
        sentenceColor: UIColor,
        reduceMotion: Bool
    ) {
        let changed = words != lastWords || sentence != lastSentence
        lastWords = words
        lastSentence = sentence
        lastWordColor = wordColor
        lastSentenceColor = sentenceColor
        lastReduceMotion = reduceMotion
        rebuildHighlightLayers(animated: changed && !reduceMotion)
        if changed {
            scrollFirstHighlightIntoView(animated: !reduceMotion)
        }
    }

    private func rebuildHighlightLayers(animated: Bool) {
        highlightHost.layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let totalLength = (text ?? "").utf16.count
        guard totalLength > 0 else { return }

        layoutManager.ensureLayout(for: textContainer)
        let inset = textContainerInset

        func addBlocks(for ranges: [Range<Int>], color: UIColor, sweep: Bool) {
            for range in ranges where range.lowerBound >= 0 && range.upperBound <= totalLength && !range.isEmpty {
                let glyphRange = layoutManager.glyphRange(forCharacterRange: NSRange(range), actualCharacterRange: nil)
                layoutManager.enumerateEnclosingRects(forGlyphRange: glyphRange, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { rect, _ in
                    guard rect.width > 0.5, rect.height > 0.5 else { return }
                    let adjusted = CGRect(
                        x: rect.minX + inset.left - 1.5,
                        y: rect.minY + inset.top + 1,
                        width: rect.width + 3,
                        height: max(18, rect.height - 2)
                    )
                    let layer = CALayer()
                    layer.backgroundColor = color.cgColor
                    layer.cornerRadius = 5
                    layer.cornerCurve = .continuous
                    layer.anchorPoint = CGPoint(x: 0, y: 0.5)
                    layer.position = CGPoint(x: adjusted.minX, y: adjusted.midY)
                    layer.bounds = CGRect(origin: .zero, size: adjusted.size)
                    self.highlightHost.layer.addSublayer(layer)

                    if animated && sweep {
                        let anim = CABasicAnimation(keyPath: "bounds.size.width")
                        anim.fromValue = 0
                        anim.toValue = adjusted.width
                        anim.duration = 0.28
                        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.2, 1.0)
                        layer.add(anim, forKey: "sweep")
                    } else if animated {
                        let fade = CABasicAnimation(keyPath: "opacity")
                        fade.fromValue = 0
                        fade.toValue = 1
                        fade.duration = 0.24
                        layer.add(fade, forKey: "fade")
                    }
                }
            }
        }

        if let sentence = lastSentence {
            addBlocks(for: [sentence], color: lastSentenceColor, sweep: false)
        }
        addBlocks(for: lastWords, color: lastWordColor, sweep: true)
    }

    private func scrollFirstHighlightIntoView(animated: Bool) {
        let targetRange = lastWords.first ?? lastSentence
        guard let range = targetRange else { return }
        let totalLength = (text ?? "").utf16.count
        guard range.lowerBound >= 0, range.upperBound <= totalLength, !range.isEmpty else { return }
        // E2: Flush pending TextKit layout & contentSize update before computing the target offset.
        layoutIfNeeded()
        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: NSRange(range), actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            .offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
        let usedHeight = layoutManager.usedRect(for: textContainer).height + textContainerInset.top + textContainerInset.bottom
        let totalHeight = max(contentSize.height, usedHeight)
        let visibleTop = contentOffset.y
        let visibleBottom = contentOffset.y + bounds.height
        if rect.minY < visibleTop || rect.maxY > visibleBottom {
            let maxOffset = max(0, totalHeight - bounds.height)
            let targetY = max(0, min(maxOffset, rect.minY - bounds.height / 3))
            setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
        }
    }
}

// MARK: - Interactive Ruby Text View (Japanese Furigana + Word Tap + Long-press Lookup)

/// Renders Japanese translation with CoreText furigana ruby annotations inside a scrollable
/// view while supporting word-pair tapping, left-to-right orange highlights and long-press lookup.
struct SplitInteractiveRubyView: UIViewRepresentable {
    let text: String
    let annotations: [JapaneseFurigana.Annotation]
    let fontSize: CGFloat
    let lineHeight: CGFloat
    let textColor: UIColor
    let highlightColor: UIColor
    let highlightTextColor: UIColor
    let sentenceHighlightColor: UIColor
    let highlightedWords: [Range<Int>]
    let highlightedSentence: Range<Int>?
    let reduceMotion: Bool
    var exactManualMetrics: Bool = false
    var scrollToTopToken: Int = 0
    let accessibilityID: String
    var attachPreview: (@MainActor (UIScrollView) -> Void)? = nil
    var onTapCharacter: (Int) -> Void
    var onTapBlank: () -> Void
    var onLookupDictionary: (_ word: String, _ sentence: String?) -> Void
    var onPinchScale: ((CGFloat, UIGestureRecognizer.State) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> InteractiveRubyScrollView {
        let scroll = InteractiveRubyScrollView()
        scroll.backgroundColor = .clear
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.accessibilityIdentifier = accessibilityID
        scroll.canvas.onTapCharacter = { offset in context.coordinator.parent.onTapCharacter(offset) }
        scroll.canvas.onTapBlank = { context.coordinator.parent.onTapBlank() }
        scroll.canvas.onLookupDictionary = { word, sentence in context.coordinator.parent.onLookupDictionary(word, sentence) }
        scroll.onPinchScale = { scale, state in context.coordinator.parent.onPinchScale?(scale, state) }
        updateUIView(scroll, context: context)
        return scroll
    }

    func updateUIView(_ scroll: InteractiveRubyScrollView, context: Context) {
        context.coordinator.parent = self
        attachPreview?(scroll)
        scroll.accessibilityIdentifier = accessibilityID
        scroll.canvas.onTapCharacter = { offset in context.coordinator.parent.onTapCharacter(offset) }
        scroll.canvas.onTapBlank = { context.coordinator.parent.onTapBlank() }
        scroll.canvas.onLookupDictionary = { word, sentence in context.coordinator.parent.onLookupDictionary(word, sentence) }
        scroll.onPinchScale = { scale, state in context.coordinator.parent.onPinchScale?(scale, state) }

        let base = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        let scaled: UIFont
        let targetLineHeight: CGFloat
        if exactManualMetrics {
            scaled = base
            targetLineHeight = lineHeight.rounded()
        } else {
            let metrics = UIFontMetrics(forTextStyle: .title2)
            scaled = metrics.scaledFont(for: base, maximumPointSize: fontSize * 1.45)
            let ratio = scaled.pointSize / max(1, fontSize)
            targetLineHeight = (lineHeight * ratio).rounded()
        }
        let extraLineSpacing = max(4, (targetLineHeight - scaled.pointSize) * 0.55)

        scroll.configure(
            text: text,
            annotations: annotations,
            font: scaled,
            lineHeight: targetLineHeight,
            lineSpacing: extraLineSpacing,
            textColor: textColor,
            highlightColor: highlightColor,
            highlightTextColor: highlightTextColor,
            sentenceHighlightColor: sentenceHighlightColor,
            highlightedWords: highlightedWords,
            highlightedSentence: highlightedSentence,
            reduceMotion: reduceMotion
        )
    }

    @MainActor
    final class Coordinator {
        var parent: SplitInteractiveRubyView
        init(parent: SplitInteractiveRubyView) { self.parent = parent }
    }
}

final class InteractiveRubyScrollView: UIScrollView {
    let canvas = InteractiveRubyCanvas()
    var onPinchScale: ((CGFloat, UIGestureRecognizer.State) -> Void)?
    private var lastWidth: CGFloat = 0
    private var lastFontSize: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(canvas)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.cancelsTouchesInView = false
        addGestureRecognizer(pinch)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        onPinchScale?(recognizer.scale, recognizer.state)
    }

    func configure(
        text: String,
        annotations: [JapaneseFurigana.Annotation],
        font: UIFont,
        lineHeight: CGFloat,
        lineSpacing: CGFloat,
        textColor: UIColor,
        highlightColor: UIColor,
        highlightTextColor: UIColor,
        sentenceHighlightColor: UIColor,
        highlightedWords: [Range<Int>],
        highlightedSentence: Range<Int>?,
        reduceMotion: Bool
    ) {
        let oldContentHeight = max(1, contentSize.height)
        let oldOffsetY = contentOffset.y
        let fontChanged = lastFontSize > 0 && abs(lastFontSize - font.pointSize) > 0.1
        lastFontSize = font.pointSize

        let changed = canvas.configure(
            text: text,
            annotations: annotations,
            font: font,
            lineHeight: lineHeight,
            lineSpacing: lineSpacing,
            textColor: textColor,
            highlightColor: highlightColor,
            highlightTextColor: highlightTextColor,
            sentenceHighlightColor: sentenceHighlightColor,
            highlightedWords: highlightedWords,
            highlightedSentence: highlightedSentence,
            reduceMotion: reduceMotion
        )
        layoutCanvas()
        layoutIfNeeded()
        if fontChanged, oldOffsetY > 2 {
            let ratio = oldOffsetY / oldContentHeight
            let maxY = max(0, contentSize.height - bounds.height)
            setContentOffset(CGPoint(x: 0, y: min(maxY, max(0, ratio * contentSize.height))), animated: false)
        }
        if changed, let rect = canvas.firstHighlightRect() {
            let visibleTop = contentOffset.y
            let visibleBottom = contentOffset.y + bounds.height
            if rect.minY < visibleTop || rect.maxY > visibleBottom {
                let targetY = max(0, min(max(0, contentSize.height - bounds.height), rect.minY - bounds.height / 3))
                setContentOffset(CGPoint(x: 0, y: targetY), animated: !reduceMotion)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            layoutCanvas()
        }
    }

    private func layoutCanvas() {
        let width = max(1, bounds.width)
        let height = max(bounds.height, canvas.measuredHeight(width: width))
        canvas.frame = CGRect(x: 0, y: 0, width: width, height: height)
        contentSize = CGSize(width: width, height: height)
    }
}

final class InteractiveRubyCanvas: UIView, UIEditMenuInteractionDelegate {
    var onTapCharacter: ((Int) -> Void)?
    var onTapBlank: (() -> Void)?
    var onLookupDictionary: ((String, String?) -> Void)?

    private var rawText = ""
    // Subviews cover their parent's backing store. Draw the glyphs and
    // their ruby above the animated backgrounds, using the same CTFrame
    // geometry for rendering, highlighting and touch hit testing.
    private final class GlyphView: UIView {
        var framesetter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: ""))
        // CTFrameGetLineOrigins is relative to the frame path, not the view.
        let inset: CGFloat = 4

        func makeFrame(size: CGSize) -> CTFrame {
            CTFramesetterCreateFrame(
                framesetter, CFRange(),
                CGPath(rect: CGRect(x: 0, y: inset, width: max(1, size.width), height: max(1, size.height - 2 * inset)), transform: nil),
                nil
            )
        }

        override func draw(_ rect: CGRect) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            context.saveGState()
            context.textMatrix = .identity
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            CTFrameDraw(makeFrame(size: bounds.size), context)
            context.restoreGState()
        }
    }

    private let glyphs = GlyphView()
    private var highlightedWords: [Range<Int>] = []
    private var highlightedSentence: Range<Int>?
    private var highlightColor: UIColor = .systemOrange
    private var sentenceHighlightColor: UIColor = .systemOrange.withAlphaComponent(0.3)
    private var highlightHost = UIView()
    private var editMenuInteraction: UIEditMenuInteraction?
    private var menuWord: String?
    private var menuSentence: String?
    private var lastSignature: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText

        highlightHost.backgroundColor = .clear
        highlightHost.isUserInteractionEnabled = false
        addSubview(highlightHost)
        glyphs.isOpaque = false
        glyphs.backgroundColor = .clear
        glyphs.contentMode = .redraw
        glyphs.isUserInteractionEnabled = false
        addSubview(glyphs)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.42
        addGestureRecognizer(longPress)

        let interaction = UIEditMenuInteraction(delegate: self)
        addInteraction(interaction)
        editMenuInteraction = interaction
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @discardableResult
    func configure(
        text: String,
        annotations: [JapaneseFurigana.Annotation],
        font: UIFont,
        lineHeight: CGFloat? = nil,
        lineSpacing: CGFloat,
        textColor: UIColor,
        highlightColor: UIColor,
        highlightTextColor: UIColor,
        sentenceHighlightColor: UIColor,
        highlightedWords: [Range<Int>],
        highlightedSentence: Range<Int>?,
        reduceMotion: Bool
    ) -> Bool {
        let sig = "\(text)|\(annotations.count)|\(font.pointSize)|\(String(describing: lineHeight))|\(lineSpacing)|\(highlightedWords)|\(String(describing: highlightedSentence))|\(textColor.description)"
        guard sig != lastSignature else { return false }
        let highlightsChanged = highlightedWords != self.highlightedWords || highlightedSentence != self.highlightedSentence
        lastSignature = sig
        rawText = text
        self.highlightedWords = highlightedWords
        self.highlightedSentence = highlightedSentence
        self.highlightColor = highlightColor
        self.sentenceHighlightColor = sentenceHighlightColor

        let paragraph = NSMutableParagraphStyle()
        if let lineHeight {
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.lineSpacing = 0
        } else {
            paragraph.lineSpacing = lineSpacing
        }
        paragraph.lineBreakMode = .byWordWrapping

        let value = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
                NSAttributedString.Key(kCTLanguageAttributeName as String): "ja"
            ]
        )
        let total = value.length
        for range in highlightedWords where range.lowerBound >= 0 && range.upperBound <= total {
            value.addAttribute(.foregroundColor, value: highlightTextColor, range: NSRange(range))
        }
        for annotation in annotations where NSMaxRange(annotation.range) <= total {
            let isLit = highlightedWords.contains { $0.overlaps(annotation.range.location..<NSMaxRange(annotation.range)) }
            let rubyColor = isLit ? highlightTextColor : textColor
            let ruby = CTRubyAnnotationCreateWithAttributes(
                .center, .none, .before, annotation.reading as CFString,
                [kCTRubyAnnotationSizeFactorAttributeName: 0.46, kCTForegroundColorAttributeName: rubyColor.cgColor] as CFDictionary
            )
            value.addAttribute(NSAttributedString.Key(kCTRubyAnnotationAttributeName as String), value: ruby, range: annotation.range)
        }

        glyphs.framesetter = CTFramesetterCreateWithAttributedString(value)
        accessibilityLabel = text
        accessibilityValue = "假名注音已开启"
        rebuildHighlights(animated: highlightsChanged && !reduceMotion)
        glyphs.setNeedsDisplay()
        return highlightsChanged
    }

    func measuredHeight(width: CGFloat) -> CGFloat {
        let w = max(1, width)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(glyphs.framesetter, CFRange(), nil, CGSize(width: w, height: 10_000_000), nil)
        return ceil(size.height) + 12
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        highlightHost.frame = bounds
        glyphs.frame = bounds
        rebuildHighlights(animated: false)
    }

    private func rects(for range: Range<Int>) -> [CGRect] {
        guard bounds.width > 1, bounds.height > 1, !range.isEmpty else { return [] }
        let frame = glyphs.makeFrame(size: bounds.size)
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return [] }
        var origins = Array(repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)

        var result: [CGRect] = []
        let bottom = bounds.height - glyphs.inset
        for (index, line) in lines.enumerated() {
            let cfRange = CTLineGetStringRange(line)
            let lineRange = cfRange.location..<(cfRange.location + cfRange.length)
            guard lineRange.overlaps(range) else { continue }
            let clampedStart = max(range.lowerBound, lineRange.lowerBound)
            let clampedEnd = min(range.upperBound, lineRange.upperBound)
            guard clampedStart < clampedEnd else { continue }

            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let startX = CTLineGetOffsetForStringIndex(line, clampedStart, nil)
            let endX = CTLineGetOffsetForStringIndex(line, clampedEnd, nil)
            let origin = origins[index]
            // CoreText Y is flipped relative to UIKit.
            let topY = bottom - (origin.y + ascent) - 2
            var height = max(18, ascent + descent + 4)
            // Fixed line heights can put the next line's ruby above this
            // line's padded descent. Keep the fill on its own line.
            if index + 1 < lines.count {
                var nextAscent: CGFloat = 0
                CTLineGetTypographicBounds(lines[index + 1], &nextAscent, nil, nil)
                let nextTop = bottom - origins[index + 1].y - nextAscent
                height = min(height, max(0, nextTop - topY))
            }
            result.append(CGRect(
                x: origin.x + min(startX, endX) - 1.5,
                y: topY,
                width: max(8, abs(endX - startX) + 3),
                height: height
            ))
        }
        return result
    }

    func firstHighlightRect() -> CGRect? {
        if let first = highlightedWords.first, let rect = rects(for: first).first { return rect }
        if let sentence = highlightedSentence, let rect = rects(for: sentence).first { return rect }
        return nil
    }

    private func rebuildHighlights(animated: Bool) {
        highlightHost.layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        func render(ranges: [Range<Int>], color: UIColor, sweep: Bool) {
            for range in ranges {
                for rect in rects(for: range) {
                    let layer = CALayer()
                    layer.backgroundColor = color.cgColor
                    layer.cornerRadius = 5
                    layer.cornerCurve = .continuous
                    layer.anchorPoint = CGPoint(x: 0, y: 0.5)
                    layer.position = CGPoint(x: rect.minX, y: rect.midY)
                    layer.bounds = CGRect(origin: .zero, size: rect.size)
                    highlightHost.layer.addSublayer(layer)
                    if animated && sweep {
                        let anim = CABasicAnimation(keyPath: "bounds.size.width")
                        anim.fromValue = 0
                        anim.toValue = rect.width
                        anim.duration = 0.28
                        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.2, 1.0)
                        layer.add(anim, forKey: "sweep")
                    }
                }
            }
        }
        if let sentence = highlightedSentence {
            render(ranges: [sentence], color: sentenceHighlightColor, sweep: false)
        }
        render(ranges: highlightedWords, color: highlightColor, sweep: true)
    }

    private func characterIndex(at point: CGPoint) -> Int? {
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let frame = glyphs.makeFrame(size: bounds.size)
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return nil }
        var origins = Array(repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)

        let ctY = bounds.height - glyphs.inset - point.y
        for (index, line) in lines.enumerated() {
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let origin = origins[index]
            let minY = origin.y - descent - 4
            let maxY = origin.y + ascent + 12
            if ctY >= minY && ctY <= maxY && point.x >= origin.x - 4 && point.x <= origin.x + width + 6 {
                let relative = CGPoint(x: point.x - origin.x, y: 0)
                let idx = CTLineGetStringIndexForPosition(line, relative)
                if idx != kCFNotFound {
                    let clamped = min(max(0, idx), max(0, (rawText as NSString).length - 1))
                    return clamped
                }
            }
        }
        return nil
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        if let index = characterIndex(at: point) {
            onTapCharacter?(index)
        } else {
            onTapBlank?()
        }
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        let point = recognizer.location(in: self)
        guard let index = characterIndex(at: point),
              let wordRange = WordPairController.wordRange(at: index, in: rawText) else { return }
        let ns = rawText as NSString
        menuWord = ns.substring(with: NSRange(wordRange))
        menuSentence = WordPairController.sentence(containing: NSRange(wordRange), in: rawText)
        let config = UIEditMenuConfiguration(identifier: nil, sourcePoint: point)
        editMenuInteraction?.presentEditMenu(with: config)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let word = menuWord, !word.isEmpty else { return nil }
        let sentence = menuSentence
        let copyAction = UIAction(title: "拷贝", image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = word
        }
        let lookupAction = UIAction(title: "查词典", image: UIImage(systemName: "book")) { [weak self] _ in
            self?.onLookupDictionary?(word, sentence)
        }
        return UIMenu(children: [copyAction, lookupAction])
    }
}

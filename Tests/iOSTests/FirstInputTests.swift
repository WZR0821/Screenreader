import UIKit
import CoreText
import XCTest
import SwiftUI
@testable import ScreenTranslate
@MainActor
final class FirstInputTests: XCTestCase {
    final class StateBox: ObservableObject {
        @Published var editing = false
        @Published var content = ""
        @Published var points: CGFloat = 26
    }
    struct Editor: View {
        @ObservedObject var model: StateBox
        var body: some View {
            SplitInteractiveTextView(text: $model.content, isEditing: $model.editing, allowEditing: true,
                placeholder: "输入要翻译的文字", fontSize: model.points, lineHeight: (model.points * 1.6).rounded(),
                fontWeight: .regular, textColor: .label, placeholderColor: .gray, highlightColor: .orange,
                highlightTextColor: .black, sentenceHighlightColor: .clear, highlightedWords: [], highlightedSentence: nil,
                reduceMotion: true, exactManualMetrics: true, accessibilityID: "sourceEditor", accessibilityLabelText: "原文",
                onTapCharacter: { _ in }, onTapBlank: { model.editing = true }, onLookupDictionary: { _, _ in })
                .frame(height: 180)
        }
    }
    func waitForUI(_ seconds: TimeInterval = 0.4) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
    func find(_ v: UIView) -> WordHighlightTextView? {
        if let hit = v as? WordHighlightTextView { return hit }
        for child in v.subviews { if let result = find(child) { return result } }
        return nil
    }
    func testEmptyCompositionCommitAndDone() throws {
        let state = StateBox()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Editor(model: state))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        waitForUI()
        let view = try XCTUnwrap(find(window))
        func sample(_ tag: String, _ expected: CGFloat? = nil) {
            let typing = (view.typingAttributes[.font] as? UIFont)?.pointSize ?? -1
            let first = view.textStorage.length > 0 ? ((view.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize ?? -1) : -1
            if let expected {
                if view.textStorage.length > 0 { XCTAssertEqual(first, expected, tag) }
                else { XCTAssertEqual(typing, expected, tag) }
            }
        }
        sample("idle")
        state.editing = true
        waitForUI()
        XCTAssertTrue(view.isFirstResponder)
        sample("focused",26)
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        waitForUI()
        XCTAssertNotNil(view.markedTextRange)
        sample("composing",26)
        view.insertText("你")
        waitForUI()
        sample("committed",26)
        XCTAssertEqual(state.content,"你")
        view.deleteBackward()
        waitForUI()
        sample("erased",26)
        state.points = 36
        waitForUI()
        sample("manual",36)
        view.setMarkedText("hao", selectedRange: NSRange(location: 3, length: 0))
        waitForUI()
        sample("secondComposition",36)
        state.editing = false
        waitForUI(0.8)
        sample("done")
        XCTAssertFalse(view.isFirstResponder)
        XCTAssertFalse(state.editing)
        XCTAssertFalse(view.isEditable)
        XCTAssertEqual(view.text, state.content)
        XCTAssertNil(view.markedTextRange)
        XCTAssertEqual(state.content, "hao")
        state.editing = true
        waitForUI()
        sample("reopened",36)
        XCTAssertTrue(view.isFirstResponder)
        XCTAssertNil(view.markedTextRange)
        view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
        view.insertText("!")
        waitForUI()
        sample("appended",36)
        XCTAssertEqual(state.content, "hao!")
        state.editing = false
        waitForUI()
        XCTAssertFalse(view.isFirstResponder)
    }

    func testTightSenderLabelKeepsAllThreeCharactersAtMinimumSize() {
        let item = ImageTranslationLayout.Item(blockID: 3, cell: 0, text: "王老师", original: "王老姉",
            box: .init(x: 55.5 / 360, y: 0.5, width: 33 / 360, height: 12 / 780),
            vertical: false, heading: false, lineHeight: 12 / 780)
        let placement = ImageTranslationLayout.placement(of: item, in: .init(width: 360, height: 780),
                                                       room: .init(right: 0.1))
        let fit = ImageOverlayTypography.fitted(item: item, placement: placement.local, color: .black, preferredSize: 12)
        XCTAssertFalse(fit.truncated)
        XCTAssertGreaterThanOrEqual(fit.fontSize, 11)
        XCTAssertEqual(CTFrameGetVisibleStringRange(fit.frame).length, 3)
    }

    func testStepNumberIsNotASentence() {
        let instruction = "1. 按紧豆仓，直到听见锁定声。"
        XCTAssertEqual(ImageOverlayTypography.sentenceLines(instruction, rows: 2), instruction)
        XCTAssertEqual(ImageOverlayTypography.sentenceLines("2. Use the filter. Press Start.", rows: 2),
                       "2. Use the filter.\nPress Start.")
    }
}

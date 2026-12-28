import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A user turn with no words draws nothing.
///
/// The bubble's own height and width arithmetic both answer zero for empty
/// text, but the view is a plain rounded rectangle with padding, so it went on
/// drawing a capsule of exactly that padding — a narrow blue lozenge sitting
/// under a real message, belonging to a turn that has no words at all.
///
/// The transcript is built on measured height equalling drawn height. A view
/// that draws while measuring zero breaks that invariant, which is why this is
/// pinned rather than left to look after itself.
@MainActor
@Suite("empty user bubble")
struct EmptyBubbleTests {
    @Test func anEmptyMessageMeasuresZero() {
        #expect(UserMessageBubbleView.height(for: "", width: 400) == 0)
        #expect(UserMessageBubbleView.bubbleWidth(for: "", width: 400) == 0)
    }

    @Test func anEmptyMessageDrawsNothing() {
        let view = UserMessageBubbleView(frame: .zero)
        view.render(text: "")

        let drawn = view.subviews.filter { $0.isHidden == false && $0.alpha > 0 }
        #expect(drawn.contains { $0.backgroundColor?.cgColor.alpha ?? 0 > 0 } == false, """
            something with a fill is still visible for a message with no words, \
            so a turn that measures zero height draws a capsule anyway
            """)
    }

    /// Words still draw, so the guard above cannot pass by hiding everything.
    @Test func aMessageWithWordsStillDraws() {
        let view = UserMessageBubbleView(frame: .zero)
        view.render(text: "hello")

        #expect(UserMessageBubbleView.height(for: "hello", width: 400) > 0)
        let filled = view.subviews.filter {
            $0.isHidden == false && ($0.backgroundColor?.cgColor.alpha ?? 0) > 0
        }
        #expect(filled.isEmpty == false, "a message with words draws no bubble")
    }
}

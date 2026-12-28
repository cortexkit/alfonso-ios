import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The bubble is as tall as the words it draws.
///
/// The transcript places every row using a height computed BEFORE the row
/// exists, and the bubble draws itself afterwards. When those two disagree the
/// words are cut off by a background that stopped short, and every row below is
/// placed by the wrong number.
///
/// The cases here are the ones that were reported cut off: long messages with
/// markdown structure, where the natural width of the longest line lands near
/// the width the bubble is allowed.
@MainActor
@Suite("bubble clipping")
struct BubbleClippingTests {
    /// Realises the bubble at the height it promised and reports what it needs.
    private func measuredVersusRealised(
        _ text: String, width: CGFloat
    ) -> (promised: CGFloat, realised: CGFloat) {
        let promised = UserMessageBubbleView.height(for: text, width: width)
        let view = UserMessageBubbleView(frame: .zero)
        view.render(text: text)
        view.frame = CGRect(x: 0, y: 0, width: width, height: promised)
        view.layoutIfNeeded()
        let realised = view.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
        return (promised, realised)
    }

    private func subviews<T: UIView>(of type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in
            let match = (subview as? T).map { [$0] } ?? []
            return match + subviews(of: type, in: subview)
        }
    }

    @Test func aNumberedListRowIsNotCutOff() throws {
        let text = """
            1. Breaker credit constants: death cap, burn ceiling, credit-per-committed-byte \
            shape, TTL — proposed values with rationale, to be locked in the state-machine audit.
            2. Should the breaker's suspended status also gate the SEARCH index build on the \
            same root when the death attribution names search as the dying domain?
            3. Sweep cadence: startup versus steady state, and what keeps this pass from \
            becoming the new unbounded step?

            <system-reminder>
            Read the conversation in Everything mode before continuing with the numbered plan.
            </system-reminder>
            """
        let entry = AlfonChatEntry.turn(AgentTranscriptMessage(
            ordinal: 1, role: "user", text: text, blockSummaries: []))
        let width: CGFloat = 440
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: .zero)

        row.render(entry: entry) { _ in }
        row.frame = CGRect(x: 0, y: 0, width: width, height: promised)
        row.layoutIfNeeded()

        let bubble = try #require(subviews(of: UserMessageBubbleView.self, in: row).first)
        let realised = row.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(promised - realised) < 0.5, """
            the row promised \(promised)pt but laid out \(realised)pt at a \
            \(bubble.frame.width)pt bubble width (frame height \(bubble.frame.height)), so the \
            bubble crosses the row boundary and later rows start too early
            """)
    }

    @Test func aNumberedListIsNotCutOff() {
        let text = """
            1. Breaker credit constants: death cap, burn ceiling, credit-per-committed-byte \
            shape, TTL — proposed values with rationale, to be locked in the state-machine audit.
            2. Should the breaker's suspended status also gate the SEARCH index build on the \
            same root when the death attribution names search as the dying domain?
            3. Sweep cadence: startup versus steady state, and what keeps this pass from \
            becoming the new unbounded step?
            """
        let (promised, realised) = measuredVersusRealised(text, width: 402)

        #expect(abs(promised - realised) < 0.5, """
            the bubble promised \(promised)pt and needs \(realised)pt, so its words \
            are cut off by a background that stopped short
            """)
    }

    /// Widths that land just at the bubble's limit are where rounding bites.
    ///
    /// The height is measured at the natural width of the longest line. If that
    /// width is fractional and the laid-out container is not, the longest line
    /// no longer fits, wraps, and needs a line more than was promised.
    @Test func aLineAtTheWidthLimitIsNotCutOff() {
        let width: CGFloat = 402
        for count in 8...28 {
            let text = String(repeating: "wide ", count: count) + "end"
            let (promised, realised) = measuredVersusRealised(text, width: width)
            #expect(abs(promised - realised) < 0.5, """
                at \(count) words the bubble promised \(promised)pt and needs \
                \(realised)pt — a line wrapped that the measurement did not expect
                """)
        }
    }
}

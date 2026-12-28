import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension ProcessPasteboardTests {
    /// The reader's own bubble, realised in a view hierarchy.
    @MainActor
    struct UserMessageBubbleViewTests {

        /// Keeps the realised hierarchy alive for the duration of a test.
        private static var window: UIWindow?

        @discardableResult
        private func realise(_ view: UIView, width: CGFloat, height: CGFloat) -> UIView {
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
                fatalError("no window scene: a realised hierarchy cannot be inspected without one")
            }
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: max(height, 400))
            let controller = UIViewController()
            controller.view.addSubview(view)
            window.rootViewController = controller
            window.isHidden = false
            Self.window = window
            view.frame = CGRect(x: 0, y: 0, width: width, height: height)
            view.layoutIfNeeded()
            view.layoutIfNeeded()
            return view
        }

        /// The bubble view beneath a realised root.
        private func bubbleView(in view: UIView) -> UIView? {
            view.subviews.first { $0.layer.cornerRadius == UserMessageBubbleView.cornerRadius }
        }

        /// The reader's bubble is filled a shade off the paper, whatever tint
        /// the screen around it has, so it never takes the system's blue.
        @Test func theBubbleIsAShadeOffThePaperWhateverTheTint() {
            let bubble = UserMessageBubbleView(frame: .zero)
            realise(bubble, width: 402, height: 60)
            bubble.render(text: "Is the build out?")
            bubble.tintColor = .systemBlue
            #expect(bubble.capsule.backgroundColor == AgentPagePalette.UIColors.bubble,
                    "the reader's bubble took the screen's tint")
        }

        /// The height promised before insertion is the height the realised bubble
        /// renders, for a message long enough to wrap.
        @Test func thePromisedHeightMatchesTheRealisedBubble() {
            let bubble = UserMessageBubbleView()
            bubble.render(text: """
                A message long enough to wrap across a couple of lines once it is \
                laid out at the width this test uses, so the height has real work \
                in it.
                """)
            let width: CGFloat = 340

            let promised = bubble.height(for: width)
            #expect(promised > 0, "the bubble measured no height for the message")

            realise(bubble, width: width, height: promised)
            let realised = bubble.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel)

            print("user bubble height: promised \(promised)pt, realised \(realised.height)pt at \(width)pt wide")
            #expect(abs(realised.height - promised) <= 0.5, """
                the bubble promised \(promised)pt but the realised view wants \
                \(realised.height)pt at the same width — rows would overlap
                """)
        }

        /// A short message hugs its words and trails the row's right edge.
        ///
        /// Right alignment is what sides the reader's words against the agent's
        /// full-width replies; asserted on the realised frame.
        @Test func aShortBubbleHugsItsWordsAndTrailsTheRightEdge() throws {
            let bubble = UserMessageBubbleView()
            bubble.render(text: "On it.")
            let width: CGFloat = 340

            realise(bubble, width: width, height: bubble.height(for: width))

            let inner = try #require(bubbleView(in: bubble))
            #expect(abs(inner.frame.maxX - width) <= 0.5, """
                the bubble ends at \(inner.frame.maxX)pt in a \(width)pt row
                """)
            #expect(inner.frame.width < width - UserMessageBubbleView.leadingGap, """
                a short message stretched across the row instead of hugging its words
                """)
        }

        /// A long message keeps the gap on the left.
        ///
        /// The bubble may grow, but never into the space that separates the two
        /// speakers.
        @Test func aLongBubbleKeepsTheLeftGap() throws {
            let bubble = UserMessageBubbleView()
            bubble.render(text: String(repeating: "word ", count: 80))
            let width: CGFloat = 340

            realise(bubble, width: width, height: bubble.height(for: width))

            let inner = try #require(bubbleView(in: bubble))
            #expect(inner.frame.minX >= UserMessageBubbleView.leadingGap - 0.5, """
                the bubble starts at \(inner.frame.minX)pt, inside the \
                \(UserMessageBubbleView.leadingGap)pt gap kept on the left
                """)
        }

        /// The bubble keeps the numbers the two old copies drifted apart on.
        ///
        /// The landed capsule keeps its shape and the words use the same 17 pt
        /// size as the draft rather than shrinking at send time.
        @Test func theBubbleKeepsTheLandedNumbers() throws {
            let bubble = UserMessageBubbleView()
            bubble.render(text: "Shipped.")

            let inner = try #require(bubbleView(in: bubble))
            #expect(inner.layer.cornerRadius == 18, """
                the corner radius is \(inner.layer.cornerRadius)pt rather than 18pt
                """)

            let textViews = inner.subviews.compactMap { $0 as? UITextView }
            let textView = try #require(textViews.first)
            let font = try #require(
                textView.attributedText.attribute(NSAttributedString.Key.font, at: 0, effectiveRange: nil) as? UIFont)
            #expect(font.pointSize == 17, """
                the text is \(font.pointSize)pt rather than 17pt
                """)
            #expect(textView.isSelectable, "the bubble's text is not selectable")
        }

        /// The long-press menu offers copy and select, and copy takes the raw words.
        @Test func theMenuOffersCopyAndSelect() throws {
            let name = UIPasteboard.Name("io.cortexkit.alfonso.tests.user-message.\(UUID().uuidString)")
            let pasteboard = try #require(UIPasteboard(name: name, create: true))
            defer { UIPasteboard.remove(withName: name) }
            let bubble = UserMessageBubbleView()
            bubble.copyDestination = TextCopyDestination(pasteboard: pasteboard)
            bubble.render(text: "Take these words.")

            let inner = try #require(bubbleView(in: bubble))
            let textView = try #require(inner.subviews.compactMap { $0 as? UITextView }.first)
            let delegate = try #require(textView.delegate)

            let menu = try #require(
                delegate.textView?(
                    textView, editMenuForTextInRanges: [], suggestedActions: []),
                "the text view raises no edit menu")
            let titles = menu.children.compactMap { ($0 as? UIAction)?.title }
            #expect(titles.contains("Copy"), "the menu offers no Copy: \(titles)")
            #expect(titles.contains("Select All"), "the menu offers no Select: \(titles)")

            bubble.copyText()
            #expect(pasteboard.string == "Take these words.", """
                copy took \(pasteboard.string ?? "nothing") rather than \
                the message's words
                """)
        }

        /// The in-flight message and the landed one render through the ONE view.
        ///
        /// There used to be two copies and they drifted; the proof here is that a
        /// second render reuses the very same text view rather than building a
        /// sibling, and that an unchanged landing is a no-op.
        @Test func inFlightAndLandedRenderThroughTheOneView() throws {
            let bubble = UserMessageBubbleView()
            bubble.render(text: "Sending…")

            let inner = try #require(bubbleView(in: bubble))
            let before = try #require(inner.subviews.compactMap { $0 as? UITextView }.first)

            // The same words land: nothing about the rendering may change.
            let heightInFlight = bubble.height(for: 340)
            bubble.render(text: "Sending…")
            #expect(bubble.height(for: 340) == heightInFlight)

            // The turn arrives from the host with corrected words: the one view
            // updates in place.
            bubble.render(text: "Sent from the harbour.")
            let after = try #require(inner.subviews.compactMap { $0 as? UITextView }.first)
            #expect(before === after, """
                the landed rendering was built in a different view than the \
                in-flight one — two copies can drift again
                """)
            #expect(after.attributedText.string.contains("Sent from the harbour."))
        }

        /// Inline code needs its own legible foreground instead of the bubble's prose white.
        @Test func inlineCodeUsesADistinctBubbleForeground() throws {
            let bubble = UserMessageBubbleView()
            bubble.render(text: "Call `session.read` before replying.")

            let inner = try #require(bubbleView(in: bubble))
            let textView = try #require(inner.subviews.compactMap { $0 as? UITextView }.first)
            let attributed = try #require(textView.attributedText)
            let plainRange = (attributed.string as NSString).range(of: "Call")
            let codeRange = (attributed.string as NSString).range(of: "session.read")
            let plainColor = try #require(
                attributed.attribute(.foregroundColor, at: plainRange.location, effectiveRange: nil) as? UIColor)
            let codeColor = try #require(
                attributed.attribute(.foregroundColor, at: codeRange.location, effectiveRange: nil) as? UIColor)

            let codeFont = try #require(
                attributed.attribute(.font, at: codeRange.location, effectiveRange: nil) as? UIFont)

            #expect(MarkdownInlineCodeStyle.isMonospaced(codeFont))
            #expect(codeColor == AgentPagePalette.UIColors.inkSoft)
            #expect(plainColor == AgentPagePalette.UIColors.ink, "the reader's words aren't in the app's ink")
            #expect(codeColor != plainColor,
                    "inline code uses the bubble prose colour and disappears into it")
        }
    }
}

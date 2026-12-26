import Testing
import UIKit
@testable import Alfonso

/// The UIKit agent body, realised in a view hierarchy.
///
/// These host the body the way a row does and assert on the realised views:
/// what a unit test cannot evaluate a view for, a realised hierarchy shows.
@MainActor
struct AgentTurnBodyViewTests {

    /// Keep a test's own windows alive until its last measurement. A visible
    /// window must finish appearing before another one replaces it.
    private let hosts = Hosts()

    @MainActor private final class Hosts {
        var windows: [UIWindow] = []
        isolated deinit { for window in windows { window.isHidden = true } }
    }

    @discardableResult
    private func realise(_ view: UIView, width: CGFloat, height: CGFloat) async throws -> UIView {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !UIApplication.shared.connectedScenes.contains(where: { $0 is UIWindowScene }), .now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(height, 600))
        let previous = scene.keyWindow
        let controller = UIViewController()
        hosts.windows.append(window)
        defer { previous?.makeKey() }
        try await AppearanceProbe().show(controller, in: window)
        controller.view.addSubview(view)
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        view.layoutIfNeeded()
        return view
    }

    @Test func theCodeCopyButtonUsesItsPrivatePasteboard() throws {
        let name = UIPasteboard.Name("io.cortexkit.alfonso.tests.agent-code.\(UUID().uuidString)")
        let pasteboard = try #require(UIPasteboard(name: name, create: true))
        defer { UIPasteboard.remove(withName: name) }
        let code = "let level = gauge.read()\n    report(level)"
        let block = AgentCodeBlockScrollView(code: code, pointSize: 16, lineSpacing: 3)
        block.copyDestination = TextCopyDestination(pasteboard: pasteboard)
        let button = try #require(subviews(of: UIButton.self, in: block).first)

        button.sendActions(for: .touchUpInside)

        #expect(pasteboard.string == code)
        #expect(button.accessibilityLabel == "Copied")
    }

    /// The copy button never covers code, however long the first line is.
    ///
    /// It used to float over the block's top-right corner, so any first line
    /// that reached the corner ran underneath it and its end was hidden.
    @Test func theCopyButtonNeverCoversTheCode() async throws {
        let code = String(repeating: "let gauge = TideGauge(station: \"harbour\") ", count: 4)
            + "\nlet level = try await gauge.read()"
        let height = AgentCodeBlockScrollView.height(for: code, pointSize: 16, lineSpacing: 3)
        let block = AgentCodeBlockScrollView(code: code, pointSize: 16, lineSpacing: 3)
        try await realise(block, width: 320, height: height)

        let button = try #require(subviews(of: UIButton.self, in: block).first)
        let label = try #require(subviews(of: UILabel.self, in: block).first { $0.text?.contains("gauge") == true })
        let buttonFrame = button.convert(button.bounds, to: block)
        let codeFrame = label.convert(label.bounds, to: block)
        #expect(!buttonFrame.intersects(codeFrame),
            "copy button \(buttonFrame) overlaps the code \(codeFrame)")
        // The strip is included in the calculated height, so the realised
        // block's fitting height matches the height used to realise it.
        #expect(abs(block.systemLayoutSizeFitting(
            CGSize(width: 320, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height - height) <= 1)
    }

    /// Every view of a kind beneath a root, depth-first.
    private func subviews<T: UIView>(of type: T.Type, in view: UIView) -> [T] {
        var found: [T] = []
        for subview in view.subviews {
            if let match = subview as? T { found.append(match) }
            found.append(contentsOf: subviews(of: type, in: subview))
        }
        return found
    }

    /// The height promised before insertion is the height the realised body
    /// renders, for a reply of prose alone.
    ///
    /// The transcript chooses each row's height ahead of insertion and forbids
    /// the cell to revise it, so the two measurements are asserted to agree: a
    /// shortfall would draw this message over the one below it.
    @Test func thePromisedHeightMatchesTheRealisedBody() async throws {
        let text = """
            First paragraph of the reply, long enough to wrap across a couple \
            of lines at this width.

            Second paragraph after it.

            - one item
            - another item
            """
        let body = AgentTurnBodyView()
        body.render(text: text)
        let width: CGFloat = 340

        let promised = body.height(for: width)
        #expect(promised > 0, "the body measured no height for the reply")

        try await realise(body, width: width, height: promised)
        let realised = body.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)

        print("agent body height: promised \(promised)pt, realised \(realised.height)pt at \(width)pt wide")
        #expect(abs(realised.height - promised) <= 0.5, """
            the body promised \(promised)pt but the realised view wants \
            \(realised.height)pt at the same width — rows would overlap
            """)
    }

    /// The same agreement for a reply carrying a fenced code block.
    @Test func thePromisedHeightMatchesTheRealisedBodyWithCode() async throws {
        let text = """
            intro line
            ```
            wide    code    line
                indented line
            ```
            closing line
            """
        let body = AgentTurnBodyView()
        body.render(text: text)
        let width: CGFloat = 340

        let promised = body.height(for: width)
        #expect(promised > 0)

        try await realise(body, width: width, height: promised)
        let realised = body.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)

        print("agent body with code: promised \(promised)pt, realised \(realised.height)pt at \(width)pt wide")
        #expect(abs(realised.height - promised) <= 0.5, """
            the body promised \(promised)pt but the realised view wants \
            \(realised.height)pt at the same width — rows would overlap
            """)
    }

    @Test func aReplyWithTrailingCodeAndNoNoteFitsItsPromisedHeightExactly() async throws {
        let body = AgentTurnBodyView()
        body.render(text: "Here is the result.\n```\nwide    code    line\n    indented line\n```")
        let width: CGFloat = 340
        let promised = body.height(for: width)
        try await realise(body, width: width, height: promised)

        let code = try #require(body.segmentViews.last as? AgentCodeBlockScrollView)
        let fitted = body.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        #expect(fitted.height == promised)
        // Placed by bounds and centre, the block's bottom can differ from the
        // body's in the last binary digit.
        #expect(abs(code.frame.maxY - promised) < 0.001)
    }

    /// A thematic break is drawn as one hairline across the reply's width, not
    /// as a run of line characters.
    ///
    /// The characters were drawn at body size, and at 16 pt the run was wider
    /// than a phone's column, so it wrapped into a full line and a stray stub
    /// underneath. A dedicated view has the column's width by construction.
    @Test func aRuleIsOneHairlineAcrossTheReply() async throws {
        let text = "above the rule\n\n---\n\nbelow the rule"
        #expect(AgentTurnSegment.split(text)
            == [.prose("above the rule"), .rule, .prose("below the rule")])

        let body = AgentTurnBodyView()
        body.render(text: text)
        let width: CGFloat = 340
        let promised = body.height(for: width)
        try await realise(body, width: width, height: promised)

        let rule = try #require(
            subviews(of: AgentRuleView.self, in: body).first,
            "the rule did not become its own view")
        #expect(rule.frame.width == width, "the rule spans \(rule.frame.width)pt of a \(width)pt reply")
        #expect(rule.frame.height == AgentRuleView.height)
        let prose = subviews(of: SelectableMarkdownTextView.self, in: body)
        #expect(prose.count == 2)
        #expect(prose.allSatisfy { $0.attributedText.string.contains("\u{2500}") == false },
                "the rule was also drawn as characters inside the prose")

        let realised = body.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        #expect(abs(realised.height - promised) <= 0.5, """
            the body promised \(promised)pt but the realised view wants \
            \(realised.height)pt at the same width — rows would overlap
            """)
    }

    /// Dashes inside a fenced block are code, as the block parser reads them.
    @Test func dashesInsideACodeBlockStayCode() {
        #expect(AgentTurnSegment.split("```\n---\n```") == [.code("---")])
    }

    /// A reply without code stays ONE continuously selectable body.
    ///
    /// Selection must run across paragraphs and lists, so the whole message
    /// lives in one text view; asserted by selecting from the first character
    /// to the last and reading the selection back.
    @Test func aProseOnlyTurnStaysOneSelectableBody() async throws {
        let text = "first paragraph\n\nsecond paragraph"
        let body = AgentTurnBodyView()
        body.render(text: text)

        try await realise(body, width: 300, height: body.height(for: 300))

        let textViews = subviews(of: SelectableMarkdownTextView.self, in: body)
        let view = try #require(textViews.first, "the reply rendered no selectable text")
        #expect(textViews.count == 1, """
            a reply without code was split into \(textViews.count) text views, \
            so selection stops inside an ordinary message
            """)
        #expect(view.isSelectable, "the agent body is not selectable")
        #expect(view.attributedText.string.contains("first paragraph"))
        #expect(view.attributedText.string.contains("second paragraph"))

        // A press-and-drag across the whole reply: the selection spans both
        // paragraphs because they live in the one view.
        view.selectedRange = NSRange(location: 0, length: view.attributedText.length)
        #expect(view.selectedRange.length == view.attributedText.length, """
            the selection could not run across the whole reply
            """)
    }

    @Test func longReplyDoesNotSubmitItsTextViewsToStackLayout() async throws {
        let paragraph = "A long paragraph with [a link](https://example.com), inline `code`, and enough ordinary words to wrap."
        let prose = (0..<35).map { "\(paragraph) Line \($0)." }.joined(separator: "\n\n")
        let body = AgentTurnBodyView()
        let text = "\(prose)\n\n```swift\nlet result = 1\n```\n\n\(prose)\n\n- Last item"
        body.render(text: text)
        let proseViews = body.segmentViews.compactMap { $0 as? SelectableMarkdownTextView }
        try #require(proseViews.count == 2)

        for width in [CGFloat(340), 294] {
            let height = AgentTurnBodyView.height(for: text, width: width)
            // Observe changes to the layer bounds, not just the final frame:
            // TextKit can react to a temporary width even if layout restores it.
            var assignedWidths: [CGFloat] = []
            let observations = proseViews.map { view in
                view.layer.observe(\.bounds, options: [.old, .new]) { _, change in
                    guard let old = change.oldValue, let new = change.newValue,
                          old.width != new.width else { return }
                    assignedWidths.append(new.width)
                }
            }
            try await realise(body, width: width, height: height)
            for _ in 0..<3 {
                body.setNeedsLayout()
                body.window?.layoutIfNeeded()
            }
            observations.forEach { $0.invalidate() }
            let wrongWidths = assignedWidths.filter { $0 != width }
            #expect(assignedWidths.count >= proseViews.count, "The observer must see the widths being set")
            #expect(wrongWidths.isEmpty, "A temporary width makes TextKit lay out the prose again: \(assignedWidths)")
            // Placed by frame: Auto Layout would ask each text view for its baselines.
            #expect(!body.subviews.contains { $0 is UIStackView })
            #expect(!body.constraints.contains { constraint in
                [constraint.firstItem, constraint.secondItem].contains { item in
                    (item as? UIView)?.subviews.contains { $0 is UITextView } == true
                }
            })
            let frames = body.segmentViews.map { $0.convert($0.bounds, to: body) }
            try #require(frames.count == 3)
            #expect(frames.allSatisfy { $0.width == width && $0.height > 0 })
            #expect(abs(frames[0].minY) <= 0.5)
            #expect(abs(frames[1].minY - frames[0].maxY - ReplySpacing.block) <= 0.5)
            #expect(abs(frames[2].minY - frames[1].maxY - ReplySpacing.block) <= 0.5)
            #expect(abs(frames[2].maxY - height) <= 0.5)
        }
    }

    /// A turn with a fenced block renders its prose before AND after the block,
    /// in order, each in its own selectable view.
    @Test func proseAroundACodeBlockIsRenderedInOrder() async throws {
        let body = AgentTurnBodyView()
        body.render(text: """
            before words
            ```
            the code
            ```
            after words
            """)

        try await realise(body, width: 300, height: body.height(for: 300))

        let textViews = subviews(of: SelectableMarkdownTextView.self, in: body)
        let before = try #require(
            textViews.first { $0.attributedText.string.contains("before words") },
            "the prose before the code block did not reach a selectable view")
        let after = try #require(
            textViews.first { $0.attributedText.string.contains("after words") },
            "the prose after the code block did not reach a selectable view")
        let codeView = try #require(
            subviews(of: AgentCodeBlockScrollView.self, in: body).first,
            "the code block did not become its own scrollable view")

        let codeTop = codeView.convert(codeView.bounds, to: body).minY
        #expect(before.convert(before.bounds, to: body).minY < codeTop, "the prose before the block moved below it")
        #expect(codeTop < after.convert(after.bounds, to: body).minY, "the prose after the block moved above it")
    }

    /// A long code line does not wrap at the row's width.
    ///
    /// Wrapping is visible as HEIGHT: a line that does not fit sideways needs
    /// extra lines of it. So the block's height at a narrow width must stay
    /// under two lines of the code's font, however long the line is — and the
    /// scroller's content must reach past the viewport, which is both the proof
    /// the line did not wrap and the proof the block scrolls sideways.
    @Test func aLongCodeLineDoesNotWrap() async throws {
        let longLine = String(repeating: "column-a    column-b    ", count: 40)
        let body = AgentTurnBodyView()
        body.render(text: "```\n\(longLine)\n```")
        let width: CGFloat = 120

        let promised = body.height(for: width)
        try await realise(body, width: width, height: promised)

        let block = try #require(
            subviews(of: AgentCodeBlockScrollView.self, in: body).first,
            "the code block did not become a scrollable view")
        let scroller = try #require(
            subviews(of: UIScrollView.self, in: block).first,
            "the code block has no scroll view")
        scroller.layoutIfNeeded()

        let line = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular).lineHeight
        #expect(promised < line * 2 + AgentCodeBlockScrollView.padding * 2
            + AgentCodeBlockScrollView.copyStripHeight, """
            a \(longLine.count)-character line needed \(promised)pt at \(width)pt \
            wide, which is room for more than one line — the code wrapped
            """)
        #expect(scroller.contentSize.width > scroller.bounds.width, """
            the code content fits the viewport width, so it wrapped instead of \
            scrolling sideways
            """)
    }

    /// A code block is as tall at a narrow width as at a wide one.
    ///
    /// Its height comes from the number of lines, never from the width: a line
    /// that does not fit sideways scrolls rather than breaking.
    @Test func aCodeBlockHeightDoesNotDependOnWidth() {
        let text = "```\nshort line\nanother line\n```"

        #expect(
            AgentTurnBodyView.height(for: text, width: 120)
                == AgentTurnBodyView.height(for: text, width: 340),
            "the code block's height changed with the width — a line wrapped")
    }

    /// The realised text view sizes exactly as the cache measured it.
    ///
    /// The promise before insertion and the view on screen are answered by the
    /// same cache; the realised text view's own sizing is the check that the
    /// cache's answer is what UIKit actually draws.
    @Test func theRealisedTextAgreesWithTheMeasurement() async throws {
        let text = "A paragraph that wraps across several lines when it is laid out at the width this test uses."
        let body = AgentTurnBodyView()
        body.render(text: text)
        let width: CGFloat = 240

        try await realise(body, width: width, height: body.height(for: width))

        let view = try #require(subviews(of: SelectableMarkdownTextView.self, in: body).first)
        let fitted = view.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude))
        let measured = AgentProseCache.size(
            markdown: text, width: width, pointSize: AgentTurnBodyView.defaultProsePointSize, lineSpacing: ReplySpacing.line,
            blockSpacing: ReplySpacing.block, listItemSpacing: ReplySpacing.listItem).height

        print("prose measurement: cache \(measured)pt, realised text view \(fitted.height)pt at \(width)pt wide")
        #expect(abs(ceil(fitted.height) - measured) <= 0.5, """
            the cache measured \(measured)pt but the realised text view needs \
            \(fitted.height)pt — the promise and the render would drift
            """)
    }

    /// An unchanged render is skipped, and the skip preserves a selection.
    ///
    /// Rebuilding the text on every refresh would collapse an active selection
    /// and re-parse the whole message — the cost that hung the SwiftUI surface.
    @Test func anUnchangedRenderIsSkippedAndKeepsSelection() throws {
        let body = AgentTurnBodyView()
        body.render(text: "first paragraph\n\nsecond paragraph")
        let view = try #require(subviews(of: SelectableMarkdownTextView.self, in: body).first)

        view.selectedRange = NSRange(location: 2, length: 5)

        body.render(text: "first paragraph\n\nsecond paragraph")
        #expect(view.selectedRange == NSRange(location: 2, length: 5), """
            re-rendering unchanged text collapsed the selection
            """)

        body.render(text: "different words")
        #expect(view.attributedText.string.contains("different words") == false, """
            the old text view kept showing after the text changed
            """)
        let rebuilt = try #require(subviews(of: SelectableMarkdownTextView.self, in: body).first)
        #expect(rebuilt.attributedText.string.contains("different words"))
    }

    /// A table is a real fixed-column UIKit grid whose promised height matches
    /// its realised height, while wide content scrolls at the screen edges.
    @Test func aTableUsesColumnsInlineMarkdownCopyAndExactHeight() async throws {
        let text = """
            before

            | Port | Condition | Detail |
            | :--- | :---: | ---: |
            | North entrance | **Open** | `status.ok` with a deliberately long explanation |
            | South entrance | Closed | waiting for clearance |

            after
            """
        let body = AgentTurnBodyView()
        body.render(text: text)
        let width: CGFloat = 240
        let promised = body.height(for: width)

        try await realise(body, width: width, height: promised)
        let table = try #require(
            subviews(of: AgentTableBlockScrollView.self, in: body).first,
            "the parsed table stayed inside the prose text view")
        let realised = body.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        #expect(abs(realised.height - promised) <= 0.5, """
            the table body promised \(promised)pt but realised at \(realised.height)pt
            """)

        let labels = subviews(of: UILabel.self, in: table)
        let port = try #require(labels.first { $0.attributedText?.string == "Port" })
        let north = try #require(labels.first { $0.attributedText?.string == "North entrance" })
        let condition = try #require(labels.first { $0.attributedText?.string == "Condition" })
        let open = try #require(labels.first { $0.attributedText?.string == "Open" })
        let status = try #require(labels.first {
            $0.attributedText?.string.contains("status.ok") == true
        })
        let frame = { (view: UIView) in view.convert(view.bounds, to: table) }
        #expect(abs(frame(port).minX - frame(north).minX) <= 0.5)
        #expect(abs(frame(condition).minX - frame(open).minX) <= 0.5)
        #expect(frame(port).maxX < frame(condition).minX)
        #expect(frame(port).maxY < frame(north).minY,
                "the first body row overlaps the header row")
        #expect(frame(north).minY - frame(port).minY >= 44,
                "table rows collapsed to paragraph-line spacing")
        let headerFont = try #require(
            port.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let openFont = try #require(
            open.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        #expect(headerFont.fontDescriptor.symbolicTraits.contains(.traitBold))
        #expect(headerFont.pointSize == openFont.pointSize)
        #expect(openFont.fontDescriptor.symbolicTraits.contains(.traitBold))
        let statusRange = (status.attributedText!.string as NSString).range(of: "status.ok")
        let statusFont = try #require(
            status.attributedText?.attribute(.font, at: statusRange.location, effectiveRange: nil)
                as? UIFont)
        #expect(MarkdownInlineCodeStyle.isMonospaced(statusFont))
        #expect(condition.textAlignment == .center)

        let scroller = try #require(subviews(of: UIScrollView.self, in: table).first)
        #expect(scroller.frame.minX < 0 && scroller.frame.width > table.bounds.width)
        #expect(scroller.contentSize.width + scroller.contentInset.left
            + scroller.contentInset.right > scroller.bounds.width)
        #expect(scroller.showsHorizontalScrollIndicator)

        let fittingBody = AgentTurnBodyView()
        fittingBody.render(text: "| Name | Value |\n| --- | --- |\n| Tide | 4m |")
        let fittingHeight = fittingBody.height(for: width)
        try await realise(fittingBody, width: width, height: fittingHeight)
        let fittingTable = try #require(
            subviews(of: AgentTableBlockScrollView.self, in: fittingBody).first)
        let fittingScroller = try #require(
            subviews(of: UIScrollView.self, in: fittingTable).first)
        #expect(fittingScroller.frame.minX == 0)
        #expect(fittingScroller.frame.width == fittingTable.bounds.width)
        #expect(fittingScroller.showsHorizontalScrollIndicator == false)

        let name = UIPasteboard.Name("io.cortexkit.alfonso.tests.agent-table.\(UUID().uuidString)")
        let pasteboard = try #require(UIPasteboard(name: name, create: true))
        defer { UIPasteboard.remove(withName: name) }
        table.copyDestination = TextCopyDestination(pasteboard: pasteboard)
        table.copyTable()
        #expect(pasteboard.string == MarkdownTableLayout.copiedText(
            header: ["Port", "Condition", "Detail"],
            rows: [
                ["North entrance", "**Open**", "`status.ok` with a deliberately long explanation"],
                ["South entrance", "Closed", "waiting for clearance"],
            ],
            alignments: [.leading, .center, .trailing]))
    }

    /// The height is answered before the view is on screen, and asking changes
    /// nothing.
    ///
    /// The transcript measures rows ahead of insertion, so the answer must come
    /// from a view that has never been laid out — and the asking must not move
    /// the view it asks about, which would be a measurement feeding its own
    /// layout.
    @Test func theHeightIsAnsweredBeforeRealisation() async throws {
        let body = AgentTurnBodyView()
        body.render(text: "A reply measured before it is drawn anywhere.")

        let promised = body.height(for: 340)
        #expect(promised > 0, "no height before realisation")
        #expect(body.frame == .zero, "asking for the height moved the view")

        try await realise(body, width: 340, height: promised)
        #expect(body.height(for: 340) == promised, """
            the height changed once the view was on screen
            """)
    }

    /// An inline code span in an assistant turn keeps its monospaced teal
    /// treatment once the text view is realised.
    ///
    /// The colour carries meaning: it is how a reader tells a symbol the agent
    /// is naming from ordinary prose around it.
    @Test func assistantInlineCodeUsesMonospacedTealAccent() async throws {
        let body = AgentTurnBodyView()
        body.render(text: "Call `session.read` before replying.")
        try await realise(body, width: 300, height: body.height(for: 300))

        let textView = try #require(
            subviews(of: SelectableMarkdownTextView.self, in: body).first,
            "the assistant turn rendered no selectable text")
        let attributed = try #require(textView.attributedText)
        let codeRange = (attributed.string as NSString).range(of: "session.read")
        let font = try #require(
            attributed.attribute(.font, at: codeRange.location, effectiveRange: nil) as? UIFont)
        let color = try #require(
            attributed.attribute(
                .foregroundColor, at: codeRange.location, effectiveRange: nil) as? UIColor)

        #expect(MarkdownInlineCodeStyle.isMonospaced(font))
        #expect(color == MarkdownInlineCodeStyle.assistantForegroundColor,
                "inline code lost the assistant accent when its text view was realised")
    }

    /// The measured height for a turn with a code block matches what the cell
    /// renders at the same width.
    ///
    /// The transcript chooses each row's height BEFORE insertion by fitting the
    /// very view the cell draws; self-sizing is off. If the realised cell
    /// wanted a different height, the row would draw over its neighbour — so
    /// the two measurements are asserted to agree.
    @Test func theRendererAndTheCellAgreeForATurnWithCode() {
        let message = AgentTranscriptMessage(
            ordinal: 7, role: "assistant",
            text: """
                intro line
                ```
                wide    code    line
                    indented line
                ```
                closing line
                """,
            blockSummaries: [], createdAtMs: 1_760_000_000_000)
        let entry = AlfonChatEntry.turn(message)
        let width: CGFloat = 340

        let measured = TranscriptRowView.height(entry: entry, width: width)
        #expect(measured > 0, "the row view measured no height for the turn")

        let cell = TranscriptRowCell(
            frame: CGRect(x: 0, y: 0, width: width, height: measured))
        cell.render(entry: entry) { _ in }
        cell.layoutIfNeeded()
        cell.layoutIfNeeded()
        let realised = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height))

        #expect(abs(realised.height - measured) <= 0.5, """
            the row view measured \(measured)pt but the realised cell wants \
            \(realised.height)pt at the same width — rows would overlap
            """)
    }

    /// The prose cache is keyed on the metrics as well as the words.
    ///
    /// Building the attributed form parses the whole message, so a render that
    /// would produce the same string is skipped — but the same words at a
    /// different size are a different string, and treating them as a hit would
    /// leave a reply drawn at the old size for the rest of the screen's life.
    @Test func theProseCacheKeyCoversMetricsAndNotOnlyWords() {
        func key(pointSize: CGFloat = 17, lineSpacing: CGFloat = 4, blockSpacing: CGFloat = 8)
            -> AgentProseCache.StringKey {
            AgentProseCache.StringKey(
                markdown: "hello **there**", pointSize: pointSize,
                lineSpacing: lineSpacing, blockSpacing: blockSpacing)
        }

        #expect(key() == key(), "identical input misses the cache, so every pass re-parses")
        #expect(key() != key(pointSize: 18), "a size change would keep the old rendering")
        #expect(key() != key(lineSpacing: 5), "a line-spacing change would keep the old rendering")
        #expect(key() != key(blockSpacing: 9), "a block-spacing change would keep the old rendering")
    }


    /// A drag that starts in a wide table's bleed strip scrolls the table.
    ///
    /// The strip exists so a clipped column runs to the screen edge instead of
    /// stopping at the text margin, which invites a finger exactly there. UIKit
    /// only hit-tests a subview after its parent claims the point, so a table
    /// that answered strictly from its own bounds would refuse the very touch
    /// its layout encourages — and a narrow table must NOT claim that strip,
    /// because there is nothing of it out there to drag.
    /// A cell that fits within the column limit draws on one line.
    ///
    /// Column widths used to come from a character count at a fixed width per
    /// character, which undershoots at the size chat draws, so a long
    /// identifier had no space to break at and split mid-word
    /// ("session.transcript_pag" / "e"). Measured here the way a row draws:
    /// the same inline rendering, the same font, one label per cell.
    @Test func aCellThatFitsTheColumnLimitDrawsOnOneLine() {
        let pointSize: CGFloat = 16
        let lineSpacing: CGFloat = 3
        let header = ["Operation", "Calls", "Verdict"]
        let rows = [
            ["session.transcript_page", "45,949", "**poll**"],
            ["agent.avatar_read", "1,204", "`read`"],
            ["ask.list_pending_for_user", "27,464", "poll"],
        ]
        let widths = AgentTableBlockScrollView.columnWidths(
            header: header, rows: rows, pointSize: pointSize, lineSpacing: lineSpacing)

        for (index, cells) in ([header] + rows).enumerated() {
            let font = UIFont.systemFont(
                ofSize: pointSize, weight: index == 0 ? .semibold : .regular)
            for (column, cell) in cells.enumerated() {
                let text = MarkdownAttributedText.inline(cell, font: font, lineSpacing: lineSpacing)
                let label = UILabel()
                label.numberOfLines = 0
                label.attributedText = text
                let oneLine = ceil(label.sizeThatFits(CGSize(
                    width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).height)
                let drawn = ceil(label.sizeThatFits(CGSize(
                    width: widths[column], height: .greatestFiniteMagnitude)).height)
                #expect(drawn == oneLine, """
                    "\(cell)" wraps inside its \(widths[column])pt column: \
                    \(drawn)pt tall where one line is \(oneLine)pt
                    """)
            }
        }
    }

    @Test func aWideTableClaimsTouchesInItsBleedStrip() async throws {
        func table(width: CGFloat, columns: Int) async throws -> AgentTableBlockScrollView {
            let header = (0..<columns).map { "Column number \($0)" }.joined(separator: " | ")
            let rule = Array(repeating: "---", count: columns).joined(separator: " | ")
            let row = (0..<columns).map { "value \($0)" }.joined(separator: " | ")
            let body = AgentTurnBodyView()
            body.render(text: "| \(header) |\n| \(rule) |\n| \(row) |")
            try await realise(body, width: width, height: body.height(for: width))
            return try #require(
                subviews(of: AgentTableBlockScrollView.self, in: body).first,
                "no table was rendered")
        }

        let bleed = AgentTableBlockScrollView.fullBleedInset
        // Two columns is the floor: a single-pipe line is not a table, so a
        // one-column fixture renders nothing and the narrow arm would assert
        // against a view that was never built.
        let wide = try await table(width: 200, columns: 6)
        let narrow = try await table(width: 400, columns: 2)

        let insideStrip = CGPoint(x: -bleed / 2, y: wide.bounds.midY)
        let beyondStrip = CGPoint(x: -bleed - 4, y: wide.bounds.midY)
        #expect(wide.point(inside: insideStrip, with: nil),
                "a wide table refused a touch in the strip its own layout reaches into")
        #expect(!wide.point(inside: beyondStrip, with: nil),
                "a wide table claimed a touch beyond anything it draws")
        #expect(!narrow.point(inside: CGPoint(x: -bleed / 2, y: narrow.bounds.midY), with: nil),
                "a narrow table claimed a strip it does not bleed into")
    }

    // MARK: Streaming

    private static func growing(_ text: String) -> TranscriptInFlightDisplay { TranscriptInFlightDisplay(text: text) }

    @Test func liveInlineSpansUseTheSameClosedTextForDrawingAndMeasurement() throws {
        let source = "The **tide gauge "
        let body = AgentTurnBodyView()
        body.render(text: source, trailingRetention: .transient)
        let prose = try #require(body.segmentViews.first as? SelectableMarkdownTextView)
        #expect(prose.attributedText.string == "The tide gauge ")
        let font = try #require(prose.attributedText.attribute(.font, at: 4, effectiveRange: nil) as? UIFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.traitBold))
        let promised = AgentTurnBodyView.height(for: source, width: 180, trailingRetention: .transient)
        body.frame = CGRect(x: 0, y: 0, width: 180, height: promised)
        body.layoutIfNeeded()
        let realised = body.systemLayoutSizeFitting(
            CGSize(width: 180, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(promised - realised) <= 1)
        let stored = AgentTurnBodyView()
        stored.render(text: source)
        let storedProse = try #require(stored.segmentViews.first as? SelectableMarkdownTextView)
        #expect(storedProse.attributedText.string.contains("**"), "the stored renderer must keep its existing treatment")
    }

    @Test func revealingMoreProseReusesTheGrowingTextViewButAChangedKindRebuilds() throws {
        let body = AgentTurnBodyView()
        body.render(text: "The first words", trailingRetention: .transient)
        let first = try #require(body.segmentViews.first as? SelectableMarkdownTextView)
        body.render(text: "The first words keep arriving.", trailingRetention: .transient)
        #expect(body.segmentViews.first === first)
        #expect(first.attributedText.string == "The first words keep arriving.")
        body.render(text: "```\nlet tide = 4.1\n```", trailingRetention: .transient)
        #expect(body.segmentViews.first is AgentCodeBlockScrollView)
        #expect(body.segmentViews.first !== first)
    }

    /// A streaming reply keeps the views of the segments that did not change.
    ///
    /// The live row renders the whole reply again on every producer tick, and
    /// only its end normally changes. Rebuilding every segment each time would
    /// re-measure and re-create every code block and table already drawn, several
    /// times a second, for as long as a long reply streams.
    @Test func aStreamingReplyKeepsTheViewsOfSegmentsThatDidNotChange() throws {
        let settled = """
            Opening paragraph.

            ```
            let tide = 4.1
            ```

            | Time | Level |
            | --- | --- |
            | 12:40 | 4.1 m |

            The reading
            """
        let body = AgentTurnBodyView()
        body.render(text: settled, trailingRetention: .transient)
        let before = body.segmentViews
        try #require(before.count == 4, "expected prose, code, table and prose segments")

        body.render(text: settled + " is steady", trailingRetention: .transient)
        let grown = body.segmentViews
        #expect(grown.count == 4)
        for index in 0..<3 {
            #expect(grown[index] === before[index], """
                segment \(index) was rebuilt although its source did not change
                """)
        }
        let tail = try #require(grown.last as? SelectableMarkdownTextView)
        #expect(tail.attributedText.string == "The reading is steady")

        // A new block after the growing text keeps everything before it too.
        body.render(
            text: settled + " is steady\n\n```\nprint(tide)", trailingRetention: .transient)
        let extended = body.segmentViews
        #expect(extended.count == 5)
        for index in 0..<4 where extended.count == 5 {
            #expect(extended[index] === grown[index], """
                segment \(index) was rebuilt when a later block began
                """)
        }

        // Whatever was reused, the result is what a fresh render draws.
        let fresh = AgentTurnBodyView()
        fresh.render(text: settled + " is steady\n\n```\nprint(tide)")
        #expect(extended.map { String(describing: type(of: $0)) }
                    == fresh.segmentViews.map { String(describing: type(of: $0)) })
        #expect(extended.compactMap { ($0 as? UITextView)?.text }
                    == fresh.segmentViews.compactMap { ($0 as? UITextView)?.text })
    }

    /// Measurements outlive one conversation's worth of messages.
    ///
    /// Swiping between agents builds one chat after another, and each measures
    /// every message it holds before drawing. When the caches held only a few
    /// hundred answers and were emptied whole at their limit, a few agents'
    /// chats emptied them, and every chat rebuilt later measured all its
    /// messages again on the main thread, which the reader saw as stutter.
    @Test func measurementsSurviveSeveralConversationsWorthOfMessages() {
        let width: CGFloat = 333
        let tag = UUID().uuidString
        let first = AgentProseCache.StringKey(
            markdown: "The first message \(tag)", pointSize: 16, lineSpacing: 2, blockSpacing: 8)
        _ = AgentProseCache.size(key: first, width: width)
        let before = AgentProseCache.retainedInsertions
        // Five agents' chats of a hundred messages each.
        for index in 0..<500 {
            _ = AgentProseCache.size(
                key: AgentProseCache.StringKey(
                    markdown: "Message \(index) \(tag)", pointSize: 16,
                    lineSpacing: 2, blockSpacing: 8),
                width: width)
        }
        #expect(AgentProseCache.retainedInsertions - before == 1000,
                "the measurements were not kept")
        #expect(AgentProseCache.isCached(first, width: width), """
            the first message's measurement was dropped after five conversations' \
            worth of others, so its chat measures everything again when it is rebuilt
            """)
    }

    /// The text still arriving is not kept in the shared prose caches.
    ///
    /// Every tick of a streaming reply is a new text that is never asked about
    /// again. Kept, a few hundred ticks would fill the caches, and at their limit
    /// they drop their older half, taking landed rows' measurements with them.
    @Test func streamingTextIsNotKeptInTheSharedProseCache() async throws {
        let words = (0..<16).map { " word\($0)" }
        let opening = "Streaming \(UUID().uuidString)"
        let body = AgentTurnBodyView()
        var thought = ChatFoldLine(id: "thought", style: .reasoning, title: opening)
        thought.growing = true
        let width: CGFloat = 340
        body.render(text: opening, trailingRetention: .transient)
        try await realise(body, width: width, height: 400)
        let before = AgentProseCache.retainedInsertions

        var shown = opening
        for word in words {
            shown += word
            body.render(text: shown, trailingRetention: .transient)
            body.layoutIfNeeded()
            _ = TranscriptInFlightRowView.height(Self.growing(shown), width: 390)
            thought.title = shown
            _ = TranscriptRowView.height(entry: .fold(thought), width: 390)
        }
        // A code block closes: the prose before it is settled now, and is kept.
        shown += "\n\n```\ncode\n```\n\nafter"
        body.render(text: shown, trailingRetention: .transient)
        _ = TranscriptInFlightRowView.height(Self.growing(shown), width: 390)

        let added = AgentProseCache.retainedInsertions - before
        print("streaming \(words.count + 1) ticks kept \(added) shared prose cache entries")
        #expect(added <= 2, """
            \(words.count + 1) streaming ticks added \(added) entries to the shared \
            prose caches; only the settled paragraph's string and size belong there
            """)
    }

    /// A table whose rows are still arriving is a table as soon as its header
    /// and separator are complete.
    @Test func aTableStreamsAsATableOnceItsSeparatorIsComplete() {
        let text = """
            Readings:
            | Time | Level |
            | --- | --- |
            | 12:40 | 4.1 m |
            | 18:55 | 0.6 m |
            """
        let separatorEnd = text.range(of: "| --- | --- |")!.upperBound
        var broken: [String] = []
        var cut = separatorEnd
        while true {
            let prefix = String(text[..<cut])
            let segments = AgentTurnSegment.split(prefix)
            let hasTable = segments.contains {
                if case let .table(header, _, _) = $0 { return header == ["Time", "Level"] }
                return false
            }
            let proseShowsTable = segments.contains {
                if case let .prose(markdown) = $0 { return markdown.contains("---") }
                return false
            }
            if !hasTable || proseShowsTable {
                broken.append(String(prefix.suffix(20)))
            }
            guard cut < text.endIndex else { break }
            cut = text.index(after: cut)
        }
        #expect(broken.isEmpty, """
            a table with a complete header and separator was not drawn as a table \
            at \(broken.count) cut(s): \(broken.prefix(6))
            """)
    }

    /// The live row is exactly as tall as the stored turn it becomes, and lays
    /// out every segment where the stored row does.
    @Test func theLiveRowIsAsTallAsTheStoredTurnItBecomes() async throws {
        let text = Self.streamingSample(paragraphs: 2)
        let message = AgentTranscriptMessage(
            ordinal: 9, role: "assistant", text: text,
            blockSummaries: [], createdAtMs: Int64(Date().timeIntervalSince1970 * 1_000))
        try #require(!message.isAbandoned(), "the fixture would carry a warning line")
        let width: CGFloat = 390

        let stored = TranscriptRowView.height(entry: .turn(message), width: width)
        let live = TranscriptInFlightRowView.height(Self.growing(text), width: width)
        #expect(live == stored, "the live row is \(live)pt, the stored turn \(stored)pt")

        let cell = TranscriptRowCell(frame: CGRect(x: 0, y: 0, width: width, height: stored))
        cell.render(entry: .turn(message)) { _ in }
        cell.layoutIfNeeded()
        cell.layoutIfNeeded()
        let storedBody = try #require(subviews(of: AgentTurnBodyView.self, in: cell).first)

        let row = TranscriptInFlightRowView()
        row.render(Self.growing(text))
        try await realise(row, width: width, height: live)
        row.layoutIfNeeded()
        let liveBody = try #require(subviews(of: AgentTurnBodyView.self, in: row).first)

        func close(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
                && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
        }
        let storedFrame = storedBody.convert(storedBody.bounds, to: cell)
        let liveFrame = liveBody.convert(liveBody.bounds, to: row)
        #expect(close(storedFrame, liveFrame), """
            the live reply is laid out at \(liveFrame), the stored one at \(storedFrame)
            """)
        let storedSegments = storedBody.segmentViews.map { $0.convert($0.bounds, to: storedBody) }
        let liveSegments = liveBody.segmentViews.map { $0.convert($0.bounds, to: liveBody) }
        #expect(storedSegments.count == liveSegments.count && storedSegments.count > 4)
        let moved = zip(storedSegments, liveSegments).enumerated()
            .filter { !close($0.element.0, $0.element.1) }
            .map { "segment \($0.offset): \($0.element.0) -> \($0.element.1)" }
        #expect(moved.isEmpty, "segments sit elsewhere in the live row: \(moved.prefix(4))")
    }

    /// What one producer tick costs for a long reply.
    ///
    /// Prints the time for a render and a height call of a reply of about
    /// 20 KB with code and a table: cold (nothing drawn or measured yet) and as a
    /// tick (the same reply grown by a few words). Asserts no time bound, since
    /// wall-clock time varies by machine; segment reuse is asserted by
    /// `aStreamingReplyKeepsTheViewsOfSegmentsThatDidNotChange`.
    @Test func aTickOfALongStreamingReplyIsCheap() async throws {
        let reply = Self.streamingSample(paragraphs: 42) + " \(UUID().uuidString)"
        let width: CGFloat = 390
        let clock = ContinuousClock()
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.attoseconds) / 1e15
                + Double(duration.components.seconds) * 1_000
        }

        // Cold: the reply's text has never been parsed or measured.
        let coldHeight = clock.measure {
            _ = TranscriptInFlightRowView.height(Self.growing(reply), width: width)
        }
        let body = AgentTurnBodyView()
        let coldRender = clock.measure {
            body.render(text: reply, trailingRetention: .transient)
        }
        try await realise(body, width: width - TranscriptRowView.horizontalPadding * 2, height: 2_000)
        let settledViews = body.segmentViews

        let grown = reply + " and the next few words"
        let tickRender = clock.measure {
            body.render(text: grown, trailingRetention: .transient)
        }
        let tickLayout = clock.measure { body.layoutIfNeeded() }
        let tickHeight = clock.measure {
            _ = TranscriptInFlightRowView.height(Self.growing(grown), width: width)
        }
        let repeatHeight = clock.measure {
            _ = TranscriptInFlightRowView.height(Self.growing(grown), width: width)
        }

        print(String(
            format: """
                streaming cost for a %d-byte reply in %d segments: cold render %.2f ms, \
                cold height %.2f ms; tick render %.2f ms, tick layout %.2f ms, \
                tick height %.2f ms, repeated height %.2f ms
                """,
            reply.utf8.count, settledViews.count,
            milliseconds(coldRender), milliseconds(coldHeight),
            milliseconds(tickRender), milliseconds(tickLayout),
            milliseconds(tickHeight), milliseconds(repeatHeight)))
        #expect(reply.utf8.count >= 20_000, "the sample is \(reply.utf8.count) bytes")
    }

    /// A reply shaped like a long agent answer: paragraphs with bold and inline
    /// code, a list, a fenced code block and a table, repeated.
    private static func streamingSample(paragraphs: Int) -> String {
        (0..<paragraphs).map { index in
            """
            ## Step \(index)

            The **tide gauge** at station \(index) reads from the harbour sensor, and the \
            value is written to `levels.csv` every ten minutes while the pilots are on duty.

            - High water at `12:40`, rising slowly
            - Low water at `18:55`, with a light westerly

            ```swift
            let gauge = TideGauge(station: "harbour-\(index)")
            let level = try await gauge.read()
            print(level.metres, level.trend)
            ```

            | Time | Level | Trend |
            | --- | ---: | :---: |
            | 12:40 | 4.1 m | rising |
            | 18:55 | 0.6 m | falling |

            """
        }.joined()
    }
}

@MainActor
extension AgentTurnBodyViewTests {
    @Test func liveMeasurementsMatchFreshLayoutAcrossMarkdownEditsAndWidths() {
        let markdown = """
            First **bold words**, `inline code`, emoji 🧭👨‍👩‍👧‍👦 and العربية.

            Another paragraph with a soft
            line break and [a link](https://example.com).

            ## A heading

            - A list item
            - A second item

            ```swift
            let tide = 4.1

            print(tide)
            ```

            Final words.
            """
        let characters = Array(markdown)
        var edits = stride(from: 1, through: characters.count, by: 7).map { String(characters.prefix($0)) }
        // Corrections, shorter baselines and a former paragraph becoming a
        // heading must invalidate any prefix whose text or attributes changed.
        edits += [markdown, "First paragraph\n\nSecond paragraph", "First paragraph\n---\n\nSecond paragraph",
                  "Replacement\n\nTail", "Replacement\n\nTa", "", markdown]
        let reference = SelectableMarkdownTextView()
        for width: CGFloat in [83.5, 171, 337.333, 640] {
            for reasoning in [true, false] {
                for edit in edits {
                    if edit.isEmpty {
                        // With no glyphs UIKit measures its current typing font,
                        // not a passage. The production height APIs return zero
                        // before asking the shared text measurer about empty input.
                        #expect(ReasoningBodyView.height(for: edit, width: width, retention: .transient) == 0)
                        #expect(AgentTurnBodyView.height(for: edit, width: width, trailingRetention: .transient) == 0)
                        continue
                    }
                    let closed = LiveRevealMarkdown.closingInlineSpans(in: edit)
                    let key = AgentProseCache.StringKey(
                        markdown: closed, pointSize: reasoning ? ReasoningBodyView.pointSize : 16,
                        lineSpacing: reasoning ? ReasoningBodyView.lineSpacing : ReplySpacing.line,
                        blockSpacing: reasoning ? ReasoningBodyView.blockSpacing : ReplySpacing.block,
                        listItemSpacing: reasoning ? nil : ReplySpacing.listItem)
                    reference.attributedText = MarkdownAttributedText.make(
                        from: closed, pointSize: key.pointSize, lineSpacing: key.lineSpacing,
                        blockSpacing: key.blockSpacing, listItemSpacing: key.listItemSpacing)
                    let full = reference.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
                    let live = AgentProseCache.size(key: key, width: width, retention: .transient)
                    #expect(live.height == ceil(full.height), "exact full layout: width=\(width), reasoning=\(reasoning), source=\(edit.debugDescription)")
                    // Stored rows measured while scrolling must not displace the
                    // live passage's separate layout state.
                    _ = AgentProseCache.size(
                        markdown: "A stored row \(edit.count)", width: width, pointSize: 16,
                        lineSpacing: ReplySpacing.line, blockSpacing: ReplySpacing.block)
                }
            }
        }
    }

    @Test func replyBaselinesMatchTheReferenceRhythm() async throws {
        let body = AgentTurnBodyView()
        body.render(text: ReplySpacingTestLayout.markdown)
        let width: CGFloat = 393
        try await realise(body, width: width, height: body.height(for: width))
        let prose = try #require(body.segmentViews.first as? SelectableMarkdownTextView)
        try ReplySpacingTestLayout.assertPitches(in: prose, width: width)
    }
}

@MainActor
enum ReplySpacingTestLayout {
    static let introduction = "A reply can contain a longer opening paragraph that wraps naturally across the column while keeping its lines comfortably spaced."
    static let wrappingItem = "A longer middle item wraps naturally onto several lines at this width, keeping its continuation aligned under the words rather than under the bullet."
    static let markdown = """
        \(introduction)

        From the screenshot:

        - First item
        - \(wrappingItem)
        - Last item

        ## Next steps

        The closing paragraph gives the reader a place to continue.
        """

    static func baselines(in view: SelectableMarkdownTextView, width: CGFloat) -> [[CGFloat]] {
        view.frame = CGRect(x: 0, y: 0, width: width, height: 2_000)
        view.layoutIfNeeded()
        let layout = view.layoutManager
        layout.ensureLayout(for: view.textContainer)
        let string = view.attributedText.string as NSString
        var paragraphs = [[CGFloat]](repeating: [], count: string.components(separatedBy: "\n").count)
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
            rect, _, _, range, _ in
            let character = layout.characterIndexForGlyph(at: range.location)
            let paragraph = string.substring(to: character).filter { $0 == "\n" }.count
            paragraphs[paragraph].append(rect.minY + layout.location(forGlyphAt: range.location).y)
        }
        return paragraphs
    }

    static func assertPitches(in view: SelectableMarkdownTextView, width: CGFloat) throws {
        let paragraphs = baselines(in: view, width: width)
        #expect(paragraphs.count == 7)
        guard paragraphs.count == 7 else { return }
        try #require(paragraphs.allSatisfy { !$0.isEmpty }, "every paragraph must have a laid-out baseline")
        #expect(paragraphs[0].count >= 2, "the opening paragraph must wrap")
        #expect(paragraphs[3].count >= 2, "the middle list item must wrap")
        let lines = paragraphs.flatMap { zip($0, $0.dropFirst()).map { $1 - $0 } }
        let items = [2, 3].map { paragraphs[$0 + 1][0] - paragraphs[$0].last! }
        let blocks = [0, 1, 4, 5].map { paragraphs[$0 + 1][0] - paragraphs[$0].last! }
        for pitch in lines { #expect(abs(pitch - 24.5) <= 0.3) }
        for pitch in items { #expect(abs(pitch - 28.7) <= 0.3) }
        for pitch in blocks { #expect(abs(pitch - 36.0) <= 0.3) }
        print("REPLY PITCHES line=\(lines) list=\(items) block=\(blocks)")
    }
}

@MainActor
extension AgentTurnBodyViewTests {
    @Test func exportsReplySpacingInLightAndDark() async throws {
        let text = """
            The reply is easier to read now.

            From the screenshot:

            - **Lines** have enough room to breathe, even when an item wraps onto another line in the reply.
            - **Lists** keep related ideas together.
            - **Paragraphs** have a clearer pause between them.
            - **Headings** introduce the next part without crowding it.

            The spacing follows the same rhythm throughout a reply. Longer paragraphs still feel connected as the words wrap across the column.

            The measured height is ready before the row appears, so the conversation stays steady while new replies arrive.
            """
        let directory = URL(fileURLWithPath: "/private/tmp/reply-spacing-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let body = AgentTurnBodyView()
            body.overrideUserInterfaceStyle = style
            body.backgroundColor = .systemBackground
            body.render(text: text)
            let height = body.height(for: 393)
            try await realise(body, width: 393, height: height)
            let prose = try #require(body.segmentViews.first as? SelectableMarkdownTextView)
            let paragraphs = ReplySpacingTestLayout.baselines(in: prose, width: 393)
            // Restore the promised frame after the baseline probe offers extra height.
            prose.frame.size.height = height
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let data = UIGraphicsImageRenderer(bounds: body.bounds, format: format).pngData { _ in
                body.drawHierarchy(in: body.bounds, afterScreenUpdates: true)
            }
            let url = directory.appendingPathComponent("reply-\(name).png")
            try data.write(to: url)
            let json = try JSONSerialization.data(withJSONObject: [
                "width": 393, "height": height, "baselines": paragraphs,
            ], options: [.prettyPrinted, .sortedKeys])
            try json.write(to: directory.appendingPathComponent("reply-\(name).json"))
            print("REPLY RENDER \(url.path) width=393 height=\(height) baselines=\(paragraphs)")
        }
    }
}

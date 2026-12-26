import Testing
import UIKit
@testable import Alfonso

@MainActor
struct KeyboardComposerTests {
    @Test func theFieldAndChromeAreScreenSiblings() {
        let field = ComposerTextField()
        let container = ScreenComposerContainer(field: field)

        #expect(field.superview != nil, "the field must live inside the bar the container owns")
        #expect(field.isDescendant(of: container), "the field escaped the screen-owned container")
        #expect(field.inputAccessoryView == nil, "the field can still move the bar into a keyboard window")

        // The chrome is rebuilt as state changes; a rebuild must never re-parent
        // the live field.
        let home = field.superview
        container.setLayout(
            editing: true, stacked: false, hasSendControl: true,
            hasAttachments: true)
        container.setChrome(
            attachOffered: true, attachEnabled: true, attachmentSources: .photos,
            hasSendControl: true, isSending: true,
            attachments: [StagedComposerAttachment(attachment: MessageAttachment(
                mime: "image/png", filename: "a.png", data: Data([1])))])
        container.setTextHeight(ComposerMetrics.lineHeight * 3)
        #expect(field.superview === home, "a chrome update re-parented the live field")
    }

    @Test func attachmentGlyphSharesTheJumpStyleWithoutShrinkingItsTapTarget() throws {
        let composerSource = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Chat/KeyboardAttachedComposer.swift"),
            encoding: .utf8)
        let chatSource = try AlfonChatSource.read()

        #expect(composerSource.contains(
            "ComposerControlStyle.floatingGlyph(\n            \"paperclip\""))
        // The jump button is built in one place for a chat and a room, from
        // the same floating glyph as the paperclip.
        #expect(composerSource.contains("floatingGlyph(\"arrow.down\", weight: .semibold)"))
        #expect(chatSource.contains("ComposerControlStyle.jumpToNewestButton("))
        #expect(ComposerControlStyle.floatingGlyphPointSize == 15)
        #expect(ComposerMetrics.attachControlDiameter == 44,
            "shrinking the paperclip also shrank its 44pt tap target")
    }

    @Test func attachmentCapabilitiesChooseOnlySupportedSources() {
        #expect(ComposerAttachmentSources(acceptedMimeTypes: []) == .none)
        #expect(ComposerAttachmentSources(acceptedMimeTypes: ["image/jpeg"]) == .photos)
        #expect(ComposerAttachmentSources(acceptedMimeTypes: ["application/pdf"]) == .files)
        #expect(ComposerAttachmentSources(
            acceptedMimeTypes: ["image/png", "text/plain"]) == .photosAndFiles)
    }

    @Test func attachingTheMenuDoesNotDisableOrResizeTheComposer() {
        let field = ComposerTextField()
        let container = ScreenComposerContainer(field: field)
        let height = container.requiredHeight

        container.setChrome(
            attachOffered: true, attachEnabled: true,
            attachmentSources: .photosAndFiles, hasSendControl: false,
            isSending: false, attachments: [])

        #expect(field.isUserInteractionEnabled)
        #expect(container.requiredHeight == height)
    }

    /// A long draft the reader has scrolled back through must stay where they
    /// put it when the screen refreshes.
    ///
    /// The screen re-assigns the field's font on every refresh. On a text view
    /// laid out in the bar, that write rewrites the text storage and scrolls to
    /// the caret — measured here as the offset jumping from 12 to the draft's
    /// end — so a draft longer than the field could never be read from the top.
    /// The bare field alone does not reproduce it; the field must be laid out
    /// by the container and be first responder, as it is on screen.
    @Test func reassigningTheSameFontKeepsTheReadersScrollPosition() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 900))
        let field = ComposerTextField()
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        let container = ScreenComposerContainer(field: field)
        container.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: window.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: window.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: window.bottomAnchor),
        ])
        window.isHidden = false
        field.text = (1...40).map { "line \($0)" }.joined(separator: "\n")
        container.setChrome(
            attachOffered: true, attachEnabled: true, attachmentSources: .photos,
            hasSendControl: true, isSending: false, attachments: [])
        container.setLayout(
            editing: true, stacked: false, hasSendControl: true, hasAttachments: false)
        container.setTextHeight(field.heightThatFits(width: 300))
        // Scroll-to-caret lands on a later runloop turn, so the loop is spun
        // before every read.
        func settle() {
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        settle()
        _ = field.becomeFirstResponder()
        field.selectedRange = NSRange(location: field.text.count, length: 0)
        settle()
        field.contentOffset = CGPoint(x: 0, y: 12)
        settle()
        #expect(field.contentOffset.y == 12, "the harness could not scroll the draft")

        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        settle()

        #expect(field.contentOffset.y == 12,
            "re-assigning the font moved the draft to \(field.contentOffset.y)")
    }

    /// The height fit measures at the width the field is actually laid out to.
    ///
    /// Without an attach control the capsule starts at the bar's margin and the
    /// field is wider by the control's diameter and gap. Measuring as if the
    /// control were present wraps a line earlier in the measurement than on
    /// screen, and the field grows by one blank line at the bottom of the draft.
    @Test func textLeadingOmitsTheAttachControlWhenNoneIsOffered() {
        let with = ComposerMetrics.textLeading(
            editing: true, stacked: false, attachOffered: true)
        let without = ComposerMetrics.textLeading(
            editing: true, stacked: false, attachOffered: false)
        #expect(with - without
            == ComposerMetrics.attachControlDiameter + ComposerMetrics.controlSpacing,
            "the leading inset must drop exactly the control and its gap")
    }

    /// On the home screen the agent's creature sits in the leading slot and is
    /// the composer's identity. It must stay on screen for a session that takes
    /// no attachments, with the text capsule starting after it. Hiding it with
    /// the paperclip let the capsule slide over the place the travelling
    /// creature lands.
    @Test func theCreatureStaysBesideTheCapsuleWhenNoAttachmentsAreOffered() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 900))
        let field = ComposerTextField()
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        let container = ScreenComposerContainer(field: field)
        container.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: window.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: window.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: window.bottomAnchor),
        ])
        window.isHidden = false
        container.setChrome(
            attachOffered: false, attachEnabled: false, attachmentSources: .none,
            hasSendControl: false, isSending: false, attachments: [])
        container.setLayout(
            editing: false, stacked: false, hasSendControl: false, hasAttachments: false)
        #expect(!container.showsLeadingControl, "a paperclip with nothing to attach should not show")

        let creature = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        container.setLeadingAvatar(creature)
        window.layoutIfNeeded()

        #expect(container.showsLeadingControl)
        let control = try #require(Self.buttons(in: container).first { $0.accessibilityLabel == "Fonso" })
        #expect(!control.isHidden, "the creature was hidden with the paperclip")
        let controlEdge = control.convert(control.bounds, to: window).maxX
        let fieldStart = field.convert(field.bounds, to: window).minX
        #expect(fieldStart > controlEdge, "the text capsule covers the creature")
        #expect(!control.isUserInteractionEnabled, "a creature with no attachments opens nothing")
    }

    /// A creature that can't attach anything says why when tapped, once the
    /// screen has said: one disabled line in a menu, instead of a tap that
    /// does nothing. A session that takes attachments offers Photos and
    /// Files, and with no reason given the creature stays inert.
    @Test func aCreatureThatCantAttachSaysWhy() throws {
        let field = ComposerTextField()
        let container = ScreenComposerContainer(field: field)
        let creature = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        container.setLeadingAvatar(creature)
        let reason = "ANTAUTH's chat doesn't take photos or files."
        container.setChrome(
            attachOffered: false, attachEnabled: true, attachmentSources: .none,
            attachUnavailableReason: reason,
            hasSendControl: false, isSending: false, attachments: [])
        let control = try #require(Self.buttons(in: container).first { $0.accessibilityLabel == "Fonso" })
        #expect(control.isUserInteractionEnabled, "a tap on the creature does nothing")
        #expect(control.showsMenuAsPrimaryAction, "a tap doesn't open the reason")
        let lines = control.menu?.children.compactMap { $0 as? UIAction } ?? []
        #expect(lines.map(\.title) == [reason], "the creature doesn't say why")
        #expect(lines.first?.attributes.contains(.disabled) == true, "the reason reads as a choice")

        container.setChrome(
            attachOffered: true, attachEnabled: true, attachmentSources: .photosAndFiles,
            hasSendControl: false, isSending: false, attachments: [])
        #expect(control.menu?.children.compactMap { ($0 as? UIAction)?.title } == ["Photos", "Files"],
                "a session that takes attachments lost its choice")

        container.setChrome(
            attachOffered: false, attachEnabled: true, attachmentSources: .none,
            hasSendControl: false, isSending: false, attachments: [])
        #expect(!control.isUserInteractionEnabled, "with no reason, the creature still took taps")
        #expect(control.menu == nil)
    }

    /// The chat names which reason holds, and says nothing before its first
    /// read tells it whether the conversation takes attachments.
    @Test func theChatNamesWhyItsCreatureCantAttach() {
        typealias Chat = AlfonChatViewController
        #expect(Chat.attachUnavailableReason(
            agentLabel: "ANTAUTH", conversationTakesAttachments: false,
            phoneMaySendAttachments: false, conversationIsKnown: true)
            == "ANTAUTH's chat doesn't take photos or files.")
        #expect(Chat.attachUnavailableReason(
            agentLabel: "ALF", conversationTakesAttachments: nil,
            phoneMaySendAttachments: false, conversationIsKnown: true)
            == "The computer can't tell yet whether ALF's chat takes photos or files.",
            "a chat the computer couldn't inspect was said to take nothing")
        #expect(Chat.attachUnavailableReason(
            agentLabel: "ALF", conversationTakesAttachments: true,
            phoneMaySendAttachments: false, conversationIsKnown: true)
            == "The computer doesn't let this phone send photos or files.")
        #expect(Chat.attachUnavailableReason(
            agentLabel: "ALF", conversationTakesAttachments: true,
            phoneMaySendAttachments: true, conversationIsKnown: true) == nil)
        #expect(Chat.attachUnavailableReason(
            agentLabel: "ALF", conversationTakesAttachments: false,
            phoneMaySendAttachments: false, conversationIsKnown: false) == nil,
            "the chat said no before it knew")
    }

    private static func buttons(in view: UIView) -> [UIButton] {
        view.subviews.flatMap { subview -> [UIButton] in
            if let button = subview as? UIButton { return [button] }
            return buttons(in: subview)
        }
    }

    @Test func theFieldGrowsThenScrolls() {
        let field = ComposerTextField()
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)

        field.text = "one line"
        let short = field.heightThatFits(width: 300)
        #expect(!field.isScrollEnabled, "a short draft should not scroll")

        field.text = String(repeating: "many more words to wrap ", count: 12)
        let uncapped = field.sizeThatFits(CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)).height
        #expect(uncapped > ComposerMetrics.lineHeight * CGFloat(ComposerMetrics.maximumLines))
        let long = field.heightThatFits(width: 300)

        #expect(long > short, "the field did not grow with the draft")
        #expect(long <= ComposerMetrics.lineHeight * CGFloat(ComposerMetrics.maximumLines) + 1, """
            the field grew past its line limit, so a long draft pushes the \
            conversation off the screen
            """)
        #expect(field.isScrollEnabled, """
            the field stopped growing without scrolling, so the end of a long \
            draft cannot be reached
            """)
    }
}

@MainActor
struct ComposerJumpControlTests {
    private func source() throws -> String {
        try AlfonChatSource.read()
    }

    @Test func inactiveJumpBandPassesTouchesThroughButActiveControlClaimsThem() {
        let band = ControlOnlyHitTestView(frame: CGRect(x: 0, y: 0, width: 390, height: 40))
        let button = UIButton(frame: CGRect(x: 178, y: 3, width: 34, height: 34))
        band.control = button
        band.addSubview(button)
        let buttonCenter = CGPoint(x: 195, y: 20)

        button.isUserInteractionEnabled = false
        #expect(band.hitTest(buttonCenter, with: nil) == nil, """
            the resting jump band claims the last transcript rows even though its \
            only control is inactive
            """)

        button.isUserInteractionEnabled = true
        #expect(band.hitTest(buttonCenter, with: nil) === button, """
            the visible jump control passes its own in-bounds tap through
            """)
        #expect(band.hitTest(CGPoint(x: 20, y: 20), with: nil) == nil, """
            empty space beside the active jump control claims a transcript tap
            """)
    }

    @Test func emptyComposerStackSpacingPassesTouchesThrough() {
        let stack = PassthroughStackView(frame: CGRect(x: 0, y: 0, width: 390, height: 100))
        #expect(stack.hitTest(CGPoint(x: 100, y: 50), with: nil) == nil, """
            the overlay stack itself claims spacing that contains no control
            """)
    }

    @Test func jumpVisibilityDoesNotChangeTranscriptClearance() throws {
        let source = try source()
        let overlap = try #require(source.range(of: "private var composerOverlap"))
        let banner = try #require(source.range(
            of: "private var composerBannerClearance", range: overlap.upperBound..<source.endIndex))
        let ordinaryClearance = source[overlap.lowerBound..<banner.lowerBound]
        let placeholder = try #require(
            source.range(of: "static func composerPlaceholder", range: banner.upperBound..<source.endIndex))
        let bannerClearance = source[banner.lowerBound..<placeholder.lowerBound]

        // Without a status banner the transcript still clears only the capsule,
        // leaving the floating jump band independent from message position.
        #expect(ordinaryClearance.contains("composerBandHeight"))
        #expect(ordinaryClearance.contains("composerBottomInset"))
        #expect(!ordinaryClearance.contains("jumpControlBandHeight"))
        // A banner sits below the jump band. The transcript clears the notice,
        // not the jump control, whether that floating control shows or not.
        #expect(!bannerClearance.contains("jumpControlBandHeight"))
        #expect(!bannerClearance.contains("isAwayFromNewest"))
        #expect(!bannerClearance.contains("jumpButton.alpha"))
    }

    @Test func jumpCancelsOldMovementBeforeAnimatingItsShortFinalMove() throws {
        let source = try source()
        let start = try #require(source.range(of: "func positionAtNewest(animated: Bool = false)"))
        let end = try #require(
            source.range(of: "func preserve(itemID:", range: start.upperBound..<source.endIndex))
        let body = source[start.lowerBound..<end.lowerBound]
        let cancellation = try #require(body.range(of: "isScrollEnabled = false"))
        let animation = try #require(body.range(of: "UIView.animate("))

        #expect(cancellation.lowerBound < animation.lowerBound,
            "the new movement competes with momentum that the jump was meant to supersede")
        #expect(body.contains("setContentOffset(contentOffset, animated: false)"))
        #expect(body.contains("setVerticalOffset(newestOffsetY)"),
            "the animated movement no longer corrects against the settled bottom edge")
        #expect(TranscriptCollectionMetrics.jumpAnimationDuration > 0)
        #expect(TranscriptCollectionMetrics.jumpAnimationDuration < 0.25)
    }
}

/// The chrome and the field agree about where the text sits.
///
/// This is the invariant the whole design rests on. Both are UIKit now, laid
/// out by one container, but the container positions them by ARITHMETIC from
/// the shared metrics — an earlier version had the chrome report where the
/// field belonged and moved it there, which is a loop (report, re-constrain,
/// lay out, report) that settles while nothing moves and drifts while anything
/// does. It shipped as a placeholder wandering out of its capsule mid-scroll.
@MainActor
struct ComposerMetricsTests {

    private func read(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path),
            encoding: .utf8)
    }

    /// The chrome takes every inset from the shared arithmetic.
    ///
    /// A literal here is how the two sides drift apart: the chrome moves, the
    /// field does not, and the text lands outside the capsule it belongs to.
    /// Read from the source because the chrome is a UIKit view body no test can
    /// evaluate.
    @Test func thechromePadsItselfFromTheSharedMetrics() throws {
        let source = try read("Alfonso/Chat/KeyboardAttachedComposer.swift")
        try #require(!source.isEmpty, "scanned nothing")

        for expected in [
            "ComposerMetrics.sideMargin(editing:",
            "ComposerMetrics.bottomGap",
            "ComposerMetrics.capsuleInset",
            "ComposerMetrics.rowHeight(",
        ] {
            #expect(source.contains(expected), """
                the composer's chrome does not use \(expected) — a padding \
                written as a literal drifts from the field's placement, and the \
                text ends up outside its capsule
                """)
        }
    }

    /// The text capsule always starts after the attachment control.
    @Test func textAlwaysClearsTheAttachmentControl() {
        let inline = ComposerMetrics.textLeading(editing: false, stacked: false, attachOffered: true)
        let stacked = ComposerMetrics.textLeading(editing: false, stacked: true, attachOffered: true)

        #expect(inline == stacked, "a stacked draft moved back over the attachment control")
        #expect(
            inline == ComposerMetrics.sideMargin(editing: false)
                + ComposerMetrics.attachControlDiameter + ComposerMetrics.controlSpacing
                + ComposerMetrics.capsuleInset,
            "the field does not begin at the detached capsule's inset")
    }

    /// The Add control and the capsule are one height at rest, and the control
    /// DERIVES that height from the capsule's own arithmetic rather than holding
    /// a constant of its own — a separate constant is how the two drifted apart
    /// before.
    @Test func theAttachControlMatchesTheRestingCapsule() {
        let capsule = ComposerMetrics.rowHeight(
            textHeight: ComposerMetrics.lineHeight, stacked: false)
            + ComposerMetrics.capsuleVerticalInset * 2

        #expect(ComposerMetrics.attachControlDiameter == capsule, """
            the Add control's diameter is not the capsule's resting height, so \
            the two can disagree again the moment either changes
            """)
        #expect(ComposerMetrics.attachControlDiameter == ComposerMetrics.restingCapsuleHeight)
    }

    /// The bar is narrower at rest than while writing.
    @Test func thebarWidensWhileWriting() {
        #expect(
            ComposerMetrics.sideMargin(editing: true)
                < ComposerMetrics.sideMargin(editing: false),
            "the bar does not widen while writing, so nothing changes on focus")
    }

    /// A single line of text is centred against the taller control beside it.
    ///
    /// Without the centring term the text sits at the bottom of a row sized by
    /// the buttons, which reads as the placeholder sitting low in the field.
    @Test func ashortDraftIsCentredAgainstTheControls() {
        let line = ComposerMetrics.lineHeight
        let bottom = ComposerMetrics.textBottom(
            textHeight: line, editing: false, stacked: false)
        let flush = ComposerMetrics.bottomGap
            + ComposerMetrics.capsuleVerticalInset

        #expect(bottom > flush, """
            a single line is placed flush with the row's bottom rather than \
            centred in it, so the text renders below the attach button
            """)
    }

    /// A draft taller than the controls keeps a single line's padding, and
    /// the capsule grows by exactly that padding, so the text stays centred
    /// inside its capsule rather than lifted out of it.
    @Test func atallDraftKeepsTheSingleLinePaddingInsideItsCapsule() {
        let tall = ComposerMetrics.controlWidth * 3
        let bottom = ComposerMetrics.textBottom(
            textHeight: tall, editing: false, stacked: false)
        let padded = ComposerMetrics.bottomGap
            + ComposerMetrics.capsuleVerticalInset + ComposerMetrics.textRowPadding

        #expect(bottom == padded, """
            a draft taller than the controls sits \(bottom)pt up, not a single \
            line's padding above the capsule's bottom
            """)
        let capsule = ComposerMetrics.rowHeight(textHeight: tall, stacked: false)
            + ComposerMetrics.capsuleVerticalInset * 2
        #expect(capsule == tall + (ComposerMetrics.capsuleVerticalInset
            + ComposerMetrics.textRowPadding) * 2,
            "the capsule did not grow by the text's padding, so the text is lifted out of it")
    }
}

/// What the empty field invites the reader to do.
///
/// The name comes from the fleet and has no length bound: an agent with no
/// registered name falls back to its session identifier, which is wider than the
/// field and pushed the placeholder past the capsule's edge.
@MainActor
struct ComposerPlaceholderTests {

    @Test func anameIsInvitedByName() {
        #expect(AlfonChatViewController.composerPlaceholder(for: "CALLO") == "Message CALLO")
    }

    /// A session identifier is dropped rather than truncated.
    ///
    /// Half an identifier tells the reader nothing the generic wording does not,
    /// and it costs the whole width of the field to say it.
    @Test func asessionIdentifierIsNotShown() {
        let identifier = "Board for ses_00000000000000000000000002"
        let placeholder = AlfonChatViewController.composerPlaceholder(for: identifier)

        #expect(placeholder == "Message", """
            a session identifier was rendered into the placeholder, which is \
            wider than the field it sits in
            """)
        #expect(!placeholder.contains("ses_"), "an identifier reached the field")
    }

    /// An empty name does not produce a dangling invitation.
    @Test func anemptyNameFallsBack() {
        #expect(AlfonChatViewController.composerPlaceholder(for: "   ") == "Message")
    }

    /// A room's title can be a whole sentence, and the capsule around the field
    /// cuts off anything drawn past its edge mid-letter. A placeholder wider
    /// than the field ends in an ellipsis inside it instead.
    @Test func aLongPlaceholderTruncatesInsideTheField() throws {
        let field = ComposerTextField()
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        field.frame = CGRect(x: 0, y: 0, width: 200, height: ComposerMetrics.lineHeight)
        field.placeholder = "Message Mode 3 runner contract, a title far wider than the field"
        field.refreshPlaceholder()
        field.layoutIfNeeded()

        let label = try #require(field.subviews.compactMap { $0 as? UILabel }.first)
        #expect(!label.isHidden, "setup: the placeholder isn't shown for an empty field")
        #expect(label.frame.width > 0)
        #expect(label.frame.minX >= -0.5)
        #expect(label.frame.maxX <= field.bounds.width + 0.5,
                "the placeholder ran \(label.frame.maxX - field.bounds.width) pt past the field")
    }
}

/// The text reaches the capsule's edge when nothing sits beside it.
///
/// The attach control is always present; the send control appears only once
/// there is something to send. Reserving space for the send control regardless
/// left a strip at the field's right-hand end belonging to nothing — a tap there
/// reached no view at all, so an empty field ignored taps on its own right side.
struct ComposerTrailingInsetTests {

    @Test func anemptyFieldReachesTheCapsuleEdge() {
        let withSend = ComposerMetrics.textTrailing(
            editing: false, stacked: false, hasSendControl: true)
        let without = ComposerMetrics.textTrailing(
            editing: false, stacked: false, hasSendControl: false)

        #expect(without < withSend, """
            the field stops short of the capsule even with no send control \
            beside it, so taps on that strip reach nothing
            """)
        #expect(
            without == ComposerMetrics.sideMargin(editing: false) + ComposerMetrics.capsuleInset,
            "the field does not reach the capsule's own inset")
    }

    /// The leading inset always allows for the attach control.
    @Test func theleadingInsetAlwaysClearsTheAttachControl() {
        let leading = ComposerMetrics.textLeading(editing: false, stacked: false, attachOffered: true)
        #expect(leading >= ComposerMetrics.attachControlDiameter, """
            the text starts before the attach control ends, so the placeholder \
            is drawn over it
            """)
    }

    /// Stacked, neither control is beside the text.
    @Test func stackedTextUsesTheFullCapsule() {
        let trailing = ComposerMetrics.textTrailing(
            editing: true, stacked: true, hasSendControl: true)
        #expect(
            trailing == ComposerMetrics.sideMargin(editing: true) + ComposerMetrics.capsuleInset,
            "stacked text is still leaving room for a control beside it")
    }
}

/// Which part of the capsule belongs to the text.
///
/// The capsule and the text are laid out by one container, but a tap near the
/// edges lands on the glass rather than the text: the glass responds and
/// nothing takes focus, which reads as a field that ignores taps on its own
/// edges. Taps in the text's region are redirected to it — but the controls
/// must be excluded, or tapping attach opens the keyboard instead of the
/// picker.
struct ComposerTextRegionTests {

    /// The capsule starts after the attachment control with an untappable gap.
    @Test func thecapsuleClearsTheAttachmentControl() {
        let leading = ComposerMetrics.textLeading(editing: false, stacked: false, attachOffered: true)
        let capsuleLeft = leading - ComposerMetrics.capsuleInset
        let attachmentRight = ComposerMetrics.sideMargin(editing: false)
            + ComposerMetrics.attachControlDiameter

        #expect(
            capsuleLeft - attachmentRight == ComposerMetrics.controlSpacing,
            "the attachment control touches or overlaps the text capsule")
    }

    /// With a draft, the send control is excluded too: the text stops one
    /// control spacing short of it.
    @Test func theregionExcludesTheSendControl() {
        let withSend = ComposerMetrics.textTrailing(
            editing: true, stacked: false, hasSendControl: true)
        let sendControlFromEdge = ComposerMetrics.sideMargin(editing: true)
            + ComposerMetrics.sendControlTrailingInset + ComposerMetrics.controlWidth

        #expect(withSend - sendControlFromEdge == ComposerMetrics.controlSpacing, """
            the text does not stop one control spacing short of the send control, \
            so tapping send could focus the field instead of sending
            """)
    }

    /// With no draft there is no send control, so the text reaches the edge.
    @Test func theregionReachesTheEdgeWithNoSendControl() {
        let trailing = ComposerMetrics.textTrailing(
            editing: false, stacked: false, hasSendControl: false)
        #expect(
            trailing == ComposerMetrics.sideMargin(editing: false)
                + ComposerMetrics.capsuleInset,
            "the empty field does not reach the capsule's inset")
    }
}

/// The conversation's clearance for the bar is COMPUTED, never measured.
///
/// An earlier version took the conversation's own bottom edge and subtracted the
/// bar's top from it. That reads as more precise and is a feedback loop: the
/// measurement feeds an inset applied to the very view being measured, so
/// insetting moves the edge, which changes the inset. It settles while the
/// geometry is still, and never settles during a screen transition — the back
/// gesture moves the frame every frame, so the app spins until iOS kills it.
/// Reported live at 98-100% CPU with an empty accessibility tree whenever the
/// conversation was scrolled away from its end.
struct ComposerClearanceTests {

    private func read(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path),
            encoding: .utf8)
    }

    /// The clearance is not derived from a measured frame.
    @Test func theclearanceIsNotMeasuredFromTheConversation() throws {
        let source = try AlfonChatSource.read()
        try #require(!source.isEmpty, "scanned nothing")

        #expect(!source.contains("conversationBottom"), """
            the conversation's own edge is being measured to size the inset \
            applied to it, which is a layout loop: insetting moves the edge that \
            decides the inset
            """)
        #expect(source.contains("composerBandHeight"), """
            clearance no longer derives from the bar's own content-derived height
            """)
        #expect(source.contains("composerBottomInset"), """
            clearance no longer includes where the bar stands above the page's bottom
            """)
        #expect(!source.contains("KeyboardOcclusion()"), """
            the conversation still owns a second keyboard observer
            """)
    }

    /// The bar reports a height that follows from the draft, not from layout.
    ///
    /// This is what makes the clearance safe to consume: nothing downstream of
    /// the reported height can change it.
    @Test func thereportedHeightFollowsFromTheDraft() {
        let oneLine = ComposerMetrics.capsuleBandHeight(
            textHeight: ComposerMetrics.lineHeight, editing: false, stacked: false)
        let threeLines = ComposerMetrics.capsuleBandHeight(
            textHeight: ComposerMetrics.lineHeight * 3, editing: false, stacked: false)
        let fourLines = ComposerMetrics.capsuleBandHeight(
            textHeight: ComposerMetrics.lineHeight * 4, editing: false, stacked: false)

        #expect(threeLines > oneLine, "the reported height ignores the draft")
        // Compared BETWEEN TALL DRAFTS. A single line is shorter than the control
        // beside it, so that row is as tall as the control and adding the second
        // line costs less than a line — correct, and not the property under test.
        #expect(
            fourLines - threeLines == ComposerMetrics.lineHeight,
            "the height does not track the text exactly, so it is not a pure function of it")
    }

    /// Where the bar stands, keyboard or none, is the only bottom inset the
    /// clearance takes: the keyboard's overlap while one is up, the home
    /// indicator's inset while none is. Both come from the page's keyboard
    /// layout guide, never from a keyboard notification's destination frame.
    @Test func clearanceTakesWhereTheBarStands() throws {
        let source = try AlfonChatSource.read()
        let inset = try #require(source.range(of: "private var composerBottomInset"))
        let overlap = try #require(
            source.range(of: "private var composerOverlap", range: inset.upperBound..<source.endIndex))
        let body = source[inset.lowerBound..<overlap.lowerBound]

        #expect(body.contains("keyboardBottomInset"), "the visible keyboard can cover the composer")
        #expect(!body.contains("keyboardEndFrame"), """
            the transcript jumps directly to the keyboard notification's destination
            """)
    }

    /// Read from source because the wiring lives in the screen and can only be
    /// driven by a real keyboard moving the guide, which a unit test cannot
    /// raise. The page's layout pass places the bar on the guide, and the same
    /// pass reads the guide into the clearance, so the transcript keeps clear
    /// of the bar frame for frame through the keyboard's animation and a drag.
    @Test func thePagesLayoutPassReadsTheGuideIntoTheClearance() throws {
        let screen = try AlfonChatSource.read()
        let update = try #require(screen.range(of: "private func updateKeyboardInset() {"))
        let body = screen[update.upperBound...].prefix(600)
        #expect(body.contains("ComposerPagePlacement.bottomInset(of: view)"), """
            the clearance isn't read from the page's keyboard layout guide
            """)
        #expect(body.contains("keyboardBottomInset = inset\n        _ = collectionController.updateInsets(") &&
                body.contains("bottomInset: transcriptBottomInset)"), """
            a new place for the bar must update the clearance without rebuilding the transcript
            """)
        let layout = try #require(screen.range(of: "override func viewDidLayoutSubviews() {"))
        #expect(screen[layout.upperBound...].prefix(600).contains("updateKeyboardInset()"), """
            the page's layout pass doesn't read where it placed the bar
            """)
    }

    /// The banner promises the height UIKit realizes at its actual drawing width.
    @MainActor
    @Test func amultilineBannerRealizesItsPromisedHeightAtTheDrawnWidth() {
        let width: CGFloat = 320
        let host = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 600))
        let banner = ComposerBannerView()
        banner.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: host.topAnchor),
            banner.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        host.layoutIfNeeded()

        let error = "The computer refused this message because its text or attachments could not "
            + "be accepted. Review the message and attached files, then try sending it again."
        banner.configure(sendError: error, width: banner.bounds.width)
        host.layoutIfNeeded()

        let fitted = banner.systemLayoutSizeFitting(
            CGSize(width: banner.bounds.width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        #expect(banner.bounds.width == width)
        #expect(banner.requiredHeight == ComposerBannerView.height(
            sendError: error, width: banner.bounds.width))
        #expect(fitted.height == banner.requiredHeight)
        #expect(banner.requiredHeight > UIFont.preferredFont(forTextStyle: .caption1).lineHeight * 2)
    }

    @MainActor
    @Test func aNeutralNoticeKeepsTheErrorPillButUsesQuietInkInBothThemes() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let banner = ComposerBannerView()
            banner.overrideUserInterfaceStyle = style
            let message = "This Fonso can't be stopped from the phone."
            let traits = UITraitCollection(userInterfaceStyle: style)
            banner.configure(sendError: message, width: 320)
            let card = try #require(banner.subviews.first)
            let label = try #require(card.subviews.compactMap { $0 as? UILabel }.first)
            let height = banner.requiredHeight
            #expect(label.textColor.resolvedColor(with: traits) == UIColor.orange.resolvedColor(with: traits))
            banner.configure(sendError: message, width: 320, tone: .neutral)
            #expect(label.text == message)
            #expect(label.textColor.resolvedColor(with: traits)
                == AgentPagePalette.UIColors.inkSoft.resolvedColor(with: traits))
            #expect(banner.requiredHeight == height)
            #expect(banner.subviews.first === card)
            banner.configure(sendError: message, width: 320)
            #expect(label.textColor.resolvedColor(with: traits) == UIColor.orange.resolvedColor(with: traits))
        }
    }

    /// Proves the scan above read the files it names.
    ///
    /// A test that searches source has a silent failure mode: if a path stops
    /// resolving, every search runs over an empty string and every expectation
    /// about what is ABSENT passes. Anchoring on text that must exist means a
    /// moved or renamed file fails here loudly instead of quietly excusing the
    /// checks that matter.
    @Test func theSourceScanReachesThePagePlacementAndChatScreen() throws {
        let keyboard = try read("Alfonso/Chat/KeyboardAttachedComposer.swift")
        let screen = try AlfonChatSource.read()

        #expect(keyboard.contains("enum ComposerPagePlacement"))
        #expect(screen.contains("final class AlfonChatViewController"))
        #expect(screen.contains("private func updateKeyboardInset()"))
    }
}

/// Deciding whether Paste applies reads the pasteboard's types, never its data.
///
/// The check runs whenever the edit menu is consulted, including a tap on a field
/// that already has focus. Reading item contents there fetches another app's data
/// and makes the system report a paste the reader never made. No test double can
/// observe that access, because UIPasteboard offers no hook for it, so the rule
/// is held by reading the source of the one function the menu calls.
struct PasteOfferReadsTypesOnlyTests {
    @MainActor @Test func creatingTheComposerDoesNotOpenThePasteboard() throws {
        let name = UIPasteboard.Name("io.cortexkit.alfonso.tests.cold-composer.\(UUID())")
        let privateBoard = try #require(UIPasteboard(name: name, create: true))
        defer { UIPasteboard.remove(withName: name) }
        var opens = 0
        let field = ComposerTextField(loadPasteboard: { opens += 1; return privateBoard })
        #expect(opens == 0, "mounting a hidden chat opened the pasteboard")
        _ = field.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil)
        _ = field.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil)
        #expect(opens == 1, "paste offers should use the same connection")
    }

    @Test func thePasteOfferNeverLoadsPasteboardContents() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Chat/KeyboardAttachedComposer.swift"),
            encoding: .utf8)
        let start = try #require(source.range(
            of: "private func pasteboardImageItem() -> (index: Int, type: UTType)? {"),
            "the paste-offer function moved; re-point this fence at it")
        let end = try #require(source.range(of: "\n    }\n", range: start.upperBound..<source.endIndex))
        let body = source[start.upperBound..<end.lowerBound]

        #expect(body.contains("forItemSet:") && body.contains("pasteboard.types("),
            "the paste offer no longer decides from the items' types")
        // Named as pasteboard reads so the image TYPE filter, which mentions
        // `.image`, is not mistaken for a read of image contents.
        for contentRead in [
            "pasteboard.items", "pasteboard.data(", "pasteboard.image",
            "pasteboard.string", "pasteboard.url", "itemProviders",
        ] {
            #expect(!body.contains(contentRead),
                "the paste offer reads pasteboard contents via \(contentRead)")
        }
    }
}

struct ComposerSelectionHandoverTests {
    @Test func selectableTranscriptTextDoesNotRehostTheComposer() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Chat/AgentTurnBodyView.swift"),
            encoding: .utf8)

        #expect(!source.contains("inputAccessoryView"), "selection can move the bar into the keyboard window")
        #expect(!source.contains("ComposerAccessory"), "selectable prose still carries accessory plumbing")
    }
}

@MainActor
struct ChatCompositionCacheTests {
    @Test func compositionSurvivesAConversationRemount() {
        let session = UUID().uuidString
        let attachment = MessageAttachment(
            mime: "image/png", filename: "evidence.png", data: Data([1, 2, 3]))
        let cache = ChatCompositionCache.shared
        cache.setDraft("unfinished", for: session)
        cache.setAttachments([attachment], for: session)

        let restored = cache.composition(for: session)
        #expect(restored.draft == "unfinished")
        #expect(restored.attachments == [attachment])

        cache.removeComposition(for: session)
    }
}

/// The area that behaves as the text is grown from the field, not recomputed.
///
/// An earlier version rebuilt the capsule's geometry from the same metrics the
/// layout uses, which is a second model of one thing. When a draft grew long
/// enough to move the controls onto their own row the layout moved and the copy
/// did not, so a stale area covered both controls and swallowed every tap on
/// them — the send button became untappable exactly when there was something to
/// send.
struct ComposerTapReachTests {

    private func source() throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Chat/KeyboardAttachedComposer.swift"),
            encoding: .utf8)
    }

    /// The reach comes from the field's own frame.
    @Test func thereachIsGrownFromTheField() throws {
        let text = try source()
        let start = try #require(
            text.range(of: "private var textReach: CGRect {"), "the tap reach is gone")
        let end = try #require(text.range(of: "\n    }", range: start.upperBound..<text.endIndex))
        let body = text[start.upperBound..<end.lowerBound]

        #expect(body.contains("field.convert(field.bounds"), """
            the tap reach is not derived from the field's frame, so it is a \
            second model of the layout and will drift out of step with it
            """)
        #expect(!body.contains("sideMargin("), """
            the tap reach rebuilds the bar's own geometry rather than growing \
            the field's frame, which is the second model that drifted before
            """)
        #expect(!body.contains("attachControlDiameter"), """
            the tap reach places itself from the attach control's size, so it \
            describes where the field was rather than where it is
            """)
    }

    /// It does not rebuild the capsule from layout constants.
    @Test func thereachDoesNotRebuildTheLayout() throws {
        let text = try source()
        let reach = try #require(
            text.range(of: "private var textReach: CGRect {").map { range in
                String(text[range.upperBound...].prefix(400))
            })

        for constant in ["sideMargin", "jumpControlBandHeight", "bottomGap", "controlWidth"] {
            #expect(!reach.contains(constant), """
                the tap reach recomputes \(constant), which is how it drifted from \
                the layout and swallowed the controls
                """)
        }
    }
}

/// Staged files are part of the bar's height.
///
/// The field and chrome share content-derived arithmetic, so a staged-file row
/// must be included in the same exact height before the screen positions the bar.
@MainActor
struct ComposerAttachmentHeightTests {

    private var line: CGFloat { ComposerMetrics.lineHeight }

    /// The bar grows by exactly the staged-file row.
    @Test func thebarGrowsByTheAttachmentRow() {
        let without = ComposerMetrics.capsuleBandHeight(
            textHeight: line, editing: true, stacked: true, hasAttachments: false)
        let with = ComposerMetrics.capsuleBandHeight(
            textHeight: line, editing: true, stacked: true, hasAttachments: true)

        #expect(with - without == ComposerMetrics.attachmentRowHeight, """
            the bar does not account for the staged-file row, so the chrome grows \
            by more than the height the text field is positioned against
            """)
    }

    /// The capsule band grows with it, since the row is drawn inside the capsule.
    @Test func thecapsuleBandGrowsToo() {
        let without = ComposerMetrics.capsuleBandHeight(
            textHeight: line, editing: true, stacked: true, hasAttachments: false)
        let with = ComposerMetrics.capsuleBandHeight(
            textHeight: line, editing: true, stacked: true, hasAttachments: true)

        #expect(with > without, """
            the capsule does not grow for staged files, so the row is drawn \
            outside the shape that is supposed to contain it
            """)
    }

    /// The row's height matches what the tray actually occupies.
    ///
    /// Derived rather than guessed: a 28pt chip in 6pt of vertical padding, with
    /// the 6pt stack spacing above it.
    @Test func therowHeightMatchesTheTray() {
        let chip: CGFloat = 28, padding: CGFloat = 6, spacing: CGFloat = 6
        #expect(ComposerMetrics.attachmentRowHeight == chip + padding * 2 + spacing, """
            the reserved row no longer matches the tray it reserves space for
            """)
    }

    /// Nothing changes when there are no staged files.
    @Test func nothingChangesWithoutAttachments() {
        #expect(
            ComposerMetrics.capsuleBandHeight(textHeight: line, editing: false, stacked: false)
                == ComposerMetrics.capsuleBandHeight(
                    textHeight: line, editing: false, stacked: false, hasAttachments: false),
            "the default disagrees with an explicit absence")
    }
}

/// One conversation screen with a composer, in its own window.
@MainActor
struct ComposerScreenFixture {
    let window: UIWindow
    let controller: AlfonChatViewController

    actor NeverRepliesClient: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try await Task.sleep(for: .seconds(3_600))
            return Data()
        }

        /// A watch that opens and never says a word.
        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch { ScriptedWatch() }

        func isOperationAvailable(_ method: String) async -> Bool { true }
    }

    private actor SilentSender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(
            _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
        ) async throws -> EnqueueMessageOutcome { .delivered }
    }

    init() throws {
        controller = AlfonChatViewController(
            agentLabel: "Test agent", session: "ses_accessory_\(UUID().uuidString)",
            sender: SilentSender(), client: NeverRepliesClient(),
            harness: ConversationHarness.chat, levelWiring: .fixture(),
            store: SentMessageStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)),
            copies: ChatListCopies(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)))
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "no window scene to attach the fixture to")
        window = UIWindow(windowScene: scene)
        // The whole screen, as the app's own window is: the bar stands on the
        // page's keyboard layout guide, which rests on the screen's home
        // indicator inset. A fixed iPhone-sized window matched only that one
        // simulator and failed on a larger one.
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        window.layoutIfNeeded()
    }

    func finish() {
        controller.viewWillDisappear(false)
        window.isHidden = true
        window.rootViewController = nil
    }

    static func descendant<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let match = descendant(of: type, in: child) { return match }
        }
        return nil
    }
}

extension AlfonChatViewController {
    /// Where a test looks for the composer's views: the bar stands in the
    /// screen's own page.
    var composerSearchRoot: UIView { view }
}

@MainActor
struct ScreenComposerHierarchyTests {
    @Test func stateOwnedAttachmentRowsHaveExactHeight() {
        let field = ComposerTextField()
        let container = ScreenComposerContainer(field: field)
        container.setLayout(
            editing: false,
            stacked: true,
            hasSendControl: true,
            hasAttachments: false)
        let stacked = container.requiredHeight

        container.setLayout(
            editing: false,
            stacked: true,
            hasSendControl: true,
            hasAttachments: true)

        #expect(container.requiredHeight - stacked == ComposerMetrics.attachmentRowHeight)
    }
}


struct ComposerInvariantSourceTests {
    @Test func composerHeightUpdatesAreReentrancyGuarded() throws {
        let source = try AlfonChatSource.read()
        #expect(source.contains("guard let self, !isUpdatingHeight"))
        #expect(source.contains("isUpdatingHeight = true"))
        #expect(source.contains("isUpdatingHeight = false"))
    }

    /// The system carries the keyboard and the bar down a drag; nothing in
    /// this app may compete for it. Read from source because the setting only
    /// matters with a real keyboard, which a unit test cannot raise.
    @Test func theSystemCarriesTheKeyboardOnEveryOS() throws {
        let source = try AlfonChatSource.read()
        #expect(source.contains("collectionView.keyboardDismissMode = .interactive"))
        #expect(!source.contains("keyboardDismissMode = .none"),
            "some OS still has the system's interactive dismissal turned off")
        #expect(!source.contains("UIPanGestureRecognizer(target"),
            "the screen installs a pan of its own again, a second decider for one drag")
    }

    /// No private window lookup remains: the bar stands on the page's
    /// keyboard layout guide, so nothing needs to find the keyboard's own
    /// view or window.
    @Test func noPrivateKeyboardLookupRemains() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Chat/KeyboardAttachedComposer.swift"),
            encoding: .utf8)
        #expect(source.contains("enum ComposerPagePlacement"), "scanned the wrong file")
        #expect(!source.contains("UIRemoteKeyboardWindow"))
        #expect(!source.contains("NSSelectorFromString"))
    }
}

/// The send control sits in the capsule's rounded end, concentric with it: as
/// far from the capsule's trailing edge as from its bottom. Its corners are
/// already shaped for that. The wider side inset that gives the text room
/// would push it off-centre in the end it rounds into.
@MainActor
struct ComposerSendControlPlacementTests {
    @Test func theSendControlIsAsFarFromTheTrailingEdgeAsFromTheBottom() throws {
        let field = ComposerTextField()
        let container = ScreenComposerContainer(field: field)
        container.setChrome(
            attachOffered: true, attachEnabled: true, attachmentSources: .photos,
            hasSendControl: true, isSending: false, attachments: [])
        for editing in [true, false] {
            container.setLayout(
                editing: editing, stacked: false, hasSendControl: true, hasAttachments: false)
            container.frame = CGRect(x: 0, y: 0, width: 390, height: container.requiredHeight)
            container.layoutIfNeeded()

            let send = try #require(Self.descendant(identifiedBy: "message-composer-send", in: container))
            let capsule = try #require(send.superview)
            let trailing = capsule.bounds.maxX - send.frame.maxX
            let bottom = capsule.bounds.maxY - send.frame.maxY
            #expect(abs(trailing - bottom) < 0.5, """
                the send control is \(trailing) pt from the capsule's trailing edge but \
                \(bottom) pt from its bottom, so it sits off-centre in the rounded end
                """)
        }
    }

    private static func descendant(identifiedBy identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for child in view.subviews {
            if let found = descendant(identifiedBy: identifier, in: child) { return found }
        }
        return nil
    }
}

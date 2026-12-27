import UIKit
import UniformTypeIdentifiers

/// One glyph treatment keeps the two floating composer controls from drifting apart.
enum ComposerControlStyle {
    static let floatingGlyphPointSize: CGFloat = 15

    static func floatingGlyph(
        _ systemName: String,
        weight: UIImage.SymbolWeight
    ) -> UIImage? {
        UIImage(
            systemName: systemName,
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: floatingGlyphPointSize, weight: weight))?
            .withTintColor(.label, renderingMode: .alwaysOriginal)
    }

    /// The round glass button's diameter.
    static let jumpButtonDiameter: CGFloat = 34

    /// The round glass button that takes a transcript to its newest entry,
    /// shared by a chat and a room so the two look and behave alike. It starts
    /// out of sight; `setJumpButton(_:shown:)` brings it in.
    @MainActor
    static func jumpToNewestButton(accessibilityLabel: String) -> UIButton {
        var configuration = UIButton.Configuration.glass()
        configuration.image = floatingGlyph("arrow.down", weight: .semibold)
        configuration.contentInsets = .zero
        configuration.background.cornerRadius = jumpButtonDiameter / 2
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityIdentifier = "jump-to-newest"
        button.alpha = 0
        button.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        button.isUserInteractionEnabled = false
        return button
    }

    /// Shows or hides a jump-to-newest button the way both transcripts do: a
    /// quick fade and grow. Once fully hidden it leaves the hit-test and
    /// accessibility trees too, so a reader navigating by voice isn't offered
    /// a control that isn't on screen.
    @MainActor
    static func setJumpButton(_ button: UIButton, shown: Bool) {
        button.isUserInteractionEnabled = shown
        if shown { button.isHidden = false }
        UIView.animate(
            withDuration: 0.2, delay: 0,
            options: [.curveEaseInOut, .allowUserInteraction]
        ) {
            button.alpha = shown ? 1 : 0
            button.transform = shown ? .identity : CGAffineTransform(scaleX: 0.5, y: 0.5)
        } completion: { finished in
            if finished, !shown { button.isHidden = true }
        }
    }
}

enum ComposerAttachmentSource: Equatable {
    case photos
    case files
}

enum ComposerAttachmentSources: Equatable {
    case none
    case photos
    case files
    case photosAndFiles

    init(acceptedMimeTypes: [String], allowsProjectFiles: Bool = false) {
        if allowsProjectFiles { self = .photosAndFiles; return }
        let acceptsPhotos = acceptedMimeTypes.contains {
            $0 == "image/png" || $0 == "image/jpeg"
        }
        let acceptsFiles = !AttachmentPolicy.documentTypes(
            acceptedBy: acceptedMimeTypes).isEmpty
        switch (acceptsPhotos, acceptsFiles) {
        case (true, true): self = .photosAndFiles
        case (true, false): self = .photos
        case (false, true): self = .files
        case (false, false): self = .none
        }
    }
}

/// Which kind of staged row the capsule holds above its text.
///
/// Decided from the staged items alone, so the screen and the bar reach the
/// same answer without either measuring the other. Any photo makes it a photo
/// row: a photo's thumbnail is the tallest thing the row can hold, and file
/// chips sharing the row sit centred beside it.
enum ComposerAttachmentRow: Equatable {
    case none
    case files
    case photos

    init(_ attachments: [StagedComposerAttachment]) {
        if attachments.isEmpty {
            self = .none
        } else if attachments.contains(where: \.isMediaTile) {
            self = .photos
        } else {
            self = .files
        }
    }
}

/// Where the text sits inside the bar.
///
/// The chrome and the field must agree about this. They are now laid out by
/// one UIKit container, but the container positions each piece from THIS
/// arithmetic rather than from the others' laid-out frames: deriving one from
/// the other by measurement is a loop — report a frame, re-constrain, lay out,
/// report again — which settles while nothing moves and drifts while anything
/// does.
///
/// So every part reads the SAME arithmetic, and the field's placement is a pure
/// function of the two states the bar can be in. Every number the chrome pads
/// by appears here, and nowhere else.
enum ComposerMetrics {
    /// Outside the capsule, at rest and while writing.
    ///
    /// Narrow while resting so the bar reads as floating over the conversation;
    /// wide while writing, when the draft is what matters.
    static let restingSideMargin: CGFloat = 38
    static let editingSideMargin: CGFloat = 10
    /// Inside the capsule, between its side edge and its contents.
    static let capsuleInset: CGFloat = 16
    /// The send control's corner radius, concentric with the capsule around it.
    ///
    /// Concentric means the two share a centre of curvature: the inner radius is
    /// the outer one less the distance between their edges. Capped at half the
    /// control, which is where a rounded rectangle becomes a circle.
    static var sendControlCornerRadius: CGFloat {
        min(controlWidth / 2, max(0, capsuleCornerRadius - capsuleVerticalInset))
    }

    /// The capsule's corner radius at rest.
    static var capsuleCornerRadius: CGFloat {
        min(capsuleMaximumCornerRadius, restingCapsuleHeight / 2)
    }

    /// The corner radius of every card that floats just above a message bar:
    /// the command suggestions and cards, the names to mention, and a room's
    /// Urgent switch and share card. One radius, so the cards read as one
    /// family standing over the bar.
    static let floatingCardCornerRadius: CGFloat = capsuleMaximumCornerRadius - 4

    /// The most the capsule's corners may round.
    ///
    /// Below twice this the capsule is a stadium; above it the corners hold this
    /// radius and flat sides appear. That is the reference behaviour, and the
    /// send control's corners are concentric with whatever it produces.
    static let capsuleMaximumCornerRadius: CGFloat = 24

    /// Inside the capsule, above and below its contents.
    ///
    /// Separate from the horizontal inset because the two axes are not the same
    /// problem: the sides want breathing room around the text, while the top and
    /// bottom only have to clear the tallest thing in the row — which is already
    /// a full control. Charging the horizontal figure vertically made the resting
    /// capsule half again as tall as the row it holds.
    static let capsuleVerticalInset: CGFloat = 7
    /// Between the send control and the capsule's trailing edge.
    ///
    /// The same as the vertical inset, so the control sits concentric in the
    /// capsule's rounded end, as its corner radius already assumes. The wider
    /// side inset is for the text, and would push the control off-centre in
    /// that end.
    static let sendControlTrailingInset: CGFloat = capsuleVerticalInset
    /// A control inside the capsule and the gap after it — the send control's
    /// row, and the minimum height of the row the text shares with it.
    static let controlWidth: CGFloat = 30
    static let stopGlyphPointSize: CGFloat = 12
    static let stopHoldRingWidth: CGFloat = 3
    static let stopHoldRingGap: CGFloat = 3
    static let controlSpacing: CGFloat = 8
    /// Vertical separation between distinct rows inside the composer surface.
    static let chromeSpacing: CGFloat = 6
    /// A transparent, always-present hit-testing band for the jump control.
    /// Keeping the button inside this fixed parent means showing it never moves
    /// the composer and never places a tappable view outside its bounds.
    static let jumpControlBandHeight: CGFloat = 40
    /// Above and below the capsule.
    static let topGap: CGFloat = 8
    /// Between the capsule and the edge below it.
    ///
    /// ONE VALUE ACROSS BOTH STATES, because the two sides of the bar adopt a
    /// change like this on different schedules: the field's own placement steps to
    /// its new margin at once, while the chrome eases into it, so for the length of
    /// the keyboard's animation the text sat low in a capsule that was still
    /// travelling. The bar's WIDTH still changes on focus and still animates — that
    /// is a horizontal change, and nothing is centred across it.
    static let bottomGap: CGFloat = 10
    /// Grown to at most this many lines before the text scrolls inside itself.
    static let maximumLines = 8
    static let quotePointSize: CGFloat = 14
    static let quoteCardPadding: CGFloat = 4
    static let quoteRemoveSide: CGFloat = 36
    static var quoteCardHeight: CGFloat {
        ceil(UIFont.systemFont(ofSize: quotePointSize).lineHeight * 2) + quoteCardPadding * 2
    }
    static let pointSize: CGFloat = 17
    static var font: UIFont { .systemFont(ofSize: pointSize) }
    static let textContainerInset = UIEdgeInsets.zero
    static let lineFragmentPadding: CGFloat = 0
    /// One line of text.
    static var lineHeight: CGFloat { font.lineHeight }

    static func sideMargin(editing: Bool) -> CGFloat {
        editing ? editingSideMargin : restingSideMargin
    }

    /// The height of the capsule at rest: one row — as tall as the taller of a
    /// line of text and the controls inside it — plus the capsule's own insets.
    static var restingCapsuleHeight: CGFloat {
        rowHeight(textHeight: lineHeight, stacked: false) + capsuleVerticalInset * 2
    }

    /// The Add control's diameter.
    ///
    /// Derived from the capsule's own resting height rather than holding a
    /// constant of its own: the round control and the text capsule are one
    /// height at rest, and a derived value cannot drift when the capsule's
    /// padding or the text size changes. When the draft grows to several lines
    /// the control keeps this diameter and stays centred against the capsule.
    static var attachControlDiameter: CGFloat {
        restingCapsuleHeight
    }

    /// How far the text starts from the bar's leading edge.
    ///
    /// The Add control stays outside the text capsule, so when it is offered the
    /// field begins after that control, its gap, and the capsule's own inset.
    /// When the session offers no attachments the capsule starts at the margin
    /// and the field is wider by exactly that control and gap. The measurement
    /// must agree with the placement, or a draft wraps earlier in the fit than
    /// on screen and grows a blank line under itself.
    static func textLeading(editing: Bool, stacked: Bool, attachOffered: Bool) -> CGFloat {
        sideMargin(editing: editing)
            + (attachOffered ? attachControlDiameter + controlSpacing : 0)
            + capsuleInset
    }

    /// How far the text ends from the bar's trailing edge.
    ///
    /// NOT a mirror of the leading inset. The Add control lives outside the
    /// capsule, while the send control appears inside it only once there is
    /// something to send. Mirroring would reserve a trailing strip for a control
    /// that was not there, so a tap at the field's end would reach nothing.
    ///
    /// Beside a send control the text stops one control spacing short of it,
    /// and the control keeps its own inset from the capsule's edge. Stacked,
    /// the send control has moved below the text and is no longer beside it.
    static func textTrailing(editing: Bool, stacked: Bool, hasSendControl: Bool) -> CGFloat {
        sideMargin(editing: editing)
            + (hasSendControl && !stacked
                ? sendControlTrailingInset + controlWidth + controlSpacing
                : capsuleInset)
    }

    /// A chat draft keeps the writing width with room for both controls, even
    /// after the keyboard closes. The same width caps the sent bubble's text.
    static func chatTextWidth(pageWidth: CGFloat) -> CGFloat {
        pageWidth - textLeading(editing: true, stacked: false, attachOffered: true)
            - textTrailing(editing: true, stacked: false, hasSendControl: true)
    }

    /// The height one line of text measures in the field.
    ///
    /// The field rounds its fitted height up to whole points, and a single line
    /// fits in exactly one line height, so this is what it reports for a short
    /// draft.
    static var singleLineTextHeight: CGFloat { ceil(lineHeight) }

    /// Space the row keeps above and below the text, inside the capsule's own
    /// vertical inset.
    ///
    /// A single line is shorter than the control beside it and is centred
    /// against it, which leaves this much room on each side. A taller draft
    /// keeps the same room instead of growing flush to the capsule's edges, so
    /// two lines breathe exactly as one does and the capsule grows by the text
    /// alone.
    static var textRowPadding: CGFloat {
        max(0, controlWidth - singleLineTextHeight) / 2
    }

    /// The height of the row the text shares with the controls.
    ///
    /// Inline they sit side by side, so the row is as tall as the taller of the
    /// control and the text with its padding — the control while the draft is
    /// one line, the padded text once it wraps.
    static func rowHeight(textHeight: CGFloat, stacked: Bool) -> CGFloat {
        stacked ? textHeight : max(textHeight + textRowPadding * 2, controlWidth)
    }

    /// How far the text's bottom sits above the safe area.
    ///
    /// The final term is the centring: inline, a single line of text is shorter
    /// than the control beside it and the bar centres them, so the text sits
    /// half the difference up from the row's bottom. Without it the placeholder
    /// renders below the attach button rather than level with it.
    static func textBottom(textHeight: CGFloat, editing: Bool, stacked: Bool) -> CGFloat {
        let row = rowHeight(textHeight: textHeight, stacked: stacked)
        return bottomGap + capsuleVerticalInset
            + (stacked ? controlWidth + controlSpacing : 0)
            + (row - textHeight) / 2
    }

    /// What the capsule and its gaps occupy — the part that actually covers the
    /// conversation.
    /// One row of staged-file chips, plus the gap above it.
    ///
    /// A constant rather than a measurement, for the same reason every other
    /// quantity here is: the field is positioned by this arithmetic, so a figure
    /// derived from the laid-out chrome would make the layout depend on its own
    /// result. The chips are a fixed-height row by construction — 28pt of content
    /// in 6pt of vertical padding — so the constant is exact rather than an
    /// estimate.
    static let attachmentRowHeight: CGFloat = 46

    /// A staged photo's square thumbnail, drawn above the text inside the
    /// capsule. Sized to the reference composer, where the picture is large
    /// enough to tell one shot from its neighbour without opening it.
    static let photoThumbnailSide: CGFloat = 112
    /// The thumbnail's corner radius. Together with `photoThumbnailInset` it
    /// keeps the thumbnail's corner concentric with the capsule's.
    static let photoThumbnailCornerRadius: CGFloat = 16
    /// How far the first thumbnail sits from the capsule's top and leading
    /// edges: the capsule's corner radius less the thumbnail's, which is what
    /// makes the two corners share a centre.
    static var photoThumbnailInset: CGFloat {
        capsuleMaximumCornerRadius - photoThumbnailCornerRadius
    }
    /// Between two thumbnails in the row.
    static let photoThumbnailSpacing: CGFloat = 8
    /// Between the thumbnail row and the text row below it. Wider than the
    /// file row's gap because a picture this size crowds the first line of a
    /// caption otherwise.
    static let photoRowSpacing: CGFloat = 10
    /// The round remove badge on a thumbnail's top-trailing corner, and how
    /// far it sits in from both edges.
    static let photoRemoveBadgeDiameter: CGFloat = 18
    static let photoRemoveBadgeInset: CGFloat = 5
    /// The badge's touch area. Larger than the badge it draws, because an
    /// 18pt target is hard to hit; still well inside the thumbnail, so it
    /// never reaches a neighbouring one.
    static let photoRemoveHitSide: CGFloat = 36

    /// What the staged row adds to the capsule for this kind of row.
    ///
    /// The file row starts at the capsule's own vertical inset. The photo row
    /// starts one `photoThumbnailInset` down instead, so it adds that
    /// difference, the thumbnail and its gap to the text.
    static func attachmentRowHeight(for row: ComposerAttachmentRow) -> CGFloat {
        switch row {
        case .none: 0
        case .files: attachmentRowHeight
        case .photos:
            photoThumbnailInset - capsuleVerticalInset + photoThumbnailSide + photoRowSpacing
        }
    }

    /// The staged row's own height, without the gap below it.
    static func attachmentTrayHeight(for row: ComposerAttachmentRow) -> CGFloat {
        switch row {
        case .none: 0
        case .files: attachmentRowHeight - chromeSpacing
        case .photos: photoThumbnailSide
        }
    }

    /// Where the staged row starts, below the capsule's top edge.
    static func attachmentTrayTop(for row: ComposerAttachmentRow) -> CGFloat {
        row == .photos ? photoThumbnailInset : capsuleVerticalInset
    }

    /// Where the staged row starts, in from the capsule's leading edge.
    static func attachmentTrayLeading(for row: ComposerAttachmentRow) -> CGFloat {
        row == .photos ? photoThumbnailInset : capsuleInset
    }

    /// How close the composer's glass surfaces may be before they merge.
    /// Kept below the spacing between the resting Add control and capsule so the
    /// two controls remain distinct until UIKit expands the Add control's menu.
    static let attachmentGlassBlendSpacing: CGFloat = 7

    /// Vertical separation between notices and the control below them.
    static let overlaySpacing: CGFloat = 14
    /// The jump control sits near the capsule without changing its fixed band.
    static let jumpControlSpacing: CGFloat = 8

    static func capsuleBandHeight(
        textHeight: CGFloat, editing: Bool, stacked: Bool, hasAttachments: Bool = false
    ) -> CGFloat {
        capsuleBandHeight(
            textHeight: textHeight, editing: editing, stacked: stacked,
            attachmentRow: hasAttachments ? .files : .none)
    }

    static func capsuleBandHeight(
        textHeight: CGFloat, editing: Bool, stacked: Bool, attachmentRow: ComposerAttachmentRow
    ) -> CGFloat {
        rowHeight(textHeight: textHeight, stacked: stacked)
            + capsuleVerticalInset * 2 + topGap + bottomGap
            + (stacked ? controlWidth + controlSpacing : 0)
            // Staged files sit inside the composer surface, so their fixed row is
            // included in the same content-derived height as the field.
            + attachmentRowHeight(for: attachmentRow)
    }

}


/// Lets only one in-bounds control participate in hit testing.
///
/// The view is useful for a full-width overlay band whose empty area must remain
/// part of the conversation underneath. Returning the control directly also keeps
/// hit testing inside the band's bounds rather than reaching out to nearby views.
final class ControlOnlyHitTestView: UIView {
    weak var control: UIControl?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event),
              let control,
              control.isUserInteractionEnabled,
              control.isEnabled,
              !control.isHidden
        else { return nil }
        let controlPoint = convert(point, to: control)
        guard control.point(inside: controlPoint, with: event) else { return nil }
        return control
    }
}

/// Passes through the empty spacing between a stack's arranged views.
final class PassthroughStackView: UIStackView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// The composer's text field.
///
/// UITextView rather than SwiftUI's TextField so text metrics, selection and the
/// eight-line scrolling limit stay under the screen's explicit layout owner.
final class ComposerTextField: UITextView {
    var placeholder: String = "" {
        didSet { applyPlaceholder() }
    }

    /// An SF Symbol drawn before the placeholder, for a field that says why
    /// it takes nothing: a lock when this phone can't send.
    var placeholderSymbol: String? {
        didSet { applyPlaceholder() }
    }

    /// The screen decides whether the image type currently on the pasteboard can
    /// enter its attachment path. Text remains owned by UITextView.
    var canPasteImage: ((UTType) -> Bool)?
    /// Receives the pasted image's bytes, read from the pasteboard at paste time,
    /// or nil when the pasteboard could not supply them for the type it advertised.
    var onPasteImage: ((Data?, UTType) -> Void)?
    /// A backspace in an empty field. Returns true when it handled it.
    var onDeleteBackwardWhenEmpty: (() -> Bool)?

    private let placeholderLabel = UILabel()
    private let loadPasteboard: () -> UIPasteboard
    var quoteAttachmentViews: [ObjectIdentifier: UIView] = [:]
    var quoteOriginalAccessibilityIsElement: Bool?

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutQuoteAttachmentViews()
    }

    init(loadPasteboard: @escaping () -> UIPasteboard = { .general }) {
        self.loadPasteboard = loadPasteboard
        super.init(frame: .zero, textContainer: nil)
        accessibilityIdentifier = "message-composer-field"
        backgroundColor = .clear
        // The bar draws its own padding, so the field contributes none — the
        // constraints above place it exactly where the chrome expects it.
        textContainerInset = ComposerMetrics.textContainerInset
        textContainer.lineFragmentPadding = ComposerMetrics.lineFragmentPadding
        isScrollEnabled = false

        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.textColor = .placeholderText
        // An agent's name is whatever the fleet reports, a session without one
        // falls back to its identifier, and a room's title can be a sentence:
        // each can be far wider than the field. Bounded and truncated here so no
        // name can push text past the capsule's edge.
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.numberOfLines = 1
        addSubview(placeholderLabel)
        // Pinned to the frame layout guide, not the view's own anchors. A text
        // view is a scroll view, and a subview's constraints to a scroll view's
        // own edges describe its scrollable content, so a trailing bound there
        // let a long placeholder widen the content instead of truncating, and
        // the capsule cut its text off mid-letter.
        NSLayoutConstraint.activate([
            placeholderLabel.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: frameLayoutGuide.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Re-assigning the font a text view already holds is not a no-op: UIKit
    /// rewrites the whole text storage's attributes and then scrolls the view
    /// to its caret. The screen writes the font on every refresh — each poll,
    /// and every 350ms while an agent streams — so a long draft the reader had
    /// scrolled up through was dragged back to its end on each pass. Equal
    /// values are dropped here, at the field, so no caller has to know.
    override var font: UIFont? {
        get { super.font }
        set {
            if newValue != super.font { super.font = newValue }
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        guard action == #selector(paste(_:)),
              let item = pasteboardImageItem()
        else { return super.canPerformAction(action, withSender: sender) }
        return isImagePasteOffered(for: item.type)
    }

    override func insertText(_ text: String) {
        guard allowsQuoteEdit(in: selectedRange, replacementText: text) else { return }
        super.insertText(text)
    }

    override func deleteBackward() {
        // With nothing typed, a backspace takes out the picked command.
        if textStorage.length == 0, onDeleteBackwardWhenEmpty?() == true { return }
        var range = selectedRange
        if range.length == 0, range.location > 0 {
            range = (textStorage.string as NSString).rangeOfComposedCharacterSequence(at: range.location - 1)
        }
        guard allowsQuoteEdit(in: range, replacementText: "") else { return }
        super.deleteBackward()
    }

    /// Image bytes are read here, synchronously, from the pasteboard itself
    /// rather than through the item provider's asynchronous load. A pasted
    /// image's bytes are already in this process's reach (a screenshot, a copy
    /// from another app), and the provider's load has been measured answering
    /// "item unavailable" for an item the pasteboard still holds, on every
    /// machine this runs on, about one paste in ten under repetition. The
    /// provider is the right shape for a Photos pick, whose bytes may be in
    /// iCloud; it is the wrong shape for a pasteboard, whose bytes are here.
    override func paste(_ sender: Any?) {
        guard let item = pasteboardImageItem(), onPasteImage != nil else {
            if let ordinaryPaste {
                ordinaryPaste(sender)
            } else {
                super.paste(sender)
            }
            return
        }
        let data = pasteboard.data(
            forPasteboardType: item.type.identifier, inItemSet: IndexSet(integer: item.index))?.first
        pasteImage(data, type: item.type)
    }

    func isImagePasteOffered(for type: UTType) -> Bool {
        canPasteImage?(type) == true
    }

    /// Routes pasted image bytes through the screen's attachment owner.
    func pasteImage(_ data: Data?, type: UTType) {
        onPasteImage?(data, type)
    }

    /// The first paste query opens the pasteboard connection. Building a chat
    /// next to the board must not wait synchronously for the pasteboard service.
    lazy var pasteboard: UIPasteboard = loadPasteboard()

    /// UIKit's ordinary text paste reads the general pasteboard, which tests
    /// must not touch. Nil keeps the product on UITextView's ordinary path.
    var ordinaryPaste: ((Any?) -> Void)?

    /// The first pasteboard item that is an image and nothing else, with the
    /// image type to read it as: a type that maps to a MIME type when one is
    /// registered, since that is what the session's accepted list is matched
    /// against.
    ///
    /// An image representation that shares its item with text stays on UITextView's
    /// ordinary path. Rich-text copies commonly advertise both representations, and
    /// treating their image as an attachment would replace everyday text paste with a
    /// file chip. Text on a separate item does not change what the image-only item is.
    ///
    /// Decided from each item's TYPES alone, never its contents. This runs every
    /// time the edit menu asks whether Paste applies, which includes a plain tap
    /// on a field that already has focus. Reading `items` there loads every
    /// representation of everything copied: another app's data is fetched and
    /// the system reports a paste the reader never made, and a large copy stalls
    /// the main thread until it has loaded. Only `paste` itself reads bytes.
    private func pasteboardImageItem() -> (index: Int, type: UTType)? {
        guard pasteboard.numberOfItems > 0,
              let typesByItem = pasteboard.types(
                  forItemSet: IndexSet(integersIn: 0..<pasteboard.numberOfItems))
        else { return nil }
        for (index, identifiers) in typesByItem.enumerated() {
            let types = identifiers.compactMap(UTType.init)
            guard !types.contains(where: { $0.conforms(to: .text) }) else { continue }
            let images = types.filter { $0.conforms(to: .image) }
            guard let type = images.first(where: { $0.preferredMIMEType != nil }) ?? images.first
            else { continue }
            return (index, type)
        }
        return nil
    }

    func refreshPlaceholder() {
        placeholderLabel.font = font
        placeholderLabel.isHidden = !text.isEmpty || holdsPlaceholderBack
        applyPlaceholder()
    }

    private var holdsPlaceholderBack = false
    private var placeholderFadeStart: SendMorph.FrameTicker?
    private static let placeholderFadeKey = "send-placeholder-opacity"
    private static let placeholderFadeDuration: TimeInterval = 0.15

    func holdPlaceholderBack(_ hold: Bool) {
        guard holdsPlaceholderBack != hold else { return }
        placeholderFadeStart?.stop()
        placeholderFadeStart = nil
        placeholderLabel.layer.removeAnimation(forKey: Self.placeholderFadeKey)
        placeholderLabel.alpha = 1
        holdsPlaceholderBack = hold
        refreshPlaceholder()
        guard !hold, !placeholderLabel.isHidden, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        placeholderLabel.alpha = 0
        // The landing frame still shows a clear field. Fade in on the following frame.
        placeholderFadeStart = SendMorph.FrameTicker(once: true) { [weak self] _ in
            self?.fadePlaceholderIn()
        }
    }

    private func fadePlaceholderIn() {
        placeholderFadeStart = nil
        let layer = placeholderLabel.layer
        let duration = Self.placeholderFadeDuration
        let count = max(2, Int(ceil(duration * 120)))
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.preferredFrameRateRange = AppFrameRate.standard
        animation.values = (0...count).map { 1 - pow(1 - Double($0) / Double(count), 2) }
        animation.duration = duration
        animation.beginTime = SendMorph.layerTime(SendMorph.FrameTicker.now, in: layer)
        animation.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeholderLabel.alpha = 1
        if !placeholderLabel.isHidden { layer.add(animation, forKey: Self.placeholderFadeKey) }
        CATransaction.commit()
    }

    private struct AppliedPlaceholder: Equatable {
        let text: String
        let symbol: String?
        let font: UIFont
        /// The symbol's ink is fixed when it is drawn into the line.
        let style: UIUserInterfaceStyle
    }

    private var appliedPlaceholder: AppliedPlaceholder?

    /// Sets the placeholder: its symbol, when there is one, then its text. The
    /// symbol is sized from the field's font, so a font change needs
    /// `refreshPlaceholder` to size it again.
    private func applyPlaceholder() {
        let font = font ?? .preferredFont(forTextStyle: .body)
        // The chat sets the placeholder on every redraw, mostly to the same
        // words; building and laying out the line again each time showed in
        // the time a new message takes to appear.
        let applied = AppliedPlaceholder(text: placeholder, symbol: placeholderSymbol, font: font,
                                         style: traitCollection.userInterfaceStyle)
        guard applied != appliedPlaceholder else { return }
        appliedPlaceholder = applied
        guard let placeholderSymbol,
              let symbol = UIImage(
                  systemName: placeholderSymbol,
                  withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))
        else {
            placeholderLabel.attributedText = nil
            placeholderLabel.text = placeholder
            return
        }
        let line = NSMutableAttributedString(attachment: NSTextAttachment(
            image: symbol.withTintColor(.placeholderText, renderingMode: .alwaysOriginal)))
        line.append(NSAttributedString(string: " " + placeholder))
        line.addAttributes(
            [.font: font, .foregroundColor: UIColor.placeholderText],
            range: NSRange(location: 0, length: line.length))
        placeholderLabel.attributedText = line
    }

    /// The height this draft needs, up to its line limit. Beyond that it scrolls
    /// internally, so a long draft stops pushing the conversation off the screen.
    func heightThatFits(width: CGFloat) -> CGFloat {
        let line = font?.lineHeight ?? 20
        let ceiling = line * CGFloat(ComposerMetrics.maximumLines)
        let fitted = sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)).height
        isScrollEnabled = fitted > ceiling
        return ceil(min(max(fitted, line), ceiling))
    }
}

// The message bar is one UIKit view: the field AND everything drawn around it
// — the glass capsule, the attach and send controls, the staged-file tray —
// so the whole bar is one layout pass on one animation schedule. The chrome
// used to be SwiftUI hosted over the field: two systems positioning one bar,
// stepping and easing on different schedules, visibly separating while the
// keyboard followed a finger. One owner removes the seam. The bar stands in
// its screen's page on the keyboard (`ComposerPagePlacement`).
@MainActor
final class ComposerCreatureFits {
    static let shared = ComposerCreatureFits()

    private struct Format: Hashable, Sendable {
        let diameter: CGFloat
        let scale: CGFloat
        let range: UIGraphicsImageRendererFormat.Range

        @MainActor init() {
            let format = UIGraphicsImageRendererFormat()
            diameter = ComposerMetrics.attachControlDiameter
            scale = format.scale
            range = format.preferredRange
        }
    }

    private final class Entry {
        var fits: [Format: UIImage] = [:]
        var preparing: [Format: Task<UIImage, Never>] = [:]
    }

    // A chat page can be rebuilt while its source creature is still cached.
    // Let the fit live with that particular raster, not with the page or agent ID.
    private let entries = NSMapTable<UIImage, Entry>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private let onFit: (() -> Void)?

    init(onFit: (() -> Void)? = nil) { self.onFit = onFit }

    func image(for image: UIImage) -> UIImage {
        let format = Format()
        guard Self.isStaticRaster(image) else {
            onFit?()
            return Self.fit(image, format: format)
        }
        let entry = entry(for: image)
        if let fitted = entry.fits[format] { return fitted }
        // A swipe can beat the warm-up. Draw immediately rather than waiting
        // for another thread or showing a different image on the first frame.
        onFit?()
        let fitted = Self.fit(image, format: format)
        entry.fits[format] = fitted
        return fitted
    }

    func prepare(_ image: UIImage) {
        guard Self.isStaticRaster(image) else { return }
        let format = Format()
        let entry = entry(for: image)
        guard entry.fits[format] == nil, entry.preparing[format] == nil else { return }
        let task = startFit(image, format: format, entry: entry)
        Task {
            storePrepared(await task.value, for: image, format: format)
        }
    }

    /// Finish fitting a creature image, such as one for a new mood, before
    /// publishing it to the message bar.
    func prepareAndWait(_ image: UIImage) async {
        guard Self.isStaticRaster(image) else { return }
        let format = Format()
        let entry = entry(for: image)
        guard entry.fits[format] == nil else { return }
        let task = entry.preparing[format] ?? startFit(image, format: format, entry: entry)
        storePrepared(await task.value, for: image, format: format)
    }

    private func startFit(_ image: UIImage, format: Format, entry: Entry) -> Task<UIImage, Never> {
        onFit?()
        let task = Task.detached(priority: .userInitiated) { Self.fit(image, format: format) }
        entry.preparing[format] = task
        return task
    }

    private func storePrepared(_ fitted: UIImage, for image: UIImage, format: Format) {
        let entry = entry(for: image)
        entry.preparing[format] = nil
        if entry.fits[format] == nil { entry.fits[format] = fitted }
    }

    private func entry(for image: UIImage) -> Entry {
        if let entry = entries.object(forKey: image) { return entry }
        let entry = Entry()
        entries.setObject(entry, forKey: image)
        return entry
    }

    private static func isStaticRaster(_ image: UIImage) -> Bool {
        // UIKit can provide an image asset even for a single image drawn by
        // UIGraphicsImageRenderer. Check the backing pixels, not the asset.
        image.cgImage != nil && image.images == nil && !image.isSymbolImage
    }

    /// Scales into the attach control's square preserving aspect ratio,
    /// transparency, and the raster's baked shadow; drawing to fill the
    /// square outright squashed non-square creatures.
    private nonisolated static func fit(_ source: UIImage, format: Format) -> UIImage {
        let target = CGSize(width: format.diameter, height: format.diameter)
        let ratio = min(target.width / source.size.width, target.height / source.size.height)
        let fitted = CGSize(width: source.size.width * ratio, height: source.size.height * ratio)
        let origin = CGPoint(
            x: (target.width - fitted.width) / 2,
            y: (target.height - fitted.height) / 2)
        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = format.scale
        rendererFormat.preferredRange = format.range
        return UIGraphicsImageRenderer(size: target, format: rendererFormat).image { _ in
            source.draw(in: CGRect(origin: origin, size: fitted))
        }.withRenderingMode(.alwaysOriginal)
    }
}

final class ScreenComposerContainer: UIView {
    private let field: ComposerTextField
    private let creatureFits: ComposerCreatureFits
    private(set) lazy var thinkingMotion = ThinkingMotion(space: glassGroup.contentView, below: attachButton)

    func receiveThinking(_ event: ThinkingState.Event, expected: Double = 0.6) {
        layoutIfNeeded()
        updateThinkingGeometry()
        let previousShot = thinkingMotion.shotAt
        thinkingMotion.receive(event, expected: expected)
        if let shot = thinkingMotion.shotAt, shot != previousShot {
            holdPlaceholderForShot(from: shot)
            if sendSpinner.isAnimating, !sendButton.isHidden {
                // The thinking animation begins directly over the send control.
                // Keep the spinner in front so the moving disc can emerge beside it.
                placeSendSpinner(in: sendSpinnerDisc)
            }
        }
    }

    /// The shot and bulge fit a single line at the bottom. The cloud clears
    /// the next draft, but not the temporary height held for a departing send.
    private func updateThinkingGeometry() {
        let space = glassGroup.contentView
        var capsuleFrame = capsule.convert(capsule.bounds, to: space)
        let resting = min(capsuleFrame.height, ComposerMetrics.restingCapsuleHeight)
        let draftGrowth = max(0, capsuleFrame.height - resting - heldHeight)
        capsuleFrame.origin.y = capsuleFrame.maxY - resting
        capsuleFrame.size.height = resting
        thinkingMotion.setGeometry(
            creature: attachButton.convert(attachButton.bounds, to: space),
            capsule: capsuleFrame,
            send: sendButton.convert(sendButton.bounds, to: space),
            draftGrowth: draftGrowth)
    }

    /// The shot's dark disc crosses the field on its way to the creature, so
    /// the placeholder stays back until it has passed, as it does through a
    /// send's flight. The shot can start late, when the send's spinner shows
    /// after the flight has landed and the placeholder is back. Timed on the
    /// frame clock the shot itself runs on.
    private func holdPlaceholderForShot(from start: TimeInterval) {
        shotPassesAt = start + ThinkingMotion.shotDuration
        applyPlaceholderHold()
        shotTicker?.stop()
        shotTicker = SendMorph.FrameTicker { [weak self] time in
            guard let self, let passes = self.shotPassesAt, time >= passes else { return }
            self.shotTicker?.stop()
            self.shotTicker = nil
            self.shotPassesAt = nil
            self.applyPlaceholderHold()
        }
    }

    private var flightHoldsPlaceholder = false
    private var shotPassesAt: TimeInterval?
    private var shotTicker: SendMorph.FrameTicker?

    private func applyPlaceholderHold() {
        let shotCrossing = shotPassesAt.map { SendMorph.FrameTicker.now < $0 } ?? false
        field.holdPlaceholderBack(flightHoldsPlaceholder || shotCrossing)
    }

    /// Groups the bar's glass surfaces under one blending rule: surfaces
    /// closer together than the spacing merge into one, and the attach control
    /// and the capsule sit a control spacing apart — wider than the blend
    /// spacing — so they stay two distinct surfaces.
    private let glassGroup: UIVisualEffectView = {
        let effect = UIGlassContainerEffect()
        effect.spacing = ComposerMetrics.attachmentGlassBlendSpacing
        return UIVisualEffectView(effect: effect)
    }()

    /// The text capsule. A fixed radius rather than a stadium: a shape that
    /// turns into a lozenge as the draft grows reads as a different control at
    /// every height.
    private let capsule: UIVisualEffectView = {
        // The send effect, when it runs, swaps this glass (`applySendEffectGlass`).
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let view = UIVisualEffectView(effect: effect)
        // A capsule up to a maximum: fully round ends while the draft is short,
        // holding that radius once it is tall enough for flat sides. Expressed as
        // the system's own corner configuration rather than a raw radius, so the
        // send control inside it can be concentric with whatever it resolves to.
        view.cornerConfiguration = .capsule(
            maximumRadius: ComposerMetrics.capsuleMaximumCornerRadius)
        // The same shape on the content view, because that is the view the
        // controls inside actually sit in: a concentric corner resolves against
        // its immediate container, and a square container leaves it with nothing
        // to be concentric WITH, so it falls back to its minimum.
        view.contentView.cornerConfiguration = .capsule(
            maximumRadius: ComposerMetrics.capsuleMaximumCornerRadius)
        view.clipsToBounds = true
        return view
    }()

    private let attachButton: UIButton = {
        var configuration = UIButton.Configuration.glass()
        configuration.image = ComposerControlStyle.floatingGlyph(
            "paperclip", weight: .medium)
        configuration.contentInsets = .zero
        configuration.background.cornerRadius = ComposerMetrics.attachControlDiameter / 2
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = String(localized: .Chat.composerAttach)
        button.accessibilityIdentifier = "message-composer-attach"
        return button
    }()

    /// The Alfonso-centric home replaces the paperclip with the focused
    /// agent's creature: the avatar occupies the attach slot and becomes the
    /// composer's identity control. Nil keeps the classic paperclip, which is
    /// what every surface outside the home shell still shows.
    func setLeadingAvatar(_ image: UIImage?) {
        guard image !== leadingAvatar else { return }
        let wasShown = showsLeadingControl
        leadingAvatar = image
        var configuration = attachButton.configuration ?? .glass()
        if let image {
            // Fitted, not circle-clipped: wild creature rasters are
            // transparent art carrying their own baked shadow, and a clipping
            // circle or synthetic shadow reads as dirt around them. The glass
            // background's corner rounding is dropped for the same reason —
            // it was cutting the creature's extremities.
            configuration.image = shownLeadingImage(creatureFits.image(for: image))
            configuration.background.backgroundColor = .clear
            configuration.background.cornerRadius = 0
            attachButton.accessibilityLabel = "Fonso"
        } else {
            configuration.image = shownLeadingImage(ComposerControlStyle.floatingGlyph(
                "paperclip", weight: .medium))
            attachButton.accessibilityLabel = String(localized: .Chat.composerAttach)
        }
        attachButton.configuration = configuration
        leadingControlShownOrHidden()
        applyLeadingMenu()
        if wasShown != showsLeadingControl {
            applyPlacement()
            reportHeight()
        }
    }

    private var leadingAvatar: UIImage?

    /// Whether the leading control is on screen. The paperclip shows only when
    /// the session takes attachments. On the home screen the slot holds the
    /// agent's avatar instead, which marks whose conversation this is, and it
    /// shows even without attachments: as the pager slides from the board to
    /// the chat, a copy of the avatar flies from the dock into this slot, and
    /// a hidden slot would leave it nowhere to land. Without attachments a
    /// tap on the avatar says why, when the screen has said
    /// (`attachUnavailableReason`), and otherwise does nothing.
    var showsLeadingControl: Bool { attachOffered || leadingAvatar != nil }

    /// Whether a tap on the avatar shows why it can't attach anything.
    private var explainsUnavailableAttachments: Bool {
        leadingAvatar != nil && !attachOffered
            && attachUnavailableReason != nil
    }

    private func leadingControlShownOrHidden() {
        attachButton.isHidden = !showsLeadingControl
        // A creature that can't attach anything still looks like itself: its
        // taps are turned off, or show why, rather than the button being
        // disabled, which would dim it.
        attachButton.isEnabled = leadingAvatar != nil || attachEnabled
        attachButton.isUserInteractionEnabled = (attachOffered && attachEnabled)
            || explainsUnavailableAttachments
        // A creature that records takes touches even when it attaches nothing.
        if voiceRecordingOffered { attachButton.isUserInteractionEnabled = true }
        // So does a creature that opens the screen's panel.
        if leadingAvatar != nil, onCreatureTap != nil { attachButton.isUserInteractionEnabled = true }
    }

    /// Offers or withdraws recording by holding the leading control.
    func setVoiceRecordingOffered(_ offered: Bool) {
        guard offered != voiceRecordingOffered else { return }
        voiceRecordingOffered = offered
        voiceHoldRecognizer.isEnabled = offered
        attachButton.accessibilityHint = offered ? String(localized: .Chat.composerHoldVoice) : nil
        leadingControlShownOrHidden()
    }

    @objc private func voiceHoldChanged(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: attachButton)
        let bounds = attachButton.bounds
        switch gesture.state {
        case .began: onVoiceHold?(.began)
        case .changed: onVoiceHold?(.moved(point, bounds))
        case .ended: onVoiceHold?(.ended(point, bounds))
        case .cancelled, .failed: onVoiceHold?(.interrupted)
        default: break
        }
    }

    /// Puts the voice strip in the capsule in place of the text and the send
    /// control, or takes it away for `.hidden`. Like a command row, the field
    /// stays where it is, invisible, so the keyboard stays up.
    func setVoiceStrip(_ state: VoiceStripState) {
        let shown = state != .hidden
        guard let voiceStrip = shown ? self.voiceStrip : voiceStripIfLoaded else { return }
        voiceStrip.apply(state)
        guard shown != (voiceStrip.superview != nil) else { return }
        if shown {
            voiceStrip.translatesAutoresizingMaskIntoConstraints = false
            capsule.contentView.addSubview(voiceStrip)
            NSLayoutConstraint.activate([
                voiceStrip.leadingAnchor.constraint(equalTo: capsule.contentView.leadingAnchor),
                voiceStrip.trailingAnchor.constraint(
                    equalTo: capsule.contentView.trailingAnchor, constant: -ComposerMetrics.sendControlTrailingInset),
                voiceStrip.bottomAnchor.constraint(
                    equalTo: capsule.contentView.bottomAnchor, constant: -ComposerMetrics.capsuleVerticalInset),
                voiceStrip.heightAnchor.constraint(equalToConstant: ComposerMetrics.controlWidth),
            ])
        } else {
            voiceStrip.removeFromSuperview()
        }
        field.alpha = shown || commandRow != nil ? 0 : 1
        sendButton.alpha = shown || commandRow != nil ? 0 : 1
        sendButton.isUserInteractionEnabled = !shown && commandRow == nil
    }

    /// The leading control while the home screen's travelling creature flies
    /// into it: `progress` runs from 0, as the chat page starts to slide in,
    /// to 1, as it comes to rest, and is nil when nothing is arriving.
    ///
    /// While a creature arrives, the control draws no picture of its own, so
    /// two copies of the creature never share the screen, and its glass fades
    /// in with the page, so the creature lands in a button that is already
    /// there rather than one that appears at the end. Alpha rather than
    /// isHidden, so the control keeps its layout slot and the capsule does
    /// not reflow.
    func setLeadingControlArrival(_ progress: CGFloat?) {
        let arriving = progress != nil
        if arriving != leadingImageWithheld {
            var configuration = attachButton.configuration ?? .glass()
            if arriving {
                // What the control draws as the creature sets off is what it
                // draws again once the creature has landed.
                leadingImage = configuration.image
                leadingImageWithheld = true
                configuration.image = Self.clearImage(like: leadingImage)
            } else {
                leadingImageWithheld = false
                configuration.image = leadingImage
            }
            attachButton.configuration = configuration
        }
        attachButton.alpha = progress.map { max(0, min(1, $0)) } ?? 1
    }

    /// While a creature is arriving, the picture the leading control draws
    /// once it has landed.
    private var leadingImage: UIImage?
    /// Whether a travelling creature is arriving in the leading control
    /// (`setLeadingControlArrival(_:)`).
    private var leadingImageWithheld = false

    /// `image`, or while a creature is arriving, a clear image of its size,
    /// keeping `image` to draw once the creature has landed.
    private func shownLeadingImage(_ image: UIImage?) -> UIImage? {
        guard leadingImageWithheld else { return image }
        leadingImage = image
        return Self.clearImage(like: image)
    }

    /// A clear image of `image`'s size, so the button keeps its shape while
    /// it draws nothing.
    private static func clearImage(like image: UIImage?) -> UIImage? {
        guard let image else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in }
    }

    /// The picture the leading control draws now; for tests.
    var drawnLeadingImage: UIImage? { attachButton.configuration?.image }
    /// How far the leading control has faded in; for tests.
    var leadingControlAlpha: CGFloat { attachButton.alpha }

    /// The send button's arrow, drawn in the button's foreground colour.
    private static let sendImage = UIImage(
        systemName: "arrow.up",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))?
        .withRenderingMode(.alwaysTemplate)

    private static let stopImage = UIImage(
        systemName: "stop.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: ComposerMetrics.stopGlyphPointSize, weight: .semibold))?
        .withRenderingMode(.alwaysTemplate)

    private let sendButton: ComposerSendButton = {
        var configuration = UIButton.Configuration.plain()
        // An ink disc with an arrow in the paper's colour: dark with a light
        // arrow by day, light with a dark arrow by night. The system's blue
        // matched nothing else in the app.
        configuration.background.backgroundColor = AgentPagePalette.UIColors.ink
        configuration.baseForegroundColor = AgentPagePalette.UIColors.paper
        // Concentric with the capsule around it rather than a radius of its own,
        // so its roundness tracks the capsule's at every height instead of the
        // two agreeing only while the capsule happens to be a stadium.
        configuration.background.cornerRadius = 0
        configuration.image = ScreenComposerContainer.sendImage
        configuration.contentInsets = .zero
        let button = ComposerSendButton(configuration: configuration)
        // Concentric with the capsule by arithmetic rather than by asking the
        // system to resolve it: the container here is the capsule's content view,
        // and a concentric radius resolved against it came back as its own
        // minimum, leaving the control a rounded square where the reference is a
        // circle. Both radii are ours, so the relationship is computed.
        button.cornerConfiguration = .uniformCorners(
            radius: .fixed(ComposerMetrics.sendControlCornerRadius))
        button.clipsToBounds = true
        button.accessibilityLabel = String(localized: .Chat.writingSend)
        button.accessibilityIdentifier = "message-composer-send"
        return button
    }()
    private let sendSpinner = UIActivityIndicatorView(style: .medium)
    private let sendSpinnerDisc: UIView = {
        let disc = UIView()
        disc.backgroundColor = AgentPagePalette.UIColors.ink
        disc.cornerConfiguration = .uniformCorners(radius: .fixed(ComposerMetrics.sendControlCornerRadius))
        disc.clipsToBounds = true
        disc.isUserInteractionEnabled = false
        disc.accessibilityElementsHidden = true
        disc.isHidden = true
        disc.layer.zPosition = 1
        return disc
    }()
    // The button clips its own contents. A non-interactive sibling keeps the
    // ring outside the circle without changing its layout or hit target.
    private let stopHoldAdornment: UIView = {
        let view = UIView()
        view.accessibilityIdentifier = "message-composer-stop-hold"
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }()
    private let stopHoldTrack: CAShapeLayer = {
        let track = CAShapeLayer()
        track.name = "stop-hold-track"
        track.fillColor = UIColor.clear.cgColor
        track.lineWidth = ComposerMetrics.stopHoldRingWidth
        track.opacity = 0.18
        return track
    }()
    private let stopHoldRing: CAShapeLayer = {
        let ring = CAShapeLayer()
        ring.name = "stop-hold-ring"
        ring.fillColor = UIColor.clear.cgColor
        ring.lineWidth = ComposerMetrics.stopHoldRingWidth
        ring.lineCap = .round
        ring.strokeEnd = 0
        return ring
    }()
    private lazy var stopHoldRecognizer: ComposerStopHoldRecognizer = {
        let gesture = ComposerStopHoldRecognizer(target: self, action: #selector(stopHoldChanged))
        gesture.minimumPressDuration = HoldToConfirm.stopDuration
        gesture.allowableMovement = HoldToConfirm.allowedMovement
        gesture.isEnabled = false
        gesture.onPressingChanged = { [weak self] pressing in
            if pressing { self?.beginStopHold() } else { self?.resetStopHoldRing() }
        }
        return gesture
    }()
    private var showsStop = false
    private var stopRunID: String?
    private var stopHoldIsPressed = false

    /// Holding the leading control (the agent's creature) records a voice
    /// message. Recognised after a short hold, so a tap still reaches the
    /// control's own action or menu; the finger may then travel anywhere,
    /// because dragging away is how a recording is cancelled
    /// (`VoiceHoldMachine`).
    private lazy var voiceHoldRecognizer: UILongPressGestureRecognizer = {
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(voiceHoldChanged))
        gesture.minimumPressDuration = Self.voiceHoldDelay
        gesture.allowableMovement = .greatestFiniteMagnitude
        gesture.isEnabled = false
        gesture.delegate = self
        return gesture
    }()
    static let voiceHoldDelay: TimeInterval = 0.25
    /// Whether holding the leading control records a voice message.
    private(set) var voiceRecordingOffered = false
    /// The strip standing in the capsule while a voice message is recorded or
    /// turned into text (`setVoiceStrip(_:)`).
    var voiceStrip: VoiceComposerStrip {
        if let voiceStripIfLoaded { return voiceStripIfLoaded }
        let strip = VoiceComposerStrip()
        voiceStripIfLoaded = strip
        configureVoiceStrip?(strip)
        return strip
    }
    private(set) var voiceStripIfLoaded: VoiceComposerStrip?
    var configureVoiceStrip: ((VoiceComposerStrip) -> Void)? {
        didSet {
            if let voiceStripIfLoaded { configureVoiceStrip?(voiceStripIfLoaded) }
        }
    }
    var onVoiceHold: ((VoiceHoldEvent) -> Void)?

    private let tray = AttachmentTrayView()
    private var trayHeight: NSLayoutConstraint?
    private var trayTop: NSLayoutConstraint?
    private var trayLeading: NSLayoutConstraint?
    private var trayTrailing: NSLayoutConstraint?

    private var textHeight = ComposerMetrics.lineHeight
    private var fieldHeight: NSLayoutConstraint?
    private struct PlacementConstraints {
        let all: [NSLayoutConstraint]
        let attachLeading: NSLayoutConstraint
        let capsuleTrailing: NSLayoutConstraint
        let besideAttach: NSLayoutConstraint
        let atLeadingEdge: NSLayoutConstraint
        let fieldTrailing: NSLayoutConstraint
        let fieldLeading: NSLayoutConstraint
        let chatTextWidth: NSLayoutConstraint
        let fieldBottom: NSLayoutConstraint
    }
    private var placementConstraints: PlacementConstraints?
    private(set) var trailingAccessory: UIView?
    private var trailingAccessoryEdge: NSLayoutConstraint?
    private(set) var trailingAccessoryWidth: CGFloat = 0

    /// An optional control for the room. With none, the composer has no extra
    /// view or constraints and the text uses its usual room or chat width.
    func setTrailingAccessory(_ view: UIView?, width: CGFloat) {
        guard trailingAccessory !== view else { return }
        trailingAccessory?.removeFromSuperview()
        trailingAccessory = view
        trailingAccessoryWidth = view == nil ? 0 : width
        trailingAccessoryEdge = nil
        if let view {
            view.translatesAutoresizingMaskIntoConstraints = false
            capsule.contentView.addSubview(view)
            let edge = view.trailingAnchor.constraint(equalTo: capsule.contentView.trailingAnchor)
            trailingAccessoryEdge = edge
            NSLayoutConstraint.activate([
                view.widthAnchor.constraint(equalToConstant: width),
                view.heightAnchor.constraint(equalToConstant: width),
                view.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
                edge,
            ])
        }
        applyPlacement()
    }
    var usesChatTextWidth = false {
        didSet {
            if usesChatTextWidth != oldValue { applyPlacement() }
        }
    }
    private var stacked = false
    private var attachmentRow = ComposerAttachmentRow.none
    private var editing = false
    private var hasSendControl = false
    private var attachOffered = true
    private var attachEnabled = true
    private var attachmentSources = ComposerAttachmentSources.none
    /// Why the avatar in the leading slot can't attach anything, shown when it
    /// is tapped. Nil when it can, or when the screen doesn't know yet.
    private var attachUnavailableReason: String?
    /// The menu the leading control shows now. Kept so the menu is replaced
    /// only when it changes: replacing it while it is open closes it.
    private var leadingMenu = LeadingMenu.none
    private enum LeadingMenu: Equatable {
        case none
        /// Photos or Files, for a session that takes both.
        case sources
        /// One line saying why the avatar can't attach anything.
        case unavailable(String)
    }
    private var isSending = false
    /// The capsule's top constraint, which a send can raise to hold the glass
    /// taller than its draft (`setHeldHeight`).
    private var capsuleTop: NSLayoutConstraint?
    private var heldHeight: CGFloat = 0
    /// The send effect's plane under the glass, which the glass bends. Made
    /// the first time the effect runs.
    private var morphBehind: UIView?
    /// Whether this composer's sends may run the send effect: the agent chat's
    /// do, a room's don't. Whether they do then follows `SendEffectSettings`.
    var offersSendEffect = false {
        didSet {
            guard offersSendEffect != oldValue else { return }
            if offersSendEffect, sendEffectObservers.isEmpty {
                let center = NotificationCenter.default
                sendEffectObservers = [
                    center.addObserver(forName: SendEffectSettings.didChange, object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.applySendEffectGlass() }
                    },
                    center.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
                                       object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.applySendEffectGlass() }
                    },
                ]
            }
            applySendEffectGlass()
        }
    }
    private var sendEffectObservers: [NSObjectProtocol] = []
    /// Whether a send from this composer runs the effect now.
    var runsSendEffect: Bool { offersSendEffect && SendEffectSettings.shared.runs }
    private var glassRunsSendEffect = false
    private var glassColour = SendEffectSettings.Colour.ours
    /// The pictures the send effect draws, prepared before the tap.
    private var preparedInk: (key: SendInkKey, ink: SendMorph.Ink)?
    private var inkPreparation: DispatchWorkItem?
    /// The draft's words as the sent row will lay them out, from the screen,
    /// so the send effect can fly them in the row's layout.
    var predictSentRowWords: (() -> SendMorph.RowWords?)?
    private var attachments: [StagedComposerAttachment] = []

    var onHeightChange: ((CGFloat) -> Void)?
    var onChooseAttachmentSource: ((ComposerAttachmentSource) -> Void)?
    var onSend: (() -> Void)?
    var onStop: (() -> Void)?
    var onStopHint: (() -> Void)?
    var onConfirmStop: ((@escaping () -> Void) -> Void)?
    var onRemoveAttachment: ((StagedComposerAttachment) -> Void)?
    var onOpenPhoto: ((StagedComposerAttachment) -> Void)?

    /// Run when the creature in the leading slot is tapped, in place of the
    /// attachment menu: the screen opens its creature panel. Holding the
    /// creature still records a voice message. Nil keeps the menu.
    var onCreatureTap: (() -> Void)? {
        didSet {
            leadingControlShownOrHidden()
            applyLeadingMenu()
        }
    }

    /// Where the leading control is, in `view`'s coordinates, so the
    /// creature panel can fly the creature out of it and back.
    func leadingControlFrame(in view: UIView) -> CGRect {
        attachButton.convert(attachButton.bounds, to: view)
    }

    /// Where the text capsule is, in `view`'s coordinates: the creature panel
    /// grows out of it and shrinks back into it.
    func capsuleFrame(in view: UIView) -> CGRect {
        capsule.convert(capsule.bounds, to: view)
    }

    /// The creature in the leading slot at full size, before it was fitted
    /// to the control, so the panel can draw it larger without blurring.
    var creatureImage: UIImage? { leadingAvatar }

    func photoSourceView(id: UUID) -> UIView? { tray.photoSourceView(id: id) }

    /// The picked command's row (`CommandComposerRow`), standing in the
    /// capsule in place of the text and the send control, or nil for an
    /// ordinary message bar. The field stays where it is, invisible, so the
    /// keyboard stays up and a backspace still reaches it.
    private(set) var commandRow: UIView?

    func setCommandRow(_ row: UIView?) {
        guard row !== commandRow else { return }
        commandRow?.removeFromSuperview()
        commandRow = row
        field.alpha = row == nil ? 1 : 0
        sendButton.alpha = row == nil ? 1 : 0
        sendButton.isUserInteractionEnabled = row == nil
        guard let row else { return }
        row.translatesAutoresizingMaskIntoConstraints = false
        capsule.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(
                equalTo: capsule.contentView.leadingAnchor, constant: ComposerMetrics.sendControlTrailingInset),
            row.trailingAnchor.constraint(
                equalTo: capsule.contentView.trailingAnchor, constant: -ComposerMetrics.sendControlTrailingInset),
            row.bottomAnchor.constraint(
                equalTo: capsule.contentView.bottomAnchor, constant: -ComposerMetrics.capsuleVerticalInset),
            row.heightAnchor.constraint(equalToConstant: ComposerMetrics.controlWidth),
        ])
    }

    init(field: ComposerTextField, creatureFits: ComposerCreatureFits = .shared) {
        self.field = field
        self.creatureFits = creatureFits
        super.init(frame: .zero)
        accessibilityIdentifier = "message-composer-bar"
        backgroundColor = .clear
        // The field's caret and selection in the app's ink, wherever the bar
        // stands, rather than the system's blue.
        tintColor = AgentPagePalette.UIColors.ink

        glassGroup.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassGroup)
        clipsToBounds = false
        glassGroup.clipsToBounds = false
        glassGroup.contentView.clipsToBounds = false
        NSLayoutConstraint.activate([
            glassGroup.topAnchor.constraint(equalTo: topAnchor, constant: -ThinkingMotion.glassOverhang),
            glassGroup.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassGroup.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassGroup.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        attachButton.translatesAutoresizingMaskIntoConstraints = false
        glassGroup.contentView.addSubview(attachButton)
        attachButton.addTarget(self, action: #selector(attachTapped), for: .touchUpInside)

        capsule.translatesAutoresizingMaskIntoConstraints = false
        glassGroup.contentView.addSubview(capsule)

        field.translatesAutoresizingMaskIntoConstraints = false
        capsule.contentView.addSubview(field)

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        capsule.contentView.addSubview(sendButton)
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        sendButton.addTarget(self, action: #selector(sendPressBegan), for: .touchDown)
        sendButton.addTarget(self, action: #selector(sendPressEnded), for: [.touchUpOutside, .touchCancel])
        sendButton.addGestureRecognizer(stopHoldRecognizer)
        attachButton.addGestureRecognizer(voiceHoldRecognizer)
        addSubview(stopHoldAdornment)
        stopHoldAdornment.layer.addSublayer(stopHoldTrack)
        stopHoldAdornment.layer.addSublayer(stopHoldRing)
        sendSpinner.translatesAutoresizingMaskIntoConstraints = false
        sendSpinner.color = AgentPagePalette.UIColors.paper
        sendSpinner.hidesWhenStopped = true
        sendSpinnerDisc.translatesAutoresizingMaskIntoConstraints = false
        glassGroup.contentView.addSubview(sendSpinnerDisc)
        NSLayoutConstraint.activate([
            sendSpinnerDisc.centerXAnchor.constraint(equalTo: sendButton.centerXAnchor),
            sendSpinnerDisc.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            sendSpinnerDisc.widthAnchor.constraint(equalTo: sendButton.widthAnchor),
            sendSpinnerDisc.heightAnchor.constraint(equalTo: sendButton.heightAnchor),
        ])
        placeSendSpinner(in: sendButton)

        tray.translatesAutoresizingMaskIntoConstraints = false
        capsule.contentView.addSubview(tray)
        tray.onRemove = { [weak self] attachment in
            self?.onRemoveAttachment?(attachment)
        }
        tray.onOpenPhoto = { [weak self] attachment in
            self?.onOpenPhoto?(attachment)
        }
        let trayHeight = tray.heightAnchor.constraint(equalToConstant: 0)
        self.trayHeight = trayHeight
        let trayTop = tray.topAnchor.constraint(
            equalTo: capsule.contentView.topAnchor,
            constant: ComposerMetrics.attachmentTrayTop(for: .none))
        self.trayTop = trayTop
        let trayLeading = tray.leadingAnchor.constraint(
            equalTo: capsule.contentView.leadingAnchor,
            constant: ComposerMetrics.attachmentTrayLeading(for: .none))
        self.trayLeading = trayLeading
        // The row's trailing inset mirrors its leading one, so a row that
        // scrolls ends as far from the capsule's edge as it starts.
        let trayTrailing = tray.trailingAnchor.constraint(
            equalTo: capsule.contentView.trailingAnchor,
            constant: -ComposerMetrics.attachmentTrayLeading(for: .none))
        self.trayTrailing = trayTrailing
        NSLayoutConstraint.activate([trayTop, trayLeading, trayTrailing, trayHeight])

        let height = field.heightAnchor.constraint(equalToConstant: textHeight)
        fieldHeight = height
        NSLayoutConstraint.activate([height])
        applyPlacement()
        _ = thinkingMotion
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func attachTapped() {
        if leadingAvatar != nil, let onCreatureTap {
            onCreatureTap()
            return
        }
        switch attachmentSources {
        case .photos:
            onChooseAttachmentSource?(.photos)
        case .files:
            onChooseAttachmentSource?(.files)
        case .none, .photosAndFiles:
            break
        }
    }

    /// The field's glass swells by about one per cent while send is held, the
    /// way Messages' field grows under the finger, and relaxes on release.
    @objc private func sendPressBegan() {
        guard runsSendEffect, !showsStop else { return }
        prepareSendInk()
        let swell = SendMorph.pressSwell(for: capsule.bounds.size)
        spacingRamp.run(to: SendMorph.pressBlendSpacing, delay: SendMorph.pressSwellDelay,
                        duration: SendMorph.pressSwellDuration)
        SendMorph.afterDelay(SendMorph.pressSwellDelay) { [weak self] delay in
            UIView.animate(
                springDuration: SendMorph.pressSwellDuration, bounce: 0.2, initialSpringVelocity: 0,
                delay: delay, options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self?.capsule.transform = swell
            }
        }
    }

    /// A press that ends without a tap lets the neck go over a few frames.
    @objc private func sendPressEnded() {
        relaxPress(neckAtOnce: false)
    }

    /// A tap lets go of the neck in the frame it lands, as the reference's
    /// does in the frame the bubble fills the field, and runs before the send
    /// reads the field's geometry, so the send sees the field at rest.
    private func relaxPress(neckAtOnce: Bool) {
        guard capsule.transform != .identity else { return }
        if neckAtOnce {
            spacingRamp.jump(to: ComposerMetrics.attachmentGlassBlendSpacing)
        } else {
            spacingRamp.run(to: ComposerMetrics.attachmentGlassBlendSpacing, delay: 0,
                            duration: SendMorph.pressSpacingReleaseDuration)
        }
        let duration = neckAtOnce
            ? SendMorph.timeline.elapsedTime(for: SendMorph.pressRelaxDuration) : SendMorph.pressRelaxDuration
        UIView.animate(
            springDuration: duration, bounce: 0.2, initialSpringVelocity: 0,
            delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.capsule.transform = .identity
        }
    }

    /// Steps the container's blend spacing toward the press's value and back.
    private lazy var spacingRamp = SendMorph.SpacingRamp(
        resting: ComposerMetrics.attachmentGlassBlendSpacing
    ) { [weak self] spacing in
        self?.setGlassBlendSpacing(spacing)
    }

    private func setGlassBlendSpacing(_ spacing: CGFloat) {
        guard (glassGroup.effect as? UIGlassContainerEffect)?.spacing != spacing else { return }
        let effect = UIGlassContainerEffect()
        effect.spacing = spacing
        glassGroup.effect = effect
    }

    @objc private func sendTapped() {
        relaxPress(neckAtOnce: true)
        if showsStop {
            if !isSending { onStopHint?() }
        } else {
            onSend?()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The button's constraints live inside two effect views; settle their
        // child layout before converting its frame into the overlay's space.
        glassGroup.layoutIfNeeded()
        updateThinkingGeometry()
        layoutStopHoldAdornment()
    }

    private func layoutStopHoldAdornment() {
        let outset = ComposerMetrics.stopHoldRingGap + ComposerMetrics.stopHoldRingWidth
        stopHoldAdornment.frame = sendButton.convert(sendButton.bounds, to: self).insetBy(dx: -outset, dy: -outset)
        let bounds = stopHoldAdornment.bounds.insetBy(dx: ComposerMetrics.stopHoldRingWidth / 2,
                                                    dy: ComposerMetrics.stopHoldRingWidth / 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY),
            radius: max(0, bounds.width / 2), startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        let ink = AgentPagePalette.UIColors.ink.resolvedColor(with: traitCollection).cgColor
        for layer in [stopHoldTrack, stopHoldRing] {
            layer.frame = stopHoldAdornment.bounds
            layer.path = path
            layer.strokeColor = ink
        }
        CATransaction.commit()
    }

    private let stopRamp = Haptics.HoldRamp(duration: HoldToConfirm.stopDuration)

    func beginStopHold() {
        guard showsStop, !isSending else { return }
        stopHoldIsPressed = true
        layoutStopHoldAdornment()
        stopHoldAdornment.isHidden = false
        stopRamp.begin()
        let fill = CABasicAnimation(keyPath: "strokeEnd")
        fill.preferredFrameRateRange = AppFrameRate.standard
        fill.fromValue = 0
        fill.toValue = 1
        fill.duration = HoldToConfirm.stopDuration
        fill.timingFunction = CAMediaTimingFunction(name: .linear)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stopHoldRing.strokeEnd = 1
        CATransaction.commit()
        stopHoldRing.add(fill, forKey: "hold")
    }

    /// Snapshots read model layers, not the running animation's presentation.
    /// Freeze a fraction for render tests without changing hold recognition.
    func setStopHoldProgressForTesting(_ progress: CGFloat) {
        layoutStopHoldAdornment()
        stopHoldAdornment.isHidden = false
        stopHoldRing.removeAnimation(forKey: "hold")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stopHoldRing.strokeEnd = min(1, max(0, progress))
        CATransaction.commit()
    }

    private func resetStopHoldRing() {
        stopRamp.cancel()
        stopHoldIsPressed = false
        stopHoldAdornment.isHidden = true
        stopHoldRing.removeAnimation(forKey: "hold")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stopHoldRing.strokeEnd = 0
        CATransaction.commit()
    }

    @objc private func stopHoldChanged(_ gesture: UILongPressGestureRecognizer) {
        updateStopHold(gesture.state)
    }

    func updateStopHold(_ state: UIGestureRecognizer.State) {
        switch state {
        case .began:
            guard showsStop, !isSending, stopHoldIsPressed else { return }
            stopRamp.complete()
            resetStopHoldRing()
            onStop?()
        case .ended, .cancelled, .failed:
            resetStopHoldRing()
        default: break
        }
    }

    @objc private func accessibleStop(_ action: UIAccessibilityCustomAction) -> Bool {
        requestStopConfirmation()
    }

    private func requestStopConfirmation() -> Bool {
        guard showsStop, !isSending, let onConfirmStop else { return false }
        let runID = stopRunID
        var confirmed = false
        onConfirmStop { [weak self] in
            guard let self, !confirmed, self.showsStop, !self.isSending, self.stopRunID == runID else { return }
            confirmed = true
            self.onStop?()
        }
        return true
    }

    /// Gives the leading control the menu it should show now: the choice of
    /// Photos or Files for a session that takes both, a single line saying why
    /// the avatar can't attach anything, or none, when a tap acts directly.
    private func applyLeadingMenu() {
        let wanted: LeadingMenu
        if leadingAvatar != nil, onCreatureTap != nil {
            // The creature opens the screen's own panel instead of a menu.
            wanted = .none
        } else if explainsUnavailableAttachments, let reason = attachUnavailableReason {
            wanted = .unavailable(reason)
        } else if attachmentSources == .photosAndFiles {
            wanted = .sources
        } else {
            wanted = .none
        }
        guard wanted != leadingMenu else { return }
        leadingMenu = wanted
        switch wanted {
        case .none:
            attachButton.menu = nil
            attachButton.showsMenuAsPrimaryAction = false
        case .sources:
            attachButton.menu = UIMenu(children: [
                UIAction(title: String(localized: .Chat.composerPhotos), image: UIImage(systemName: "photo")) { [weak self] _ in
                    self?.onChooseAttachmentSource?(.photos)
                },
                UIAction(title: String(localized: .Chat.composerFiles), image: UIImage(systemName: "paperclip")) { [weak self] _ in
                    self?.onChooseAttachmentSource?(.files)
                },
            ])
            attachButton.showsMenuAsPrimaryAction = true
        case let .unavailable(reason):
            // The menu's one line is disabled, so it reads as the reason
            // nothing can be attached, not as an option the reader can pick.
            attachButton.menu = UIMenu(children: [
                UIAction(title: reason, attributes: .disabled) { _ in },
            ])
            attachButton.showsMenuAsPrimaryAction = true
        }
    }

    /// The chrome's visual state: which controls exist, whether they are busy,
    /// and which files are staged. Layout state travels separately through
    /// setLayout; the two agree because the coordinator feeds both from the
    /// same source.
    func setChrome(
        attachOffered: Bool,
        attachEnabled: Bool,
        attachmentSources: ComposerAttachmentSources,
        attachUnavailableReason: String? = nil,
        hasSendControl: Bool,
        isSending: Bool,
        attachments: [StagedComposerAttachment],
        showsStop: Bool = false,
        stopRunID: String? = nil
    ) {
        let wasShown = showsLeadingControl
        self.attachOffered = attachOffered
        self.attachEnabled = attachEnabled
        self.attachmentSources = attachmentSources
        self.attachUnavailableReason = attachUnavailableReason
        leadingControlShownOrHidden()
        applyLeadingMenu()
        let placementChanged = wasShown != showsLeadingControl
        sendButton.isHidden = !hasSendControl
        sendButton.accessibilityLabel = showsStop ? String(localized: .Chat.composerStop) : String(localized: .Chat.writingSend)
        if self.showsStop != showsStop || self.stopRunID != stopRunID || isSending {
            stopHoldRecognizer.isEnabled = false
            resetStopHoldRing()
        }
        self.showsStop = showsStop
        self.stopRunID = stopRunID
        stopHoldRecognizer.isEnabled = showsStop && !isSending
        sendButton.accessibilityHint = showsStop ? String(localized: .Chat.composerStopHold) : nil
        sendButton.accessibilityCustomActions = showsStop
            ? [UIAccessibilityCustomAction(name: String(localized: .Chat.composerStopReply), target: self, selector: #selector(accessibleStop))] : nil
        sendButton.confirmStop = showsStop ? { [weak self] in _ = self?.requestStopConfirmation() } : nil
        var configuration = sendButton.configuration ?? .plain()
        configuration.image = isSending ? nil : (showsStop ? Self.stopImage : Self.sendImage)
        sendButton.configuration = configuration
        let sendingChanged = isSending != self.isSending
        if sendingChanged {
            self.isSending = isSending
            sendButton.isEnabled = !isSending
            if isSending {
                sendSpinner.startAnimating()
            } else {
                sendSpinner.stopAnimating()
            }
        }
        if !isSending || !hasSendControl || showsStop { placeSendSpinner(in: sendButton) }
        if attachments != self.attachments || sendingChanged {
            self.attachments = attachments
            rebuildTray()
            scheduleSendInkPreparation()
        }
        guard placementChanged else { return }
        applyPlacement()
        reportHeight()
    }

    private func placeSendSpinner(in host: UIView) {
        guard sendSpinner.superview !== host else { return }
        sendSpinner.removeFromSuperview()
        host.addSubview(sendSpinner)
        NSLayoutConstraint.activate([
            sendSpinner.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            sendSpinner.centerYAnchor.constraint(equalTo: host.centerYAnchor),
        ])
        sendSpinnerDisc.isHidden = host !== sendSpinnerDisc
        host.layoutIfNeeded()
    }

    func setLayout(
        editing: Bool,
        stacked: Bool,
        hasSendControl: Bool,
        hasAttachments: Bool
    ) {
        setLayout(
            editing: editing, stacked: stacked, hasSendControl: hasSendControl,
            attachmentRow: hasAttachments ? .files : .none)
    }

    func setLayout(
        editing: Bool,
        stacked: Bool,
        hasSendControl: Bool,
        attachmentRow: ComposerAttachmentRow
    ) {
        guard editing != self.editing || stacked != self.stacked
            || hasSendControl != self.hasSendControl
            || attachmentRow != self.attachmentRow else { return }
        // A restored draft can start wide on the first layout. There is no
        // previous on-screen frame to animate it from.
        let animates = editing != self.editing && bounds.width > 0 && window != nil
        self.editing = editing
        self.stacked = stacked
        self.hasSendControl = hasSendControl
        self.attachmentRow = attachmentRow
        if animates {
            // Focus changes ride the keyboard's own travel: one animation block
            // moves every surface in the bar together, so the halves of the bar
            // can no longer adopt a margin on different schedules.
            UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseInOut) {
                self.applyPlacement()
                self.layoutIfNeeded()
            }
        } else {
            applyPlacement()
        }
        reportHeight()
    }

    func setTextHeight(_ height: CGFloat) {
        guard height != textHeight else { return }
        textHeight = height
        fieldHeight?.constant = height
        applyPlacement()
        reportHeight()
    }

    private func applyPlacement() {
        let margin = ComposerMetrics.sideMargin(editing: editing)
        let row = ComposerMetrics.rowHeight(textHeight: textHeight, stacked: stacked)
        // The text's trailing inset relative to the capsule's own edge: the
        // shared metric measures from the bar's edge, which includes the side
        // margin the capsule already starts after.
        let trailingInset = ComposerMetrics.textTrailing(
            editing: editing,
            stacked: stacked,
            hasSendControl: hasSendControl || usesChatTextWidth) - margin
        // The views and anchors don't change when a photo tray clears or a
        // control disappears. Leave the constraints installed and move only
        // the edges whose constants or leading anchor have actually changed.
        let alreadyInstalled = placementConstraints != nil
        let placement = placementConstraints ?? makePlacementConstraints()
        placement.attachLeading.constant = margin
        placement.capsuleTrailing.constant = -margin
        placement.atLeadingEdge.constant = margin
        placement.fieldTrailing.constant = -trailingInset - trailingAccessoryWidth
        trailingAccessoryEdge?.constant = -ComposerMetrics.sendControlTrailingInset
            - (hasSendControl ? ComposerMetrics.controlWidth : 0)
        placement.fieldBottom.constant = -(ComposerMetrics.capsuleVerticalInset + (row - textHeight) / 2)
        capsuleTop?.constant = ComposerMetrics.topGap + ThinkingMotion.glassOverhang - heldHeight
        let (leading, other) = showsLeadingControl
            ? (placement.besideAttach, placement.atLeadingEdge) : (placement.atLeadingEdge, placement.besideAttach)

        // The staged-file row is sized from the attachment kind, not the chips.
        trayHeight?.constant = ComposerMetrics.attachmentTrayHeight(for: attachmentRow)
        trayTop?.constant = ComposerMetrics.attachmentTrayTop(for: attachmentRow)
        trayLeading?.constant = ComposerMetrics.attachmentTrayLeading(for: attachmentRow)
        trayTrailing?.constant = -ComposerMetrics.attachmentTrayLeading(for: attachmentRow)
        if !alreadyInstalled {
            placementConstraints = placement
            NSLayoutConstraint.activate(placement.all + [leading])
        } else if !leading.isActive {
            other.isActive = false
            leading.isActive = true
        }
        let (textPlacement, unusedTextPlacement) = usesChatTextWidth
            ? (placement.chatTextWidth, placement.fieldLeading) : (placement.fieldLeading, placement.chatTextWidth)
        if !textPlacement.isActive {
            unusedTextPlacement.isActive = false
            textPlacement.isActive = true
        }
    }

    private func makePlacementConstraints() -> PlacementConstraints {
        let glass = glassGroup.contentView
        let attachLeading = attachButton.leadingAnchor.constraint(equalTo: glass.leadingAnchor)
        let capsuleTrailing = capsule.trailingAnchor.constraint(equalTo: glass.trailingAnchor)
        let fieldTrailing = field.trailingAnchor.constraint(equalTo: capsule.contentView.trailingAnchor)
        let fieldLeading = field.leadingAnchor.constraint(
            equalTo: capsule.contentView.leadingAnchor, constant: ComposerMetrics.capsuleInset)
        // Constraining the width instead of its leading edge leaves room for
        // the leading control even when there isn't one beside the draft.
        let chatTextWidth = field.widthAnchor.constraint(
            equalTo: widthAnchor, constant: ComposerMetrics.chatTextWidth(pageWidth: 0))
        let fieldBottom = field.bottomAnchor.constraint(equalTo: capsule.contentView.bottomAnchor)
        // A send can hold the glass taller than its draft for a moment while
        // the field shrinks back to one line (`setHeldHeight`).
        let capsuleTop = capsule.topAnchor.constraint(equalTo: glass.topAnchor)
        self.capsuleTop = capsuleTop
        let constraints = [
            attachLeading,
            // Both controls sit at the BOTTOM of the bar rather than centred in
            // it. A tall draft grows the capsule upward, and a centred control
            // rides up with it and away from the thumb that reaches for it; the
            // reference keeps them level with the last line of text.
            attachButton.bottomAnchor.constraint(equalTo: capsule.bottomAnchor),
            attachButton.widthAnchor.constraint(
                equalToConstant: ComposerMetrics.attachControlDiameter),
            attachButton.heightAnchor.constraint(
                equalToConstant: ComposerMetrics.attachControlDiameter),
            capsuleTrailing,
            capsuleTop,
            capsule.bottomAnchor.constraint(
                equalTo: glassGroup.contentView.bottomAnchor,
                constant: -ComposerMetrics.bottomGap),
            fieldTrailing,
            fieldBottom,
            sendButton.trailingAnchor.constraint(
                equalTo: capsule.contentView.trailingAnchor,
                constant: -ComposerMetrics.sendControlTrailingInset),
            sendButton.widthAnchor.constraint(equalToConstant: ComposerMetrics.controlWidth),
            sendButton.heightAnchor.constraint(equalToConstant: ComposerMetrics.controlWidth),
            sendButton.bottomAnchor.constraint(
                equalTo: capsule.contentView.bottomAnchor,
                constant: -ComposerMetrics.capsuleVerticalInset),
        ]
        return PlacementConstraints(all: constraints, attachLeading: attachLeading, capsuleTrailing: capsuleTrailing,
            besideAttach: capsule.leadingAnchor.constraint(equalTo: attachButton.trailingAnchor, constant: ComposerMetrics.controlSpacing),
            atLeadingEdge: capsule.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            fieldTrailing: fieldTrailing, fieldLeading: fieldLeading, chatTextWidth: chatTextWidth,
            fieldBottom: fieldBottom)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        // A command row's chip and Run take their own taps; the text behind
        // them is hidden.
        if commandRow != nil { return hit }
        // So do the voice strip's buttons.
        if voiceStripIfLoaded?.superview != nil { return hit }
        if let trailingAccessory, field.alpha == 0 || hit?.isDescendant(of: trailingAccessory) == true { return hit }
        if let control = hit as? UIControl, control.isDescendant(of: field) { return control }
        guard hit !== field, textReach.contains(point) else {
            return hit
        }
        return field
    }

    /// Where a tap means "start writing".
    ///
    /// The field is only as tall as its text, so inside a capsule it leaves a
    /// margin on every side that looks like part of the field and did nothing
    /// when tapped. The reach is the capsule's own interior: the field's frame
    /// grown by the padding between it and the capsule's edge, plus the centring
    /// space above and below a single line.
    ///
    /// Grown from the FIELD'S OWN FRAME — converted into this container's space,
    /// since the field lives inside the capsule — rather than recomputed from
    /// layout constants, so it can never describe a bar that is not the current
    /// one. The trailing side stops short of a send control when there is one,
    /// because a reach that covers a button swallows its taps.
    private var textReach: CGRect {
        let row = ComposerMetrics.rowHeight(textHeight: textHeight, stacked: stacked)
        let vertical = ComposerMetrics.capsuleVerticalInset + max(0, row - textHeight) / 2
        let trailing = hasSendControl && !stacked
            ? ComposerMetrics.controlSpacing / 2
            : ComposerMetrics.capsuleInset
        let frame = field.convert(field.bounds, to: self)
        return CGRect(
            x: frame.minX - ComposerMetrics.capsuleInset,
            y: frame.minY - vertical,
            width: frame.width + ComposerMetrics.capsuleInset + trailing,
            height: frame.height + vertical * 2)
    }

    /// The live region that redirects a capsule tap into the text field.
    ///
    /// Exposed within the app module so the send lifecycle can be tested against
    /// the exact hit-testing geometry instead of reconstructing it from constants.
    var currentTapRedirectRegion: CGRect { textReach }

    #if DEBUG
    var capsuleTopConstraintForTesting: NSLayoutConstraint? { capsuleTop }
    #endif

    var requiredHeight: CGFloat {
        ComposerMetrics.capsuleBandHeight(
            textHeight: textHeight,
            editing: editing,
            stacked: stacked,
            attachmentRow: attachmentRow)
    }

    private func reportHeight() {
        // The text row follows measured content. The screen adds the fixed
        // attachment-row height from its attachment state immediately, because
        // this callback may arrive before that state reaches the view.
        onHeightChange?(ComposerMetrics.capsuleBandHeight(
            textHeight: textHeight,
            editing: editing,
            stacked: stacked,
            hasAttachments: false))
    }

    private func rebuildTray() {
        tray.configure(attachments: attachments, removalEnabled: !isSending)
        tray.isHidden = attachments.isEmpty
    }
}

/// Stands a screen's message bar in the screen's own page, on the keyboard.
///
/// The bar is an ordinary subview of the page, with its bottom on the page's
/// keyboard layout guide: the keyboard's top edge while a keyboard is up, and
/// the top of the home indicator's inset while none is. iOS animates the
/// guide with the keyboard and moves it with the finger while a drag takes
/// the keyboard down, so nothing else moves the bar. Being part of the page,
/// the bar slides with the page, sits under whatever covers the page, and
/// takes no touches beyond the ones it draws.
///
/// The guide's dismiss padding is the bar's height. A drag in the page's
/// transcript then starts taking the keyboard down as the finger crosses the
/// bar's top edge, rather than once it reaches the keyboard.
@MainActor
enum ComposerPagePlacement {
    /// Adds `bar` to `page`, standing on the page's keyboard guide, and
    /// returns the constraint that holds the bar's height.
    static func install(_ bar: UIView, in page: UIView, height: CGFloat) -> NSLayoutConstraint {
        bar.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(bar)
        let heightConstraint = bar.heightAnchor.constraint(equalToConstant: height)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: page.keyboardLayoutGuide.topAnchor),
            heightConstraint,
        ])
        page.keyboardLayoutGuide.keyboardDismissPadding = height
        return heightConstraint
    }

    /// Gives the bar a new height, and moves where a drag starts taking the
    /// keyboard down along with its top edge.
    ///
    /// The page is laid out at once, in the turn that changed the height. The
    /// screen sets the transcript's clearance from the same height in this
    /// turn, and the clearance takes effect without a layout pass; a bar left
    /// to the next pass was drawn a frame at its old height, with the new
    /// line inside the old capsule and the transcript already moved.
    static func setHeight(_ height: CGFloat, of constraint: NSLayoutConstraint, in page: UIView) {
        page.keyboardLayoutGuide.keyboardDismissPadding = height
        guard constraint.constant != height else { return }
        constraint.constant = height
        page.layoutIfNeeded()
    }

    /// How far above the page's bottom edge the bar stands: the keyboard's
    /// overlap with the page while a keyboard is up, and the home indicator's
    /// inset while none is.
    ///
    /// Read during the page's layout, this is where that layout pass places
    /// the bar. What a screen sets from it in the same pass, such as the
    /// transcript's clearance, therefore moves with the keyboard's animation
    /// and with a drag, frame for frame.
    static func bottomInset(of page: UIView) -> CGFloat {
        max(0, page.bounds.maxY - page.keyboardLayoutGuide.layoutFrame.minY)
    }
}

extension ScreenComposerContainer: UIGestureRecognizerDelegate {
    /// The leading control's own menu waits for the voice hold to fail, so a
    /// tap still opens it and a hold records instead of opening it.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === voiceHoldRecognizer && otherGestureRecognizer.view === attachButton
    }
}

/// What the send effect's prepared pictures were drawn from, so a picture is
/// used only while the draft and the field still match it.
private struct SendInkKey: Equatable {
    let words: NSAttributedString
    let fieldSize: CGSize
    let attachments: [UUID]
    let trayWidth: CGFloat
}

extension ScreenComposerContainer: SendMorph.Stage {
    var behindGlass: UIView {
        if let morphBehind { return morphBehind }
        let plane = UIView(frame: bounds)
        plane.isUserInteractionEnabled = false
        plane.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        insertSubview(plane, belowSubview: glassGroup)
        morphBehind = plane
        return plane
    }

    /// Gives the capsule the glass the send effect needs while it runs, and
    /// today's interactive glass otherwise. Changed only when the choice
    /// changes, so the glass isn't rebuilt under a press.
    func applySendEffectGlass() {
        let runs = runsSendEffect
        let colour = SendEffectSettings.shared.colour
        guard runs != glassRunsSendEffect || (runs && colour != glassColour) else { return }
        glassRunsSendEffect = runs
        glassColour = colour
        capsule.effect = SendMorph.capsuleGlass(sendEffect: runs, colour: colour)
        if !runs {
            inkPreparation?.cancel()
            inkPreparation = nil
            preparedInk = nil
        }
    }

    #if DEBUG
    /// Whether any of the send effect's views, prepared pictures, press swell
    /// or glass exist, for tests that a composer without the effect sends
    /// exactly as before.
    var holdsSendEffectState: Bool {
        morphBehind != nil || preparedInk != nil || inkPreparation != nil
            || capsule.transform != .identity || glassRunsSendEffect
    }
    #endif

    func holdPlaceholderBack(_ hold: Bool) {
        flightHoldsPlaceholder = hold
        applyPlaceholderHold()
    }

    func setHeldHeight(_ extra: CGFloat, layout: Bool) {
        guard heldHeight != extra else { return }
        heldHeight = extra
        capsuleTop?.constant = ComposerMetrics.topGap + ThinkingMotion.glassOverhang - extra
        if layout { layoutIfNeeded() }
    }

    /// How much taller the capsule is now than it will be once the field is
    /// cleared to an empty single line with nothing staged.
    var heightAboveResting: CGFloat {
        max(0, capsule.bounds.height - ComposerMetrics.restingCapsuleHeight)
    }

    /// Where the send effect starts, read before the field clears.
    func sendMorphSource(in page: UIView) -> SendMorph.Source? {
        guard window != nil, page.window === window, !isHidden, alpha > 0,
              !field.bounds.isEmpty, !capsule.bounds.isEmpty else { return nil }
        let capsuleFrame = capsule.convert(capsule.bounds, to: page)
        return SendMorph.Source(
            capsule: capsuleFrame,
            capsuleRadius: min(capsuleFrame.height / 2, ComposerMetrics.capsuleMaximumCornerRadius),
            field: field.convert(field.bounds, to: page),
            wordsScaleToBubble: UserMessageBubbleView.fontSize / ComposerMetrics.pointSize,
            hasAttachments: !attachments.isEmpty)
    }

    /// Draws the send effect's pictures soon, once typing pauses, so the tap
    /// finds them ready.
    func scheduleSendInkPreparation() {
        guard runsSendEffect else { return }
        inkPreparation?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.prepareSendInk() }
        inkPreparation = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Draws the send effect's pictures now, unless the ones drawn already
    /// match the draft.
    func prepareSendInk() {
        inkPreparation?.cancel()
        inkPreparation = nil
        guard runsSendEffect, window != nil else { return }
        let key = sendInkKey
        guard preparedInk?.key != key else { return }
        preparedInk = (key, drawSendInk())
    }

    /// The pictures for the draft as it is now: the prepared ones when they
    /// still match, drawn now otherwise.
    func sendInk(in page: UIView) -> SendMorph.Ink {
        let key = sendInkKey
        var ink: SendMorph.Ink
        if let prepared = preparedInk, prepared.key == key {
            ink = prepared.ink
        } else {
            ink = drawSendInk()
        }
        if let tray = ink.tray {
            ink.tray = (tray.image, self.tray.convert(self.tray.bounds, to: page))
        }
        return ink
    }

    private var sendInkKey: SendInkKey {
        SendInkKey(words: NSAttributedString(attributedString: field.attributedText ?? NSAttributedString()),
                   fieldSize: field.bounds.size, attachments: attachments.map(\.id),
                   trayWidth: tray.bounds.width)
    }

    private func drawSendInk() -> SendMorph.Ink {
        var ink = SendMorph.Ink()
        ink.words = SendMorph.wordsPicture(of: field)
        if ink.words != nil {
            ink.lines = SendMorph.lines(of: field)
            ink.oneColour = SendMorph.wordsAreOneColour(field)
            ink.row = predictSentRowWords?()
        } else if field.hasText {
            // A draft longer than the field shows, whose picture would be cut:
            // the effect flies the words in the row's layout from the release.
            ink.row = predictSentRowWords?()
        }
        if !attachments.isEmpty, !tray.isHidden, !tray.bounds.isEmpty {
            // The remove buttons don't go under the glass with the photos.
            let buttons = tray.chips.map(\.removeButton).filter { !$0.isHidden }
            buttons.forEach { $0.isHidden = true }
            let format = UIGraphicsImageRendererFormat(for: traitCollection)
            let image = UIGraphicsImageRenderer(bounds: tray.bounds, format: format).image { context in
                tray.layer.render(in: context.cgContext)
            }
            buttons.forEach { $0.isHidden = false }
            ink.tray = (image, .zero)
        }
        return ink
    }
}

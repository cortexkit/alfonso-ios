import UIKit

/// Literal HTML source with the same note actions as a markdown attachment.
/// Selections map straight to the file's bytes; parsing markdown here would
/// hide syntax and attach notes to a different passage than the reader selected.
final class ReviewableSourceView: ReviewSelectionTextView {
    private static let sourceFont = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    init(model: ReviewReaderModel, marks: [ReviewMark], note: @escaping (ReviewNoteKind, MarkdownAnchor) -> Void) {
        super.init(text: Self.drawn(file: model.file, marks: marks), writable: { model.canWrite },
                   anchor: { Self.anchor(selection: $0, file: model.file) }, note: note)
        lineHeight = Self.sourceFont.lineHeight
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    static func drawn(file: String, marks: [ReviewMark]) -> NSAttributedString {
        let text = NSMutableAttributedString(string: file, attributes: [
            .font: Self.sourceFont, .foregroundColor: AgentPagePalette.UIColors.ink,
        ])
        for mark in marks {
            guard let bytes = mark.byteRange, let range = Self.textRange(bytes: bytes, file: file) else { continue }
            text.addAttributes(noteHighlight, range: range)
        }
        return text
    }

    static func width(file: String, atLeast width: CGFloat) -> CGFloat {
        max(width, (file as NSString).size(withAttributes: [.font: sourceFont]).width + 1)
    }

    static func anchor(selection: NSRange, file: String) -> MarkdownAnchor? {
        guard selection.length > 0, let range = Range(selection, in: file) else { return nil }
        let start = file.utf8.distance(from: file.utf8.startIndex, to: range.lowerBound)
        let end = file.utf8.distance(from: file.utf8.startIndex, to: range.upperBound)
        return try? MarkdownAnchor.make(file: file, byteRange: start..<end)
    }

    nonisolated static func textRange(bytes: Range<Int>, file: String) -> NSRange? {
        guard bytes.lowerBound >= 0, bytes.upperBound <= file.utf8.count,
              let start = String.Index(file.utf8.index(file.utf8.startIndex, offsetBy: bytes.lowerBound), within: file),
              let end = String.Index(file.utf8.index(file.utf8.startIndex, offsetBy: bytes.upperBound), within: file)
        else { return nil }
        return NSRange(start..<end, in: file)
    }

}

/// Uses the system selection and Copy menu, adding note actions only when the document can take them.
class ReviewSelectionTextView: UITextView, UITextViewDelegate {
    var accessibilityCopyBounds: CGRect?
    /// The height of a drawn line without the space after it.
    var lineHeight: CGFloat = 0
    private let writable: () -> Bool
    private let anchor: (NSRange) -> MarkdownAnchor?
    private let note: (ReviewNoteKind, MarkdownAnchor) -> Void

    init(text: NSAttributedString, writable: @escaping () -> Bool = { false },
         anchor: @escaping (NSRange) -> MarkdownAnchor? = { _ in nil },
         note: @escaping (ReviewNoteKind, MarkdownAnchor) -> Void = { _, _ in }) {
        self.writable = writable
        self.anchor = anchor
        self.note = note
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        adjustsFontForContentSizeCategory = false
        attributedText = text
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var accessibilityLabel: String? {
        get { accessibilityCopyBounds == nil ? super.accessibilityLabel : text }
        set { super.accessibilityLabel = newValue }
    }

    override var accessibilityValue: String? {
        get { accessibilityCopyBounds == nil ? super.accessibilityValue : nil }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityFrame: CGRect {
        get { accessibilityCopyBounds.map { UIAccessibility.convertToScreenCoordinates($0, in: self) } ?? super.accessibilityFrame }
        set { super.accessibilityFrame = newValue }
    }

    /// How far down the text the middle of the line is that shows the character
    /// at `offset`, or the first one after it that isn't blank.
    func middle(ofLineAt offset: Int) -> CGFloat? {
        let words = text as NSString
        guard offset >= 0, offset < words.length else { return nil }
        let rest = NSRange(location: offset, length: words.length - offset)
        let ink = words.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, range: rest)
        let shown = ink.location == NSNotFound ? NSRange(location: offset, length: 1) : ink
        // A caret at a wrapped line's start may be drawn at the end of the line
        // before it, so the character's own rectangle is asked for.
        guard let start = position(from: beginningOfDocument, offset: shown.location),
              let end = position(from: start, offset: shown.length),
              let range = textRange(from: start, to: end) else { return nil }
        let rect = firstRect(for: range)
        guard rect.minY.isFinite, !rect.isNull else { return nil }
        return rect.minY + lineHeight / 2
    }

    nonisolated static var noteHighlight: [NSAttributedString.Key: Any] {
        [.underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: AgentPagePalette.UIColors.amber,
         .backgroundColor: AgentPagePalette.UIColors.amberWash]
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard writable(), range.length > 0 else { return UIMenu(children: suggestedActions) }
        let actions = ReviewNoteKind.written.map { kind in
            UIAction(title: kind.title, image: UIImage(systemName: kind.symbol)) { [weak self] _ in
                guard let self, writable(), let passage = anchor(range) else { return }
                selectedRange = NSRange(location: range.location, length: 0)
                note(kind, passage)
            }
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: actions)] + suggestedActions)
    }
}

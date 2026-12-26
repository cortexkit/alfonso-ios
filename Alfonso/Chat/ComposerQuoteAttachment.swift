import UIKit

/// One replacement character gives TextKit an indivisible block. Its view and
/// its measured bounds share the same height, including when the field scrolls.
final class ComposerQuoteAttachment: NSTextAttachment {
    private static let clearImage = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    let quote: String
    @MainActor weak var editor: ComposerTextField?

    init(quote: String) {
        self.quote = quote
        super.init(data: Data(quote.utf8), ofType: "io.cortexkit.inline-quote")
        NSTextAttachment.registerViewProviderClass(ComposerQuoteViewProvider.self, forFileType: "io.cortexkit.inline-quote")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("in-memory draft only") }

    // The provider view draws the quote. TextKit must not draw its fallback
    // file icon underneath that view, through the view's transparent areas.
    override func image(
        for imageBounds: CGRect, attributes: [NSAttributedString.Key: Any],
        location: any NSTextLocation, textContainer: NSTextContainer?
    ) -> UIImage? {
        Self.clearImage
    }

    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> UIImage? {
        Self.clearImage
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
        textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        CGRect(x: 0, y: 0, width: max(1, proposedLineFragment.width), height: ComposerMetrics.quoteCardHeight)
    }

    override func viewProvider(for parentView: UIView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        let provider = ComposerQuoteViewProvider(textAttachment: self, parentView: parentView, textLayoutManager: textContainer?.textLayoutManager, location: location)
        return provider
    }

}

private final class ComposerQuoteViewProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        // TextKit's provider callback is not actor-annotated, but the owning
        // UITextView creates its attachment views on the main thread.
        nonisolated(unsafe) let provider = self
        MainActor.assumeIsolated {
            guard let attachment = provider.textAttachment as? ComposerQuoteAttachment else { return }
            provider.view = ComposerQuoteCard(text: attachment.quote) { [weak attachment] in
                guard let attachment else { return }
                attachment.editor?.removeQuote(attachment)
            }
        }
    }
}

@MainActor
extension ComposerTextField {
        /// UITextView does not consistently mount custom provider views on supported
    /// runtimes. Host them at TextKit's public attachment frames, not at estimated
    /// line offsets, so drawing and selection still use the measured text flow.
    func layoutQuoteAttachmentViews() {
        guard hasQuoteBlocks || !quoteAttachmentViews.isEmpty,
              let manager = textLayoutManager, let content = manager.textContentManager else { return }
        manager.ensureLayout(for: content.documentRange)
        var live: Set<ObjectIdentifier> = []
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
            guard let attachment = value as? ComposerQuoteAttachment,
                  let location = content.location(content.documentRange.location, offsetBy: range.location),
                  let fragment = manager.textLayoutFragment(for: location) else { return }
            let id = ObjectIdentifier(attachment)
            live.insert(id)
            guard let view = quoteAttachmentViews[id] ?? attachment.viewProvider(for: self, location: location, textContainer: textContainer)?.view else { return }
            quoteAttachmentViews[id] = view
            if !view.isDescendant(of: self) { addSubview(view) }
            let frame = fragment.frameForTextAttachment(at: location)
            view.frame = frame.offsetBy(dx: fragment.layoutFragmentFrame.minX + textContainerInset.left,
                                        dy: fragment.layoutFragmentFrame.minY + textContainerInset.top)
        }
        for (id, view) in quoteAttachmentViews where !live.contains(id) {
            view.removeFromSuperview()
            quoteAttachmentViews[id] = nil
        }
        rebuildQuoteAccessibility()
    }

    private func rebuildQuoteAccessibility() {
        guard hasQuoteBlocks else {
            if let original = quoteOriginalAccessibilityIsElement {
                isAccessibilityElement = original
                accessibilityElements = nil
                quoteOriginalAccessibilityIsElement = nil
            }
            return
        }
        if quoteOriginalAccessibilityIsElement == nil { quoteOriginalAccessibilityIsElement = isAccessibilityElement }
        isAccessibilityElement = false
        var elements: [Any] = []
        var comment = ""
        var start: Int?
        var end = 0
        func appendComment() {
            guard let start else { return }
            elements.append(ComposerCommentAccessibilityElement(editor: self,
                range: NSRange(location: start, length: end - start), text: comment))
            comment = ""
        }
        textStorage.enumerateAttributes(in: NSRange(location: 0, length: textStorage.length)) { attributes, range, _ in
            if let attachment = attributes[.attachment] as? ComposerQuoteAttachment {
                if start == nil, !elements.isEmpty {
                    elements.append(ComposerCommentAccessibilityElement(editor: self,
                        range: NSRange(location: max(0, range.location - 1), length: 0), text: ""))
                }
                appendComment()
                start = nil
                if let card = quoteAttachmentViews[ObjectIdentifier(attachment)] as? ComposerQuoteCard {
                    elements.append(ComposerQuoteAccessibilityElement(editor: self, view: card.label))
                    elements.append(ComposerQuoteAccessibilityElement(editor: self, view: card.removeButton, button: card.removeButton))
                }
            } else if attributes[Self.quoteBoundary] == nil {
                if start == nil { start = range.location }
                end = NSMaxRange(range)
                comment += textStorage.attributedSubstring(from: range).string
            }
        }
        appendComment()
        if start == nil {
            elements.append(ComposerCommentAccessibilityElement(editor: self,
                range: NSRange(location: textStorage.length, length: 0), text: ""))
        }
        accessibilityElements = elements
    }

    /// These paragraph breaks belong to block layout, not to the person's text.
    /// Newlines typed by the person carry ordinary typing attributes instead.
    private static let quoteBoundary = NSAttributedString.Key("composer-quote-boundary")

    var quoteParts: [ChatComposerPart] {
        var parts: [ChatComposerPart] = []
        var plain = ""
        func flush() {
            if !plain.isEmpty { parts.append(.text(plain)); plain = "" }
        }
        textStorage.enumerateAttributes(in: NSRange(location: 0, length: textStorage.length)) { attributes, range, _ in
            if let attachment = attributes[.attachment] as? ComposerQuoteAttachment {
                flush()
                parts.append(.quote(attachment.quote))
            } else if attributes[Self.quoteBoundary] == nil {
                // Chips go in as the "@name" text they stand for.
                plain += MentionDraft.plainText(of: textStorage.attributedSubstring(from: range))
            }
        }
        flush()
        return parts
    }

    var hasQuoteBlocks: Bool {
        quoteParts.contains { if case .quote = $0 { return true }; return false }
    }

    private var commentAttributes: [NSAttributedString.Key: Any] {
        [.font: font ?? UIFont.systemFont(ofSize: ComposerMetrics.pointSize),
         .foregroundColor: AgentPagePalette.UIColors.ink]
    }

    func resetQuoteTypingAttributes() { typingAttributes = commentAttributes }

    func pruneQuoteBoundaries() {
        var orphaned: [NSRange] = []
        textStorage.enumerateAttribute(Self.quoteBoundary, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
            guard value != nil else { return }
            for index in range.location..<NSMaxRange(range) {
                let before = index > 0 && textStorage.attribute(.attachment, at: index - 1, effectiveRange: nil) is ComposerQuoteAttachment
                let after = index + 1 < textStorage.length && textStorage.attribute(.attachment, at: index + 1, effectiveRange: nil) is ComposerQuoteAttachment
                if !before && !after { orphaned.append(NSRange(location: index, length: 1)) }
            }
        }
        for range in orphaned { textStorage.removeAttribute(Self.quoteBoundary, range: range) }
    }

    func restoreQuoteParts(_ parts: [ChatComposerPart]) {
        let output = NSMutableAttributedString()
        for part in parts {
            switch part {
            case let .text(text): output.append(NSAttributedString(string: text, attributes: commentAttributes))
            case let .quote(quote): appendBlock(quote, to: output)
            }
        }
        attributedText = output
        resetQuoteTypingAttributes()
    }

    private func appendBlock(_ quote: String, to output: NSMutableAttributedString) {
        var boundary = commentAttributes
        boundary[Self.quoteBoundary] = true
        if output.length > 0 { output.append(NSAttributedString(string: "\n", attributes: boundary)) }
        let attachment = ComposerQuoteAttachment(quote: quote)
        attachment.editor = self
        let block = NSMutableAttributedString(attachment: attachment)
        block.addAttributes(commentAttributes, range: NSRange(location: 0, length: block.length))
        output.append(block)
        output.append(NSAttributedString(string: "\n", attributes: boundary))
    }

    func appendQuoteBlock(_ quote: String) {
        guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !quoteParts.contains(.quote(quote)) else { return }
        let output = NSMutableAttributedString(attributedString: attributedText)
        appendBlock(quote, to: output)
        attributedText = output
        selectedRange = NSRange(location: output.length, length: 0)
        resetQuoteTypingAttributes()
        delegate?.textViewDidChange?(self)
        scrollRangeToVisible(selectedRange)
    }

    func removeQuote(_ attachment: ComposerQuoteAttachment) {
        var found: NSRange?
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) { value, range, stop in
            if value as? ComposerQuoteAttachment === attachment { found = range; stop.pointee = true }
        }
        guard var range = found else { return }
        if range.location > 0, textStorage.attribute(Self.quoteBoundary, at: range.location - 1, effectiveRange: nil) != nil {
            range.location -= 1
            range.length += 1
        }
        if NSMaxRange(range) < textStorage.length,
           textStorage.attribute(Self.quoteBoundary, at: NSMaxRange(range), effectiveRange: nil) != nil { range.length += 1 }
        let separator = range.location > 0 && NSMaxRange(range) < textStorage.length ? "\n\n" : ""
        let caret = selectedRange.location
        textStorage.replaceCharacters(in: range, with: NSAttributedString(string: separator, attributes: commentAttributes))
        let next = caret < range.location ? caret : (caret >= NSMaxRange(range) ? caret - range.length + separator.utf16.count : range.location + separator.utf16.count)
        selectedRange = NSRange(location: min(next, textStorage.length), length: 0)
        resetQuoteTypingAttributes()
        delegate?.textViewDidChange?(self)
    }

    /// Backspace against a block's paragraph boundary does nothing. Selecting
    /// the whole attachment and deleting it, or using its remove button, works.
    func allowsQuoteEdit(in range: NSRange, replacementText: String) -> Bool {
        guard range.location <= textStorage.length, range.length <= textStorage.length - range.location else { return false }
        if range.length == 0 {
            if range.location < textStorage.length,
               textStorage.attribute(.attachment, at: range.location, effectiveRange: nil) is ComposerQuoteAttachment {
                return replacementText == "\n"
            }
            if range.location > 0,
               textStorage.attribute(.attachment, at: range.location - 1, effectiveRange: nil) is ComposerQuoteAttachment { return false }
            return true
        }
        var block = false
        var boundary = false
        textStorage.enumerateAttributes(in: range) { attributes, _, _ in
            block = block || attributes[.attachment] is ComposerQuoteAttachment
            boundary = boundary || attributes[Self.quoteBoundary] != nil
        }
        if block { return replacementText.isEmpty && selectedRange.length > 0 }
        return !boundary
    }
}

/// The editor owns these elements; provider views stay out of the native
/// accessibility subtree so each quote and remove control has only one route.
@MainActor
private final class ComposerQuoteAccessibilityElement: UIAccessibilityElement {
    private weak var button: UIButton?

    init(editor: ComposerTextField, view: UIView, button: UIButton? = nil) {
        self.button = button
        super.init(accessibilityContainer: editor)
        accessibilityLabel = view.accessibilityLabel
        accessibilityTraits = button == nil ? .staticText : .button
        accessibilityFrameInContainerSpace = view.convert(view.bounds, to: editor)
    }

    override func accessibilityActivate() -> Bool {
        guard let button, button.isEnabled else { return false }
        button.sendActions(for: .touchUpInside)
        return true
    }
}

/// VoiceOver can focus a comment independently of the quote controls and activate
/// it to place the native editor's insertion point at that comment's end.
@MainActor
private final class ComposerCommentAccessibilityElement: UIAccessibilityElement {
    private weak var editor: ComposerTextField?
    private let range: NSRange

    init(editor: ComposerTextField, range: NSRange, text: String) {
        self.editor = editor
        self.range = range
        super.init(accessibilityContainer: editor)
        accessibilityLabel = text.isEmpty ? editor.placeholder : text
        accessibilityTraits = .staticText
        if let first = editor.position(from: editor.beginningOfDocument, offset: range.location),
           let last = editor.position(from: first, offset: range.length),
           let textRange = editor.textRange(from: first, to: last) {
            let rectangles = editor.selectionRects(for: textRange).map(\.rect)
            let frame = rectangles.reduce(CGRect.null) { $0.union($1) }
            accessibilityFrameInContainerSpace = frame.isNull ? editor.caretRect(for: last) : frame
        }
    }

    override func accessibilityActivate() -> Bool {
        guard let editor else { return false }
        editor.selectedRange = NSRange(location: min(NSMaxRange(range), editor.textStorage.length), length: 0)
        return editor.becomeFirstResponder()
    }
}

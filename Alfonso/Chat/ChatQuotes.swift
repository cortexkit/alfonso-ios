import UIKit

enum ChatComposerPart: Equatable {
    case text(String)
    case quote(String)
}

/// The editor keeps quote payloads separate from their two-line previews.
enum ChatQuotes {
    static func normalized(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 2_000 ? String(trimmed.prefix(2_000)) + "…" : trimmed
    }

    static func message(parts: [ChatComposerPart]) -> String {
        parts.compactMap { part -> String? in
            switch part {
            case let .text(text):
                return text.isEmpty ? nil : text
            case let .quote(text):
                let quote = normalized(text)
                guard !quote.isEmpty else { return nil }
                return quote.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines).map { line in
                    line.trimmingCharacters(in: .whitespaces).isEmpty ? ">" : "> " + line
                }.joined(separator: "\n")
            }
        }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Only transcript rows receive a quote destination. Reused prose views elsewhere
/// keep their system menu without offering an action that has nowhere to write.
@MainActor
enum ChatQuoteMenu {
    static let attachmentText = NSAttributedString.Key("chat-quote-text")

    /// Attachment characters occupy one selectable position but draw a name or
    /// label. Expand only the attachments inside the selected range, without
    /// changing the text view's UTF-16 selection offsets.
    private static func selectedText(_ text: NSAttributedString, range: NSRange) -> String {
        let selected = text.attributedSubstring(from: range)
        let output = NSMutableString(string: selected.string)
        selected.enumerateAttributes(in: NSRange(location: 0, length: selected.length), options: .reverse) { attributes, range, _ in
            if let mention = attributes[.attachment] as? MentionChipAttachment {
                output.replaceCharacters(in: range, with: "@" + mention.target.name)
            } else if attributes[.attachment] != nil, let label = attributes[attachmentText] as? String {
                output.replaceCharacters(in: range, with: label)
            }
        }
        return output as String
    }

    /// `report` belongs to words that a Fonso wrote, and stands last.
    static func menu(
        textView: UITextView, ranges: [NSValue], suggestedActions: [UIMenuElement],
        quote: ((String) -> Void)?, report: ((String) -> Void)? = nil
    ) -> UIMenu {
        guard quote != nil || report != nil else { return UIMenu(children: suggestedActions) }
        let text = textView.attributedText ?? NSAttributedString()
        let selections = ranges.compactMap { value -> String? in
            let range = value.rangeValue
            guard range.location != NSNotFound, range.length > 0,
                  range.location <= text.length, range.length <= text.length - range.location else { return nil }
            return selectedText(text, range: range)
        }
        let selection = selections.joined(separator: "\n")
        guard !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return UIMenu(children: suggestedActions)
        }
        let last = report.map { report in
            [UIAction(title: String(localized: .Reports.reportAction), image: UIImage(systemName: "exclamationmark.bubble")) { _ in report(selection) }]
        } ?? []
        guard let quote else { return UIMenu(children: suggestedActions + last) }
        let action = UIAction(title: String(localized: .Chat.writtenQuote), image: UIImage(systemName: "text.quote")) { _ in quote(selection) }
        func inserting(_ elements: [UIMenuElement]) -> (elements: [UIMenuElement], inserted: Bool) {
            var result = elements
            for (index, element) in elements.enumerated() {
                if let command = element as? UICommand,
                   command.action == #selector(UIResponderStandardEditActions.copy(_:)) {
                    result.insert(action, at: index + 1)
                    return (result, true)
                }
                if let copy = element as? UIAction,
                   copy.identifier.rawValue == "com.apple.menu.standard.copy" || copy.title == String(localized: .Chat.messageCopy) {
                    result.insert(action, at: index + 1)
                    return (result, true)
                }
                if let menu = element as? UIMenu {
                    let nested = inserting(menu.children)
                    if nested.inserted {
                        result[index] = menu.replacingChildren(nested.elements)
                        return (result, true)
                    }
                }
            }
            return (result, false)
        }
        let result = inserting(suggestedActions)
        return UIMenu(children: (result.inserted ? result.elements : result.elements + [action]) + last)
    }
}

/// Shared ink, indent and rule for quoted words in cards and selectable Markdown.
enum ChatQuoteStyle {
    static let barWidth: CGFloat = 2
    static let indent: CGFloat = 12
    static let attribute = NSAttributedString.Key("chat-block-quote")

    static func apply(to text: NSMutableAttributedString) {
        let range = NSRange(location: 0, length: text.length)
        text.addAttributes([
            .foregroundColor: AgentPagePalette.UIColors.inkSoft,
            attribute: true,
        ], range: range)
        text.enumerateAttribute(.paragraphStyle, in: range) { value, range, _ in
            let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            style.firstLineHeadIndent += indent
            style.headIndent += indent
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    static func restoreInk(in text: NSMutableAttributedString) {
        text.enumerateAttribute(attribute, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { text.addAttribute(.foregroundColor, value: AgentPagePalette.UIColors.inkSoft, range: range) }
        }
    }
}

/// A text container that can be told to keep its height unlimited.
///
/// When a text view gets taller, UIKit limits its container to the new height,
/// and `QuoteTextView` lifts the limit again. Each change lays the whole text
/// out again, which a live reply would pay for at every new line.
private final class QuoteTextContainer: NSTextContainer {
    var staysUnlimited = false

    override var size: CGSize {
        get { super.size }
        set {
            let height = staysUnlimited ? CGFloat.greatestFiniteMagnitude : newValue.height
            let size = CGSize(width: newValue.width, height: height)
            if !staysUnlimited || size != super.size { super.size = size }
        }
    }
}

@MainActor
class QuoteTextView: UITextView {
    /// Keeps the laid-out text while the view only gets taller.
    func keepLayoutWhenGrowing() {
        guard let container = textContainer as? QuoteTextContainer, !container.staysUnlimited else { return }
        container.staysUnlimited = true
        container.heightTracksTextView = false
        container.size.height = .greatestFiniteMagnitude
    }

    func clearSelectionForReuse() {
        if isFirstResponder { resignFirstResponder() }
        if selectedRange.length != 0 { selectedRange = NSRange(location: 0, length: 0) }
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        if let textContainer {
            super.init(frame: frame, textContainer: textContainer)
        } else {
            // TextKit 2 can leave the end of a tall, non-scrolling message
            // unlaid out even when sizeThatFits reports its complete height.
            // Use TextKit 1 from construction for both measurement and display,
            // rather than switching engines later when quote rules need glyphs.
            let storage = NSTextStorage()
            let layout = NSLayoutManager()
            let container = QuoteTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
            super.init(frame: frame, textContainer: container)
            withExtendedLifetime(storage) {}
        }
        // A message's words never scroll, so its text view needs no scroll
        // indicators. Otherwise each text view in each row makes two, with a
        // view inside each, and sets them up as it joins the screen.
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        if !isScrollEnabled {
            // The measured row bounds the drawing, not the text container.
            // A fractional frame can otherwise reject an entire final line
            // whose glyphs fit but whose trailing line spacing does not.
            textContainer.heightTracksTextView = false
            if textContainer.size.height < CGFloat.greatestFiniteMagnitude {
                textContainer.size.height = CGFloat.greatestFiniteMagnitude
            }
        }
        super.layoutSubviews()
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard let text = attributedText else { return }
        AgentPagePalette.UIColors.inkSoft.setFill()
        for rule in Self.ruleRects(in: text, layoutManager: layoutManager, inset: textContainerInset) {
            UIBezierPath(roundedRect: rule, cornerRadius: 1).fill()
        }
    }

    static func ruleRects(in text: NSAttributedString, layoutManager: NSLayoutManager, inset: UIEdgeInsets) -> [CGRect] {
        var rules: [CGRect] = []
        text.enumerateAttribute(ChatQuoteStyle.attribute, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard value != nil else { return }
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rule = CGRect.null
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
                let line = CGRect(x: inset.left, y: used.minY + inset.top,
                                  width: ChatQuoteStyle.barWidth, height: used.height)
                rule = rule.union(line)
            }
            if !rule.isNull { rules.append(rule) }
        }
        return rules
    }
}

@MainActor
final class ComposerQuoteCard: UIView {
    let removeButton = UIButton(type: .custom)
    let label = UILabel()
    private let rule = UIView()

    init(text: String, remove: @escaping () -> Void) {
        super.init(frame: .zero)
        accessibilityIdentifier = "message-composer-quote-card"
        label.text = ChatQuotes.normalized(text)
        label.font = .systemFont(ofSize: ComposerMetrics.quotePointSize)
        label.textColor = AgentPagePalette.UIColors.inkSoft
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        rule.backgroundColor = AgentPagePalette.UIColors.inkSoft
        rule.layer.cornerRadius = ChatQuoteStyle.barWidth / 2
        removeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)), for: .normal)
        removeButton.tintColor = AgentPagePalette.UIColors.inkSoft
        let firstWords = text.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        label.isAccessibilityElement = true
        label.accessibilityLabel = String(localized: .Chat.quoteSaid(text: firstWords))
        removeButton.accessibilityLabel = String(localized: .Chat.quoteRemove(text: firstWords))
        // The editor supplies the ordered accessibility elements. Hiding the
        // provider subtree prevents native hosting from reading them again.
        accessibilityElementsHidden = true
        removeButton.addAction(UIAction { _ in remove() }, for: .touchUpInside)
        for view in [rule, label, removeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.topAnchor.constraint(equalTo: topAnchor, constant: ComposerMetrics.quoteCardPadding),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -ComposerMetrics.quoteCardPadding),
            rule.widthAnchor.constraint(equalToConstant: ChatQuoteStyle.barWidth),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ChatQuoteStyle.indent),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor),
            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: ComposerMetrics.quoteRemoveSide),
            removeButton.heightAnchor.constraint(equalToConstant: ComposerMetrics.quoteRemoveSide),
            heightAnchor.constraint(equalToConstant: ComposerMetrics.quoteCardHeight),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}

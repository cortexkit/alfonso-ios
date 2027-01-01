import UIKit

/// The room keeps its compact, joined passages. Pages use MarkdownText's base
/// typography and separate blocks so adjacent pieces remain individually selectable.
struct MarkdownProseStyle {
    let prose: ProseStyle
    let isRoom: Bool
    var allowsLinks = true
    var language: String?

    static var room: Self { .init(prose: RoomStyle.prose, isRoom: true) }
    static func page(_ prose: ProseStyle = ProseStyle()) -> Self { .init(prose: prose, isRoom: false) }
    static func releaseNotes(_ prose: ProseStyle) -> Self {
        .init(prose: prose, isRoom: false, allowsLinks: false, language: "en")
    }
}

final class MarkdownProseView: UIView {
    private let blocks: [MarkdownBlock]
    private let originals: [MarkdownBlock]
    private let mentions: MentionDisplaySnapshot
    private let style: MarkdownProseStyle
    private let linkScope: ChatLinkScope?
    private var lastWidth: CGFloat?
    static let blockSpacing: CGFloat = 6

    init(markdown: String, lineBreaks: MarkdownBlock.LineBreaks = .kept, measurementMarkdown: String? = nil,
         mentions: MentionDisplaySnapshot = .init(), style: MarkdownProseStyle = .page(), linkScope: ChatLinkScope? = nil) {
        blocks = MarkdownBlock.parse(markdown, lineBreaks: lineBreaks)
        originals = measurementMarkdown.map { MarkdownBlock.parse($0, lineBreaks: lineBreaks) } ?? []
        self.mentions = mentions
        self.style = style
        self.linkScope = linkScope
        super.init(frame: .zero)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.invalidateDrawing() }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.invalidateDrawing() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    nonisolated static func height(markdown: String, width: CGFloat, category: UIContentSizeCategory,
                       lineBreaks: MarkdownBlock.LineBreaks = .kept, measurementMarkdown: String? = nil,
                       mentions: MentionDisplaySnapshot = .init(), style: MarkdownProseStyle = .page()) -> CGFloat {
        let blocks = MarkdownBlock.parse(markdown, lineBreaks: lineBreaks)
        let originals = measurementMarkdown.map { MarkdownBlock.parse($0, lineBreaks: lineBreaks) } ?? []
        return height(RoomMarkdownDrawing.blocks(blocks, measuring: originals, mentions: mentions,
            width: width, category: category, style: style))
    }

    nonisolated private static func height(_ drawings: [RoomRowDrawing]) -> CGFloat {
        drawings.reduce(0) { $0 + $1.height } + CGFloat(max(0, drawings.count - 1)) * blockSpacing
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: Self.height(drawings(width: size.width)))
    }

    private func drawings(width: CGFloat) -> [RoomRowDrawing] {
        RoomMarkdownDrawing.blocks(blocks, measuring: originals, mentions: mentions, width: width,
            category: traitCollection.preferredContentSizeCategory, style: style)
    }

    private func invalidateDrawing() {
        lastWidth = nil
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, lastWidth != bounds.width else { return }
        lastWidth = bounds.width
        subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        for drawing in drawings(width: bounds.width) {
            let block = RoomRowView.make(drawing.at(0, y), traits: traitCollection, makeProse: {
                let prose = SelectableMarkdownTextView()
                if self.style.allowsLinks { prose.linkScope = self.linkScope }
                else { prose.dataDetectorTypes = [] }
                if let language = self.style.language { prose.accessibilityLanguage = language }
                return prose
            }, perform: { _ in })
            if let language = style.language { block.accessibilityLanguage = language }
            addSubview(block)
            y += drawing.height + Self.blockSpacing
        }
    }
}

/// An inline selectable passage, with the same chips and links the room draws.
final class MentionProseView: UIView {
    private let text: String
    private let style: ProseStyle
    private let mentions: MentionDisplaySnapshot
    private let verbatim: Bool
    private let prose = SelectableMarkdownTextView()

    init(text: String, verbatim: Bool = false, style: ProseStyle = ProseStyle(), mentions: MentionDisplaySnapshot) {
        self.text = text
        self.verbatim = verbatim
        self.style = style
        self.mentions = mentions
        super.init(frame: .zero)
        addSubview(prose)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refresh() }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private static func attributed(_ text: String, verbatim: Bool, style: ProseStyle,
                                   mentions: MentionDisplaySnapshot) -> NSAttributedString {
        if verbatim { return MentionVerbatimProse.attributed(text, style: style, mentions: mentions, deferImages: true) }
        return MarkdownAttributedText.inline(text, font: style.font, lineSpacing: style.lineSpacing,
            keepingLinks: true, mentions: mentions, color: style.color, linkColor: style.linkColor,
            underlineLinks: true, preservingBaseFont: true, deferMentionImages: true)
    }

    static func height(text: String, width: CGFloat, category _: UIContentSizeCategory, verbatim: Bool = false,
                       style: ProseStyle = ProseStyle(), mentions: MentionDisplaySnapshot) -> CGFloat {
        RoomMarkdownDrawing.attributed(attributed(text, verbatim: verbatim, style: style, mentions: mentions),
                                      width: width, style: .page(style)).height
    }

    private func refresh() {
        let attributed = Self.attributed(text, verbatim: verbatim, style: style, mentions: mentions)
        prose.setLinkedText(DeferredMentionChip.displaying(attributed, traits: traitCollection), retention: .transient)
        setNeedsLayout()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: Self.height(text: text, width: size.width, category: traitCollection.preferredContentSizeCategory,
                                                      verbatim: verbatim, style: style, mentions: mentions))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let attributed = Self.attributed(text, verbatim: verbatim, style: style, mentions: mentions)
        prose.frame = RoomMarkdownDrawing.attributed(attributed, width: bounds.width, style: .page(style)).frame
    }
}

/// Convert source offsets before an attachment shortens the string.
@MainActor
enum MentionVerbatimProse {
    static func attributed(_ text: String, style: ProseStyle, mentions: MentionDisplaySnapshot,
                           deferImages: Bool) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.lineSpacing
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.font, .foregroundColor: style.color, .paragraphStyle: paragraph,
        ]
        let output = NSMutableAttributedString(string: text, attributes: attributes)
        let bytes = Array(text.utf8)
        for span in TextReferenceLinks.mentions(in: text, names: mentions.namesOfSeveralWords).reversed() {
            guard let item = mentions.item(named: span.target), span.start >= 0, span.end <= bytes.count,
                  let prefix = String(bytes: bytes[..<span.start], encoding: .utf8),
                  let label = String(bytes: bytes[span.start..<span.end], encoding: .utf8)
            else { continue }
            var kept = attributes
            kept[.link] = item.agentID.flatMap(MentionDisplay.agentURL)
            let chip: NSAttributedString
            if deferImages {
                let attachment = NSMutableAttributedString(attachment: DeferredMentionChip(target: item.target, font: style.font))
                attachment.addAttributes(kept, range: NSRange(location: 0, length: 1))
                chip = attachment
            } else {
                chip = MentionChip.attributed(item.target, font: style.font, attributes: kept)
            }
            output.replaceCharacters(in: NSRange(location: prefix.utf16.count, length: label.utf16.count), with: chip)
        }
        return output
    }
}

import UIKit

/// The same attributed builder decides whether a chip exists and supplies the
/// selectable view, so code spans and ordinary links never become chips by mistake.
@MainActor
struct MentionProseRendering {
    let text: String
    let verbatim: Bool
    let style: ProseStyle
    let snapshot: MentionDisplaySnapshot
    let attributed: NSAttributedString
    let usesUIKit: Bool

    init(text: String, verbatim: Bool, style: ProseStyle, snapshot: MentionDisplaySnapshot) {
        self.text = text
        self.verbatim = verbatim
        self.style = style
        self.snapshot = snapshot
        attributed = MentionDisplay.$snapshot.withValue(snapshot) {
            if verbatim {
                return MentionVerbatimProse.attributed(text, style: style, mentions: snapshot, deferImages: false)
            } else if style == ProseStyle() {
                return AgentProseCache.attributed(markdown: text, pointSize: style.font.pointSize,
                                                 lineSpacing: style.lineSpacing, blockSpacing: 0)
            } else {
                return MarkdownAttributedText.inline(
                    text, font: style.font, lineSpacing: style.lineSpacing, keepingLinks: true,
                    color: style.color, linkColor: style.linkColor, underlineLinks: true, preservingBaseFont: true)
            }
        }
        var hasChip = false
        attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            if value is MentionChipAttachment { hasChip = true }
        }
        usesUIKit = style == ProseStyle() || hasChip
    }
}

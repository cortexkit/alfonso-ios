import UIKit

/// The tool catalog's ToolText font/size combinations and default line cap.
struct ToolText: Sendable {
    let text: String
    let style: OccipitalTextStyle
    let tone: RichTone
    let maxLines: Int

    init(props: RichJSON?) {
        text = props?["text"]?.string ?? ""
        tone = props?["tone"]?.string.flatMap(RichTone.init(rawValue:)) ?? .neutral
        maxLines = props?["width"]?.string == "natural" ? 1
            : min(100, max(1, Int(ToolRowLeafView.scalar(props?["maxLines"]) ?? "24") ?? 24))
        switch (props?["font"]?.string, props?["size"]?.string) {
        case ("mono", "small"): style = .monoFootnote
        case ("mono", _): style = .mono
        case ("serif", "large"): style = .serifTitle3
        case ("serif", _): style = .serif
        case (_, "small"): style = .footnote
        case (_, "large"): style = .title3
        default: style = .body
        }
    }

    func cappedLines(_ slotLines: Int?) -> Int { min(maxLines, slotLines ?? maxLines) }

    static func isMarkdown(_ node: RichJSON) -> Bool {
        node["c"]?.string == "ToolText" && node["p"]?["markdown"] == .bool(true)
    }

    @MainActor
    func attributedText() -> NSAttributedString {
        MarkdownAttributedText.toolText(text, font: RichTextStyleTable.font(for: style, typography: .tool), color: tone.ink)
    }
}

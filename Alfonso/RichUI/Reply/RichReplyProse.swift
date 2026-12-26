import UIKit

/// A prose segment of a rich reply: the Markdown nodes between two
/// component blocks, drawn through the same views today's Markdown rows
/// use and measured from the same attributed strings.
///
/// Block structure comes from the tree, never from re-parsing source: each
/// Markdown node maps to the subview `AgentTurnBodyView` would have built
/// for it (a text view for paragraphs, headings, quotes and lists, a code
/// scroller for fences, a grid for tables, a rule view for breaks), and
/// consecutive text blocks share one text view exactly as its segments do.
/// Inline components (badges, citations, chips) sit in the text as
/// fixed-size images of the reply chip views, measured by the library like
/// the prose measurer's other attachments. Prose is selectable, with link
/// actions and quoting supplied by the conversation that owns the row.
struct RichProseSection {
    /// One subview's content. Text parts carry the input they were built
    /// from, so the row can draw them again for a new appearance without
    /// measuring again: chip images are baked pixels and must be drawn
    /// anew for the new traits, while every other part is trait-safe.
    enum Part {
        case text(RichProseText)
        case code(String, language: String?)
        case mermaid(ChatDiagram)
        case table(header: [String], rows: [[String]])
        case rule
    }

    /// One text view's content: its blocks' nodes in order with the boxes
    /// of their inline attachments, and the materialized string with its
    /// measured height.
    struct RichProseText {
        var blocks: [RichJSON]
        var attachments: [RichInlineAttachment]
        /// The tones of the Styled runs in opening-marker order.
        var tones: [RichTone]
        var string: NSAttributedString
        var height: CGFloat
        var imageStyle: UIUserInterfaceStyle = .unspecified
        /// A language export is already plain text, never Markdown source.
        var literalText = false
        var copyPlainText: String? = nil
        var typography: RichTextTypography = .reply
    }

    var parts: [Part]
    /// The section's height at its width: the parts' heights with the same
    /// 8 pt block gap the chat puts between a reply's segments.
    var height: CGFloat
    var typography: RichTextTypography = .reply
}

/// One inline component's drawing: the tree node in sentinel order with
/// the box the library measured for it. The model is re-derived from the
/// node, so the row can rebuild its chip images when the appearance
/// changes without measuring again.
struct RichInlineAttachment: Equatable {
    var node: RichJSON
    var box: RichMeasuredBox
    /// A citation's number among the reply's sources; ignored for other
    /// components. Assigned in document order when the section is built.
    var citationIndex: Int
}

/// Builds prose sections from the library's Markdown nodes. The engine
/// half (measuring inline chips) runs wherever the caller awaits it; the
/// string half runs on the main thread, where text views measure.
///
/// The point size, spacing and block gap are the chat's own, so rich prose
/// reads as the same voice as today's replies.
@MainActor
struct RichProseBuilder {
    static let pointSize = ComposerMetrics.pointSize
    static let lineSpacing = ReplySpacing.line
    static let blockSpacing = ReplySpacing.block
    private let typography: RichTextTypography
    private var bodyPointSize: CGFloat { typography.bodyPointSize }

    /// Builds a section from consecutive Markdown nodes at `width`.
    /// `measure` gives the box for each inline component node, in the
    /// order the section's serialization collects them, and
    /// `citationBase` numbers this section's first citation. A block that
    /// cannot use the rich layout keeps its words in a measured text part;
    /// it must not discard the other prose or components in the reply.
    static func section(
        nodes: [RichJSON], width: CGFloat, citationBase: Int,
        refusal: RichRefusal? = nil, typography: RichTextTypography = .reply,
        diagrams: ChatDiagrams.RichReader? = nil,
        measure: (RichJSON) async -> RichMeasuredBox?
    ) async -> RichProseSection? {
        var parts: [RichProseSection.Part] = []
        var texts: [RichJSON] = []
        // Citations number in document order across the section's parts,
        // so a later part continues where the earlier one left off.
        var citation = citationBase
        let builder = Self(typography: typography)

        func flushTexts() async -> Bool {
            guard !texts.isEmpty else { return true }
            var measurementFailed = false
            func measured(_ node: RichJSON) async -> RichMeasuredBox? {
                let box = await measure(node)
                if box == nil { measurementFailed = true }
                return box
            }
            if let part = await textPart(texts, width: width, citationBase: citation, refusal: refusal,
                                         typography: typography, measure: measured) {
                parts.append(.text(part))
            } else {
                // A missing engine answer is not a layout limitation. Keep
                // engine failures on the existing whole-reply refusal path.
                guard !measurementFailed else {
                    refusal?.note("prose-measure")
                    return false
                }
                // Retry blocks separately so an unsupported span cannot
                // remove the rich layout of its neighbouring paragraphs.
                var base = citation
                for block in texts {
                    let rich = await textPart([block], width: width, citationBase: base, refusal: refusal,
                                              typography: typography, measure: measured)
                    guard !measurementFailed else {
                        refusal?.note("prose-measure")
                        return false
                    }
                    let part = rich ?? builder.plainTextPart(block, width: width, citationBase: base)
                    parts.append(.text(part))
                    base += RichReplyMarkdown.citationCount([block])
                }
            }
            citation += RichReplyMarkdown.citationCount(texts)
            texts = []
            return true
        }

        for node in nodes {
            switch node["m"]?.string {
            case "p", "h", "quote", "list",
                 nil where node["t"]?.string != nil:
                texts.append(node)
            case "codeblock":
                guard await flushTexts() else { return nil }
                if let code = node["text"]?.string {
                    // Use the parser's language, not a scan of the surrounding
                    // Markdown. Identical code may also appear in a plain fence.
                    if node["lang"]?.string == "mermaid", let drawing = diagrams?.take(code) {
                        parts.append(.mermaid(drawing))
                    } else {
                        parts.append(.code(code, language: node["lang"]?.string.flatMap(MarkdownBlock.fenceLanguage)))
                    }
                } else {
                    refusal?.note("prose:codeblock")
                    parts.append(.text(builder.plainTextPart(node, width: width, citationBase: citation)))
                }
            case "table":
                guard await flushTexts() else { return nil }
                parts.append(tablePart(node, refusal: refusal)
                    ?? .text(builder.plainTextPart(node, width: width, citationBase: citation)))
            case "hr":
                guard await flushTexts() else { return nil }
                parts.append(.rule)
            default:
                refusal?.note("prose-block:" + RichReplyMarkdown.describe(node))
                guard await flushTexts() else { return nil }
                parts.append(.text(builder.plainTextPart(node, width: width, citationBase: citation)))
                citation += RichReplyMarkdown.citationCount([node])
            }
        }
        guard await flushTexts() else { return nil }
        var total: CGFloat = 0
        for part in parts {
            total += height(of: part, width: width, typography: typography)
        }
        total += Self.blockSpacing * CGFloat(max(parts.count - 1, 0))
        return RichProseSection(parts: parts, height: ceil(total), typography: typography)
    }

    /// Stores the degraded block as literal text nodes so appearance changes
    /// rebuild exactly the same characters and keep the precomputed height.
    private func plainTextPart(
        _ node: RichJSON, width: CGFloat, citationBase: Int
    ) -> RichProseSection.RichProseText {
        var citation = citationBase
        func words(_ node: RichJSON) -> String {
            let index = citation
            if node["c"]?.string == "Citation" { citation += 1 }
            let children = node["k"]?.array ?? []
            let separator = ["quote", "list", "table", "thead", "tr"].contains(node["m"]?.string ?? "") ? "\n" : ""
            let body = children.map(words).joined(separator: separator)
            if let component = RichComponent(node: node, citationIndex: index) {
                return component.textForm(body: body)
            }
            if let text = node["t"]?.string ?? node["text"]?.string { return text }
            if node["m"]?.string == "br" || node["m"]?.string == "softbreak" { return "\n" }
            return body
        }
        let literal: RichJSON = .object([("t", .string(words(node)))])
        let string = MarkdownAttributedText.inline(
            RichReplyMarkdown.escape(literal["t"]?.string ?? ""),
            font: .systemFont(ofSize: bodyPointSize), lineSpacing: Self.lineSpacing)
        return RichProseSection.RichProseText(
            blocks: [literal], attachments: [], tones: [], string: string,
            height: ceil(RichProseScratch.measure(string, width: width)), typography: typography)
    }

    /// Builds one text part from a run of text blocks: each block parsed
    /// with its own font, joined with newlines, spaced like the prose
    /// builder spaces its blocks, then styled and attached. The height is
    /// the scratch view's fitted height for that exact string.
    static func textPart(
        _ blocks: [RichJSON], width: CGFloat, citationBase: Int,
        refusal: RichRefusal? = nil, typography: RichTextTypography = .reply,
        measure: (RichJSON) async -> RichMeasuredBox?
    ) async -> RichProseSection.RichProseText? {
        // One collector across the part's blocks, so sentinels stay
        // globally ordered however the blocks split the attachments.
        var collector: [RichReplyMarkdown.InlineComponent] = []
        var pieces: [NSAttributedString] = []
        let builder = Self(typography: typography)
        for block in blocks {
            guard let piece = builder.inlinePiece(block, collector: &collector, refusal: refusal) else {
                refusal?.note("prose-block:" + RichReplyMarkdown.describe(block))
                return nil
            }
            pieces.append(piece)
        }
        let output = MarkdownAttributedText.joinBlocks(
            pieces, pointSize: typography.bodyPointSize, blockSpacing: blockSpacing)
        let (tones, paired) = tones(in: output.string)
        guard paired else { return nil }
        // An empty tone list is ambiguous: it means no Styled runs, or a
        // parser that dropped the markers. A Styled node anywhere in the
        // blocks with no markers in the string is the second case, so the
        // part is refused rather than drawn uncoloured.
        if tones.isEmpty, blocks.contains(where: Self.containsStyled) {
            return nil
        }
        var attachments: [RichInlineAttachment] = []
        var citation = citationBase
        for component in collector {
            // OpenItem expands to body text before TextKit measures the part;
            // unlike a chip image, it does not need a separate box.
            let box: RichMeasuredBox
            if case .openItem = ToolTemplateComponent(node: component.node) {
                box = .init(size: .zero, state: .ready)
            } else {
                guard let measured = await measure(component.node) else { return nil }
                box = measured
            }
            // Citations take their number in document order; every other
            // component ignores the index.
            let index = component.node["c"]?.string == "Citation" ? citation : 1
            if component.node["c"]?.string == "Citation" { citation += 1 }
            attachments.append(RichInlineAttachment(node: component.node, box: box, citationIndex: index))
        }
        return builder.materialize(blocks, output: output, tones: tones, attachments: attachments, width: width, refusal: refusal)
    }

    private func materialize(
        _ blocks: [RichJSON], output: NSAttributedString, tones: [RichTone],
        attachments: [RichInlineAttachment], width: CGFloat, refusal: RichRefusal? = nil,
        cachedImages: [UIImage]? = nil, retention: AgentProseCache.Retention = .retained,
        liveView: SelectableMarkdownTextView? = nil
    ) -> RichProseSection.RichProseText? {
        var string = NSMutableAttributedString(attributedString: output)
        Self.applyStyledTones(tones, to: &string)
        guard Self.applyAttachments(attachments, to: &string, cachedImages: cachedImages, typography: typography) else {
            refusal?.note("prose-attachment")
            return nil
        }
        let height = ceil(RichProseScratch.measure(string, width: width, retention: retention, in: liveView))
        return RichProseSection.RichProseText(
            blocks: blocks, attachments: attachments, tones: tones,
                string: string, height: height, imageStyle: UITraitCollection.current.userInterfaceStyle, typography: typography)
    }

    /// Prose words need no language-library work. The component nodes and boxes
    /// are already evaluated; only their surrounding Markdown text changes.
    static func liveSection(nodes: [RichJSON], attachments: [RichInlineAttachment], images: [UIImage], width: CGFloat,
                            textView: ((Int) -> SelectableMarkdownTextView?)? = nil) -> RichProseSection? {
        var parts: [RichProseSection.Part] = []
        var texts: [RichJSON] = []
        var attachmentCursor = 0
        let builder = Self(typography: .reply)
        func flushTexts() -> Bool {
            guard !texts.isEmpty else { return true }
            var collector: [RichReplyMarkdown.InlineComponent] = []
            var pieces: [NSAttributedString] = []
            for block in texts {
                guard let piece = builder.inlinePiece(block, collector: &collector) else { return false }
                pieces.append(piece)
            }
            let end = attachmentCursor + collector.count
            guard end <= attachments.count else { return false }
            let cached = images.count == attachments.count ? Array(images[attachmentCursor..<end]) : nil
            let boxes = Array(attachments[attachmentCursor..<end])
            guard collector.map(\.node) == boxes.map(\.node) else { return false }
            attachmentCursor = end
            let output = MarkdownAttributedText.joinBlocks(pieces, pointSize: pointSize, blockSpacing: blockSpacing)
            let (tones, paired) = tones(in: output.string)
            guard paired, let text = builder.materialize(texts, output: output, tones: tones, attachments: boxes,
                                                         width: width, cachedImages: cached, retention: .transient,
                                                         liveView: textView?(parts.count)) else { return false }
            parts.append(.text(text))
            texts = []
            return true
        }
        for node in nodes {
            switch node["m"]?.string {
            case "codeblock":
                guard flushTexts(), let code = node["text"]?.string else { return nil }
                parts.append(.code(code, language: node["lang"]?.string))
            case "table":
                guard flushTexts(), let table = tablePart(node) else { return nil }
                parts.append(table)
            case "hr":
                guard flushTexts() else { return nil }
                parts.append(.rule)
            default: texts.append(node)
            }
        }
        guard flushTexts(), attachmentCursor == attachments.count else { return nil }
        let height = parts.reduce(CGFloat(0)) { $0 + Self.height(of: $1, width: width) }
            + blockSpacing * CGFloat(max(0, parts.count - 1))
        return RichProseSection(parts: parts, height: ceil(height))
    }

    /// One block's attributed piece, with the fonts the chat's prose
    /// builder sets for the same blocks.
    private func inlinePiece(
        _ block: RichJSON, collector: inout [RichReplyMarkdown.InlineComponent],
        refusal: RichRefusal? = nil
    ) -> NSAttributedString? {
        let body = UIFont.systemFont(ofSize: bodyPointSize)
        func inline(_ nodes: [RichJSON], font: UIFont = body) -> NSAttributedString? {
            guard let markdown = RichReplyMarkdown.inline(nodes, components: &collector, refusal: refusal) else { return nil }
            return MarkdownAttributedText.inline(
                markdown, font: font, lineSpacing: Self.lineSpacing, mentions: MentionDisplay.current)
        }
        if block["t"]?.string != nil {
            return inline([block])
        }
        func fail(_ code: String) -> NSAttributedString? {
            refusal?.note(code)
            return nil
        }
        switch block["m"]?.string {
        case "p":
            return inline(block["k"]?.array ?? [])
        case "h":
            let level = block["level"]?.numberValue ?? 2
            let size = level <= 2 ? bodyPointSize + 2 : bodyPointSize + 1
            return inline(
                block["k"]?.array ?? [],
                font: .systemFont(ofSize: size, weight: .semibold))
        case "quote":
            var lines: [NSAttributedString] = []
            for child in block["k"]?.array ?? [] {
                // A quote holds prose blocks. A list inside one draws with
                // the same list layout as outside a quote; a fence or a
                // table uses the quote's local plain-text fallback.
                if child["m"]?.string == "list" {
                    guard let nested = listLines(child, level: 0, collector: &collector, refusal: refusal) else { return nil }
                    lines.append(contentsOf: nested)
                    continue
                }
                guard child["m"]?.string == "p" || child["m"]?.string == "h" || child["t"]?.string != nil else {
                    return fail("prose-quote:" + RichReplyMarkdown.describe(child))
                }
                let font: UIFont
                if child["m"]?.string == "h" {
                    let level = child["level"]?.numberValue ?? 2
                    font = .systemFont(
                        ofSize: level <= 2 ? bodyPointSize + 2 : bodyPointSize + 1,
                        weight: .semibold)
                } else {
                    font = body
                }
                guard let piece = inline(child["k"]?.array ?? [child], font: font) else { return nil }
                lines.append(piece)
            }
            let quote = NSMutableAttributedString()
            for (index, line) in lines.enumerated() {
                if index > 0 { quote.append(NSAttributedString(string: "\n")) }
                quote.append(line)
            }
            ChatQuoteStyle.apply(to: quote)
            return quote
        case "list":
            guard let lines = listLines(block, level: 0, collector: &collector, refusal: refusal) else { return nil }
            return Self.joinLines(lines)
        default:
            return nil
        }
    }

    /// Joins built lines the way the prose builder joins its blocks.
    private static func joinLines(_ lines: [NSAttributedString]) -> NSAttributedString {
        let output = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0, output.length > 0 {
                output.append(NSAttributedString(
                    string: "\n", attributes: output.attributes(at: output.length - 1, effectiveRange: nil)))
            }
            output.append(line)
        }
        return output
    }

    /// A list's lines, each item a run of its inline nodes. The library
    /// hands an item its inline content directly — a bold label, a link,
    /// a code span — not wrapped in a paragraph, so the item serializes
    /// as one inline run. A nested list inside an item draws under it
    /// with a deeper indent; anything else structured (a fence, a table)
    /// uses the list's local plain-text fallback.
    private func listLines(
        _ block: RichJSON, level: Int,
        collector: inout [RichReplyMarkdown.InlineComponent],
        refusal: RichRefusal? = nil
    ) -> [NSAttributedString]? {
        let ordered = block["ordered"] != nil && block["ordered"] != .bool(false)
        let start = block["start"]?.numberValue ?? 1
        var output: [NSAttributedString] = []
        for (index, item) in (block["k"]?.array ?? []).enumerated() {
            let marker = ordered ? "\(start + index)." : "•"
            guard var lines = itemLines(item, marker: marker, level: level, collector: &collector, refusal: refusal) else { return nil }
            if let last = lines.last, last.length > 0 {
                let spaced = NSMutableAttributedString(attributedString: last)
                let paragraph = (spaced.string as NSString).paragraphRange(
                    for: NSRange(location: spaced.length - 1, length: 1))
                MarkdownAttributedText.applyParagraphSpacing(ReplySpacing.listItem, to: spaced, range: paragraph)
                lines[lines.count - 1] = spaced
            }
            output.append(contentsOf: lines)
        }
        return output
    }

    /// One item's lines: its inline children as a single marked line, then
    /// a nested list's lines, if any, drawn deeper. A paragraph child
    /// becomes its own continuation line; a task child keeps its checkbox
    /// through the inline serializer.
    private func itemLines(
        _ item: RichJSON, marker: String, level: Int,
        collector: inout [RichReplyMarkdown.InlineComponent],
        refusal: RichRefusal? = nil
    ) -> [NSAttributedString]? {
        var run: [RichJSON] = []
        var lines: [NSAttributedString] = []
        var marked = true
        func flush() -> Bool {
            guard !run.isEmpty else { return true }
            guard let markdown = RichReplyMarkdown.inline(run, components: &collector, refusal: refusal) else { return false }
            guard let line = listLine(markdown, marker: marked ? marker : nil, level: level) else { return false }
            lines.append(line)
            run = []
            marked = false
            return true
        }
        for child in item["k"]?.array ?? [] {
            switch child["m"]?.string {
            case "list":
                guard flush() else { return nil }
                guard let nested = listLines(child, level: level + 1, collector: &collector, refusal: refusal) else { return nil }
                lines.append(contentsOf: nested)
            case "table", "codeblock", "quote", "hr":
                refusal?.note("prose-list:" + RichReplyMarkdown.describe(child))
                return nil
            case "p":
                guard flush() else { return nil }
                guard let markdown = RichReplyMarkdown.inline(child["k"]?.array ?? [], components: &collector, refusal: refusal),
                      let line = listLine(markdown, marker: nil, level: level)
                else { return nil }
                lines.append(line)
            default:
                run.append(child)
            }
        }
        guard flush() else { return nil }
        if lines.isEmpty {
            guard let line = listLine("", marker: marker, level: level) else { return nil }
            lines.append(line)
        }
        return lines
    }

    /// One list line: the marker and a tab, then the parsed text, with the
    /// hanging indent the chat's lists use. A continuation line skips the
    /// marker but keeps the indent, so wrapped lines align under the text.
    private func listLine(_ markdown: String, marker: String?, level: Int) -> NSAttributedString? {
        let indent = CGFloat(18 * (level + 1))
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Self.lineSpacing
        style.headIndent = indent
        style.firstLineHeadIndent = marker == nil ? indent : CGFloat(18 * level)
        style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
        let prefix = marker.map { "\($0)\t" } ?? ""
        let line = NSMutableAttributedString(
            string: prefix,
            attributes: [.font: UIFont.systemFont(ofSize: bodyPointSize),
                         .foregroundColor: UIColor.secondaryLabel])
        line.append(MarkdownAttributedText.inline(
            markdown,
            font: .systemFont(ofSize: bodyPointSize),
            lineSpacing: Self.lineSpacing, mentions: MentionDisplay.current))
        line.addAttribute(
            .paragraphStyle, value: style,
            range: NSRange(location: 0, length: line.length))
        return line
    }

    /// A Markdown table's grid content: every cell as the plain words its
    /// inline nodes hold, with inline components in their text form. The
    /// grid's labels cannot host an attachment, so a cell holding one
    /// reads its words, and a cell holding a citation — which has no words
    /// of its own — uses its text form.
    private static func tablePart(_ node: RichJSON, refusal: RichRefusal? = nil) -> RichProseSection.Part? {
        var header: [String] = []
        var rows: [[String]] = []
        for child in node["k"]?.array ?? [] {
            var strings: [String] = []
            for cell in child["k"]?.array ?? [] {
                var cellComponents: [RichReplyMarkdown.InlineComponent] = []
                guard let markdown = RichReplyMarkdown.inline(
                    cell["k"]?.array ?? [], components: &cellComponents, textForms: true, refusal: refusal),
                    cellComponents.isEmpty
                else { return nil }
                strings.append(markdown)
            }
            if child["m"]?.string == "thead" { header = strings } else { rows.append(strings) }
        }
        return .table(header: header, rows: rows)
    }

    /// Whether a node holds a Styled descendant, for the marker guard in
    /// `textPart`.
    private static func containsStyled(_ node: RichJSON) -> Bool {
        if node["c"]?.string == "Styled" { return true }
        return (node["k"]?.array ?? []).contains(where: containsStyled)
    }
    /// paired up. An unpaired marker would miscolour the rest of the run,
    /// so the run is refused instead.
    static func tones(in text: String) -> ([RichTone], Bool) {
        var tones: [RichTone] = []
        var depth = 0
        var index = text.startIndex
        while index < text.endIndex {
            if text[index...].hasPrefix(RichReplyMarkdown.styledBegin) {
                let after = text.index(index, offsetBy: RichReplyMarkdown.styledBegin.count)
                guard after < text.endIndex else { return ([], false) }
                let toneChar = text[after]
                guard let scalar = toneChar.unicodeScalars.first,
                      scalar.value >= RichReplyMarkdown.styledToneBase,
                      Int(scalar.value - RichReplyMarkdown.styledToneBase) < RichTone.ordered.count
                else { return ([], false) }
                tones.append(RichTone.ordered[Int(scalar.value - RichReplyMarkdown.styledToneBase)])
                depth += 1
                index = text.index(after: after)
            } else if text[index...].hasPrefix(RichReplyMarkdown.styledEnd) {
                guard depth > 0 else { return ([], false) }
                depth -= 1
                index = text.index(index, offsetBy: RichReplyMarkdown.styledEnd.count)
            } else {
                index = text.index(after: index)
            }
        }
        return depth == 0 ? (tones, true) : ([], false)
    }

    /// Colours each Styled run and removes its markers. Tones pair with
    /// opening markers in order through a stack, so nested runs colour
    /// each level correctly.
    static func applyStyledTones(_ tones: [RichTone], to string: inout NSMutableAttributedString) {
        var toneIndex = 0
        var stack: [(location: Int, tone: RichTone)] = []
        var offset = 0
        let beginLength = (RichReplyMarkdown.styledBegin as NSString).length + 1
        let endLength = (RichReplyMarkdown.styledEnd as NSString).length
        while offset < string.length {
            let remaining = (string.string as NSString).substring(from: offset)
            if remaining.hasPrefix(RichReplyMarkdown.styledBegin) {
                let tone = toneIndex < tones.count ? tones[toneIndex] : .muted
                toneIndex += 1
                string.deleteCharacters(in: NSRange(location: offset, length: beginLength))
                stack.append((offset, tone))
                continue
            }
            if remaining.hasPrefix(RichReplyMarkdown.styledEnd) {
                string.deleteCharacters(in: NSRange(location: offset, length: endLength))
                if let open = stack.popLast() {
                    string.addAttribute(
                        .foregroundColor, value: open.tone.ink,
                        range: NSRange(location: open.location, length: offset - open.location))
                }
                continue
            }
            offset += 1
        }
    }

    /// Swaps each attachment sentinel for its chip image at its measured
    /// box. False when a sentinel is missing or its node is not an inline
    /// chip, so the prose builder can use that block's text form instead.
    static func applyAttachments(
        _ attachments: [RichInlineAttachment], to string: inout NSMutableAttributedString,
        cachedImages: [UIImage]? = nil, typography: RichTextTypography = .reply
    ) -> Bool {
        var found: [NSRange] = []
        for index in attachments.indices {
            let sentinel = RichReplyMarkdown.sentinel(index)
            let range = (string.string as NSString).range(of: sentinel)
            guard range.location != NSNotFound else { return false }
            found.append(range)
        }
        for (index, range) in found.enumerated().reversed() {
            let attachment = attachments[index]
            if case .openItem(let id, let label) = ToolTemplateComponent(node: attachment.node) {
                string.replaceCharacters(in: range, with: label)
                string.addAttribute(.toolOpenItem, value: id, range: NSRange(location: range.location, length: label.utf16.count))
                continue
            }
            let image: UIImage
            let text: String
            if let component = RichComponent(node: attachment.node, citationIndex: attachment.citationIndex), component.isInline {
                guard let rendered = cachedImages?[index] ?? RichChipImage.image(
                    component: component, box: attachment.box.size, state: attachment.box.state,
                    typography: typography) else { return false }
                image = rendered
                text = component.textForm()
            } else {
                guard let rendered = RichChipImage.toolRowImage(attachment) else { return false }
                image = rendered
                text = attachment.node["p"]?["id"]?.string ?? ""
            }
            let font = string.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
                ?? UIFont.systemFont(ofSize: typography.bodyPointSize)
            let imageAttachment = NSTextAttachment(image: image)
            // Centres the chip on the line: its middle sits on the middle of
            // the font's cap height.
            imageAttachment.bounds = CGRect(
                x: 0, y: (font.capHeight - attachment.box.size.height) / 2,
                width: attachment.box.size.width, height: attachment.box.size.height)
            let replacement = NSMutableAttributedString(attachment: imageAttachment)
            replacement.addAttribute(ChatQuoteMenu.attachmentText, value: text,
                                     range: NSRange(location: 0, length: replacement.length))
            string.replaceCharacters(in: range, with: replacement)
        }
        return true
    }

    static func height(of part: RichProseSection.Part, width: CGFloat, typography: RichTextTypography = .reply) -> CGFloat {
        switch part {
        case let .text(text): return text.height
        case let .mermaid(drawing): return drawing.size(fitting: width).height
        case let .code(code, _):
            return AgentCodeBlockScrollView.height(
                for: code, pointSize: typography.bodyPointSize, lineSpacing: Self.lineSpacing)
        case let .table(header, rows):
            return AgentTableBlockScrollView.height(
                header: header, rows: rows, width: width,
                pointSize: typography.bodyPointSize, lineSpacing: Self.lineSpacing)
        case .rule: return AgentRuleView.height
        }
    }

    /// Rebuilds one text part's string for a new appearance without
    /// measuring again: the boxes are already known, so only the chip
    /// pixels are drawn anew. The height cannot change, because the string
    /// holds the same characters in the same boxes.
    static func restring(_ text: RichProseSection.RichProseText) -> NSAttributedString? {
        if text.literalText { return text.string }
        return MentionDisplay.$snapshot.withValue(.drawn(in: text.string)) {
            Self(typography: text.typography).rebuild(text.blocks, attachments: text.attachments, tones: text.tones)
        }
    }

    private func rebuild(
        _ blocks: [RichJSON], attachments: [RichInlineAttachment], tones: [RichTone]
    ) -> NSAttributedString? {
        // Replaying the same blocks collects the same sentinels in the
        // same order, so the stored boxes still match by index.
        var fresh: [RichReplyMarkdown.InlineComponent] = []
        var pieces: [NSAttributedString] = []
        for block in blocks {
            guard let piece = inlinePiece(block, collector: &fresh) else { return nil }
            pieces.append(piece)
        }
        guard fresh.map(\.node) == attachments.map(\.node) else { return nil }
        let output = MarkdownAttributedText.joinBlocks(
            pieces, pointSize: bodyPointSize, blockSpacing: Self.blockSpacing)
        var string = output
        Self.applyStyledTones(tones, to: &string)
        guard Self.applyAttachments(attachments, to: &string, typography: typography) else { return nil }
        return string
    }
}

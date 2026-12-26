import UIKit

/// An agent's reply split at blocks that need their own horizontal geometry.
///
/// Prose stays one continuously selectable body. Fenced code and tables become
/// independent views because wrapping code or flattening table columns changes
/// the structure the reader is comparing. A thematic break becomes its own view
/// too, because a line across the reply's full width can't be drawn as text:
/// any fixed run of line characters either falls short or wraps. Prose on
/// either side keeps its own selection intact.
enum AgentTurnSegment: Hashable {
    /// Markdown source for a run of non-code blocks, verbatim from the message.
    case prose(String)
    /// The content of one fenced block, without its fence lines, and the
    /// language that a closed one names.
    case code(String, language: String? = nil)
    /// A closed, explicitly tagged fence. Keep its source for copying and for
    /// the ordinary code view if diagram layout refuses it.
    case mermaid(String)
    /// A parsed table lifted out of the selectable prose body.
    case table(
        header: [String], rows: [[String]], alignments: [MarkdownTableAlignment])
    /// A thematic break (`---`), drawn as a hairline across the reply.
    case rule

    var needsDedicatedView: Bool {
        switch self {
        case .prose: false
        case .code, .mermaid, .table, .rule: true
        }
    }

    /// Splits a message into segments, walking the lines the same way the block
    /// parser does.
    ///
    /// Prose segments are verbatim stretches of the original text rather than
    /// re-emitted blocks, so they parse and render exactly as they did before
    /// the split existed. The fence rule must stay the parser's fence rule:
    /// both decide which lines are literal code.
    static func split(_ markdown: String) -> [AgentTurnSegment] { scan(markdown).segments }

    /// The segments, and whether the text ends inside a code fence, so that
    /// text after it would still be code.
    static func scan(_ markdown: String) -> (segments: [AgentTurnSegment], endsInFence: Bool) {
        MarkdownReadMeter.note(.segments, markdown)
        var segments: [AgentTurnSegment] = []
        var prose: [String] = []
        var code: [String]?
        var diagramFenceLength: Int?
        var language: String?
        let lines = markdown.components(separatedBy: .newlines)
        var index = 0

        func flushProse() {
            // Blank lines at a segment's edge only separated source blocks;
            // retaining them here would create a prose view that draws nothing.
            while let first = prose.first,
                  first.trimmingCharacters(in: .whitespaces).isEmpty {
                prose.removeFirst()
            }
            while let last = prose.last,
                  last.trimmingCharacters(in: .whitespaces).isEmpty {
                prose.removeLast()
            }
            guard prose.isEmpty == false else { return }
            segments.append(.prose(prose.joined(separator: "\n")))
            prose = []
        }

        while index < lines.count {
            let line = lines[index]
            if code != nil {
                if MarkdownBlock.isFenceLine(line), let open = code {
                    let source = open.joined(separator: "\n")
                    let end = line.trimmingCharacters(in: .whitespaces)
                    if let length = diagramFenceLength, end.count >= length, end.allSatisfy({ $0 == "`" }) {
                        segments.append(.mermaid(source))
                    } else {
                        segments.append(.code(source, language: language))
                    }
                    code = nil
                } else {
                    code?.append(line)
                }
                index += 1
                continue
            }
            if MarkdownBlock.isFenceLine(line) {
                flushProse()
                // Match the language word used by the rich reply reader, not
                // a guess based on the contents of an unlabelled block.
                let fence = line.trimmingCharacters(in: .whitespaces)
                language = MarkdownBlock.fenceLanguage(fence)
                diagramFenceLength = language == "mermaid" ? fence.prefix(while: { $0 == "`" }).count : nil
                code = []
                index += 1
                continue
            }
            if MarkdownBlock.isRuleLine(line.trimmingCharacters(in: .whitespaces)) {
                flushProse()
                segments.append(.rule)
                index += 1
                continue
            }

            // The block parser remains the only table parser. A two-line probe
            // cheaply identifies a possible header, then parsing the table's own
            // source tells us exactly how many body rows belong to it.
            if line.contains("|"), index + 1 < lines.count {
                let probe = MarkdownBlock.parse(
                    lines[index...index + 1].joined(separator: "\n"))
                if case let .table(_, probeRows, _) = probe.first, probeRows.isEmpty {
                    // The body runs while lines are rows, by the parser's own row
                    // test, so only those lines are handed to it. Parsing the
                    // whole remainder instead made every table cost the length of
                    // the text after it, which a long reply with many tables paid
                    // on every producer tick while it streamed.
                    var end = index + 2
                    while end < lines.count, MarkdownBlock.tableCells(
                        lines[end].trimmingCharacters(in: .whitespaces)) != nil {
                        end += 1
                    }
                    if case let .table(header, rows, alignments) = MarkdownBlock.parse(
                        lines[index..<end].joined(separator: "\n")).first {
                        flushProse()
                        segments.append(.table(
                            header: header, rows: rows, alignments: alignments))
                        index += rows.count + 2
                        continue
                    }
                }
            }

            prose.append(line)
            index += 1
        }

        // Mirrors the block parser: an unterminated fence still holds real
        // content, so what it collected is shown rather than dropped.
        if let open = code, let content = MarkdownBlock.unterminatedFenceContent(open) {
            segments.append(.code(content))
        }
        flushProse()
        return (segments, code != nil)
    }
}

/// Shared colours for inline code across the chat's UIKit text views.
///
/// Assistant prose uses the familiar teal accent. In the reader's own bubble,
/// code spans are a softer ink than the words around them instead: teal is
/// too faint on the bubble's pale fill to read easily.
enum MarkdownInlineCodeStyle {
    static let assistantForegroundColor = UIColor.systemTeal
    static let userBubbleForegroundColor = AgentPagePalette.UIColors.inkSoft

    static func isMonospaced(_ font: UIFont) -> Bool {
        font.fontName.localizedCaseInsensitiveContains("mono")
    }
}

enum ReplySpacing {
    // TextKit adds line spacing even after a paragraph's last line, then
    // adds the paragraph spacing separately.
    static let line: CGFloat = 4.2
    static let listItem: CGFloat = 4.2
    static let block: CGFloat = 11.5
}

/// Builds the attributed form of a markdown message, shared by drawing and sizing.
enum MarkdownAttributedText {

    static func make(
        from markdown: String, pointSize: CGFloat, lineSpacing: CGFloat,
        blockSpacing: CGFloat = 8, listItemSpacing: CGFloat? = nil
    ) -> NSAttributedString {
        MarkdownReadMeter.note(.blocks, markdown)
        return joinBlocks(
            pieces(MarkdownBlock.parse(markdown), pointSize: pointSize, lineSpacing: lineSpacing,
                   blockSpacing: blockSpacing, listItemSpacing: listItemSpacing),
            pointSize: pointSize, blockSpacing: blockSpacing,
            normalizeFontMetrics: listItemSpacing != nil)
    }

    /// Each block's text on its own, before `joinBlocks` puts them together.
    static func pieces(
        _ blocks: [MarkdownBlock], pointSize: CGFloat, lineSpacing: CGFloat,
        blockSpacing: CGFloat, listItemSpacing: CGFloat?
    ) -> [NSAttributedString] {
        var pieces: [NSAttributedString] = []
        for block in blocks {
            let text = NSMutableAttributedString(
                attributedString: rendered(
                    block, pointSize: pointSize, lineSpacing: lineSpacing,
                    blockSpacing: blockSpacing, listItemSpacing: listItemSpacing))
            switch block {
            case .bullet, .numbered:
                if listItemSpacing == nil { applyParagraphSpacing(blockSpacing, to: text) }
            case .code, .table: applyParagraphSpacing(0, to: text)
            default: applyParagraphSpacing(listItemSpacing == nil ? blockSpacing : 0, to: text)
            }
            pieces.append(text)
        }
        return pieces
    }

    /// Newlines within a block keep their existing spacing; only its final
    /// paragraph gets the gap between blocks. The separator keeps that style too.
    static func joinBlocks(
        _ pieces: [NSAttributedString], pointSize: CGFloat, blockSpacing: CGFloat,
        normalizeFontMetrics: Bool = true
    ) -> NSMutableAttributedString {
        let output = NSMutableAttributedString()
        let pieces = pieces.filter { $0.length > 0 }
        for (index, piece) in pieces.enumerated() {
            output.append(joined(piece, before: index < pieces.count - 1 ? pieces[index + 1] : nil,
                                 pointSize: pointSize, blockSpacing: blockSpacing,
                                 normalizeFontMetrics: normalizeFontMetrics))
        }
        return output
    }

    /// One block's text as it stands before `next`, or at the end. Neither
    /// piece may be empty.
    static func joined(
        _ piece: NSAttributedString, before next: NSAttributedString?, pointSize: CGFloat,
        blockSpacing: CGFloat, normalizeFontMetrics: Bool
    ) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: piece)
        let last = (text.string as NSString).paragraphRange(
            for: NSRange(location: text.length - 1, length: 1))
        var gap = blockSpacing
        if let next, normalizeFontMetrics {
            let first = (next.string as NSString).paragraphRange(for: NSRange(location: 0, length: 1))
            let body = UIFont.systemFont(ofSize: pointSize)
            // Headings keep their larger font, but not a larger baseline gap.
            gap += body.ascender - fontExtent(in: next, range: first, ascender: true)
            gap += -body.descender - fontExtent(in: text, range: last, ascender: false)
        }
        applyParagraphSpacing(gap, to: text, range: last)
        if next != nil {
            text.append(NSAttributedString(
                string: "\n", attributes: text.attributes(at: text.length - 1, effectiveRange: nil)))
        }
        return text
    }

    private static func fontExtent(in text: NSAttributedString, range: NSRange, ascender: Bool) -> CGFloat {
        var extent: CGFloat = 0
        text.enumerateAttribute(.font, in: range) { value, _, _ in
            guard let font = value as? UIFont else { return }
            extent = max(extent, ascender ? font.ascender : -font.descender)
        }
        return extent
    }

    static func applyParagraphSpacing(
        _ spacing: CGFloat, to text: NSMutableAttributedString, range: NSRange? = nil
    ) {
        text.enumerateAttribute(
            .paragraphStyle, in: range ?? NSRange(location: 0, length: text.length)
        ) { value, range, _ in
            let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            style.paragraphSpacing = spacing
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    private static func rendered(
        _ block: MarkdownBlock, pointSize: CGFloat, lineSpacing: CGFloat,
        blockSpacing: CGFloat, listItemSpacing: CGFloat?
    ) -> NSAttributedString {
        let body = UIFont.systemFont(ofSize: pointSize)

        switch block {
        case let .paragraph(text):
            return inline(text, font: body, lineSpacing: lineSpacing, keepingLinks: true)

        case let .heading(level, text):
            let size = level <= 2 ? pointSize + 2 : pointSize + 1
            return inline(
                text, font: .systemFont(ofSize: size, weight: .semibold),
                lineSpacing: lineSpacing, keepingLinks: true)

        case let .bullet(list), let .numbered(list):
            let runs = list.tightRuns.map { run in
                listRun(list, run: run, font: body, lineSpacing: lineSpacing, listItemSpacing: listItemSpacing)
            }
            if runs.count == 1 { return runs[0] }
            return joinBlocks(runs, pointSize: pointSize, blockSpacing: blockSpacing,
                              normalizeFontMetrics: listItemSpacing != nil)

        case let .code(text, _):
            let style = NSMutableParagraphStyle()
            style.lineSpacing = lineSpacing
            return NSAttributedString(
                string: text,
                attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: pointSize - 2, weight: .regular),
                    .foregroundColor: UIColor.label,
                    .paragraphStyle: style,
                ])

        case let .quote(text):
            let quoted = NSMutableAttributedString(
                attributedString: inline(
                    text, font: body, lineSpacing: lineSpacing, keepingLinks: true))
            ChatQuoteStyle.apply(to: quoted)
            return quoted

        case let .table(header, rows, alignments):
            return table(
                header: header, rows: rows, alignments: alignments,
                pointSize: pointSize, lineSpacing: lineSpacing)

        case .rule:
            // A reply's rules are lifted out into their own full-width view by
            // `AgentTurnSegment.split`; this is reached only by text rendered as
            // one body without that split, such as reasoning. A run of line
            // characters has no width of its own to match, so it is kept short
            // enough never to wrap on the narrowest column.
            return NSAttributedString(
                string: String(repeating: "\u{2500}", count: 6),
                attributes: [.font: body, .foregroundColor: UIColor.tertiaryLabel])
        }
    }

    /// A table as monospaced text with each column padded to its widest cell.
    ///
    /// A continuous selectable body has no grid to draw into, and a table's
    /// meaning is its columns, so the columns are made of characters: padded
    /// cells in a monospaced font line up, and the copied text lines up too.
    /// Inline markdown inside cells is kept literal for the same reason; bold
    /// markers are a smaller loss than columns that drift.
    private static func table(
        header: [String], rows: [[String]], alignments: [MarkdownTableAlignment],
        pointSize: CGFloat, lineSpacing: CGFloat
    ) -> NSAttributedString {
        let lines = MarkdownTableLayout.copiedText(
            header: header, rows: rows, alignments: alignments)
            .components(separatedBy: "\n")
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        let font = UIFont.monospacedSystemFont(ofSize: pointSize - 2, weight: .regular)
        let output = NSMutableAttributedString(
            string: (lines.first ?? "") + "\n",
            attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: pointSize - 2, weight: .semibold),
                .foregroundColor: UIColor.label, .paragraphStyle: style,
            ])
        if lines.count > 1 {
            output.append(NSAttributedString(
                string: lines.dropFirst().joined(separator: "\n"),
                attributes: [
                    .font: font, .foregroundColor: UIColor.label,
                    .paragraphStyle: style,
                ]))
            let dividerRange = NSRange(
                location: output.string.utf16.distance(
                    from: output.string.utf16.startIndex,
                    to: output.string.utf16.index(
                        output.string.utf16.startIndex,
                        offsetBy: (lines.first ?? "").utf16.count + 1)),
                length: lines[1].utf16.count)
            output.addAttribute(
                .foregroundColor, value: UIColor.tertiaryLabel, range: dividerRange)
        }
        return output
    }

    /// One list, with each item's marker and a hanging indent so wrapped lines
    /// align under the item's text rather than under its marker.
    private static func listRun(
        _ list: MarkdownList, run: Range<Int>, font: UIFont, lineSpacing: CGFloat,
        listItemSpacing: CGFloat?
    ) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let indent: CGFloat = 18

        for index in run {
            if index > run.lowerBound, output.length > 0 {
                output.append(NSAttributedString(
                    string: "\n", attributes: output.attributes(at: output.length - 1, effectiveRange: nil)))
            }

            let style = NSMutableParagraphStyle()
            style.lineSpacing = lineSpacing
            style.headIndent = indent
            style.firstLineHeadIndent = 0
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]

            let line = NSMutableAttributedString(
                string: "\(list.marker(at: index))\t",
                attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel])
            line.append(inline(list.items[index], font: font, lineSpacing: lineSpacing, keepingLinks: true))
            line.addAttribute(
                .paragraphStyle, value: style,
                range: NSRange(location: 0, length: line.length))
            if line.length > 0 {
                let last = (line.string as NSString).paragraphRange(
                    for: NSRange(location: line.length - 1, length: 1))
                applyParagraphSpacing(listItemSpacing ?? 0, to: line, range: last)
            }
            output.append(line)
        }
        return output
    }

    /// One line's inline markdown — bold, italic, inline code — over a base font.
    ///
    /// The system parser reports formatting as presentation intents rather than
    /// fonts, so each run's intents are mapped onto a concrete font here. A line
    /// the parser rejects is kept as its literal text: showing the raw characters
    /// is a smaller loss than dropping what the agent said.
    ///
    /// A link's words are always kept. With `keepingLinks` its target is kept
    /// too, as the text's `.link`, for a text view that can open it (see
    /// `ChatLinks`). A label can't open a link, so by default the target is
    /// dropped and nothing looks tappable that isn't.
    static func inline(
        _ text: String, font: UIFont, lineSpacing: CGFloat, keepingLinks: Bool = false,
        mentions: MentionDisplaySnapshot? = nil,
        color: UIColor = .label, linkColor: UIColor? = nil, underlineLinks: Bool = false,
        preservingBaseFont: Bool = false, deferMentionImages: Bool = false
    ) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing

        let plain = NSAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])

        let mentions = mentions ?? (keepingLinks ? MentionDisplay.snapshot : nil) ?? MentionDisplaySnapshot()
        let text = mentions.items.isEmpty || MarkdownInlineCodeStyle.isMonospaced(font)
            ? text : MentionDisplay.marked(text, snapshot: mentions)
        guard let parsed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return plain }

        let output = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var intent = run.inlinePresentationIntent ?? []
            var link = run.link
            // An id that filled a code span arrives as a link with the code
            // marker; draw it as code and link the id itself.
            if let marked = link, let id = TextReferenceLinks.codeID(marked) {
                intent.insert(.code)
                link = URL(string: id)
            }
            let isCode = intent.contains(.code)
            var attributes: [NSAttributedString.Key: Any] = [
                .font: resolved(font: font, for: intent, preservingBaseFont: preservingBaseFont),
                .foregroundColor: isCode
                    ? MarkdownInlineCodeStyle.assistantForegroundColor
                    : color,
                .paragraphStyle: style,
            ]
            if keepingLinks, let link { attributes[.link] = link }
            if !isCode, let link,
               let chip = MentionDisplay.chip(for: link, font: attributes[.font] as? UIFont ?? font,
                   attributes: attributes, snapshot: mentions, deferImage: deferMentionImages) {
                output.append(chip)
                continue
            }
            // Only a web link is drawn as one here. The text view draws an
            // ask, file or artifact link as a chip while it opens (`ChatLinks`),
            // and a link that doesn't open must not look like one.
            if underlineLinks, let link, case .web = ChatLinkTarget(link) {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = linkColor ?? color
                attributes[.foregroundColor] = linkColor ?? color
            }
            output.append(NSAttributedString(string: piece, attributes: attributes))
        }
        return output
    }

    /// ToolText draws link labels without link actions, and code uses the
    /// block's colour and point size instead of the reply's code styling.
    static func toolText(_ text: String, font: UIFont, color: UIColor) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        // The parser keeps only an image's alt text. Keep the original block
        // instead so its unsupported image syntax still reads as written.
        guard let parsed = try? AttributedString(markdown: text, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)),
            !parsed.runs.contains(where: { $0.imageURL != nil }) else {
            return NSAttributedString(string: text, attributes: attributes)
        }
        let output = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var styled = attributes
            styled[.font] = resolved(font: font, for: intent, preservingBaseFont: true)
            if intent.contains(.strikethrough) { styled[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            output.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: styled))
        }
        return output
    }

    /// Text the system parser already parsed, such as a source map's
    /// rendered text, drawn the way `inline` draws a line: each run's intents
    /// mapped onto `font`, and links kept. Its characters are exactly the
    /// parsed text's, so offsets into one are offsets into the other.
    static func drawn(_ parsed: AttributedString, font: UIFont, lineSpacing: CGFloat) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        let output = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var attributes: [NSAttributedString.Key: Any] = [
                .font: resolved(font: font, for: intent),
                .foregroundColor: intent.contains(.code)
                    ? MarkdownInlineCodeStyle.assistantForegroundColor : UIColor.label,
                .paragraphStyle: style,
            ]
            if let link = run.link { attributes[.link] = link }
            output.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return output
    }

    /// The font a run's intents call for.
    ///
    /// Bold and italic compose, so traits are accumulated rather than chosen
    /// between. Inline code replaces the family outright, which is why it is
    /// resolved first and returns immediately.
    private static func resolved(
        font: UIFont, for intent: InlinePresentationIntent, preservingBaseFont: Bool = false
    ) -> UIFont {
        if intent.contains(.code) {
            return .monospacedSystemFont(ofSize: preservingBaseFont ? font.pointSize : font.pointSize - 1, weight: .regular)
        }
        var traits = font.fontDescriptor.symbolicTraits
        if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
        if intent.contains(.emphasized) { traits.insert(.traitItalic) }
        // Rebuilding an unchanged serif descriptor can discard its medium or semibold weight.
        if preservingBaseFont, traits == font.fontDescriptor.symbolicTraits { return font }
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else {
            return font
        }
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }
}

import UIKit

/// A source recipe for the prose after the last prepared block. Inline rich
/// components retain their evaluated nodes and boxes inside the same paragraph.
@MainActor
struct RichReplyLiveProse {
    private var fixed: [RichReplySegment]
    private var keys: [String]
    private var start: Int
    private var replacements: [(range: Range<Int>, markdown: String)]
    private var attachments: [RichInlineAttachment]
    private var images: [UIImage] = []
    private var imageTraits = UITraitCollection.current
    private var cacheKey: String
    private var entryID: String
    private var width: CGFloat

    init?(anchor: RichReplyPrepared?, width: CGFloat, messageID: String) {
        self.width = width
        entryID = "live:\(messageID)"
        fixed = anchor?.segments ?? []
        keys = anchor?.segmentKeys ?? []
        cacheKey = anchor?.cacheKey ?? RichReplyStore.syntheticKey(
            width: width - 2 * TranscriptRowView.horizontalPadding, network: .unknown,
            digest: PushAppDelegate.richUIVersion?.catalog.digest ?? "")
        start = anchor?.sourceText.count ?? 0
        replacements = []
        attachments = []
        guard let anchor, case let .prose(section) = fixed.last else { return }
        fixed.removeLast()
        if !keys.isEmpty { keys.removeLast() }
        let spans = LiveRevealMarkdown.componentSpans(in: anchor.sourceText).filter(\.complete)
        let inlineNames: Set<String> = ["Badge", "Styled", "Citation", "ReferenceChip"]
        start = 0
        var inlineSpans: [Range<Int>] = []
        for span in spans {
            let source = anchor.sourceText.dropFirst(span.range.lowerBound).prefix(span.range.count)
            let name = source.dropFirst().prefix { $0.isLetter || $0.isNumber }
            if inlineNames.contains(String(name)) { inlineSpans.append(span.range) }
            else { start = span.range.upperBound; inlineSpans = [] }
        }
        var components: [RichJSON] = []
        func collect(_ node: RichJSON) {
            if node["c"] != nil || node["r"] != nil { components.append(node); return }
            for child in node["k"]?.array ?? [] { collect(child) }
        }
        for part in section.parts {
            if case let .text(text) = part {
                if attachments.isEmpty, !text.attachments.isEmpty {
                    imageTraits = UITraitCollection(userInterfaceStyle: text.imageStyle)
                }
                attachments += text.attachments
                text.string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.string.length)) { value, _, _ in
                    if let image = (value as? NSTextAttachment)?.image { images.append(image) }
                }
                for block in text.blocks { collect(block) }
            }
        }
        guard components.count == inlineSpans.count else { return nil }
        var collector: [RichReplyMarkdown.InlineComponent] = []
        for (range, node) in zip(inlineSpans, components) {
            guard let markdown = RichReplyMarkdown.inline([node], components: &collector) else { return nil }
            replacements.append((range, markdown))
        }
        guard collector.map(\.node) == attachments.map(\.node) else { return nil }
    }

    mutating func grow(text: String, textView: ((Int, Int) -> SelectableMarkdownTextView?)? = nil) -> RichReplyPrepared? {
        let contentWidth = width - 2 * TranscriptRowView.horizontalPadding
        guard contentWidth > 0, text.count >= start else { return nil }
        var source = ""
        var cursor = start
        for replacement in replacements {
            guard replacement.range.upperBound <= text.count else { return nil }
            source += text.dropFirst(cursor).prefix(replacement.range.lowerBound - cursor)
            source += replacement.markdown
            cursor = replacement.range.upperBound
        }
        source += text.dropFirst(cursor)
        let nodes = Self.nodes(source, components: attachments.map(\.node))
        let segmentIndex = fixed.count
        if imageTraits.hasDifferentColorAppearance(comparedTo: .current) {
            imageTraits = .current
            images = attachments.compactMap { attachment in
                guard let component = RichComponent(node: attachment.node, citationIndex: attachment.citationIndex) else { return nil }
                return RichChipImage.image(component: component, box: attachment.box.size, state: attachment.box.state)
            }
        }
        guard let section = RichProseBuilder.liveSection(nodes: nodes, attachments: attachments, images: images,
            width: contentWidth, textView: { textView?(segmentIndex, $0) }) else { return nil }
        var segments = fixed
        var segmentKeys = keys
        let index = segments.count
        if !section.parts.isEmpty {
            segments.append(.prose(section))
            segmentKeys.append("live-prose:\(source)")
        }
        let height = RichReplyLayout.frames(segments: segments, width: contentWidth).height
        return RichReplyPrepared(entryID: entryID, sourceText: text, width: width, cacheKey: cacheKey,
                                 segments: segments, segmentKeys: segmentKeys,
                                 liveProseIndex: index, height: ceil(height))
    }

    /// Reuse the phone's Markdown block walk, but retain the rich builder's
    /// fonts, item spacing, code/table parts and normalized block joining.
    private static func nodes(_ source: String, components: [RichJSON]) -> [RichJSON] {
        func inline(_ text: String) -> RichJSON {
            .object([("m", .string("live-prose")), ("text", .string(written(text))), ("liveComponents", .array(components))])
        }
        // Each line as the evaluated reply will have it: without the spaces around its break and without the backslash that marks one.
        func written(_ text: String) -> String {
            guard text.contains("\n") else { return text }
            let lines = text.components(separatedBy: "\n")
            return lines.enumerated().map { index, line in
                let end = index == lines.count - 1 ? line : line.replacing(/(\\|[ \t]+)$/, with: "")
                return index == 0 ? end : String(end.drop { $0 == " " || $0 == "\t" })
            }.joined(separator: "\n")
        }
        func block(_ kind: String, _ text: String, extra: [(key: String, value: RichJSON)] = []) -> RichJSON {
            .object([("m", .string(kind)), ("k", .array([inline(text)]))] + extra)
        }
        var nodes: [RichJSON] = []
        var quotes: [String] = []
        func flushQuotes() {
            if !quotes.isEmpty {
                nodes.append(.object([("m", .string("quote")),
                                      ("k", .array(Self.nodes(quotes.joined(separator: "\n"), components: components)))]))
                quotes = []
            }
        }
        let normalized = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.first?.isLetter == true, !normalized.contains("\n") {
            return [block("p", normalized)]
        }
        let lines = normalized.components(separatedBy: .newlines)
        func settingChildren(_ node: RichJSON, _ children: [RichJSON]) -> RichJSON {
            guard case let .object(members) = node else { return node }
            return .object(members.map { ($0.key, $0.key == "k" ? .array(children) : $0.value) })
        }
        func list(_ items: [String], spans: [MarkdownSourceSpan], ordered: Bool) -> (RichJSON, Int) {
            let raw = spans.map { lines[$0.startLine - 1] }
            let indents = raw.map { $0.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }
            var cursor = 0
            func build(_ indent: Int) -> RichJSON {
                let digits = raw[cursor].trimmingCharacters(in: .whitespaces).prefix(while: \.isNumber)
                let start = Int(digits) ?? 1
                var children: [RichJSON] = []
                while cursor < items.count, indents[cursor] >= indent {
                    if indents[cursor] > indent, let last = children.popLast() {
                        let nested = build(indents[cursor])
                        children.append(settingChildren(last, (last["k"]?.array ?? []) + [nested]))
                    } else {
                        var text = items[cursor]
                        let content: RichJSON
                        if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") || text.hasPrefix("[ ] ") {
                            let checked = !text.hasPrefix("[ ] ")
                            text = String(text.dropFirst(4))
                            content = .object([("m", .string("task")), ("checked", .bool(checked)), ("k", .array([inline(text)]))])
                        } else { content = inline(text) }
                        children.append(.object([("k", .array([content]))]))
                        cursor += 1
                    }
                }
                return .object([("m", .string("list")), ("ordered", .bool(ordered)),
                                ("start", .number(String(start))), ("k", .array(children))])
            }
            return (build(indents.first ?? 0), indents.first ?? 0)
        }
        var lastListIndent: Int?
        func appendList(_ node: RichJSON, indent: Int) {
            if let previousIndent = lastListIndent, let previous = nodes.last, previous["m"]?.string == "list" {
                var children = previous["k"]?.array ?? []
                if indent > previousIndent, let last = children.popLast() {
                    children.append(settingChildren(last, (last["k"]?.array ?? []) + [node]))
                    nodes[nodes.count - 1] = settingChildren(previous, children)
                    return
                } else if indent == previousIndent, previous["ordered"] == node["ordered"] {
                    nodes[nodes.count - 1] = settingChildren(previous, children + (node["k"]?.array ?? []))
                    return
                }
            }
            nodes.append(node)
            lastListIndent = indent
        }
        for sourced in MarkdownBlock.parseSourced(normalized, lineBreaks: .kept) {
            let part = sourced.block
            if case .quote = part {} else { flushQuotes() }
            switch part {
            case .bullet, .numbered: break
            default: lastListIndent = nil
            }
            switch part {
            case let .paragraph(text): nodes.append(block("p", text.trimmingCharacters(in: .whitespacesAndNewlines)))
            case let .heading(level, text): nodes.append(block("h", text, extra: [("level", .number(String(level)))]))
            case let .quote(text): quotes.append(text)
            case let .bullet(markdownList), let .numbered(markdownList):
                // Rich prose already joins adjacent runs and uses its own
                // nesting and spacing. Keep each run's indent for that join.
                for run in markdownList.tightRuns {
                    let (node, indent) = list(Array(markdownList.items[run]),
                                              spans: Array(sourced.itemSpans[run]), ordered: markdownList.start != nil)
                    appendList(node, indent: indent)
                }
            case let .code(text, language):
                nodes.append(.object([("m", .string("codeblock")), ("text", .string(text))]
                    + (language.map { [("lang", .string($0))] } ?? [])))
            case let .table(header, rows, _):
                func row(_ cells: [String]) -> RichJSON {
                    .object([("k", .array(cells.map { .object([("k", .array([inline($0)]))]) }))])
                }
                guard case let .object(cells) = row(header) else { continue }
                let head = RichJSON.object([("m", .string("thead"))] + cells)
                nodes.append(.object([("m", .string("table")), ("k", .array([head] + rows.map(row)))]))
            case .rule: nodes.append(.object([("m", .string("hr"))]))
            }
        }
        flushQuotes()
        return nodes
    }
}

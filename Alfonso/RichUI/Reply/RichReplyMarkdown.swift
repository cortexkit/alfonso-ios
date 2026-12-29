import Foundation

/// Turns the language library's tree nodes back into the Markdown source
/// the chat's prose builder reads.
///
/// The rich row never re-parses the stored reply: the tree the library
/// parsed is the truth, and its Markdown nodes already carry the text, the
/// emphasis and the links. This mapping serializes one inline run of those
/// nodes — a paragraph's children, a heading, a table cell — so the
/// existing `MarkdownAttributedText` path draws them exactly as it draws
/// today's replies. Block structure never goes through source: the prose
/// builder maps block nodes to views directly, so a paragraph that starts
/// with `#` or `|` cannot be re-read as a heading or a table.
///
/// Literal text is backslash-escaped so it cannot be re-read as markup: a
/// reply that says `a * b` means those characters, and without the escape
/// the emphasis they form would change the words' shape and move the
/// lines the row was measured from.
enum RichReplyMarkdown {
    /// A stand-in for one inline component (a Badge, Citation or
    /// ReferenceChip) inside serialized prose. Supplementary private-use
    /// characters keep every attachment index separate from the Styled
    /// delimiters and tone markers in the basic private-use area.
    static let attachmentBase: UInt32 = 0xF0000
    /// Marks the start and end of a Styled run's words.
    static let styledBegin = "\u{E002}"
    static let styledEnd = "\u{E003}"
    /// The base of one marker character per tone, written after `styledBegin`
    /// so a run names its own colour without a side table that nesting could
    /// shuffle.
    static let styledToneBase: UInt32 = 0xE010

    static func styledToneMarker(_ tone: RichTone) -> String {
        guard let index = RichTone.ordered.firstIndex(of: tone) else { return "" }
        return String(UnicodeScalar(styledToneBase + UInt32(index))!)
    }

    /// One inline component found while serializing, in sentinel order.
    struct InlineComponent: Equatable {
        var node: RichJSON
    }

    /// Serializes the children of one inline run. Returns nil when a node
    /// is not an inline kind the phone draws (an image, an unknown kind):
    /// the prose builder then draws that block's text form rather than
    /// discarding the rest of the reply.
    ///
    /// With `textForms`, inline components become their plain-text forms
    /// instead of sentinels, for places that cannot host an attachment —
    /// a Markdown table's grid cells, which are labels, not text views.
    static func inline(
        _ nodes: [RichJSON], components: inout [InlineComponent], textForms: Bool = false,
        refusal: RichRefusal? = nil
    ) -> String? {
        var output = ""
        for node in nodes {
            guard let piece = inlineNode(node, components: &components, textForms: textForms, refusal: refusal) else { return nil }
            output += piece
        }
        return output
    }

    private static func inlineNode(
        _ node: RichJSON, components: inout [InlineComponent], textForms: Bool,
        refusal: RichRefusal?
    ) -> String? {
        if let text = node["t"]?.string { return escape(text, preservingMentions: !textForms) }
        // A phone-only Markdown fragment between evaluated components. It is
        // never sent to the engine or interpreted as rich component syntax.
        if node["m"]?.string == "live-prose", let source = node["text"]?.string {
            let known = node["liveComponents"]?.array ?? []
            var output = ""
            for scalar in source.unicodeScalars {
                let index = Int(scalar.value) - Int(attachmentBase)
                if known.indices.contains(index) {
                    if textForms { output += RichComponent(node: known[index])?.textForm() ?? "" }
                    else {
                        components.append(InlineComponent(node: known[index]))
                        output += sentinel(components.count - 1)
                    }
                } else { output.unicodeScalars.append(scalar) }
            }
            return output
        }
        if let reference = node["r"]?.string {
            _ = reference
            if textForms { return RichComponent(node: node)?.textForm() }
            components.append(InlineComponent(node: node))
            return sentinel(components.count - 1)
        }
        if node["e"]?.string != nil {
            // An inline error marker: its code is for the agent, so the
            // prose keeps only the quiet dash the error cells use.
            return RichStateWording.errorCell
        }
        guard let kind = node["m"]?.string ?? node["c"]?.string else {
            refusal?.note("prose-inline:" + Self.describe(node))
            return nil
        }
        switch kind {
        case "code":
            guard let text = node["text"]?.string else {
                refusal?.note("prose-inline:code")
                return nil
            }
            return codeSpan(text)
        case "em":
            guard let inner = inline(node["k"]?.array ?? [], components: &components, textForms: textForms, refusal: refusal) else { return nil }
            return "*\(inner)*"
        case "strong":
            guard let inner = inline(node["k"]?.array ?? [], components: &components, textForms: textForms, refusal: refusal) else { return nil }
            return "**\(inner)**"
        case "del":
            guard let inner = inline(node["k"]?.array ?? [], components: &components, textForms: textForms, refusal: refusal) else { return nil }
            return "~~\(inner)~~"
        case "task":
            // A checkbox item keeps its state as the mark; the inline
            // serializer owns it so tasks work inside any inline run,
            // including a list item that mixes text and a checkbox.
            let checked = node["checked"] == .bool(true)
            guard let inner = inline(node["k"]?.array ?? [], components: &components, textForms: textForms, refusal: refusal) else { return nil }
            return "\(checked ? "☑" : "☐") \(inner)"
        case "link":
            guard let inner = inline(node["k"]?.array ?? [], components: &components, textForms: textForms, refusal: refusal),
                  let href = node["href"]?.string
            else {
                refusal?.note("prose-inline:link")
                return nil
            }
            // An inline picture has no bytes on the phone and must never
            // fetch its address, so only its words survive.
            if node["image"] != nil { return inner }
            return "[\(inner)](\(escapedHref(href)))"
        case "softbreak", "br":
            // Markdown lets an app write a single line break as a space. In a
            // reply it's nearly always meant: numbers below each other, an
            // address, a poem. So each break that was written stays one.
            return "\n"
        case "Styled":
            guard let inner = inline(node["k"]?.array ?? [], components: &components, textForms: textForms, refusal: refusal) else { return nil }
            if textForms { return inner }
            let tone = node["p"]?["tone"]?.string.flatMap(RichTone.init(rawValue:)) ?? .muted
            return styledBegin + styledToneMarker(tone) + inner + styledEnd
        case "Badge", "Citation", "ReferenceChip":
            if textForms { return RichComponent(node: node)?.textForm() }
            components.append(InlineComponent(node: node))
            return sentinel(components.count - 1)
        case "tool-row-inline":
            guard let component = node["component"] else { return nil }
            if textForms { return component["p"]?["label"]?.string ?? component["p"]?["id"]?.string ?? "" }
            components.append(InlineComponent(node: component))
            return sentinel(components.count - 1)
        default:
            // InlineCode, TaskCheckbox and anything newer: the words are
            // known even when their chrome is not, so they read as text
            // rather than dropping the sentence or the turn.
            let inner = node["k"]?.array ?? []
            if inner.isEmpty {
                refusal?.note("prose-inline:" + kind)
                return nil
            }
            return inline(inner, components: &components, textForms: textForms, refusal: refusal)
        }
    }

    /// Names a node for the fallback log: its Markdown or component kind,
    /// so the log says what refused without carrying reply text.
    static func describe(_ node: RichJSON) -> String {
        if let kind = node["m"]?.string { return "m=" + kind }
        if let kind = node["c"]?.string { return "c=" + kind }
        if node["t"] != nil { return "t" }
        if node["r"] != nil { return "r" }
        if node["e"] != nil { return "e" }
        return "unknown"
    }

    static func sentinel(_ index: Int) -> String {
        String(UnicodeScalar(attachmentBase + UInt32(index))!)
    }

    /// A code span that survives its own backticks: a span holding one
    /// backtick is wrapped in two, with the padding Markdown demands.
    static func codeSpan(_ text: String) -> String {
        text.contains("`") ? "`` \(text) ``" : "`\(text)`"
    }

    /// An href that cannot close its own parentheses early. One with a
    /// space or a parenthesis is wrapped in angles, which Markdown reads
    /// as one destination.
    static func escapedHref(_ href: String) -> String {
        if href.contains(" ") || href.contains("(") || href.contains(")") { return "<\(href)>" }
        return href
    }

    /// Backslash-escapes every ASCII punctuation mark that could start an
    /// inline construct. The chat's inline parser reads backslash escapes,
    /// so an escaped mark draws as itself and re-parsing can only give
    /// back these same words.
    static func escape(_ text: String, preservingMentions: Bool = false) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            // An at sign cannot start Markdown formatting. Keeping it visible
            // lets the shared reference resolver recognize rich prose mentions.
            if preservingMentions, scalar.value == 0x40 {
                output.append("@")
                continue
            }
            switch scalar.value {
            case 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29,
                 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F, 0x3A, 0x3B, 0x3C,
                 0x3D, 0x3E, 0x3F, 0x40, 0x5B, 0x5C, 0x5D, 0x5E, 0x5F,
                 0x60, 0x7B, 0x7C, 0x7D, 0x7E:
                output.append("\\")
                output.append(Character(scalar))
            default:
                output.append(Character(scalar))
            }
        }
        return output
    }

    /// Counts the citations in nodes, in document order, so each citation
    /// takes the number of its position among the reply's sources.
    static func citationCount(_ nodes: [RichJSON]) -> Int {
        nodes.reduce(0) { count, node in
            count + (node["c"]?.string == "Citation" ? 1 : 0)
                + citationCount(node["k"]?.array ?? [])
        }
    }

    /// Reads the library's decimal strings the way the phone formats table
    /// cells, so a written-data Table draws the same numbers the catalog
    /// formats them as.
    static func plainText(_ nodes: [RichJSON]) -> String {
        nodes.map { node in
            if let text = node["t"]?.string { return text }
            if let code = node["text"]?.string { return code }
            return plainText(node["k"]?.array ?? [])
        }.joined()
    }
}

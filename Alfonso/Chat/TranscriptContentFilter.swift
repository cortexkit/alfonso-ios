import Foundation

/// Removes machine-injected passages from a conversation turn.
enum TranscriptInjectedBlockFilter {
    /// Passages that are injected rather than typed.
    ///
    /// Matched by their delimiters because their contents vary. Unknown tags stay
    /// visible: showing unfamiliar context is safer than hiding words the reader
    /// may have written.
    static let injectedTags = ["system-reminder", "ctx-search-hint", "system-warning"]

    /// A notice's words without the delimiter its sending module wrapped them in.
    ///
    /// A module notice to the agent, such as a Magic Context reminder, can arrive
    /// as one whole `<system-reminder>...</system-reminder>` block. The phone
    /// already labels a notice with its sender, so the tag would only repeat
    /// that as markup. Only a single block that spans the whole text is
    /// unwrapped. Anything else is shown as sent, because cutting part of a
    /// notice would hide words the agent saw.
    static func unwrapNotice(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for tag in injectedTags {
            let close = "</\(tag)>"
            guard let opener = nextOpener("<\(tag)", in: trimmed, from: trimmed.startIndex),
                  opener.lowerBound == trimmed.startIndex, trimmed.hasSuffix(close),
                  let openerEnd = trimmed.range(of: ">", range: opener.upperBound..<trimmed.endIndex)
            else { continue }
            let inner = trimmed[openerEnd.upperBound..<trimmed.index(trimmed.endIndex, offsetBy: -close.count)]
            // A second block inside means the text is several notices, not one.
            guard inner.range(of: close) == nil, nextOpener("<\(tag)", in: String(inner), from: inner.startIndex) == nil
            else { return text }
            let unwrapped = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            return unwrapped.isEmpty ? text : unwrapped
        }
        return text
    }

    /// The next `<tag` that begins this exact element.
    ///
    /// The name must be followed by `>` or whitespace (before attributes), so a
    /// longer name that merely starts the same way, such as `<system-reminders>`
    /// or `<system-warning-foo>`, is a different tag and stays visible.
    private static func nextOpener(
        _ open: String, in text: String, from start: String.Index
    ) -> Range<String.Index>? {
        var from = start
        while let found = text.range(of: open, range: from..<text.endIndex) {
            if found.upperBound < text.endIndex {
                let next = text[found.upperBound]
                if next == ">" || next.isWhitespace { return found }
            }
            from = found.upperBound
        }
        return nil
    }
}

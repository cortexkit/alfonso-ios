import UIKit

/// The mention being typed: an "@" and the letters after it, ending at the
/// caret.
///
/// Positions are UTF-16 offsets, the units `UITextView.selectedRange` uses,
/// so a draft with an emoji or a chip before the "@" still finds it.
struct MentionQuery: Equatable {
    /// The "@" and the letters typed after it.
    let range: NSRange
    /// The letters typed after the "@", possibly none.
    let prefix: String

    /// The mention being typed when the caret is at `caret`, or nil when the
    /// caret doesn't follow one.
    ///
    /// The "@" must not come right after a letter, digit or "_": one that
    /// does is part of a word or an address such as "me@host". This is the
    /// rule the desktop app and the prefrontal service use, so "(@", ", @" and an
    /// "@" at the start of a line all start a mention.
    static func at(_ caret: Int, in text: String) -> MentionQuery? {
        let draft = text as NSString
        guard caret >= 0, caret <= draft.length else { return nil }
        var start = caret
        while start > 0, MentionName.continues(draft.character(at: start - 1)) { start -= 1 }
        guard start > 0, draft.character(at: start - 1) == atSign else { return nil }
        let at = start - 1
        if at > 0, MentionName.isWordUnit(draft.character(at: at - 1)) { return nil }
        return MentionQuery(
            range: NSRange(location: at, length: caret - at),
            prefix: draft.substring(with: NSRange(location: start, length: caret - start)))
    }

    private static let atSign: unichar = 0x40
}

/// Which characters make up a name after an "@".
enum MentionName {
    /// A letter, digit or "_". An "@" right after one is part of a word.
    /// Combining marks are left out, because Foundation's alphanumerics
    /// include them and the prefrontal service counts them only after a name.
    static func isWordUnit(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return wordCharacters.contains(scalar) || scalar == "_"
    }

    /// Whether a UTF-16 unit carries a name on: a letter or digit, "_" or "-",
    /// the characters at which the prefrontal service's mention matching doesn't
    /// end a name. Half of a surrogate pair never is, so an emoji ends it.
    static func continues(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-"
    }

    /// Whether `name` is one run of name characters, so "@" and it read back
    /// as one mention.
    static func isOneWord(_ name: String) -> Bool {
        !name.isEmpty && name.utf16.allSatisfy(continues)
    }

    private static let wordCharacters = CharacterSet.alphanumerics.subtracting(.nonBaseCharacters)
}

/// Reading and writing chips in a draft's text.
@MainActor
enum MentionDraft {
    /// The draft as it is sent and saved: every chip written as "@" and the
    /// name it stands for, the rest as typed.
    static func plainText(of text: NSAttributedString) -> String {
        let output = NSMutableString(string: text.string)
        text.enumerateAttribute(
            .attachment, in: NSRange(location: 0, length: text.length), options: .reverse
        ) { value, range, _ in
            guard let chip = value as? MentionChipAttachment else { return }
            output.replaceCharacters(in: range, with: "@" + chip.target.name)
        }
        return output as String
    }

    /// The text view's draft as it is sent and saved.
    static func plainText(of textView: UITextView) -> String {
        plainText(of: textView.textStorage)
    }

    /// The mention being typed in `textView`, or nil when none is: also nil
    /// while a selection spans characters or the keyboard is still composing
    /// characters (marked text), whose letters aren't in the draft yet.
    static func query(in textView: UITextView) -> MentionQuery? {
        guard textView.markedTextRange == nil, textView.selectedRange.length == 0 else { return nil }
        return MentionQuery.at(textView.selectedRange.location, in: textView.textStorage.string)
    }

    /// Replaces the typed "@" and letters with a chip for `target`, then a
    /// space, and puts the caret after them. A space already after the
    /// mention is kept rather than doubled, and the caret goes past it.
    /// Ends as any edit of the draft does, by telling the text view's
    /// delegate that the text changed.
    static func insert(_ target: MentionTarget, replacing query: MentionQuery, in textView: UITextView) {
        let storage = textView.textStorage
        guard NSMaxRange(query.range) <= storage.length else { return }
        let font = textView.font ?? .systemFont(ofSize: ComposerMetrics.pointSize)
        var attributes = textView.typingAttributes
        attributes[.attachment] = nil
        attributes[.font] = attributes[.font] ?? font
        let end = NSMaxRange(query.range)
        let followedBySpace = end < storage.length
            && CharacterSet.whitespacesAndNewlines.contains(
                Unicode.Scalar((storage.string as NSString).character(at: end)) ?? "x")
        let replacement = NSMutableAttributedString(
            attributedString: MentionChip.attributed(target, font: font, attributes: attributes))
        if !followedBySpace { replacement.append(NSAttributedString(string: " ", attributes: attributes)) }
        storage.beginEditing()
        storage.replaceCharacters(in: query.range, with: replacement)
        storage.endEditing()
        // The text view's own undo steps describe the text as it was before
        // this edit, which it didn't make itself; replaying one would put
        // characters back in the wrong places.
        textView.undoManager?.removeAllActions()
        textView.selectedRange = NSRange(location: query.range.location + replacement.length + (followedBySpace ? 1 : 0), length: 0)
        textView.typingAttributes = attributes
        textView.delegate?.textViewDidChange?(textView)
    }

    /// Whom the chips in `text` name, in order.
    static func chips(in text: NSAttributedString) -> [MentionTarget] {
        var found: [MentionTarget] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let chip = value as? MentionChipAttachment { found.append(chip.target) }
        }
        return found
    }
}

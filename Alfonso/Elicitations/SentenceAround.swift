import Foundation

/// A sentence of the catalog on both sides of one value, for a page that draws the value in letters of its own. Where the value
/// stands is up to the language.
struct SentenceAround {
    let before: String
    let after: String

    /// `sentence` gets a character that nobody can see, in the place of the value. Another value of the same sentence mustn't
    /// have it: `VaultAccessLiteral` writes it out in names that come from elsewhere.
    init(_ sentence: (String) -> LocalizedStringResource) {
        let mark: Unicode.Scalar = "\u{2063}"
        let text = String(localized: sentence(String(mark)))
        guard let place = text.unicodeScalars.firstIndex(of: mark) else {
            before = text
            after = ""
            return
        }
        before = String(text[..<place])
        after = String(text[text.unicodeScalars.index(after: place)...])
    }
}

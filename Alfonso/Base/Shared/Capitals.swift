import Foundation

extension String {
    /// In capitals, by the rules of the app's language: the Turkish "i" becomes "İ". For the app's own words. A name or a word from a
    /// computer takes `uppercased()`, because "Linear" would become "LİNEAR".
    package var inCapitals: String { uppercased(with: .current) }

    /// One of the app's own texts, beginning like a sentence. It can begin with a small letter because a name stands there, or a word that
    /// also comes in the middle.
    package var asSentenceStart: String { prefix(1).uppercased(with: .current) + dropFirst() }
}

private extension Substring {
    func uppercased(with locale: Locale) -> String { String(self).uppercased(with: locale) }
}

import Foundation

/// The words of a search field, each of which has to be somewhere in what is searched.
struct PermissionSearch {
    private let words: [String]
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    init(_ query: String) { words = query.split(whereSeparator: \.isWhitespace).map(String.init) }
    var isEmpty: Bool { words.isEmpty }

    func matches(_ text: String) -> Bool {
        words.allSatisfy { text.range(of: $0, options: Self.options) != nil }
    }

    func ranges(in text: String) -> [NSRange] {
        words.flatMap { word -> [NSRange] in
            var start = text.startIndex
            var results: [NSRange] = []
            while start < text.endIndex,
                  let range = text.range(of: word, options: Self.options, range: start..<text.endIndex) {
                results.append(NSRange(range, in: text))
                start = range.upperBound
            }
            return results
        }
    }
}

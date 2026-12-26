import Foundation

enum MarkdownAnchorError: Error, Equatable {
    /// Only the quote itself can be too large. Context is a matching aid that
    /// is shortened to fit, so it never refuses a note.
    enum Field: String { case exact }
    case tooLarge(field: Field)
    case invalidByteRange
}

/// A source quote, not a rendered quote. Prefrontal can store these fields opaquely;
/// only the reader needs to interpret them when a later file version arrives.
struct MarkdownAnchor: Codable, Equatable, Sendable {
    let exact: String
    let prefix: String
    let suffix: String
    let start: Int
    let end: Int
    let startLine: Int
    let endLine: Int

    enum Location: Equatable {
        case found(byteRange: Range<Int>, lines: ClosedRange<Int>)
        case outdated
    }

    static func make(file: String, byteRange: Range<Int>) throws -> Self {
        guard byteRange.lowerBound >= 0, byteRange.upperBound <= file.utf8.count,
              !byteRange.isEmpty else { throw MarkdownAnchorError.invalidByteRange }
        let bytes = file.utf8
        let first = bytes.index(bytes.startIndex, offsetBy: byteRange.lowerBound)
        let last = bytes.index(bytes.startIndex, offsetBy: byteRange.upperBound)
        // A quote must never begin or end in the middle of a grapheme cluster,
        // or its context would have to cut one. `samePosition(in:)` on a String
        // answers nil for an offset inside a scalar or inside a cluster; the
        // anchor tests pin both, since this guard relies on that behaviour.
        guard let start = first.samePosition(in: file), let end = last.samePosition(in: file) else {
            throw MarkdownAnchorError.invalidByteRange
        }
        // The quote is what the agent reads, so it is refused over the cap
        // rather than cut. Context only helps find the quote again, so it takes
        // what fits: a passage beside emoji-heavy text still gets a note.
        let exact = String(file[start..<end])
        guard exact.utf8.count <= 4_096 else { throw MarkdownAnchorError.tooLarge(field: .exact) }
        let prefix = String(context(file[..<start].reversed()).reversed())
        let suffix = String(context(file[end...]))
        let span = MarkdownSourceSpan.inFile(file, byteRange: byteRange)
        return Self(exact: exact, prefix: prefix, suffix: suffix,
                    start: span.start, end: span.end, startLine: span.startLine, endLine: span.endLine)
    }

    /// Whole grapheme clusters taken outward from the quote, nearest first,
    /// stopping before the 33rd cluster or before one that would pass 256 UTF-8
    /// bytes. It stops rather than skipping a large cluster, so the context
    /// always touches the quote and is never cut inside a cluster.
    private static func context(_ outward: some Sequence<Character>) -> [Character] {
        var taken: [Character] = []
        var bytes = 0
        for character in outward {
            let size = character.utf8.count
            guard taken.count < 32, bytes + size <= 256 else { break }
            taken.append(character)
            bytes += size
        }
        return taken
    }

    static func make(file: String, renderedRange: Range<Int>, in text: MarkdownSourceText) throws -> Self {
        let map = try MarkdownCharacterMap(text)
        return try make(file: file, byteRange: map.sourceRange(for: renderedRange))
    }

    static func make(file: String, block: MarkdownSourcedBlock) throws -> Self {
        try make(file: file, byteRange: block.span.byteRange)
    }

    /// Prefer every exact occurrence whose surrounding source matches both
    /// contexts. Exactly one contextual match wins. Otherwise only a globally
    /// unique exact occurrence may move the note; zero or several are outdated.
    /// Stored offsets are deliberately not a tie-breaker: proximity is a guess.
    func locate(in newFile: String) -> Location {
        guard let match = locateByteRange(in: Data(newFile.utf8)) else { return .outdated }
        let span = MarkdownSourceSpan.inFile(newFile, byteRange: match)
        return .found(byteRange: match, lines: span.startLine...span.endLine)
    }

    /// Finds the quote in shared UTF-8 bytes without counting lines the caller won't use.
    func locateByteRange(in data: Data) -> Range<Int>? {
        guard !exact.isEmpty else { return nil }
        let needle = Data(exact.utf8)
        let before = Array(prefix.utf8)
        let after = Array(suffix.utf8)
        var matches: [Range<Int>] = []
        var contextual: [Range<Int>] = []
        var cursor = 0
        while cursor <= data.count - needle.count,
              let range = data.range(of: needle, in: cursor..<data.count) {
            matches.append(range)
            if data[..<range.lowerBound].suffix(before.count).elementsEqual(before),
               data[range.upperBound...].prefix(after.count).elementsEqual(after) {
                contextual.append(range)
            }
            // Advance one byte rather than the quote's length so overlapping
            // occurrences cannot masquerade as a unique match.
            cursor = range.lowerBound + 1
        }
        if contextual.count == 1 { return contextual[0] }
        if matches.count == 1 { return matches[0] }
        return nil
    }
}

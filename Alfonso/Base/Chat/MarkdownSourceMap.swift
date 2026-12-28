import Foundation

/// File coordinates are UTF-8 bytes, end exclusive; line numbers are physical,
/// one-based lines, with CRLF counted as one line ending.
package struct MarkdownSourceSpan: Equatable, Sendable {
    package let start: Int
    package let end: Int
    package let startLine: Int
    package let endLine: Int

    package var byteRange: Range<Int> { start..<end }

    package static func inFile(_ file: String, byteRange: Range<Int>) -> Self {
        MarkdownSourceFile(file).span(byteRange)
    }

    package init(start: Int, end: Int, startLine: Int, endLine: Int) {
        self.start = start
        self.end = end
        self.startLine = startLine
        self.endLine = endLine
    }
}

package struct MarkdownSourcedBlock {
    package let block: MarkdownBlock
    package let span: MarkdownSourceSpan
    /// One entry for prose, one per list item, or table cells in row-major order
    /// (header first). Code and rules have no inline-rendered entries.
    package let texts: [MarkdownSourceText]
    package let itemSpans: [MarkdownSourceSpan]
    package let cellSpans: [[MarkdownSourceSpan]]

    package init(block: MarkdownBlock, span: MarkdownSourceSpan, texts: [MarkdownSourceText], itemSpans: [MarkdownSourceSpan], cellSpans: [[MarkdownSourceSpan]]) {
        self.block = block
        self.span = span
        self.texts = texts
        self.itemSpans = itemSpans
        self.cellSpans = cellSpans
    }
}

/// The inline parser's input plus a byte-by-byte provenance table. A synthetic
/// joining space/newline points at the removed source whitespace and line break.
package struct MarkdownSourceText {
    package let text: String
    fileprivate let origins: [Range<Int>]
    fileprivate let emptyOffset: Int

    fileprivate var byteRange: Range<Int> {
        (origins.first?.lowerBound ?? emptyOffset)..<(origins.last?.upperBound ?? emptyOffset)
    }

    fileprivate func slice(_ range: Range<String.Index>) -> Self {
        let start = text.utf8.distance(from: text.utf8.startIndex, to: range.lowerBound)
        let end = text.utf8.distance(from: text.utf8.startIndex, to: range.upperBound)
        return Self(text: String(text[range]), origins: Array(origins[start..<end]),
                    emptyOffset: start < origins.count ? origins[start].lowerBound : byteRange.upperBound)
    }

    fileprivate func trimmed() -> Self {
        let whitespace = CharacterSet.whitespaces
        let first = text.unicodeScalars.firstIndex { !whitespace.contains($0) } ?? text.endIndex
        let last = text.unicodeScalars.lastIndex { !whitespace.contains($0) }
            .map { text.unicodeScalars.index(after: $0) } ?? first
        return slice(first..<last)
    }

    fileprivate static func join(_ lines: [Self], _ mode: MarkdownBlock.LineBreaks) -> Self {
        guard let first = lines.first else { return Self(text: "", origins: [], emptyOffset: 0) }
        var text = ""
        var origins: [Range<Int>] = []
        for (index, raw) in lines.enumerated() {
            var line = raw
            if mode == .joined, index > 0 {
                let start = line.text.firstIndex { $0 != " " && $0 != "\t" } ?? line.text.endIndex
                line = line.slice(start..<line.text.endIndex)
            }
            if index == lines.count - 1 {
                text += line.text
                origins += line.origins
                break
            }
            var separator = "\n"
            if mode == .joined {
                if line.text.hasSuffix("\\") {
                    line = line.slice(line.text.startIndex..<line.text.index(before: line.text.endIndex))
                } else {
                    let hardBreak = line.text.hasSuffix("  ")
                    let end = line.text.lastIndex { hardBreak ? $0 != " " : ($0 != " " && $0 != "\t") }
                        .map { line.text.index(after: $0) } ?? line.text.startIndex
                    line = line.slice(line.text.startIndex..<end)
                    separator = hardBreak ? "\n" : " "
                }
            }
            text += line.text + separator
            origins += line.origins
            origins.append(line.byteRange.upperBound..<lines[index + 1].byteRange.lowerBound)
        }
        return Self(text: text, origins: origins, emptyOffset: first.emptyOffset)
    }
}

extension MarkdownBlock {
    package static func parseSourced(_ markdown: String, lineBreaks: LineBreaks = .kept) -> [MarkdownSourcedBlock] {
        var observer = MarkdownSourcedWalk(file: markdown, mode: lineBreaks)
        _ = walk(markdown, lineBreaks: lineBreaks, observer: &observer)
        return observer.blocks
    }
}

package enum MarkdownWalkKind { case paragraph, bullets, numbers, fence, single, table }

package protocol MarkdownWalkObserver {
    mutating func paragraphLine(_ line: Int)
    mutating func itemLine(_ line: Int, numbered: Bool, continuation: Bool)
    mutating func openFence(line: Int)
    mutating func emit(_ block: MarkdownBlock, kind: MarkdownWalkKind, line: Int, end: Int)
    /// Called once, after the last line.
    mutating func reachedEnd(insideFence: Bool)
}

extension MarkdownWalkObserver {
    @inline(__always) package mutating func reachedEnd(insideFence _: Bool) {}
}

package struct MarkdownUnsourcedWalk: MarkdownWalkObserver {
    @inline(__always) package mutating func paragraphLine(_: Int) {}
    @inline(__always) package mutating func itemLine(_: Int, numbered _: Bool, continuation _: Bool) {}
    @inline(__always) package mutating func openFence(line _: Int) {}
    @inline(__always) package mutating func emit(_: MarkdownBlock, kind _: MarkdownWalkKind, line _: Int, end _: Int) {}

    package init() {}
}

/// Matches Foundation's component splitting, including its empty component
/// between CR and LF, without mistaking that component for a physical line.
/// Lines hold only byte ranges; a line's per-byte provenance table is built
/// when a block asks for it, so a large document costs a few integers per line
/// rather than a table entry per byte of the whole file.
private struct MarkdownSourceFile {
    let bytes: [UInt8]
    let lineRanges: [Range<Int>]
    let lineStarts: [Int]

    init(_ file: String) {
        var ranges: [Range<Int>] = []
        var starts = [0]
        var offset = 0
        var start = 0
        var previousCR = false
        for scalar in file.unicodeScalars {
            let length = scalar.utf8.count
            if CharacterSet.newlines.contains(scalar) {
                ranges.append(start..<offset)
                start = offset + length
                if scalar == "\n", previousCR {
                    starts[starts.count - 1] = start
                } else {
                    starts.append(start)
                }
            }
            previousCR = scalar == "\r"
            offset += length
        }
        ranges.append(start..<offset)
        bytes = Array(file.utf8)
        lineRanges = ranges
        lineStarts = starts
    }

    func line(_ index: Int) -> MarkdownSourceText {
        let range = lineRanges[index]
        return MarkdownSourceText(text: String(decoding: bytes[range], as: UTF8.self),
            origins: range.map { $0..<($0 + 1) }, emptyOffset: range.lowerBound)
    }

    func span(_ range: Range<Int>) -> MarkdownSourceSpan {
        func line(at offset: Int) -> Int {
            // A binary search keeps large reader documents inexpensive.
            var low = 0
            var high = lineStarts.count
            while low < high {
                let middle = (low + high) / 2
                if lineStarts[middle] <= offset { low = middle + 1 } else { high = middle }
            }
            return max(1, low)
        }
        return MarkdownSourceSpan(start: range.lowerBound, end: range.upperBound,
            startLine: line(at: range.lowerBound), endLine: line(at: max(range.lowerBound, range.upperBound - 1)))
    }
}

private struct MarkdownSourcedWalk: MarkdownWalkObserver {
    let file: MarkdownSourceFile
    let mode: MarkdownBlock.LineBreaks
    var blocks: [MarkdownSourcedBlock] = []
    var paragraph: [Int] = []
    var bullets: [[Int]] = []
    var numbers: [[Int]] = []
    var fenceStart = 0

    init(file: String, mode: MarkdownBlock.LineBreaks) {
        self.file = MarkdownSourceFile(file)
        self.mode = mode
    }

    mutating func paragraphLine(_ line: Int) { paragraph.append(line) }
    mutating func itemLine(_ line: Int, numbered: Bool, continuation: Bool) {
        if numbered {
            if continuation { numbers[numbers.count - 1].append(line) } else { numbers.append([line]) }
        } else {
            if continuation { bullets[bullets.count - 1].append(line) } else { bullets.append([line]) }
        }
    }
    mutating func openFence(line: Int) { fenceStart = line }

    func span(_ first: Int, _ last: Int) -> MarkdownSourceSpan {
        file.span(file.lineRanges[first].lowerBound..<file.lineRanges[last].upperBound)
    }

    func tail(_ line: Int, bytes: Int) -> MarkdownSourceText {
        let text = file.line(line).trimmed()
        let index = text.text.utf8.index(text.text.utf8.endIndex, offsetBy: -bytes)
        return text.slice(index..<text.text.endIndex)
    }

    mutating func emit(_ block: MarkdownBlock, kind: MarkdownWalkKind, line: Int, end: Int) {
        var blockSpan: MarkdownSourceSpan
        var texts: [MarkdownSourceText] = []
        var items: [MarkdownSourceSpan] = []
        var cells: [[MarkdownSourceSpan]] = []
        switch kind {
        case .paragraph:
            blockSpan = span(paragraph[0], paragraph.last!)
            texts = [.join(paragraph.map { file.line($0) }, mode)]
            paragraph = []
        case .bullets, .numbers:
            let groups = kind == .bullets ? bullets : numbers
            guard let list = block.list else { preconditionFailure("List emission requires list text") }
            for (index, group) in groups.enumerated() {
                // Continuations are joined incrementally by the block walker.
                // Replay that order, rather than treating every line as a fresh item.
                let firstLine = file.line(group[0]).trimmed()
                let markerEnd: String.Index
                if kind == .bullets { markerEnd = firstLine.text.index(firstLine.text.startIndex, offsetBy: 2) }
                else { markerEnd = firstLine.text.index(firstLine.text.firstIndex(of: ".")!, offsetBy: 2) }
                var text = firstLine.slice(markerEnd..<firstLine.text.endIndex)
                for continuation in group.dropFirst() {
                    text = .join([text, file.line(continuation).trimmed()], mode)
                }
                assert(text.text == list.items[index])
                texts.append(text)
                items.append(span(group[0], group.last!))
            }
            blockSpan = span(groups[0][0], groups.last!.last!)
            if kind == .bullets { bullets = [] } else { numbers = [] }
        case .fence:
            blockSpan = span(fenceStart, line)
        case .single:
            blockSpan = span(line, line)
            switch block {
            case .heading(_, let value), .quote(let value): texts = [tail(line, bytes: value.utf8.count)]
            default: break
            }
        case .table:
            blockSpan = span(line, end)
            for row in [line] + Array((line + 2)..<(end + 1)) {
                let rowTexts = tableTexts(file.line(row).trimmed())
                texts += rowTexts
                cells.append(rowTexts.map { file.span($0.byteRange) })
            }
        }
        blocks.append(MarkdownSourcedBlock(block: block, span: blockSpan, texts: texts,
                                          itemSpans: items, cellSpans: cells))
    }

    func tableTexts(_ line: MarkdownSourceText) -> [MarkdownSourceText] {
        var cells: [MarkdownSourceText] = []
        var text = ""
        var origins: [Range<Int>] = []
        var empty = line.emptyOffset
        var index = line.text.startIndex
        func appendCell() {
            cells.append(MarkdownSourceText(text: text, origins: origins, emptyOffset: empty).trimmed())
            text = ""
            origins = []
        }
        while index < line.text.endIndex {
            let next = line.text.index(after: index)
            if line.text[index] == "\\", next < line.text.endIndex, line.text[next] == "|" {
                let after = line.text.index(after: next)
                let token = line.slice(index..<after).byteRange
                text += "|"
                origins.append(token)
                index = after
            } else if line.text[index] == "|" {
                appendCell()
                empty = line.slice(next..<next).emptyOffset
                index = next
            } else {
                let part = line.slice(index..<next)
                text += part.text
                origins += part.origins
                index = next
            }
        }
        appendCell()
        if line.text.hasPrefix("|") { cells.removeFirst() }
        if line.text.hasSuffix("|"), !line.text.hasSuffix("\\|"), cells.count > 1 { cells.removeLast() }
        return cells
    }
}

/// Refusals are explicit so a selection UI can offer a whole-block note instead.
package enum MarkdownSourceMapError: Error, Equatable {
    case unmappable
    case invalidRenderedRange
}

/// Offsets address the UTF-16 view of `String(rendered.characters)`. Selections
/// must end on extended-grapheme boundaries; a surrogate or ZWJ sequence cannot
/// be partially selected. Each character retains its entire source token, so an
/// ampersand decoded from an entity anchors the entity, not an unrelated `&`.
package struct MarkdownCharacterMap {
    package let rendered: AttributedString
    private let characters: [(utf16: Range<Int>, source: Range<Int>)]

    package init(markdown: String) throws {
        try self.init(MarkdownSourceText(text: markdown, origins: markdown.utf8.indices.enumerated().map {
            $0.offset..<($0.offset + 1)
        }, emptyOffset: 0))
    }

    package init(_ source: MarkdownSourceText) throws {
        let parsed = try AttributedString(markdown: source.text, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, appliesSourcePositionAttributes: true))
        let runs = Array(parsed.runs)
        var renderedOrigins: [Range<Int>] = []
        for (index, run) in runs.enumerated() {
            let value = String(parsed[run.range].characters)
            let range: Range<String.Index>
            if let position = run.markdownSourcePosition,
               let positioned = Range<String.Index>(position, in: source.text) {
                // Foundation's columns are one-based UTF-8 bytes, with an
                // inclusive end. Its range conversion also handles multibyte
                // final scalars and the inline parser's flattened line positions.
                range = positioned
            } else {
                // Foundation omits positions on backslash hard-break runs.
                // Only an exact break token between positioned neighbours is
                // recoverable; other missing positions must never become guesses.
                guard value == "\n", index > 0, index + 1 < runs.count,
                      let before = runs[index - 1].markdownSourcePosition,
                      let after = runs[index + 1].markdownSourcePosition,
                      let left = Range<String.Index>(before, in: source.text),
                      let right = Range<String.Index>(after, in: source.text),
                      left.upperBound <= right.lowerBound else { throw MarkdownSourceMapError.unmappable }
                let gap = source.text[left.upperBound..<right.lowerBound]
                guard let token = gap.range(of: "\\\n"),
                      gap[token.upperBound...].range(of: "\\\n") == nil else {
                    throw MarkdownSourceMapError.unmappable
                }
                let origin = source.slice(token).byteRange
                renderedOrigins.append(origin)
                continue
            }
            let input = source.slice(range)
            let code = run.inlinePresentationIntent?.contains(.code) == true
            let tokens = try Self.tokens(input, code: code)
            guard tokens.map(\.text).joined() == value else { throw MarkdownSourceMapError.unmappable }
            for token in tokens {
                renderedOrigins += Array(repeating: token.range, count: token.text.utf16.count)
            }
        }
        let string = String(parsed.characters)
        guard string.utf16.count == renderedOrigins.count else { throw MarkdownSourceMapError.unmappable }
        var entries: [(Range<Int>, Range<Int>)] = []
        var offset = 0
        for character in string {
            let end = offset + String(character).utf16.count
            let origins = renderedOrigins[offset..<end]
            guard let start = origins.map(\.lowerBound).min(), let stop = origins.map(\.upperBound).max() else {
                throw MarkdownSourceMapError.unmappable
            }
            entries.append((offset..<end, start..<stop))
            offset = end
        }
        rendered = parsed
        characters = entries
    }

    /// The rendered text that came from `byteRange` of the file: the UTF-16
    /// span from the first to the last character whose source overlaps it, or
    /// nil when none does. A note's underline is drawn over this span.
    package func renderedRange(overlapping byteRange: Range<Int>) -> Range<Int>? {
        let overlapping = characters.filter { $0.source.overlaps(byteRange) }
        guard let first = overlapping.first, let last = overlapping.last else { return nil }
        return first.utf16.lowerBound..<last.utf16.upperBound
    }

    package func sourceByteOffset(atUTF16Offset offset: Int) -> Int? {
        characters.first { $0.utf16.lowerBound == offset }?.source.lowerBound
    }

    package func sourceRange(for renderedRange: Range<Int>) throws -> Range<Int> {
        guard !renderedRange.isEmpty,
              let first = characters.firstIndex(where: { $0.utf16.lowerBound == renderedRange.lowerBound }),
              let last = characters.firstIndex(where: { $0.utf16.upperBound == renderedRange.upperBound }),
              first <= last else { throw MarkdownSourceMapError.invalidRenderedRange }
        let selected = characters[first...last]
        return selected.map(\.source.lowerBound).min()!..<selected.map(\.source.upperBound).max()!
    }

    private struct Token {
        let text: String
        let range: Range<Int>
    }

    private static func tokens(_ input: MarkdownSourceText, code: Bool) throws -> [Token] {
        var input = input
        if code, input.text.hasPrefix(" "), input.text.hasSuffix(" "),
           input.text.contains(where: { $0 != " " }) {
            input = input.slice(input.text.index(after: input.text.startIndex)..<input.text.index(before: input.text.endIndex))
        }
        var tokens: [Token] = []
        var index = input.text.startIndex
        let punctuation = CharacterSet(charactersIn: "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")
        while index < input.text.endIndex {
            var end = input.text.index(after: index)
            var value = String(input.text[index])
            if !code, value == "\\", end < input.text.endIndex,
               input.text[end].unicodeScalars.allSatisfy({ punctuation.contains($0) }) {
                value = String(input.text[end])
                end = input.text.index(after: end)
            } else if !code, value == "&",
                      let semicolon = input.text[index...].prefix(64).firstIndex(of: ";") {
                let candidateEnd = input.text.index(after: semicolon)
                let candidate = String(input.text[index..<candidateEnd])
                let body = candidate.dropFirst().dropLast()
                // Only `&name;`, `&#123;` or `&#x1F;` can be an entity. Without
                // this check, text such as `& \*;` that merely renders
                // differently would be taken for one and mapped as a single token.
                guard !body.isEmpty, body.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "#") }) else {
                    tokens.append(Token(text: value, range: input.slice(index..<end).byteRange))
                    index = end
                    continue
                }
                // Ask the same parser to decode named and numeric entities;
                // maintaining a separate entity dictionary would drift from it.
                let decoded = try AttributedString(markdown: candidate, options: .init(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace))
                let decodedText = String(decoded.characters)
                if decodedText != candidate {
                    value = decodedText
                    end = candidateEnd
                }
            } else if code, value == "\n" { value = " " }
            tokens.append(Token(text: value, range: input.slice(index..<end).byteRange))
            index = end
        }
        return tokens
    }
}

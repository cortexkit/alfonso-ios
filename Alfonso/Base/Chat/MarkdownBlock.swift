import Foundation

/// The alignment marker carried by one markdown table separator cell.
package enum MarkdownTableAlignment: Hashable {
    case unspecified
    case leading
    case center
    case trailing
}

/// Geometry and plain-text formatting shared by every markdown table surface.
package enum MarkdownTableLayout {
    package static let minimumColumnWidth: CGFloat = 56
    package static let maximumColumnWidth: CGFloat = 240

    /// Fixed drawing widths keep cells in one column from changing another row.
    ///
    /// Each column is as wide as its widest cell drawn on one line, clamped to
    /// the column limits. The measurement comes from the caller because only the
    /// surface that draws the cell knows its font: a width estimated from a
    /// character count undershoots at larger sizes, and a cell given less room
    /// than its longest word has nowhere to break but inside that word.
    ///
    /// - Parameter measure: the single-line drawn width of a cell; the flag is
    ///   true for the header row, which draws heavier.
    package static func columnWidths(
        header: [String], rows: [[String]],
        measure: (_ cell: String, _ isHeader: Bool) -> CGFloat
    ) -> [CGFloat] {
        let allRows = [header] + rows
        let columns = allRows.map(\.count).max() ?? 0
        return (0..<columns).map { column in
            let widest = allRows.enumerated().map { index, cells in
                cells.indices.contains(column) ? measure(cells[column], index == 0) : 0
            }.max() ?? 0
            return min(maximumColumnWidth, max(minimumColumnWidth, ceil(widest)))
        }
    }

    /// The narrowest each column may be drawn: as wide as its longest word, so
    /// that word needn't break inside itself, but never wider than the
    /// column's natural width (itself capped at the column maximum, so a word
    /// longer than that still breaks) or narrower than the column minimum.
    ///
    /// - Parameter measure: the drawn width of one word, measured as the
    ///   natural widths are.
    package static func minimumWidths(
        header: [String], rows: [[String]], natural: [CGFloat], measure: (_ word: String) -> CGFloat
    ) -> [CGFloat] {
        let allRows = [header] + rows
        return natural.indices.map { column in
            let widest = allRows.compactMap { $0.indices.contains(column) ? $0[column] : nil }
                .flatMap { $0.split(whereSeparator: \.isWhitespace) }
                .map { measure(String($0)) }
                .max() ?? 0
            return min(natural[column], max(minimumColumnWidth, ceil(widest)))
        }
    }

    /// Column widths for a table drawn within `available` points: the natural
    /// widths when they fit; otherwise each column narrowed toward its minimum,
    /// in proportion to how much it can give, until the table fits. Nil when
    /// even the minimums don't fit, and the table has to scroll sideways.
    package static func fitted(
        natural: [CGFloat], minimums: [CGFloat], available: CGFloat, spacing: CGFloat
    ) -> [CGFloat]? {
        let room = available - spacing * CGFloat(max(natural.count - 1, 0))
        let naturalTotal = natural.reduce(0, +)
        if naturalTotal <= room { return natural }
        let minimumTotal = minimums.reduce(0, +)
        guard minimumTotal <= room else { return nil }
        let give = naturalTotal - minimumTotal
        let share = give > 0 ? (room - minimumTotal) / give : 0
        return zip(natural, minimums).map { natural, minimum in
            (minimum + (natural - minimum) * share).rounded(.down)
        }
    }

    /// Character widths are also the basis of the aligned plain text copied out.
    package static func characterWidths(header: [String], rows: [[String]]) -> [Int] {
        let allRows = [header] + rows
        let columns = allRows.map(\.count).max() ?? 0
        return (0..<columns).map { column in
            allRows.map { $0.count > column ? $0[column].count : 0 }.max() ?? 0
        }
    }

    package static func copiedText(
        header: [String], rows: [[String]], alignments: [MarkdownTableAlignment]
    ) -> String {
        let widths = characterWidths(header: header, rows: rows)
        func line(_ cells: [String]) -> String {
            widths.indices.map { column in
                let cell = cells.count > column ? cells[column] : ""
                let missing = max(widths[column] - cell.count, 0)
                let alignment = alignments.indices.contains(column)
                    ? alignments[column] : .unspecified
                let left: Int
                switch alignment {
                case .trailing:
                    left = missing
                case .center:
                    left = missing / 2
                case .unspecified, .leading:
                    left = 0
                }
                return String(repeating: " ", count: left) + cell
                    + String(repeating: " ", count: missing - left)
            }.joined(separator: "  ")
        }
        let divider = widths.map { String(repeating: "\u{2500}", count: $0) }
            .joined(separator: "  ")
        return ([line(header), divider] + rows.map(line)).joined(separator: "\n")
    }

}

package struct MarkdownList: Equatable {
    package let items: [String]
    package let start: Int?
    /// Indices of items preceded by a blank line. The wider gap goes only
    /// there, even in a list that mixes tight and loose items.
    package let breaks: [Int]

    package init(_ items: [String], start: Int? = nil, breaks: [Int] = []) {
        self.items = items
        self.start = start
        self.breaks = breaks
    }

    package var tightRuns: [Range<Int>] {
        zip([0] + breaks, breaks + [items.count]).map { $0..<$1 }
    }

    package func marker(at index: Int) -> String {
        // Both values are nonnegative. The wider positive range of UInt lets
        // even a list starting at Int.max keep counting.
        guard let start else { return "•" }
        return "\(UInt(start) + UInt(index))."
    }
}

/// The block structure of a markdown message.
///
/// Only the shapes that occur in practice are modelled. Anything unrecognised
/// stays a paragraph and keeps its literal text, so an unsupported construct
/// degrades to what the app showed before rather than vanishing.
package enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case bullet(MarkdownList)
    case numbered(MarkdownList)
    /// A fenced block, and the language written after its opening fence once
    /// the block is closed.
    case code(String, language: String? = nil)
    case quote(String)
    /// A pipe table with the separator's per-column alignment retained.
    /// Rows keep their own cell counts; a short row draws short.
    case table(
        header: [String], rows: [[String]], alignments: [MarkdownTableAlignment])
    /// A thematic break: `---`, `***` or `___` alone on a line.
    case rule

    package var list: MarkdownList? {
        switch self {
        case let .bullet(list), let .numbered(list): list
        default: nil
        }
    }

    /// What a single line break inside a paragraph or list item means.
    package enum LineBreaks {
        /// It stays a line break. Chat messages, posts and notes are written
        /// line by line, and a writer who starts a new line means one.
        case kept
        /// It becomes a space, one of the two renderings Markdown allows, so a
        /// file wrapped at a fixed width reads as flowing prose. A line ending
        /// in two spaces or a backslash still breaks there.
        case joined
    }

    /// One paragraph's or list item's lines as its text: with `.kept`, line
    /// for line; with `.joined`, each break a space, except after a line that
    /// ends in two spaces or a backslash, which breaks there. Joined lines lose
    /// the indentation that wrapping gave them.
    package static func joinLines(_ lines: [String], _ lineBreaks: LineBreaks) -> String {
        guard lineBreaks == .joined else { return lines.joined(separator: "\n") }
        var text = ""
        for (index, raw) in lines.enumerated() {
            var line = index == 0 ? raw : String(raw.drop(while: { $0 == " " || $0 == "\t" }))
            guard index < lines.count - 1 else {
                text += line
                break
            }
            if line.hasSuffix("\\") {
                line.removeLast()
                text += line + "\n"
            } else if line.hasSuffix("  ") {
                text += String(line.reversed().drop(while: { $0 == " " }).reversed()) + "\n"
            } else {
                text += String(line.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed()) + " "
            }
        }
        return text
    }

    /// Splits a message into blocks.
    package static func parse(_ markdown: String, lineBreaks: LineBreaks = .kept) -> [MarkdownBlock] {
        var observer = MarkdownUnsourcedWalk()
        return walk(markdown, lineBreaks: lineBreaks, observer: &observer)
    }

    /// What a text that ends with an empty line leaves open for the text after
    /// it: a list, which takes further items, or a code fence.
    package static func openEnd(of markdown: String) -> (blocks: [MarkdownBlock], list: Bool, fence: Bool) {
        var observer = MarkdownFenceWalk()
        let blocks = walk(markdown, lineBreaks: .kept, observer: &observer)
        return (blocks, blocks.last?.list != nil, observer.endsInFence)
    }

    private struct MarkdownFenceWalk: MarkdownWalkObserver {
        var endsInFence = false
        mutating func paragraphLine(_: Int) {}
        mutating func itemLine(_: Int, numbered _: Bool, continuation _: Bool) {}
        mutating func openFence(line _: Int) {}
        mutating func emit(_: MarkdownBlock, kind _: MarkdownWalkKind, line _: Int, end _: Int) {}
        mutating func reachedEnd(insideFence: Bool) { endsInFence = insideFence }
    }

    // Chat passes an observer whose callbacks do nothing, so chat rendering
    // builds no line tables, spans or character maps; only the reader does.
    package static func walk<Observer: MarkdownWalkObserver>(
        _ markdown: String, lineBreaks: LineBreaks, observer: inout Observer
    ) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var items: [String] = []
        var listStart: Int?
        var listBreaks: [Int] = []
        var afterBlank = false
        var fence: [String]?
        var language: String?
        let lines = markdown.components(separatedBy: .newlines)
        var index = 0

        func emit(_ block: MarkdownBlock, _ kind: MarkdownWalkKind, _ line: Int = 0, _ end: Int = 0) {
            blocks.append(block)
            observer.emit(block, kind: kind, line: line, end: end)
        }

        func flushParagraph() {
            guard paragraph.isEmpty == false else { return }
            emit(.paragraph(joinLines(paragraph, lineBreaks)), .paragraph)
            paragraph = []
        }
        func flushLists() {
            guard !items.isEmpty else { return }
            let list = MarkdownList(items, start: listStart, breaks: listBreaks)
            if listStart != nil { emit(.numbered(list), .numbers) }
            else { emit(.bullet(list), .bullets) }
            items = []
            listStart = nil
            listBreaks = []
        }
        func flushAll() { flushParagraph(); flushLists() }

        func appendItem(_ text: String, number: Int?, afterBlank: Bool, line: Int) {
            flushParagraph()
            if (listStart != nil) != (number != nil) { flushLists() }
            if items.isEmpty { listStart = number }
            else if afterBlank { listBreaks.append(items.count) }
            items.append(text)
            observer.itemLine(line, numbered: number != nil, continuation: false)
        }

        while index < lines.count {
            let line = lines[index]
            index += 1
            // Inside a fence everything is literal, including blank lines and
            // anything that would otherwise look like a list or heading.
            if var open = fence {
                if isFenceLine(line) {
                    emit(.code(open.joined(separator: "\n"), language: language), .fence, index - 1)
                    fence = nil
                } else {
                    open.append(line)
                    fence = open
                }
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                // Only another item of the same kind keeps the list open.
                flushParagraph()
                afterBlank = true
                continue
            }
            let separated = afterBlank
            afterBlank = false

            if isFenceLine(line) {
                flushAll()
                fence = []
                language = fenceLanguage(line)
                observer.openFence(line: index - 1)
                continue
            }
            if isRuleLine(trimmed) {
                flushAll()
                emit(.rule, .single, index - 1)
                continue
            }
            // A table is a header row followed by a separator row; without the
            // separator a line of pipes is just a line of pipes. Body rows run
            // until the first line that is not a row.
            if index < lines.count, let header = tableCells(trimmed),
               let alignments = tableAlignments(
                   lines[index].trimmingCharacters(in: .whitespaces)) {
                flushAll()
                let headerLine = index - 1
                index += 1
                var rows: [[String]] = []
                while index < lines.count,
                      let row = tableCells(lines[index].trimmingCharacters(in: .whitespaces)) {
                    rows.append(row)
                    index += 1
                }
                emit(.table(
                    header: header, rows: rows, alignments: alignments), .table, headerLine, index - 1)
                continue
            }
            if let heading = headingParts(trimmed) {
                flushAll()
                emit(.heading(level: heading.level, text: heading.text), .single, index - 1)
                continue
            }
            if let item = bulletItem(trimmed) {
                appendItem(item, number: nil, afterBlank: separated, line: index - 1)
                continue
            }
            if let item = numberedItem(trimmed) {
                appendItem(item.text, number: item.number, afterBlank: separated, line: index - 1)
                continue
            }
            if trimmed.hasPrefix("> ") {
                flushAll()
                emit(.quote(String(trimmed.dropFirst(2))), .single, index - 1)
                continue
            }
            // An indented line under a list item carries that item on, as a
            // file wrapped at a fixed width writes a long item; it doesn't
            // start a paragraph of its own.
            if !separated, paragraph.isEmpty, line.hasPrefix("  ") || line.hasPrefix("\t"),
               let last = items.popLast() {
                items.append(joinLines([last, trimmed], lineBreaks))
                observer.itemLine(index - 1, numbered: listStart != nil, continuation: true)
                continue
            }
            flushLists()
            paragraph.append(line)
            observer.paragraphLine(index - 1)
        }

        observer.reachedEnd(insideFence: fence != nil)
        // An unterminated fence still holds real content: emit what was
        // collected rather than dropping it, since a truncated message is
        // exactly when the reader wants to see how far it got.
        if let open = fence, let code = unterminatedFenceContent(open) {
            emit(.code(code), .fence, lines.count - 1)
        }
        flushAll()
        return blocks
    }

    /// Whether a line opens or closes a fenced code block.
    ///
    /// One rule for every reader of a message: the block parser and the agent
    /// turn segmenter both decide which lines are literal code by this test, so
    /// they cannot disagree about where a block starts and ends.
    package static func isFenceLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
    }

    /// The word after an opening fence that names the code's language. Anything
    /// else that is written there, such as a file's name or options, is no name
    /// for the reader.
    package static func fenceLanguage(_ line: String) -> String? {
        let info = line.trimmingCharacters(in: .whitespaces).drop(while: { $0 == "`" })
        guard let word = info.split(maxSplits: 1, whereSeparator: \.isWhitespace).first, word.count <= 20,
              word.unicodeScalars.allSatisfy({ $0.properties.isAlphabetic || $0.properties.numericType != nil || "+#-_.".unicodeScalars.contains($0) })
        else { return nil }
        return String(word)
    }

    /// What a fence still open at the end of the text shows: a code block running
    /// to the end of the text, or nothing when it has no code yet.
    ///
    /// One rule for every reader, like the fence test itself, and for a reply
    /// cut short and a reply still streaming alike: a streaming reply is a
    /// truncated one that has not finished yet. The line break that ends the
    /// last line is not a blank line of code, so it is not drawn as one.
    /// Drawn as one, a streaming code block was a line taller than its code
    /// until the closing fence arrived, and then shrank by that line.
    package static func unterminatedFenceContent(_ lines: [String]) -> String? {
        var lines = lines
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Parses a line's inline markdown, keeping the literal text when it does
    /// not parse.
    ///
    /// `inlineOnlyPreservingWhitespace` is deliberate: the full parser would
    /// re-interpret block syntax that has already been handled here, and it
    /// collapses the runs of spaces that indented code and aligned output rely
    /// on.
    package static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    /// Whether a trimmed line is a thematic break (`---`, `***`, `___`, spaces
    /// allowed). Shared with `AgentTurnSegment.split`, which lifts rules out of
    /// the prose body and has to agree with this parser on what one is.
    package static func isRuleLine(_ line: String) -> Bool {
        guard line.count >= 3 else { return false }
        for marker: Character in ["-", "*", "_"] where line.allSatisfy({ $0 == marker || $0 == " " }) {
            return line.filter { $0 == marker }.count >= 3
        }
        return false
    }

    /// The cells of a pipe-delimited row, or nil when the line is not one. A
    /// row must contain a pipe beyond its edges; `a | b` without edge pipes is
    /// accepted, since writers drop them. An escaped `\|` stays a literal pipe.
    ///
    /// `\|` is the ONLY escape. Every other backslash is kept with the character
    /// after it, because table cells routinely hold Windows paths and regular
    /// expressions: treating `\` as a general escape turned `C:\Users` into
    /// `C:Users` and `\d+` into `d+`, and turned `\*` into a bare `*` that the
    /// inline parser then read as emphasis.
    package static func tableCells(_ line: String) -> [String]? {
        guard line.contains("|") else { return nil }
        var cells: [String] = []
        var current = ""
        var escaped = false
        var characters = line.makeIterator()
        var pending: Character? = characters.next()
        while let character = pending {
            pending = characters.next()
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\", pending == "|" {
                escaped = true
            } else if character == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current)
        if line.hasPrefix("|") { cells.removeFirst() }
        if line.hasSuffix("|"), !line.hasSuffix("\\|"), cells.count > 1 { cells.removeLast() }
        let trimmed = cells.map { $0.trimmingCharacters(in: .whitespaces) }
        return trimmed.count >= 2 ? trimmed : nil
    }

    /// The row under a header: cells made of dashes with optional alignment
    /// colons, such as `| --- | :---: |`.
    package static func isTableSeparator(_ line: String) -> Bool {
        tableAlignments(line) != nil
    }

    /// Parses the separator's colon markers without collapsing an unmarked
    /// column into an explicitly leading one.
    package static func tableAlignments(_ line: String) -> [MarkdownTableAlignment]? {
        guard let cells = tableCells(line) else { return nil }
        var alignments: [MarkdownTableAlignment] = []
        for cell in cells {
            let hasLeadingColon = cell.hasPrefix(":")
            let hasTrailingColon = cell.hasSuffix(":")
            let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard core.count >= 3, core.allSatisfy({ $0 == "-" }) else { return nil }
            switch (hasLeadingColon, hasTrailingColon) {
            case (true, true): alignments.append(.center)
            case (true, false): alignments.append(.leading)
            case (false, true): alignments.append(.trailing)
            case (false, false): alignments.append(.unspecified)
            }
        }
        return alignments
    }

    private static func headingParts(_ line: String) -> (level: Int, text: String)? {
        var level = 0
        var rest = Substring(line)
        while rest.first == "#" && level < 6 {
            level += 1
            rest = rest.dropFirst()
        }
        // A run of hashes with no space is not a heading: `#1` is a reference
        // and `####` alone is a separator.
        guard level > 0, rest.first == " " else { return nil }
        return (level, String(rest.dropFirst()))
    }

    private static func bulletItem(_ line: String) -> String? {
        for marker in ["- ", "* ", "• "] where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count))
        }
        return nil
    }

    private static func numberedItem(_ line: String) -> (number: Int, text: String)? {
        let digits = line.prefix { $0.isNumber }
        guard digits.isEmpty == false else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") else { return nil }
        return (Int(digits) ?? 1, String(rest.dropFirst(2)))
    }
}

import Foundation

/// A live prefix can end inside inline markup even when a received batch did not.
/// Closing only its presentation copy keeps those delimiters off screen; neither
/// received text nor the stored reply is changed. Code blocks are handled by the
/// existing segment parser and never pass through this inline treatment.
enum LiveRevealMarkdown {
    struct LinkSpan: Equatable {
        let range: Range<Int>
        let complete: Bool
    }

    /// A component's source runs from its opening tag through its closing tag
    /// (or self-closing />). These ranges only prevent a reveal inside a tag or
    /// component; the engine still validates and evaluates the rich language.
    /// An open component reserves its tail, including quoted/braced properties.
    static func componentSpans(in text: String) -> [LinkSpan] {
        let characters = Array(text)
        var spans: [LinkSpan] = []
        var stack: [String] = []
        var start = 0
        var index = 0
        var code = 0
        var fence: Character?
        var lineStart = true
        while index < characters.count {
            let character = characters[index]
            if lineStart, character == " " || character == "\t" { index += 1; continue }
            if lineStart, code == 0, character == "`" || character == "~" {
                let count = run(of: character, at: index, in: characters)
                if count >= 3 {
                    if fence == character { fence = nil }
                    else if fence == nil { fence = character }
                    while index < characters.count, characters[index] != "\n" { index += 1 }
                    continue
                }
            }
            lineStart = character == "\n"
            if fence != nil { index += 1; continue }
            if characters[index] == "\\" { index += 2; continue }
            if characters[index] == "`" {
                let count = run(of: "`", at: index, in: characters)
                if code == 0 { code = count }
                else if code == count { code = 0 }
                index += count
                continue
            }
            guard code == 0, characters[index] == "<" else { index += 1; continue }
            let opening = index
            var cursor = index + 1
            let closing = cursor < characters.count && characters[cursor] == "/"
            if closing { cursor += 1 }
            guard cursor < characters.count else {
                if stack.isEmpty { start = opening }
                break
            }
            guard characters[cursor].isUppercase else { index += 1; continue }
            let nameStart = cursor
            while cursor < characters.count, characters[cursor].isLetter || characters[cursor].isNumber {
                cursor += 1
            }
            let name = String(characters[nameStart..<cursor])
            if stack.isEmpty { start = opening }
            var quote: Character?
            var braces = 0
            while cursor < characters.count {
                let character = characters[cursor]
                if character == "\\" { cursor += 2; continue }
                if let delimiter = quote {
                    if character == delimiter { quote = nil }
                } else if character == "\"" || character == "'" { quote = character }
                else if character == "{" { braces += 1 }
                else if character == "}" { braces = max(0, braces - 1) }
                else if character == ">", braces == 0 { break }
                cursor += 1
            }
            guard cursor < characters.count else { break }
            let selfClosing = cursor > opening && characters[cursor - 1] == "/"
            index = cursor + 1
            if closing {
                guard stack.last == name else { break }
                stack.removeLast()
            } else if !selfClosing { stack.append(name) }
            if stack.isEmpty {
                spans.append(LinkSpan(range: start..<index, complete: true))
                start = index
            }
        }
        if !stack.isEmpty || index < characters.count {
            spans.append(LinkSpan(range: start..<(characters.count + 1), complete: false))
        }
        return spans
    }

    static func closingInlineSpans(in prose: String) -> String { closing(prose, codeSpan: 0).closed }

    /// The closed copy of `prose`, which follows text that left a code span of
    /// `codeSpan` backticks open, or none. `isOpen` says a link or a fenced
    /// block runs past its end, so that text after it can change the copy.
    static func closing(_ prose: String, codeSpan: Int) -> (closed: String, codeSpan: Int, isOpen: Bool) {
        MarkdownReadMeter.note(.openMarks, prose)
        let links = scanLinks(in: prose, codeSpan: codeSpan)
        let unfinished = links.spans.first { !$0.complete }
        let source = unfinished.map { String(prose.prefix($0.range.lowerBound)) } ?? prose
        var fence: Character?
        let closed = source.components(separatedBy: "\n\n").map { paragraph in
            let wasFenced = fence != nil
            var hasFence = false
            for line in paragraph.components(separatedBy: "\n") {
                let line = line.drop(while: { $0 == " " || $0 == "\t" })
                if line.hasPrefix("```") || line.hasPrefix("~~~"), let marker = line.first {
                    hasFence = true
                    if fence == marker { fence = nil }
                    else if fence == nil { fence = marker }
                }
            }
            return wasFenced || hasFence ? paragraph : closeParagraph(paragraph)
        }.joined(separator: "\n\n")
        return (closed, links.codeSpan, links.isOpen || fence != nil)
    }

    private static func closeParagraph(_ prose: String) -> String {
        let characters = Array(prose)
        let links = linkSpans(in: prose)
        var open: [String] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\" { index += 2; continue }
            if let link = links.first(where: { $0.complete && $0.range.lowerBound == index }) {
                index = link.range.upperBound
                continue
            }
            if let code = open.last, code.first == "`" {
                if character == "`" {
                    let count = run(of: character, at: index, in: characters)
                    if count == code.count { open.removeLast() }
                    index += count
                } else { index += 1 }
                continue
            }
            guard character == "*" || character == "_" || character == "~" || character == "`" else {
                index += 1
                continue
            }
            let count = run(of: character, at: index, in: characters)
            let marker: String
            if character == "`" { marker = String(repeating: character, count: count) }
            else if let last = open.last, last.first == character, last.count <= count { marker = last }
            else if count >= 2 { marker = String(repeating: character, count: 2) }
            else if character != "~" { marker = String(character) }
            else { index += 1; continue }
            let before = index > 0 ? characters[index - 1] : nil
            let next = index + marker.count
            let after = next < characters.count ? characters[next] : nil
            let intrawordUnderscore = character == "_"
                && before?.isLetter == true && after?.isLetter == true
            if open.last == marker, before?.isWhitespace == false {
                open.removeLast()
            } else if after != nil, after?.isWhitespace == false, !intrawordUnderscore {
                open.append(marker)
            }
            index += marker.count
        }
        guard !open.isEmpty else { return prose }
        let end = prose.lastIndex(where: { !$0.isWhitespace }).map { prose.index(after: $0) } ?? prose.startIndex
        return String(prose[..<end]) + open.reversed().joined() + prose[end...]
    }

    private static func run(of character: Character, at index: Int, in text: [Character]) -> Int {
        var end = index
        while end < text.count, text[end] == character { end += 1 }
        return end - index
    }

    /// Link boundaries use source-character offsets, not rendered-text offsets.
    /// An incomplete link reserves everything from its opening bracket onward.
    static func linkSpans(in text: String) -> [LinkSpan] { scanLinks(in: text).spans }

    /// The links in `text`, which follows text that left a code span of
    /// `codeSpan` backticks open, or none; and what `text` itself leaves open.
    static func scanLinks(in text: String, codeSpan: Int = 0) -> (spans: [LinkSpan], codeSpan: Int, isOpen: Bool) {
        let characters = Array(text)
        var spans: [LinkSpan] = []
        var index = 0
        var inlineCode = codeSpan
        var fence: Character?
        var lineStart = true
        while index < characters.count {
            let character = characters[index]
            if lineStart, character == " " || character == "\t" { index += 1; continue }
            if lineStart, character == "`" || character == "~" {
                let count = run(of: character, at: index, in: characters)
                if count >= 3 {
                    if fence == character { fence = nil }
                    else if fence == nil { fence = character }
                    while index < characters.count, characters[index] != "\n" { index += 1 }
                    continue
                }
            }
            lineStart = character == "\n"
            if fence != nil { index += 1; continue }
            if character == "\\" { index += 2; continue }
            if character == "`" {
                let count = run(of: character, at: index, in: characters)
                if inlineCode == 0 { inlineCode = count }
                else if inlineCode == count { inlineCode = 0 }
                index += count
                continue
            }
            guard inlineCode == 0, character == "[" else { index += 1; continue }
            let start = index
            var brackets = 1
            index += 1
            while index < characters.count, brackets > 0 {
                if characters[index] == "\\" { index += 2; continue }
                if characters[index] == "[" { brackets += 1 }
                if characters[index] == "]" { brackets -= 1 }
                index += 1
            }
            guard brackets == 0, index < characters.count else {
                spans.append(LinkSpan(range: start..<(characters.count + 1), complete: false))
                break
            }
            guard characters[index] == "(" else { continue }
            var parentheses = 1
            index += 1
            while index < characters.count, parentheses > 0 {
                if characters[index] == "\\" { index += 2; continue }
                if characters[index] == "(" { parentheses += 1 }
                if characters[index] == ")" { parentheses -= 1 }
                index += 1
            }
            let complete = parentheses == 0
            spans.append(LinkSpan(range: start..<(complete ? index : characters.count + 1), complete: complete))
        }
        return (spans, inlineCode, fence != nil || spans.last?.complete == false)
    }
}

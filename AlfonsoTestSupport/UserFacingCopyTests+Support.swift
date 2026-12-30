import Foundation
import Testing

/// A small Swift tokenizer that knows just enough to tell string literals from
/// comments and code: line and nested block comments, single-line, multi-line
/// and raw (`#"..."#`) strings, escapes, and interpolations, whose own literals
/// are reported too. It reads bytes: everything it looks for is ASCII, and the
/// scan of the whole app took minutes by characters.
struct LiteralScanner {
    private let chars: [UInt8]
    private static let newline = UInt8(ascii: "\n")
    private var index = 0
    private var line = 1
    private(set) var literals: [UserFacingCopyTestsHelpers.Literal] = []

    init(_ source: String) {
        chars = Array(source.utf8)
    }

    private func peek(_ offset: Int = 0) -> UInt8? {
        index + offset < chars.count ? chars[index + offset] : nil
    }

    /// Moves past one character, counting lines.
    private mutating func advance() {
        if chars[index] == Self.newline { line += 1 }
        index += 1
    }

    /// Reads code to the end of the input or, inside an interpolation, up to
    /// and including the `)` that closes it.
    mutating func scanCode(insideInterpolation: Bool) {
        var depth = 0
        while index < chars.count {
            let c = chars[index]
            if c == UInt8(ascii: "/") && peek(1) == UInt8(ascii: "/") { skipLineComment(); continue }
            if c == UInt8(ascii: "/") && peek(1) == UInt8(ascii: "*") { skipBlockComment(); continue }
            if c == UInt8(ascii: "#") || c == UInt8(ascii: "\"") {
                var hashes = 0
                while peek(hashes) == UInt8(ascii: "#") { hashes += 1 }
                if peek(hashes) == UInt8(ascii: "\"") {
                    index += hashes
                    scanString(hashes: hashes)
                    continue
                }
            }
            if insideInterpolation {
                if c == UInt8(ascii: "(") { depth += 1 }
                if c == UInt8(ascii: ")") {
                    if depth == 0 { advance(); return }
                    depth -= 1
                }
            }
            advance()
        }
    }

    /// Stops at the newline so it is still counted.
    private mutating func skipLineComment() {
        while index < chars.count, chars[index] != Self.newline { index += 1 }
    }

    private mutating func skipBlockComment() {
        var depth = 0
        while index < chars.count {
            if chars[index] == UInt8(ascii: "/") && peek(1) == UInt8(ascii: "*") { depth += 1; index += 2; continue }
            if chars[index] == UInt8(ascii: "*") && peek(1) == UInt8(ascii: "/") {
                depth -= 1
                index += 2
                if depth == 0 { return }
                continue
            }
            advance()
        }
    }

    /// Whether the `count` characters starting at `start` are all `#`.
    private func hashesFollow(at start: Int, count: Int) -> Bool {
        (0..<count).allSatisfy { start + $0 < chars.count && chars[start + $0] == UInt8(ascii: "#") }
    }

    /// Whether the quote at the current position closes a literal opened with
    /// `quotes` quote marks and `hashes` hash marks.
    private func closes(quotes: Int, hashes: Int) -> Bool {
        (0..<quotes).allSatisfy { peek($0) == UInt8(ascii: "\"") } && hashesFollow(at: index + quotes, count: hashes)
    }

    /// Reads one literal from its opening quote and records it. Literals inside
    /// its interpolations are recorded as they are met, before it.
    private mutating func scanString(hashes: Int) {
        let startLine = line
        let quotes = peek(0) == UInt8(ascii: "\"") && peek(1) == UInt8(ascii: "\"") && peek(2) == UInt8(ascii: "\"") ? 3 : 1
        index += quotes
        var text: [UInt8] = []
        while index < chars.count {
            let c = chars[index]
            if c == UInt8(ascii: "\"") && closes(quotes: quotes, hashes: hashes) {
                index += quotes + hashes
                break
            }
            // In a raw string an escape is a backslash followed by its hashes.
            if c == UInt8(ascii: "\\") && hashesFollow(at: index + 1, count: hashes) {
                let afterHashes = index + 1 + hashes
                if afterHashes < chars.count && chars[afterHashes] == UInt8(ascii: "(") {
                    index = afterHashes + 1
                    text += "\\(…)".utf8
                    scanCode(insideInterpolation: true)
                    continue
                }
                // Kept with the character it escapes, so an escaped quote does
                // not close the literal.
                text.append(c)
                index = afterHashes
                if index < chars.count { text.append(chars[index]); advance() }
                continue
            }
            // A single-line literal cannot cross a line; stop rather than read
            // the rest of the file as one string.
            if quotes == 1 && c == Self.newline { break }
            text.append(c)
            advance()
        }
        literals.append(UserFacingCopyTestsHelpers.Literal(line: startLine, text: String(decoding: text, as: UTF8.self)))
    }
}

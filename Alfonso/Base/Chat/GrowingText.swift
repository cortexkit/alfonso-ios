import Foundation

/// A text that grows at its end, cut into a settled part and the rest.
///
/// A live reply is drawn a few words longer at every reveal step. Reading its
/// Markdown from the start each time costs more the longer the reply gets, so
/// each reader of a live reply keeps what the settled part reads as (`State`)
/// and reads only the rest.
///
/// The text is cut only after an empty line that more text follows. Whether
/// the part before a cut is finished depends on what the reader looks for, so
/// the reader decides: it refuses a cut inside anything that later text could
/// still change, and that part is then read again until a later cut is safe.
/// Text that no longer starts with the settled part is read from its start,
/// or from the cut before the last one. That is far enough when words turn out
/// to start a table or a code block, which ends the prose above them.
///
/// `State` must be a value: a copy of it is kept for that step back.
package struct GrowingText<State> {
    /// What the settled part reads as.
    package var state: State
    private let start: () -> State
    private var settled = ""
    /// Bytes after `settled` already searched for cuts. Later text can't make
    /// a refused cut safe, so none is tried twice.
    private var searched = 0
    /// How many cuts in a row the reader has refused, and the size of the part
    /// before the last of them.
    private var refused = (count: 0, bytes: 0)
    private var last = ""
    /// The state and size of the settled part before its last cut.
    private var before: (state: State, bytes: Int)?

    package init(_ start: @escaping () -> State) {
        self.start = start
        state = start()
    }

    /// How many bytes of `text` are settled already. Nil when it isn't the text
    /// read last, grown or cut short.
    package func settledBytes(of text: String) -> Int? {
        guard settled.isEmpty else {
            if Self.begins(text, with: settled) { return settled.utf8.count }
            guard let before, before.bytes > 0, Self.begins(text, with: settled, upTo: before.bytes) else { return nil }
            return before.bytes
        }
        return Self.begins(text, with: last) || Self.begins(last, with: text) ? 0 : nil
    }

    /// Offers each newly finished part of `text` to `settle`, and returns the
    /// text after the settled part. `settle` adds the part to the state and
    /// returns true, or leaves the state alone and returns false.
    package mutating func rest(of text: String, settle: (String, inout State) -> Bool) -> String {
        var text = text
        text.makeContiguousUTF8()
        if !Self.begins(text, with: settled) {
            if let before, Self.begins(text, with: settled, upTo: before.bytes) {
                state = before.state
                settled = Self.slice(settled, from: 0, to: before.bytes)
            } else {
                state = start()
                settled = ""
            }
            before = nil
            searched = 0
            refused = (0, 0)
        }
        last = text
        while let cut = Self.cut(in: text, after: settled.utf8.count + searched) {
            searched = cut - settled.utf8.count
            // Trying a cut reads the whole part before it. In a part that stays
            // open for long, such as a list of many paragraphs, each try waits
            // until the part has grown by a quarter.
            if refused.count >= 8, searched * 4 < refused.bytes * 5 { continue }
            let part = Self.slice(text, from: settled.utf8.count, to: cut)
            let earlier = (state, settled.utf8.count)
            if Self.canCut(text, at: cut), !Self.hasRareLineBreak(part), settle(part, &state) {
                before = earlier
                settled += part
                searched = 0
                refused = (0, 0)
            } else {
                refused = (refused.count + 1, searched)
            }
        }
        return Self.slice(text, from: settled.utf8.count, to: text.utf8.count)
    }

    /// Compares bytes. Comparing characters would treat text spelled another
    /// way as the same, and takes far longer outside ASCII.
    private static func begins(_ text: String, with start: String, upTo limit: Int = .max) -> Bool {
        let count = min(start.utf8.count, limit)
        guard text.utf8.count >= count else { return false }
        return text.utf8.withContiguousStorageIfAvailable { text in
            start.utf8.withContiguousStorageIfAvailable { start in
                count == 0 || memcmp(text.baseAddress!, start.baseAddress!, count) == 0
            }
        }.flatMap { $0 } ?? text.utf8.starts(with: start.utf8.prefix(count))
    }

    private static func slice(_ text: String, from start: Int, to end: Int) -> String {
        let bytes = text.utf8
        return String(Substring(bytes[bytes.index(bytes.startIndex, offsetBy: start)..<bytes.index(bytes.startIndex, offsetBy: end)]))
    }

    /// The offset just past the next empty line that has text after it.
    private static func cut(in text: String, after offset: Int) -> Int? {
        text.utf8.withContiguousStorageIfAvailable { bytes -> Int? in
            var index = offset
            while index + 2 < bytes.count {
                if bytes[index] == 10, bytes[index + 1] == 10 { return index + 2 }
                index += 1
            }
            return nil
        }.flatMap { $0 }
    }

    /// Foundation doesn't find a line break that a combining mark follows,
    /// so text split at empty lines isn't split there.
    private static func canCut(_ text: String, at offset: Int) -> Bool {
        let scalar = text.unicodeScalars[text.utf8.index(text.utf8.startIndex, offsetBy: offset)]
        if scalar.isASCII { return true }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return false
        default: return !scalar.properties.isGraphemeExtend && scalar != "\u{200D}"
        }
    }

    /// The readers disagree about what ends a line besides a line feed, so a
    /// part with any other line break is never settled.
    private static func hasRareLineBreak(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            switch $0.value {
            case 0x0B...0x0D, 0x85, 0x2028, 0x2029: true
            default: false
            }
        }
    }
}

/// Reads one growing text.
package protocol GrowingReader {
    associatedtype Answer
    /// See `GrowingText.settledBytes(of:)`.
    func settledBytes(of text: String) -> Int?
    mutating func read(_ text: String) -> Answer
}

/// The readers of the texts that grow now: a reply, the thinking above it, and
/// a few more, so that reading one doesn't lose what is kept of another.
package struct GrowingReaders<Reader: GrowingReader> {
    private var readers: [Reader] = []
    private static var limit: Int { 6 }

    package mutating func read(_ text: String, where matches: (Reader) -> Bool = { _ in true }, make: () -> Reader) -> Reader.Answer {
        var reader: Reader
        let known = readers.indices.compactMap { index in
            matches(readers[index]) ? readers[index].settledBytes(of: text).map { (index, $0) } : nil
        }
        if let best = known.max(by: { $0.1 < $1.1 }) {
            reader = readers.remove(at: best.0)
        } else {
            reader = make()
            if readers.count == Self.limit { readers.removeFirst() }
        }
        let answer = reader.read(text)
        readers.append(reader)
        return answer
    }

    package init() {}
}

/// Counts the Markdown read while a test binds it, by what it was read for.
/// Bound per task, so tests running side by side never see each other's counts.
package final class MarkdownReadMeter: @unchecked Sendable {
    package enum Purpose: CaseIterable { case references, segments, openMarks, blocks }

    @TaskLocal package static var current: MarkdownReadMeter?
    private let lock = NSLock()
    private var counts: [Purpose: Int] = [:]

    package static func note(_ purpose: Purpose, _ text: String) {
        guard let meter = current else { return }
        meter.lock.withLock { meter.counts[purpose, default: 0] += text.utf8.count }
    }

    /// The UTF-8 bytes read since the last call.
    package func take() -> [Purpose: Int] {
        lock.withLock {
            defer { counts = [:] }
            return counts
        }
    }

    package init() {}
}

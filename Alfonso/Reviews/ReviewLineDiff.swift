import Foundation

/// What changed between two versions of a document, line by line.
///
/// The comparison is a minimal line diff: it finds a longest common
/// subsequence of lines with Myers' algorithm, in the form that needs memory
/// only in proportion to the lines compared, so every line it calls added or
/// removed had to be, and the same two texts always give the same runs. Its
/// work grows with the lines compared times the lines changed, so texts over
/// `maximumLines` lines on either side never reach the search: they are split
/// into lines and counted, and the result says they're too large.
enum ReviewLineDiff {
    static let maximumLines = 20_000

    enum Outcome: Equatable, Sendable {
        case compared([Run])
        /// One side has more than `maximumLines` lines.
        case tooLarge
    }

    struct Line: Equatable, Sendable {
        /// The line's characters, without its line ending.
        let text: String
        /// False only for a last line with no line ending after it, so a
        /// change that only adds or removes the file's final newline still
        /// shows which side has it.
        let endsWithNewline: Bool
    }

    struct Run: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case unchanged, added, removed }
        let kind: Kind
        /// One-based line numbers in the older text, end exclusive. An added
        /// run has none there, and its empty range sits at the older line it
        /// comes before.
        let oldLines: Range<Int>
        /// One-based line numbers in the newer text, end exclusive. A removed
        /// run has none there, and its empty range sits at the newer line it
        /// would have come before.
        let newLines: Range<Int>
        /// The run's lines: the older text's for a removed run, the newer
        /// text's otherwise.
        let lines: [Line]
    }

    /// The runs that turn `old` into `new`, in order. Where both sides change
    /// at one place, the removed run comes before the added one.
    ///
    /// Lines end at every line break the reader's source map counts (LF, CR,
    /// CRLF, vertical tab, form feed, NEL, and the Unicode line and paragraph
    /// separators), so line numbers here are the reader's. Lines compare by
    /// their text and by their ending as LF, CR, other or none. CRLF counts as
    /// LF, since a file whose line endings were converted reads the same, and
    /// the rarer breaks all count as "other", so a change from one of them to
    /// another isn't seen. A change between LF, CR, other and none still
    /// counts, such as a lone CR becoming LF.
    static func compare(_ old: String, _ new: String) -> Outcome {
        guard let older = SplitText(old, limit: maximumLines), let newer = SplitText(new, limit: maximumLines) else {
            return .tooLarge
        }
        var ids: [LineKey: Int] = [:]
        func identify(_ text: SplitText) -> [Int] {
            text.keys.map { key in
                if let id = ids[key] { return id }
                let id = ids.count
                ids[key] = id
                return id
            }
        }
        let a = identify(older)
        let b = identify(newer)
        let pairs = matches(a, b)
        var runs: [Run] = []
        func append(_ kind: Run.Kind, old: Range<Int>, new: Range<Int>) {
            guard !old.isEmpty || !new.isEmpty else { return }
            let source = kind == .removed ? older : newer
            let lines = (kind == .removed ? old : new).map { source.line($0) }
            let oldLines = (old.lowerBound + 1)..<(old.upperBound + 1)
            let newLines = (new.lowerBound + 1)..<(new.upperBound + 1)
            if let last = runs.last, last.kind == kind, last.oldLines.upperBound == oldLines.lowerBound,
               last.newLines.upperBound == newLines.lowerBound {
                runs[runs.count - 1] = Run(kind: kind, oldLines: last.oldLines.lowerBound..<oldLines.upperBound,
                                           newLines: last.newLines.lowerBound..<newLines.upperBound,
                                           lines: last.lines + lines)
            } else {
                runs.append(Run(kind: kind, oldLines: oldLines, newLines: newLines, lines: lines))
            }
        }
        var i = 0
        var j = 0
        for (pi, pj) in pairs + [(a.count, b.count)] {
            append(.removed, old: i..<pi, new: j..<j)
            append(.added, old: pi..<pi, new: j..<pj)
            if pi < a.count {
                append(.unchanged, old: pi..<(pi + 1), new: pj..<(pj + 1))
            }
            i = pi + 1
            j = pj + 1
        }
        return .compared(runs)
    }

    // MARK: Lines

    private enum Ending: Hashable { case none, lineFeed, carriageReturn, other }

    /// What two lines are compared by: their bytes and the kind of line
    /// ending after them, with CRLF counted as LF.
    private struct LineKey: Hashable {
        let content: ArraySlice<UInt8>
        let ending: Ending
    }

    /// A text cut into lines, or nil past `limit` lines.
    private struct SplitText {
        let bytes: [UInt8]
        let ranges: [Range<Int>]
        let keys: [LineKey]

        init?(_ text: String, limit: Int) {
            let bytes = Array(text.utf8)
            var ranges: [Range<Int>] = []
            var keys: [LineKey] = []
            var start = 0
            var index = 0
            func end(_ ending: Ending, length: Int) {
                ranges.append(start..<index)
                keys.append(LineKey(content: bytes[start..<index], ending: ending))
                index += length
                start = index
            }
            while index < bytes.count {
                if ranges.count > limit { return nil }
                switch bytes[index] {
                case 0x0A: end(.lineFeed, length: 1)
                case 0x0D:
                    let crlf = index + 1 < bytes.count && bytes[index + 1] == 0x0A
                    end(crlf ? .lineFeed : .carriageReturn, length: crlf ? 2 : 1)
                case 0x0B, 0x0C: end(.other, length: 1)
                case 0xC2 where index + 1 < bytes.count && bytes[index + 1] == 0x85: end(.other, length: 2)
                case 0xE2 where index + 2 < bytes.count && bytes[index + 1] == 0x80
                    && (bytes[index + 2] == 0xA8 || bytes[index + 2] == 0xA9): end(.other, length: 3)
                default: index += 1
                }
            }
            if start < bytes.count {
                ranges.append(start..<bytes.count)
                keys.append(LineKey(content: bytes[start..<bytes.count], ending: .none))
            }
            guard ranges.count <= limit else { return nil }
            self.bytes = bytes
            self.ranges = ranges
            self.keys = keys
        }

        func line(_ index: Int) -> Line {
            Line(text: String(decoding: bytes[ranges[index]], as: UTF8.self), endsWithNewline: keys[index].ending != .none)
        }
    }

    // MARK: Longest common subsequence

    /// Index pairs of a longest common subsequence of `a` and `b`, ascending
    /// on both sides.
    ///
    /// Two steps that keep the result minimal make the search cheaper. Lines
    /// shared at the start and end always belong to some longest common
    /// subsequence, so they're matched first. A line that doesn't occur on
    /// the other side can't be in any common subsequence, so it's left out
    /// before the search; files that were largely rewritten then cost little.
    static func matches(_ a: [Int], _ b: [Int]) -> [(Int, Int)] {
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
              a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let aMiddle = prefix..<(a.count - suffix)
        let bMiddle = prefix..<(b.count - suffix)
        let inA = Set(a[aMiddle])
        let inB = Set(b[bMiddle])
        let aKept = aMiddle.filter { inB.contains(a[$0]) }
        let bKept = bMiddle.filter { inA.contains(b[$0]) }
        var search = MyersSearch(a: aKept.map { a[$0] }, b: bKept.map { b[$0] })
        search.solve(0, search.a.count, 0, search.b.count)
        var pairs = (0..<prefix).map { ($0, $0) }
        pairs += search.pairs.map { (aKept[$0.0], bKept[$0.1]) }
        pairs += (0..<suffix).map { (a.count - suffix + $0, b.count - suffix + $0) }
        return pairs
    }

    /// Myers' linear-space search: find the middle of an optimal edit path,
    /// then solve the halves before and after it, matching shared starts and
    /// ends directly.
    private struct MyersSearch {
        let a: [Int]
        let b: [Int]
        var pairs: [(Int, Int)] = []

        init(a: [Int], b: [Int]) {
            self.a = a
            self.b = b
        }

        mutating func solve(_ aStart: Int, _ aEnd: Int, _ bStart: Int, _ bEnd: Int) {
            var aLow = aStart, bLow = bStart, aHigh = aEnd, bHigh = bEnd
            while aLow < aHigh, bLow < bHigh, a[aLow] == b[bLow] {
                pairs.append((aLow, bLow))
                aLow += 1
                bLow += 1
            }
            var tail: [(Int, Int)] = []
            while aLow < aHigh, bLow < bHigh, a[aHigh - 1] == b[bHigh - 1] {
                aHigh -= 1
                bHigh -= 1
                tail.append((aHigh, bHigh))
            }
            if aLow < aHigh, bLow < bHigh, let (x, y) = middle(aLow, aHigh, bLow, bHigh) {
                solve(aLow, x, bLow, y)
                solve(x, aHigh, y, bHigh)
            }
            pairs += tail.reversed()
        }

        /// A point on an optimal path from (aLow, bLow) to (aHigh, bHigh),
        /// strictly between its corners, found where the path searched
        /// forward from the start meets the one searched backward from the
        /// end. Nil when the slices of `a` and `b` these ranges cover have no
        /// equal line, so every line is an edit and nothing matches.
        private func middle(_ aLow: Int, _ aHigh: Int, _ bLow: Int, _ bHigh: Int) -> (Int, Int)? {
            let n = aHigh - aLow
            let m = bHigh - bLow
            let maxD = (n + m + 1) / 2
            let offset = maxD
            let length = 2 * maxD + 2
            var forward = [Int](repeating: -1, count: length)
            var backward = [Int](repeating: -1, count: length)
            forward[offset + 1] = 0
            backward[offset + 1] = 0
            let delta = n - m
            // With an odd difference the paths meet on a forward step,
            // otherwise on a backward one.
            let meetsGoingForward = delta % 2 != 0
            var k1Start = 0, k1End = 0, k2Start = 0, k2End = 0
            for d in 0..<maxD {
                var k1 = -d + k1Start
                while k1 <= d - k1End {
                    let index = offset + k1
                    var x1 = (k1 == -d || (k1 != d && forward[index - 1] < forward[index + 1]))
                        ? forward[index + 1] : forward[index - 1] + 1
                    var y1 = x1 - k1
                    while x1 < n, y1 < m, a[aLow + x1] == b[bLow + y1] {
                        x1 += 1
                        y1 += 1
                    }
                    forward[index] = x1
                    if x1 > n {
                        k1End += 2
                    } else if y1 > m {
                        k1Start += 2
                    } else if meetsGoingForward {
                        let other = offset + delta - k1
                        if other >= 0, other < length, backward[other] != -1, x1 >= n - backward[other] {
                            return (aLow + x1, bLow + y1)
                        }
                    }
                    k1 += 2
                }
                var k2 = -d + k2Start
                while k2 <= d - k2End {
                    let index = offset + k2
                    var x2 = (k2 == -d || (k2 != d && backward[index - 1] < backward[index + 1]))
                        ? backward[index + 1] : backward[index - 1] + 1
                    var y2 = x2 - k2
                    while x2 < n, y2 < m, a[aHigh - 1 - x2] == b[bHigh - 1 - y2] {
                        x2 += 1
                        y2 += 1
                    }
                    backward[index] = x2
                    if x2 > n {
                        k2End += 2
                    } else if y2 > m {
                        k2Start += 2
                    } else if !meetsGoingForward {
                        let other = offset + delta - k2
                        if other >= 0, other < length, forward[other] != -1 {
                            let x1 = forward[other]
                            let y1 = offset + x1 - other
                            if x1 >= n - x2 { return (aLow + x1, bLow + y1) }
                        }
                    }
                    k2 += 2
                }
            }
            return nil
        }
    }
}

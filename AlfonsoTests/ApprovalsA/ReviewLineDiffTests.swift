import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The line diff between two versions: a table of cases, minimality against
/// a direct longest-common-subsequence count, and the size cap.
struct ReviewLineDiffTests {
    typealias Run = ReviewLineDiff.Run

    static func lines(_ texts: [String], lastEnds: Bool = true) -> [ReviewLineDiff.Line] {
        texts.enumerated().map { ReviewLineDiff.Line(text: $1, endsWithNewline: lastEnds || $0 < texts.count - 1) }
    }

    static func run(_ kind: Run.Kind, _ old: Range<Int>, _ new: Range<Int>, _ texts: [String], lastEnds: Bool = true) -> Run {
        Run(kind: kind, oldLines: old, newLines: new, lines: lines(texts, lastEnds: lastEnds))
    }

    static let cases: [(name: String, old: String, new: String, runs: [Run])] = [
        ("both empty", "", "", []),
        ("from an empty file", "", "a\nb\n", [run(.added, 1..<1, 1..<3, ["a", "b"])]),
        ("to an empty file", "a\nb\n", "", [run(.removed, 1..<3, 1..<1, ["a", "b"])]),
        ("identical", "a\nb\nc\n", "a\nb\nc\n", [run(.unchanged, 1..<4, 1..<4, ["a", "b", "c"])]),
        ("one line changed", "a\nb\nc\n", "a\nx\nc\n", [
            run(.unchanged, 1..<2, 1..<2, ["a"]), run(.removed, 2..<3, 2..<2, ["b"]),
            run(.added, 3..<3, 2..<3, ["x"]), run(.unchanged, 3..<4, 3..<4, ["c"]),
        ]),
        ("a block moved down", "a\nb\nc\nd\n", "c\nd\na\nb\n", [
            run(.removed, 1..<3, 1..<1, ["a", "b"]), run(.unchanged, 3..<5, 1..<3, ["c", "d"]),
            run(.added, 5..<5, 3..<5, ["a", "b"]),
        ]),
        ("two lines swapped", "a\nb\n", "b\na\n", [
            run(.removed, 1..<2, 1..<1, ["a"]), run(.unchanged, 2..<3, 1..<2, ["b"]), run(.added, 3..<3, 2..<3, ["a"]),
        ]),
        ("CRLF against LF", "a\r\nb\r\n", "a\nb\n", [run(.unchanged, 1..<3, 1..<3, ["a", "b"])]),
        ("CRLF against LF with a change", "a\r\nb\r\nc\r\n", "a\nx\nc\n", [
            run(.unchanged, 1..<2, 1..<2, ["a"]), run(.removed, 2..<3, 2..<2, ["b"]),
            run(.added, 3..<3, 2..<3, ["x"]), run(.unchanged, 3..<4, 3..<4, ["c"]),
        ]),
        ("a lone CR against LF", "a\rb", "a\nb", [
            run(.removed, 1..<2, 1..<1, ["a"]), run(.added, 2..<2, 1..<2, ["a"]),
            run(.unchanged, 2..<3, 2..<3, ["b"], lastEnds: false),
        ]),
        ("the final newline removed", "a\nb\n", "a\nb", [
            run(.unchanged, 1..<2, 1..<2, ["a"]), run(.removed, 2..<3, 2..<2, ["b"]),
            run(.added, 3..<3, 2..<3, ["b"], lastEnds: false),
        ]),
        ("the final newline added", "a", "a\n", [
            run(.removed, 1..<2, 1..<1, ["a"], lastEnds: false), run(.added, 2..<2, 1..<2, ["a"]),
        ]),
        ("blank lines count", "\n\n", "\n", [
            run(.unchanged, 1..<2, 1..<2, [""]), run(.removed, 2..<3, 2..<2, [""]),
        ]),
    ]

    @Test(arguments: cases.indices)
    func linesCompareAsTheTableSays(_ index: Int) {
        let entry = Self.cases[index]
        #expect(ReviewLineDiff.compare(entry.old, entry.new) == .compared(entry.runs), "\(entry.name)")
        #expect(ReviewLineDiff.compare(entry.old, entry.new) == ReviewLineDiff.compare(entry.old, entry.new))
    }

    /// Over many pseudo-random pairs of short files, the unchanged lines are
    /// as many as the longest common subsequence allows, and the runs rebuild
    /// both files with their line numbers in order.
    @Test func theDiffIsMinimalAndRebuildsBothSides() {
        var seed: UInt64 = 0x5EED
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        for _ in 0..<400 {
            let alphabet = [2, 4, 12][next(3)]
            let a = (0..<next(14)).map { _ in "l\(next(alphabet))" }
            let b = (0..<next(14)).map { _ in "l\(next(alphabet))" }
            let old = a.map { $0 + "\n" }.joined()
            let new = b.map { $0 + "\n" }.joined()
            guard case let .compared(runs) = ReviewLineDiff.compare(old, new) else {
                Issue.record("short files weren't compared")
                return
            }
            let unchanged = runs.filter { $0.kind == .unchanged }.map(\.lines.count).reduce(0, +)
            #expect(unchanged == Self.longestCommonSubsequence(a, b), "\(a) → \(b)")
            var oldLine = 1
            var newLine = 1
            var rebuiltOld: [String] = []
            var rebuiltNew: [String] = []
            for run in runs {
                #expect(run.oldLines.lowerBound == oldLine && run.newLines.lowerBound == newLine)
                oldLine = run.oldLines.upperBound
                newLine = run.newLines.upperBound
                if run.kind != .added { rebuiltOld += run.lines.map(\.text) }
                if run.kind != .removed { rebuiltNew += run.lines.map(\.text) }
            }
            #expect(rebuiltOld == a && rebuiltNew == b)
        }
    }

    static func longestCommonSubsequence(_ a: [String], _ b: [String]) -> Int {
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        return table[0][0]
    }

    /// 20,000 lines a side are compared; one more on either side isn't.
    @Test func textsOverTheLineCapAreTooLargeToCompare() {
        let atCap = String(repeating: "x\n", count: ReviewLineDiff.maximumLines)
        let changed = String(repeating: "x\n", count: ReviewLineDiff.maximumLines - 1) + "y\n"
        #expect(ReviewLineDiff.compare(atCap, changed) == .compared([
            Self.run(.unchanged, 1..<20_000, 1..<20_000, Array(repeating: "x", count: 19_999)),
            Self.run(.removed, 20_000..<20_001, 20_000..<20_000, ["x"]),
            Self.run(.added, 20_001..<20_001, 20_000..<20_001, ["y"]),
        ]))
        let overCap = atCap + "x"
        #expect(ReviewLineDiff.compare(overCap, "x\n") == .tooLarge)
        #expect(ReviewLineDiff.compare("x\n", overCap) == .tooLarge)
    }
}

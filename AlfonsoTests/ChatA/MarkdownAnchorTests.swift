import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct MarkdownAnchorTests {
    private func bytes(_ value: String, in file: String) throws -> Range<Int> {
        try #require(Data(file.utf8).range(of: Data(value.utf8)))
    }

    @Test func sourceAnchorRoundTripsWithByteOffsetsLinesAndOpaqueEncoding() throws {
        let file = "start\r\n**中👩‍👩‍👧‍👦e\u{301}**\r\nlast"
        let range = try bytes("**中👩‍👩‍👧‍👦e\u{301}**", in: file)
        let anchor = try MarkdownAnchor.make(file: file, byteRange: range)
        #expect(anchor.exact == "**中👩‍👩‍👧‍👦e\u{301}**")
        #expect(anchor.start == 7)
        #expect(anchor.end == range.upperBound)
        #expect(anchor.startLine == 2)
        #expect(anchor.endLine == 2)
        #expect(anchor.prefix == "start\r\n")
        #expect(anchor.suffix == "\r\nlast")
        #expect(anchor.locate(in: file) == .found(byteRange: range, lines: 2...2))
        #expect(try JSONDecoder().decode(MarkdownAnchor.self, from: JSONEncoder().encode(anchor)) == anchor)
    }

    @Test func renderedSelectionAndBlockAnchorQuoteSourceRatherThanPresentation() throws {
        let file = "## **bold** and *italic*"
        let block = try #require(MarkdownBlock.parseSourced(file, lineBreaks: .joined).first)
        let text = try #require(block.texts.first)
        let anchor = try MarkdownAnchor.make(file: file, renderedRange: 0..<15, in: text)
        #expect(anchor.exact == "bold** and *italic")
        #expect(anchor.start == 5)
        let whole = try MarkdownAnchor.make(file: file, block: block)
        #expect(whole.exact == file)
        #expect(whole.start == 0)
        #expect(whole.end == file.utf8.count)
    }

    @Test func editsElsewhereMoveTheQuoteAndRecomputeInclusiveLines() throws {
        let file = "before\nquote\nsecond\nafter"
        let anchor = try MarkdownAnchor.make(file: file, byteRange: bytes("quote\nsecond", in: file))
        let changed = "new 👋\n" + file
        #expect(anchor.locate(in: changed)
            == .found(byteRange: try bytes("quote\nsecond", in: changed), lines: 3...4))
        // A quote that takes its line's break ends on that line, not the next.
        let whole = try MarkdownAnchor.make(file: file, byteRange: bytes("quote\n", in: file))
        #expect(whole.startLine == 2)
        #expect(whole.endLine == 2)
    }

    @Test func deletedAndDuplicatedQuotesBecomeOutdated() throws {
        let anchor = try MarkdownAnchor.make(file: "quote", byteRange: 0..<5)
        #expect(anchor.locate(in: "deleted") == .outdated)
        #expect(anchor.locate(in: "quote quote") == .outdated)
    }

    @Test func exactlyOneContextualMatchWinsEvenWhenTheQuoteIsRepeated() throws {
        let file = "left quote right"
        let anchor = try MarkdownAnchor.make(file: file, byteRange: bytes("quote", in: file))
        let changed = "other quote elsewhere\n" + file
        #expect(anchor.locate(in: changed)
            == .found(byteRange: changed.utf8.count - 11 ..< changed.utf8.count - 6, lines: 2...2))
    }

    @Test func uniqueExactMatchSurvivesChangedContext() throws {
        let anchor = try MarkdownAnchor.make(file: "left quote right", byteRange: 5..<10)
        #expect(anchor.locate(in: "new quote surrounding text") == .found(byteRange: 4..<9, lines: 1...1))
    }

    @Test func neitherProximityNorOneMatchingContextResolvesAmbiguity() throws {
        let anchor = try MarkdownAnchor.make(file: "left quote right", byteRange: 5..<10)
        #expect(anchor.locate(in: "left quote WRONG; WRONG quote right") == .outdated)
        #expect(anchor.locate(in: "left quote right\nleft quote right") == .outdated)
    }

    @Test func overlappingExactOccurrencesAreAmbiguous() throws {
        let anchor = try MarkdownAnchor.make(file: "aa", byteRange: 0..<2)
        #expect(anchor.locate(in: "aaa") == .outdated)
    }

    @Test func quotesMatchLiteralBytesRatherThanCanonicalUnicodeEquivalents() throws {
        let anchor = try MarkdownAnchor.make(file: "é", byteRange: 0..<2)
        #expect(anchor.locate(in: "e\u{301}") == .outdated)
    }

    @Test func contextsKeepAtMostThirtyTwoWholeGraphemeClusters() throws {
        let before = String(repeating: "👩‍👩‍👧‍👦", count: 4) + String(repeating: "中", count: 30)
        let after = String(repeating: "e\u{301}", count: 34)
        let file = before + "Q" + after
        let anchor = try MarkdownAnchor.make(file: file, byteRange: bytes("Q", in: file))
        #expect(anchor.prefix == String(repeating: "👩‍👩‍👧‍👦", count: 2) + String(repeating: "中", count: 30))
        #expect(anchor.suffix == String(repeating: "e\u{301}", count: 32))
        #expect(anchor.prefix.count == 32)
        #expect(anchor.suffix.count == 32)
    }

    @Test func exactByteCapAcceptsTheBoundaryAndRefusesInsteadOfTruncating() throws {
        let boundary = String(repeating: "😀", count: 1_024)
        #expect(try MarkdownAnchor.make(file: boundary, byteRange: 0..<4_096).exact == boundary)
        let large = boundary + "x"
        #expect(throws: MarkdownAnchorError.tooLarge(field: .exact)) {
            try MarkdownAnchor.make(file: large, byteRange: 0..<4_097)
        }
    }

    @Test func prefixKeepsTheNearestWholeClustersThatFitInTwoHundredFiftySixBytes() throws {
        // 32 clusters of 8 bytes each fill the byte cap exactly and are all kept.
        let exactFit = String(repeating: "😀\u{301}\u{301}", count: 33) + "Q"
        let fitted = try MarkdownAnchor.make(file: exactFit, byteRange: bytes("Q", in: exactFit))
        #expect(fitted.prefix == String(repeating: "😀\u{301}\u{301}", count: 32))
        #expect(fitted.prefix.utf8.count == 256)
        // Eleven 25-byte families would be 275 bytes: the ten nearest the quote
        // are kept, and the note is made rather than refused.
        let family = "👩‍👩‍👧‍👦"
        let file = String(repeating: family, count: 11) + "Q"
        let anchor = try MarkdownAnchor.make(file: file, byteRange: bytes("Q", in: file))
        #expect(anchor.prefix == String(repeating: family, count: 10))
        #expect(anchor.prefix.utf8.count == 250)
        #expect(anchor.locate(in: file) == .found(byteRange: try bytes("Q", in: file), lines: 1...1))
        // A single cluster larger than the cap ends the context there: the
        // smaller text beyond it is not taken, so context always touches the quote.
        let huge = "x" + "a" + String(repeating: "\u{301}", count: 300) + "Q"
        #expect(try MarkdownAnchor.make(file: huge, byteRange: bytes("Q", in: huge)).prefix == "")
    }

    @Test func suffixKeepsTheNearestWholeClustersThatFitInTwoHundredFiftySixBytes() throws {
        let family = "👩‍👩‍👧‍👦"
        let file = "Q" + String(repeating: family, count: 11)
        let anchor = try MarkdownAnchor.make(file: file, byteRange: 0..<1)
        #expect(anchor.suffix == String(repeating: family, count: 10))
        #expect(anchor.suffix.utf8.count == 250)
        #expect(anchor.locate(in: file) == .found(byteRange: 0..<1, lines: 1...1))
    }

    @Test func invalidByteRangesAndPartialGraphemesAreTypedRefusals() throws {
        for range in [0..<0, 0..<1, 1..<4, 0..<9] {
            #expect(throws: MarkdownAnchorError.invalidByteRange) {
                try MarkdownAnchor.make(file: "😀", byteRange: range)
            }
        }
        // Each offset below sits on a scalar boundary inside a grapheme
        // cluster: after `e` before its combining accent, or after one person
        // of a ZWJ family.
        let clusters = "xe\u{301}👩‍👩‍👧‍👦y"
        for range in [1..<2, 2..<4, 4..<8, 8..<30] {
            #expect(throws: MarkdownAnchorError.invalidByteRange) {
                try MarkdownAnchor.make(file: clusters, byteRange: range)
            }
        }
        #expect(try MarkdownAnchor.make(file: clusters, byteRange: 1..<29).exact == "e\u{301}👩‍👩‍👧‍👦")
    }
}

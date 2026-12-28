import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct MarkdownSourceMapTests {
    private func bytes(_ value: String, in file: String) throws -> Range<Int> {
        try #require(Data(file.utf8).range(of: Data(value.utf8)))
    }

    private func text(_ file: String, mode: MarkdownBlock.LineBreaks = .joined) throws -> MarkdownSourceText {
        try #require(MarkdownBlock.parseSourced(file, lineBreaks: mode).first?.texts.first)
    }

    @Test func sourcedAndPlainWalksProduceIdenticalBlocks() {
        let corpus = [
            "", "plain\n wrapped\n\nnext", "## **title**\n> quote\n---",
            "- first\n  continued\n\tmore\n* second\n1. one\n  again\n2. two",
            "```swift\n# literal\n\n  x\n```\nend", "```\n", "```\nx\n", "```\n```",
            "| a\\|b | **c** |\n| --- | :---: |\n| x | y |", "a | b\nnot a table",
            "é 中 👩‍👩‍👧‍👦 e\u{301}\nsecond", "one\r\ntwo\r\n\r\n## end",
            "line  \n  next\\\n\tlast", "a\u{2028}b\u{85}c\rfinal",
            "• dot\n10. ten\n   more\n\n|a|b|\n|---|---|", "#nohash\n# h #\n  indented para",
        ]
        for mode: MarkdownBlock.LineBreaks in [.kept, .joined] {
            for file in corpus {
                #expect(MarkdownBlock.parse(file, lineBreaks: mode)
                    == MarkdownBlock.parseSourced(file, lineBreaks: mode).map(\.block))
            }
        }
    }

    @Test func foundationColumnsCountUTF8BytesAndHaveInclusiveEnds() throws {
        let source = "é **中👩‍👩‍👧‍👦x** z"
        let parsed = try AttributedString(markdown: source, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, appliesSourcePositionAttributes: true))
        let run = try #require(parsed.runs.first { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        let position = try #require(run.markdownSourcePosition)
        #expect(position.startLine == 1)
        #expect(position.startColumn == 6)
        #expect(position.endColumn == 34)
        let range = try #require(Range<String.Index>(position, in: source))
        #expect(String(source[range]) == "中👩‍👩‍👧‍👦x")
    }

    @Test func everyRenderedSubstringKeepsItsSourceBytesIncludingInterveningMarkup() throws {
        let file = "**B** *i* `c` [L](https://example.test) \\* &amp; 中👩‍👩‍👧‍👦e\u{301}"
        let map = try MarkdownCharacterMap(text(file))
        let rendered = "B i c L * & 中👩‍👩‍👧‍👦e\u{301}"
        #expect(String(map.rendered.characters) == rendered)
        // The map's text must be the text the reader draws, or offsets drift.
        #expect(String(MarkdownBlock.inline(try text(file).text).characters) == rendered)
        let sourceTokens = ["B", " ", "i", " ", "c", " ", "L", " ", "\\*", " ", "&amp;", " ", "中", "👩‍👩‍👧‍👦", "e\u{301}"]
        var cursor = 0
        let data = Data(file.utf8)
        let ranges = try sourceTokens.map { token -> Range<Int> in
            let range = try #require(data.range(of: Data(token.utf8), in: cursor..<data.count))
            cursor = range.upperBound
            return range
        }
        var boundaries = [0]
        for character in rendered { boundaries.append(boundaries.last! + String(character).utf16.count) }
        // Mismatches are gathered and checked once, so a broken map reports
        // one issue naming every wrong selection instead of a hundred issues.
        var mismatches: [String] = []
        for first in ranges.indices {
            if map.sourceByteOffset(atUTF16Offset: boundaries[first]) != ranges[first].lowerBound {
                mismatches.append("offset of character \(first)")
            }
            for last in first..<ranges.count {
                let mapped = try? map.sourceRange(for: boundaries[first]..<boundaries[last + 1])
                if mapped != ranges[first].lowerBound..<ranges[last].upperBound {
                    mismatches.append("characters \(first)...\(last) mapped to \(String(describing: mapped))")
                }
            }
        }
        #expect(mismatches.isEmpty, "\(mismatches)")
    }

    @Test func linksMapLabelsAndNeverTheirDestinations() throws {
        let file = "[same](https://same.test) and <https://auto.test>"
        let map = try MarkdownCharacterMap(text(file))
        #expect(String(map.rendered.characters) == "same and https://auto.test")
        #expect(try map.sourceRange(for: 0..<4) == bytes("same", in: file))
        #expect(try map.sourceRange(for: 9..<26) == bytes("https://auto.test", in: file))
    }

    @Test func codeSpansPreserveLiteralEscapesAndNormalizeOnlyCodeWhitespace() throws {
        let file = "` a  b ` and `a\nb` and `\\* &amp;`"
        let map = try MarkdownCharacterMap(text(file, mode: .kept))
        #expect(String(map.rendered.characters) == "a  b and a b and \\* &amp;")
        #expect(try map.sourceRange(for: 0..<4) == bytes("a  b", in: file))
        #expect(try map.sourceRange(for: 9..<12) == bytes("a\nb", in: file))
        #expect(try map.sourceRange(for: 17..<25) == bytes("\\* &amp;", in: file))
    }

    @Test func namedAndNumericEntitiesAndEscapesMapTheirWholeTokens() throws {
        let file = "\\* &amp; &#x1F600; &NotEqualTilde;"
        let map = try MarkdownCharacterMap(text(file))
        #expect(String(map.rendered.characters) == "* & 😀 ≂̸")
        #expect(try map.sourceRange(for: 0..<1) == bytes("\\*", in: file))
        #expect(try map.sourceRange(for: 2..<3) == bytes("&amp;", in: file))
        #expect(try map.sourceRange(for: 4..<6) == bytes("&#x1F600;", in: file))
        #expect(try map.sourceRange(for: 7..<9) == bytes("&NotEqualTilde;", in: file))
    }

    @Test func textThatOnlyResemblesAnEntityMapsCharacterByCharacter() throws {
        let file = "a &\\*; b"
        let map = try MarkdownCharacterMap(text(file))
        #expect(String(map.rendered.characters) == "a &*; b")
        #expect(try map.sourceRange(for: 2..<3) == bytes("&", in: file))
        #expect(try map.sourceRange(for: 3..<4) == bytes("\\*", in: file))
    }

    @Test func wrappedParagraphUsesOriginalIndentationAndLineBreakBytes() throws {
        let file = "  first\n    中 second\n\tthird"
        let map = try MarkdownCharacterMap(text(file))
        #expect(String(map.rendered.characters) == "  first 中 second third")
        #expect(try map.sourceRange(for: 8..<9) == bytes("中", in: file))
        #expect(try map.sourceRange(for: 2..<22) == bytes("first\n    中 second\n\tthird", in: file))
    }

    @Test func hardBreaksRetainTheirSourceTokensInJoinedAndKeptModes() throws {
        for marker in ["  ", "\\"] {
            let file = "a" + marker + "\nb"
            let joined = try MarkdownCharacterMap(text(file, mode: .joined))
            #expect(String(joined.rendered.characters) == "a\nb")
            #expect(try joined.sourceRange(for: 1..<2) == bytes(marker + "\n", in: file))
            let kept = try MarkdownCharacterMap(text(file, mode: .kept))
            let expected = marker == "  " ? "a  \nb" : "a\nb"
            #expect(String(kept.rendered.characters) == expected)
            let newline = marker == "  " ? 3 : 1
            #expect(try kept.sourceRange(for: newline..<(newline + 1))
                == bytes(marker == "  " ? "\n" : "\\\n", in: file))
        }
    }

    @Test func listContinuationSpansIncludeMarkersButCharacterMapsDoNot() throws {
        let file = "- **one**\n   中 next\n- two\n1. three\n  again"
        let blocks = MarkdownBlock.parseSourced(file, lineBreaks: .joined)
        #expect(blocks.count == 2)
        #expect(blocks[0].itemSpans.map(\.byteRange) == [try bytes("- **one**\n   中 next", in: file), try bytes("- two", in: file)])
        let map = try MarkdownCharacterMap(blocks[0].texts[0])
        #expect(String(map.rendered.characters) == "one 中 next")
        #expect(try map.sourceRange(for: 4..<5) == bytes("中", in: file))
        #expect(try MarkdownCharacterMap(blocks[1].texts[0]).sourceRange(for: 6..<11) == bytes("again", in: file))
    }

    @Test func aLooseListMapsItemsBackToTheirWrittenMarkersAndText() throws {
        let list = "3. **One**\n\n12. 中😀\n    continued\n\n1. *Third*"
        let file = "Intro\n\n\(list)\n\nEnd"
        let blocks = MarkdownBlock.parseSourced(file, lineBreaks: .joined)
        try #require(blocks.count == 3)
        let block = blocks[1]
        #expect(block.span.byteRange == (try bytes(list, in: file)))
        #expect(block.itemSpans.map(\.startLine) == [3, 5, 8])
        #expect(block.itemSpans.map(\.byteRange) == (try ["3. **One**", "12. 中😀\n    continued", "1. *Third*"].map {
            try bytes($0, in: file)
        }))
        try #require(block.texts.count == 3)
        let maps = try block.texts.map(MarkdownCharacterMap.init)
        #expect(maps.map { String($0.rendered.characters) } == ["One", "中😀 continued", "Third"])
        #expect(try maps[0].sourceRange(for: 0..<3) == bytes("One", in: file))
        #expect(try maps[1].sourceRange(for: 1..<3) == bytes("😀", in: file))
        #expect(try maps[1].sourceRange(for: 3..<4) == bytes("\n    ", in: file))
        #expect(try maps[2].sourceRange(for: 0..<5) == bytes("Third", in: file))
    }

    @Test func escapedTablePipesKeepCellAndCharacterSourceSpans() throws {
        let file = "| a\\|b | **中** |\n| --- | --- |\n| x | y |"
        let block = try #require(MarkdownBlock.parseSourced(file).first)
        #expect(block.cellSpans.count == 2)
        #expect(block.cellSpans[0].map(\.byteRange) == [try bytes("a\\|b", in: file), try bytes("**中**", in: file)])
        let map = try MarkdownCharacterMap(block.texts[0])
        #expect(String(map.rendered.characters) == "a|b")
        #expect(try map.sourceRange(for: 1..<2) == bytes("\\|", in: file))
    }

    @Test func headingsQuotesFencesAndRulesRetainWholeBlockSpans() throws {
        let file = "## **title**\n> *quote*\n```swift\nx\n```\n---"
        let blocks = MarkdownBlock.parseSourced(file)
        #expect(blocks.map(\.span.byteRange) == [try bytes("## **title**", in: file), try bytes("> *quote*", in: file), try bytes("```swift\nx\n```", in: file), try bytes("---", in: file)])
        #expect(blocks[2].span.startLine == 3)
        #expect(blocks[2].span.endLine == 5)
        #expect(try MarkdownCharacterMap(blocks[0].texts[0]).sourceRange(for: 0..<5) == bytes("title", in: file))
        #expect(try MarkdownCharacterMap(blocks[1].texts[0]).sourceRange(for: 0..<5) == bytes("quote", in: file))
        #expect(blocks[2].texts.isEmpty)
    }

    @Test func crlfOffsetsUseOriginalBytesAndPhysicalLineNumbers() throws {
        let file = "# 中\r\ntext\r\n> quote"
        let blocks = MarkdownBlock.parseSourced(file)
        #expect(blocks.count == 3)
        #expect(blocks.map(\.span.startLine) == [1, 2, 3])
        #expect(blocks.map(\.span.endLine) == [1, 2, 3])
        #expect(blocks[1].span.byteRange == (try bytes("text", in: file)))
        #expect(try MarkdownCharacterMap(blocks[2].texts[0]).sourceRange(for: 0..<5) == bytes("quote", in: file))
    }

    @Test func unpositionedOutputWithoutTwoPositionedNeighboursIsRefused() throws {
        let source = try text("\\\na", mode: .kept)
        #expect(throws: MarkdownSourceMapError.unmappable) { try MarkdownCharacterMap(source) }
    }

    @Test func partialGraphemesAndEmptySelectionsAreRefused() throws {
        let map = try MarkdownCharacterMap(text("👩‍👩‍👧‍👦e\u{301}"))
        #expect(throws: MarkdownSourceMapError.invalidRenderedRange) { try map.sourceRange(for: 1..<2) }
        #expect(throws: MarkdownSourceMapError.invalidRenderedRange) { try map.sourceRange(for: 0..<1) }
        #expect(throws: MarkdownSourceMapError.invalidRenderedRange) { try map.sourceRange(for: 0..<0) }
        #expect(throws: MarkdownSourceMapError.invalidRenderedRange) { try map.sourceRange(for: 11..<12) }
    }
}

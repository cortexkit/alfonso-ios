import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The attributed form of a message, which is what makes a reply selectable from
/// any point to any other.
///
/// These assert the mapping rather than the view: a run's formatting comes back as
/// a presentation intent rather than a font, so the step that turns one into the
/// other is where a message silently loses its bold or its code.
struct MarkdownAttributedTests {

    private func rendered(_ markdown: String) -> NSAttributedString {
        MarkdownAttributedText.make(from: markdown, pointSize: 16, lineSpacing: 3)
    }

    /// Bold survives as an actual bold font.
    ///
    /// Without the intent-to-font step the text still renders, just uniformly —
    /// which is why this asserts the trait rather than that the words are present.
    @Test func boldBecomesABoldFont() throws {
        let output = rendered("plain **loud** plain")
        var sawBold = false
        output.enumerateAttribute(.font, in: NSRange(location: 0, length: output.length)) {
            value, _, _ in
            if let font = value as? UIFont,
               font.fontDescriptor.symbolicTraits.contains(.traitBold) {
                sawBold = true
            }
        }
        #expect(sawBold, "bold markdown rendered with no bold font")
        #expect(output.string.contains("loud"))
        #expect(!output.string.contains("**"), "the markers reached the reader")
    }

    /// Inline code is monospaced and teal, making command names stand out in prose.
    @Test func inlineCodeUsesAMonospacedTealAccent() throws {
        let output = rendered("call `session.read` now")
        let codeRange = (output.string as NSString).range(of: "session.read")
        let font = try #require(
            output.attribute(.font, at: codeRange.location, effectiveRange: nil) as? UIFont)
        let color = try #require(
            output.attribute(.foregroundColor, at: codeRange.location, effectiveRange: nil) as? UIColor)

        #expect(MarkdownInlineCodeStyle.isMonospaced(font),
                "inline code rendered in the body font")
        #expect(color == .systemTeal,
                "inline code lost its teal accent and blends into surrounding prose")
        #expect(!output.string.contains("`"), "the backticks reached the reader")
    }

    /// Every block is separated by the same gap.
    ///
    /// The gap is paragraph spacing rather than a blank line, so that copying a
    /// selection does not carry empty lines the reader never saw as content.
    @Test func blocksAreSeparatedByParagraphSpacing() throws {
        let output = rendered("first paragraph\n\nsecond paragraph")
        var spacings: [CGFloat] = []
        output.enumerateAttribute(
            .paragraphStyle, in: NSRange(location: 0, length: output.length)
        ) { value, _, _ in
            if let style = value as? NSParagraphStyle { spacings.append(style.paragraphSpacing) }
        }
        #expect(spacings.allSatisfy { $0 > 0 }, "blocks would run together")
        #expect(!output.string.contains("\n\n"), """
            a blank line separates the blocks, so a copied selection carries \
            empty lines
            """)
    }

    /// A list keeps its markers and hangs its wrapped lines.
    @Test func alistKeepsMarkersAndIndents() throws {
        let output = rendered("- first\n- second")
        #expect(output.string.contains("\u{2022}"), "the bullet is missing")
        var indented = false
        output.enumerateAttribute(
            .paragraphStyle, in: NSRange(location: 0, length: output.length)
        ) { value, _, _ in
            if let style = value as? NSParagraphStyle, style.headIndent > 0 { indented = true }
        }
        #expect(indented, "a wrapped list item would align under its marker")
    }

    /// Text the parser cannot read is kept as it was written.
    ///
    /// Dropping it would remove what the agent said; showing the raw characters
    /// is the smaller loss.
    @Test func unparsableTextIsKept() throws {
        let output = rendered("unclosed **bold and a [link(")
        #expect(output.string.contains("unclosed"))
        #expect(output.string.contains("link"))
    }
}

extension MarkdownAttributedTests {
    @MainActor @Test(arguments: ["1. Alpha\n\n2. Beta\n\n3. Gamma", "1. Alpha\n\n1. Beta\n1. Gamma", "3. Alpha\n4. Beta"])
    func selectableListsCountFromTheFirstMarker(markdown: String) {
        let view = SelectableMarkdownTextView()
        view.setMarkdown(markdown, pointSize: 16, lineSpacing: ReplySpacing.line,
                         blockSpacing: ReplySpacing.block, listItemSpacing: ReplySpacing.listItem)
        let expected = markdown.hasPrefix("3.") ? "3.\tAlpha\n4.\tBeta" : "1.\tAlpha\n2.\tBeta\n3.\tGamma"
        #expect(view.text == expected)
    }

    @MainActor @Test func selectableListKeepsLooseAndTightGapsAndMatchesItsMeasuredHeight() throws {
        let markdown = "1. The first item wraps at a narrow width.\n\n2. Beta\n3. Gamma"
        let fittingBox = CGSize(width: 160, height: CGFloat.greatestFiniteMagnitude)
        let view = SelectableMarkdownTextView()
        view.setMarkdown(markdown, pointSize: 16, lineSpacing: ReplySpacing.line,
                         blockSpacing: ReplySpacing.block, listItemSpacing: ReplySpacing.listItem)
        let measured = AgentProseCache.size(markdown: markdown, width: fittingBox.width, pointSize: 16,
                                            lineSpacing: ReplySpacing.line, blockSpacing: ReplySpacing.block,
                                            listItemSpacing: ReplySpacing.listItem)
        #expect(measured.height == ceil(view.sizeThatFits(fittingBox).height))
        for (marker, expectedGap) in [("1.\t", ReplySpacing.block), ("2.\t", ReplySpacing.listItem)] {
            let index = (view.text as NSString).range(of: marker).location
            try #require(index != NSNotFound)
            let style = try #require(view.textStorage.attribute(.paragraphStyle, at: index, effectiveRange: nil)
                                     as? NSParagraphStyle)
            #expect(style.paragraphSpacing == expectedGap)
        }
    }

    @Test func onlyBlockEndsCarryTheBlockGap() throws {
        let output = MarkdownAttributedText.make(
            from: """
                First line
                Second line

                - One
                - Two
                - Three

                After the list

                ```
                codeOne
                codeTwo
                ```

                | Header |
                | --- |
                | Cell |

                End
                """,
            pointSize: 16, lineSpacing: ReplySpacing.line,
            blockSpacing: ReplySpacing.block, listItemSpacing: ReplySpacing.listItem)
        func spacing(at text: String) throws -> CGFloat {
            let range = (output.string as NSString).range(of: text)
            #expect(range.location != NSNotFound)
            let style = try #require(output.attribute(
                .paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
            return style.paragraphSpacing
        }
        #expect(try spacing(at: "First line") == 0)
        #expect(try spacing(at: "Second line") == 11.5)
        #expect(try spacing(at: "One") == 4.2)
        #expect(try spacing(at: "Two") == 4.2)
        #expect(try spacing(at: "Three") == 11.5)
        #expect(try spacing(at: "codeOne") == 0)
        #expect(try spacing(at: "codeTwo") > 0)
        #expect(try spacing(at: "Header") == 0)
        #expect(try spacing(at: "Cell") > 0)
    }
}

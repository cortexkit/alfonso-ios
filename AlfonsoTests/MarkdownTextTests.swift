import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct MarkdownTableGeometryTests {
    static let releaseNotes = """
    | On AFT's own repository (about 7,300 files), on a dedicated 8-core Linux server | 0.63 | 0.64 | |
    |---|---|---|---|
    | Call graph built from scratch | 1,030 s | 40 s | **26x faster** |
    | An ordinary edit reaches the call graph | 7.9-13.2 s | 0.8-2.0 s | **about 9x faster** |
    | Call graph matches a fresh rebuild after each of 19 commits | 10 of 19 | 19 of 19 | **always right** |
    | Index disk for the repository | 1.9 GB | 0.5 GB | **4x smaller** |
    | Dead-code check, first run | 89 s | 23 s | **4x faster** |
    | Dead-code check after an edit | 33 s | 12 s | **3x faster** |
    | Adding a new Rust module reaches the call graph | 5.1 s | 4.7 s | about the same |
    | TODO count after a restart | 5.5 s | 1.7 s | **3x faster** |
    | Peak memory during these steps | 4.7-7.5 GB | 1.5-2.4 GB | **3x less** |
    """

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityMedium])
    func releaseNotesCellsStayInsideTheirRows(size: UIContentSizeCategory) throws {
        try checkTable(size: size, width: 393, expectsScroll: size.isAccessibilityCategory)
        try checkTable(size: size, width: 800, expectsScroll: false)
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityMedium])
    func sidewaysScrollingCellsStayInsideTheirRows(size: UIContentSizeCategory) throws {
        try checkTable(size: size, width: 180, expectsScroll: true)
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityMedium])
    func attachmentReaderFontCellsStayInsideTheirRows(size: UIContentSizeCategory) throws {
        try checkTable(size: size, width: 393, expectsScroll: size.isAccessibilityCategory, readerFont: true)
        try checkTable(size: size, width: 800, expectsScroll: false, readerFont: true)
    }

    private func checkTable(size: UIContentSizeCategory, width: CGFloat, expectsScroll: Bool, readerFont: Bool = false) throws {
        let font = readerFont ? UIFont.systemFont(ofSize: 17) : UIFont.preferredFont(forTextStyle: .body,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: size))
        let drawing = try #require(RoomMarkdownDrawing.blocks(MarkdownBlock.parse(Self.releaseNotes, lineBreaks: .joined),
            measuring: [], mentions: .init(), width: width - 40, category: size, style: .page(.init(font: font))).first)
        let parts: [RoomRowDrawing]
        if case .horizontalScroll(let contentWidth, _) = drawing.graphic {
            #expect(expectsScroll && contentWidth > drawing.width)
            parts = try #require(drawing.children.first).children
        } else {
            #expect(!expectsScroll)
            parts = drawing.children
        }
        let rows = parts.filter { !$0.children.isEmpty }
        #expect(rows.count == 10)
        for (index, row) in rows.enumerated() {
            #expect(row.children.count == 4)
            for cell in row.children {
                #expect(cell.frame.minY >= 0 && cell.frame.maxY <= row.height + 0.5)
            }
            if index + 1 < rows.count { #expect(row.frame.maxY <= rows[index + 1].frame.minY + 0.5) }
        }
    }
}

/// What the chat renderer makes of an agent's markdown.
///
/// These assert the BLOCK SPLIT rather than the rendered pixels: the inline half
/// (bold, code spans, links) is the system parser's job and testing it would
/// test Apple's code. What the app owns is deciding which lines form a list, a
/// fence, or a paragraph — and that decision is what an unrendered message got
/// wrong.
struct MarkdownBlockTests {
    @MainActor @Test func askLooseListKeepsItsBlockSpacing() throws {
        let items = [
            "Check the summary before publishing.",
            "Confirm the details with the team.",
            "Send the final update.",
        ]
        let lines = items.enumerated().map { "\($0.offset + 1). \($0.element)" }
        let markdown = lines.joined(separator: "\n\n")
        func layout(_ text: String) -> [RoomRowDrawing] {
            RoomMarkdownDrawing.blocks(MarkdownBlock.parse(text), measuring: [], mentions: .init(),
                width: 357, category: .large, style: .page(AskPageProse.question))
        }
        let loose = try #require(layout(markdown).first)
        let tight = try #require(layout(lines.joined(separator: "\n")).first)
        let separate = lines.flatMap(layout)
        #expect(MarkdownBlock.parse(markdown).count == 1)
        #expect(abs(loose.height - separate.reduce(12) { $0 + $1.height }) <= 1)
        #expect(abs(loose.height - tight.height - 6) <= 1)
        func markers(_ drawing: RoomRowDrawing) -> [String] {
            if case .label(let text, _) = drawing.graphic { return [text.string] }
            return drawing.children.flatMap(markers)
        }
        #expect(markers(loose) == separate.flatMap(markers))
    }

    @Test func inlineParserKeepsWhitespaceAndTheSystemMarkdownAttributes() throws {
        let source = "**Bold** and [ordinary](https://example.com) with `code`, é and [Issue 322](https://github.com/cortexkit/occipital/issues/322)."
        let expected = try AttributedString(markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        #expect(MarkdownBlock.inline(source) == expected)
    }

    @MainActor @Test func underlinedStyleChangesExactlyTheLinkRuns() {
        let source = "Plain [ordinary](https://example.com), **[Issue 322](https://github.com/cortexkit/occipital/issues/322)**, `[code](https://code.example)` and `PR #3`."
        let font = UIFont.systemFont(ofSize: 16)
        let baseline = MarkdownAttributedText.inline(source, font: font, lineSpacing: 0, keepingLinks: true)
        let styled = MarkdownAttributedText.inline(source, font: font, lineSpacing: 0, keepingLinks: true, underlineLinks: true)
        let restored = NSMutableAttributedString(attributedString: styled)
        var links = 0
        var code = 0
        styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attributes, range, _ in
            if attributes[.link] != nil {
                links += 1
                #expect(attributes[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue)
                restored.removeAttribute(.underlineStyle, range: range)
                restored.removeAttribute(.underlineColor, range: range)
            } else {
                #expect(attributes[.underlineStyle] == nil)
            }
            if attributes[.foregroundColor] as? UIColor == .systemTeal {
                code += 1
                #expect(attributes[.link] == nil)
            }
        }
        #expect(links == 2 && code == 2)
        #expect(restored == baseline)
    }

    @MainActor @Test func underlinedLinksUseTheCallersInkWithoutRecolouringOtherRuns() {
        let source = "Plain [Issue 322](https://github.com/cortexkit/occipital/issues/322) beside [the review](https://example.com/review) and `PR #3`."
        let font = UIFont.systemFont(ofSize: 16)
        let baseline = MarkdownAttributedText.inline(source, font: font, lineSpacing: 0, keepingLinks: true)
        for ink in [PaperPalette.ink, PaperPalette.inkSoft] {
            let styled = MarkdownAttributedText.inline(source, font: font, lineSpacing: 0, keepingLinks: true,
                linkColor: ink, underlineLinks: true)
            let restored = NSMutableAttributedString(attributedString: styled)
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attributes, range, _ in
                guard attributes[.link] != nil else { return }
                #expect(attributes[.foregroundColor] as? UIColor == ink)
                #expect(attributes[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue)
                restored.addAttribute(.foregroundColor, value: UIColor.label, range: range)
                restored.removeAttribute(.underlineStyle, range: range)
                restored.removeAttribute(.underlineColor, range: range)
            }
            #expect(restored == baseline)
        }
    }

    /// Prose stays one paragraph, so ordinary messages are unaffected.
    @Test func plainProseIsASingleParagraph() {
        let blocks = MarkdownBlock.parse("Build 28 is up.\nRooms work now.")

        #expect(blocks == [.paragraph("Build 28 is up.\nRooms work now.")])
    }

    /// A blank line separates paragraphs, which is what makes multi-paragraph
    /// messages readable rather than one wall of text.
    @Test func aBlankLineSeparatesParagraphs() {
        let blocks = MarkdownBlock.parse("First.\n\nSecond.")

        #expect(blocks == [.paragraph("First."), .paragraph("Second.")])
    }

    /// Bullets group into one list rather than becoming separate paragraphs
    /// that still show their dashes.
    @Test func bulletsBecomeAList() {
        let blocks = MarkdownBlock.parse("Findings:\n- first\n- second\n* third")

        #expect(blocks == [
            .paragraph("Findings:"),
            .bullet(.init(["first", "second", "third"])),
        ])
    }

    /// Numbered lists keep their own kind: rendering them as bullets discards
    /// the ordering the author used to mean sequence.
    @Test func numberedItemsBecomeANumberedList() {
        let blocks = MarkdownBlock.parse("1. dial\n2. handshake\n3. ready")

        #expect(blocks == [.numbered(.init(["dial", "handshake", "ready"], start: 1))])
    }

    /// Adjacent lists of different kinds do not merge.
    @Test func aBulletListEndsWhenANumberedListStarts() {
        let blocks = MarkdownBlock.parse("- alpha\n1. one")

        let expected: [MarkdownBlock] = [.bullet(.init(["alpha"])), .numbered(.init(["one"], start: 1))]
        #expect(blocks == expected)
        #expect(MarkdownBlock.parse("- alpha\n\n1. one") == expected)
    }

    @Test func blankLinesKeepBulletsInOneListWithoutWideningTightGaps() {
        let blocks = MarkdownBlock.parse("- first\n\n \t\n* second\n• third\n\n")
        #expect(blocks == [.bullet(.init(["first", "second", "third"], breaks: [1]))])
    }

    @Test func aParagraphBetweenNumberedItemsEndsTheList() {
        let blocks = MarkdownBlock.parse("3. first\n\nA paragraph.\n\n6. second\n9. third")
        #expect(blocks == [
            .numbered(.init(["first"], start: 3)), .paragraph("A paragraph."),
            .numbered(.init(["second", "third"], start: 6)),
        ])
    }

    /// Headings are recognised only with a space after the hashes.
    ///
    /// `#4` is an issue reference and `####` is a separator; treating either as
    /// a heading would enlarge a line that is not one and swallow its text.
    @Test func onlyAHashFollowedBySpaceIsAHeading() {
        #expect(MarkdownBlock.parse("## Status") == [.heading(level: 2, text: "Status")])
        #expect(MarkdownBlock.parse("#4 is closed") == [.paragraph("#4 is closed")])
        #expect(MarkdownBlock.parse("####") == [.paragraph("####")])
    }

    /// A fence is literal throughout: list markers, hashes and blank lines
    /// inside it stay part of the code.
    ///
    /// This is the case where getting it wrong is worst — code reformatted as
    /// prose loses the indentation that carries its meaning.
    @Test func fencedCodeKeepsEveryLineVerbatim() {
        let blocks = MarkdownBlock.parse("""
            before
            ```
            - not a bullet
            # not a heading

              indented
            ```
            after
            """)

        #expect(blocks == [
            .paragraph("before"),
            .code("- not a bullet\n# not a heading\n\n  indented"),
            .paragraph("after"),
        ])
    }

    /// An unterminated fence still shows what it collected.
    ///
    /// A message can be cut off mid-write, and that is exactly when the reader
    /// wants to see how far it got rather than an empty bubble.
    @Test func anUnterminatedFenceKeepsItsContent() {
        let blocks = MarkdownBlock.parse("output:\n```\nrunning…")

        #expect(blocks == [.paragraph("output:"), .code("running…")])
    }

    /// An unsupported construct degrades to its literal text rather than
    /// disappearing.
    @Test func unrecognisedSyntaxSurvivesAsText() {
        // A definition list and an HTML block: neither is modelled, so both
        // must reach the reader as the text the agent wrote.
        let blocks = MarkdownBlock.parse("term\n: definition\n<details>hidden</details>")

        #expect(blocks == [.paragraph("term\n: definition\n<details>hidden</details>")])
    }

    /// Inline markdown is parsed, which is the whole point: the reader sees
    /// emphasis rather than asterisks.
    @Test func inlineMarkdownIsParsedNotShown() {
        let rendered = String(MarkdownBlock.inline("**shipped** and `verified`").characters)

        #expect(rendered == "shipped and verified", """
            the inline syntax survived into the rendered text as \(rendered), \
            which is what an unrendered message looks like
            """)
    }

    @MainActor @Test func inlineCodeUsesTealAccentInNativeProse() {
        let inline = MarkdownAttributedText.inline("Call `session.read` before replying.",
            font: .systemFont(ofSize: 16), lineSpacing: 0)
        let offset = (inline.string as NSString).range(of: "session.read").location
        #expect(inline.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? UIColor == .systemTeal)
    }

    /// Text that is not valid markdown renders as itself rather than throwing
    /// away the message.
    @Test func malformedInlineMarkdownKeepsItsText() {
        let rendered = String(MarkdownBlock.inline("a ** dangling").characters)

        #expect(rendered.contains("dangling"))
    }

    /// Runs of spaces survive inline parsing.
    ///
    /// The default markdown parser collapses them, which silently destroys the
    /// alignment of pasted output and indented snippets inside a paragraph.
    @Test func repeatedSpacesAreNotCollapsed() {
        let rendered = String(MarkdownBlock.inline("col1    col2").characters)

        #expect(rendered == "col1    col2", "whitespace was collapsed to: \(rendered)")
    }

    /// A pipe table is a header row, a separator row, then body rows. Without
    /// the separator, pipes are just pipes and the lines stay a paragraph.
    @Test func aHeaderSeparatorAndRowsBecomeATable() {
        let blocks = MarkdownBlock.parse("""
            | Severity | Finding | What it explains |
            | --- | --- | --- |
            | **High** | The phone sends `text: ""` | a refused send |
            | Low | A short row |
            after
            """)

        #expect(blocks == [
            .table(
                header: ["Severity", "Finding", "What it explains"],
                rows: [
                    ["**High**", "The phone sends `text: \"\"`", "a refused send"],
                    ["Low", "A short row"],
                ],
                alignments: [.unspecified, .unspecified, .unspecified]),
            .paragraph("after"),
        ])
    }

    @Test func pipesWithoutASeparatorRowStayProse() {
        #expect(MarkdownBlock.parse("a | b\nc | d") == [.paragraph("a | b\nc | d")])
    }

    /// Edge pipes are optional, alignment colons are allowed on the separator,
    /// and an escaped pipe is a literal character inside a cell.
    @Test func tableRowsTolerateTheShapesWritersUse() {
        let blocks = MarkdownBlock.parse("""
            name | value
            :--- | ---:
            pipe | a \\| b
            """)

        guard case let .table(header, rows, _) = blocks.first else {
            Issue.record("the tolerated table shape was not parsed as a table")
            return
        }
        #expect(header == ["name", "value"])
        #expect(rows == [["pipe", "a | b"]])
    }

    /// Only a backslash before a pipe is an escape. Paths, regular expressions
    /// and escaped markdown characters keep every backslash they were written
    /// with, so a table renders the same text a paragraph would.
    @Test func tableCellsKeepBackslashesThatDoNotEscapeAPipe() {
        let blocks = MarkdownBlock.parse(#"""
            | what | example |
            | --- | --- |
            | path | C:\Users\me |
            | regex | \d+\n |
            | star | \*not emphasis\* |
            | pipe | a \| b |
            """#)

        guard case let .table(_, rows, _) = blocks.first else {
            Issue.record("the backslash table was not parsed as a table")
            return
        }
        #expect(rows == [
            ["path", #"C:\Users\me"#],
            ["regex", #"\d+\n"#],
            ["star", #"\*not emphasis\*"#],
            ["pipe", "a | b"],
        ])
    }

    /// All separator forms remain distinct in the parsed model, including the
    /// difference between no marker and an explicit leading marker.
    @Test func separatorColonFormsRemainDistinct() {
        let blocks = MarkdownBlock.parse("""
            | None | Lead | Centre | Trail |
            | --- | :--- | :---: | ---: |
            | a | b | c | d |
            """)

        #expect(blocks == [.table(
            header: ["None", "Lead", "Centre", "Trail"],
            rows: [["a", "b", "c", "d"]],
            alignments: [.unspecified, .leading, .center, .trailing])])
    }

    /// Drawing and copy derive their columns from the same pure table data.
    @Test func tableLayoutSharesWidthsAndKeepsCopiedAlignment() {
        // Ten points per character, so each expectation is readable arithmetic:
        // the widest cell sets the column, then the column limits clamp it.
        let widths = MarkdownTableLayout.columnWidths(
            header: ["Short", "A much longer heading", "Head"],
            rows: [["x", "value", String(repeating: "w", count: 40)]]
        ) { cell, _ in CGFloat(cell.count) * 10 }
        #expect(widths == [56, 210, 240])

        // The header flag reaches the measurement, so a heavier header can
        // widen its column.
        let headerHeavy = MarkdownTableLayout.columnWidths(
            header: ["Abcdefgh"], rows: [["Abcdefgh"]]
        ) { cell, isHeader in CGFloat(cell.count) * (isHeader ? 12 : 10) }
        #expect(headerHeavy == [96])

        func copiedRow(_ alignment: MarkdownTableAlignment) -> String {
            MarkdownTableLayout.copiedText(
                header: ["Head"], rows: [["x"]], alignments: [alignment])
                .components(separatedBy: "\n")[2]
        }
        #expect(copiedRow(.unspecified) == "x   ")
        #expect(copiedRow(.leading) == "x   ")
        #expect(copiedRow(.center) == " x  ")
        #expect(copiedRow(.trailing) == "   x")
    }

    /// A file wrapped at a fixed width reads as flowing prose: a single line
    /// break is a space, while two spaces or a backslash at a line's end still
    /// break the line. Messages keep every break.
    @Test func aFileJoinsWrappedLinesAndAMessageKeepsThem() {
        let wrapped = "They are just not a boundary, because an agent can\n  go around them."
        #expect(MarkdownBlock.parse(wrapped, lineBreaks: .joined)
            == [.paragraph("They are just not a boundary, because an agent can go around them.")])
        #expect(MarkdownBlock.parse(wrapped) == [.paragraph(wrapped)])
        #expect(MarkdownBlock.parse("First line  \nsecond\\\nthird\nfourth", lineBreaks: .joined)
            == [.paragraph("First line\nsecond\nthird fourth")])
    }

    /// An indented line under a list item carries the item on, as a wrapped
    /// file writes a long item, instead of starting a paragraph of its own.
    @Test func anIndentedLineContinuesItsListItem() {
        let file = "- **Files:** list, read and write inside granted roots (iCloud Drive, or a\n  folder the user picks).\n- **Mail:** search.\n\n1. one\n   more"
        #expect(MarkdownBlock.parse(file, lineBreaks: .joined) == [
            .bullet(.init(["**Files:** list, read and write inside granted roots (iCloud Drive, or a folder the user picks).",
                           "**Mail:** search."])),
            .numbered(.init(["one more"], start: 1)),
        ])
        #expect(MarkdownBlock.parse("- item\n  more") == [.bullet(.init(["item\nmore"]))],
                "a message keeps the line break inside the item")
        #expect(MarkdownBlock.parse("- item\nNot indented") == [.bullet(.init(["item"])), .paragraph("Not indented")])
        #expect(MarkdownBlock.parse("- item\n\n  more") == [.bullet(.init(["item"])), .paragraph("  more")])
    }

    /// A table narrows its columns toward their minimums to fit the width, in
    /// proportion to how much each can give, and only scrolls sideways when
    /// even the minimums don't fit.
    @Test func aTableNarrowsToFitBeforeItScrolls() {
        #expect(MarkdownTableLayout.fitted(natural: [100, 150], minimums: [60, 80], available: 300, spacing: 14)
            == [100, 150], "a table that fits was narrowed")
        // 240 points of room for 300 natural: the 120 above the minimums is
        // shared in proportion to what each column can give (110 and 70), so
        // each keeps two thirds of its give, rounded down.
        #expect(MarkdownTableLayout.fitted(natural: [170, 130], minimums: [60, 60], available: 254, spacing: 14)
            == [133, 106])
        #expect(MarkdownTableLayout.fitted(natural: [240, 240], minimums: [200, 200], available: 340, spacing: 14)
            == nil, "a table that can't fit didn't fall back to scrolling")

        let minimums = MarkdownTableLayout.minimumWidths(
            header: ["Agent tools run as", "the user"], rows: [["Reaches", "incomprehensibilities"]],
            natural: [180, 210]
        ) { word in CGFloat(word.count) * 10 }
        #expect(minimums == [70, 210], "a column's minimum isn't its longest word, capped at its natural width")
    }

    /// The two-column table from a document drawn on a phone: it fits the
    /// width, so nothing in it scrolls sideways.
    @MainActor
    @Test func aTableThatCanFitDrawsWithoutASidewaysScroll() {
        let markdown = """
        | Question | Answer |
        | --- | --- |
        | Agent tools run as | the user |
        | Reaches user data | directly, like any program the user runs |
        | What limits a misled agent | nothing structural |
        """
        let view = MarkdownProseView(markdown: markdown, lineBreaks: .joined)
        let size = view.sizeThatFits(CGSize(width: 340, height: 800))
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutIfNeeded()
        func scrollViews(in view: UIView) -> [UIScrollView] {
            let own: [UIScrollView] = (view as? UIScrollView).flatMap { scroll in
                scroll is UITextView ? nil : [scroll]
            } ?? []
            return own + view.subviews.flatMap(scrollViews)
        }
        #expect(scrollViews(in: view).isEmpty, "the table scrolls sideways although it fits")
    }

    /// A separator inside a table must not be mistaken for a thematic break,
    /// and a thematic break must not be mistaken for a paragraph of dashes.
    @Test func dashesAloneAreARuleAndDashesInPipesAreNot() {
        #expect(MarkdownBlock.parse("above\n\n---\n\nbelow")
            == [.paragraph("above"), .rule, .paragraph("below")])
        #expect(MarkdownBlock.parse("* * *") == [.rule])
        #expect(MarkdownBlock.parse("--") == [.paragraph("--")], "two dashes are not a rule")
        #expect(MarkdownBlock.isTableSeparator("| --- | :---: |"))
        #expect(MarkdownBlock.isTableSeparator("| -- | -- |") == false)
    }
}


/// Every surface that shows agent prose renders it as markdown.
///
/// Agents write the same way everywhere, so a fix applied to one surface leaves
/// the others showing raw syntax — and the inconsistency is more confusing than
/// the original defect, because the reader cannot tell whether the asterisks
/// are the agent's emphasis or the agent's literal text.
///
/// Each surface below carries markdown in practice, not just in principle:
/// room posts lean on numbered lists, ask questions and ask context on inline
/// code, and board text blocks on inline code and bullets.
///
/// A view body cannot be evaluated by a unit test, so this reads the sources.
/// It asserts the scan found real files, so it cannot pass over nothing.
struct MarkdownSurfaceCoverageTests {

    private func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Room posts are agent prose and render as markdown: parsed into blocks,
    /// which a long post shows only the first of until unfolded.
    @Test func roomPostsRenderMarkdown() throws {
        let layout = try source("Alfonso/Rooms/RoomRowDrawing.swift")
        let cell = try source("Alfonso/Rooms/RoomTranscriptCell.swift")

        #expect(layout.contains("let blocks = MarkdownBlock.parse(TextReferenceLinks.markdown(post.body, project: post.project, ids: true))"))
        #expect(layout.contains("MarkdownAttributedText.inline(text, font: style.font")
                && cell.contains("makeProse: () -> SelectableMarkdownTextView")
                && cell.contains("prose.setLinkedText("), """
            room posts render with a plain Text, so an agent's emphasis reaches \
            the reader as literal asterisks
            """)
    }

    /// Ask questions and their explanatory sections render as markdown.
    ///
    /// The question is rendered by the record-driven opening subview that
    /// lives in this same file, so the anchor names the subview's binding.
    @Test func askProseRendersMarkdown() throws {
        let view = try source("Alfonso/Asks/AskDetailContent.swift")

        #expect(view.contains("markdown(ask.question, style: AskPageProse.question"))
        let furniture = try source("Alfonso/Asks/AskPageFurniture.swift")
        #expect(view.contains("UI.markdown(text, style: style, project: project, mentions: mentions, linkScope: linkScope, diagrams: diagrams)"))
        #expect(furniture.contains("MarkdownBlock.parse(text, lineBreaks: .kept)"))
        #expect(furniture.contains("MarkdownProseView(markdown: linked, measurementMarkdown: text"))
        #expect(view.contains("Self.markdown(text, style: AskPageProse.explainer"),
                "the context and why-it-matters sections must render markdown too")
    }

    /// The scan reached real sources rather than passing over empty strings.
    @Test func theScanReachesTheAppSources() throws {
        for path in [
            "Alfonso/Rooms/RoomRowDrawing.swift",
            "Alfonso/Asks/AskDetailView.swift",
        ] {
            let text = try source(path)
            #expect(text.count > 1_000, "\(path) read as \(text.count) characters")
            #expect(text.contains("struct"), "\(path) does not look like Swift source")
        }
    }
}
/// Splitting an agent's reply at code-block boundaries.
///
/// Prose must reach the selectable renderer exactly as written — the split is
/// tested against the block parser, because the two must agree about which
/// lines are code or a reply loses whichever half they disagree about.
struct AgentTurnSegmentTests {
    /// A closed block names its language, by the same rule for both readers.
    /// One that is still open names none, so its colors come once, at its end.
    @Test(arguments: [
        ("html", "html"), (" swift title=\"a b\"", "swift"), ("c++", "c++"), ("objective-c", "objective-c"),
        ("", nil), ("path/to/file.rs", nil), ("{.python}", nil), ("averyveryverylonglanguage", nil),
    ] as [(String, String?)])
    func aClosedFenceNamesItsLanguage(_ info: String, _ language: String?) {
        let closed = "```\(info)\nlet a = 1\n```"
        #expect(AgentTurnSegment.split(closed) == [.code("let a = 1", language: language)])
        #expect(MarkdownBlock.parse(closed) == [.code("let a = 1", language: language)])
        let open = "```\(info)\nlet a = 1\n"
        #expect(AgentTurnSegment.split(open) == [.code("let a = 1")] && MarkdownBlock.parse(open) == [.code("let a = 1")])
        // The next block doesn't inherit it.
        #expect(MarkdownBlock.parse(closed + "\n```\nb\n```").last == .code("b"))
    }

    @Test func onlyAnExplicitMermaidLanguageWordSelectsDiagramLayout() {
        let source = "flowchart LR\n  A --> B"
        for fence in ["```mermaid", "  ```  mermaid title", "````mermaid\tcaption"] {
            let end = String(fence.filter { $0 == "`" })
            let body = "before\n\(fence)\n\(source)\n\(end)\nafter"
            #expect(AgentTurnSegment.split(body) == [.prose("before"), .mermaid(source), .prose("after")])
        }
        for info in ["", "Mermaid", "mermaid-js", "txt mermaid", "swift"] {
            let language = info.split(separator: " ").first.map(String.init)
            #expect(AgentTurnSegment.split("```\(info)\n\(source)\n```") == [.code(source, language: language)])
        }
        #expect(AgentTurnSegment.split("```mermaid\n\(source)\n") == [.code(source)])
        #expect(AgentTurnSegment.split("````mermaid\n\(source)\n```") == [.code(source, language: "mermaid")])
        #expect(AgentTurnSegment.split("```mermaid\n\(source)\n```swift") == [.code(source, language: "mermaid")])
        let both = "```mermaid\n\(source)\n```\n```\n\(source)\n```"
        #expect(AgentTurnSegment.split(both) == [.mermaid(source), .code(source)])
    }


    /// Prose before and after a fenced block survives as its own segments, in
    /// order, with the code between them.
    @Test func proseBeforeAndAfterACodeBlockSurvive() {
        let segments = AgentTurnSegment.split("""
            before words
            ```
            the code
            ```
            after words
            """)

        #expect(segments == [
            .prose("before words"),
            .code("the code"),
            .prose("after words"),
        ])
    }

    /// A reply without code stays one segment holding the ORIGINAL text.
    ///
    /// Verbatim rather than rebuilt so a reply with no code renders from the
    /// very same string it did before segmentation existed — blank lines and
    /// all.
    @Test func aTurnWithoutCodeStaysOneVerbatimSegment() {
        let text = "first paragraph\n\nsecond paragraph"

        #expect(AgentTurnSegment.split(text) == [.prose(text)])
    }

    /// A table becomes its own segment while surrounding prose stays verbatim.
    @Test func proseAroundATableSurvives() {
        let segments = AgentTurnSegment.split("""
            before words

            | Name | Value |
            | :--- | ---: |
            | Tide | 4.2m |

            after words
            """)

        #expect(segments == [
            .prose("before words"),
            .table(
                header: ["Name", "Value"], rows: [["Tide", "4.2m"]],
                alignments: [.leading, .trailing]),
            .prose("after words"),
        ])
    }

    /// An unterminated fence still segments what it collected.
    ///
    /// A reply cut off mid-write is exactly when the reader wants to see how
    /// far it got, so its partial code is a code segment rather than prose.
    @Test func anUnterminatedFenceStillSegmentsItsCode() {
        let segments = AgentTurnSegment.split("output:\n```\nrunning…")

        #expect(segments == [.prose("output:"), .code("running…")])
    }

    /// A fence still open at the end of the text draws its code without the
    /// line break that ends the last line.
    ///
    /// A streaming reply is cut after a line break as often as anywhere else.
    /// Drawn as a blank line of code, that break made the block one line taller
    /// than its code until the closing fence arrived, and then it shrank.
    @Test func anOpenFenceDoesNotDrawItsLastLineBreakAsABlankLine() {
        #expect(AgentTurnSegment.split("output:\n```\nrunning…\n")
                    == [.prose("output:"), .code("running…")])
        #expect(MarkdownBlock.parse("output:\n```\nrunning…\n")
                    == [.paragraph("output:"), .code("running…")])
        // Nothing after the opening fence yet: no empty block.
        #expect(AgentTurnSegment.split("output:\n```swift\n") == [.prose("output:")])
        #expect(MarkdownBlock.parse("output:\n```swift\n") == [.paragraph("output:")])
        // A blank line the code itself holds is still drawn.
        #expect(AgentTurnSegment.split("```\nfirst\n\n") == [.code("first\n")])
    }

    /// Blank lines left at a segment's edge do not become empty segments.
    ///
    /// They separated blocks in the original; with the code between them gone
    /// they would render as nothing, and a view holding nothing is a gap in
    /// the row's height for no words at all.
    @Test func blankLinesAtSegmentEdgesDoNotBecomeEmptySegments() {
        let segments = AgentTurnSegment.split("\nwords\n\n```\ncode\n```\n\n")

        #expect(segments == [.prose("words"), .code("code")])
    }

    /// The split and the block parser agree about which lines are code.
    ///
    /// Both walk the same message with the same fence rule; if they ever
    /// diverge, one of them shows as prose what the other treats as literal —
    /// so the code contents must match in order, and the prose segments must
    /// parse back to exactly the parser's non-code blocks.
    @Test func segmentsAgreeWithTheBlockParser() {
        let markdown = """
            intro line

            - a bullet
            ```
            diff -u a.txt b.txt
            ```
            middle words
            ```
            second block
            ```
            1. numbered
            """

        let segments = AgentTurnSegment.split(markdown)
        let blocks = MarkdownBlock.parse(markdown)

        let segmentCode = segments.compactMap { segment -> String? in
            if case let .code(code, _) = segment { return code }
            return nil
        }
        let parsedCode = blocks.compactMap { block -> String? in
            if case let .code(code, _) = block { return code }
            return nil
        }
        #expect(segmentCode == parsedCode,
                "the split and the parser disagree about which lines are code")

        let segmentTables = segments.compactMap { segment -> MarkdownBlock? in
            if case let .table(header, rows, alignments) = segment {
                return .table(header: header, rows: rows, alignments: alignments)
            }
            return nil
        }
        let parsedTables = blocks.filter { block in
            if case .table = block { return true }
            return false
        }
        #expect(segmentTables == parsedTables,
                "the split and the parser disagree about which blocks are tables")

        let proseBlocks = segments.flatMap { segment -> [MarkdownBlock] in
            if case let .prose(markdown) = segment { return MarkdownBlock.parse(markdown) }
            return []
        }
        let proseOnlyBlocks = blocks.filter { block in
            switch block {
            case .code, .table: false
            default: true
            }
        }
        #expect(proseBlocks == proseOnlyBlocks,
                "prose around dedicated blocks parses differently once segmented")
    }
}

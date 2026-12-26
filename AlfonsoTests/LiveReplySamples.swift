import Foundation

/// Replies that a live reveal is checked with, and the places they are cut at.
/// Every random choice comes from a fixed seed, so a failure repeats.
enum LiveReplySamples {
    static let replies: [(name: String, text: String)] = [
        ("prose", """
            The **harbour** opens at *six*, and the pilots guide every ship past the `old wall`.
            A second line of the same paragraph follows.

            Then the tide turns, and ~~nobody~~ everybody goes home. An open **span that never closes

            and a paragraph after it, with snake_case_names and 2 * 3 * 4.


            Two empty lines came before this one.
            """),
        ("headings", "# Tides\n\nThe first words.\n## Gauges and `sensors`\nWords right under a heading.\n\n### The **north** pier\n\nLast words, then a heading that ends the reply.\n\n#### End"),
        ("lists", """
            Before the list:
            - one item
            - another, with **bold words
              that go on** in the next line
              - a nested item
            - last item

            * a loose item

            * a second loose item

              its indented paragraph

            Words after the list.

            - a list that ends the reply
            - with `code
            """),
        ("numbers", "Steps:\n\n1. First step\n2. Second step\n\n3. Third step, after an empty line\n\n   Its indented words.\n\n4. Fourth step\n\nBetween the steps.\n\n5. Fifth step goes on counting\n- then a bullet\n\n7) not a list item\n\nDone."),
        ("quotes", "> The first quoted line\n> and the second\n\n> a quote of its own\n\nWords after the quote.\n> A quote right under words\nand words right under it.\n\nEnd."),
        ("tables", "The gauges:\n\n| Gauge | Reading |\n| --- | :---: |\n| north | **4.1** |\n| Issue 322 | cortexkit/aft#12 |\n\nBetween them, a | b is only a line.\n\na | b\n--- | ---\n1 | 2\nand words right under the table.\n\n| Gauge | Reading\n\nnever became a table.\n\n| x | y |\n|---|---|\n| still | being"),
        ("code", "Run this:\n\n```swift\nlet tide = 4.1\n\nlet text = \"\"\"\n[key]: value\n```\n\nThen this:\n````md\n```js\nlet star = \"*\"\n```\n````\n\n~~~\ntildes **stay** as written\n\nwith an empty line\n~~~\n\nAfter the code, cortexkit/aft#12.\n\n```\nlast block\n\nstill **open"),
        ("diagram", "The route:\n\n```mermaid\ngraph TD\n  A[Harbour] --> B{Tide?}\n\n  B -->|high| C\n```\n\nWords after the diagram.\n\n---\n\nAfter a rule.\n***\nRight after another.\n\n--- not a rule\n\n--"),
        ("links", "See [the station guide](https://example.com/guide) and [a [nested] label](https://example.com/a_(b)).\n\nA note [1] in brackets, and one at the end [2]\n\nA [label that\n\nspans two paragraphs](https://example.com) and goes on.\n\n![A picture](https://example.com/p.png) and <https://example.com/auto>.\n\nAn open bracket [ never closes\n\nso nothing after it shows, **not even this**."),
        ("definitions", "Look at [Issue 322] and cortexkit/aft#12 first.\n\nMore words, PR #7.\n\n[Issue 322]: https://example.com/322\n\nAfter the definition, Issue 9 and [Issue 322]."),
        ("references", "Issue 322 and PR #499 are open; cortexkit/aft#12 is not.\n\nThe ask is ask_1c9bc2164e7a3b05 and `ask_1c9bc2164e7a3b05`, the report art_12ab34cd12ab34cd.\n\n[The question](ask_1c9bc216) was posted as #42 in the room; @all saw it.\n\n[File.swift](/abs/path/File.swift:12) and `/abs/path/File.swift:12` changed.\n\n[only a link](https://example.com)\n\n[only a link](https://example.com)\n\nEnd."),
        ("code spans", "It`s an odd backtick.\n\nThen [a link](https://example.com) after it, and `code` here.\n\nA ``double `tick` span`` and `one\n\nopen across paragraphs` too.\n\nEnds with a backslash \\\n\n\\[not a link\\] and \\*not bold\\*."),
        ("tags", "<div class=\"x\">\n\nWords in <b>a tag</b>.\n\n</div>\n\n<Card title=\"Tide\">\n\n<Row label=\"north\" />\n\nWords **inside** a card.\n\n</Card>\n\nAfter the card. 3 < 4 and 5 > 2."),
        ("emoji", "Ship it 🚢👩‍👩‍👧‍👦 now 🇹🇷.\n\nRésumé with cafe\u{301} and e\u{301}\u{327}, **ığüşöç** too — “quoted”…\n\n\u{301}A paragraph that starts with a combining mark.\n\n中文字符在这里换行测试一下看看效果如何，没有空格的一行。\n\n👩🏽‍💻 closes."),
        ("right to left", "مرحبا **بالعالم** هذا نص طويل بما يكفي للالتفاف على أكثر من سطر واحد\n\n- שלום עולם\n- `קוד` בעברית\n\nplain words, then עברית and Issue 322.\n\nالنهاية"),
        ("long line", String(repeating: "supercalifragilistic", count: 20) + " " + String(repeating: "word ", count: 120)
            + "\n\n" + String(repeating: "x", count: 300) + "\n\nEnd."),
        ("rare line breaks", "One line\r\nand another.\r\n\r\nA paragraph\n\nafter it.\n\nWords\u{2028}split by a separator\n\nand **more\r\n\r\nwords** after.\n\nEnd"),
        ("empty lines", "\n\n\nWords after empty lines.\n   \nA line of spaces came before.\n\n   \n\n\t\nMore.\n\n\n"),
    ]

    private static let pieces = [
        "Plain words of a reply.", "**bold** and *italic*", "an open **span", "closes** here", "a `code` span", "an odd ` tick", "``two",
        "[a link](https://example.com/x)", "[a label", "the rest](https://example.com)", "[1]", "[Issue 322]", "[Issue 322]: https://e.com",
        "Issue 322", "cortexkit/aft#12", "PR #7 and #8", "ask_1c9bc2164e7a3b05", "# Heading", "### Third **level**", "- item", "- item with `code",
        "* star item", "1. first", "2. second", "9. ninth", "  indented words", "\tafter a tab", "> quoted", ">not quoted", "| a | b |", "|---|---|",
        "| --- | :-: |", "| 1 | Issue 322 |", "a | b", "``` | x |", "```", "```swift", "```mermaid", "````", "`````", "~~~", "~~~~", "~~~ x", "---", "***", "___", "--",
        "ends with a backslash \\", "\\", "\\[escaped\\]", "<Card title=\"x\">", "</Card>", "<br>", "https://example.com/a[b", "🚢👩‍👩‍👧‍👦", "\u{301}mark",
        "e\u{301}", "\u{200D}joined", "مرحبا بالعالم", "שלום **עולם", "中文字符", "", "", "   ", "\u{A0}```", "snake_case_name", "* * *", "2 * 3", "[x]", "[ ] todo", "![pic](u)",
    ]
    private static let joins = ["\n", "\n", "\n\n", "\n\n", "\n\n", "\n\n", "\n\n\n", " ", "", "\n \n"]

    /// A reply made of random pieces, so that a construct meets every other.
    static func scrambled(_ random: inout SeededRandom) -> String {
        var text = ""
        for _ in 0..<Int.random(in: 4...26, using: &random) {
            text += pieces.randomElement(using: &random)! + joins.randomElement(using: &random)!
        }
        if Int.random(in: 0..<12, using: &random) == 0 { text = text.replacingOccurrences(of: "\n\n\n", with: "\r\n\n") }
        return text
    }

    /// The prefixes of `text` a reveal may show, longer each time: steps of 1
    /// to `step` characters, always ending with the whole text.
    static func prefixes(of text: String, step: Int, using random: inout SeededRandom) -> [String] {
        var found: [String] = []
        var end = text.startIndex
        while end < text.endIndex {
            let count = step == 1 ? 1 : Int.random(in: 1...step, using: &random)
            end = text.index(end, offsetBy: count, limitedBy: text.endIndex) ?? text.endIndex
            found.append(String(text[..<end]))
        }
        return found
    }
}

/// SplitMix64: the same numbers on every run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A live reply is read piece by piece as it grows. At every step it must read,
/// measure and draw exactly as if the whole shown text were read afresh, and a
/// step must read only the text that can still change.
@MainActor
@Suite("Live reply reading", .serialized)
struct LiveReplyReadingTests {
    private static let project = ProjectInformation(
        id: "pj-test", repository: .init(host: "github.com", owner: "cortexkit", name: "occipital"))
    private static let width: CGFloat = 390

    // MARK: Reading

    @Test(arguments: LiveReplySamples.replies.map(\.name))
    func everyStepReadsAsTheWholeText(name: String) throws {
        let reply = try #require(LiveReplySamples.replies.first { $0.name == name }).text
        var random = SeededRandom(seed: 1)
        let prefixes = LiveReplySamples.prefixes(of: reply, step: 1, using: &random)
        try #require(prefixes.last == reply)
        checkReading(of: prefixes)
    }

    @Test(arguments: 1...4)
    func scrambledRepliesReadAsTheWholeText(seed: Int) {
        var random = SeededRandom(seed: UInt64(seed))
        for _ in 0..<40 {
            let reply = LiveReplySamples.scrambled(&random)
            checkReading(of: LiveReplySamples.prefixes(of: reply, step: 24, using: &random))
        }
    }

    /// Compares each reader's answer with the function that reads a whole text.
    private func checkReading(of prefixes: [String]) {
        var index = LiveRevealIndex()
        for shown in prefixes {
            let linked = LiveReplyReading.linked(shown, project: Self.project)
            #expect(linked == Self.link(shown), "links: \(shown.debugDescription)")

            let segments = AgentTurnSegment.split(linked)
            #expect(LiveReplyReading.segments(of: linked).segments == segments, "segments: \(linked.debugDescription)")

            // Thinking is read without being split into segments first.
            var texts = [shown]
            for case let .prose(prose) in segments { texts.append(prose) }
            for text in texts {
                let closed = LiveRevealMarkdown.closingInlineSpans(in: text)
                #expect(LiveReplyReading.closingOpenMarks(in: text) == closed, "open marks: \(text.debugDescription)")
                let key = Self.key(closed)
                #expect(AgentProseCache.live(key: key).text.isEqual(to: Self.whole(key)), "blocks: \(closed.debugDescription)")
            }

            var fresh = LiveRevealIndex()
            index.read(shown, components: false)
            fresh.read(shown, components: false)
            #expect(index.found == fresh.found, "reveal boundaries: \(shown.debugDescription)")
        }
    }

    // MARK: Measuring and drawing

    @Test(arguments: 1...3)
    func scrambledRepliesMeasureAsTheWholeText(seed: Int) {
        var random = SeededRandom(seed: UInt64(100 + seed))
        let widths: [CGFloat] = [83.5, 211, 337.333, 390]
        var checked = 0
        for _ in 0..<25 {
            let reply = LiveReplySamples.scrambled(&random)
            let width = widths.randomElement(using: &random) ?? Self.width
            for shown in LiveReplySamples.prefixes(of: reply, step: 30, using: &random) {
                let key = Self.key(LiveRevealMarkdown.closingInlineSpans(in: shown))
                guard let height = Self.wholeHeight(key, width: width) else { continue }
                checked += 1
                #expect(AgentProseCache.size(key: key, width: width, retention: .transient).height == height,
                        "width \(width): \(shown.debugDescription)")
            }
        }
        #expect(checked > 100)
    }

    @Test(arguments: LiveReplySamples.replies.map(\.name))
    func everyStepDrawsAsTheWholeReply(name: String) throws {
        let reply = try #require(LiveReplySamples.replies.first { $0.name == name }).text
        var random = SeededRandom(seed: 2)
        let prefixes = LiveReplySamples.prefixes(of: reply, step: 9, using: &random)
        let row = TranscriptInFlightRowView()
        for (step, shown) in prefixes.enumerated() {
            // The row gets narrower halfway, as when the device is turned.
            let width: CGFloat = step * 2 < prefixes.count ? Self.width : 320
            try reveal(shown, in: row, width: width)
            try checkDrawing(of: shown, in: row, width: width)
        }
    }

    /// Measures and draws one step the way the chat does.
    private func reveal(_ shown: String, in row: TranscriptInFlightRowView, width: CGFloat) throws {
        let display = TranscriptInFlightDisplay(text: shown, messageID: "reply")
        let height = TranscriptInFlightRowView.height(display, width: width, project: Self.project)
        row.frame = CGRect(x: 0, y: 0, width: width, height: height)
        row.render(display, project: Self.project)
        row.layoutIfNeeded()
    }

    /// Compares the row's segments with views built from the whole text.
    private func checkDrawing(of shown: String, in row: TranscriptInFlightRowView, width: CGFloat) throws {
        let body = try #require(Self.all(row).compactMap { $0 as? AgentTurnBodyView }.first)
        let segments = AgentTurnSegment.split(Self.link(shown))
        // The row draws nothing for a text without a segment.
        guard !segments.isEmpty else { return }
        try #require(body.segmentViews.count == segments.count, "\(shown.debugDescription)")
        let bodyWidth = width - TranscriptRowView.horizontalPadding * 2
        var bottom: CGFloat = 0
        for (view, segment) in zip(body.segmentViews, segments) {
            let frame = view.convert(view.bounds, to: body)
            #expect(frame.minY >= bottom - 0.5, "a segment is drawn over the one above it: \(shown.debugDescription)")
            bottom = frame.maxY
            switch segment {
            case let .prose(prose):
                let live = try #require(view as? SelectableMarkdownTextView)
                let key = Self.key(LiveRevealMarkdown.closingInlineSpans(in: prose))
                let fresh = SelectableMarkdownTextView()
                fresh.setMarkdown(key.markdown, pointSize: key.pointSize, lineSpacing: key.lineSpacing,
                                  blockSpacing: key.blockSpacing, listItemSpacing: key.listItemSpacing)
                #expect(Self.comparable(live).isEqual(to: Self.comparable(fresh)), "\(shown.debugDescription)")
                #expect(live.accessibilityValue == fresh.accessibilityValue)
                #expect(live.chipRanges == fresh.chipRanges && live.documentChipRanges == fresh.documentChipRanges)
                if let height = Self.wholeHeight(key, width: bodyWidth) {
                    #expect(abs(frame.height - height) <= 1, "\(frame.height), whole \(height): \(shown.debugDescription)")
                }
            case let .code(code, language):
                #expect(view is AgentCodeBlockScrollView)
                // The language stands above the code, where the block names one.
                #expect(Self.all(view).compactMap { ($0 as? UILabel)?.text } == [code] + (language.map { [$0] } ?? []))
            case let .mermaid(code):
                #expect(view is AgentCodeBlockScrollView)
                #expect(Self.all(view).compactMap { ($0 as? UILabel)?.text } == [code, "mermaid"])
            case .table:
                #expect(view is AgentTableBlockScrollView)
            case .rule:
                #expect(frame.height <= AgentRuleView.height + 0.5)
            }
        }
        #expect(bottom <= body.bounds.height + 0.5, "the row clips its last segment: \(shown.debugDescription)")
    }

    @Test func finishingAReplyKeepsItsWordsAndTheirLayout() throws {
        let reply = Self.longReply(sections: 4).joined(separator: "\n\n")
        var random = SeededRandom(seed: 3)
        let row = TranscriptInFlightRowView()
        for shown in LiveReplySamples.prefixes(of: reply, step: 40, using: &random) {
            try reveal(shown, in: row, width: Self.width)
        }
        let message = AgentTranscriptMessage(ordinal: 1, role: "assistant", text: reply, blockSummaries: [],
                                             createdAtMs: Int64(Date().timeIntervalSince1970 * 1_000))
        let height = TranscriptRowView.height(entry: .turn(message), width: Self.width)
        #expect(row.bounds.height == height)
        let cell = TranscriptRowCell(frame: CGRect(x: 0, y: 0, width: Self.width, height: height))
        cell.render(entry: .turn(message), onSelectCall: { _ in })
        cell.layoutIfNeeded()
        let live = try #require(Self.all(row).compactMap { $0 as? AgentTurnBodyView }.first)
        let stored = try #require(Self.all(cell).compactMap { $0 as? AgentTurnBodyView }.first)
        #expect(live.segmentViews.count == stored.segmentViews.count && live.segmentViews.count > 8)
        for (new, old) in zip(live.segmentViews, stored.segmentViews) {
            let from = new.convert(new.bounds, to: row), to = old.convert(old.bounds, to: cell)
            #expect(abs(from.minY - to.minY) < 0.5 && abs(from.height - to.height) < 0.5, "\(from) -> \(to)")
            #expect((new as? UITextView)?.text == (old as? UITextView)?.text)
            #expect(new.accessibilityValue == old.accessibilityValue && new.accessibilityLabel == old.accessibilityLabel)
        }
    }

    // MARK: Changes above the last words

    @Test func aChangedTextIsReadFromItsStart() throws {
        let parts = Self.longReply(sections: 3)
        let reply = parts.joined(separator: "\n\n")
        let row = TranscriptInFlightRowView()
        try reveal(reply, in: row, width: Self.width)

        // A corrected word above, a withdrawn end, and another message.
        let corrected = reply.replacingOccurrences(of: "section 0", with: "section nought")
        try #require(corrected != reply)
        for text in [corrected, String(corrected.prefix(200)), reply, "Another **message", "Another **message** goes on"] {
            try reveal(text, in: row, width: Self.width)
            try checkDrawing(of: text, in: row, width: Self.width)
            checkReading(of: [text])
        }

        // Another project's links.
        let other = ProjectInformation(id: "pj-other", repository: .init(host: "github.com", owner: "cortexkit", name: "aft"))
        let source = "Issue 322 is open.\n\nIssue 323 is not.\n\nLast words"
        #expect(LiveReplyReading.linked(source, project: Self.project).contains("cortexkit/occipital/issues/322"))
        #expect(LiveReplyReading.linked(source, project: other)
            == TextReferenceLinks.markdown(source, project: other, tableLinks: false))
    }

    @Test func darkModeReadsTheReplyAgain() throws {
        let reply = Self.longReply(sections: 3).joined(separator: "\n\n")
        let row = TranscriptInFlightRowView()
        row.traitOverrides.userInterfaceStyle = .light
        row.updateTraitsIfNeeded()
        try reveal(reply, in: row, width: Self.width)
        let step = try reads { try reveal(reply + " and", in: row, width: Self.width) }
        #expect(step[.blocks, default: 0] < reply.utf8.count / 3)
        row.traitOverrides.userInterfaceStyle = .dark
        row.updateTraitsIfNeeded()
        let whole = try reads { try reveal(reply + " and more", in: row, width: Self.width) }
        #expect(whole[.references, default: 0] >= reply.utf8.count)
        try checkDrawing(of: reply + " and more", in: row, width: Self.width)
    }

    // MARK: Cost

    /// No step may read more than the block being written and the two above it:
    /// a list stays open until the block after it is finished, and words that
    /// turn out to start a table end the block above. Reading all the shown
    /// words again at each step fails this.
    @Test func aStepReadsOnlyTheTextThatCanStillChange() throws {
        let blocks = Self.longReply(sections: 10)
        let reply = blocks.joined(separator: "\n\n")
        var starts: [Int] = []
        var length = 0
        for block in blocks {
            starts.append(length)
            length += block.utf8.count + 2
        }
        let row = TranscriptInFlightRowView()
        var random = SeededRandom(seed: 4)
        var previous = 0
        var counts: [MarkdownReadMeter.Purpose: [Int]] = [:]
        for shown in LiveReplySamples.prefixes(of: reply, step: 12, using: &random) {
            let read = try reads { try reveal(shown, in: row, width: Self.width) }
            let writing = starts.lastIndex { $0 < previous } ?? 0
            let unfinished = Self.link(String(decoding: shown.utf8.dropFirst(starts[max(0, writing - 2)]), as: UTF8.self))
            for purpose in MarkdownReadMeter.Purpose.allCases {
                let count = read[purpose, default: 0]
                counts[purpose, default: []].append(count)
                // Twice, because a step that finishes a block can read it once
                // to learn that and once more to draw what follows.
                #expect(count <= unfinished.utf8.count * 2,
                        "\(purpose) read \(count) of \(shown.utf8.count) bytes, but only \(unfinished.utf8.count) can still change")
            }
            previous = shown.utf8.count
        }
        let longest = blocks.map { Self.link($0).utf8.count }.max() ?? 0
        try #require(longest * 10 < reply.utf8.count, "the reply is too short to tell its length from a block's")
        for (purpose, counts) in counts {
            #expect(counts.contains { $0 > 0 }, "\(purpose) never reported a read, so its count means nothing")
            let median = counts.sorted()[counts.count / 2]
            print("LIVE_STEP_READS \(purpose) steps=\(counts.count) reply=\(reply.utf8.count) median=\(median) worst=\(counts.max() ?? 0)")
            #expect(median <= longest, "\(purpose) usually reads more than one block: \(median)")
        }
    }

    /// UIKit limits a text view's container to the view's height. Each time a
    /// live row got a line taller, that laid the whole reply out again, twice.
    @Test func aTallerRowKeepsTheLayoutOfItsText() throws {
        let paragraph = String(repeating: "The harbour opens at six and the pilots guide every ship. ", count: 4)
        let row = TranscriptInFlightRowView()
        var shown = paragraph + "\n\n" + paragraph
        try reveal(shown, in: row, width: Self.width)
        let text = try #require(Self.all(row).compactMap { $0 as? SelectableMarkdownTextView }.first { !$0.text.isEmpty })
        let start = row.bounds.height
        let before = text.textContainer.size
        var sizes: [CGSize] = []
        let watch = text.textContainer.observe(\.size, options: .old) { _, change in
            let size = change.oldValue
            MainActor.assumeIsolated { if let size { sizes.append(size) } }
        }
        defer { watch.invalidate() }
        for _ in 0..<12 {
            shown += "more words come in here "
            try reveal(shown, in: row, width: Self.width)
        }
        try #require(row.bounds.height > start + 20)
        #expect(sizes.allSatisfy { $0 == before } && text.textContainer.size == before, "the text's container was resized: \(sizes)")
    }

    // MARK: Helpers

    /// What each reader read while `work` ran.
    private func reads(_ work: () throws -> Void) rethrows -> [MarkdownReadMeter.Purpose: Int] {
        let meter = MarkdownReadMeter()
        try MarkdownReadMeter.$current.withValue(meter) { try work() }
        return meter.take()
    }

    /// Blocks of every common kind, each section's words its own.
    private static func longReply(sections: Int) -> [String] {
        (0..<sections).flatMap { index in
            [
                "## Step \(index)",
                "The **harbour** opens in section \(index), and the pilots guide each ship past the `wall_\(index)`, see cortexkit/aft#1\(index).",
                "Then the *tide* turns for the \(index)th time, and everyone who came to watch the boats goes home before dark.",
                "- High water at 1\(index):40\n- Low water at 2\(index):55, with **light** wind",
                "The readings of day \(index) are in the file, and the program that writes them is short.",
                "```swift\nlet tide = 4.\(index)\n\nprint(tide)\n```",
                "| Time | Level |\n| --- | --- |\n| 12:4\(index) | **4.1** m |",
                "That ends section \(index), and nobody waited long.",
            ]
        }
    }

    private static func link(_ text: String) -> String {
        TextReferenceLinks.markdown(text, project: project, tableLinks: false)
    }

    private static func key(_ markdown: String) -> AgentProseCache.StringKey {
        AgentProseCache.StringKey(
            markdown: markdown, pointSize: AgentTurnBodyView.defaultProsePointSize, lineSpacing: ReplySpacing.line,
            blockSpacing: ReplySpacing.block, listItemSpacing: ReplySpacing.listItem)
    }

    private static func whole(_ key: AgentProseCache.StringKey) -> NSAttributedString {
        MarkdownAttributedText.make(from: key.markdown, pointSize: key.pointSize, lineSpacing: key.lineSpacing,
                                    blockSpacing: key.blockSpacing, listItemSpacing: key.listItemSpacing)
    }

    /// The height a text view gives the whole text, or nil when its last line
    /// has no words: UIKit measures that line by what the view held before.
    private static func wholeHeight(_ key: AgentProseCache.StringKey, width: CGFloat) -> CGFloat? {
        let text = whole(key)
        guard let last = text.string.last(where: { $0 != " " && $0 != "\t" }), last != "\n" else { return nil }
        let view = SelectableMarkdownTextView()
        view.attributedText = text
        return ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    /// The text a view shows, without the note UIKit keeps of the font it
    /// replaced for a character that font lacks. It depends on the order in
    /// which the text came, and nothing draws it.
    private static func comparable(_ view: UITextView) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        text.removeAttribute(NSAttributedString.Key("NSOriginalFont"), range: NSRange(location: 0, length: text.length))
        return text
    }

    private static func all(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(all) }
}

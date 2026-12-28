import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Rows hand the call and fold lines they drop to a shared pool, and a row
/// that needs a line takes one from it before making a new one.
@MainActor
@Suite(.serialized)
struct ChatLineViewPoolTests {
    private func render(_ entry: AlfonChatEntry, in row: TranscriptRowView) {
        row.render(entry: entry, onSelectCall: { _ in })
        row.layoutIfNeeded()
    }

    private func lines<Line: UIView>(_ kind: Line.Type, in view: UIView) -> [Line] {
        view.subviews.flatMap { [$0 as? Line].compactMap { $0 } + lines(kind, in: $0) }
    }

    @Test func aDroppedCallLineShowsTheNextRowThatNeedsOne() throws {
        ChatLineViewPool.removeAll()
        defer { ChatLineViewPool.removeAll() }
        let first = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 402, height: 40))
        let second = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 402, height: 40))
        render(.fold(ChatFoldLine(id: "a", style: .call, title: "Read a.swift")), in: first)
        let line = try #require(lines(ChatCallLineView.self, in: first).first)

        let message = AgentTranscriptMessage(ordinal: 1, role: "user", text: "Check the file.", blockSummaries: [])
        render(.turn(message), in: first)
        #expect(lines(ChatCallLineView.self, in: first).isEmpty)
        #expect(ChatLineViewPool.count(of: ChatCallLineView.self) == 1)

        render(.fold(ChatFoldLine(id: "b", style: .call, title: "Read b.swift")), in: second)
        let reused = try #require(lines(ChatCallLineView.self, in: second).first)
        #expect(reused === line)
        #expect(ChatLineViewPool.count(of: ChatCallLineView.self) == 0)
        #expect(lines(UILabel.self, in: reused).contains { $0.text == "Read b.swift" })
        #expect(!lines(UILabel.self, in: reused).contains { $0.text == "Read a.swift" })
    }

    @Test func thePoolKeepsOnlyItsLimitAndOnlyDetachedLines() {
        ChatLineViewPool.removeAll()
        defer { ChatLineViewPool.removeAll() }
        let row = ChatFoldLine(id: "", style: .reasoning, title: "")
        let attached = ChatFoldLineView(row) {}
        let holder = UIView()
        holder.addSubview(attached)
        ChatLineViewPool.recycle(attached)
        #expect(ChatLineViewPool.count(of: ChatFoldLineView.self) == 0)
        withExtendedLifetime(holder) {}

        for _ in 0..<(ChatLineViewPool.limit + 3) { ChatLineViewPool.recycle(ChatFoldLineView(row) {}) }
        #expect(ChatLineViewPool.count(of: ChatFoldLineView.self) == ChatLineViewPool.limit)
        #expect(ChatLineViewPool.take(ChatCallLineView.self) == nil)
    }

    @Test func linesMadeAheadFillAScreenOfCallsAndAFewFoldsThenStop() throws {
        ChatLineViewPool.removeAll()
        defer { ChatLineViewPool.removeAll() }
        var steps = 0
        while ChatLineViewPool.makeLineAhead() { steps += 1 }
        #expect(steps == ChatLineViewPool.warmCalls)
        #expect(ChatLineViewPool.count(of: ChatCallLineView.self) == ChatLineViewPool.warmCalls)
        #expect(ChatLineViewPool.count(of: ChatFoldLineView.self) == ChatLineViewPool.warmFolds)

        // A row takes a line made ahead and shows its own call in it.
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 402, height: 40))
        render(.fold(ChatFoldLine(id: "a", style: .call, title: "Read a.swift")), in: row)
        let line = try #require(lines(ChatCallLineView.self, in: row).first)
        #expect(lines(UILabel.self, in: line).contains { $0.text == "Read a.swift" })
        #expect(ChatLineViewPool.count(of: ChatCallLineView.self) == ChatLineViewPool.warmCalls - 1)
        #expect(ChatLineViewPool.makeLineAhead())
        #expect(!ChatLineViewPool.makeLineAhead())
    }
}

/// Message bubbles and reply text views are made ahead while the screen is
/// idle, and a row draws its message in one of them before making a new one.
@MainActor
@Suite(.serialized)
struct ChatRowViewPoolTests {
    private func row(for entry: AlfonChatEntry) -> TranscriptRowView {
        let width: CGFloat = 402
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width,
                                                  height: TranscriptRowView.height(entry: entry, width: width)))
        row.render(entry: entry) { _ in }
        row.layoutIfNeeded()
        return row
    }

    private func textViews<View: UIView>(_ kind: View.Type, in view: UIView) -> [View] {
        view.subviews.flatMap { [$0 as? View].compactMap { $0 } + textViews(kind, in: $0) }
    }

    @Test func aMessageRowDrawsItsWordsInABubbleMadeAhead() throws {
        ChatRowViewPool.removeAll()
        defer { ChatRowViewPool.removeAll() }
        ChatRowViewPool.makeAhead()
        #expect(ChatRowViewPool.counts.bubbles == 1)

        let message = AgentTranscriptMessage(
            ordinal: 1, role: "user", messageID: "msg_1", text: "Is the build out?", blockSummaries: [])
        let drawn = row(for: .turn(message))
        let bubble = try #require(drawn.sendMorphBubble, "the row draws no bubble")
        #expect(ChatRowViewPool.counts.bubbles == 0)
        #expect(bubble.text == "Is the build out?")
    }

    @Test func aReplyRowDrawsItsWordsInATextViewMadeAhead() throws {
        ChatRowViewPool.removeAll()
        defer { ChatRowViewPool.removeAll() }
        // A bubble comes first, then a text view.
        ChatRowViewPool.makeAhead()
        ChatRowViewPool.makeAhead()
        #expect(ChatRowViewPool.counts.proses == 1)

        let reply = AgentTranscriptMessage(
            ordinal: 2, role: "assistant", messageID: "msg_2", text: "The build is out.", blockSummaries: [])
        let drawn = row(for: .turn(reply))
        let prose = try #require(textViews(SelectableMarkdownTextView.self, in: drawn).first, "the row draws no reply")
        #expect(ChatRowViewPool.counts.proses == 0)
        #expect(prose.attributedText.string == "The build is out.")
    }

    @Test func makingAheadStopsAtTheTargetsAndAnEmptyPoolStillGivesAView() {
        ChatRowViewPool.removeAll()
        defer { ChatRowViewPool.removeAll() }
        let first = ChatRowViewPool.bubble()
        #expect(first.superview == nil)
        for _ in 0..<(ChatRowViewPool.bubbleTarget + ChatRowViewPool.proseTarget + 2) {
            ChatRowViewPool.makeAhead()
        }
        #expect(ChatRowViewPool.isFull)
        #expect(ChatRowViewPool.counts.bubbles == ChatRowViewPool.bubbleTarget)
        #expect(ChatRowViewPool.counts.proses == ChatRowViewPool.proseTarget)
    }
}

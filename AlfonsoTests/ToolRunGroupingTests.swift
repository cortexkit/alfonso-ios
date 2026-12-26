import Foundation
import Testing
@testable import Alfonso

/// Calls that follow each other stand together in one block of work.
@MainActor
struct ToolRunGroupingTests {

    @Test func consecutiveToolTurnsBecomeOneEntry() {
        let parts = parts([
            message(1, text: "Looking into it."), toolMessage(2, "bash"), toolMessage(3, "read"),
            toolMessage(4, "grep"), message(5, text: "Here is what I found."),
        ])
        #expect(parts.count == 3, "expected prose, one call block, then prose")
        guard parts.indices.contains(1), case .block(let run) = parts[1] else {
            Issue.record("the middle entry is not a call block")
            return
        }
        #expect(run.entries.count == 3)
    }

    /// A turn that says something keeps its own entry even if it also ran a tool.
    ///
    /// Its words are the reason it is on screen, so it must not be folded into a run
    /// of activity where they would not be rendered.
    @Test func aTurnWithProseIsNeverFoldedIntoARun() {
        let parts = parts([
            toolMessage(1, "bash"), message(2, text: "Checking the log."), toolMessage(3, "read"),
        ])
        #expect(parts.count == 3, "a speaking turn was merged into a call block")
        guard parts.indices.contains(1), case let .item(row) = parts[1],
              case let .message(_, _, turn) = row.item else {
            Issue.record("the turn carrying prose became part of the call block")
            return
        }
        #expect(turn.text == "Checking the log.")
    }

    @Test func aSingleToolTurnDrawsOneCallRow() {
        let entries = ChatTranscriptFixture.foldedRows(
            of: [message(1, text: "One thing."), toolMessage(2, "bash")])
        #expect(entries.filter { $0.replyTurn?.text == "One thing." }.count == 1)
        #expect(entries.compactMap(call).map(\.name) == ["bash"])
    }

    /// Grouping does not drop or reorder anything.
    ///
    /// Asserted over the whole timeline rather than the run, because the failure
    /// worth catching is a turn vanishing at a boundary between a run and prose.
    @Test func groupingPreservesEveryTurnInOrder() {
        let turns = [
            toolMessage(1, "a"), toolMessage(2, "b"),
            message(3, text: "middle"),
            toolMessage(4, "c"), toolMessage(5, "d"), toolMessage(6, "e"),
        ]

        let entries = ChatTranscriptFixture.foldedRows(of: turns)
        let seen = entries.compactMap { $0.replyTurn?.text ?? call($0)?.name }
        #expect(seen == ["a", "b", "middle", "c", "d", "e"], "grouping lost or reordered turns: \(seen)")
    }

    @Test func callsKeepDistinctTapTargetsAcrossTheBlock() {
        let input = [
            toolMessage(1, "bash", callArguments: #"{"command":"first"}"#),
            toolMessage(2, "read", callArguments: #"{"filePath":"second"}"#),
            toolMessage(3, "grep", callArguments: #"{"pattern":"third"}"#),
        ]
        let drawn = ChatTranscriptFixture.foldedRows(of: input).filter { call($0) != nil }
        #expect(drawn.count == 3)
        #expect(Set(drawn.map(\.id)).count == 3)
        #expect(drawn.compactMap(call).map(\.argumentsJSON) == input.flatMap(\.toolCalls).map(\.argumentsJSON))
    }

    /// Words of which nothing has come yet draw no row, so they don't part the
    /// calls around them.
    @Test func wordsThatHaveNotComeYetDoNotSplitAToolRun() {
        let samples: [ChatListSample] = [
            .call("bash", message: 1), .thinking("", message: 2, writing: true),
            .passage("", message: 3, writing: true), .call("read", message: 4), .call("edit", message: 5),
        ]
        let parts = parts(samples.compactMap { ChatListEntry($0.raw) })
        #expect(parts.count == 1, "an invisible turn split one stretch of work")
        if case .block(let run)? = parts.first {
            #expect(run.entries.count == 3, "a tool call was dropped rather than grouped")
        } else {
            Issue.record("expected one call block")
        }
    }

    @Test func reasoningSplitsAToolRunOnlyWhenItIsShown() {
        let reasoning = AgentTranscriptMessage(
            ordinal: 2, role: "assistant", text: "", blockSummaries: [],
            reasoning: ["The command output points to the cache boundary."])
        let turns = [toolMessage(1, "bash"), reasoning, toolMessage(3, "read")]
        var shown = ChatTranscriptFixture.everything
        for key in Array(shown.kinds.keys) where key != "thinking" { shown.kinds[key]?.group = false }
        var hidden = shown
        hidden.kinds["thinking"]?.show = false
        let hiddenParts = parts(turns, values: hidden)
        #expect(hiddenParts.count == 1, "hidden reasoning split one call block")
        guard case .block(let block)? = hiddenParts.first else {
            Issue.record("hidden reasoning did not leave one block")
            return
        }
        #expect(block.entries.compactMap { row -> String? in
            if case .call(let call) = row.item { return call.source.name }
            return nil
        } == ["bash", "read"])
        let shownParts = parts(turns, values: shown)
        #expect(shownParts.count == 3, "visible reasoning did not split the call block")
        guard shownParts.indices.contains(1), case .block(let middle) = shownParts[1],
              case .reasoning(_, let words, _)? = middle.entries.first?.item else {
            Issue.record("visible reasoning did not keep its middle row")
            return
        }
        #expect([words] == reasoning.reasoning)
    }

    // MARK: Fixtures

    private func message(_ ordinal: Int64, text: String) -> AgentTranscriptMessage {
        AgentTranscriptMessage(ordinal: ordinal, role: "assistant", text: text, blockSummaries: [])
    }

    private func toolMessage(
        _ ordinal: Int64, _ tool: String, callArguments: String = "{}"
    ) -> AgentTranscriptMessage {
        AgentTranscriptMessage(
            ordinal: ordinal, role: "assistant", text: "", blockSummaries: [tool],
            toolCalls: [AgentToolCall(
                name: tool, argumentsJSON: callArguments,
                argumentsTruncated: false, outputBytes: nil, index: 0)])
    }

    private func parts(_ turns: [AgentTranscriptMessage],
                       values: ChatLevelsTable.Values = ChatTranscriptFixture.everything) -> [ChatFold.Part] {
        parts(ChatTranscriptFixture.entries(of: turns), values: values)
    }

    private func parts(_ entries: [ChatListEntry],
                       values: ChatLevelsTable.Values = ChatTranscriptFixture.everything) -> [ChatFold.Part] {
        var fold = ChatFold(values: values, table: ChatLevelWiring.fixtureTable)
        fold.append(ChatListRows.pieces(entries).map(\.item), live: false)
        return fold.rows.flatMap { row -> [ChatFold.Part] in
            switch row {
            case .item(let item): [.item(item)]
            case .block(let block): [.block(block)]
            case .stretch(let stretch): stretch.parts
            case .now: []
            }
        }
    }

    private func call(_ entry: AlfonChatEntry) -> AgentToolCall? {
        if case .fold(let row) = entry { return row.call }
        return nil
    }
}

/// The chip's tap is a plain control action, not a navigation link.
struct ToolChipGestureTests {

    /// A tool chip opens its call through a control's target and action.
    ///
    /// A navigation link installs its own long-press handling and never
    /// forwards the gesture, so a press-and-hold on or inside one silently does
    /// nothing — the hold appears broken while the tap still works. A UIControl
    /// cannot be wrapped in one: the tap is an action the chip attaches, and the
    /// chip without a call stays a plain label rather than inviting a tap that
    /// opens nothing.
    ///
    /// Scanned because gestures live in a view body no unit test can evaluate.
    @Test func theChipIsNotWrappedInANavigationLink() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Chat/ToolChipFlowView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing")

        #expect(!source.contains("NavigationLink"), """
            the chip is inside a navigation link, which swallows the long press
            """)
        #expect(source.contains("addTarget(target, action: action, for: .touchUpInside)"), """
            the chip is no longer tappable
            """)
        #expect(source.contains("final class ToolChipView: UIControl"), """
            the chip is not a plain control, so its tap can be hijacked by a \
            wrapping container
            """)
    }
}

/// The send path consults the capability, not only the picker.
struct SendTimeRevalidationFenceTests {

    /// Sending re-checks staged files against the session's current answer.
    ///
    /// The rule itself is unit-tested, but nothing proved the SEND path consults it:
    /// the picker's check runs when a file is chosen, and a capability that changes
    /// afterwards would never be seen. Deleting the send-time check leaves every
    /// other test in the suite green.
    ///
    /// Scanned because the send path's guard sits inside a view method no unit test
    /// can drive without a daemon.
    @Test func theSendPathRevalidatesStagedAttachments() throws {
        let source = try AlfonChatSource.read()
        try #require(!source.isEmpty, "scanned nothing")

        #expect(source.contains("staged: sending.filter { $0.id != attachment.id }, limits: self.composerAttachmentLimits)"), """
            the send path does not re-check staged files against the session's current \
            capability, so a session that stops accepting files mid-compose sends a \
            message the daemon refuses whole
            """)
    }
}

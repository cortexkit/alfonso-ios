import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct TranscriptContentFilterTests {
    @Test func hidingNoticesHidesPeerToolChipsButKeepsOtherTools() {
        let names = ["peer_send", "ask", "bash"]
        let turn = AgentTranscriptMessage(
            ordinal: 1, role: "assistant", text: "", blockSummaries: names,
            toolCalls: names.enumerated().map { index, name in
                AgentToolCall(name: name, argumentsJSON: "{}", argumentsTruncated: false,
                              outputBytes: nil, index: index)
            })
        var hidden = ChatTranscriptFixture.everything
        hidden.kinds["sent"]?.show = false
        let shown = ChatTranscriptFixture.calls(in: ChatTranscriptFixture.foldedRows(of: [turn], values: hidden))
        #expect(shown.map(\.name) == ["ask", "bash"])
        #expect(shown == Array(turn.toolCalls.dropFirst()))
        #expect(ChatTranscriptFixture.calls(in: ChatTranscriptFixture.foldedRows(of: [turn])) == turn.toolCalls)
    }

    private let userWords = "Reader words.\n<system-reminder>machine context</system-reminder>"
    private let thinkingWords = "Internal reasoning."
    private let replyWords = "Assistant prose."

    /// One person message and one step that thinks, calls a tool and then answers.
    private func samples() -> [ChatListSample] {
        [
            .person(userWords, message: 1, id: "reader-1"),
            .thinking(thinkingWords, message: 2, part: 0),
            .call("bash", message: 2, part: 1, input: ["command": "ls"]),
            .passage(replyWords, message: 2, part: 2),
        ]
    }

    private func folded(_ values: ChatLevelsTable.Values) -> [AlfonChatEntry] {
        ChatTranscriptFixture.foldedRows(of: ChatListSample.read(samples()), values: values)
    }

    private func replyTurns(_ values: ChatLevelsTable.Values) -> [AgentTranscriptMessage] {
        folded(values).compactMap(\.replyTurn)
    }

    private func reasoning(in rows: [AlfonChatEntry]) -> [String] {
        rows.flatMap { entry -> [String] in
            if case .fold(let row) = entry, row.style == .reasoning { return [row.title] }
            return []
        }
    }

    @Test func toolCallsToggleRemovesOnlyToolActivity() throws {
        var selection = ChatTranscriptFixture.everything
        ChatTranscriptFixture.setCalls(false, in: &selection)

        let turns = replyTurns(selection)
        try #require(turns.count == 2)
        #expect(turns[0].text == userWords)
        #expect(turns[1].text == replyWords)
        #expect(ChatTranscriptFixture.calls(in: folded(selection)).isEmpty)
        #expect(ChatTranscriptFixture.calls(in: folded(ChatTranscriptFixture.everything)).map(\.name) == ["bash"])
    }

    /// Hiding arrivals leaves the person's message with tag words visible, and
    /// leaves the reply's thought and calls to their own switches.
    @Test func hidingArrivalsKeepsUnframedReaderWordsAndReplyParts() {
        var selection = ChatTranscriptFixture.everything
        selection.kinds["arrivals"]?.show = false

        #expect(replyTurns(selection).map(\.text) == [userWords, replyWords])
        #expect(reasoning(in: folded(selection)) == [thinkingWords])
        #expect(ChatTranscriptFixture.calls(in: folded(selection)).map(\.name) == ["bash"])
    }

    @Test func reasoningRendersWhenThinkingIsShown() {
        #expect(reasoning(in: folded(ChatTranscriptFixture.everything)) == [thinkingWords])
        #expect(replyTurns(ChatTranscriptFixture.everything).map(\.text) == [userWords, replyWords])
    }

    @Test func aReasoningOnlyEntryShowsOnlyWhenThinkingIsOn() {
        let thinking = "Internal reasoning that stays out of the messages-only level."
        let entries = ChatListSample.read([.thinking(thinking, message: 1)])

        #expect(ChatTranscriptFixture.foldedRows(of: entries, values: ChatTranscriptFixture.messagesOnly).isEmpty)
        let withThinking = ChatTranscriptFixture.values(calls: false, arrivals: false)
        #expect(reasoning(in: ChatTranscriptFixture.foldedRows(of: entries, values: withThinking)) == [thinking])
    }

    /// Reader-authored words and the outward reply stand at every combination
    /// of thinking, calls and arrivals.
    @Test func everyContentToggleCombinationKeepsThePersonAndTheReply() throws {
        for mask in 0..<8 {
            let thinking = mask & 1 != 0
            let calls = mask & 2 != 0
            let arrivals = mask & 4 != 0
            let selection = ChatTranscriptFixture.values(thinking: thinking, calls: calls, arrivals: arrivals)
            let rows = folded(selection)
            let turns = rows.compactMap(\.replyTurn)
            #expect(turns.map(\.text) == [userWords, replyWords], "words lost for preference mask \(mask)")
            #expect(reasoning(in: rows) == (thinking ? [thinkingWords] : []))
            #expect(ChatTranscriptFixture.calls(in: rows).map(\.name) == (calls ? ["bash"] : []))
        }
    }

    /// A message with a reminder tag inside it is the person's own message,
    /// not an arrival to hide with the work.
    @Test func unframedUserTextIsNotTreatedAsAnArrival() throws {
        let text = "<system-reminder>machine only</system-reminder>"
        let turn = AgentTranscriptMessage(ordinal: 7, role: "user", text: text, blockSummaries: [])

        let plain = ChatTranscriptFixture.foldedRows(of: [turn], values: ChatTranscriptFixture.messagesOnly)
        #expect(plain.count == 1)
        #expect(plain.first?.replyTurn?.text == text)

        let all = ChatTranscriptFixture.foldedRows(of: [turn], values: ChatTranscriptFixture.everything)
        guard case .turn(let visible)? = all.first else {
            Issue.record("with system messages shown, the message did not render as a turn")
            return
        }
        #expect(visible.text == text)
    }

    /// A message with no words keeps its row: it never had words to remove.
    @Test func aTurnThatArrivedWithoutTextKeepsItsRow() {
        let turn = AgentTranscriptMessage(ordinal: 8, role: "user", text: "", blockSummaries: [])
        let rows = ChatTranscriptFixture.foldedRows(of: [turn], values: ChatTranscriptFixture.messagesOnly)
        #expect(rows.count == 1)
    }

    @Test func aCallOnlyEntryDisappearsWhenToolsAreHidden() {
        let entries = ChatListSample.read([.call("read", message: 9, input: ["path": "Sources/App.swift"])])
        #expect(ChatTranscriptFixture.foldedRows(of: entries, values: ChatTranscriptFixture.messagesOnly).isEmpty)
        #expect(ChatTranscriptFixture.foldedRows(
            of: entries, values: ChatTranscriptFixture.values(calls: false)).isEmpty)
    }

    @Test func anAssistantReplySurvivesWhenOnlyToolsAreHidden() {
        #expect(replyTurns(ChatTranscriptFixture.messagesOnly).map(\.text) == [userWords, replyWords])
        #expect(ChatTranscriptFixture.calls(in: folded(ChatTranscriptFixture.messagesOnly)).isEmpty)
    }

    @Test func ordinaryAngleBracketsAreNotTreatedAsInjectedContext() {
        let text = "Use <T> for the generic parameter, and a < b for comparison."
        #expect(TranscriptInjectedBlockFilter.unwrapNotice(text) == text)
    }

    /// A reader asking about a tag keeps every word they wrote. An unclosed
    /// opener is text, not the start of a block to delete to the end.
    @Test func anUnclosedInjectedOpenerKeepsTheRestOfTheMessage() {
        let text = "why does <system-reminder> show up in the logs? also, can you check the build"
        #expect(TranscriptInjectedBlockFilter.unwrapNotice(text) == text)
    }

    /// A message that only asks about the tag is a message, not hidden content.
    @Test func aTurnThatOnlyMentionsATagIsNotHidden() throws {
        let turn = AgentTranscriptMessage(
            ordinal: 11, role: "user", text: "<system-reminder>?", blockSummaries: [])
        let rows = ChatTranscriptFixture.foldedRows(of: [turn], values: ChatTranscriptFixture.messagesOnly)
        guard case .turn(let shown)? = rows.first else {
            Issue.record("the person message did not render as a turn")
            return
        }
        #expect(shown.text == "<system-reminder>?")
    }

    /// A tag whose name only starts with an injected tag's name is a different
    /// tag, and stays visible.
    @Test func longerTagNamesAreNotInjectedBlocks() {
        // Each longer name is followed by the shorter tag's closer, so a filter
        // that matched the name as a prefix would find a span here to delete.
        let text = """
            the <system-reminders> tag, not </system-reminder>, is the noisy one; \
            <system-warning-foo> also ends in </system-warning>
            """
        #expect(TranscriptInjectedBlockFilter.unwrapNotice(text) == text)
    }

    /// An unclosed mention of a tag keeps its text, and a balanced block after
    /// it is left outside the text this notice unwraps.
    @Test func anUnclosedMentionStopsWholeBlockUnwrapping() {
        let text = """
            asks about <system-reminder> here
            <system-reminder kind="note">machine context</system-reminder>
            """
        #expect(TranscriptInjectedBlockFilter.unwrapNotice(text) == text)
    }

    /// The fold keeps each call's key, schema pin and index. At the messages
    /// level ordinary calls are hidden and an ask still shows.
    @Test func theFoldKeepsCallKeysAndMessagesLevelKeepsServedAsks() {
        let cases = [
            ("peer_send", "future"),
            ("custom", "peer"),
            ("peer_send", "family"),
            ("custom", "noted"),
            ("peer_send", "plain"),
            ("custom", "ask"),
            ("ask", nil),
            ("bash", nil),
        ]
        let calls = cases.enumerated().map { index, item in
            var call = AgentToolCall(name: item.0, argumentsJSON: "{}", argumentsTruncated: false,
                                     outputBytes: nil, index: index)
            call.schemaPin = item.1
            if item.0 == "ask" {
                call.argumentsJSON = #"{"action":"create","question":"Continue?"}"#
            }
            call.callKey = "\(item.0)-\(item.1 ?? "fallback")"
            return call
        }
        let turn = AgentTranscriptMessage(ordinal: 20, role: "assistant", text: "",
                                          blockSummaries: cases.map(\.0), toolCalls: calls)
        var hidden = ChatTranscriptFixture.everything
        hidden.kinds["sent"]?.show = false
        let withoutSent = ChatTranscriptFixture.calls(in: ChatTranscriptFixture.foldedRows(of: [turn], values: hidden))
        #expect(withoutSent == calls.filter { $0.name != "peer_send" })
        #expect(ChatTranscriptFixture.calls(in: ChatTranscriptFixture.foldedRows(of: [turn])) == calls)

        let messagesLevel = ChatTranscriptFixture.calls(
            in: ChatTranscriptFixture.foldedRows(of: [turn], values: ChatTranscriptFixture.messagesOnly))
        #expect(messagesLevel.map(\.callKey) == ["ask-fallback"])
        #expect(messagesLevel.map(\.name) == ["ask"])
        #expect(messagesLevel.map(\.index) == [6])
    }
}

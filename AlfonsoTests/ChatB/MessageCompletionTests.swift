import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A message that was never finished is distinguishable from one that was.
struct MessageCompletionTests {


    /// A message the reader sent is never called unfinished.
    ///
    /// The harness stamps completion when it finishes GENERATING, so a message it did
    /// not generate never carries one: of 81,468 user messages in a live store, zero
    /// are stamped. Judging them by the same rule marks every message the reader has
    /// ever sent as a reply that stopped early.
    ///
    /// Missing from the original tests because every one of them used an assistant
    /// role — the rule was correct for the messages it was tested against, and wrong
    /// for half the conversation.
    @Test func aUserMessageIsNeverCalledUnfinished() throws {
        let now = Date()
        let page = AgentTranscriptDecoder.decode([
            "messages": [
                ["ordinal": 1, "role": "user", "text": "Can you look at this again",
                 "createdAtMs": Int64(now.timeIntervalSince1970 * 1000) - 7_200_000],
            ],
        ])

        let message = try #require(page.messages.first)
        #expect(message.isFromUser)
        #expect(!message.isAbandoned(now: now), """
            a message the reader sent was marked as a reply that stopped early — user \
            turns never carry a completion stamp, so this fires on all of them
            """)
    }

    /// A missing completion timestamp means the message is incomplete.
    @Test func aMissingCompletionIsIncomplete() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [
                ["ordinal": 1, "role": "assistant", "text": "Half a sen",
                 "createdAtMs": 1_000],
            ],
        ])

        #expect(page.messages.first?.completion == .incomplete)
    }

    /// A completion timestamp is read through.
    @Test func aCompletedMessageCarriesItsTime() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [
                ["ordinal": 1, "role": "assistant", "text": "Done.",
                 "createdAtMs": 1_000, "completedAtMs": 4_000],
            ],
        ])

        #expect(page.messages.first?.completion == .completed(atMs: 4_000))
    }

    /// An unfinished message that is still recent is NOT called abandoned.
    ///
    /// A message being written right now has no completion time, and marking it
    /// truncated would make the reader distrust text that is about to finish. The
    /// asymmetry is deliberate: being slow to mark a dead message costs nothing,
    /// where mislabelling a live one is visible and wrong.
    @Test func aRecentIncompleteMessageIsStillBeingWritten() throws {
        let now = Date()
        let page = AgentTranscriptDecoder.decode([
            "messages": [
                ["ordinal": 1, "role": "assistant", "text": "Still writ",
                 "createdAtMs": Int64(now.timeIntervalSince1970 * 1000) - 5_000],
            ],
        ])

        let message = try #require(page.messages.first)
        #expect(message.completion == .incomplete)
        #expect(!message.isAbandoned(now: now), "a message five seconds old was called abandoned")
    }

    /// An unfinished message old enough to be dead IS called abandoned.
    @Test func anOldIncompleteMessageIsAbandoned() throws {
        let now = Date()
        let page = AgentTranscriptDecoder.decode([
            "messages": [
                ["ordinal": 1, "role": "assistant", "text": "Died mid-sen",
                 "createdAtMs": Int64(now.timeIntervalSince1970 * 1000) - 7_200_000],
            ],
        ])

        #expect(page.messages.first?.isAbandoned(now: now) == true)
    }

    /// An incomplete message with no creation time is not called abandoned.
    ///
    /// Age is the only thing separating "still arriving" from "dead", so without a
    /// creation time there is nothing to judge. Guessing would mark a live message
    /// truncated on a harness that records no times at all.
    @Test func anIncompleteMessageWithoutATimeIsNotJudged() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [["ordinal": 1, "role": "assistant", "text": "No time"]],
        ])

        let message = try #require(page.messages.first)
        #expect(message.completion == .incomplete)
        #expect(!message.isAbandoned())
    }

    /// A row saying its harness keeps no finish fact is never called
    /// unfinished, whatever the value says, so a value a later reader adds can't
    /// put a false warning on a finished reply.
    @Test func anUnknownCompletionIsNotJudged() throws {
        let now = Date()
        let old = Int64(now.timeIntervalSince1970 * 1000) - 7_200_000
        let page = AgentTranscriptDecoder.decode([
            "messages": [
                ["ordinal": 1, "role": "assistant", "text": "Done.", "createdAtMs": old,
                 "completion": "unknown"],
                ["ordinal": 2, "role": "assistant", "text": "Done too.", "createdAtMs": old,
                 "completion": "some-later-value"],
                ["ordinal": 3, "role": "assistant", "text": "Done.", "createdAtMs": old,
                 "completion": "unknown", "completedAtMs": old + 900],
            ],
        ])

        #expect(page.messages.map(\.completion) == [.unknown, .unknown, .completed(atMs: old + 900)])
        #expect(page.messages.allSatisfy { !$0.isAbandoned(now: now) })
    }

    /// The conversation view actually asks whether a message was abandoned.
    ///
    /// Scanned because the check lives in a view body no unit test can evaluate, and
    /// the tests above all call `isAbandoned` directly — so they pass in full whether
    /// or not anything on screen consults it. Without this, the model could be
    /// correct, tested, and still invisible.
    /// The scan now also checks `replyError` so recorded failures stay wired to the view.
    @Test func theConversationViewRendersAnAbandonedMessage() throws {
        let source = try AlfonChatSource.read()
        try #require(!source.isEmpty, "scanned nothing")

        #expect(source.contains("message.replyError"))
        #expect(source.contains("message.isAbandoned()"))
    }

}

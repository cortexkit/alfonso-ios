import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the app makes of the messages in a `session.transcript_page` reply. A
/// withheld tool output is a marked value and never a missing one, so that a
/// reader can tell it from a tool that returned nothing.
struct AgentTranscriptDecoderTests {

    /// The ordinary case: messages decode with their role, prose and summaries.
    @Test func aPageOfMessagesDecodes() {
        let page = AgentTranscriptDecoder.decode([
            "messages": [
                ["ordinal": 41, "role": "user", "text": "ship it"],
                ["ordinal": 42, "role": "assistant", "text": "shipped",
                 "blockSummaries": ["read AlfonChatView.swift"]],
            ],
            "nextBeforeOrdinal": 41,
        ])

        #expect(page.messages.count == 2)
        #expect(page.messages[0].isFromUser, "the user's own turn must survive the decode")
        #expect(page.messages[1].blockSummaries == ["read AlfonChatView.swift"])
        #expect(page.nextBeforeOrdinal == 41)
    }

    @Test func reasoningPartsDecodeSeparatelyFromAssistantProse() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 43, "role": "assistant", "text": "Outward answer.",
                "parts": [
                    ["type": "reasoning", "text": "First internal step."],
                    ["type": "reasoning", "text": "Second internal step."],
                ],
            ]],
        ])
        let message = try #require(page.messages.first)

        #expect(message.text == "Outward answer.")
        #expect(message.reasoning == ["First internal step.", "Second internal step."])
    }

    @Test func anUnknownPartTypeDoesNotFailThePage() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 44, "role": "assistant", "text": "Still readable.",
                "parts": [
                    ["type": "future-content", "payload": ["shape": "unknown"]],
                    ["type": "reasoning", "text": "Known part after unknown."],
                ],
            ]],
        ])
        let message = try #require(page.messages.first)

        #expect(message.text == "Still readable.")
        #expect(message.reasoning == ["Known part after unknown."])
    }

    /// A withheld tool output renders as text saying so, with its size.
    ///
    /// The size is load-bearing: withholding 12 KB and withholding 4 MB are
    /// different facts about what the agent did.
    @Test func awithheldOutputBecomesVisibleText() {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 7, "role": "assistant", "text": "checked",
                "blockSummaries": [
                    "grep store.db",
                    ["elided": true, "bytes": 20_480],
                ],
            ]],
        ])

        #expect(page.messages[0].blockSummaries == ["grep store.db", "output withheld (20 KB)"])
    }

    /// An elision with no byte count still says something was withheld.
    ///
    /// Rendering nothing would leave a gap indistinguishable from a tool that
    /// returned nothing — the ambiguity the marker exists to remove.
    @Test func anElisionWithoutASizeStillSaysItWasWithheld() {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 7, "role": "assistant", "text": "x",
                "blockSummaries": [["elided": true]],
            ]],
        ])

        #expect(page.messages[0].blockSummaries == ["output withheld"])
    }

    /// Byte counts read as sizes rather than digit strings.
    @Test func byteCountsAreHumanReadable() {
        #expect(AgentTranscriptDecoder.byteLabel(512) == "512 B")
        #expect(AgentTranscriptDecoder.byteLabel(20_480) == "20 KB")
        #expect(AgentTranscriptDecoder.byteLabel(4_404_019) == "4.2 MB")
    }

    /// An ordinal sent as a decimal string is read, not dropped.
    ///
    /// A dropped ordinal silently truncates the page, which reads as a shorter
    /// conversation rather than as an error.
    @Test func stringOrdinalsAreAccepted() {
        let page = AgentTranscriptDecoder.decode([
            "messages": [["ordinal": "9007199254740993", "role": "assistant", "text": "big"]],
            "nextBeforeOrdinal": "12",
        ])

        #expect(page.messages.count == 1)
        #expect(page.messages[0].ordinal == 9_007_199_254_740_993)
        #expect(page.nextBeforeOrdinal == 12)
    }

    /// A message with no usable ordinal is dropped rather than given a
    /// fabricated one, since the ordinal is both identity and paging cursor.
    @Test func aMessageWithoutAnOrdinalIsDropped() {
        let page = AgentTranscriptDecoder.decode([
            "messages": [
                ["role": "assistant", "text": "no ordinal"],
                ["ordinal": 3, "role": "assistant", "text": "fine"],
            ],
        ])

        #expect(page.messages.map(\.ordinal) == [3])
    }

    @Test func missingStableFieldsNeverFallBackToTheSlidingOrdinalOrArrayPosition() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 300, "role": "user", "text": "",
                "files": [["mime": "image/png", "filename": "unknown.png"]],
            ]],
        ])
        let message = try #require(page.messages.first)

        #expect(message.messageID == nil)
        #expect(message.thumbnailReference(forFileAt: 0) == nil)
    }
}

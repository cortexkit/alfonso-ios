import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Tool calls decode from the wire and stay honest about what was cut.
struct ToolCallTests {

    /// A whole call decodes every field.
    @Test func aToolCallDecodesFromTheWire() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 4,
                "role": "assistant",
                "text": "Checking the log.",
                "blockSummaries": ["bash"],
                "toolCalls": [[
                    "name": "bash",
                    "arguments": "{\"command\":\"git log -1\"}",
                    "argumentsTruncated": false,
                    "outputBytes": 4096,
                ]],
            ]],
        ])

        let call = try #require(page.messages.first?.toolCalls.first)
        #expect(call.name == "bash")
        #expect(call.argumentsJSON == "{\"command\":\"git log -1\"}")
        #expect(call.argumentsTruncated == false)
        #expect(call.outputBytes == 4096)
    }

    /// A MISSING truncation flag reads as truncated.
    ///
    /// The direction is the whole point. A build that cannot find the flag does not
    /// know whether it holds a whole command, and claiming completeness it cannot
    /// verify is the failure that matters: the reader believes they are looking at
    /// what ran. Erring the other way shows a caveat on a whole value, which is
    /// merely conservative.
    @Test func anAbsentTruncationFlagIsTreatedAsTruncated() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 1, "role": "assistant", "text": "",
                "toolCalls": [["name": "bash", "arguments": "{\"command\":\"ls\"}"]],
            ]],
        ])

        let call = try #require(page.messages.first?.toolCalls.first)
        #expect(call.argumentsTruncated, """
            an absent flag decoded as NOT truncated, so a cut command would render \
            as the whole command
            """)
    }

    /// Absent output size stays absent rather than becoming zero.
    ///
    /// A fabricated zero reads as a tool that returned nothing, which is a different
    /// fact from a host that recorded no output.
    @Test func anAbsentOutputSizeIsNotZero() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 1, "role": "assistant", "text": "",
                "toolCalls": [[
                    "name": "read", "arguments": "{}", "argumentsTruncated": false,
                ]],
            ]],
        ])

        #expect(page.messages.first?.toolCalls.first?.outputBytes == nil)
    }

    /// A page from a daemon that sends no tool calls still decodes.
    ///
    /// The field is optional on the wire because older daemons do not send it.
    /// Losing the whole turn because its tool list is missing would be a worse
    /// answer than showing the turn without one.
    @Test func aMessageWithoutToolCallsDecodes() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 7, "role": "assistant", "text": "Done.",
                "blockSummaries": ["bash"],
            ]],
        ])

        let message = try #require(page.messages.first)
        #expect(message.text == "Done.")
        #expect(message.toolCalls.isEmpty)
        #expect(message.blockSummaries == ["bash"])
    }

    /// A call with no name is dropped, and does not shift the others.
    ///
    /// The name is the only part a reader can act on. Dropping it is right; what
    /// matters is that the surviving calls keep the positions the chips use, since
    /// a chip and a call are matched by position.
    @Test func anUnnamedCallIsDroppedWithoutShiftingTheRest() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 1, "role": "assistant", "text": "",
                "toolCalls": [
                    ["name": "bash", "arguments": "{\"command\":\"one\"}", "argumentsTruncated": false],
                    ["arguments": "{\"command\":\"nameless\"}", "argumentsTruncated": false],
                    ["name": "read", "arguments": "{\"filePath\":\"a\"}", "argumentsTruncated": false],
                ],
            ]],
        ])

        let calls = try #require(page.messages.first?.toolCalls)
        #expect(calls.map(\.name) == ["bash", "read"])
        // Indices come from the wire position, so the surviving calls keep 0 and 2.
        // Renumbering them would silently re-point the third chip at the second call.
        #expect(calls.map(\.index) == [0, 2])
    }

    /// Two identical calls in one message stay two rows.
    ///
    /// Running the same command twice is ordinary. Identity by name and arguments
    /// would collapse the pair into one row, hiding a repeat that is often the point
    /// — a retry, or a check before and after a change.
    @Test func twoIdenticalCallsAreDistinct() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 1, "role": "assistant", "text": "",
                "toolCalls": [
                    ["name": "bash", "arguments": "{\"command\":\"ls\"}", "argumentsTruncated": false],
                    ["name": "bash", "arguments": "{\"command\":\"ls\"}", "argumentsTruncated": false],
                ],
            ]],
        ])

        let calls = try #require(page.messages.first?.toolCalls)
        #expect(calls.count == 2)
        #expect(Set(calls.map(\.id)).count == 2, "the two calls share an identity")
    }

    /// A chip resolves to the call recorded at its own position.
    ///
    /// The chips come from `blockSummaries` and the calls from `toolCalls`, two
    /// parallel lists from the same producer. A call the decoder rejects leaves a
    /// summary with no call — and if chips were matched by ARRAY position, every chip
    /// after the gap would open the following call, describing something the reader
    /// did not tap. Silent, and wrong in the confident direction.
    ///
    /// Asserted on the resolution rule rather than through the view, which no unit
    /// test can evaluate.
    @Test func aChipResolvesToTheCallAtItsOwnPosition() throws {
        let page = AgentTranscriptDecoder.decode([
            "messages": [[
                "ordinal": 1, "role": "assistant", "text": "",
                // Three summaries, middle call unnamed and therefore dropped.
                "blockSummaries": ["bash", "broken", "read"],
                "toolCalls": [
                    ["name": "bash", "arguments": "{\"command\":\"first\"}",
                     "argumentsTruncated": false],
                    ["arguments": "{\"command\":\"dropped\"}", "argumentsTruncated": false],
                    ["name": "read", "arguments": "{\"filePath\":\"third\"}",
                     "argumentsTruncated": false],
                ],
            ]],
        ])
        let calls = try #require(page.messages.first?.toolCalls)

        // Chip 2 is the dropped one: no call, so it must not be tappable.
        #expect(calls.first { $0.index == 1 } == nil)
        // Chip 3 must reach the read, not the call that follows the gap in the array.
        let third = try #require(calls.first { $0.index == 2 })
        #expect(third.name == "read")
        #expect(third.argumentsJSON.contains("third"))
    }
}

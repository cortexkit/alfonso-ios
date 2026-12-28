import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Synthetic Live Interactions events only; no identifiers from real vendor sessions.
struct GeminiEventDecoderTests {
    typealias Outcome = GeminiEventDecoder.Outcome

    static let callID = "example-gemini-call"
    static let interactionID = "example-gemini-interaction"

    /// One decoder and budget, fed like the connector feeds it.
    struct Harness {
        let budget: CallPayloadBudget
        var decoder: GeminiEventDecoder
        let start = ContinuousClock.now

        init(budget: CallPayloadBudget = CallPayloadBudget()) {
            self.budget = budget
            decoder = GeminiEventDecoder(callID: GeminiEventDecoderTests.callID,
                                         interactionID: GeminiEventDecoderTests.interactionID, budget: budget)
        }

        mutating func feed(_ json: String, atSecond second: Int = 0) throws -> Outcome {
            try feed(Data(json.utf8), atSecond: second)
        }

        mutating func feed(_ bytes: Data, atSecond second: Int = 0) throws -> Outcome {
            let instant = start + .seconds(second)
            let message = try GeminiRawMessage.capture(bytes, budget: budget, now: { instant })
            return decoder.decode(message)
        }

        mutating func event(_ json: String, atSecond second: Int = 0) throws -> GeminiEvent {
            let outcome = try feed(json, atSecond: second)
            guard case let .event(event) = outcome else {
                Issue.record("Expected an event, got \(outcome)")
                throw CallsStrictReply.malformed
            }
            return event
        }
    }

    private func object(_ json: String) throws -> FedJSONObject { try FedJSONObject(jsonData: Data(json.utf8)) }

    private func incomplete(_ outcome: Outcome) -> GeminiEventDecoder.IncompleteReason? {
        if case let .locallyIncomplete(_, reason) = outcome { return reason }
        return nil
    }

    // MARK: Order and receipt

    @Test func eventsKeepTheirReceiptInstantAndAnIncreasingDeliveryOrdinal() throws {
        var harness = Harness()
        let connected = try harness.event(#"{"event_type":"interaction.connected"}"#, atSecond: 1)
        let started = try harness.event(#"{"event_type":"output.audio.start"}"#, atSecond: 2)
        let ignored = try harness.feed(#"{"event_type":"output.future_thing","extra":1}"#, atSecond: 3)
        let stopped = try harness.event(#"{"event_type":"output.audio.stop"}"#, atSecond: 4)

        #expect(connected.kind == .connected)
        #expect([connected.ordinal, started.ordinal, stopped.ordinal] == [1, 2, 4])
        #expect(ignored == .ignored(ordinal: 3))
        #expect(connected.receivedAt == harness.start + .seconds(1))
        #expect(stopped.receivedAt == harness.start + .seconds(4))
        // Events that keep no payload hold no room in the budget.
        #expect(harness.budget.used == .zero)
    }

    static let documentedEvents: [(String, GeminiEvent.Kind)] = [
        (#"{"event_type":"interaction.connected"}"#, .connected),
        (#"{"event_type":"interaction.status_update","interaction_id":"example-gemini-interaction","status":"in_progress"}"#,
         .statusUpdate(status: "in_progress", usage: nil)),
        (#"{"event_type":"interaction.completed","interaction_id":"example-gemini-interaction"}"#, .completed(usage: nil)),
        (#"{"event_type":"interaction.cancelled"}"#, .cancelled(usage: nil)),
        (#"{"event_type":"interaction.requires_reconnection"}"#, .requiresReconnection),
        (#"{"event_type":"output.audio.start"}"#, .audioStarted),
        (#"{"event_type":"output.audio.stop"}"#, .audioStopped),
        (#"{"event_type":"output.interrupted"}"#, .interrupted),
        (#"{"event_type":"output.transcript.start","transcript_id":"t1","source":"user"}"#,
         .transcript(GeminiTranscriptEvent(phase: .start, transcriptID: GeminiTranscriptID("t1"), source: .user,
                                           transcriptionType: .absent, text: nil, hasMalformedMember: false))),
        (#"{"event_type":"output.transcript.delta","transcript_id":"t1","transcription_type":"final","text":"Hi"}"#,
         .transcript(GeminiTranscriptEvent(phase: .delta, transcriptID: GeminiTranscriptID("t1"), source: .unstated,
                                           transcriptionType: .final, text: "Hi", hasMalformedMember: false))),
        (#"{"event_type":"output.transcript.stop","transcript_id":"t1","source":null}"#,
         .transcript(GeminiTranscriptEvent(phase: .stop, transcriptID: GeminiTranscriptID("t1"), source: .unstated,
                                           transcriptionType: .absent, text: nil, hasMalformedMember: false))),
        (#"{"event_type":"error","error":{"code":7,"message":"never shown"}}"#, .vendorError),
    ]

    @Test(arguments: documentedEvents)
    func everyDocumentedEventTypeDecodes(_ json: String, _ kind: GeminiEvent.Kind) throws {
        var harness = Harness()
        #expect(try harness.event(json).kind == kind)
    }

    @Test(arguments: [
        #"{"event_type":"output.future_thing"}"#,
        #"{"event_type":"output.future_thing","score":1.0,"note":{"a":-1}}"#,
        #"{"event_type":"interaction.future","interaction_id":"example-gemini-interaction"}"#,
    ])
    func unknownTypesWithoutUsageAreIgnored(_ json: String) throws {
        var harness = Harness()
        #expect(try harness.feed(json) == .ignored(ordinal: 1))
        #expect(!harness.decoder.isClosed)
        #expect(harness.budget.used == .zero)
    }

    @Test func aStatusUpdateIsNeverTerminal() throws {
        var harness = Harness()
        let update = try harness.event(#"{"event_type":"interaction.status_update","status":"completed"}"#)
        #expect(!update.isTerminal)
        #expect(!harness.decoder.isClosed)
        #expect(try harness.event(#"{"event_type":"interaction.completed"}"#).isTerminal)
        #expect(harness.decoder.isClosed)
    }

    @Test func terminalEventsCloseTheDecoder() throws {
        var harness = Harness()
        _ = try harness.event(#"{"event_type":"interaction.cancelled"}"#)
        #expect(try harness.feed(#"{"event_type":"interaction.connected"}"#) == .closed)
        #expect(harness.budget.used == .zero)
    }

    // MARK: Interaction identity and vendor errors

    @Test(arguments: [
        #"{"event_type":"interaction.status_update","interaction_id":"another-interaction","usage":{"total_input_tokens":3}}"#,
        #"{"event_type":"output.transcript.delta","interaction_id":"another-interaction","transcript_id":"t1","text":"x"}"#,
        #"{"event_type":"function_call","interaction_id":"another-interaction","call_id":"c1","name":"ask","arguments":{}}"#,
        #"{"event_type":"interaction.connected","interaction_id":null}"#,
        #"{"event_type":"output.audio.start","interaction_id":5}"#,
        #"{"event_type":"output.future_thing","interaction_id":"another-interaction"}"#,
        // A rejected envelope still has its supplied interaction id checked.
        #"{"event_type":"output.audio.start","interaction_id":"another-interaction","extra":1.0}"#,
    ])
    func aMismatchedInteractionEndsTheCallAndContributesNothing(_ json: String) throws {
        var harness = Harness()
        let event = try harness.event(json)
        #expect(event.kind == .interactionMismatch)
        #expect(event.usage == nil)
        #expect(event.endsCallWithoutReconnect)
        #expect(harness.budget.used == .zero)
        #expect(try harness.feed(#"{"event_type":"interaction.connected"}"#) == .closed)
    }

    @Test func interactionIDsCompareByTheirUTF8Bytes() throws {
        var decoder = GeminiEventDecoder(callID: Self.callID, interactionID: "caf\u{E9}", budget: CallPayloadBudget())
        let budget = CallPayloadBudget()
        let decomposed = try GeminiRawMessage.capture(
            Data(#"{"event_type":"output.audio.start","interaction_id":"cafe\u0301"}"#.utf8), budget: budget)
        guard case let .event(event) = decoder.decode(decomposed) else { throw CallsStrictReply.malformed }
        #expect(event.kind == .interactionMismatch)

        var exact = GeminiEventDecoder(callID: Self.callID, interactionID: "caf\u{E9}", budget: budget)
        let composed = try GeminiRawMessage.capture(
            Data(#"{"event_type":"output.audio.start","interaction_id":"caf\u00e9"}"#.utf8), budget: budget)
        guard case let .event(same) = exact.decode(composed) else { throw CallsStrictReply.malformed }
        #expect(same.kind == .audioStarted)
    }

    @Test func aVendorErrorEndsTheCallWithoutKeepingItsText() throws {
        var harness = Harness()
        let event = try harness.event(#"{"event_type":"error","error":{"message":"private detail"}}"#)
        #expect(event.kind == .vendorError)
        #expect(event.endsCallWithoutReconnect)
        #expect(!String(describing: event).contains("private detail"))
        #expect(try harness.feed(#"{"event_type":"interaction.connected"}"#) == .closed)
    }

    // MARK: Usage

    static let usageObject = #"{"total_input_tokens":15,"total_output_tokens":3}"#

    @Test(arguments: ["interaction.status_update", "interaction.completed", "interaction.cancelled", "usage_update"])
    func aUsageObjectForwardsTheWholeEventUnchanged(_ type: String) throws {
        var harness = Harness()
        let json = #"{"event_type":"\#(type)","interaction_id":"example-gemini-interaction","usage":\#(Self.usageObject),"status":"x"}"#
        let event = try harness.event(json)
        #expect(event.usage == GeminiUsageEvent(object: try object(json)))
        #expect(harness.budget.used(by: .decodedEvents) == .bytes(try object(json).jsonData().count))
    }

    @Test(arguments: ["interaction.status_update", "interaction.completed", "interaction.cancelled"])
    func absentUsageForwardsNothing(_ type: String) throws {
        var harness = Harness()
        let event = try harness.event(#"{"event_type":"\#(type)"}"#)
        #expect(event.usage == nil)
    }

    @Test(arguments: ["interaction.status_update", "interaction.completed", "interaction.cancelled", "usage_update"],
          ["null", "5", "\"tokens\"", "[]", "true"])
    func nullOrNonObjectUsageEndsTheCallIncomplete(_ type: String, _ usage: String) throws {
        var harness = Harness()
        #expect(incomplete(try harness.feed(#"{"event_type":"\#(type)","usage":\#(usage)}"#)) == .malformedUsage)
        #expect(harness.decoder.isClosed)
        #expect(harness.budget.used == .zero)
    }

    @Test func aUsageUpdateWithoutUsageIsMalformed() throws {
        var harness = Harness()
        #expect(incomplete(try harness.feed(#"{"event_type":"usage_update"}"#)) == .malformedUsage)
    }

    @Test(arguments: ["output.audio.start", "function_call", "output.transcript.stop", "interaction.connected",
                      "output.future_thing", "error"])
    func usageOnAnyOtherEventTypeEndsTheCallIncomplete(_ type: String) throws {
        var harness = Harness()
        let json = #"{"event_type":"\#(type)","call_id":"c1","name":"ask","arguments":{},"usage":\#(Self.usageObject)}"#
        #expect(incomplete(try harness.feed(json)) == .malformedUsage)
    }

    @Test func twoEqualValuedUsageEventsAreBothForwarded() throws {
        var harness = Harness()
        let json = #"{"event_type":"usage_update","usage":\#(Self.usageObject)}"#
        let first = try harness.event(json)
        let second = try harness.event(json)
        #expect(first.usage == second.usage)
        #expect(first.usage != nil)
        #expect(first.ordinal != second.ordinal)
    }

    @Test(arguments: ["call_ended_final", "call_ended_incomplete", "duplex_call_ended_final"])
    func recordedUsageEventsDecodeWhole(_ tag: String) throws {
        let exchange = try FedJSONObject(jsonData: Data(contentsOf: CallSamples.folder("phone-gemini-live-v1")
            .appendingPathComponent(tag + ".json")))
        guard case let .object(request)? = exchange["request"], case let .object(params)? = request["params"],
              case let .object(final)? = params["final"], case let .array(reports)? = final["reports"] else {
            throw CallsStrictReply.malformed
        }
        var count = 0
        for case let .object(report) in reports {
            guard case let .array(usage)? = report["usage"] else { throw CallsStrictReply.malformed }
            for case let .object(recorded) in usage {
                var harness = Harness()
                // Recordings are pretty-printed; the channel's whitespace does not matter.
                let event = try harness.event(String(decoding: try recorded.jsonData(), as: UTF8.self))
                #expect(event.usage == GeminiUsageEvent(object: recorded))
                count += 1
            }
        }
        #expect(count == 1)
    }

    @Test func representableUsageValuesSurviveExactly() throws {
        var harness = Harness()
        let json = #"{"event_type":"usage_update","usage":{"zero":0,"flag":true,"off":false,"half":0.5,"max":9007199254740991,"none":null}}"#
        let usage = try #require(try harness.event(json).usage)
        guard case let .object(members)? = usage.object["usage"] else { throw CallsStrictReply.malformed }
        #expect(members["zero"] == .integer(0))
        #expect(members["flag"] == .boolean(true))
        #expect(members["off"] == .boolean(false))
        #expect(members["half"] == .number(0.5))
        #expect(members["max"] == .integer(9_007_199_254_740_991))
        #expect(members["none"] == .null)
    }

    @Test(arguments: ["1.0", "-1", "9007199254740992", "1e2", #"{"k":1,"k":2}"#, #"{"\u00e9":1,"e\u0301":2}"#])
    func unrepresentableUsageEndsTheCallIncomplete(_ value: String) throws {
        var harness = Harness()
        let json = #"{"event_type":"interaction.completed","usage":{"tokens":\#(value)}}"#
        #expect(incomplete(try harness.feed(json)) == .malformedUsage)
        #expect(harness.budget.used == .zero)
    }

    @Test func aStrictlyRejectedExtensionBesideUsageIsNotGuessedHarmless() throws {
        var harness = Harness()
        let json = #"{"event_type":"interaction.status_update","usage":\#(Self.usageObject),"latency":1.0}"#
        #expect(incomplete(try harness.feed(json)) == .malformedUsage)
    }

    private static func nested(_ depth: Int) -> String {
        var value = "1"
        for _ in 0..<depth { value = #"{"a":\#(value)}"# }
        return value
    }

    // The final call_ended envelope nests usage five levels deeper than the
    // event itself. An event deep enough to fail there is never admitted.
    @Test func usageMustFitInsideTheFinalEnvelopesNesting() throws {
        // Containers in the event: the event object plus usage and its chain.
        var fits = Harness()
        let admitted = #"{"event_type":"usage_update","usage":\#(Self.nested(122))}"#
        #expect(try fits.event(admitted).usage != nil)

        var tooDeep = Harness()
        let rejected = #"{"event_type":"usage_update","usage":\#(Self.nested(123))}"#
        #expect(try FedJSONObject(jsonData: Data(rejected.utf8)).count == 2)
        #expect(incomplete(try tooDeep.feed(rejected)) == .usageNotAdmissible)
    }

    @Test func usageTooLargeForOneReportIsNotAdmitted() throws {
        var harness = Harness()
        let text = String(repeating: "u", count: GeminiCallWire.reportByteLimit)
        #expect(incomplete(try harness.feed(#"{"event_type":"usage_update","usage":{"note":"\#(text)"}}"#))
            == .usageNotAdmissible)
        #expect(harness.budget.used == .zero)
    }

    // MARK: Function calls

    @Test func aFunctionCallKeepsItsAddressAndArgumentsUnchanged() throws {
        var harness = Harness()
        let arguments = #"{"question":"Which \"day\"?","zero":0,"flag":true,"off":false,"half":0.5,"max":9007199254740991,"nested":{"list":[1,null,"é"]}}"#
        let event = try harness.event(
            #"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":\#(arguments)}"#, atSecond: 7)
        let call = GeminiFunctionCall(address: try #require(GeminiToolAddress(callID: .string("c1"), name: .string("ask"))),
                                      arguments: try object(arguments))
        #expect(event.kind == .functionCall(call))
        #expect(event.receivedAt == harness.start + .seconds(7))
        #expect(harness.budget.used(by: .decodedEvents) == .bytes(try object(arguments).jsonData().count + 2 + 3))
    }

    @Test(arguments: ["1.0", "-1", "9007199254740992", "2.5e1", #"{"k":1,"k":2}"#, #"{"\u00e9":1,"e\u0301":2}"#])
    func aValidAddressWithAnUnrepresentableArgumentGetsOneLocalRejection(_ value: String) throws {
        var harness = Harness()
        let outcome = try harness.feed(
            #"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":{"q":"x","v":\#(value)}}"#)
        let address = try #require(GeminiToolAddress(callID: .string("c1"), name: .string("ask")))
        guard case let .event(event) = outcome else { throw CallsStrictReply.malformed }
        #expect(event.kind == .functionCallRejected(address, .unrepresentableArguments))
        #expect(!harness.decoder.isClosed)
        #expect(harness.budget.used == .zero)
    }

    private static func argumentsJSON(compactBytes: Int) -> String {
        // {"q":"…"} is eight bytes around the text.
        #"{"q":"\#(String(repeating: "x", count: compactBytes - 8))"}"#
    }

    @Test func argumentsAreLimitedTo65536CompactBytes() throws {
        var harness = Harness()
        let atLimit = Self.argumentsJSON(compactBytes: GeminiCallWire.argumentByteLimit)
        #expect(try object(atLimit).jsonData().count == 65_536)
        let accepted = try harness.event(#"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":\#(atLimit)}"#)
        guard case .functionCall = accepted.kind else { throw CallsStrictReply.malformed }

        let overLimit = Self.argumentsJSON(compactBytes: GeminiCallWire.argumentByteLimit + 1)
        let rejected = try harness.event(#"{"event_type":"function_call","call_id":"c2","name":"ask","arguments":\#(overLimit)}"#)
        #expect(rejected.kind == .functionCallRejected(try #require(GeminiToolAddress(callID: .string("c2"),
                                                                                   name: .string("ask"))), .oversized))
    }

    @Test func channelWhitespaceIsNotChargedAgainstTheArgumentLimit() throws {
        var harness = Harness()
        let atLimit = Self.argumentsJSON(compactBytes: GeminiCallWire.argumentByteLimit)
        let padding = String(repeating: " ", count: 10_000)
        let padded = #"{ "event_type" : "function_call" ,\#(padding) "call_id":"c1", "name":"ask", "arguments" :\#(padding)\#(atLimit)\#(padding)}"#
        #expect(padded.utf8.count > 65_536 + 30_000)
        let event = try harness.event(padded)
        guard case let .functionCall(call) = event.kind else { throw CallsStrictReply.malformed }
        #expect(call.arguments == (try object(atLimit)))
        #expect(harness.budget.used == .bytes(65_536 + 2 + 3))
    }

    @Test func aToolNameThatMakesTheWholeParamsTooLargeIsRejectedLocally() throws {
        var harness = Harness()
        let name = String(repeating: "n", count: GeminiCallWire.paramsByteLimit)
        let event = try harness.event(#"{"event_type":"function_call","call_id":"c1","name":"\#(name)","arguments":{}}"#)
        guard case let .functionCallRejected(_, reason) = event.kind else { throw CallsStrictReply.malformed }
        #expect(reason == .oversized)
    }

    @Test(arguments: [
        #"{"event_type":"function_call","name":"ask","arguments":{}}"#,
        #"{"event_type":"function_call","call_id":"","name":"ask","arguments":{}}"#,
        #"{"event_type":"function_call","call_id":7,"name":"ask","arguments":{}}"#,
        #"{"event_type":"function_call","call_id":"c1","arguments":{}}"#,
        #"{"event_type":"function_call","call_id":"c1","name":"","arguments":{}}"#,
        #"{"event_type":"function_call","call_id":"c1","name":"thinker:","arguments":{}}"#,
        #"{"event_type":"function_call","call_id":"\#(String(repeating: "i", count: 257))","name":"ask","arguments":{}}"#,
    ])
    func aFunctionCallWithoutAUsableAddressGetsNoReply(_ json: String) throws {
        var harness = Harness()
        #expect(try harness.event(json).kind == .functionCallUnaddressable)
        #expect(!harness.decoder.isClosed)
    }

    /// Google was seen putting `thinker:` in front of a function's name on
    /// 24 December 2026, and it closes the call if a function_result names it
    /// so. No recording exists yet, so these bodies are written by hand. Only
    /// the exact prefix is taken off, once, at the start.
    @Test(arguments: [("thinker:hand_off", "hand_off"), ("thinker:check_replies", "check_replies"),
                      ("hand_off", "hand_off"), ("thinker:thinker:ask", "thinker:ask"), ("Thinker:ask", "Thinker:ask"),
                      ("thinker_ask", "thinker_ask"), ("ask:thinker:", "ask:thinker:"), (" thinker:ask", " thinker:ask")])
    func theVendorsReservedPrefixIsTakenOffAFunctionsName(_ sent: String, _ name: String) throws {
        var harness = Harness()
        let event = try harness.event(#"{"event_type":"function_call","call_id":"c1","name":"\#(sent)","arguments":{}}"#)
        guard case let .functionCall(call) = event.kind else { throw CallsStrictReply.malformed }
        #expect(call.address.name == name && call.address.callID == "c1")

        // Answered by the phone itself, because its arguments can't be sent on.
        let rejected = try harness.event(
            #"{"event_type":"function_call","call_id":"c2","name":"\#(sent)","arguments":{"v":1.0}}"#)
        guard case let .functionCallRejected(address, _) = rejected.kind else { throw CallsStrictReply.malformed }
        #expect(address.name == name && address.callID == "c2")
    }

    @Test func aToolIDOf256BytesIsAddressable() throws {
        var harness = Harness()
        let id = String(repeating: "é", count: 128)
        let event = try harness.event(#"{"event_type":"function_call","call_id":"\#(id)","name":"ask","arguments":{}}"#)
        guard case let .functionCall(call) = event.kind else { throw CallsStrictReply.malformed }
        #expect(call.address.callID == id)
    }

    @Test(arguments: [#""text""#, "null", "[]", "3"])
    func argumentsThatAreNotAnObjectGetALocalRejection(_ value: String) throws {
        var harness = Harness()
        let event = try harness.event(#"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":\#(value)}"#)
        guard case let .functionCallRejected(_, reason) = event.kind else { throw CallsStrictReply.malformed }
        #expect(reason == .invalidArguments)
    }

    // MARK: The top-level scanner on rejected envelopes

    @Test func anEscapedSpellingOfTheArgumentsKeyIsStillOneMember() throws {
        var harness = Harness()
        let event = try harness.event(#"{"event_type":"function_call","c\u0061ll_id":"c1","name":"ask","\u0061rguments":{"v":1.0}}"#)
        #expect(event.kind == .functionCallRejected(try #require(GeminiToolAddress(callID: .string("c1"),
                                                                                name: .string("ask"))), .unrepresentableArguments))
    }

    @Test(arguments: [
        // Escaped duplicate of the arguments key.
        (#"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":{"v":1.0},"\u0061rguments":{}}"#,
         GeminiEventDecoder.IncompleteReason.ambiguousEnvelope),
        // Duplicate address keys.
        (#"{"event_type":"function_call","call_id":"c1","call_id":"c2","name":"ask","arguments":{"v":1.0}}"#,
         .ambiguousEnvelope),
        (#"{"event_type":"function_call","call_id":"c1","name":"ask","name":"hand_off","arguments":{}}"#,
         .ambiguousEnvelope),
        // Canonically equivalent top-level names.
        (#"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":{"v":1.0},"caf\u00e9":1,"cafe\u0301":2}"#,
         .ambiguousEnvelope),
        // A top-level name that cannot be decoded.
        (#"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":{},"\ud800":1}"#, .ambiguousEnvelope),
        // A collision nested outside the arguments value.
        (#"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":{},"meta":{"\u00e9":1,"e\u0301":2}}"#,
         .unclassifiable),
        // A bad value outside the arguments value.
        (#"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":{},"latency":1.0}"#, .unclassifiable),
        (#"{"event_type":"function_call","call_id":"c1","name":"ask","latency":1.0}"#, .unclassifiable),
    ])
    func anAmbiguousOrUnclassifiableEnvelopeEndsTheCallWithNoReply(
        _ json: String, _ reason: GeminiEventDecoder.IncompleteReason
    ) throws {
        var harness = Harness()
        #expect(incomplete(try harness.feed(json)) == reason)
        #expect(harness.decoder.isClosed)
        #expect(harness.budget.used == .zero)
    }

    @Test(arguments: [
        // Quotes, commas, braces and call_id inside a string are not members.
        #"{"event_type":"function_call","name":"ask","arguments":{"q":"a, b} {\"call_id\":\"c9\", \\","v":1.0}}"#,
        #"{"event_type":"function_call","note":"\",\"call_id\":\"c9\"","name":"ask","arguments":{"v":1.0}}"#,
        // Address-named keys nested in the arguments are not the address.
        #"{"event_type":"function_call","arguments":{"call_id":"c9","name":"ask","v":1.0}}"#,
        #"{"event_type":"function_call","name":"ask","arguments":[{"call_id":"c9"},1.0]}"#,
    ])
    func addressLookalikesInsideValuesGetNoReply(_ json: String) throws {
        var harness = Harness()
        #expect(try harness.event(json).kind == .functionCallUnaddressable)
    }

    @Test(arguments: [
        #"{"event_type":"interaction.connected""#,
        #"[{"event_type":"interaction.connected"}]"#,
        #"{"event_type":"interaction.connected"} {}"#,
        #"{"event_type":"output.audio.start","x":01}"#,
        #"{"event_type":"output.audio.start","x":"\q"}"#,
        #"{"event_type":"output.audio.start","x":[1,]}"#,
        #"{"event_type":"output.audio.start",}"#,
        #"{"event_type":"output.audio.start","x":tru}"#,
        #"{"event_type":"output.audio.start","x":"\u12"}"#,
        "",
    ])
    func structurallyInvalidJSONEndsTheCallIncomplete(_ json: String) throws {
        var harness = Harness()
        #expect(incomplete(try harness.feed(json)) == .structurallyInvalid)
        #expect(try harness.feed(#"{"event_type":"interaction.connected"}"#) == .closed)
    }

    @Test func invalidUTF8EndsTheCallIncomplete() throws {
        var harness = Harness()
        #expect(incomplete(try harness.feed(Data([0x7B, 0x22, 0xFF, 0x22, 0x3A, 0x31, 0x7D]))) == .structurallyInvalid)
    }

    @Test(arguments: [#"{"type":"interaction.connected"}"#, #"{"event_type":5}"#, #"{"event_type":null,"x":1.0}"#])
    func anEventWithoutAReadableTypeIsUnclassifiable(_ json: String) throws {
        var harness = Harness()
        #expect(incomplete(try harness.feed(json)) == .unclassifiable)
    }

    @Test func aDeeplyNestedValueIsScannedWithoutRecursion() throws {
        var harness = Harness()
        let deep = String(repeating: "[", count: 1000) + String(repeating: "]", count: 1000)
        let event = try harness.event(#"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":{"v":\#(deep)}}"#)
        guard case .functionCallRejected(_, .unrepresentableArguments) = event.kind else { throw CallsStrictReply.malformed }

        var tooDeep = Harness()
        let deeper = String(repeating: "[", count: 1100) + String(repeating: "]", count: 1100)
        #expect(incomplete(try tooDeep.feed(#"{"event_type":"output.audio.start","v":\#(deeper)}"#)) == .structurallyInvalid)
    }

    // MARK: Projection of non-forwarded events

    @Test func anUnrelatedFractionalExtensionOnATranscriptDoesNotEndTheCall() throws {
        var harness = Harness()
        let event = try harness.event(
            #"{"event_type":"output.transcript.delta","transcript_id":"t1","transcription_type":"final","text":"Hi","confidence":1.0}"#)
        #expect(event.kind == .transcript(GeminiTranscriptEvent(
            phase: .delta, transcriptID: GeminiTranscriptID("t1"), source: .unstated, transcriptionType: .final,
            text: "Hi", hasMalformedMember: false)))
        #expect(!harness.decoder.isClosed)
    }

    @Test func anUnknownUsageBearingTypeEndsTheCallEvenWhenOtherwiseValid() throws {
        var strict = Harness()
        #expect(incomplete(try strict.feed(#"{"event_type":"output.future_thing","usage":{"tokens":1}}"#)) == .malformedUsage)
        var rejected = Harness()
        #expect(incomplete(try rejected.feed(#"{"event_type":"output.future_thing","usage":{"tokens":1},"x":1.0}"#))
            == .malformedUsage)
    }

    @Test(arguments: [
        (#"{"event_type":"output.transcript.delta","transcript_id":1.0,"transcription_type":"final","text":"Hi"}"#,
         GeminiTranscriptEvent(phase: .delta, transcriptID: nil, source: .unstated, transcriptionType: .final,
                               text: "Hi", hasMalformedMember: true)),
        (#"{"event_type":"output.transcript.start","transcript_id":"t1","source":5}"#,
         GeminiTranscriptEvent(phase: .start, transcriptID: GeminiTranscriptID("t1"), source: .unstated,
                               transcriptionType: .absent, text: nil, hasMalformedMember: true)),
        (#"{"event_type":"output.transcript.delta","transcript_id":"t1","transcription_type":"final","text":7}"#,
         GeminiTranscriptEvent(phase: .delta, transcriptID: GeminiTranscriptID("t1"), source: .unstated,
                               transcriptionType: .final, text: nil, hasMalformedMember: true)),
        (#"{"event_type":"output.transcript.delta","transcript_id":"t1","transcription_type":["final"],"text":"a"}"#,
         GeminiTranscriptEvent(phase: .delta, transcriptID: GeminiTranscriptID("t1"), source: .unstated,
                               transcriptionType: .absent, text: "a", hasMalformedMember: true)),
        (#"{"event_type":"output.transcript.stop","transcript_id":"t1","source":"narrator"}"#,
         GeminiTranscriptEvent(phase: .stop, transcriptID: GeminiTranscriptID("t1"), source: .unsupported,
                               transcriptionType: .absent, text: nil, hasMalformedMember: false)),
        (#"{"event_type":"output.transcript.stop","transcript_id":"","source":"user"}"#,
         GeminiTranscriptEvent(phase: .stop, transcriptID: nil, source: .user,
                               transcriptionType: .absent, text: nil, hasMalformedMember: false)),
    ])
    func malformedTranscriptMembersAreReportedNotCoerced(_ json: String, _ expected: GeminiTranscriptEvent) throws {
        var harness = Harness()
        #expect(try harness.event(json).kind == .transcript(expected))
        #expect(!harness.decoder.isClosed)
    }

    @Test func aLoneSurrogateInAnUnusedValueOnlyLosesThatValue() throws {
        var harness = Harness()
        #expect(try harness.event(#"{"event_type":"output.audio.start","note":"\ud800"}"#).kind == .audioStarted)
    }

    // MARK: Budget

    @Test func anOversizedRawMessageEndsTheCallWithNoReply() throws {
        let budget = CallPayloadBudget(limit: .bytes(64))
        var harness = Harness(budget: budget)
        let json = #"{"event_type":"function_call","call_id":"c1","name":"ask","arguments":{"q":"\#(String(repeating: "x", count: 64))"}}"#
        do {
            _ = try harness.feed(json)
            Issue.record("An oversized message was captured")
        } catch let failure as GeminiRawMessage.CaptureFailure {
            #expect(incomplete(harness.decoder.rejectOversized(failure)) == .oversized)
        }
        #expect(harness.decoder.isClosed)
        #expect(budget.used == .zero)
    }

    @Test func aDecodedPayloadLargerThanItsRawMessageCanOverflow() throws {
        // 1e-7 is written back as 1e-07, one byte longer than on the channel.
        let json = #"{"event_type":"usage_update","usage":{"rate":1e-7}}"#
        let budget = CallPayloadBudget(limit: .bytes(json.utf8.count))
        var harness = Harness(budget: budget)
        #expect(try object(json).jsonData().count == json.utf8.count + 1)
        #expect(incomplete(try harness.feed(json)) == .budgetExceeded)
        #expect(budget.hasOverflowed)
        #expect(budget.used == .zero)
    }

    // MARK: Outbound events

    @Test func aFunctionResultHasTheDocumentedShape() throws {
        let address = try #require(GeminiToolAddress(callID: .string("c1"), name: .string("hand_off")))
        let text = "Delivery not confirmed. Caf\u{E9} \u{2615}\u{FE0F}"
        let built = GeminiOutboundEvent.functionResult(address, isError: true, text: text)
        let decoded = try FedJSONObject(jsonData: built.jsonData())
        #expect(decoded == (try object(
            #"{"event_type":"function_result","call_id":"c1","name":"hand_off","is_error":true,"result":{"text":"Delivery not confirmed. Caf\u00e9 \u2615\ufe0f"}}"#)))
        guard case let .object(result)? = decoded["result"], case let .string(decodedText)? = result["text"] else {
            throw CallsStrictReply.malformed
        }
        #expect(Array(decodedText.utf8) == Array(text.utf8))
        #expect(decoded.count == 5)
    }

    @Test func inputAndCompleteHaveTheDocumentedShapes() throws {
        #expect(try FedJSONObject(jsonData: GeminiOutboundEvent.input(text: "Thursday.").jsonData())
            == (try object(#"{"event_type":"input","content":[{"type":"text","text":"Thursday."}]}"#)))
        #expect(String(decoding: try GeminiOutboundEvent.interactionComplete.jsonData(), as: UTF8.self)
            == #"{"event_type":"interaction.complete"}"#)
    }
}

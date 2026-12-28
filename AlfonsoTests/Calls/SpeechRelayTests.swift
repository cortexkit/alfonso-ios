import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Speech and the shared outbound queue for one call, with the real report
/// queue receiving said ids.
@MainActor
final class SpeechHarness {
    let clock = ManualRelayClock()
    let budget: CallPayloadBudget
    let reportComputer = ReportComputerFake(callID: RelayHarness.callID)
    let reports: CallReportQueue
    let outbound: GeminiOutboundQueue
    let speech: SpeechRelay
    let channel = FakeOutboundChannel(id: 1)
    private(set) var stalls = 0
    private(set) var queueIncompletes = 0
    private(set) var speechIncompletes = 0

    init(budget: CallPayloadBudget = CallPayloadBudget(), confirmed: Bool = true, attached: Bool = true) throws {
        self.budget = budget
        reports = try CallReportQueue(callID: RelayHarness.callID, budget: budget, clock: clock,
                                      transport: reportComputer.transport)
        outbound = GeminiOutboundQueue(interactionID: RelayHarness.interactionID, budget: budget, clock: clock)
        speech = SpeechRelay(budget: budget, outbound: outbound, reports: reports)
        outbound.onStall = { [unowned self] in stalls += 1 }
        outbound.onLocallyIncomplete = { [unowned self] in queueIncompletes += 1 }
        speech.onLocallyIncomplete = { [unowned self] in speechIncompletes += 1 }
        if attached { outbound.attach(channel) }
        if confirmed { outbound.confirmAttachment() }
    }

    /// Feeds a watch message through the production say reader, as the call
    /// owner does. Returns whether a new say was queued.
    @discardableResult
    func watch(_ message: FedJSONObject) throws -> Bool {
        guard let event = try? GeminiCallWire.watchEvent(try message.jsonData(), callID: RelayHarness.callID) else {
            return false
        }
        return speech.receive(event)
    }

    @discardableResult
    func say(_ id: String, _ text: String, callID: String = RelayHarness.callID) throws -> Bool {
        try watch(["call_id": .string(callID), "type": .string("say"), "at_ms": .integer(0),
                   "say_id": .string(id), "text": .string(text)])
    }

    func advance(_ seconds: Double) async {
        clock.advance(by: .milliseconds(Int64((seconds * 1_000).rounded())))
        for _ in 0..<40 { await Task.yield() }
    }

    func reportedSaid() throws -> [String] {
        try reportComputer.reportSends.flatMap { request -> [String] in
            let params = try FedJSONObject.snapshot(request.params)
            guard case let .array(said)? = params["said"] else { throw CallsStrictReply.malformed }
            return said.compactMap { if case let .string(id) = $0 { id } else { nil } }
        }
    }

    func tearDown() {
        speech.close()
        outbound.close()
        reports.close()
    }
}

/// The text of each spoken input the channel took, after checking the
/// event's exact shape.
@MainActor
private func spoken(_ channel: FakeOutboundChannel) throws -> [String] {
    try channel.events().map { event in
        guard Set(event.keys) == ["event_type", "content"], event["event_type"] == .string("input"),
              case let .array(content)? = event["content"], content.count == 1,
              case let .object(part) = content[0], Set(part.keys) == ["type", "text"],
              part["type"] == .string("text"), case let .string(text)? = part["text"] else {
            throw CallsStrictReply.malformed
        }
        return text
    }
}

@MainActor
private func marker(_ name: String) -> Data {
    Data(#"{"event_type":"\#(name)"}"#.utf8)
}

@MainActor
@Suite(.serialized)
struct SpeechRelayTests {
    @Test func sayReaderAndRelayControls() async throws {
        let h = try SpeechHarness()
        let longID = String(repeating: "~", count: 128)
        let longText = String(repeating: "é", count: GeminiCallWire.textByteLimit / 2)
        #expect(longText.utf8.count == GeminiCallWire.textByteLimit)

        #expect(try h.say("!", "Hello"))
        #expect(try h.say(longID, longText))

        let base: FedJSONObject = ["call_id": .string(RelayHarness.callID), "type": .string("say"),
                                   "at_ms": .integer(0), "text": .string("Never")]
        var missing = base.dictionary
        missing["say_id"] = nil
        #expect(try !h.watch(FedJSONObject(missing)))
        #expect(try !h.say("", "Never"))
        #expect(try !h.say("a b", "Never"))
        #expect(try !h.say("a\u{7f}", "Never"))
        #expect(try !h.say("é", "Never"))
        #expect(try !h.say(String(repeating: "a", count: 129), "Never"))
        #expect(try !h.say("oversized", String(repeating: "a", count: GeminiCallWire.textByteLimit - 1) + "é"))
        #expect(try !h.say("wrong-call", "Never", callID: "another-call"))
        #expect(try !h.watch(["call_id": .string(RelayHarness.callID), "type": .string("ended"),
                              "at_ms": .integer(0), "say_id": .string("ended-say"), "text": .string("Never")]))
        #expect(try !h.say("!", "Changed"))
        #expect(try !h.say("!", "Hello"))

        // The relay keeps the same limits when called directly.
        #expect(!h.speech.say(id: "", text: "Never"))
        #expect(!h.speech.say(id: String(repeating: "a", count: 129), text: "Never"))
        #expect(!h.speech.say(id: "direct", text: String(repeating: "a", count: GeminiCallWire.textByteLimit + 1)))
        #expect(!h.speech.receive(.ended(cause: nil)))

        #expect(try spoken(h.channel) == ["Hello", longText])
        #expect(try spoken(h.channel).map { Array($0.utf8) } == [Array("Hello".utf8), Array(longText.utf8)])
        #expect(h.speech.saidIDs == ["!", longID])
        await h.advance(10)
        #expect(try h.reportedSaid() == ["!", longID])
        h.tearDown()
    }

    @Test func repeatedSayIsSpokenOnceAcrossReopenAndReplacement() async throws {
        let h = try SpeechHarness()
        #expect(try h.say("say-1", "The release is ready."))
        let replacement = FakeOutboundChannel(id: 2)
        h.outbound.detach()
        #expect(h.outbound.attach(replacement))
        #expect(try !h.say("say-1", "The release is ready."))
        #expect(h.channel.accepted.count == 1)
        #expect(replacement.accepted.isEmpty)
        #expect(h.speech.saidIDs == ["say-1"])
        h.tearDown()
    }

    @Test func rejectedSendRetriesOnlyOnTheWritableSignalAndKeepsOrder() async throws {
        let h = try SpeechHarness()
        h.channel.accepting = false
        try h.say("s1", "First")
        try h.say("s2", "Second")
        let reservation = try h.budget.reserve(.bytes(marker("result").count), for: .waitingResults)
        h.outbound.enqueue(marker("result"), reservation: reservation)
        #expect(h.channel.rejections == 1)
        #expect(h.speech.saidIDs.isEmpty)

        h.channel.signalWritable()
        #expect(h.channel.rejections == 2)
        h.channel.accepting = true
        await h.advance(1)
        // No timer or polling retries without the signal.
        #expect(h.channel.accepted.isEmpty)
        h.channel.signalWritable()
        #expect(h.channel.accepted == [try GeminiOutboundEvent.input(text: "First").jsonData(),
                                       try GeminiOutboundEvent.input(text: "Second").jsonData(),
                                       marker("result")])
        #expect(h.speech.saidIDs == ["s1", "s2"])
        #expect(h.outbound.pendingCount == 0)
        #expect(h.budget.used(by: .waitingResults) == .zero)
        await h.advance(10)
        #expect(try h.reportedSaid() == ["s1", "s2"])
        #expect(h.stalls == 0)
        h.tearDown()
    }

    @Test func replacementChannelTakesUnsentItemsExactlyOnce() async throws {
        let h = try SpeechHarness()
        h.channel.accepting = false
        try h.say("s1", "First")
        let replacement = FakeOutboundChannel(id: 2)
        h.outbound.detach()
        #expect(!h.channel.hasWritableHandler)
        #expect(h.outbound.attach(replacement))
        #expect(replacement.accepted.count == 1)
        h.channel.accepting = true
        h.channel.signalWritable()
        #expect(h.channel.accepted.isEmpty)
        replacement.signalWritable()
        h.outbound.detach()
        #expect(h.outbound.attach(FakeOutboundChannel(id: 3)))
        #expect(replacement.accepted.count == 1)
        #expect(h.speech.saidIDs == ["s1"])
        h.tearDown()
    }

    @Test func cancellationDiscardsUnsentSpeech() async throws {
        let h = try SpeechHarness()
        h.channel.accepting = false
        try h.say("s1", "First")
        h.outbound.close()
        h.speech.close()
        h.channel.accepting = true
        h.channel.signalWritable()
        #expect(try !h.say("s2", "Second"))
        await h.advance(10)
        #expect(h.channel.accepted.isEmpty)
        #expect(h.speech.saidIDs.isEmpty)
        #expect(h.budget.used(by: .detachedSpeech) == .zero)
        #expect(try h.reportedSaid().isEmpty)
        #expect(h.stalls == 0)
        h.tearDown()
    }

    @Test func stallSignalsLossOnceThenASecondStallEndsTheCall() async throws {
        let h = try SpeechHarness()
        h.channel.accepting = false
        try h.say("s1", "First")
        await h.advance(4.9)
        h.channel.signalWritable()
        #expect(h.channel.rejections == 2)
        await h.advance(0.099)
        #expect(h.stalls == 0)
        await h.advance(0.001)
        #expect(h.stalls == 1)
        #expect(!h.channel.hasWritableHandler)

        let replacement = FakeOutboundChannel(id: 2)
        replacement.accepting = false
        #expect(h.outbound.attach(replacement))
        await h.advance(4.999)
        #expect(h.queueIncompletes == 0)
        await h.advance(0.001)
        #expect(h.stalls == 1)
        #expect(h.queueIncompletes == 1)
        #expect(h.outbound.isClosed)
        replacement.accepting = true
        replacement.signalWritable()
        #expect(replacement.accepted.isEmpty)
        #expect(h.speech.saidIDs.isEmpty)
        h.tearDown()
    }

    @Test func recoveredItemThenANewStallGetsItsOwnRecovery() async throws {
        let h = try SpeechHarness()
        h.channel.accepting = false
        try h.say("s1", "First")
        await h.advance(5)
        #expect(h.stalls == 1)
        let replacement = FakeOutboundChannel(id: 2)
        #expect(h.outbound.attach(replacement))
        #expect(h.speech.saidIDs == ["s1"])
        replacement.accepting = false
        try h.say("s2", "Second")
        await h.advance(5)
        #expect(h.stalls == 2)
        #expect(h.queueIncompletes == 0)
        h.tearDown()
    }

    @Test func timeWithoutAChannelNeverCountsTowardsAStall() async throws {
        let h = try SpeechHarness()
        h.channel.accepting = false
        try h.say("s1", "First")
        await h.advance(1)
        h.outbound.detach()
        await h.advance(10)
        let replacement = FakeOutboundChannel(id: 2)
        #expect(h.outbound.attach(replacement))
        #expect(replacement.accepted.count == 1)
        await h.advance(10)
        #expect(h.stalls == 0)

        // An item never offered to a channel cannot stall either.
        let detached = try SpeechHarness(attached: false)
        try detached.say("s1", "First")
        await detached.advance(10)
        #expect(detached.stalls == 0)
        #expect(detached.outbound.attach(detached.channel))
        #expect(detached.speech.saidIDs == ["s1"])
        h.tearDown()
        detached.tearDown()
    }

    @Test func rejectionOnAClosedChannelOrBeforeCancellationDoesNotStall() async throws {
        let h = try SpeechHarness()
        h.channel.isOpen = false
        try h.say("s1", "First")
        await h.advance(10)
        #expect(h.stalls == 0)

        let cancelled = try SpeechHarness()
        cancelled.channel.accepting = false
        try cancelled.say("s1", "First")
        await cancelled.advance(3)
        cancelled.outbound.close()
        await cancelled.advance(10)
        #expect(cancelled.stalls == 0)
        h.tearDown()
        cancelled.tearDown()
    }

    @Test func nothingIsSentBeforeConfirmationOrOnAnotherInteraction() async throws {
        let h = try SpeechHarness(confirmed: false)
        try h.say("s1", "First")
        #expect(h.channel.accepted.isEmpty)
        let other = FakeOutboundChannel(id: 2, interactionID: "another-interaction")
        #expect(!h.outbound.attach(other))
        h.outbound.confirmAttachment()
        #expect(other.accepted.isEmpty)
        #expect(try spoken(h.channel) == ["First"])
        h.tearDown()
    }

    @Test func budgetOverflowQueuesNoSpeechAndCreatesNoSaidID() async throws {
        let ledgerBound = CallPayloadBudget(limit: CallPayloadAmount(bytes: 1 << 20, batches: 1_024, ledgerEntries: 1))
        let h = try SpeechHarness(budget: ledgerBound)
        #expect(try h.say("s1", "First"))
        #expect(try !h.say("s2", "Second"))
        #expect(h.speechIncompletes == 1)
        #expect(try !h.say("s3", "Third"))
        #expect(h.speechIncompletes == 1)
        #expect(h.speech.saidIDs == ["s1"])
        #expect(try spoken(h.channel) == ["First"])

        let byteBound = CallPayloadBudget(limit: CallPayloadAmount(bytes: 40, batches: 1_024, ledgerEntries: 16))
        let small = try SpeechHarness(budget: byteBound)
        #expect(try !small.say("s1", "This input does not fit in forty bytes"))
        #expect(small.speechIncompletes == 1)
        #expect(small.channel.accepted.isEmpty)
        #expect(small.speech.saidIDs.isEmpty)
        #expect(byteBound.used(by: .detachedSpeech) == .zero)
        #expect(byteBound.used(by: .speechLedger).ledgerEntries == 1)
        h.tearDown()
        small.tearDown()
    }
}

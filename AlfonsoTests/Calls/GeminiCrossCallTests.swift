import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct GeminiCrossCallTests {
    private func pass(_ rig: GeminiSessionRig, cutoff: Int = 600) throws -> GeminiCallComputer.Answer {
        .reply(try GeminiCallComputer.token(expiresAtMs: rig.harness.epoch(cutoff)))
    }

    /// A's surrender waits; B starts and is cancelled before CallKit begins
    /// it; C then waits for A, and only for A's lease work.
    @Test func aCancelledStartInBetweenStillWaitsForTheFirstCallsSurrender() async throws {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["synthetic-call-a", "synthetic-call-c"])
        rig.harness.computer.script(.realtimeToken, [.failure(try GeminiCallComputer.refusal("unavailable", class: "transient"))])
        rig.harness.computer.script(.realtimeCallEnded, [.hold])
        rig.transport.holdNext(CallWire.endLease)
        let barrier = CallLeaseBarrier()

        let a = rig.session(callID: "synthetic-call-a")
        a.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { a.phase == .failed })
        try #require(await realtimeEventually { rig.transport.isHolding(CallWire.endLease) })
        try #require(await realtimeEventually { rig.harness.computer.isHolding(.realtimeCallEnded) })

        barrier.retain(a.cleanup)
        let b = rig.session(callID: "synthetic-call-b")
        let startB = Task { @MainActor in
            await barrier.wait()
            guard !Task.isCancelled else { return }
            b.start(agentID: "synthetic-agent")
        }
        startB.cancel()

        barrier.retain(b.cleanup)
        let c = rig.session(callID: "synthetic-call-c")
        Task { @MainActor in
            await barrier.wait()
            c.start(agentID: "synthetic-agent")
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.grantedCallIDs == ["synthetic-call-a"], "no B or C grant while A's surrender waits")

        rig.transport.release(CallWire.endLease)
        try #require(await realtimeEventually { rig.grantedCallIDs == ["synthetic-call-a", "synthetic-call-c"] })
        #expect(b.phase == .idle)
        #expect(a.companion?.finalOwnerForTesting.isDone == false, "C did not wait for A's Gemini cleanup")
        let methods = rig.computer.methods
        let surrender = try #require(methods.firstIndex(of: CallWire.endLease))
        let secondGrant = try #require(methods.lastIndex(of: CallWire.grant))
        #expect(surrender < secondGrant)
        c.end(agentID: "synthetic-agent")
        await rig.tearDown()
    }

    /// A is cancelled before audio while its lease renewal waits; B starts
    /// at once and its grant waits for A's renewal and surrender.
    @Test func aSuspendedRenewalHoldsTheNextGrantUntilTheSurrender() async throws {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["synthetic-call-a", "synthetic-call-a", "synthetic-call-b"])
        rig.harness.computer.script(.realtimeToken, [try pass(rig), try pass(rig)])
        let barrier = CallLeaseBarrier()
        let a = rig.session(callID: "synthetic-call-a")
        a.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { a.phase == .live && rig.sleeps.contains(.seconds(60)) })
        rig.transport.holdNext(CallWire.grant)
        rig.time.value = 160
        rig.sleeps.wake(.seconds(60))
        try #require(await realtimeEventually { rig.transport.isHolding(CallWire.grant) })
        a.end(agentID: "synthetic-agent")

        barrier.retain(a.cleanup)
        let b = rig.session(callID: "synthetic-call-b")
        Task { @MainActor in
            await barrier.wait()
            b.start(agentID: "synthetic-agent")
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.grantedCallIDs == ["synthetic-call-a"], "the renewal is still held and B has no grant")
        #expect(!rig.computer.methods.contains(CallWire.endLease))

        rig.transport.release(CallWire.grant)
        try #require(await realtimeEventually { rig.grantedCallIDs.last == "synthetic-call-b" })
        let methods = rig.computer.methods
        let surrender = try #require(methods.firstIndex(of: CallWire.endLease))
        #expect(surrender < (try #require(methods.lastIndex(of: CallWire.grant))))
        #expect(rig.grantedCallIDs == ["synthetic-call-a", "synthetic-call-a", "synthetic-call-b"])
        #expect(methods.filter { $0 == CallWire.endLease }.count == 1, "A never started audio, so it surrenders")
        b.end(agentID: "synthetic-agent")
        await rig.tearDown()
    }

    @Test func aNewCallStartsWhileOnlyTheLastCallsFinalIsPending() async throws {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["synthetic-call-a", "synthetic-call-b"])
        rig.harness.computer.script(.realtimeToken, [try pass(rig), try pass(rig)])
        rig.harness.computer.script(.realtimeCallEnded, [.hold])
        let barrier = CallLeaseBarrier()
        let a = rig.session(callID: "synthetic-call-a")
        a.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { a.phase == .live })
        a.markAudioStarted()
        #expect(rig.harness.peers[0].remotePlaying)
        a.end(agentID: "synthetic-agent")
        rig.harness.advance(to: 3)
        try #require(await realtimeEventually { rig.harness.computer.isHolding(.realtimeCallEnded) })

        barrier.retain(a.cleanup)
        let b = rig.session(callID: "synthetic-call-b")
        Task { @MainActor in
            await barrier.wait()
            b.start(agentID: "synthetic-agent")
        }
        try #require(await realtimeEventually { b.phase == .live })
        #expect(a.companion?.finalOwnerForTesting.isDone == false)
        #expect(!rig.computer.methods.contains(CallWire.endLease), "A's audio started, so no surrender")
        b.end(agentID: "synthetic-agent")
        await rig.tearDown()
    }

    /// A's peer stays open for its terminal grace while B's audio starts.
    /// A never plays or sends audio again, and closing it leaves B alone.
    @Test func aRetainedEarlierPeerNeverTouchesTheNextCallsAudio() async throws {
        let h = try await GeminiCallHarness.make()
        h.computer.script(.realtimeToken, [
            .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(600))),
            .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(600))),
        ])
        let a = h.companion(callID: "synthetic-call-a")
        #expect(await a.start().isSuccess)
        a.setAudioAllowed(true)
        let peerA = h.peers[0]
        #expect(peerA.microphoneSending && peerA.remotePlaying)
        a.end(.hangUp)
        #expect(!peerA.closed, "the events channel stays for the terminal grace")
        #expect(!peerA.microphoneSending && !peerA.remotePlaying)

        let b = h.companion(callID: "synthetic-call-b")
        #expect(await b.start().isSuccess)
        b.setAudioAllowed(true)
        let peerB = h.peers[1]
        #expect(peerB.microphoneSending && peerB.remotePlaying)
        a.setAudioAllowed(true)
        try peerA.deliver(GeminiCallHarness.event("output.audio.start"))
        h.advance(to: 3)
        #expect(peerA.closed)
        #expect(!peerA.microphoneSending && !peerA.remotePlaying)
        #expect(peerB.microphoneSending && peerB.remotePlaying, "B stays enabled when A closes")
        b.end(.hangUp)
        await h.tearDown()
    }

    @Test func twoConsecutiveCallsEachSendOneStartAndOneFinal() async throws {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["synthetic-call-a", "synthetic-call-b"])
        rig.harness.computer.script(.realtimeToken, [try pass(rig), try pass(rig)])
        let barrier = CallLeaseBarrier()
        for (index, id) in ["synthetic-call-a", "synthetic-call-b"].enumerated() {
            let session = rig.session(callID: id)
            await barrier.wait()
            session.start(agentID: "synthetic-agent")
            try #require(await realtimeEventually { session.phase == .live })
            session.markAudioStarted()
            session.end(agentID: "synthetic-agent")
            barrier.retain(session.cleanup)
            rig.harness.advance(to: Double(index + 1) * 10)
            try #require(await realtimeEventually { session.companion?.finalOwnerForTesting.isDone == true })
            #expect(CallScreenState(phase: session.phase, gemini: session.isGemini).statusLine(agent: "ALE") == "Call ended")
        }
        let started = rig.harness.computer.sent(.realtimeCallStarted).map { $0["call_id"] }
        #expect(started == [.string("synthetic-call-a"), .string("synthetic-call-b")])
        #expect(rig.harness.finals.map { $0["call_id"] } == [.string("synthetic-call-a"), .string("synthetic-call-b")])
        #expect(rig.harness.bareEnds.isEmpty)
        await rig.tearDown()
    }
}

/// What a Gemini call shows: the existing lines only, never a delivery claim.
@MainActor
@Suite(.serialized)
struct GeminiCallPresentationTests {
    private func line(_ session: CallSession) -> String {
        CallScreenState(phase: session.phase, status: session.status,
                        unavailableReason: session.unavailableReason, serviceCause: session.serviceCause,
                        gemini: session.isGemini).statusLine(agent: "ALE")
    }

    struct Refusal: Sendable, CustomTestStringConvertible {
        let code: String
        let reason: String?
        let cause: CallSession.UnavailableCause?
        let line: String
        var testDescription: String { "\(code) \(reason ?? "-")" }
    }

    @Test(arguments: [
        Refusal(code: "front_unavailable", reason: "synthetic_unknown_reason",
                cause: .front(reason: "synthetic_unknown_reason"), line: "ALE can't take calls right now."),
        Refusal(code: "front_unavailable", reason: "fork_unsupported",
                cause: .front(reason: "fork_unsupported"), line: "ALE can't take calls yet."),
        Refusal(code: "front_unavailable", reason: "fork_refused", cause: .front(reason: "fork_refused"),
                line: "ALE can't take calls right now. Try again in a moment."),
        Refusal(code: "protocol_unsupported", reason: "synthetic_reason", cause: .protocolUnsupported,
                line: "ALE can't take calls right now."),
        Refusal(code: "spend_limit_reached", reason: nil, cause: nil,
                line: "Couldn't start the call: a spending limit was reached."),
        Refusal(code: "invalid_params", reason: nil, cause: nil, line: "Couldn't start the call"),
    ])
    func aRefusedFirstTokenUsesTheExistingLines(_ refusal: Refusal) async throws {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["synthetic-call"])
        rig.harness.computer.script(.realtimeToken, [.failure(try GeminiCallComputer.refusal(
            refusal.code, class: "permanent", reason: refusal.reason))])
        let session = rig.session(callID: "synthetic-call")
        session.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { session.phase != .connecting })
        #expect(session.unavailableCause == refusal.cause)
        if case let .front(reason)? = refusal.cause { #expect(session.unavailableReason == reason) }
        else { #expect(session.unavailableReason == nil) }
        #expect(line(session) == refusal.line)
        #expect(!line(session).contains(refusal.code))
        #expect(rig.harness.peers.isEmpty, "zero vendor opens")
        await rig.tearDown()
    }

    @Test func handOffsStayNeutralAndOnlyAnOutstandingAskShowsAStatus() async throws {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["synthetic-call"])
        rig.harness.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: rig.harness.epoch(600)))])
        let session = rig.session(callID: "synthetic-call")
        session.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { session.phase == .live })
        session.markAudioStarted()
        let peer = rig.harness.peers[0]

        try peer.deliver(GeminiCallHarness.functionCall("synthetic-hand-off", name: "hand_off"))
        try #require(await realtimeEventually { peer.sent.count == 1 })
        #expect(session.status == .started && line(session) == "")
        try rig.harness.computer.push(["call_id": "synthetic-call", "type": "tool_call", "tool": "hand_off", "at_ms": 1])

        rig.harness.computer.script(.realtimeToolCall, [.hold])
        try peer.deliver(GeminiCallHarness.functionCall("synthetic-ask", name: "ask"))
        try #require(await realtimeEventually { session.status == .lookingUp })
        #expect(line(session) == "Looking it up")
        rig.harness.computer.release(.realtimeToolCall, with: .reply(try GeminiCallComputer.standardReply(
            method: FedOperation.realtimeToolCall.rawValue, params: [:])))
        try #require(await realtimeEventually { session.status == .started })
        #expect(line(session) == "")

        session.end(agentID: "synthetic-agent")
        #expect(line(session) == "Call ended")
        #expect(!line(session).contains("Passed to"))
        await rig.tearDown()
    }

    @Test func aRenewalRefusedForTheSpendingLimitShowsTheLiveSpendLine() async throws {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["synthetic-call"])
        rig.harness.computer.script(.realtimeToken, [
            .reply(try GeminiCallComputer.token(expiresAtMs: rig.harness.epoch(120))),
            .failure(try GeminiCallComputer.refusal("spend_limit_reached")),
        ])
        let session = rig.session(callID: "synthetic-call")
        session.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { session.phase == .live })
        rig.harness.speak(at: 50, try #require(session.companion))
        rig.harness.advance(to: 60)
        try #require(await realtimeEventually { session.phase == .ended })
        #expect(line(session) == "The call ended: a spending limit was reached.")
        await rig.tearDown()
    }

    @Test(arguments: ["catalog_withdrawn", "catalog_unchecked"])
    func aCatalogRefusalBeforeAGeminiCallUsesTheCallStartLine(_ reason: String) async throws {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["synthetic-call"])
        rig.harness.computer.script(.realtimeToken, [.failure(CatalogTrustSamples.refusal(reason, method: RealtimeWire.Method.token))])
        let session = rig.session(callID: "synthetic-call")
        session.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { session.phase == .failed })
        #expect(line(session) == (reason == "catalog_withdrawn"
            ? "Couldn't start the call: CortexKit no longer trusts its list of AI models."
            : "Couldn't start the call: CortexKit can't check its list of AI models right now. Try again in a moment."))
        #expect(rig.harness.peers.isEmpty && rig.harness.computer.count(.realtimeToken) == 1)
        await rig.tearDown()
    }

    @Test(arguments: ["catalog_withdrawn", "catalog_unchecked", "catalog_unavailable", "future_reason"])
    func aGeminiCatalogRenewalEndsOnlyForWithdrawalBeforeCutoff(_ reason: String) async throws {
        let rig = try await GeminiSessionRig.make()
        try rig.grants(["synthetic-call"])
        rig.harness.computer.script(.realtimeToken, [
            .reply(try GeminiCallComputer.token(expiresAtMs: rig.harness.epoch(120))),
            .failure(CatalogTrustSamples.refusal(reason, method: RealtimeWire.Method.token)),
        ])
        let session = rig.session(callID: "synthetic-call")
        session.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { session.phase == .live })
        let companion = try #require(session.companion)
        rig.harness.speak(at: 50, companion)
        rig.harness.advance(to: 60)
        if reason == "catalog_withdrawn" {
            try #require(await realtimeEventually { session.phase == .ended })
            #expect(line(session) == "The call ended: CortexKit no longer trusts its list of AI models.")
            #expect(rig.harness.computer.count(.realtimeToken) == 2)
        } else {
            try #require(await realtimeEventually { companion.lastRenewalFailureForTesting == rig.harness.instant(60) })
            #expect(session.phase == .live && line(session) == "")
            rig.harness.advance(to: 69)
            #expect(rig.harness.computer.count(.realtimeToken) == 2)
            rig.harness.advance(to: 70)
            try #require(await realtimeEventually { rig.harness.computer.count(.realtimeToken) == 3 })
            rig.harness.speak(at: 90, companion)
            rig.harness.advance(to: 120)
            try #require(await realtimeEventually { session.phase == .ended })
            #expect(line(session) == "Call ended")
        }
        await rig.tearDown()
    }

    @Test(arguments: [false, true])
    func aGeminiWithdrawalCanArriveOnTheWatchOrAfterVendorFailure(_ fromWatch: Bool) async throws {
        let rig = try await GeminiSessionRig.make()
        let callID = "synthetic-call"
        try rig.grants([callID])
        rig.harness.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: rig.harness.epoch(120)))])
        let failure = CatalogTrustSamples.failure("catalog_withdrawn")
        if !fromWatch {
            let reply = try VoiceSamples.json(["call_id": callID, "status": "ended", "failure": failure])
            rig.harness.computer.script(.realtimeCallEnded, [.reply(reply)])
        }
        let session = rig.session(callID: callID)
        session.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { session.phase == .live && rig.harness.computer.watchOpens == 1 })
        session.markAudioStarted()
        let companion = try #require(session.companion)
        if fromWatch {
            try rig.harness.computer.push(["call_id": callID, "type": "ended", "at_ms": 1, "failure": failure])
        } else {
            try rig.harness.peers[0].deliver(GeminiCallHarness.event("error", ["message": "Synthetic vendor text"]))
        }
        try #require(await realtimeEventually { session.phase == .ended && companion.finalOwnerForTesting.isDone })
        #expect(line(session) == "The call ended: CortexKit no longer trusts its list of AI models.")
        #expect(rig.harness.finals.count == (fromWatch ? 0 : 1))
        await rig.tearDown()
    }

    @Test func geminiCaptionsShowOnlyAttributedTextAndNeverAnOlderLineOverANewerOne() {
        var caption = CallCaption()
        var ordinal: UInt64 = 0
        let budget = CallPayloadBudget()
        func apply(_ kind: GeminiEvent.Kind) {
            ordinal += 1
            let reservation = try! budget.reserve(.zero, for: .decodedEvents)
            caption.apply(gemini: GeminiEvent(ordinal: ordinal, receivedAt: .now, kind: kind, reservation: reservation))
        }
        func transcript(_ phase: GeminiTranscriptEvent.Phase, _ id: String, _ source: GeminiTranscriptEvent.Source,
                        _ type: GeminiTranscriptEvent.TranscriptionType = .absent, _ text: String? = nil) {
            apply(.transcript(GeminiTranscriptEvent(phase: phase, transcriptID: GeminiTranscriptID(id), source: source,
                                                    transcriptionType: type, text: text, hasMalformedMember: false)))
        }
        transcript(.start, "a", .unstated)
        transcript(.delta, "a", .unstated, .final, "Unattributed")
        #expect(caption.text.isEmpty, "no speaker stated yet")
        transcript(.delta, "a", .user, .final, " words")
        #expect(caption.text == "Unattributed words" && caption.speaker == .person)
        transcript(.start, "b", .model)
        transcript(.delta, "b", .unstated, .interim, "Draft")
        #expect(caption.text == "Draft" && caption.speaker == .agent)
        transcript(.delta, "b", .unstated, .final, "Answer")
        #expect(caption.text == "Answer")
        transcript(.stop, "a", .unstated)
        #expect(caption.text == "Answer", "a late stop of an older line does not overwrite a newer one")
        apply(.audioStarted)
        #expect(caption.speaking)
        apply(.interrupted)
        #expect(!caption.speaking && caption.text == "Unattributed words", "the interrupted model caption clears")
        transcript(.start, "c", .unsupported)
        transcript(.delta, "c", .unstated, .final, "Never shown")
        #expect(caption.text == "Unattributed words")
        transcript(.start, "d", .user)
        transcript(.delta, "d", .unstated, .final, "Open")
        #expect(caption.text == "Open")
        caption.replaceGeminiPeer()
        #expect(caption.text == "Unattributed words", "unfinished text is dropped on replacement")
    }
}

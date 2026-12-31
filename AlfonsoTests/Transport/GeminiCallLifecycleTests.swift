import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Starts `companion` in the background and returns the task.
@MainActor
func startInBackground(_ companion: GeminiCallCompanion) -> Task<Result<Void, GeminiStartFailure>, Never> {
    Task { await companion.start() }
}

/// Lets main-actor tasks and the stand-in computer's off-actor work run.
private func settle() async {
    for _ in 0..<5 {
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
@Suite(.serialized)
struct GeminiCallLifecycleTests {
    private typealias H = GeminiCallHarness

    // MARK: Start

    @Test func oneTokenOneOfferAndOneCallStartedCarryTheOriginalReference() async throws {
        let h = try await H.make()
        let companion = try await h.attached()
        #expect(h.computer.count(.realtimeToken) == 1)
        let token = try #require(h.computer.sent(.realtimeToken).first)
        #expect(token["protocols"] == .array([.string("gemini_live")]))
        #expect(token["decision_id"] == .string("synthetic-decision"))
        let peer = try #require(h.peers.first)
        #expect(h.peers.count == 1)
        #expect(peer.posts.map(\.absoluteString) == ["https://synthetic.invalid/connect/1"])
        #expect(h.computer.count(.realtimeCallStarted) == 1)
        let started = try #require(h.computer.sent(.realtimeCallStarted).first)
        #expect(started["call_id"] == .string(H.callID))
        #expect(started["token_ref"] == .string(GeminiCallComputer.tokenRef))
        #expect(started["vendor_session_id"] == .string(GeminiCallComputer.interactionID))
        #expect(!peer.everEnabledAudio, "no audio until CallKit allows it")
        companion.setAudioAllowed(true)
        #expect(peer.microphoneSending && peer.remotePlaying && companion.audioStarted)

        companion.end(.hangUp)
        #expect(peer.mediaStopped && !peer.microphoneSending && !peer.remotePlaying)
        #expect(try peer.sentTypes() == ["interaction.complete"])
        h.advance(to: 3)
        try #require(await realtimeEventually { h.finals.count == 1 })
        #expect(h.bareEnds.isEmpty, "a confirmed call ends with its final, never bare")
        #expect(peer.closed)
        try #require(await realtimeEventually { companion.finalOwnerForTesting.isDone })
        #expect(h.background.active == 0)
        await h.tearDown()
    }

    /// An older computer refuses the member, and then the call wouldn't begin.
    @Test(arguments: [GeminiGateFixture.Catalog.takingLanguage, .full])
    func theLanguageGoesOnlyToAComputerThatTakesIt(_ catalog: GeminiGateFixture.Catalog) async throws {
        let h = try await H.make(catalog: catalog)
        let companion = try await h.attached()
        let languages = h.computer.sent(.realtimeToken).first?["languages"]
        if catalog == .takingLanguage {
            guard case let .array(all) = try #require(languages), case let .string(code) = try #require(all.first) else { throw RealtimeWireError.malformed }
            #expect(all.count == 1 && !code.isEmpty && !code.contains("-"), "only the first language, and no region")
        } else {
            #expect(languages == nil)
        }
        companion.end(.hangUp)
        await h.tearDown()

        func said(_ preferred: String?) -> [String]? { RealtimeWire.saying(language: preferred, in: [:], takesLanguage: true)["languages"] as? [String] }
        #expect(said("tr-TR") == ["tr"] && said("zh-Hans-CN") == ["zh"] && said(nil) == nil)
    }

    @Test(arguments: [true, false])
    func aToolCallBeforeConfirmationTimesOutAndIsAnsweredOnceAfterIt(confirmed: Bool) async throws {
        let h = try await H.make()
        h.modes = [.manual]
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        h.computer.script(.realtimeCallStarted, [.hold])
        let companion = h.companion()
        let start = startInBackground(companion)
        try #require(await realtimeEventually { h.peers.first?.isWaitingToOpen == true })
        let peer = h.peers[0]
        h.advance(to: 1)
        try peer.deliver(H.functionCall("synthetic-tool"))
        try #require(await realtimeEventually { h.asks == [true] })
        h.advance(to: 14)
        try peer.deliver(H.connected)
        peer.becomeReady()
        try #require(await realtimeEventually { h.computer.isHolding(.realtimeCallStarted) })
        h.advance(to: 18)
        #expect(peer.sent.isEmpty, "nothing reaches the vendor before confirmation")
        #expect(h.asks == [true, false], "the result was computed at the deadline")

        if confirmed {
            h.computer.release(.realtimeCallStarted, with: .reply(try GeminiCallComputer.standardReply(
                method: FedOperation.realtimeCallStarted.rawValue,
                params: try #require(h.computer.sent(.realtimeCallStarted).first))))
            #expect(await start.value.isSuccess)
            try #require(await realtimeEventually { peer.sent.count == 1 })
            #expect(try SentFunctionResult(try #require(try peer.sentEvents().first)) == SentFunctionResult(
                callID: "synthetic-tool", name: "ask", isError: true,
                text: "Lookup timed out. Offer to look into it properly instead."))
            h.advance(to: 40)
            #expect(peer.sent.count == 1)
            companion.end(.hangUp)
        } else {
            h.advance(to: 19)
            #expect(startFailure(await start.value) == .failed)
            companion.end(.hangUp)
            h.computer.release(.realtimeCallStarted, with: .reply(try GeminiCallComputer.standardReply(
                method: FedOperation.realtimeCallStarted.rawValue,
                params: try #require(h.computer.sent(.realtimeCallStarted).first))))
            try #require(await realtimeEventually { h.bareEnds.count == 1 })
            #expect(peer.sent.isEmpty && peer.closed)
            #expect(!peer.everEnabledAudio)
        }
        #expect(h.computer.count(.realtimeToolCall) == 0)
        #expect(h.computer.count(.realtimeCallStarted) == 1)
        await h.tearDown()
    }

    /// A module that restarts leaves the computer's catalog for a moment. A
    /// call started just then waits for it, and gives up after ten seconds.
    @Test(arguments: [true, false])
    func aCallWaitsForTheComputersCatalog(comesBack: Bool) async throws {
        let h = try await H.make()
        h.computer.setConnected(false)
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        let companion = h.companion()
        let start = startInBackground(companion)
        // Asked at once, and again when the wait begins to listen.
        try #require(await realtimeEventually { h.computer.proofs >= 2 })
        await settle()
        h.advance(to: 9.9)
        await settle()
        #expect(h.computer.count(.realtimeToken) == 0)
        if comesBack {
            h.computer.setConnected(true)
            #expect(await start.value.isSuccess)
            #expect(h.computer.count(.realtimeToken) == 1 && h.computer.count(.realtimeCallStarted) == 1)
        } else {
            h.advance(to: 10)
            #expect(startFailure(await start.value) == .unreachable)
        }
        companion.end(.hangUp)
        await settle()
        #expect(h.computer.count(.realtimeToken) == (comesBack ? 1 : 0))
        #expect(comesBack || h.computer.count(.realtimeCallEnded) == 0, "nothing was asked for, so nothing is ended")
        await h.tearDown()
    }

    /// Another module's restart replaces the catalog while the call starts.
    /// The request held back by it never left, so it is prepared again.
    @Test(arguments: [FedOperation.realtimeToken, .realtimeCallStarted])
    func aRequestHeldBackByANewCatalogIsPreparedAgain(_ operation: FedOperation) async throws {
        let h = try await H.make()
        let token = GeminiCallComputer.Answer.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))
        let heldBack = GeminiCallComputer.Answer.failure(UndispatchedCallError(ManagementDispatchVeto()))
        h.computer.script(.realtimeToken, operation == .realtimeToken ? [heldBack, token] : [token])
        if operation == .realtimeCallStarted { h.computer.script(.realtimeCallStarted, [heldBack]) }
        let companion = h.companion()
        #expect(await companion.start().isSuccess)
        #expect(h.computer.count(operation) == 2)
        #expect(h.peers.count == 1 && h.peers[0].posts.count == 1)
        companion.end(.hangUp)
        await h.tearDown()
    }

    @Test func aTerminalEventBeforeReadinessAbortsWithoutCallStarted() async throws {
        let h = try await H.make()
        h.modes = [.manual]
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        let companion = h.companion()
        let start = startInBackground(companion)
        try #require(await realtimeEventually { h.peers.first?.isWaitingToOpen == true })
        try h.peers[0].deliver(H.event("interaction.completed", ["interaction_id": GeminiCallComputer.interactionID]))
        #expect(startFailure(await start.value) == .failed)
        companion.end(.hangUp)
        try #require(await realtimeEventually { h.bareEnds.count == 1 })
        #expect(h.computer.count(.realtimeCallStarted) == 0)
        #expect(h.peers[0].closed && !h.peers[0].everEnabledAudio)
        await h.tearDown()
    }

    /// Loss after the offer, loss while call_started waits for a reply that
    /// later succeeds, and a failure before any offer after a possible mint.
    @Test(arguments: ["lossBeforeReadiness", "lossDuringAttach", "noAddress"])
    func aFailureBeforeConfirmationSendsOneGatedBareEnd(_ variant: String) async throws {
        let h = try await H.make()
        let address: String? = variant == "noAddress" ? nil : "https://synthetic.invalid/connect/1"
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120), address: address))])
        if variant == "lossBeforeReadiness" { h.modes = [.fail] }
        if variant == "lossDuringAttach" { h.computer.script(.realtimeCallStarted, [.hold]) }
        let companion = h.companion()
        let start = startInBackground(companion)
        if variant == "lossDuringAttach" {
            try #require(await realtimeEventually { h.computer.isHolding(.realtimeCallStarted) })
            h.peers[0].lose()
        }
        #expect(startFailure(await start.value) == .failed)
        companion.end(.hangUp)
        if variant == "lossDuringAttach" {
            h.computer.release(.realtimeCallStarted, with: .reply(try GeminiCallComputer.standardReply(
                method: FedOperation.realtimeCallStarted.rawValue,
                params: try #require(h.computer.sent(.realtimeCallStarted).first))))
        }
        try #require(await realtimeEventually { h.bareEnds.count == 1 })
        h.advance(to: 30)
        #expect(h.computer.count(.realtimeToken) == 1)
        #expect(h.peers.flatMap(\.posts).count == (variant == "noAddress" ? 0 : 1))
        #expect(h.computer.count(.realtimeCallStarted) == (variant == "lossDuringAttach" ? 1 : 0))
        #expect(h.computer.count(.realtimeCallEnded) == 1)
        #expect(h.bareEnds.first?["call_id"] == .string(H.callID))
        #expect(h.peers.allSatisfy { !$0.everEnabledAudio })
        await h.tearDown()
    }

    @Test func aRemovedPairingVetoesTheBareEnd() async throws {
        let h = try await H.make()
        h.modes = [.fail]
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        let companion = h.companion()
        #expect(startFailure(await companion.start()) == .failed)
        try h.fixture.store.retain(only: [])
        companion.end(.hangUp)
        h.advance(to: 10)
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.computer.count(.realtimeCallEnded) == 0)
        await h.tearDown()
    }

    struct FirstRefusal: Sendable, CustomTestStringConvertible {
        let code: String
        let refusalClass: String?
        let ends: Int
        var testDescription: String { "\(code) \(refusalClass ?? "-") → \(ends)" }
    }

    @Test(arguments: [
        FirstRefusal(code: "protocol_unsupported", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "front_unavailable", refusalClass: nil, ends: 0),
        FirstRefusal(code: "unknown_agent", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "invalid_params", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "spend_limit_reached", refusalClass: nil, ends: 0),
        FirstRefusal(code: "routing_refused", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "call_id_reuse", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "unavailable", refusalClass: "transient", ends: 1),
        FirstRefusal(code: "admission_lapsed", refusalClass: "transient", ends: 1),
        FirstRefusal(code: "admission_lapsed", refusalClass: "permanent", ends: 1),
        FirstRefusal(code: "synthetic_unlisted", refusalClass: nil, ends: 1),
    ])
    func aRefusedFirstTokenOpensNothingAndEndsOnlyAPossibleBinding(_ refusal: FirstRefusal) async throws {
        let h = try await H.make()
        h.computer.script(.realtimeToken, [.failure(try GeminiCallComputer.refusal(refusal.code, class: refusal.refusalClass))])
        let companion = h.companion()
        let failure = startFailure(await companion.start())
        guard case let .refused(received)? = failure else {
            Issue.record("expected a refusal, got \(String(describing: failure))")
            return
        }
        #expect(received.code == refusal.code)
        companion.end(.hangUp)
        if refusal.ends > 0 { try #require(await realtimeEventually { h.bareEnds.count == refusal.ends }) }
        h.advance(to: 10)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallEnded) == refusal.ends)
        #expect(h.computer.count(.realtimeToken) == 1)
        #expect(h.peers.isEmpty && h.computer.count(.realtimeCallStarted) == 0)
        await h.tearDown()
    }

    @Test(arguments: ["notSent", "lost", "malformed"])
    func anUnreadFirstTokenEndsOnlyWhenItMayHaveBeenSent(_ variant: String) async throws {
        let h = try await H.make()
        let answer: GeminiCallComputer.Answer = switch variant {
        case "notSent": .failure(UndispatchedCallError(ManagementDispatchVeto()))
        case "lost": .lost
        default: .reply(Data(#"{"protocol":"gemini_live","expires_at_ms":1.0}"#.utf8))
        }
        // A request that never left is prepared again, up to three times.
        h.computer.script(.realtimeToken, Array(repeating: answer, count: 4))
        let companion = h.companion()
        #expect(startFailure(await companion.start()) == .failed)
        #expect(h.computer.count(.realtimeToken) == (variant == "notSent" ? 3 : 1))
        companion.end(.hangUp)
        let expected = variant == "notSent" ? 0 : 1
        if expected > 0 { try #require(await realtimeEventually { h.bareEnds.count == 1 }) }
        h.advance(to: 10)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallEnded) == expected)
        #expect(h.peers.isEmpty)
        await h.tearDown()
    }

    // MARK: Renewal

    @Test(arguments: [100, 120])
    func aRenewalSchedulesTheNextQueryAtHalfTheRemainingTime(_ expiry: Int) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        let pass = try GeminiCallComputer.token(expiresAtMs: h.epoch(expiry), address: "https://synthetic.invalid/connect/2")
        h.computer.script(.realtimeToken, [.reply(pass), .hold])
        h.speak(at: 50, companion)
        h.advance(to: 59.9)
        #expect(h.computer.count(.realtimeToken) == 1)
        h.advance(to: 60)
        // The renewal is sent and answered on its own task. An equal expiry
        // leaves the cutoff where it was, so wait for the query itself, then
        // let its reply schedule the next one before the clock moves on.
        try #require(await realtimeEventually { h.computer.count(.realtimeToken) == 2 })
        try await Task.sleep(for: .milliseconds(50))
        try #require(await realtimeEventually { companion.passCutoffForTesting == h.instant(Double(expiry)) })
        let next: Double = expiry == 100 ? 80 : 90
        h.advance(to: next - 0.1)
        #expect(h.computer.count(.realtimeToken) == 2)
        h.advance(to: next)
        try #require(await realtimeEventually { h.computer.count(.realtimeToken) == 3 })
        #expect(h.peers.count == 1 && h.peers[0].posts.count == 1, "a renewal alone never opens a peer")
        companion.end(.hangUp)
        await h.tearDown()
    }

    @Test func anEqualRenewalChangesNothingAndAWallClockChangeMovesNoDeadline() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.wallShift.withLock { $0 = 3_600_000 }
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { h.computer.count(.realtimeToken) == 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(companion.passCutoffForTesting == h.instant(120))
        #expect(companion.end == nil)
        companion.end(.hangUp)
        await h.tearDown()
    }

    /// Cutoff 120, a renewal at 60 shortens it to 100, and a renewal in
    /// flight at hang-up answers later with 150: no report or final leaves at
    /// or after 100.
    @Test func theReportingCutoffIsTheOneInForceWhenTheCallEnded() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.computer.script(.realtimeToken, [
            .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(100))), .hold,
        ])
        h.computer.script(.realtimeCallEnded, [.lost, .lost, .lost, .lost])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { companion.passCutoffForTesting == h.instant(100) })
        h.advance(to: 80)
        try #require(await realtimeEventually { h.computer.isHolding(.realtimeToken) })
        h.advance(to: 85)
        companion.end(.hangUp)
        h.computer.release(.realtimeToken, with: .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(150))))
        #expect(companion.reportDeadlineForTesting == h.instant(100))
        h.advance(to: 88)
        try #require(await realtimeEventually { h.finals.count == 1 })
        h.advance(to: 98)
        try #require(await realtimeEventually { h.finals.count == 2 })
        h.advance(to: 140)
        try await Task.sleep(for: .milliseconds(50))
        let late = h.computer.sent.filter {
            ($0.method == FedOperation.realtimeCallEnded.rawValue || $0.method == FedOperation.realtimeCallReport.rawValue)
                && $0.at >= h.instant(100)
        }
        #expect(late.isEmpty)
        #expect(h.finals.count == 2)
        #expect(companion.reportDeadlineForTesting == h.instant(100))
        await h.tearDown()
    }

    @Test(arguments: ["transient", "permanent"])
    func anAdmissionLapseIsTerminalWhateverItsClass(_ refusalClass: String) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.computer.script(.realtimeToken, [.failure(try GeminiCallComputer.refusal("admission_lapsed", class: refusalClass))])
        h.speak(at: 50, companion)
        h.advance(to: 55)
        try h.peers[0].deliver(H.usage(1))
        h.advance(to: 60)
        try #require(await realtimeEventually { h.ends == [.admissionLapsed] })
        #expect(h.peers[0].mediaStopped && h.peers[0].closed)
        h.advance(to: 75)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallReport) == 0)
        #expect(h.computer.count(.realtimeCallEnded) == 0)
        #expect(h.computer.count(.realtimeToken) == 2)
        _ = companion
        await h.tearDown()
    }

    struct RenewalRefusal: Sendable, CustomTestStringConvertible {
        let code: String
        let refusalClass: String?
        let end: GeminiCallEnd?
        var testDescription: String { "\(code) \(refusalClass ?? "-")" }
    }

    @Test(arguments: [
        RenewalRefusal(code: "queue_full", refusalClass: "transient", end: nil),
        // Only this renewal: the call has its permission until that runs out.
        RenewalRefusal(code: "routing_refused", refusalClass: "permanent", end: nil),
        RenewalRefusal(code: "call_id_reuse", refusalClass: "permanent", end: .attachedFailure),
        RenewalRefusal(code: "unavailable", refusalClass: "permanent", end: .attachedFailure),
        RenewalRefusal(code: "unavailable", refusalClass: nil, end: .attachedFailure),
        RenewalRefusal(code: "unavailable", refusalClass: "synthetic", end: .attachedFailure),
        RenewalRefusal(code: "protocol_unsupported", refusalClass: "transient", end: .attachedFailure),
        RenewalRefusal(code: "spend_limit_reached", refusalClass: nil, end: .renewalRefused(.spendingLimit())),
    ])
    func aRefusedRenewalRetriesOnlyATransientClass(_ refusal: RenewalRefusal) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.computer.script(.realtimeToken, [
            .failure(try GeminiCallComputer.refusal(refusal.code, class: refusal.refusalClass)),
            .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(110))),
        ])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { h.computer.count(.realtimeToken) == 2 })
        if let end = refusal.end {
            try #require(await realtimeEventually { h.ends == [end] })
            h.advance(to: 75)
            #expect(h.computer.count(.realtimeToken) == 2)
        } else {
            try await Task.sleep(for: .milliseconds(50))
            #expect(h.ends.isEmpty)
            h.advance(to: 69.9)
            #expect(h.computer.count(.realtimeToken) == 2)
            h.advance(to: 70)
            try #require(await realtimeEventually { companion.passCutoffForTesting == h.instant(110) })
            #expect(h.computer.count(.realtimeToken) == 3)
            #expect(h.peers.count == 1, "a recovered renewal makes no new offer")
            companion.end(.hangUp)
        }
        await h.tearDown()
    }

    @Test func aRenewalForAnotherInteractionEndsTheCall() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(
            expiresAtMs: h.epoch(150), interactionID: "synthetic-other-interaction"))])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { h.ends == [.attachedFailure] })
        #expect(companion.passCutoffForTesting == h.instant(120), "a mismatched pass buys no time")
        await h.tearDown()
    }

    // MARK: Reconnect

    @Test(arguments: [100, 120, 150])
    func aLostPeerReopensTheSameInteractionWithTheNewestUnusedPass(_ expiry: Int) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        companion.setMuted(true)
        companion.setAudioAllowed(true)
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(
            expiresAtMs: h.epoch(expiry), address: "https://synthetic.invalid/connect/2"))])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { companion.passCutoffForTesting == h.instant(Double(expiry)) })
        #expect(h.peers.count == 1 && h.peers[0].posts.count == 1, "no offer while connected")
        h.advance(to: 61)
        h.peers[0].lose()
        try #require(await realtimeEventually { h.peers.count == 2 && h.peers[1].isOpen })
        #expect(h.previousPeerClosedAtCreation == [true, true], "the old peer closed before the new one")
        #expect(h.peers[1].posts.map(\.absoluteString) == ["https://synthetic.invalid/connect/2"])
        #expect(h.computer.count(.realtimeCallStarted) == 1)
        #expect(h.computer.count(.realtimeToken) == 2)
        #expect(h.peers[1].microphoneMuted && h.peers[1].remotePlaying, "mute carries over; audio resumes")
        #expect(!h.peers[0].remotePlaying)
        companion.end(.hangUp)
        await h.tearDown()
    }

    @Test func aReconnectWithoutAPassAsksForOneAndAFailedReopenEndsTheCall() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.modes = [.fail]
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(
            expiresAtMs: h.epoch(120), address: "https://synthetic.invalid/connect/2"))])
        h.advance(to: 20)
        h.peers[0].lose()
        try #require(await realtimeEventually { h.ends == [.attachedFailure] })
        #expect(h.computer.count(.realtimeToken) == 2)
        #expect(h.peers.count == 2 && h.peers[1].posts.count == 1, "one reopen, no loop")
        #expect(h.computer.count(.realtimeCallStarted) == 1)
        h.advance(to: 3)
        _ = companion
        await h.tearDown()
    }

    // MARK: Ending

    @Test(arguments: ["error", "mismatch"])
    func aVendorFailureClosesThePeerAtOnceAndSendsOnlyAcceptedReports(_ variant: String) async throws {
        let h = try await H.make()
        _ = try await h.attached()
        let peer = h.peers[0]
        h.advance(to: 1)
        try peer.deliver(H.usage(7))
        try peer.deliver(variant == "error"
            ? H.event("error", ["message": "SYNTHETIC VENDOR TEXT"])
            : H.event("interaction.status_update", ["interaction_id": "synthetic-other-interaction"]))
        try #require(await realtimeEventually { h.ends == [.vendorFailure] })
        #expect(peer.closed && peer.sent.isEmpty, "no interaction.complete and no grace")
        try #require(await realtimeEventually { h.finals.count == 1 })
        let final = try #require(h.finals.first)
        guard case let .object(body)? = final["final"], case let .array(reports)? = body["reports"],
              case let .object(report)? = reports.first, case let .array(usage)? = report["usage"] else {
            Issue.record("the final carries no report")
            return
        }
        #expect(reports.count == 1 && usage.count == 1)
        await h.tearDown()
    }

    @Test func aGoogleEndContributesItsUsageToTheFinal() async throws {
        let h = try await H.make()
        _ = try await h.attached()
        let peer = h.peers[0]
        h.advance(to: 2)
        try peer.deliver(H.usage(3, type: "interaction.completed"))
        try #require(await realtimeEventually { h.ends == [.ordinary] })
        #expect(peer.sent.isEmpty, "no interaction.complete after the vendor's own end")
        try #require(await realtimeEventually { h.finals.count == 1 })
        guard case let .object(body)? = h.finals[0]["final"], case let .array(reports)? = body["reports"],
              case let .object(report)? = reports.first, case let .array(usage)? = report["usage"],
              case let .object(event)? = usage.first else {
            Issue.record("the final carries no usage")
            return
        }
        #expect(event["event_type"] == .string("interaction.completed"))
        await h.tearDown()
    }

    @Test func theTerminalGraceAdmitsOnlyUsageForThreeSeconds() async throws {
        let h = try await H.make()
        let companion = try await h.attached()
        let peer = h.peers[0]
        h.advance(to: 5)
        companion.end(.hangUp)
        #expect(try peer.sentTypes() == ["interaction.complete"])
        try peer.deliver(H.functionCall("synthetic-late-tool"))
        try peer.deliver(H.usage(4))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!peer.closed)
        h.advance(to: 7.9)
        #expect(h.finals.isEmpty)
        h.advance(to: 8)
        #expect(peer.closed)
        try #require(await realtimeEventually { h.finals.count == 1 })
        #expect(h.computer.count(.realtimeToolCall) == 0)
        #expect(try peer.sentTypes() == ["interaction.complete"], "no result on an ending call")
        await h.tearDown()
    }

    @Test func aComputerEndedCallGetsNoFurtherWrites() async throws {
        let h = try await H.make()
        _ = try await h.attached()
        try #require(await realtimeEventually { h.computer.watchOpens == 1 })
        try h.peers[0].deliver(H.usage(2))
        try await Task.sleep(for: .milliseconds(20))
        let causes: [[String: any Sendable]] = [["code": "spending_unsettled", "group": "connection"]]
        try h.computer.push(["call_id": H.callID, "type": "ended", "at_ms": 1, "causes": causes,
                             "failure": ["code": "spending_unsettled"] as [String: any Sendable]])
        try #require(await realtimeEventually { h.ends.count == 1 })
        guard case let .computerEnded(cause, told) = h.ends[0] else { Issue.record("the computer didn't end it"); return }
        #expect(cause == nil && told?.trouble(on: nil)?.first.code == "spending_unsettled")
        h.advance(to: 40)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallEnded) == 0)
        #expect(h.computer.count(.realtimeCallReport) == 0)
        await h.tearDown()
    }

    @Test(arguments: [50.0, 130.0])
    func aReturnToTheForegroundResumesTheSameFinalOnlyBeforeTheCutoff(_ returnAt: Double) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.advance(to: 5)
        try h.peers[0].deliver(H.usage(5))
        try await Task.sleep(for: .milliseconds(20))
        h.computer.setConnected(false)
        try await Task.sleep(for: .milliseconds(20))
        companion.end(.hangUp)
        h.advance(to: 8)
        try #require(await realtimeEventually { h.background.active == 1 })
        h.background.expire()
        #expect(h.background.active == 0)
        h.computer.setConnected(true)
        h.advance(to: returnAt)
        h.background.returnToForeground()
        if returnAt < 120 {
            // On a slow machine the proof of the connection can fail once. The owner asks again two seconds later.
            var second = returnAt
            try #require(await realtimeEventually {
                if h.finals.isEmpty, second < 70 {
                    second += 0.1
                    h.advance(to: second)
                }
                return h.finals.count == 1
            }, """
            \(h.finals.count) finals, \(h.computer.count(.realtimeCallEnded)) sent, background tasks \(h.background.begun) begun, \
            \(h.background.active) active
            """)
            #expect(h.computer.count(.realtimeCallReport) == 0)
        } else {
            try await Task.sleep(for: .milliseconds(100))
            #expect(h.computer.count(.realtimeCallEnded) == 0)
        }
        #expect(h.background.ended.count == h.background.begun, "each background task ends exactly once")
        await h.tearDown()
    }

    /// iOS brings the app back before its connection. The person doesn't have to leave the app once more for the last report to go out.
    @Test func theFinalGoesOutWhenTheConnectionComesBackAfterTheApp() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.advance(to: 5)
        try h.peers[0].deliver(H.usage(5))
        try await Task.sleep(for: .milliseconds(20))
        h.computer.setConnected(false)
        try await Task.sleep(for: .milliseconds(20))
        companion.end(.hangUp)
        h.advance(to: 8)
        try #require(await realtimeEventually { h.background.active == 1 })
        h.background.expire()
        h.advance(to: 50)
        h.background.returnToForeground()
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.finals.isEmpty)
        h.computer.setConnected(true)
        var second = 50.0
        #expect(await realtimeEventually {
            if h.finals.isEmpty, second < 70 {
                second += 1
                h.advance(to: second)
            }
            return h.finals.count == 1
        })
        #expect(h.background.ended.count == h.background.begun, "each background task ends exactly once")
        await h.tearDown()
    }

    // MARK: Activity

    @Test func usageAloneDoesNotKeepACallAliveButSpeechDoes() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 600)
        h.advance(to: 30)
        try h.peers[0].deliver(H.usage(1))
        try h.peers[0].deliver(H.event("interaction.status_update", ["status": "synthetic"]))
        h.advance(to: 50)
        companion.noteActivity()
        h.advance(to: 109.9)
        #expect(h.ends.isEmpty)
        h.advance(to: 110)
        #expect(h.ends == [.ordinary])
        await h.tearDown()
    }

    @Test func theOneHourLimitHoldsWhileReconnectingWithoutResettingItsOrigin() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 4_000)
        h.computer.script(.realtimeToken, [.hold])
        h.speak(at: 50, companion)
        h.advance(to: 100)
        h.peers[0].lose()
        try #require(await realtimeEventually { h.computer.isHolding(.realtimeToken) })
        var second = 150.0
        while second < 3_600 {
            companion.noteActivity()
            h.advance(to: second)
            second += 50
        }
        companion.noteActivity()
        h.advance(to: 3_599.9)
        #expect(h.ends.isEmpty)
        h.advance(to: 3_600)
        #expect(h.ends == [.ordinary])
        #expect(companion.elapsedSeconds == 3_600)
        await h.tearDown()
    }

    // MARK: Pairing and account

    @Test(arguments: ["pairing", "account"])
    func losingThePairingOrAccountStopsAnIdleCallAndVetoesItsWrites(_ variant: String) async throws {
        let h = try await H.make()
        let companion = try await h.attached()
        companion.setAudioAllowed(true)
        try h.peers[0].deliver(H.usage(1))
        try await Task.sleep(for: .milliseconds(20))
        if variant == "pairing" {
            try h.fixture.store.retain(only: [])
        } else {
            let deletion = h.fixture.client.accountDeletionGate
            deletion.reportDeleted(accountID: nil, generation: try deletion.activeGeneration())
        }
        try #require(await realtimeEventually { h.ends == [.pairingLost] })
        #expect(h.peers[0].mediaStopped && !h.peers[0].microphoneSending)
        h.advance(to: 60)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallReport) == 0)
        #expect(h.computer.count(.realtimeCallEnded) == 0)
        await h.tearDown()
    }
}

// MARK: - Pass clock

@Suite struct GeminiPassClockTests {
    private let anchor = ContinuousClock.now
    private let epoch: UInt64 = 1_800_000_000_000

    @Test func deadlinesComeFromOneAnchorAndIgnoreLaterWallClockReads() {
        var clock = GeminiPassClock(anchor: anchor, anchorEpochMs: epoch)
        #expect(clock.instant(forEpochMs: epoch + 120_000) == anchor + .seconds(120))
        #expect(clock.epochMs(at: anchor + .seconds(30)) == epoch + 30_000)
        // `accept` is mutating, which #expect can't call directly.
        let expired = clock.accept(expiresAtMs: epoch + 10_000, at: anchor + .seconds(10))
        #expect(!expired, "an expired pass is refused")
        #expect(clock.cutoff == nil)
        let live = clock.accept(expiresAtMs: epoch + 120_000, at: anchor)
        #expect(live)
        #expect(clock.cutoff == anchor + .seconds(120))
    }

    @Test func renewalsMoveTheCutoffEitherWayAndScheduleAtHalfTheRemainingTime() {
        var clock = GeminiPassClock(anchor: anchor, anchorEpochMs: epoch)
        _ = clock.accept(expiresAtMs: epoch + 120_000, at: anchor)
        #expect(clock.nextRenewal(after: anchor) == anchor + .seconds(60))
        _ = clock.accept(expiresAtMs: epoch + 100_000, at: anchor + .seconds(60))
        #expect(clock.cutoff == anchor + .seconds(100))
        #expect(clock.nextRenewal(after: anchor + .seconds(60)) == anchor + .seconds(80))
        _ = clock.accept(expiresAtMs: epoch + 120_000, at: anchor + .seconds(60))
        #expect(clock.nextRenewal(after: anchor + .seconds(60)) == anchor + .seconds(90))
        _ = clock.accept(expiresAtMs: epoch + 120_000, at: anchor + .seconds(110))
        #expect(clock.nextRenewal(after: anchor + .seconds(110)) == anchor + .seconds(120),
                "never sooner than ten seconds after the reply")
        #expect(clock.nextRenewal(after: anchor + .seconds(120)) == nil)
    }
}

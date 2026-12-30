import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The lease, the route and the screen's state, which `CallSession` keeps for
/// every call. What only a Gemini or only a GPT-Live call does is tested with
/// each of them. The calls here are Gemini calls unless a test says otherwise.
@MainActor
@Suite(.serialized)
struct CallSessionTests {
    private static let callID = "invented-call"
    private static let agentID = "synthetic-agent"

    /// A lease reply recorded from the computer, for this suite's call.
    private func permission(_ name: String) throws -> Data {
        var lease = try VoiceSamples.object(CallSamples.body(name, set: "head-reader-v3"))
        var row = try #require(lease["lease"] as? [String: Any])
        row["agent_id"] = Self.agentID
        row["call_id"] = Self.callID
        lease["lease"] = row
        return try VoiceSamples.json(lease)
    }

    private func setup(routed: Bool = false, microphone: Bool = true) async throws -> (GeminiSessionRig, CallSession) {
        let rig = try await GeminiSessionRig.make()
        rig.computer.answer(CallWire.grant, [.reply(try permission("call-grant"))])
        rig.harness.computer.script(.realtimeToken, [
            .reply(try GeminiCallComputer.token(expiresAtMs: rig.harness.epoch(600)))])
        return (rig, rig.session(callID: Self.callID, routed: routed, microphone: microphone))
    }

    /// Starts the call and waits until it is live and its audio plays.
    private func live(_ rig: GeminiSessionRig, _ session: CallSession) async throws -> FakeGeminiPeer {
        session.start(agentID: Self.agentID)
        try #require(await realtimeEventually { session.phase == .live && rig.sleeps.contains(.seconds(60)) })
        session.markAudioStarted()
        return try #require(rig.harness.peers.first)
    }

    private func finish(_ rig: GeminiSessionRig, _ session: CallSession) async {
        session.end(agentID: Self.agentID)
        await session.cleanup?.value
        await rig.tearDown()
    }

    // MARK: Route

    /// The route is asked for under the lease, with the recorded request, and
    /// the token query names the model and decision that came back.
    @Test(arguments: ["gemini-live-1", "gemini-live-duplex-1"])
    func theRoutedModelAndDecisionGoIntoTheToken(_ model: String) async throws {
        let (rig, session) = try await setup(routed: true)
        rig.computer.answer(RealtimeWire.Method.select, [.reply(GeminiSessionRig.route(model))])
        rig.harness.computer.script(.realtimeToken, [
            .reply(try GeminiCallComputer.token(expiresAtMs: rig.harness.epoch(600), model: model))])
        session.start(agentID: Self.agentID)
        try #require(await realtimeEventually { session.phase == .live })
        #expect(rig.computer.methods == [CallWire.grant, RealtimeWire.Method.select])
        let request = try #require(rig.computer.params(of: RealtimeWire.Method.select).first)
        let sample = try VoiceSamples.routingPair("voice-front-token-realtime")
        let expected = try #require((sample["request"] as? [String: Any])?["params"] as? [String: Any])
        #expect(try VoiceSamples.sameJSON(request, expected))
        let token = try #require(rig.harness.computer.sent(.realtimeToken).first)
        #expect(token["model"] == .string(model) && token["decision_id"] == .string("synthetic-decision"))
        #expect(token["purpose"] == .string("voice_front"))
        await finish(rig, session)
    }

    /// An OpenAI model that isn't GPT-Live and a Gemini model this phone
    /// doesn't know both end the call before a token is asked for.
    @Test(arguments: [nil, "gemini-live-2", "gemini-live-duplex-2"] as [String?])
    func anUnsupportedRouteAsksForNoToken(_ geminiModel: String?) async throws {
        let (rig, session) = try await setup(routed: true)
        let route = try geminiModel.map(GeminiSessionRig.route) ?? VoiceSamples.routingReply("voice-front-token-realtime")
        rig.computer.answer(RealtimeWire.Method.select, [.reply(route)])
        session.start(agentID: Self.agentID)
        try #require(await realtimeEventually { session.phase != .connecting })
        #expect(session.phase == .unavailable && session.unavailableCause == .unsupportedSelection)
        #expect(CallScreenState(phase: session.phase).statusLine(agent: "ALE") == "ALE can't take calls right now.")
        await session.cleanup?.value
        #expect(rig.computer.methods == [CallWire.grant, RealtimeWire.Method.select, CallWire.endLease])
        #expect(rig.harness.computer.sent.isEmpty && rig.harness.peers.isEmpty)
        await rig.tearDown()
    }

    @Test func noRouteUsesTheAgentNamedRefusalAndNeverMintsAToken() async throws {
        let (rig, session) = try await setup(routed: true)
        rig.computer.answer(RealtimeWire.Method.select, [.failure(try VoiceSamples.routingRefusal("dictation-token-no-engine"))])
        session.start(agentID: Self.agentID)
        #expect(await realtimeEventually { session.phase == .unavailable })
        #expect(CallScreenState(phase: session.phase).statusLine(agent: "ALE") == "ALE can't take calls right now.")
        await session.cleanup?.value
        #expect(rig.harness.computer.sent.isEmpty)
        #expect(rig.computer.methods.contains(CallWire.endLease))
        await rig.tearDown()
    }

    // MARK: Refusals

    @Test(arguments: [false, true])
    func theSpendingLimitRefusesACallBeforeItStarts(_ hasCard: Bool) async throws {
        let (rig, session) = try await setup()
        let refusal = FedManagementClient.moduleSource(for: RealtimeWire.Method.token).attributing(
            try MediaSpendingSamples.refusal("call-key-refused", addingCard: hasCard ? "example-card" : nil))
        rig.harness.computer.script(.realtimeToken, [.failure(refusal)])
        session.start(agentID: Self.agentID)
        try #require(await realtimeEventually { session.phase == .failed })
        await session.cleanup?.value
        let state = CallScreenState(phase: session.phase, serviceCause: session.serviceCause)
        #expect(state.statusLine(agent: "ALE") == (hasCard
            ? "Couldn't start the call: a spending limit was reached. Approve the card, then call again."
            : "Couldn't start the call: a spending limit was reached."))
        #expect(rig.harness.peers.isEmpty && rig.harness.computer.count(.realtimeToken) == 1)
        #expect(rig.computer.methods.contains(CallWire.endLease))
        await rig.tearDown()
    }

    @Test func aCallThatWouldSendAVoiceAwayNamesTheSetting() async throws {
        let (rig, session) = try await setup()
        rig.harness.computer.script(.realtimeToken, [.failure(CatalogTrustSamples.refusal(
            "", method: RealtimeWire.Method.token, code: "privacy_local_only"))])
        session.start(agentID: Self.agentID)
        try #require(await realtimeEventually { session.phase == .failed })
        await session.cleanup?.value
        let screen = CallScreenState(phase: session.phase, serviceCause: session.serviceCause)
        #expect(screen.statusLine(agent: "ALE") == "Calls are off here: a setting keeps your voice on your devices.")
        #expect(rig.harness.peers.isEmpty && rig.harness.computer.count(.realtimeToken) == 1)
        await rig.tearDown()
    }

    @Test(arguments: ["catalog_withdrawn", "catalog_unchecked", "catalog_unavailable", "future_reason", "wrong_code"])
    func aCatalogKeyRefusalUsesOnlyRecognizedReasons(_ reason: String) async throws {
        let (rig, session) = try await setup()
        let code = reason == "wrong_code" ? "vendor_unavailable" : "engine_unavailable"
        let refusal = CatalogTrustSamples.refusal(reason == "wrong_code" ? "catalog_withdrawn" : reason,
                                                 method: RealtimeWire.Method.token, code: code)
        rig.harness.computer.script(.realtimeToken, [.failure(refusal)])
        session.start(agentID: Self.agentID)
        try #require(await realtimeEventually { session.phase == .failed })
        await session.cleanup?.value
        let screen = CallScreenState(phase: session.phase, serviceCause: session.serviceCause)
        let line = switch reason {
        case "catalog_withdrawn": "Couldn't start the call: CortexKit no longer trusts its list of AI models."
        case "catalog_unchecked": "Couldn't start the call: CortexKit can't check its list of AI models right now. Try again in a moment."
        default: "Couldn't start the call"
        }
        #expect(screen.statusLine(agent: "ALE") == line)
        #expect(rig.harness.peers.isEmpty && rig.harness.computer.count(.realtimeToken) == 1)
        await rig.tearDown()
    }

    @Test func deniedMicrophoneShowsPermissionCopyWithoutAskingTheComputer() async throws {
        let (rig, session) = try await setup(microphone: false)
        session.start(agentID: Self.agentID)
        #expect(await realtimeEventually { session.phase != .connecting })
        #expect(CallScreenState(phase: session.phase).statusLine(agent: "ALE")
                == "Alfonso needs the microphone for calls. Turn it on in Settings.")
        await session.cleanup?.value
        #expect(rig.computer.methods.isEmpty && rig.harness.computer.sent.isEmpty)
        await rig.tearDown()
    }

    // MARK: Lease

    @Test func preAudioFailureSurrendersTheCallScopedLease() async throws {
        let (rig, session) = try await setup()
        rig.harness.modes = [.fail]
        session.start(agentID: Self.agentID)
        #expect(await realtimeEventually { session.phase == .failed })
        await session.cleanup?.value
        let ends = rig.computer.params(of: CallWire.endLease)
        #expect(ends.count == 1)
        #expect(ends.first?["call_id"] as? String == Self.callID)
        #expect(ends.first?["purpose"] as? String == "voice_front")
        #expect(rig.harness.computer.count(.realtimeCallStarted) == 0)
        await rig.tearDown()
    }

    @Test func renewalUsesTheSameCallAndStopsAtHangup() async throws {
        let (rig, session) = try await setup()
        _ = try await live(rig, session)
        rig.sleeps.wake(.seconds(60))
        #expect(await realtimeEventually { rig.computer.params(of: CallWire.grant).count == 2 })
        #expect(rig.grantedCallIDs == [Self.callID, Self.callID])
        session.end(agentID: Self.agentID)
        await session.cleanup?.value
        rig.sleeps.wake(.seconds(60))
        #expect(rig.computer.params(of: CallWire.grant).count == 2)
        #expect(!rig.computer.methods.contains(CallWire.endLease), "Colliculus ends the lease after transcript delivery")
        await rig.tearDown()
    }

    @Test func aRefusedGrantNeverMintsATokenOrSurrendersAnotherLease() async throws {
        let (rig, session) = try await setup()
        rig.computer.answer(CallWire.grant, [.failure(FedFailure.moduleError(code: "head_reader_call_ended"))])
        session.start(agentID: Self.agentID)
        #expect(await realtimeEventually { session.phase == .failed })
        await session.cleanup?.value
        #expect(rig.computer.methods == [CallWire.grant])
        #expect(rig.harness.computer.sent.isEmpty)
        await rig.tearDown()
    }

    @Test(arguments: [false, true])
    func waitingForTheGrantReplyUsesUpPartOfTheCallPermission(renewal: Bool) async throws {
        let (rig, session) = try await setup()
        let time = rig.time
        let delayed = RealtimeComputer.Answer.delayedReply(try permission(renewal ? "call-renew" : "call-grant")) {
            time.value += 20
        }
        if !renewal { rig.computer.answer(CallWire.grant, [delayed]) }
        session.start(agentID: Self.agentID)
        try #require(await realtimeEventually { session.phase == .live })
        session.markAudioStarted()
        if renewal {
            try #require(await realtimeEventually { rig.sleeps.contains(.seconds(60)) && rig.sleeps.contains(.seconds(110)) })
            rig.computer.answer(CallWire.grant, [delayed])
            time.value = 160
            rig.sleeps.wake(.seconds(60))
        }
        // Waiting 20 seconds for the reply leaves 40 seconds until renewal
        // and 90 until the phone must end the call without a new permission.
        try #require(await realtimeEventually { rig.sleeps.contains(.seconds(40)) && rig.sleeps.contains(.seconds(90)) })
        #expect(time.value == (renewal ? 180 : 120))
        time.value += 90
        rig.sleeps.wake(.seconds(90))
        try #require(await realtimeEventually { session.phase == .ended })
        #expect(rig.harness.peers[0].mediaStopped)
        await finish(rig, session)
    }

    @Test func aGrantThatArrivesAtTheCutoffCannotStartACall() async throws {
        let (rig, session) = try await setup()
        let time = rig.time
        rig.computer.answer(CallWire.grant, [.delayedReply(try permission("call-grant")) { time.value += 110 }])
        session.start(agentID: Self.agentID)
        try #require(await realtimeEventually { session.phase != .connecting })
        #expect(session.phase == .failed)
        await session.cleanup?.value
        #expect(rig.computer.methods == [CallWire.grant, CallWire.endLease])
        #expect(rig.harness.computer.sent.isEmpty)
        await rig.tearDown()
    }

    @Test func aConfirmationCannotWinARaceWithAnExpiredPermission() async throws {
        let (rig, session) = try await setup()
        rig.harness.computer.script(.realtimeCallStarted, [.hold])
        var confirmed = false
        session.onConfirmed = { confirmed = true }
        session.start(agentID: Self.agentID)
        try #require(await realtimeEventually { rig.harness.computer.isHolding(.realtimeCallStarted) })
        rig.time.value += 111
        let started = try #require(rig.harness.computer.sent(.realtimeCallStarted).first)
        rig.harness.computer.release(.realtimeCallStarted, with: .reply(try GeminiCallComputer.standardReply(
            method: FedOperation.realtimeCallStarted.rawValue, params: started)))
        try #require(await realtimeEventually { session.phase != .connecting })
        #expect(session.phase == .failed && !confirmed)
        #expect(rig.harness.peers[0].mediaStopped)
        await finish(rig, session)
    }

    @Test func transientLeaseFailureRetriesAndSuccessfulRenewalRestartsTheGraceDeadline() async throws {
        let (rig, session) = try await setup()
        let peer = try await live(rig, session)
        rig.computer.answer(CallWire.grant, [.lost, .reply(try permission("call-renew"))])
        rig.time.value = 160
        rig.sleeps.wake(.seconds(60))
        try #require(await realtimeEventually { rig.sleeps.contains(.seconds(10)) })
        #expect(session.phase == .live && !peer.mediaStopped)
        rig.time.value = 170
        rig.sleeps.wake(.seconds(10))
        #expect(await realtimeEventually {
            rig.computer.params(of: CallWire.grant).count == 3 && rig.sleeps.contains(.seconds(60))
        })
        #expect(session.phase == .live)
        rig.time.value = 279
        rig.sleeps.wake(.seconds(110))
        #expect(await realtimeEventually { rig.sleeps.contains(.seconds(1)) })
        #expect(session.phase == .live)
        rig.time.value = 280
        rig.sleeps.wake(.seconds(1))
        #expect(await realtimeEventually { session.phase == .ended })
        #expect(peer.mediaStopped)
        await session.cleanup?.value
        #expect(!rig.computer.methods.contains(CallWire.endLease))
        await rig.tearDown()
    }

    @Test func repeatedLeaseFailuresRetryEveryTenSecondsUntilTheGraceDeadline() async throws {
        let (rig, session) = try await setup()
        let peer = try await live(rig, session)
        rig.computer.answer(CallWire.grant, [.lost])
        rig.time.value = 160
        rig.sleeps.wake(.seconds(60))
        #expect(await realtimeEventually { rig.sleeps.contains(.seconds(10)) })
        for (index, seconds) in [170.0, 180, 190, 200].enumerated() {
            rig.time.value = seconds
            rig.sleeps.wake(.seconds(10))
            #expect(await realtimeEventually { rig.computer.params(of: CallWire.grant).count == index + 3
                && rig.sleeps.contains(.seconds(10)) })
            #expect(session.phase == .live && !peer.mediaStopped)
        }
        rig.time.value = 209
        rig.sleeps.wake(.seconds(110))
        #expect(await realtimeEventually { rig.sleeps.contains(.seconds(1)) })
        #expect(session.phase == .live)
        rig.time.value = 210
        rig.sleeps.wake(.seconds(1))
        #expect(await realtimeEventually { session.phase == .ended })
        #expect(peer.mediaStopped)
        #expect(rig.computer.params(of: CallWire.grant).count == 6)
        await finish(rig, session)
    }

    @Test func aHungRenewalCannotKeepAudioOpenPastTheGraceDeadline() async throws {
        let (rig, session) = try await setup()
        let peer = try await live(rig, session)
        rig.computer.answer(CallWire.grant, [.hang])
        rig.time.value = 160
        rig.sleeps.wake(.seconds(60))
        #expect(await realtimeEventually { rig.computer.params(of: CallWire.grant).count == 2 })
        #expect(session.phase == .live)
        rig.time.value = 210
        rig.sleeps.wake(.seconds(110))
        #expect(await realtimeEventually { session.phase == .ended })
        #expect(peer.mediaStopped)
        await finish(rig, session)
    }

    @Test func aDefiniteRenewalRefusalEndsImmediatelyWithoutRetry() async throws {
        let (rig, session) = try await setup()
        let peer = try await live(rig, session)
        rig.computer.answer(CallWire.grant, [.failure(FedFailure.moduleError(code: "head_reader_call_ended"))])
        rig.time.value = 160
        rig.sleeps.wake(.seconds(60))
        #expect(await realtimeEventually { session.phase == .ended })
        await session.cleanup?.value
        #expect(peer.mediaStopped)
        #expect(!rig.sleeps.contains(.seconds(10)))
        #expect(rig.computer.params(of: CallWire.grant).count == 2)
        await rig.tearDown()
    }

    // MARK: Meter and mute on a GPT-Live call

    @Test func theMeterDeliversUnscaledInboundLevelsEveryHundredMillisecondsWhileSpeaking() async throws {
        let rig = try await GPTLiveRig.make()
        var samples: [Float] = []
        rig.session.onRemoteSpeakingLevel = { samples.append($0) }
        let peer = try await rig.live()
        let interval: Duration = .milliseconds(100)
        try #require(await realtimeEventually { rig.sleeps.contains(interval) })
        #expect(samples.isEmpty)

        peer.local = 0.875
        let levels: [CGFloat] = [0.03125, 0.0625, 0.0625]
        for (index, level) in levels.enumerated() {
            peer.remote = level
            rig.sleeps.wake(interval)
            try #require(await realtimeEventually { samples.count == index + 1 && rig.sleeps.contains(interval) })
        }
        #expect(samples == levels.map { Float($0) })

        // Half a second after the agent was last heard it no longer speaks.
        peer.remote = 0
        rig.harness.clock.shift(by: .milliseconds(600))
        rig.sleeps.wake(interval)
        try #require(await realtimeEventually { !rig.session.caption.speaking && rig.sleeps.contains(interval) })
        #expect(samples.count == 3)
        await rig.tearDown()
        #expect(samples.count == 3)
    }

    @Test func quietMeterTicksOnlyPublishAChangedDisplayedSecond() async throws {
        let rig = try await GPTLiveRig.make()
        let peer = try await rig.live()
        let interval: Duration = .milliseconds(100)
        try #require(await realtimeEventually { rig.sleeps.contains(interval) })
        var redraws = 0
        rig.session.onChange = { redraws += 1 }
        for step in [100, 100, 400, 350] {
            rig.harness.clock.shift(by: .milliseconds(step))
            rig.sleeps.wake(interval)
            try #require(await realtimeEventually { rig.sleeps.contains(interval) })
        }
        #expect(redraws == 0)
        rig.harness.clock.shift(by: .milliseconds(60))
        rig.sleeps.wake(interval)
        try #require(await realtimeEventually { rig.sleeps.contains(interval) })
        #expect(Int(rig.session.elapsed) == 1)
        #expect(redraws == 1)
        try peer.deliverDelta(.agent, "Hello", from: 0, to: 100)
        try #require(await realtimeEventually { rig.session.caption.text == "Hello" })
        #expect(redraws == 2, "caption changes still publish at once")
        await rig.tearDown()
    }

    @Test func muteTappedWhileTheCallConnectsAppliesBeforeItIsConfirmed() async throws {
        let rig = try await GPTLiveRig.make()
        rig.configurePeer = { [unowned rig] _ in rig.session.setMuted(true) }
        var mutedAtConfirmation: Bool?
        // The app turns on the call's audio only once this has been called.
        rig.session.onConfirmed = { [unowned rig] in mutedAtConfirmation = rig.peers.first?.microphoneMuted }
        let peer = try await rig.live()
        #expect(rig.session.muted)
        #expect(mutedAtConfirmation == true, "the screen says muted while the Fonso hears the person")
        #expect(!peer.microphoneSending)
        await rig.tearDown()
    }
}

/// Echoes the generated call ID in the lease fixture.
private final class CallIDEchoTransport: RealtimeTransport, @unchecked Sendable {
    let base: RealtimeComputer

    init(base: RealtimeComputer) { self.base = base }

    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        let reply = try await base.voiceCallTracked(method, params: params)
        guard method == CallWire.grant, let callID = params["call_id"] as? String else { return reply }
        return ManagementTrackedReply(body: try GeminiSessionRig.grant(callID: callID), effect: reply.effect)
    }

    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data {
        try await base.voiceCall(method, params: params)
    }

    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try await base.voiceSettledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }

    func voiceAppendPayloadLimit() async throws -> Int { 0 }
    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data { Data() }
    func voiceOperationAvailable(_ method: String) async -> Bool { true }
}

/// The session as the app makes it, over a connection that isn't a paired
/// computer's.
@MainActor
@Suite(.serialized)
struct CallSessionProductionRouteTests {
    @Test(arguments: ["gemini-live-1", "gemini-live-duplex-1"])
    func aGoogleRouteWithoutAPairedCapabilityIsUnavailableAndMintsNothing(_ model: String) async throws {
        #expect(CallAvailability.geminiEnabled)
        let computer = RealtimeComputer()
        computer.answer(CallWire.grant, [.reply(try GeminiSessionRig.grant(callID: "synthetic-call"))])
        computer.answer(CallWire.endLease, [.reply(try CallSamples.body("call-module-end-current", set: "head-reader-v3"))])
        computer.answer(RealtimeWire.Method.select, [.reply(GeminiSessionRig.route(model))])
        let session = CallCoordinator.makeSession(transport: CallIDEchoTransport(base: computer), mayHear: { _ in true }, microphone: { true })
        session.start(agentID: "synthetic-agent")
        #expect(await realtimeEventually { session.phase != .connecting })
        #expect(session.phase == .unavailable)
        #expect(session.unavailableCause == .capabilityMissing)
        #expect(session.unavailableReason == nil)
        let line = CallScreenState(phase: session.phase, unavailableReason: session.unavailableReason)
            .statusLine(agent: "ALE")
        #expect(line == "ALE can't take calls right now.")
        await session.cleanup?.value
        #expect(computer.methods == [CallWire.grant, RealtimeWire.Method.select, CallWire.endLease])
    }

    /// The voice can be another one than when the person agreed. Then the call ends before the phone asks for a token.
    @Test func aProviderThatThePersonHasntAgreedToHearsNothing() async throws {
        let consent = ProviderConsent(settings: try #require(UserDefaults(suiteName: "call-consent-\(UUID())")))
        consent.give(.call(to: .init(route: "openai-platform")))
        let computer = RealtimeComputer()
        computer.answer(CallWire.grant, [.reply(try GeminiSessionRig.grant(callID: "synthetic-call"))])
        computer.answer(CallWire.endLease, [.reply(try CallSamples.body("call-module-end-current", set: "head-reader-v3"))])
        computer.answer(RealtimeWire.Method.select, [.reply(GeminiSessionRig.route("gemini-live-1"))])
        func call() async -> CallSession {
            let session = CallCoordinator.makeSession(transport: CallIDEchoTransport(base: computer),
                                                      mayHear: { consent.isGiven(.call(to: $0)) }, microphone: { true })
            session.start(agentID: "synthetic-agent")
            #expect(await realtimeEventually { session.phase != .connecting })
            await session.cleanup?.value
            return session
        }
        let refused = await call()
        let google = VoiceProvider(route: "google")
        #expect(refused.phase == .ended && refused.selectionToAskFor?.provider == google && refused.unavailableCause == nil)
        #expect(computer.methods == [CallWire.grant, RealtimeWire.Method.select, CallWire.endLease])

        consent.give(.call(to: google))
        #expect(await call().selectionToAskFor == nil)
    }

    @Test func thePhoneFindsOutWhoWouldHearTheFirstCall() async throws {
        let computer = RealtimeComputer()
        computer.answer(RealtimeWire.Method.select, [.reply(GeminiSessionRig.route("gemini-live-1"))])
        #expect(await CallSelection.preview(over: computer)?.provider == VoiceProvider(route: "google"))
        #expect(computer.methods == [RealtimeWire.Method.select], "no lease and no token before the person's yes")
        computer.answer(RealtimeWire.Method.select, [.hang])
        #expect(await CallSelection.preview(over: computer, within: .milliseconds(20)) == nil)
    }
}

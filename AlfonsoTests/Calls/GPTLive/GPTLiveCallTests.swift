import Foundation
import SubcFed
import Synchronization
import Testing
import UIKit
import WebRTC
@testable import Alfonso

// MARK: - Stand-ins

/// The outgoing track, readable from any thread, with every change it was
/// given in order. A test can hold one change part way through.
final class FakeOutgoingTrack: GPTLiveOutgoingTrack, Sendable {
    private struct State {
        var enabled = false
        var changes: [Bool] = []
        var hold: (@Sendable (Bool) -> Void)?
    }

    private let state = Synchronization.Mutex(State())

    var changes: [Bool] { state.withLock { $0.changes } }
    /// Runs inside each change, before it takes effect.
    func holdChanges(_ hold: (@Sendable (Bool) -> Void)?) { state.withLock { $0.hold = hold } }

    var isEnabled: Bool {
        get { state.withLock { $0.enabled } }
        set {
            state.withLock { $0.hold }?(newValue)
            state.withLock {
                $0.enabled = newValue
                $0.changes.append(newValue)
            }
        }
    }
}

/// The vendor peer, standing in for WebRTC. It hands out one synthetic offer
/// and counts what the call does with it.
@MainActor
final class FakeGPTLivePeer: GPTLivePeer {
    static let offerSDP = "v=0\r\ns=synthetic offer é\r\na=candidate:1 1 udp 1 192.0.2.1 9 typ host\r\n"

    let messages: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    let track = FakeOutgoingTrack()
    private let microphone: GPTLiveMicrophone
    var onLoss: (@MainActor () -> Void)?
    var onVideoReadinessChange: (@MainActor () -> Void)?
    var videoNegotiated = true
    var peerConnected = true { didSet { onVideoReadinessChange?() } }
    /// Keeps `apply(answer:)` waiting until `finishApplying()`.
    var holdsAnswer = false

    private(set) var offers = 0
    private(set) var answers: [String] = []
    private(set) var audioEnabled = false
    private(set) var everEnabledAudio = false
    private(set) var microphoneMuted = false
    private(set) var attachments = 0
    private(set) var attached: RTCVideoTrack?
    private(set) var closed = false
    private var applying: CheckedContinuation<Void, Never>?
    /// The levels read from the microphone and from the vendor.
    var local: CGFloat = 0
    var remote: CGFloat = 0
    /// Leaves every sound level read waiting until the peer closes.
    var stallsLevels = false
    private var stalled: [CheckedContinuation<Void, Never>] = []
    var stalledReads: Int { stalled.count }

    init(microphone: GPTLiveMicrophone) {
        self.microphone = microphone
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        messages = stream
        self.continuation = continuation
        microphone.attach(track)
    }

    var isVideoReady: Bool { !answers.isEmpty && videoNegotiated && peerConnected && !closed }
    /// What the track itself sends.
    var microphoneSending: Bool { track.isEnabled }

    func offer() async throws -> String {
        offers += 1
        return Self.offerSDP
    }

    func apply(answer: String) async throws {
        answers.append(answer)
        if holdsAnswer { await withCheckedContinuation { applying = $0 } }
        if closed { throw GPTLiveConnectionError.closed }
    }

    func finishApplying() {
        applying?.resume()
        applying = nil
    }

    func deliver(_ type: String, _ members: [String: any Sendable] = [:]) throws {
        continuation.yield(try FedJSONObject.snapshot(members.merging(["type": type]) { $1 }).jsonData())
    }

    func deliverDelta(_ speaker: CallCaption.Speaker, _ text: String, from start: Int, to end: Int) throws {
        try deliver(speaker == .person ? "session.input_transcript.delta" : "session.output_transcript.delta",
                    ["event_id": "synthetic-event-\(start)", "delta": text, "start_ms": start, "end_ms": end])
    }

    func setAudioEnabled(_ enabled: Bool) {
        audioEnabled = enabled
        if enabled { everEnabledAudio = true }
        applyMicrophone()
    }

    func setMicrophoneMuted(_ muted: Bool) {
        microphoneMuted = muted
        applyMicrophone()
    }

    private func applyMicrophone() { microphone.setEnabled(audioEnabled && !microphoneMuted && !closed) }

    func level() async -> CGFloat {
        await stall()
        return local
    }

    func remoteLevel() async -> CGFloat {
        await stall()
        return remote
    }

    private func stall() async {
        if stallsLevels { await withCheckedContinuation { stalled.append($0) } }
    }

    func attachVideo(_ track: RTCVideoTrack) -> Bool {
        guard isVideoReady else { return false }
        attachments += 1
        attached = track
        return true
    }

    func detachVideo() { attached = nil }

    func close() {
        closed = true
        microphone.detach()
        finishApplying()
        stalled.forEach { $0.resume() }
        stalled = []
        continuation.finish()
    }
}

/// One GPT-Live call on `CallSession`, wired as the call coordinator wires
/// it: the lease and the route on a scripted computer, the GPT-Live requests
/// on the scripted selected-session computer, a stand-in peer and camera, and
/// one manual clock for all of them.
@MainActor
final class GPTLiveRig {
    nonisolated static let callID = "synthetic-gpt-live-call"
    nonisolated static let agentID = "synthetic-agent"
    nonisolated static let route = Data(#"""
        {"decision_id":"synthetic-decision","expires_at_ms":4102444800000,"engine":{"provider":"openai-platform","module":"colliculus","model":"gpt-live-1.2","local":false,"caller_local":false}}
        """#.utf8)

    let harness: GeminiCallHarness
    let phone: RealtimeComputer
    let sleeps = CallSleeps()
    let device = FakeCallCamera()
    var configurePeer: (FakeGPTLivePeer) -> Void = { _ in }
    private(set) var peers: [FakeGPTLivePeer] = []
    private(set) var session: CallSession!
    private(set) var camera: GeminiCameraController!
    var nextCallID = GPTLiveRig.callID
    var held = false { didSet { refresh() } }
    var audioActive = true { didSet { refresh() } }
    var foreground = true { didSet { refresh() } }

    static func make(route: Data = GPTLiveRig.route, capable: Bool = true) async throws -> GPTLiveRig {
        try GPTLiveRig(harness: await GeminiCallHarness.make(), route: route, capable: capable)
    }

    private init(harness: GeminiCallHarness, route: Data, capable: Bool) throws {
        self.harness = harness
        phone = RealtimeComputer()
        phone.answer(CallWire.grant, [.reply(try GeminiSessionRig.grant(callID: Self.callID))])
        phone.answer(CallWire.endLease, [.reply(try CallSamples.body("call-module-end-current", set: "head-reader-v3"))])
        phone.answer(RealtimeWire.Method.select, [.reply(route)])
        harness.computer.script(.realtimeToken, [.reply(try Self.answer())])
        let clock = harness.clock
        let start = harness.start
        session = CallSession(
            transport: HoldingTransport(base: phone), sleep: sleeps.sleep,
            now: { 100 + Double((clock.read() - start) / .milliseconds(1)) / 1_000 },
            microphone: { true }, newID: { [unowned self] in nextCallID },
            gptLive: capable ? harness.computer : nil,
            gptLiveEnvironment: { [unowned self] in environment })
        camera = GeminiCameraController(device: device, sink: { [unowned self] in session.gptLiveVideoSink },
                                        now: clock.sendableNow)
        device.authorization = .authorized
        session.onChange = { [unowned self] in refresh() }
    }

    private var environment: GPTLiveCallEnvironment {
        GPTLiveCallEnvironment(clock: harness.clock, now: harness.clock.sendableNow, makePeer: { [unowned self] microphone in
            let peer = FakeGPTLivePeer(microphone: microphone)
            configurePeer(peer)
            peers.append(peer)
            return peer
        }, background: harness.background)
    }

    static func answer(sessionID: String = "synthetic-vendor-session") throws -> Data {
        try FedJSONObject.snapshot(["model": "gpt-live-1.2", "protocol": "openai_live",
                                    "answer_sdp": "v=0\r\ns=synthetic answer\r\n", "vendor_session_id": sessionID,
                                    "provider": "synthetic", "expires_at_ms": 1_000]).jsonData()
    }

    private func refresh() {
        camera.gates = CallCameraGates(session: session, held: held, audioActive: audioActive, foreground: foreground,
                                       screenVisible: true, connectionReady: session.gptLiveVideoSink != nil)
    }

    var computer: GeminiCallComputer { harness.computer }
    var ends: [FedJSONObject] { computer.sent(.realtimeCallEnded) }
    var screen: CallScreenState {
        CallScreenState(phase: session.phase, status: session.status, serviceCause: session.serviceCause)
    }

    func start() { session.start(agentID: Self.agentID) }
    func hangUp() { session.end(agentID: Self.agentID) }
    func advance(_ seconds: Double) { harness.clock.advance(by: .milliseconds(Int64(seconds * 1_000))) }

    func push(_ type: String, _ members: [String: any Sendable] = [:]) throws {
        try computer.push(members.merging(["call_id": Self.callID, "type": type, "at_ms": 0]) { $1 })
    }

    /// Starts the call and answers it, up to the vendor's own start.
    func answered() async throws -> FakeGPTLivePeer {
        start()
        try #require(await realtimeEventually { self.peers.first?.answers.count == 1 })
        try #require(await realtimeEventually { self.computer.watchOpens == 1 })
        return peers[0]
    }

    /// A call the vendor has started, with CallKit's audio running.
    func live() async throws -> FakeGPTLivePeer {
        let peer = try await answered()
        try peer.deliver("session.started")
        try #require(await realtimeEventually { self.session.phase == .live })
        session.markAudioStarted()
        return peer
    }

    /// Turns the camera on and sends one frame.
    func sendFrame() async throws {
        if camera.state == .off { camera.toggle() }
        try #require(camera.state == .on)
        let before = camera.framesFed
        device.emit()
        try #require(await realtimeEventually { self.camera.framesFed == before + 1 })
    }

    /// The pairing is removed. The call hears of it only once the main actor
    /// is free again, so what follows in the same turn runs before that.
    func revokePairing() throws { try harness.fixture.store.retain(only: []) }

    /// Moves the clock on until the call has nothing more to report.
    func finishReporting() async throws {
        let done = GeminiConnectionTests.Flag()
        let call = session.gptLiveCall
        Task { @MainActor in
            await call?.completion?.value
            done.value = true
        }
        for _ in 0..<20 where !done.value {
            await settle()
            advance(2)
        }
        try #require(await realtimeEventually { done.value })
    }

    func tearDown() async {
        hangUp()
        camera.end()
        await session.cleanup?.value
        await harness.tearDown()
    }
}

/// Gives work already handed to the main actor time to run, before asserting
/// that something did not happen.
@MainActor
private func settle() async {
    for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(10)) }
}

// MARK: - Starting

@MainActor
@Suite(.serialized)
struct GPTLiveCallTests {
    private typealias Rig = GPTLiveRig

    @Test func theSelectedRouteSendsOneWholeOfferAndWaitsForTheVendorsStart() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.answered()
        let request = try #require(rig.computer.sent(.realtimeToken).first)
        #expect(Set(request.keys) == ["agent_id", "call_id", "decision_id", "purpose", "model", "protocols", "offer_sdp"])
        #expect(request["decision_id"] == .string("synthetic-decision"))
        #expect(request["offer_sdp"] == .string(FakeGPTLivePeer.offerSDP))
        #expect(request["protocols"] == .array([.string("openai_live")]))
        #expect(peer.answers == ["v=0\r\ns=synthetic answer\r\n"])

        // The computer's watch says started: that is not the vendor's start.
        try rig.push("started")
        await settle()
        rig.session.markAudioStarted()
        rig.camera.toggle()
        #expect(rig.session.phase == .connecting && !peer.everEnabledAudio)
        #expect(rig.device.starts.isEmpty && peer.attachments == 0)

        try peer.deliver("session.started")
        try #require(await realtimeEventually { rig.session.phase == .live })
        #expect(!peer.everEnabledAudio, "the vendor's start alone sends nothing before CallKit's audio is active")
        rig.session.markAudioStarted()
        #expect(peer.microphoneSending)
        #expect(rig.camera.state == .off, "the camera waits for a tap")
        try rig.push("started")
        try peer.deliver("session.started")
        await settle()
        #expect(rig.session.phase == .live && rig.session.status == .started)

        // No key, no call_started and nothing on the ordinary path.
        #expect(rig.computer.count(.realtimeToken) == 1 && rig.computer.count(.realtimeCallStarted) == 0)
        #expect(!rig.phone.methods.contains(RealtimeWire.Method.token))
        #expect(!rig.phone.methods.contains(FedOperation.realtimeCallStarted.rawValue))
        #expect(!rig.phone.methods.contains(FedOperation.realtimeWatch.rawValue))
        await rig.tearDown()
    }

    /// The vendor's start can arrive before the answer has been applied and
    /// before the watch says anything. It still counts, once.
    @Test func theVendorsStartCanComeFirst() async throws {
        let rig = try await Rig.make()
        rig.configurePeer = { $0.holdsAnswer = true }
        let peer = try await rig.answered()
        try peer.deliver("session.started")
        await settle()
        #expect(rig.session.phase == .connecting)
        peer.finishApplying()
        try #require(await realtimeEventually { rig.session.phase == .live })
        try rig.push("started")
        try rig.push("tool_call", ["tool": "ask"])
        try #require(await realtimeEventually { rig.session.status == .lookingUp })
        try rig.push("started")
        try rig.push("tool_call", ["tool": "hand_off"])
        try #require(await realtimeEventually { rig.session.status == .handedOff })
        #expect(rig.screen.statusLine(agent: "ALF") == "Passed to ALF")
        await rig.tearDown()
    }

    @Test func aVendorThatNeverStartsTimesOutAndClosesTheAttachedCall() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.answered()
        rig.advance(15)
        try #require(await realtimeEventually { rig.session.phase == .failed })
        #expect(peer.closed && !peer.everEnabledAudio)
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.ends[0]["video_ms"] == .integer(0))
        try? peer.deliver("session.started")
        await settle()
        #expect(rig.session.phase == .failed)
        await rig.session.cleanup?.value
        #expect(rig.phone.methods.contains(CallWire.endLease), "audio never started, so the phone returns the lease")
        await rig.tearDown()
    }

    /// The computer answers after the call was hung up: the late answer
    /// opens nothing, and the call it bound is closed too.
    @Test func aLateAnswerAfterHangUpOpensNothingAndIsClosed() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeToken, [.hold])
        rig.start()
        try #require(await realtimeEventually { rig.computer.isHolding(.realtimeToken) })
        rig.hangUp()
        #expect(rig.session.phase == .failed && rig.peers[0].closed)
        try #require(await realtimeEventually { rig.ends.count == 1 })
        rig.computer.release(.realtimeToken, with: .reply(try Rig.answer()))
        try #require(await realtimeEventually { rig.ends.count == 2 })
        await rig.session.gptLiveCall?.completion?.value
        #expect(rig.peers[0].answers.isEmpty && rig.computer.watchOpens == 0 && rig.computer.count(.realtimeToken) == 1)
        #expect(rig.ends.count == 2 && rig.harness.background.active == 0)
        await rig.tearDown()
    }

    @Test func aLostAnswerRepeatsTheSameRequestAndNothingElse() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeToken, [.lost, .reply(try Rig.answer())])
        _ = try await rig.live()
        let requests = rig.computer.sent(.realtimeToken)
        #expect(requests.count == 2 && requests[0] == requests[1])
        #expect(rig.peers.count == 1 && rig.peers[0].offers == 1)
        await rig.tearDown()
    }

    /// A computer that restarted after the first request no longer holds its
    /// answer and refuses the repeat. The attempt fails there: the phone never
    /// starts another call by itself.
    @Test func aRepeatRefusedAsReusedEndsTheAttemptWithoutASecondCall() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeToken, [.lost, .failure(try GeminiCallComputer.refusal("call_id_reuse", class: "permanent")),
                                             .reply(try Rig.answer())])
        rig.start()
        try #require(await realtimeEventually { rig.session.phase == .failed })
        try #require(await realtimeEventually { rig.ends.count == 1 })
        await rig.session.cleanup?.value
        await settle()
        let requests = rig.computer.sent(.realtimeToken)
        #expect(requests.count == 2 && requests[0] == requests[1])
        #expect(rig.peers.count == 1 && rig.peers[0].offers == 1 && rig.peers[0].answers.isEmpty)
        #expect(rig.phone.params(of: CallWire.grant).count == 1)
        await rig.tearDown()
    }

    /// The repeat needs its own proof of the computer, and waits ten seconds
    /// for it.
    @Test(arguments: [true, false])
    func aRepeatWaitsForTheComputer(comesBack: Bool) async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeToken, [.hold, .hold])
        rig.start()
        try #require(await realtimeEventually { rig.computer.isHolding(.realtimeToken) })
        rig.computer.setConnected(false)
        let asked = rig.computer.proofs
        rig.computer.release(.realtimeToken, with: .lost)
        // Asked at once, and again when the wait begins to listen.
        try #require(await realtimeEventually { rig.computer.proofs >= asked + 2 })
        await settle()
        rig.harness.advance(to: 9.9)
        await settle()
        #expect(rig.session.phase == .connecting && rig.computer.count(.realtimeToken) == 1)
        if comesBack {
            rig.computer.setConnected(true)
            try #require(await realtimeEventually { rig.computer.isHolding(.realtimeToken) })
            #expect(rig.computer.count(.realtimeToken) == 2)
        } else {
            rig.harness.advance(to: 10)
            try #require(await realtimeEventually { rig.session.phase == .failed })
            #expect(rig.computer.count(.realtimeToken) == 1)
        }
        await rig.tearDown()
    }

    /// The lease ran out while the first reply was awaited.
    @Test func aRepeatIsNotSentWithoutACurrentLease() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeToken, [.hold, .reply(try Rig.answer())])
        rig.start()
        try #require(await realtimeEventually { rig.computer.isHolding(.realtimeToken) })
        rig.harness.clock.shift(by: .seconds(111))
        rig.computer.release(.realtimeToken, with: .lost)
        try #require(await realtimeEventually { rig.session.phase == .failed })
        #expect(rig.computer.count(.realtimeToken) == 1)
        await rig.tearDown()
    }

    @Test func anotherProtocolsAnswerIsNeitherUsedNorAskedForAgain() async throws {
        let rig = try await Rig.make()
        let crossed = try FedJSONObject.snapshot(["model": "gpt-live-1.2", "protocol": "openai_realtime",
                                                  "token": "synthetic", "token_ref": "synthetic"]).jsonData()
        rig.computer.script(.realtimeToken, [.reply(crossed), .reply(try Rig.answer())])
        rig.start()
        try #require(await realtimeEventually { rig.session.phase == .failed })
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.computer.count(.realtimeToken) == 1 && rig.peers[0].answers.isEmpty)
        #expect(!rig.phone.methods.contains(RealtimeWire.Method.token))
        await rig.tearDown()
    }

    @Test func aRefusalThatBoundNothingSendsNoEnd() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeToken, [.failure(try GeminiCallComputer.refusal("front_unavailable", reason: "fork_refused"))])
        rig.start()
        try #require(await realtimeEventually { rig.session.phase == .unavailable })
        #expect(rig.session.unavailableReason == "fork_refused")
        await settle()
        #expect(rig.ends.isEmpty)
        await rig.tearDown()
    }

    @Test func withoutAPairedCapabilityTheRouteIsUnavailableAndSendsNothing() async throws {
        let rig = try await Rig.make(capable: false)
        rig.start()
        try #require(await realtimeEventually { rig.session.phase == .unavailable })
        #expect(rig.session.unavailableCause == .capabilityMissing && rig.peers.isEmpty)
        #expect(!rig.phone.methods.contains(RealtimeWire.Method.token))
        await rig.tearDown()
    }

    @Test func deletingTheAccountStopsTheCallAndSendsNothingMore() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        let deletion = rig.harness.fixture.client.accountDeletionGate
        deletion.reportDeleted(accountID: nil, generation: try deletion.activeGeneration())
        try #require(await realtimeEventually { rig.session.phase == .ended })
        await settle()
        #expect(peer.closed && rig.ends.isEmpty)
        await rig.tearDown()
    }
}

// MARK: - Revocation

/// Each of these revokes the pairing and goes on in the same main-actor turn,
/// before the call can have been told.
extension GPTLiveCallTests {
    @Test func aPairingRevokedWhileTheComputerAnswersOpensNothing() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeToken, [.hold])
        rig.start()
        try #require(await realtimeEventually { rig.computer.isHolding(.realtimeToken) })
        try rig.revokePairing()
        rig.computer.release(.realtimeToken, with: .reply(try Rig.answer()))
        try #require(await realtimeEventually { rig.session.phase == .failed })
        await settle()
        #expect(rig.peers[0].answers.isEmpty && rig.peers[0].closed)
        #expect(rig.computer.watchOpens == 0 && rig.ends.isEmpty)
        await rig.tearDown()
    }

    @Test func aPairingRevokedWhileTheAnswerIsAppliedNeverGoesLive() async throws {
        let rig = try await Rig.make()
        rig.configurePeer = { $0.holdsAnswer = true }
        var confirmed = 0
        rig.session.onConfirmed = { confirmed += 1 }
        let peer = try await rig.answered()
        try rig.revokePairing()
        try peer.deliver("session.started")
        peer.finishApplying()
        try #require(await realtimeEventually { rig.session.phase == .failed })
        await settle()
        #expect(confirmed == 0 && !peer.everEnabledAudio && peer.closed && rig.ends.isEmpty)
        await rig.tearDown()
    }

    @Test func resumingAfterARevocationSendsNeitherSoundNorAPendingFrame() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        rig.camera.toggle()
        #expect(rig.camera.state == .on)
        rig.device.emit()
        rig.session.suspendAudio()
        rig.held = true
        try rig.revokePairing()
        rig.held = false
        rig.session.markAudioStarted()
        #expect(!peer.audioEnabled && peer.closed && rig.session.phase == .ended, "ended at once, not when told")
        rig.camera.toggle()
        await settle()
        #expect(rig.camera.framesFed == 0 && rig.camera.state == .off && peer.attachments == 1)
        #expect(rig.ends.isEmpty)
        await rig.tearDown()
    }

    /// The frame was captured and shaped before the revocation and reaches
    /// the sender's last check after it.
    @Test func aFrameOnItsWayDuringARevocationIsNotSent() async throws {
        let rig = try await Rig.make()
        _ = try await rig.live()
        rig.camera.toggle()
        rig.device.emit()
        try rig.revokePairing()
        #expect(rig.session.gptLiveVideoSink == nil)
        await settle()
        #expect(rig.camera.framesFed == 0 && rig.camera.state == .off)
        await rig.tearDown()
    }

    enum Resumption: CaseIterable, Sendable { case camera, unmute }

    @Test(arguments: Resumption.allCases)
    func turningMediaOnAfterARevocationEndsTheCallInstead(_ resumption: Resumption) async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        rig.session.setMuted(true)
        // The camera's gates were last read before the revocation.
        try rig.revokePairing()
        switch resumption {
        case .camera: rig.camera.toggle()
        case .unmute: rig.session.setMuted(false)
        }
        #expect(peer.attached == nil && !peer.microphoneSending)
        if resumption == .unmute { #expect(rig.session.phase == .ended) }
        try #require(await realtimeEventually { rig.session.phase == .ended })
        #expect(peer.attachments == 0 && peer.closed)
        await rig.tearDown()
    }
}

// MARK: - Media and captions

extension GPTLiveCallTests {
    @Test func holdAndMuteStopTheMicrophone() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        rig.session.setMuted(true)
        #expect(!peer.microphoneSending && peer.audioEnabled)
        rig.session.setMuted(false)
        rig.session.suspendAudio()
        #expect(!peer.audioEnabled)
        rig.session.markAudioStarted()
        #expect(peer.microphoneSending)
        await rig.tearDown()
    }

    /// The camera's time is the sum of the intervals in which it was on, from
    /// its start to a stop, including the wait for a late first frame. Hold,
    /// the background, a capture interruption, a lost connection and hang-up
    /// each stop it, and each needs a new tap.
    @Test func theEndReportCarriesTheTimeTheCameraWasOn() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        #expect(rig.session.offersCamera && rig.camera.state == .off && peer.attachments == 0)

        rig.camera.toggle()
        rig.advance(5) // On, with the first frame still to come.
        try await rig.sendFrame()
        rig.advance(3)
        rig.session.suspendAudio()
        rig.held = true
        #expect(rig.camera.state == .off && peer.attached == nil)
        rig.advance(7)
        rig.camera.toggle()
        #expect(rig.camera.state == .off, "no camera while held")
        rig.session.markAudioStarted()
        rig.held = false
        #expect(rig.camera.state == .off, "resuming does not turn the camera back on")

        try await rig.sendFrame()
        rig.advance(2)
        rig.foreground = false
        #expect(rig.camera.state == .off)
        rig.advance(7)
        rig.foreground = true

        try await rig.sendFrame()
        rig.advance(1)
        rig.device.interrupt(true)
        #expect(rig.camera.state == .off)
        rig.advance(7)
        rig.device.interrupt(false)

        try await rig.sendFrame()
        rig.advance(1)
        peer.peerConnected = false
        #expect(rig.camera.state == .off)
        rig.camera.toggle()
        #expect(rig.camera.state == .off, "no camera while disconnected")
        rig.advance(7)
        peer.peerConnected = true

        try await rig.sendFrame()
        rig.advance(1.25)
        rig.hangUp()
        #expect(rig.camera.state == .off && peer.closed)
        rig.advance(1)
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(Set(rig.ends[0].keys) == ["call_id", "video_ms"])
        #expect(rig.ends[0]["video_ms"] == .integer(13_250))
        #expect(rig.screen.statusLine(agent: "ALF") == "Call ended")
        await rig.tearDown()
    }

    /// A camera that is on but delivers nothing still counts, and only for
    /// the intervals in which it was attached.
    @Test func aCameraWithoutAFrameCountsUntilItIsTurnedOffOrHeld() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        rig.camera.toggle()
        #expect(rig.camera.state == .on && peer.attachments == 1)
        rig.advance(4)
        rig.camera.toggle()
        #expect(rig.camera.state == .off)
        rig.advance(10)
        rig.camera.toggle()
        rig.advance(2)
        // On hold the call detaches the camera, and then the camera stops
        // itself and detaches again. The interval ends once.
        rig.session.suspendAudio()
        rig.held = true
        rig.advance(20)
        rig.camera.toggle()
        rig.advance(5)
        rig.session.markAudioStarted()
        rig.held = false
        rig.advance(3)
        rig.hangUp()
        #expect(rig.camera.framesFed == 0 && peer.attachments == 2)
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.ends[0]["video_ms"] == .integer(6_000))
        await rig.tearDown()
    }

    enum FailedStart: CaseIterable, Sendable { case noCamera, failed, turnedOffFirst }

    @Test(arguments: FailedStart.allCases)
    func aCameraThatNeverStartedCountsNothing(_ failure: FailedStart) async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        rig.device.startAnswer = nil
        if failure == .noCamera { rig.device.missing = [.back] }
        rig.camera.toggle()
        rig.advance(4)
        switch failure {
        case .noCamera: #expect(peer.attachments == 0)
        case .failed: rig.device.finishStart(0, started: false)
        case .turnedOffFirst:
            rig.camera.toggle()
            rig.device.finishStart(0, started: true)
        }
        #expect(rig.camera.state == .off && peer.attached == nil)
        rig.advance(3)
        rig.hangUp()
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.ends[0]["video_ms"] == .integer(0))
        await rig.tearDown()
    }

    /// The clock starts when the camera is confirmed, not at the tap, and an
    /// answer to an older start neither stops nor restarts it.
    @Test func theCameraCountsFromItsConfirmedStartDespiteLateAnswers() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        rig.device.startAnswer = nil
        rig.camera.toggle()
        rig.camera.toggle()
        rig.camera.toggle()
        rig.advance(1)
        rig.device.finishStart(1, started: true)
        rig.advance(2)
        rig.device.finishStart(0, started: false)
        #expect(rig.camera.state == .on && peer.attached != nil)
        rig.advance(3)
        rig.hangUp()
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.ends[0]["video_ms"] == .integer(5_000))
        await rig.tearDown()
    }

    /// A switch that works stays in the same interval. One that fails ends it
    /// where the switch began, since no camera was running after that.
    @Test(arguments: [true, false])
    func aSwitchCountsOnlyIfTheOtherCameraStarts(_ starts: Bool) async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        rig.camera.toggle()
        rig.advance(2)
        rig.device.startAnswer = nil
        rig.camera.switchCamera()
        rig.advance(1)
        rig.device.finishStart(1, started: starts)
        #expect((rig.camera.state == .on) == starts && (peer.attached != nil) == starts)
        rig.advance(3)
        rig.hangUp()
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.ends[0]["video_ms"] == .integer(starts ? 6_000 : 2_000))
        await rig.tearDown()
    }

    /// Frames stopping, or several arriving, neither ends the interval nor
    /// starts another. A camera switch keeps the same one.
    @Test func aStallAndACameraSwitchStayInOneInterval() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        try await rig.sendFrame()
        rig.advance(2)
        try await rig.sendFrame()
        rig.camera.switchCamera()
        rig.advance(6)
        rig.hangUp()
        #expect(peer.attachments == 1)
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.ends[0]["video_ms"] == .integer(8_000))
        await rig.tearDown()
    }

    @Test func aVendorThatDeclinedVideoGetsNoCameraAndMeasuresZero() async throws {
        let rig = try await Rig.make()
        rig.configurePeer = { $0.videoNegotiated = false }
        let peer = try await rig.live()
        rig.camera.toggle()
        #expect(!rig.session.offersCamera && rig.camera.state == .off)
        #expect(rig.device.starts.isEmpty && peer.attachments == 0)
        rig.hangUp()
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.ends[0]["video_ms"] == .integer(0))
        await rig.tearDown()
    }

    @Test func aCameraTimeTheClockCannotGiveIsLeftOut() async throws {
        let rig = try await Rig.make()
        _ = try await rig.live()
        rig.camera.toggle()
        rig.harness.clock.shift(by: .seconds(-1))
        rig.hangUp()
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(Set(rig.ends[0].keys) == ["call_id"])
        await rig.tearDown()
    }

    @Test func overlappingCaptionsKeepEachSpeakersWordsExactly() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        try peer.deliverDelta(.person, "Is the ", from: 0, to: 300)
        try peer.deliverDelta(.agent, "One", from: 100, to: 250)
        try peer.deliverDelta(.person, "build  done", from: 300, to: 700)
        try #require(await realtimeEventually { rig.session.caption.text == "Is the build  done" })
        #expect(rig.session.caption.speaker == .person)
        try peer.deliverDelta(.agent, " moment.", from: 250, to: 800)
        try #require(await realtimeEventually { rig.session.caption.text == "One moment." })
        #expect(rig.session.caption.speaker == .agent)
        try peer.deliver("session.output_transcript.delta", ["delta": 5])
        try peer.deliver("response.output_audio_transcript.delta", ["delta": "other protocol"])
        await settle()
        #expect(rig.session.caption.text == "One moment.")
        await rig.tearDown()
    }

    @Test func aLongCaptionShowsItsLatestWholeWords() {
        var caption = CallCaption()
        for number in 0..<200 { caption.append(gptLive: "word\(number) ", from: .agent) }
        #expect(caption.text.hasSuffix("word198 word199 ") && caption.text.hasPrefix("word"))
        #expect(caption.text.count <= GPTLiveCaption.displayLimit)
    }

    /// Text without spaces is cut between characters. One late space does
    /// not leave only the few characters after it.
    @Test func aCaptionWithoutSpacesKeepsShowingItsLatestText() {
        var caption = CallCaption()
        for _ in 0..<100 { caption.append(gptLive: "今日は", from: .agent) }
        #expect(caption.text == String(String(repeating: "今日は", count: 100).suffix(GPTLiveCaption.displayLimit)))
        caption.append(gptLive: " はい", from: .agent)
        #expect(caption.text.count == GPTLiveCaption.displayLimit && caption.text.hasSuffix("今日は はい"))
        caption.append(gptLive: "👩‍👩‍👧‍👦", from: .agent)
        #expect(caption.text.hasSuffix("はい👩‍👩‍👧‍👦"))
    }

    @Test func overlappingSpeakersWithoutSpacesStaySeparate() {
        var caption = CallCaption()
        var expected: [CallCaption.Speaker: String] = [.person: "", .agent: ""]
        for index in 0..<20 {
            for (speaker, piece) in [(CallCaption.Speaker.person, "問\(index)"), (.agent, "答\(index)")] {
                caption.append(gptLive: piece, from: speaker)
                expected[speaker, default: ""] += piece
                #expect(caption.speaker == speaker && caption.text == expected[speaker])
            }
        }
    }

    @Test func theVideoMeterTellsZeroFromUnknown() {
        let start = ContinuousClock.now
        var meter = GPTLiveVideoMeter()
        #expect(meter.milliseconds == 0)
        meter.stop(at: start)
        meter.start(at: start)
        meter.start(at: start + .seconds(1))
        meter.stop(at: start + .milliseconds(1_250))
        #expect(meter.milliseconds == 1_250)
        meter.start(at: start + .seconds(5))
        meter.stop(at: start + .seconds(4))
        #expect(meter.milliseconds == nil)
    }
}

// MARK: - Ending

extension GPTLiveCallTests {
    /// The computer ending the call first does not hold back the camera time.
    @Test func theComputerHangingUpFirstStillGetsTheEndReportAtOnce() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        try await rig.sendFrame()
        rig.advance(2)
        try rig.push("ended")
        try #require(await realtimeEventually { rig.session.phase == .ended })
        #expect(peer.closed && rig.camera.state == .off)
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.ends[0]["video_ms"] == .integer(2_000))
        await rig.session.cleanup?.value
        #expect(!rig.phone.methods.contains(CallWire.endLease) && !rig.phone.methods.contains(FedOperation.realtimeCallEnded.rawValue))
        await rig.tearDown()
    }

    @Test func aComputerEndBeforeTheVendorsStartFailsTheAttempt() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.answered()
        try rig.push("ended")
        try #require(await realtimeEventually { rig.session.phase == .failed })
        #expect(peer.closed)
        try #require(await realtimeEventually { rig.ends.count == 1 })
        await rig.tearDown()
    }

    @Test func aLostVendorConnectionEndsTheCallWithoutAnotherOffer() async throws {
        let rig = try await Rig.make()
        let peer = try await rig.live()
        peer.onLoss?()
        #expect(rig.session.phase == .ended && peer.closed)
        try #require(await realtimeEventually { rig.ends.count == 1 })
        #expect(rig.peers.count == 1 && rig.computer.count(.realtimeToken) == 1)
        await rig.tearDown()
    }

    @Test func aSpendingLimitFromTheWatchIsShown() async throws {
        let rig = try await Rig.make()
        _ = try await rig.live()
        try rig.push("ended", ["failure": ["code": VoiceRefusal.spendingLimitCode] as [String: any Sendable]])
        try #require(await realtimeEventually { rig.session.phase == .ended })
        #expect(rig.screen.statusLine(agent: "ALF") == "The call ended: a spending limit was reached.")
        await rig.tearDown()
    }

    @Test(arguments: ["catalog_withdrawn", "catalog_unchecked"])
    func aCatalogRefusalBeforeGPTLiveUsesTheCallStartLine(_ reason: String) async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeToken, [.failure(CatalogTrustSamples.refusal(reason, method: RealtimeWire.Method.token))])
        rig.start()
        try #require(await realtimeEventually { rig.session.phase == .failed })
        #expect(rig.screen.statusLine(agent: "ALF") == (reason == "catalog_withdrawn"
            ? "Couldn't start the call: CortexKit no longer trusts its list of AI models."
            : "Couldn't start the call: CortexKit can't check its list of AI models right now. Try again in a moment."))
        #expect(rig.peers.allSatisfy { $0.answers.isEmpty } && rig.computer.count(.realtimeToken) == 1)
        await rig.tearDown()
    }

    @Test(arguments: [false, true])
    func aCatalogWithdrawalDuringGPTLiveNamesWhetherTheCallStarted(_ started: Bool) async throws {
        let rig = try await Rig.make()
        let peer = try await (started ? rig.live() : rig.answered())
        try rig.push("ended", ["failure": CatalogTrustSamples.failure("catalog_withdrawn")])
        try #require(await realtimeEventually { rig.session.phase == (started ? .ended : .failed) })
        #expect(rig.screen.statusLine(agent: "ALF") == (started
            ? "The call ended: CortexKit no longer trusts its list of AI models."
            : "Couldn't start the call: CortexKit no longer trusts its list of AI models."))
        #expect(peer.closed)
        await rig.tearDown()
    }

    @Test(arguments: [false, true])
    func aGPTLiveEndReplyNamesWithdrawalOnlyForItsOwnCall(_ newerCall: Bool) async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeCallEnded, [.hold])
        let peer = try await rig.live()
        let oldCall = try #require(rig.session.gptLiveCall)
        peer.onLoss?()
        try #require(await realtimeEventually { rig.computer.isHolding(.realtimeCallEnded) })
        #expect(rig.screen.statusLine(agent: "ALF") == "Call ended")
        if newerCall {
            rig.nextCallID = "synthetic-newer-call"
            rig.phone.answer(CallWire.grant, [.failure(FedFailure.moduleError(code: "denied"))])
            rig.start()
            try #require(await realtimeEventually { rig.session.phase == .failed })
        }
        let answer = try VoiceSamples.json(["call_id": Rig.callID, "status": "ended",
                                           "failure": CatalogTrustSamples.failure("catalog_withdrawn")])
        rig.computer.release(.realtimeCallEnded, with: .reply(answer))
        await oldCall.completion?.value
        #expect(rig.screen.statusLine(agent: "ALF") == (newerCall
            ? "Couldn't start the call" : "The call ended: CortexKit no longer trusts its list of AI models."))
        await rig.tearDown()
    }

    /// A lost reply is never answered by sending the report again.
    @Test func anEndReportWithALostReplyIsNotSentAgain() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeCallEnded, [.lost])
        _ = try await rig.live()
        rig.hangUp()
        try await rig.finishReporting()
        #expect(rig.ends.count == 1)
        // The outcome stayed unknown, so it was asked for until the window ran out.
        #expect(rig.computer.readBacks.count > 1 && Set(rig.computer.readBacks.map(\.effect)).count == 1)
        await rig.tearDown()
    }

    /// The session that sent the report is gone. Its replacement, of the same
    /// pairing, says what became of it.
    @Test func anUnknownOutcomeIsReadBackOnTheCurrentSession() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeCallEnded, [.lost])
        rig.computer.scriptReadBacks([.unknown(ManagementDispatchVeto()),
                                      .reply(Data(#"{"call_id":"synthetic-gpt-live-call","status":"ended"}"#.utf8))])
        _ = try await rig.live()
        rig.hangUp()
        try #require(await realtimeEventually { rig.computer.readBacks.count == 1 })
        rig.computer.replaceSession()
        try await rig.finishReporting()
        let first = rig.computer.proof.serial
        #expect(rig.computer.readBacks.map(\.serial) == [first, first + 1])
        #expect(rig.ends.count == 1)
        await rig.tearDown()
    }

    /// Only an answer that the report never left the phone sends it again.
    @Test func aReadBackThatSaysNotSentSendsTheSameReportOnce() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeCallEnded, [.lost])
        rig.computer.scriptReadBacks([.unknown(FedSettledOutcomeError.timedOut), .notSent(ManagementDispatchVeto())])
        _ = try await rig.live()
        rig.hangUp()
        try await rig.finishReporting()
        #expect(rig.computer.readBacks.count == 2)
        #expect(rig.ends.count == 2 && rig.ends[0] == rig.ends[1])
        await rig.tearDown()
    }

    @Test func aReportThatMayHaveArrivedIsFinal() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeCallEnded, [.lost])
        rig.computer.scriptReadBacks([.indeterminate(FedFailure.indeterminateMutation)])
        _ = try await rig.live()
        rig.hangUp()
        try await rig.finishReporting()
        #expect(rig.ends.count == 1 && rig.computer.readBacks.count == 1)
        await rig.tearDown()
    }

    /// iOS takes the time back while the first report's reply is awaited.
    @Test func afterTheBackgroundTimeEndsNothingIsReadBackOrSent() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeCallEnded, [.hold])
        _ = try await rig.live()
        rig.hangUp()
        try #require(await realtimeEventually { rig.computer.isHolding(.realtimeCallEnded) })
        rig.harness.background.expire()
        #expect(rig.harness.background.active == 0)
        rig.computer.release(.realtimeCallEnded, with: .lost)
        try await rig.finishReporting()
        #expect(rig.ends.count == 1 && rig.computer.readBacks.isEmpty)
        await rig.tearDown()
    }

    /// The expiry holds for the late answer too.
    @Test func aLateAnswerAfterTheBackgroundTimeEndedReportsNothingMore() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeToken, [.hold])
        rig.start()
        try #require(await realtimeEventually { rig.computer.isHolding(.realtimeToken) })
        rig.hangUp()
        try #require(await realtimeEventually { rig.ends.count == 1 })
        rig.harness.background.expire()
        rig.computer.release(.realtimeToken, with: .reply(try Rig.answer()))
        try await rig.finishReporting()
        #expect(rig.ends.count == 1 && rig.peers[0].answers.isEmpty && rig.harness.background.active == 0)
        await rig.tearDown()
    }

    @Test func theStartAndTheEndProveOnlyWhatTheyNeed() async throws {
        let rig = try await Rig.make()
        _ = try await rig.live()
        #expect(Set(rig.computer.needs) == [.start])
        rig.hangUp()
        try await rig.finishReporting()
        #expect(rig.computer.needs.last == .end)
        await rig.tearDown()
    }

    // MARK: Time limits

    /// WebRTC never answers the level read, and the call still ends on time.
    @Test func silenceEndsTheCallWhileItsLevelReadIsStalled() async throws {
        let rig = try await Rig.make()
        rig.configurePeer = { $0.stallsLevels = true }
        let peer = try await rig.live()
        try #require(await realtimeEventually { peer.stalledReads == 1 })
        rig.advance(50)
        try peer.deliverDelta(.person, "Hello", from: 0, to: 100)
        try #require(await realtimeEventually { rig.session.caption.text == "Hello" })
        rig.advance(59)
        #expect(rig.session.phase == .live && peer.stalledReads == 1)
        rig.advance(1)
        #expect(rig.session.phase == .ended && peer.closed)
        try #require(await realtimeEventually { rig.ends.count == 1 })
        await rig.tearDown()
    }

    @Test func anHourEndsTheCallWhileItsLevelReadIsStalled() async throws {
        let rig = try await Rig.make()
        rig.configurePeer = { $0.stallsLevels = true }
        let peer = try await rig.live()
        try #require(await realtimeEventually { peer.stalledReads == 1 })
        for _ in 0..<71 {
            rig.advance(50)
            rig.session.gptLiveCall?.noteActivity()
        }
        rig.advance(49)
        #expect(rig.session.phase == .live)
        rig.session.gptLiveCall?.noteActivity()
        rig.advance(1)
        #expect(rig.session.phase == .ended && peer.closed)
        await rig.tearDown()
    }

    // MARK: Spending limit before the vendor's start

    private static let spendingLine = "Couldn't start the call: a spending limit was reached."

    @Test func aSpendingLimitBeforeTheVendorsStartIsNamed() async throws {
        let rig = try await Rig.make()
        _ = try await rig.answered()
        try rig.push("ended", ["failure": ["code": VoiceRefusal.spendingLimitCode] as [String: any Sendable]])
        try #require(await realtimeEventually { rig.session.phase == .failed })
        #expect(rig.screen.statusLine(agent: "ALF") == Self.spendingLine)
        await rig.tearDown()
    }

    private static let spendingEnd = Data(
        #"{"call_id":"synthetic-gpt-live-call","status":"ended","failure":{"code":"\#(VoiceRefusal.spendingLimitCode)"}}"#.utf8)

    @Test func aSpendingLimitInTheEndReplyIsNamedForACallThatNeverStarted() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeCallEnded, [.reply(Self.spendingEnd)])
        _ = try await rig.answered()
        rig.advance(15)
        try #require(await realtimeEventually { rig.session.serviceCause != nil })
        #expect(rig.session.phase == .failed && rig.screen.statusLine(agent: "ALF") == Self.spendingLine)
        await rig.tearDown()
    }

    /// The refusal offered an approval card. The end reply names the same
    /// limit without one and must not hide it.
    @Test func theEndReplyKeepsARefusalsApprovalCard() async throws {
        let rig = try await Rig.make()
        let detail = FedJSONObject(["class": .string("permanent"), "card_id": .string("synthetic-card")])
        let refusal = FedManagementClient.moduleSource(for: FedOperation.realtimeToken.rawValue).attributing(
            FedFailure.moduleError(code: VoiceRefusal.spendingLimitCode, message: "Synthetic refusal", detail: .object(detail)))
        rig.computer.script(.realtimeToken, [.lost, .failure(refusal)])
        rig.computer.script(.realtimeCallEnded, [.reply(Self.spendingEnd)])
        rig.start()
        try #require(await realtimeEventually { rig.session.phase == .failed })
        try await rig.finishReporting()
        #expect(rig.ends.count == 1 && rig.session.serviceCause == .spendingLimit(hasApprovalCard: true))
        await rig.tearDown()
    }

    @Test func anEndReportThatNeverLeftThePhoneIsSentWhenItCanBe() async throws {
        let rig = try await Rig.make()
        rig.computer.script(.realtimeCallEnded, [.failure(UndispatchedCallError(ManagementDispatchVeto()))])
        _ = try await rig.live()
        rig.hangUp()
        try #require(await realtimeEventually { rig.ends.count == 1 })
        for _ in 0..<8 where rig.ends.count == 1 {
            await settle()
            rig.advance(2)
            await settle()
        }
        #expect(rig.ends.count == 2 && rig.ends[0] == rig.ends[1])
        await rig.tearDown()
    }
}

// MARK: - Routes

extension GPTLiveCallTests {
    private static let engine =
        #""provider":"openai-platform","module":"colliculus","model":"gpt-live-1.2","local":false,"caller_local":false"#

    private func selection(_ engine: String) throws -> CallSelection {
        try GeminiRouteReader.selection(
            Data(#"{"result":{"decision_id":"synthetic-decision","expires_at_ms":42,"engine":{\#(engine)}}}"#.utf8))
    }

    @Test func onlyTheExactRouteIsGPTLive() throws {
        let exact = try selection(Self.engine)
        #expect(exact.route == .gptLive && exact.model == "gpt-live-1.2" && exact.decisionID == "synthetic-decision")
        for (part, replacement) in [
            (#""provider":"openai-platform""#, #""provider":"openai""#), (#""provider":"openai-platform","#, ""),
            (#""module":"colliculus""#, #""module":"routing""#), (#""module":"colliculus","#, ""),
            ("gpt-live-1.2", "gpt-live-1.3"), ("gpt-live-1.2", "GPT-Live-1.2"), ("gpt-live-1.2", "gpt-live"),
            ("gpt-live-1.2", "gpt-realtime-2.1"),
            (#""local":false"#, #""local":true"#), (#""caller_local":false"#, #""caller_local":true"#),
        ] {
            let changed = Self.engine.replacingOccurrences(of: part, with: replacement)
            #expect(throws: CallSelectionError.unsupported, "\(changed)") { _ = try selection(changed) }
        }
        let google = try selection(#""provider":"google","module":"colliculus","model":"gemini-live-1","local":false,"caller_local":false"#)
        #expect(google.route == .gemini)
    }

    /// An OpenAI model that isn't GPT-Live, and GPT-Live's own name from
    /// another provider, are both refused before anything is sent.
    @Test(arguments: [("gpt-live-1.2", "gpt-realtime-2.1"), ("openai-platform", "openai")])
    func anUnsupportedRouteOpensNoCallOfAnyKind(_ part: String, _ replacement: String) async throws {
        let route = Data(String(decoding: Rig.route, as: UTF8.self)
            .replacingOccurrences(of: part, with: replacement).utf8)
        let rig = try await Rig.make(route: route)
        rig.start()
        try #require(await realtimeEventually { rig.session.phase == .unavailable })
        #expect(rig.session.unavailableCause == .unsupportedSelection && rig.peers.isEmpty)
        #expect(rig.computer.sent.isEmpty && !rig.phone.methods.contains(RealtimeWire.Method.token))
        await rig.tearDown()
    }
}

// MARK: - WebRTC

/// The production peer against a second local WebRTC peer that writes the
/// answer. Nothing reaches the network or a vendor.
@MainActor
@Suite(.serialized)
struct GPTLiveConnectionTests {
    private func quietAudio() -> () -> Void {
        let audio = RTCAudioSession.sharedInstance()
        let (manual, enabled) = (audio.useManualAudio, audio.isAudioEnabled)
        audio.useManualAudio = true
        audio.isAudioEnabled = false
        return {
            audio.useManualAudio = manual
            audio.isAudioEnabled = enabled
        }
    }

    @Test(arguments: [true, false])
    func theOfferHoldsItsCandidatesAndVideoNeedsTheVendorsConsent(_ acceptsVideo: Bool) async throws {
        let restore = quietAudio()
        defer { restore() }
        let connection = GPTLiveConnection(microphone: GPTLiveMicrophone())
        defer { connection.close() }
        let offer = try await connection.offer()
        let sections = offer.components(separatedBy: "\r\nm=").dropFirst()
        #expect(sections.map { $0.prefix(while: { $0 != " " }) } == ["audio", "video", "application"])
        let audio = try #require(sections.first)
        let video = try #require(sections.first { $0.hasPrefix("video") })
        #expect(audio.contains("a=sendrecv") && video.contains("a=sendonly"))
        let first = try #require(video.split(separator: " ").dropFirst(3).first?.prefix { $0.isNumber })
        #expect(video.contains("a=rtpmap:\(first) VP8/90000"), "VP8 comes first")
        #expect(video.contains(" H264/90000"))
        #expect(offer.contains("a=candidate:"))

        var answer = try await GeminiConnectionTests.AnswerWriter.answer(for: offer, candidate: nil)
        if !acceptsVideo {
            let parts = answer.components(separatedBy: "\r\nm=video")
            try #require(parts.count == 2)
            answer = parts[0] + "\r\nm=video" + parts[1].replacingOccurrences(of: "a=recvonly", with: "a=inactive")
        }
        try await connection.apply(answer: answer)
        #expect(connection.videoNegotiated == acceptsVideo)

        #expect(!connection.isMicrophoneSending && connection.attachedVideoTrack == nil)
        let factory = WebRTCShared.factory
        let track = factory.videoTrack(with: factory.videoSource(), trackId: "synthetic-camera")
        #expect(!connection.attachVideo(track), "no camera before the peer is connected")
        connection.setAudioEnabled(true)
        #expect(connection.isMicrophoneSending)
        connection.setMicrophoneMuted(true)
        #expect(!connection.isMicrophoneSending)
    }

    /// The real track, turned off from another thread while the main thread
    /// is blocked. WebRTC must need nothing from it.
    @Test func aRealTrackIsRetiredWhileTheMainThreadWaits() async throws {
        let restore = quietAudio()
        defer { restore() }
        let microphone = GPTLiveMicrophone()
        let connection = GPTLiveConnection(microphone: microphone)
        defer { connection.close() }
        let offer = try await connection.offer()
        try await connection.apply(answer: try await GeminiConnectionTests.AnswerWriter.answer(for: offer, candidate: nil))
        connection.setAudioEnabled(true)
        #expect(connection.isMicrophoneSending)
        #expect(finishesWhileTheMainThreadWaits { microphone.retire() })
        #expect(!connection.isMicrophoneSending)
        connection.setAudioEnabled(true)
        connection.setMicrophoneMuted(false)
        #expect(!connection.isMicrophoneSending)
    }

    @Test func aClosedPeerMakesNoOffer() async throws {
        let connection = GPTLiveConnection(microphone: GPTLiveMicrophone())
        connection.close()
        await #expect(throws: GPTLiveConnectionError.closed) { _ = try await connection.offer() }
    }
}

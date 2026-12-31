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

    static func make(route: Data = GPTLiveRig.route, capable: Bool = true, catalog: GeminiGateFixture.Catalog = .full) async throws -> GPTLiveRig {
        try GPTLiveRig(harness: await GeminiCallHarness.make(catalog: catalog), route: route, capable: capable)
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
        let done = GeminiConnectionTestsHelpers.Flag()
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
func settle() async {
    for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(10)) }
}

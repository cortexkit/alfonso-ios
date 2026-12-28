import Foundation
import SubcFed
import Testing
import UIKit
import WebRTC
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Plays the call owner's part for one call, as CallCoordinator does: it
/// feeds the camera every gate from the session, CallKit's audio, hold, the
/// app's state, the screen and the vendor peers.
@MainActor
private final class JourneyOwner {
    let device = FakeCallCamera()
    let peers: GeminiPeerWatch
    private let made: SinkFactory
    var sinks: [RecordingVideoSink] { made.sinks }
    private(set) var camera: GeminiCameraController!
    weak var session: CallSession?
    var held = false { didSet { refresh() } }
    var audioActive = false { didSet { refresh() } }
    var foreground = true { didSet { refresh() } }
    var screenVisible = true { didSet { refresh() } }

    init(now: @escaping @Sendable () -> ContinuousClock.Instant) {
        let made = SinkFactory()
        self.made = made
        peers = GeminiPeerWatch(videoSink: { _ in made.make() })
        camera = GeminiCameraController(device: device, sink: { [unowned self] in peers.readySink }, now: now)
        peers.onChange = { [unowned self] in refresh() }
    }

    func bind(_ session: CallSession) {
        self.session = session
        session.onChange = { [unowned self] in refresh() }
    }

    func refresh() {
        camera.gates = CallCameraGates(session: session, held: held, audioActive: audioActive, foreground: foreground,
                                       screenVisible: screenVisible, connectionReady: peers.isReady)
    }

    var screenState: CallScreenState {
        guard let session else { return CallScreenState() }
        var state = CallScreenState(phase: session.phase, status: session.status, muted: session.muted,
                                    unavailableReason: session.unavailableReason, serviceCause: session.serviceCause,
                                    gemini: session.isGemini)
        state.videoCapable = session.isGemini && session.phase == .live
        state.cameraOn = camera.state == .on
        return state
    }
}

/// One Gemini call from selection to end, on the scripted computer and fake
/// vendor peers, with the camera on a stand-in, then a call routed to an engine
/// this phone doesn't call. Every write, offer, speech, hand-off and frame is
/// counted, so nothing happens twice.
@MainActor
@Suite(.serialized)
struct GeminiCallJourneyTests {
    private typealias H = GeminiCallHarness

    private func events(_ peers: [FakeGeminiPeer], type: String) throws -> [FedJSONObject] {
        try peers.flatMap { try $0.sentEvents() }.filter { $0["event_type"] == .string(type) }
    }

    @Test func aGeminiCallFromSelectionToEndThenAnUnsupportedRoute() async throws {
        let h = try await H.make()
        let computer = RealtimeComputer()
        let transport = HoldingTransport(base: computer)
        let sleeps = CallSleeps()
        computer.answer(CallWire.grant, [.reply(try GeminiSessionRig.grant(callID: H.callID)),
                                         .reply(try GeminiSessionRig.grant(callID: "invented-call"))])
        computer.answer(CallWire.endLease, [.reply(try CallSamples.body("call-module-end-current", set: "head-reader-v3"))])
        computer.answer(RealtimeWire.Method.select, [.reply(GeminiSessionRig.route("gemini-live-1")),
                                                     .reply(try VoiceSamples.routingReply("voice-front-token-realtime"))])
        h.computer.script(.realtimeToken, [
            .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(600))),
            .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(600), address: "https://synthetic.invalid/connect/2")),
        ])
        h.computer.script(.realtimeCallStarted, [.hold])

        // 1. Selection: the production reader takes the synthetic Google route.
        let owner = JourneyOwner(now: h.clock.sendableNow)
        let peers = owner.peers
        let session = CallSession(
            transport: transport, sleep: sleeps.sleep, now: { 100 }, microphone: { true }, newID: { H.callID },
            gemini: h.computer, geminiEnvironment: { peers.watching(h.environment) })
        owner.bind(session)
        session.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { h.computer.isHolding(.realtimeCallStarted) })
        #expect(computer.params(of: RealtimeWire.Method.select).count == 1)
        #expect(session.isGemini && session.phase == .connecting)
        #expect(h.peers.count == 1 && h.peers[0].posts.count == 1)

        // 2. Mute before confirmation; CallKit's audio is already active.
        session.setMuted(true)
        owner.audioActive = true
        owner.camera.toggle()
        #expect(owner.device.permissionRequests == 0, "no camera before the call is live")
        let started = try #require(h.computer.sent(.realtimeCallStarted).first)
        h.computer.release(.realtimeCallStarted, with: .reply(try GeminiCallComputer.standardReply(
            method: FedOperation.realtimeCallStarted.rawValue, params: started)))
        try #require(await realtimeEventually { session.phase == .live })
        session.markAudioStarted()
        let first = h.peers[0]
        #expect(first.remotePlaying && first.microphoneMuted && !first.microphoneSending,
                "the microphone track stays off after activation until unmute")
        #expect(owner.screenState.videoCapable)

        // 3. Camera opt-in: one prompt, one attachment, one frame a second.
        owner.camera.toggle()
        #expect(owner.device.permissionRequests == 1 && owner.camera.state == .requesting)
        owner.device.answer(true)
        #expect(owner.camera.state == .on && owner.sinks.count == 1 && owner.sinks[0].attachments == 1)
        owner.device.emit()
        try #require(await realtimeEventually { owner.camera.framesFed == 1 })
        owner.device.emit()
        try await Task.sleep(for: .milliseconds(30))
        #expect(owner.camera.framesFed == 1)
        h.advance(to: 1)
        owner.device.emit()
        try #require(await realtimeEventually { owner.camera.framesFed == 2 })

        // 4. Hold stops the camera and the audio; a tap while held does nothing.
        owner.held = true
        session.suspendAudio()
        #expect(owner.camera.state == .off && owner.sinks[0].detachments == 1 && !owner.device.isCapturing)
        #expect(!first.remotePlaying && !first.microphoneSending)
        owner.camera.toggle()
        #expect(owner.device.starts.count == 1 && owner.sinks[0].attachments == 1)
        owner.held = false
        session.markAudioStarted()
        #expect(first.remotePlaying && owner.camera.state == .off, "audio resumes; the camera waits for a tap")
        session.setMuted(false)
        #expect(first.microphoneSending)

        // 5 and 6. A person's line and a usage event.
        let line = "Please pass the build status to ALE."
        try first.deliver(H.transcript("start", "synthetic-line-1", source: "user"))
        try first.deliver(H.transcript("delta", "synthetic-line-1", text: line))
        try first.deliver(H.transcript("stop", "synthetic-line-1"))
        try first.deliver(H.usage(42))
        try #require(await realtimeEventually { session.caption.text.contains("build status") })

        // 7. A confirmed hand-off: the line is reported and acknowledged
        // before the one tool call, and the one result goes back unchanged.
        try first.deliver(H.functionCall("synthetic-hand-off", name: "hand_off"))
        try #require(await realtimeEventually { (try? self.events(h.peers, type: "function_result").count) == 1 })
        let methods = h.computer.sent.map(\.method)
        let report = try #require(methods.firstIndex(of: FedOperation.realtimeCallReport.rawValue))
        let tool = try #require(methods.firstIndex(of: FedOperation.realtimeToolCall.rawValue))
        #expect(report < tool)
        let reported = try h.computer.sent(.realtimeCallReport).map { String(decoding: try $0.jsonData(), as: UTF8.self) }
        #expect(reported.contains { $0.contains(line) })
        let result = try #require(try events(h.peers, type: "function_result").first)
        #expect(result["call_id"] == .string("synthetic-hand-off") && result["is_error"] == .boolean(false))
        #expect(result["result"] == .object(["text": .string("Synthetic result")]))
        #expect(session.status == .started && owner.screenState.statusLine(agent: "ALE") == "", "a hand-off stays neutral")

        // 8. The watch reopens and repeats a say: it is spoken once.
        try #require(await realtimeEventually { h.computer.watchOpens == 1 })
        let say: [String: any Sendable] = ["call_id": H.callID, "type": "say", "at_ms": 0,
                                           "say_id": "synthetic-say-1", "text": "The build passed."]
        try h.computer.push(say)
        try #require(await realtimeEventually { (try? self.events(h.peers, type: "input").count) == 1 })
        h.computer.setConnected(false)
        try await Task.sleep(for: .milliseconds(30))
        h.computer.setConnected(true)
        try #require(await realtimeEventually { h.computer.watchOpens == 2 })
        try h.computer.push(say)
        try await Task.sleep(for: .milliseconds(50))
        #expect(try events(h.peers, type: "input").count == 1)

        // 9. Vendor loss stops the camera at once; the same interaction
        // reopens on one new peer, and the camera waits for a new tap.
        owner.camera.toggle()
        #expect(owner.camera.state == .on && owner.sinks[0].attachments == 2)
        first.lose()
        #expect(owner.camera.state == .off && owner.sinks[0].detachments == 2 && !peers.isReady)
        try #require(await realtimeEventually { h.peers.count == 2 && h.peers[1].isOpen && peers.isReady })
        let second = h.peers[1]
        #expect(second.posts.map(\.absoluteString) == ["https://synthetic.invalid/connect/2"])
        #expect(h.computer.count(.realtimeCallStarted) == 1 && h.computer.count(.realtimeToken) == 2)
        #expect(second.remotePlaying && second.microphoneSending, "audio and the unmuted microphone carry over")
        #expect(owner.camera.state == .off && owner.sinks.count == 2 && owner.sinks[1].attachments == 0)
        owner.camera.toggle()
        #expect(owner.camera.state == .on && owner.sinks[1].attachments == 1)
        h.advance(to: 3)
        owner.device.emit()
        try #require(await realtimeEventually { owner.camera.framesFed == 3 })

        // 10. The call ends: the camera stops, the vendor gets one
        // interaction.complete and the computer one final.
        session.end(agentID: "synthetic-agent")
        #expect(owner.camera.state == .off && owner.sinks[1].detachments == 1)
        #expect(try second.sentTypes().filter { $0 == "interaction.complete" }.count == 1)
        owner.device.emit()
        h.advance(to: 6)
        try #require(await realtimeEventually { h.finals.count == 1 })
        #expect(h.bareEnds.isEmpty && h.computer.count(.realtimeCallEnded) == 1)
        #expect(owner.screenState.statusLine(agent: "ALE") == "Call ended")
        await session.cleanup?.value

        // Nothing happened twice.
        #expect(h.peers.count == 2 && h.peers.allSatisfy { $0.posts.count == 1 })
        #expect(h.computer.count(.realtimeToolCall) == 1)
        #expect(try events(h.peers, type: "function_result").count == 1)
        #expect(try events(h.peers, type: "input").count == 1)
        #expect(owner.device.permissionRequests == 1 && owner.camera.framesFed == 3)
        #expect(owner.sinks.map(\.attachments) == [2, 1])

        // 11. The next call is routed to an engine this phone doesn't call: it
        // is unavailable before any token, and no camera is offered.
        let nextOwner = JourneyOwner(now: h.clock.sendableNow)
        let nextPeers = nextOwner.peers
        let next = CallSession(
            transport: transport, sleep: sleeps.sleep, now: { 100 }, microphone: { true }, newID: { "invented-call" },
            gemini: h.computer, geminiEnvironment: { nextPeers.watching(h.environment) }, gptLive: h.computer)
        nextOwner.bind(next)
        nextOwner.audioActive = true
        next.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { next.phase != .connecting })
        #expect(next.phase == .unavailable && next.unavailableCause == .unsupportedSelection)
        nextOwner.camera.toggle()
        #expect(nextOwner.device.permissionRequests == 0 && nextOwner.camera.state == .off)
        #expect(!nextOwner.screenState.videoCapable)
        await next.cleanup?.value
        #expect(h.peers.count == 2 && h.computer.count(.realtimeToken) == 2, "the refused route asks for no token")
        await h.tearDown()
    }
}

import Foundation
import WebRTC

/// One WebRTC peer as a GPT-Live call drives it. The computer carries the
/// offer and the answer, so the peer never contacts the vendor's HTTP
/// service. Tests supply stand-ins.
@MainActor
protocol GPTLivePeer: CallVideoSink {
    /// Every message from the data channel in delivery order, from the first
    /// one on. It finishes when the peer closes.
    var messages: AsyncStream<Data> { get }
    /// Called at most once, when the peer or its data channel failed. Never
    /// called for `close()`.
    var onLoss: (@MainActor () -> Void)? { get set }
    /// Called when `isVideoReady` changes.
    var onVideoReadinessChange: (@MainActor () -> Void)? { get set }
    /// Video is negotiated and the peer is connected now.
    var isVideoReady: Bool { get }
    /// The complete offer, with every network candidate in it.
    func offer() async throws -> String
    func apply(answer: String) async throws
    func setAudioEnabled(_ enabled: Bool)
    func setMicrophoneMuted(_ muted: Bool)
    func level() async -> CGFloat
    func remoteLevel() async -> CGFloat
    func close()
}

enum GPTLiveConnectionError: Error, Equatable {
    case offerFailed, answerRejected, closed
}

/// The WebRTC peer of one GPT-Live call: one microphone track, the vendor's
/// audio, an empty send-only video slot, and the `oai-events` data channel
/// the phone creates. Both audio directions stay off until the call enables
/// them, and the video slot stays empty until the person turns the camera on.
@MainActor
final class GPTLiveConnection: GPTLivePeer {
    nonisolated static let eventsLabel = "oai-events"

    private enum Phase { case idle, offering, offered, answered, closed }

    let messages: AsyncStream<Data>
    var onLoss: (@MainActor () -> Void)?
    var onVideoReadinessChange: (@MainActor () -> Void)?
    private(set) var videoNegotiated = false

    private let delegate: Delegate
    private var phase = Phase.idle
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private let microphone: GPTLiveMicrophone
    private var video: RTCRtpTransceiver?
    private var gathering: CheckedContinuation<Void, any Error>?
    private var peerConnected = false
    private var channelOpen = false
    private var lost = false
    private var wasVideoReady = false
    private var audioEnabled = false
    private var microphoneMuted = false

    init(microphone: GPTLiveMicrophone) {
        self.microphone = microphone
        let (messages, continuation) = AsyncStream.makeStream(of: Data.self)
        self.messages = messages
        delegate = Delegate(messages: continuation)
        delegate.owner = self
    }

    // MARK: Negotiation

    func offer() async throws -> String {
        guard phase == .idle else { throw GPTLiveConnectionError.closed }
        phase = .offering
        do {
            let peer = try makePeer()
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            let offer = try await WebRTCShared.offer(peer, constraints: constraints,
                                                     failure: GPTLiveConnectionError.offerFailed)
            guard phase == .offering else { throw GPTLiveConnectionError.closed }
            try await WebRTCShared.setLocal(peer, RTCSessionDescription(type: .offer, sdp: offer),
                                            failure: GPTLiveConnectionError.offerFailed)
            guard phase == .offering else { throw GPTLiveConnectionError.closed }
            // The offer is sent once with no later candidates, so it has to
            // hold them all.
            if peer.iceGatheringState != .complete {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    gathering = continuation
                }
            }
            guard phase == .offering, let complete = peer.localDescription?.sdp, !complete.isEmpty else {
                throw GPTLiveConnectionError.offerFailed
            }
            phase = .offered
            return complete
        } catch {
            close()
            throw error
        }
    }

    func apply(answer: String) async throws {
        guard phase == .offered, let peer else { throw GPTLiveConnectionError.closed }
        do {
            // The vendor's SDP is applied exactly as it arrived.
            try await WebRTCShared.setRemote(peer, RTCSessionDescription(type: .answer, sdp: answer),
                                             failure: GPTLiveConnectionError.answerRejected)
            guard phase == .offered else { throw GPTLiveConnectionError.closed }
            phase = .answered
            videoNegotiated = WebRTCShared.isSendOnly(video)
            applyAudio()
            videoReadinessMayHaveChanged()
        } catch {
            close()
            throw error
        }
    }

    private func makePeer() throws -> RTCPeerConnection {
        let factory = WebRTCShared.factory
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let peer = factory.peerConnection(with: configuration, constraints: constraints, delegate: delegate) else {
            throw GPTLiveConnectionError.offerFailed
        }
        self.peer = peer
        // The channel and its delegate exist before the offer is made, so the
        // vendor's first event cannot be missed.
        guard let channel = peer.dataChannel(forLabel: Self.eventsLabel, configuration: RTCDataChannelConfiguration())
        else { throw GPTLiveConnectionError.offerFailed }
        channel.delegate = delegate
        self.channel = channel
        let track = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "call-microphone")
        microphone.attach(track)
        guard peer.add(track, streamIds: ["call"]) != nil else { throw GPTLiveConnectionError.offerFailed }
        guard let video = WebRTCShared.addCameraSlot(to: peer) else { throw GPTLiveConnectionError.offerFailed }
        self.video = video
        applyAudio()
        return peer
    }

    // MARK: WebRTC observations, on the main actor

    fileprivate func gatheringStateChanged(_ state: RTCIceGatheringState) {
        guard state == .complete else { return }
        gathering?.resume()
        gathering = nil
    }

    fileprivate func peerStateChanged(_ state: RTCPeerConnectionState) {
        guard phase != .closed else { return }
        switch state {
        case .connected: peerConnected = true
        // A disconnection can recover, but nothing reaches the vendor meanwhile.
        case .disconnected: peerConnected = false
        case .failed:
            peerConnected = false
            reportLoss()
        default: return
        }
        videoReadinessMayHaveChanged()
    }

    fileprivate func channelStateChanged(_ state: RTCDataChannelState) {
        guard phase != .closed else { return }
        switch state {
        case .open: channelOpen = true
        case .closing, .closed:
            channelOpen = false
            reportLoss()
        default: return
        }
        videoReadinessMayHaveChanged()
    }

    private func reportLoss() {
        guard !lost else { return }
        lost = true
        onLoss?()
    }

    // MARK: Media

    func setAudioEnabled(_ enabled: Bool) {
        audioEnabled = enabled
        applyAudio()
    }

    func setMicrophoneMuted(_ muted: Bool) {
        microphoneMuted = muted
        applyAudio()
    }

    private func applyAudio() {
        let playing = audioEnabled && phase == .answered && !lost
        microphone.setEnabled(playing && !microphoneMuted)
        peer?.transceivers.first { $0.mediaType == .audio }?.receiver.track?.isEnabled = playing
    }

    var isVideoReady: Bool { phase == .answered && videoNegotiated && peerConnected && channelOpen && !lost }

    private func videoReadinessMayHaveChanged() {
        let ready = isVideoReady
        guard ready != wasVideoReady else { return }
        wasVideoReady = ready
        // A connection that recovers does not start sending video again.
        if !ready { detachVideo() }
        onVideoReadinessChange?()
    }

    @discardableResult
    func attachVideo(_ track: RTCVideoTrack) -> Bool {
        guard isVideoReady, let video else { return false }
        video.sender.track = track
        return true
    }

    func detachVideo() {
        video?.sender.track = nil
    }

    func level() async -> CGFloat {
        guard let peer, phase != .closed else { return 0 }
        return await WebRTCShared.microphoneLevel(peer)
    }

    func remoteLevel() async -> CGFloat {
        guard let peer, phase != .closed else { return 0 }
        return await WebRTCShared.remoteLevel(peer)
    }

    // MARK: Closing

    /// Closes everything. Safe to call more than once, and while an offer is
    /// still waiting for candidates, which then throws.
    func close() {
        guard phase != .closed else { return }
        phase = .closed
        applyAudio()
        detachVideo()
        onLoss = nil
        onVideoReadinessChange = nil
        delegate.finish()
        delegate.owner = nil
        gathering?.resume(throwing: GPTLiveConnectionError.closed)
        gathering = nil
        channel?.delegate = nil
        channel?.close()
        channel = nil
        peer?.close()
        peer = nil
        microphone.detach()
        video = nil
    }

    // MARK: Inspection for tests

    var isMicrophoneSending: Bool { microphone.isSending }
    var attachedVideoTrack: RTCMediaStreamTrack? { video?.sender.track }

    /// WebRTC calls its delegates on its own threads. Messages go straight
    /// into the stream, which keeps their order; states go to the main actor.
    /// Each connection has its own delegate, so a closed connection's late
    /// callbacks reach no later call.
    final class Delegate: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
        private let messages: AsyncStream<Data>.Continuation
        @MainActor weak var owner: GPTLiveConnection?

        init(messages: AsyncStream<Data>.Continuation) {
            self.messages = messages
        }

        func finish() { messages.finish() }

        // MARK: RTCDataChannelDelegate

        func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
            guard !buffer.isBinary else { return }
            messages.yield(buffer.data)
        }

        func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
            let state = dataChannel.readyState
            Task { @MainActor [weak self] in self?.owner?.channelStateChanged(state) }
        }

        // MARK: RTCPeerConnectionDelegate

        @objc(peerConnection:didChangeConnectionState:)
        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
            Task { @MainActor [weak self] in self?.owner?.peerStateChanged(newState) }
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
            Task { @MainActor [weak self] in self?.owner?.gatheringStateChanged(newState) }
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
        func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
    }
}

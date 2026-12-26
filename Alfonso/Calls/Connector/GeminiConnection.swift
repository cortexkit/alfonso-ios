import Foundation
import Synchronization
import WebRTC
import SubcFed

/// Why an open connection to Google was lost. A clean close, which the call
/// owner starts itself, raises nothing; only these do.
enum GeminiVendorLoss: Sendable, Equatable {
    /// The peer connection reported `.failed` after it had opened.
    case peerFailed
    /// Google's events channel started closing or closed.
    case eventsChannelClosed
}

/// One delivery from Google's events channel, in the order the channel
/// delivered them.
enum GeminiChannelDelivery: Sendable {
    /// A message, with its receipt instant and budget reservation.
    case message(GeminiRawMessage)
    /// A message that did not fit the call's payload budget. The call ends
    /// locally incomplete; nothing after it is delivered.
    case oversized(GeminiRawMessage.CaptureFailure)
}

/// What the connection needs from the events channel it sends on. WebRTC's
/// data channel provides it; tests supply a stand-in.
protocol GeminiEventsChannel: AnyObject {
    var bufferedAmount: UInt64 { get }
    func sendData(_ data: RTCDataBuffer) -> Bool
    func close()
}

extension RTCDataChannel: GeminiEventsChannel {}

/// The clock, timer and offer exchange a connection uses. Production uses
/// the defaults; tests replace them so nothing waits for real time or
/// reaches the network.
struct GeminiConnectionEnvironment: Sendable {
    var exchange: GeminiOfferExchange = .production
    /// The one deadline for the whole open: offer, post, answer, peer,
    /// events channel and `interaction.connected`.
    var openTimeout: Duration = .seconds(15)
    /// A monotonic clock that keeps counting while the device sleeps.
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    var sleep: @Sendable (ContinuousClock.Instant) async throws -> Void = {
        try await Task.sleep(until: $0, clock: .continuous)
    }
}

/// One WebRTC connection to a Gemini Live interaction. It offers audio, an
/// empty send-only video slot and a data channel, posts the offer as JSON to
/// the address the computer supplied, and then talks to Google only over the
/// `events` channel Google itself opens. The local channel of the same name
/// exists for negotiation and never carries anything.
///
/// A connection belongs to one peer. A replacement peer is a new connection
/// with a new `outboundChannelID`; a retired connection's callbacks reach no
/// one. Media stays off until the call owner enables it.
@MainActor
final class GeminiConnection: GeminiOutboundChannel {
    nonisolated static let eventsLabel = "events"

    private static var lastConnectionID: UInt64 = 0

    private enum Phase { case idle, opening, open, closed }

    let outboundChannelID: GeminiOutboundChannelID
    let interactionID: String
    /// Every message from Google's events channel, in delivery order, from
    /// the first channel callback on, including before the peer is ready.
    /// It finishes when the connection closes.
    let messages: AsyncStream<GeminiChannelDelivery>
    /// Receives WebRTC's callbacks on WebRTC's threads.
    let delegate: Delegate

    private let environment: GeminiConnectionEnvironment
    private let inbox: Inbox
    private var phase = Phase.idle
    private var peer: RTCPeerConnection?
    private var localChannel: RTCDataChannel?
    private var eventsChannel: (any GeminiEventsChannel)?
    private var eventsChannelID: ObjectIdentifier?
    private var eventsChannelState: RTCDataChannelState?
    private var microphoneTrack: RTCAudioTrack?
    private var video: RTCRtpTransceiver?
    private(set) var videoNegotiated = false
    /// The answer SDP exactly as it was handed to WebRTC, once WebRTC took it.
    private(set) var appliedAnswer: String?
    private var peerConnected = false
    private var connectedAnnounced = false
    private var audioEnabled = false
    private var microphoneMuted = false
    private var mediaStopped = false
    private var lossReported = false
    private var lastBufferedAmount: UInt64 = 0
    private var writableHandler: (@MainActor () -> Void)?
    private var lossHandler: (@MainActor (GeminiOutboundChannelID, GeminiVendorLoss) -> Void)?
    private var deadlineTask: Task<Void, Never>?
    private var negotiation: Task<Void, Never>?
    private var opening: CheckedContinuation<Void, any Error>?
    private var openFailure: GeminiConnectionError?

    init(interactionID: String, budget: CallPayloadBudget,
         environment: GeminiConnectionEnvironment = GeminiConnectionEnvironment()) {
        Self.lastConnectionID += 1
        outboundChannelID = GeminiOutboundChannelID(value: Self.lastConnectionID)
        self.interactionID = interactionID
        self.environment = environment
        let (messages, continuation) = AsyncStream.makeStream(of: GeminiChannelDelivery.self)
        self.messages = messages
        inbox = Inbox(interactionID: interactionID, budget: budget, now: environment.now, continuation: continuation)
        delegate = Delegate(inbox: inbox)
        delegate.owner = self
    }

    // MARK: Opening

    /// Opens the connection to `url`, the full HTTPS address that already
    /// carries the pass. It returns once the peer is connected, Google's
    /// events channel is open and `interaction.connected` arrived on it, all
    /// within one deadline that starts before the offer is made. The offer
    /// is posted at most once, and the address is kept nowhere.
    ///
    /// Throws a `GeminiConnectionError`; a failed or cancelled open leaves
    /// the connection closed.
    func open(url: URL) async throws {
        guard phase == .idle else { throw GeminiConnectionError.closed }
        do { try GeminiOfferExchange.checkAddress(url) } catch {
            close()
            throw error
        }
        phase = .opening
        // Fixed now, so no later signal can move it.
        let deadline = environment.now() + environment.openTimeout
        let sleep = environment.sleep
        deadlineTask = Task { [weak self] in
            do { try await sleep(deadline) } catch { return }
            self?.openTimedOut()
        }
        negotiation = Task { [weak self] in await self?.negotiate(url: url) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if let openFailure {
                    continuation.resume(throwing: openFailure)
                } else if phase == .open {
                    continuation.resume()
                } else {
                    opening = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.failOpening(.closed) }
        }
    }

    private func negotiate(url: URL) async {
        do {
            let peer = try makePeer()
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            let offer = try await WebRTCShared.offer(peer, constraints: constraints,
                                                     failure: GeminiConnectionError.offerFailed)
            guard isNegotiating(peer) else { return }
            try await WebRTCShared.setLocal(peer, RTCSessionDescription(type: .offer, sdp: offer),
                                            failure: GeminiConnectionError.offerFailed)
            guard isNegotiating(peer) else { return }
            let answer = try await environment.exchange.answer(offer: offer, url: url)
            guard isNegotiating(peer) else { return }
            // The vendor's SDP is applied exactly as it arrived.
            try await WebRTCShared.setRemote(peer, RTCSessionDescription(type: .answer, sdp: answer),
                                             failure: GeminiConnectionError.answerRejected)
            guard isNegotiating(peer) else { return }
            appliedAnswer = answer
            videoNegotiated = WebRTCShared.isSendOnly(video)
            settleOpening()
        } catch {
            failOpening(error as? GeminiConnectionError ?? .offerFailed)
        }
    }

    private func makePeer() throws -> RTCPeerConnection {
        let factory = WebRTCShared.factory
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let peer = factory.peerConnection(with: configuration, constraints: constraints, delegate: delegate) else {
            throw GeminiConnectionError.offerFailed
        }
        self.peer = peer
        let track = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "call-microphone")
        microphoneTrack = track
        peer.add(track, streamIds: ["call"])
        guard let video = WebRTCShared.addCameraSlot(to: peer),
              let local = peer.dataChannel(forLabel: Self.eventsLabel, configuration: RTCDataChannelConfiguration())
        else { throw GeminiConnectionError.offerFailed }
        self.video = video
        localChannel = local
        inbox.bind(peer: ObjectIdentifier(peer), localChannel: ObjectIdentifier(local))
        applyMedia()
        return peer
    }

    private func isNegotiating(_ peer: RTCPeerConnection) -> Bool {
        phase == .opening && self.peer === peer
    }

    private func settleOpening() {
        guard phase == .opening, appliedAnswer != nil, peerConnected, eventsChannelState == .open,
              connectedAnnounced else { return }
        phase = .open
        deadlineTask?.cancel()
        deadlineTask = nil
        negotiation = nil
        opening?.resume()
        opening = nil
    }

    private func openTimedOut() {
        failOpening(.openTimedOut)
    }

    private func failOpening(_ error: GeminiConnectionError) {
        guard phase == .opening else { return }
        phase = .closed
        teardown()
        openFailure = error
        opening?.resume(throwing: error)
        opening = nil
    }

    // MARK: WebRTC observations, on the main actor

    fileprivate func peerStateChanged(_ state: RTCPeerConnectionState) {
        switch state {
        case .connected:
            // Readiness latches: a later temporary disconnection can recover.
            guard phase == .opening else { return }
            peerConnected = true
            settleOpening()
        case .failed:
            if phase == .opening { failOpening(.peerFailed) } else { reportLoss(.peerFailed) }
        default:
            break
        }
    }

    fileprivate func eventsChannelOpened(_ channel: any GeminiEventsChannel, id: ObjectIdentifier,
                                         state: RTCDataChannelState) {
        guard phase == .opening || phase == .open, eventsChannel == nil else { return }
        eventsChannel = channel
        eventsChannelID = id
        lastBufferedAmount = channel.bufferedAmount
        eventsChannelStateChanged(state, id: id)
    }

    fileprivate func eventsChannelStateChanged(_ state: RTCDataChannelState, id: ObjectIdentifier) {
        guard phase == .opening || phase == .open, id == eventsChannelID else { return }
        eventsChannelState = state
        if phase == .open { writableHandler?() }
        switch state {
        case .open:
            settleOpening()
        case .closing, .closed:
            if phase == .opening { failOpening(.eventsChannelClosed) } else { reportLoss(.eventsChannelClosed) }
        default:
            break
        }
    }

    fileprivate func bufferedAmountChanged(to amount: UInt64, id: ObjectIdentifier) {
        guard phase == .open, id == eventsChannelID else { return }
        let decreased = amount < lastBufferedAmount
        lastBufferedAmount = amount
        if decreased { writableHandler?() }
    }

    fileprivate func interactionConnected(on id: ObjectIdentifier) {
        guard phase == .opening, id == inbox.eventsChannel else { return }
        connectedAnnounced = true
        settleOpening()
    }

    private func reportLoss(_ loss: GeminiVendorLoss) {
        guard phase == .open, !lossReported else { return }
        lossReported = true
        lossHandler?(outboundChannelID, loss)
    }

    // MARK: Sending

    var isOpen: Bool {
        phase == .open && !lossReported && eventsChannel != nil && eventsChannelState == .open
    }

    /// Offers one event to Google's events channel, never to the local one.
    func send(_ event: Data) -> GeminiOutboundSend {
        guard isOpen, let eventsChannel else { return .rejected }
        guard eventsChannel.sendData(RTCDataBuffer(data: event, isBinary: false)) else { return .rejected }
        lastBufferedAmount = eventsChannel.bufferedAmount
        return .enqueued
    }

    func setWritableHandler(_ handler: (@MainActor () -> Void)?) {
        writableHandler = phase == .closed ? nil : handler
    }

    /// Installs the handler for vendor loss after the connection opened: a
    /// failed peer or a closing events channel. It is called at most once
    /// per connection, with this connection's id, and never for `close()`.
    func setVendorLossHandler(_ handler: (@MainActor (GeminiOutboundChannelID, GeminiVendorLoss) -> Void)?) {
        lossHandler = phase == .closed ? nil : handler
    }

    // MARK: Media

    /// Turns both audio directions of this peer on or off. The shared audio
    /// session is the call owner's; this only decides whether this peer's
    /// microphone track sends and its remote track plays.
    func setAudioEnabled(_ enabled: Bool) {
        audioEnabled = enabled
        applyMedia()
    }

    /// Mutes the microphone track only; remote audio keeps playing.
    func setMicrophoneMuted(_ muted: Bool) {
        microphoneMuted = muted
        applyMedia()
    }

    /// Stops audio both ways and detaches video for good, while the events
    /// channel stays open for the last usage event until `close()`.
    func stopMedia() {
        mediaStopped = true
        applyMedia()
        detachVideo()
    }

    private func applyMedia() {
        let playing = audioEnabled && !mediaStopped && phase != .closed
        microphoneTrack?.isEnabled = playing && !microphoneMuted
        remoteAudioTrack?.isEnabled = playing
    }

    private var remoteAudioTrack: RTCMediaStreamTrack? {
        peer?.transceivers.first { $0.mediaType == .audio }?.receiver.track
    }

    /// Puts `track` into the negotiated video slot without renegotiating.
    /// Refused unless the connection is open, Google accepted video and media has not stopped.
    @discardableResult
    func attachVideo(_ track: RTCVideoTrack) -> Bool {
        guard phase == .open, !mediaStopped, videoNegotiated, let video else { return false }
        video.sender.track = track
        return true
    }

    func detachVideo() {
        video?.sender.track = nil
    }

    /// The microphone's level now, from 0 to 1, as a call connection reports it.
    func level() async -> CGFloat {
        guard let peer, phase != .closed else { return 0 }
        return await WebRTCShared.microphoneLevel(peer)
    }

    /// The level of Google's audio now, as a call connection reports it.
    func remoteLevel() async -> CGFloat {
        guard let peer, phase != .closed else { return 0 }
        return await WebRTCShared.remoteLevel(peer)
    }

    // MARK: Closing

    /// Closes everything. Safe to call more than once, and while `open` is
    /// still waiting, which then throws `.closed`. Raises no vendor loss.
    func close() {
        guard phase != .closed else { return }
        let wasOpening = phase == .opening
        phase = .closed
        teardown()
        if wasOpening {
            openFailure = .closed
            opening?.resume(throwing: GeminiConnectionError.closed)
            opening = nil
        }
    }

    private func teardown() {
        deadlineTask?.cancel()
        deadlineTask = nil
        negotiation?.cancel()
        negotiation = nil
        inbox.close()
        delegate.owner = nil
        writableHandler = nil
        lossHandler = nil
        applyMedia()
        detachVideo()
        eventsChannel?.close()
        eventsChannel = nil
        localChannel?.close()
        localChannel = nil
        peer?.close()
        peer = nil
        microphoneTrack = nil
        video = nil
    }

    // MARK: Inspection for tests

    var peerIdentity: ObjectIdentifier? { peer.map { ObjectIdentifier($0) } }
    var localChannelIdentity: ObjectIdentifier? { localChannel.map { ObjectIdentifier($0) } }
    /// WebRTC's own rendering of the remote description it holds.
    var remoteDescriptionSDP: String? { peer?.remoteDescription?.sdp }
    var isMicrophoneSending: Bool { microphoneTrack?.isEnabled ?? false }
    var isRemoteAudioPlaying: Bool { remoteAudioTrack?.isEnabled ?? false }
    var attachedVideoTrack: RTCMediaStreamTrack? { video?.sender.track }
    var hasVideoSlot: Bool { video != nil }
}

extension GeminiConnection {
    /// Lets WebRTC's data channel cross to the main actor. The connection
    /// only ever uses it there.
    struct EventsChannelHandle: @unchecked Sendable {
        let channel: any GeminiEventsChannel
    }

    /// The part of the connection WebRTC's threads touch: which peer and
    /// channel are current, and the capture of each message into the stream.
    /// A short memory-only lock guards it and never calls out, except to
    /// reserve budget and to yield to the stream, neither of which waits.
    final class Inbox: Sendable {
        private struct State {
            var peer: ObjectIdentifier?
            var localChannel: ObjectIdentifier?
            var eventsChannel: ObjectIdentifier?
            var closed = false
            var stopped = false
            var connectedSeen = false
        }

        private let interactionID: String
        private let budget: CallPayloadBudget
        private let now: @Sendable () -> ContinuousClock.Instant
        private let continuation: AsyncStream<GeminiChannelDelivery>.Continuation
        private let state = Mutex(State())

        init(interactionID: String, budget: CallPayloadBudget, now: @escaping @Sendable () -> ContinuousClock.Instant,
             continuation: AsyncStream<GeminiChannelDelivery>.Continuation) {
            self.interactionID = interactionID
            self.budget = budget
            self.now = now
            self.continuation = continuation
        }

        var eventsChannel: ObjectIdentifier? { state.withLock { $0.eventsChannel } }

        func bind(peer: ObjectIdentifier, localChannel: ObjectIdentifier) {
            state.withLock { state in
                guard !state.closed else { return }
                state.peer = peer
                state.localChannel = localChannel
            }
        }

        func isCurrent(peer: ObjectIdentifier) -> Bool {
            state.withLock { !$0.closed && $0.peer == peer }
        }

        func isCurrent(channel: ObjectIdentifier) -> Bool {
            state.withLock { !$0.closed && $0.eventsChannel == channel }
        }

        /// Accepts the first channel named `events` that this connection's
        /// peer reports as opened by the other side. The local channel of the
        /// same name, a second remote one and any other name are refused.
        func accept(channel: ObjectIdentifier, label: String, peer: ObjectIdentifier) -> Bool {
            state.withLock { state in
                guard !state.closed, state.peer == peer, state.eventsChannel == nil,
                      channel != state.localChannel, label == GeminiConnection.eventsLabel else { return false }
                state.eventsChannel = channel
                return true
            }
        }

        /// Captures one message from `channel` into the stream, with the
        /// receipt instant read here, in the delivery callback. Returns true
        /// when this message is the first `interaction.connected` for this
        /// interaction.
        func deliver(_ bytes: Data, from channel: ObjectIdentifier) -> Bool {
            let awaitingConnected: Bool = state.withLock { state in
                guard !state.closed, !state.stopped, state.eventsChannel == channel else { return false }
                do throws(GeminiRawMessage.CaptureFailure) {
                    let message = try GeminiRawMessage.capture(bytes, budget: budget, now: now)
                    continuation.yield(.message(message))
                } catch {
                    // The call ends locally incomplete; nothing later counts.
                    state.stopped = true
                    continuation.yield(.oversized(error))
                    return false
                }
                return !state.connectedSeen
            }
            guard awaitingConnected, Self.announcesConnection(bytes, interactionID: interactionID) else { return false }
            return state.withLock { state in
                guard !state.closed, !state.connectedSeen else { return false }
                state.connectedSeen = true
                return true
            }
        }

        /// Whether `bytes` is an `interaction.connected` the call's event
        /// decoder would also accept: a single object with unique member
        /// names, no usage, and no interaction id other than this one.
        static func announcesConnection(_ bytes: Data, interactionID: String) -> Bool {
            guard let scan = try? GeminiTopLevelScanner.scan(bytes),
                  scan.value("event_type") == .value(.string(GeminiEventDecoder.connected)),
                  scan.member("usage") == nil else { return false }
            switch scan.value("interaction_id") {
            case .absent: return true
            case let .value(.string(id)): return id.utf8.elementsEqual(interactionID.utf8)
            default: return false
            }
        }

        func close() {
            state.withLock { state in
                guard !state.closed else { return }
                state.closed = true
                continuation.finish()
            }
        }
    }

    /// WebRTC calls its delegates on its own threads. Each callback is first
    /// checked against this connection's current peer and events channel,
    /// then forwarded to the main actor. Messages are captured right here,
    /// so their order and receipt instants are the channel's own.
    final class Delegate: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
        private let inbox: Inbox
        @MainActor weak var owner: GeminiConnection?

        init(inbox: Inbox) {
            self.inbox = inbox
        }

        func peerStateChanged(_ state: RTCPeerConnectionState, peer: ObjectIdentifier) {
            guard inbox.isCurrent(peer: peer) else { return }
            Task { @MainActor [weak self] in self?.owner?.peerStateChanged(state) }
        }

        @discardableResult
        func channelOpened(_ handle: EventsChannelHandle, id: ObjectIdentifier, label: String,
                           state: RTCDataChannelState, peer: ObjectIdentifier) -> Bool {
            guard inbox.accept(channel: id, label: label, peer: peer) else { return false }
            Task { @MainActor [weak self] in self?.owner?.eventsChannelOpened(handle.channel, id: id, state: state) }
            return true
        }

        func channelStateChanged(_ state: RTCDataChannelState, id: ObjectIdentifier) {
            guard inbox.isCurrent(channel: id) else { return }
            Task { @MainActor [weak self] in self?.owner?.eventsChannelStateChanged(state, id: id) }
        }

        func bufferedAmountChanged(to amount: UInt64, id: ObjectIdentifier) {
            guard inbox.isCurrent(channel: id) else { return }
            Task { @MainActor [weak self] in self?.owner?.bufferedAmountChanged(to: amount, id: id) }
        }

        func received(_ bytes: Data, from id: ObjectIdentifier) {
            guard inbox.deliver(bytes, from: id) else { return }
            Task { @MainActor [weak self] in self?.owner?.interactionConnected(on: id) }
        }

        // MARK: RTCPeerConnectionDelegate

        @objc(peerConnection:didChangeConnectionState:)
        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
            peerStateChanged(newState, peer: ObjectIdentifier(peerConnection))
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
            // The delegate is set before this callback returns, so the
            // channel's first message already reaches `received`.
            if channelOpened(EventsChannelHandle(channel: dataChannel), id: ObjectIdentifier(dataChannel),
                             label: dataChannel.label, state: dataChannel.readyState,
                             peer: ObjectIdentifier(peerConnection)) {
                dataChannel.delegate = self
            }
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
        func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

        // MARK: RTCDataChannelDelegate

        func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
            channelStateChanged(dataChannel.readyState, id: ObjectIdentifier(dataChannel))
        }

        func dataChannel(_ dataChannel: RTCDataChannel, didChangeBufferedAmount amount: UInt64) {
            bufferedAmountChanged(to: dataChannel.bufferedAmount, id: ObjectIdentifier(dataChannel))
        }

        func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
            received(buffer.data, from: ObjectIdentifier(dataChannel))
        }
    }
}

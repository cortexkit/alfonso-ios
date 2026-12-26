import Foundation
import WebRTC

/// WebRTC pieces every call's connection shares: the one factory and WebRTC's
/// completion-handler calls as async ones.
@MainActor
enum WebRTCShared {
    /// One factory for the app's life: creating it starts WebRTC's threads.
    static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        // Without these, a call can send its camera as H264 only, and a vendor that wants VP8 takes no picture.
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    /// The empty send-only video line of a call's offer, which the camera fills without a new offer.
    /// VP8 comes first: every WebRTC stack has it.
    static func addCameraSlot(to peer: RTCPeerConnection) -> RTCRtpTransceiver? {
        let slot = RTCRtpTransceiverInit()
        slot.direction = .sendOnly
        guard let video = peer.addTransceiver(of: .video, init: slot) else { return nil }
        let codecs = factory.rtpSenderCapabilities(forKind: kRTCMediaStreamTrackKindVideo).codecs
        let isVP8 = { (codec: RTCRtpCodecCapability) in codec.name == kRTCVideoCodecVp8Name }
        // A refused order leaves WebRTC's own, which offers the same codecs.
        try? video.setCodecPreferences(codecs.filter(isVP8) + codecs.filter { !isVP8($0) }, error: ())
        return video
    }

    /// Whether the finished negotiation lets the phone send video and only
    /// send it. A vendor that declined the video slot leaves it inactive.
    static func isSendOnly(_ transceiver: RTCRtpTransceiver?) -> Bool {
        var direction = RTCRtpTransceiverDirection.inactive
        guard let transceiver, !transceiver.isStopped, transceiver.currentDirection(&direction) else { return false }
        return direction == .sendOnly
    }

    /// The offer's SDP text. Any WebRTC failure is thrown as `failure`.
    static func offer(_ peer: RTCPeerConnection, constraints: RTCMediaConstraints,
                      failure: any Error) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            peer.offer(for: constraints) { description, error in
                if let description, error == nil {
                    continuation.resume(returning: description.sdp)
                } else {
                    continuation.resume(throwing: failure)
                }
            }
        }
    }

    static func setLocal(_ peer: RTCPeerConnection, _ description: RTCSessionDescription,
                         failure: any Error) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            peer.setLocalDescription(description) { error in
                if error == nil { continuation.resume() } else { continuation.resume(throwing: failure) }
            }
        }
    }

    static func setRemote(_ peer: RTCPeerConnection, _ description: RTCSessionDescription,
                          failure: any Error) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            peer.setRemoteDescription(description) { error in
                if error == nil { continuation.resume() } else { continuation.resume(throwing: failure) }
            }
        }
    }

    /// The microphone's level now, from 0 (silence) to 1 (loud).
    static func microphoneLevel(_ peer: RTCPeerConnection) async -> CGFloat {
        let reading: Double = await withCheckedContinuation { continuation in
            peer.statistics { report in
                let level = report.statistics.values.first {
                    $0.type == "media-source" && ($0.values["kind"] as? String) == "audio"
                }?.values["audioLevel"] as? NSNumber
                continuation.resume(returning: level?.doubleValue ?? 0)
            }
        }
        // `audioLevel` is linear amplitude from 0 to 1; the voice recorder's
        // curve maps the same decibels to the same height.
        guard reading > 0 else { return 0 }
        return VoiceRecorder.level(fromDecibels: Float(20 * log10(reading)))
    }

    /// The level of the audio arriving from the other side, as WebRTC reports it.
    static func remoteLevel(_ peer: RTCPeerConnection) async -> CGFloat {
        await withCheckedContinuation { continuation in
            peer.statistics { report in
                let level = report.statistics.values.first {
                    $0.type == "inbound-rtp" && ($0.values["kind"] as? String) == "audio"
                }?.values["audioLevel"] as? NSNumber
                continuation.resume(returning: CGFloat(level?.doubleValue ?? 0))
            }
        }
    }
}

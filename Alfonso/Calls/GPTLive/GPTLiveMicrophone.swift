import Foundation
import WebRTC

/// The part of an outgoing audio track that turns its sound on and off.
protocol GPTLiveOutgoingTrack: AnyObject {
    var isEnabled: Bool { get set }
}

extension RTCAudioTrack: GPTLiveOutgoingTrack {}

/// The one switch for a GPT-Live call's outgoing sound. The call turns it on
/// and off on the main actor. A removed pairing or an ended account retires it
/// from whatever thread that happens on, for good and without waiting for the
/// main actor.
///
/// The lock covers the change to the track itself, so a call turning sound on
/// can't finish after a retirement and leave it on. WebRTC allows this from
/// any thread: it carries the change out on its own signaling thread and
/// returns when that is done. Nothing on that thread takes this lock or waits
/// for the main actor.
final class GPTLiveMicrophone: @unchecked Sendable {
    // Unchecked: `lock` guards both values.
    private let lock = NSLock()
    private var track: (any GPTLiveOutgoingTrack)?
    private var retired = false

    /// Takes over `track`, turned off.
    func attach(_ track: any GPTLiveOutgoingTrack) {
        track.isEnabled = false
        lock.withLock { self.track = track }
    }

    /// Has no effect once retired, other than turning sound off.
    func setEnabled(_ enabled: Bool) {
        lock.withLock { track?.isEnabled = enabled && !retired }
    }

    /// Turns sound off and keeps it off. Sound has stopped when this returns.
    func retire() {
        lock.withLock {
            retired = true
            track?.isEnabled = false
        }
    }

    /// Turns sound off and lets go of the track.
    func detach() {
        // The last reference goes after the lock, since WebRTC does more work
        // when a track is released.
        let released = lock.withLock { () -> (any GPTLiveOutgoingTrack)? in
            defer { track = nil }
            track?.isEnabled = false
            return track
        }
        withExtendedLifetime(released) {}
    }

    var isSending: Bool { lock.withLock { track?.isEnabled ?? false } }
}

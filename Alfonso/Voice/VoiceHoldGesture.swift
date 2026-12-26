import CoreGraphics
import Foundation

/// The rules of holding the message bar's creature button to record a voice
/// message, kept apart from UIKit so they can be tested as plain state.
///
/// Holding starts the recording. Releasing on or near the button ends it and
/// keeps it. Dragging the finger away from the button arms a cancel: the strip
/// says "Release to cancel", and releasing there throws the recording away.
/// Coming back near the button disarms it again. A recording shorter than
/// `minimumDuration` is dropped without a word: it is almost always a tap that
/// lingered, not a message.
struct VoiceHoldMachine: Equatable {
    /// Recordings shorter than this are dropped quietly.
    static let minimumDuration: TimeInterval = 0.5
    /// How far outside the button's own bounds the finger may stray before the
    /// release cancels. Generous, because a thumb holding a button drifts.
    static let cancelSlop: CGFloat = 44

    enum Phase: Equatable {
        case idle
        /// Recording since `startedAt`; `cancelArmed` while the finger is away
        /// from the button, so a release there cancels.
        case recording(startedAt: TimeInterval, cancelArmed: Bool)
    }

    /// What the screen should do after one step of the hold.
    enum Effect: Equatable {
        /// Nothing changes on screen.
        case none
        /// Start recording, with the start haptic.
        case start
        /// The finger crossed the cancel line; the strip changes its wording.
        case cancelArmed(Bool)
        /// Keep the recording, which lasted `duration` seconds, and transcribe it.
        case finish(duration: TimeInterval)
        /// Throw the recording away: the finger was released away from the button.
        case cancel
        /// Throw the recording away without a word: it was too short to be a message.
        case dropShort
        /// Keep the recording and let the person say what becomes of it.
        case keep(duration: TimeInterval)
    }

    private(set) var phase: Phase = .idle

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    var isCancelArmed: Bool {
        if case let .recording(_, armed) = phase { return armed }
        return false
    }

    /// The hold was recognised: recording starts now.
    mutating func began(at time: TimeInterval) -> Effect {
        guard case .idle = phase else { return .none }
        phase = .recording(startedAt: time, cancelArmed: false)
        return .start
    }

    /// The finger moved to `point`, in the button's own coordinates.
    mutating func moved(to point: CGPoint, buttonBounds: CGRect) -> Effect {
        guard case let .recording(startedAt, armed) = phase else { return .none }
        let away = Self.isAway(point, from: buttonBounds)
        guard away != armed else { return .none }
        phase = .recording(startedAt: startedAt, cancelArmed: away)
        return .cancelArmed(away)
    }

    /// The finger lifted at `point`, in the button's own coordinates.
    mutating func ended(at time: TimeInterval, point: CGPoint, buttonBounds: CGRect) -> Effect {
        guard case let .recording(startedAt, _) = phase else { return .none }
        phase = .idle
        if Self.isAway(point, from: buttonBounds) { return .cancel }
        let duration = max(0, time - startedAt)
        if duration < Self.minimumDuration { return .dropShort }
        return .finish(duration: duration)
    }

    /// The system took the touch away (a call, a sheet, the app leaving the
    /// screen). The person chose nothing, and what they said may have taken
    /// minutes, so it's kept, also when the finger was away from the button.
    mutating func interrupted(at time: TimeInterval) -> Effect {
        guard case let .recording(startedAt, _) = phase else { return .none }
        phase = .idle
        let duration = max(0, time - startedAt)
        return duration < Self.minimumDuration ? .dropShort : .keep(duration: duration)
    }

    static func isAway(_ point: CGPoint, from bounds: CGRect) -> Bool {
        !bounds.insetBy(dx: -cancelSlop, dy: -cancelSlop).contains(point)
    }
}

/// One step of the hold on the creature button, as the message bar reports it.
/// Points are in the button's own coordinates.
enum VoiceHoldEvent: Equatable {
    case began
    case moved(CGPoint, CGRect)
    case ended(CGPoint, CGRect)
    case interrupted
}

import Foundation
import SubcFed

/// The events a GPT-Live call reads from the vendor's data channel. Anything
/// else the vendor sends is ignored.
enum GPTLiveEvent: Equatable {
    /// The vendor has started the session; media may flow from here on.
    case started
    /// A piece of one speaker's transcript, to be appended exactly as sent.
    case transcript(CallCaption.Speaker, String)
    case other

    static func decode(_ data: Data) -> GPTLiveEvent {
        guard let object = try? CallsStrictReply.object(data), case let .string(type)? = object["type"] else {
            return .other
        }
        switch type {
        case "session.started": return .started
        case "session.input_transcript.delta": return transcript(.person, object)
        case "session.output_transcript.delta": return transcript(.agent, object)
        default: return .other
        }
    }

    private static func transcript(_ speaker: CallCaption.Speaker, _ object: FedJSONObject) -> GPTLiveEvent {
        guard case let .string(delta)? = object["delta"], !delta.isEmpty else { return .other }
        return .transcript(speaker, delta)
    }
}

/// Each speaker's words on a GPT-Live call. The vendor's pieces name no
/// utterance and no end of a turn, and both people can speak at once, so each
/// speaker keeps a separate text that the other's words never clear. Only
/// recent text is kept, in memory.
struct GPTLiveCaption {
    static let textLimit = 4_096
    /// About as much as the caption area shows at once.
    static let displayLimit = 160
    /// How far into the shown text a word may still be dropped so that it
    /// starts at a whole one. Beyond this the text has no spaces to rely on,
    /// as in Japanese or Chinese, and is cut between characters instead.
    static let wordLimit = 40

    private(set) var person = ""
    private(set) var agent = ""
    private(set) var speaker = CallCaption.Speaker.agent

    mutating func append(_ delta: String, from speaker: CallCaption.Speaker) {
        self.speaker = speaker
        switch speaker {
        case .person: person = Self.recent(person + delta)
        case .agent: agent = Self.recent(agent + delta)
        }
    }

    /// The latest words of whoever spoke last, starting at a whole word once
    /// the text is longer than the caption area.
    var text: String {
        let full = speaker == .person ? person : agent
        guard full.count > Self.displayLimit else { return full }
        let tail = full.suffix(Self.displayLimit)
        guard let space = tail.prefix(Self.wordLimit).firstIndex(where: \.isWhitespace) else { return String(tail) }
        return String(tail[tail.index(after: space)...])
    }

    private static func recent(_ text: String) -> String {
        text.count > textLimit ? String(text.suffix(textLimit)) : text
    }
}

/// How long the camera was on for the call, on a monotonic clock. An interval
/// runs from when the attached camera is confirmed to be capturing until it is
/// detached, whether or not frames arrive in between: a late first frame or a
/// stall still counts. A start that fails counts nothing.
struct GPTLiveVideoMeter {
    private var total: Duration = .zero
    private var startedAt: ContinuousClock.Instant?
    /// When a switch to another camera began that is not confirmed yet.
    private var restartingAt: ContinuousClock.Instant?
    private var measurable = true

    var isRunning: Bool { startedAt != nil }

    /// The camera is confirmed. After a switch the same interval goes on.
    mutating func start(at instant: ContinuousClock.Instant) {
        restartingAt = nil
        guard startedAt == nil else { return }
        startedAt = instant
    }

    mutating func restart(at instant: ContinuousClock.Instant) {
        guard startedAt != nil, restartingAt == nil else { return }
        restartingAt = instant
    }

    /// Ends the interval, or ends it back where an unconfirmed switch began.
    mutating func stop(at instant: ContinuousClock.Instant) {
        guard let startedAt else { return }
        let end = restartingAt ?? instant
        self.startedAt = nil
        restartingAt = nil
        guard end >= startedAt, instant >= end else {
            measurable = false
            return
        }
        total += end - startedAt
    }

    /// Whole milliseconds in the finished intervals: zero when the camera was
    /// never on, or nil when the clock gave no usable reading.
    var milliseconds: UInt64? {
        guard measurable else { return nil }
        let parts = total.components
        return UInt64(parts.seconds) * 1_000 + UInt64(parts.attoseconds / 1_000_000_000_000_000)
    }
}

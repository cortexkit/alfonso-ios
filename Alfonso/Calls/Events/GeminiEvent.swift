import Foundation
import SubcFed

/// A Google transcript id, compared by its exact UTF-8 bytes. Swift string
/// equality would merge canonically equivalent spellings, which the vendor
/// treats as different ids.
struct GeminiTranscriptID: Sendable, Hashable {
    let text: String

    init?(_ text: String) {
        guard !text.isEmpty else { return nil }
        self.text = text
    }

    var bytes: [UInt8] { Array(text.utf8) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.text.utf8.elementsEqual(rhs.text.utf8) }

    func hash(into hasher: inout Hasher) { hasher.combine(bytes) }
}

/// One output.transcript.* event as received, before any assembly. Members
/// the vendor sent with the wrong type are reported, never coerced.
struct GeminiTranscriptEvent: Sendable, Equatable {
    enum Phase: Sendable, Equatable { case start, delta, stop }

    enum Source: Sendable, Equatable {
        case user, model
        /// Absent or null on this event. It neither sets nor clears a source
        /// an earlier event of the line stated.
        case unstated
        /// A string other than user or model.
        case unsupported
    }

    enum TranscriptionType: Sendable, Equatable {
        case final, interim
        case absent
        case unsupported
    }

    let phase: Phase
    /// Nil when the id is missing, empty or not a string: such an event has
    /// no trusted attribution.
    let transcriptID: GeminiTranscriptID?
    let source: Source
    let transcriptionType: TranscriptionType
    /// Nil when absent or not a string.
    let text: String?
    /// A documented member was present with the wrong type or could not be
    /// read. Content may have been lost, so the line is damaged.
    let hasMalformedMember: Bool
}

/// Which call a function_result answers. Both members come from the vendor's
/// own event; nothing here is guessed.
struct GeminiToolAddress: Sendable, Equatable {
    let callID: String
    /// The function's plain name, without `reservedPrefix`.
    let name: String

    static let callIDByteLimit = 256
    /// Google sometimes puts this in front of a function's name, and closes
    /// the call if the function_result carries it back.
    static let reservedPrefix = "thinker:"

    init?(callID: FedJSONValue?, name: FedJSONValue?) {
        guard case let .string(callID)? = callID, (1...Self.callIDByteLimit).contains(callID.utf8.count),
              case let .string(sent)? = name else { return nil }
        let name = sent.hasPrefix(Self.reservedPrefix) ? String(sent.dropFirst(Self.reservedPrefix.count)) : sent
        guard !name.isEmpty else { return nil }
        self.callID = callID
        self.name = name
    }
}

/// A function_call the phone may forward: the address and the arguments
/// object exactly as strictly parsed.
struct GeminiFunctionCall: Sendable, Equatable {
    let address: GeminiToolAddress
    let arguments: FedJSONObject
}

/// Why an addressable function_call gets a local answer instead of a forward.
enum GeminiToolRejection: Sendable, Equatable {
    /// The arguments member is missing or not an object.
    case invalidArguments
    /// The arguments failed strict parsing or would not survive the real
    /// parameter encoder unchanged.
    case unrepresentableArguments
    /// Over the compact 65536-byte arguments limit or the whole-params limit.
    case oversized
}

/// A usage-bearing event, kept whole: event_type, interaction_id, usage and
/// every other member exactly as strictly parsed. It is the unit forwarded in
/// a call report and never recomputed.
struct GeminiUsageEvent: Sendable, Equatable {
    let object: FedJSONObject
}

struct GeminiEvent: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case connected
        /// Never terminal. Carries usage only when the vendor sent a usage
        /// object.
        case statusUpdate(status: String?, usage: GeminiUsageEvent?)
        case usageUpdate(GeminiUsageEvent)
        case completed(usage: GeminiUsageEvent?)
        case cancelled(usage: GeminiUsageEvent?)
        case requiresReconnection
        case audioStarted
        case audioStopped
        case interrupted
        case transcript(GeminiTranscriptEvent)
        case functionCall(GeminiFunctionCall)
        case functionCallRejected(GeminiToolAddress, GeminiToolRejection)
        /// A function_call with no usable id or name. It gets no reply.
        case functionCallUnaddressable
        /// A vendor error. Its text is never kept, displayed or forwarded.
        case vendorError
        /// The event named an interaction other than this attempt's. Nothing
        /// in it is used.
        case interactionMismatch
    }

    /// Position in the call's delivery order. It keeps increasing across peer
    /// replacements; hand-off cuts and transcript order are expressed in it.
    let ordinal: UInt64
    let receivedAt: ContinuousClock.Instant
    let kind: Kind
    /// The payload this event keeps in the call's budget (forwarded usage,
    /// tool arguments, transcript text). Whoever consumes the event transfers,
    /// merges or releases it.
    let reservation: CallPayloadReservation

    /// Ends the call at once, without reconnecting, interaction.complete or
    /// the terminal-usage grace period.
    var endsCallWithoutReconnect: Bool {
        switch kind {
        case .vendorError, .interactionMismatch: true
        default: false
        }
    }

    /// Only the vendor's completed and cancelled events end the interaction;
    /// a status update never does.
    var isTerminal: Bool {
        switch kind {
        case .completed, .cancelled: true
        default: false
        }
    }

    var usage: GeminiUsageEvent? {
        switch kind {
        case let .statusUpdate(_, usage), let .completed(usage), let .cancelled(usage): usage
        case let .usageUpdate(usage): usage
        default: nil
        }
    }
}

/// Events the phone sends on the vendor's events channel.
enum GeminiOutboundEvent {
    /// `{"event_type":"function_result","call_id":…,"name":…,"is_error":…,"result":{"text":…}}`
    static func functionResult(_ address: GeminiToolAddress, isError: Bool, text: String) -> FedJSONObject {
        [
            "event_type": .string("function_result"),
            "call_id": .string(address.callID),
            "name": .string(address.name),
            "is_error": .boolean(isError),
            "result": .object(["text": .string(text)]),
        ]
    }

    /// `{"event_type":"input","content":[{"type":"text","text":…}]}`
    static func input(text: String) -> FedJSONObject {
        [
            "event_type": .string("input"),
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
        ]
    }

    /// `{"event_type":"interaction.complete"}`
    static let interactionComplete: FedJSONObject = ["event_type": .string("interaction.complete")]
}

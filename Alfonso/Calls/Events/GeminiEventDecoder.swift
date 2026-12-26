import Foundation
import SubcFed

/// Turns the vendor's events-channel messages into ordered `GeminiEvent`
/// values for one call. It reads Google's Live Interactions `event_type`
/// discriminator and nothing from BidiGenerateContent.
///
/// Every message goes through SubcFed's strict parser first. A message that
/// parser rejects is never decoded leniently: the top-level scanner only
/// locates members, and the decoder recovers just enough (event type,
/// interaction id, tool address) to give a local tool rejection or to keep a
/// harmless display event. Function calls and every usage-bearing event must
/// pass strict parsing unchanged to be used at all.
///
/// The decoder belongs to one call and spans peer replacements, so delivery
/// ordinals keep increasing across them. The owner feeds it only messages
/// from the current, remotely opened events channel; readiness comes from an
/// `interaction.connected` on that channel.
struct GeminiEventDecoder {
    enum IncompleteReason: Sendable, Equatable {
        /// The raw message did not fit the call's remaining budget.
        case oversized
        /// The decoded event's payload did not fit the call's budget.
        case budgetExceeded
        case structurallyInvalid
        /// Duplicate, colliding or undecodable top-level member names.
        case ambiguousEnvelope
        /// No readable event_type, or a rejected function call whose address
        /// cannot be recovered without guessing.
        case unclassifiable
        /// Usage that is absent where required, not an object, on an event
        /// type that may not carry usage, or inside an event that failed
        /// strict parsing.
        case malformedUsage
        /// A usage event that would not survive both the call report and the
        /// final call_ended envelopes unchanged.
        case usageNotAdmissible
    }

    enum Outcome: Sendable, Equatable {
        case event(GeminiEvent)
        /// A valid event of a type this phone does not use.
        case ignored(ordinal: UInt64)
        /// The call ends locally incomplete. Nothing in the message is
        /// forwarded or answered, and the decoder admits nothing further.
        case locallyIncomplete(ordinal: UInt64, IncompleteReason)
        /// The decoder had already stopped admitting events.
        case closed
    }

    static let connected = "interaction.connected"
    static let statusUpdate = "interaction.status_update"
    static let usageUpdate = "usage_update"
    static let completed = "interaction.completed"
    static let cancelled = "interaction.cancelled"
    static let requiresReconnection = "interaction.requires_reconnection"
    static let audioStart = "output.audio.start"
    static let audioStop = "output.audio.stop"
    static let interrupted = "output.interrupted"
    static let transcriptStart = "output.transcript.start"
    static let transcriptDelta = "output.transcript.delta"
    static let transcriptStop = "output.transcript.stop"
    static let functionCall = "function_call"
    static let error = "error"

    let callID: String
    let interactionID: String
    private let budget: CallPayloadBudget
    private var nextOrdinal: UInt64 = 1
    private(set) var isClosed = false

    init(callID: String, interactionID: String, budget: CallPayloadBudget) {
        self.callID = callID
        self.interactionID = interactionID
        self.budget = budget
    }

    /// Stops admitting events, for example when the owner ends the call.
    mutating func close() { isClosed = true }

    /// Records a message that `GeminiRawMessage.capture` refused as oversized.
    mutating func rejectOversized(_ failure: GeminiRawMessage.CaptureFailure) -> Outcome {
        guard !isClosed else { return .closed }
        return incomplete(.oversized)
    }

    mutating func decode(_ message: GeminiRawMessage) -> Outcome {
        guard !isClosed else {
            budget.release(message.reservation)
            return .closed
        }
        let ordinal = nextOrdinal
        nextOrdinal += 1
        switch classify(message.bytes) {
        case .ignored:
            budget.release(message.reservation)
            return .ignored(ordinal: ordinal)
        case let .incomplete(reason):
            budget.release(message.reservation)
            isClosed = true
            return .locallyIncomplete(ordinal: ordinal, reason)
        case let .kind(kind, retainedBytes):
            // The event keeps only its own payload, measured compactly; the
            // channel's whitespace is not charged once the message is parsed.
            do {
                try budget.resize(message.reservation, to: .bytes(retainedBytes))
            } catch {
                budget.release(message.reservation)
                isClosed = true
                return .locallyIncomplete(ordinal: ordinal, .budgetExceeded)
            }
            budget.transfer(message.reservation, to: .decodedEvents)
            let event = GeminiEvent(ordinal: ordinal, receivedAt: message.receivedAt, kind: kind,
                                    reservation: message.reservation)
            if event.endsCallWithoutReconnect || event.isTerminal { isClosed = true }
            return .event(event)
        }
    }

    private mutating func incomplete(_ reason: IncompleteReason) -> Outcome {
        let ordinal = nextOrdinal
        nextOrdinal += 1
        isClosed = true
        return .locallyIncomplete(ordinal: ordinal, reason)
    }

    // MARK: Classification

    private enum Classified {
        case kind(GeminiEvent.Kind, retainedBytes: Int)
        case ignored
        case incomplete(IncompleteReason)
    }

    private typealias Lookup = GeminiTopLevelScanner.Scan.Lookup

    private func classify(_ bytes: Data) -> Classified {
        if let object = try? FedJSONObject(jsonData: bytes) {
            return classify(lookup: { object[$0].map(Lookup.value) ?? .absent }, strict: object)
        }
        let scan: GeminiTopLevelScanner.Scan
        do { scan = try GeminiTopLevelScanner.scan(bytes) } catch {
            return .incomplete(error == .ambiguous ? .ambiguousEnvelope : .structurallyInvalid)
        }
        return classify(lookup: scan.value, strict: nil, rejected: scan)
    }

    /// `strict` is the whole event when SubcFed accepted it. Otherwise
    /// `rejected` holds the scan, and `lookup` reads single members of it.
    private func classify(lookup: (String) -> Lookup, strict: FedJSONObject?,
                          rejected: GeminiTopLevelScanner.Scan? = nil) -> Classified {
        guard case let .value(.string(type)) = lookup("event_type") else { return .incomplete(.unclassifiable) }
        // A supplied interaction id is checked before anything else, so an
        // event for another interaction contributes no usage and no work.
        switch lookup("interaction_id") {
        case .absent: break
        case let .value(.string(id)) where id.utf8.elementsEqual(interactionID.utf8): break
        default: return .kind(.interactionMismatch, retainedBytes: 0)
        }

        let usageLookup = lookup("usage")
        switch type {
        case Self.statusUpdate, Self.completed, Self.cancelled, Self.usageUpdate:
            if usageLookup == .absent {
                // usage_update exists only to carry usage.
                if type == Self.usageUpdate { return .incomplete(.malformedUsage) }
                break
            }
            guard let strict, case .object? = strict["usage"] else { return .incomplete(.malformedUsage) }
            return usageEvent(type: type, event: strict, status: lookup("status"))
        default:
            // Usage is only priced and forwarded on the four usage types.
            guard usageLookup == .absent else { return .incomplete(.malformedUsage) }
        }

        switch type {
        case Self.connected: return .kind(.connected, retainedBytes: 0)
        case Self.statusUpdate: return .kind(.statusUpdate(status: string(lookup("status")), usage: nil), retainedBytes: 0)
        case Self.completed: return .kind(.completed(usage: nil), retainedBytes: 0)
        case Self.cancelled: return .kind(.cancelled(usage: nil), retainedBytes: 0)
        case Self.requiresReconnection: return .kind(.requiresReconnection, retainedBytes: 0)
        case Self.audioStart: return .kind(.audioStarted, retainedBytes: 0)
        case Self.audioStop: return .kind(.audioStopped, retainedBytes: 0)
        case Self.interrupted: return .kind(.interrupted, retainedBytes: 0)
        case Self.transcriptStart: return transcript(.start, lookup)
        case Self.transcriptDelta: return transcript(.delta, lookup)
        case Self.transcriptStop: return transcript(.stop, lookup)
        case Self.error: return .kind(.vendorError, retainedBytes: 0)
        case Self.functionCall:
            if let strict { return functionCall(strict) }
            return rejectedFunctionCall(rejected)
        default:
            return .ignored
        }
    }

    private func usageEvent(type: String, event: FedJSONObject, status: Lookup) -> Classified {
        let size: Int
        do {
            _ = try GeminiCallWire.callReportParams(
                callID: callID, report: GeminiCallWire.Report(seq: 1, usage: [event], transcript: [], said: []))
            size = try event.jsonData().count
        } catch {
            return .incomplete(.usageNotAdmissible)
        }
        let usage = GeminiUsageEvent(object: event)
        let kind: GeminiEvent.Kind = switch type {
        case Self.statusUpdate: .statusUpdate(status: string(status), usage: usage)
        case Self.completed: .completed(usage: usage)
        case Self.cancelled: .cancelled(usage: usage)
        default: .usageUpdate(usage)
        }
        return .kind(kind, retainedBytes: size)
    }

    private func functionCall(_ event: FedJSONObject) -> Classified {
        guard let address = GeminiToolAddress(callID: event["call_id"], name: event["name"]) else {
            return .kind(.functionCallUnaddressable, retainedBytes: 0)
        }
        guard case let .object(arguments)? = event["arguments"] else {
            return .kind(.functionCallRejected(address, .invalidArguments), retainedBytes: 0)
        }
        let size: Int
        do {
            // The real tool_call encoder decides representability and size;
            // the relay checks again with the actual elapsed time.
            _ = try GeminiCallWire.toolCallParams(callID: callID, toolCallID: address.callID, name: address.name,
                                                  arguments: arguments, elapsedMs: 0)
            size = try arguments.jsonData().count + address.callID.utf8.count + address.name.utf8.count
        } catch GeminiCallWire.RequestError.oversized {
            return .kind(.functionCallRejected(address, .oversized), retainedBytes: 0)
        } catch {
            return .kind(.functionCallRejected(address, .unrepresentableArguments), retainedBytes: 0)
        }
        return .kind(.functionCall(GeminiFunctionCall(address: address, arguments: arguments)), retainedBytes: size)
    }

    /// A function call SubcFed rejected. Only its arguments value may be the
    /// cause: with that one value replaced by null in a disposable copy, the
    /// rest must parse strictly, and the address is read from that copy. The
    /// copy is never used as the event.
    private func rejectedFunctionCall(_ scan: GeminiTopLevelScanner.Scan?) -> Classified {
        guard let scan, scan.member("arguments") != nil,
              let copy = try? FedJSONObject(jsonData: scan.replacingValue(of: "arguments")) else {
            return .incomplete(.unclassifiable)
        }
        guard let address = GeminiToolAddress(callID: copy["call_id"], name: copy["name"]) else {
            return .kind(.functionCallUnaddressable, retainedBytes: 0)
        }
        return .kind(.functionCallRejected(address, .unrepresentableArguments), retainedBytes: 0)
    }

    private func transcript(_ phase: GeminiTranscriptEvent.Phase, _ lookup: (String) -> Lookup) -> Classified {
        var malformed = false

        let transcriptID: GeminiTranscriptID?
        switch lookup("transcript_id") {
        case .absent: transcriptID = nil
        case let .value(.string(id)): transcriptID = GeminiTranscriptID(id)
        default: transcriptID = nil; malformed = true
        }

        let source: GeminiTranscriptEvent.Source
        switch lookup("source") {
        case .absent, .value(.null): source = .unstated
        case .value(.string("user")): source = .user
        case .value(.string("model")): source = .model
        case .value(.string): source = .unsupported
        default: source = .unstated; malformed = true
        }

        let transcriptionType: GeminiTranscriptEvent.TranscriptionType
        switch lookup("transcription_type") {
        case .absent, .value(.null): transcriptionType = .absent
        case .value(.string("final")): transcriptionType = .final
        case .value(.string("interim")): transcriptionType = .interim
        case .value(.string): transcriptionType = .unsupported
        default: transcriptionType = .absent; malformed = true
        }

        let text: String?
        switch lookup("text") {
        case .absent, .value(.null): text = nil
        case let .value(.string(value)): text = value
        default: text = nil; malformed = true
        }

        let event = GeminiTranscriptEvent(phase: phase, transcriptID: transcriptID, source: source,
                                          transcriptionType: transcriptionType, text: text,
                                          hasMalformedMember: malformed)
        let size = (transcriptID?.text.utf8.count ?? 0) + (text?.utf8.count ?? 0)
        return .kind(.transcript(event), retainedBytes: size)
    }

    private func string(_ lookup: Lookup) -> String? {
        if case let .value(.string(value)) = lookup { return value }
        return nil
    }
}

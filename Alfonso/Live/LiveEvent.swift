import Foundation
import SubcChatAskSupport

/// One domain event: something changed for one ask, somewhere.
///
/// The sources differ — an APNs payload, a poll result, later a stream — but the
/// events must not. Every source normalises to this BEFORE anything else
/// happens, and nothing downstream branches on how an event arrived. That is the
/// property that makes a stream a drop-in later rather than a third code path.
///
/// An event carries an id, a kind, and the producer's stamp — and nothing else.
/// A payload is a rumour: the event says WHERE to look, and the refetch the
/// pipeline performs decides what is true. Nothing a payload carried is ever
/// rendered or applied as state.
enum LiveEvent: Equatable, Hashable {
    /// A new ask appeared. The producer's delivery banner corresponds to this.
    case askAppeared(requestID: String, eventAtMs: Int64)
    /// The agent appended to the ask's clarification thread.
    case askThreadAppended(requestID: String, eventAtMs: Int64)
    /// The ask settled: answered, dismissed, or auto-proceeded.
    case askResolved(requestID: String, eventAtMs: Int64)

    var requestID: String {
        switch self {
        case let .askAppeared(requestID, _),
             let .askThreadAppended(requestID, _),
             let .askResolved(requestID, _):
            return requestID
        }
    }

    /// When the change happened, per the source that saw it.
    ///
    /// Per-ask monotonic: the ask's asked_at for a delivery, the appended
    /// thread entry's own stamp for a thread update, the resolution timestamp
    /// for a settle. The pipeline merges on this, never on arrival order.
    var eventAtMs: Int64 {
        switch self {
        case let .askAppeared(_, eventAtMs),
             let .askThreadAppended(_, eventAtMs),
             let .askResolved(_, eventAtMs):
            return eventAtMs
        }
    }
}

/// Fetched records do not include the `eventAtMs` timestamp carried by push
/// events. Derive their stamp from the newest ask, update, thread-entry, or
/// terminal timestamp so fetched records and push events share a time axis.
enum LiveEventStamp {
    static func of(_ record: AskRequest) -> Int64 {
        var stamp = record.askedAt
        if let updatedAtMs = record.updatedAtMs { stamp = max(stamp, updatedAtMs) }
        if let newestThreadEntry = record.thread?.map(\.atMs).max() {
            stamp = max(stamp, newestThreadEntry)
        }
        for terminal in [
            record.answeredAt, record.canceledAt, record.autoProceededAt, record.resolvedAt,
        ] {
            if let terminal { stamp = max(stamp, terminal) }
        }
        return stamp
    }
}

extension LiveEvent {
    /// The seam a sealed push payload enters the pipeline at: ONE switch over
    /// the kind, shared by every arrival path.
    ///
    /// The kind strings are the deployed producer contract. Unknown kinds
    /// return nil rather than a guess: a kind this build does not know is a
    /// newer producer, and inventing an event for it would let a payload the
    /// device cannot interpret move state it cannot see. An empty ask id is
    /// refused for the same reason the tap path refuses one: it would route
    /// the app to a lookup that cannot match.
    static func fromPushKind(_ kind: String, requestID: String, eventAtMs: Int64) -> LiveEvent? {
        guard !requestID.isEmpty else { return nil }
        switch kind {
        case PushPayloadKeys.kindDelivery:
            return .askAppeared(requestID: requestID, eventAtMs: eventAtMs)
        case PushPayloadKeys.kindThreadUpdate:
            return .askThreadAppended(requestID: requestID, eventAtMs: eventAtMs)
        case PushPayloadKeys.kindAskResolved:
            return .askResolved(requestID: requestID, eventAtMs: eventAtMs)
        default:
            return nil
        }
    }

    /// Reads one event out of an opened seal's plaintext.
    ///
    /// The plaintext carries exactly three values: the ask id, the kind, and
    /// the event stamp. Anything else is refused — a payload may carry only
    /// values that are useless without a lookup the device performs itself,
    /// and there is no text for this function to read even if one tried.
    ///
    /// A missing or malformed stamp is read as zero rather than refused: the
    /// stamp only orders events against each other, and the event's entire
    /// effect is a refetch, so a stampless event still converges on the
    /// fetched truth — while refusing it would lose the update entirely.
    static func fromSealedPlaintext(_ plaintext: Data) -> LiveEvent? {
        // The id key decides the record type before the kind is read, through
        // the same reader every push path uses, so a consent payload never
        // enters the ask pipeline whatever its kind says.
        guard case let .ask(requestID)? = PushPayloadReader.subject(inPlaintext: plaintext),
              let object = try? JSONSerialization.jsonObject(with: plaintext),
              let fields = object as? [String: Any],
              let kind = fields[PushPayloadKeys.kind] as? String
        else { return nil }
        let eventAtMs = (fields[PushPayloadKeys.eventAtMs] as? NSNumber)?.int64Value ?? 0
        return fromPushKind(kind, requestID: requestID, eventAtMs: eventAtMs)
    }
}

/// The difference between two pending-ask snapshots, expressed as events.
///
/// Pure, so the rule is testable without a poll loop or a client. The caller
/// owns the FIRST snapshot: diffing against an empty baseline would report
/// every existing ask as newly appeared, which is a launch, not a change.
enum AskPollDiff {
    static func events(
        before: [AskRequest], after: [AskRequest],
        includesThreadEntry: (String, AskThreadEntry) -> Bool = { _, _ in true }
    ) -> [LiveEvent] {
        let beforeByID = Dictionary(
            before.map { ($0.requestID, $0) }, uniquingKeysWith: { first, _ in first })
        let afterIDs = Set(after.map(\.requestID))
        var events: [LiveEvent] = []

        for ask in after {
            if let previous = beforeByID[ask.requestID] {
                // Thread presence follows the absent-versus-empty rule the
                // detail screen uses: nil means the producer never emitted one.
                let previousCount = previous.thread?.count ?? 0
                let newestAppended = (ask.thread ?? []).dropFirst(previousCount)
                    .compactMap { includesThreadEntry(ask.requestID, $0) ? $0.atMs : nil }.max()
                if let newestAppended {
                    events.append(.askThreadAppended(
                        requestID: ask.requestID, eventAtMs: newestAppended))
                }
            } else {
                events.append(.askAppeared(requestID: ask.requestID, eventAtMs: ask.askedAt))
            }
        }

        // A row that left the pending list carries no record with it, so there
        // is no resolution timestamp to cite. The observation time stands in:
        // it is the newest fact about that ask this device holds, and a settle
        // is terminal, so no later event for the same ask can disagree with it.
        let observedAtMs = Int64(Date().timeIntervalSince1970 * 1_000)
        for ask in before where !afterIDs.contains(ask.requestID) {
            events.append(.askResolved(requestID: ask.requestID, eventAtMs: observedAtMs))
        }
        return events
    }

}

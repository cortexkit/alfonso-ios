import Foundation

/// One message as the vendor's events channel delivered it: the exact bytes
/// and the monotonic instant of the delivery callback. The receipt instant is
/// where tool deadlines start, so it is captured in the callback itself, before
/// any queueing, and never recomputed later.
///
/// The bytes stay reserved in the call's payload budget while the message is
/// queued. The decoder hands that reservation on to the decoded event or
/// releases it.
struct GeminiRawMessage: Sendable {
    let bytes: Data
    let receivedAt: ContinuousClock.Instant
    let reservation: CallPayloadReservation

    enum CaptureFailure: Error, Equatable, Sendable {
        /// The message is larger than what remains of the call's budget. The
        /// call ends locally incomplete and nothing in the message is answered.
        case oversized(CallPayloadOverflow)
    }

    /// Captures a delivered message. Call this from the delivery callback,
    /// on whatever thread it runs, so the receipt instant is the delivery's.
    static func capture(
        _ bytes: Data, budget: CallPayloadBudget,
        now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) throws(CaptureFailure) -> GeminiRawMessage {
        let receivedAt = now()
        let reservation: CallPayloadReservation
        do { reservation = try budget.reserve(.bytes(bytes.count), for: .rawMessages) }
        catch { throw .oversized(error) }
        return GeminiRawMessage(bytes: bytes, receivedAt: receivedAt, reservation: reservation)
    }
}

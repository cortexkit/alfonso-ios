import Foundation
import SubcFed

/// What a failed chat send proves about whether the user's computer queued the message.
///
/// A message that provably never arrived is safe to send again, and the outbox
/// does. One that might have arrived must NOT be sent again by itself: the
/// computer can't recognise a repeat, so the agent would receive the message
/// twice. Only failures that prove the message was never queued count as not
/// sent; everything else is treated as unknown.
///
/// Decided by error TYPE and typed code, never by message text, which is
/// presentation the transport or daemon may reword.
enum SendFailureDisposition: Equatable {
    /// Provably not queued: safe to send again.
    case notEnqueued
    /// Possibly queued: held, unconfirmed, until a transcript page shows the
    /// turn it became.
    case unknown

    init(_ error: Error) {
        // Failed before anything was sent: staging an attachment, building the
        // request, or connecting to the computer.
        if error is UndispatchedCallError {
            self = .notEnqueued
            return
        }
        // A dial held back for the computer's handshake limit sent nothing at all.
        if error is HandshakePacingError {
            self = .notEnqueued
            return
        }
        // Upload failures belong to the attachment step before the message call.
        if error is AttachmentUploadError {
            self = .notEnqueued
            return
        }
        // A daemon refusal is an ANSWER: the daemon replied that it did not take
        // the message. Only a reply carries a code; a message-only error can also
        // mean a reply arrived but could not be read, which proves nothing.
        if let refusal = error as? ManagementCallError, refusal.code != nil {
            self = .notEnqueued
            return
        }
        if let failure = error.managementFedFailure {
            self = Self.disposition(of: failure)
            return
        }
        // Includes cancellation, which can stop the wait after the request left.
        self = .unknown
    }

    private static func disposition(of failure: FedFailure) -> SendFailureDisposition {
        switch failure {
        case .moduleError:
            // The module's own error reply.
            return .notEnqueued
        case .mutationNotSent:
            // The computer settled the call as never run, for example while
            // its module was busy, so sending it again can't repeat it.
            return .notEnqueued
        case .admissionQueueFull, .admissionQueueTimedOut, .catalogTargetUnavailable,
             .fedBodyTooLarge:
            // Refused locally while preparing the request, before it is written.
            return .notEnqueued
        case .noEligibleCandidates, .allCandidatesFailed, .candidateRejected,
             .candidateTimedOut, .relayAuthenticationFailed, .responderKeyMismatch,
             .accountKeyMismatch, .noiseAuthenticationFailed, .notDialOwner,
             .unsupportedEnrollmentClass, .storeLossReenrollmentRequired, .invalidProfile,
             .noCommonVersion:
            // Failures to establish a connection: no session existed to carry
            // the request.
            return .notEnqueued
        case .pairingNotAccepted:
            // The end of a QR pairing session, which carries no management
            // calls, so no request can have gone out on it.
            return .notEnqueued
        case .disconnected, .indeterminateMutation, .cancelled, .suspended,
             .framingViolation, .protocolViolation, .fedEffectsUnsupported,
             .storeCorrupt, .storeUnavailable, .storeMigrationFailed, .storeLocked,
             .reservationFailed, .persistenceFailed, .callTimedOut, .accountDeleted:
            // `.disconnected` in particular is raised both when no session was
            // ready and when the session dropped while waiting for the reply;
            // the two cannot be told apart, so it counts as unknown. A send is
            // a mutation, so a timed-out send arrives as
            // `.indeterminateMutation`; `.callTimedOut` is a timed-out query,
            // and the wait gave no answer either way. `.accountDeleted` can
            // also close a session that was already carrying the request. Listed
            // explicitly so a new transport failure must be classified here
            // rather than silently defaulting either way.
            return .unknown
        }
    }
}

import Foundation
import SubcFed

/// How a change at a computer ended, in the words of the rules that the Alfonso apps share: `chat-outbox`, `chat-files` and
/// `signed-answers` all ask for exactly this.
///
/// The connection alone knows whether a change ran, so its verdict is only passed on here. What a service's own refusal means is for the
/// rules to say: its code and detail go to them as they came.
package enum CallEnd: Equatable, Sendable {
    /// Why a change surely didn't run.
    package enum NotRun: String, Sendable {
        /// The computer couldn't be reached, or the connection was gone before the change was sent.
        case noConnection = "no_connection"
        /// The computer or the service on it is starting, busy or being updated.
        case notReady = "not_ready"
        /// The computer is being brought back from a backup, and its services take nothing until that's done.
        case restoring
        /// It's larger than the connection or the computer takes, and so would the next one be.
        case tooLarge = "too_large"
        /// The computer doesn't offer this to this phone.
        case notOffered = "not_offered"
    }

    /// It ran, and this is the answer.
    case answered(Data)
    /// The service, or the computer in its place, has refused it.
    case refused(code: String, detail: FedJSONValue?, message: String?)
    case didNotRun(NotRun)
    /// Nobody knows whether it ran.
    case unknown
    /// It ran, and the answer is longer than this phone takes. It would be as long the next time.
    case leftOut

    /// `hasLeft` is false when the change was surely never handed to the connection, whatever the error says.
    package init(_ error: any Error, hasLeft: Bool = true) {
        let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
        if let undispatched = cause as? UndispatchedCallError {
            self = .didNotRun(NotRun(undispatched.underlying))
        } else if !hasLeft {
            self = .didNotRun(NotRun(cause))
        } else if case let .mutationNotSent(code, _, detail)? = cause.managementFedFailure {
            self = .didNotRun(NotRun(code: code, detail: detail))
        } else if case .fencedLocally? = cause as? UploadWriteInterruption {
            self = .didNotRun(.notReady)
        } else if let code = cause.managementCode {
            // Codes with this prefix are the computer's own and not the service's. Those that prove that nothing ran came as
            // `mutationNotSent`, so any other says nothing, except this one: it ran, and the answer didn't fit.
            if code == "fed_body_too_large" { self = .leftOut }
            else if code.hasPrefix("fed_") { self = .unknown }
            else { self = .refused(code: code, detail: cause.managementDetail, message: cause.managementMessage) }
        } else {
            self = .unknown
        }
    }
}

private extension CallEnd.NotRun {
    /// `code` is the computer's own word for a change that it hasn't handed to the service.
    init(code: String, detail: FedJSONValue?) {
        switch code {
        case "fed_target_unavailable" where detail?.hostReason == "restoring": self = .restoring
        case "fed_body_too_large", "fed_payload_too_large": self = .tooLarge
        case "fed_not_exposed", "fed_unknown_module", "fed_payload_not_accepted", "fed_effects_unsupported", "fed_bad_call": self = .notOffered
        case "session_lost_before_write", "fed_session_closed", "fed_shutdown": self = .noConnection
        default: self = .notReady
        }
    }

    /// Why it failed before it left the phone.
    init(_ error: any Error) {
        switch error.managementFedFailure {
        case let .mutationNotSent(code, _, detail): self.init(code: code, detail: detail)
        case let .moduleError(code, _, _, detail): self.init(code: code, detail: detail)
        case .fedBodyTooLarge: self = .tooLarge
        case .fedEffectsUnsupported: self = .notOffered
        // A service that starts anew is missing in the computer's list for a moment, so this isn't "not offered".
        case .catalogTargetUnavailable, .admissionQueueFull, .admissionQueueTimedOut, .reservationFailed, .persistenceFailed, .storeLocked, .storeUnavailable: self = .notReady
        // Every other failure of the connection itself: no way to the computer, or none any more.
        case .some: self = .noConnection
        // This phone waits a few seconds before it dials the computer again.
        case nil where error.unwrappingUndispatched is HandshakePacingError: self = .noConnection
        // Something in this app has held it back, such as a route that isn't known yet.
        case nil: self = .notReady
        }
    }
}

private extension FedJSONValue {
    var hostReason: String? {
        guard case let .object(fields) = self, case let .string(reason)? = fields["host_reason"] else { return nil }
        return reason
    }
}

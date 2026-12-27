import Foundation
import os
import SubcFed

/// What a failed transcript read means to the reader, independent of the
/// computer's diagnostic wording.
enum ChatLoadProblem: Equatable, Sendable {
    case agentMoved
    case chatNotReadable
    case unlockingAfterRestart
    case notReachable
    /// The module in which the chat runs is stopped or still starting. The
    /// computer itself answers.
    case programAway(runner: String?)
    /// The chat is in the backup, and isn't back on the computer yet.
    case restoring(ChatRestoring)
    /// Neither the computer nor its backup has the chat's messages.
    case notBackedUp
    case unavailable
    case unsupported
    case notAllowed
    case other

    init(_ error: Error) {
        let inner = error.unwrappingUndispatched
        let code = (inner as? ManagementWatchEnd)?.moduleErrorCode ?? error.managementCode
        switch code {
        case "session_held_elsewhere":
            self = .agentMoved
        case "chat_not_readable":
            self = .chatNotReadable
        case Self.notBackedUpCode:
            self = .notBackedUp
        case "provider_unavailable":
            let detail = (inner as? ManagementWatchEnd)?.moduleErrorDetail ?? error.managementDetail
            guard case .object(let fields)? = detail else {
                self = .notReachable
                return
            }
            var named: [String: String] = [:]
            for name in ["cause", "runner", "reason", "path"] {
                if case .string(let text)? = fields[name] { named[name] = text }
            }
            self = Self(named: named) ?? .notReachable
        case "timeout":
            self = .notReachable
        case "session_unknown", "not_found", "unknown_session", "session_not_found":
            self = .unavailable
        case "unsupported", "unknown_harness", "unknown_runner", "identity_unsupported", "claim_unsupported":
            self = .unsupported
        case "invalid_params", "invalid_request", "harness_mismatch":
            self = .other
        case "not_permitted", "not_exposed", "fed_not_exposed", "forbidden", "unauthorized":
            self = .notAllowed
        case .some:
            self = .other
        case .none:
            if let failure = inner as? FedFailure {
                switch failure {
                case .noEligibleCandidates, .allCandidatesFailed, .candidateRejected,
                     .candidateTimedOut, .disconnected, .suspended:
                    self = .notReachable
                case .catalogTargetUnavailable:
                    self = .notAllowed
                default:
                    self = .other
                }
            } else if let failure = inner as? URLError {
                switch failure.code {
                case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
                     .networkConnectionLost, .timedOut, .dnsLookupFailed:
                    self = .notReachable
                default:
                    self = .other
                }
            } else {
                self = .other
            }
        }
    }

    /// The code of a chat that neither a computer nor its backup holds, for a read and for a message.
    static let notBackedUpCode = "session_not_backed_up"

    /// The cause that Chat Views names beside `provider_unavailable`, in a
    /// refusal and in an open chat's own state. Nil for one this app doesn't know.
    init?(named fields: [String: String]) {
        switch fields["cause"] {
        case "key_unavailable", "credentials_unavailable": self = .unlockingAfterRestart
        case "runner_away": self = .programAway(runner: fields["runner"])
        case ChatRestoring.code: self = .restoring(ChatRestoring(reason: fields["reason"], path: fields["path"]))
        default: return nil
        }
    }

    static func movedSentence(agentName: String, destination: String?) -> String {
        "\(agentName) moved to \(destination ?? "another computer")."
    }

    func sentence(computerName: String?) -> String {
        let name = computerName ?? "the computer"
        switch self {
        case .agentMoved:
            return Self.movedSentence(agentName: "The Fonso", destination: nil)
        case .chatNotReadable:
            return "This chat can't be shown in the app."
        case .unlockingAfterRestart:
            return "This chat is still unlocking after a restart. It tries again by itself."
        case .notReachable:
            return "\(computerName ?? "The computer") can't be reached right now, so this chat can't be read. It tries again by itself."
        case .programAway(let runner):
            let program = runner.flatMap(ModuleNames.knownName) ?? "The chat's program"
            return "\(program) isn't running right now. The chat goes on when it's back."
        case .restoring(let restoring):
            return restoring.sentence(computerName: computerName)
        case .notBackedUp:
            return "This chat's messages are missing on \(name), and the backup doesn't hold them."
        case .unavailable:
            return "This chat isn't available on \(name)."
        case .unsupported:
            return "This chat can't be read from \(name) with this version of Alfonso."
        case .notAllowed:
            return "\(computerName ?? "The computer") doesn't let this phone read this chat."
        case .other:
            return "Couldn't read this conversation from \(name). It tries again by itself."
        }
    }
}

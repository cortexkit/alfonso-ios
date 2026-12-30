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
    /// The computer has ended the pairing with this phone, so waiting doesn't help.
    case pairingEnded
    /// The module in which the chat runs is stopped or still starting. The
    /// computer itself answers.
    case programAway(runner: String?)
    /// The chat is in the backup, and isn't back on the computer yet.
    case restoring(ChatRestoring)
    /// Only a newer version of CortexKit can read the chat: somebody has undone an update on its computer.
    case needsUpdate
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

    /// A computer that has ended the pairing closes every connection without a word, just as one out of reach never answers.
    func onceKnown(computerID: String?, ended: @autoclosure () -> Set<String>) -> Self {
        guard self == .notReachable, let computerID, ended().contains(computerID) else { return self }
        return .pairingEnded
    }

    /// The code of a chat that neither a computer nor its backup holds, for a read and for a message.
    static let notBackedUpCode = "session_not_backed_up"

    /// The cause that Chat Views names beside `provider_unavailable`, in a
    /// refusal and in an open chat's own state. Nil for one this app doesn't know.
    init?(named fields: [String: String]) {
        switch fields["cause"] {
        case "key_unavailable", "credentials_unavailable": self = .unlockingAfterRestart
        case "runner_away": self = .programAway(runner: fields["runner"])
        case OlderMessagesMissing.needsUpdateCause: self = .needsUpdate
        case ChatRestoring.code: self = .restoring(ChatRestoring(reason: fields["reason"], path: fields["path"]))
        default: return nil
        }
    }

    static func moved(_ fonso: String?, to computer: String? = nil) -> String {
        String(localized: computer.map { .Chat.stopMovedTo(name: fonso, computer: $0) } ?? .Chat.stopMoved(name: fonso))
    }

    /// `hasMessages`: the chat shows what the phone still has, so only what is new can't be read.
    func sentence(computerName: String?, hasMessages: Bool = false) -> String {
        switch self {
        case .agentMoved:
            return Self.moved(nil)
        case .chatNotReadable:
            return String(localized: .Chat.chatPrivate)
        case .unlockingAfterRestart:
            return String(localized: .Chat.chatUnlocking)
        case .notReachable:
            return String(localized: hasMessages ? .Chat.chatUnreachableKept(computer: computerName) : .Chat.chatUnreachable(computer: computerName))
        case .pairingEnded:
            return String(localized: hasMessages ? .Chat.newsRefusesPhone(computer: computerName) : .Chat.chatRefusesPhone(computer: computerName))
        case .programAway(let runner):
            return String(localized: .Chat.chatProgramOff(program: runner.flatMap(ModuleNames.knownName)))
        case .restoring(let restoring):
            return restoring.sentence(computerName: computerName)
        case .needsUpdate:
            return String(localized: .Chat.chatNeedsUpdate(computer: computerName))
        case .notBackedUp:
            return String(localized: .Chat.chatNoBackup(computer: computerName))
        case .unavailable:
            return String(localized: .Chat.chatNotKept(computer: computerName))
        case .unsupported:
            return String(localized: .Chat.chatCantRead(computer: computerName))
        case .notAllowed:
            return String(localized: .Chat.chatNotAllowed(computer: computerName))
        case .other:
            return String(localized: .Chat.chatFailed(computer: computerName))
        }
    }
}

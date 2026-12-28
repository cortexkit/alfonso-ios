import Foundation

extension TranscriptQueuedSend.Wait {
    /// Nil for a wait that this app has no words for. Without the Credential
    /// Vault, the service that holds the keys of the Fonso's computer, the
    /// runner can't sign in to a model.
    func sentence(agentName: String, computerName: String?, now: Date = Date()) -> String? {
        switch reason {
        case .restart: return String(localized: .Chat.postRestarting)
        case .vault: return String(localized: .Chat.queuedVaultAway(computer: computerName))
        case .asleep: return String(localized: .Chat.queuedAsleep(name: agentName))
        // A paused reply says the same: the runner is the one that waits.
        case .accountLimit, .signIn, .spendCheck, .spendingUnsettled:
            return awaits.flatMap { TranscriptLastRun(state: "paused", awaits: $0).waitingText($0, now: now, computerName: computerName) }
        case .restoring:
            return "\(ChatRestoring(reason: cause, path: path).sentence(computerName: computerName)) \(String(localized: .Chat.queuedUntilChat))"
        case .paused: return "\(RunnerRefusal.pause(cause, of: agentName)) \(String(localized: .Chat.queuedUntilReply))"
        case .locked:
            return "\(String(localized: .Chat.queuedVaultLocked(computer: computerName))) \(String(localized: .Chat.queuedUntilVault))"
        case nil: return nil
        }
    }
}

extension TranscriptQueuedSend {
    /// Why its runner refused it, where this app has words for that.
    func refusal(computerName: String?) -> String? {
        // The runner's code is a general one here; only the cause says it.
        if cause == SendProblem.switchedOffCause { return SendProblem.programOff(nil, computerName: computerName) }
        if SpendingChanged.isTheReason(runnerCode: runnerCode, cause: cause) { return SpendingChanged.unsent }
        if let check = SpendingCheck(code: runnerCode) { return check.unsent }
        return switch runnerCode {
        case MessageNotChecked.runnerCode: MessageNotChecked.unsent
        case ModelListProblem.code: ModelListProblem(cause: cause)?.unsent(computerName: computerName)
        case ChatRestoring.code: ChatRestoring(reason: cause).sentence(computerName: computerName)
        case ChatLoadProblem.notBackedUpCode: ChatLoadProblem.notBackedUp.sentence(computerName: computerName)
        default: UnusableModel(runnerCode: runnerCode)?.sentence(computerName: computerName)
        }
    }
}

struct HeldSendPresentation: Equatable {
    let text: String
    var canSendAgain: Bool
    var isUnsent = false
    var problem: SendProblem? = nil
    /// The message still reaches the Alfonso without the reader's help: the
    /// computer holds it for a restarting runner, or the phone sends it again
    /// after an account wait.
    var stillGoes = false

    var hasAction: Bool { canSendAgain }

    static let sending = Self(text: String(localized: .Chat.postSending), canSendAgain: false, stillGoes: true)
    static let takingBack = Self(text: String(localized: .Chat.queuedTakingBack), canSendAgain: false, stillGoes: true)
    static let mayNotHaveArrived = Self(text: String(localized: .Chat.stopMaybe), canSendAgain: false)

    static func unsent(
        reason: String?, refusal: String?, agentName: String, computerName: String?, canSendAgain: Bool
    ) -> Self {
        let title = SendProblem.notDelivered(since: .distantPast, agentName: agentName).title
        let explanation: String? = switch reason {
        case "session_moving": String(localized: .Chat.queuedMoving(name: agentName))
        case "runner_unavailable": String(localized: .Chat.stopRestarted(name: agentName))
        case SendProblem.folderMissingCause: String(localized: .Chat.queuedFolderGone(computer: computerName))
        case "credential_vault_unavailable": String(localized: .Chat.queuedVaultLate(computer: computerName))
        default: refusal
        }
        return .init(text: explanation.map { "\(title)\n\($0)" } ?? title, canSendAgain: canSendAgain, isUnsent: true)
    }

    static func hostRefused(_ problem: SendProblem) -> Self {
        .init(text: problem.title + (problem.explanation.isEmpty ? "" : "\n" + problem.explanation),
              canSendAgain: false, isUnsent: true, problem: problem)
    }
}

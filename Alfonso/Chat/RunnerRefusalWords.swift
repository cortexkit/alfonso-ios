import Foundation

extension RunnerRefusal {
    /// When a message goes out that waits without an end. iOS lets no app send
    /// while it's closed.
    static func goesOut(after runnerCode: String?) -> String {
        let words: LocalizedStringResource = switch runnerCode {
        case ChatRestoring.code: .Chat.waitPhoneChat
        case pausedCode: .Chat.waitPhoneReply
        default: .Chat.waitPhoneVault
        }
        return String(localized: words)
    }

    private var goesOut: String { Self.goesOut(after: runnerCode) }

    /// Why a Fonso's last reply is paused, by the runner's `cause`.
    static func pause(_ cause: String?, of agentName: String? = nil) -> String {
        let words: LocalizedStringResource = switch cause {
        case "auth_required": .Chat.replyPausedSignIn(name: agentName)
        case "account_limit", "concurrency_full": .Chat.replyPausedAccount(name: agentName)
        case "spend_limit": .Chat.replyPausedSpending(name: agentName)
        case "tool_held": .Chat.replyPausedApproval(name: agentName)
        case "restart": .Chat.replyPausedRestart(name: agentName)
        default: .Chat.replyPaused(name: agentName)
        }
        return String(localized: words)
    }

    /// What a message waits for, where a refusal says more than that something is busy.
    func waitsFor(computerName: String?) -> (title: String, reason: String)? {
        switch runnerCode {
        case ModelListProblem.code:
            return ModelListProblem(cause: cause)?.waiting(computerName: computerName)
                .map { (String(localized: .Chat.postWaitingModels), $0) }
        case ChatRestoring.code:
            return (String(localized: .Chat.waitTitleChat),
                    "\(ChatRestoring(reason: cause, path: path).sentence(computerName: computerName)) \(goesOut)")
        case Self.pausedCode:
            return (String(localized: .Chat.waitTitleReply), "\(Self.pause(cause)) \(goesOut)")
        case _ where cause == Self.vaultCause:
            return (String(localized: .Chat.waitTitleVault),
                    "\(String(localized: .Chat.waitVaultLocked(computer: computerName))) \(goesOut)")
        default: return nil
        }
    }
}

extension UnusableModel {
    func sentence(computerName: String?) -> String {
        let words: LocalizedStringResource
        switch reason {
        case .noKeyOrLogin:
            if let provider {
                let name = HeadModelPresentation.providerName(provider: provider, model: model ?? "", answer: nil)
                words = .Chat.stopProviderNoKey(provider: name, computer: computerName)
            } else {
                words = .Chat.stopModelNoKey(computer: computerName)
            }
        case .unknown:
            if let provider, let model {
                let name = HeadModelPresentation.modelName(provider: provider, model: model, answer: nil)
                words = .Chat.stopModelNotThere(model: name, computer: computerName)
            } else {
                words = .Chat.stopModelNotAvailable
            }
        }
        return String(localized: words)
    }
}

extension ModelListProblem {
    /// Why a message waits. Nil when the general sentence fits better.
    func waiting(computerName: String?) -> String? {
        switch self {
        case .withdrawn: String(localized: .Chat.postModelsWithdrawn)
        case .unchecked: String(localized: .Chat.postModelsUnchecked(computer: computerName))
        case .replaced: nil
        }
    }

    /// Why a message didn't reach the Fonso.
    func unsent(computerName: String?) -> String {
        switch self {
        case .withdrawn: String(localized: .Chat.postModelsWithdrawn)
        case .unchecked: String(localized: .Chat.stopModelsUnchecked(computer: computerName))
        case .replaced: String(localized: .Chat.stopModelsReplaced)
        }
    }

    /// Why a reply stopped between two of its steps.
    func stoppedReply(computerName: String?) -> String {
        switch self {
        case .withdrawn: String(localized: .Chat.replyModelsWithdrawn)
        case .unchecked: String(localized: .Chat.replyModelsUnchecked(computer: computerName))
        case .replaced: String(localized: .Chat.replyModelsReplaced)
        }
    }
}

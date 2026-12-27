import Foundation

// The sentences for what the vault answers, apart from the types that read its replies.

extension SecretCode {
    var sentence: String { sentence(computer: nil) }

    func sentence(computer: String?) -> String {
        switch self {
        case .secretBasicAuthDisabled:
            String(localized: .Secrets.secretWhyNoTokens(computer: computer ?? HiringWords.unnamedComputer))
        case .secretLocalProgramsDisabled:
            String(localized: .Secrets.codeNoPrograms(computer: computer ?? HiringWords.unnamedComputer))
        case .approvalInvalid:
            String(localized: .Secrets.codeInvalid)
        case .phoneNotRegistered:
            String(localized: .Secrets.codeNoKeys)
        case .phoneKeyConflict:
            String(localized: .Secrets.codeOtherKeys)
        case .depositConflict:
            String(localized: .Secrets.secretDepositUsed)
        case .grantConflict:
            String(localized: .Secrets.secretWhyConnected)
        case .credentialReplaced:
            String(localized: .Secrets.codeReplaced)
        case .providerNotFlowUsable:
            String(localized: .Secrets.secretAccessUnsupported)
        case .nameExists:
            String(localized: .Secrets.secretWhyNameTaken)
        case .secretSetupIncomplete:
            String(localized: .Secrets.codeSetup)
        case .pairingUnavailable:
            String(localized: .Secrets.codeNoPairing)
        case .pendingLimit:
            String(localized: .Secrets.secretTooManyWaiting)
        case .limitExceeded:
            String(localized: .Secrets.codeTooLarge)
        case .permissionsOperatorRequired:
            String(localized: .Secrets.secretNeedsOperator)
        case .invalidParams:
            String(localized: .Secrets.codeNotUnderstood)
        case .storeError:
            String(localized: .Secrets.codeStore)
        case .notFound:
            String(localized: .Secrets.codeNotFound)
        case .secretHomeElsewhere:
            String(localized: .Secrets.codeHomeElsewhere)
        case .remoteSetupIncomplete:
            String(localized: .Secrets.codeRemoteSetup)
        case .secretMultiHostDisabled:
            String(localized: .Secrets.secretWhyNoSeveral)
        case .secretPortUnsupported:
            String(localized: .Secrets.secretUpdateForAddress(computer: computer ?? HiringWords.unnamedComputer))
        case .secretKeyUnusable: sentence(reason: nil)
        }
    }

    /// Why a key can't be used. Only `secretKeyUnusable` comes with a reason.
    func sentence(reason: String?) -> String {
        guard self == .secretKeyUnusable else { return sentence }
        return switch reason {
        case "too_short":
            String(localized: .Secrets.secretKeyTooShort(count: SecretModule.minimumAPIKeyBytes))
        case "placeholder_text": String(localized: .Secrets.secretKeyPlaceholder)
        case "unsendable_character":
            String(localized: .Secrets.secretKeyUnsendable)
        default: String(localized: .Secrets.secretKeyUnusable)
        }
    }
}

extension SecretRefusal {
    var sentence: String { sentence(computer: nil) }

    func sentence(computer: String?) -> String {
        if known == .secretKeyUnusable { return SecretCode.secretKeyUnusable.sentence(reason: reason) }
        if let known { return known.sentence(computer: computer) }
        // An unknown code is named only when it looks like a code, so text a
        // computer put in the code field never reaches the screen as it is.
        guard Self.isPlainCode(code) else { return String(localized: .Secrets.codeOther) }
        return String(localized: .Secrets.secretRefusedWithCode(code: code))
    }
}

extension SecretRefusal {
    /// A page's sentence about this refusal, or the vault's reason in its place.
    /// - Parameters:
    ///   - lead: What became of the request. It stays before the reason.
    ///   - tail: What the page has to say after either.
    func note(_ text: String, after lead: String? = nil, before tail: String? = nil, changes: Bool, on computer: String?) -> TroubleNote {
        TroubleNote([text, tail].compactMap(\.self).joined(separator: " "), causes.map {
            .init(causes: $0, module: SecretModule.moduleID, computer: computer, changes: changes, lead: lead.map { $0 + " " }, tail: tail)
        })
    }
}

extension SecretCallFailure {
    var refusal: SecretRefusal? { if case let .refused(refusal) = self { refusal } else { nil } }

    /// The sentence for a call that got no answer. Fixed, because a transport
    /// error's own wording can carry text from the network or the computer.
    static let noAnswerSentence = String(localized: .Secrets.secretNoAnswer)

    var sentence: String { sentence(computer: nil) }

    func sentence(computer: String?) -> String {
        switch self {
        case let .refused(refusal): refusal.sentence(computer: computer)
        case let .local(fault): fault.sentence(computer: computer)
        case let .transport(detail), let .unreadable(detail): detail
        }
    }
}

extension SecretReplyFault {
    var sentence: String {
        switch self {
        case .notAnObject:
            String(localized: .Secrets.secretReplyUnread)
        case let .missing(field), let .malformed(field):
            String(localized: .Secrets.secretReplyField(field: field))
        case .unexpectedStatus:
            // The status is the computer's text, so it is never shown.
            String(localized: .Secrets.secretReplyUnexpected)
        }
    }
}

extension ManagementClient {
    /// The sentence for a reply this build couldn't read, named by its fault and
    /// never by the reply's content.
    static func replySentence(_ error: any Error) -> String {
        (error as? SecretReplyFault)?.sentence ?? String(localized: .Secrets.secretReplyUnread)
    }
}

extension SecretVaultSession {
    /// The fixed sentence the Face ID prompt shows for a delete. App text, never
    /// text a computer sent.
    static let deleteReason = String(localized: .Secrets.secretDeleteReason)

    /// The fixed sentence the Face ID prompt shows when allowing an agent to
    /// use a secret.
    static let approveReason = String(localized: .Secrets.secretUseReason)

    /// The fixed sentence the Face ID prompt shows when allowing a flow being
    /// installed to use secrets. App text, never the flow's name or anything
    /// else a computer sent.
    static let flowApproveReason = String(localized: .Secrets.secretFlowReason)
}

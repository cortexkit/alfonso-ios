import Foundation

enum RecoveryPasskeyPhoneCard {
    static let kind = "vault_recovery_passkey"
    static var feature: String { "vault-recovery-passkey" }

    static func statement(from card: [String: Any]) -> RecoveryPasskeyPhoneStatement? {
        guard let body = card["vaultRecoveryPasskey"] as? [String: Any], Set(body.keys) == ["statement_b64url"],
              let encoded = body["statement_b64url"] as? String,
              let statement = try? RecoveryPasskeyPhoneStatement(base64URL: encoded),
              (try? StatementReading.integer(card, "expiresAtMs")) == statement.expiresAtMillis else { return nil }
        return statement
    }

    static func canReplay(_ original: ElicitationRecord, current: ElicitationRecord) -> Bool {
        current.id == original.id && current.round == original.round && current.isRecoveryPasskeyPhone
            && current.recoveryPasskeyPhone?.bytes == original.recoveryPasskeyPhone?.bytes
            && (current.isPending || current.state == ElicitationWireKeys.stateWithdrawn)
    }

    enum Choice: String {
        case allow, decline

        func isOffered(on record: ElicitationRecord) -> Bool {
            record.isRecoveryPasskeyPhone && record.soleOrdinaryOption(effect: self == .allow ? .grant : .decline)?.id == rawValue
        }
    }

    enum Answer {
        case settled(ElicitationAnswerOutcome), expired, unconfirmed

        init(_ result: ElicitationAnswerOutcome, record: ElicitationRecord, choice: Choice) {
            if let returned = result.record {
                guard returned.isRecoveryPasskeyPhone, returned.elicitationID == record.elicitationID,
                      returned.round == record.round, !returned.isPending else { self = .unconfirmed; return }
                if returned.state == ElicitationWireKeys.stateExpired { self = .expired; return }
                guard returned.recoveryPasskeyPhone?.bytes == record.recoveryPasskeyPhone?.bytes else {
                    self = .unconfirmed
                    return
                }
                if case .settled = result, returned.answeredChoiceID != choice.rawValue { self = .unconfirmed; return }
            }
            switch result {
            case .settled, .conflict, .notFound: self = .settled(result)
            case .cardRefused, .roundChanged, .statementReused: self = .unconfirmed
            }
        }

        init(error: any Error) {
            switch error.managementCode {
            case "elicitation_expired": self = .expired
            case "elicitation_not_found": self = .settled(.notFound)
            default: self = .unconfirmed
            }
        }
    }
}

struct RecoveryPasskeyReplayFence: Sendable {
    private let current = ElicitationDispatchCheck(expiresAtMs: nil, nowMs: 0)
    private let beforeExpiry: ElicitationDispatchCheck
    private let retention: ElicitationDispatchCheck

    init(statement: RecoveryPasskeyPhoneStatement, now: UInt64) {
        beforeExpiry = ElicitationDispatchCheck(expiresAtMs: statement.expiresAtMillis, nowMs: now)
        retention = ElicitationDispatchCheck(expiresAtMs: statement.expiresAtMillis + 600_000, nowMs: now)
    }

    func invalidateCurrent() { current.invalidate() }

    func allowsReplay(claimSeen: Bool) -> Bool {
        // A withdrawal can follow a claim. While the request could still be
        // pending, require the same statement and the same version of the card.
        // After expiry the vault can't accept a first seal: the same bytes
        // can only retrieve an existing result or receive request_unknown.
        retention.allowsWrite() && (claimSeen || !beforeExpiry.allowsWrite() || current.allowsWrite())
    }
}

extension ManagementClient {
    func answerRecoveryPasskeyCard(_ record: ElicitationRecord, choice: RecoveryPasskeyPhoneCard.Choice,
                                  features: [String] = CingulateClientFeatures.declared, clock: ServedClock? = nil,
                                  dispatchAllowed: (@Sendable () -> Bool)? = nil) async -> RecoveryPasskeyPhoneCard.Answer {
        guard choice.isOffered(on: record) else { return .unconfirmed }
        do {
            let result = try await answerElicitation(id: record.elicitationID, choiceID: choice.rawValue,
                features: features,
                presenceVerified: choice == .allow && record.requirePresence, clock: clock, dispatchAllowed: dispatchAllowed)
            return .init(result, record: record, choice: choice)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let failure = tracked?.underlying ?? error
            guard !failure.provedNotSent, let effect = tracked?.lostReplyEffect else { return .init(error: failure) }
            switch await settledMutation(effect: effect, method: FedOperation.consentAnswer.rawValue) {
            case .reply(let body):
                guard let result = try? ElicitationReplyParser.answerOutcome(data: body) else { return .unconfirmed }
                return .init(result, record: record, choice: choice)
            case .refused(let error), .notSent(let error), .indeterminate(let error), .unknown(let error):
                return .init(error: error)
            }
        }
    }
}

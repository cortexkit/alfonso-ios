import Foundation

enum VaultAccessCard {
    static let kind = "vault_access"
    static let feature = "vault-access-approval"

    static func statementBytes(from card: [String: Any]) -> Data? {
        guard let body = card["vaultAccess"] as? [String: Any], Set(body.keys) == ["statement_b64url"],
              let encoded = body["statement_b64url"] as? String else { return nil }
        return Base64URL.decode(encoded)
    }

    static func read(_ card: [String: Any]) throws -> VaultAccessStatement {
        guard let bytes = statementBytes(from: card) else { throw VaultAccessStatement.Invalid.statement }
        let statement = try VaultAccessStatement(bytes: bytes)
        guard try ManifestBindingReading.integer(card, "expiresAtMs") == statement.expiresAtMillis
        else { throw VaultAccessStatement.Invalid.statement }
        return statement
    }

    enum Choice: String {
        case allow, decline

        func isOffered(on record: ElicitationRecord) -> Bool {
            record.soleOrdinaryOption(effect: self == .allow ? .grant : .decline)?.id == rawValue
        }
    }

    static func sameCard(_ lhs: ElicitationRecord, _ rhs: ElicitationRecord) -> Bool {
        guard let bytes = rhs.vaultAccess?.bytes ?? rhs.vaultAccessBytes else { return false }
        return lhs.isVaultAccess && rhs.isVaultAccess && lhs.elicitationID == rhs.elicitationID && lhs.round == rhs.round
            && lhs.expiresAtMs == rhs.expiresAtMs && (lhs.vaultAccess?.bytes ?? lhs.vaultAccessBytes) == bytes
    }

    static func answerMatches(_ outcome: ElicitationAnswerOutcome, attempted: ElicitationRecord, choiceID: String) -> Bool {
        guard attempted.isVaultAccess else { return true }
        switch outcome {
        case let .settled(returned):
            return sameCard(returned, attempted) && returned.state == "answered" && returned.answeredChoiceID == choiceID
        case let .conflict(returned): return sameCard(returned, attempted) && !returned.isPending
        case .notFound: return true
        case .roundChanged, .statementReused, .cardRefused: return false
        }
    }
}

enum VaultAccessOutcome: Equatable, Sendable {
    /// The vault confirmed the approval, even if the card could not be answered.
    case approved
    case refused(VaultAccessRefusal)
    case couldNotConfirm(VaultAccessRefusal? = nil)
    case notSent, notAnswerable, unprovenHome
    case signingFailed(SigningFailure)

    enum SigningFailure: Error, Equatable, Sendable {
        case cancelled
        case keyUnavailable(SecretSigningKeyState)
        case keyConflict
        case registration(SecretCallFailure)
    }
}

enum VaultAccessAttemptPhase {
    case inProgress, couldNotConfirm, blocked, approved
}

/// If the approval reply was lost, check using the exact envelope and
/// signature originally sent. Keep both only in memory.
struct VaultAccessAttempt {
    enum State {
        case inProgress
        case uncertain(VaultAccessRecovery)
        case finished(VaultAccessOutcome)
    }

    let record: ElicitationRecord
    var state: State
}

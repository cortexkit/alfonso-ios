import CryptoKit
import Foundation

/// The statement this phone signs to approve a settings change on a computer
/// (Callosum's `ck-config-consent/v3`, pinned by its `config-consent-v3`
/// samples).
///
/// Every member is a JSON string and the bytes are RFC 8785 (JCS) canonical
/// JSON. Callosum checks the exact bytes, so they are built here and nowhere
/// else, from two sources only: the computer facts Callosum's consent key
/// replies gave this phone (`computer`, `device_fingerprint`, `pairing_id`),
/// and the `config_plan` card the person was shown (`elicitation_id`,
/// `round`, `plan_digest`, `base_revision`).
struct ConfigConsentStatement: Equatable, Sendable {
    static let version = "ck-config-consent/v3"

    enum Decision: String, Sendable { case approved, declined }

    let computer: String
    let deviceFingerprint: String
    let pairingID: String
    let elicitationID: String
    let round: UInt64
    let planDigest: String
    let baseRevision: String
    let decision: Decision
    let issuedAtMs: UInt64

    init(facts: ConfigConsentComputerFacts, card: ConfigPlanCard.Binding, decision: Decision, issuedAtMs: UInt64) {
        computer = facts.computer
        deviceFingerprint = facts.deviceFingerprint
        pairingID = facts.pairingID
        elicitationID = card.elicitationID
        round = card.round
        planDigest = card.planDigest
        baseRevision = card.baseRevision
        self.decision = decision
        self.issuedAtMs = issuedAtMs
    }

    /// The exact bytes that are signed and sent, or nil when they can't be
    /// encoded; nothing is signed then.
    var canonicalBytes: Data? {
        SecretCanonicalJSON.encode([
            "v": Self.version,
            "computer": computer,
            "device_fingerprint": deviceFingerprint,
            "pairing_id": pairingID,
            "elicitation_id": elicitationID,
            "round": String(round),
            "plan_digest": planDigest,
            "base_revision": baseRevision,
            "decision": decision.rawValue,
            "issued_at_ms": String(issuedAtMs),
        ] as [String: Any])
    }
}

/// The signed approval sent with the card's answer: the statement's exact
/// bytes and the DER signature over them, both as unpadded base64url
/// (Cingulate's `statement` and `signature_b64url`).
struct ConfigConsentSignedAnswer: Equatable, Sendable {
    let statement: Data
    let signature: Data
}

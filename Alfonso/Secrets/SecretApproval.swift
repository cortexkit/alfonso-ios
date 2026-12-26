import CryptoKit
import Foundation

/// A statement a computer asked the person to approve, as the computer wrote it.
///
/// The bytes are kept exactly as received and never re-serialized: the vault
/// compares the sha256 of these bytes with the hash in the statement it stored,
/// so a re-encoding that changed a single space would refuse the approval with
/// no indication why.
struct SecretUseRequest: Equatable, Sendable {
    /// The id both the statement and the envelope name.
    let requestID: String
    /// The statement bytes, exactly as the computer sent them.
    let statement: Data
    /// When the computer stops accepting an answer for this request. An
    /// envelope issued at or after this moment is refused.
    let expiresAtMillis: Int64

    /// The sha256 of the statement, as the envelope carries it: 64 lowercase
    /// hex characters.
    var statementSHA256: String {
        Hex.lowercase(Data(SHA256.hash(data: statement)))
    }
}

/// The key an approval for a vault in fleet mode is signed with: this phone's
/// Connected Devices consent key (`ConfigConsentKeyStore`), as the vault's
/// computer registered it through `callosum.consent_key_register`. A fleet
/// vault reads the signed answer back from its computer's Approvals and
/// checks it only against the consent keys its fleet key book holds, so the
/// envelope names this key's fingerprint, never the phone's transport
/// fingerprint, and the approval key the phone registers with a
/// forwarded-mode vault never signs for it.
struct SecretFleetApprovalKey: Sendable {
    /// The consent key's fingerprint as `callosum.consent_key_status`
    /// reports it: SHA-256 of the registered 65-byte public key, 64 lowercase
    /// hex digits.
    let fingerprint: String
    let signer: any SecretApprovalSigner
}

/// Which key signs an approval, chosen by its statements' mode.
enum SecretApprovalMode: Equatable, Sendable {
    /// No statement names a mode: a vault in forwarded mode, or a flow being
    /// installed. Signed with the approval key this phone registered with
    /// that vault, naming the phone's transport fingerprint.
    case forwarded
    /// Every statement is `"mode": "fleet"`. Signed with the consent key
    /// (`SecretFleetApprovalKey`) and sent only as the card's answer to
    /// Cingulate, never to the vault.
    case fleet
    /// Some statements of each mode. The vault refuses such an envelope
    /// (`mixed_mode`) whichever key signs it, so it is never signed.
    case mixed

    init(_ requests: [SecretUseRequest]) {
        // The fleet connection-entry path reads the vault's mode separately.
        // That path is the only one that can sign fleet flow entries.
        var fleet: [Bool] = []
        for request in requests {
            if let statement = try? SecretUseStatement(bytes: request.statement) {
                fleet.append(statement.isFleet)
            } else if let statement = try? SecretFlowStatement(bytes: request.statement), !statement.isFleetEntry {
                fleet.append(false)
            } else {
                self = .mixed
                return
            }
        }
        if !fleet.contains(true) {
            self = .forwarded
        } else if fleet.allSatisfy({ $0 }) {
            self = .fleet
        } else {
            self = .mixed
        }
    }
}

/// Builds and signs the envelope for one approval or one delete, and sends it.
///
/// Two rules shape this type:
///
/// 1. What is signed is an envelope this app built, from ids, statement hashes,
///    the decision, the duration and the expiry. Bytes taken from a reply are
///    only ever hashed (a statement) or copied as an id that the envelope names
///    explicitly; nothing a reply contains is signed as-is.
/// 2. One Face ID gives one signature. `sign` is called once per envelope, and
///    the envelope is rebuilt for every attempt, so a retry asks the person
///    again rather than replaying a signature made for a different moment (its
///    `issued_at_ms` would be stale anyway).
struct SecretApproval {
    /// A signed envelope, ready to send.
    struct Signed: Equatable, Sendable {
        let envelope: Data
        let signature: Data
    }

    /// The approval key for a forwarded-mode vault, or the consent key for a
    /// fleet-mode one (`SecretApprovalMode`).
    let signer: any SecretApprovalSigner
    /// For a forwarded-mode vault, this phone's own fingerprint (the `<fp>` of
    /// its `fed-phone:<fp>` route), which the vault compares with the route
    /// the envelope arrived on. For a fleet-mode vault, the consent key's
    /// fingerprint, which names the key in its key book. A mismatch is
    /// `approval_invalid`.
    let deviceFingerprint: String
    let clock: @Sendable () -> Date

    /// Signs an approval of `requests`, granting `duration` from now.
    ///
    /// `cardRef` names the flow-install card the person approved from, when
    /// there is one: the vault records it on the grant so a later screen can
    /// show which card produced the grant.
    func approve(
        _ requests: [SecretUseRequest], duration: SecretModule.Duration, cardRef: String?, reason: String
    ) async throws(SecretFault) -> Signed {
        guard duration != .none else { throw .envelopeNotUnderstood }
        if let cardRef { try SecretRules.validateCardRef(cardRef) }
        return try await sign(
            requests: requests, decision: .allow, duration: duration,
            cardRef: cardRef, reason: reason)
    }

    /// Signs the delete of `requests`. A delete grants nothing, so its duration
    /// is `none` and its `grant_expires_at_ms` is the request's own expiry —
    /// the only number the vault will accept for a delete.
    func delete(_ requests: [SecretUseRequest], reason: String) async throws(SecretFault) -> Signed {
        try await sign(
            requests: requests, decision: .delete, duration: .none, cardRef: nil, reason: reason)
    }

    private func sign(
        requests: [SecretUseRequest],
        decision: SecretModule.Decision,
        duration: SecretModule.Duration,
        cardRef: String?,
        reason: String
    ) async throws(SecretFault) -> Signed {
        let bytes = try Self.envelope(
            requests, decision: decision, duration: duration, deviceFingerprint: deviceFingerprint, now: clock())
        // One Face ID, one signature: this is the only signing call on this path.
        let signature = try await signer.sign(bytes, reason: reason)
        return Signed(envelope: bytes, signature: signature)
    }

    /// The canonical bytes of the envelope that answers `requests`, one item
    /// each in their order, issued at `now`.
    static func envelope(
        _ requests: [SecretUseRequest], decision: SecretModule.Decision, duration: SecretModule.Duration,
        deviceFingerprint: String, now: Date
    ) throws(SecretFault) -> Data {
        // A delete's `none` duration has no lifetime; its expiry must be the
        // request's. Every other duration is measured from now.
        let issuedAt = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        let requestExpiry = requests.map(\.expiresAtMillis).min() ?? 0
        return try SecretEnvelope(
            decision: decision,
            duration: duration,
            grantExpiresAtMillis: SecretEnvelopeTimes.grantExpiry(
                for: duration, issuedAtMillis: issuedAt, requestExpiresAtMillis: requestExpiry),
            issuedAtMillis: issuedAt,
            deviceFingerprint: deviceFingerprint,
            items: requests.map {
                SecretEnvelope.Item(requestID: $0.requestID, statementSHA256: $0.statementSHA256)
            }).canonicalBytes()
    }
}

/// Checks the statements again immediately before the transport writes the approval, after
/// Face ID and connection setup, so an approval that expired meanwhile is never sent. The
/// deadline uses a monotonic clock, so it keeps running while the app waits on either.
struct SecretApprovalDispatchCheck: Sendable {
    private let requests: [SecretUseRequest]
    private let duration: SecretModule.Duration
    private let clock: @Sendable () -> Date
    private let deadline: ElicitationDispatchCheck

    init(requests: [SecretUseRequest], duration: SecretModule.Duration, clock: @escaping @Sendable () -> Date) {
        self.requests = requests
        self.duration = duration
        self.clock = clock
        let now = Int64((clock().timeIntervalSince1970 * 1000).rounded(.down))
        deadline = ElicitationDispatchCheck(expiresAtMs: requests.map(\.expiresAtMillis).min(), nowMs: UInt64(clamping: now))
    }

    var currentFault: SecretFault? {
        guard !requests.isEmpty, requests.count <= SecretModule.maximumEnvelopeItems,
              requests.allSatisfy({ request in
                  if let statement = try? SecretUseStatement(bytes: request.statement) {
                      return statement.requestID == request.requestID
                          && statement.requestExpiresAtMillis == request.expiresAtMillis
                          && statement.durations.contains(duration)
                  }
                  if let statement = try? SecretFlowStatement(bytes: request.statement) {
                      return statement.requestID == request.requestID
                          && statement.requestExpiresAtMillis == request.expiresAtMillis && duration == .version
                  }
                  return false
              })
        else { return .envelopeNotUnderstood }
        let now = Int64((clock().timeIntervalSince1970 * 1000).rounded(.down))
        guard deadline.allowsWrite(), requests.allSatisfy({ now < $0.expiresAtMillis }) else { return .approvalExpired }
        return nil
    }
}

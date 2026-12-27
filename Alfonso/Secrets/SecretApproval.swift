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

/// Builds and signs the envelope for a delete.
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

    /// The key this phone registered with the vault.
    let signer: any SecretApprovalSigner
    /// The vault checks that the envelope names the phone on the transport route.
    let deviceFingerprint: String
    let clock: @Sendable () -> Date

    /// Signs the delete of `requests`. A delete grants nothing, so its duration
    /// is `none` and its `grant_expires_at_ms` is the request's own expiry —
    /// the only number the vault will accept for a delete.
    func delete(_ requests: [SecretUseRequest], reason: String) async throws(SecretFault) -> Signed {
        let bytes = try Self.envelope(
            requests, decision: .delete, duration: .none, deviceFingerprint: deviceFingerprint, now: clock())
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

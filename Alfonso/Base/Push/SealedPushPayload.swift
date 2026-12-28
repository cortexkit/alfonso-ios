import CryptoKit
import Foundation

/// Opens a sealed notification payload.
///
/// The blob arrives inside a push, so nothing between the daemon that wrote it
/// and this device can read it. This side only ever OPENS: the phone receives
/// notifications and never seals one.
package enum SealedPushPayload {

    /// Recognized only to refuse unsigned envelopes from older producers.
    package static let baseModeVersion: UInt8 = 0x01

    /// Authenticated mode proves which pinned static key authored the payload.
    package static let authenticatedModeVersion: UInt8 = 0x02

    /// Authenticated mode that also needs a secret only this phone and the
    /// computer hold, so an alert recorded today stays closed to whoever breaks
    /// the key exchange later.
    package static let secretModeVersion: UInt8 = 0x03

    /// The versions that prove their sender, which are the only ones opened.
    package static let signedVersions: Set<UInt8> = [authenticatedModeVersion, secretModeVersion]

    /// Fixed by what the platform offers: CryptoKit exposes exactly one X25519
    /// ciphersuite, so this is the intersection with the sealer rather than a
    /// preference.
    package static let ciphersuite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly

    /// Authenticated mode has its own key-schedule context so a payload from a
    /// different protocol cannot be replayed as a notification.
    package static let authenticatedInfo = Data("cortexkit-push-seal/v2/auth".utf8)
    package static let secretInfo = Data("cortexkit-push-seal/v3/auth-psk".utf8)

    /// Why a payload could not be opened.
    ///
    /// These cases remain separate because they assign responsibility to
    /// different boundaries. In particular, a key-id mismatch is a routing or pin
    /// selection problem, while an authentication failure means the selected key
    /// did not validate the ciphertext.
    package enum OpenFailure: Error, Equatable {
        /// The device's sealing key could not be read. Usually a phone that has
        /// not been unlocked since boot, where the payload is intact and will
        /// open later.
        case keyUnavailable
        /// A version this build does not implement. The payload may be perfectly
        /// valid to a newer build.
        case unsupportedVersion(UInt8)
        /// The caller chose an opener whose HPKE mode does not match the envelope.
        /// Refusing here prevents an authenticated payload from being silently
        /// downgraded to base mode.
        case modeMismatch
        /// The envelope names a sender other than the caller's pinned key. This is
        /// checked before HPKE so callers can distinguish pin routing from a
        /// forged or damaged ciphertext.
        case keyIDMismatch
        /// Structurally wrong or truncated before HPKE can be attempted.
        case malformed
        /// HPKE rejected a structurally complete envelope. A wrong sender static
        /// key, a wrong recipient key, and tampering are intentionally
        /// indistinguishable at this boundary.
        case authenticationFailed
    }

    /// A signed envelope, split but not yet opened. Both signed versions have
    /// the same layout.
    package struct AuthenticatedEnvelope: Equatable {
        package let version: UInt8
        /// A routing hint derived from the pinned sender key. HPKE authentication,
        /// not this public identifier, proves authorship.
        package let keyID: Data
        package let encapsulatedKey: Data
        package let ciphertext: Data

        /// The cleartext header is authenticated so neither its mode nor its
        /// sender-routing decision can be changed independently of the payload.
        package var associatedData: Data {
            Data([version]) + keyID
        }

        package init(version: UInt8, keyID: Data, encapsulatedKey: Data, ciphertext: Data) {
            self.version = version
            self.keyID = keyID
            self.encapsulatedKey = encapsulatedKey
            self.ciphertext = ciphertext
        }
    }

    /// X25519's fixed encapsulated-key width makes the envelope parseable
    /// without an attacker-controlled length field.
    package static let encapsulatedKeyCount = 32

    /// The public sender identifier is deliberately short because it only chooses
    /// a pin; the HPKE authentication tag remains the security boundary.
    package static let keyIDCount = 8

    /// Splits an envelope of one of the signed `versions` without opening it.
    package static func parseSigned(_ blob: Data, versions: Set<UInt8> = signedVersions) throws -> AuthenticatedEnvelope {
        let version = try requireVersion(versions, in: blob)
        let headerCount = 1 + keyIDCount
        guard blob.count > headerCount + encapsulatedKeyCount else {
            throw OpenFailure.malformed
        }

        let start = blob.startIndex
        let keyIDStart = blob.index(after: start)
        let encapsulatedKeyStart = blob.index(keyIDStart, offsetBy: keyIDCount)
        let ciphertextStart = blob.index(encapsulatedKeyStart, offsetBy: encapsulatedKeyCount)
        return AuthenticatedEnvelope(
            version: version,
            keyID: Data(blob[keyIDStart..<encapsulatedKeyStart]),
            encapsulatedKey: Data(blob[encapsulatedKeyStart..<ciphertextStart]),
            ciphertext: Data(blob[ciphertextStart...]))
    }

    /// Derives the routing identifier carried in a signed envelope.
    package static func keyID(for senderPublicKey: Curve25519.KeyAgreement.PublicKey) -> Data {
        Data(SHA256.hash(data: senderPublicKey.rawRepresentation).prefix(keyIDCount))
    }

    /// Opens a v2 blob only after its sender matches and verifies against the
    /// caller's pinned static public key.
    package static func openAuthenticated(
        _ blob: Data,
        using privateKey: Curve25519.KeyAgreement.PrivateKey,
        authenticatedBy senderPublicKey: Curve25519.KeyAgreement.PublicKey
    ) throws -> Data {
        try open(blob, version: authenticatedModeVersion, from: senderPublicKey) { envelope in
            try HPKE.Recipient(
                privateKey: privateKey,
                ciphersuite: ciphersuite,
                info: authenticatedInfo,
                encapsulatedKey: envelope.encapsulatedKey,
                authenticatedBy: senderPublicKey)
        }
    }

    /// Opens a v3 blob, which also needs the secret that the sender's computer
    /// gave this phone.
    package static func openAuthenticated(
        _ blob: Data,
        using privateKey: Curve25519.KeyAgreement.PrivateKey,
        authenticatedBy senderPublicKey: Curve25519.KeyAgreement.PublicKey,
        secret: PushSecret
    ) throws -> Data {
        try open(blob, version: secretModeVersion, from: senderPublicKey) { envelope in
            try HPKE.Recipient(
                privateKey: privateKey,
                ciphersuite: ciphersuite,
                info: secretInfo,
                encapsulatedKey: envelope.encapsulatedKey,
                authenticatedBy: senderPublicKey,
                presharedKey: SymmetricKey(data: secret.bytes),
                presharedKeyIdentifier: secret.id)
        }
    }

    private static func open(
        _ blob: Data, version: UInt8, from senderPublicKey: Curve25519.KeyAgreement.PublicKey,
        with recipient: (AuthenticatedEnvelope) throws -> HPKE.Recipient
    ) throws -> Data {
        let envelope = try parseSigned(blob, versions: [version])
        guard envelope.keyID == keyID(for: senderPublicKey) else {
            throw OpenFailure.keyIDMismatch
        }

        do {
            var recipient = try recipient(envelope)
            return try recipient.open(
                envelope.ciphertext, authenticating: envelope.associatedData)
        } catch {
            throw OpenFailure.authenticationFailed
        }
    }

    /// Opens a base64 v2 payload against a pinned sender key.
    package static func openAuthenticated(
        base64 text: String,
        using privateKey: Curve25519.KeyAgreement.PrivateKey,
        authenticatedBy senderPublicKey: Curve25519.KeyAgreement.PublicKey
    ) throws -> Data {
        guard let blob = Data(base64Encoded: text) else { throw OpenFailure.malformed }
        return try openAuthenticated(
            blob, using: privateKey, authenticatedBy: senderPublicKey)
    }

    /// Checks the mode byte before considering the mode-specific envelope shape.
    /// Unknown versions remain distinguishable from known versions opened through
    /// the wrong API, and a future layout is never rejected merely for being short.
    private static func requireVersion(_ expected: Set<UInt8>, in blob: Data) throws -> UInt8 {
        guard let actual = blob.first else { throw OpenFailure.malformed }
        guard expected.contains(actual) else {
            if actual == baseModeVersion || signedVersions.contains(actual) {
                throw OpenFailure.modeMismatch
            }
            throw OpenFailure.unsupportedVersion(actual)
        }
        return actual
    }
}

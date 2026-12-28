import CryptoKit
import Foundation
import LocalAuthentication

/// Signs the canonical bytes of an approval envelope.
///
/// One small protocol rather than a concrete key, because the key that signs in
/// the app lives in the Secure Enclave and cannot exist in a test, while the
/// vectors fix a seed that can: the same envelope-building and sending code is
/// exercised against a software key in tests and against the enclave on a
/// device.
///
/// This is NOT the device-approval signing key. The forwarded-mode approval
/// key is this app's own, stored under its own keychain item, and never the
/// transport identity or any other key that authenticates this phone
/// elsewhere. A fleet-mode vault is answered with the Connected Devices
/// consent key instead.
package protocol SecretApprovalSigner: Sendable {
    /// The 65-byte uncompressed SEC1 P-256 public key the vault registers.
    func publicKeyX963() throws(SecretFault) -> Data

    /// Signs `bytes` as the SHA-256 message they are (P-256 over SHA-256), DER
    /// encoded, which is the encoding the vault parses.
    ///
    /// `personReason` is the sentence the system shows in the Face ID prompt. It
    /// is passed in rather than fixed here so the sentence names the action the
    /// person is confirming. Every call asks for a check of its own, and a
    /// caller must never reuse a signature for a second request. A card whose
    /// connections are each approved with their own signature asks once,
    /// through `CardOwnerCheck`.
    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data
}

package protocol ContextualApprovalSigner: SecretApprovalSigner {
    func sign(_ bytes: Data, context: ApprovalAuthenticationContext) async throws(SecretFault) -> Data
}

/// Configure the context before handing it to the signer. Cancellation must
/// be able to invalidate it while the Secure Enclave is blocked on the check.
package final class ApprovalAuthenticationContext: @unchecked Sendable {
    package let value: LAContext

    package init(_ value: LAContext = LAContext(), reason: String) {
        value.localizedReason = reason
        self.value = value
    }

    package func invalidate() { value.invalidate() }
}

/// The owner's one check for all the signatures of one card.
///
/// The first signature asks for Face ID, Touch ID or the passcode. An
/// `LAContext` that has passed a check lets the later ones through without
/// asking again (`kSecUseAuthenticationContext` in Apple's SecItem.h). The
/// person sees every line of the card before the check, so it covers all of
/// them and nothing else: make a new one for each card, and `end()` it after
/// the last signature.
package struct CardOwnerCheck: Sendable {
    private let context: ApprovalAuthenticationContext

    package init(reason: String) { context = ApprovalAuthenticationContext(reason: reason) }

    /// `key`, signing under this check. A key that can't take a shared check,
    /// as a test's software key can't, keeps asking for itself.
    package func signer(_ key: any SecretApprovalSigner) -> any SecretApprovalSigner {
        guard let key = key as? any ContextualApprovalSigner else { return key }
        return SharedCheckSigner(key: key, context: context)
    }

    package func end() { context.invalidate() }

    private struct SharedCheckSigner: SecretApprovalSigner {
        let key: any ContextualApprovalSigner
        let context: ApprovalAuthenticationContext

        func publicKeyX963() throws(SecretFault) -> Data { try key.publicKeyX963() }
        func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
            try await key.sign(bytes, context: context)
        }
    }
}

/// A software P-256 key, for tests and for the pinned vectors.
///
/// Holding a private key in memory is exactly what the app must not do, so this
/// type is only used where the seed is already public: the vault's published
/// vector seed. It is not wired into any screen.
package struct SecretSoftwareSigner: SecretApprovalSigner {
    private let key: P256.Signing.PrivateKey

    /// `seed` is 32 bytes. A seed the curve refuses is a test's mistake, so it
    /// is reported as the keychain fault this signer stands in for rather than a
    /// separate case no screen would ever see.
    package init(seed: Data) throws(SecretFault) {
        do {
            self.key = try P256.Signing.PrivateKey(rawRepresentation: seed)
        } catch {
            throw .signingKeyUnavailable(.corruptStoredKey)
        }
    }

    package func publicKeyX963() throws(SecretFault) -> Data {
        key.publicKey.x963Representation
    }

    package func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        // The software key has no presence check, so an empty reason is not a
        // refusal here. It is, on the enclave path, which is where a missing
        // prompt would matter.
        do {
            return try key.signature(for: bytes).derRepresentation
        } catch {
            // Signing with a held key has no way to fail today; the typed error
            // keeps the protocol's signature honest rather than trapping.
            throw .signingKeyUnavailable(.corruptStoredKey)
        }
    }
}

/// The vault's approval grammar for a signature: the DER encoding of an ECDSA
/// P-256 signature over SHA-256.
package enum SecretSignature {
    /// Whether `signature` parses as a DER ECDSA signature over `bytes` under
    /// the 65-byte uncompressed public key `publicKey`. Used to check a
    /// signature before sending it, so a malformed one is not sent at all.
    package static func isValid(_ signature: Data, for bytes: Data, publicKey: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { return false }
        return key.isValidSignature(parsed, for: bytes)
    }
}

import CryptoKit
import Foundation

/// Sealing one deposit with CryptoKit's HPKE in Auth mode.
///
/// CryptoKit implements RFC 9180, so this file makes no schedule choices of its
/// own: the ciphersuite is named and so is the mode. The suite is the vault's —
/// DHKEM(X25519, HKDF-SHA256) with HKDF-SHA256 and ChaCha20-Poly1305, which
/// CryptoKit spells `.Curve25519_SHA256_ChachaPoly`, the same suite the push
/// channel seals with (`SealedPushPayload.ciphersuite`).
///
/// Auth mode is what makes a deposit attributable: the phone's deposit key is the
/// sender's static key, so the vault opens the ciphertext only under that key and
/// learns which phone sealed it. CryptoKit draws a fresh ephemeral key for every
/// `Sender`, so two seals of one plaintext never share bytes.
enum SecretSealedBox {
    static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly

    enum Fault: Error, Equatable {
        /// The recipient's key could not be parsed, or sealing failed.
        case sealFailed
        /// The ciphertext or encapsulation could not be read, or the AEAD
        /// refused: the sender, the info or the AAD is not the one it was
        /// sealed under.
        case openFailed
    }

    /// Seals `plaintext` to `recipient` under `info`, authenticated by `sender`.
    ///
    /// Returns the encapsulation and the ciphertext with its tag appended, which
    /// is the one representation the vault's opener reads.
    static func seal(
        _ plaintext: Data,
        aad: Data,
        recipient: Data,
        sender: Curve25519.KeyAgreement.PrivateKey,
        info: Data
    ) throws -> (enc: Data, ciphertext: Data) {
        let recipientKey: Curve25519.KeyAgreement.PublicKey
        do {
            recipientKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipient)
        } catch {
            throw Fault.sealFailed
        }
        do {
            var context = try HPKE.Sender(
                recipientKey: recipientKey,
                ciphersuite: suite,
                info: info,
                authenticatedBy: sender)
            let ciphertext = try context.seal(plaintext, authenticating: aad)
            return (context.encapsulatedKey, ciphertext)
        } catch {
            throw Fault.sealFailed
        }
    }

    /// Opens `ciphertext` as the recipient's vault would: `recipient` is the
    /// computer's private key and `sender` the phone's public key it trusts.
    ///
    /// The app never opens a deposit; the vault does. This exists so a test can
    /// show the phone's sealing is the same construction the vault opens, by
    /// opening a published sample with the sample's own keys.
    static func open(
        _ ciphertext: Data,
        aad: Data,
        encapsulatedKey: Data,
        recipient: Curve25519.KeyAgreement.PrivateKey,
        sender: Data,
        info: Data
    ) throws -> Data {
        let senderKey: Curve25519.KeyAgreement.PublicKey
        do {
            senderKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: sender)
        } catch {
            throw Fault.openFailed
        }
        do {
            var context = try HPKE.Recipient(
                privateKey: recipient,
                ciphersuite: suite,
                info: info,
                encapsulatedKey: encapsulatedKey,
                authenticatedBy: senderKey)
            return try context.open(ciphertext, authenticating: aad)
        } catch {
            throw Fault.openFailed
        }
    }
}

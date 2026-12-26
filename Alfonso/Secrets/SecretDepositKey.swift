import CryptoKit
import Foundation
import Security

/// One RFC 9180 sealed deposit: the encapsulation and the ciphertext, both
/// base64url on the wire.
///
/// The suite is the vault's single one for deposits: DHKEM(X25519, HKDF-SHA256),
/// HKDF-SHA256, ChaCha20-Poly1305, and HPKE mode Auth (RFC 9180 mode 2). Both
/// keys are fixed by the vault, not chosen here: the vectors seal with the same
/// suite, and a ciphertext sealed with any other produces bytes the vault's
/// opener refuses rather than a deposit it reads differently.
struct SealedDeposit: Equatable, Sendable {
    /// The 32-byte encapsulated ephemeral key.
    let enc: Data
    /// The AEAD ciphertext, plaintext plus its 16-byte tag.
    let ciphertext: Data
}

/// The phone's deposit key: an X25519 key that exists only on this device and
/// only for sealing agent secrets to a computer's vault.
///
/// It is not the transport identity, not the push sealing key, and not the
/// approval key. A separate key per purpose keeps the blast radius of any one of
/// them bounded. This is the sender's key in an authenticated seal: it proves a
/// deposit came from this phone, and it can't open one, since only the
/// computer's own key can. Leaking it would let someone send deposits as this
/// phone, and would touch nothing else this phone does.
///
/// The private half is generated once per device, kept
/// `WhenUnlockedThisDeviceOnly` (never synced to iCloud, never in a backup), and
/// is never handed to a caller: only its public half and a sealing operation are
/// exposed, so no code path can print it or send it.
struct SecretDepositKey: Sendable {
    /// A distinct keychain service from every other key this app keeps. The
    /// keychain judges duplicates on `{class, service, account}` and ignores the
    /// access group, so sharing a service would let one write silently decide
    /// the other's value.
    ///
    /// Kept in the app-only group (`AppPrivateKeychain`). Earlier versions kept
    /// it in the default group under `legacyService`, where the share extension
    /// could read it, with no Face ID to guard it, and send deposits as this
    /// phone; `PrivateKeychainMigration` moves that copy.
    static let service = "io.cortexkit.alfonso.private.secret-deposit"
    static let legacyService = "io.cortexkit.alfonso.secret-deposit"
    static let account = "agent-secret-deposit-x25519"

    /// The keychain item, which checks out when it holds a valid X25519
    /// private key.
    static let keychainItem = PrivateKeychainItem(
        service: service, legacyService: legacyService, account: account,
        accessibility: .whenUnlocked,
        check: { data in
            data.count == 32 && (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)) != nil
                ? .valid : .invalid
        })

    private let privateKey: Curve25519.KeyAgreement.PrivateKey

    /// The 32-byte public half, as `secret.phone_keys_register` sends it (hex).
    var publicKeyRawRepresentation: Data { privateKey.publicKey.rawRepresentation }

    /// The stored key, or nil when this phone has none.
    static func load(from keychain: any SecretKeychain) throws(SecretFault) -> SecretDepositKey? {
        guard let stored = try keychain.read(service: service, account: account) else { return nil }
        guard let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: stored)
        else { throw .noDepositKey }
        return SecretDepositKey(privateKey: key)
    }

    /// A new key, persisted. Only called when the phone holds no key at all
    /// (`SecretPhoneKeyStore`): an existing key is never replaced.
    static func create(in keychain: any SecretKeychain) throws(SecretFault) -> SecretDepositKey {
        let generated = Curve25519.KeyAgreement.PrivateKey()
        let status = keychain.addIfAbsent(generated.rawRepresentation, service: service, account: account)
        switch status {
        case errSecSuccess:
            return SecretDepositKey(privateKey: generated)
        case errSecDuplicateItem:
            // Two first-use calls raced; the persisted winner is the key.
            guard let key = try load(from: keychain) else { throw .noDepositKey }
            return key
        default:
            throw .signingKeyUnavailable(.keychain(status))
        }
    }

    /// A key built from bytes, for a test that must seal with the vector's own
    /// scalar. Nothing in the app calls this with anything but the stored key.
    init(privateKeyRawRepresentation bytes: Data) throws {
        self.privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes)
    }

    private init(privateKey: Curve25519.KeyAgreement.PrivateKey) {
        self.privateKey = privateKey
    }

    /// Seals `plaintext` to the computer's `recipientPublicKey` in HPKE Auth
    /// mode, binding this device's deposit key as the sender's static key.
    ///
    /// The recipient must be exactly 32 bytes and not all zero: an all-zero
    /// public key is one no vault can hold, and sealing to it would produce a
    /// ciphertext nothing can open.
    func seal(
        plaintext: Data, aad: Data, recipientPublicKey: Data, info: Data = SecretModule.depositInfo
    ) throws -> SealedDeposit {
        guard recipientPublicKey.count == 32, recipientPublicKey.contains(where: { $0 != 0 }) else {
            throw SecretFault.noRecipientKey
        }
        let sealed: (enc: Data, ciphertext: Data)
        do {
            sealed = try SecretSealedBox.seal(
                plaintext, aad: aad, recipient: recipientPublicKey, sender: privateKey, info: info)
        } catch {
            throw SecretFault.noRecipientKey
        }
        return SealedDeposit(enc: sealed.enc, ciphertext: sealed.ciphertext)
    }

}

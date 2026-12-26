import CryptoKit
import Foundation
import LocalAuthentication
import Security
import SubcFed

/// The statement with which this phone's consent key vouches for its tap key
/// (Callosum's `ck-tap-key/v1`).
///
/// It names no computer and no pairing, so one signature serves every
/// computer, also one that is paired later. The bytes are RFC 8785 canonical
/// JSON. They are built once, when the key is made. From then on the stored
/// bytes are sent, since the signature is over exactly those.
struct TapKeyStatement: Equatable, Sendable {
    static let version = "ck-tap-key/v1"

    /// The consent key's fingerprint, 64 lowercase hex digits.
    let approvalKeyFingerprint: String
    /// The tap key's 65-byte uncompressed P-256 public key.
    let tapPublicKey: Data

    init(approvalKeyFingerprint: String, tapPublicKey: Data) {
        self.approvalKeyFingerprint = approvalKeyFingerprint
        self.tapPublicKey = tapPublicKey
    }

    /// Reads stored bytes strictly: exactly the three members, each in its one
    /// spelling, and in the canonical form this app writes.
    init?(bytes: Data) {
        guard let members = try? JSONSerialization.jsonObject(with: bytes) as? [String: String],
              members["v"] == Self.version,
              let fingerprint = members["approval_key_fingerprint"],
              Hex.data(fingerprint, length: 64) != nil,
              let key = members["tap_public_key_b64url"].flatMap(Base64URL.decode),
              key.count == 65, (try? P256.Signing.PublicKey(x963Representation: key)) != nil
        else { return nil }
        self.init(approvalKeyFingerprint: fingerprint, tapPublicKey: key)
        // Refuses a fourth member, a repeated one, other whitespace and
        // another order, all of which the parser above lets through.
        guard canonicalBytes == bytes else { return nil }
    }

    /// The exact bytes to sign and send, or nil when they can't be encoded.
    var canonicalBytes: Data? {
        SecretCanonicalJSON.encode([
            "v": Self.version,
            "approval_key_fingerprint": approvalKeyFingerprint,
            "tap_public_key_b64url": Base64URL.encode(tapPublicKey),
        ] as [String: Any])
    }
}

/// Makes and uses the tap key's private half.
///
/// Not a `SecretApprovalKeyMaker`: the signers one of those makes ask for the
/// person's check, and this key's never does.
protocol TapKeyMaker: Sendable {
    /// A new key: the bytes that reopen it and its 65-byte public key. The
    /// Secure Enclave keeps nothing by itself, so a key whose bytes are
    /// dropped is gone.
    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data)
    /// The public key that `keyData` opens to, or nil when it doesn't open.
    func publicKey(keyData: Data) -> Data?
    /// A DER P-256 signature over the SHA-256 of `bytes`. Never asks the person.
    func sign(_ bytes: Data, keyData: Data) throws(SecretFault) -> Data
}

struct EnclaveTapKeyMaker: TapKeyMaker {
    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) {
        #if targetEnvironment(simulator)
        throw .signingKeyUnavailable(.unavailableOnSimulator)
        #else
        guard SecureEnclave.isAvailable,
              // No `.userPresence`: that one flag is all that makes the
              // consent key ask for Face ID.
              let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil),
              let key = try? SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        else { throw .signingKeyUnavailable(.sealedStorageUnavailable) }
        return (key.dataRepresentation, key.publicKey.x963Representation)
        #endif
    }

    func publicKey(keyData: Data) -> Data? { ConfigConsentKeyStore.enclavePublicKey(keyData) }

    func sign(_ bytes: Data, keyData: Data) throws(SecretFault) -> Data {
        #if targetEnvironment(simulator)
        throw .signingKeyUnavailable(.unavailableOnSimulator)
        #else
        // If a key that does ask were ever stored here, signing fails instead
        // of showing a prompt that no card announced.
        let context = LAContext()
        context.interactionNotAllowed = true
        // The signer below refuses an empty reason. This one is never shown.
        context.localizedReason = "Tap key"
        defer { context.invalidate() }
        // SubcFed's signer brings each signature into one of its two valid
        // forms (the lower S value), as it does for the consent key.
        guard let signature = try? SecureEnclaveP256Signer.sign(bytes, keyData: keyData, context: context)
        else { throw .signingKeyUnavailable(.sealedStorageUnavailable) }
        return signature.der
        #endif
    }
}

/// Signs with the tap key, without a check that the owner is there.
///
/// Deliberately not a `SecretApprovalSigner`. Every caller of that protocol
/// relies on the person having passed a check, so nothing written for the
/// consent key accepts this type, and its method has another name. Use it only
/// for what may be allowed with one tap.
struct TapKeySigner: Sendable {
    /// The 65-byte uncompressed SEC1 P-256 public key.
    let publicKey: Data
    private let keyData: Data
    private let maker: any TapKeyMaker

    fileprivate init(publicKey: Data, keyData: Data, maker: any TapKeyMaker) {
        self.publicKey = publicKey
        self.keyData = keyData
        self.maker = maker
    }

    /// The DER signature over `bytes`. Nobody is asked anything.
    func signWithoutCheck(_ bytes: Data) async throws(SecretFault) -> Data {
        let (maker, keyData) = (maker, keyData)
        // The enclave blocks its caller, so it runs off the main actor.
        let result: Result<Data, SecretFault> = await Task.detached {
            do throws(SecretFault) {
                return .success(try maker.sign(bytes, keyData: keyData))
            } catch {
                return .failure(error)
            }
        }.value
        return try result.get()
    }
}

/// This phone's tap key with what the consent key signed for it.
struct TapKey: Sendable {
    let signer: TapKeySigner
    /// The statement's stored bytes and the consent key's DER signature over
    /// them, the same two for every computer.
    let statement: Data
    let signature: Data

    /// SHA-256 of the public key, lowercase hex, as Callosum reports it.
    var fingerprint: String { ConfigConsentKeyStore.fingerprint(publicKey: signer.publicKey) }
}

/// Where the tap key lives: a P-256 key in the Secure Enclave that signs
/// without Face ID, for everyday permissions that take one tap.
///
/// The key, its statement and the statement's signature are one keychain item,
/// so there is never one without the others. The item is kept like the consent
/// key's (`ConfigConsentKeychain`): in the group only the app has, readable
/// only while the phone is unlocked, and never on another device.
struct TapKeyStore: Sendable {
    static let service = "io.cortexkit.alfonso.tap-key"
    static let account = "tap-key-p256"

    let keychain: any SecretKeychain
    let maker: any TapKeyMaker
    /// The consent key that has to have signed for the tap key.
    let approvalKeys: ConfigConsentKeyStore
    let deleteStored: @Sendable () -> OSStatus
    var owed = OwedDeletion()

    static func using(_ keychain: ConfigConsentKeychain, owed: OwedDeletion = .init()) -> TapKeyStore {
        TapKeyStore(
            keychain: keychain, maker: EnclaveTapKeyMaker(), approvalKeys: .using(keychain),
            deleteStored: { keychain.delete(service: service, account: account) }, owed: owed)
    }

    /// Whether the key still has to be deleted. The keychain can refuse when
    /// the phone is removed or its account is deleted, and nobody asks a
    /// second time. So this is kept over a restart of the app, and until the
    /// key is gone nothing is signed with it.
    struct OwedDeletion: Sendable {
        var isOwed: @Sendable () -> Bool = { false }
        var set: @Sendable (Bool) -> Void = { _ in }

        static func kept(in preferences: UserDefaults) -> Self {
            nonisolated(unsafe) let preferences = preferences
            let name = "tapKeyDeletionOwed"
            return .init(isOwed: { preferences.bool(forKey: name) },
                         set: { $0 ? preferences.set(true, forKey: name) : preferences.removeObject(forKey: name) })
        }
    }

    private struct Item: Codable {
        let publicKey: Data
        let keyData: Data
        let statement: Data
        let signature: Data
    }

    /// The public half of the consent key this phone holds now, or nil when it
    /// holds none that can be used.
    func approvalPublicKey() throws(SecretFault) -> Data? {
        try approvalKeys.load()?.publicKeyX963()
    }

    /// The stored tap key, or nil when this phone has none that can be used.
    ///
    /// An item that can never be used again is deleted. An item that can't be
    /// judged now, because the keychain is locked or the enclave won't open a
    /// key, throws and stays as it is.
    func load() throws(SecretFault) -> TapKey? {
        if owed.isOwed() { try delete() }
        return try AppPrivateKeychain.withCustody { () throws(SecretFault) -> TapKey? in
            guard let stored = try keychain.read(service: Self.service, account: Self.account) else { return nil }
            guard let item = try? JSONDecoder().decode(Item.self, from: stored),
                  let statement = TapKeyStatement(bytes: item.statement), statement.tapPublicKey == item.publicKey,
                  let approvalKey = try approvalPublicKey(), approvalKey != item.publicKey,
                  statement.approvalKeyFingerprint == ConfigConsentKeyStore.fingerprint(publicKey: approvalKey),
                  SecretSignature.isValid(item.signature, for: item.statement, publicKey: approvalKey)
            else { return discarded() }
            guard let derived = maker.publicKey(keyData: item.keyData) else {
                throw .signingKeyUnavailable(.corruptStoredKey)
            }
            guard derived == item.publicKey else { return discarded() }
            return key(item)
        }
    }

    private func discarded() -> TapKey? {
        _ = deleteStored()
        return nil
    }

    private func key(_ item: Item) -> TapKey {
        TapKey(signer: TapKeySigner(publicKey: item.publicKey, keyData: item.keyData, maker: maker),
               statement: item.statement, signature: item.signature)
    }

    /// Keeps a key that the consent key has signed for. When another is stored
    /// already, that one stays and is returned: the first to be stored wins.
    func add(keyData: Data, publicKey: Data, statement: Data, signature: Data) throws(SecretFault) -> TapKey {
        try AppPrivateKeychain.withCustody { () throws(SecretFault) -> TapKey in
            let item = Item(publicKey: publicKey, keyData: keyData, statement: statement, signature: signature)
            guard let bytes = try? JSONEncoder().encode(item) else { throw .signingKeyUnavailable(.corruptStoredKey) }
            switch keychain.addIfAbsent(bytes, service: Self.service, account: Self.account) {
            case errSecSuccess:
                return key(item)
            case errSecDuplicateItem:
                guard let winner = try load() else { throw .signingKeyUnavailable(.notCreatedYet) }
                return winner
            case let status:
                throw .signingKeyUnavailable(.keychain(status))
            }
        }
    }

    func delete() throws(SecretFault) {
        owed.set(true)
        let status = AppPrivateKeychain.withCustody { deleteStored() }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw .signingKeyUnavailable(.keychain(status))
        }
        owed.set(false)
    }
}

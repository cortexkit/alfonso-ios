import CryptoKit
import Foundation
import SubcFed

/// The two keys this phone uses for agent secrets, together.
///
/// The deposit key seals a secret to a computer's vault; the approval key signs
/// the person's approval of a delete or of secret use. Both are this
/// phone's own, created for secrets and for nothing else, and the vault holds
/// both public halves under this phone's pairing.
struct SecretPhoneKeys: Sendable {
    let deposit: SecretDepositKey
    let approval: any SecretApprovalSigner

    /// The 32-byte X25519 public key the vault registers.
    var depositPublicKey: Data { deposit.publicKeyRawRepresentation }

    /// The 65-byte uncompressed P-256 public key the vault registers.
    func approvalPublicKey() throws(SecretFault) -> Data { try approval.publicKeyX963() }
}

/// Makes and opens the approval key.
///
/// The app's maker uses the Secure Enclave through SUBC's
/// `SecureEnclaveP256Signer`, which asks for Face ID on every signature and
/// cannot make a key on the simulator. Tests use a software maker instead, so
/// the code that stores, registers and signs runs in a test unchanged.
protocol SecretApprovalKeyMaker: Sendable {
    /// A new key: the bytes that reopen it (`dataRepresentation`, which for an
    /// enclave key is a reference that only this phone's enclave can use) and
    /// its 65-byte public key.
    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data)

    /// A signer for a stored key.
    func signer(keyData: Data, publicKey: Data) -> any SecretApprovalSigner
}

/// The Secure Enclave approval key.
struct EnclaveApprovalKeyMaker: SecretApprovalKeyMaker {
    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) {
        let key: SecureEnclaveP256Key
        do {
            key = try SecureEnclaveP256Signer.createKey()
        } catch {
            throw .signingKeyUnavailable(Self.state(for: error))
        }
        guard let publicKey = Hex.data(key.x963PublicKeyHex, length: 130) else {
            throw .signingKeyUnavailable(.corruptStoredKey)
        }
        return (key.dataRepresentation, publicKey)
    }

    func signer(keyData: Data, publicKey: Data) -> any SecretApprovalSigner {
        EnclaveApprovalSigner(keyData: keyData, publicKey: publicKey)
    }

    /// Why the enclave refused, by the error's code.
    static func state(for error: any Error) -> SecretSigningKeyState {
        guard let refusal = error as? DeviceApprovalError else { return .sealedStorageUnavailable }
        switch refusal.code {
        case .secureEnclaveUnavailable:
            #if targetEnvironment(simulator)
            return .unavailableOnSimulator
            #else
            return .sealedStorageUnavailable
            #endif
        case .keyRestorationFailed:
            return .corruptStoredKey
        default:
            // The enclave reports a cancelled or failed Face ID as a signing
            // failure; nothing was signed either way.
            return .authenticationRefused
        }
    }
}

/// Signs with the stored enclave key. Each call shows the Face ID prompt with
/// the app's own fixed sentence.
struct EnclaveApprovalSigner: ContextualApprovalSigner {
    let keyData: Data
    let publicKey: Data

    func publicKeyX963() throws(SecretFault) -> Data { publicKey }

    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        let keyData = keyData
        // The enclave call blocks until Face ID answers, so it runs off the
        // main actor.
        let result: Result<Data, SecretSigningKeyState> = await Task.detached {
            do {
                return .success(
                    try SecureEnclaveP256Signer.sign(bytes, keyData: keyData, reason: reason).der)
            } catch {
                return .failure(EnclaveApprovalKeyMaker.state(for: error))
            }
        }.value
        switch result {
        case let .success(signature): return signature
        case let .failure(state): throw .signingKeyUnavailable(state)
        }
    }

    func sign(_ bytes: Data, context: ApprovalAuthenticationContext) async throws(SecretFault) -> Data {
        let keyData = keyData
        let result: Result<Data, SecretSigningKeyState> = await Task.detached {
            do {
                return .success(
                    try SecureEnclaveP256Signer.sign(bytes, keyData: keyData, context: context.value).der)
            } catch {
                return .failure(EnclaveApprovalKeyMaker.state(for: error))
            }
        }.value
        switch result {
        case let .success(signature): return signature
        case let .failure(state): throw .signingKeyUnavailable(state)
        }
    }
}

extension SecretSigningKeyState: Error {}

/// Where the phone's secret keys live, and the one place that creates them.
///
/// A key is created only when this phone holds none for that purpose, and an
/// existing key is never replaced. When the vault already holds different keys
/// for this phone's pairing, it answers `phone_key_conflict`, and the screens
/// say the phone must be paired again; nothing here makes a new key in reply.
///
/// Every read checks the stored approval key: its stored public half must be
/// the one its key bytes open to (`derivePublicKey`), as for the consent key,
/// so a public half that doesn't belong to the key is never registered.
struct SecretPhoneKeyStore: Sendable {
    /// Distinct from the deposit key's item and from every other key the app
    /// keeps, including the device-approval key. Kept in the app-only group
    /// (`AppPrivateKeychain`); earlier versions used `legacyApprovalService`
    /// in the default group, which the share extension can read.
    static let approvalService = "io.cortexkit.alfonso.private.secret-approval"
    static let legacyApprovalService = "io.cortexkit.alfonso.secret-approval"
    static let approvalAccount = "agent-secret-approval-p256"

    let keychain: any SecretKeychain
    let maker: any SecretApprovalKeyMaker
    /// The 65-byte public key of the key whose bytes are given, or nil when
    /// the bytes don't open a key. Never asks for Face ID.
    let derivePublicKey: @Sendable (Data) -> Data?

    /// The app's store: the device keychain and the Secure Enclave.
    static var device: SecretPhoneKeyStore {
        SecretPhoneKeyStore(
            keychain: DeviceSecretKeychain(), maker: EnclaveApprovalKeyMaker(),
            derivePublicKey: ConfigConsentKeyStore.enclavePublicKey)
    }

    /// The approval key's keychain item, which checks out when its stored
    /// public half is the one its key bytes open to.
    static func approvalItem(derivePublicKey: @escaping @Sendable (Data) -> Data?) -> PrivateKeychainItem {
        PrivateKeychainItem(
            service: approvalService, legacyService: legacyApprovalService, account: approvalAccount,
            accessibility: .whenUnlocked,
            check: { stored in
                guard stored.count > 65, stored.first == 0x04,
                      (try? P256.Signing.PublicKey(x963Representation: stored.prefix(65))) != nil
                else { return .invalid }
                return AppPrivateKeychain.checkEnclaveRecord(
                    storedPublicKey: Data(stored.prefix(65)), derived: derivePublicKey(Data(stored.dropFirst(65))))
            })
    }

    /// Both keys, creating whichever this phone does not hold yet.
    ///
    /// The approval key is made first: it is the one that can fail (no enclave
    /// on a simulator), and failing first leaves nothing half made. The whole
    /// sequence holds the keychain's custody lock, so another store value
    /// (each vault session has its own) can't read both groups empty while the
    /// migration is moving a key, and make a second one.
    func loadOrCreate() throws(SecretFault) -> SecretPhoneKeys {
        try AppPrivateKeychain.withCustody { () throws(SecretFault) -> SecretPhoneKeys in
            let approval: any SecretApprovalSigner
            if let stored = try loadApproval() {
                approval = stored
            } else {
                approval = try createApproval()
            }
            let deposit: SecretDepositKey
            if let stored = try SecretDepositKey.load(from: keychain) {
                deposit = stored
            } else {
                deposit = try SecretDepositKey.create(in: keychain)
            }
            return SecretPhoneKeys(deposit: deposit, approval: approval)
        }
    }

    func existingApproval() throws(SecretFault) -> any SecretApprovalSigner {
        try AppPrivateKeychain.withCustody { () throws(SecretFault) -> any SecretApprovalSigner in
            guard let approval = try loadApproval() else { throw .signingKeyUnavailable(.notCreatedYet) }
            return approval
        }
    }

    /// Reads the deposit key alone; a missing key must not start enrollment.
    func existingDeposit() throws(SecretFault) -> SecretDepositKey? {
        try AppPrivateKeychain.withCustody { () throws(SecretFault) -> SecretDepositKey? in
            try SecretDepositKey.load(from: keychain)
        }
    }

    /// The stored approval key, once its stored public half is shown to be
    /// its own. A key the enclave won't open, or whose halves differ, is
    /// reported as corrupt and never replaced.
    private func loadApproval() throws(SecretFault) -> (any SecretApprovalSigner)? {
        guard let stored = try keychain.read(service: Self.approvalService, account: Self.approvalAccount)
        else { return nil }
        let signer = try Self.signer(from: stored, maker: maker)
        guard derivePublicKey(Data(stored.dropFirst(65))) == Data(stored.prefix(65)) else {
            throw .signingKeyUnavailable(.corruptStoredKey)
        }
        return signer
    }

    private func createApproval() throws(SecretFault) -> any SecretApprovalSigner {
        let made = try maker.makeKey()
        let item = made.publicKey + made.keyData
        let status = keychain.addIfAbsent(
            item, service: Self.approvalService, account: Self.approvalAccount)
        switch status {
        case errSecSuccess:
            return maker.signer(keyData: made.keyData, publicKey: made.publicKey)
        case errSecDuplicateItem:
            // Another first use won the race; its key is the key.
            guard let winner = try loadApproval() else { throw .signingKeyUnavailable(.notCreatedYet) }
            return winner
        default:
            throw .signingKeyUnavailable(.keychain(status))
        }
    }

    /// The stored item is the 65-byte public key followed by the key's own
    /// bytes. The public key is kept beside the key so it can be registered
    /// and checked without signing anything.
    static func signer(from stored: Data, maker: any SecretApprovalKeyMaker) throws(SecretFault)
        -> any SecretApprovalSigner
    {
        guard stored.count > 65, stored.first == 0x04,
              (try? P256.Signing.PublicKey(x963Representation: stored.prefix(65))) != nil
        else { throw .signingKeyUnavailable(.corruptStoredKey) }
        return maker.signer(keyData: Data(stored.dropFirst(65)), publicKey: Data(stored.prefix(65)))
    }
}

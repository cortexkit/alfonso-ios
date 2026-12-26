import Foundation
import Security

/// The phone's device-approval action key as the app keeps it: the Secure
/// Enclave's opaque reference to the private key (never the key itself, which
/// can't leave the enclave), its public key, and the key id the account
/// issued when it registered the key.
struct DeviceApprovalStoredActionKey: Codable, Equatable, Sendable {
    /// SubcFed's `dataRepresentation`: a reference that only this phone's
    /// Secure Enclave can use, and only after Face ID or the passcode.
    let keyData: Data
    /// SEC1 uncompressed P-256 public key, 130 lowercase hex digits.
    let publicKeyHex: String
    /// The account-issued key id, set once registration succeeds. Nil means
    /// the key was created but its registration hasn't been confirmed.
    var phoneKeyID: String?
    /// Set when registration was refused with `phone_action_key_conflict`:
    /// the account holds a different action key for this phone. The phone
    /// then never registers another key (the account would refuse it anyway)
    /// and offers successor enrollment instead. Cleared only by deleting the
    /// stored key.
    var accountHoldsAnotherKey: Bool = false

    init(keyData: Data, publicKeyHex: String, phoneKeyID: String? = nil, accountHoldsAnotherKey: Bool = false) {
        self.keyData = keyData
        self.publicKeyHex = publicKeyHex
        self.phoneKeyID = phoneKeyID
        self.accountHoldsAnotherKey = accountHoldsAnotherKey
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        keyData = try container.decode(Data.self, forKey: .keyData)
        publicKeyHex = try container.decode(String.self, forKey: .publicKeyHex)
        phoneKeyID = try container.decodeIfPresent(String.self, forKey: .phoneKeyID)
        accountHoldsAnotherKey = try container.decodeIfPresent(Bool.self, forKey: .accountHoldsAnotherKey) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case keyData = "key_data"
        case publicKeyHex = "p256_pubkey_hex"
        case phoneKeyID = "phone_key_id"
        case accountHoldsAnotherKey = "account_holds_another_key"
    }
}

/// Where the action key's reference is kept. Behind a protocol so tests run
/// without the Keychain.
protocol DeviceApprovalActionKeyStoring: Sendable {
    func load() throws -> DeviceApprovalStoredActionKey?
    func save(_ key: DeviceApprovalStoredActionKey) throws
    func delete() throws
}

enum DeviceApprovalActionKeyStoreError: Error, Equatable {
    case keychain(OSStatus)
    case unreadable
}

/// Keeps the action key's reference in the app-only keychain group
/// (`AppPrivateKeychain`), under a service of its own. Earlier versions kept it
/// in the app's default group beside the phone's Noise identity, where the
/// share extension could read it; `PrivateKeychainMigration` moves that copy.
/// `delete()` removes the reference from both groups, which the phone does
/// after it removes itself, so an old copy can never bring the key back.
///
/// This key is separate from every other key on the phone: it is never the
/// push sealing key, the rendezvous transport key or the vault's secrets key,
/// and nothing else signs with it.
///
/// Stored "when unlocked, this device only": the reference is useless on any
/// other device, and the phone signs approvals only while someone is using it.
struct KeychainDeviceApprovalActionKeyStore: DeviceApprovalActionKeyStoring {
    static let service = "io.cortexkit.alfonso.private.device-approval-action"
    /// The service the record had in the default group, shared then with the
    /// Noise identity and the Ed25519 companion key (`DeviceKeys`).
    static let legacyService = "io.cortexkit.subc.fed"
    static let account = "device-approval-action-p256"

    var keychain: AppPrivateKeychain = .device
    /// The public key of a stored Secure Enclave key, worked out without Face
    /// ID. A legacy record is moved only when its stored public key is this.
    var derivePublicKey: @Sendable (Data) -> Data? = ConfigConsentKeyStore.enclavePublicKey

    static func item(derivePublicKey: @escaping @Sendable (Data) -> Data?) -> PrivateKeychainItem {
        PrivateKeychainItem(
            service: service, legacyService: legacyService, account: account,
            accessibility: .whenUnlocked, check: { check($0, derivePublicKey: derivePublicKey) })
    }

    /// A record that decodes, whose stored public key is the one its key
    /// bytes open to.
    static func check(_ data: Data, derivePublicKey: (Data) -> Data?) -> StoredItemCheck {
        guard let key = try? JSONDecoder().decode(DeviceApprovalStoredActionKey.self, from: data),
              let stored = Hex.data(key.publicKeyHex.lowercased(), length: 130)
        else { return .invalid }
        return AppPrivateKeychain.checkEnclaveRecord(
            storedPublicKey: stored, derived: derivePublicKey(key.keyData))
    }

    private var item: PrivateKeychainItem { Self.item(derivePublicKey: derivePublicKey) }

    func load() throws -> DeviceApprovalStoredActionKey? {
        let data: Data?
        do {
            data = try keychain.load(item)
        } catch let .keychain(status) {
            throw DeviceApprovalActionKeyStoreError.keychain(status)
        } catch {
            throw DeviceApprovalActionKeyStoreError.unreadable
        }
        guard let data else { return nil }
        guard let key = try? JSONDecoder().decode(DeviceApprovalStoredActionKey.self, from: data)
        else { throw DeviceApprovalActionKeyStoreError.unreadable }
        return key
    }

    /// Updates in place first, so there is never a moment with no stored
    /// reference to a key the account may already hold, reads the record
    /// back, then removes any copy left in the default group.
    func save(_ key: DeviceApprovalStoredActionKey) throws {
        let data = try JSONEncoder().encode(key)
        do {
            try keychain.store(data, item)
        } catch let .keychain(status) {
            throw DeviceApprovalActionKeyStoreError.keychain(status)
        } catch {
            throw DeviceApprovalActionKeyStoreError.unreadable
        }
    }

    func delete() throws {
        do {
            try keychain.delete(item)
        } catch let .keychain(status) {
            throw DeviceApprovalActionKeyStoreError.keychain(status)
        } catch {
            throw DeviceApprovalActionKeyStoreError.unreadable
        }
    }
}

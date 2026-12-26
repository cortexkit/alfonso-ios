import Foundation
import Security

/// Where the phone's two agent-secret keys are kept: one keychain item per key,
/// each readable only while this iPhone is unlocked, never synced to iCloud and
/// never restored from a backup onto another device.
///
/// A protocol so a test can hold the keys in memory: the real keychain is shared
/// by every test in the app's process, and a key one test created would be the
/// key the next test found.
protocol SecretKeychain: Sendable {
    /// The stored bytes, or nil when there is no item.
    func read(service: String, account: String) throws(SecretFault) -> Data?
    /// Adds an item unless one exists. Answers `errSecDuplicateItem` when one
    /// does, and never replaces it: a key that already exists is the key.
    func addIfAbsent(_ data: Data, service: String, account: String) -> OSStatus
}

/// The device keychain: both keys in the app-only group (`AppPrivateKeychain`),
/// each `WhenUnlockedThisDeviceOnly` and never marked synchronizable. Copies
/// that earlier versions left in the default group, which the share extension
/// can read, are used only until `PrivateKeychainMigration` has moved them,
/// and only when they check out.
struct DeviceSecretKeychain: SecretKeychain {
    var keychain: AppPrivateKeychain = .device
    /// Checks a stored approval key's public half against its key bytes.
    var derivePublicKey: @Sendable (Data) -> Data? = ConfigConsentKeyStore.enclavePublicKey

    /// The keychain item behind a service and account, or nil for one this
    /// keychain doesn't keep.
    func item(service: String, account: String) -> PrivateKeychainItem? {
        switch (service, account) {
        case (SecretDepositKey.service, SecretDepositKey.account):
            SecretDepositKey.keychainItem
        case (SecretPhoneKeyStore.approvalService, SecretPhoneKeyStore.approvalAccount):
            SecretPhoneKeyStore.approvalItem(derivePublicKey: derivePublicKey)
        default:
            nil
        }
    }

    func read(service: String, account: String) throws(SecretFault) -> Data? {
        guard let item = item(service: service, account: account) else {
            throw .signingKeyUnavailable(.keychain(errSecParam))
        }
        do {
            return try keychain.load(item)
        } catch let .keychain(status) {
            throw .signingKeyUnavailable(.keychain(status))
        } catch {
            throw .signingKeyUnavailable(.corruptStoredKey)
        }
    }

    func addIfAbsent(_ data: Data, service: String, account: String) -> OSStatus {
        // Readable only while unlocked, never migrated to another device, never
        // in an iCloud or computer backup. A copy of either key on another
        // phone would let that phone deposit or approve as this one.
        guard let item = item(service: service, account: account) else { return errSecParam }
        return keychain.addIfAbsent(data, item)
    }
}

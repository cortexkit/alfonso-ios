import CryptoKit
import Foundation
import Security
import SubcFed

/// Loads the device's two enrollment keys.
///
/// The X25519 static key is owned by SubcFed's FedKeychainPrivateKeyStore
/// (created on first load) — the SAME identity that dials the computer and that
/// enrollment registers; there is exactly one X25519 key per install.
///
/// The Ed25519 companion is stored under SubcFed's companion account so the
/// SDK's read path (companionSigningPrivateKey) sees it, but the SDK currently
/// has no create-on-first-load for the companion — only a read. Creation here
/// mirrors the SDK's storage attributes exactly (same service/account,
/// data-protection keychain, AfterFirstUnlockThisDeviceOnly). Flagged upstream
/// as an SDK gap; when SubcFed grows companion creation this shrinks to reads.
enum DeviceKeys {
    private static let service = "io.cortexkit.subc.fed"
    private static let companionAccount = "relay-companion-ed25519"

    static func x25519PrivateKey(
        in keychain: AppKeychain = AppStores.current.keychain
    ) async throws -> Curve25519.KeyAgreement.PrivateKey {
        let store = keychain.phoneKeys()
        return try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: await store.staticPrivateKey())
    }

    static func ed25519PrivateKey(in keychain: AppKeychain = AppStores.current.keychain) async throws -> Curve25519.Signing.PrivateKey {
        let store = keychain.phoneKeys()
        if let existing = try await store.companionSigningPrivateKey() {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: existing)
        }
        // First load: create with the same add-if-absent discipline as the
        // SDK's X25519 path — on a duplicate (a concurrent creator won), the
        // persisted winner is authoritative.
        let generated = Curve25519.Signing.PrivateKey()
        let added = try addIfAbsent(generated.rawRepresentation, calls: keychain.calls)
        if added { return generated }
        guard let winner = try await store.companionSigningPrivateKey() else {
            throw EnrollmentError.server("Keychain unavailable for companion key")
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: winner)
    }

    /// Only the key bytes change: readers of the item never see a deletion gap.
    static func replaceCompanionKey(
        service: String = DeviceKeys.service, calls: any KeychainCalls = AppStores.current.keychain.calls
    ) throws {
        let replacement = Curve25519.Signing.PrivateKey().rawRepresentation
        var query = companionQuery(service: service)
        var found = calls.copyGroup(query)
        if found.status == errSecItemNotFound {
            if try addIfAbsent(replacement, service: service, calls: calls) { return }
            // A concurrent first load created it. Replace the persisted item.
            found = calls.copyGroup(query)
        }
        guard found.status == errSecSuccess, let group = found.group else { throw FedFailure.storeUnavailable }
        query[kSecAttrAccessGroup as String] = group
        let changes = [kSecValueData as String: replacement]
        guard calls.update(query, changes) == errSecSuccess else {
            throw FedFailure.storeUnavailable
        }
    }

    private static func companionQuery(service: String) -> [String: Any] {
        query(companionAccount, service: service)
    }

    private static func query(_ account: String, service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    /// Whether the keychain says for certain that this phone has neither of the
    /// keys its computers and its account know it by. A keychain that can't be
    /// read, as before the first unlock, doesn't say so.
    static func areMissing(in keychain: any KeychainCalls) -> Bool {
        [ContainedPhoneKeyStore.noiseAccount, companionAccount].allSatisfy {
            keychain.copyData(query($0, service: service)).status == errSecItemNotFound
        }
    }

    private static func addIfAbsent(
        _ data: Data, service: String = DeviceKeys.service, calls: any KeychainCalls
    ) throws -> Bool {
        var query = companionQuery(service: service)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = calls.add(query)
        if status == errSecDuplicateItem { return false }
        guard status == errSecSuccess else {
            throw EnrollmentError.server("Keychain add failed (\(status))")
        }
        return true
    }
}

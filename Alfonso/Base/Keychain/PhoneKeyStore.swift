import CryptoKit
import Foundation
import Security
import SubcFed

/// The phone's identity towards its computers: the Noise key that dials them
/// and the companion key that signs for it.
package protocol PhoneKeyStore: FedPrivateKeyStore {
    /// The Noise key's public half, or nil when the phone has none yet. Never
    /// makes one, unlike `staticPublicKey()`.
    func existingNoisePublicKey() async throws -> Data?
}

extension FedKeychainPrivateKeyStore: PhoneKeyStore {}

/// The keychain of one store container. A plain value: a client that keeps it
/// goes on using that keychain without keeping the container's stores.
package struct AppKeychain: Sendable {
    /// Every call to the keychain goes through these.
    package let calls: any KeychainCalls
    private let makePhoneKeys: @Sendable () -> any PhoneKeyStore

    /// The device's keychain.
    package static let device = AppKeychain(calls: SystemKeychainCalls(), makePhoneKeys: { FedKeychainPrivateKeyStore() })

    package static func inMemory() -> AppKeychain {
        let calls = MemoryKeychain()
        return AppKeychain(calls: calls, makePhoneKeys: { ContainedPhoneKeyStore(calls: calls) })
    }

    /// The phone's identity towards its computers. A new value each time, as
    /// SubcFed's store remembers whether its key was there before it.
    package func phoneKeys() -> any PhoneKeyStore { makePhoneKeys() }

    /// The items only the app may read.
    package var privateItems: AppPrivateKeychain { AppPrivateKeychain(calls: calls) }

    package var pushSealingKey: PushSealingKey { .installed.using(calls) }
}

/// The same identity over a `KeychainCalls`, for a store container that
/// doesn't use the device's keychain: SubcFed's own store always does. Items
/// have the names SubcFed gives them, so `DeviceKeys` finds the companion key.
package struct ContainedPhoneKeyStore: PhoneKeyStore {
    private static let names = FedKeychainPrivateKeyStore()
    /// The name of the item with the key that the phone's computers know it by.
    package static var noiseAccount: String { names.noiseAccount }
    package let calls: any KeychainCalls

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.names.service,
         kSecAttrAccount as String: account, kSecUseDataProtectionKeychain as String: true]
    }

    private func read(_ account: String) throws -> Data? {
        let (status, data) = calls.copyData(query(account))
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else { throw FedFailure.storeUnavailable }
        return data
    }

    package func staticPrivateKey() async throws -> Data {
        if let stored = try read(Self.names.noiseAccount) { return stored }
        let made = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        var item = query(Self.names.noiseAccount)
        item[kSecValueData as String] = made
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = calls.add(item)
        if status == errSecSuccess { return made }
        // Somebody else made it in between. Theirs is the phone's key.
        guard status == errSecDuplicateItem, let winner = try read(Self.names.noiseAccount) else {
            throw FedFailure.storeUnavailable
        }
        return winner
    }

    package func staticPublicKey() async throws -> Data {
        try Self.publicKey(await staticPrivateKey())
    }

    package func existingNoisePublicKey() async throws -> Data? {
        try read(Self.names.noiseAccount).map(Self.publicKey)
    }

    package func companionSigningPrivateKey() async throws -> Data? {
        try Self.names.companionAccount.flatMap(read)
    }

    private static func publicKey(_ privateKey: Data) throws -> Data {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey).publicKey.rawRepresentation
    }

    package init(calls: any KeychainCalls) {
        self.calls = calls
    }
}

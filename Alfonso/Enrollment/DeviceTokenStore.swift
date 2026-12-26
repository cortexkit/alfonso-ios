import Foundation
import Security

/// Typed, token-free custody failures. Statuses are numeric OSStatus codes
/// only — never token material, never query contents.
enum DeviceTokenStoreError: LocalizedError, Equatable {
    case writeFailed(OSStatus)
    case readbackFailed

    var errorDescription: String? {
        switch self {
        case let .writeFailed(status):
            return "device token could not be stored (Keychain status \(status))"
        case .readbackFailed:
            return "device token store read back a different value"
        }
    }
}

/// Raw Keychain operations behind the token store. Injected so tests can
/// drive every status path without the real Keychain; production uses the
/// Security framework. A write never deletes first. Sign-out is the only
/// operation that deliberately removes a stored device token.
protocol TokenKeychainBacking: Sendable {
    func update(_ data: Data) -> OSStatus
    func add(_ data: Data) -> OSStatus
    func read() -> Data?
    func delete() throws
    /// Called once a write has been read back intact. The production backing
    /// removes any copy an earlier version left in the default keychain group.
    func afterVerifiedWrite()
}

extension TokenKeychainBacking {
    func afterVerifiedWrite() {}
    func delete() throws { throw DeviceTokenStoreError.writeFailed(errSecUnimplemented) }
}

/// Custody for the rdv device bearer token (≤90-day credential returned by
/// enrollment). ThisDeviceOnly by requirement: the token authenticates THIS
/// device's enrollment and must never sync to another device via iCloud
/// Keychain. The raw token goes straight from the enroll reply into the
/// Keychain and is never logged or included in diagnostics.
struct DeviceTokenStore: Sendable {
    // Enrollment and renewal share custody even when they use different store
    // instances. Hold this lock through comparison, write and read-back.
    private static let custodyLock = NSLock()
    private let backing: any TokenKeychainBacking
    private let deletionGate: AccountDeletionGate?

    init() { self.init(in: .current) }

    /// Bound to one container's keychain and deletion gate. Code that keeps a
    /// store while a request is under way stores the reply where it began.
    init(in stores: AppStores) {
        backing = SecurityFrameworkTokenBacking(keychain: stores.keychain.privateItems)
        deletionGate = stores.accountDeletionGate
    }

    init(backing: any TokenKeychainBacking) {
        self.backing = backing
        deletionGate = nil
    }

    /// Persists the bearer, proving custody before reporting success:
    /// update-in-place first (no delete-first window in which the only
    /// current bearer could be lost), add only when no item exists, then a
    /// read-back byte-compare. Anything but full success throws — callers
    /// must never claim enrollment on an unproven write.
    func store(_ token: String) throws {
        try Self.custodyLock.withLock { try write(token) }
    }

    /// A changed bearer belongs to a newer enrollment and must be left intact.
    @discardableResult
    func replace(expected: String, with token: String) throws -> Bool {
        try Self.custodyLock.withLock {
            guard read() == expected else { return false }
            try write(token)
            return true
        }
    }

    private func write(_ token: String) throws {
        let data = Data(token.utf8)
        var status = backing.update(data)
        if status == errSecItemNotFound {
            status = backing.add(data)
        }
        guard status == errSecSuccess else {
            throw DeviceTokenStoreError.writeFailed(status)
        }
        guard backing.read() == data else {
            throw DeviceTokenStoreError.readbackFailed
        }
        backing.afterVerifiedWrite()
    }

    func load() -> String? {
        Self.custodyLock.withLock {
            guard let token = read(), deletionGate?.allowsCredential(accountID: AccountClient.accountULID(fromDeviceToken: token)) != false
            else { return nil }
            return token
        }
    }

    func forgetDeletedAccount() throws {
        try Self.custodyLock.withLock {
            try backing.delete()
            guard backing.read() == nil else { throw DeviceTokenStoreError.readbackFailed }
        }
    }

    private func read() -> String? {
        backing.read().flatMap { String(data: $0, encoding: .utf8) }
    }
}

/// Production backing: the app-only keychain group (`AppPrivateKeychain`),
/// `AfterFirstUnlockThisDeviceOnly` so a background wake on a locked phone can
/// still read the bearer. Earlier versions kept the token in the default
/// group, where the share extension could read it; a copy there is used only
/// until `PrivateKeychainMigration` has moved it, and is removed after the
/// next verified write.
struct SecurityFrameworkTokenBacking: TokenKeychainBacking {
    static let item = PrivateKeychainItem(
        service: AppPrivateKeychain.bearerService, legacyService: AppPrivateKeychain.legacyBearerService,
        account: "rdv-device-token", accessibility: .afterFirstUnlock, check: AppPrivateKeychain.checkText)

    var keychain: AppPrivateKeychain = .device

    func update(_ data: Data) -> OSStatus {
        keychain.update(data, Self.item)
    }

    func add(_ data: Data) -> OSStatus {
        keychain.addIfAbsent(data, Self.item)
    }

    func read() -> Data? {
        try? keychain.load(Self.item)
    }

    func delete() throws { try keychain.delete(Self.item) }

    func afterVerifiedWrite() {
        try? keychain.removeLegacyCopy(Self.item)
    }
}

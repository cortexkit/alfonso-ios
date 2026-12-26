import Foundation
import Security

/// Keeps the enrollment state in one generic password item in the data
/// protection Keychain: readable from the first unlock after a start, never
/// synchronized or migrated to another device. A release also uploads while
/// the screen is locked, which "when unlocked" would refuse. Explicitly naming the uploader’s
/// group distinguishes missing entitlements from a genuinely absent item.
///
/// Signing prerequisite: macOS gives a command-line tool the data protection
/// Keychain only when it is signed with a keychain access group entitlement
/// (an application identifier, which needs a provisioning profile). Without
/// it every call fails with `errSecMissingEntitlement`, reported as
/// `EnrollmentStoreError.missingEntitlement`. There is deliberately no
/// fallback to the legacy file keychain, which ignores the accessibility
/// setting.
///
/// The item is created once with `SecItemAdd` and afterwards replaced in
/// place with `SecItemUpdate`, which is atomic. It is never deleted.
public struct KeychainEnrollmentStore: EnrollmentStateStore {
    static let service = "org.cortexkit.alfonso-ios-release.enrollment"
    static let account = UploaderEnrollmentIdentity.consumer

    /// The Security calls the store makes, replaceable in tests so they never
    /// touch a real Keychain. There is no delete call.
    struct Calls: Sendable {
        var copyMatching: @Sendable (CFDictionary) -> (OSStatus, CFTypeRef?)
        var add: @Sendable (CFDictionary) -> OSStatus
        var update: @Sendable (CFDictionary, CFDictionary) -> OSStatus

        static let system = Calls(
            copyMatching: { query in
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query, &result)
                return (status, result)
            },
            add: { SecItemAdd($0, nil) },
            update: { SecItemUpdate($0, $1) }
        )
    }

    private let calls: Calls

    public init() {
        self.calls = .system
    }

    init(calls: Calls) {
        self.calls = calls
    }

    /// Matches only this helper's item, and only in its expected protection
    /// class: an item with the same name but another accessibility is not
    /// read, and creating over it fails as a duplicate.
    static var itemQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: "5R5846NBPW.io.cortexkit.alfonso.release-uploader",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
    }

    static var loadQuery: [String: Any] {
        var query = itemQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return query
    }

    static func addAttributes(_ state: Data) -> [String: Any] {
        var attributes = itemQuery
        attributes[kSecValueData as String] = state
        return attributes
    }

    static func updateAttributes(_ state: Data) -> [String: Any] {
        [kSecValueData as String: state]
    }

    public func load() throws -> Data? {
        let (status, result) = calls.copyMatching(Self.loadQuery as CFDictionary)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw EnrollmentStoreError.unavailable }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw Self.error(for: status)
        }
    }

    public func create(_ state: Data) throws {
        let status = calls.add(Self.addAttributes(state) as CFDictionary)
        guard status == errSecSuccess else { throw Self.error(for: status) }
    }

    public func replace(_ state: Data) throws {
        let status = calls.update(Self.itemQuery as CFDictionary, Self.updateAttributes(state) as CFDictionary)
        guard status == errSecSuccess else { throw Self.error(for: status) }
    }

    private static func error(for status: OSStatus) -> EnrollmentStoreError {
        switch status {
        case errSecMissingEntitlement: .missingEntitlement
        case errSecInteractionNotAllowed: .locked
        default: .unavailable
        }
    }
}

import Foundation
import Security

/// A keychain that is only in memory. It matches items as the device's does:
/// a query without a group finds an item in any group, and an item with the
/// same service and account is a duplicate whatever its group.
package final class MemoryKeychain: KeychainCalls, @unchecked Sendable {
    private struct Name: Hashable {
        let service: String
        let account: String
    }

    private struct Item {
        let group: String
        var data: Data
    }

    // Guarded by `lock`, which is what makes the class safe to share.
    private let lock = NSLock()
    private var items: [Name: Item] = [:]

    /// The group iOS gives an item that names none.
    private static let defaultGroup = AppPrivateKeychain.legacyGroup

    private func names(_ query: [String: Any]) -> [Name] {
        let service = query[kSecAttrService as String] as? String
        let account = query[kSecAttrAccount as String] as? String
        let group = query[kSecAttrAccessGroup as String] as? String
        return items.filter { name, item in
            (service == nil || service == name.service) && (account == nil || account == name.account)
                && (group == nil || group == item.group)
        }.map(\.key).sorted { ($0.service, $0.account) < ($1.service, $1.account) }
    }

    package func copyData(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        lock.withLock {
            guard let name = names(query).first, let item = items[name] else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, item.data)
        }
    }

    package func copyAccounts(_ query: [String: Any]) -> (status: OSStatus, accounts: [String]) {
        lock.withLock {
            let found = names(query)
            return found.isEmpty ? (errSecItemNotFound, []) : (errSecSuccess, found.map(\.account))
        }
    }

    package func copyGroup(_ query: [String: Any]) -> (status: OSStatus, group: String?) {
        lock.withLock {
            guard let name = names(query).first, let item = items[name] else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, item.group)
        }
    }

    package func add(_ attributes: [String: Any]) -> OSStatus {
        guard let service = attributes[kSecAttrService as String] as? String,
              let account = attributes[kSecAttrAccount as String] as? String,
              let data = attributes[kSecValueData as String] as? Data
        else { return errSecParam }
        return lock.withLock {
            let name = Name(service: service, account: account)
            guard items[name] == nil else { return errSecDuplicateItem }
            items[name] = Item(group: attributes[kSecAttrAccessGroup as String] as? String ?? Self.defaultGroup, data: data)
            return errSecSuccess
        }
    }

    package func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        lock.withLock {
            let found = names(query)
            guard !found.isEmpty else { return errSecItemNotFound }
            if let data = changes[kSecValueData as String] as? Data {
                for name in found { items[name]?.data = data }
            }
            return errSecSuccess
        }
    }

    package func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            let found = names(query)
            guard !found.isEmpty else { return errSecItemNotFound }
            for name in found { items[name] = nil }
            return errSecSuccess
        }
    }

    package init() {}
}

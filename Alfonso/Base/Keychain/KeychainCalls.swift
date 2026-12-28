import Foundation
import Security

/// A test backend can reproduce Security's item matching: omitting the group
/// matches across groups on reads and deletes, and duplicate detection does
/// not distinguish items of the same class, service and account by group.
package protocol KeychainCalls: Sendable {
    /// One item's data, or `errSecItemNotFound`.
    func copyData(_ query: [String: Any]) -> (status: OSStatus, data: Data?)
    /// For callers that distinguish a successful non-Data result from a keychain error.
    func copyDataPreservingStatus(_ query: [String: Any]) -> (status: OSStatus, data: Data?)
    /// The account of every matching item, or `errSecItemNotFound`.
    func copyAccounts(_ query: [String: Any]) -> (status: OSStatus, accounts: [String])
    /// The access group of one item, or `errSecItemNotFound`.
    func copyGroup(_ query: [String: Any]) -> (status: OSStatus, group: String?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

extension KeychainCalls {
    package func copyDataPreservingStatus(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        copyData(query)
    }

    package func copyGroup(_ query: [String: Any]) -> (status: OSStatus, group: String?) {
        (errSecUnimplemented, nil)
    }
}

/// The real keychain. The caller chooses the access group; these functions
/// only specify what to return.
package struct SystemKeychainCalls: KeychainCalls {
    package func copyData(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        let result = copyDataPreservingStatus(query)
        if result.status == errSecSuccess, result.data == nil { return (errSecDecode, nil) }
        return result
    }

    package func copyDataPreservingStatus(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return (status, nil) }
        return (status, item as? Data)
    }

    package func copyAccounts(_ query: [String: Any]) -> (status: OSStatus, accounts: [String]) {
        var query = query
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        guard status == errSecSuccess else { return (status, []) }
        guard let rows = items as? [[String: Any]] else { return (errSecDecode, []) }
        return (status, rows.compactMap { $0[kSecAttrAccount as String] as? String })
    }

    package func copyGroup(_ query: [String: Any]) -> (status: OSStatus, group: String?) {
        var query = query
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return (status, nil) }
        return (status, (item as? [String: Any])?[kSecAttrAccessGroup as String] as? String)
    }

    package func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    package func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, changes as CFDictionary)
    }

    package func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }

    package init() {}
}

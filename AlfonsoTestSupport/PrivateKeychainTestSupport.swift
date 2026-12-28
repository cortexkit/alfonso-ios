import CryptoKit
import Foundation
import Security
@testable import Alfonso

extension SecretPhoneKeyStore {
    /// A store over software approval keys, whose public halves are worked
    /// out from their seeds the way the enclave's are from their bytes.
    init(keychain: any SecretKeychain, maker: any SecretApprovalKeyMaker) {
        self.init(keychain: keychain, maker: maker, derivePublicKey: softwarePublicKey)
    }
}

/// The public key of a software approval key's seed, or nil when the bytes
/// aren't a seed. Stands in for `ConfigConsentKeyStore.enclavePublicKey`.
let softwarePublicKey: @Sendable (Data) -> Data? = { try? SecretSoftwareSigner(seed: $0).publicKeyX963() }

/// A keychain in memory that answers the way the real one does:
/// - a read, update or delete that names no access group matches every group;
/// - an add that names no group lands in the default group;
/// - two items with the same class, service and account collide on add,
///   whatever their groups.
///
/// Every call is logged with the group it named, so a test can prove which
/// group a store touched and that it always named one. A test can make one
/// call fail with a status, or stop the keychain after a number of changes to
/// stand for the app being killed there: from then on nothing changes and
/// every call fails, until `relaunch()`.
final class FakeKeychain: KeychainCalls, @unchecked Sendable {
    struct Key: Hashable, Sendable {
        let group: String
        let service: String
        let account: String
    }

    struct Entry: Equatable, Sendable {
        var data: Data
        var accessible: String?
    }

    enum Operation: String, Sendable { case read, list, add, update, delete }

    struct Call: Equatable, Sendable {
        let operation: Operation
        /// The group the query named, or nil when it named none.
        let group: String?
        let service: String?
        let account: String?
    }

    static let defaultGroup = AppPrivateKeychain.legacyGroup
    /// The status every call answers once the keychain has stopped.
    static let stopped: OSStatus = errSecNotAvailable

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]
    private var calls: [Call] = []
    private var changesLeft: Int?
    private var refused = false
    private var failures: [@Sendable (Call) -> OSStatus?] = []

    init() {}

    // MARK: - Test controls

    var items: [Key: Entry] { lock.withLock { entries } }
    var log: [Call] { lock.withLock { calls } }

    func clearLog() { lock.withLock { calls.removeAll() } }

    /// Puts an item straight into a group, as an earlier version or another
    /// process would have.
    func plant(_ data: Data, group: String = defaultGroup, service: String, account: String,
               accessible: CFString = kSecAttrAccessibleWhenUnlockedThisDeviceOnly) {
        lock.withLock {
            entries[Key(group: group, service: service, account: account)] =
                Entry(data: data, accessible: accessible as String)
        }
    }

    func data(group: String, service: String, account: String) -> Data? {
        lock.withLock { entries[Key(group: group, service: service, account: account)]?.data }
    }

    /// Lets `count` more changes through, then stops.
    func stop(afterChanges count: Int) { lock.withLock { changesLeft = count } }

    /// The app is started again: the keychain answers normally.
    func relaunch() { lock.withLock { changesLeft = nil } }

    /// True once the keychain has refused a call because it had stopped.
    var hasStopped: Bool { lock.withLock { refused } }

    /// Answers `status` for each call `matching` picks, instead of acting.
    func fail(_ matching: @escaping @Sendable (Call) -> OSStatus?) {
        lock.withLock { failures.append(matching) }
    }

    func clearFailures() { lock.withLock { failures.removeAll() } }

    // MARK: - KeychainCalls

    func copyData(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        lock.withLock {
            if let status = begin(.read, query) { return (status, nil) }
            guard let key = matches(query).first else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, entries[key]?.data)
        }
    }

    func copyAccounts(_ query: [String: Any]) -> (status: OSStatus, accounts: [String]) {
        lock.withLock {
            if let status = begin(.list, query) { return (status, []) }
            let found = matches(query)
            guard !found.isEmpty else { return (errSecItemNotFound, []) }
            return (errSecSuccess, found.map(\.account))
        }
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            if let status = begin(.add, attributes) { return status }
            guard let service = attributes[kSecAttrService as String] as? String,
                  let account = attributes[kSecAttrAccount as String] as? String,
                  let data = attributes[kSecValueData as String] as? Data
            else { return errSecParam }
            let group = attributes[kSecAttrAccessGroup as String] as? String ?? Self.defaultGroup
            if entries.keys.contains(where: { $0.service == service && $0.account == account }) {
                return errSecDuplicateItem
            }
            entries[Key(group: group, service: service, account: account)] =
                Entry(data: data, accessible: attributes[kSecAttrAccessible as String] as? String)
            changed()
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        lock.withLock {
            if let status = begin(.update, query) { return status }
            let found = matches(query)
            guard !found.isEmpty else { return errSecItemNotFound }
            for key in found {
                if let data = changes[kSecValueData as String] as? Data { entries[key]?.data = data }
                if let accessible = changes[kSecAttrAccessible as String] as? String {
                    entries[key]?.accessible = accessible
                }
            }
            changed()
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            if let status = begin(.delete, query) { return status }
            let found = matches(query)
            guard !found.isEmpty else { return errSecItemNotFound }
            for key in found { entries[key] = nil }
            changed()
            return errSecSuccess
        }
    }

    // MARK: - Matching

    /// Logs the call, and answers a status instead of acting when the
    /// keychain has stopped or a failure was set for it.
    private func begin(_ operation: Operation, _ query: [String: Any]) -> OSStatus? {
        let call = Call(
            operation: operation, group: query[kSecAttrAccessGroup as String] as? String,
            service: query[kSecAttrService as String] as? String,
            account: query[kSecAttrAccount as String] as? String)
        calls.append(call)
        if changesLeft == 0 {
            refused = true
            return Self.stopped
        }
        for failure in failures {
            if let status = failure(call) { return status }
        }
        return nil
    }

    private func changed() {
        if let left = changesLeft { changesLeft = left - 1 }
    }

    /// Items a query matches, in a stable order. A missing group, service or
    /// account matches any.
    private func matches(_ query: [String: Any]) -> [Key] {
        let group = query[kSecAttrAccessGroup as String] as? String
        let service = query[kSecAttrService as String] as? String
        let account = query[kSecAttrAccount as String] as? String
        return entries.keys.filter { key in
            (group == nil || key.group == group) && (service == nil || key.service == service)
                && (account == nil || key.account == account)
        }.sorted { ($0.group, $0.service, $0.account) < ($1.group, $1.service, $1.account) }
    }
}

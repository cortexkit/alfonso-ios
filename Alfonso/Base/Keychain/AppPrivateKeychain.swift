import CryptoKit
import Foundation
import Security

/// How soon after a restart a keychain item can be read. Each moved item keeps
/// the class it had in the default group.
package enum PrivateKeychainAccessibility: Sendable {
    /// `WhenUnlockedThisDeviceOnly`: keys the phone uses only while someone is
    /// using it.
    case whenUnlocked
    /// `AfterFirstUnlockThisDeviceOnly`: bearers and references a background
    /// wake needs while the phone is locked.
    case afterFirstUnlock

    package var attribute: CFString {
        switch self {
        case .whenUnlocked: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        case .afterFirstUnlock: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
    }
}

/// What stored bytes are, judged without asking for Face ID.
package enum StoredItemCheck: Sendable, Equatable {
    /// Well formed, and for a Secure Enclave record its stored public key is
    /// the key's own.
    case valid
    /// Can never be used as stored: bytes that don't parse, or a Secure
    /// Enclave record whose stored public key belongs to some other key.
    case invalid
    /// Can't be judged right now, for example a Secure Enclave key the enclave
    /// wouldn't open. Treated as "try again later", never as invalid.
    case unverifiable
}

/// One item kept in the app-only group, and where it lived before.
package struct PrivateKeychainItem: Sendable {
    /// The item's service in `AppPrivateKeychain.group`. Never the legacy
    /// service: the keychain judges a duplicate on class, service and account
    /// whatever the group, so reusing the legacy name would make adding the
    /// moved copy collide with the item it replaces.
    package let service: String
    /// The service the item had in the default group.
    package let legacyService: String
    package let account: String
    package let accessibility: PrivateKeychainAccessibility
    /// Decides whether stored bytes may be used. A legacy item is adopted only
    /// when this answers `.valid`.
    package let check: @Sendable (Data) -> StoredItemCheck

    package init(service: String, legacyService: String, account: String, accessibility: PrivateKeychainAccessibility, check: @escaping @Sendable (Data) -> StoredItemCheck) {
        self.service = service
        self.legacyService = legacyService
        self.account = account
        self.accessibility = accessibility
        self.check = check
    }
}

/// Items that share a service and differ by account, such as one App Attest
/// key id per paired computer. The migration finds each legacy account.
package struct PrivateKeychainFamily: Sendable {
    package let service: String
    package let legacyService: String
    package let accessibility: PrivateKeychainAccessibility
    package let check: @Sendable (Data) -> StoredItemCheck

    package func item(account: String) -> PrivateKeychainItem {
        PrivateKeychainItem(
            service: service, legacyService: legacyService, account: account,
            accessibility: accessibility, check: check)
    }

    package init(service: String, legacyService: String, accessibility: PrivateKeychainAccessibility, check: @escaping @Sendable (Data) -> StoredItemCheck) {
        self.service = service
        self.legacyService = legacyService
        self.accessibility = accessibility
        self.check = check
    }
}

package enum PrivateKeychainFailure: Error, Equatable {
    /// The keychain refused, with its status. A locked phone answers
    /// `errSecInteractionNotAllowed`, which never means "no item".
    case keychain(OSStatus)
    /// The private group holds nothing, and the default group holds an item
    /// that isn't proven valid and hasn't been quarantined yet. A store
    /// reports this as its corrupt-item error and never makes a new key over
    /// it.
    case unadoptedLegacyItem
    /// A write reported success but reading it back gave other bytes.
    case readbackMismatch
}

/// The keychain group only the app can read, and every read and write of the
/// items that must stay out of the extensions' reach.
///
/// The app's default group (`legacyGroup`) is also claimed by the share
/// extension, which parses content other apps hand it and is the phone's most
/// exposed process. It needs only the phone's Noise key from that group. The
/// device-approval action key, the vault's deposit and approval keys, the
/// device and enrollment bearer tokens and the App Attest key ids live here
/// instead, in the group the settings-consent key already used, which only the
/// app's entitlements list (`project.yml`). The group's name still ends in
/// `.consent` because renaming it would need another migration for that key.
///
/// Every query names its group: a read, update or delete without one matches
/// every group the app holds, so a delete meant for an old copy would remove
/// the new one too.
///
/// Items written by earlier versions sit in the default group. `PrivateKeychainMigration`
/// moves them once, at launch, and then writes a completion marker here.
/// Until the marker exists, a read that finds nothing usable here may use the
/// default group's copy once it checks out. After it, the default group is
/// never read for these items, so an item planted there later is never used.
package struct AppPrivateKeychain: Sendable {
    /// Listed in the app's entitlements only, never an extension's.
    package static let group = "5R5846NBPW.io.cortexkit.alfonso.consent"
    /// The app's default group, shared with the share extension.
    package static let legacyGroup = "5R5846NBPW.io.cortexkit.alfonso"

    /// The marker the migration writes once the default group holds none of
    /// the moved items.
    package static let markerService = "io.cortexkit.alfonso.private.migration"
    package static let markerAccount = "default-group-items-moved-v1"

    /// Where a legacy item that fails its check is kept, so its bytes stay
    /// recoverable but out of the extensions' reach. No store reads it.
    package static let quarantineService = "io.cortexkit.alfonso.private.quarantine"

    /// One lock for the whole process, held through every
    /// read-check-write-delete sequence. Separate store values (one vault
    /// session per computer, for example) would otherwise interleave: one could
    /// find nothing in either group while another was halfway through moving
    /// the item, and make a new key. Recursive, so a store can hold it across
    /// several of the calls below.
    private static let custodyLock = NSRecursiveLock()

    package static func withCustody<T, E: Error>(_ body: () throws(E) -> T) throws(E) -> T {
        custodyLock.lock()
        defer { custodyLock.unlock() }
        return try body()
    }

    /// The app's keychain.
    package static var device: AppPrivateKeychain { AppStores.current.keychain.privateItems }

    package let calls: any KeychainCalls

    /// The query every keychain call here starts from. The group is required,
    /// so no call can leave it out.
    package static func query(service: String, account: String?, group: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: group,
            kSecUseDataProtectionKeychain as String: true,
            // Explicit, so a later default can't move an item to iCloud.
            kSecAttrSynchronizable as String: false,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }

    package static func privateQuery(_ item: PrivateKeychainItem) -> [String: Any] {
        query(service: item.service, account: item.account, group: group)
    }

    package static func legacyQuery(_ item: PrivateKeychainItem) -> [String: Any] {
        query(service: item.legacyService, account: item.account, group: legacyGroup)
    }

    package static var markerQuery: [String: Any] {
        query(service: markerService, account: markerAccount, group: group)
    }

    // MARK: - Reads

    /// Whether the migration has finished. Unknown (a keychain error) throws.
    package func isMigrated() throws(PrivateKeychainFailure) -> Bool {
        try Self.withCustody { () throws(PrivateKeychainFailure) -> Bool in
            try read(Self.markerQuery) != nil
        }
    }

    /// The item's bytes, or nil when the phone holds none.
    ///
    /// The private copy is used when it checks out. Before the migration has
    /// finished, a missing or failing private copy gives way to a legacy copy
    /// that checks out. Otherwise the private bytes are returned as they are,
    /// for the store to report as corrupt. A legacy item that doesn't check out
    /// and has no private copy beside it throws, so no store mistakes it for
    /// "no item" and makes a new key.
    package func load(_ item: PrivateKeychainItem) throws(PrivateKeychainFailure) -> Data? {
        try Self.withCustody { () throws(PrivateKeychainFailure) -> Data? in
            let stored = try read(Self.privateQuery(item))
            if let stored, item.check(stored) == .valid { return stored }
            if try isMigrated() { return stored }
            guard let legacy = try read(Self.legacyQuery(item)) else { return stored }
            if item.check(legacy) == .valid { return legacy }
            if let stored { return stored }
            throw .unadoptedLegacyItem
        }
    }

    private func read(_ query: [String: Any]) throws(PrivateKeychainFailure) -> Data? {
        let (status, data) = calls.copyData(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else { throw .keychain(status) }
        return data
    }

    // MARK: - Writes

    /// Adds the private item unless one exists, answering
    /// `errSecDuplicateItem` and leaving it alone when one does.
    package func addIfAbsent(_ data: Data, _ item: PrivateKeychainItem) -> OSStatus {
        Self.withCustody { add(data, to: Self.privateQuery(item), item.accessibility) }
    }

    /// Replaces the private item's bytes in place. `errSecItemNotFound` when
    /// there is none.
    package func update(_ data: Data, _ item: PrivateKeychainItem) -> OSStatus {
        Self.withCustody {
            calls.update(Self.privateQuery(item), [
                kSecValueData as String: data,
                kSecAttrAccessible as String: item.accessibility.attribute,
            ])
        }
    }

    /// Writes the private item, updating in place first so there is never a
    /// moment with no stored copy, reads it back, and then removes any legacy
    /// copy so a later delete can't leave one behind. A legacy copy that
    /// can't be removed now is left for the migration: the private copy
    /// already wins every read.
    package func store(_ data: Data, _ item: PrivateKeychainItem) throws(PrivateKeychainFailure) {
        try Self.withCustody { () throws(PrivateKeychainFailure) in
            var status = update(data, item)
            if status == errSecItemNotFound { status = addIfAbsent(data, item) }
            guard status == errSecSuccess else { throw .keychain(status) }
            guard try read(Self.privateQuery(item)) == data else { throw .readbackMismatch }
            try? removeLegacyCopy(item)
        }
    }

    /// Removes the legacy copy, until the default group reports none. Does
    /// nothing once the migration has finished, since the default group is no
    /// longer read for this item.
    package func removeLegacyCopy(_ item: PrivateKeychainItem) throws(PrivateKeychainFailure) {
        try Self.withCustody { () throws(PrivateKeychainFailure) in
            if try isMigrated() { return }
            try deleteLegacy(item)
        }
    }

    /// Deletes the item from both groups: the legacy copy first, so that if
    /// that fails the private copy is still there, and a later read can't
    /// bring back a key this phone meant to remove. Once the migration has
    /// finished only the private group is touched. When the marker can't be
    /// read, both groups are cleared.
    package func delete(_ item: PrivateKeychainItem) throws(PrivateKeychainFailure) {
        try Self.withCustody { () throws(PrivateKeychainFailure) in
            let migrated = (try? isMigrated()) ?? false
            if !migrated {
                let legacy = calls.delete(Self.legacyQuery(item))
                guard legacy == errSecSuccess || legacy == errSecItemNotFound else { throw .keychain(legacy) }
            }
            let status = calls.delete(Self.privateQuery(item))
            guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status) }
        }
    }

    /// Deletes the legacy copy and confirms the default group no longer has it.
    fileprivate func deleteLegacy(_ item: PrivateKeychainItem) throws(PrivateKeychainFailure) {
        let status = calls.delete(Self.legacyQuery(item))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status) }
        // A delete that reported success but left the item behind is a
        // failure: the caller must not go on as if the default group were clear.
        guard try read(Self.legacyQuery(item)) == nil else { throw .keychain(errSecDuplicateItem) }
    }

    fileprivate func add(
        _ data: Data, to query: [String: Any], _ accessibility: PrivateKeychainAccessibility
    ) -> OSStatus {
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = accessibility.attribute
        return calls.add(attributes)
    }

    fileprivate func readForMigration(_ query: [String: Any]) throws(PrivateKeychainFailure) -> Data? {
        try read(query)
    }

    package init(calls: any KeychainCalls) {
        self.calls = calls
    }
}

// MARK: - Checks shared by the stores

extension AppPrivateKeychain {
    /// The service the device and enrollment bearer tokens move to.
    package static let bearerService = "io.cortexkit.alfonso.private.bearer"
    /// The service both bearer tokens used in the default group.
    package static let legacyBearerService = "io.cortexkit.alfonso"

    /// A bearer token or key id: non-empty UTF-8 text.
    package static func checkText(_ data: Data) -> StoredItemCheck {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8), !text.isEmpty else { return .invalid }
        return .valid
    }

    /// A Secure Enclave record's stored public key against the key worked out
    /// from its own bytes. `derived` nil means the enclave wouldn't open the
    /// key just now, which is not proof of anything.
    package static func checkEnclaveRecord(storedPublicKey: Data, derived: Data?) -> StoredItemCheck {
        guard let derived else { return .unverifiable }
        return derived == storedPublicKey ? .valid : .invalid
    }
}

// MARK: - Migration

/// Moves every item the extensions must not read out of the default group, once.
///
/// For each legacy item, under the custody lock:
/// - a legacy item that can't be judged yet (keychain error, an enclave that
///   won't open the key) is left alone and tried again at the next launch;
/// - a legacy item that fails its check is copied into the quarantine service,
///   read back, and only then deleted from the default group;
/// - a legacy item that checks out is written to the private group when the
///   private copy is missing or fails its check, read back and compared, and
///   only then deleted from the default group. A private copy that checks out
///   is kept: only the app can write it, so it is the newer one.
///
/// A crash after any step leaves at least one copy that checks out, and the
/// next run carries on from there. The marker is written only after every
/// legacy item has been confirmed gone.
package struct PrivateKeychainMigration: Sendable {
    package enum Outcome: Equatable, Sendable {
        /// The marker was already there; nothing was read from the default group.
        case alreadyMigrated
        /// Every legacy item is gone and the marker is written.
        case completed
        /// Something is left for the next launch.
        case incomplete
    }

    package let keychain: AppPrivateKeychain
    package let items: [PrivateKeychainItem]
    package let families: [PrivateKeychainFamily]

    package func run() -> Outcome {
        AppPrivateKeychain.withCustody {
            do {
                if try keychain.isMigrated() { return .alreadyMigrated }
            } catch {
                return .incomplete
            }
            var finished = true
            for item in items where !move(item) { finished = false }
            for family in families {
                let (status, accounts) = keychain.calls.copyAccounts(AppPrivateKeychain.query(
                    service: family.legacyService, account: nil, group: AppPrivateKeychain.legacyGroup))
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    finished = false
                    continue
                }
                for account in accounts where !move(family.item(account: account)) { finished = false }
            }
            guard finished, writeMarker() else { return .incomplete }
            return .completed
        }
    }

    /// True once the default group holds no copy of `item`.
    private func move(_ item: PrivateKeychainItem) -> Bool {
        do {
            guard let legacy = try keychain.readForMigration(AppPrivateKeychain.legacyQuery(item)) else { return true }
            switch item.check(legacy) {
            case .unverifiable:
                return false
            case .invalid:
                try quarantine(legacy, from: item)
            case .valid:
                try adopt(legacy, as: item)
            }
            try keychain.deleteLegacy(item)
            return true
        } catch {
            return false
        }
    }

    /// Makes sure the private group holds a copy that checks out, writing
    /// `legacy` when it doesn't.
    private func adopt(_ legacy: Data, as item: PrivateKeychainItem) throws(PrivateKeychainFailure) {
        let query = AppPrivateKeychain.privateQuery(item)
        if let current = try keychain.readForMigration(query) {
            if item.check(current) == .valid { return }
            let status = keychain.update(legacy, item)
            guard status == errSecSuccess else { throw .keychain(status) }
        } else {
            let status = keychain.addIfAbsent(legacy, item)
            guard status == errSecSuccess else { throw .keychain(status) }
        }
        guard try keychain.readForMigration(query) == legacy else { throw .readbackMismatch }
    }

    /// Keeps a copy of bytes that failed their check under the quarantine
    /// service, named by the legacy item and a hash of the bytes so two
    /// different items never overwrite each other.
    private func quarantine(_ bytes: Data, from item: PrivateKeychainItem) throws(PrivateKeychainFailure) {
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let query = AppPrivateKeychain.query(
            service: AppPrivateKeychain.quarantineService,
            account: "\(item.legacyService) \(item.account) \(digest)", group: AppPrivateKeychain.group)
        let status = keychain.add(bytes, to: query, item.accessibility)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw .keychain(status) }
        guard try keychain.readForMigration(query) == bytes else { throw .readbackMismatch }
    }

    private func writeMarker() -> Bool {
        let status = keychain.add(Data("1".utf8), to: AppPrivateKeychain.markerQuery, .afterFirstUnlock)
        guard status == errSecSuccess || status == errSecDuplicateItem else { return false }
        return (try? keychain.isMigrated()) == true
    }

    package init(keychain: AppPrivateKeychain, items: [PrivateKeychainItem], families: [PrivateKeychainFamily]) {
        self.keychain = keychain
        self.items = items
        self.families = families
    }
}

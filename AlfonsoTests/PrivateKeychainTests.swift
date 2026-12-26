import CryptoKit
import Foundation
import Security
import Testing
@testable import Alfonso

/// The move of the app's keys and tokens out of the keychain group the share
/// extension can read, over a keychain that behaves like the real one.
@Suite struct PrivateKeychainTests {
    typealias Store = AppPrivateKeychain
    static let privateGroup = AppPrivateKeychain.group
    static let legacyGroup = AppPrivateKeychain.legacyGroup

    // MARK: - Samples

    /// A stand-in for a Secure Enclave record: a software key's seed and its
    /// public key.
    struct EnclaveSample {
        let seed: Data
        let publicKey: Data
        init(_ byte: UInt8) {
            seed = Data(repeating: byte, count: 32)
            publicKey = softwarePublicKey(seed)!
        }
        /// The vault approval key's item: public key, then key bytes.
        var approvalItem: Data { publicKey + seed }
        func actionRecord(phoneKeyID: String? = nil) -> Data {
            try! JSONEncoder().encode(DeviceApprovalStoredActionKey(
                keyData: seed, publicKeyHex: Hex.lowercase(publicKey), phoneKeyID: phoneKeyID))
        }
    }

    static let enclave = EnclaveSample(0x07)
    static let other = EnclaveSample(0x09)
    static let deposit = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
    static let deviceToken = Data("device-bearer".utf8)
    static let enrollmentToken = Data("enrollment-bearer".utf8)
    static let computerA = Data(repeating: 1, count: 32)
    static let computerB = Data(repeating: 2, count: 32)
    static let attestA = Data("attest-a".utf8)
    static let attestB = Data("attest-b".utf8)

    static let actionItem = KeychainDeviceApprovalActionKeyStore.item(derivePublicKey: softwarePublicKey)
    static let approvalItem = SecretPhoneKeyStore.approvalItem(derivePublicKey: softwarePublicKey)
    static let attestFamily = KeychainPhoneAppAttestKeys().family

    /// Every moved item with the bytes an earlier version left for it. Built
    /// once: two JSON encodings of one record can order its keys differently.
    static let legacyItems: [(item: PrivateKeychainItem, data: Data)] = {
        [
            (actionItem, enclave.actionRecord(phoneKeyID: "pk_1")),
            (SecretDepositKey.keychainItem, deposit),
            (approvalItem, enclave.approvalItem),
            (SecurityFrameworkTokenBacking.item, deviceToken),
            (EnrollmentTokenStore.live.item, enrollmentToken),
            (attestFamily.item(account: HexEncoding.encode(computerA)), attestA),
            (attestFamily.item(account: HexEncoding.encode(computerB)), attestB),
        ]
    }()

    static func plantLegacy(_ fake: FakeKeychain) {
        for (item, data) in legacyItems {
            fake.plant(data, service: item.legacyService, account: item.account,
                       accessible: item.accessibility.attribute)
        }
    }

    static func migration(_ fake: FakeKeychain, derive: @escaping @Sendable (Data) -> Data? = softwarePublicKey)
        -> PrivateKeychainMigration
    {
        PrivateKeychainMigration(
            keychain: AppPrivateKeychain(calls: fake),
            items: [
                KeychainDeviceApprovalActionKeyStore.item(derivePublicKey: derive),
                SecretDepositKey.keychainItem,
                SecretPhoneKeyStore.approvalItem(derivePublicKey: derive),
                SecurityFrameworkTokenBacking.item,
                EnrollmentTokenStore.live.item,
            ],
            families: [attestFamily])
    }

    static func secretStore(_ fake: FakeKeychain, maker: SoftwareApprovalKeyMaker = SoftwareApprovalKeyMaker(seed: other.seed))
        -> SecretPhoneKeyStore
    {
        SecretPhoneKeyStore(
            keychain: DeviceSecretKeychain(keychain: AppPrivateKeychain(calls: fake), derivePublicKey: softwarePublicKey),
            maker: maker, derivePublicKey: softwarePublicKey)
    }

    static func actionStore(_ fake: FakeKeychain) -> KeychainDeviceApprovalActionKeyStore {
        KeychainDeviceApprovalActionKeyStore(keychain: AppPrivateKeychain(calls: fake), derivePublicKey: softwarePublicKey)
    }

    static func tokenStore(_ fake: FakeKeychain) -> DeviceTokenStore {
        DeviceTokenStore(backing: SecurityFrameworkTokenBacking(keychain: AppPrivateKeychain(calls: fake)))
    }

    static func enrollmentStore(_ fake: FakeKeychain) -> EnrollmentTokenStore {
        EnrollmentTokenStore(account: "rdv-enrollment-token", keychain: AppPrivateKeychain(calls: fake))
    }

    static func attestStore(_ fake: FakeKeychain) -> KeychainPhoneAppAttestKeys {
        KeychainPhoneAppAttestKeys(keychain: AppPrivateKeychain(calls: fake))
    }

    static func hasMarker(_ fake: FakeKeychain) -> Bool {
        fake.data(group: privateGroup, service: AppPrivateKeychain.markerService,
                  account: AppPrivateKeychain.markerAccount) != nil
    }

    static func legacyCount(_ fake: FakeKeychain) -> Int {
        fake.items.keys.filter { $0.group == legacyGroup }.count
    }

    // MARK: - The fake

    @Test func theFakeKeychainBehavesLikeTheRealOne() {
        let fake = FakeKeychain()
        // An add without a group lands in the default group.
        #expect(fake.add([kSecAttrService as String: "s", kSecAttrAccount as String: "a",
                          kSecValueData as String: Data([1])]) == errSecSuccess)
        #expect(fake.data(group: Self.legacyGroup, service: "s", account: "a") == Data([1]))
        // The same class, service and account collide whatever the group.
        #expect(fake.add(Store.query(service: "s", account: "a", group: Self.privateGroup)
            .merging([kSecValueData as String: Data([2])]) { $1 }) == errSecDuplicateItem)
        fake.plant(Data([3]), group: Self.privateGroup, service: "t", account: "a")
        // A read without a group matches every group.
        #expect(fake.copyData([kSecAttrService as String: "t"]).data == Data([3]))
        #expect(fake.copyData(Store.query(service: "t", account: "a", group: Self.legacyGroup)).status
            == errSecItemNotFound)
        // An update or delete without a group reaches items in every group.
        fake.plant(Data([4]), group: Self.privateGroup, service: "s2", account: "a")
        fake.plant(Data([5]), group: Self.legacyGroup, service: "s2", account: "b")
        #expect(fake.update([kSecAttrService as String: "s2"], [kSecValueData as String: Data([6])]) == errSecSuccess)
        #expect(fake.data(group: Self.privateGroup, service: "s2", account: "a") == Data([6]))
        #expect(fake.data(group: Self.legacyGroup, service: "s2", account: "b") == Data([6]))
        #expect(fake.delete([kSecAttrService as String: "s2"]) == errSecSuccess)
        #expect(fake.items.keys.allSatisfy { $0.service != "s2" })
    }

    // MARK: - Migration

    @Test func theMigrationMovesEveryItemThenWritesTheMarker() {
        let fake = FakeKeychain()
        Self.plantLegacy(fake)
        #expect(Self.migration(fake).run() == .completed)
        for (item, data) in Self.legacyItems {
            let moved = fake.items[FakeKeychain.Key(group: Self.privateGroup, service: item.service, account: item.account)]
            #expect(moved?.data == data, "\(item.service) \(item.account)")
            #expect(moved?.accessible == item.accessibility.attribute as String, "\(item.service)")
            #expect(item.service != item.legacyService)
        }
        #expect(Self.legacyCount(fake) == 0)
        #expect(Self.hasMarker(fake))
        // Every call named a group, and nothing was ever added or updated in
        // the default group.
        #expect(fake.log.allSatisfy { $0.group != nil })
        #expect(fake.log.filter { $0.group == Self.legacyGroup }
            .allSatisfy { [.read, .list, .delete].contains($0.operation) })

        // Once the marker exists, a run reads the marker and nothing else.
        fake.clearLog()
        #expect(Self.migration(fake).run() == .alreadyMigrated)
        #expect(fake.log == [FakeKeychain.Call(
            operation: .read, group: Self.privateGroup, service: AppPrivateKeychain.markerService,
            account: AppPrivateKeychain.markerAccount)])
    }

    /// The app killed after each keychain change in turn: every item keeps a
    /// copy that checks out and is what the stores read, and the next launch
    /// finishes the move.
    @Test func aCrashAfterEachStepResumesAtTheNextLaunch() throws {
        var stops = 0
        for changes in 0... {
            let fake = FakeKeychain()
            Self.plantLegacy(fake)
            fake.stop(afterChanges: changes)
            let first = Self.migration(fake).run()
            guard fake.hasStopped else {
                #expect(first == .completed)
                break
            }
            stops += 1
            #expect(first == .incomplete)
            fake.relaunch()
            // The marker exists only once the default group is empty.
            #expect(!Self.hasMarker(fake) || Self.legacyCount(fake) == 0, "change \(changes)")
            let keychain = AppPrivateKeychain(calls: fake)
            for (item, data) in Self.legacyItems {
                #expect(try keychain.load(item) == data, "change \(changes): \(item.service) \(item.account)")
            }
            #expect(Self.migration(fake).run() != .incomplete, "change \(changes)")
            #expect(Self.hasMarker(fake))
            #expect(Self.legacyCount(fake) == 0)
            for (item, data) in Self.legacyItems {
                #expect(fake.data(group: Self.privateGroup, service: item.service, account: item.account) == data)
            }
        }
        // Seven adds, seven deletes and the marker, and a stop after the
        // marker before it is read back.
        #expect(stops == 16)
    }

    @Test func aCorruptPrivateItemIsReplacedByTheValidLegacyOne() throws {
        let fake = FakeKeychain()
        // An approval item whose stored public half is another key's, and a
        // deposit item that isn't a key, beside valid legacy copies.
        fake.plant(Self.other.publicKey + Self.enclave.seed, group: Self.privateGroup,
                   service: Self.approvalItem.service, account: Self.approvalItem.account)
        fake.plant(Data([1, 2, 3]), group: Self.privateGroup,
                   service: SecretDepositKey.service, account: SecretDepositKey.account)
        fake.plant(Self.enclave.approvalItem, service: Self.approvalItem.legacyService, account: Self.approvalItem.account)
        fake.plant(Self.deposit, service: SecretDepositKey.legacyService, account: SecretDepositKey.account)

        // Before the move, the stores read the legacy copies that check out.
        let maker = SoftwareApprovalKeyMaker(seed: Self.other.seed)
        let keys = try Self.secretStore(fake, maker: maker).loadOrCreate()
        #expect(try keys.approvalPublicKey() == Self.enclave.publicKey)
        #expect(keys.depositPublicKey
            == (try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Self.deposit)).publicKey.rawRepresentation)
        #expect(maker.keysMade == 0)

        #expect(Self.migration(fake).run() == .completed)
        #expect(fake.data(group: Self.privateGroup, service: Self.approvalItem.service,
                          account: Self.approvalItem.account) == Self.enclave.approvalItem)
        #expect(fake.data(group: Self.privateGroup, service: SecretDepositKey.service,
                          account: SecretDepositKey.account) == Self.deposit)
        #expect(Self.legacyCount(fake) == 0)
    }

    @Test func aFailedWriteKeepsTheLegacyCopyAndRetries() throws {
        let fake = FakeKeychain()
        Self.plantLegacy(fake)
        fake.fail { $0.operation == .add && $0.service == SecretDepositKey.service ? errSecIO : nil }
        #expect(Self.migration(fake).run() == .incomplete)
        #expect(fake.data(group: Self.legacyGroup, service: SecretDepositKey.legacyService,
                          account: SecretDepositKey.account) == Self.deposit)
        #expect(!Self.hasMarker(fake))
        #expect(try AppPrivateKeychain(calls: fake).load(SecretDepositKey.keychainItem) == Self.deposit)

        // A legacy delete that fails leaves the private copy, which wins.
        fake.clearFailures()
        fake.fail { $0.operation == .delete && $0.group == Self.legacyGroup ? errSecIO : nil }
        #expect(Self.migration(fake).run() == .incomplete)
        #expect(!Self.hasMarker(fake))
        fake.clearFailures()
        #expect(Self.migration(fake).run() == .completed)
        #expect(Self.legacyCount(fake) == 0)
    }

    @Test func aLockedPhoneIsNotTakenForAMissingItem() throws {
        let fake = FakeKeychain()
        Self.plantLegacy(fake)
        fake.fail { $0.group == Self.legacyGroup && $0.service == Self.approvalItem.legacyService
            ? errSecInteractionNotAllowed : nil }
        let maker = SoftwareApprovalKeyMaker(seed: Self.other.seed)
        #expect(throws: SecretFault.signingKeyUnavailable(.keychain(errSecInteractionNotAllowed))) {
            try Self.secretStore(fake, maker: maker).loadOrCreate()
        }
        #expect(maker.keysMade == 0)
        #expect(Self.migration(fake).run() == .incomplete)
        #expect(!Self.hasMarker(fake))
    }

    // MARK: - Deletes and saves

    @Test func deleteNeverBringsAKeyBack() throws {
        // A crash between writing the private copy and deleting the legacy
        // one leaves both.
        let fake = FakeKeychain()
        let record = Self.enclave.actionRecord(phoneKeyID: "pk_1")
        fake.plant(record, group: Self.privateGroup, service: Self.actionItem.service, account: Self.actionItem.account)
        fake.plant(record, service: Self.actionItem.legacyService, account: Self.actionItem.account)
        let store = Self.actionStore(fake)
        try store.delete()
        #expect(try store.load() == nil)
        #expect(Self.migration(fake).run() == .completed)
        #expect(try store.load() == nil)

        // When the legacy delete fails, delete throws and the private copy is
        // kept, so no state remains where only the legacy copy is left.
        let failing = FakeKeychain()
        failing.plant(record, group: Self.privateGroup, service: Self.actionItem.service, account: Self.actionItem.account)
        failing.plant(record, service: Self.actionItem.legacyService, account: Self.actionItem.account)
        failing.fail { $0.operation == .delete && $0.group == Self.legacyGroup ? errSecIO : nil }
        #expect(throws: DeviceApprovalActionKeyStoreError.keychain(errSecIO)) { try Self.actionStore(failing).delete() }
        #expect(failing.data(group: Self.privateGroup, service: Self.actionItem.service,
                             account: Self.actionItem.account) == record)

        // The other stores' deletes clear both groups too.
        let tokens = FakeKeychain()
        Self.plantLegacy(tokens)
        try Self.enrollmentStore(tokens).store("fresh")
        tokens.plant(Self.enrollmentToken, service: AppPrivateKeychain.legacyBearerService, account: "rdv-enrollment-token")
        try Self.enrollmentStore(tokens).delete()
        #expect(Self.enrollmentStore(tokens).load() == nil)
        try Self.attestStore(tokens).delete(computerKey: Self.computerA)
        #expect(try Self.attestStore(tokens).load(computerKey: Self.computerA) == nil)
    }

    @Test func aSaveWritesThePrivateCopyAndRemovesTheLegacyOne() throws {
        let fake = FakeKeychain()
        Self.plantLegacy(fake)
        let store = Self.actionStore(fake)
        var record = try #require(try store.load())
        #expect(record.phoneKeyID == "pk_1")
        record.accountHoldsAnotherKey = true
        try store.save(record)
        #expect(try store.load() == record)
        #expect(fake.data(group: Self.legacyGroup, service: Self.actionItem.legacyService,
                          account: Self.actionItem.account) == nil)

        // The bearer: read from the legacy copy before the move, replaced in
        // the private group, and the legacy copy removed.
        let tokens = Self.tokenStore(fake)
        #expect(tokens.load() == "device-bearer")
        #expect(try tokens.replace(expected: "device-bearer", with: "renewed"))
        #expect(tokens.load() == "renewed")
        #expect(fake.data(group: Self.legacyGroup, service: AppPrivateKeychain.legacyBearerService,
                          account: "rdv-device-token") == nil)
        #expect(fake.items[FakeKeychain.Key(group: Self.privateGroup, service: AppPrivateKeychain.bearerService,
                                            account: "rdv-device-token")]?.accessible
            == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)

        let attest = Self.attestStore(fake)
        try attest.save("attest-new", computerKey: Self.computerB)
        #expect(try attest.load(computerKey: Self.computerB) == "attest-new")
        #expect(fake.data(group: Self.legacyGroup, service: Self.attestFamily.legacyService,
                          account: HexEncoding.encode(Self.computerB)) == nil)
    }

    // MARK: - Concurrency

    /// Several vault sessions, each with its own store, open their keys while
    /// the migration runs: every one gets the phone's existing keys and none
    /// makes a new one.
    @Test func storesAndTheMigrationRunningAtOnceAgreeOnOneKey() throws {
        for _ in 0..<20 {
            let fake = FakeKeychain()
            Self.plantLegacy(fake)
            let maker = SoftwareApprovalKeyMaker(seed: Self.other.seed)
            let results = SecretTestResults()
            DispatchQueue.concurrentPerform(iterations: 8) { index in
                if index == 3 {
                    _ = Self.migration(fake).run()
                } else {
                    do {
                        results.add(.success(try Self.secretStore(fake, maker: maker).loadOrCreate().approvalPublicKey()))
                    } catch {
                        results.add(.failure(error))
                    }
                }
            }
            #expect(maker.keysMade == 0)
            #expect(results.values.count == 7)
            #expect(results.values.allSatisfy { (try? $0.get()) == Self.enclave.publicKey })
            #expect(Self.migration(fake).run() != .incomplete)
            #expect(fake.data(group: Self.privateGroup, service: Self.approvalItem.service,
                              account: Self.approvalItem.account) == Self.enclave.approvalItem)
        }
    }

    // MARK: - Planted items

    @Test func aLegacyItemPlantedAfterTheMarkerIsIgnored() throws {
        let fake = FakeKeychain()
        #expect(Self.migration(fake).run() == .completed)
        Self.plantLegacy(fake)
        fake.clearLog()

        let maker = SoftwareApprovalKeyMaker(seed: Self.other.seed)
        let keys = try Self.secretStore(fake, maker: maker).loadOrCreate()
        #expect(try keys.approvalPublicKey() == Self.other.publicKey)
        #expect(maker.keysMade == 1)
        #expect(try Self.actionStore(fake).load() == nil)
        #expect(Self.tokenStore(fake).load() == nil)
        #expect(Self.enrollmentStore(fake).load() == nil)
        #expect(try Self.attestStore(fake).load(computerKey: Self.computerA) == nil)
        #expect(fake.log.allSatisfy { $0.group == Self.privateGroup })
        // The planted items are left where they are, unread.
        #expect(Self.legacyCount(fake) == Self.legacyItems.count)
    }

    @Test func aPlantedEnclaveRecordWithAnotherKeysPublicHalfIsNeverAdopted() throws {
        let fake = FakeKeychain()
        let planted = Self.other.publicKey + Self.enclave.seed
        fake.plant(planted, service: Self.approvalItem.legacyService, account: Self.approvalItem.account)
        let plantedAction = try JSONEncoder().encode(DeviceApprovalStoredActionKey(
            keyData: Self.enclave.seed, publicKeyHex: Hex.lowercase(Self.other.publicKey)))
        fake.plant(plantedAction, service: Self.actionItem.legacyService, account: Self.actionItem.account)

        // Before the move it is reported as corrupt, and no key is made over it.
        let maker = SoftwareApprovalKeyMaker(seed: Self.other.seed)
        #expect(throws: SecretFault.signingKeyUnavailable(.corruptStoredKey)) {
            try Self.secretStore(fake, maker: maker).loadOrCreate()
        }
        #expect(maker.keysMade == 0)
        #expect(throws: DeviceApprovalActionKeyStoreError.unreadable) { try Self.actionStore(fake).load() }

        // The move quarantines both: the bytes are kept in the private group
        // under a service no store reads, and the legacy copies are gone.
        #expect(Self.migration(fake).run() == .completed)
        #expect(Self.legacyCount(fake) == 0)
        let quarantined = fake.items.filter {
            $0.key.group == Self.privateGroup && $0.key.service == AppPrivateKeychain.quarantineService
        }.map(\.value.data)
        #expect(Set(quarantined) == [planted, plantedAction])
        #expect(fake.data(group: Self.privateGroup, service: Self.approvalItem.service,
                          account: Self.approvalItem.account) == nil)

        // Only now does the phone hold no key, and it makes its own.
        let keys = try Self.secretStore(fake, maker: maker).loadOrCreate()
        #expect(try keys.approvalPublicKey() == Self.other.publicKey)
        #expect(maker.keysMade == 1)
        #expect(try Self.actionStore(fake).load() == nil)
    }

    @Test func aRecordTheEnclaveWontOpenIsKeptForLater() {
        let fake = FakeKeychain()
        Self.plantLegacy(fake)
        #expect(Self.migration(fake, derive: { _ in nil }).run() == .incomplete)
        #expect(fake.data(group: Self.legacyGroup, service: Self.approvalItem.legacyService,
                          account: Self.approvalItem.account) == Self.enclave.approvalItem)
        #expect(fake.data(group: Self.legacyGroup, service: Self.actionItem.legacyService,
                          account: Self.actionItem.account) != nil)
        #expect(fake.items.keys.allSatisfy { $0.service != AppPrivateKeychain.quarantineService })
        #expect(!Self.hasMarker(fake))
        #expect(Self.migration(fake).run() == .completed)
    }

    /// The approval key's stored public half is checked against its key bytes
    /// on every read, not only when it is moved.
    @Test func aPrivateApprovalKeyWhosePublicHalfIsAnotherKeysIsRefused() {
        let fake = FakeKeychain()
        #expect(Self.migration(fake).run() == .completed)
        fake.plant(Self.other.publicKey + Self.enclave.seed, group: Self.privateGroup,
                   service: Self.approvalItem.service, account: Self.approvalItem.account)
        let maker = SoftwareApprovalKeyMaker(seed: Self.other.seed)
        #expect(throws: SecretFault.signingKeyUnavailable(.corruptStoredKey)) {
            try Self.secretStore(fake, maker: maker).loadOrCreate()
        }
        #expect(maker.keysMade == 0)
    }

    // MARK: - Groups

    /// Each moved store, after the move, reads and writes the private group
    /// only.
    @Test func everyMovedStoreUsesOnlyThePrivateGroup() throws {
        let fake = FakeKeychain()
        #expect(Self.migration(fake).run() == .completed)
        fake.clearLog()

        let action = Self.actionStore(fake)
        try action.save(DeviceApprovalStoredActionKey(keyData: Self.enclave.seed,
                                                      publicKeyHex: Hex.lowercase(Self.enclave.publicKey)))
        _ = try action.load()
        try action.delete()
        _ = try Self.secretStore(fake).loadOrCreate()
        _ = try Self.secretStore(fake).loadOrCreate()
        let tokens = Self.tokenStore(fake)
        try tokens.store("a")
        _ = try tokens.replace(expected: "a", with: "b")
        _ = tokens.load()
        let enrollment = Self.enrollmentStore(fake)
        try enrollment.store("e")
        _ = enrollment.load()
        try enrollment.delete()
        let attest = Self.attestStore(fake)
        try attest.save("k", computerKey: Self.computerA)
        _ = try attest.load(computerKey: Self.computerA)
        try attest.delete(computerKey: Self.computerA)

        #expect(!fake.log.isEmpty)
        #expect(fake.log.allSatisfy { $0.group == Self.privateGroup }, "\(fake.log.filter { $0.group != Self.privateGroup })")
        #expect(Self.legacyCount(fake) == 0)
    }

    /// Before the move, a store may read and clear the default group, but
    /// never writes to it, and every call names its group.
    @Test func beforeTheMoveEveryCallNamesAGroupAndNothingIsWrittenToTheDefaultGroup() throws {
        let fake = FakeKeychain()
        Self.plantLegacy(fake)
        let action = Self.actionStore(fake)
        _ = try action.load()
        _ = try Self.secretStore(fake).loadOrCreate()
        _ = Self.tokenStore(fake).load()
        try Self.tokenStore(fake).store("t")
        _ = Self.enrollmentStore(fake).load()
        _ = try Self.attestStore(fake).load(computerKey: Self.computerA)
        try action.delete()
        #expect(fake.log.allSatisfy { $0.group != nil })
        #expect(fake.log.filter { $0.group == Self.legacyGroup }.allSatisfy { [.read, .delete].contains($0.operation) })
    }

    // MARK: - Sources and entitlements

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    static func source(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Whether the text calls one of the keychain's item functions.
    static func callsKeychain(_ text: String) -> Bool {
        ["SecItemAdd", "SecItemUpdate", "SecItemDelete", "SecItemCopyMatching"].contains { text.contains($0) }
    }

    /// Moved stores use AppPrivateKeychain's group-scoped query builder.
    /// Only the shared adapter calls the Security item functions directly.
    @Test func everyKeychainQueryNamesAGroup() throws {
        for path in ["Alfonso/DeviceApproval/DeviceApprovalActionKeyStore.swift",
                     "Alfonso/Secrets/SecretKeychain.swift", "Alfonso/Secrets/SecretDepositKey.swift",
                     "Alfonso/Secrets/SecretPhoneKeys.swift", "Alfonso/Enrollment/DeviceTokenStore.swift",
                     "Alfonso/Enrollment/PendingEnrollment.swift", "Alfonso/Fed/PhoneAppAttest.swift",
                     "Alfonso/Keychain/AppPrivateKeychain.swift", "Alfonso/Push/PushSealingKey.swift"] {
            #expect(!Self.callsKeychain(try Self.source(path)), "\(path) calls the keychain directly")
        }
        let helper = try Self.source("Alfonso/Keychain/KeychainCalls.swift")
        let start = try #require(helper.range(of: "struct SystemKeychainCalls"))
        let end = try #require(helper.range(of: "\n}\n", range: start.upperBound..<helper.endIndex))
        let outside = String(helper[..<start.lowerBound]) + String(helper[end.upperBound...])
        #expect(Self.callsKeychain(String(helper[start.lowerBound..<end.upperBound])))
        #expect(!Self.callsKeychain(outside), "a keychain call outside SystemKeychainCalls")
        let privateStore = try Self.source("Alfonso/Keychain/AppPrivateKeychain.swift")
        #expect(privateStore.contains("static func query(service: String, account: String?, group: String) -> [String: Any]"))
        let builder = try #require(privateStore.range(of: "static func query(service:"))
        #expect(privateStore[builder.upperBound...].prefix(400).contains("kSecAttrAccessGroup as String: group,"))
        // The consent key has no path to the default group.
        #expect(!(try Self.source("Alfonso/Elicitations/ConfigConsentKey.swift")).contains("legacy"))
    }

    /// The keychain group list each target's entitlements declare.
    static func keychainGroups(after marker: String, in project: String) throws -> [String] {
        let anchor = try #require(project.range(of: marker))
        let list = try #require(project.range(of: "keychain-access-groups:\n", range: anchor.upperBound..<project.endIndex))
        var groups: [String] = []
        for line in project[list.upperBound...].split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") else { break }
            groups.append(String(trimmed.dropFirst(2)))
        }
        return groups
    }

    @Test func neitherExtensionHoldsThePrivateGroup() throws {
        let project = try Self.source("project.yml")
        #expect(try Self.keychainGroups(after: "path: Alfonso/Alfonso.entitlements", in: project).last
            == AppPrivateKeychain.group)
        #expect(try Self.keychainGroups(
            after: "path: AlfonsoShare/AlfonsoShare.entitlements", in: project) == [AppPrivateKeychain.legacyGroup])
        #expect(try Self.keychainGroups(
            after: "path: AlfonsoNotificationService/AlfonsoNotificationService.entitlements", in: project)
            == ["5R5846NBPW.io.cortexkit.alfonso.shared"])
        for path in ["AlfonsoShare/AlfonsoShare.entitlements",
                     "AlfonsoNotificationService/AlfonsoNotificationService.entitlements"] {
            #expect(!(try Self.source(path)).contains(AppPrivateKeychain.group), "\(path)")
        }
        let release = try Self.source("scripts/testflight-release.sh")
        #expect(release.contains("if share_keychain != required_share_groups:"))
        #expect(release.contains("if ext_groups != required_notification_groups:"))
    }
}

/// Results gathered from several threads.
final class SecretTestResults: @unchecked Sendable {
    private let lock = NSLock()
    private var gathered: [Result<Data, any Error>] = []
    var values: [Result<Data, any Error>] { lock.withLock { gathered } }
    func add(_ result: Result<Data, any Error>) { lock.withLock { gathered.append(result) } }
}

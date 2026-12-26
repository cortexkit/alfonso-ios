import CryptoKit
import Foundation
import Security
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

/// The tap key's statement and Callosum's replies, written from the contract's
/// text with fixed software keys. Everything another set of samples would
/// replace is here.
@MainActor
enum TapKeySamples {
    /// The first key that `SoftwareTapKeyMaker` makes.
    static let seed = Data(repeating: 0x21, count: 32)
    static let publicKey =
        "BEYtuhrk_BqWi02s8gzdbb4frjSqlxUUpj00BcPRz9ODtYu7CMEzg0KMWFPHHEyFHhNLBWgh5Gj-Cpd6v0MT3eE"
    static let fingerprint = "bda0d9c448579dfbc45eeaaa0907d682b915f7831366128abe7173d4d1baad55"
    /// The consent samples' key.
    static let approvalFingerprint = "d12fb2a6953f71ca1db2bb3853709e1afa1835b83c0dd113b64eeadeddeb4913"
    static let statement = #"{"approval_key_fingerprint":"d12fb2a6953f71ca1db2bb3853709e1afa1835b83c0dd113b64eeadeddeb4913","#
        + #""tap_public_key_b64url":"BEYtuhrk_BqWi02s8gzdbb4frjSqlxUUpj00BcPRz9ODtYu7CMEzg0KMWFPHHEyFHhNLBWgh5Gj-Cpd6v0MT3eE","#
        + #""v":"ck-tap-key/v1"}"#

    static func object(_ state: String, fingerprint: String? = TapKeySamples.fingerprint) throws -> [String: Any] {
        let facts = try ConfigConsentKeyTests.facts("status_registered")
        var reply: [String: Any] = ["state": state, "computer": facts.computer,
                                    "device_fingerprint": facts.deviceFingerprint, "pairing_id": facts.pairingID]
        if state != "none" { reply["fingerprint"] = fingerprint }
        return reply
    }

    static func reply(_ state: String, fingerprint: String = TapKeySamples.fingerprint) throws -> ConfigConsentClient.Reply {
        .body(ConfigConsentSamples.bare(try object(state, fingerprint: fingerprint)))
    }
}

/// Software tap keys, another one each time, in place of the Secure Enclave.
final class SoftwareTapKeyMaker: TapKeyMaker, @unchecked Sendable {
    private let lock = NSLock()
    private let firstSeed: UInt8
    private var made = 0
    private var opens = true
    private var refusal: SecretSigningKeyState?

    init(firstSeed: UInt8 = TapKeySamples.seedByte) { self.firstSeed = firstSeed }

    var keysMade: Int { lock.withLock { made } }
    func refuse(_ state: SecretSigningKeyState) { lock.withLock { refusal = state } }
    /// Whether stored bytes open to a key, as an enclave sometimes won't.
    func setOpens(_ value: Bool) { lock.withLock { opens = value } }

    func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) {
        if let refusal = lock.withLock({ refusal }) { throw .signingKeyUnavailable(refusal) }
        let seed = lock.withLock {
            made += 1
            return Data(repeating: firstSeed + UInt8(made - 1), count: 32)
        }
        return (seed, try SecretSoftwareSigner(seed: seed).publicKeyX963())
    }

    func publicKey(keyData: Data) -> Data? { lock.withLock { opens } ? softwarePublicKey(keyData) : nil }

    func sign(_ bytes: Data, keyData: Data) throws(SecretFault) -> Data {
        do { return try P256.Signing.PrivateKey(rawRepresentation: keyData).signature(for: bytes).derRepresentation }
        catch { throw .signingKeyUnavailable(.corruptStoredKey) }
    }
}

extension TapKeySamples {
    nonisolated static let seedByte: UInt8 = 0x21
}

/// The consent key's signer, with something that happens while the person is
/// asked, and optionally another key's signature.
private struct HookedSigner: SecretApprovalSigner {
    let base: any SecretApprovalSigner
    var signsAs: (any SecretApprovalSigner)?
    var whileAsked: @Sendable () async -> Void = {}

    func publicKeyX963() throws(SecretFault) -> Data { try base.publicKeyX963() }
    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
        await whileAsked()
        return try await (signsAs ?? base).sign(bytes, reason: reason)
    }
}

/// Holds callers until `count` of them have arrived.
private actor Meeting {
    private var missing: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ count: Int) { missing = count }

    func arrive() async {
        missing -= 1
        guard missing > 0 else {
            for caller in waiting { caller.resume() }
            waiting = []
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }
}

/// One phone: the production stores and registries over a keychain in memory,
/// with software keys.
@MainActor
private final class TapPhone {
    let keychain = FakeKeychain()
    let approvalMaker: SoftwareApprovalKeyMaker
    let tapMaker: SoftwareTapKeyMaker
    let approvalKeys: ConfigConsentKeyStore
    let tapStore: TapKeyStore
    let registry: ConfigConsentKeyRegistry
    let log: ConnectionLog
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    var tap: TapKeyRegistry { registry.tapKeys! }
    static let computer = ConfigConsentKeyTests.computer

    init(enabled: Bool = true, tapSeed: UInt8 = TapKeySamples.seedByte) throws {
        tapMaker = SoftwareTapKeyMaker(firstSeed: tapSeed)
        approvalMaker = SoftwareApprovalKeyMaker(seed: try ConfigConsentSamples.testKeySeed())
        let appKeychain = ConfigConsentKeychain(calls: keychain)
        let production = ConfigConsentKeyStore.using(appKeychain)
        approvalKeys = ConfigConsentKeyStore(
            keychain: production.keychain, maker: approvalMaker, derivePublicKey: softwarePublicKey,
            deleteStored: production.deleteStored, deleteTapKey: production.deleteTapKey)
        let tapProduction = TapKeyStore.using(appKeychain)
        tapStore = TapKeyStore(keychain: tapProduction.keychain, maker: tapMaker, approvalKeys: approvalKeys,
                               deleteStored: tapProduction.deleteStored)
        log = ConnectionLog(process: .app, container: { [root] in root })
        registry = ConfigConsentKeyRegistry(
            keys: approvalKeys, enabled: enabled, phoneFingerprint: { ConfigConsentKeyTests.samplePhone },
            log: log, computerName: { _ in "Studio" }, tapKeys: TapKeyRegistry(keys: tapStore))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func approvalSigner() throws -> any SecretApprovalSigner { try approvalKeys.loadOrCreate() }

    /// Makes the tap key the way a card does.
    @discardableResult
    func make(_ signer: (any SecretApprovalSigner)? = nil) async throws -> TapKey {
        let check = CardOwnerCheck(reason: "Test")
        defer { check.end() }
        return try await tap.make(approvalKey: try signer ?? approvalSigner(), under: check)
    }

    /// The stored bytes, read past the store.
    var storedItem: Data? {
        keychain.data(group: AppPrivateKeychain.group, service: TapKeyStore.service, account: TapKeyStore.account)
    }
    var storedApprovalKey: Data? {
        keychain.data(group: AppPrivateKeychain.group, service: ConfigConsentKeyStore.service,
                      account: ConfigConsentKeyStore.account)
    }
    func plant(_ bytes: Data) {
        keychain.plant(bytes, group: AppPrivateKeychain.group, service: TapKeyStore.service, account: TapKeyStore.account)
    }
    func deleteApprovalKey() { approvalKeys.deleteStored() }

    /// One new session, through the registry's own listener.
    func follow(_ client: ConfigConsentClient) async {
        await client.installSession()
        await client.finishEvents()
        await registry.followSessions(computerID: Self.computer, client: client)
    }

    /// Another call for the same or a later session, as a listener makes it.
    func again(_ client: ConfigConsentClient) async {
        await tap.sessionReady(computerID: Self.computer, client: client)
    }

    func registration() -> TapKeyRegistry.Registration? { tap.registration(computerID: Self.computer) }

    /// The tap key's log lines, as "step" or "step reason".
    func lines() async throws -> [String] {
        let text = String(decoding: try await log.rawRowsForTesting(), as: UTF8.self)
        return try text.split(separator: "\n").compactMap { line in
            try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        }.filter { $0["event"] as? String == "tapKey" }.compactMap { $0["fields"] as? [String: Any] }.map { fields in
            #expect(fields["computer"] as? String == "Studio")
            return [fields["step"], fields["reason"]].compactMap { $0 as? String }.joined(separator: " ")
        }
    }
}

extension ConfigConsentKeyTests {
    nonisolated static let samplePhone = "75877bb41d393b5fb8455ce60ecd8dda"
}

/// The key, its statement, and what is kept of it.
@MainActor
struct TapKeyTests {
    // MARK: The statement

    @Test func theStatementHasTheContractsExactBytesAndTheConsentKeysSignature() async throws {
        let phone = try TapPhone()
        let key = try await phone.make()
        #expect(String(decoding: key.statement, as: UTF8.self) == TapKeySamples.statement)
        #expect(Base64URL.encode(key.signer.publicKey) == TapKeySamples.publicKey)
        #expect(key.fingerprint == TapKeySamples.fingerprint)
        let approvalKey = try P256.Signing.PublicKey(
            x963Representation: SecretSoftwareSigner(seed: ConfigConsentSamples.testKeySeed()).publicKeyX963())
        #expect(approvalKey.isValidSignature(
            try P256.Signing.ECDSASignature(derRepresentation: key.signature), for: Data(TapKeySamples.statement.utf8)))
        #expect(TapKeyStatement(bytes: Data(TapKeySamples.statement.utf8)) == TapKeyStatement(
            approvalKeyFingerprint: TapKeySamples.approvalFingerprint, tapPublicKey: key.signer.publicKey))
    }

    @Test func onlyTheOneSpellingOfAStatementIsRead() throws {
        let good = TapKeySamples.statement
        let compressed = Base64URL.encode(try P256.Signing.PrivateKey(rawRepresentation: TapKeySamples.seed)
            .publicKey.compressedRepresentation)
        for (name, text) in [
            ("space", good.replacingOccurrences(of: ",", with: ", ")),
            ("another version", good.replacingOccurrences(of: "/v1", with: "/v2")),
            ("uppercase hex", good.replacingOccurrences(of: "d12fb2a6", with: "D12FB2A6")),
            ("short fingerprint", good.replacingOccurrences(of: "d12fb2a6", with: "")),
            ("padded key", good.replacingOccurrences(of: "MT3eE", with: "MT3eE=")),
            ("compressed key", good.replacingOccurrences(of: TapKeySamples.publicKey, with: compressed)),
            ("no point", good.replacingOccurrences(of: TapKeySamples.publicKey,
                                                    with: Base64URL.encode(Data([4]) + Data(repeating: 1, count: 64)))),
            ("fourth member", good.replacingOccurrences(of: "{", with: #"{"a":"x","#)),
            ("repeated member", good.replacingOccurrences(of: #","v""#, with: #","v":"ck-tap-key/v1","v""#)),
            ("number", good.replacingOccurrences(of: #""ck-tap-key/v1""#, with: "1")),
            ("cut off", String(good.dropLast())),
        ] {
            #expect(text != good, "\(name) changes nothing")
            #expect(TapKeyStatement(bytes: Data(text.utf8)) == nil, "\(name)")
        }
    }

    // MARK: Making it

    /// The card's one check covers the statement too.
    @Test func makingTheKeyAsksForNothingBeyondTheCardsOwnCheck() async throws {
        let phone = try TapPhone()
        let check = CardOwnerCheck(reason: "Test")
        let approvalKey = try phone.approvalSigner()
        _ = try await check.signer(approvalKey).sign(Data("the card".utf8), reason: "Test")
        let key = try await phone.tap.make(approvalKey: approvalKey, under: check)
        #expect(phone.approvalMaker.signatures == 2)
        #expect(phone.approvalMaker.ownerChecks.asked == 1)
        #expect(phone.tap.hasKey)
        // There already: the same key, and no further signature.
        #expect(try await phone.tap.make(approvalKey: approvalKey, under: check).statement == key.statement)
        #expect(phone.approvalMaker.signatures == 2)
        #expect(phone.tapMaker.keysMade == 1)
        check.end()
    }

    enum Halt: String, CaseIterable, Sendable {
        case enclaveRefuses, personDeclines, wrongSignature, taskCancelled, keysDeleted, approvalKeyGone
        case otherSigner, keychainRefuses, keychainLocked, simulatorBuild
    }

    @Test(arguments: Halt.allCases)
    func stoppingHalfWayLeavesNothingBehind(_ halt: Halt) async throws {
        let phone = try TapPhone(enabled: halt != .simulatorBuild)
        var signer = HookedSigner(base: try phone.approvalSigner())
        let stranger = try SecretSoftwareSigner(seed: Data(repeating: 0x55, count: 32))
        let expected: TapKeyCreationFailure
        switch halt {
        case .enclaveRefuses:
            phone.tapMaker.refuse(.sealedStorageUnavailable)
            expected = .key(.signingKeyUnavailable(.sealedStorageUnavailable))
        case .personDeclines:
            phone.approvalMaker.signingRefusal = .authenticationRefused
            expected = .key(.signingKeyUnavailable(.authenticationRefused))
        case .wrongSignature:
            signer.signsAs = stranger
            expected = .invalidSignature
        case .taskCancelled:
            signer.whileAsked = { withUnsafeCurrentTask { $0?.cancel() } }
            expected = .interrupted
        case .keysDeleted:
            signer.whileAsked = { @MainActor [tap = phone.tap] in try? tap.forget() }
            expected = .interrupted
        case .approvalKeyGone:
            signer.whileAsked = { [delete = phone.approvalKeys.deleteStored] in delete() }
            expected = .otherApprovalKey
        case .otherSigner:
            signer = HookedSigner(base: stranger)
            expected = .otherApprovalKey
        case .keychainRefuses:
            phone.keychain.fail { $0.operation == .add && $0.service == TapKeyStore.service ? errSecIO : nil }
            expected = .key(.signingKeyUnavailable(.keychain(errSecIO)))
        case .keychainLocked:
            phone.keychain.fail { $0.operation == .read ? errSecInteractionNotAllowed : nil }
            expected = .key(.signingKeyUnavailable(.keychain(errSecInteractionNotAllowed)))
        case .simulatorBuild:
            expected = .notInThisBuild
        }
        // A task of its own, so that cancelling it doesn't cancel the test.
        let making = Task { [signer] in
            await #expect(throws: expected) { try await phone.make(signer) }
        }
        await making.value
        phone.keychain.clearFailures()
        #expect(phone.storedItem == nil)
        #expect(!phone.tap.hasKey)
        #expect(phone.keychain.items.keys.allSatisfy { $0.service == ConfigConsentKeyStore.service })
    }

    @Test func twoCallsAtOnceGiveOneKey() async throws {
        let phone = try TapPhone()
        let meeting = Meeting(2)
        let signer = HookedSigner(base: try phone.approvalSigner(), whileAsked: { await meeting.arrive() })
        async let one = phone.make(signer)
        async let two = phone.make(signer)
        let (first, second) = try await (one, two)
        #expect(phone.tapMaker.keysMade == 2, "the calls didn't overlap")
        #expect(first.fingerprint == second.fingerprint)
        #expect(first.statement == second.statement)
        #expect(first.signature == second.signature)
        #expect(try phone.tapStore.load()?.fingerprint == first.fingerprint)
    }

    // MARK: Where it's kept, and who can sign with it

    @Test func theItemIsInTheAppsOwnGroupAndOnlyWhileUnlocked() async throws {
        let phone = try TapPhone()
        try await phone.make()
        let item = try #require(phone.keychain.items.first { $0.key.service == TapKeyStore.service })
        #expect(item.key.group == "5R5846NBPW.io.cortexkit.alfonso.consent")
        #expect(item.value.accessible == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        #expect(phone.keychain.log.allSatisfy { $0.group == AppPrivateKeychain.group })
        #expect(ConfigConsentKeychain.baseQuery(service: TapKeyStore.service, account: TapKeyStore.account)[
            kSecAttrSynchronizable as String] as? Bool == false)
        // The enclave can't be asked in a test, so the flags are read.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Alfonso/Elicitations/TapKey.swift"), encoding: .utf8)
        #expect(source.contains("nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil)"))
    }

    /// A signature made without a check must never pass for one made with it.
    @Test func theSignerIsNoApprovalSigner() async throws {
        let phone = try TapPhone()
        let key = try await phone.make()
        #expect(!((key.signer as Any) is any SecretApprovalSigner))
        #expect(!((phone.tapMaker as Any) is any SecretApprovalKeyMaker))
        #expect(!((EnclaveTapKeyMaker() as Any) is any SecretApprovalKeyMaker))
        let asked = phone.approvalMaker.signatures
        let bytes = Data("an everyday permission".utf8)
        let signature = try await key.signer.signWithoutCheck(bytes)
        #expect(SecretSignature.isValid(signature, for: bytes, publicKey: key.signer.publicKey))
        #expect(phone.approvalMaker.signatures == asked)
    }

    // MARK: Loading

    /// A stored item with some of its members changed, everything else intact.
    private func changed(_ stored: Data, _ members: [String: Data]) throws -> Data {
        var item = try #require(JSONSerialization.jsonObject(with: stored) as? [String: String])
        for (name, value) in members {
            try #require(item[name] != nil)
            item[name] = value.base64EncodedString()
        }
        return try JSONSerialization.data(withJSONObject: item)
    }

    private func signed(_ text: String, _ phone: TapPhone) async throws -> [String: Data] {
        let bytes = Data(text.utf8)
        return ["statement": bytes, "signature": try await phone.approvalSigner().sign(bytes, reason: "Test")]
    }

    enum Damage: String, CaseIterable, Sendable {
        case unreadable, otherPrivateHalf, looseStatement, statementForAnotherTapKey, statementOfAnotherApprovalKey
        case signatureByAnotherKey, signatureOverOtherBytes, theApprovalKeyItself, approvalKeyGone
    }

    @Test(arguments: Damage.allCases)
    func anItemThatCanNeverBeUsedAgainIsDeleted(_ damage: Damage) async throws {
        let phone = try TapPhone()
        try await phone.make()
        let stored = try #require(phone.storedItem)
        // Written back unchanged it loads, so each case fails for its own reason.
        phone.plant(try changed(stored, [:]))
        #expect(try phone.tapStore.load() != nil)
        let stranger = try SecretSoftwareSigner(seed: Data(repeating: 0x55, count: 32))
        let strangerKey = try stranger.publicKeyX963()
        let statement = TapKeySamples.statement
        switch damage {
        case .unreadable:
            phone.plant(stored.dropLast(3))
        case .otherPrivateHalf:
            phone.plant(try changed(stored, ["keyData": Data(repeating: 0x55, count: 32)]))
        case .looseStatement:
            phone.plant(try changed(stored, try await signed(statement.replacingOccurrences(of: ",", with: ", "), phone)))
        case .statementForAnotherTapKey:
            phone.plant(try changed(stored, try await signed(
                statement.replacingOccurrences(of: TapKeySamples.publicKey, with: Base64URL.encode(strangerKey)), phone)))
        case .statementOfAnotherApprovalKey:
            phone.plant(try changed(stored, try await signed(statement.replacingOccurrences(
                of: TapKeySamples.approvalFingerprint,
                with: ConfigConsentKeyStore.fingerprint(publicKey: strangerKey)), phone)))
        case .signatureByAnotherKey:
            phone.plant(try changed(stored, ["signature": try await stranger.sign(Data(statement.utf8), reason: "")]))
        case .signatureOverOtherBytes:
            phone.plant(try changed(stored, ["signature": try #require(try await signed("other", phone)["signature"])]))
        case .theApprovalKeyItself:
            let seed = try ConfigConsentSamples.testKeySeed()
            let publicKey = try SecretSoftwareSigner(seed: seed).publicKeyX963()
            phone.plant(try changed(stored, ["keyData": seed, "publicKey": publicKey].merging(try await signed(
                statement.replacingOccurrences(of: TapKeySamples.publicKey, with: Base64URL.encode(publicKey)), phone)) { $1 }))
        case .approvalKeyGone:
            phone.deleteApprovalKey()
        }
        #expect(phone.storedItem != nil)
        #expect(try phone.tapStore.load() == nil)
        #expect(phone.storedItem == nil)
        #expect(!phone.tap.hasKey)
    }

    enum Obstacle: String, CaseIterable, Sendable { case tapItemLocked, approvalKeyLocked, enclaveDoesNotOpen }

    @Test(arguments: Obstacle.allCases)
    func anItemThatCantBeJudgedNowIsLeftAlone(_ obstacle: Obstacle) async throws {
        let phone = try TapPhone()
        let key = try await phone.make()
        let stored = try #require(phone.storedItem)
        switch obstacle {
        case .tapItemLocked:
            phone.keychain.fail { $0.service == TapKeyStore.service ? errSecInteractionNotAllowed : nil }
        case .approvalKeyLocked:
            phone.keychain.fail { $0.service == ConfigConsentKeyStore.service ? errSecInteractionNotAllowed : nil }
        case .enclaveDoesNotOpen:
            phone.tapMaker.setOpens(false)
        }
        #expect(throws: SecretFault.self) { try phone.tapStore.load() }
        #expect(!phone.tap.hasKey)
        phone.keychain.clearFailures()
        phone.tapMaker.setOpens(true)
        #expect(phone.storedItem == stored)
        #expect(try phone.tapStore.load()?.fingerprint == key.fingerprint)
    }

    // MARK: Its end

    @Test func aNewApprovalKeyDeletesTheTapKey() async throws {
        let phone = try TapPhone()
        try await phone.make()
        // Reading the consent key that is there changes nothing.
        _ = try phone.approvalKeys.loadOrCreate()
        #expect(phone.storedItem != nil)
        phone.deleteApprovalKey()
        _ = try phone.approvalKeys.loadOrCreate()
        #expect(phone.storedApprovalKey != nil)
        #expect(phone.storedItem == nil)
    }

    /// Signing out after the account was deleted: this phone's keys go, and
    /// today the consent key stays.
    @Test func signingOutOfADeletedAccountDeletesTheTapKey() async throws {
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                let stores = AppStores(temporaryFolder: folder)
                AppStores.use(stores)
                let keychain = ConfigConsentKeychain(calls: stores.keychain.calls)
                for (service, account) in [(TapKeyStore.service, TapKeyStore.account),
                                           (ConfigConsentKeyStore.service, ConfigConsentKeyStore.account)] {
                    #expect(keychain.addIfAbsent(Data("key".utf8), service: service, account: account) == errSecSuccess)
                }
                try AppEnvironment.forgetKeysOfDeletedAccount()
                #expect(try keychain.read(service: TapKeyStore.service, account: TapKeyStore.account) == nil)
                #expect(try keychain.read(service: ConfigConsentKeyStore.service,
                                          account: ConfigConsentKeyStore.account) != nil)
            }
        }
    }

    /// Removing this phone from the account: the tap key goes even when the
    /// key that signs device approvals can't be deleted.
    @Test(arguments: [false, true])
    func removingThisPhoneDeletesTheTapKey(actionKeyStays: Bool) async throws {
        let phone = try TapPhone()
        try await phone.make()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        await client.script(.tapKeyStatus, try TapKeySamples.reply("registered"))
        await phone.follow(client)
        #expect(phone.registration() != nil)

        let actionKeys = DeviceApprovalHarness.registeredKeys()
        actionKeys.failDelete = actionKeyStays
        let center = DeviceApprovalHarness.center(
            service: FakeDeviceApprovalService(), signer: try .vectors(), keys: actionKeys, confirmsRemoval: true,
            forgetTapKey: { [tap = phone.tap] in try? tap.forget() })
        #expect(await center.thisPhoneWasRemoved())
        #expect(try (actionKeys.load() != nil) == actionKeyStays)
        #expect(phone.storedItem == nil)
        #expect(phone.registration() == nil)
        #expect(phone.storedApprovalKey != nil)

        // The live center is given the app's own tap key.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Alfonso/DeviceApproval/DeviceApprovalCenter.swift"),
            encoding: .utf8)
        #expect(source.contains("forgetTapKey: { try? stores.configConsentKeys.tapKeys?.forget() }"))
    }
}

/// Registering the tap key on a computer.
@MainActor
struct TapKeyRegistrationTests {
    /// A phone with a tap key, and a computer that holds its consent key.
    private func phoneAndComputer(approvalStatus: String = "status_registered") async throws -> (TapPhone, ConfigConsentClient) {
        let phone = try TapPhone()
        try await phone.make()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply(approvalStatus))
        return (phone, client)
    }

    @Test func theOperationsGoToCallosumExactlyAsBuilt() {
        for operation in [FedOperation.tapKeyStatus, .tapKeyRegister] {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "callosum")
            #expect(FedManagementClient.identityFreeOperations.contains(operation.rawValue))
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation.rawValue))
        }
        #expect(FedOperation.tapKeyStatus.schedulesAsRead)
        #expect(FedOperation.tapKeyRegister.isMutation)
    }

    @Test func aComputerWithoutTheKeyGetsItAfterTheConsentKeyIsConfirmed() async throws {
        let (phone, client) = try await phoneAndComputer(approvalStatus: "status_none")
        await client.script(.consentKeyRegister, try ConfigConsentKeyTests.reply("register"))
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
        await phone.follow(client)

        #expect(await client.requests.map(\.method) == [
            "callosum.consent_key_status", "callosum.consent_key_register",
            "callosum.tap_key_status", "callosum.tap_key_register",
        ])
        #expect(await client.calls(.tapKeyStatus).first?.isEmpty == true)
        let sent = try #require(await client.calls(.tapKeyRegister).first)
        let key = try #require(try phone.tapStore.load())
        #expect(Set(sent.keys) == ["statement", "signature", "tap_key_signature"])
        #expect(try ConfigConsentSamples.bytes(sent["statement"]) == Data(TapKeySamples.statement.utf8))
        #expect(try ConfigConsentSamples.bytes(sent["signature"]) == key.signature)
        #expect(SecretSignature.isValid(try ConfigConsentSamples.bytes(sent["tap_key_signature"]), for: key.statement,
                                        publicKey: key.signer.publicKey))

        let registration = try #require(await phone.tap.current(computerID: TapPhone.computer, client: client))
        #expect(registration == TapKeyRegistry.Registration(
            facts: try ConfigConsentKeyTests.facts("status_registered"), keyFingerprint: TapKeySamples.fingerprint, session: 1))
        #expect(phone.tap.signer(for: registration)?.publicKey == key.signer.publicKey)
        #expect(try await phone.lines() == ["registered"])
        // Registering uses the stored signature: the person was asked once, by `make`.
        #expect(phone.approvalMaker.signatures == 1)
    }

    /// Two computers are sent the same bytes, never a statement built again.
    @Test func everyComputerGetsTheStoredBytes() async throws {
        let phone = try TapPhone()
        try await phone.make()
        var sent: [Any] = []
        for session in 1...2 {
            let client = ConfigConsentClient()
            await client.setSession(UInt64(session))
            await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
            await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
            await client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
            await phone.follow(client)
            // The tap key's own signature is made anew for each computer. Unlike the stored one, making it asks nobody.
            let request = try #require(await client.calls(.tapKeyRegister).first)
            sent.append(request.filter { $0.key != "tap_key_signature" })
        }
        #expect(sameJSON(sent[0], sent[1]))
    }

    @Test func aKeyThatIsThereIsNotRegisteredAgain() async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.script(.tapKeyStatus, try TapKeySamples.reply("registered"))
        await phone.follow(client)
        #expect(await client.calls(.tapKeyRegister).isEmpty)
        #expect(await phone.tap.current(computerID: TapPhone.computer, client: client) != nil)
        // Nothing more is asked over the same session.
        await phone.again(client)
        #expect(await client.calls(.tapKeyStatus).count == 1)
        #expect(try await phone.lines() == ["held"])
    }

    @Test func anotherKeyOnTheComputerIsReplaced() async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.script(.tapKeyStatus, try TapKeySamples.reply("registered", fingerprint: String(repeating: "ab", count: 32)))
        await client.script(.tapKeyRegister, try TapKeySamples.reply("replaced"))
        await phone.follow(client)
        #expect(await client.calls(.tapKeyRegister).count == 1)
        #expect(phone.registration() != nil)
        #expect(try await phone.lines() == ["registered"])
    }

    @Test func anOlderComputerIsAskedNothingUntilItOffersTheOperation() async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.setNotOffered([.tapKeyStatus, .tapKeyRegister])
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
        await phone.registry.sessionReady(computerID: TapPhone.computer, client: client)
        await phone.again(client)
        await phone.again(client)
        #expect(await client.requests.map(\.method) == ["callosum.consent_key_status"])
        #expect(phone.registration() == nil)
        #expect(try await phone.lines() == ["notOffered"])

        // The computer is updated during the session. The consent key's
        // registration stands, so only the tap key is asked about.
        await client.setNotOffered([])
        await client.changeCatalog()
        await client.finishEvents()
        await phone.registry.followSessions(computerID: TapPhone.computer, client: client)
        #expect(await client.calls(.consentKeyStatus).count == 1)
        #expect(await client.calls(.tapKeyRegister).count == 1)
        #expect(phone.registration() != nil)
    }

    /// No connection makes the key.
    @Test func aPhoneWithoutTheKeyAsksNothing() async throws {
        let phone = try TapPhone()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        await phone.follow(client)
        #expect(await client.requests.map(\.method) == ["callosum.consent_key_status"])
        #expect(phone.tapMaker.keysMade == 0)
        #expect(!phone.tap.hasKey)
        #expect(try await phone.lines() == ["noKey"])

        // Made during the session, it's registered on request without waiting
        // for the next one.
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
        try await phone.make()
        await phone.again(client)
        #expect(phone.registration() != nil)
    }

    enum Unconfirmed: String, CaseIterable, Sendable { case notOffered, unreadable, otherPhone, refused }

    @Test(arguments: Unconfirmed.allCases)
    func withoutAConfirmedConsentKeyNothingIsAsked(_ why: Unconfirmed) async throws {
        let phone = try TapPhone()
        try await phone.make()
        let client = ConfigConsentClient()
        switch why {
        case .notOffered: await client.setOffersConsentKeys(false)
        case .unreadable: await client.script(.consentKeyStatus, .lost)
        case .otherPhone:
            var reply = try #require(ConfigConsentSamples.keyCases()["status_registered"]?["reply"] as? [String: String])
            reply["device_fingerprint"] = String(repeating: "ab", count: 16)
            await client.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(reply)))
        case .refused:
            await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_none"))
            await client.script(.consentKeyRegister, .refusal("forbidden"))
        }
        await phone.follow(client)
        #expect(phone.registry.registration(computerID: TapPhone.computer) == nil)
        #expect(await client.calls(.tapKeyStatus).isEmpty)
        #expect(await client.calls(.tapKeyRegister).isEmpty)
        #expect(phone.registration() == nil)
    }

    // MARK: A lost reply

    @Test(arguments: [true, false])
    func aLostReplyIsSettledWithoutSendingAgain(recorded: Bool) async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, .lost)
        if recorded {
            // The registration is the third request.
            await client.record(effect: "effect-2", ConfigConsentSamples.bare(try TapKeySamples.object("registered")))
        } else {
            await client.script(.tapKeyStatus, try TapKeySamples.reply("registered"))
        }
        await phone.follow(client)
        #expect(await client.calls(.tapKeyRegister).count == 1)
        #expect(await client.calls(.tapKeyStatus).count == (recorded ? 1 : 2))
        #expect(phone.registration() != nil)
        #expect(try await phone.lines() == ["registered"])
    }

    @Test func aLostReplyThatStaysUnknownWaitsForTheNextSession() async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, .lost)
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
        await phone.follow(client)
        await phone.again(client)
        #expect(await client.calls(.tapKeyRegister).count == 1)
        #expect(await client.calls(.tapKeyStatus).count == 2)
        #expect(phone.registration() == nil)
        #expect(try await phone.lines() == ["unconfirmed"])

        await nextSession(phone, client)
        #expect(await client.calls(.tapKeyRegister).count == 2)
        #expect(phone.registration()?.session == 2)
    }

    private func nextSession(_ phone: TapPhone, _ client: ConfigConsentClient) async {
        await client.setSession(2)
        if let reply = try? ConfigConsentKeyTests.reply("status_registered") { await client.script(.consentKeyStatus, reply) }
        await phone.registry.sessionReady(computerID: TapPhone.computer, client: client)
        await phone.again(client)
    }

    // MARK: Refusals

    /// Every refusal except the two about the consent key ends the attempts
    /// for the session, also one with a code this app doesn't know.
    @Test(arguments: [
        ("tap_key_refused", "signature", "refused tap_key_refused signature"),
        ("tap_key_refused", "something_new", "refused tap_key_refused other"),
        ("tap_key_refused", nil, "refused tap_key_refused"),
        ("tap_key_invalid", nil, "refused tap_key_invalid"),
        ("tap_key_unavailable", nil, "refused tap_key_unavailable"),
        // The reason counts only with its own code.
        ("brand_new_code", "no_approval_key", "refused brand_new_code"),
    ] as [(String, String?, String)])
    func aRefusalEndsTheAttemptsForTheSession(code: String, reason: String?, line: String) async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, reason.map { .refusalFor(code, reason: $0) } ?? .refusal(code))
        await phone.follow(client)
        await phone.again(client)
        #expect(await client.calls(.consentKeyStatus).count == 1)
        #expect(await client.calls(.tapKeyStatus).count == 1)
        #expect(await client.calls(.tapKeyRegister).count == 1)
        #expect(phone.registration() == nil)
        // The consent key isn't in question, and the tap key itself stays.
        #expect(phone.registry.registration(computerID: TapPhone.computer) != nil)
        #expect(phone.storedItem != nil)
        #expect(try await phone.lines() == [line])

        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
        await nextSession(phone, client)
        #expect(phone.registration() != nil)
    }

    @Test(arguments: ["no_approval_key", "other_approval_key"])
    func aComputerWithoutTheConsentKeyGetsThatOneOnceMoreAndThenTheTapKey(reason: String) async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, .refusalFor("tap_key_refused", reason: reason))
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_none"))
        await client.onNextRequest(.consentKeyRegister) { [registry = phone.registry] in
            #expect(registry.registration(computerID: ConfigConsentKeyTests.computer) == nil,
                    "the refused registration still counts")
        }
        await client.script(.consentKeyRegister, try ConfigConsentKeyTests.reply("register"))
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
        await phone.follow(client)
        #expect(await client.requests.map(\.method) == [
            "callosum.consent_key_status", "callosum.tap_key_status", "callosum.tap_key_register",
            "callosum.consent_key_status", "callosum.consent_key_register",
            "callosum.tap_key_status", "callosum.tap_key_register",
        ])
        #expect(phone.registration() != nil)
        #expect(try await phone.lines() == ["refused tap_key_refused \(reason)", "registered"])
    }

    /// A computer whose status says that it has the consent key, and which
    /// refuses the tap key for want of it, is asked no third time.
    @Test func theConsentKeyIsReadAgainAtMostOnceForEachSession() async throws {
        let (phone, client) = try await phoneAndComputer()
        for _ in 0..<5 {
            await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
            await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
            await client.script(.tapKeyRegister, .refusalFor("tap_key_refused", reason: "no_approval_key"))
        }
        await phone.follow(client)
        await phone.again(client)
        #expect(await client.calls(.consentKeyStatus).count == 2)
        #expect(await client.calls(.tapKeyRegister).count == 2)
        // Even when the consent key is read again for another reason.
        await phone.registry.sessionReady(computerID: TapPhone.computer, client: client)
        await phone.again(client)
        #expect(await client.calls(.consentKeyStatus).count == 3)
        #expect(await client.calls(.tapKeyRegister).count == 2)

        await nextSession(phone, client)
        #expect(await client.calls(.tapKeyRegister).count == 4, "a new session may try once more")
        #expect(phone.registration() == nil)
    }

    // MARK: Whose answer it is, and for how long

    @Test(arguments: ["computer", "device_fingerprint", "pairing_id", "fingerprint", "extra", "state"], [true, false])
    func aReplyThatIsntForThisRegistrationCountsForNothing(member: String, onStatus: Bool) async throws {
        let (phone, client) = try await phoneAndComputer()
        var reply = try TapKeySamples.object("registered")
        let line: String
        let unreadable = onStatus ? "statusUnreadable" : "unconfirmed"
        switch member {
        case "computer": (reply[member], line) = (String(repeating: "02", count: 32), "otherComputer")
        case "device_fingerprint": (reply[member], line) = (String(repeating: "ab", count: 16), "otherPhone")
        case "pairing_id": (reply[member], line) = ("0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:2", "otherPairing")
        case "fingerprint": (reply[member], line) = ("short", "\(unreadable) fingerprint")
        // Members and states that the consent key's replies may have.
        case "extra":
            reply["fleet_records"] = true
            reply["fleet_since_ms"] = 100
            line = "\(unreadable) members"
        default:
            reply = try TapKeySamples.object(onStatus ? "replaced" : "none")
            line = "\(unreadable) state"
        }
        if !onStatus { await client.script(.tapKeyStatus, try TapKeySamples.reply("none")) }
        await client.script(onStatus ? .tapKeyStatus : .tapKeyRegister, .body(ConfigConsentSamples.bare(reply)))
        await phone.follow(client)
        #expect(await client.calls(.tapKeyRegister).count == (onStatus ? 0 : 1))
        #expect(phone.registration() == nil)
        #expect(try await phone.lines() == [line])
    }

    /// The session ends while the computer answers: nothing is sent after
    /// that, and nothing that was answered counts.
    @Test(arguments: [FedOperation.tapKeyStatus, .tapKeyRegister])
    func aSessionThatEndsInBetweenKeepsNothing(during method: FedOperation) async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
        await client.onNextRequest(method) { [registry = phone.registry] in
            await client.setSession(nil)
            registry.sessionEnded(computerID: ConfigConsentKeyTests.computer)
        }
        await phone.follow(client)
        #expect(await client.calls(.tapKeyRegister).count == (method == .tapKeyStatus ? 0 : 1))
        #expect(phone.registration() == nil)
        #expect(try await phone.lines().isEmpty)
    }

    @Test func aRegistrationCountsOnlyWithTheConsentKeysOwn() async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.script(.tapKeyStatus, try TapKeySamples.reply("registered"))
        await phone.follow(client)
        let kept = try #require(phone.registration())
        #expect(await phone.tap.current(computerID: TapPhone.computer, client: client) == kept)
        await client.setSession(2)
        #expect(await phone.tap.current(computerID: TapPhone.computer, client: client) == nil)
        await client.setSession(1)
        #expect(await phone.tap.current(computerID: TapPhone.computer, client: client) == kept)

        // The consent key is read again over the same session: until the tap
        // key is, too, nothing says that the computer still has it.
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        await phone.registry.sessionReady(computerID: TapPhone.computer, client: client)
        #expect(phone.registration() == nil)
        await client.script(.tapKeyStatus, try TapKeySamples.reply("registered"))
        await phone.again(client)
        #expect(phone.registration() == kept)

        phone.registry.forgetAll()
        #expect(phone.registration() == nil)
        // A registration kept from before names a key that is gone.
        try phone.tap.forget()
        #expect(phone.tap.signer(for: kept) == nil)
    }

    /// The keychain can refuse the deletion, and nobody asks a second time. The key then signs nothing any more, also after
    /// a restart, and goes at the next chance.
    @Test func aKeyThatShouldBeGoneSignsNothing() async throws {
        let phone = try TapPhone()
        try await phone.make()
        let name = "tap-key-owed-\(UUID().uuidString)"
        let settings = try #require(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        let refuses = Mutex(true)
        func store() -> TapKeyStore {
            TapKeyStore(keychain: phone.tapStore.keychain, maker: phone.tapMaker, approvalKeys: phone.approvalKeys,
                        deleteStored: { [stored = phone.tapStore.deleteStored] in
                            refuses.withLock { $0 } ? errSecInteractionNotAllowed : stored()
                        }, owed: .kept(in: settings))
        }
        #expect(try store().load() != nil)
        #expect(throws: SecretFault.self) { try store().delete() }
        #expect(phone.storedItem != nil)
        #expect(throws: SecretFault.self) { try store().load() }
        refuses.withLock { $0 = false }
        #expect(try store().load() == nil)
        #expect(phone.storedItem == nil)
        #expect(!TapKeyStore.OwedDeletion.kept(in: settings).isOwed())
    }

    /// The report a person can share has the step and nothing else.
    @Test func theSharedReportHasTheStepOnly() async throws {
        let (phone, client) = try await phoneAndComputer()
        await client.script(.tapKeyStatus, .refusal("private_words"))
        await phone.follow(client)
        #expect(try await phone.lines() == ["statusUnreadable refused private_words"])
        guard case let .report(bytes, _) = await ConnectionReport.build(from: phone.log) else {
            Issue.record("no report")
            return
        }
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(text.contains(#""event":"tapKey","fields":{"computer":"Computer 1","step":"statusUnreadable"}"#))
        #expect(!text.contains("private_words"))
    }
}

/// Callosum's own recording of the second key: what it signs, and the replies to
/// an iPhone. The recorded second keys are made of 32 equal bytes, so a phone
/// that makes the same key reads the replies exactly as they were recorded.
@MainActor
struct TapKeyRecordingTests {
    private static let seed: UInt8 = 0x71

    private static func cases() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/tap-key-vectors-v1.0/cases.json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func iPhone(_ name: String) throws -> [String: Any] {
        let paired = try #require(try cases()["paired"] as? [[String: Any]])
        return try #require(paired.first { $0["device"] as? String == "phone" && $0["name"] as? String == name }, "\(name)")
    }

    /// The reply or the refusal of a recorded call.
    private static func reply(_ name: String) throws -> ConfigConsentClient.Reply {
        let recorded = try iPhone(name)
        if let reply = recorded["reply"] as? [String: Any] { return .body(ConfigConsentSamples.bare(reply)) }
        let error = try #require(recorded["error"] as? [String: Any])
        let code = try #require(error["code"] as? String)
        guard let detail = error["detail"] as? [String: Any] else { return .refusal(code) }
        return .refusalFor(code, reason: try #require(detail["reason"] as? String))
    }

    @Test func theStatementsAreTheOnesThisPhoneBuilds() throws {
        let statements = try #require(try Self.cases()["statements"] as? [[String: Any]])
        try #require(statements.count == 2)
        for recorded in statements {
            let text = try #require(recorded["statement_text"] as? String)
            let params = try #require(recorded["params"] as? [String: String])
            #expect(params["statement"] == Base64URL.encode(Data(text.utf8)))
            let statement = try #require(TapKeyStatement(bytes: Data(text.utf8)))
            #expect(statement.canonicalBytes == Data(text.utf8))
            #expect(Base64URL.encode(statement.tapPublicKey) == recorded["second_public_key_b64url"] as? String)
            #expect(ConfigConsentKeyStore.fingerprint(publicKey: statement.tapPublicKey)
                == recorded["second_key_fingerprint"] as? String)
            // The other statement is signed by a desktop app's RSA key, which no iPhone has.
            guard recorded["first_key_form"] as? String == "p256_sec1" else { continue }
            let firstKey = try #require((recorded["first_public_key_b64url"] as? String).flatMap(Base64URL.decode))
            #expect(statement.approvalKeyFingerprint == ConfigConsentKeyStore.fingerprint(publicKey: firstKey))
            #expect(SecretSignature.isValid(try #require(params["signature"].flatMap(Base64URL.decode)),
                                            for: Data(text.utf8), publicKey: firstKey))
            #expect(SecretSignature.isValid(try #require(params["tap_key_signature"].flatMap(Base64URL.decode)),
                                            for: Data(text.utf8), publicKey: statement.tapPublicKey))
        }
    }

    @Test(arguments: [("status_none", "registered"), ("status_none", "the_same_key_again"), ("status_registered", nil)]
        as [(String, String?)])
    func itsRepliesConfirmTheKey(_ status: String, _ registration: String?) async throws {
        let phone = try TapPhone(tapSeed: Self.seed)
        try await phone.make()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        await client.script(.tapKeyStatus, try Self.reply(status))
        if let registration { await client.script(.tapKeyRegister, try Self.reply(registration)) }
        await phone.follow(client)

        #expect(phone.registration()?.keyFingerprint == (try phone.tapStore.load()?.fingerprint))
        #expect(phone.registration() != nil)
        let sent = await client.calls(.tapKeyRegister)
        #expect(sent.count == (registration == nil ? 0 : 1))
        let recorded = try #require(try Self.iPhone("registered")["request"] as? [String: Any])
        let params = try #require(recorded["params"] as? [String: Any])
        for request in sent { #expect(Set(request.keys) == Set(params.keys)) }
    }

    @Test func aNewKeyReplacesTheOldOne() async throws {
        let phone = try TapPhone(tapSeed: 0x72)
        try await phone.make()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        await client.script(.tapKeyStatus, try Self.reply("status_registered"))
        await client.script(.tapKeyRegister, try Self.reply("replaced"))
        await phone.follow(client)
        #expect(await client.calls(.tapKeyRegister).count == 1)
        #expect(phone.registration() != nil)
    }

    @Test(arguments: [
        ("another_member", "tap_key_invalid"), ("a_statement_that_is_not_canonical", "tap_key_invalid"),
        ("the_first_key_as_the_second", "tap_key_invalid"), ("a_chain_from_an_iphone", "tap_key_invalid"),
        ("signature", "tap_key_refused signature"), ("unavailable", "tap_key_unavailable"),
        ("no_tap_key_signature", "tap_key_invalid"), ("tap_key_signature", "tap_key_refused tap_key_signature"),
    ])
    func aRefusalLeavesTheKeyUnconfirmed(_ name: String, _ line: String) async throws {
        let phone = try TapPhone(tapSeed: Self.seed)
        try await phone.make()
        let client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        await client.script(.tapKeyStatus, try Self.reply("status_none"))
        await client.script(.tapKeyRegister, try Self.reply(name))
        await phone.follow(client)
        #expect(phone.registration() == nil && phone.storedItem != nil)
        #expect(try await phone.lines() == ["refused \(line)"])
    }
}

import CryptoKit
import Darwin
import Foundation
import Observation
import Synchronization
import Testing
@testable import Alfonso

/// The producer's keys and envelopes for version 2 pushes, from the sealed
/// payload corpus held in the test fixtures.
///
/// Conformance envelopes come from here: CryptoKit chooses HPKE's ephemeral
/// key itself, so locally sealed behaviour fixtures cannot prove agreement
/// with the producer's wire format.
enum AuthenticatedPushFixtures {
    static func corpus() throws -> PushVectorCorpus.Corpus {
        switch try PushVectorCorpus.load() {
        case .absent:
            return try #require(nil, "producer corpus missing at \(PushVectorCorpus.url.path)")
        case let .valid(corpus):
            return corpus
        }
    }

    static func envelope(_ name: String) throws -> Data {
        let vector = try #require(try corpus().cases.first { $0.name == name }, "corpus case \(name) is absent")
        return try Data(validatingHex: vector.envelopeHex)
    }

    /// The phone's recipient key every corpus envelope is sealed to.
    static func phoneKey() throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: Data(validatingHex: corpus().keys.phoneRecipient.privateKeyHex))
    }

    /// A corpus key pair as a stored sender key, with the producer's own key id.
    static func senderKey(
        _ pair: KeyPath<PushVectorCorpus.Keys, PushVectorCorpus.KeyPair>,
        state: PushSenderKey.State = .current
    ) throws -> PushSenderKey {
        let fixture = try corpus().keys[keyPath: pair]
        return PushSenderKey(
            keyID: try Data(validatingHex: try #require(fixture.keyIDHex)),
            publicKey: try Data(validatingHex: fixture.publicKeyHex),
            state: state)
    }

    /// The computer whose key sealed the corpus's valid version 2 envelope.
    static func macComputer(id: String = "aa".repeated(32), machineID: String? = "machine-from-hello")
        throws -> PushSenderComputer
    {
        PushSenderComputer(computerID: id, machineID: machineID, keys: [try senderKey(\.macSender)])
    }

    /// A computer holding only a key that sealed nothing in the corpus.
    static func otherComputer(id: String = "bb".repeated(32)) throws -> PushSenderComputer {
        PushSenderComputer(computerID: id, machineID: "other-machine", keys: [try senderKey(\.imposter)])
    }

    /// A replay store in a fresh temporary folder.
    static func freshMarks(capacity: Int = 4000) -> PushReplayMarks {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("replay-\(UUID().uuidString)", isDirectory: true)
        return PushReplayMarks(fileURL: folder.appendingPathComponent("marks.json"), capacity: capacity)
    }
}

/// Local version 2 envelopes for downstream behaviour, not wire conformance.
/// Each test instance owns its recipient, sender-key item and replay marks;
/// no test needs the phone's shared Keychain items to make a push open.
final class AuthenticatedPushHarness {
    let phone = Curve25519.KeyAgreement.PrivateKey()
    let sender = Curve25519.KeyAgreement.PrivateKey()
    let computerID = "ab".repeated(32)
    let marks = AuthenticatedPushFixtures.freshMarks()
    private let store = PushSenderKeyStore(
        service: "io.cortexkit.alfonso.tests.push-harness.\(UUID().uuidString)", accessGroup: nil)
    private var stamp: Int64 = 0

    deinit { try? store.retain(only: []) }

    func computers() throws -> [PushSenderComputer] {
        try store.replaceKeys([
            PushSenderKey(
                keyID: SealedPushPayload.keyID(for: sender.publicKey),
                publicKey: sender.publicKey.rawRepresentation, state: .current),
        ], forComputer: computerID)
        return try store.computers()
    }

    /// Synthetic events advance even when a test sends the same record again.
    func plaintext(_ fields: [String: Any]) throws -> Data {
        var fields = fields
        stamp += 1
        fields[PushPayloadKeys.eventAtMs] = stamp
        return try JSONSerialization.data(withJSONObject: fields)
    }

    func seal(_ plaintext: Data, to recipient: Curve25519.KeyAgreement.PublicKey? = nil) throws -> Data {
        let header = Data([SealedPushPayload.authenticatedModeVersion])
            + SealedPushPayload.keyID(for: sender.publicKey)
        var sealer = try HPKE.Sender(
            recipientKey: recipient ?? phone.publicKey,
            ciphersuite: SealedPushPayload.ciphersuite,
            info: SealedPushPayload.authenticatedInfo,
            authenticatedBy: sender)
        return try header + sealer.encapsulatedKey + sealer.seal(plaintext, authenticating: header)
    }

    func open(_ blob: Data, keys: [Curve25519.KeyAgreement.PrivateKey]? = nil) throws -> Data {
        let outcome = AppPushOpening.open(
            blob, sealingKeys: { keys ?? [self.phone] }, senderComputers: { try self.computers() }, marks: marks)
        if case let .opened(plaintext, _) = outcome { return plaintext }
        Issue.record("the authenticated fixture was not accepted: \(outcome)")
        throw SealedPushPayload.OpenFailure.authenticationFailed
    }

    func service(keys: (() throws -> [Curve25519.KeyAgreement.PrivateKey])? = nil) -> NotificationService {
        NotificationService(
            sealingKeys: keys ?? { [self.phone] }, senderComputers: { try self.computers() },
            replayMarks: { self.marks })
    }
}

extension String {
    func repeated(_ count: Int) -> String { String(repeating: self, count: count) }
}

/// The paired computers' sender keys, in a Keychain store the extension reads.
@Suite(.serialized)
struct PushSenderKeyStoreTests {
    private func store() -> PushSenderKeyStore {
        PushSenderKeyStore(
            service: "io.cortexkit.alfonso.tests.sender-keys.\(UUID().uuidString)", accessGroup: nil)
    }

    private func purge(_ store: PushSenderKeyStore) {
        try? store.retain(only: [])
    }

    @Test func aComputersKeysAreStoredAndReplacedWhole() throws {
        let store = store()
        defer { purge(store) }
        let computer = "AA".repeated(32)
        let mac = try AuthenticatedPushFixtures.senderKey(\.macSender)
        let next = try AuthenticatedPushFixtures.senderKey(\.imposter, state: .next)

        try store.replaceKeys([mac, next], forComputer: computer)
        try store.recordMachineID("machine-a", forComputer: computer)
        let stored = try #require(try store.computer(computer))
        // Stored under the key's lowercase spelling, as `PairedComputer.id`.
        #expect(stored.computerID == "aa".repeated(32))
        #expect(stored.keys == [mac, next])
        #expect(stored.machineID == "machine-a")

        try store.replaceKeys([next], forComputer: computer)
        let replaced = try #require(try store.computer(computer))
        #expect(replaced.keys == [next], "a replacement added to the old set instead of replacing it")
        #expect(replaced.machineID == "machine-a", "replacing the keys lost the machine ID")
    }

    /// A key whose id is not the digest of its public key could never verify a
    /// push naming that id, and would let one listing claim another key's id.
    @Test func aSenderKeyWhoseIDIsNotItsDigestIsRefused() throws {
        let store = store()
        defer { purge(store) }
        let computer = "aa".repeated(32)
        let mac = try AuthenticatedPushFixtures.senderKey(\.macSender)
        let imposter = try AuthenticatedPushFixtures.senderKey(\.imposter)
        try store.replaceKeys([mac], forComputer: computer)

        let mislabelled = PushSenderKey(keyID: imposter.keyID, publicKey: mac.publicKey, state: .next)
        #expect(throws: PushSenderKeyStore.Failure.keyIDMismatch) {
            try store.replaceKeys([imposter, mislabelled], forComputer: computer)
        }
        let short = PushSenderKey(keyID: mac.keyID, publicKey: mac.publicKey.prefix(31), state: .current)
        #expect(throws: PushSenderKeyStore.Failure.invalidPublicKey) {
            try store.replaceKeys([short], forComputer: computer)
        }
        #expect(try store.computer(computer)?.keys == [mac], "a refused set replaced the stored one")
    }

    @Test func firstConnectionUpdatesAlreadyDisplayedComputerLabels() throws {
        let store = store()
        defer { purge(store) }
        let suite = "io.cortexkit.alfonso.tests.paired-labels.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = "aa".repeated(32), b = "bb".repeated(32)
        let names = [a: "Studio", b: "Studio"]
        func labels() -> ComputerDisplayNames {
            ComputerDisplayNames(names: names, machineIDs: ComputerMachineIDs.load(defaults))
        }
        try #require(ComputerMachineIDs.record("1".repeated(32), forComputer: a, defaults: defaults, senderKeys: store))
        let changed = Mutex(false)
        let displayed = withObservationTracking { labels() } onChange: { changed.withLock { $0 = true } }
        #expect(displayed.label(for: a) == "Studio · Key aaaaaaaa")
        try #require(ComputerMachineIDs.record("2".repeated(32), forComputer: b, defaults: defaults, senderKeys: store))
        #expect(changed.withLock { $0 }, "The open page did not hear about the second computer’s first connection")
        #expect(labels().label(for: a) == "Studio · 11111111")
        #expect(labels().label(for: b) == "Studio · 22222222")
        let removed = Mutex(false)
        _ = withObservationTracking { labels() } onChange: { removed.withLock { $0 = true } }
        ComputerMachineIDs.retain(only: [a], defaults: defaults, senderKeys: store)
        #expect(removed.withLock { $0 })
        #expect(labels().label(for: a) == "Studio · Key aaaaaaaa")
    }

    /// The machine ID is recorded beside the keys wherever the app records it
    /// from a computer's hello, including when its own defaults already hold
    /// it, so a failed Keychain write is repaired on the next hello.
    @Test func aRecordedMachineIDReachesTheSenderKeyStore() throws {
        let store = store()
        defer { purge(store) }
        let suite = "io.cortexkit.alfonso.tests.machine-ids.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let computer = "aa".repeated(32)
        let mac = try AuthenticatedPushFixtures.senderKey(\.macSender)
        try store.replaceKeys([mac], forComputer: computer)

        defaults.set([computer: "machine-a"], forKey: ComputerMachineIDs.defaultsKey)
        let changed = ComputerMachineIDs.record(
            "machine-a", forComputer: computer, defaults: defaults, senderKeys: store)
        #expect(!changed)
        #expect(try store.computer(computer)?.machineID == "machine-a",
                "the extension never learns the machine ID a verified push must match")
        #expect(try store.computer(computer)?.keys == [mac], "recording a machine ID lost the keys")
    }

    /// A computer keeps the ID of its first hello. It can't take another
    /// one's later, neither in the app nor for its alerts. Only a new pairing
    /// starts anew.
    @Test func aLaterHelloNeverReplacesTheMachineID() throws {
        let store = store()
        defer { purge(store) }
        let suite = "io.cortexkit.alfonso.tests.machine-ids.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let computer = "aa".repeated(32)
        func says(_ machineID: String) -> Bool {
            ComputerMachineIDs.record(machineID, forComputer: computer, defaults: defaults, senderKeys: store)
        }
        func expect(_ machineID: String, named isKept: Bool) throws {
            #expect(ComputerMachineIDs.load(defaults) == [computer: machineID])
            #expect(try store.computer(computer)?.machineID == machineID)
            #expect(ComputerMachineIDs.changed(defaults) == (isKept ? [] : [computer]))
        }
        #expect(says("machine-a"))
        try expect("machine-a", named: true)
        #expect(!says("machine-b"))
        try expect("machine-a", named: false)
        #expect(!says("machine-a"))
        try expect("machine-a", named: true)

        // One of the two places can be lost. The other one still decides.
        defaults.removeObject(forKey: ComputerMachineIDs.defaultsKey)
        #expect(says("machine-b"))
        try expect("machine-a", named: false)
        try store.retain(only: [])
        #expect(!says("machine-b"))
        try expect("machine-a", named: false)

        ComputerMachineIDs.retain(only: [], defaults: defaults, senderKeys: store)
        #expect(ComputerMachineIDs.changed(defaults).isEmpty)
        #expect(says("machine-b"))
        try expect("machine-b", named: true)
    }

    /// Removing a computer from the paired list goes through the same call
    /// that forgets its machine ID, and that call forgets its sender keys, so
    /// pushes sealed by a removed computer stop opening.
    @Test func forgettingAComputerForgetsItsSenderKeys() throws {
        let store = store()
        defer { purge(store) }
        let suite = "io.cortexkit.alfonso.tests.machine-ids.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kept = "aa".repeated(32)
        let removed = "bb".repeated(32)
        try store.replaceKeys([try AuthenticatedPushFixtures.senderKey(\.macSender)], forComputer: kept)
        try store.replaceKeys([try AuthenticatedPushFixtures.senderKey(\.imposter)], forComputer: removed)

        ComputerMachineIDs.retain(only: [kept], defaults: defaults, senderKeys: store)
        #expect(try store.computers().map(\.computerID) == [kept],
                "a removed computer's sender keys were kept, so its pushes still open")
    }

    /// Code that names no store writes the one bound for the test, which is
    /// how settings loads deep inside a test stay off the shared item.
    @Test func codeNamingNoStoreWritesTheBoundStore() throws {
        let store = store()
        defer { purge(store) }
        let suite = "io.cortexkit.alfonso.tests.machine-ids.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let computer = "aa".repeated(32)
        try PushSenderKeyStore.$injected.withValue(store) {
            ComputerMachineIDs.record("machine-a", forComputer: computer, defaults: defaults)
            let recorded = try store.computer(computer)?.machineID
            #expect(recorded == "machine-a", "a record naming no store went past the bound one")
            ComputerMachineIDs.retain(only: [], defaults: defaults)
            let left = try store.computers()
            #expect(left.isEmpty, "a retain naming no store went past the bound one")
        }
    }

    /// Every test under the stored-settings suite, which saves the paired list,
    /// runs with a store of its own in place of the shared item.
    @Test func theStoredSettingsSuiteBindsATestStore() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("StoredFedSettingsTests.swift"),
            encoding: .utf8)
        #expect(source.contains("@Suite(\"stored fed settings\", .serialized, .isolatedSenderKeys)"))
    }

    /// The paired list's save is the path that forgets computers, and it goes
    /// through `ComputerMachineIDs.retain`, which takes the shared store.
    @Test func savingThePairedListForgetsRemovedComputersThroughRetain() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Fed/PairedComputers.swift"),
            encoding: .utf8)
        #expect(source.contains("ComputerMachineIDs.retain(only: Set(computers.map(\\.id)))"))
        #expect(source.contains("senderKeys: PushSenderKeyStore = .current"))
    }
}

/// Opening version 2 envelopes against the keys stored per computer.
struct AuthenticatedPushOpenerTests {
    @Test func aPushFromAStoredComputerOpensAndNamesIt() throws {
        let mac = try AuthenticatedPushFixtures.macComputer()
        let other = try AuthenticatedPushFixtures.otherComputer()
        let opened = try AuthenticatedPushOpener.open(
            AuthenticatedPushFixtures.envelope("ep-valid-auth-mode"),
            trying: [AuthenticatedPushFixtures.phoneKey()],
            senders: [other, mac])
        #expect(opened.sender == .computer(mac))
        #expect(opened.sender.routeComputerID == mac.computerID)
        #expect(opened.plaintext == Data(try AuthenticatedPushFixtures.corpus().plaintextUTF8.utf8))
    }

    /// Both rotation slots are tried, each with its own recipient, as for v1.
    @Test func eitherSealingKeySlotOpensAnAuthenticatedPush() throws {
        let opened = try AuthenticatedPushOpener.open(
            AuthenticatedPushFixtures.envelope("ep-valid-auth-mode"),
            trying: [Curve25519.KeyAgreement.PrivateKey(), AuthenticatedPushFixtures.phoneKey()],
            senders: [AuthenticatedPushFixtures.macComputer()])
        #expect(opened.sender.routeComputerID == "aa".repeated(32))
    }

    @Test func aKeyNoComputerHoldsIsRefused() throws {
        let blob = try AuthenticatedPushFixtures.envelope("ep-valid-auth-mode")
        let phone = try AuthenticatedPushFixtures.phoneKey()
        #expect(throws: AuthenticatedPushRefusal.unknownSenderKey) {
            try AuthenticatedPushOpener.open(
                blob, trying: [phone], senders: [AuthenticatedPushFixtures.otherComputer()])
        }
        #expect(throws: AuthenticatedPushRefusal.unknownSenderKey) {
            try AuthenticatedPushOpener.open(blob, trying: [phone], senders: [])
        }
    }

    /// A computer restored from another's backup holds the same key. The push
    /// is genuine, so it opens, but names no single computer to route to.
    @Test func aKeyTwoComputersHoldOpensAsUnknownOrigin() throws {
        let first = try AuthenticatedPushFixtures.macComputer(id: "aa".repeated(32))
        let restored = try AuthenticatedPushFixtures.macComputer(id: "cc".repeated(32))
        let opened = try AuthenticatedPushOpener.open(
            AuthenticatedPushFixtures.envelope("ep-valid-auth-mode"),
            trying: [AuthenticatedPushFixtures.phoneKey()],
            senders: [first, restored])
        #expect(opened.sender == .shared([first, restored]))
        #expect(opened.sender.routeComputerID == nil)
    }

    /// A stored key whose id matches but whose seal doesn't verify opens
    /// nothing: the key id only selects the key, the HPKE tag decides.
    @Test func aStoredKeyThatDoesNotVerifyOpensNothing() throws {
        let phone = try AuthenticatedPushFixtures.phoneKey()
        for name in ["ep-reject-wrong-sender-static", "ep-reject-tampered-ciphertext"] {
            #expect(throws: SealedPushPayload.OpenFailure.authenticationFailed) {
                try AuthenticatedPushOpener.open(
                    AuthenticatedPushFixtures.envelope(name), trying: [phone],
                    senders: [AuthenticatedPushFixtures.macComputer()])
            }
        }
    }
}

/// A sender key its computer stopped listing. An alert sealed with it can still
/// be on its way, so it opens for a week, and does nothing else.
struct RetiredSenderKeyTests {
    private let computer = "aa".repeated(32)
    private let clock = MovableClock()
    private let store: PushSenderKeyStore

    init() {
        store = PushSenderKeyStore(
            service: "io.cortexkit.alfonso.tests.retired-sender-keys.\(UUID().uuidString)", accessGroup: nil,
            now: { [clock] in clock.now })
    }

    /// Opens the envelope the `macSender` key sealed with what is stored now.
    private func open() throws -> AuthenticatedPushOpener.Opened {
        try AuthenticatedPushOpener.open(
            AuthenticatedPushFixtures.envelope("ep-valid-auth-mode"), trying: [AuthenticatedPushFixtures.phoneKey()],
            senders: store.computers(), now: clock.now)
    }

    @Test(arguments: [false, true])
    func aKeyNoLongerListedOpensForSevenDays(_ emptyListing: Bool) async throws {
        defer { try? store.retain(only: []) }
        let mac = try AuthenticatedPushFixtures.senderKey(\.macSender)
        let next = try AuthenticatedPushFixtures.senderKey(\.imposter)
        let listed = emptyListing ? [] : [next]
        try store.replaceKeys([mac], forComputer: computer)
        try store.replaceKeys(listed, forComputer: computer)
        #expect(try store.computer(computer)?.keys == listed)
        #expect(try store.computer(computer)?.retired.map(\.key) == [mac])

        // Another listing without it doesn't start the week again.
        clock.advance(days: 6)
        try store.replaceKeys(listed, forComputer: computer)
        clock.advance(days: 1)
        #expect(try open().sender.routeComputerID == computer)

        clock.advance(1)
        #expect(throws: AuthenticatedPushRefusal.unknownSenderKey) { try open() }
        #expect(try store.computer(computer)?.retired.count == 1, "nothing has cleaned up yet")
        try store.replaceKeys(listed, forComputer: computer)
        #expect(try store.computer(computer)?.retired == [])
    }

    @Test func aRetiredKeyIsNotAcknowledged() async throws {
        defer { try? store.retain(only: []) }
        let imposter = try AuthenticatedPushFixtures.senderKey(\.imposter)
        try store.replaceKeys([imposter], forComputer: computer)
        let core = SenderKeyCore(reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))])
        await PushSenderKeySync(store: store, sealingKeys: SealingKeyPhone().keys, pairedComputers: { nil })
            .sync(computerID: computer, client: core)
        #expect(try store.computer(computer)?.retired.map(\.key) == [imposter])
        #expect(await core.acknowledged == [[PushAuthVectorCorpus.macSenderKeyID]])
    }

    @Test func aKeyThatIsListedAgainIsAnOrdinaryKey() throws {
        defer { try? store.retain(only: []) }
        let mac = try AuthenticatedPushFixtures.senderKey(\.macSender)
        try store.replaceKeys([mac], forComputer: computer)
        try store.replaceKeys([], forComputer: computer)
        clock.advance(days: 3)
        try store.replaceKeys([mac], forComputer: computer)
        #expect(try store.computer(computer)?.keys == [mac])
        #expect(try store.computer(computer)?.retired == [])
        clock.advance(days: 30)
        #expect(try open().sender.routeComputerID == computer)

        // Missing once more, it has a whole week again.
        try store.replaceKeys([], forComputer: computer)
        clock.advance(days: 7)
        #expect(try open().sender.routeComputerID == computer)
    }

    @Test func unpairingForgetsRetiredKeysToo() throws {
        defer { try? store.retain(only: []) }
        try store.replaceKeys([try AuthenticatedPushFixtures.senderKey(\.macSender)], forComputer: computer)
        try store.replaceKeys([], forComputer: computer)
        try store.retain(only: [])
        #expect(throws: AuthenticatedPushRefusal.unknownSenderKey) { try open() }
        try store.replaceKeys([], forComputer: computer)
        #expect(try store.computer(computer)?.retired == [])
    }

    // MARK: A computer and its restored copy, which hold the same key

    private let copy = "cc".repeated(32)

    @Test func anAlertOfTheOneThatStillListsTheKeyKeepsItsSender() throws {
        defer { try? store.retain(only: []) }
        let mac = try AuthenticatedPushFixtures.senderKey(\.macSender)
        try store.replaceKeys([mac], forComputer: computer)
        try store.replaceKeys([mac], forComputer: copy)
        #expect(try open().sender.routeComputerID == nil, "either can have sent it")
        try store.replaceKeys([try AuthenticatedPushFixtures.senderKey(\.imposter)], forComputer: copy)
        #expect(try open().sender.routeComputerID == computer)
        // Neither lists it any more, so either can have sent it before.
        try store.replaceKeys([], forComputer: computer)
        #expect(try open().sender.routeComputerID == nil)
    }

    /// Whether the copy stops listing the shared key before or after the first
    /// computer was unpaired, the unpaired one's alerts stop opening with it.
    @Test(arguments: [false, true])
    func theKeyOfAnUnpairedComputerIsNotRetiredInItsCopy(_ stoppedBefore: Bool) throws {
        defer { try? store.retain(only: []) }
        let mac = try AuthenticatedPushFixtures.senderKey(\.macSender)
        let next = try AuthenticatedPushFixtures.senderKey(\.imposter)
        try store.replaceKeys([mac], forComputer: computer)
        try store.replaceKeys([mac], forComputer: copy)
        if stoppedBefore { try store.replaceKeys([next], forComputer: copy) }
        try store.retain(only: [copy])
        if !stoppedBefore {
            #expect(try open().sender.routeComputerID == copy, "the copy still uses it")
            try store.replaceKeys([next], forComputer: copy)
        }
        #expect(throws: AuthenticatedPushRefusal.unknownSenderKey) { try open() }
        // Its own keys are retired as ever.
        try store.replaceKeys([], forComputer: copy)
        #expect(try store.computer(copy)?.retired.map(\.key) == [next])
    }

    /// A phone's clock can be far ahead for a while.
    @Test func aClockThatWasFarAheadDoesNotKeepAKey() throws {
        defer { try? store.retain(only: []) }
        clock.advance(days: 365)
        try store.replaceKeys([try AuthenticatedPushFixtures.senderKey(\.macSender)], forComputer: computer)
        try store.replaceKeys([], forComputer: computer)
        #expect(try open().sender.routeComputerID == computer)
        clock.advance(days: -365)
        #expect(throws: AuthenticatedPushRefusal.unknownSenderKey) { try open() }
        try store.replaceKeys([], forComputer: computer)
        #expect(try store.computer(computer)?.retired == [])
    }

    @Test func aRecordOfAnEarlierVersionHasNeitherRetiredKeysNorATakenOne() throws {
        let record = try AuthenticatedPushFixtures.macComputer()
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        object["retired"] = nil
        object["heldByUnpaired"] = nil
        #expect(Set(object.keys) == ["computerID", "machineID", "keys"])
        let read = try JSONDecoder().decode(
            PushSenderComputer.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(read == record)
        #expect(read.retired.isEmpty && read.sealKeyTaken == nil)
    }
}

/// What a version 2 push must pass after it opens. Driven with the producer's
/// plaintext samples, which name records and carry stamps; the corpus's v2
/// envelope seals a plaintext that names neither.
struct AuthenticatedPushGateTests {
    private func sample(_ name: String) throws -> Data {
        try PushPlaintextVectorCorpus.bytes("\(name).jcs")
    }

    /// A sample with one field changed or removed, for the stamp's edge cases.
    private func sample(_ name: String, setting key: String, to value: Any?) throws -> Data {
        var fields = try #require(try JSONSerialization.jsonObject(with: sample(name)) as? [String: Any])
        fields[key] = value
        return try JSONSerialization.data(withJSONObject: fields)
    }

    private func opened(
        _ plaintext: Data, machineID: String? = "machine-from-hello"
    ) throws -> AuthenticatedPushOpener.Opened {
        AuthenticatedPushOpener.Opened(
            plaintext: plaintext,
            sender: .computer(try AuthenticatedPushFixtures.macComputer(machineID: machineID)))
    }

    private func refusal(_ body: () throws(AuthenticatedPushRefusal) -> PushSubject) -> AuthenticatedPushRefusal? {
        do {
            _ = try body()
            return nil
        } catch {
            return error
        }
    }

    @Test func aVerifiedPushPassesAndRaisesItsMark() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let subject = try AuthenticatedPushGate.check(
            opened(sample("ask-delivery")), requestIdentifier: "ask_pointer_only", marks: marks)
        #expect(subject == .ask("ask_pointer_only"))
        #expect(marks.mark(computerID: "aa".repeated(32), subject: .ask("ask_pointer_only")) == 1000)
    }

    /// Prefrontal stamps each push about a record strictly later than the last, so
    /// an equal or older stamp is a push delivered again.
    @Test func aStampNotNewerThanTheMarkIsRefused() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let delivery = try opened(sample("ask-delivery"))
        _ = try AuthenticatedPushGate.check(delivery, requestIdentifier: "ask_pointer_only", marks: marks)
        #expect(refusal { () throws(AuthenticatedPushRefusal) in
            try AuthenticatedPushGate.check(delivery, requestIdentifier: "ask_pointer_only", marks: marks)
        } == .replay)
        let update = try opened(sample("ask-thread-update"))
        _ = try AuthenticatedPushGate.check(update, requestIdentifier: "ask_pointer_only", marks: marks)
        #expect(refusal { () throws(AuthenticatedPushRefusal) in
            try AuthenticatedPushGate.check(delivery, requestIdentifier: "ask_pointer_only", marks: marks)
        } == .replay)
    }

    /// Silent pushes, retractions included, are checked the same way: a
    /// replayed retraction would clear a notification that is still current.
    @Test func silentPushesAreCheckedForReplayToo() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let retraction = try opened(sample("ask-retraction"))
        #expect(try AuthenticatedPushGate.check(retraction, requestIdentifier: nil, marks: marks)
                == .ask("ask_pointer_only"))
        #expect(refusal { () throws(AuthenticatedPushRefusal) in
            try AuthenticatedPushGate.check(retraction, requestIdentifier: nil, marks: marks)
        } == .replay)
    }

    @Test func aPayloadWithoutAUsableStampIsRefused() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        for value: Any? in [nil, 0, -5, 1500.5, "5000", true, NSDecimalNumber(string: "99999999999999999999")] {
            let unstamped = try opened(sample("ask-delivery", setting: PushPayloadKeys.eventAtMs, to: value))
            #expect(refusal { () throws(AuthenticatedPushRefusal) in
                try AuthenticatedPushGate.check(unstamped, requestIdentifier: "ask_pointer_only", marks: marks)
            } == .noEventStamp, "stamp \(String(describing: value)) was accepted")
        }
        #expect(PushPayloadReader.eventAtMs(inPlaintext: try sample("ask-delivery")) == 1000)
    }

    @Test func aMachineIDThatDisagreesIsRefused() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let elsewhere = try opened(sample("ask-delivery"), machineID: "another-machine")
        #expect(refusal { () throws(AuthenticatedPushRefusal) in
            try AuthenticatedPushGate.check(elsewhere, requestIdentifier: "ask_pointer_only", marks: marks)
        } == .machineIDMismatch)
        #expect(marks.mark(computerID: "aa".repeated(32), subject: .ask("ask_pointer_only")) == nil)
    }

    @Test func storedMachineIDsAreComparedWithoutCase() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let shouted = try opened(sample("ask-delivery"), machineID: "MACHINE-FROM-HELLO")
        #expect(try AuthenticatedPushGate.check(shouted, requestIdentifier: "ask_pointer_only", marks: marks)
                == .ask("ask_pointer_only"))
    }

    /// With no machine ID stored for the computer, its verified key decides.
    @Test func withNoStoredMachineIDTheVerifiedKeyDecidesAlone() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let unlabelled = try opened(sample("elicitation-delivery"), machineID: nil)
        let identifier = try #require(PushPlaintextVectorCorpus.notificationID(in: unlabelled.plaintext))
        #expect(try AuthenticatedPushGate.check(unlabelled, requestIdentifier: identifier, marks: marks)
                == .elicitation("el_head"))
    }

    /// iOS sets an alert's request identifier from the APNs collapse id.
    /// For asks, a collapse id other than the sealed ask id is refused.
    @Test func aCollapseIDOtherThanTheSealedIDIsRefused() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let push = try opened(sample("ask-delivery"))
        for wrong in ["ask_other", "ASK_POINTER_ONLY"] {
            #expect(refusal { () throws(AuthenticatedPushRefusal) in
                try AuthenticatedPushGate.check(push, requestIdentifier: wrong, marks: marks)
            } == .collapseIDMismatch, "ask delivered as \(wrong)")
        }
    }

    @Test func aScopedCardRefusesARequestIDOtherThanItsSealedNotificationID() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let push = try opened(sample("elicitation-delivery"))
        let identifier = try #require(PushPlaintextVectorCorpus.notificationID(in: push.plaintext))
        for wrong in ["el_head", "el_other"] {
            #expect(refusal { () throws(AuthenticatedPushRefusal) in
                try AuthenticatedPushGate.check(push, requestIdentifier: wrong, marks: marks)
            } == .notificationIDMismatch, "card delivered as \(wrong)")
        }
        #expect(try AuthenticatedPushGate.check(push, requestIdentifier: identifier, marks: marks)
                == .elicitation("el_head"))
    }

    /// The mark is checked last, so a push refused for another reason doesn't
    /// use up the stamp the genuine push needs.
    @Test func aRefusedPushDoesNotConsumeItsStamp() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let delivery = try opened(sample("ask-delivery"))
        #expect(refusal { () throws(AuthenticatedPushRefusal) in
            try AuthenticatedPushGate.check(delivery, requestIdentifier: "relabelled", marks: marks)
        } == .collapseIDMismatch)
        #expect(try AuthenticatedPushGate.check(delivery, requestIdentifier: "ask_pointer_only", marks: marks)
                == .ask("ask_pointer_only"))
    }

    @Test func withoutReplayMarksAPushIsRefused() throws {
        let delivery = try opened(sample("ask-delivery"))
        #expect(refusal { () throws(AuthenticatedPushRefusal) in
            try AuthenticatedPushGate.check(delivery, requestIdentifier: "ask_pointer_only", marks: nil)
        } == .replayUnavailable)
    }

    /// A key two computers hold is marked against both, so the push can't be
    /// accepted once for each.
    @Test func aPushUnderASharedKeyIsMarkedForEveryHolder() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let first = try AuthenticatedPushFixtures.macComputer(id: "aa".repeated(32))
        let restored = try AuthenticatedPushFixtures.macComputer(id: "cc".repeated(32))
        let shared = AuthenticatedPushOpener.Opened(
            plaintext: try sample("ask-delivery"), sender: .shared([first, restored]))
        _ = try AuthenticatedPushGate.check(shared, requestIdentifier: "ask_pointer_only", marks: marks)
        #expect(marks.mark(computerID: restored.computerID, subject: .ask("ask_pointer_only")) == 1000)
        let fromOne = AuthenticatedPushOpener.Opened(
            plaintext: try sample("ask-delivery"), sender: .computer(restored))
        #expect(refusal { () throws(AuthenticatedPushRefusal) in
            try AuthenticatedPushGate.check(fromOne, requestIdentifier: "ask_pointer_only", marks: marks)
        } == .replay)
    }

    /// The app's foreground handler sees an alert the extension already
    /// accepted, at the stamp the extension marked, and accepts it once by
    /// consuming the extension's hand-off. It still refuses an older stamp.
    @Test func theForegroundHandlerAcceptsThePushTheExtensionAccepted() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let update = try opened(sample("ask-thread-update"))
        _ = try AuthenticatedPushGate.check(
            update, requestIdentifier: "ask_pointer_only", marks: marks, rule: .handingOff)
        #expect(try AuthenticatedPushGate.check(
            update, requestIdentifier: "ask_pointer_only", marks: marks, rule: .consumingHandOff)
                == .ask("ask_pointer_only"))
        let older = try opened(sample("ask-delivery"))
        #expect(refusal { () throws(AuthenticatedPushRefusal) in
            try AuthenticatedPushGate.check(
                older, requestIdentifier: "ask_pointer_only", marks: marks, rule: .consumingHandOff)
        } == .replay)
    }
}

/// The replay marks file the app and the extension share.
struct PushReplayMarksTests {
    @Test func replayAdmissionReturnsUnavailableWhileAnotherProcessHoldsTheLock() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let folder = marks.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lock = open(marks.fileURL.path + ".lock", O_RDWR | O_CREAT, 0o600)
        try #require(lock >= 0)
        defer { close(lock) }
        try #require(flock(lock, LOCK_EX) == 0)
        let result = Mutex<Result<Bool, any Error>?>(nil)
        let finished = DispatchGroup()
        finished.enter()
        DispatchQueue.global().async {
            result.withLock { $0 = Result { try marks.admit(10, computerIDs: ["a"], subject: .ask("card"), rule: .handingOff) } }
            finished.leave()
        }
        defer {
            flock(lock, LOCK_UN)
            _ = finished.wait(timeout: .now() + 2)
        }
        let returned = finished.wait(timeout: .now() + .milliseconds(700)) == .success
        #expect(returned, "replay admission outwaited its extension budget")
        if returned {
            guard case .failure? = result.withLock({ $0 }) else {
                Issue.record("The extension admitted a stamp without acquiring the replay lock")
                return
            }
        }
    }

    /// Two stores on one file stand in for the app and the extension.
    @Test func twoProcessesShareOneMarkPerRecord() throws {
        let app = AuthenticatedPushFixtures.freshMarks()
        let extensionSide = PushReplayMarks(fileURL: app.fileURL)
        #expect(try app.admit(10, computerIDs: ["a"], subject: .ask("x")))
        #expect(try !extensionSide.admit(10, computerIDs: ["a"], subject: .ask("x")))
        // Marks are per computer and per record type.
        #expect(try extensionSide.admit(10, computerIDs: ["b"], subject: .ask("x")))
        #expect(try extensionSide.admit(10, computerIDs: ["a"], subject: .elicitation("x")))
    }

    /// Many admissions of one stamp at once, from two stores, accept it once.
    @Test func concurrentAdmissionsAcceptAStampOnce() throws {
        let first = AuthenticatedPushFixtures.freshMarks()
        let second = PushReplayMarks(fileURL: first.fileURL)
        for stamp in Int64(1)...20 {
            let accepted = AcceptCount()
            DispatchQueue.concurrentPerform(iterations: 16) { index in
                let store = index.isMultiple(of: 2) ? first : second
                if (try? store.admit(stamp, computerIDs: ["a"], subject: .ask("x"))) == true {
                    accepted.add()
                }
            }
            #expect(accepted.value == 1, "stamp \(stamp) was accepted \(accepted.value) times")
        }
    }

    private final class AcceptCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    /// A mark dropped for space raises its computer's floor, so the stamps it
    /// refused are still refused.
    @Test func evictedMarksStillRefuseTheirStamps() throws {
        let marks = AuthenticatedPushFixtures.freshMarks(capacity: 2)
        #expect(try marks.admit(10, computerIDs: ["a"], subject: .ask("old")))
        #expect(try marks.admit(20, computerIDs: ["a"], subject: .ask("mid")))
        #expect(try marks.admit(30, computerIDs: ["a"], subject: .ask("new")))
        #expect(marks.mark(computerID: "a", subject: .ask("old")) == nil, "nothing was evicted")
        #expect(try !marks.admit(10, computerIDs: ["a"], subject: .ask("old")),
                "an evicted record accepted its own replay")
        #expect(try marks.admit(11, computerIDs: ["a"], subject: .ask("old")))
    }

    /// A push the extension accepted while the app was not open leaves its
    /// hand-off unused. A replay of it is refused by the extension, which
    /// withdraws that hand-off, so the foreground handler refuses it too.
    @Test func aForegroundReplayAfterTheExtensionRefusedItIsRefused() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        #expect(try marks.admit(1000, computerIDs: ["a"], subject: .ask("x"), rule: .handingOff))
        #expect(try !marks.admit(1000, computerIDs: ["a"], subject: .ask("x"), rule: .handingOff),
                "the extension accepted a replay")
        #expect(try !marks.admit(1000, computerIDs: ["a"], subject: .ask("x"), rule: .consumingHandOff),
                "the foreground accepted a replay the extension had refused")
    }

    /// A push sent without mutable content never reaches the extension, so its
    /// stamp is still above the mark: the foreground accepts it once, by the
    /// strict rule, and refuses it after that.
    @Test func aPushTheExtensionNeverSawIsAcceptedOnceInTheForeground() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        #expect(try marks.admit(1000, computerIDs: ["a"], subject: .ask("x"), rule: .consumingHandOff))
        #expect(try !marks.admit(1000, computerIDs: ["a"], subject: .ask("x"), rule: .consumingHandOff))
        #expect(try !marks.admit(1000, computerIDs: ["a"], subject: .ask("x"), rule: .handingOff))
    }

    @Test func aConsumedHandOffCantBeUsedTwice() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        #expect(try marks.admit(1000, computerIDs: ["a"], subject: .ask("x"), rule: .handingOff))
        #expect(try marks.admit(1000, computerIDs: ["a"], subject: .ask("x"), rule: .consumingHandOff))
        #expect(try !marks.admit(1000, computerIDs: ["a"], subject: .ask("x"), rule: .consumingHandOff),
                "one hand-off accepted the push twice")
    }

    /// A hand-off older than the extension's time limit belongs to a push shown
    /// while the app was not open, and isn't honoured.
    @Test func anExpiredHandOffIsNotHonoured() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let later = start.addingTimeInterval(PushReplayMarks.handOffLifetime + 1)
        #expect(try marks.admit(1000, computerIDs: ["a"], subject: .ask("old"), rule: .handingOff, now: start))
        #expect(try !marks.admit(
            1000, computerIDs: ["a"], subject: .ask("old"), rule: .consumingHandOff, now: later))
        #expect(try marks.admit(1000, computerIDs: ["a"], subject: .ask("new"), rule: .handingOff, now: start))
        #expect(try marks.admit(
            1000, computerIDs: ["a"], subject: .ask("new"), rule: .consumingHandOff,
            now: start.addingTimeInterval(PushReplayMarks.handOffLifetime - 1)))
    }

    /// A mark dropped for space takes its hand-off with it, so the hand-off
    /// can't later accept the dropped record's stamp against the floor.
    @Test func aHandOffIsDroppedWithItsMarkOnEviction() throws {
        let marks = AuthenticatedPushFixtures.freshMarks(capacity: 1)
        #expect(try marks.admit(10, computerIDs: ["a"], subject: .ask("old"), rule: .handingOff))
        #expect(try marks.admit(20, computerIDs: ["a"], subject: .ask("new")))
        #expect(marks.mark(computerID: "a", subject: .ask("old")) == nil, "nothing was evicted")
        #expect(try !marks.admit(10, computerIDs: ["a"], subject: .ask("old"), rule: .consumingHandOff),
                "an evicted mark's hand-off accepted its stamp")
    }
}

/// The computer a tap reads its record from.
struct PushOriginVerifiedTests {
    static let computers = ["key-studio", "key-vm"]

    /// Only a verified computer that is still paired can name an origin.
    @Test func aVerifiedComputerDecidesTheOriginAlone() {
        #expect(PushOrigin.computer(
            verifiedComputerID: "KEY-VM", computerIDs: Self.computers) == 1)
        #expect(PushOrigin.computer(
            verifiedComputerID: "key-gone", computerIDs: Self.computers) == nil)
        #expect(PushOrigin.computer(
            verifiedComputerID: nil, computerIDs: Self.computers) == nil)
    }
}

/// The app's own push handlers open version 2 through the same opener and
/// checks as the extension.
struct AppPushOpeningTests {
    private func open(_ name: String, senders: [PushSenderComputer]) throws -> AppPushOpening.Outcome {
        let phone = try AuthenticatedPushFixtures.phoneKey()
        return AppPushOpening.open(
            try AuthenticatedPushFixtures.envelope(name),
            sealingKeys: { [phone] }, senderComputers: { senders },
            marks: AuthenticatedPushFixtures.freshMarks())
    }

    @Test func aSilentV2PushFromNoStoredComputerIsRefused() throws {
        #expect(try open("ep-valid-auth-mode", senders: [AuthenticatedPushFixtures.otherComputer()])
                == .refused(PushExtensionStage.unknownSenderKey))
    }

    /// The corpus envelope opens with the stored key and then meets the
    /// checks: its plaintext names no record, so nothing acts on it.
    @Test func aSilentV2PushIsCheckedAfterItOpens() throws {
        #expect(try open("ep-valid-auth-mode", senders: [AuthenticatedPushFixtures.macComputer()])
                == .refused(PushExtensionStage.noAskID))
        #expect(try open("ep-reject-tampered-ciphertext", senders: [AuthenticatedPushFixtures.macComputer()])
                == .unopenable)
    }

    @Test func aSilentV1PushIsRefused() throws {
        #expect(try open("ep-valid-base-mode-downgrade", senders: [])
                == .refused(PushExtensionStage.unsignedRefused))
        #expect(AppPushOpening.open(
            Data([SealedPushPayload.baseModeVersion]),
            sealingKeys: { Issue.record("an unsigned push read the phone's keys"); return [] },
            senderComputers: { Issue.record("an unsigned push read sender keys"); return [] }, marks: nil)
            == .refused(PushExtensionStage.unsignedRefused))
    }

    /// The silent and foreground handlers go through the opener, and the
    /// silent one records a refusal with its reason.
    @Test func theAppsHandlersOpenThroughTheChecks() throws {
        let delegate = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Push/PushAppDelegate.swift"),
            encoding: .utf8)
        #expect(delegate.components(separatedBy: "Self.admitAppPush(").count - 1 == 2)
        #expect(delegate.components(separatedBy: "AppPushOpening.open(").count - 1 == 1)
        #expect(delegate.contains("UIApplication.shared.beginBackgroundTask(withName: \"Check notification replay\")"))
        #expect(delegate.contains("UIApplication.shared.endBackgroundTask(task)"))
        #expect(delegate.contains("record(.refused, stage: stage)"))
        #expect(delegate.contains("rule: .consumingHandOff"))
        #expect(!delegate.contains("SealedPushPayload.open("),
                "a handler opens version 1 directly, around the version 2 checks")
    }
}

/// The held sealed-payload corpus is pinned by digest: a changed file must be
/// re-pinned on purpose.
struct PushVectorCorpusPinTests {
    @Test func thePinnedCorpusLoads() throws {
        guard case .valid = try PushVectorCorpus.load() else {
            Issue.record("the pinned corpus did not load from \(PushVectorCorpus.url.path)")
            return
        }
    }

    /// A copy with one byte changed is refused with both digests and the
    /// instruction to re-pin.
    @Test func aCorpusThatIsNotThePinnedFileIsRefused() throws {
        var bytes = try Data(contentsOf: PushVectorCorpus.url)
        let middle = bytes.index(bytes.startIndex, offsetBy: bytes.count / 2)
        bytes[middle] ^= 0x01
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("push-sealed-payload-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try bytes.write(to: file)

        let found = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        do {
            _ = try PushVectorCorpus.load(file: file)
            Issue.record("a corpus that isn't the pinned file was loaded")
        } catch let mismatch as PushVectorCorpus.PinMismatch {
            #expect(mismatch.expected == PushVectorCorpus.expectedSHA256)
            #expect(mismatch.found == found)
            #expect(mismatch.description.contains(PushVectorCorpus.expectedSHA256))
            #expect(mismatch.description.contains(found))
            #expect(mismatch.description.contains("re-pin it on purpose"))
        }
    }
}

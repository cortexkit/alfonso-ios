import CryptoKit
import Foundation
import Security
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Listings of a computer that takes the phone's sealing key, and what it
/// answered to a phone that named one.
enum SealKeyListings {
    static let samples = ServedSampleFolder(name: "push-sender-keys-v2",
                                            manifest: "112ef7eba57f8c6f3bfee7e4c41224e8a4a20a2563a9255fcf7c068dcfcab44c")

    /// The same calls on a computer whose vault holds a secret for each phone.
    static let withSecrets = ServedSampleFolder(name: "push-sender-keys-v3",
                                                manifest: "addce94f15e79d23f20735b7d1c639d1e184a510cc6838eccd867a53c99acd5b")

    static func current() throws -> Data { try reply(samples.object("sender-keys"), .pushSenderKeys) }

    /// The older samples' listing with a second key, which was recorded before
    /// computers took a sealing key.
    static func retiring() throws -> Data {
        var result = try #require(try PushAuthVectorCorpus.sample("sender-keys-retiring")["result"] as? [String: Any])
        result["ack_members"] = ["sealKey"]
        return try reply(["result": result], .pushSenderKeys)
    }

    /// A recorded answer through the phone's transport reader, which throws a
    /// recorded refusal.
    static func reply(_ sample: [String: Any], _ operation: FedOperation) throws -> Data {
        let body = sample.filter { ["result", "error"].contains($0.key) }
        return try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: body), method: operation.rawValue)
    }
}

/// The phone names its own sealing key to each computer that takes one, and
/// keeps its earlier keys by what each has taken.
@Suite(.serialized, .isolatedSenderKeys)
struct SealKeyAcknowledgementTests {
    private let computer = "aa".repeated(32)
    private let other = "bb".repeated(32)
    private let phone = SealingKeyPhone()
    /// The test's own store, with the phone's clock.
    private var store: PushSenderKeyStore {
        PushSenderKeyStore(service: PushSenderKeyStore.current.serviceForTesting, accessGroup: nil,
                           now: { [clock = phone.clock] in clock.now })
    }

    private func sync() -> PushSenderKeySync { PushSenderKeySync(store: store, sealingKeys: phone.keys) }

    private func taken(by id: String? = nil) throws -> String? { try store.computer(id ?? computer)?.sealKeyTaken?.publicKeyHex }

    /// The bodies of the acknowledgements a computer received.
    private func acknowledgements(_ core: SenderKeyCore) async -> [[String: any Sendable]] {
        await core.calls.filter { $0.method == FedOperation.pushSenderKeyAck.rawValue }.map(\.params)
    }

    private func pair(_ ids: [String]) {
        PairedComputerList.save(ids.map { PairedComputer(peerPublicKeyHex: $0, name: "Desk") })
    }

    // MARK: What the acknowledgement names

    @Test func theSamplesAreTheRecordedOnes() throws {
        try SealKeyListings.samples.checkManifest()
        try SealKeyListings.withSecrets.checkManifest()
    }

    /// The same for the ids of its secrets, which only a computer with a newer vault takes. A refusal leaves with the computer what it
    /// had noted.
    @Test(arguments: ["ack-with-secret-id", "ack-without-secret-ids", "ack-secret-of-a-key-not-held", "ack-secret-id-wrong-length",
                      "ack-secret-id-uppercase"])
    func theRecordedNamesOfSecretsAreRead(_ name: String) async throws {
        let sample = try SealKeyListings.withSecrets.object(name)
        let params = try #require(sample["params"] as? [String: Any])
        let answer = Result { try SealKeyListings.reply(sample, .pushSenderKeyAck) }
        let listing = try SealKeyListings.reply(SealKeyListings.withSecrets.object("sender-keys"), .pushSenderKeys)
        #expect(PushSenderKeyWire.ackMembers(from: listing) == ["sealKey", "secretIds"])
        let core = SenderKeyCore(reads: [.success(listing)], acknowledge: { _ in try answer.get() })
        do {
            let sealWith = try await core.acknowledgePushSenderKeys(
                #require(params["keyIds"] as? [String]), sealKey: params["sealKey"] as? String,
                secretIDs: params["secretIds"] as? [String: String] ?? [:])
            #expect(sample["error"] == nil && sealWith == (sample["result"] as? [String: Any])?["sealWith"] as? String)
        } catch {
            #expect(sample["error"] != nil && error.managementCode == "invalid_params", "\(error)")
        }
        let sent = try #require(await acknowledgements(core).first)
        #expect(NSDictionary(dictionary: sent) == NSDictionary(dictionary: params))
    }

    /// The phone's own calls are the recorded ones, and it reads their answers.
    @Test(arguments: ["ack-with-seal-key", "ack-another-seal-key", "ack-without-seal-key",
                      "ack-seal-key-wrong-length", "ack-seal-key-uppercase", "ack-seal-key-all-zeros"])
    func theRecordedAcknowledgementsAreRead(_ name: String) async throws {
        let sample = try SealKeyListings.samples.object(name)
        let params = try #require(sample["params"] as? [String: Any])
        let answer = Result { try SealKeyListings.reply(sample, .pushSenderKeyAck) }
        let core = SenderKeyCore(reads: [.success(try SealKeyListings.current())], acknowledge: { _ in try answer.get() })
        do {
            let sealWith = try await core.acknowledgePushSenderKeys(
                #require(params["keyIds"] as? [String]), sealKey: params["sealKey"] as? String)
            #expect(sample["error"] == nil && sealWith == PushAuthVectorCorpus.macSenderKeyID)
        } catch {
            #expect(sample["error"] != nil && error.managementCode == "invalid_params", "\(error)")
        }
        let sent = try #require(await acknowledgements(core).first)
        #expect(NSDictionary(dictionary: sent) == NSDictionary(dictionary: params))
    }

    @Test func theSealingKeyIsNamedOnlyToAComputerThatTakesIt() async throws {
        let key = try phone.keys.publicKeyHex()
        let taking = SenderKeyCore(reads: [.success(try SealKeyListings.current())])
        await sync().sync(computerID: computer, client: taking)
        let named = try #require(await acknowledgements(taking).first)
        #expect(Set(named.keys) == ["keyIds", "sealKey"])
        #expect(named["sealKey"] as? String == key)
        #expect(PushSenderKeyWire.lowercaseHex(key, length: 64) != nil)
        #expect(try taken() == key)

        let older = SenderKeyCore(reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))])
        await sync().sync(computerID: other, client: older)
        #expect(await acknowledgements(older).map { Set($0.keys) } == [["keyIds"]])
        #expect(try taken(by: other) == nil)
    }

    /// A computer seals with a secret only once the phone has named it, and
    /// forgets it with an acknowledgement that doesn't.
    @Test func theSecretsThePhoneHoldsAreNamedOnlyToAComputerThatTakesThem() async throws {
        var listing = try #require(try JSONSerialization.jsonObject(with: SealKeyListings.current()) as? [String: Any])
        listing["ackMembers"] = ["sealKey", "secretIds"]
        let taking = try JSONSerialization.data(withJSONObject: listing)
        let secret = try #require(PushSecret(bytes: Data(repeating: 9, count: 32)))
        // The phone has its own sealing key, which each acknowledgement names, too.
        _ = try phone.keys.publicKeyHex()
        let key = PushAuthVectorCorpus.macSenderKeyID
        func named(_ listing: Data) async throws -> [String: any Sendable] {
            let core = SenderKeyCore(reads: [.success(listing)])
            await sync().sync(computerID: computer, client: core)
            return try #require(await acknowledgements(core).first)
        }
        #expect(try await Set(named(taking).keys) == ["keyIds", "sealKey"], "no secret is held yet")
        try store.recordSecrets([Data(validatingHex: key): secret], forComputer: computer,
                                generation: store.pairingGeneration(forComputer: computer))
        #expect(try await named(taking)["secretIds"] as? [String: String] == [key: secret.idHex])
        #expect(try await Set(named(SealKeyListings.current()).keys) == ["keyIds", "sealKey"], "it doesn't take secrets")
    }

    /// The extension already opens alerts with a candidate, so it is named
    /// before the account has accepted it.
    @Test func aCandidateIsNamedBeforeItIsPublished() async throws {
        let published = try phone.keys.publicKeyHex()
        let candidate = try phone.keys.beginRotation().newPublicKeyHex
        let core = SenderKeyCore(reads: [.success(try SealKeyListings.current())])
        await sync().sync(computerID: computer, client: core)
        #expect(await acknowledgements(core).map { $0["sealKey"] as? String } == [candidate])
        #expect(try phone.keys.publicKeyHex() == published)
    }

    /// A candidate that was made but isn't in the keychain can't open an alert.
    @Test func itNamesTheKeyTheKeychainReturns() async throws {
        let held = try phone.keys.publicKeyHex()
        _ = try phone.keys.beginRotation()
        phone.keychain.fail { $0.operation == .read && $0.account == "seal.rotation" ? errSecItemNotFound : nil }
        let core = SenderKeyCore(reads: [.success(try SealKeyListings.current())])
        await sync().sync(computerID: computer, client: core)
        #expect(await acknowledgements(core).map { $0["sealKey"] as? String } == [held])
    }

    @Test func theSecondTryReadsTheSealingKeyAgain() async throws {
        let first = try phone.keys.publicKeyHex()
        let keys = phone.keys
        let refusal = ManagementCallError(message: "unknown", code: PushSenderKeyWire.unknownKeyCode)
        let core = SenderKeyCore(
            reads: [.success(try SealKeyListings.retiring()), .success(try SealKeyListings.current())],
            acknowledge: { ids in
                guard ids == [PushAuthVectorCorpus.macSenderKeyID] else {
                    _ = try keys.beginRotation()
                    throw refusal
                }
                return try JSONSerialization.data(withJSONObject: ["sealWith": ids[0]])
            })
        await sync().sync(computerID: computer, client: core)
        let second = try #require(try phone.keys.newestPublicKeyHex())
        #expect(second != first)
        #expect(await acknowledgements(core).map { $0["sealKey"] as? String } == [first, second])
        #expect(try taken() == second)
    }

    /// Leaving the key out would make the computer forget the one it noted.
    @Test func aSealingKeyThatCannotBeReadSendsNoAcknowledgement() async throws {
        _ = try phone.keys.publicKeyHex()
        phone.keychain.fail { $0.operation == .read ? errSecInteractionNotAllowed : nil }
        let core = SenderKeyCore(reads: [.success(try SealKeyListings.current())])
        #expect(await sync().sync(computerID: computer, client: core) == [.storeFailed])
        #expect(await core.acknowledged.isEmpty)
    }

    @Test func aPhoneWithoutASealingKeySendsNoAcknowledgement() async throws {
        let taking = SenderKeyCore(reads: [.success(try SealKeyListings.current())])
        #expect(await sync().sync(computerID: computer, client: taking) == [.storeFailed])
        #expect(await taking.acknowledged.isEmpty)
        // A computer that doesn't ask for the key has nothing to forget.
        let older = SenderKeyCore(reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))])
        await sync().sync(computerID: other, client: older)
        #expect(await older.acknowledged.count == 1)
    }

    @Test func everyComputerIsToldAnewWhenTheKeyWasReplaced() async throws {
        let cores = [SenderKeyCore(reads: [.success(try SealKeyListings.current())]),
                     SenderKeyCore(reads: [.success(try SealKeyListings.current())])]
        _ = try phone.keys.publicKeyHex()
        let sync = sync()
        let computers: [(id: String, client: any ManagementClient)] = [(computer, cores[0]), (other, cores[1])]
        await sync.syncAll(computers)
        let new = try phone.replaceKey()
        await sync.syncAll(computers)
        for core in cores { #expect(await acknowledgements(core).last?["sealKey"] as? String == new) }
        #expect(try taken() == new && taken(by: other) == new)
    }

    @Test func aMissingOrMalformedMemberListMeansNone() throws {
        #expect(try PushSenderKeyWire.ackMembers(from: SealKeyListings.current()) == ["sealKey"])
        #expect(try PushSenderKeyWire.ackMembers(from: PushAuthVectorCorpus.reply("sender-keys-current")) == [])
        for members: Any in ["sealKey", ["sealKey": true], ["sealKey", 7], NSNull(), 1] {
            var listing = try #require(
                try JSONSerialization.jsonObject(with: SealKeyListings.current()) as? [String: Any])
            listing["ackMembers"] = members
            let data = try JSONSerialization.data(withJSONObject: listing)
            #expect(PushSenderKeyWire.ackMembers(from: data).isEmpty, "\(members)")
            #expect(try PushSenderKeyWire.keys(from: data).count == 1, "\(members) made the listing unreadable")
        }
    }

    // MARK: What a computer has taken

    @Test func aRefusedAcknowledgementNotesNothing() async throws {
        _ = try phone.keys.publicKeyHex()
        let core = SenderKeyCore(
            reads: [.success(try SealKeyListings.current())],
            acknowledge: { _ in throw ManagementCallError(message: "not granted", code: "unauthorized") })
        await sync().sync(computerID: computer, client: core)
        #expect(await core.acknowledged.count == 1)
        #expect(try taken() == nil)
    }

    @Test func aPairingThatEndedMeanwhileNotesNothing() async throws {
        _ = try phone.keys.publicKeyHex()
        let store = store, computer = computer
        let core = SenderKeyCore(
            reads: [.success(try SealKeyListings.current())],
            acknowledge: { ids in
                // Removed and paired again before the reply arrives.
                try store.retain(only: [])
                _ = store.pairingGeneration(forComputer: computer)
                return try JSONSerialization.data(withJSONObject: ["sealWith": ids[0]])
            })
        await sync().sync(computerID: computer, client: core)
        #expect(await core.acknowledged.count == 1)
        #expect(try store.computer(computer) == nil)
    }

    @Test func theNoteStaysWithTheRecordUntilThePairingEnds() async throws {
        let key = try phone.keys.publicKeyHex()
        let core = SenderKeyCore(reads: [.success(try SealKeyListings.current())])
        await sync().sync(computerID: computer, client: core)
        try store.recordMachineID("machine", forComputer: computer)
        try store.replaceKeys([], forComputer: computer)
        #expect(try taken() == key)

        try store.retain(only: [])
        try store.recordMachineID("machine", forComputer: computer)
        #expect(try taken() == nil)
    }

    // MARK: Earlier keys

    @Test func anEarlierKeyGoesAfterTheAcknowledgementsAndTheWeek() async throws {
        pair([computer, other])
        let old = try phone.keys.publicKeyHex()
        let core = SenderKeyCore(reads: [.success(try SealKeyListings.current())])
        let sync = sync()
        await sync.sync(computerID: computer, client: core)
        await sync.sync(computerID: other, client: core)
        let new = try phone.replaceKey()
        phone.clock.advance(days: 8)

        await sync.sync(computerID: computer, client: core)
        #expect(try phone.opening() == [new, old], "the other computer still seals to the old key")
        await sync.sync(computerID: other, client: core)
        #expect(try phone.opening() == [new, old], "it sealed to the old key until now")
        // Told the same key again, it has still had it since then.
        phone.clock.advance(days: 3)
        await sync.sync(computerID: other, client: core)
        phone.clock.advance(days: 4)
        await sync.sync(computerID: other, client: core)
        #expect(try phone.opening() == [new])
    }

    /// The Keychain can refuse to delete a computer's row when it is unpaired.
    @Test func aNewPairingStartsWithoutTheEarlierOnesRow() async throws {
        pair([computer])
        _ = try phone.keys.publicKeyHex()
        await sync().sync(computerID: computer, client: SenderKeyCore(reads: [.success(try SealKeyListings.current())]))
        try #require(try taken() != nil)
        // The list lost the computer, and its row stayed.
        SharedPreferences.current.store(forKey: PairedComputerList.defaultsKey)
            .set(try JSONEncoder().encode([PairedComputer]()), forKey: PairedComputerList.defaultsKey)

        pair([computer])
        #expect(try store.computer(computer) == nil)

        // Saving a list that already has the computer leaves its row alone.
        try store.recordMachineID("machine", forComputer: computer)
        pair([computer, other])
        #expect(try store.computer(computer)?.machineID == "machine")
    }

    @Test func removingTheSilentComputerLetsTheEarlierKeyGo() async throws {
        pair([computer, other])
        let old = try phone.keys.publicKeyHex()
        let new = try phone.replaceKey()
        phone.clock.advance(days: 8)
        let core = SenderKeyCore(reads: [.success(try SealKeyListings.current())])
        await sync().sync(computerID: computer, client: core)
        phone.clock.advance(days: 7)

        try PushSealingKey.$injected.withValue(phone.keys) {
            // Saving the same list, as Settings does, removes nobody.
            pair([computer, other])
            PairedComputerList.retrySenderKeyPrune(senderKeys: store)
            let kept = try phone.opening()
            #expect(kept == [new, old])
            pair([computer])
            let left = try phone.opening()
            #expect(left == [new])
        }
    }

    @Test func aPairedListThatCannotBeReadDeletesNothing() async throws {
        let old = try phone.keys.publicKeyHex()
        let new = try phone.replaceKey()
        phone.clock.advance(days: 8)
        let preferences = SharedPreferences.current
        preferences.store(forKey: PairedComputerList.defaultsKey)
            .set(Data("not a list".utf8), forKey: PairedComputerList.defaultsKey)
        let core = SenderKeyCore(reads: [.success(try SealKeyListings.current())])
        await sync().sync(computerID: computer, client: core)
        #expect(try taken() == new)
        PushSealingKey.$injected.withValue(phone.keys) {
            PairedComputerList.retrySenderKeyPrune(senderKeys: store)
            pair([])
        }
        #expect(try phone.opening() == [new, old])
    }
}

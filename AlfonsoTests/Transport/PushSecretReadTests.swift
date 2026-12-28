import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The phone reads the secrets that a computer's vault shares with it, and names
/// each one when it acknowledges the computer's sender keys. The vault's replies
/// are its own, recorded from real requests.
@Suite(.serialized, .isolatedSenderKeys)
struct PushSecretReadTests {
    private struct Recorded: Decodable {
        struct Derived: Decodable {
            let fingerprint, key_id, psk_b64url, psk_id, sender_public_key: String
        }
        let derivation: [Derived]
    }

    private static let samples = ServedSampleFolder(
        name: "push-secret-v1", manifest: "33d06d9ac61bc61044394163b6ffa8efd732ede6bc402f2ff8c86648ef249305")
    private static let phone = "11".repeated(16)
    private let computer = "aa".repeated(32)
    private var store: PushSenderKeyStore { .current }

    /// What the vault derived for this phone, by sender key.
    private func derived() throws -> [String: Recorded.Derived] {
        let recorded = try JSONDecoder().decode(Recorded.self, from: Data(contentsOf: Self.samples.url.appendingPathComponent("cases.json")))
        return Dictionary(uniqueKeysWithValues: recorded.derivation.filter { $0.fingerprint == Self.phone }.map { ($0.key_id, $0) })
    }

    /// The vault's recorded answer to a phone, through the reader of the phone's connection.
    private func vault(_ name: String) throws -> Data {
        let cases = try #require(try Self.samples.object("cases")["cases"] as? [[String: Any]])
        let recorded = try #require(cases.first { $0["case"] as? String == name })
        #expect((recorded["request"] as? [String: Any])?["method"] as? String == FedOperation.pushSecretsRead.rawValue)
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: try #require(recorded["reply"])), method: FedOperation.pushSecretsRead.rawValue)
    }

    /// A computer with the sender keys `ids`, that takes the names of secrets.
    private func listing(_ ids: [String], members: [String] = ["secretIds"]) throws -> Data {
        let keys = try derived()
        return try JSONSerialization.data(withJSONObject: [
            "ackMembers": members,
            "keys": try ids.map { ["keyId": $0, "publicKey": try #require(keys[$0]).sender_public_key, "state": "current"] },
        ])
    }

    private func sync() -> PushSenderKeySync { PushSenderKeySync(store: store, sealingKeys: SealingKeyPhone().keys) }

    /// The secrets named in the last acknowledgement.
    private func named(to core: SenderKeyCore) async throws -> [String: String]? {
        let last = await core.calls.last
        #expect(last?.method == FedOperation.pushSenderKeyAck.rawValue)
        return last?.params["secretIds"] as? [String: String]
    }

    private let new = "4969893a6e6d46f7"
    private let old = "67bae02a79edbd95"

    @Test func theSecretsAreStoredAndNamedAsTheVaultDerivedThem() async throws {
        try Self.samples.checkManifest()
        let core = SenderKeyCore(reads: [.success(try listing([new, old]))], secrets: .success(try vault("secrets_two_keys_newest_first")))
        await sync().sync(computerID: computer, client: core)

        #expect(await core.calls.map(\.method) == ["push.sender_keys", "push.secrets_read", "push.sender_key_ack"])
        #expect(await core.calls[1].params.isEmpty, "The vault refuses a request that names a phone.")
        let derived = try derived()
        #expect(try await named(to: core) == [new: try #require(derived[new]).psk_id, old: try #require(derived[old]).psk_id])
        #expect(try #require(try store.computer(computer)).keys.map { $0.secret.map { WanMaterial.base64URL($0.bytes) } }
            == [derived[new]?.psk_b64url, derived[old]?.psk_b64url])
    }

    /// A key from before the vault made secrets has none, which is no error.
    @Test(arguments: ["secrets_no_key", "secrets_key_without_root"])
    func aKeyWithoutASecretIsAcknowledgedAllTheSame(reply: String) async throws {
        let core = SenderKeyCore(reads: [.success(try listing([new]))], secrets: .success(try vault(reply)))
        await sync().sync(computerID: computer, client: core)
        #expect(await core.acknowledged == [[new]])
        #expect(try await named(to: core) == nil)
    }

    /// Without the quantum-safe exchange a recording of the connection could give
    /// the secret away later. What the phone holds is named there, too, because an
    /// acknowledgement without it would make the computer forget it.
    @Test func overAnOrdinaryConnectionNoSecretIsAskedForAndTheHeldOnesAreNamed() async throws {
        let first = SenderKeyCore(reads: [.success(try listing([new]))], secrets: .success(try vault("secrets_two_keys_newest_first")))
        await sync().sync(computerID: computer, client: first)

        let later = SenderKeyCore(reads: [.success(try listing([new, old]))], secrets: .success(try vault("secrets_two_keys_newest_first")),
                                  quantumSafe: false)
        await sync().sync(computerID: computer, client: later)
        #expect(await later.calls.map(\.method) == ["push.sender_keys", "push.sender_key_ack"])
        #expect(await later.acknowledged == [[new, old]])
        #expect(try await named(to: later) == [new: try #require(try derived()[new]).psk_id])
    }

    @Test func aComputerThatTakesNoNamesOfSecretsIsntAskedForThem() async throws {
        let core = SenderKeyCore(reads: [.success(try listing([new], members: []))],
                                 secrets: .success(try vault("secrets_two_keys_newest_first")))
        await sync().sync(computerID: computer, client: core)
        #expect(await core.calls.map(\.method) == ["push.sender_keys", "push.sender_key_ack"])
        #expect(try await named(to: core) == nil)
    }

    /// The vault refuses, or the connection breaks. The keys are acknowledged with
    /// the secrets from before, so alerts go on.
    @Test(arguments: ["secrets_refused_unpaired_phone", "secrets_refused_module", "connection"])
    func aFailedReadKeepsTheSecretsFromBefore(failure: String) async throws {
        let first = SenderKeyCore(reads: [.success(try listing([new]))], secrets: .success(try vault("secrets_two_keys_newest_first")))
        await sync().sync(computerID: computer, client: first)

        let refused: Result<Data, any Error> = failure == "connection"
            ? .failure(ManagementCallError(message: "gone", isPermanent: false)) : Result { try vault(failure) }
        let later = SenderKeyCore(reads: [.success(try listing([new, old]))], secrets: refused)
        let outcomes = await sync().sync(computerID: computer, client: later)
        #expect(outcomes == [.acknowledged(keyIDs: [new, old], sealWith: new)])
        #expect(try await named(to: later) == [new: try #require(try derived()[new]).psk_id])
    }

    /// A reply with one entry that can't be read is refused whole, and no secret
    /// in it gets into the words of the error, which can be logged.
    @Test func aReplyThatCantBeReadIsRefusedWithoutRepeatingWhatStoodInIt() throws {
        let secret = try #require(try derived()[new]).psk_b64url
        let good: [String: Any] = ["keyId": new, "psk": secret]
        // The last of the 43 characters carries two bits that count for nothing.
        let respelled = String(secret.dropLast()) + "h"
        #expect(WanMaterial.dataFromBase64URL(respelled) == WanMaterial.dataFromBase64URL(secret))
        let bad: [[String: Any]] = [
            ["keyId": old, "psk": String(secret.dropLast())], ["keyId": old, "psk": secret + "="], ["keyId": old, "psk": respelled],
            ["keyId": old.uppercased(), "psk": secret], ["psk": secret], ["keyId": old], good,
        ]
        for entry in bad {
            let reply = try JSONSerialization.data(withJSONObject: ["secrets": [good, entry]])
            let error = try #require(throws: ManagementCallError.self) { _ = try PushSecretWire.secrets(from: reply) }
            #expect(!String(reflecting: error).contains(secret.prefix(12)))
        }
        #expect(throws: ManagementCallError.self) { _ = try PushSecretWire.secrets(from: Data(#"{"keys": []}"#.utf8)) }
        #expect(try PushSecretWire.secrets(from: JSONSerialization.data(withJSONObject: ["secrets": [good]])).count == 1)
    }
}

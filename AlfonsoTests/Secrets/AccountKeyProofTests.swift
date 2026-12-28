import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A phone believes everything that its account's signing key signs, so it takes that key only when CortexKit vouches for it.
@MainActor @Suite(.serialized)
struct AccountKeyProofTests {
    typealias Samples = EnrollFlowSamples
    typealias Harness = EnrollFlowHarness
    typealias Keys = AccountKeyProof.TestKeys

    private static func cases() throws -> [(name: String, account: String, body: Data, isAccepted: Bool)] {
        try (#require(Keys.root["cases"] as? [[String: Any]])).map { row in
            (try #require(row["name"] as? String), try #require(row["account_id"] as? String),
             Data(try #require((row["reply"] as? [String: Any])?["body"] as? String).utf8), row["expected"] as? String == "accept")
        }
    }

    /// Counts how often the newest list is asked for.
    private final class NewestList: @unchecked Sendable {
        private let lock = NSLock()
        private var lists: [Data]
        private var asked = 0
        init(_ lists: [Data] = []) { self.lists = lists }
        var count: Int { lock.withLock { asked } }
        func read() throws -> Data {
            try lock.withLock {
                asked += 1
                guard !lists.isEmpty else { throw URLError(.notConnectedToInternet) }
                return lists.removeFirst()
            }
        }
    }

    private static func preferences() -> SharedPreferences { Harness.testPreferences() }

    private static func proven(_ body: Data, of account: String, by proof: AccountKeyProof) async throws -> RdvAccountSigningKeyPin {
        try await proof.judged(for: account) { try $0.provenKey(inReply: body) }
    }

    // MARK: The list

    @Test func theAppCarriesCortexKitsOwnListAndNoTestRoot() throws {
        #expect(AccountKeyProof.root.keyID == "fleet-root-1" && AccountKeyProof.root.publicKey != Keys.trust.publicKey)
        let carried = try Data(contentsOf: #require(Bundle.main.url(forResource: "cortexkit-keys", withExtension: "json")))
        let list = try FleetKeyList.verify(carried, trust: AccountKeyProof.root)
        #expect(try list.eligibleKey(purpose: .accountKey, keyID: "account-key-1", for: .new).count == 32)
        let live = AccountKeyProof.live(.shared, preferences: Self.preferences())
        #expect(live.trust.publicKey == AccountKeyProof.root.publicKey && live.list()?.sequence == list.sequence)
        #expect(throws: FleetKeyList.Refusal.self) { try FleetKeyList.verify(Keys.list, trust: AccountKeyProof.root) }
    }

    @Test func everyPublishedReplyIsJudgedAsItSays() async throws {
        let cases = try Self.cases()
        #expect(cases.count == 15 && cases.count { $0.isAccepted } == 2)
        for sample in cases {
            let proof = AccountKeyProof.testing(Self.preferences())
            if sample.isAccepted {
                let sent = try #require((JSONSerialization.jsonObject(with: sample.body) as? [String: Any])?["account_signing_key"] as? [String: String])
                #expect(try await Self.proven(sample.body, of: sample.account, by: proof).keyId == sent["key_id"], "\(sample.name)")
            } else {
                await #expect(throws: DeviceApprovalError.self, "\(sample.name)") { try await Self.proven(sample.body, of: sample.account, by: proof) }
            }
        }
    }

    /// When CortexKit has changed its certifying key, a phone with an older app still joins, after one look at the newest list.
    @Test func aNewCertifyingKeyIsLookedUpOnceAndThenKept() async throws {
        let sample = try #require(try Self.cases().first)
        let recorded = try JSONSerialization.data(withJSONObject: #require(Keys.withoutCertificate(sample.body)))
        let reply = Keys.certified(recorded, authorization: Samples.accountJWT(sample.account), signer: "account-key-test-2")
        let newer = try Keys.list(number: 9, keys: [("account-key-test-1", "retired"), ("account-key-test-0", "retired"), ("account-key-test-2", "active")])
        // The carried list also has a key for another purpose, and no list may lose one.
        let carried = try Keys.list(number: 8, keys: [("account-key-test-1", "active"), ("account-key-test-0", "retired")])
        let preferences = Self.preferences(), newest = NewestList([newer])
        func proof() -> AccountKeyProof {
            .init(trust: Keys.trust, carried: carried, preferences: preferences, newest: { try newest.read() })
        }
        _ = try await Self.proven(reply, of: sample.account, by: proof())
        #expect(newest.count == 1)
        // Later, also after a restart, it isn't asked for again, and the key that was taken away doesn't count any more.
        _ = try await Self.proven(reply, of: sample.account, by: proof())
        #expect(newest.count == 1 && proof().list()?.sequence == 9)
        let old = Keys.certified(recorded, authorization: Samples.accountJWT(sample.account))
        await #expect(throws: DeviceApprovalError.self) { try await Self.proven(old, of: sample.account, by: proof()) }
        #expect(newest.count == 2)
    }

    @Test func anOlderOrForeignListChangesNothing() async throws {
        let sample = try #require(try Self.cases().first)
        let reply = Keys.certified(try JSONSerialization.data(withJSONObject: #require(Keys.withoutCertificate(sample.body))),
                                      authorization: Samples.accountJWT(sample.account), signer: "account-key-test-2")
        let carried = try Keys.list(number: 8, keys: [("account-key-test-1", "active")])
        let older = try Keys.list(number: 7, keys: [("account-key-test-1", "active"), ("account-key-test-2", "active")])
        let sameNumber = try Keys.list(number: 8, keys: [("account-key-test-1", "active"), ("account-key-test-2", "active")])
        for answer in [older, sameNumber, Data("{}".utf8), try Data(contentsOf: #require(Bundle.main.url(forResource: "cortexkit-keys", withExtension: "json")))] {
            let preferences = Self.preferences(), newest = NewestList([answer])
            let proof = AccountKeyProof(trust: Keys.trust, carried: carried, preferences: preferences, newest: { try newest.read() })
            await #expect(throws: DeviceApprovalError.self) { try await Self.proven(reply, of: sample.account, by: proof) }
            #expect(newest.count == 1 && proof.list()?.sequence == 8)
        }
    }

    // MARK: Joining

    private func join(_ host: String, reply: (Samples.Case) throws -> Samples.Case, captured: TokenCapture,
                      preferences: SharedPreferences, isTrusted: Bool = true) async throws -> AccountClient.EnrollResult {
        let challenge = try Samples.case("off: enroll challenge"), device = try Samples.device("off")
        EnrollFlowStub.script(host, [challenge, try reply(Samples.case("off: enroll"))])
        return try await SharedPreferences.$injected.withValue(preferences) {
            var client = try Harness.client(host: host, device: device)
            if !isTrusted {
                client.keyProof = AccountKeyProof(trust: Keys.trust, carried: try Keys.list(number: 1, keys: [("another-key", "active")]), preferences: preferences) {
                    throw URLError(.notConnectedToInternet)
                }
            }
            let clock = try Samples.clock()
            return try await client.enroll(accountJWT: Samples.accountJWT(try Samples.account(of: challenge)), deviceName: device.name,
                                           persistToken: { captured.store($0) }, now: { clock }, protectedDataAvailable: { true })
        }
    }

    @Test func aPhoneAsksForTheProofAndKeepsTheKey() async throws {
        let host = EnrollFlowStub.newHost(), captured = TokenCapture(), preferences = Self.preferences()
        guard case .completed(.enrolled) = try await join(host, reply: { $0 }, captured: captured, preferences: preferences) else {
            Issue.record("the phone didn't join")
            return
        }
        #expect(captured.stored.count == 1)
        #expect(AccountClient.independentSigningPin(preferences: preferences) != nil)
    }

    @Test func aReplyWithoutAProofLeavesNothingBehind() async throws {
        let host = EnrollFlowStub.newHost(), captured = TokenCapture(), preferences = Self.preferences()
        await #expect(throws: EnrollmentError.accountKeyUnproven) {
            try await join(host, reply: { $0 }, captured: captured, preferences: preferences, isTrusted: false)
        }
        #expect(captured.stored.isEmpty && AccountClient.independentSigningPin(preferences: preferences) == nil)
        #expect((try? FedSettings.loadForEnrollment(preferences: preferences))?.accountULID.isEmpty != false)
    }

    /// CortexKit could vouch for another key than before. Only the person can know whether that was meant to happen.
    @Test func anotherKeyThanTheRecordedOneIsRefusedForTheSameAccount() async throws {
        let captured = TokenCapture(), preferences = Self.preferences()
        let account = try Samples.account(of: Samples.case("off: enroll challenge"))
        var settings = try FedSettings.loadForEnrollment(preferences: preferences)
        settings.accountULID = account
        settings.accountKeyId = "0000000000000000"
        settings.accountSigningPubkeyHex = HexEncoding.encode(Keys.key("another account key").publicKey.rawRepresentation)
        settings.save(preferences: preferences)
        await #expect(throws: EnrollmentError.accountKeyChanged) {
            try await join(EnrollFlowStub.newHost(), reply: { $0 }, captured: captured, preferences: preferences)
        }
        #expect(captured.stored.isEmpty)
        #expect(AccountClient.independentSigningPin(preferences: preferences)?.keyID == "0000000000000000")

        // "Allow a different account" is how the person says that it was. The next joining takes the key that CortexKit vouches for.
        #expect(AccountClient.forgetAccountPin(preferences: preferences))
        guard case .completed = try await join(EnrollFlowStub.newHost(), reply: { $0 }, captured: captured, preferences: preferences) else {
            Issue.record("the phone didn't join")
            return
        }
        #expect(AccountClient.independentSigningPin(preferences: preferences)?.keyID != "0000000000000000")
    }

    /// The next account may be another one, whose key was never this phone's.
    @Test func theKeyOfAForgottenAccountIsNoMeasureForTheNextOne() throws {
        let preferences = Self.preferences(), client = AccountClient(preferences: preferences)
        var settings = try FedSettings.loadForEnrollment(preferences: preferences)
        settings.accountULID = try Samples.account(of: Samples.case("off: enroll challenge"))
        settings.accountKeyId = "0000000000000000"
        settings.accountSigningPubkeyHex = HexEncoding.encode(Keys.key("another account key").publicKey.rawRepresentation)
        settings.save(preferences: preferences)
        guard case .recorded = client.collectTrust() else {
            Issue.record("the recorded key wasn't used")
            return
        }
        AccountClient.forgetAccountPin(preferences: preferences)
        guard case .proof = client.collectTrust() else {
            Issue.record("the forgotten account's key was used")
            return
        }
    }

    @Test(arguments: [EnrollmentError.accountKeyUnproven, .accountKeyChanged])
    func theRefusalHasASentenceOfItsOwn(_ error: EnrollmentError) {
        let sentence = EnrollmentFailureNotice(error, while: .enroll).sentence(accountRecovery: .gear)
        #expect(sentence.contains("so it didn't join") && sentence != EnrollmentFailureNotice(CancellationError(), while: .enroll).sentence(accountRecovery: .gear))
    }
}

import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// How the app does what the shared rules of an approval ask for: each call has one end, an answer goes out once, and the two keys sign only what
/// they may.
@MainActor
struct ApprovalHandsTests {
    private typealias Rules = ApprovalMachine
    private nonisolated static let computer = ConfigConsentClient.sampleComputer
    private static let served = Data(#"{"elicitationId":"el_1","servedAtMs":1800000005000,"state":"pending"}"#.utf8)
    private static let reply = ConfigConsentClient.Reply.body(Data(#"{"result":{"state":"pending","elicitationId":"el_1","servedAtMs":1800000005000}}"#.utf8))

    private static func call(_ operation: String = "consent.answer", service: String = "cingulate") throws -> Rules.Call {
        let params = #"{"elicitationId":"el_1","choiceId":"allow_once","clientFeatures":["option-group"]}"#
        return try JSONDecoder().decode(Rules.Call.self, from: JSONSerialization.data(withJSONObject: [
            "computer": computer, "service": service, "operation": operation, "params": params]))
    }

    private func calls(_ client: ConfigConsentClient, clock: ServedClock? = nil) -> ApprovalCalls {
        ApprovalCalls(client: { $0 == Self.computer ? client : nil }, clock: { _ in clock }, now: { .init(steady: 700, real: 1_800_000_000_000) },
                      clockAhead: { nil })
    }

    // MARK: Calls

    @Test func aReadHandsOnTheBytesAndSetsTheComputersClock() async throws {
        let client = ConfigConsentClient(), clock = ServedClock()
        await client.script(.consentGet, Self.reply)
        await client.script(.consentGet, .refusal("elicitation_not_found"))
        let calls = calls(client, clock: clock)
        guard case let .answered(body, age) = await calls.read(try Self.call("consent.get")) else { Issue.record("no card"); return }
        #expect(body == Self.served && age.asked == 700)
        #expect(try #require(clock.nowMillis()) >= 1_800_000_005_000)
        guard case .refused("elicitation_not_found", _) = await calls.read(try Self.call("consent.get")) else { Issue.record("no refusal"); return }
        guard case .failed = await calls.read(try Self.call("consent.get")) else { Issue.record("a lost read has a code"); return }
    }

    @Test func anAnswerHasItsReplyOrItsRefusal() async throws {
        let client = ConfigConsentClient()
        await client.script(.consentAnswer, Self.reply)
        await client.script(.consentAnswer, .refusal("elicitation_expired"))
        guard case .answered(Self.served, _) = await calls(client).answer(try Self.call(), mayLeave: { true }) else { return #expect(Bool(false)) }
        guard case .refused("elicitation_expired", _) = await calls(client).answer(try Self.call(), mayLeave: { true }) else { return #expect(Bool(false)) }
        let sent = await client.calls(.consentAnswer)
        #expect(sent.count == 2 && sent[0]["choiceId"] as? String == "allow_once" && sent[0]["clientFeatures"] as? [String] == ["option-group"])
    }

    @Test func anAnswerThatMayNoLongerLeaveIsNotSent() async throws {
        let client = ConfigConsentClient()
        guard case .notSent = await calls(client).answer(try Self.call(), mayLeave: { false }) else { return #expect(Bool(false)) }
        #expect(await client.calls(.consentAnswer).isEmpty)
    }

    /// The reply is lost, and the connection doesn't know what became of the answer either. Then the request itself is read, and nothing goes
    /// out a second time.
    @Test func afterALostReplyTheRequestIsRead() async throws {
        let client = ConfigConsentClient()
        await client.script(.consentAnswer, .lost)
        await client.script(.consentGet, Self.reply)
        guard case let .notKnown(card?) = await calls(client).answer(try Self.call(), mayLeave: { true }) else { return #expect(Bool(false)) }
        #expect(card.card == Self.served && card.computer == Self.computer)
        #expect(await client.calls(.consentAnswer).count == 1)
        #expect(await Set(client.calls(.consentGet)[0].keys) == ["elicitationId", "clientFeatures"])
    }

    @Test(arguments: [("consent.answer", "claustrum"), ("rooms.post", "prefrontal-core"), ("consent.invented", "cingulate")])
    func onlyApprovalsOwnOperationsAreCalled(_ operation: String, _ service: String) async throws {
        let client = ConfigConsentClient()
        guard case .notSent = await calls(client).answer(try Self.call(operation, service: service), mayLeave: { true }) else { return #expect(Bool(false)) }
        guard case .failed = await calls(client).read(try Self.call(operation, service: service)) else { return #expect(Bool(false)) }
        #expect(await client.requests.isEmpty)
    }

    // MARK: Keys

    private func keys(_ phone: TapPhone, _ client: ConfigConsentClient, hasPasscode: Bool = true, clock: ServedClock? = nil) -> ApprovalKeys {
        ApprovalKeys(registry: phone.registry, client: { $0 == Self.computer ? client : nil }, clock: { _ in clock },
                     now: { .init(steady: 700, real: 1_800_000_000_000) }, hasPasscode: { hasPasscode })
    }

    private static func about(vault: Bool = false) throws -> Rules.SignsFor {
        let vault = vault ? #"{"vault": "vault-1"}"# : "null"
        return try JSONDecoder().decode(Rules.SignsFor.self, from: Data(#"{"computer": "\#(computer)", "vault": \#(vault), "cardChecksToo": false, "namesThePairing": false}"#.utf8))
    }

    /// The first thing that is said.
    private func signing(_ keys: ApprovalKeys, couldTakeATap: Bool = false, about: Rules.SignsFor? = nil) async throws -> Rules.Signing {
        let about = try about ?? Self.about()
        let (news, more) = AsyncStream<Rules.Signing>.makeStream()
        let following = Task { await keys.follow(about, couldTakeATap: couldTakeATap) { more.yield($0) } }
        defer { following.cancel() }
        for await one in news { return one }
        throw CancellationError()
    }

    @Test func aPhoneThatIsRegisteredSignsAndNamesItsPairing() async throws {
        let phone = try TapPhone(), client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTestsHelpers.reply("status_registered"))
        await phone.follow(client)
        let keys = keys(phone, client)
        let said = try await signing(keys)
        guard case let .ready(signer) = said.here, case .not = said.second else { return #expect(Bool(false)) }
        let facts = try ConfigConsentKeyTestsHelpers.facts("status_registered")
        #expect(try signer.key == phone.approvalSigner().publicKeyX963() && signer.pairing == facts.deviceFingerprint)
        #expect(signer.session?.pairingID == facts.pairingID && signer.session?.computer == Self.computer)

        guard case let .signature(bytes) = await keys.sign(Data("a permission".utf8), reason: "Test", for: try Self.about()).end else { return #expect(Bool(false)) }
        #expect(SecretSignature.isValid(bytes, for: Data("a permission".utf8), publicKey: signer.key))
        phone.approvalMaker.signingRefusal = .authenticationRefused
        guard case .cancelled = await keys.sign(Data("a permission".utf8), reason: "Test", for: try Self.about()).end else { return #expect(Bool(false)) }
    }

    /// An hour that begins with the yes is signed with the computer's time. When the computer refuses that time, its reply brings the
    /// right one, and the next yes would be refused in the same way if the rules kept the old one.
    @Test func aComputersClockThatWasSetIsToldToTheRules() async throws {
        let phone = try TapPhone(), client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTestsHelpers.reply("status_registered"))
        await phone.follow(client)
        let start = ContinuousClock.now, clock = ServedClock(steadyNow: { start })
        clock.set(from: [["servedAtMs": 1_700_000_000_000]], at: start)
        let keys = keys(phone, client, clock: clock), about = try Self.about()
        let (news, more) = AsyncStream<Rules.Signing>.makeStream()
        let following = Task { await keys.follow(about, couldTakeATap: false) { more.yield($0) } }
        defer { following.cancel() }
        var said = news.makeAsyncIterator()
        #expect(await said.next()?.clock == 1_700_000_000_000 - 700)
        // 400 ms are a slower reply, not a clock that was set. If they were passed on, they'd be the next thing that is said.
        clock.set(from: [["servedAtMs": 1_700_000_000_400]], at: start)
        try await Task.sleep(for: .milliseconds(50))
        clock.set(from: [["servedAtMs": 1_700_003_600_000]], at: start)
        #expect(await said.next()?.clock == 1_700_003_600_000 - 700)
    }

    @Test func aPhoneThatMayNotSignSaysWhy() async throws {
        let phone = try TapPhone(), client = ConfigConsentClient()
        guard case .not(.preparing) = try await signing(keys(phone, client)).here else { Issue.record("no session yet"); return }
        guard case .not(.noScreenLock) = try await signing(keys(phone, client, hasPasscode: false)).here else { return #expect(Bool(false)) }
        await client.setOffersConsentKeys(false)
        await phone.follow(client)
        guard case .not(.notAccepted) = try await signing(keys(phone, client)).here else { Issue.record("the computer takes no key"); return }
        let elsewhere = try await signing(keys(phone, client), about: Self.about(vault: true))
        guard case .not(.vaultIsElsewhere) = elsewhere.here else { Issue.record("no computer of this phone has the vault"); return }
    }

    /// One finger for both: the first key introduces the second one, which then signs without asking.
    @Test func theFirstKeyIntroducesTheSecond() async throws {
        let phone = try TapPhone(), client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTestsHelpers.reply("status_registered"))
        await phone.follow(client)
        let keys = keys(phone, client)
        guard case .not = try await signing(keys).second else { Issue.record("nothing needs a second key"); return }
        #expect(phone.tapMaker.keysMade == 0)
        guard case let .new(key) = try await signing(keys, couldTakeATap: true).second else { return #expect(Bool(false)) }
        #expect(phone.storedItem == nil, "a key that nobody has introduced isn't kept")
        guard case .notPossible = await keys.signByTap(Data("a tap".utf8), with: key) else { return #expect(Bool(false)) }

        let statement = Data(TapKeySamples.statement.utf8)
        guard case let .signature(signature) = await keys.sign(statement, reason: "Test", for: try Self.about()).end else { return #expect(Bool(false)) }
        #expect(await keys.introduce(key, statement: statement, signature: Data(signature.dropLast()), to: Self.computer) == false)
        #expect(phone.storedItem == nil)
        await client.script(.tapKeyStatus, try TapKeySamples.reply("none"))
        await client.script(.tapKeyRegister, try TapKeySamples.reply("registered"))
        #expect(await keys.introduce(key, statement: statement, signature: signature, to: Self.computer))
        guard case .known(key) = try await signing(keys).second else { return #expect(Bool(false)) }
        guard case let .signature(tapped) = await keys.signByTap(Data("a tap".utf8), with: key) else { return #expect(Bool(false)) }
        #expect(SecretSignature.isValid(tapped, for: Data("a tap".utf8), publicKey: key))
        #expect(phone.tapMaker.keysMade == 1)
    }

    // MARK: The field

    @Test func theFieldIsSealedAndEmptied() async throws {
        let entry = SealedTextEntry(), field = ApprovalField(), key = Curve25519.KeyAgreement.PrivateKey(), info = Data("the card".utf8)
        field.entry = entry
        entry.text = "tide"
        let sealed = try #require(field.seal(to: key.publicKey.rawRepresentation, info: info, maxBytes: 4))
        #expect(entry.text.isEmpty)
        var opened = try HPKE.Recipient(privateKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: info,
                                        encapsulatedKey: try #require(Base64URL.decode(sealed.enc)))
        #expect(try opened.open(try #require(Base64URL.decode(sealed.ciphertext)), authenticating: Data()) == Data("tide".utf8))
        entry.text = "tides"
        #expect(field.seal(to: key.publicKey.rawRepresentation, info: info, maxBytes: 4) == nil && entry.text.isEmpty)
        #expect(field.seal(to: key.publicKey.rawRepresentation, info: info, maxBytes: 4) == nil, "an empty field has nothing to seal")
    }
}

import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso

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
        guard case let .answered(body, age) = await calls.read(try Self.call("consent.get")) else { return #expect(Bool(false), "no card") }
        #expect(body == Self.served && age.asked == 700)
        #expect(try #require(clock.nowMillis()) >= 1_800_000_005_000)
        guard case .refused("elicitation_not_found", _) = await calls.read(try Self.call("consent.get")) else { return #expect(Bool(false), "no refusal") }
        guard case .failed = await calls.read(try Self.call("consent.get")) else { return #expect(Bool(false), "a lost read has a code") }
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

    private func keys(_ phone: TapPhone, _ client: ConfigConsentClient, hasPasscode: Bool = true) -> ApprovalKeys {
        ApprovalKeys(registry: phone.registry, client: { $0 == Self.computer ? client : nil }, clock: { _ in nil },
                     now: { .init(steady: 700, real: 1_800_000_000_000) }, hasPasscode: { hasPasscode })
    }

    private static func about(vault: Bool = false) throws -> Rules.SignsFor {
        let vault = vault ? #"{"vault": "vault-1"}"# : "null"
        return try JSONDecoder().decode(Rules.SignsFor.self, from: Data(#"{"computer": "\#(computer)", "vault": \#(vault), "cardChecksToo": false}"#.utf8))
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
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        await phone.follow(client)
        let keys = keys(phone, client)
        let said = try await signing(keys)
        guard case let .ready(signer) = said.here, case .not = said.second else { return #expect(Bool(false)) }
        let facts = try ConfigConsentKeyTests.facts("status_registered")
        #expect(try signer.key == phone.approvalSigner().publicKeyX963() && signer.pairing == facts.deviceFingerprint)
        #expect(signer.session?.pairingID == facts.pairingID && signer.session?.computer == Self.computer)

        guard case let .signature(bytes) = await keys.sign(Data("a permission".utf8), reason: "Test", on: Self.computer).end else { return #expect(Bool(false)) }
        #expect(SecretSignature.isValid(bytes, for: Data("a permission".utf8), publicKey: signer.key))
        phone.approvalMaker.signingRefusal = .authenticationRefused
        guard case .cancelled = await keys.sign(Data("a permission".utf8), reason: "Test", on: Self.computer).end else { return #expect(Bool(false)) }
    }

    @Test func aPhoneThatMayNotSignSaysWhy() async throws {
        let phone = try TapPhone(), client = ConfigConsentClient()
        guard case .not(.preparing) = try await signing(keys(phone, client)).here else { return #expect(Bool(false), "no session yet") }
        guard case .not(.noScreenLock) = try await signing(keys(phone, client, hasPasscode: false)).here else { return #expect(Bool(false)) }
        await client.setOffersConsentKeys(false)
        await phone.follow(client)
        guard case .not(.notAccepted) = try await signing(keys(phone, client)).here else { return #expect(Bool(false), "the computer takes no key") }
        let elsewhere = try await signing(keys(phone, client), about: Self.about(vault: true))
        guard case .not(.notAccepted) = elsewhere.here else { return #expect(Bool(false), "a vault's request has its own page") }
    }

    /// One finger for both: the first key introduces the second one, which then signs without asking.
    @Test func theFirstKeyIntroducesTheSecond() async throws {
        let phone = try TapPhone(), client = ConfigConsentClient()
        await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
        await phone.follow(client)
        let keys = keys(phone, client)
        guard case .not = try await signing(keys).second else { return #expect(Bool(false), "nothing needs a second key") }
        #expect(phone.tapMaker.keysMade == 0)
        guard case let .new(key) = try await signing(keys, couldTakeATap: true).second else { return #expect(Bool(false)) }
        #expect(phone.storedItem == nil, "a key that nobody has introduced isn't kept")
        guard case .notPossible = await keys.signByTap(Data("a tap".utf8), with: key) else { return #expect(Bool(false)) }

        let statement = Data(TapKeySamples.statement.utf8)
        guard case let .signature(signature) = await keys.sign(statement, reason: "Test", on: Self.computer).end else { return #expect(Bool(false)) }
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

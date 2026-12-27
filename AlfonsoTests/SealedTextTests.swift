import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum SealedTextSamples {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/sealed-text-v1.1")

    static func object(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func card(_ name: String = "phone-card-reply", live: Bool = false) throws -> [String: Any] {
        var card = try #require(object(name)["result"] as? [String: Any])
        if live { card["expiresAtMs"] = Int64(Date().timeIntervalSince1970 * 1_000) + 300_000 }
        return card
    }

    static func input() throws -> [String: Any] {
        let inputs = try #require(card()["inputs"] as? [[String: Any]])
        return try #require(inputs.first)
    }
}

private actor SealedTextClient: ManagementClient {
    private var card: Data
    private var reply: Data
    private var lost = false
    private var recorded: Data?
    private var finalLookup = false
    private(set) var calls: [[String: any Sendable]] = []
    private(set) var lookups = 0
    private(set) var reads = 0

    init(card: Data, choice: String = "allow_once") throws {
        self.card = card
        var answered = try #require(JSONSerialization.jsonObject(with: card) as? [String: Any])
        answered["state"] = "answered"
        answered["answeredChoiceId"] = choice
        if choice == "allow_once" { answered["input_supplied"] = true }
        reply = ConsentFixture.data(["ok": true, "alreadyAnswered": false, "elicitation": answered])
    }

    func loseReply(final: Bool = false, recorded: Bool = false) {
        lost = true
        finalLookup = final
        self.recorded = recorded ? reply : nil
    }

    func makeLookupFinal() { finalLookup = true }
    func isOperationAvailable(_ method: String) async -> Bool { method.hasPrefix("consent.") }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == "consent.get" { reads += 1; return card }
        throw ManagementCallError(message: "unscripted")
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        #expect(method == "consent.answer")
        calls.append(params)
        if lost {
            throw ManagementTrackedCallError(effect: "sealed-answer", underlying: URLError(.networkConnectionLost))
        }
        return ManagementTrackedReply(body: reply, effect: "sealed-answer")
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        #expect(effect == "sealed-answer")
        lookups += 1
        if let recorded { return recorded }
        if finalLookup { throw FedFailure.indeterminateMutation }
        throw FedSettledOutcomeError.timedOut
    }
}

@MainActor
struct SealedTextTests {
    @Test func samplesAreByteExactAndComplete() throws {
        let directory = SealedTextSamples.directory
        let manifest = try Data(contentsOf: directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentCardExplanationSamples.digest(manifest) == "fc269f95667a969ed4a672d19dc8035208a10709de9adf3012b40539bf9cddd2")
        var names = Set<String>()
        for row in String(decoding: manifest, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            names.insert(name)
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            #expect(ConsentCardExplanationSamples.digest(data) == String(parts[0]), "\(name) changed")
        }
        #expect(names.count == 41)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) == names.union(["SHA256SUMS"]))
    }

    @Test func readsTheServedInputAndRedactedReadBack() throws {
        for name in ["phone-card-reply", "desktop-card-reply"] {
            let record = try ElicitationRecord(wire: SealedTextSamples.card(name))
            let input = try #require(record.sealedTextInput)
            #expect(!record.inputsUnreadable)
            #expect(input.id == "password")
            #expect(input.label == "Sudo password")
            #expect(input.maxBytes == 64)
            #expect(Base64URL.encode(input.publicKey) == "0_vt24sUrJtHzJMRhKkuA7CAd628uXGRAeAQWvTGSlw")
        }
        let settled = try ElicitationRecord(wire: SealedTextSamples.card("phone-read-back-reply"))
        #expect(settled.inputSupplied)
        #expect(!settled.isPending)
        var ordinary = try SealedTextSamples.card()
        ordinary.removeValue(forKey: "inputs")
        #expect(try ElicitationRecord(wire: ordinary).sealedTextInput == nil)
        ordinary["inputs"] = []
        #expect(try !ElicitationRecord(wire: ordinary).inputsUnreadable)
    }

    /// Nobody reads what is signed on a card that says it's an ordinary one, so its own words may ask for something else.
    @Test(arguments: ["grant", "configPlan", "secretUse", "vaultAccess"])
    func anOrdinaryCardWithASignedPartCanOnlyBeDeclined(_ part: String) throws {
        var card = try SealedTextSamples.card()
        card.removeValue(forKey: "inputs")
        #expect(try !ElicitationRecord(wire: card).inputsUnreadable)
        card[part] = NSNull()
        #expect(try !ElicitationRecord(wire: card).inputsUnreadable)
        card[part] = [String: Any]()
        #expect(try ElicitationRecord(wire: card).inputsUnreadable)
    }

    @Test func malformedInputsLeaveOnlyTheDeclinePath() async throws {
        let original = try SealedTextSamples.input()
        var badInputs: [Any] = [NSNull(), "sealed_text", [:], [original, original], [NSNull()]]
        for key in ["kind", "id", "label", "max_bytes", "hpke"] {
            var missing = original
            missing.removeValue(forKey: key)
            badInputs.append([missing])
        }
        for (key, values) in [
            "kind": ["text", NSNull()] as [Any], "id": ["", 3] as [Any], "label": ["", false] as [Any],
            "max_bytes": [0, -1, 4097, 1.5, true, "64", NSNull()] as [Any],
            "hpke": [NSNull(), "bad"] as [Any],
        ] {
            for value in values {
                var bad = original; bad[key] = value; badInputs.append([bad])
            }
        }
        let key = try #require((original["hpke"] as? [String: Any])?["public_key"] as? String)
        for hpke: [String: Any] in [
            ["suite": "unknown", "public_key": key], ["public_key": key], ["suite": SealedTextInput.suite],
            ["suite": SealedTextInput.suite, "public_key": key + "="],
            ["suite": SealedTextInput.suite, "public_key": String(repeating: "A", count: 42)],
            ["suite": SealedTextInput.suite, "public_key": String(repeating: "A", count: 44)],
            ["suite": SealedTextInput.suite, "public_key": "+++///"],
            ["suite": SealedTextInput.suite, "public_key": true],
            ["suite": SealedTextInput.suite, "public_key": key, "extra": 1],
        ] {
            var bad = original; bad["hpke"] = hpke; badInputs.append([bad])
        }
        var extra = original; extra["extra"] = 1; badInputs.append([extra])
        for inputs in badInputs {
            var wire = try SealedTextSamples.card(live: true); wire["inputs"] = inputs
            let record = try ElicitationRecord(wire: wire)
            #expect(record.inputsUnreadable)
            #expect(record.sealedTextInput == nil)
            let grant = try #require(record.options.first(where: { $0.effect.isGrant }))
            let decline = try #require(record.options.first(where: { $0.effect.isDecline }))
            try checkOnlyDecline(record, grant: grant.id, decline: decline.id)
        }
    }

    @Test(arguments: ["secret_use", "config_plan", "flow_install", "package", "unknown"])
    func aTypedInputOnAnotherKindCannotGrant(_ kind: String) throws {
        var wire = try SealedTextSamples.card(live: true)
        wire["kind"] = kind
        wire["inputs"] = [try SealedTextSamples.input()]
        let record = try ElicitationRecord(wire: wire)
        #expect(record.inputsUnreadable)
        let grant = try #require(record.options.first(where: { $0.effect.isGrant }))
        let decline = try #require(record.options.first(where: { $0.effect.isDecline }))
        try checkOnlyDecline(record, grant: grant.id, decline: decline.id)
    }

    @Test func anEmptyInputListDoesNotHoldAnOrdinaryApproval() throws {
        var wire = try SealedTextSamples.card()
        wire["kind"] = "package"
        wire["inputs"] = [] as [Any]
        let phone = try ApprovalPageTests.Phone(ConsentFixture.data(wire))
        #expect(phone.page?.what?.field == nil)
        let grant = try #require(phone.page?.options.first { $0.allows })
        phone.advance(1_000)
        try phone.tap(grant.id)
        #expect(!phone.asked.contains { if case .seal = $0 { true } else { false } })
        let answers = phone.asked.compactMap { action -> ApprovalPageTests.Rules.Call? in
            if case let .answer(_, call, _, _, _) = action { return call }
            return nil
        }
        try #require(answers.count == 1)
        let sent = try #require(JSONSerialization.jsonObject(with: Data(answers[0].params.utf8)) as? [String: Any])
        #expect(sent["choiceId"] as? String == grant.id && sent["inputs"] == nil)
    }

    private func checkOnlyDecline(_ record: ElicitationRecord, grant: String, decline: String?) throws {
        let phone = try ApprovalPageTests.Phone(record)
        phone.advance(1_000)
        let page = try #require(phone.page)
        #expect(!page.options.contains { $0.allows })
        phone.tell(.send(.init(version: page.version, choices: page.choices, option: grant)))
        try phone.tap(grant)
        #expect(phone.asked.allSatisfy { if case .answer = $0 { false } else { true } })
        if let decline {
            try phone.tap(decline)
            guard case let .answer(_, call, _, _, _)? = phone.asked.last else { Issue.record("No plain decline"); return }
            let sent = try #require(JSONSerialization.jsonObject(with: Data(call.params.utf8)) as? [String: Any])
            #expect(sent["choiceId"] as? String == decline && sent["inputs"] == nil)
        } else {
            #expect(page.options.isEmpty)
        }
    }

    @Test func canonicalInfoIsExactAndBindsCardFieldAndRound() throws {
        #expect(String(decoding: try sealingInfo(), as: UTF8.self) ==
                "{\"card\":\"el_1\",\"field\":\"password\",\"round\":0,\"v\":\"ck-sealed-text/v1\"}")
        #expect(String(decoding: try sealingInfo(card: "el_2", round: 3), as: UTF8.self) ==
                "{\"card\":\"el_2\",\"field\":\"password\",\"round\":3,\"v\":\"ck-sealed-text/v1\"}")
    }

    private func sealingInfo(card: String = "el_1", round: Int = 0) throws -> Data {
        var wire = try SealedTextSamples.card()
        wire["elicitationId"] = card
        if round != 0 { wire["round"] = round }
        let phone = try ApprovalPageTests.Phone(JSONSerialization.data(withJSONObject: wire))
        return try phone.requestSeal(bytes: 6).info
    }

    @Test func roundTripUsesBoundInfoAndRejectsDifferentInfo() throws {
        let recipientKey = Curve25519.KeyAgreement.PrivateKey()
        let text = " e\u{301}🔐\n "
        let field = ApprovalField(), entry = SealedTextEntry()
        field.entry = entry
        entry.text = text
        let answer = try #require(field.seal(to: recipientKey.publicKey.rawRepresentation, info: sealingInfo(), maxBytes: 128))
        #expect(entry.text.isEmpty)
        let enc = try #require(Base64URL.decode(answer.enc))
        let ciphertext = try #require(Base64URL.decode(answer.ciphertext))
        #expect(enc.count == 32)
        #expect(ciphertext.count == text.utf8.count + 16)
        let expected = Data("{\"card\":\"el_1\",\"field\":\"password\",\"round\":0,\"v\":\"ck-sealed-text/v1\"}".utf8)
        var recipient = try HPKE.Recipient(privateKey: recipientKey, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                           info: expected, encapsulatedKey: enc)
        #expect(try recipient.open(ciphertext, authenticating: Data()) == Data(text.utf8))
        for different in [
            Data(),
            Data("{\"card\":\"el_2\",\"field\":\"password\",\"round\":0,\"v\":\"ck-sealed-text/v1\"}".utf8),
            Data("{\"card\":\"el_1\",\"field\":\"other\",\"round\":0,\"v\":\"ck-sealed-text/v1\"}".utf8),
            Data("{\"card\":\"el_1\",\"field\":\"password\",\"round\":1,\"v\":\"ck-sealed-text/v1\"}".utf8),
        ] {
            var wrong = try HPKE.Recipient(privateKey: recipientKey, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                           info: different, encapsulatedKey: enc)
            #expect(throws: (any Error).self) { try wrong.open(ciphertext, authenticating: Data()) }
        }
    }

    private func producerRecipient(info: Data) throws -> (HPKE.Recipient, Data) {
        // Fixtures/sealed-text-v1.1/README.md publishes this invented private key.
        let privateKey = Data([
            0x00, 0x5f, 0x17, 0x45, 0x05, 0x83, 0x97, 0xe7,
            0x67, 0x44, 0x93, 0x39, 0xf0, 0xe3, 0x91, 0x0c,
            0x1f, 0x94, 0x5e, 0x96, 0x45, 0x62, 0x60, 0xf6,
            0x88, 0x18, 0x2a, 0x90, 0x43, 0x13, 0x41, 0x2c,
        ])
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        let input = try SealedTextInput(wire: SealedTextSamples.input())
        #expect(key.publicKey.rawRepresentation == input.publicKey)
        let request = try SealedTextSamples.object("approve-request")
        let params = try #require(request["params"] as? [String: Any])
        let sealed = try #require((params["inputs"] as? [[String: String]])?.first)
        let encodedKey = try #require(sealed["enc"])
        let encodedCiphertext = try #require(sealed["ciphertext"])
        let enc = try #require(Base64URL.decode(encodedKey))
        let ciphertext = try #require(Base64URL.decode(encodedCiphertext))
        let recipient = try HPKE.Recipient(privateKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                           info: info, encapsulatedKey: enc)
        return (recipient, ciphertext)
    }

    @Test func opensProducerCiphertextWithAppEncodedInfo() throws {
        var (recipient, ciphertext) = try producerRecipient(info: sealingInfo())
        let plaintext = try recipient.open(ciphertext, authenticating: Data())
        #expect(plaintext == Data("invented-sudo-password".utf8))
    }

    @Test func producerCiphertextCannotOpenWithEmptyInfo() throws {
        var (recipient, ciphertext) = try producerRecipient(info: Data())
        #expect(throws: (any Error).self) { try recipient.open(ciphertext, authenticating: Data()) }
    }

    @Test func limitsCountExactUTF8WithoutTrimmingOrNormalization() throws {
        var wire = try SealedTextSamples.input(); wire["max_bytes"] = 4
        let input = try SealedTextInput(wire: wire), info = try sealingInfo()
        let field = ApprovalField(), entry = SealedTextEntry()
        field.entry = entry
        for (text, fits) in [("", false), ("    ", true), ("🔐", true), ("🔐a", false), ("éé", true), ("e\u{301}e\u{301}", false)] {
            entry.text = text
            #expect((field.seal(to: input.publicKey, info: info, maxBytes: input.maxBytes) != nil) == fits)
            #expect(entry.text.isEmpty)
        }
        for limit in [1, 4096] {
            wire["max_bytes"] = limit
            #expect(try SealedTextInput(wire: wire).maxBytes == limit)
        }
    }

    @Test func approveAndDeclineMatchServedRequestMembers() async throws {
        for choice in ["allow_once", "deny"] {
            let wire = try SealedTextSamples.card()
            let record = try ElicitationRecord(wire: wire)
            let client = try SealedTextClient(card: ConsentFixture.data(wire), choice: choice)
            let phone = try ApprovalPageTests.Phone(record)
            phone.advance(1_000)
            let field = ApprovalField(), entry = SealedTextEntry()
            field.entry = entry
            entry.text = "invented-sudo-password"
            if choice == "allow_once" {
                let (version, key, info, maxBytes) = try phone.requestSeal(for: choice, bytes: entry.text.utf8.count)
                let sealed = try #require(field.seal(to: key, info: info, maxBytes: maxBytes))
                #expect(entry.text.isEmpty)
                phone.tell(.sealed(version: version, sealed: sealed))
            } else {
                let input = try #require(phone.page?.what?.field)
                phone.tell(.fieldChanged(version: input.version, bytes: UInt(entry.text.utf8.count)))
                try phone.tap(choice)
            }
            guard case let .answer(number, call, _, _, _)? = phone.asked.last else { Issue.record("No answer was sent"); continue }
            let now = phone.now
            let calls = ApprovalCalls(client: { _ in client }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
            phone.tell(.answered(number: number, end: await calls.answer(call, mayLeave: { true })))
            #expect(await client.calls.count == 1)
            #expect(phone.asked.filter { if case .seal = $0 { true } else { false } }.count == (choice == "deny" ? 0 : 1))
            let sent = try #require(await client.calls.first)
            var actual = sent.mapValues { $0 as Any }
            let sample = try SealedTextSamples.object(choice == "deny" ? "decline-request" : "approve-request")
            #expect(sample["method"] as? String == "consent.answer")
            let expected = try #require(sample["params"] as? [String: Any])
            // Existing phone answers declare capabilities. A decline may also
            // carry its existing round guard; neither is new sealed payload.
            let allowedExistingExtras: Set<String> = choice == "deny"
                ? ["clientFeatures", "expectedRound"] : ["clientFeatures"]
            #expect(Set(actual.keys).subtracting(expected.keys).isSubset(of: allowedExistingExtras))
            #expect((actual["clientFeatures"] as? [String])?.contains(ElicitationWireKeys.featureServedTime) == true)
            for extra in allowedExistingExtras { actual.removeValue(forKey: extra) }
            if choice == "allow_once" {
                let input = try #require((actual["inputs"] as? [[String: String]])?.first)
                #expect(Set(input.keys) == ["id", "enc", "ciphertext"])
                #expect(Base64URL.decode(try #require(input["enc"]))?.count == 32)
                #expect(Base64URL.decode(try #require(input["ciphertext"]))?.count == 38)
                var comparable = input
                let expectedInput = try #require((expected["inputs"] as? [[String: String]])?.first)
                comparable["enc"] = expectedInput["enc"]
                comparable["ciphertext"] = expectedInput["ciphertext"]
                actual["inputs"] = [comparable]
            } else {
                #expect(actual["inputs"] == nil)
            }
            #expect(NSDictionary(dictionary: actual).isEqual(to: expected))
            guard case let .settled(receipt)? = phone.page?.state else { Issue.record("The recording did not settle"); continue }
            #expect(receipt.by == .thisPhone)
        }
    }

    @Test func invalidLengthCannotArmOrSendAnyGrant() async throws {
        var wire = try SealedTextSamples.card(live: true)
        var input = try SealedTextSamples.input(); input["max_bytes"] = 4
        wire["inputs"] = [input]
        var options = try #require(wire["options"] as? [[String: Any]])
        options.append(["id": "broad", "label": "Allow broadly", "effect": "grant", "group": "danger"])
        wire["options"] = options
        let record = try ElicitationRecord(wire: wire)
        let phone = try ApprovalPageTests.Phone(record)
        let field = try #require(phone.page?.what?.field)
        phone.advance(1_000)
        for value in ["", "🔐a"] {
            phone.tell(.fieldChanged(version: field.version, bytes: UInt(value.utf8.count)))
            for grant in record.options.filter(\.effect.isGrant) {
                try sendField(phone, choice: grant.id)
            }
        }
        #expect(!phone.asked.contains { if case .seal = $0 { true } else { false } })
        #expect(!phone.asked.contains { if case .answer = $0 { true } else { false } })
        let grant = try #require(record.options.first(where: { $0.effect.isGrant }))
        _ = try phone.requestSeal(for: grant.id, bytes: 4)
        #expect(phone.asked.filter { if case .seal = $0 { true } else { false } }.count == 1)
    }

    private func sendField(_ phone: ApprovalPageTests.Phone, choice: String = "allow_once") throws {
        let page = try #require(phone.page)
        phone.tell(.send(.init(version: page.version, choices: page.choices, option: choice)))
    }

    private func submitField(_ phone: ApprovalPageTests.Phone, entry: SealedTextEntry) throws -> (UInt64, ApprovalPageTests.Rules.Call) {
        let box = ApprovalField()
        box.entry = entry
        let (version, key, info, maxBytes) = try phone.requestSeal(bytes: entry.text.utf8.count)
        phone.tell(.sealed(version: version, sealed: box.seal(to: key, info: info, maxBytes: maxBytes)))
        guard case let .answer(number, call, _, _, _)? = phone.asked.last else {
            Issue.record("No action sent the sealed answer")
            throw CocoaError(.coderInvalidValue)
        }
        return (number, call)
    }

    @Test func lostReplyReadsRecordedOutcomeWithoutSealingAgain() async throws {
        let wire = try SealedTextSamples.card(live: true)
        let record = try ElicitationRecord(wire: wire)
        let client = try SealedTextClient(card: ConsentFixture.data(wire))
        await client.loseReply(recorded: true)
        let phone = try ApprovalPageTests.Phone(record)
        let entry = SealedTextEntry()
        entry.text = "invented"
        let (number, call) = try submitField(phone, entry: entry)
        let now = phone.now
        let calls = ApprovalCalls(client: { _ in client }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
        let end = await calls.answer(call, mayLeave: { true })
        guard case let .answered(body, _) = end else { Issue.record("The recorded effect wasn't recovered"); return }
        let result = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect((result["elicitation"] as? [String: Any])?["input_supplied"] as? Bool == true)
        phone.tell(.answered(number: number, end: end))
        try sendField(phone)
        #expect(phone.asked.filter { if case .seal = $0 { true } else { false } }.count == 1)
        #expect(await client.calls.count == 1)
        #expect(await client.lookups == 1)
        #expect(phone.page?.what?.field == nil)
        #expect(entry.text.isEmpty)
    }

    @Test func oneAdapterCallReadsTheCardOnceWhenTheEffectCannotBeFound() async throws {
        let wire = try SealedTextSamples.card(live: true)
        let record = try ElicitationRecord(wire: wire)
        let client = try SealedTextClient(card: ConsentFixture.data(wire))
        await client.loseReply(final: true)
        let phone = try ApprovalPageTests.Phone(record)
        let entry = SealedTextEntry()
        entry.text = "invented"
        let (_, call) = try submitField(phone, entry: entry)
        #expect(entry.text.isEmpty)
        let now = phone.now
        let calls = ApprovalCalls(client: { _ in client }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
        guard case let .notKnown(came?) = await calls.answer(call, mayLeave: { true }) else {
            Issue.record("The adapter did not return the fresh reading with the unknown outcome"); return
        }
        let fresh = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: came.card))
        #expect(fresh.isPending && fresh.elicitationID == record.elicitationID)
        #expect(await client.lookups == 1)
        #expect(await client.reads == 1)
        #expect(await client.calls.count == 1)
    }

    @Test func leavingForegroundWipesTheValueAndTheNativeField() {
        let entry = SealedTextEntry()
        let field = UITextField()
        entry.field = field
        entry.text = "invented"
        field.text = "invented"
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        #expect(entry.text.isEmpty)
        #expect(field.text == "")
    }
}

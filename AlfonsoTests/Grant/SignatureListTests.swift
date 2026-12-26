import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso

/// A vault that gives one recorded answer.
private struct ListSampleVault: ManagementClient {
    let reply: Data

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try FedManagementClient.decodeReply(body: reply, method: method)
    }
}

/// Cards approved with one signature over a list, as Approvals recorded them
/// (`grant-card-batch-v2` and `flow-install-grants-v2`).
struct SignatureListSamples: Sendable {
    typealias Object = [String: Any]

    let folder: String
    let card: String
    /// The computer that filed the card.
    var machineID = "10000000000000000000000000000000"

    static let batches = ["two-records", "six-records"].map { Self(folder: "grant-card-batch-v2", card: $0) }
    static let twoKeys = Self(folder: "flow-install-grants-v2", card: "two-keys")
    static let twoKeysAndConnection = Self(folder: "flow-install-grants-v2", card: "two-keys-and-connection")
    static let oneKeyAndConnection = Self(folder: "flow-install-grants-v2", card: "one-key-and-connection",
                                          machineID: "0000000000000000000000000000000b")
    static let oneKey = Self(folder: "flow-install-grants-v2", card: "one-key")
    static let flows = [twoKeys, twoKeysAndConnection, oneKeyAndConnection]
    static let vaultMemberID = "fed-computer:0000000000000000000000000000000a"
    static let recordedNow = Date(timeIntervalSince1970: 1_800_000_000)

    static func bytes(_ folder: String, _ file: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(folder)/\(file)"))
    }

    static func file(_ folder: String, _ name: String) throws -> Object {
        try #require(JSONSerialization.jsonObject(with: bytes(folder, "\(name).json")) as? Object)
    }

    static func object(_ root: Object, _ path: String...) throws -> Object {
        var value = root
        for key in path { value = try #require(value[key] as? Object, "Missing object: \(key)") }
        return value
    }

    static func decoded(_ object: Object, _ key: String) throws -> Data {
        try #require((object[key] as? String).flatMap(Base64URL.decode))
    }

    /// The card a paired phone is served.
    func served() throws -> Object {
        try Self.object(Self.file(folder, card), "get", "reply")
    }

    func recorded(_ device: String = "paired-phone") throws -> Object {
        try Self.object(Self.file(folder, card), "approve", device)
    }

    /// What `device` signed, from `signing-input.json`.
    func signingInput(_ device: String = "paired-phone") throws -> Object {
        try Self.object(Self.file(folder, "signing-input"), card, device)
    }

    func flowBody() throws -> FlowGrantsCardBody {
        try #require(FlowSecretsCard.grantsBody(ElicitationRecord(wire: served(), vault: Self.vaultMemberID), filingMachineID: machineID,
                                                filingMemberID: Self.vaultMemberID))
    }
}

struct SignatureListTests {
    private typealias S = SignatureListSamples

    @Test(arguments: [
        ("grant-card-batch-v2", "fc0dbde8eff5bdd20e42c18197ffbc88dc05a2c19e01bf2b6fbc5dc9cd76a164",
         ["both-forms", "plugins", "refusals", "rsa-answer", "signature-list-member", "signing-input", "six-records", "two-records"]),
        ("flow-install-grants-v2", "00e8985baacc6228eeef1ecdf1151d8c3fba11374117771186aaa523f4700030",
         ["both-forms", "one-key", "one-key-and-connection", "refusals", "rsa-answer", "signature-list-member",
          "signing-input", "two-keys", "two-keys-and-connection"]),
        ("secret-approve-digests-v1", "88aab5a4ee9035a3eb6c7ffdd5c35c2e178cb35eb7becba611e6aeaa828f92a9", ["cases"]),
    ])
    func theSamplesArePinnedByteForByte(folder: String, sums: String, files: [String]) throws {
        func digest(_ data: Data) -> String { Hex.lowercase(Data(SHA256.hash(data: data))) }
        let listed = try S.bytes(folder, "SHA256SUMS")
        #expect(digest(listed) == sums)
        let names = try String(decoding: listed, as: UTF8.self).split(separator: "\n").map { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            try #require(parts.count == 2)
            #expect(try digest(S.bytes(folder, parts[1])) == parts[0], "\(parts[1])")
            return parts[1]
        }
        #expect(Set(names).subtracting(["README.md"]) == Set(files.map { "\($0).json" }))
    }

    /// Every recorded automation and device, P-256 and RSA alike: the list made
    /// from the card's own bytes gives the exact text that was signed.
    @Test func theTextIsTheRecordedOneForEveryAutomationAndDevice() throws {
        var checked = 0
        for sample in S.flows {
            let records = try sample.flowBody().items.map(\.permission.served.record)
            for (device, value) in try S.object(S.file(sample.folder, "signing-input"), sample.card) {
                let input = try #require(value as? S.Object)
                let envelope = input["vault_envelope_b64url"] == nil ? [] : [try S.decoded(input, "vault_envelope_b64url")]
                // The order of the things makes no difference to the text.
                let list = try #require(SignatureList((envelope + records).reversed()))
                #expect(list == SignatureList(records + envelope))
                let key = try S.decoded(input, "public_key_b64url")
                let text = try #require(list.text(fingerprint: Hex.lowercase(Data(SHA256.hash(data: key)))))
                #expect(try text == S.decoded(input, "text_b64url"), "\(sample.card) \(device)")
                #expect(list.digests == (input["digests"] as? [S.Object])?.compactMap { $0["digest"] as? String })
                if input["algorithm"] as? String == "p256" {
                    #expect(try SecretSignature.isValid(S.decoded(input, "signature_b64url"), for: text, publicKey: key))
                }
                checked += 1
            }
        }
        #expect(checked >= 8, "\(checked): a recorded card or device wasn't checked")
    }

    /// The same for permission cards, whose text SignedKit makes.
    @Test func thePermissionCardsTextIsTheRecordedOneForEveryDevice() throws {
        var checked = 0
        for sample in S.batches {
            let served = try sample.served()
            let card = try #require(ElicitationRecord(wire: served).permissionCard)
            let nowMs = try SignedPhone(served).now
            for (device, value) in try S.object(S.file(sample.folder, "signing-input"), sample.card) {
                let input = try #require(value as? S.Object)
                let key = try S.decoded(input, "public_key_b64url")
                let fingerprint = Hex.lowercase(Data(SHA256.hash(data: key)))
                let toSign = try #require(card.prepare(PermissionCard.approve, key: fingerprint, nowMs: nowMs, clock: .computer))
                #expect(try toSign.bytes == S.decoded(input, "text_b64url"), "\(sample.card) \(device)")
                guard input["algorithm"] as? String == "p256" else { continue }
                // With the recorded signature the answer is the recorded one.
                let signature = try S.decoded(input, "signature_b64url")
                let approval = try #require(GrantAnswer.Approval(PermissionCard.approve, toSign, madeAtMs: nowMs, signer: fingerprint,
                                                                 signature: signature, publicKey: key))
                let proof = try #require(GrantAnswer.approve(approval).params["grantListSignature"] as? [String: Any])
                #expect(proof["signature_b64url"] as? String == Base64URL.encode(signature))
                #expect(proof["digests"] as? [String] == (input["digests"] as? [S.Object])?.compactMap { $0["digest"] as? String })
                checked += 1
            }
        }
        #expect(checked >= 2, "\(checked): a recorded card or device wasn't checked")
    }

    @Test func aListHoldsTwoToThirtyTwoDifferentThings() throws {
        let things = (0..<33).map { Data([UInt8($0)]) }
        #expect(SignatureList([]) == nil)
        #expect(SignatureList(Array(things.prefix(1))) == nil)
        #expect(SignatureList(things) == nil)
        #expect(SignatureList([things[0], things[1], things[0]]) == nil)
        for count in [2, 32] {
            let digests = try #require(SignatureList(Array(things.prefix(count)))).digests
            #expect(digests.count == count && digests == digests.sorted())
        }
        let list = try #require(SignatureList(Array(things.prefix(2))))
        for fingerprint in ["", "device", String(repeating: "A", count: 64), String(repeating: "a", count: 63)] {
            #expect(list.text(fingerprint: fingerprint) == nil)
        }
    }

    /// The answer to an automation, with the recorded signature, is the recorded
    /// one. With a connection, the envelope made from
    /// the card is the recorded one, and the vault is called as recorded.
    @Test func theInstallAnswersAreTheRecordedOnes() throws {
        for sample in S.flows {
            let body = try sample.flowBody()
            let recorded = try sample.recorded()
            let choice = try #require(S.object(recorded, "answer", "params")["choiceId"] as? String)
            let proof = try S.object(recorded, "answer", "params", "grantListSignature")
            let signer = try #require(proof["signer"] as? String)
            let der = try S.decoded(proof, "signature_b64url")
            let requests = body.connections.map(\.request)
            let envelope = requests.isEmpty ? nil : try SecretApproval.envelope(
                requests, decision: .allow, duration: .version, deviceFingerprint: signer, now: S.recordedNow)
            let list = try #require(body.signatureList(envelope: envelope))
            if let envelope {
                #expect(try envelope == S.decoded(sample.signingInput(), "vault_envelope_b64url"))
                let call = try S.object(recorded, "vault_part", "call", "params")
                let sent = SecretRequest.approve(envelope: envelope, signature: der, list: list)
                #expect(sent as NSDictionary == call as NSDictionary)
            } else {
                #expect(recorded["vault_part"] == nil)
            }
            let answer = FlowInstallGrantsAnswer(choiceID: choice, signature: .list(list, signer: signer, der: der),
                                                 connections: requests, envelope: envelope)
            #expect(answer.matches(body))
            try expect(answer.params, equalsAnswerOf: sample)
            // One signature that leaves part of the card out isn't an answer to it.
            let partial = FlowInstallGrantsAnswer(
                choiceID: choice, signature: .record(body.items[0].permission, signer: signer, der: der),
                connections: requests, envelope: envelope)
            #expect(!partial.matches(body))
        }
    }

    /// One key is one signed thing, which keeps its own form.
    @Test func oneKeyKeepsItsSingleSignature() throws {
        var served = try S.oneKey.served()
        served["signatureList"] = nil
        let body = try S.oneKey.flowBody()
        #expect(!body.signsList && body.signatureList(envelope: nil) == nil)
        #expect(try FlowSecretsCard.grantsAllowBlocker(ElicitationRecord(wire: served, vault: S.vaultMemberID), body: body,
                                                       nowMillis: 1_800_000_000_000) == nil)
        let proofs = try #require(S.object(S.oneKey.recorded(), "answer", "params")["grantSignatures"] as? [S.Object])
        let signer = try #require(proofs.first?["signer"] as? String)
        let der = try S.decoded(proofs[0], "signature_b64url")
        let answer = FlowInstallGrantsAnswer(choiceID: "install", signature: .record(body.items[0].permission, signer: signer, der: der),
                                             connections: [])
        #expect(answer.matches(body))
        try expect(answer.params, equalsAnswerOf: S.oneKey)
    }

    private func expect(_ params: [String: any Sendable], equalsAnswerOf sample: S) throws {
        var sent = params
        sent["elicitationId"] = "el_1"
        #expect(sent as NSDictionary == (try S.object(sample.recorded(), "answer", "params")) as NSDictionary, "\(sample.card)")
    }

    /// Only the JSON boolean counts, and it is one of the card's terms.
    @Test(arguments: ["missing", "false", #""true""#, "1", "null", "[true]"])
    func anythingButTrueIsNoList(flag: String) throws {
        for sample in [S.batches[0], S.twoKeys] {
            var wire = try sample.served()
            let taking = try ElicitationRecord(wire: wire, vault: S.vaultMemberID)
            #expect(taking.signatureList)
            wire["signatureList"] = flag == "missing" ? nil
                : try JSONSerialization.jsonObject(with: Data(flag.utf8), options: .fragmentsAllowed)
            let read = try ElicitationRecord(wire: wire, vault: S.vaultMemberID)
            #expect(!read.signatureList)
            #expect(!read.hasSameTerms(as: taking) && !taking.hasSameTerms(as: read))
            #expect(!taking.keepsGrantReviewOpen(with: read) && !read.keepsGrantReviewOpen(with: taking))
        }
    }

    /// What Approvals says when something on the computer is too old, when it
    /// can't tell, and on a card that has nothing to put on a list.
    @Test func aCardTakesAListOnlyWhenItsComputerSaysSo() throws {
        for folder in ["grant-card-batch-v2", "flow-install-grants-v2"] {
            let cases = try S.file(folder, "signature-list-member")
            #expect(cases.count == 6)
            for (name, value) in cases {
                let place: Comment = "\(folder), \(name)"
                let record = try ElicitationRecord(wire: S.object(#require(value as? S.Object), "get", "reply"), vault: S.vaultMemberID)
                #expect(record.signatureList == (name == "everything-up-to-date"), place)
                #expect(record.isPending == (name != "settled"), place)
                guard folder == "flow-install-grants-v2", record.isPending else { continue }
                let machine = name == "one-signed-thing" ? S.oneKey.machineID : S.twoKeys.machineID
                let body = try #require(FlowSecretsCard.grantsBody(record, filingMachineID: machine,
                                                                   filingMemberID: S.vaultMemberID), place)
                let line = FlowSecretsCard.grantsUnavailableLine(record, body: body, computer: "Studio")
                #expect((line == nil) == ["everything-up-to-date", "one-signed-thing"].contains(name), place)
            }
        }
    }

    /// The vault's own recording of `secret.approve` with a list, for what a
    /// phone sends: the text it signed, the request, and what it reads.
    @Test func theVaultTakesTheListAsThePhoneMakesIt() async throws {
        let samples = try S.file("secret-approve-digests-v1", "cases")
        let device = try S.object(samples, "devices", "phone")
        let key = try S.decoded(device, "public_key_b64url")
        let fingerprint = try #require(device["fingerprint"] as? String)
        let records = try #require(samples["record_b64url"] as? [String]).compactMap(Base64URL.decode)
        let cases = try #require(samples["cases"] as? [S.Object]).filter { $0["route"] as? String == "phone" }
        var granted = 0, refused = 0
        for one in cases {
            let name = try #require(one["case"] as? String)
            let place = Comment(rawValue: name)
            let params = try S.object(one, "request", "params")
            if ["phone.list_of_2", "phone.list_of_2_sent_again", "phone.list_of_32"].contains(name) {
                let count = try #require(params["digests"] as? [String]).count
                let envelope = try S.decoded(params, "envelope_b64url")
                let list = try #require(SignatureList([envelope] + records.prefix(count - 1)), place)
                let text = try #require(list.text(fingerprint: fingerprint))
                #expect(String(decoding: text, as: UTF8.self) == one["signed_text"] as? String, place)
                let signature = try S.decoded(params, "signature_b64url")
                #expect(SecretSignature.isValid(signature, for: text, publicKey: key), place)
                #expect(SecretRequest.approve(envelope: envelope, signature: signature, list: list) as NSDictionary
                    == params as NSDictionary, place)
            }
            guard one["reply_frame_type"] as? String == "response" else { continue }
            let reply = try JSONSerialization.data(withJSONObject: S.object(one, "reply"))
            let vault = ListSampleVault(reply: reply)
            do throws(SecretTrackedFailure) {
                let results = try await vault.approveSecretUse(["envelope_b64url": ""], dispatchAllowed: { true })
                #expect(results.allSatisfy(\.isGranted) && results.count == 1, place)
                granted += 1
            } catch {
                guard case let .refused(refusal) = error.failure else { throw error }
                #expect(refusal.code == "approval_invalid", place)
                refused += 1
            }
        }
        #expect(granted == 3 && refused == 6)
    }

    // MARK: What the system asks

    @Test func thePermissionQuestionCountsTheCardsPermissions() throws {
        let fixtures = try BatchFixtures()
        let six = try #require(ElicitationRecord(wire: S.batches[1].served()).permissionCard)
        #expect(GrantCheckReason.permissions(six) == "Keep these permissions? (6 permissions)")
        #expect(try GrantCheckReason.permissions(fixtures.card(fixtures.entry(1))) == "Keep this permission?")
        // A permission that is asked for the first time isn't one to keep.
        #expect(try GrantCheckReason.permissions(fixtures.card(fixtures.entry(1, decision: "use"))) == "Approve these permissions")
    }

    @Test func theAutomationQuestionNamesItsKeysAndConnections() throws {
        #expect(try GrantCheckReason.automation(S.twoKeysAndConnection.flowBody())
            == "Approve the automation daily-fetch? (2 keys, 1 connection)")
        #expect(try GrantCheckReason.automation(S.oneKeyAndConnection.flowBody())
            == "Approve the automation daily-fetch? (1 key, 1 connection)")
        #expect(try GrantCheckReason.automation(S.oneKey.flowBody()) == "Approve the automation daily-fetch? (1 key)")

        let body = try S.twoKeysAndConnection.flowBody()
        func asked(_ id: String) throws -> String {
            let flow = try SecretFlowIdentity(object: [
                "flow_id": id, "version": 7, "code_hash": body.flow.codeHash, "install_id": body.flow.installID,
            ] as S.Object)
            return GrantCheckReason.automation(.init(flow: flow, machineID: body.machineID, items: body.items,
                                                     connections: body.connections + body.connections))
        }
        let fits = 200 - "Approve the automation ? (2 keys, 2 connections)".count
        #expect(try asked(String(repeating: "a", count: fits)).count == 200)
        #expect(try !asked(String(repeating: "a", count: fits)).contains("…"))
        let cut = try asked(String(repeating: "a", count: 256))
        #expect(cut.count == 200 && cut.hasSuffix("a…? (2 keys, 2 connections)"))
    }
}

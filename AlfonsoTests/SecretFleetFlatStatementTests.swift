import Foundation
import Testing
@testable import Alfonso

/// The pinned `secret-use-fleet-statements-v1` set (tag
/// `secret-use-fleet-statements-v1.9`), read as the computer recorded it.
enum SecretFleetStatementSamples {
    private typealias F = SecretFleetReaderSamples

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-use-fleet-statements-v1")

    static func file(_ name: String) throws -> [String: Any] {
        try F.object(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name))))
    }

    /// A recorded call's `reply.result`.
    static func result(_ name: String) throws -> [String: Any] {
        try result(of: file(name))
    }

    static func result(of call: [String: Any]) throws -> [String: Any] {
        try F.object(try F.object(call["reply"])["result"])
    }

    /// A recorded `consent.get` reply, through the production reply path
    /// and record decoder.
    static func record(_ name: String) throws -> ElicitationRecord {
        let reply = try JSONSerialization.data(withJSONObject: try F.object(try file(name)["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.consentGet.rawValue)
        return try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
    }

    /// The one statement a `consent.request` call's params file.
    static func filedStatement(_ params: [String: Any]) throws -> Data {
        let use = try F.object(params["secret_use"])
        let items = try #require(use["items"] as? [[String: Any]])
        try #require(items.count == 1)
        return try F.bytes(items[0]["statement_b64url"])
    }

    /// The one statement a served card carries, as the card read it.
    static func servedStatement(_ record: ElicitationRecord) throws -> Data {
        let items = try #require(record.secretUseItems)
        try #require(items.count == 1)
        return try #require(items[0].statementB64URL.flatMap(Base64URL.decode))
    }

    /// The card a `get` file serves, with its one item carrying `statement`
    /// instead: the card the computer would have served had it filed it.
    static func record(_ name: String, carrying statement: Data) throws -> ElicitationRecord {
        var object = try result(name)
        var use = try F.object(object["secretUse"])
        let items = try #require(use["items"] as? [[String: Any]])
        try #require(items.count == 1)
        var item = items[0]
        item["statement_b64url"] = Base64URL.encode(statement)
        use["items"] = [item]
        object["secretUse"] = use
        return try ElicitationRecord(wire: object)
    }

    /// The code a refused `consent.request` reply carries, read through the
    /// production reply path, which throws it as the call's error.
    static func refusalCode(_ reply: Any?) throws -> String? {
        let body = try JSONSerialization.data(withJSONObject: try F.object(reply))
        do {
            _ = try FedManagementClient.decodeReply(body: body, method: "consent.request")
        } catch {
            return error.managementCode
        }
        Issue.record("a refused filing read as a result")
        return nil
    }

    /// The fixture's paired static-key fingerprint, not its daemon machine ID.
    static let vaultMemberID = "fed-computer:11111111111111111111111111111111"
    static let members = SecretVaultMembers(memberIDs: [vaultMemberID])

}

/// The v4 statements with a flat `use` (one exact host, with or without a
/// path prefix, or one login origin), as the vault writes them for a secret
/// with a single destination, read through the production statement reader
/// and card.
struct SecretFleetFlatStatementTests {
    private typealias F = SecretFleetReaderSamples
    private typealias S = SecretFleetStatementSamples

    /// Each flat case: its file prefix, the `use` its statement names, and
    /// the duration its recorded answer chose.
    static let flatCases: [(name: String, use: SecretUseStatement.Use, answered: SecretModule.Duration)] = [
        ("v4-flat-host", .apiKey(host: "api.example.test", pathPrefix: "", location: "authorization_bearer"), .session),
        ("v4-flat-prefix", .apiKey(host: "api.example.test", pathPrefix: "/repos/a", location: "header:X-Api-Key"), .once),
        ("v4-flat-login", .siteLogin(origin: "https://login.example.test"), .once),
    ]

    /// The filed, served and answered statement is one set of bytes, read
    /// as the flat `use` it names, and the card offers `once` and `session`.
    @Test func flatStatementsReadOnTheirCards() throws {
        for (name, use, _) in Self.flatCases {
            let filed = try S.filedStatement(try F.object(try S.file("\(name)-filing.json")["params"]))
            let record = try S.record("\(name)-get.json")
            #expect(try S.servedStatement(record) == filed, "\(name): the card serves another statement")
            let statement: SecretUseStatement
            do { statement = try SecretUseStatement(bytes: filed) } catch {
                Issue.record("\(name): the statement was refused: \(error)")
                continue
            }
            #expect(statement.isFleet && statement.askingMemberID == nil, "\(name)")
            #expect(statement.memberID == S.vaultMemberID, "\(name)")
            #expect(statement.agentID == "agent-A" && statement.coverage == "scope", "\(name)")
            #expect(statement.use == use, "\(name): read as \(statement.use)")
            #expect(statement.durations == [.once, .session], "\(name)")

            let items = SecretUseCard.items(record, members: S.members)
            #expect(items.count == 1 && items[0].readable?.vaultComputer == 0, "\(name): the card isn't readable")

            // The computer's settled answer and the requester's later read
            // name the same statement.
            guard case let .settled(receipt) = try ElicitationReplyParser.answerOutcome(
                from: S.result("\(name)-answer.json")) else {
                Issue.record("\(name): the recorded answer didn't read as settled")
                continue
            }
            #expect(receipt.elicitationID == record.elicitationID && !receipt.isPending, "\(name)")
            #expect(receipt.answeredChoiceID == "allow", "\(name)")
            #expect(try S.servedStatement(receipt) == filed, "\(name)")
            let requester = try F.object(try S.result("\(name)-requester-get.json")["secret_use"])
            #expect(try S.filedStatement(["secret_use": requester]) == filed, "\(name)")
        }
    }

    @Test func servedComputerMetadataDoesNotReplaceThePairedMember() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: S.folder.path).sorted()
        var served = 0
        for file in files where file.hasSuffix("-get.json") {
            let call = try S.file(file)
            guard call["method"] as? String == "consent.get",
                  let reply = call["reply"] as? [String: Any], let result = reply["result"] as? [String: Any]
            else { continue }
            // Requester receipts use snake_case and are replayed at their reply boundary.
            guard result["secret_use"] == nil else { continue }
            served += 1
            let use = try F.object(result["secretUse"])
            let computer = try F.object(use["computer"])
            let record = try S.record(file)
            let statement = try SecretUseStatement(bytes: S.servedStatement(record))
            #expect(statement.memberID == computer["member_id"] as? String, "\(file)")
            let items = SecretUseCard.items(record, members: S.members)
            if file == "unmatched-member-get.json" {
                #expect(computer["machine_id"] == nil && computer["name_source"] as? String == "unknown")
                #expect(items.count == 1 && items.first?.readable == nil)
            } else {
                let machine = try #require(computer["machine_id"] as? String, "\(file)")
                #expect(computer["name_source"] as? String == "paired", "\(file)")
                #expect(statement.memberID == S.vaultMemberID && statement.memberID != "fed-computer:\(machine)", "\(file)")
                #expect(items.count == 1 && items.first?.readable?.vaultComputer == 0, "\(file)")
                let usingMachine = SecretVaultMembers(memberIDs: ["fed-computer:\(machine)"])
                #expect(SecretUseCard.items(record, members: usingMachine).first?.readable == nil, "\(file)")
            }
        }
        #expect(served == 14)
    }

    /// The flat forms the computer refuses to file (an API key's flat `use`
    /// on a login, a login's on an API key, a wildcard host): the phone
    /// reads each refusal's code, refuses each statement, and a card
    /// carrying one offers nothing to answer.
    @Test func flatFilingRefusalsAreRefusedHereToo() throws {
        let expected = [
            "flat-api-key-for-a-login": "elicitation_invalid_request",
            "flat-login-for-an-api-key": "elicitation_invalid_request",
            "flat-wildcard-host": "elicitation_invalid_request",
        ]
        let cases = try #require(try S.file("v4-flat-filing-refusals.json")["cases"] as? [[String: Any]])
        #expect(Set(cases.compactMap { $0["case"] as? String }) == Set(expected.keys))
        for refusal in cases {
            let name = refusal["case"] as? String ?? "?"
            let request = try F.object(refusal["request"])
            #expect(try S.refusalCode(request["reply"]) == expected[name], "\(name)")
            let filed = try S.filedStatement(try F.object(request["params"]))
            // The statement the case names is the one it filed, byte for byte.
            #expect(SecretCanonicalJSON.encode(try F.object(refusal["statement"])) == filed, "\(name)")
            #expect(throws: SecretReplyFault.self, "\(name) was read") { try SecretUseStatement(bytes: filed) }
            let items = SecretUseCard.items(try S.record("v4-flat-host-get.json", carrying: filed), members: S.members)
            #expect(items.count == 1 && items.allSatisfy { $0.readable == nil }, "\(name): the card was read")
        }
    }

    /// The vault's own filing refusals: a forwarded-mode statement from the
    /// vault's route, and a `dedup_key` from another requester. The phone
    /// reads each code, and a refused filing serves no card to answer.
    @Test func vaultFilingRefusalsServeNoCard() throws {
        let expected = [
            "forwarded-statement-from-the-vault": "elicitation_requester_refused",
            "dedup-key-from-aft": "elicitation_invalid_request",
        ]
        let cases = try #require(try S.file("vault-filing-refusals.json")["cases"] as? [[String: Any]])
        #expect(Set(cases.compactMap { $0["case"] as? String }) == Set(expected.keys))
        for refusal in cases {
            let name = refusal["case"] as? String ?? "?"
            let request = try F.object(refusal["request"])
            #expect(request["method"] as? String == "consent.request", "\(name)")
            let reply = try F.object(request["reply"])
            #expect(reply["result"] == nil, "\(name): the refusal names a card")
            #expect(try S.refusalCode(reply) == expected[name], "\(name)")
        }
    }

    @Test(arguments: ["aft-fleet-filing-refusal.json", "aft-fleet-local-v2-filing-refusal.json",
                      "cerebellum-fleet-filing-refusal.json"])
    func moduleFilingRefusalIsWellFormed(file: String) throws {
        // These are replies to filing modules, not replies the phone receives.
        let recording = try S.file(file)
        #expect(recording["requester_label"] as? String == (file.hasPrefix("aft-") ? "reserved:aft" : "reserved:cerebellum"))
        let call = try F.object(recording["request"])
        #expect(call["method"] as? String == "consent.request")
        let params = try F.object(call["params"])
        #expect(params["kind"] as? String == "secret_use")
        #expect(!(try S.filedStatement(params)).isEmpty)
        let reply = try F.object(call["reply"])
        #expect(Set(reply.keys) == ["error"])
        let error = try F.object(reply["error"])
        #expect(error["code"] as? String == "elicitation_requester_refused")
        #expect((error["message"] as? String)?.isEmpty == false)
    }
}

struct SecretFleetFlatAnswerTests {
    private typealias F = SecretFleetReaderSamples
    private typealias S = SecretFleetStatementSamples

    @Test(arguments: ["paired-phone-v4-decline.json", "paired-desktop-v4-decline.json"])
    func pairedDeclineReplyDecodesWithAnAnsweringDevice(file: String) throws {
        let answer = try F.object(try S.file(file)["answer"])
        let reply = try JSONSerialization.data(withJSONObject: try F.object(answer["reply"]))
        let result = try S.result(of: answer)
        let wire = try F.object(result["elicitation"])
        try #require(wire["answeredDevice"] as? String != nil, "\(file)")
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.consentAnswer.rawValue)
        guard case let .settled(receipt) = try ElicitationReplyParser.answerOutcome(data: body) else {
            Issue.record("\(file): the decline did not settle the card")
            return
        }
        #expect(receipt.elicitationID == (try S.record("v4-get.json")).elicitationID, "\(file)")
        #expect(receipt.answeredChoiceID == "decline" && !receipt.isPending, "\(file)")
        // A no is written down for each request, and it carries no signature.
        let said = try F.object(wire["secretUseAnswer"])
        #expect(Set(said.keys) == ["decision", "items"] && said["decision"] as? String == "decline", "\(file)")
    }
}

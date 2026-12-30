import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The vault's signed grant rows for automations, as recorded in
/// `secret-fleet-readers-v1/flow-requests.json`. Each is put on an automation's
/// card, where the phone reads it with SignedKit. Every expected value comes
/// from the recorded reply (its `binding` and the record bytes), so a reader
/// that refuses a row or reads it differently fails here.
struct FlowGrantFleetReplayTests {
    private typealias F = SecretFleetReaderSamples
    private typealias Object = [String: Any]

    /// The calls whose reply carries a signed grant: the `declared` request and
    /// the saved-key item that opens the mixed batch. The vault files these
    /// grants itself, so its service name is the issuer the phone checks.
    static let grantCases = ["declared", "mixed-flow-and-connection-batch"]
    static let vaultIssuer = "claustrum"
    private static let repliesFolder = F.folder.deletingLastPathComponent()
        .appendingPathComponent("flow-approval-grant-replies-v1.1")

    /// Every recorded call that answered with a grant is one this suite replays.
    @Test func everyRecordedGrantIsReplayed() throws {
        var named: [String] = []
        for sample in try F.array("flow-requests.json") {
            let calls = try #require(sample["calls"] as? [Object])
            let name = try #require(sample["case"] as? String)
            for (index, call) in calls.enumerated() where (call["reply"] as? Object)?["grant"] != nil {
                named.append("\(name)#\(index)")
            }
        }
        #expect(named == ["declared#0"])
    }

    @Test(arguments: FlowGrantFleetReplayTests.grantCases)
    func theGrantRowReadsAsTheReplyBindsIt(_ name: String) throws {
        _ = try checkGrantRow(Self.grantReply(name), matchesBinding: true)
    }

    @Test func correctedGrantRepliesMatchTheirManifest() throws {
        let folder = Self.repliesFolder
        let sums = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        let cases = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        let readme = try Data(contentsOf: folder.appendingPathComponent("README.md"))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["README.md", "SHA256SUMS", "cases.json"])
        #expect(F.sha256(sums) == "72be05e69fe76d41eb0f69ca975a0fd94a4dcd4843247b09ef52979e4b513405")
        #expect(String(decoding: sums, as: UTF8.self) == "\(F.sha256(cases))  cases.json\n")
        #expect(F.sha256(readme) == "79a811992aa6c708dfea9c27571e6454ee2c5069301a74d0964df42bec443882")
    }

    @Test func correctedGrantRepliesKeepMemberAndMachineSeparate() throws {
        let bytes = try Data(contentsOf: Self.repliesFolder.appendingPathComponent("cases.json"))
        let cases = try #require(try JSONSerialization.jsonObject(with: bytes) as? [Object])
        #expect(cases.compactMap { $0["case"] as? String } == ["one-key", "two-keys", "saved-key-plus-connection", "binding-mismatch"])
        for sample in cases {
            let name = try #require(sample["case"] as? String)
            let verdict = try #require(sample["reader"] as? String)
            try #require(["accepts", "rejects"].contains(verdict), "\(name)")
            let calls = try #require(sample["calls"] as? [Object])
            var machines: Set<String> = []
            var connections: [SecretFlowStatement] = []
            for call in calls {
                let reply = try F.object(call["reply"])
                switch call["form"] as? String {
                case "grant":
                    machines.insert(try checkGrantRow(reply, matchesBinding: verdict == "accepts"))
                case "statement":
                    let statement = try SecretFlowStatement(bytes: F.bytes(reply["statement_b64url"]))
                    #expect(statement.isFleetEntry && statement.isConnectionEntry, "\(name)")
                    #expect(statement.requestID == reply["request_id"] as? String, "\(name)")
                    #expect(statement.requestExpiresAtMillis == (reply["expires_at_ms"] as? NSNumber)?.int64Value, "\(name)")
                    connections.append(statement)
                default:
                    Issue.record("\(name): unknown flow reply form")
                }
            }
            #expect(machines == ["deadbeef200000000000000000000000"], "\(name)")
            #expect(connections.map(\.memberID) == (name == "saved-key-plus-connection" ? ["fed-computer:deadbeef100000000000000000000000"] : []))
        }
    }

    /// The permission that the phone reads on a card with this reply's grant.
    private static func read(_ reply: Object, edit: (inout Object) throws -> Void = { _ in }) throws -> SignedPermission? {
        let holder = try F.object(F.object(reply["binding"])["holder"])
        var grant = try F.object(reply["grant"])
        try edit(&grant)
        let flow = holder.filter { ["flow_id", "install_id", "version", "code_hash"].contains($0.key) }
        let body: Object = ["flow_identity": flow,
                            "secrets": [["request_id": reply["request_id"] ?? "", "grant": grant] as Object]]
        var wire = try FlowInstallGrantsSamples.result("one-key.json", "get")
        wire["flowInstall"] = body
        let machine = try #require(holder["machine_id"] as? String)
        let bytes = try JSONSerialization.data(withJSONObject: wire)
        let card = try SignedCard(bytes, place: .init(thisComputer: machine, thisVault: nil, fonsos: .judgedByApp))
        guard case let .install(install)? = card.contents.facts, let permission = install.permissions.first?.permission else { return nil }
        return SignedPermission(permission, served: SignedPermission.Served(grant))
    }

    private func checkGrantRow(_ reply: Object, matchesBinding: Bool) throws -> String {
        let permission = try #require(try Self.read(reply))
        let (says, record) = (permission.says, permission.record)
        let grant = try F.object(reply["grant"])
        #expect(permission.served.record == (try F.bytes(grant["record_b64url"])))
        #expect(permission.served.payload == (try F.bytes(grant["payload_b64url"])))
        #expect(permission.served.payloadDigest == F.sha256(permission.served.payload))

        // The record's facts against the recorded record and reply.
        let recorded = try F.object(try JSONSerialization.jsonObject(with: permission.served.record))
        #expect(record.grantID == recorded["id"] as? String)
        #expect(record.fleet == recorded["fleet_id"] as? String)
        #expect(says.issuer == recorded["issuer"] as? String && says.issuer == Self.vaultIssuer)
        #expect(says.computers.map(\.machineID) == recorded["computers"] as? [String])
        #expect(record.issuedAtMs == (recorded["issued_at_ms"] as? NSNumber)?.int64Value)
        #expect(record.deliverUntilMs == (recorded["deliver_until_ms"] as? NSNumber)?.int64Value)
        #expect(record.deliverUntilMs == (reply["deliver_until_ms"] as? NSNumber)?.int64Value)

        // A use grant with no expiry that replaces nothing, with one row.
        #expect(says.decision == .use && record.endsAtMs == nil && says.replaces.isEmpty)
        try #require(says.rows.count == 1)
        let row = says.rows[0]

        // The holder is the one automation version the reply binds.
        let binding = try F.object(reply["binding"])
        let holder = try F.object(binding["holder"])
        let machineID = try #require(holder["machine_id"] as? String)
        let automation = try #require(row.holder.automation)
        #expect(holder["kind"] as? String == "flow")
        #expect(automation.flowID == holder["flow_id"] as? String)
        #expect(automation.installID == holder["install_id"] as? String)
        #expect(automation.version == (holder["version"] as? NSNumber)?.int64Value)
        #expect(automation.codeHash == holder["code_hash"] as? String)
        #expect(automation.computer?.machineID == machineID && says.computers.map(\.machineID) == [machineID])

        // The subject is the bound secret, or for a saved key the bound
        // credential, sent only to the bound destination.
        if let credential = binding["credential"] {
            #expect(row.subject.kind == .credential && row.subject.name.id == "credential:\(credential)")
        } else {
            #expect(row.subject.kind == .secret && row.subject.name.id == binding["name"] as? String)
        }
        #expect(row.resource == nil)
        let destination = try F.object(binding["destination"])
        let use = try F.object(destination["use"])
        switch row.subject.destination {
        case let .key(rules, location):
            #expect(destination["kind"] as? String == "agent_api_key" && location == use["location"] as? String)
            #expect(rules.map(\.host) == [use["host"] as? String] && rules.map(\.pathPrefix) == [use["path_prefix"] as? String])
            // The phone consumes the signed row, not the vault reply's outer binding.
            let methods = try #require(binding["methods"] as? [String])
            #expect((row.methods == methods) == matchesBinding)
        case let .login(origins):
            #expect(destination["kind"] as? String == "site_login" && origins == [use["origin"] as? String])
            #expect(binding["methods"] == nil && row.methods.isEmpty)
        case .sudo, nil:
            Issue.record("a destination the reply doesn't bind")
        }

        // The single action is the published `use`, which sends.
        #expect(row.sets.isEmpty && row.actions.map(\.id) == ["use"] && row.actions.map(\.effect) == [.send])
        return machineID
    }

    /// One byte of the payload changed, the record left as signed: the card
    /// has no permission, because the record's digest no longer names it.
    @Test(arguments: FlowGrantFleetReplayTests.grantCases)
    func aChangedPayloadNoLongerMatchesItsRecord(_ name: String) throws {
        let reply = try Self.grantReply(name)
        #expect(try Self.read(reply) != nil)
        let changed = try Self.read(reply) { grant in
            let original = try F.bytes(grant["payload_b64url"])
            // The secret is sent to another place: still canonical JSON of the
            // same length, and drawn as it now says, so only the digest differs.
            let found = try #require(original.range(of: Data("api.".utf8)))
            var payload = original
            payload.replaceSubrange(found, with: Data("apj.".utf8))
            try #require(zip(original, payload).filter { $0 != $1 }.count == 1)
            grant["payload_b64url"] = Base64URL.encode(payload)
        }
        #expect(changed == nil)
    }

    /// The first call's reply in the recorded case `name`, which must be a
    /// `secret.request_flow_approval` that answered with a grant.
    private static func grantReply(_ name: String) throws -> Object {
        let folder = name == "declared" ? F.folder : F.taggedFolder
        let bytes = try Data(contentsOf: folder.appendingPathComponent("flow-requests.json"))
        let corpus = try #require(try JSONSerialization.jsonObject(with: bytes) as? [Object])
        let cases = corpus.filter { $0["case"] as? String == name }
        try #require(cases.count == 1, "\(name): not exactly one case of that name")
        try #require(cases[0]["mode"] as? String == "fleet")
        let calls = try #require(cases[0]["calls"] as? [Object])
        let call = try #require(calls.first)
        try #require(call["method"] as? String == "secret.request_flow_approval")
        let reply = try F.object(call["reply"])
        try #require(reply["grant"] != nil, "\(name): the first call answered without a grant")
        return reply
    }
}

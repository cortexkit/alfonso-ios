import Foundation
import Testing
@testable import Alfonso

@Suite
struct FleetConnectVaultTests {
    private typealias S = FlowInstallGrantsSamples

    private struct Pretag {
        static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/connect-flow-v2")
        static let distinctIDsFolder = folder.deletingLastPathComponent()
            .appendingPathComponent("connect-flow-v2.2")
        let cases: [[String: Any]]
        let member: String
        let phone: [String: Any]

        init(folder: URL = Pretag.folder) throws {
            let bytes = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
            let root = try S.object(JSONSerialization.jsonObject(with: bytes))
            cases = try #require(root["cases"] as? [[String: Any]])
            member = try #require(root["vault_member_id"] as? String)
            phone = try S.object(root["phone"])
        }

        func calls(_ name: String, method: String? = nil) throws -> [[String: Any]] {
            let matching = cases.first { $0["case"] as? String == name }
            let sample = try #require(matching)
            let calls = try #require(sample["calls"] as? [[String: Any]])
            return calls.filter { method == nil || $0["method"] as? String == method }
        }

        func statements(_ name: String) throws -> [SecretUseRequest] {
            try calls(name, method: "secret.request_flow_approval").compactMap { call in
                let reply = try S.object(call["reply"])
                guard let text = reply["statement_b64url"] else { return nil }
                return try decodedStatement(S.decoded(text))
            }
        }

        func decodedStatement(_ bytes: Data) throws -> SecretUseRequest {
            let decoded = try SecretFlowStatement(bytes: bytes)
            #expect(decoded.memberID == member)
            return SecretUseRequest(requestID: decoded.requestID, statement: bytes, expiresAtMillis: decoded.requestExpiresAtMillis)
        }

        func publicKey(fleet: Bool) throws -> Data {
            let field = fleet ? "consent_public_key_hex" : "registered_approval_public_key_hex"
            let hex = try #require(phone[field] as? String)
            return try #require(Hex.data(hex, length: 130))
        }
    }

    private struct Samples: Decodable, Sendable {
        struct Call: Decodable, Sendable {
            let method: String
            let request: [String: String]?
            let reply: Reply

            enum CodingKeys: String, CodingKey { case method, request, reply }

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                method = try container.decode(String.self, forKey: .method)
                request = try? container.decode([String: String].self, forKey: .request)
                reply = try container.decode(Reply.self, forKey: .reply)
            }
        }

        struct Reply: Decodable, Sendable {
            let status: String?
            let requestID: String?
            let statement: String?
            let expires: Int64?
            let grant: [String: String]?

            enum CodingKeys: String, CodingKey {
                case status, grant
                case requestID = "request_id", statement = "statement_b64url", expires = "expires_at_ms"
            }
        }

        struct SampleCase: Decodable, Sendable {
            let name: String
            let calls: [Call]
            enum CodingKeys: String, CodingKey { case name = "case", calls }
        }

        struct Phone: Decodable, Sendable {
            let fingerprint: String
            let approvalPublic: String
            enum CodingKeys: String, CodingKey {
                case fingerprint
                case approvalPublic = "registered_approval_public_key_hex"
            }
        }

        let at: Int64
        let member: String
        let phone: Phone
        let cases: [SampleCase]
        enum CodingKeys: String, CodingKey { case at = "at_ms", member = "vault_member_id", phone, cases }

        static func load() throws -> Self {
            let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/phone-fleet-connect-v1/cases.json")
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: path))
        }

        func calls(_ name: String, method: String) throws -> [Call] {
            let matching = cases.first { $0.name == name }
            return try #require(matching).calls.filter { $0.method == method }
        }

        func connection(_ name: String) throws -> SecretUseRequest {
            let calls = try calls(name, method: "secret.request_flow_approval")
            let matching = calls.first { $0.reply.status == "approval_required" }
            let reply = try #require(matching).reply
            let bytes = try S.decoded(reply.statement)
            let statement = try SecretFlowStatement(bytes: bytes)
            #expect(statement.requestID == reply.requestID)
            #expect(statement.requestExpiresAtMillis == reply.expires)
            #expect(statement.memberID == member)
            #expect(statement.entry == .connect(connectRef: "new-key", name: "anthropic", provider: "anthropic"))
            return SecretUseRequest(requestID: statement.requestID, statement: bytes, expiresAtMillis: statement.requestExpiresAtMillis)
        }
    }

    private struct Harness {
        let samples: Samples
        let vault: SecretFakeVault
        let session: SecretVaultSession
        // Published synthetic P-256 scalars from the vault's fixture recorder.
        let registered = SoftwareApprovalKeyMaker(seed: Data(repeating: 0x6b, count: 32))
        let consent = SoftwareApprovalKeyMaker(seed: Data(repeating: 0x5a, count: 32))

        init(_ samples: Samples, member: String? = nil) {
            self.samples = samples
            let vault = SecretFakeVault(memberID: member ?? samples.member)
            self.vault = vault
            let now = Date(timeIntervalSince1970: Double(samples.at) / 1_000)
            session = SecretVaultSession(client: vault,
                keyStore: SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: registered),
                deviceFingerprint: { samples.phone.fingerprint }, clock: { now })
        }

        func approve(_ request: SecretUseRequest) async -> SecretApproveOutcome? {
            guard let mode = await session.freshFlowConnectionMode() else { return nil }
            return await session.approveFlowConnection(request, mode: mode, cardRef: "el_1", cardComputerKey: nil) {
                let signer = consent.signer(keyData: consent.seed, publicKey: Data())
                guard let publicKey = try? signer.publicKeyX963() else { return nil }
                return SecretFleetApprovalKey(fingerprint: ConfigConsentKeyStore.fingerprint(publicKey: publicKey), signer: signer)
            }
        }
    }

    @Test func declaredInstallReadsTheVaultsGrantAndConnection() async throws {
        let samples = try Samples.load()
        let name = "declared-install"
        let registration = try #require(samples.calls(name, method: "secret.phone_keys_register").first)
        let request = try #require(registration.request)
        let depositHex = try #require(request["deposit_pub"])
        let deposit = try #require(Hex.data(depositHex, length: 64))
        let approvalKey = try #require(Hex.data(samples.phone.approvalPublic, length: 130))
        let vault = SecretFakeVault(memberID: samples.member)
        let status = try #require(registration.reply.status)
        await vault.script(.secretPhoneKeysRegister, .body("{\"status\":\"\(status)\"}"))
        #expect(try await vault.registerSecretPhoneKeys(depositPublicKey: deposit, approvalPublicKey: approvalKey) == .stored)
        #expect(await vault.calls.map(\.params) == [request])

        // Automations asks the vault to prepare these entries; the phone reads
        // them, rather than issuing secret.request_flow_approval itself.
        let entries = try samples.calls(name, method: "secret.request_flow_approval")
        try #require(entries.count == 2)
        let grant = try #require(entries[0].reply.grant)
        let served = try #require(SignedPermission.Served(grant))
        let payload = try #require(JSONSerialization.jsonObject(with: served.payload) as? [String: Any])
        #expect((payload["rows"] as? [[String: Any]])?.map { ($0["subject"] as? [String: Any])?["id"] as? String }
            == ["credential:apikey:openai"])
        _ = try samples.connection(name)
    }

    @Test func pretagSamplesArePinnedIncludingTheDesktopCases() throws {
        let sums = try Data(contentsOf: Pretag.folder.appendingPathComponent("SHA256SUMS"))
        let readme = try Data(contentsOf: Pretag.folder.appendingPathComponent("README.md"))
        let data = try Data(contentsOf: Pretag.folder.appendingPathComponent("cases.json"))
        #expect(S.sha256(sums) == "095e9e1253cc64c28b629f8a3924cf45100c08cac44c99c8efcf10cb8482aac8")
        #expect(S.sha256(readme) == "58ad819c7c2346c8fbe41fb85f7a2078f9f609996417640c7e8ef64d5f76bc24")
        #expect(String(decoding: sums, as: UTF8.self) == "\(S.sha256(data))  cases.json\n")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: Pretag.folder.path)) == ["README.md", "SHA256SUMS", "cases.json"])
    }

    @Test func distinctFilingIDSamplesArePinnedByteForByte() throws {
        let folder = Pretag.distinctIDsFolder
        let sums = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        let cases = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        #expect(S.sha256(sums) == "80a4b8e784bc3c035d2062f880eb4a769d0237cd86cc66ba6a5e86737636bb46")
        #expect(String(decoding: sums, as: UTF8.self) == "\(S.sha256(cases))  cases.json\n")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["README.md", "SHA256SUMS", "cases.json"])
    }

    // The other 11 traces do not prepare mixed cards, and the desktop signature refusal happens after submission, not while reading the card.
    @Test(arguments: ["mixed-flow-and-connection-batch", "desktop-mixed-install-partial-outcome"])
    func mixedCardsBindTheVaultMemberAndDaemonMachineIndependently(_ name: String) throws {
        let samples = try Pretag(folder: Pretag.distinctIDsFolder)
        let replies = try samples.calls(name, method: "secret.request_flow_approval").map { try S.object($0["reply"]) }
        try #require(replies.count == 2)
        let prepared = try #require(replies.first { $0["grant"] != nil })
        let connection = try #require(replies.first { $0["statement_b64url"] != nil })
        let binding = try S.object(prepared["binding"])
        let holder = try S.object(binding["holder"])
        let machine = try #require(holder["machine_id"] as? String)
        let prefix = "fed-computer:"
        try #require(samples.member.hasPrefix(prefix))
        let memberSuffix = String(samples.member.dropFirst(prefix.count))
        try #require(memberSuffix != machine)

        let grantRequestID = try #require(prepared["request_id"] as? String)
        let connectionRequestID = try #require(connection["request_id"] as? String)
        let statement = try #require(connection["statement_b64url"] as? String)
        var grant = try S.object(prepared["grant"])
        let card = try S.editedRecord(S.mixed) { card in
            try S.editEntries(&card) { entries in
                let template = try #require(entries.first { $0["grant"] != nil })
                grant["rows"] = try mixedDisplayRows(template, machine: machine)
                entries = [
                    ["request_id": grantRequestID, "grant": grant],
                    ["request_id": connectionRequestID, "statement_b64url": statement],
                ]
            }
        }

        let body = try #require(FlowSecretsCard.grantsBody(card, filingMachineID: machine, filingMemberID: samples.member),
                                "The \(name) prepared entries must be structurally readable")
        #expect(body.machineID == machine)
        #expect(body.items.map(\.requestID) == [grantRequestID])
        #expect(body.connections.map(\.request.requestID) == [connectionRequestID])
        #expect(body.connections.map(\.statement.memberID) == [samples.member])
        #expect(FlowSecretsCard.grantsBody(card, filingMachineID: memberSuffix, filingMemberID: samples.member) == nil,
                "A vault member's suffix is not the daemon machine ID")
        #expect(FlowSecretsCard.grantsBody(card, filingMachineID: machine, filingMemberID: prefix + machine) == nil,
                "A daemon machine ID with a member prefix is not the vault member ID")
    }

    private func mixedDisplayRows(_ template: [String: Any], machine: String) throws -> [[String: Any]] {
        // The vault replies supply the grant bytes, not Approvals' display row.
        // Reuse the served row with its two machine references updated.
        let grant = try S.object(template["grant"])
        var rows = try #require(grant["rows"] as? [[String: Any]])
        try #require(rows.count == 1)
        var holder = try S.object(rows[0]["holder"])
        var flow = try S.object(holder["flow"])
        let oldMachine = try #require(flow["machine_id"] as? String)
        let oldRowPrefix = "flow:\(oldMachine):"
        let rowKey = try #require(rows[0]["row_key"] as? String)
        try #require(rowKey.hasPrefix(oldRowPrefix))
        flow["machine_id"] = machine
        holder["flow"] = flow
        rows[0]["holder"] = holder
        rows[0]["row_key"] = "flow:\(machine):\(rowKey.dropFirst(oldRowPrefix.count))"
        return rows
    }

    @Test func fleetVaultUsesTheConsentKeyForANewAndABoundConnection() async throws {
        let samples = try Samples.load()
        let v2 = try Pretag()
        let harness = Harness(samples, member: v2.member)
        await harness.vault.always(.secretHome, .body(#"{"home":true,"mode":"fleet"}"#))
        let connection = try #require(v2.statements("connection-item").first)
        #expect(try v2.statements("declared-connection-only") == [connection])
        let registration = try #require(v2.calls("connection-item", method: "secret.phone_keys_register").first)
        let register = try S.object(registration["request"])
        let depositHex = try #require(register["deposit_pub"] as? String)
        let deposit = try #require(Hex.data(depositHex, length: 64))
        let registeredKey = try v2.publicKey(fleet: false)
        let fake = SecretFakeVault()
        #expect(try await fake.registerSecretPhoneKeys(depositPublicKey: deposit, approvalPublicKey: registeredKey) == .stored)
        #expect(await fake.calls.first?.params == register as? [String: String])

        let consentKey = try v2.publicKey(fleet: true)
        let accepted = try #require(v2.calls("consent-key-granted", method: "secret.approve").first)
        let goodEnvelope = try await replay(harness, connection, recorded: accepted, publicKey: consentKey)
        for refusal in try v2.calls("registered-key-refused", method: "secret.approve") {
            let rejected = try recordedApproval(refusal, request: connection, publicKey: registeredKey)
            #expect(!SecretSignature.isValid(rejected.signature, for: goodEnvelope, publicKey: consentKey))
            let reply = try JSONSerialization.data(withJSONObject: S.object(refusal["reply"]))
            if let refusal = SecretRefusal(reply: reply) {
                #expect(refusal.code == "approval_invalid")
            } else {
                let result = try #require(SecretReply.results(from: reply).first)
                #expect(result.outcome == .refused(code: "approval_key_unknown", refusal: SecretRefusal(code: "approval_key_unknown")))
            }
        }
        let bound = "fleet-bound-credential-v2-granted"
        let requests = try v2.statements(bound)
        let approvals = try v2.calls(bound, method: "secret.approve")
        try #require(requests.count == 2 && approvals.count == 2)
        let parsed = try SecretFlowStatement(bytes: requests[1].statement)
        #expect(parsed.isFleetEntry)
        #expect(parsed.entry == .credential(id: "apikey:openai", incarnation: "00000000000000000000000000000007", name: "openai"))
        for (request, approval) in zip(requests, approvals) {
            _ = try await replay(harness, request, recorded: approval, publicKey: consentKey)
        }
        #expect(harness.registered.signatures == 0)
        #expect(harness.consent.signatures == 3)
        #expect(await harness.vault.calls.map(\.method) == Array(repeating: ["secret.home", "secret.approve"], count: 3).flatMap { $0 })
    }

    @Test func fleetHomeRefusesTheSupersededV1BeforeTheVaultCanRefuseIt() async throws {
        let samples = try Samples.load()
        let v2 = try Pretag()
        let harness = Harness(samples, member: v2.member)
        let name = "v1-superseded-after-switch"
        let request = try #require(v2.statements(name).first)
        await harness.vault.script(.secretHome, .body(#"{"home":true,"mode":"fleet"}"#))
        try await expectMismatch(harness, request)
        let refusals = try v2.calls(name, method: "secret.approve")
        #expect(refusals.count == 2)
        for refusal in refusals { try expectRecordedModeChanged(refusal, request: request, key: v2.publicKey(fleet: true)) }
    }

    @Test(arguments: ["home-connection-v2-refused", "home-credential-v2-refused"])
    func forwardedHomeRefusesTheRecordedFleetEntry(_ name: String) async throws {
        let samples = try Samples.load()
        let v2 = try Pretag()
        let harness = Harness(samples, member: v2.member)
        let matching = try v2.calls(name).first { $0["crafted_statement"] != nil }
        let crafted = try #require(matching)
        let statement = try S.object(crafted["crafted_statement"])
        let request = try v2.decodedStatement(try #require(SecretCanonicalJSON.encode(statement)))
        let refusal = try S.object(crafted["approval"])
        try expectRecordedModeChanged(refusal, request: request, key: v2.publicKey(fleet: false))
        await harness.vault.script(.secretHome, .body(#"{"home":true}"#))
        try await expectMismatch(harness, request)
    }

    @Test func homeV1StillUsesTheRegisteredKey() async throws {
        let samples = try Samples.load()
        let v2 = try Pretag()
        let harness = Harness(samples, member: v2.member)
        let name = "home-v1-registered-key-granted"
        let request = try #require(v2.statements(name).first)
        let recorded = try #require(v2.calls(name, method: "secret.approve").first)
        await harness.vault.script(.secretHome, .body(#"{"home":true}"#))
        _ = try await replay(harness, request, recorded: recorded, publicKey: v2.publicKey(fleet: false))
        #expect(harness.registered.signatures == 1)
        #expect(harness.consent.signatures == 0)
    }

    @MainActor @Test(arguments: [FlowInstallGrantsSamples.connectOnly, FlowInstallGrantsSamples.boundCredential])
    func recordedFleetCardApprovesAtTheVaultBeforeAllow(_ name: String) async throws {
        let v2 = try Pretag()
        let bound = name == S.boundCredential
        let source = try S.object(try S.file(name)["source"])
        let sourceCase = try #require(source["case"] as? String)
        let request = try #require(v2.statements(sourceCase).last)
        let vaultCase = bound ? sourceCase : "consent-key-granted"
        let recorded = try #require(v2.calls(vaultCase, method: "secret.approve").last)
        let h = try await FlowGrantsHarness.make(name, knowsMachine: false, vaultMemberID: v2.member,
            consentSeed: Data(repeating: 0x5a, count: 32))
        let body = try #require(h.store.flowInstallGrants(h.record))
        #expect(body.connections.map(\.request) == [request])
        await h.computer.scriptHome(#"{"home":true,"mode":"fleet"}"#)
        await h.computer.scriptConnectionReply(try JSONSerialization.data(withJSONObject: S.object(recorded["reply"])))
        await h.computer.scriptAnswer(.body(try S.replyBody(S.phoneCall(name, "approve"))))
        await h.store.approveFlowInstallGrants(h.record)

        #expect(await h.computer.approvalMethods == ["secret.home", "secret.approve", "consent.answer"])
        #expect(h.approvalMaker.signatures == 0)
        #expect(body.items.isEmpty && h.maker.signatures == 1)
        #expect(h.maker.ownerChecks.asked == 1 && h.maker.ownerChecks.allEnded)
        let vaultRequest = try #require(await h.computer.connectionWrites.first)
        let consentKey = try v2.publicKey(fleet: true)
        try expectRecordedRequest(vaultRequest, cardID: h.record.elicitationID, recorded: recorded, request: request, key: consentKey)
        let answer = try #require(await h.computer.writes.first)
        #expect(answer["choiceId"] as? String == "approve")
        #expect(answer["elicitationId"] as? String == h.record.elicitationID)
        #expect(answer["envelope_b64url"] == nil)
        #expect(answer["signature_b64url"] == nil)
        let features = try ConsentFixture.answerFeatures(S.features(name, "approve"))
        #expect(answer["clientFeatures"] as? [String] == features)
        #expect(answer["grantSignatures"] == nil && answer["grantListSignature"] == nil)
    }

    @Test func readsHomeAgainAndUsesTheRegisteredKeyWhenForwarded() async throws {
        let samples = try Samples.load()
        let harness = Harness(samples)
        await harness.vault.script(.secretHome, .body(#"{"home":true}"#),
                                  .body(#"{"home":true,"mode":"forwarded"}"#))
        let forwarded = try samples.connection("forwarded-vault-registered-key")
        for _ in 0..<2 { try await expectForwardedApproval(harness, forwarded) }
        #expect(harness.registered.signatures == 2)
        #expect(harness.consent.signatures == 0)
        #expect(await harness.vault.calls.map(\.method) ==
            ["secret.home", "secret.phone_keys_register", "secret.approve", "secret.home", "secret.approve"])
    }

    @Test(arguments: ["future", "null", "false", "unreadable", "failed"])
    func unknownOrUnreadableHomeNeverSignsOrWrites(_ kind: String) async throws {
        let samples = try Samples.load()
        let harness = Harness(samples)
        let reply: SecretFakeVault.Reply = switch kind {
        case "future": .body(#"{"home":true,"mode":"future"}"#)
        case "null": .body(#"{"home":true,"mode":null}"#)
        case "false": .body(#"{"home":true,"mode":false}"#)
        case "unreadable": .body(#"{"mode":"fleet"}"#)
        default: .lost
        }
        await harness.vault.script(.secretHome, reply)
        #expect(try await harness.approve(samples.connection("forwarded-vault-registered-key")) == nil)
        #expect(harness.registered.keysMade == 0)
        #expect(harness.consent.signatures == 0)
        #expect(await harness.vault.calls.map(\.method) == ["secret.home"])
    }

    @Test(arguments: [false, true])
    func v2RequiresExactlyTheFleetModeInAdditionToV1Members(_ bound: Bool) throws {
        let samples = try Samples.load()
        let marked = try markedConnection(samples, bound: bound)
        let read = try SecretFlowStatement(bytes: marked.statement)
        #expect(read.isFleetEntry)
        #expect(read.isConnectionEntry)
        let wire = try #require(JSONSerialization.jsonObject(with: marked.statement) as? [String: Any])
        for edit in ["absent-mode", "unknown-mode", "extra-member", "unknown-version", "v1-with-mode"] {
            var invalid = wire
            switch edit {
            case "absent-mode": invalid["mode"] = nil
            case "unknown-mode": invalid["mode"] = "forwarded"
            case "extra-member": invalid["extra"] = true
            case "unknown-version": invalid["v"] = "ck-secret-flow-connect-statement/v3"
            default: invalid["v"] = bound ? SecretFlowStatement.credentialTag : SecretFlowStatement.connectTag
            }
            let bytes = try #require(SecretCanonicalJSON.encode(invalid))
            #expect(throws: SecretReplyFault.self) { try SecretFlowStatement(bytes: bytes) }
        }
    }

    private func markedConnection(_ samples: Samples, bound: Bool) throws -> SecretUseRequest {
        let original = try samples.connection("forwarded-vault-registered-key")
        var wire = try #require(JSONSerialization.jsonObject(with: original.statement) as? [String: Any])
        wire["v"] = bound ? "ck-secret-flow-credential-statement/v2" : "ck-secret-flow-connect-statement/v2"
        wire["mode"] = "fleet"
        if bound {
            wire["connect"] = nil
            wire["credential"] = ["id": "apikey:anthropic", "incarnation": "bound-test", "name": "anthropic"]
        }
        return SecretUseRequest(requestID: original.requestID, statement: try #require(SecretCanonicalJSON.encode(wire)),
                                expiresAtMillis: original.expiresAtMillis)
    }

    private func expectMismatch(_ h: Harness, _ request: SecretUseRequest) async throws {
        let result = try #require(await h.approve(request))
        #expect(result == .notSent(.local(.envelopeNotUnderstood)))
        #expect(await h.vault.calls.map(\.method) == ["secret.home"])
        #expect(h.registered.keysMade == 0)
        #expect(h.consent.signatures == 0)
    }

    private func replay(_ h: Harness, _ request: SecretUseRequest, recorded: [String: Any], publicKey: Data) async throws -> Data {
        let reply = try JSONSerialization.data(withJSONObject: S.object(recorded["reply"]))
        await h.vault.script(.secretApprove, .body(String(decoding: reply, as: UTF8.self)))
        let outcome = try #require(await h.approve(request))
        guard case let .answered(envelope, results) = outcome else {
            Issue.record("Expected the recorded vault grant, got \(outcome)")
            return Data()
        }
        #expect(results.map(\.requestID) == [request.requestID])
        #expect(results.map(\.isGranted) == [true])
        let call = try #require(await h.vault.calls.last)
        #expect(call.method == "secret.approve")
        try expectRecordedRequest(call.params, cardID: "el_1", recorded: recorded, request: request, key: publicKey)
        return envelope
    }

    private func recordedApproval(_ call: [String: Any], request: SecretUseRequest, publicKey: Data) throws
        -> (params: [String: String], envelope: Data, signature: Data) {
        let params = try #require(call["request"] as? [String: String])
        let envelope = try S.decoded(params["envelope_b64url"])
        let signature = try S.decoded(params["signature_b64url"])
        let fields = try S.object(JSONSerialization.jsonObject(with: envelope))
        #expect(fields["items"] as? [[String: String]] == [
            ["request_id": request.requestID, "statement_sha256": request.statementSHA256],
        ])
        #expect(SecretSignature.isValid(signature, for: envelope, publicKey: publicKey))
        return (params, envelope, signature)
    }

    private func expectRecordedRequest(_ actual: [String: String], cardID: String, recorded: [String: Any],
                                       request: SecretUseRequest, key: Data) throws {
        let expected = try recordedApproval(recorded, request: request, publicKey: key)
        var wire = actual
        let removed = wire.removeValue(forKey: "card_ref")
        let cardRef = try #require(removed)
        #expect(cardRef == cardID)
        #expect((1...64).contains(cardRef.utf8.count) && cardRef.utf8.allSatisfy { (0x20...0x7e).contains($0) })
        let sentEnvelope = try S.decoded(wire["envelope_b64url"])
        #expect(sentEnvelope == expected.envelope)
        let sentSignature = try S.decoded(wire["signature_b64url"])
        #expect(SecretSignature.isValid(sentSignature, for: sentEnvelope, publicKey: key))
        // The real signer isn't RFC 6979. Compare the rest of the request
        // byte for byte and verify both DER signatures instead.
        wire["signature_b64url"] = expected.params["signature_b64url"]
        #expect(try S.canonical(wire) == S.canonical(expected.params))
    }

    private func expectRecordedModeChanged(_ call: [String: Any], request: SecretUseRequest, key: Data) throws {
        _ = try recordedApproval(call, request: request, publicKey: key)
        let reply = try JSONSerialization.data(withJSONObject: S.object(call["reply"]))
        let items = try SecretReply.results(from: reply)
        #expect(items.map(\.requestID) == [request.requestID])
        #expect(items.first?.outcome == .refused(code: "mode_changed", refusal: SecretRefusal(code: "mode_changed")))
    }

    private func expectForwardedApproval(_ h: Harness, _ request: SecretUseRequest) async throws {
        let recorded = try #require(h.samples.calls("forwarded-vault-registered-key", method: "secret.approve").first)
        let params = try #require(recorded.request)
        let envelope = try S.decoded(params["envelope_b64url"])
        let signature = try S.decoded(params["signature_b64url"])
        let publicKey = try #require(Hex.data(h.samples.phone.approvalPublic, length: 130))
        await h.vault.script(.secretApprove, .body(#"{"results":[{"outcome":"granted","request_id":"\#(request.requestID)"}]}"#))
        let result = try #require(await h.approve(request))
        guard case let .answered(sent, results) = result else {
            Issue.record("Expected the vault's grant, got \(result)")
            return
        }
        #expect(results.map(\.requestID) == [request.requestID])
        #expect(results.map(\.isGranted) == [true])
        #expect(sent == envelope)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(body["device_fingerprint"] as? String == h.samples.phone.fingerprint)
        let call = try #require(await h.vault.calls.last)
        #expect(call.params["envelope_b64url"] == params["envelope_b64url"])
        #expect(call.params["card_ref"] == "el_1")
        let sentSignature = try S.decoded(call.params["signature_b64url"])
        #expect(SecretSignature.isValid(sentSignature, for: sent, publicKey: publicKey))
        #expect(SecretSignature.isValid(signature, for: sent, publicKey: publicKey))
    }
}

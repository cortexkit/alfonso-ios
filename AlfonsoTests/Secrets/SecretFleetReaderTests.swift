import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The fleet statements (`ck-secret-use-statement/v4` and
/// `ck-secret-local-use-statement/v2`) through the production statement
/// reader, as strictly as the versions before them.
struct SecretFleetStatementTests {
    private typealias F = SecretFleetReaderSamples

    @Test func samplesAreTheTaggedFiles() throws {
        let held = try FileManager.default.contentsOfDirectory(atPath: F.taggedFolder.path)
        #expect(Set(held) == Set(F.inventory.keys))
        for (name, digest) in F.inventory {
            let bytes = try Data(contentsOf: F.taggedFolder.appendingPathComponent(name))
            #expect(F.sha256(bytes) == digest, "\(name) is not the tagged file")
        }
    }

    @Test func correctedReaderSamplesMatchTheirManifest() throws {
        let files = ["approve-envelopes.json", "card-answers.json", "flow-requests.json", "removals.json", "switch-cards.json"]
        let held = try FileManager.default.contentsOfDirectory(atPath: F.folder.path)
        #expect(Set(held) == Set(files + ["SHA256SUMS", "README.md", "check.rs"]))
        let sums = try F.data("SHA256SUMS")
        #expect(F.sha256(sums) == "6a63262e185145f0e8420efe3f91cdc386853d9c6ec47c6f926b95ab99adb357")
        let expected = try files.map { "\(F.sha256(try F.data($0)))  \($0)\n" }.joined()
        #expect(String(decoding: sums, as: UTF8.self) == expected)
        #expect(F.sha256(try F.data("README.md")) == "75557e822649db7a9e402a15a8281077a47ce07cfe52c2891aab110a2ce7fdd2")
        #expect(F.sha256(try F.data("check.rs")) == "af923ad2c8fdcc091cc08bbdca1ece1d710c7fb19e27df9f00d3e6dff0b00318")
    }

    /// Every statement the fleet vault filed reads, with the fields the
    /// recording shows; the one forwarded-mode statement reads as a v1 statement with no `mode`.
    @Test func recordedStatementsRead() throws {
        for sample in try F.array("approve-envelopes.json") {
            let name = try #require(sample["case"] as? String)
            for value in try #require(sample["statements_b64url"] as? [String]) {
                let bytes = try F.bytes(value)
                let object = try F.object(try JSONSerialization.jsonObject(with: bytes))
                let statement: SecretUseStatement
                do { statement = try SecretUseStatement(bytes: bytes) } catch {
                    Issue.record("\(name): \(object["v"] ?? "no version") was refused: \(error)")
                    continue
                }
                #expect(statement.memberID == F.vaultMemberID, "\(name)")
                #expect(statement.askingMemberID == nil, "\(name)")
                #expect(statement.agentID == "review-agent", "\(name)")
                #expect(statement.coverage == "scope", "\(name)")
                switch object["v"] as? String {
                case "ck-secret-use-statement/v4":
                    #expect(statement.isFleet, "\(name)")
                    #expect(statement.durations == [.once, .session], "\(name)")
                    #expect(statement.use == .apiKey(host: "x.test", pathPrefix: "/repos", location: "authorization_bearer"),
                            "\(name)")
                case "ck-secret-local-use-statement/v2":
                    #expect(statement.isFleet, "\(name)")
                    #expect(statement.durations == [.once], "\(name)")
                    #expect(statement.localUse?.target == .sudo(user: "root"), "\(name)")
                    #expect(statement.localUse?.purpose == "fixture", "\(name)")
                case "ck-secret-use-statement/v1":
                    #expect(!statement.isFleet, "\(name)")
                    #expect(statement.durations == [.once, .hour, .session, .permanent], "\(name)")
                default:
                    Issue.record("\(name): a version this test doesn't expect")
                }
            }
        }
    }

    /// The pinned fleet set's v4 and local v2 sudo statements offer only what each version allows.
    @Test func pinnedFleetStatementsRead() throws {
        let v4 = try SecretUseStatement(bytes: F.pinnedFleetStatement("v4-get.json"))
        #expect(v4.isFleet && v4.askingMemberID == nil)
        guard case .extended = v4.use else { Issue.record("v4-get: not read as an extended scope"); return }
        #expect(v4.durations.allSatisfy(SecretUseStatement.fleetDurations.contains))
        let sudo = try SecretUseStatement(bytes: F.pinnedFleetStatement("local-v2-get.json"))
        #expect(sudo.isFleet && sudo.durations == [.once] && sudo.localUse?.program == "sudo")
    }

    @Test
    func pinnedFleetSSHStatementReads() throws {
        let ssh = try SecretUseStatement(bytes: F.pinnedFleetStatement("local-v2-ssh-get.json"))
        #expect(ssh.isFleet && ssh.durations == [.once] && ssh.localUse?.program == "ssh")
        #expect(ssh.agentID == "agent-A")
    }

    /// Each statement the vault refuses to file (no `mode`, an asker, a
    /// malformed member id, `permanent` or `hour`) is refused here too.
    @Test(arguments: ["v4-filing-refusals.json", "local-v2-filing-refusals.json"])
    func statementsTheVaultRefusesToFileAreRefused(_ file: String) throws {
        try checkFilingRefusals(file)
    }

    @Test
    func sshStatementsTheVaultRefusesToFileAreRefused() throws {
        try checkFilingRefusals("local-v2-ssh-filing-refusals.json")
    }

    private func checkFilingRefusals(_ file: String) throws {
        let folder = TestFolders.fixtures
            .appendingPathComponent("secret-use-fleet-statements-v1")
        let root = try F.object(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(file))))
        let cases = try #require(root["cases"] as? [[String: Any]])
        #expect(!cases.isEmpty)
        for refusal in cases {
            let name = "\(file) \(refusal["case"] as? String ?? "?")"
            let statement = try #require(SecretCanonicalJSON.encode(try F.object(refusal["statement"])))
            #expect(throws: SecretReplyFault.self, "\(name) was read") { try SecretUseStatement(bytes: statement) }
        }
    }

    /// A fleet statement's fields are closed and exactly typed: a missing or
    /// wrong `mode`, an asker, an extra member, a longer duration or a version
    /// this build doesn't know is refused, never read leniently.
    @Test func fleetStatementsAreReadStrictly() throws {
        let v4 = try statementObject("once-granted")
        let sudo = try statementObject("session-refused-local-program")
        let asker = "fed-computer:11111111111111111111111111111111"
        let cases: [(String, [String: Any], (inout [String: Any]) -> Void, SecretReplyFault)] = [
            ("v4 without mode", v4, { $0["mode"] = nil }, .missing("mode")),
            ("v4 forwarded mode", v4, { $0["mode"] = "forwarded" }, .malformed("mode")),
            ("v4 mode not a string", v4, { $0["mode"] = 1 }, .malformed("mode")),
            ("v4 with an asker", v4, { $0["asking_member_id"] = asker }, .malformed("statement")),
            ("v4 with an extra member", v4, { $0["extra"] = "hidden" }, .malformed("statement")),
            ("v4 offering an unknown length", v4, { $0["durations"] = ["once", "week"] }, .malformed("durations")),
            ("v4 offering permanent", v4, { $0["durations"] = ["once", "session", "permanent"] }, .malformed("durations")),
            ("v4 durations out of order", v4, { $0["durations"] = ["session", "once"] }, .malformed("durations")),
            ("v4 covering workers", v4, { $0["coverage"] = "agent_and_workers" }, .malformed("durations")),
            ("v4 mixing both use shapes", v4, { object in
                var use = object["use"] as? [String: Any] ?? [:]
                use["rules"] = [["host": "x.test", "path_prefix": "/repos"]]
                object["use"] = use
            }, .malformed("use")),
            ("v4 expiry not a number", v4, { $0["request_expires_at_ms"] = "1797639917526" }, .malformed("request_expires_at_ms")),
            ("v3 with mode", v4, { $0["v"] = SecretUseStatement.extendedTag }, .malformed("statement")),
            ("unknown use version", v4, { $0["v"] = "ck-secret-use-statement/v5" }, .malformed("v")),
            ("local v2 without mode", sudo, { $0["mode"] = nil }, .missing("mode")),
            ("local v2 forwarded mode", sudo, { $0["mode"] = "forwarded" }, .malformed("mode")),
            ("local v2 with an asker", sudo, { $0["asking_member_id"] = asker }, .malformed("statement")),
            ("local v2 with an extra member", sudo, { $0["extra"] = "hidden" }, .malformed("statement")),
            ("local v2 sudo offering session", sudo, { $0["durations"] = ["once", "session"] }, .malformed("durations")),
            ("local v1 with mode", sudo, { $0["v"] = SecretLocalStatement.tag }, .malformed("statement")),
            ("unknown local version", sudo, { $0["v"] = "ck-secret-local-use-statement/v3" }, .malformed("v")),
        ]
        try checkStatementRefusals(cases)
        // The originals read, so each refusal above is the edit's.
        for original in [v4, sudo] {
            _ = try SecretUseStatement(bytes: try #require(SecretCanonicalJSON.encode(original)))
        }
        // Only `once` or only `session` is still within the fleet rules.
        for durations in [["once"], ["session"]] {
            var object = v4
            object["durations"] = durations
            #expect(try SecretUseStatement(bytes: try #require(SecretCanonicalJSON.encode(object))).durations.map(\.rawValue)
                    == durations)
        }
    }

    @Test
    func fleetSSHStatementDurationsAreReadStrictly() throws {
        let bytes = try F.pinnedFleetStatement("local-v2-ssh-get.json")
        _ = try SecretUseStatement(bytes: bytes)
        let ssh = try F.object(try JSONSerialization.jsonObject(with: bytes))
        try checkStatementRefusals([
            ("local v2 ssh offering session", ssh, { $0["durations"] = ["once", "session"] }, .malformed("durations")),
            ("local v2 ssh offering v1's durations", ssh, { $0["durations"] = ["once", "hour", "session"] },
             .malformed("durations")),
        ])
    }

    private func checkStatementRefusals(
        _ cases: [(String, [String: Any], (inout [String: Any]) -> Void, SecretReplyFault)]
    ) throws {
        for (name, original, edit, fault) in cases {
            var object = original
            edit(&object)
            let bytes = try #require(SecretCanonicalJSON.encode(object), "\(name)")
            #expect(throws: fault, "\(name) was read") { try SecretUseStatement(bytes: bytes) }
        }
    }

    private func statementObject(_ name: String) throws -> [String: Any] {
        let values = try #require(try F.approveCase(name)["statements_b64url"] as? [String])
        return try F.object(try JSONSerialization.jsonObject(with: F.bytes(values.first)))
    }
}

/// The removals that reach the phone, replayed through the production vault
/// session: `secret.revoke_grant`, with a fleet grant's 32-hex id once the
/// vault keeps its secrets in fleet mode, and the two-step `secret.delete`,
/// on each recorded vault.
struct SecretFleetRemovalTests {
    private typealias F = SecretFleetReaderSamples

    private static func steps(vault: String, call: String) throws -> [[String: Any]] {
        let vaults = try F.array("removals.json").filter { $0["vault"] as? String == vault }
        try #require(vaults.count == 1, "\(vault): not exactly one vault of that name")
        let calls = try #require(vaults[0]["calls"] as? [[String: Any]]).filter { $0["call"] as? String == call }
        try #require(calls.count == 1, "\(vault) \(call): not exactly one call of that name")
        return try #require(calls[0]["steps"] as? [[String: Any]])
    }

    static let vaults = ["forwarded-single-computer", "forwarded-not-home", "fleet-not-home"]

    @Test func everyRecordedVaultIsReplayed() throws {
        #expect(try F.array("removals.json").compactMap { $0["vault"] as? String } == Self.vaults)
    }

    @Test func phoneRevokes() async throws {
        for vaultName in Self.vaults {
            let steps = try Self.steps(vault: vaultName, call: "phone-revoke")
            try #require(steps.count == 1)
            let step = steps[0]
            #expect(step["method"] as? String == FedOperation.secretRevokeGrant.rawValue, "\(vaultName)")
            let params = try F.object(step["params"])
            let grantID = try #require(params["grant_id"] as? String, "\(vaultName)")
            let reply = try F.object(step["reply"])
            let fixture = SecretSessionFixture()
            await fixture.vault.script(.secretRevokeGrant, .body(try F.text(reply)))
            let session = fixture.session()
            do {
                let outcome = try await session.revoke(grantID: grantID)
                #expect(reply["outcome"] as? String == "revoked", "\(vaultName): read as \(outcome)")
                #expect(outcome == .revoked, "\(vaultName)")
            } catch {
                let refusal = try F.object(reply["error"])
                #expect(error == .refused(SecretRefusal(
                    code: try #require(refusal["code"] as? String), sentClass: refusal["class"] as? String,
                    remedyMemberID: refusal["remedy_member"] as? String)), "\(vaultName)")
                #expect(!error.isRetryable, "\(vaultName)")
            }
            let sent = await fixture.vault.calls(.secretRevokeGrant)
            #expect(sent.map(\.params) == [["grant_id": grantID]], "\(vaultName): the request differs")
            #expect(Set(params.keys) == ["grant_id"], "\(vaultName)")
        }
    }

    /// A fleet grant id is exactly 32 lowercase hex characters; anything
    /// near it is refused before it is sent. A fleet id naming grants on
    /// two computers is refused `invalid_params`, sent once like any other.
    @Test func fleetGrantIDShape() async throws {
        let step = try #require(try Self.steps(vault: "fleet-not-home", call: "phone-revoke").first)
        let fleetID = try #require(try F.object(step["params"])["grant_id"] as? String)
        #expect(fleetID.utf8.count == 32)
        #expect(SecretRules.isRevocableGrantID(fleetID))
        #expect(SecretRules.isRevocableGrantID("01HF7YAT000000000000000001"))
        for refused in [String(fleetID.dropLast()), fleetID + "0", fleetID.uppercased(), "g" + String(fleetID.dropFirst()), ""] {
            #expect(!SecretRules.isRevocableGrantID(refused), "\(refused) was accepted")
            let fixture = SecretSessionFixture()
            await #expect(throws: SecretCallFailure.local(.grantIDNotCanonicalULID)) {
                try await fixture.session().revoke(grantID: refused)
            }
            #expect(await fixture.vault.calls(.secretRevokeGrant).isEmpty)
        }
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretRevokeGrant, .errorFrame("invalid_params"))
        await #expect(throws: SecretCallFailure.refused(SecretRefusal(code: "invalid_params"))) {
            try await fixture.session().revoke(grantID: fleetID)
        }
        #expect(await fixture.vault.calls(.secretRevokeGrant).count == 1)
    }

    /// The phone's delete: the computer's statement, then the envelope signed
    /// with the phone's key, on each vault. A vault whose secrets live
    /// elsewhere refuses the first step, and nothing is signed.
    @Test func phoneDeletes() async throws {
        for vaultName in Self.vaults {
            let steps = try Self.steps(vault: vaultName, call: "phone-delete")
            let request = try F.object(steps[0]["params"])
            let name = try #require(request["name"] as? String)
            let first = try F.object(steps[0]["reply"])
            let fixture = SecretSessionFixture()
            await fixture.vault.always(.secretDepositKeys, .body(
                #"{"member_id":"\#(F.vaultMemberID)","keys":[{"state":"current","key_id":"0123456789abcdef","pub":"57db4b359f23ae5e146e4e2512056704722506348c150c14753d0c933d04d421"}]}"#))
            await fixture.vault.script(.secretDelete, .body(try F.text(first)))
            if let refusal = first["error"] as? [String: Any] {
                #expect(steps.count == 1, "\(vaultName)")
                await #expect(throws: SecretCallFailure.refused(SecretRefusal(
                    code: try #require(refusal["code"] as? String), sentClass: refusal["class"] as? String,
                    remedyMemberID: refusal["remedy_member"] as? String)), "\(vaultName)") {
                    _ = try await fixture.session().proposeDelete(of: Self.entry(name: name, incarnation: "0"))
                }
                #expect(await fixture.vault.calls(.secretDelete).map(\.params) == [["name": name]], "\(vaultName)")
                #expect(fixture.maker.signatures == 0, "\(vaultName)")
                continue
            }
            try #require(steps.count == 2, "\(vaultName)")
            let statement = try SecretDeleteStatement(bytes: F.bytes(first["statement_b64url"]))
            let commit = try F.object(steps[1]["params"])
            let envelope = try F.bytes(commit["envelope_b64url"])
            let fields = try F.object(try JSONSerialization.jsonObject(with: envelope))
            let fingerprint = try #require(fields["device_fingerprint"] as? String)
            let issuedAt = try #require(fields["issued_at_ms"] as? Int64)
            await fixture.vault.script(.secretDelete, .body(try F.text(F.object(steps[1]["reply"]))))
            let session = SecretVaultSession(
                client: fixture.vault, keyStore: fixture.keyStore, deviceFingerprint: { fingerprint },
                clock: { F.date(millis: issuedAt) }, pairedComputers: { [] })
            let proposal = try await session.proposeDelete(
                of: Self.entry(name: name, incarnation: statement.secret.incarnation))
            #expect(await session.confirmDelete(proposal) == .deleted, "\(vaultName)")
            let sent = await fixture.vault.calls(.secretDelete)
            try #require(sent.count == 2, "\(vaultName)")
            #expect(sent[0].params == ["name": name], "\(vaultName)")
            #expect(Set(sent[1].params.keys) == Set(commit.keys), "\(vaultName)")
            #expect(sent[1].params["envelope_b64url"].flatMap(Base64URL.decode) == envelope,
                    "\(vaultName): the phone built a different delete envelope")
            #expect(fixture.maker.signatures == 1, "\(vaultName)")
        }
    }

    private static func entry(name: String, incarnation: String) -> SecretListEntry {
        SecretListEntry(name: name, kind: "agent_api_key", incarnation: incarnation, state: "active",
                        scope: .apiKey(host: "x.test", pathPrefix: nil, location: "authorization_bearer"), grants: [])
    }
}

import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The vault's fleet reader recordings. The v1.1 folder separates the vault
/// member (`…0a`) from the daemon machine (`…0b`) in approvals and removals.
enum SecretFleetReaderSamples {
    static let taggedFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-fleet-readers-v1")
    static let folder = taggedFolder.deletingLastPathComponent()
        .appendingPathComponent("secret-fleet-readers-v1.1")
    /// The vault every recording was made on.
    static let vaultMemberID = "fed-computer:0000000000000000000000000000000a"
    /// Each tagged file's digest. The vault published these with the tag.
    static let inventory: [String: String] = [
        "README.md": "afb6a2b028d1a37146b0d2ad2d16f6e4034da8b23f716d7116bcea442799cea2",
        "approve-envelopes.json": "3d0976c45747a2eb545aaf6fd8ad068ba323005de101bb7edd98b54f95835042",
        "card-answers.json": "8143724d8f9f9b0f629f6db2e27bd33820ba97519ca881eba24fdffd5b3b7b06",
        "check.rs": "64e52443753ae7c484de8324e86b78c9880e9fb9007ee867e4e776453c0829ec",
        "flow-requests.json": "4bcdd8d407e6af22ff794a6623079c5e5fc697c2239a6961cd6e902750e25179",
        "removals.json": "22d19cd146e3f33d1d950da1ca60fea2685cb8e24eb5eb6d7bfe92de6913e3dc",
        "switch-cards.json": "3741bfff40612a38288bb3dcb7b37eb3ba0b057b09f93f0f4d75387fdf41f8f4",
    ]

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func array(_ name: String) throws -> [[String: Any]] {
        try #require(try JSONSerialization.jsonObject(with: data(name)) as? [[String: Any]])
    }

    static func object(_ value: Any?) throws -> [String: Any] {
        try #require(value as? [String: Any])
    }

    /// A strict unpadded base64url member, decoded.
    static func bytes(_ value: Any?) throws -> Data {
        try #require((value as? String).flatMap(Base64URL.decode))
    }

    /// A recorded reply as the JSON text a fake computer answers with.
    static func text(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    static func sha256(_ data: Data) -> String {
        Hex.lowercase(Data(SHA256.hash(data: data)))
    }

    /// The moment `millis` milliseconds after 1970, as a clock the phone reads
    /// back to exactly that millisecond. Half a millisecond is added because
    /// a `Date` keeps a floating-point count of seconds since 2001, and the
    /// exact millisecond can come back one lower once rounded down.
    static func date(millis: Int64) -> Date {
        Date(timeIntervalSince1970: (Double(millis) + 0.5) / 1_000)
    }

    /// One `approve-envelopes.json` case, by its name.
    static func approveCase(_ name: String) throws -> [String: Any] {
        let cases = try array("approve-envelopes.json").filter { $0["case"] as? String == name }
        try #require(cases.count == 1, "\(name): not exactly one case of that name")
        return cases[0]
    }

    /// One recorded statement of the pinned `secret-use-fleet-statements-v1`
    /// set: the single item a served card (`<version>-get.json`) carries.
    static func pinnedFleetStatement(_ file: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/secret-use-fleet-statements-v1/\(file)")
        let root = try object(try JSONSerialization.jsonObject(with: Data(contentsOf: url)))
        let use = try object(try object(try object(root["reply"])["result"])["secretUse"])
        let items = try #require(use["items"] as? [[String: Any]])
        try #require(items.count == 1)
        return try bytes(items[0]["statement_b64url"])
    }

}
/// The fake vault keeps one session for its whole life, so a consent key
/// registration read over it stays the live session's.
extension SecretFakeVault: ConfigConsentSessions {
    func liveSessionSerial() async -> UInt64? { 1 }
}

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
        #expect(F.sha256(sums) == "19b1aad4fad52d68b7bf6a01c917a25c3be7bc6a1bbb25f5a16588f88991729a")
        let expected = try files.map { "\(F.sha256(try F.data($0)))  \($0)\n" }.joined()
        #expect(String(decoding: sums, as: UTF8.self) == expected)
        #expect(F.sha256(try F.data("README.md")) == "8a2a7beb62a6955d55f32c0d9336ce37fc75c0bb2abd51a9249da009fff53903")
        #expect(F.sha256(try F.data("check.rs")) == "ace83be0f3cc97ff5416ccc8ccdccbfa855d228c20236d501c65f8b10dfd4dc6")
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
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/secret-use-fleet-statements-v1")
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

import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

enum SecretLocalVectors {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-local-use-vectors-v1.2")
    static func pack() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("vectors.json"))) as? [String: Any])
    }
    static func object(_ value: Any?) throws -> [String: Any] { try #require(value as? [String: Any]) }
    static func bytes(_ value: Any?) throws -> Data {
        let record = try object(value)
        let bytes = try #require((record["b64url"] as? String).flatMap(Base64URL.decode))
        #expect(HexEncoding.encode(Data(SHA256.hash(data: bytes))) == record["sha256"] as? String)
        if let json = record["json"] { #expect(SecretCanonicalJSON.encode(json) == bytes) }
        return bytes
    }
    static func cases() throws -> [[String: Any]] { try #require(pack()["cases"] as? [[String: Any]]) }
    static func statement(_ index: Int) throws -> [String: Any] { try object(object(cases()[index]["statement"])["json"]) }
    static func canonical(_ object: [String: Any]) throws -> Data { try #require(SecretCanonicalJSON.encode(object)) }
    static func record(bytes: Data, requestID: String, forwarded: Bool = false) throws -> ElicitationRecord {
        try ElicitationRecord(wire: SecretUseSamples.recordObject(items: [(requestID, bytes)]))
    }
    static let members = SecretVaultMembers(memberIDs: ["fed-computer:22222222222222222222222222222222",
                                                       "fed-computer:11111111111111111111111111111111"])
}

struct SecretLocalUseTests {
    @Test func pinnedFilesStayByteForByte() throws {
        for (file, hash) in [("vectors.json", "02b6c9a5cff3f67434e9d74a6d510ca9ee81c7118002b3767dfe6250359f1e18"),
                             ("README.md", "c798ff7263fa698244c03a1e7ace792fe483e59882bc7d859f47666ba44ae780"),
                             ("SHA256SUMS", "6d5d00f897425709b1796813ae1d40b654da2092c40152e803d79e3c7ddb0b56")] {
            #expect(HexEncoding.encode(Data(SHA256.hash(data: try Data(contentsOf: SecretLocalVectors.folder.appendingPathComponent(file))))) == hash)
        }
    }

        @MainActor @Test func allTaggedCasesUseProductionCardsAndRealFingerprintEnvelopes() async throws {
        let pack = try SecretLocalVectors.pack()
        let cases = try SecretLocalVectors.cases()
        #expect(cases.count == 4)
        let deviceFingerprint = SecretSessionFixture.phoneFingerprint
        #expect(deviceFingerprint == "11111111111111111111111111111111")
        for sample in cases {
            let bytes = try SecretLocalVectors.bytes(sample["statement"])
            let statement = try SecretUseStatement(bytes: bytes)
            let reply = try SecretReply.deleteRequest(from: SecretLocalVectors.bytes(sample["approval_required"]))
            #expect(reply.statement == bytes)
            #expect(reply.requestID == statement.requestID)
            #expect(reply.expiresAtMillis == statement.requestExpiresAtMillis)
            var record = try SecretLocalVectors.record(bytes: bytes, requestID: statement.requestID)
            record.computer = statement.askingMemberID == nil ? 0 : 1
            let items = SecretUseCard.items(record, members: SecretLocalVectors.members)
            let item = try #require(items.first?.readable)
            #expect(item.vaultComputer == 0)
            #expect(item.request.statement == bytes)
            #expect(item.request.statementSHA256 == (sample["statement"] as? [String: Any])?["sha256"] as? String)
            let local = try #require(statement.localUse)
            #expect(local.factLines.contains("Command: \(local.command)"))
            if local.program == "sudo" {
                #expect(local.agentLines == ["The Fonso says: update packages", "The Fonso expects: password prompt",
                                             "The Fonso says this can't be undone."])
            } else {
                #expect(local.agentLines.isEmpty)
                #expect(SecretUseCard.useLines(statement) == local.factLines)
            }
            #expect(SecretUseCard.offeredDurations(items) == statement.durations)
            let model = SecretUseCardModel()
            #expect(model.allowBlocker(record, items: items, nowMillis: statement.requestExpiresAtMillis) != nil)
            #expect(model.allowBlocker(record, items: items, nowMillis: 1_700_000_000_000) == nil)
            let approval = try SecretLocalVectors.object(sample["approval"])
            let envelope = try SecretLocalVectors.bytes(approval["envelope"])
            let envelopeObject = try SecretLocalVectors.object(SecretLocalVectors.object(approval["envelope"])["json"])
            #expect(envelopeObject["device_fingerprint"] as? String == deviceFingerprint)
            let duration = try #require((envelopeObject["duration"] as? String).flatMap(SecretModule.Duration.init(rawValue:)))
            let signer = try SecretSoftwareSigner(seed: Data(repeating: 7, count: 32))
            let built = try await SecretApproval(signer: signer, deviceFingerprint: deviceFingerprint,
                clock: { Date(timeIntervalSince1970: 1_700_000_000) })
                .approve([item.request], duration: duration, cardRef: nil, reason: "Approve")
            #expect(built.envelope == envelope)
            let publicKey = try #require((pack["approval_public_sec1_b64url"] as? String).flatMap(Base64URL.decode))
            #expect(SecretSignature.isValid(built.signature, for: envelope, publicKey: publicKey))
            let signature = try #require((approval["signature_der_b64url"] as? String).flatMap(Base64URL.decode))
            #expect(SecretSignature.isValid(signature, for: envelope, publicKey: publicKey))
            #expect(try SecretReply.results(from: SecretLocalVectors.bytes(approval["reply"])).first?.outcome == .granted)
            _ = try SecretLocalVectors.bytes(sample["request"])
            _ = try SecretLocalVectors.bytes(sample["reply"])
        }
    }

    @MainActor @Test func sshStatementsWithoutPurposeAreReadableAndOldShapesStayDeclineOnly() throws {
        for index in [2, 3] {
            let original = try SecretLocalVectors.statement(index)
            #expect(original["purpose"] == nil)
            let bytes = try SecretLocalVectors.bytes(SecretLocalVectors.cases()[index]["statement"])
            let id = try #require(original["request_id"] as? String)
            var record = try SecretLocalVectors.record(bytes: bytes, requestID: id)
            record.computer = index % 2
            let items = SecretUseCard.items(record, members: SecretLocalVectors.members)
            let item = try #require(items.first?.readable)
            #expect(item.statement.localUse?.agentLines == [])
            #expect(SecretUseCardModel().allowBlocker(record, items: items, nowMillis: 1_700_000_000_000) == nil)
            for purpose in ["connect to localhost", ""] {
                var oldShape = original
                oldShape["purpose"] = purpose
                let oldBytes = try SecretLocalVectors.canonical(oldShape)
                #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: oldBytes) }
                var oldRecord = try SecretLocalVectors.record(bytes: oldBytes, requestID: id)
                oldRecord.computer = index % 2
                let oldItems = SecretUseCard.items(oldRecord, members: SecretLocalVectors.members)
                #expect(oldItems.first?.readable == nil)
                #expect(SecretUseCardModel().allowBlocker(oldRecord, items: oldItems, nowMillis: 1_700_000_000_000) != nil)
            }
        }
    }

    @Test func sudoStillRequiresANonemptyPurpose() throws {
        for index in [0, 1] {
            let original = try SecretLocalVectors.statement(index)
            for purpose in [nil, "", NSNull()] as [Any?] {
                var object = original
                object["purpose"] = purpose
                #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)) }
            }
        }
    }

    @MainActor @Test func unknownMembersVersionsAndBindingMismatchesStayDeclineOnly() throws {
        for index in 0..<4 {
            let original = try SecretLocalVectors.statement(index)
            let id = try #require(original["request_id"] as? String)
            var variants: [[String: Any]] = []
            for (field, value) in [("v", "ck-secret-local-use-statement/v2"), ("extra", "hidden"),
                                   ("member_id", "fed-computer:33333333333333333333333333333333")] {
                var edited = original; edited[field] = value; variants.append(edited)
            }
            var missingAgent = original; missingAgent.removeValue(forKey: "agent_id"); variants.append(missingAgent)
            for object in variants {
                var record = try SecretLocalVectors.record(bytes: SecretLocalVectors.canonical(object), requestID: id)
                record.computer = index % 2
                let items = SecretUseCard.items(record, members: SecretLocalVectors.members)
                #expect(items.first?.readable == nil)
                #expect(SecretUseCardModel().allowBlocker(record, items: items, nowMillis: 1_700_000_000_000) != nil)
            }
            let bytes = try SecretLocalVectors.canonical(original)
            for invalid in [bytes + Data(" ".utf8), Data("{\"extra\":0,".utf8) + bytes.dropFirst(),
                            Data("{\"program\":\"hidden\",".utf8) + bytes.dropFirst()] {
                #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: invalid) }
            }
            var record = try SecretLocalVectors.record(bytes: bytes, requestID: "01HF7YAT000000000000000999")
            record.computer = index % 2
            #expect(SecretUseCard.items(record, members: SecretLocalVectors.members).first?.readable == nil)
            record = try SecretLocalVectors.record(bytes: bytes, requestID: id)
            record.computer = index % 2 == 0 ? 1 : 0
            #expect(SecretUseCard.items(record, members: SecretLocalVectors.members).first?.readable == nil)
        }
    }

    @MainActor @Test func everyRefusalIsReadAtThePhoneBoundary() throws {
        let pack = try SecretLocalVectors.pack()
        let refusals = try #require(pack["refusals"] as? [[String: Any]])
        #expect(refusals.count == 11)
        for refusal in refusals {
            let request = try SecretLocalVectors.bytes(refusal["request"])
            let record = try SecretLocalVectors.record(bytes: request, requestID: "01HF7YAT000000000000000100")
            #expect(SecretUseCard.items(record, members: SecretLocalVectors.members).first?.readable == nil)
            if let reply = refusal["reply"] {
                let decoded = try #require(SecretRefusal(reply: SecretLocalVectors.bytes(reply)))
                #expect(decoded.code == refusal["code"] as? String)
            }
            let name = try #require(refusal["case"] as? String)
            if ["off-grammar-sudo-target", "cc-command", "cf-purpose", "over-cap-command", "off-grammar-ssh-target"].contains(name) {
                let request = try SecretLocalVectors.object(SecretLocalVectors.object(refusal["request"])["json"])
                let sudo = refusal["operation"] as? String == "secret.use"
                let context = sudo ? try SecretLocalVectors.object(request["target"]) : request
                var statement = try SecretLocalVectors.statement(sudo ? 0 : 2)
                for field in ["command", "purpose", "workdir", "target", "expects", "undoable"] {
                    if let value = context[field] { statement[field] = value }
                }
                #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(statement)) }
            }
        }
        let refusedHour = try SecretLocalVectors.object(pack["sudo_hour_refused"])
        let response = try SecretLocalVectors.bytes(refusedHour["reply"])
        let results = try SecretReply.results(from: response)
        #expect(results.count == 1)
        guard case let .refused(code, refusal) = results[0].outcome else { Issue.record("Expected refused hour"); return }
        #expect(code == "approval_invalid")
        #expect(refusal?.known == .approvalInvalid)
        let envelope = try SecretLocalVectors.bytes(refusedHour["envelope"])
        let signature = try #require((refusedHour["signature_der_b64url"] as? String).flatMap(Base64URL.decode))
        let publicKey = try #require((pack["approval_public_sec1_b64url"] as? String).flatMap(Base64URL.decode))
        #expect(SecretSignature.isValid(signature, for: envelope, publicKey: publicKey))
        var sudo = try SecretLocalVectors.statement(0)
        sudo["durations"] = ["once", "hour"]
        #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(sudo)) }
    }
}

extension SecretLocalUseTests {
    @Test func sudoDepositMatchesPinnedFramingAndAuthHPKE() throws {
        let sample = try SecretLocalVectors.object(SecretLocalVectors.pack()["deposit"])
        let request = try SecretLocalVectors.object(SecretLocalVectors.object(sample["request"])["json"])
        let scope = try SecretLocalProgramScope(users: ["root", "admin"])
        let material = SecretMaterial.sudoPassword("şifre🔑")
        let aad = SecretFraming.depositAAD(depositID: "01HF7YAT000000000000000001",
            memberID: SecretFakeVault.memberID, name: "sudo", scope: .localProgram(scope))
        let plaintext = SecretFraming.depositPlaintext(material)
        #expect(aad == (try SecretLocalVectors.bytes(sample["aad"])))
        #expect(plaintext == (try SecretLocalVectors.bytes(sample["plaintext"])))
        #expect(SecretFraming.decodeDepositPlaintext(kind: "local_program", bytes: plaintext) == material)
        let recipient = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 9, count: 32))
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 3, count: 32))
        #expect(Base64URL.encode(recipient.publicKey.rawRepresentation) == sample["recipient_public_b64url"] as? String)
        #expect(Base64URL.encode(sender.publicKeyRawRepresentation) == sample["phone_public_b64url"] as? String)
        let opened = try SecretSealedBox.open(
            #require((request["ciphertext_b64url"] as? String).flatMap(Base64URL.decode)), aad: aad,
            encapsulatedKey: #require((request["enc_b64url"] as? String).flatMap(Base64URL.decode)),
            recipient: recipient, sender: sender.publicKeyRawRepresentation, info: SecretModule.depositInfo)
        #expect(opened == plaintext)
        let target = try SecretDepositTarget(.init(memberID: SecretFakeVault.memberID,
            keys: [.init(state: "current", keyID: "0000000000000001", publicKey: recipient.publicKey.rawRepresentation)]))
        let prepared = try SecretDeposit.prepareSudo(depositID: "01HF7YAT000000000000000001", target: target,
            name: "sudo", scope: scope, password: "şifre🔑", sender: sender)
        #expect(prepared.aad == aad)
        #expect(prepared.localScope == scope)
        for field in ["deposit_id", "member_id", "name", "kind", "program", "use"] {
            #expect(prepared.request[field] == request[field] as? String)
        }
        #expect(try SecretSealedBox.open(
            #require(prepared.request["ciphertext_b64url"].flatMap(Base64URL.decode)), aad: aad,
            encapsulatedKey: #require(prepared.request["enc_b64url"].flatMap(Base64URL.decode)),
            recipient: recipient, sender: sender.publicKeyRawRepresentation, info: SecretModule.depositInfo) == plaintext)
        var changedAAD = aad; changedAAD[changedAAD.count - 1] ^= 1
        #expect(throws: SecretSealedBox.Fault.self) {
            try SecretSealedBox.open(#require(prepared.request["ciphertext_b64url"].flatMap(Base64URL.decode)), aad: changedAAD,
                encapsulatedKey: #require(prepared.request["enc_b64url"].flatMap(Base64URL.decode)),
                recipient: recipient, sender: sender.publicKeyRawRepresentation, info: SecretModule.depositInfo)
        }
    }

    @MainActor @Test func listingKeepsKeysSeparateAndRevokesEveryLocalGrant() async throws {
        let bytes = try SecretLocalVectors.bytes(SecretLocalVectors.pack()["list"])
        let listing = try SecretReply.inventory(from: bytes)
        #expect(listing.secrets.map(\.name) == ["sudo"])
        #expect(SecretPresentation.useLines(listing.secrets[0]) == ["For sudo as admin", "For sudo as root"])
        #expect(listing.sshKeys.map(\.credentialID) == ["signing:local-use-vector"])
        let grants = listing.secrets.flatMap(\.grants) + listing.sshKeys.flatMap(\.grants)
        #expect(grants.count == 4)
        #expect(grants.map { $0.localUse?.line } == ["Run sudo as root", "Run sudo as root",
            "Log in to alice@127.0.0.1 with ssh", "Log in to alice@127.0.0.1 with ssh"])
        #expect(grants.map { SecretPresentation.durationLabel($0.duration) } == ["Once", "Once", "For an hour", "For a day"])
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(String(decoding: bytes, as: UTF8.self)))
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"))
        await model.reload()
        #expect(model.entries == listing.secrets)
        #expect(model.sshKeys == listing.sshKeys)
        for grant in grants {
            await fixture.vault.script(.secretRevokeGrant, .body(#"{"outcome":"revoked"}"#))
            await model.revoke(grant, on: model.session)
        }
        let calls = await fixture.vault.calls(.secretRevokeGrant)
        #expect(calls.map { $0.params["grant_id"] } == grants.map(\.grantID))
        #expect(calls.allSatisfy { Set($0.params.keys) == ["grant_id"] })
    }

    @MainActor @Test func formSendsOnlyRootAndRetriesTheSameSealedDeposit() async throws {
        let fixture = SecretSessionFixture()
        let model = SecretEntryModel(session: fixture.session(), computerName: "Studio")
        model.kind = .sudoPassword
        model.name = "sudo"
        #expect(model.validate() == nil)
        #expect(model.errors[.password] == "Enter the sudo password.")
        model.password = "bad\npassword"
        #expect(model.validate() == nil)
        #expect(model.errors[.password] == "This password has characters sudo can't use.")
        model.password = String(repeating: "a", count: 1025)
        #expect(model.validate() == nil)
        model.password = "şifre🔑"
        let draft = try #require(model.validate())
        #expect(draft.scope == .localProgram(.root))
        #expect(draft.material == .sudoPassword("şifre🔑"))
        await fixture.vault.script(.secretDeposit, .lost, .body(#"{"status":"already_stored"}"#))
        #expect(await model.store())
        #expect(model.password.isEmpty)
        let calls = await fixture.vault.calls(.secretDeposit)
        #expect(calls.count == 2)
        #expect(calls.first == calls.last)
        #expect(calls.first?.targets == [["user": "root"]])
        #expect(calls.first?.params["kind"] == "local_program")
        #expect(calls.first?.params["program"] == "sudo")
        #expect(calls.first?.params["use"] == "sudo_password")
        #expect(!calls[0].params.values.contains("şifre🔑"))
    }

    @MainActor @Test func disabledSudoDepositHasAPlainRefusalAndWipesThePassword() async throws {
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretDeposit, .refusal("secret_local_programs_disabled", "permanent"))
        let model = SecretEntryModel(session: fixture.session(), computerName: "Studio")
        model.kind = .sudoPassword; model.name = "sudo"; model.password = "test-only-password"
        #expect(await model.store() == false)
        guard case let .failed(line, canRetry) = model.phase else { Issue.record("Expected refusal"); return }
        #expect(line.text.hasPrefix("Studio doesn't accept sudo passwords yet."))
        #expect(!canRetry)
        #expect(model.password.isEmpty)
        #expect(model.pending == nil)
    }

    @Test func textCapsAreUTF8BytesAndTargetsAreStrict() throws {
        var sudo = try SecretLocalVectors.statement(0)
        for (field, cap) in [("command", 2048), ("workdir", 1024), ("purpose", 512), ("expects", 512)] {
            var object = sudo
            let prefix = field == "workdir" ? "/" : "x"
            object[field] = prefix + String(repeating: "é", count: (cap - 1) / 2) + "a"
            #expect((try SecretUseStatement(bytes: SecretLocalVectors.canonical(object))).localUse != nil)
            object[field] = (object[field] as? String ?? "") + "é"
            #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)) }
            for bad in ["raw\ntext", "raw\u{202e}text"] {
                object[field] = bad
                #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)) }
            }
        }
        for user in ["-root", "", "a b", String(repeating: "u", count: 65)] {
            sudo["target"] = ["user": user]
            #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(sudo)) }
        }
        let invalidTargets: [[String: Any]] = [["user": "alice", "host": "LOCALHOST", "port": 22],
            ["user": "alice", "host": "web1.", "port": 22], ["user": "alice", "host": "web1", "port": 0],
            ["user": "alice", "host": "web1", "port": true], ["user": "alice", "host": "web1", "port": 65536],
            ["user": "alice", "host": "web1", "port": 22, "extra": "hidden"]]
        for target in invalidTargets {
            var ssh = try SecretLocalVectors.statement(2); ssh["target"] = target
            #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(ssh)) }
        }
    }
}

extension SecretLocalUseTests {
    @Test func nestedMembersAndProgramUsePairsAreClosed() throws {
        for index in 0..<4 {
            let original = try SecretLocalVectors.statement(index)
            for field in ["target", "scope", index < 2 ? "secret" : "key"] {
                var object = original
                var nested = try SecretLocalVectors.object(original[field])
                nested["unknown"] = "hidden"
                object[field] = nested
                #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)) }
            }
            for field in original.keys where field != "asking_member_id" {
                var object = original; object.removeValue(forKey: field)
                #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)) }
            }
            for (field, value) in [("program", "git"), ("use", "unknown"), ("coverage", "agent_and_workers")] {
                var object = original; object[field] = value
                #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)) }
            }
        }
    }

    @Test func gitIsOnlyLabeledForTheRemoteCommand() throws {
        for command in ["ssh alice@web1 git-upload-pack /srv/repo", "ssh -p 2222 alice@web1 'git-receive-pack /srv/repo'"] {
            var object = try SecretLocalVectors.statement(2); object["command"] = command
            let use = try #require(try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)).localUse)
            #expect(use.isGitOverSSH)
            #expect(use.factLines.contains("git over ssh"))
        }
        for command in ["ssh alice@web1 echo git-upload-pack", "ssh -o ProxyCommand=git-upload-pack alice@web1",
                        "ssh -o 'ProxyCommand=ssh jump nc %h %p' alice@web1 'git-upload-pack /srv/repo'",
                        "ssh alice@web1 cat /srv/git-upload-pack", "ssh alice@web1 not-git-upload-pack"] {
            var object = try SecretLocalVectors.statement(2); object["command"] = command
            #expect(try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)).localUse?.isGitOverSSH == false)
        }
        var object = try SecretLocalVectors.statement(2)
        object["target"] = ["user": "deploy", "host": "web1", "port": 2222]
        let use = try #require(try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)).localUse)
        #expect(use.title(computer: "Studio") == "Log in to deploy@web1:2222 with the ssh key?")
    }
}

extension SecretLocalUseTests {
    @Test func sudoWarningNamesTheSignedAccount() throws {
        for user in ["root", "admin"] {
            var object = try SecretLocalVectors.statement(0)
            object["target"] = ["user": user]
            let use = try #require(try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)).localUse)
            #expect(use.factLines.contains("Target: \(user)"))
            #expect(use.factLines.contains("Runs as \(user), outside AFT's sandbox."))
            if user != "root" { #expect(!use.factLines.contains("Runs as root, outside AFT's sandbox.")) }
        }
    }

    @MainActor @Test func malformedSSHListingKeepsTheLastCompleteInventory() async throws {
        let bytes = try SecretLocalVectors.bytes(SecretLocalVectors.pack()["list"])
        var object = try SecretLocalVectors.object(JSONSerialization.jsonObject(with: bytes))
        object["ssh_keys"] = "unreadable"
        let malformed = try SecretLocalVectors.canonical(object)
        #expect(throws: SecretReplyFault.self) { try SecretReply.inventory(from: malformed) }
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretList, .body(String(decoding: bytes, as: UTF8.self)),
                                  .body(String(decoding: malformed, as: UTF8.self)))
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"))
        await model.reload()
        let entries = model.entries, keys = model.sshKeys
        await model.refresh()
        #expect(model.isShowingStale)
        #expect(model.entries == entries && model.sshKeys == keys)
        #expect(keys.count == 1)
    }
}

extension SecretLocalUseTests {
    @Test func undoClaimsStayPlainAndComeThroughTheReader() throws {
        for (claim, line) in [("yes", "The Fonso says this can be undone."),
                              ("no", "The Fonso says this can't be undone."),
                              ("unknown", "The Fonso says it doesn't know whether this can be undone.")] {
            var object = try SecretLocalVectors.statement(0); object["undoable"] = claim
            let use = try #require(try SecretUseStatement(bytes: SecretLocalVectors.canonical(object)).localUse)
            #expect(use.agentLines.contains(line))
            #expect(!use.factLines.contains(line))
        }
    }

    @MainActor @Test func commandTypographyKeepsExactSelectableTextAtTheBodySize() throws {
        let command = "ssh alice@web1 'git-upload-pack /srv/" + String(repeating: "long-path-", count: 20) + "'"
        let text = SecretLocalCommandText.attributed(command: command)
        #expect(text.string == "Command: " + command)
        let label = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let value = try #require(text.attribute(.font, at: 9, effectiveRange: nil) as? UIFont)
        #expect(label == AskPageProse.body.font)
        #expect(value.pointSize == label.pointSize)
        #expect(value.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        let paragraph = try #require(text.attribute(.paragraphStyle, at: 9, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.lineBreakMode == .byCharWrapping)
    }

    @Test func sudoScopeDetailsUseTheTerminalSymbol() throws {
        let listing = try SecretReply.inventory(from: SecretLocalVectors.bytes(SecretLocalVectors.pack()["list"]))
        let details = SecretPresentation.useDetails(listing.secrets[0].scope)
        #expect(details == [.program("For sudo as admin"), .program("For sudo as root")])
        #expect(details.allSatisfy { $0.systemImage == "terminal" })
    }
}

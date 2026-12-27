import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso

enum SecretBasicVectors {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-basic-auth-vectors-v1")
    static func pack() throws -> [String: Any] {
        try SecretStatementReader.object(Data(contentsOf: folder.appendingPathComponent("vectors.json")))
    }
    static func object(_ value: Any?) throws -> [String: Any] { try #require(value as? [String: Any]) }
    static func bytes(_ value: Any?) throws -> Data {
        let record = try object(value)
        let bytes = try #require((record["b64url"] as? String).flatMap(Base64URL.decode))
        #expect(HexEncoding.encode(Data(SHA256.hash(data: bytes))) == record["sha256"] as? String)
        let file = try #require(record["file"] as? String)
        #expect(bytes == (try Data(contentsOf: folder.appendingPathComponent(file))))
        if let json = record["json"] as? [String: Any] { #expect(try SecretLocalVectors.canonical(json) == bytes) }
        return bytes
    }
    static func cases() throws -> [[String: Any]] { try #require(pack()["cases"] as? [[String: Any]]) }
    static func listing() throws -> Data {
        let statement = try SecretUseStatement(bytes: bytes(cases()[0]["statement"]))
        return try SecretLocalVectors.canonical(["secrets": [[
            "name": statement.secret.name, "kind": statement.secret.kind, "incarnation": statement.secret.incarnation,
            "state": "active", "host": "x.test", "path_prefix": "/repos/a", "location": "authorization_basic:git",
            "grants": [["grant_id": "01HF7YAT000000000000000001", "scope": ["owner": "reserved:prefrontal", "kind": "head", "ref": "H"],
                        "coverage": "scope", "duration": "hour", "expires_at_ms": Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000,
                        "agent_id": "agent-A"]],
        ]]])
    }
}

struct SecretBasicAuthTests {
    @Test func producerPackIsPinnedByteForByte() throws {
        for (file, digest) in [("vectors.json", "f126a8ccfee6756872eee829032aac6c94f4f17cea8fe3d1b984f1aa60917be7"),
                               ("README.md", "74bdde295fd35ce20cc6aac6675e06a35d10559ce6a7ffd925318dfab632ecc6"),
                               ("SHA256SUMS", "940e1876a2b17d01b7dd89fa07fdeb0aa3cc69d3c656c7c5f41487a842cd1106")] {
            let bytes = try Data(contentsOf: SecretBasicVectors.folder.appendingPathComponent(file))
            #expect(HexEncoding.encode(Data(SHA256.hash(data: bytes))) == digest)
        }
        let manifest = try String(contentsOf: SecretBasicVectors.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = manifest.split(separator: "\n")
        #expect(lines.count == 41)
        for line in lines {
            let fields = line.split(separator: " ")
            let bytes = try Data(contentsOf: SecretBasicVectors.folder.appendingPathComponent(String(fields[1])))
            #expect(HexEncoding.encode(Data(SHA256.hash(data: bytes))) == fields[0])
        }
    }

    @Test func namedAndNamelessApprovalsSignTheRecordedEnvelope() throws {
        let cases = try SecretBasicVectors.cases()
        #expect(cases.compactMap { $0["case"] as? String } == ["named", "nameless"])
        let pack = try SecretBasicVectors.pack()
        let publicKey = try SecretBasicVectors.bytes(pack["approval_public"])
        let fingerprint = Hex.lowercase(Data(SHA256.hash(data: publicKey)))
        for sample in cases {
            let request = try SecretStatementReader.object(SecretBasicVectors.bytes(sample["request"]))
            #expect((request["name"] == nil) == (sample["case"] as? String == "nameless"))
            let original = try SecretBasicVectors.bytes(sample["statement"])
            let reply = try SecretReply.deleteRequest(from: SecretBasicVectors.bytes(sample["approval_required"]))
            #expect(reply.statement == original)
            let wire = try SecretUseSamples.recordObject(items: [(reply.requestID, reply.statement)])
            let card = try SignedCard(JSONSerialization.data(withJSONObject: wire),
                place: .init(thisComputer: nil, thisVault: SecretFakeVault.memberID, fonsos: .judgedByApp))
            guard case let .secretUse(use)? = card.contents.facts,
                  case let .secret(name, _, .key(rules, location))? = use.requests.first?.says?.wants else {
                Issue.record("The approval did not read the recorded Basic Auth destination")
                return
            }
            #expect(name == "git" && rules.map(\.text) == ["x.test/repos/a"] && location == "authorization_basic:git")
            let choice = try #require(card.contents.choices.first { $0.lasts == .hourFromNow })
            func yes(_ now: Int64) -> SignedCard.Yes {
                .init(choice: choice.id, nowMs: now, clock: .computer, key: fingerprint, pairing: SecretSessionFixture.phoneFingerprint)
            }
            let prepared = try card.prepare(yes(1_700_000_000_000))
            #expect(prepared.isForTheVault)
            #expect(prepared.bytes == (try SecretBasicVectors.bytes(sample["envelope"])))
            let signature = try SecretBasicVectors.bytes(sample["signature_der"])
            guard case let .toTheVault(calls) = try prepared.answer(signature: signature, publicKey: publicKey, clientFeatures: []) else {
                Issue.record("The vault must hear the recorded approval first")
                return
            }
            #expect(calls.call == .secretApprove && calls.requests == [reply.requestID])
            #expect(throws: SignedKit.Refusal.self) { try card.prepare(yes(reply.expiresAtMillis)) }
        }
    }

    @MainActor @Test func grammarSamplesUseTheSameStrictReaderAndFormValidation() throws {
        let samples = try #require(SecretBasicVectors.pack()["grammar"] as? [[String: Any]])
        #expect(samples.count == 4)
        for sample in samples {
            let request = try SecretStatementReader.object(SecretBasicVectors.bytes(sample["request"]))
            let wire = try #require(request["location"] as? String)
            let validation = try SecretStatementReader.object(SecretBasicVectors.bytes(sample["validation"]))
            let fault: SecretFault = switch sample["case"] as? String {
            case "empty": .basicUserEmpty
            case "129-bytes": .basicUserTooLong
            default: .basicUserMalformed
            }
            #expect(validation["code"] as? String == (fault == .basicUserTooLong ? "limit_exceeded" : "invalid_params"))
            #expect(throws: fault) { try SecretLocation(wire: wire) }
            let model = SecretEntryModel(session: SecretSessionFixture().session(), computerName: "Studio")
            model.name = "git"; model.host = "x.test"; model.pathPrefix = "/repos/a"; model.apiKey = "token"
            model.locationChoice = .basic; model.locationValue = String(wire.dropFirst("authorization_basic:".count))
            #expect(model.validate() == nil)
            #expect(model.errors[.location] == fault.sentence)
        }
        for user in ["a", "AZaz09._@+-", String(repeating: "a", count: 128)] {
            #expect(try SecretLocation(wire: "authorization_basic:\(user)").wire == "authorization_basic:\(user)")
        }
        for user in ["a b", "a\nb", "a\u{202e}b", "a/b", "a:b"] {
            #expect(throws: SecretFault.basicUserMalformed) { try SecretLocation.authorizationBasic(user).validate() }
        }
    }
}

extension SecretBasicAuthTests {
    @Test func binaryProducerDepositUsesAuthHPKEAndExactDataFraming() throws {
        let deposit = try SecretBasicVectors.object(SecretBasicVectors.pack()["deposit"])
        let request = try SecretStatementReader.object(SecretBasicVectors.bytes(deposit["request"]))
        let scope = SecretScope.apiKey(host: "x.test", pathPrefix: "/repos/a", location: .authorizationBasic("git"))
        let aad = SecretFraming.depositAAD(depositID: "01HF7YAT000000000000000001", memberID: SecretFakeVault.memberID, name: "git", scope: scope)
        #expect(aad == (try SecretBasicVectors.bytes(deposit["aad"])))
        let token = Data([0, 255, 58, 10, 116, 111, 107, 101, 110])
        let plaintext = SecretFraming.fields([Data(SecretModule.depositPlaintextTag.utf8), token])
        #expect(plaintext == (try SecretBasicVectors.bytes(deposit["plaintext"])))
        #expect(SecretFraming.fields([Data("ck-secret-sealed-body/v1".utf8), Data("agent_api_key".utf8)] + scope.aadFields + [token])
                == (try SecretBasicVectors.bytes(deposit["sealed_body"])))
        let recipient = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 9, count: 32))
        let sender = try SecretDepositKey(privateKeyRawRepresentation: Data(repeating: 3, count: 32))
        #expect(recipient.publicKey.rawRepresentation == (try SecretBasicVectors.bytes(deposit["recipient_public"])))
        #expect(sender.publicKeyRawRepresentation == (try SecretBasicVectors.bytes(deposit["phone_deposit_public"])))
        let enc = try #require((request["enc_b64url"] as? String).flatMap(Base64URL.decode))
        let ciphertext = try #require((request["ciphertext_b64url"] as? String).flatMap(Base64URL.decode))
        #expect(enc == (try SecretBasicVectors.bytes(deposit["enc"])))
        #expect(ciphertext == (try SecretBasicVectors.bytes(deposit["ciphertext"])))
        #expect(try SecretSealedBox.open(ciphertext, aad: aad, encapsulatedKey: enc, recipient: recipient,
            sender: sender.publicKeyRawRepresentation, info: SecretModule.depositInfo) == plaintext)
        let changedScope = SecretScope.apiKey(host: "x.test", pathPrefix: "/repos/a", location: .authorizationBasic("other"))
        let wrongAAD = SecretFraming.depositAAD(depositID: "01HF7YAT000000000000000001", memberID: SecretFakeVault.memberID, name: "git", scope: changedScope)
        #expect(throws: SecretSealedBox.Fault.self) {
            try SecretSealedBox.open(ciphertext, aad: wrongAAD, encapsulatedKey: enc, recipient: recipient,
                sender: sender.publicKeyRawRepresentation, info: SecretModule.depositInfo)
        }
        #expect(try SecretReply.depositStatus(from: SecretBasicVectors.bytes(deposit["reply"])).stored)
        let target = try SecretDepositTarget(.init(memberID: SecretFakeVault.memberID,
            keys: [.init(state: "current", keyID: "0000000000000001", publicKey: recipient.publicKey.rawRepresentation)]))
        let prepared = try SecretDeposit.prepare(depositID: "01HF7YAT000000000000000001", target: target,
            name: "git", host: "x.test", pathPrefix: "/repos/a", location: .authorizationBasic("git"), key: "phone-token", sender: sender)
        #expect(prepared.aad == aad)
        for field in ["deposit_id", "member_id", "name", "kind", "host", "path_prefix", "location"] {
            #expect(prepared.request[field] == request[field] as? String)
        }
        let opened = try SecretSealedBox.open(#require(prepared.request["ciphertext_b64url"].flatMap(Base64URL.decode)), aad: aad,
            encapsulatedKey: #require(prepared.request["enc_b64url"].flatMap(Base64URL.decode)), recipient: recipient,
            sender: sender.publicKeyRawRepresentation, info: SecretModule.depositInfo)
        #expect(SecretFraming.decodeDepositPlaintext(kind: "agent_api_key", bytes: opened) == .apiKey("phone-token"))
    }

    @MainActor @Test func refusalSamplesAndFormUsePlainDisabledCopy() async throws {
        let pack = try SecretBasicVectors.pack()
        for (field, code) in [("not_found", "not_found"), ("ambiguous", "ambiguous")] {
            let sample = try SecretBasicVectors.object(pack[field])
            _ = try SecretStatementReader.object(SecretBasicVectors.bytes(sample["request"]))
            let refusal = try #require(SecretRefusal(reply: SecretBasicVectors.bytes(sample["reply"])))
            #expect(refusal.code == code && refusal.codeClass == .permanent && !refusal.isRetryable)
        }
        let off = try SecretBasicVectors.object(pack["setting_off"])
        for operation in ["deposit", "put"] {
            let request = try SecretStatementReader.object(SecretBasicVectors.bytes(off["\(operation)_request"]))
            #expect(try SecretLocation(wire: #require(request["location"] as? String)) == .authorizationBasic("git"))
            let refusal = try #require(SecretRefusal(reply: SecretBasicVectors.bytes(off["\(operation)_reply"])))
            #expect(refusal.known == .secretBasicAuthDisabled && refusal.codeClass == .permanent && !refusal.isRetryable)
            #expect(refusal.sentence == "Unnamed computer doesn't accept sign-in tokens yet.")
        }
        let fixture = SecretSessionFixture()
        let model = SecretEntryModel(session: fixture.session(), computerName: "Studio")
        model.name = "git"; model.host = "x.test"; model.pathPrefix = "/repos/a"; model.apiKey = "phone-token"
        model.locationChoice = .basic; model.locationValue = "git"
        #expect(model.validate()?.scope == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: .authorizationBasic("git")))
        await fixture.vault.script(.secretDeposit, .body(String(decoding: try SecretBasicVectors.bytes(off["deposit_reply"]), as: UTF8.self)))
        #expect(!(await model.store()))
        guard case let .failed(line, canRetry) = model.phase else { Issue.record("Disabled deposit must show a refusal"); return }
        #expect(line.text.hasPrefix("Studio doesn't accept sign-in tokens yet.") && !canRetry)
        let calls = await fixture.vault.calls(.secretDeposit)
        #expect(calls.count == 1 && calls.first?.params["location"] == "authorization_basic:git")
        #expect(model.apiKey.isEmpty && model.pending == nil)
    }

    @MainActor @Test func listingRowsAndGrantLinesNameTheSameWholeScope() async throws {
        let bytes = try SecretBasicVectors.listing()
        let entry = try #require(SecretReply.list(from: bytes).first)
        let line = "Sign in as git on x.test/repos/a"
        #expect(SecretPresentation.useLines(entry) == [line])
        #expect(SecretPresentation.useDetails(entry.scope) == [.destination(line, explanation: nil)])
        let grant = try #require(entry.grants.first)
        let row = SecretGrantRow(grant: grant, agent: nil, isRevoking: false, revoke: {},
            scopeLines: SecretPresentation.basicSignInLines(entry.scope))
        #expect(row.scopeLines == [line])
        let fixture = SecretSessionFixture()
        await fixture.vault.always(.secretList, .body(String(decoding: bytes, as: UTF8.self)))
        let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"))
        await model.reload()
        #expect(model.entries == [entry])
        await fixture.vault.script(.secretRevokeGrant, .body(#"{"outcome":"revoked"}"#))
        await model.revoke(grant, on: model.session)
        #expect(await fixture.vault.calls(.secretRevokeGrant).first?.params["grant_id"] == grant.grantID)
    }
}

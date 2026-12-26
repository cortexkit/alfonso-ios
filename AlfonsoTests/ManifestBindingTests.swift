import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum ManifestBindingSamples {
    static let digest = "8c070db5272be78e6682714a53628453e5bf7fda5a43431d4e73b4d663218433"
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/manifest-binding-vectors-v1")
    static let now: Int64 = 1_794_355_300_123
    static let fingerprint = "11111111111111111111111111111111"

    static func data() throws -> Data { try Data(contentsOf: folder.appendingPathComponent("manifest-binding-v1.json")) }

    static func all() throws -> [String: [String: Any]] {
        let root = try #require(try JSONSerialization.jsonObject(with: data()) as? [String: Any])
        return try #require(root["samples"] as? [String: [String: Any]])
    }

    static func sample(_ name: String) throws -> [String: Any] { try #require(try all()[name]) }
    static func string(_ object: [String: Any], _ field: String) throws -> String { try #require(object[field] as? String) }
    static func bytes(_ object: [String: Any], _ field: String) throws -> Data { try #require(Base64URL.decode(string(object, field))) }

    static func statementBytes() throws -> Data { try bytes(sample("statement"), "statement_b64url") }
    static func statement() throws -> ManifestBindingStatement { try ManifestBindingStatement(bytes: statementBytes(), nowMillis: now) }

    static func edited(_ edit: (inout [String: Any]) -> Void) throws -> Data {
        var root = try #require(try sample("statement")["statement"] as? [String: Any])
        edit(&root)
        return try #require(SecretCanonicalJSON.encode(root))
    }

    static func body(_ name: String) throws -> Data {
        try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: sample(name)), method: FedOperation.manifestApprove.rawValue)
    }

    static func keys(maker: SoftwareApprovalKeyMaker = SoftwareApprovalKeyMaker(seed: Data(repeating: 7, count: 32))) throws -> SecretPhoneKeys {
        try SecretPhoneKeyStore(keychain: InMemorySecretKeychain(), maker: maker).loadOrCreate()
    }

    static func signed() async throws -> ManifestBindingApproval.Signed {
        try await ManifestBindingApproval(keys: keys(), deviceFingerprint: fingerprint, clock: { now }).allow(statement())
    }
}

@Suite @MainActor struct ManifestBindingTests {
    typealias F = ManifestBindingSamples

    @Test func theHeldSampleAndChecksumInventoryArePinned() throws {
        let data = try F.data()
        #expect(Hex.lowercase(Data(SHA256.hash(data: data))) == F.digest)
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["format"] as? String == "manifest-binding-v1")
        #expect(try F.all().count == 45)
        let sums = try String(contentsOf: F.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        #expect(sums.split(separator: "\n").contains(Substring(F.digest + "  manifest-binding-v1.json")))
    }

    @Test func theStatementExposesOnlyItsOwnDecodedFieldsAndExactHash() throws {
        let statement = try F.statement()
        #expect(statement.proposalID == "01HF7YAT000000000000000001")
        #expect(statement.agentID == "agent_4444444444444444")
        #expect(statement.appSlug == "plex-alfonso")
        #expect(statement.repo == "Octo-Owner/New-Repo")
        #expect(statement.manifestVersion == 29)
        #expect(statement.priorVersion == 28)
        #expect(statement.manifestSHA256 == "94cf894e17462cec09c737b042e3f2c42dbdd95ffdcae107b7b00bc7d9e6c8f3")
        #expect(statement.priorSHA256 == "91244891c498b3e51997604e9edf30f75b6bf10edfd2021c5fefeef518384bb5")
        #expect(statement.installationPermissions == ["contents": .read, "issues": .write, "metadata": .read, "pull_requests": .write])
        #expect(statement.expiresAtMillis == 1_794_441_700_123)
        #expect(statement.statementSHA256 == (try F.string(F.sample("statement"), "statement_sha256")))
        #expect(try F.statementBytes() == Data(F.string(F.sample("statement"), "statement_utf8").utf8))
    }

    @Test(arguments: ["v", "proposal_id", "agent_id", "app_slug", "repo", "installation_permissions",
                      "manifest_version", "manifest_sha256", "prior_version", "prior_sha256", "expires_at_ms"])
    func everyRequiredMemberIsRequired(field: String) throws {
        let bytes = try F.edited { $0.removeValue(forKey: field) }
        #expect(throws: ManifestBindingFault.missing(field)) { try ManifestBindingStatement(bytes: bytes, nowMillis: F.now) }
    }

    @Test(arguments: ["v", "proposal_id", "agent_id", "app_slug", "repo", "installation_permissions",
                      "manifest_version", "manifest_sha256", "prior_version", "prior_sha256", "expires_at_ms"])
    func everyMemberHasItsRequiredType(field: String) throws {
        let bytes = try F.edited { $0[field] = NSNull() }
        #expect(throws: ManifestBindingFault.invalid(field)) { try ManifestBindingStatement(bytes: bytes, nowMillis: F.now) }
    }

    @Test func nonObjectsAreRefused() {
        for text in ["[]", "null", "true", "{", "42", "\"statement\""] {
            #expect(throws: ManifestBindingFault.notAnObject) { try ManifestBindingStatement(bytes: Data(text.utf8), nowMillis: F.now) }
        }
    }

    @Test func anUnknownVersionIsRefused() throws {
        let bytes = try F.edited { $0["v"] = "ck-manifest-binding-statement/v2" }
        #expect(throws: ManifestBindingFault.invalid("v")) { try ManifestBindingStatement(bytes: bytes, nowMillis: F.now) }
    }

    @Test func extraMembersAreRefused() throws {
        let bytes = try F.edited { $0["display_name"] = "Friendly" }
        #expect(throws: ManifestBindingFault.unexpectedMember) { try ManifestBindingStatement(bytes: bytes, nowMillis: F.now) }
    }

    @Test(arguments: [
        ("proposal_id", "not-a-ulid"), ("agent_id", "agent:name"), ("agent_id", ""),
        ("agent_id", String(repeating: "a", count: 129)), ("app_slug", "Uppercase"),
        ("app_slug", String(repeating: "a", count: 101)), ("repo", "owner/../repo"),
        ("repo", "./repo"), ("repo", "owner/.."), ("repo", "owner/"),
        ("repo", String(repeating: "a", count: 101) + "/repo"),
        ("manifest_sha256", String(repeating: "A", count: 64)), ("prior_sha256", "abcd"),
    ])
    func invalidIdentifiersAndDigestsAreRefused(field: String, value: String) throws {
        let bytes = try F.edited { $0[field] = value }
        #expect(throws: ManifestBindingFault.invalid(field)) { try ManifestBindingStatement(bytes: bytes, nowMillis: F.now) }
    }

    @Test(arguments: ["manifest_version", "prior_version", "expires_at_ms"])
    func numbersCannotBeBooleansFractionsZeroNegativeOrUnsafe(field: String) throws {
        for value: Any in [true, 0, -1, 9_007_199_254_740_992 as Int64, 1.5, "29"] {
            var root = try #require(try F.sample("statement")["statement"] as? [String: Any])
            root[field] = value
            let bytes = try JSONSerialization.data(withJSONObject: root)
            #expect(throws: ManifestBindingFault.invalid(field)) { try ManifestBindingStatement(bytes: bytes, nowMillis: F.now) }
        }
    }

    @Test func theNewVersionMustFollowThePriorVersion() throws {
        let bytes = try F.edited { $0["manifest_version"] = 30 }
        #expect(throws: ManifestBindingFault.invalid("manifest_version")) { try ManifestBindingStatement(bytes: bytes, nowMillis: F.now) }
    }

    @Test func permissionsMustBeAReadableMapOfKnownAccessLevels() throws {
        for value: Any in [[], ["contents": 1], ["contents": "execute"], ["": "read"], ["line\nfeed": "read"]] {
            let bytes = try F.edited { $0["installation_permissions"] = value }
            #expect(throws: ManifestBindingFault.invalid("installation_permissions")) { try ManifestBindingStatement(bytes: bytes, nowMillis: F.now) }
        }
        let admin = try F.edited { $0["installation_permissions"] = ["administration": "admin"] }
        #expect(try ManifestBindingStatement(bytes: admin, nowMillis: F.now).installationPermissions == ["administration": .admin])
    }

    @Test func expiryIsExclusiveIncludingAtTheBoundary() throws {
        let bytes = try F.statementBytes()
        let expiry = try F.statement().expiresAtMillis
        _ = try ManifestBindingStatement(bytes: bytes, nowMillis: expiry - 1)
        for now in [expiry, expiry + 1] {
            #expect(throws: ManifestBindingFault.expired) { try ManifestBindingStatement(bytes: bytes, nowMillis: now) }
        }
    }

    @Test(arguments: ["whitespace", "escaped", "duplicate", "nestedDuplicate", "duplicateDifferent"])
    func nonCanonicalBytesAreRefusedForThatReason(variant: String) throws {
        var text = String(decoding: try F.statementBytes(), as: UTF8.self)
        switch variant {
        case "whitespace": text = " " + text
        case "escaped": text = text.replacingOccurrences(of: "Octo-Owner", with: "\\u004fcto-Owner")
        case "duplicate": text = text.replacingOccurrences(of: #""repo":"Octo-Owner/New-Repo""#, with: #""repo":"Octo-Owner/New-Repo","repo":"Octo-Owner/New-Repo""#)
        case "nestedDuplicate": text = text.replacingOccurrences(of: #""contents":"read""#, with: #""contents":"read","contents":"write""#)
        default: text = text.replacingOccurrences(of: #""repo":"Octo-Owner/New-Repo""#, with: #""repo":"Other/Repo","repo":"Octo-Owner/New-Repo""#)
        }
        #expect(throws: ManifestBindingFault.nonCanonical) { try ManifestBindingStatement(bytes: Data(text.utf8), nowMillis: F.now) }
    }

    @Test func servedFieldsMustEachAgreeWithTheStatement() throws {
        let statement = try F.statement()
        func served(repo: String? = nil, app: String? = nil, permissions: [String: String]? = nil,
                    agent: String? = nil, expiry: Int64? = nil, hash: String? = nil) -> ManifestBindingStatement.ServedFields {
            .init(repo: repo ?? statement.repo, appSlug: app ?? statement.appSlug,
                  installationPermissions: permissions ?? statement.installationPermissions.mapValues(\.rawValue),
                  agentID: agent ?? statement.agentID, expiresAtMillis: expiry ?? statement.expiresAtMillis,
                  statementSHA256: hash ?? statement.statementSHA256)
        }
        try statement.requireMatching(served())
        for fields in [served(repo: "other/repo"), served(app: "other"), served(permissions: [:]),
                       served(agent: "other"), served(expiry: statement.expiresAtMillis + 1), served(hash: String(repeating: "0", count: 64))] {
            #expect(throws: ManifestBindingFault.servedFieldsMismatch) { try statement.requireMatching(fields) }
        }
    }
}

extension ManifestBindingTests {
    @Test func theSampleKeySignsExactlyThePublishedEnvelope() async throws {
        let sample = try F.sample("envelope")
        let seed = try #require(Hex.data(F.string(sample, "test_only_private_scalar_hex"), length: 64))
        let maker = SoftwareApprovalKeyMaker(seed: seed)
        let keys = try F.keys(maker: maker)
        let approval = ManifestBindingApproval(keys: keys, deviceFingerprint: F.fingerprint, clock: { F.now })
        let signed = try await approval.allow(F.statement())
        #expect(signed.envelope == (try F.bytes(sample, "envelope_b64url")))
        #expect(signed.envelope == Data(try F.string(sample, "envelope_utf8").utf8))
        let publicKey = try #require(Hex.data(F.string(sample, "approval_public_key_sec1_hex"), length: 130))
        #expect(try keys.approvalPublicKey() == publicKey)
        #expect(SecretSignature.isValid(signed.signature, for: signed.envelope, publicKey: publicKey))
        #expect(!SecretSignature.isValid(signed.signature, for: signed.envelope + Data([0]), publicKey: publicKey))
        #expect(maker.keysMade == 1)
        #expect(maker.signatures == 1)
        _ = try await approval.allow(F.statement())
        #expect(maker.keysMade == 1, "approval made another key instead of reusing the registered key")
        #expect(maker.signatures == 2, "each approval must enter the Face ID signing gate anew")
        #expect(ManifestBindingApproval.reason == "Let the bot work on this repository")
    }

    @Test func expiryAndMalformedFingerprintRefuseBeforeFaceID() async throws {
        let maker = SoftwareApprovalKeyMaker()
        let keys = try F.keys(maker: maker)
        let statement = try F.statement()
        let expired = ManifestBindingApproval(keys: keys, deviceFingerprint: F.fingerprint, clock: { statement.expiresAtMillis })
        await #expect(throws: ManifestBindingFault.expired) { try await expired.allow(statement) }
        let badRoute = ManifestBindingApproval(keys: keys, deviceFingerprint: "phone", clock: { F.now })
        await #expect(throws: ManifestBindingFault.invalid("envelope")) { try await badRoute.allow(statement) }
        #expect(maker.signatures == 0)
    }

    @Test func aFaceIDRefusalProducesNoSignedRequest() async throws {
        let maker = SoftwareApprovalKeyMaker()
        let keys = try F.keys(maker: maker)
        maker.signingRefusal = .authenticationRefused
        let approval = ManifestBindingApproval(keys: keys, deviceFingerprint: F.fingerprint, clock: { F.now })
        await #expect(throws: SecretFault.signingKeyUnavailable(.authenticationRefused)) { try await approval.allow(F.statement()) }
    }

    @Test func domainsStaySeparateForStatementsAndBothPublishedCrossEnvelopes() throws {
        let secret = try SecretVectors.cases()[0].statementBytes[0]
        _ = try SecretUseStatement(bytes: secret)
        #expect(throws: (any Error).self) { try ManifestBindingStatement(bytes: secret, nowMillis: F.now) }
        #expect(throws: (any Error).self) { try SecretUseStatement(bytes: F.statementBytes()) }
        for name in ["cross.secret_to_manifest", "cross.manifest_to_secret"] {
            let sample = try F.sample(name)
            let request = try #require(sample["request"] as? [String: Any])
            let params = try #require(request["params"] as? [String: Any])
            let envelope = try F.bytes(params, "envelope_b64url")
            #expect(throws: (any Error).self) { try ManifestBindingStatement(bytes: envelope, nowMillis: F.now) }
            #expect(throws: (any Error).self) { try SecretUseStatement(bytes: envelope) }
            let reply = try #require(sample["reply"] as? [String: Any])
            let body = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply),
                                                           method: F.string(request, "method"))
            #expect(ManifestBindingRefusal(body: body)?.code == "approval_invalid")
        }
    }

    @Test func theRequestRoutesToClaustrumAndHasExactlyTheSampleParams() async throws {
        let sample = try F.sample("envelope")
        let signer = ManifestSampleSigner(
            signature: try F.bytes(sample, "signature_b64url"),
            publicKey: try #require(Hex.data(F.string(sample, "approval_public_key_sec1_hex"), length: 130)))
        let keys = SecretPhoneKeys(deposit: try F.keys().deposit, approval: signer)
        let signed = try await ManifestBindingApproval(keys: keys, deviceFingerprint: F.fingerprint, clock: { F.now }).allow(F.statement())
        let method = FedOperation.manifestApprove.rawValue
        #expect(method == "manifest.approve")
        #expect(FedManagementClient.moduleOverrides[method] == "claustrum")
        #expect(FedManagementClient.verbatimReplyOperations.contains(method))
        #expect(FedManagementClient.identityFreeOperations.contains(method))
        let sent = try FedManagementClient.wireParams(signed.params, harness: "ambient-harness", sessionID: "ambient-session",
                                                       callerDirectory: "/ambient", method: method).jsonData()
        let params = try #require(try F.sample("approve.request")["params"] as? [String: String])
        // The producer fixes both strings; the transport must add no identity.
        let expected = Data("{\"envelope_b64url\":\"\(try #require(params["envelope_b64url"]))\",\"signature_b64url\":\"\(try #require(params["signature_b64url"]))\"}".utf8)
        #expect(sent == expected)
        let vault = SecretFakeVault()
        await vault.script(.manifestApprove, .body(String(decoding: try F.body("approve.reply"), as: UTF8.self)))
        let result = try await vault.approveManifestBinding(signed)
        #expect(result.proposalID == (try F.statement().proposalID))
        #expect(result.version == 29)
        #expect(result.manifestSHA256 == (try F.statement().manifestSHA256))
        #expect(await vault.calls(.manifestApprove).count == 1)
    }

    @Test func approveAndResendRepliesUseTheProductionDecoder() throws {
        let first = try ManifestBindingResult(body: F.body("approve.reply"))
        let resend = try ManifestBindingResult(body: F.body("approve.resend"))
        #expect(first == resend)
        #expect(first.proposalID == (try F.statement().proposalID))
        #expect(first.version == 29)
        #expect(first.manifestSHA256 == (try F.statement().manifestSHA256))
    }
}

/// The vault's published signature pins the request's two encoded strings. The
/// independent software-key test exercises real signing above.
private struct ManifestSampleSigner: SecretApprovalSigner {
    let signature: Data
    let publicKey: Data
    func publicKeyX963() throws(SecretFault) -> Data { publicKey }
    func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data { signature }
}

extension ManifestBindingTests {
    @Test func everyPublishedRefusalUsesFixedCopyWithNoRawCodes() throws {
        let refusals = try F.all().filter { $0.key.hasPrefix("refusal.") }
        #expect(refusals.count == 29)
        var codes: Set<String> = []
        for (name, sample) in refusals {
            let refusal: ManifestBindingRefusal
            do {
                let body = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: sample), method: FedOperation.manifestApprove.rawValue)
                refusal = try #require(ManifestBindingRefusal(body: body), "\(name) wasn't read")
            } catch let error as ManagementCallError {
                refusal = ManifestBindingRefusal(code: try #require(error.code))
            }
            codes.insert(refusal.code)
            let sentence = refusal.sentence(computerName: "home-one")
            #expect(!sentence.contains("_") && !sentence.contains("(\(refusal.code))"))
            #expect(!sentence.contains("manifest") && !sentence.contains("proposal") && !sentence.contains("binding") && !sentence.contains("statement"))
            #expect(sentence != "home-one refused this approval.", "\(name) fell through to unknown copy")
            if name.contains("with_remedy") || name == "refusal.secret_home_elsewhere" {
                #expect(refusal.remedyMemberID == "fed-computer:33333333333333333333333333333333")
            }
        }
        #expect(codes.count == 26)
        #expect(ManifestBindingRefusal(code: "new_secret_code").sentence(computerName: "home-one") == "home-one refused this approval.")
        #expect(ManifestBindingRefusal(code: "arbitrary server text").sentence() == "The computer refused this approval.")
    }

    @Test func aLostAnswerSettlesByEffectWithoutSendingAgain() async throws {
        let vault = SecretFakeVault()
        await vault.setTracksEffects(true)
        await vault.script(.manifestApprove, .lost)
        let signed = try await F.signed()
        var lost: ManifestBindingTrackedFailure?
        do { _ = try await vault.approveManifestBinding(signed); Issue.record("lost reply was accepted") }
        catch { lost = error }
        let failure = try #require(lost)
        let effect = try #require(failure.effect)
        #expect(failure.refusal == nil)
        #expect(!failure.provedNotSent)
        await vault.settle(effect, .body(String(decoding: try F.body("approve.resend"), as: UTF8.self)))
        let settled = await vault.settledManifestBindingApproval(effect: effect, timeout: .seconds(1))
        #expect(settled == .approved(try ManifestBindingResult(body: F.body("approve.reply"))))
        #expect(await vault.settledLookups == [effect])
        #expect(await vault.calls(.manifestApprove).count == 1)
        #expect(await vault.calls.count == 1, "settlement must read the transport store, not query a vault")
    }

    @Test func settledRefusalsNotSentAndUnknownStayDistinct() async throws {
        let vault = SecretFakeVault()
        let effect = "fedeffect1:1:test"
        for name in try F.all().keys.filter({ $0.hasPrefix("refusal.") && $0 != "refusal.invalid_params" }) {
            let body = try F.body(name)
            await vault.settle(effect, .body(String(decoding: body, as: UTF8.self)))
            #expect(await vault.settledManifestBindingApproval(effect: effect, timeout: .seconds(1)) == .refused(try #require(ManifestBindingRefusal(body: body))))
        }
        await vault.settle(effect, .moduleError("invalid_params"))
        #expect(await vault.settledManifestBindingApproval(effect: effect, timeout: .seconds(1)) == .refused(.init(code: "invalid_params")))
        await vault.settle(effect, .notSent)
        #expect(await vault.settledManifestBindingApproval(effect: effect, timeout: .seconds(1)) == .notSent)
        let unknowns: [SecretFakeVault.Settled] = [.indeterminate, .lookupFailed(.unknownEffect), .lookupFailed(.resultNotRetained),
                                                  .lookupFailed(.storeClosed), .lookupFailed(.timedOut), .body("{}")]
        for outcome in unknowns {
            await vault.settle(effect, outcome)
            #expect(await vault.settledManifestBindingApproval(effect: effect, timeout: .seconds(1)) == .unknown)
        }
        #expect(await vault.calls.isEmpty)
    }

    @Test func directRefusalsAndUnreadableRepliesKeepTheEffect() async throws {
        let vault = SecretFakeVault()
        await vault.setTracksEffects(true)
        await vault.script(.manifestApprove, .body(String(decoding: try F.body("refusal.expired"), as: UTF8.self)), .body("{}"), .errorFrame("invalid_params"))
        let signed = try await F.signed()
        for index in 1...3 {
            do { _ = try await vault.approveManifestBinding(signed); Issue.record("failed approval was accepted") }
            catch {
                #expect(error.effect == "fedeffect1:\(index):test")
                #expect(error.refusal?.code == (index == 1 ? "expired" : index == 3 ? "invalid_params" : nil))
            }
        }
        #expect(await vault.calls(.manifestApprove).count == 3)
    }
}

extension ManifestBindingTests {
}

extension ManifestBindingTests {
    @Test func servedPermissionsCannotChangeTheSpellingOfAKey() throws {
        let bytes = try F.edited { $0["installation_permissions"] = ["pull_requests": "read"] }
        let statement = try ManifestBindingStatement(bytes: bytes, nowMillis: F.now)
        let served = ManifestBindingStatement.ServedFields(
            repo: statement.repo, appSlug: statement.appSlug, installationPermissions: ["Pull_requests": "read"],
            agentID: statement.agentID, expiresAtMillis: statement.expiresAtMillis, statementSHA256: statement.statementSHA256)
        #expect(throws: ManifestBindingFault.servedFieldsMismatch) { try statement.requireMatching(served) }
    }
}

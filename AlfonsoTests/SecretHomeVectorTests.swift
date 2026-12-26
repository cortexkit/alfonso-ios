import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The vault's own `secret.home` samples, replayed through the decode path a
/// live call takes.
///
/// Copied byte for byte from claustrum at tag `secret-home-vectors-v1` (commit
/// `01f458f7c9cf`), `crates/credentials-module/tests/vectors/secret-home-v1.json`.
/// Each case's bytes go through `FedManagementClient.decodeReply`, which is what
/// turns a live reply into the body a vault call reads, and then through the
/// same reading `ManagementClient.secretHome()` and `secretCall` do. Nothing
/// here builds a reply by hand: if the vault's bytes change, these fail rather
/// than passing against a shape this app made up.
@MainActor
@Suite struct SecretHomeVectorTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-home-vectors-v1")
    static let fileName = "secret-home-v1.json"

    /// The vault's pinned file: its SHA-256, as the tag's file is.
    static let fileSHA256 = "4853181ddddb6374c6b58dae803f993bc80e8b17f5551b777cd1efd6867de576"

    // MARK: Reading the sample

    struct Case: Sendable {
        let name: String
        let method: String
        /// The reply exactly as the vault wrote it, `reply_b64url` decoded.
        let replyBytes: Data
        let replySHA256: String
    }

    static func fileData() throws -> Data {
        let url = folder.appendingPathComponent(fileName)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        // The sample supplies the bytes this test runs on, so when the file is
        // missing there is nothing to check and the case must fail rather than
        // quietly verify nothing.
        try #require(attributes[.size] as? Int ?? 0 > 0, "the pinned sample is missing at \(url.path)")
        return try Data(contentsOf: url)
    }

    static func fileObject() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: fileData()) as? [String: Any])
    }

    static func cases() throws -> [Case] {
        let root = try fileObject()
        let vectors = try #require(root["cases"] as? [[String: Any]])
        return try vectors.map { vector in
            let request = try #require(vector["request"] as? [String: Any])
            return Case(
                name: try #require(vector["case"] as? String),
                method: try #require(request["method"] as? String),
                replyBytes: try base64URL(#require(vector["reply_b64url"] as? String)),
                replySHA256: try #require(vector["reply_sha256"] as? String))
        }
    }

    static func caseNamed(_ name: String) throws -> Case {
        let found = try cases().first { $0.name == name }
        return try #require(found, "the sample has no case \(name)")
    }

    /// The pairing's ids, as the sample names them.
    static func memberIDs() throws -> (self_: String, home: String) {
        let ids = try #require(try fileObject()["member_ids"] as? [String: String])
        return (try #require(ids["self"]), try #require(ids["home"]))
    }

    static func base64URL(_ text: String) throws -> Data {
        try #require(Base64URL.decode(text), "not strict unpadded base64url: \(text.prefix(16))…")
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The body the app's live decode returns for `reply`: the transport's
    /// envelope unwrapped exactly as `FedManagementClient` unwraps it.
    static func decodedBody(_ testCase: Case) throws -> Data {
        try FedManagementClient.decodeReply(body: testCase.replyBytes, method: testCase.method)
    }

    /// What the vault call reads out of `reply`, refusals included: the same
    /// two steps `ManagementClient.secretCall` and `secretHome()` take.
    static func outcome(_ testCase: Case) throws -> SecretCallOutcome<SecretHomeAnswer> {
        let body = try decodedBody(testCase)
        if let refusal = SecretRefusal(reply: body) { return .refused(refusal) }
        return .success(try SecretReply.home(from: body))
    }

    // MARK: The file

    @Test func theSampleIsTheVaultsPinnedFile() throws {
        let data = try Self.fileData()
        #expect(Self.sha256(data) == Self.fileSHA256,
                "the sample's SHA-256 is \(Self.sha256(data)), not the vault's pinned one")
        let root = try Self.fileObject()
        #expect(root["v"] as? String == "ck-secret-home-vectors/v1")
    }

    /// Every case's bytes are their own recorded SHA-256, so the file can't
    /// carry a reply that disagrees with its own pin.
    @Test func everyCaseCarriesTheBytesItsHashPins() throws {
        let cases = try Self.cases()
        #expect(cases.count == 6, "the sample carries \(cases.count) cases")
        for testCase in cases {
            #expect(Self.sha256(testCase.replyBytes) == testCase.replySHA256, "\(testCase.name): bytes moved")
        }
    }

    // MARK: The six cases, through the decode path

    /// `{home: true, home_member_id: null}`: a computer with no home setting is
    /// the home. Its own id is the one its vault goes by.
    @Test func aComputerWithNoSettingIsTheHome() throws {
        let testCase = try Self.caseNamed("home.unset.single")
        guard case let .success(answer) = try Self.outcome(testCase) else {
            Issue.record("the reply was read as a refusal")
            return
        }
        #expect(answer.isHome)
        #expect(answer.namedMemberID == nil)
        #expect(answer.memberID(of: "fed-computer:\(String(repeating: "3", count: 32))")
            == "fed-computer:\(String(repeating: "3", count: 32))")
    }

    /// `{home: true, home_member_id: <its own id>}`.
    @Test func aHomeWhoseSettingNamesItselfReadsItsOwnID() throws {
        let testCase = try Self.caseNamed("home.self.named")
        guard case let .success(answer) = try Self.outcome(testCase) else {
            Issue.record("the reply was read as a refusal")
            return
        }
        #expect(answer.isHome)
        #expect(answer.namedMemberID == (try Self.memberIDs()).self_)
    }

    /// `{home: false, home_member_id: <the home's id>}`: another computer keeps
    /// the secrets, and this one says which.
    @Test func aRemoteComputerNamesTheHome() throws {
        let testCase = try Self.caseNamed("home.remote.named")
        guard case let .success(answer) = try Self.outcome(testCase) else {
            Issue.record("the reply was read as a refusal")
            return
        }
        #expect(!answer.isHome)
        #expect(answer.namedMemberID == (try Self.memberIDs()).home)
        // A computer that isn't the home and names another one never gives its
        // own id as the home's.
        #expect(answer.memberID(of: (try Self.memberIDs()).self_) == (try Self.memberIDs()).home)
    }

    /// A secret call refused on a computer that isn't the home: `permanent`,
    /// and it names the home.
    @Test func aSecretCallElsewhereIsRefusedWithTheHomeNamed() throws {
        let testCase = try Self.caseNamed("list.refused.remote")
        guard case let .refused(refusal) = try Self.outcome(testCase) else {
            Issue.record("the refusal was read as an answer")
            return
        }
        // Read as text, not as a Swift enum: the vault's code and class are
        // strings the app compares by value.
        #expect(refusal.code == "secret_home_elsewhere")
        #expect(refusal.sentClass == "permanent")
        #expect(refusal.known == .secretHomeElsewhere)
        #expect(refusal.codeClass == .permanent)
        #expect(refusal.remedyMemberID == (try Self.memberIDs()).home)
        #expect(!refusal.isRetryable)
    }

    /// `secret.home` on a home whose setting names a computer it can't place.
    @Test func anUnplaceableHomeSettingIsRefused() throws {
        let testCase = try Self.caseNamed("home.refused.unplaceable")
        guard case let .refused(refusal) = try Self.outcome(testCase) else {
            Issue.record("the refusal was read as an answer")
            return
        }
        #expect(refusal.code == "remote_setup_incomplete")
        #expect(refusal.sentClass == "permanent")
        #expect(refusal.remedyMemberID == (try Self.memberIDs()).self_)
    }

    /// The same query from a route that isn't a phone: the uniform `not_found`,
    /// which says nothing about where any secrets are.
    @Test func aQueryFromAnotherRouteIsNotFound() throws {
        let testCase = try Self.caseNamed("home.refused.not_phone_route")
        guard case let .refused(refusal) = try Self.outcome(testCase) else {
            Issue.record("the refusal was read as an answer")
            return
        }
        #expect(refusal.code == "not_found")
        #expect(refusal.sentClass == "permanent")
        #expect(refusal.remedyMemberID == nil)
    }

    /// The live path is the one the samples were checked through: the request
    /// is sent to the vault's module, without this phone's identity fields, and
    /// its reply is read as served.
    @Test func theLivePathReadsTheSamplesAsServed() async throws {
        let testCase = try Self.caseNamed("home.self.named")
        #expect(FedOperation(rawValue: testCase.method) == .secretHome)
        #expect(FedManagementClient.moduleOverrides[testCase.method] == SecretModule.moduleID)
        #expect(FedManagementClient.identityFreeOperations.contains(testCase.method))
        #expect(FedManagementClient.verbatimReplyOperations.contains(testCase.method))
        #expect(SecretRequest.home.isEmpty)
        // A computer that answers with these very bytes gives the live call the
        // answer above.
        let vault = SecretFakeVault()
        await vault.always(.secretHome, .body(String(decoding: try Self.decodedBody(testCase), as: UTF8.self)))
        let answer = try await vault.secretHome()
        #expect(answer.isHome)
        #expect(answer.namedMemberID == (try Self.memberIDs()).self_)
    }
}

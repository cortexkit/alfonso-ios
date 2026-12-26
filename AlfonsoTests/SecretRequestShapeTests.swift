import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Each operation's request carries exactly the keys the contract names, with no
/// room for an identity field and no optional key sent empty.
struct SecretRequestShapeTests {
    /// The sealed fields every deposit carries, in one place so the per-kind
    /// tests read as the difference rather than repeating six constants.
    private static let sealedKeys: Set<String> = ["enc_b64url", "ciphertext_b64url"]

    @Test func registrationCarriesOnlyTheTwoPublicKeys() throws {
        let body = SecretRequest.phoneKeysRegister(
            depositPublicKey: Data(repeating: 0x11, count: 32),
            approvalPublicKey: Data(repeating: 0x04, count: 65))
        #expect(Set(body.keys) == ["deposit_pub", "approval_pub"])
        #expect(body["deposit_pub"]?.count == 64, "an X25519 key is 64 hex characters")
        #expect(body["approval_pub"]?.count == 130, "a P-256 key is 130 hex characters")
        #expect(body["deposit_pub"] == String(repeating: "11", count: 32))
    }

    @Test func theTwoEmptyReadsAreEmptyObjects() throws {
        #expect(SecretRequest.depositKeys.isEmpty)
        #expect(SecretRequest.list.isEmpty)
    }

    @Test func anAPIKeyDepositCarriesHostPathPrefixAndLocation() throws {
        let scope = SecretScope.apiKey(
            host: "api.github.com", pathPrefix: "/repos/a", location: .header("X-Api-Key"))
        let body = try SecretRequest.depositAPIKey(
            depositID: "01HF7YAT000000000000000001",
            memberID: "fed-computer:22222222222222222222222222222222",
            name: "github",
            scope: scope,
            sealed: SealedDeposit(enc: Data(repeating: 1, count: 32), ciphertext: Data([0, 1])))
        #expect(
            Set(body.keys) == Set(
                ["deposit_id", "member_id", "name", "kind", "host", "path_prefix", "location"])
                .union(Self.sealedKeys))
        #expect(body["kind"] == "agent_api_key")
        #expect(body["path_prefix"] == "/repos/a")
        #expect(body["location"] == "header:X-Api-Key")
    }

    /// An API key without a prefix sends no `path_prefix` key at all: an absent
    /// key and an empty one are different requests to the vault.
    @Test func anAPIKeyDepositWithoutAPrefixOmitsTheKey() throws {
        let scope = SecretScope.apiKey(host: "x.test", pathPrefix: nil, location: .authorizationBearer)
        let body = try SecretRequest.depositAPIKey(
            depositID: "01HF7YAT000000000000000001",
            memberID: "fed-computer:22222222222222222222222222222222",
            name: "key",
            scope: scope,
            sealed: SealedDeposit(enc: Data(repeating: 1, count: 32), ciphertext: Data([0, 1])))
        #expect(!body.keys.contains("path_prefix"), "an absent prefix must not be sent empty")
        #expect(Set(body.keys) == Set(["deposit_id", "member_id", "name", "kind", "host", "location"])
            .union(Self.sealedKeys))
    }

    /// A site login has no `host`, `path_prefix` or `location` key at all.
    @Test func aSiteLoginDepositCarriesOnlyItsOrigin() throws {
        let body = SecretRequest.depositSiteLogin(
            depositID: "01HF7YAT000000000000000001",
            memberID: "fed-computer:22222222222222222222222222222222",
            name: "example",
            origin: "https://example.com",
            sealed: SealedDeposit(enc: Data(repeating: 1, count: 32), ciphertext: Data([0, 1])))
        #expect(
            Set(body.keys) == Set(["deposit_id", "member_id", "name", "kind", "origin"])
                .union(Self.sealedKeys))
        #expect(body["kind"] == "site_login")
        #expect(body["origin"] == "https://example.com")
    }

    @Test func anApprovalCarriesTheEnvelopeAndItsSignature() throws {
        let body = SecretRequest.approve(
            envelope: Data([1, 2, 3]), signature: Data([4, 5]), cardRef: nil)
        #expect(Set(body.keys) == ["envelope_b64url", "signature_b64url"])
        #expect(body["envelope_b64url"] == "AQID", "strict unpadded base64url")
        #expect(body["signature_b64url"] == "BAU")
    }

    @Test func anApprovalNamesItsCardWhenThereIsOne() throws {
        let body = SecretRequest.approve(
            envelope: Data([1]), signature: Data([2]), cardRef: "card-7")
        #expect(Set(body.keys) == ["envelope_b64url", "signature_b64url", "card_ref"])
        #expect(body["card_ref"] == "card-7")
    }

    /// An envelope approved with a card's records carries the list its
    /// signature is over, and nothing else.
    @Test func anApprovalInAListCarriesItsDigests() throws {
        let list = try #require(SignatureList([Data([1]), Data([2])]))
        let body = SecretRequest.approve(envelope: Data([1]), signature: Data([4, 5]), list: list)
        #expect(Set(body.keys) == ["envelope_b64url", "signature_b64url", "digests"])
        #expect(body["envelope_b64url"] as? String == "AQ")
        #expect(body["signature_b64url"] as? String == "BAU")
        #expect(body["digests"] as? [String] == list.digests)
    }

    @Test func theSignedDeleteIsTheEnvelopeWithoutACard() throws {
        let body = SecretRequest.deleteCommit(envelope: Data([1]), signature: Data([2]))
        #expect(Set(body.keys) == ["envelope_b64url", "signature_b64url"])
    }

    @Test func theNameOnlyDeleteCarriesOnlyTheName() throws {
        let body = SecretRequest.deleteRequest(name: "github")
        #expect(Set(body.keys) == ["name"])
    }

    @Test func aRevokeCarriesOnlyTheGrantID() throws {
        let body = SecretRequest.revokeGrant(grantID: "01ARZ3NDEKTSV4RRFFQ69G5FAV")
        #expect(Set(body.keys) == ["grant_id"])
    }

    /// Every one of the seven operations has the vault module as its home, is
    /// sent without identity fields, and has a body builder a test above covers.
    @Test func everyOperationRoutesToTheVaultWithoutIdentity() throws {
        let identityFields: Set<String> = ["harness", "sessionId", "session", "callerDirectory"]
        #expect(SecretModule.phoneOperations.count == 7)
        #expect(Set(SecretModule.phoneOperations.map(\.rawValue)) == Set([
            "secret.phone_keys_register", "secret.deposit_keys", "secret.deposit",
            "secret.approve", "secret.list", "secret.delete", "secret.revoke_grant",
        ]))
        for operation in SecretModule.phoneOperations {
            #expect(
                FedManagementClient.moduleOverrides[operation.rawValue] == "claustrum",
                "\(operation.rawValue) is not routed to the vault")
            #expect(
                FedManagementClient.identityFreeOperations.contains(operation.rawValue),
                "\(operation.rawValue) would go out with identity fields")
        }
        // A representative body of each shape carries none of the identity names.
        let bodies: [[String: String]] = [
            SecretRequest.phoneKeysRegister(depositPublicKey: Data(), approvalPublicKey: Data()),
            SecretRequest.depositKeys,
            SecretRequest.depositSiteLogin(
                depositID: "01HF7YAT000000000000000001",
                memberID: "fed-computer:22222222222222222222222222222222",
                name: "n", origin: "https://x.test",
                sealed: SealedDeposit(enc: Data(), ciphertext: Data())),
            SecretRequest.approve(envelope: Data(), signature: Data(), cardRef: nil),
            SecretRequest.list,
            SecretRequest.deleteCommit(envelope: Data(), signature: Data()),
            SecretRequest.deleteRequest(name: "n"),
            SecretRequest.revokeGrant(grantID: "01ARZ3NDEKTSV4RRFFQ69G5FAV"),
        ]
        for body in bodies {
            #expect(body.keys.allSatisfy { !identityFields.contains($0) })
        }
    }

    /// The body builder plus the client's routing is what actually reaches the
    /// transport: a recording client sees every key and the method name.
    @Test func aRecordingClientSeesTheExactBodies() async throws {
        let client = SecretRecordingClient()
        _ = try await client.listSecrets()
        _ = try await client.secretDepositKeys()
        _ = try await client.revokeSecretGrant(grantID: "01ARZ3NDEKTSV4RRFFQ69G5FAV")
        let calls = await client.calls
        #expect(calls.map(\.method) == ["secret.list", "secret.deposit_keys", "secret.revoke_grant"])
        #expect(calls[0].params.isEmpty)
        #expect(calls[1].params.isEmpty)
        #expect(calls[2].params.keys.sorted() == ["grant_id"])
    }
}

/// Records what each phone operation put on the wire and answers a canned body.
actor SecretRecordingClient: ManagementClient {
    struct Call: Sendable {
        let method: String
        let params: [String: String]
    }

    private(set) var calls: [Call] = []
    /// The result bodies, by method, in the transport's unwrapped `result` shape.
    var replies: [String: String] = [
        "secret.list": #"{"secrets":[]}"#,
        "secret.deposit_keys": #"{"member_id":"fed-computer:22222222222222222222222222222222","keys":[]}"#,
        "secret.revoke_grant": #"{"outcome":"revoked"}"#,
    ]

    nonisolated var computerID: String? { "computer-a" }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params.compactMapValues { $0 as? String }))
        return Data((replies[method] ?? "{}").utf8)
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        throw ManagementCallError(message: "no watches on the secrets channel")
    }
}

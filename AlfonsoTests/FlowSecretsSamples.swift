import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Cingulate's flow-install secret samples, and records built from them.
///
/// Copied byte for byte from the cingulate repository at tag
/// `consent-plain-names-v1`, folder
/// `test-vectors/flow-install-secrets-v1/`. Each file records one call: its
/// method, its params and the reply Cingulate's own handler gave. The phone's
/// are `phone-get.json` (the card `consent.get` serves a phone that declares
/// `secret-use-approval`), `allow.json` and `decline.json`; the refusal files
/// carry the filings Cingulate refuses, whose entries this app must refuse
/// too.
enum FlowSecretsSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/flow-install-secrets-v1")

    /// The digest of the folder's `SHA256SUMS`, as the producer published it.
    static let sumsSHA256 = "68fd2b79c49b6c90a6ece37c22e5a26f7c0e4d8d21744f4a64e14b08ae203aac"

    static let firstID = "01HF7YAT000000000000000001"
    static let secondID = "01HF7YAT000000000000000002"

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// One sample file's top-level object.
    static func file(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: bytes(name)) as? [String: Any])
    }

    /// One sample's `params`.
    static func params(_ name: String) throws -> [String: Any] {
        try #require(try file(name)["params"] as? [String: Any])
    }

    /// One sample's `reply`, as JSON bytes: the transport envelope the phone's
    /// reply path unwraps.
    static func replyBytes(_ name: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: try #require(try file(name)["reply"]))
    }

    /// One sample's reply `result`, as JSON text: the unwrapped body a fake
    /// computer answers with.
    static func resultText(_ name: String) throws -> String {
        let reply = try #require(try file(name)["reply"] as? [String: Any])
        let result = try #require(reply["result"])
        return String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
    }

    /// The served card, through the production reply path and decoder.
    static func phoneRecord() throws -> ElicitationRecord {
        let body = try FedManagementClient.decodeReply(
            body: replyBytes("phone-get.json"), method: FedOperation.consentGet.rawValue)
        return try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
    }

    /// The served card's `result` object, for building variants.
    static func phoneObject() throws -> [String: Any] {
        let reply = try #require(try file("phone-get.json")["reply"] as? [String: Any])
        return try #require(reply["result"] as? [String: Any])
    }

    /// The served card with its `flowInstall` body edited by `edit`.
    static func record(editingFlowInstall edit: (inout [String: Any]) throws -> Void) throws -> ElicitationRecord {
        try ElicitationRecord(wire: object(editingFlowInstall: edit))
    }

    static func object(editingFlowInstall edit: (inout [String: Any]) throws -> Void) throws -> [String: Any] {
        var object = try phoneObject()
        var body = try #require(object["flowInstall"] as? [String: Any])
        try edit(&body)
        object["flowInstall"] = body
        return object
    }

    /// The served card carrying the secrets of a filing Cingulate refused,
    /// as the phone would read them were they ever served.
    static func record(withSecretsOf filing: String) throws -> ElicitationRecord {
        let params = try params(filing)
        let filed = try #require(params["flow_install"] as? [String: Any])
        return try record { body in
            body["flow_identity"] = filed["flow_identity"]
            body["secrets"] = filed["secrets"]
        }
    }

    /// The served card's first statement as an editable object.
    static func statementObject() throws -> [String: Any] {
        let secrets = try #require((try phoneObject()["flowInstall"] as? [String: Any])?["secrets"] as? [[String: Any]])
        let encoded = try #require(secrets.first?["statement_b64url"] as? String)
        let bytes = try #require(Base64URL.decode(encoded))
        return try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    /// Canonical flow statement bytes: the served first statement with
    /// `edit` applied.
    static func statement(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = try statementObject()
        edit(&object)
        return try #require(SecretCanonicalJSON.encode(object))
    }

    /// A `secrets` list of `{request_id, statement_b64url}` entries.
    static func entries(_ items: [(String, Data)]) -> [[String: Any]] {
        items.map { ["request_id": $0.0, "statement_b64url": Base64URL.encode($0.1)] }
    }

    /// A canonical ULID for the `n`th made-up request, `01HF7YAT…` followed
    /// by `n` in two digits.
    static func requestID(_ n: Int) -> String {
        "01HF7YAT0000000000000000" + String(format: "%02d", n)
    }
}

/// Cingulate's flow-install secret samples for installs whose secrets the
/// home vault on another computer serves (`v2` statements).
///
/// Copied byte for byte from the cingulate repository at tag
/// `consent-plain-names-v1`, folder `test-vectors/flow-install-secrets-v2/`.
/// Each call file records its method, params and reply, as in the
/// v1 folder. The folder carries the vault's `secret-flow-approval-v2.json`
/// unchanged, which `SecretForwardedVectors` reads.
enum FlowSecretsV2Samples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/flow-install-secrets-v2")

    /// The digest of the folder's `SHA256SUMS`, as the producer published it.
    static let sumsSHA256 = "173b9192c4b3fb3e48371251c0bdfa1161b714643a0b0246e3346bf7aeb4b054"

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func file(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: bytes(name)) as? [String: Any])
    }

    static func params(_ name: String) throws -> [String: Any] {
        try #require(try file(name)["params"] as? [String: Any])
    }

    /// One call's reply `result`, as JSON text.
    static func resultText(_ name: String) throws -> String {
        let reply = try #require(try file(name)["reply"] as? [String: Any])
        return String(decoding: try JSONSerialization.data(withJSONObject: try #require(reply["result"])), as: UTF8.self)
    }

    /// The served card's `result` object.
    static func phoneObject() throws -> [String: Any] {
        let reply = try #require(try file("phone-get.json")["reply"] as? [String: Any])
        return try #require(reply["result"] as? [String: Any])
    }

    /// The served card, through the production reply path and decoder.
    static func phoneRecord() throws -> ElicitationRecord {
        let reply = try JSONSerialization.data(withJSONObject: try #require(try file("phone-get.json")["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.consentGet.rawValue)
        return try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
    }

    /// The served card with `secrets` in place of its own.
    static func record(secrets: [[String: Any]]) throws -> ElicitationRecord {
        var object = try phoneObject()
        var body = try #require(object["flowInstall"] as? [String: Any])
        body["secrets"] = secrets
        object["flowInstall"] = body
        return try ElicitationRecord(wire: object)
    }

    /// The filings Cingulate refuses, by name, each with the secrets it filed.
    static func refusals() throws -> [(name: String, secrets: [[String: Any]])] {
        let cases = try #require(try file("filing-refusals.json")["cases"] as? [[String: Any]])
        return try cases.map { refusal in
            let params = try #require(refusal["params"] as? [String: Any])
            let install = try #require(params["flow_install"] as? [String: Any])
            return (try #require(refusal["name"] as? String), try #require(install["secrets"] as? [[String: Any]]))
        }
    }
}

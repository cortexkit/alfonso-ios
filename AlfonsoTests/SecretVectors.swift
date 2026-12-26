import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The vault's agent-secrets samples: four signed envelopes with their
/// statements, and one sealed deposit.
///
/// Copied byte for byte from the claustrum repository at tag
/// `secret-approval-vectors-v1` (commit `cefc5c7`)
/// (`crates/credentials-core/tests/vectors/secret-approval-v1.json`). The vault
/// generates the file from the code that serves the channel, so these tests
/// compare this app's builders against the vault's own output rather than
/// against each other's assumptions.
enum SecretVectors {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/secret-approval-v1")

    /// The sample file's SHA-256 and size: the vault's vector file this app was
    /// copied from, at 11,580 bytes. A change to either means the wire moved.
    static let fileSHA256 = "efd4ba60641586e143bce81087e4f9f5aaf8a99ffede74190303da7d4495cc27"
    static let fileByteCount = 11_580

    static func fileData() throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent("secret-approval-v1.json"))
    }

    static func fileObject() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: fileData()) as? [String: Any])
    }

    /// The pinned seed the four envelopes are signed with: `07` thirty-two times.
    static func approvalSeed() throws -> Data {
        try #require(field("approval_private_key_hex", in: fileObject()).flatMap { hexBytes($0) })
    }

    /// One case of the four.
    struct Case: Sendable {
        /// `approval`, `delete`, `batch-omitted` or `batch-unknown`.
        let name: String
        let statementBytes: [Data]
        let statementHashes: [String]
        let envelope: Data
        let envelopeSHA256: String
        let signature: Data
        let results: [[String: String]]
        let tamperedEnvelope: Data
        let unlistedPending: Bool
    }

    static func cases() throws -> [Case] {
        let root = try fileObject()
        let vectors = try #require(root["vectors"] as? [[String: Any]])
        return try vectors.map { vector in
            let name = try #require(vector["case"] as? String)
            let statements = try #require(vector["statements"] as? [[String: Any]])
            let results = try #require(vector["results"] as? [[String: String]])
            return Case(
                name: name,
                statementBytes: try statements.map { statement in
                    try base64URL(#require(statement["statement_b64url"] as? String))
                },
                statementHashes: try statements.map { try #require($0["statement_sha256"] as? String) },
                envelope: try base64URL(#require(vector["envelope_b64url"] as? String)),
                envelopeSHA256: try #require(vector["envelope_sha256"] as? String),
                signature: try base64URL(#require(vector["signature_b64url"] as? String)),
                results: results,
                tamperedEnvelope: try base64URL(#require(vector["tampered_envelope_b64url"] as? String)),
                unlistedPending: vector["unlisted_pending"] as? Bool ?? false)
        }
    }

    /// The sealed deposit sample and the inputs that produced it.
    struct Deposit: Sendable {
        let phoneScalar: Data
        let phonePublicKey: Data
        let recipientScalar: Data
        let recipientPublicKey: Data
        /// The 32-byte IKM the vault's test ephemeral key was derived from.
        let ephemeralIKM: Data
        let aad: Data
        let plaintext: Data
        let enc: Data
        let ciphertext: Data
        let digest: String
        /// The literals the AAD and plaintext frame, which the sample does not
        /// carry as separate fields: they are the statement's own ids.
        let depositID: String
        let memberID: String
        let name: String
        let host: String
        let pathPrefix: String
        let location: String
        let apiKey: String
    }

    static func deposit() throws -> Deposit {
        let root = try fileObject()
        let deposit = try #require(root["deposit"] as? [String: Any])
        // The sample does not carry the deposit's own ids as fields, because the
        // AAD embeds them. They are the first vector's own: the deposit frames
        // the statement's `request_id` as its deposit id and the statement's
        // `member_id`, name and `use` scope, which is exactly what makes the
        // reopened AAD comparable with the one the vault rebuilt.
        let vectors = try #require(root["vectors"] as? [[String: Any]])
        let statements = try #require(vectors.first?["statements"] as? [[String: Any]])
        let statement = try #require(statements.first)
        let statementText = try base64URL(#require(statement["statement_b64url"] as? String))
        let parsed = try #require(
            try JSONSerialization.jsonObject(with: statementText) as? [String: Any])
        let use = try #require(parsed["use"] as? [String: Any])
        let secret = try #require(parsed["secret"] as? [String: Any])
        return Deposit(
            phoneScalar: try bytes(#require(deposit["phone_scalar_hex"] as? String)),
            phonePublicKey: try bytes(#require(deposit["phone_public_hex"] as? String)),
            recipientScalar: try bytes(#require(deposit["recipient_scalar_hex"] as? String)),
            recipientPublicKey: try bytes(#require(deposit["recipient_public_hex"] as? String)),
            ephemeralIKM: try bytes(#require(deposit["ephemeral_ikm_hex"] as? String)),
            aad: try base64URL(#require(deposit["aad_b64url"] as? String)),
            plaintext: try base64URL(#require(deposit["plaintext_b64url"] as? String)),
            enc: try base64URL(#require(deposit["enc_b64url"] as? String)),
            ciphertext: try base64URL(#require(deposit["ciphertext_b64url"] as? String)),
            digest: try #require(deposit["deposit_digest"] as? String),
            depositID: try #require(parsed["request_id"] as? String),
            memberID: try #require(parsed["member_id"] as? String),
            name: try #require(secret["name"] as? String),
            host: try #require(use["host"] as? String),
            pathPrefix: try #require(use["path_prefix"] as? String),
            location: try #require(use["location"] as? String),
            apiKey: "ckios-fixed-api-key")
    }

    /// The statement bytes of one vector case, as the `SecretUseRequest` an
    /// approve or delete screen would hold. `requestIdentifier` is written
    /// explicitly because the `batch-unknown` envelope carries an item whose id
    /// has no statement at all.
    static func useRequest(
        _ requestCase: Case, statement index: Int, requestIdentifier: String
    ) -> SecretUseRequest {
        SecretUseRequest(
            requestID: requestIdentifier,
            statement: requestCase.statementBytes[index],
            expiresAtMillis: 1_700_000_600_000)
    }

    // MARK: Decoding helpers

    static func base64URL(_ text: String) throws -> Data {
        try #require(Base64URL.decode(text), "not strict unpadded base64url: \(text.prefix(16))…")
    }

    static func hexBytes(_ text: String) -> Data? {
        Hex.data(text, length: text.count)
    }

    static func bytes(_ hex: String) throws -> Data {
        try #require(hexBytes(hex), "not lowercase hex: \(hex.prefix(16))…")
    }

    static func field(_ key: String, in object: [String: Any]) -> String? {
        object[key] as? String
    }
}

/// The vault's forwarded approval statements (`v2`): the statements a home
/// vault draws up for an agent's or a flow's request that another computer
/// forwarded to it.
///
/// The vault's own vector files, `secret-approval-v2.json` and
/// `secret-flow-approval-v2.json`, read from the Cingulate folders that carry
/// them byte for byte: `Fixtures/secret-use-approval-v2` and
/// `Fixtures/flow-install-secrets-v2`, pinned at Cingulate's
/// `consent-plain-names-v1` tag. The vault generates both files with the encoder
/// that writes the statements, so these tests compare this app's reader against
/// the vault's own output.
enum SecretForwardedVectors {
    /// One pinned file: the folder holding it, its name, SHA-256 and size.
    struct File: Sendable {
        let folder: String
        let name: String
        let sha256: String
        let byteCount: Int
    }

    static let use = File(
        folder: "secret-use-approval-v2", name: "secret-approval-v2.json",
        sha256: "6117ab23408df9aa3ae901ddab58b8ea395ba310e350f4ec8b4e5e9ed338c26a", byteCount: 4_035)
    static let flow = File(
        folder: "flow-install-secrets-v2", name: "secret-flow-approval-v2.json",
        sha256: "05ec7aef2351f58e7e4151526425c5be70d678bfba85931ccddd0f4de246551c", byteCount: 4_033)

    static func data(_ file: File) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures").appendingPathComponent(file.folder)
            .appendingPathComponent(file.name))
    }

    /// One record of a file.
    struct Case {
        let name: String
        /// The decoded statement object the record lists beside its bytes.
        let object: [String: Any]
        /// The exact statement bytes (`statement_b64url`).
        let bytes: Data
        let statementSHA256: String
        let requestID: String
        let memberID: String
        let askingMemberID: String
    }

    static func cases(_ file: File) throws -> [Case] {
        let root = try #require(try JSONSerialization.jsonObject(with: data(file)) as? [String: Any])
        let vectors = try #require(root["vectors"] as? [[String: Any]])
        return try vectors.map { vector in
            Case(
                name: try #require(vector["case"] as? String),
                object: try #require(vector["statement"] as? [String: Any]),
                bytes: try SecretVectors.base64URL(#require(vector["statement_b64url"] as? String)),
                statementSHA256: try #require(vector["statement_sha256"] as? String),
                requestID: try #require(vector["request_id"] as? String),
                memberID: try #require(vector["member_id"] as? String),
                askingMemberID: try #require(vector["asking_member_id"] as? String))
        }
    }

    /// A forwarded use statement with `edit` applied, written back in
    /// canonical form: the first case's object by default.
    static func useStatement(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = try #require(try cases(use).first).object
        edit(&object)
        return try #require(SecretCanonicalJSON.encode(object))
    }

    /// A forwarded flow statement with `edit` applied, as `useStatement`.
    static func flowStatement(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = try #require(try cases(flow).first).object
        edit(&object)
        return try #require(SecretCanonicalJSON.encode(object))
    }

    /// The computer the vectors' requests were asked from, and the home
    /// vault that serves them.
    static let askingMemberID = "fed-computer:11111111111111111111111111111111"
    static let homeMemberID = SecretFakeVault.memberID
}

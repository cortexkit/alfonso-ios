import CryptoKit
import Foundation
import SignedKit
import Testing
@testable import Alfonso

enum SecretBasicVectors {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("secret-basic-auth-vectors-v1")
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

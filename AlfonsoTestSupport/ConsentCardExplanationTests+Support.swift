import CryptoKit
import Foundation
import SignedKit
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

enum ConsentCardExplanationSamples {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("consent-card-explanations-v1")
    static let explanation = ElicitationRecord.AuthorText(
        label: "What the author says this flow does",
        text: "Meadow Digest reads the agent's board each morning.\nIt sends a short summary to the inbox, including café notes.")
    static let changes = ElicitationRecord.AuthorText(
        label: "What the author says changed",
        text: "Version 2 groups open items by project.\nIt no longer sends a second evening summary.")

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }

    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: bytes(name)) as? [String: Any])
    }

    static func record(_ kind: String = "flow-install") throws -> [String: Any] {
        try #require(object("\(kind)-app-get")["result"] as? [String: Any])
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func flowSecretsCard() throws -> [String: Any] {
        // The reference screen freezes its clock at creation. Move both ends
        // of the nine-minute window together, including the nested requests.
        let created = Int64(Date().timeIntervalSince1970) * 1_000
        let expiry = created + 540_000
        var object = try FlowSecretsSamples.object { body in
            let entries = try #require(body["secrets"] as? [[String: Any]])
            body["secrets"] = try entries.map { original in
                var entry = original
                let encoded = try #require(entry["statement_b64url"] as? String)
                let bytes = try #require(Base64URL.decode(encoded))
                var statement = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                statement["request_expires_at_ms"] = expiry
                entry["statement_b64url"] = Base64URL.encode(try #require(SecretCanonicalJSON.encode(statement)))
                return entry
            }
        }
        let author = try record()
        object["explanation"] = author["explanation"]
        object["changes"] = author["changes"]
        object["createdAtMs"] = created
        object["expiresAtMs"] = expiry
        return object
    }
}

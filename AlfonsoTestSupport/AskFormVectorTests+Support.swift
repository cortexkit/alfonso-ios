import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// Prefrontal's form ask samples (tag `ask-form-v1.4` in the prefrontal repository), produced by
/// prefrontal's real code and read from their source folder rather than the test
/// bundle.
enum AskFormVectors {
    static let root = TestFolders.fixtures
        .appendingPathComponent("ask-form-v1")

    static func object(_ file: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(file))) as! [String: Any]
    }

    /// One served value as the phone receives it: wrapped in the transport's
    /// result envelope and unwrapped by the same code a live reply goes
    /// through, for the operation that serves it.
    static func served(_ value: Any, by operation: FedOperation) throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: ["result": value])
        return try FedManagementClient.decodeReply(body: body, method: operation.rawValue)
    }

    static func record(_ key: String, file: String = "records.json") throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: served(object(file)[key]!, by: .askGet))
    }

    /// A served record changed the way a test needs, then decoded as above.
    static func record(_ key: String, editing edit: (inout [String: Any]) -> Void) throws -> AskRequest {
        var raw = try object("records.json")[key] as! [String: Any]
        edit(&raw)
        return try JSONDecoder().decode(AskRequest.self, from: served(raw, by: .askGet))
    }

    static func reply(_ key: String) throws -> [String: Any] {
        try object("replies.json")[key] as! [String: Any]
    }
}

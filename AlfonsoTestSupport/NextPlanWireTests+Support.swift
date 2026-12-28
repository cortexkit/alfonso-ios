import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// These recordings cover the waiting plan and the request to apply it.
/// `scripts/check-sample-pins.py` checks the tags and compares the fixture bytes
/// with the producer's files. These tests read the copied fixtures.
enum NextPlanSamples {
    static let fixtures = TestFolders.fixtures
    static let viewFolder = fixtures.appendingPathComponent("plan-change-view-v1")
    static let flushFolder = fixtures.appendingPathComponent("runner-head-flush-v1")
    static let viewSumsDigest = "d7f74456c8274f1cb053f2a4dceaa1b146be7f954944f443f641e6609b52ed61"
    static let flushSumsDigest = "04b73258aac51d24c7e1772ec697b5fd2a0440b92573cc2078b75179e1dde03a"

    static func object(_ url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// A `plan-change-view-v1` sample: its request and ordered replies.
    static func view(_ name: String) throws -> (request: [String: Any], replies: [[String: Any]]) {
        let sample = try object(viewFolder.appendingPathComponent("\(name).json"))
        return (try #require(sample["request"] as? [String: Any]), try #require(sample["replies"] as? [[String: Any]]))
    }

    /// A `runner-head-flush-v1` sample: its request and its one reply.
    static func flush(_ name: String) throws -> (request: [String: Any], reply: [String: Any]) {
        let sample = try object(flushFolder.appendingPathComponent("\(name).json"))
        return (try #require(sample["request"] as? [String: Any]), try #require(sample["reply"] as? [String: Any]))
    }

    /// A success reply as the transport hands it over: unwrapped from its
    /// `result` envelope with the operation's own key handling.
    static func body(_ reply: [String: Any], _ method: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": reply]), method: method.rawValue)
    }

    /// A pending sample's reply as the sheet decodes it.
    static func pending(_ name: String, from folder: URL = viewFolder) throws -> NextPlanChanges {
        let reply: [String: Any]
        if folder == viewFolder {
            reply = try #require(try view(name).replies.first)
        } else {
            reply = try flush(name).reply
        }
        return try NextPlanWire.pendingReply(body(reply, .runnerHeadPendingChanges),
                                             agentID: try #require(reply["agent_id"] as? String))
    }

    /// A pending sample's reply with some members replaced (`NSNull` removes one).
    static func pendingBody(_ name: String, changing changes: [String: Any] = [:]) throws -> Data {
        var reply = try #require(try view(name).replies.first)
        for (key, value) in changes {
            if value is NSNull { reply.removeValue(forKey: key) } else { reply[key] = value }
        }
        return try body(reply, .runnerHeadPendingChanges)
    }
}

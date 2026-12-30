import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Replies the agent directory (Entorhinal) gave through its real request
/// path, copied byte for byte. Session and location reads come from
/// `agent-sessions-v1.23`; identity reads come from `agent-identity-reads-v1.3`.
/// Each folder's SHA256SUMS is pinned and every listed file is checked against it.
enum EntorhinalSamples {
    static let fixtures = TestFolders.fixtures
    static let sessions = fixtures.appendingPathComponent("agent-sessions-v1")
    static let identity = fixtures.appendingPathComponent("agent-identity-reads-v1")

    static func records(_ folder: URL, _ name: String) throws -> [[String: Any]] {
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    /// A recorded reply as the client hands it on, unwrapped from its `result`
    /// envelope and camelized by the client's own code.
    static func served(_ record: [String: Any], method: String) throws -> Data {
        let reply = try #require(record["reply"])
        let body = try JSONSerialization.data(withJSONObject: reply)
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension EntorhinalSamples {
    /// Where the directory's recorded `agent.where_many` reply says that the agents are.
    static func locations(_ name: String = "where-many-hub-mixed.json") throws -> [AgentLocation] {
        let record = try #require(try records(sessions, name).first)
        let method = try #require(record["op"] as? String)
        return try JSONDecoder().decode(AgentLocationsReply.self, from: served(record, method: method)).agents
    }
}

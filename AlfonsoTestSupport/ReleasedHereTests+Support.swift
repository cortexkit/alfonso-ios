import Foundation
import Testing
@testable import Alfonso

enum ReleasedHereSamples {
    static let held = "fleet-held-elsewhere"
    static let live = "fleet-live-again"
    static let atMs: Int64 = 1_700_000_000_100
    static let twoHoursLater = Date(timeIntervalSince1970: 1_700_007_200.1)

    static func row(_ name: String) throws -> [String: Any] {
        let sample = try object(name)
        return try #require(sample["row"] as? [String: Any])
    }

    static func release(in row: [String: Any]) throws -> [String: Any] {
        try #require(row["releasedHere"] as? [String: Any])
    }

    static func details() throws -> Data {
        let sample = try object("agent-details-held-elsewhere")
        let reply = try #require(sample["reply"] as? [String: Any])
        return try FedManagementClient.decodeReply(body: FleetStatusSamples.data(reply), method: "agent.details")
    }

    static func snapshot(_ row: [String: Any], cache: inout AgentFleetJoinCache) throws -> AgentFleetSnapshot {
        // The status capture contains just the selected row, not the list envelope or a token.
        let status = try FleetStatusSamples.data(["unchanged": false, "token": "status:1", "agents": [row]])
        let captures = try JSONSerialization.jsonObject(with: Data(contentsOf: FleetStatusSamples.fixtures
            .appendingPathComponent("agent-identity-reads-v1/fleet-identity.json")))
        let capture = try #require((captures as? [[String: Any]])?.first)
        let reply = try #require(capture["reply"] as? [String: Any])
        var identity = try #require(reply["result"] as? [String: Any])
        var agent = try #require((identity["agents"] as? [[String: Any]])?.first)
        // The captures use different synthetic identities. Match the directory to the status row.
        agent["agentId"] = try #require(row["agentId"] as? String)
        identity["agents"] = [agent]
        return try cache.update(identity: .success(FleetStatusSamples.data(identity)), residence: .success(status))
    }

    static func joined(_ row: [String: Any]) throws -> AgentFleetRow {
        var cache = AgentFleetJoinCache()
        let snapshot = try snapshot(row, cache: &cache)
        return try #require(snapshot.rows.first)
    }

    private static func object(_ name: String) throws -> [String: Any] {
        let file = FleetStatusSamples.fixtures.appendingPathComponent("session-ended-v1/\(name).json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }
}

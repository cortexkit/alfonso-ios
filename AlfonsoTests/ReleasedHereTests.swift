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

struct ReleasedHereTests {
    @Test func heldElsewhereFleetSampleDecodesAndExplainsTheMove() throws {
        let row = try ReleasedHereSamples.joined(ReleasedHereSamples.row(ReleasedHereSamples.held))
        #expect(row.state == .notRunning)
        #expect(row.releasedHere?.atMs == ReleasedHereSamples.atMs)
        #expect(row.releasedHere?.reason == "held_elsewhere")
        let line = AgentPagePresentation.stateLine(for: row, now: ReleasedHereSamples.twoHoursLater)
        #expect(line.text == "Moved to another computer · 2h ago")
        #expect(line.tone == .away)
    }

    @Test func liveAgainFleetSampleHasResidenceAndNoRelease() throws {
        let row = try ReleasedHereSamples.joined(ReleasedHereSamples.row(ReleasedHereSamples.live))
        #expect(row.state == .running)
        #expect(row.residence?.state == "active")
        #expect(row.releasedHere == nil)
    }

    @Test func detailsSampleStillDecodesWithoutReadingTheRelease() throws {
        let page = try JSONDecoder().decode(AgentDetailsPage.self, from: ReleasedHereSamples.details())
        #expect(page.project?.id == "project-team")
        #expect(page.project?.roots == ["/projects/team"])
        #expect(page.work.isEmpty)
        #expect(page.timeline.events.isEmpty)
    }

    @Test(arguments: [
        ("moved", "Moved to another computer · 2h ago"),
        ("registration_lost", "Not running · ended 2h ago"),
        ("reason_from_a_newer_computer", "Not running · ended 2h ago"),
    ])
    func releaseReasonsExplainTheStoppedState(reason: String, expected: String) throws {
        var wire = try ReleasedHereSamples.row(ReleasedHereSamples.held)
        var release = try ReleasedHereSamples.release(in: wire)
        release["reason"] = reason
        wire["releasedHere"] = release
        let row = try ReleasedHereSamples.joined(wire)
        #expect(row.releasedHere?.reason == reason)
        let line = AgentPagePresentation.stateLine(for: row, now: ReleasedHereSamples.twoHoursLater)
        #expect(line.text == expected)
        #expect(line.tone == .away)
    }

    @Test func missingNullAndMalformedReleaseLeaveTheStoppedRowReadable() throws {
        var wire = try ReleasedHereSamples.row(ReleasedHereSamples.held)
        let invalid: [Any?] = [nil, NSNull(), "invalid", ["atMs": 1.5, "reason": "moved"], ["atMs": 1]]
        for value in invalid {
            wire["releasedHere"] = value
            let row = try ReleasedHereSamples.joined(wire)
            #expect(row.state == .notRunning)
            #expect(row.releasedHere == nil)
            let line = AgentPagePresentation.stateLine(for: row, now: ReleasedHereSamples.twoHoursLater)
            #expect(line.text == "Not running")
            #expect(line.tone == .away)
        }
    }

    @Test func liveAgainWatchPatchClearsTheHeldRelease() throws {
        var cache = AgentFleetJoinCache()
        let held = try ReleasedHereSamples.snapshot(ReleasedHereSamples.row(ReleasedHereSamples.held), cache: &cache)
        try #require(held.rows.first?.releasedHere?.reason == "held_elsewhere")
        let live = try ReleasedHereSamples.row(ReleasedHereSamples.live)
        let patch: [String: Any] = [
            "agentId": try #require(live["agentId"]),
            "residence": try #require(live["residence"]),
            "releasedHere": NSNull(),
        ]
        let notice = try FleetStatusSamples.data([
            "kind": "changes", "cursor": "status:2", "final": true, "agents": [patch],
        ])
        try #require(try cache.applyStatusNotice(notice))
        let row = try #require(cache.snapshot?.rows.first)
        #expect(row.state == .running)
        #expect(row.releasedHere == nil)
    }

    @MainActor @Test func theDiskCacheKeepsTheReleaseAcrossRelaunch() throws {
        var cache = AgentFleetJoinCache()
        let snapshot = try ReleasedHereSamples.snapshot(ReleasedHereSamples.row(ReleasedHereSamples.held), cache: &cache)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fleet.json")
        AgentFleetDiskCache(file: file).save(snapshot, computerKeys: ["computer-key"])
        let restored = try #require(AgentFleetDiskCache(file: file).load(computerKeys: ["computer-key"]))
        let row = try #require(restored.rows.first)
        #expect(row.releasedHere?.atMs == ReleasedHereSamples.atMs)
        #expect(row.releasedHere?.reason == "held_elsewhere")
        #expect(AgentPagePresentation.stateLine(for: row, now: ReleasedHereSamples.twoHoursLater).text
            == "Moved to another computer · 2h ago")
    }
}

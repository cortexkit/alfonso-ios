import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct FleetUnavailableTests {
    private static func sample() throws -> Data {
        try Data(contentsOf: FleetStatusSamples.fixtures.appendingPathComponent("fleet-status-v1/response.degraded-head.json"))
    }

    private static var identity: Data {
        Data(#"{"incarnation":"id","generation":1,"token":"id:1","unchanged":false,"agents":[{"agentId":"agent-a","displayName":"Ada","tag":"ada","labels":[],"role":"assistant"},{"agentId":"agent-b","displayName":"Ben","tag":"ben","labels":[],"role":"assistant"}]}"#.utf8)
    }

    private static var healthy: Data {
        Data(#"{"token":"core:1","unchanged":false,"agents":[{"agentId":"agent-a","project":{"id":"project-a","roots":["/p1"]},"residence":{"harness":"opencode","state":"active","session":"ses-a"},"board":{"statusText":"Finishing the garden plan","updatedAtMs":123},"pendingAskCount":3,"latestActivityMs":123,"work":{"masons":2}},{"agentId":"agent-b","project":{"id":"project-b","roots":["/p2"]},"residence":{"harness":"opencode","state":"active","session":"ses-b"},"board":{"statusText":"ses-b","lanes":[],"truncated":false,"updatedAtMs":1700000000000},"pendingAskCount":1,"latestActivityMs":1700000000000,"activity":"unknown","work":{"campaigns":0,"consults":0,"masons":0,"sidekicks":0}}]}"#.utf8)
    }

    private static func update(_ cache: inout AgentFleetJoinCache, _ reply: Data) throws -> AgentFleetSnapshot {
        try cache.update(identity: .success(identity), residence: .success(reply))
    }

    @Test func firstDegradedRowIsUnknownRatherThanEmpty() throws {
        var cache = AgentFleetJoinCache()
        let snapshot = try Self.update(&cache, Self.sample())
        let row = try #require(snapshot.rows.first)
        #expect(row.board == nil)
        #expect(row.pendingAskCount == nil)
        #expect(row.latestActivityMs == nil)
        #expect(AgentPagePresentation.emptyBoardText(for: row) == "…")
        #expect(AgentPagePresentation.unavailableNote(for: row, computerName: "home-mac")
            == "Couldn't read the board and asks from home-mac.")
        #expect(AgentPagePresentation.unavailableNote(for: row, computerName: nil)
            == "Couldn't read the board and asks from the computer.")
        let encoded = try JSONEncoder().encode(row)
        #expect(try JSONDecoder().decode(AgentFleetRow.self, from: encoded) == row)
    }

    @Test func keptAsksStillDriveDockAttention() throws {
        var cache = AgentFleetJoinCache()
        _ = try Self.update(&cache, Self.healthy)
        let snapshot = try Self.update(&cache, Self.sample())
        let assembly = HomeFleetAssembler.assemble(
            rows: snapshot.rows, pendingAsks: [], activeID: nil, filter: FleetFilter(), face: { _ in nil })
        #expect(assembly.inputs.first { $0.agentID == "agent-a" }?.pendingAskCount == 3)
        #expect(assembly.dockItems.first { $0.agentID == "agent-a" }?.waitingCount == 3)
    }

    @Test func fullWorkFailureAndDiskRestoreKeepTheSameComputersValues() throws {
        var cache = AgentFleetJoinCache()
        let healthy = try Self.update(&cache, Self.healthy)
        var reply = try #require(JSONSerialization.jsonObject(with: Self.healthy) as? [String: Any])
        var agents = try #require(reply["agents"] as? [[String: Any]])
        agents[0].removeValue(forKey: "work")
        agents[0]["unavailableGroups"] = ["work"]
        reply["agents"] = agents
        let degraded = try FleetStatusSamples.data(reply)
        #expect(try Self.update(&cache, degraded).rows[0].work?.masons == 2)
        var cold = AgentFleetJoinCache()
        let unknown = try Self.update(&cold, degraded).rows[0]
        #expect(unknown.work == nil)
        #expect(AgentPagePresentation.unavailableNote(for: unknown, computerName: nil, groups: ["asks", "work"])
            == "Couldn't read the work from the computer.")

        var restored = AgentFleetJoinCache()
        restored.restore(rows: healthy.rows)
        // The resync and poll describe the same rows. Use the tagged poll's
        // rows so the older watch capture doesn't omit their projects.
        let poll = try Self.sample()
        let pollReply = try #require(JSONSerialization.jsonObject(with: poll) as? [String: Any])
        var resync = try #require(JSONSerialization.jsonObject(
            with: FleetStatusSamples.watch("degraded-resync")) as? [String: Any])
        resync["agents"] = try #require(pollReply["agents"] as? [[String: Any]])
        #expect(try restored.applyStatusNotice(FleetStatusSamples.data(resync)))
        let watched = try #require(AgentFleetMerge.merge([restored.computerRead]).rows.first)
        #expect(watched.board == healthy.rows[0].board)
        #expect(watched.pendingAskCount == 3)
        #expect(watched.unavailableGroups == ["board", "asks"])
        let held = try Self.update(&restored, poll).rows[0]
        #expect(held.board == healthy.rows[0].board)
        #expect(held.pendingAskCount == 3)
        #expect(try restored.applyStatusNotice(FleetStatusSamples.watch("degraded-changes")))
        #expect(restored.snapshot?.rows.first == held)
    }

    @Test func rendersUnavailableBoardInLightAndDark() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"] else { return }
        var cache = AgentFleetJoinCache()
        _ = try Self.update(&cache, Self.healthy)
        let row = try #require(Self.update(&cache, Self.sample()).rows.first)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let source = AgentPageSource(row: row, client: LinkComputer(), computerName: "home-mac")
            let host = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            host.view.frame = window.bounds
            host.view.layoutIfNeeded()
            try #require(await WatchTestSupport.eventually { !host.rowIDs.isEmpty })
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let directory = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = "board-unavailable-\(style == .light ? "light" : "dark").png"
            try png.write(to: directory.appendingPathComponent(name))
            #expect(!png.isEmpty)
        }
    }

    @Test func degradedFullRowKeepsOnlyItsHeadsLastReadableGroups() throws {
        var cache = AgentFleetJoinCache()
        let healthy = try Self.update(&cache, Self.healthy)
        let degraded = try Self.update(&cache, Self.sample())
        let a = try #require(degraded.rows.first { $0.agentId == "agent-a" })
        #expect(a.board == healthy.rows[0].board)
        #expect(a.pendingAskCount == 3)
        #expect(a.latestActivityMs == 123)
        #expect(a.unavailableGroups == ["board", "asks"])
        #expect(degraded.rows[1] == healthy.rows[1])

        // Another paired computer must not reuse this agent's board or asks.
        var otherComputer = AgentFleetJoinCache()
        let cold = try Self.update(&otherComputer, Self.sample())
        #expect(cold.rows[0].board == nil)
        #expect(cold.rows[0].pendingAskCount == nil)
    }

    @Test func degradedWatchResyncAndPatchesKeepValuesUntilRecovery() throws {
        var cache = AgentFleetJoinCache()
        _ = try Self.update(&cache, Self.healthy)
        #expect(try cache.applyStatusNotice(FleetStatusSamples.watch("degraded-resync")))
        let resync = try #require(cache.snapshot?.rows.first)
        #expect(resync.board?.statusText == "Finishing the garden plan")
        #expect(resync.pendingAskCount == 3)
        #expect(resync.latestActivityMs == 123)
        #expect(resync.unavailableGroups == ["board", "asks"])
        #expect(try cache.applyStatusNotice(FleetStatusSamples.watch("degraded-changes")))
        #expect(cache.snapshot?.rows.first == resync)
        #expect(try cache.applyStatusNotice(FleetStatusSamples.watch("recovered-changes")))
        let recovered = try #require(cache.snapshot?.rows.first)
        #expect(recovered.board?.statusText == "ses-a")
        #expect(recovered.pendingAskCount == 1)
        #expect(recovered.latestActivityMs == 1_700_000_000_000)
        #expect(recovered.unavailableGroups.isEmpty)
    }

    @Test func workIsKeptAndOrdinaryNullStillClears() throws {
        var cache = AgentFleetJoinCache()
        _ = try Self.update(&cache, Self.healthy)
        let unavailable = try FleetStatusSamples.data([
            "kind": "changes", "cursor": "epoch:1", "final": true,
            "agents": [["agentId": "agent-a", "work": NSNull(), "unavailableGroups": ["work"]]],
        ])
        #expect(try cache.applyStatusNotice(unavailable))
        #expect(cache.snapshot?.rows.first?.work?.masons == 2)
        #expect(cache.snapshot?.rows.first?.unavailableGroups == ["work"])
        let clear = try FleetStatusSamples.data([
            "kind": "changes", "cursor": "epoch:2", "final": true,
            "agents": [["agentId": "agent-a", "board": NSNull(), "pendingAskCount": NSNull(),
                        "work": NSNull(), "latestActivityMs": NSNull()]],
        ])
        #expect(try cache.applyStatusNotice(clear))
        let row = try #require(cache.snapshot?.rows.first)
        #expect(row.board == nil)
        #expect(row.pendingAskCount == nil)
        #expect(row.work == nil)
        #expect(row.latestActivityMs == nil)
    }

    @Test func unknownGroupNamesDoNotHideOrKeepReadableFields() throws {
        var cache = AgentFleetJoinCache()
        _ = try Self.update(&cache, Self.healthy)
        #expect(try cache.applyStatusNotice(FleetStatusSamples.data([
            "kind": "changes", "cursor": "epoch:1", "final": true,
            "agents": [["agentId": "agent-a", "board": NSNull(), "pendingAskCount": 5,
                        "unavailableGroups": ["future-group"]]],
        ])))
        #expect(cache.snapshot?.rows.first?.board == nil)
        #expect(cache.snapshot?.rows.first?.pendingAskCount == 5)
    }
}

import Foundation
import Testing
import UIKit
@testable import Alfonso

final class BoardUITestComputer: ManagementClient {
    let board: Data
    let agents: [String]
    let fallback: (any ManagementClient)?

    init(lanes: [[String: Any]], agents: [String] = ["board-tests"], fallback: (any ManagementClient)? = nil) {
        self.agents = agents
        self.fallback = fallback
        board = FleetTestReplies.data(["sessionId": agents[0], "roomId": "board-tests-room", "vocabulary": "board-wire-v1",
                                       "servedSeq": 1, "blocks": [], "lanes": ["status"], "laneBlocks": lanes])
    }

    static func lane(_ id: String, updatedAt: Date, items: [[String: Any]]) -> [String: Any] {
        ["id": id, "title": "Thread \(id)", "status": "Checking the board before review.",
         "updatedAtMs": Int64(updatedAt.timeIntervalSince1970 * 1_000), "items": items]
    }

    @MainActor func source() async throws -> AgentPageSource {
        let id = agents[0]
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: FleetTestReplies.data(Self.agent(id)))
        let store = BoardSnapshotStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("board-ui-test-\(UUID())"))
        let source = AgentPageSource(row: row, client: self, snapshots: store)
        await source.board?.refresh()
        _ = try #require(source.board?.board)
        return source
    }

    @MainActor static func show(_ page: AgentBoardPageController, width: CGFloat = 402, height: CGFloat = 874) async throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = page
        window.makeKeyAndVisible()
        page.view.frame = window.bounds
        window.layoutIfNeeded()
        try #require(await WatchTestSupport.eventually(seconds: 45) { page.preparationSettled && !page.rowIDs.isEmpty })
        page.collectionView.layoutIfNeeded()
        return window
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.boardState.rawValue { return board }
        if method == FedOperation.agentFleetIdentity.rawValue || method == FedOperation.fleetStatus.rawValue {
            return FleetTestReplies.half(agents.map(Self.agent), method: method)
        }
        if let fallback { return try await fallback.call(method: method, params: params) }
        throw ManagementCallError(message: "No fixture reply for \(method)")
    }

    private static func agent(_ id: String) -> [String: Any] {
        ["agentId": id, "displayName": id, "tag": id, "role": "assistant",
         "residence": ["harness": "opencode", "state": "active", "session": id]]
    }
}

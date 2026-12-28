import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A room whose newest posts are a long run by one author opens on those
/// posts, not on blank space.
@MainActor
struct RoomLongRunTests: RoomTestWaits {
    private static let roomID = "room_long_run"

    /// The transcript's stack measures only the rows near the screen and
    /// estimates the rest. A run of forty long posts by one agent, drawn as
    /// one row, is many screens tall, and the room opened below everything
    /// drawn: the transcript was the page's paper and nothing else until a
    /// scroll. Counted here as the pixels of dark text between the title and
    /// the bar once the room has slid in and settled.
    @Test func aRoomEndingInALongRunByOneAgentOpensOnItsPosts() async throws {
        try await expectPostsDrawnOnOpening(runIsMine: false)
    }

    /// The same for a run of the reader's own posts, drawn on the right.
    @Test func aRoomEndingInALongRunOfTheReadersPostsOpensOnThem() async throws {
        try await expectPostsDrawnOnOpening(runIsMine: true)
    }

    private func expectPostsDrawnOnOpening(runIsMine: Bool) async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = RoomsViewModel(client: LongRunRoomClient(roomID: Self.roomID, runIsMine: runIsMine))
        // Read before the screen opens, as a room opened before is: its posts
        // are drawn the moment the screen loads.
        await model.openRoom(Self.roomID)
        #expect(model.events.count == 52, "setup: the room's posts weren't read")

        let root = AppearanceProbe()
        let navigation = UINavigationController(rootViewController: root)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        #expect(await eventually { root.hasAppeared }, "setup: the stack never appeared")

        let screen = RoomScreenController(model: model, roomId: Self.roomID)
        navigation.pushViewController(screen, animated: true)
        #expect(await eventually { navigation.topViewController === screen && navigation.transitionCoordinator == nil },
                "setup: the room never finished sliding in")
        let drawn = await eventually {
            window.layoutIfNeeded()
            return roomInkPixels(in: window) > 400
        }
        if !drawn { UIKitComparison.keepChanged(of: window, area: "rooms", named: "long-run-\(runIsMine ? "mine" : "theirs")") }
        let rows = try #require(AgentDetailsTestPage.first(UICollectionView.self, in: window))
        try #require(drawn, """
            the long-run room never rendered its posts: \(rows.numberOfSections == 0 ? 0 : rows.numberOfItems(inSection: 0)) rows, \
            \(rows.visibleCells.map { Int($0.frame.minY) }.sorted()) drawn, at \(Int(rows.contentOffset.y)) of \(Int(rows.contentSize.height))
            """)

        let ink = roomInkPixels(in: window)
        #expect(ink > 400, "the room opened on blank space: \(ink) pixels of text between the title and the bar")
    }

}

/// Serves one channel: twelve posts by two agents, then a run of forty long
/// posts by one of them.
private struct LongRunRoomClient: ManagementClient {
    let roomID: String
    var runIsMine = false

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == "rooms.read_for_user" else {
            throw ManagementCallError(message: "\(method): not served")
        }
        let mason: [String: Any] = ["kind": "member", "harness": "mason", "sessionId": "agent-mason"]
        let athena: [String: Any] = ["kind": "member", "harness": "athena", "sessionId": "agent-athena"]
        let reader: [String: Any] = ["kind": "member", "harness": RoomsViewModel.operatorHarness, "sessionId": "operator"]
        let sentence = "The phone reads every paired computer at once and shows each answer as it arrives, "
            + "so a computer that never answers keeps the rows it served last."
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        var events: [[String: Any]] = []
        for seq in 1...52 {
            let inRun = seq > 12
            events.append([
                "seq": seq,
                "kind": "post",
                "author": inRun ? (runIsMine ? reader : mason) : (seq % 2 == 0 ? mason : athena),
                "body": ["text": inRun ? Array(repeating: sentence, count: 4).joined(separator: " ") : "Short post \(seq)."],
                "createdAt": now - Int64(53 - seq) * 60_000,
            ])
        }
        let reply: [String: Any] = [
            "snapshot": [
                "room": ["roomId": roomID, "title": "Long run", "state": "active", "mode": "channel"],
                "members": [
                    ["identity": ["harness": "mason", "sessionId": "agent-mason"], "displayName": "Mason", "role": "agent"],
                    ["identity": ["harness": "athena", "sessionId": "agent-athena"], "displayName": "Athena", "role": "agent"],
                ],
                "headSeq": 52,
            ],
            "events": events,
            "servedSeq": 52,
        ]
        return try JSONSerialization.data(withJSONObject: reply)
    }
}

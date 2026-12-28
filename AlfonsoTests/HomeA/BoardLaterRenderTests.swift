import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized) @MainActor
struct BoardLaterRenderTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func exportsLaterClosedAndOpenAt390PointsInLightAndDark() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("board-later-renders")
        let source = try await BoardUITestComputer(lanes: sampleLanes()).source()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let host = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            host.view.frame = window.bounds
            window.layoutIfNeeded()
            try #require(await WatchTestSupport.eventually { host.rowIDs.contains(.laterPreview("dated")) })
            var closedHeight: CGFloat = 0
            for open in [false, true] {
                if open {
                    host.perform(.later)
                    try #require(await WatchTestSupport.eventually { host.rowIDs.contains(.lane("dated")) })
                }
                host.collectionView.layoutIfNeeded()
                let height = host.collectionView.contentSize.height
                #expect(height.isFinite && height > 200)
                if open {
                    #expect(height > closedHeight + 100, "Opening Later must reserve space for the full lane, not its one-line summary")
                } else {
                    closedHeight = height
                    #expect(!host.rowIDs.contains(.lane("dated")))
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                format.preferredRange = .standard
                let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let data = try #require(image.pngData())
                #expect(image.size == CGSize(width: 390, height: 844))
                #expect(data.count > 10_000)
                let appearance = style == .light ? "light" : "dark"
                let state = open ? "open" : "closed"
                if let folder {
                    let path = folder.appendingPathComponent("later-\(state)-\(appearance).png")
                    try data.write(to: path)
                    print("board Later render: \(path.path); intrinsic height \(height)")
                }
            }
        }
    }

    private func sampleLanes() -> [[String: Any]] {
        let objects: [[String: Any]] = [
            ["id": "checks", "title": "Release checks", "status": "Checking the latest build.",
             "items": [["id": "check", "text": "Check the release", "state": "active"]]],
            ["id": "update", "title": "Next update", "status": "Preparing the next progress note.",
             "items": [["id": "note", "text": "Write the progress note", "state": "pending"]]],
            ["id": "dated", "title": "Local computer replaces rented computer", "status": "Waiting for the scheduled delivery.",
             "items": [
                ["id": "delivery", "text": "Receive the delivery", "state": "blocked", "etaSource": "wait", "etaMs": 1_700_172_800_000],
                ["id": "setup", "text": "Begin the scheduled setup", "state": "blocked", "etaSource": "wait", "etaMs": 1_700_259_200_000],
             ]],
        ]
        return objects.map { object in
            var lane = object
            lane["updatedAtMs"] = 1_700_000_000_000 as Int64
            return lane
        }
    }
}

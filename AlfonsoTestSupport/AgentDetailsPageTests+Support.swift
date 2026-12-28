import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum AgentDetailsTestPage {
    static func preferences() -> (AgentHistoryPreferences, () -> Void) {
        let suite = "details-page-test-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        return (AgentHistoryPreferences(defaults: defaults), { defaults.removePersistentDomain(forName: suite) })
    }

    static func source(client: any ManagementClient, computer: String? = nil) async throws -> AgentPageSource {
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"""
            {"agentId":"fixture","displayName":"Alfonso","project":{"id":"sample","name":"Release"}}
            """#.utf8))
        let source = AgentPageSource(row: row, client: client, computerName: computer)
        await source.details.refresh()
        return source
    }

    static func show(_ page: AgentDetailsPageController, width: CGFloat = 402, height: CGFloat = 874,
                     style: UIUserInterfaceStyle = .light) async throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = page
        window.makeKeyAndVisible()
        page.view.frame = window.bounds
        window.layoutIfNeeded()
        try #require(await WatchTestSupport.eventually { page.preparationSettled && !page.rowIDs.isEmpty })
        page.collectionView.layoutIfNeeded()
        return window
    }

    static func labels(in view: UIView) -> [UILabel] {
        (view as? UILabel).map { [$0] } ?? view.subviews.flatMap { labels(in: $0) }
    }

    static func first<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        (view as? T) ?? view.subviews.lazy.compactMap { first(type, in: $0) }.first
    }
}

final class DetailsUITestComputer: ManagementClient {
    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentDetails.rawValue:
            if params["asksCursor"] != nil {
                return Data(#"{"closedAsks":[{"askId":"older","question":"What changed?","outcome":"expired","closedAtMs":1699999000000}],"timeline":{"events":[]}}"#.utf8)
            }
            return Data(#"""
                {"work":[{"kind":"mason","id":"finished","title":"Finish release","status":"completed","startedAtMs":1699999200000,"endedAtMs":1699999500000}],
                 "running":[{"kind":"mason","id":"running","title":"Review an unusually long title that can use more than one visual line","status":"running","startedAtMs":1699999900000}],
                 "paused":[{"kind":"sidekick","id":"paused","title":"Plan follow-up","status":"paused","pausedAtMs":1699999800000,"parent":{"kind":"mason","id":"unknown","title":"Release planning"}}],
                 "workCounts":{"mason":2,"sidekick":1},"runningCounts":{"mason":1},
                 "closedAsks":[{"askId":"closed","question":"What should we ship?","answer":"The first release.","outcome":"answered","closedAtMs":1699999700000}],"asksCursor":"older",
                 "timeline":{"events":[{"id":"status","atMs":1699999700000,"kind":"status","text":"Checking the last release changes."},
                    {"id":"lane","atMs":1699999600000,"kind":"lane","change":"added","laneId":"lane","laneTitle":"Release"},
                    {"id":"item","atMs":1699999500000,"kind":"item","change":"state","laneId":"lane","laneTitle":"Release","itemId":"step","itemText":"Check it","to":"done"}]}}
                """#.utf8)
        case FedOperation.flowOverview.rawValue:
            return Data(#"{"as_of_ms":1700000000000,"flows":[{"flow_id":"release","title":"Check after release","state":"enabled"}]}"#.utf8)
        case FedOperation.shellsList.rawValue:
            return Data(#"""
                {"rows":[{"task_id":"worker-shell","revision":1,"holder":{"kind":"worker","agent_id":"fixture","execution_id":"running"},
                  "title":"Check","command":"swift test","cwd":"/work","kind":"background","state":"running","started_at_ms":1699999900000,
                  "output_bytes":{"stdout":0,"stderr":0}}]}
                """#.utf8)
        default: throw ManagementCallError(message: "Not served by the details fixture")
        }
    }
}

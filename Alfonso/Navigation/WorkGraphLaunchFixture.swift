#if DEBUG
import UIKit

@MainActor
final class WorkGraphLaunchFixture: UIViewController {
    static let argument = "-work-graph-profile-fixture"
    static let route = WorkGraphRoute(computerKey: nil, workID: "harbour", title: "Harbour survey", tint: .neutral)
    private var started = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window, let navigationController else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await measure(in: window, navigation: navigationController) }
    }

    private func measure(in window: UIWindow, navigation: UINavigationController) async {
        let url = URL.documentsDirectory.appendingPathComponent("work-graph-profile.txt")
        var lines: [String] = []
        do {
            let client = WorkGraphFixtureComputer(.graph(count: 200))
            for index in 1...5 {
                let sample = try await ScreenOpenProbe.measure(in: window, contentLabel: "First survey, Done") {
                    let graph = WorkGraphViewController(route: Self.route, client: client, computerName: nil,
                        sceneState: .foregroundActive, openStep: { _ in nil })
                    navigation.pushViewController(graph, animated: false)
                }
                lines.append("work graph open \(index): content \(sample.contentShows * 1_000) ms; longest iteration \(sample.longestIteration * 1_000) ms")
                // Leave the measured final chart available for a separate gesture capture.
                if index == 5 && ProcessInfo.processInfo.arguments.contains("-work-graph-profile-hold-last") { break }
                navigation.popToRootViewController(animated: false)
                view.layoutIfNeeded()
            }
        } catch {
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(10)
            lines.append("\(error)\nVisible labels: \(labels)")
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

actor WorkGraphFixtureComputer: ManagementClient {
    enum Reply: Sendable {
        case holding, unsupported, failed, refused(WorkGraphRefusal)
        case graph(count: Int, live: Bool = false, truncated: Bool = false)
    }

    private let reply: Reply
    private let bytes: Data
    private(set) var reads = 0
    private var offline = false

    init(_ reply: Reply) {
        self.reply = reply
        if case let .graph(count, live, truncated) = reply {
            let states = ["done", "running", "paused", "failed", "delivered", "pending", "cancelled", "new"]
            let nodes: [[String: Any]] = (0..<count).map { index in
                let parents = index == 0 ? [] : index < 4 ? ["step-0"] : ["step-\(index - 3)"]
                var node: [String: Any] = ["id": "step-\(index)", "kind": "execution",
                    "label": index == 0 ? "First survey" : index == 1
                    ? "Check the condition of the west harbour approach lights" : "Survey step \(index)",
                    "state": states[index % states.count], "parents": parents,
                    "detail": "Checked against the harbour survey"]
                if index == 1 { node["model"] = "anthropic/claude-opus-4-7"; node["variant"] = "high" }
                if index == 2 { node["pausedReason"] = "Waiting for the survey report" }
                if (1...4).contains(index) {
                    if index != 2 { node["session"] = ["runner": "broca", "session": "alfonso:bg_survey"] }
                }
                return node
            }
            bytes = (try? JSONSerialization.data(withJSONObject: ["id": "harbour", "kind": "campaign",
                "title": "Harbour survey", "state": live ? "running" : "done", "version": "fixture-1",
                "nodes": nodes, "truncated": truncated, "total": count + (truncated ? 2 : 0)])) ?? Data()
        } else {
            bytes = Data()
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        if case .unsupported = reply { return false }
        return method == FedOperation.workGraph.rawValue
    }

    func disconnect() { offline = true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.workGraph.rawValue else { throw URLError(.unsupportedURL) }
        reads += 1
        switch reply {
        case .holding: try await Task.sleep(for: .seconds(120)); throw CancellationError()
        case .failed, .unsupported: throw URLError(.notConnectedToInternet)
        case let .refused(refusal): throw ManagementCallError(message: refusal.sentence, code: refusal.rawValue)
        case .graph:
            if offline { throw URLError(.notConnectedToInternet) }
            return bytes
        }
    }
}
#endif

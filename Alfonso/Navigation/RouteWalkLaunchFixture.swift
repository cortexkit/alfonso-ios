#if DEBUG
import UIKit

/// Drives the app's normal root and sheet presenters with an in-process computer.
@MainActor
final class RouteWalkLaunchFixture: UIViewController {
    static let argument = "-route-walk-fixture"
    static let reportName = "route-walk.txt"

    private let root: RootViewController
    private let dwell: Duration
    private let report: URL?
    private let settingsProfile: SettingsSettledProfile?
    private var walk: Task<Void, Never>?
    private(set) var misses: [String] = []
    private(set) var visited: [String] = []
    private(set) var result: String?

    init(environment: AppEnvironment, sceneState: UIScene.ActivationState,
         dwell: Duration = .seconds(1), report: URL? = URL.documentsDirectory.appendingPathComponent(reportName),
         settingsProfile: SettingsSettledProfile? = nil) {
        root = RootViewController(environment: environment, activity: UserActivityMonitor(),
                                  sceneState: sceneState, pushReport: PushRegistrationReport())
        self.dwell = dwell
        self.report = report
        self.settingsProfile = settingsProfile
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Constructed by the scene delegate") }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(root)
        root.view.frame = view.bounds
        root.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(root.view)
        root.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard walk == nil, result == nil, let window = view.window else { return }
        writeReport("Running")
        walk = Task { [weak self] in await self?.run(in: window) }
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        root.setSceneState(state)
    }

    func dismantle() {
        walk?.cancel()
        walk = nil
        root.dismantle()
    }

    private struct Unreached: Error { let name: String; let label: String }

    private func run(in window: UIWindow) async {
        do {
            guard let router = root.router else { throw Unreached(name: "home", label: "router") }
            try await visit("home", label: "Alfonso 0", in: window) { router.home?.shell != nil }
            if let settingsProfile {
                await settingsProfile.run(in: window, navigation: router.navigation)
                return
            }
            guard let shell = router.home?.shell else { throw Unreached(name: "home", label: "shell") }
            for (section, name, label) in Self.sections {
                shell.show(section)
                try await visit(name, label: label, in: window) { shell.section == section }
            }
            shell.show(.alfonsos)
            // The bell reopens on the tab it last showed, kept in the app's defaults,
            // and the walk looks for an approval card that only All and Approvals show.
            // Its row reads like the card's header: who asks, then the card's headline.
            router.attentionList.tab = .all
            router.attentionList.isPresented = true
            // The walk's fleet doesn't include the Fonso that asks, so the row shows its id beside its name.
            try await visit("bell", label: "PLEX ‹agt_plex› asks, Copy a login", in: window) {
                self.root.currentCover == .bell && self.root.coverage.bell
            }
            router.attentionList.isPresented = false
            try await waitFor("bell dismissal", label: "home", in: window) {
                self.root.currentCover == nil && self.root.presentedViewController == nil
            }

            let navigation = router.navigation
            for (route, name, label) in Self.routes {
                router.open(route)
                try await visit(name, label: label, in: window) {
                    guard navigation.viewControllers.count == 2 && navigation.transitionCoordinator == nil else {
                        return false
                    }
                    if case .workTranscript = route {
                        // The transcript body is drawn, so its title alone cannot prove rows arrived.
                        let transcript = navigation.topViewController as? ConversationScreenController
                        return transcript?.chat.heldMessages.contains { $0.text.contains("Can you check the report?") } == true
                    }
                    return true
                }
                navigation.popToRootViewController(animated: false)
            }
            result = misses.isEmpty ? "Complete" : misses.joined(separator: "\n")
        } catch is CancellationError {
            return
        } catch let missed as Unreached {
            result = describe(missed, in: window)
        } catch {
            result = "Failed: \(error)"
        }
        if let result { writeReport(result) }
    }

    private func visit(_ name: String, label: String, in window: UIWindow,
                       ready: () -> Bool) async throws {
        do {
            try await waitFor(name, label: label, in: window) {
                ready() && WindowAccessibilityTree.elements(in: window).contains {
                    $0.accessibilityLabel?.localizedCaseInsensitiveContains(label) == true
                }
            }
        } catch let missed as Unreached {
            misses.append(describe(missed, in: window))
            return
        }
        visited.append(name)
        writeReport("Running")
        try await Task.sleep(for: dwell)
    }

    private func describe(_ missed: Unreached, in window: UIWindow) -> String {
        let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(20)
        return "Failed: \(missed.name) did not show \(missed.label); visible labels: \(labels)"
    }

    private func waitFor(_ name: String, label: String, in window: UIWindow,
                         ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            try Task.checkCancellation()
            window.layoutIfNeeded()
            if ready() { return }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        throw Unreached(name: name, label: label)
    }

    private func writeReport(_ status: String) {
        guard let report else { return }
        try? (visited + [status, ""]).joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
    }

    private static let sections: [(HomeSection, String, String)] = [
        (.rooms, "rooms", "Release go/no-go"), (.computers, "computers", "Studio"),
        (.flows, "flows", "Flow 01"), (.quotas, "quotas", "Codex"),
    ]

    private static let routes: [(RootRoute, String, String)] = [
        (.ask(AskRoute(requestID: "ask_fixture_release")), "ask", "Ship the verified ingestion fix"),
        (.elicitation(ElicitationRoute(elicitationID: ElicitationFixtureClient.githubLoginID)), "elicitation", "PLEX wants to copy"),
        (.room(RoomRoute(roomID: "room_fixture_meeting")), "room", "Athena agreed: audit looks clean"),
        (.workTranscript(WorkTranscriptRoute(computerKey: RouteWalkComputer.key, harness: "opencode",
             session: "alfonso:bg_route_walk", title: "Survey work")), "work-transcript", "Survey work"),
        (.workGraph(WorkGraphRoute(computerKey: RouteWalkComputer.key, workID: "harbour", title: "Harbour survey",
             tint: .neutral)), "work-graph", "First survey"),
        (.details(DetailsRoute(computerKey: RouteWalkComputer.key, harness: "opencode",
             session: "chat-side-fixture", runner: "opencode", agentName: "Finch", tint: .neutral)), "session-diagnostics", "Read from cache"),
        (.peerThread(PeerThreadRoute(computerKey: RouteWalkComputer.key, agentID: "finch-fixture", otherAgentID: "kite-fixture",
             agentName: "Finch", otherName: "Kite")), "peer-thread", "Normal priority"),
        (.computer(.computer(computerKey: RouteWalkComputer.key)), "computer", "Alert me when it isn't answering"),
        (.signIns(.overview()), "sign-ins", "Secrets"), (.signIns(.overview(.secrets)), "secrets", "Reports API"),
        (.settings(.settings), "settings", "Personalization"),
    ]
}
#endif

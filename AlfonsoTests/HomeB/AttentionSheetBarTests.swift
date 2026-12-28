import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The bell's list shows no system navigation bar, and neither do the pages
/// it opens, so a page sliding in or out has no bar to hide or bring back.
/// With the system bar on the list, the bar hid as a page slid in and came
/// back as it slid out, and the whole list moved up and down with it.
@MainActor
@Suite(.serialized)
struct AttentionSheetBarTests {
    private func withSheet(_ check: (AttentionSheetController) async throws -> Void) async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "no window scene to host the list in")
        let environment = AppEnvironment(
            managementClient: ProjectsFixtureClient(),
            transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        let defaults = try #require(UserDefaults(suiteName: "attention-sheet-\(UUID().uuidString)"))
        let host = AttentionSheetController(model: AttentionModel(defaults: defaults), environment: environment,
                                            activity: UserActivityMonitor(), sceneState: .foregroundActive)
        try await AppearanceProbe.withWindow(in: scene, make: { host }) { _, _ in
            try await check(host)
        }
    }

    @Test func theListShowsNoSystemBar() async throws {
        try await withSheet { shown in
            #expect(shown.isNavigationBarHidden, "the list shows the system bar")
            #expect(shown.topViewController?.navigationItem.title == "Needs you",
                    "the list's screen lost its title")
        }
    }

    @Test func thePagesTheListOpensShowNoSystemBar() async throws {
        let routes: [AttentionRoute] = [
            .ask(AskRoute(requestID: "attention-bar-ask")),
            .elicitation(ElicitationRoute(elicitationID: "attention-bar-approval")),
        ]
        for route in routes {
            try await withSheet { host in
                try #require(host.isNavigationBarHidden)
                host.open(route)
                try #require(await WatchTestSupport.eventually {
                    host.viewControllers.count == 2 && host.transitionCoordinator == nil
                })
                switch route {
                case .ask: #expect(host.topViewController is AskRecordScreen)
                case .elicitation: #expect(host.topViewController is ElicitationScreen)
                }
                #expect(host.isNavigationBarHidden, "\(route) shows the system bar")
            }
        }
    }

}

import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a page leaves out when no computer serves the operation behind it.
@MainActor @Suite(.serialized) struct OfferedPartsTests {
    private struct Computer: ManagementClient {
        let offered: Set<FedOperation>
        let computerID: String? = String(repeating: "c", count: 64)

        func call(method: String, params: [String: any Sendable]) async throws -> Data { throw FedFailure.disconnected }
        func isOperationAvailable(_ method: String) async -> Bool { offered.contains { $0.rawValue == method } }
    }

    @Test(arguments: [true, false]) func theAddButtonOfRoomsStaysOnlyWhereARoomCanBeMade(isOffered: Bool) async throws {
        let model = RoomsViewModel(clients: [Computer(offered: []), Computer(offered: isOffered ? [.roomsCreate] : [])])
        var actions: [Bool] = []
        let page = RoomsListController(model: model, sceneState: .foregroundInactive, onAddActionChanged: { actions.append($0 != nil) })
        page.beginAppearanceTransition(true, animated: false)
        page.endAppearanceTransition()

        #expect(actions == [true])
        if isOffered {
            try await Task.sleep(for: .milliseconds(200))
            #expect(actions == [true])
        } else {
            #expect(await WatchTestSupport.eventually { actions == [true, false] })
        }
    }

    @Test(arguments: [nil, FedOperation.usageStepsRead, .sessionDataRead])
    func theContextTabGoesWhenTheComputerServesNothingForIt(offered: FedOperation?) async throws {
        let computer = Computer(offered: offered.map { [$0] } ?? [])
        let route = DetailsRoute(computerKey: computer.computerID, harness: "broca", session: "s", agentName: "Mila",
                                 tint: .neutral, agentID: "agent_1", requestedTab: .context)
        let page = DetailsScreen(route: route, client: computer, computerName: "studio", sceneState: .foregroundInactive)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: .light, category: .large, make: { page }) { window, _ in
            @MainActor func hasContext() -> Bool {
                window.layoutIfNeeded()
                return AgentDetailsTestPage.labels(in: window).compactMap(\.text).contains(DetailsTab.context.title)
            }
            if offered == nil {
                #expect(await WatchTestSupport.eventually { !hasContext() && page.selectedTab == .team })
            } else {
                try await Task.sleep(for: .milliseconds(200))
                #expect(hasContext())
                #expect(page.selectedTab == .context)
            }
        }
    }
}

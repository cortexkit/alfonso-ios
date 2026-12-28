import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// How the read models live and die: a cancelled read leaves no trace, and the
/// fleet model is rebuilt when the connection settings change.
@Suite @MainActor
struct FleetModelLifetimeTests {
    /// A read cancelled because a newer one superseded it is not a failure:
    /// no model reports it as one, and none leaves its first-read state.
    @Test func cancellationsStayInvisibleAcrossSiblingReadModels() async throws {
        let client = AlwaysCancelledClient()
        let summary = try JSONDecoder().decode(BoardSummary.self, from: Data("""
            {"harness":"opencode","session":"ses","displayName":"ALE"}
            """.utf8))
        let board = BoardDetailViewModel(agentID: "agent_lifetime", summary: summary, client: client)
        let rooms = RoomsViewModel(client: client)
        let asks = AskListViewModel(client: client)

        await board.refresh()
        await rooms.refreshRooms()
        await asks.refresh()

        #expect(board.status == .idle)
        #expect(rooms.status == .idle)
        #expect(asks.status == .idle)
        #expect(readerFacingError(URLError(.cancelled)) == nil)
    }

    /// Changing the connection settings rebuilds the fleet model on the new
    /// client and stops the old one.
    ///
    /// The model captures its client when built and outlives every view, so
    /// without this the home screen kept showing the old transport's asks while
    /// Rooms, rebuilt on its next use, used the new one.
    @Test func applyingSettingsRebuildsTheFleetModelOnTheNewClient() async throws {
        let environment = AppEnvironment(
            managementClient: FixtureManagementClient(),
            transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        let before = environment.projects
        before.startPolling()
        defer { before.stopPolling() }

        try await withPairingPreferences {
            await environment.applyConnectionSettings(account: FedSettings())
        }

        let after = environment.projects
        #expect(after !== before, "the fleet model built on the old client was kept")
        let newClient = try #require(environment.managementClient as? FixtureManagementClient)
        #expect((after.client as? FixtureManagementClient) === newClient)
        #expect(before.isPolling == false, "the replaced model kept polling the old client")
    }
}

private actor AlwaysCancelledClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw CancellationError()
    }
}

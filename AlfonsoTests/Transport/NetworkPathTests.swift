import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// How the app treats the network paths the system reports: only a path that
/// replaces an earlier one is a hop, and only a hop drops the sessions.
struct NetworkPathEventTests {
    /// The monitor reports the current path as soon as it starts. That path is
    /// where the device already is, so it isn't a hop; a repeat changes
    /// nothing; a different path is a hop.
    @Test func onlyAPathAfterAnotherIsAHop() {
        let wifi = "wifi-en0|satisfied"
        let cellular = "cellular-pdp_ip0|satisfied"
        #expect(NetworkPathObserver.event(after: nil, signature: wifi, satisfied: true)
            == NetworkPathEvent(satisfied: true, isHop: false))
        #expect(NetworkPathObserver.event(after: wifi, signature: wifi, satisfied: true) == nil)
        #expect(NetworkPathObserver.event(after: wifi, signature: cellular, satisfied: true)
            == NetworkPathEvent(satisfied: true, isHop: true))
    }
}

/// The sessions launch opens survive the first path the system reports, and a
/// real hop still drops them.
@MainActor
struct NetworkPathSessionTests {
    private func environment(_ harness: DialHarness) -> AppEnvironment {
        AppEnvironment(
            managementClient: harness.client,
            transportDescription: "before",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true),
            computerClients: [.init(
                computer: PairedComputer(peerPublicKeyHex: HandshakePacingDialTestsHelpers.macKey, name: "home-mac"),
                client: harness.client)])
    }

    @Test func theFirstPathKeepsTheSessionLaunchOpened() async throws {
        let harness = try DialHarness()
        _ = try await harness.client.ensureClientForTesting()
        let environment = environment(harness)

        await environment.networkPathChanged(NetworkPathEvent(satisfied: true, isHop: false))
        #expect(await harness.client.installedClientForTesting != nil,
                "the first path dropped the session launch had opened")
        #expect(environment.transportDescription == "before")

        await environment.networkPathChanged(NetworkPathEvent(satisfied: true, isHop: true))
        #expect(await harness.client.installedClientForTesting == nil, "a hop kept the old session")
        #expect(environment.transportDescription == "Connecting again…")
    }

    /// Starting offline says so, even though nothing is dropped.
    @Test func startingOfflineSaysSo() async throws {
        let harness = try DialHarness()
        let environment = environment(harness)
        await environment.networkPathChanged(NetworkPathEvent(satisfied: false, isHop: false))
        #expect(environment.transportDescription == "Offline")
    }
}

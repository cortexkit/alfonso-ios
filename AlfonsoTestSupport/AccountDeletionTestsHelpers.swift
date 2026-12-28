import CryptoKit
import Foundation
import Security
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum AccountDeletionTestsHelpers {
    static func pairingPage(center: AccountDeletionCenter, gate: AccountDeletionGate) -> PairComputerController {
        let store = InMemoryPairingStateStore(paired: false)
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: store, accountDeletion: center, deletionGate: gate)
        let flow = PairingFlowModel(enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), stateStore: store, deviceName: "Harbor")
        return PairComputerController(model: flow, environment: environment,
                                      fixtureComputers: PairingLaunchFixture.computers(.noComputers))
    }
}

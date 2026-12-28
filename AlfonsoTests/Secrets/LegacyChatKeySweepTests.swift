import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct LegacyChatKeySweepTests {
    @Test func upgradingRemovesOnlyRetiredKeysAndRelaunchLeavesDefaultsUnchanged() throws {
        let domain = "LegacyChatKeySweepTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(13, forKey: "reader.transcript-content")
        defaults.set(true, forKey: "reader.transcript-content.simple.3:one")
        defaults.set(false, forKey: "reader.transcript-content.simple.3:two")
        defaults.set(true, forKey: "chatToolDetails")
        defaults.set(["computer\u{1}session\u{1}occipital": 123.0], forKey: "messageDedupeEvidenceByComputer")
        let unrelatedKey = "reader.transcript-content.simple-preview"
        defaults.set("keep", forKey: unrelatedKey)

        func launch() {
            let environment = AppEnvironment(managementClient: ChatListComputer(),
                transportDescription: "Upgrade fixture", enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                pairingStateStore: InMemoryPairingStateStore(paired: true), computerClients: [])
            let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .background,
                pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
                projectsPollSleep: nil, defaults: defaults, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
                onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
            router.stop()
        }

        launch()
        let upgraded = try #require(defaults.persistentDomain(forName: domain))
        #expect(NSDictionary(dictionary: upgraded) == [unrelatedKey: "keep"] as NSDictionary)
        launch()
        let relaunched = try #require(defaults.persistentDomain(forName: domain))
        #expect(NSDictionary(dictionary: relaunched) == NSDictionary(dictionary: upgraded))
    }

    @Test func theSharedSweepRemovesOnlyTheRetiredFailureList() throws {
        let domain = "LegacyChatKeySweepTests.shared.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(Data("[]".utf8), forKey: "dictation.failures.v1")
        defaults.set("keep", forKey: "another.key")
        LegacyChatKeySweep.removeShared(from: defaults)
        let swept = try #require(defaults.persistentDomain(forName: domain))
        #expect(NSDictionary(dictionary: swept) == ["another.key": "keep"] as NSDictionary)
    }
}

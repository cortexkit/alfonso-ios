import Foundation
import Testing
@testable import Alfonso

/// Binds fresh sender keys and preferences for each test and empties them
/// afterwards, while saving and restoring the app-only machine IDs.
struct IsolatedSenderKeys: SuiteTrait, TestTrait, TestScoping {
    /// Applies to every test nested under the suite, not only the suite.
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        // A suite is scoped once around its children; only test cases need a store.
        guard testCase != nil else { return try await function() }
        let store = PushSenderKeyStore(
            service: "io.cortexkit.alfonso.tests.sender-keys.\(UUID().uuidString)", accessGroup: nil)
        defer { try? store.retain(only: []) }
        let suite = "io.cortexkit.alfonso.tests.preferences.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = SharedPreferences(shared: defaults, legacy: defaults)
        let machineIDs = UserDefaults.standard.object(forKey: ComputerMachineIDs.defaultsKey)
        UserDefaults.standard.removeObject(forKey: ComputerMachineIDs.defaultsKey)
        defer { UserDefaults.standard.set(machineIDs, forKey: ComputerMachineIDs.defaultsKey) }
        try await SharedPreferences.$injected.withValue(preferences) {
            // Saving the paired list can delete earlier sealing keys as well.
            try await PushSealingKey.$injected.withValue(.installed.using(MemoryKeychain())) {
                try await PushSenderKeyStore.$injected.withValue(store) { try await function() }
            }
        }
    }
}

extension Trait where Self == IsolatedSenderKeys {
    static var isolatedSenderKeys: Self { IsolatedSenderKeys() }
}

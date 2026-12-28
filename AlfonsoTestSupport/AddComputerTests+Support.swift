import Foundation
import Observation
import SubcFed
import Testing
@testable import Alfonso

@MainActor func withPairingPreferences<T>(_ body: @MainActor () async throws -> T) async throws -> T {
    let suite = "pairing-test-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    return try await SharedPreferences.$injected.withValue(SharedPreferences(shared: nil, legacy: defaults), operation: body)
}

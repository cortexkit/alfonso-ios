import Foundation
import Security
import Testing
@testable import Alfonso

/// Runs `body` with containers of its own to exchange, so the tests that run
/// at the same time keep using the app's stores.
@MainActor
func withOwnStoresInUse(_ body: @MainActor () async throws -> Void) async throws {
    try await StoresInUse.$injected.withValue(StoresInUse()) { try await body() }
}

/// A folder that is gone after the test.
func withTemporaryFolder(_ body: @MainActor (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("stores-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder)
}

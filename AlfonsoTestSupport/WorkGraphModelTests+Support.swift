import Foundation
import Testing
@testable import Alfonso

/// A client whose `work.graph` calls wait until the test answers them, so a
/// test decides the order replies arrive in.
final class GatedWorkGraphClient: ManagementClient, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Data, any Error>?] = []
    var available = true

    var callCount: Int { lock.withLock { waiting.count } }

    func isOperationAvailable(_ method: String) async -> Bool { available }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting.append(continuation) }
        }
    }

    /// Answers call `index` (0 for the first call made) with `data`.
    func reply(_ index: Int, with data: Data) { take(index)?.resume(returning: data) }

    func fail(_ index: Int, with error: any Error) { take(index)?.resume(throwing: error) }

    private func take(_ index: Int) -> CheckedContinuation<Data, any Error>? {
        lock.withLock {
            guard waiting.indices.contains(index) else { return nil }
            defer { waiting[index] = nil }
            return waiting[index]
        }
    }

    /// Waits until `count` calls have been made.
    @MainActor
    func waitForCalls(_ count: Int) async {
        for _ in 0..<10_000 where callCount < count { await Task.yield() }
    }
}

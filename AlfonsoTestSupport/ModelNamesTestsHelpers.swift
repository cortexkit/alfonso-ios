import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
enum ModelNamesTestsHelpers {
    /// Lets the store's task do the work it was given.
    static func drain() async throws {
        for _ in 0..<50 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(30))
    }
}

import Foundation
import Testing
@testable import Alfonso

@MainActor func readTestCacheSnapshot() async throws -> AgentFleetSnapshot {
    let a = try await AgentFleetStore(client: ReadTestComputer("a")).fetch().rows[0]
    let b = try await AgentFleetStore(client: ReadTestComputer("b")).fetch().rows[0]
    // Identity and residence intentionally come from different computers.
    return AgentFleetSnapshot(rows: [a, b], staleSources: [], holders: ["a": 1, "b": 0],
                              identitySources: ["a": 0, "b": 1])
}

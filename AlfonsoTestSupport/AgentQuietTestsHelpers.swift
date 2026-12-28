import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
enum AgentQuietTestsHelpers {
    static func fixture(_ path: String) throws -> Data {
        let folder = TestFolders.fixtures
        return try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func vector(_ name: String) throws -> Data { try fixture("agent-dnd-v1/\(name).json") }
}

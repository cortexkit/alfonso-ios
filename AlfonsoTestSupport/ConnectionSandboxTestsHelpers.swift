import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum ConnectionSandboxTestsHelpers {
    static func sample(_ file: String) throws -> Data {
        let fixtures = TestFolders.fixtures
            .appendingPathComponent("connectors-local-mcp-v1")
        return try Data(contentsOf: fixtures.appendingPathComponent(file))
    }

    static func object(_ data: Data) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: data)
        return try #require(object as? [String: Any])
    }
}

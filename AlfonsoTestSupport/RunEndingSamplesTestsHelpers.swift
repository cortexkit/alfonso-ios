import Foundation
import Testing
@testable import Alfonso

enum RunEndingSamplesTestsHelpers {
    static let fixtures = TestFolders.fixtures.appendingPathComponent("phone-reader-run-endings-v1")

    static func result(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: fixtures.appendingPathComponent(name + ".json"))
        let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(envelope["result"] as? [String: Any])
    }
}

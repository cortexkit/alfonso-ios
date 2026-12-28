import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ServedTimeSamplesTestsHelpers {
    static func object(_ file: String) throws -> [String: Any] {
        let url = TestFolders.fixtures
            .appendingPathComponent("served-time-v1/\(file).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
}

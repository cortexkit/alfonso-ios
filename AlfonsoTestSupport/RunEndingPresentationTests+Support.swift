import Foundation
import Testing
import UIKit
@testable import Alfonso

enum RunStoppedSamples {
    static func data(_ name: String) throws -> Data {
        let directory = TestFolders.fixtures
            .appendingPathComponent("phone-reader-run-stopped-v1")
        return try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }

    static func result(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

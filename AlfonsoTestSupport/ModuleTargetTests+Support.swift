import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The module ID present in older producer data, independent of app routing.
enum HistoricalPrefrontalSample {
    static func moduleID() throws -> String {
        let url = TestFolders.fixtures
            .appendingPathComponent("secret-basic-auth-vectors-v1/named.request.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let stamp = json?["stamp"] as? [String: Any]
        let owner = stamp?["owner"] as? [String: Any]
        return try #require(owner?["module_id"] as? String)
    }
}

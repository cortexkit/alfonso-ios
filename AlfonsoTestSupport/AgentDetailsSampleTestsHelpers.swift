import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum AgentDetailsSampleTestsHelpers {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("agent-details-v1")

    /// A sample's served result, as the phone's client hands it to the
    /// decoder.
    static func result(_ name: String) throws -> Data {
        let sample = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: directory.appendingPathComponent("\(name).json"))) as? [String: Any])
        let reply = try #require(sample["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: try #require(reply["result"]))
    }

    static func page(_ name: String) throws -> AgentDetailsPage {
        try JSONDecoder().decode(AgentDetailsPage.self, from: result(name))
    }
}

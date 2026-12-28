import Foundation
import SubcFed
import Testing
@testable import Alfonso

@MainActor
enum PhoneOperationsCatalogFixture {
    static let withoutMetadata = "catalog_without_operation_metadata"
    static let withMetadata = "catalog_with_operation_metadata"

    static func read() throws -> [String: PhoneOperations] {
        let file = TestFolders.fixtures
            .appendingPathComponent("device-access-v1.1/catalog-metadata.json")
        let document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let cases = try #require(document["cases"] as? [[String: Any]])
        var answers: [String: PhoneOperations] = [:]
        for item in cases {
            let name = try #require(item["case"] as? String)
            let reply = try #require(item["reply"] as? [String: Any])
            // The producer fixture captures device_access_read. The phone's own read
            // uses a different method but decodes the same modules from the reply body.
            let body = try JSONSerialization.data(withJSONObject: try #require(reply["body"]))
            let answer = try PhoneOperationsVisit.decode(body)
            try #require(answers.updateValue(answer, forKey: name) == nil)
        }
        return answers
    }
}

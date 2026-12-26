import Foundation
import Testing
@testable import Alfonso

/// Installing a new package can bring a package that is already there to a
/// newer version. The review of such an install has an `update` part beside
/// its new package, which names what changes and who uses it.
struct CatalogReviewLiftedDependencyTests {
    private struct Recording: Decodable {
        let name: String
        let request: String
        let reply: String

        private enum CodingKeys: String, CodingKey { case name = "case", request = "request_bytes", reply = "reply_bytes" }
    }

    @Test func aNewPersonaUpdatesTheAutomationItNeeds() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/catalog-hire-v1/lifted-dependency.json")
        let recordings = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: file))
        #expect(recordings.map(\.name) == ["hire-prepare-lifted-dependency", "review-prepare-add-lifted-dependency"])
        // Only Agent Coordination prepares a hire. The phone reads the review of the same
        // package's install, and the two differ only in the `agent_id` that a hire adds.
        for recording in recordings {
            let request = try #require(try JSONSerialization.jsonObject(with: Data(recording.request.utf8)) as? [String: Any])
            let method = try #require(request["method"] as? String)
            #expect((FedOperation(rawValue: method) == nil) == (recording.name == "hire-prepare-lifted-dependency"))
            let reply = try #require(try JSONSerialization.jsonObject(with: Data(recording.reply.utf8)) as? [String: Any])
            var result = try #require(reply["result"] as? [String: Any])
            result.removeValue(forKey: "agent_id")
            let body = try CatalogReviewFixtureBody.restoringDigest(in: JSONSerialization.data(withJSONObject: result))
            let review = try CatalogReview.decode(body)
            #expect(review.subject.package.name == "@example/persona-swe-head", "\(recording.name)")
            let update = try #require(review.update, "\(recording.name)")
            let row = try #require(update.rows.first)
            #expect(update.rows.count == 1 && row.package == "@cortexkit/flow-remind-at")
            #expect(row.from.version == "1.0.0" && row.to.version == "1.0.1")
            #expect(update.usage != nil && !update.truncated)
        }
    }
}

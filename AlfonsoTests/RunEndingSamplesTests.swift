import Foundation
import Testing
@testable import Alfonso

struct RunEndingSamplesTests {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Fixtures/phone-reader-run-endings-v1")

    static func result(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: fixtures.appendingPathComponent(name + ".json"))
        let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(envelope["result"] as? [String: Any])
    }

    @Test func fractionalRetryDelaySurvivesTheRealDecoderAndCache() throws {
        let raw = try Self.result("S6-error-transient-details-synthetic")
        let run = try #require(AgentTranscriptDecoder.lastRun(from: raw["lastRun"]))
        #expect(Double(try #require(run.error?.retryAfterSecs)) == 2.5)
        let cached = try JSONDecoder().decode(TranscriptLastRun.self, from: JSONEncoder().encode(run))
        #expect(Double(try #require(cached.error?.retryAfterSecs)) == 2.5)
    }
}

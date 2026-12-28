import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct RunEndingSamplesTests {
@Test func fractionalRetryDelaySurvivesTheRealDecoderAndCache() throws {
        let raw = try RunEndingSamplesTestsHelpers.result("S6-error-transient-details-synthetic")
        let run = try #require(AgentTranscriptDecoder.lastRun(from: raw["lastRun"]))
        #expect(Double(try #require(run.error?.retryAfterSecs)) == 2.5)
        let cached = try JSONDecoder().decode(TranscriptLastRun.self, from: JSONEncoder().encode(run))
        #expect(Double(try #require(cached.error?.retryAfterSecs)) == 2.5)
    }
}

import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct UsageCacheCausesVectorTests {
    @Test func heldSamplesMatchThePublishedManifest() throws {
        let sums = try UsageCacheCausesVectors.data("SHA256SUMS")
        #expect(UsageCacheCausesVectors.sha256(sums)
            == "85f514c84e21b7c297fa26a1c461edaa2a31c2c5534c5f2b465d9a0a6a085821")
        var listed = Set<String>()
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            listed.insert(name)
            #expect(UsageCacheCausesVectors.sha256(try UsageCacheCausesVectors.data(name)) == String(parts[0]))
        }
        #expect(listed == ["reply-cache-steps.json", "reply-feed-read.json"])
        let held = try FileManager.default.contentsOfDirectory(atPath: UsageCacheCausesVectors.folder.path)
        #expect(Set(held) == listed.union(["SHA256SUMS", "README.md"]))
    }

    @Test(arguments: [false, true])
    func everyPublishedCauseDecodesAndHasPlainWords(feed: Bool) throws {
        let rows = try UsageCacheCausesVectors.rows(feed: feed)
        #expect(rows.count == 14)
        #expect(rows.compactMap(\.cause) == UsageCacheCausesVectors.labels.map(\.cause))
        for (cause, text) in UsageCacheCausesVectors.labels {
            let row = try #require(rows.first { $0.stepRef == "cause-\(cause)" })
            #expect(row.cause == cause)
            #expect(SessionDiagnosticsPresentation.cacheCause(row) == text)
        }
        let unchanged = try #require(rows.first { $0.stepRef == "cause-none" })
        #expect(unchanged.cause == nil)
        #expect(SessionDiagnosticsPresentation.cacheCause(unchanged) == nil)
        #expect(rows.filter { $0.cause == nil }.allSatisfy {
            SessionDiagnosticsPresentation.cacheCause($0) == nil
        })
    }

    @Test(arguments: [false, true])
    func unknownCauseIsKeptButNeverShownAsCode(feed: Bool) throws {
        let rows = try changedCause("future_provider_internal_code", feed: feed)
        let row = try #require(rows.first { $0.stepRef == "cause-view_changed" })
        #expect(row.cause == "future_provider_internal_code")
        #expect(SessionDiagnosticsPresentation.cacheCause(row) == "Other reason.")
    }

    @Test(arguments: [false, true])
    func missingAndNullCausesAddNothingToLegacyBusts(feed: Bool) throws {
        let values: [Any?] = [nil, NSNull()]
        for value in values {
            let rows = try changedCause(value, feed: feed)
            let row = try #require(rows.first { $0.stepRef == "cause-view_changed" })
            #expect(row.verdict == "full_bust")
            #expect(row.cause == nil)
            #expect(SessionDiagnosticsPresentation.cacheCause(row) == nil)
        }
    }

    @Test func causeLabelsOnlyAccompanyRewrittenVerdicts() throws {
        var row = try #require(UsageCacheCausesVectors.rows(feed: false).first { $0.cause == "view_changed" })
        for verdict in ["warning", "bust", "full_bust"] {
            row.verdict = verdict
            #expect(SessionDiagnosticsPresentation.cacheCause(row) == "Context and Memory Manager rebuilt the history.")
        }
        for verdict in ["cold_start", "stable", "unknown", "future_verdict"] {
            row.verdict = verdict
            #expect(SessionDiagnosticsPresentation.cacheCause(row) == nil)
        }
    }

    /// Change only a sample's cause, keeping the real history/feed envelope.
    private func changedCause(_ value: Any?, feed: Bool) throws -> [CacheStepRow] {
        var object = try #require(try JSONSerialization.jsonObject(
            with: UsageCacheCausesVectors.payload(feed: feed)) as? [String: Any])
        let key = feed ? "rows" : "steps"
        var rows = try #require(object[key] as? [[String: Any]])
        let index = try #require(rows.firstIndex { $0["step_ref"] as? String == "cause-view_changed" })
        rows[index]["cause"] = value
        object[key] = rows
        return try UsageCacheCausesVectors.rows(JSONSerialization.data(withJSONObject: object), feed: feed)
    }
}

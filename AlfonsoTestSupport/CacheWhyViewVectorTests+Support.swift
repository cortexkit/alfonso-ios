import Foundation
import Testing
@testable import Alfonso

/// Shared v18 replies and v1.1 rows for decoder, store and rendering checks.
enum CacheWhyViewVectors {
    static let words: [(cause: String, sentence: String)] = [
        ("over_limit", "Context and Memory Manager built the history because the context was full."),
        ("explicit_flush", "Context and Memory Manager built the history because a flush was requested."),
        ("cache_lost", "Context and Memory Manager built the history because the prompt cache was lost."),
        ("history_changed", "Context and Memory Manager built the history because the conversation history changed."),
        ("history_refresh", "Context and Memory Manager built the history to refresh it."),
        ("execute", "Context and Memory Manager built the history to apply its changes."),
        ("some_future_cause", "Context and Memory Manager built the history for another reason."),
    ]

    static func response() throws -> [String: Any] {
        let sample = try MagicContextV10Samples.sample("cache-why-views.json")
        let envelope = try #require(sample["response"] as? [String: Any])
        return try #require(envelope["result"] as? [String: Any])
    }

    static func decode(_ response: [String: Any]) throws -> Data {
        try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": response]),
            method: FedOperation.contextCacheWhy.rawValue)
    }

    /// Synthetic versions use a real decision's shape; published samples stay unchanged.
    static func reply(versions: [UInt64], missing: [UInt64] = []) throws -> Data {
        var response = try response()
        let template = try #require((response["decisions"] as? [[String: Any]])?.first)
        response["decisions"] = versions.map { version in
            var decision = template
            decision["view_version"] = version
            return decision
        }
        response["missing"] = missing
        return try decode(response)
    }

    static func rows(feed: Bool) throws -> [CacheStepRow] {
        let folder = UsageCacheCausesVectors.folder.deletingLastPathComponent()
            .appendingPathComponent("usage-cache-causes-v1.1")
        let data = try Data(contentsOf: folder.appendingPathComponent(feed ? "reply-feed-read.json" : "reply-cache-steps.json"))
        let payload = try FedManagementClient.decodeReply(
            body: data, method: (feed ? FedOperation.usageStepsRead : .usageCacheSteps).rawValue)
        return try UsageCacheCausesVectors.rows(payload, feed: feed)
    }
}

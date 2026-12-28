import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// Astrocyte's handler-produced samples, held byte for byte from
/// `usage-cache-causes-v1`. The tag and commit are pinned in project.yml.
enum UsageCacheCausesVectors {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("usage-cache-causes-v1")
    static let labels: [(cause: String, text: String)] = [
        ("account_or_model_changed", "The account or model changed."),
        ("cache_expired", "The cache expired after a pause."),
        ("tools_or_system_changed", "The tools or system prompt changed."),
        ("view_changed", "Context and Memory Manager rebuilt the history."),
        ("signed_floor_moved", "The model’s saved reasoning from earlier turns had to be rebuilt."),
        ("unexplained", "The reason isn’t known."),
    ]

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func payload(feed: Bool) throws -> Data {
        try FedManagementClient.decodeReply(
            body: data(feed ? "reply-feed-read.json" : "reply-cache-steps.json"),
            method: (feed ? FedOperation.usageStepsRead : .usageCacheSteps).rawValue)
    }

    static func rows(_ payload: Data, feed: Bool) throws -> [CacheStepRow] {
        if feed { return try JSONDecoder().decode(UsageStepsReply.self, from: payload).rows }
        return try JSONDecoder().decode(UsageCacheStepsReply.self, from: payload).steps
    }

    static func rows(feed: Bool) throws -> [CacheStepRow] {
        try rows(payload(feed: feed), feed: feed)
    }
}

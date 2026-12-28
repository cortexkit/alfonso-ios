import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Prefrontal's `work.graph` samples, captured through prefrontal's real request path
/// and published as the prefrontal repository's `work-graph-vectors-v1.9` tag, copied here
/// byte for byte. Each file holds the `request`, the `route` it arrived on
/// and the `reply`: a `result` graph, or a top-level `{code, message}`
/// refusal.
enum WorkGraphSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("work-graph-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data("\(name).json")) as? [String: Any])
    }

    /// The sample's reply exactly as the live client hands it to callers:
    /// wrapped in the transport's envelope and passed through
    /// `FedManagementClient.decodeReply`, which converts keys for this
    /// operation like any other reply.
    static func replyData(_ name: String) throws -> Data {
        let reply = try #require(try sample(name)["reply"] as? [String: Any])
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: reply), method: FedOperation.workGraph.rawValue)
    }

    static func graph(_ name: String) throws -> WorkGraph {
        try JSONDecoder().decode(WorkGraph.self, from: replyData(name))
    }

    static let graphSamples = [
        "live-consult", "partitioned-consult", "campaign-slices-masons",
        "multi-round-consult", "multi-round-campaign", "retried-gather-consult", "capped-campaign",
        "delivered-revived-slice",
        "replaced-steps-campaign",
        "grouped-rounds-and-retries", "truncated-round-group",
        "paused-campaign",
    ]
}

/// Records each call and answers with one fixed reply.
final class RecordingWorkGraphClient: ManagementClient, @unchecked Sendable {
    struct Call: Equatable {
        let method: String
        let params: [String: String]
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let reply: Data

    init(reply: Data) { self.reply = reply }

    var calls: [Call] { lock.withLock { recorded } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let strings = params.mapValues { String(describing: $0) }
        lock.withLock { recorded.append(Call(method: method, params: strings)) }
        return reply
    }
}

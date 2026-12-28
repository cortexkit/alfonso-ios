import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Prefrontal's `page.bundle` samples, captured through prefrontal's real serving path
/// and published as prefrontal's `page-bundle-vectors-v1` tag, copied here
/// byte for byte. Each `bundle-*` and `refused-*` file holds the phone's
/// `request`, the `route` it arrived on, the provider frames prefrontal exchanged
/// with the agent's file reader, and prefrontal's `reply`: a `result` bundle, or a
/// top-level `{code, message, detail?}` refusal. Each `manifest-*` file holds
/// a sealed manifest artifact, and the two `bundle-remote-network-*` files
/// carry theirs as `manifest`. The folder's README.md defines them all.
enum PageBundleSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("page-bundle-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data("\(name).json")) as? [String: Any])
    }

    /// The sample files whose names start with `prefix`, without `.json`.
    static func names(prefix: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .map { String($0.dropLast(".json".count)) }
            .sorted()
    }

    // MARK: Markers

    /// The samples write values that differ between runs as markers such as
    /// `<bundle>` or `<artifact:ENTRY:PATH>`. These are the values the tests
    /// put in their place: a fixed time, a fixed agent and session, and for
    /// every other marker an artifact id derived from the marker, so one
    /// marker is the same id in a reply and in its manifest. The phone's
    /// decoders are never asked to accept a marker itself.
    static let servedAt = 1_792_915_235_000
    static let headAgent = "agent_head01"
    static let headSession = "ses_head01"

    static func realID(_ marker: String) -> String {
        "art_" + SHA256.hash(data: Data(marker.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func realized(_ value: Any) -> Any {
        switch value {
        case let text as String where text.hasPrefix("<") && text.hasSuffix(">"):
            switch text {
            case "<served-at>": return servedAt
            case "<head-agent-id>": return headAgent
            case "<head-session>": return headSession
            default: return realID(text)
            }
        case let object as [String: Any]:
            return object.mapValues(realized)
        case let array as [Any]:
            return array.map(realized)
        default:
            return value
        }
    }

    /// The sample's reply, markers replaced, exactly as the live client
    /// hands it to callers: the transport's body passed through
    /// `FedManagementClient.decodeReply`.
    static func replyData(_ name: String) throws -> Data {
        let reply = try #require(try sample(name)["reply"])
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: realized(reply)), method: FedOperation.pageBundle.rawValue)
    }

    static func reply(_ name: String) throws -> PageBundleReply {
        try PageBundleReply.decode(replyData(name))
    }

    /// The sealed manifest's bytes, markers replaced: the `manifest` of a
    /// `manifest-*` sample or of a `bundle-remote-network-*` sample.
    static func manifestData(_ name: String) throws -> Data {
        let manifest = try #require(try sample(name)["manifest"])
        return try JSONSerialization.data(withJSONObject: realized(manifest))
    }

    static func manifest(_ name: String) throws -> PageManifest {
        try PageManifest.decode(manifestData(name))
    }

    /// The `[{path, reason}]` a sample lists, as sent.
    static func omissions(_ value: Any?) throws -> [PageOmission] {
        let list = try #require(value as? [[String: String]])
        return try list.map { PageOmission(path: try #require($0["path"]), reason: .init(try #require($0["reason"]))) }
    }

    /// Each refusal sample and the refusal the phone must read it as.
    static let refusals: [(String, PageBundleRefusal)] = [
        ("refused-busy", .busy),
        ("refused-collect-mismatch", .collectMismatch),
        ("refused-entry-not-html", .entryNotHTML),
        ("refused-entry-too-large", .entryTooLarge),
        ("refused-entry-unreadable-denied", .entryUnreadable),
        ("refused-entry-unreadable-missing", .entryUnreadable),
        ("refused-invalid-request", .invalidRequest),
        ("refused-no-page-provider", .noPageProvider),
        ("refused-non-operator", .operatorCarrierRequired),
        ("refused-not-core", .pageCallerRefused),
        // A file read refused part way is reported by prefrontal as a mismatch
        // between what the reader listed and what it then served.
        ("refused-read-bad-range", .collectMismatch),
        ("refused-read-invalid-request", .collectMismatch),
        ("refused-read-not-in-snapshot", .collectMismatch),
        ("refused-read-snapshot-expired", .collectMismatch),
        ("refused-session-not-bound", .sessionNotBound),
        ("refused-session-route-ambiguous", .sessionRouteAmbiguous),
        ("refused-session-unknown", .sessionUnknown),
        ("refused-snapshot-unavailable", .snapshotUnavailable),
    ]
}

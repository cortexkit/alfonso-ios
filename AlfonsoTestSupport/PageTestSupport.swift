import CryptoKit
import Foundation
@testable import Alfonso

/// Small hand-made `page.bundle` replies and manifests for the tests that
/// need values of their own, such as particular file bytes. They have the
/// same shape as prefrontal's real served samples in
/// `AlfonsoTests/Fixtures/page-bundle-v1/`. `PageBundleVectorTests` replays
/// those samples and checks that these carry every field the samples do, so
/// a hand-made value can't drift from what prefrontal sends. Fields the samples
/// lack are deliberate unknowns the decoders must ignore.
enum PageStandIn {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static let entryHTML = Data("<!doctype html><title>Report</title><script src=\"app.js\"></script>".utf8)
    static let appJS = Data("console.log('hello')".utf8)
    static let styleCSS = Data("body { color: black }".utf8)

    /// A `page.bundle` reply, as the live client returns it: the `result`
    /// object, after `FedManagementClient.decodeReply`.
    static let replyJSON = Data(#"""
    {"bundle": "art_manifest01", "entry": "index.html", "files": 3, "bytes": 129,
     "omitted": [{"path": "../secret.txt", "reason": "not_relative"},
                 {"path": "https://cdn.example/x.js", "reason": "remote"},
                 {"path": "huge.bin", "reason": "over_file_limit"},
                 {"path": "later.js", "reason": "something_new"}],
     "reused": false, "extra": "ignored"}
    """#.utf8)

    /// A manifest listing the three files above, with unknown fields that
    /// must be ignored.
    static func manifestJSON(network: String = "no", entry: Data = entryHTML) -> Data {
        let files: [(String, String, Data, String)] = [
            ("index.html", "art_entry01", entry, "text/html"),
            ("app.js", "art_app01", appJS, "text/javascript"),
            ("css/style.css", "art_style01", styleCSS, "text/css"),
        ]
        let listed = files.map { path, artifact, data, mime in
            #""\#(path)": {"artifact": "\#(artifact)", "sha256": "\#(sha256(data))", "size": \#(data.count), "mime": "\#(mime)", "future": 1}"#
        }.joined(separator: ", ")
        return Data(#"""
        {"entry": "index.html", "files": {\#(listed)},
         "omitted": [{"path": "../secret.txt", "reason": "not_relative"}, {"path": "x", "reason": "brand_new"}],
         "network": "\#(network)", "agent": "agent_alpha", "session": {"harness": "opencode", "session": "ses_1"},
         "created_at_ms": 1767225600000, "version": 1, "unknown_future_field": {"nested": true}}
        """#.utf8)
    }

    /// The artifacts the stand-in manifest names, by artifact id.
    static let artifacts: [String: Data] = [
        "art_entry01": entryHTML, "art_app01": appJS, "art_style01": styleCSS,
    ]

    static func manifest(network: String = "no", entry: Data = entryHTML) throws -> PageManifest {
        try PageManifest.decode(manifestJSON(network: network, entry: entry))
    }

    /// A manifest built from `files` (path, artifact id, bytes), with the
    /// first as its entry.
    static func manifest(files: [(String, String, Data)]) throws -> PageManifest {
        let listed = files.map { path, artifact, data in
            #""\#(path)": {"artifact": "\#(artifact)", "sha256": "\#(sha256(data))", "size": \#(data.count), "mime": "text/plain"}"#
        }.joined(separator: ", ")
        return try PageManifest.decode(Data(#"""
        {"entry": "\#(files[0].0)", "files": {\#(listed)}, "omitted": [], "network": "no",
         "agent": "a", "session": {"harness": "h", "session": "s"}, "created_at_ms": 1, "version": 1}
        """#.utf8))
    }
}

struct ReaderFailureClient: ManagementClient {
    let error: any Error
    var offersRanges = true

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.artifactReadRange.rawValue || offersRanges
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw error }
}

/// A computer serving sealed artifacts through `artifact.stat` and
/// `artifact.read_range`, with knobs for the failures a page read must survive.
final class PageArtifactClient: ManagementClient, Sendable {
    struct State {
        var artifacts: [String: Data] = [:]
        /// Artifacts whose stat reports this checksum instead of the real one.
        var statDigestOverride: [String: String] = [:]
        /// Artifacts whose bytes come back corrupted on this many reads.
        var corruptReads: [String: Int] = [:]
        /// Extra bytes appended to every range of these artifacts.
        var overDeliver: [String: Int] = [:]
        /// Delays before each stat and each range answers.
        var statDelay: Duration = .zero
        var rangeDelay: Duration = .zero
        /// While true, every stat waits.
        var holdStats = false
        var calls: [(method: String, params: [String: any Sendable])] = []
        var statsInFlight = 0
        var maximumStatsInFlight = 0
        var cancellations = 0
        var pageBundleResult: Result<Data, any Error> = .success(PageStandIn.replyJSON)
    }

    let state: LockedValue<State>

    init(artifacts: [String: Data] = PageStandIn.artifacts) {
        state = LockedValue(State(artifacts: artifacts))
    }

    func update(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    var calls: [(method: String, params: [String: any Sendable])] { state.withLock { $0.calls } }
    var cancellations: Int { state.withLock { $0.cancellations } }
    var maximumStatsInFlight: Int { state.withLock { $0.maximumStatsInFlight } }
    func calls(_ operation: FedOperation) -> Int { calls.filter { $0.method == operation.rawValue }.count }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let snapshot = state.withLock { state in
            state.calls.append((method, params))
            return state
        }
        do {
            switch method {
            case FedOperation.pageBundle.rawValue:
                return try snapshot.pageBundleResult.get()
            case FedOperation.artifactStat.rawValue:
                return try await stat(params["artifactId"] as? String ?? "", snapshot)
            case FedOperation.artifactReadRange.rawValue:
                return try await range(params, snapshot)
            default:
                throw ManagementCallError(message: "unexpected \(method)")
            }
        } catch is CancellationError {
            state.withLock { $0.cancellations += 1 }
            throw CancellationError()
        }
    }

    private func stat(_ id: String, _ snapshot: State) async throws -> Data {
        state.withLock {
            $0.statsInFlight += 1
            $0.maximumStatsInFlight = max($0.maximumStatsInFlight, $0.statsInFlight)
        }
        defer { state.withLock { $0.statsInFlight -= 1 } }
        while state.withLock({ $0.holdStats }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        if snapshot.statDelay > .zero { try await Task.sleep(for: snapshot.statDelay) }
        guard let data = snapshot.artifacts[id] else {
            throw ManagementCallError(message: "artifact.stat: unknown", code: "artifact_unknown")
        }
        let digest = snapshot.statDigestOverride[id] ?? PageStandIn.sha256(data)
        return Data(#"{"size": \#(data.count), "sealed": true, "sha256": "\#(digest)", "mime": "text/plain", "title": "\#(id)"}"#.utf8)
    }

    private func range(_ params: [String: any Sendable], _ snapshot: State) async throws -> Data {
        if snapshot.rangeDelay > .zero { try await Task.sleep(for: snapshot.rangeDelay) }
        let id = params["artifactId"] as? String ?? ""
        let offset = params["offset"] as? Int ?? 0
        let length = params["length"] as? Int ?? 0
        guard let data = snapshot.artifacts[id] else {
            throw ManagementCallError(message: "artifact.read_range: unknown", code: "artifact_unknown")
        }
        var page = Data(data[min(offset, data.count)..<min(offset + length, data.count)])
        let corrupt = state.withLock { state -> Bool in
            guard let left = state.corruptReads[id], left > 0 else { return false }
            if offset + length >= data.count { state.corruptReads[id] = left - 1 }
            return true
        }
        if corrupt, !page.isEmpty { page[page.startIndex] ^= 0xFF }
        if let extra = snapshot.overDeliver[id] { page.append(Data(repeating: 0x41, count: extra)) }
        return page
    }
}

/// A web view request as the loader sees it, recording every answer and
/// whether any arrived after the web view stopped it.
@MainActor
final class RecordingPageRequest: PageResourceRequest {
    let url: URL?
    private(set) var responses: [PageResourceResponse] = []
    private(set) var failures: [any Error] = []
    private(set) var isStopped = false
    private(set) var touchedAfterStop = false

    init(_ url: URL?) { self.url = url }
    convenience init(_ string: String) { self.init(URL(string: string)) }

    var answerCount: Int { responses.count + failures.count }

    func stop(in loader: PageResourceLoader) {
        isStopped = true
        loader.stop(self)
    }

    func respond(_ response: PageResourceResponse) {
        if isStopped { touchedAfterStop = true }
        responses.append(response)
    }

    func fail(_ error: any Error) {
        if isStopped { touchedAfterStop = true }
        failures.append(error)
    }
}

/// Waits, up to `timeout`, for `condition` to hold. Answers whether it did.
@MainActor
func pageEventually(timeout: Duration = .seconds(15), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

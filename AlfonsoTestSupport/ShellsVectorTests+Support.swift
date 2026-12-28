import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// AFT's `shells/v1` samples, copied byte for byte from aft's tag
/// `shells-v1-samples-3` (pinned in project.yml, which checks every file
/// against the tag). The folder's README.md is the contract.
enum ShellsSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("shells-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func object(_ name: String) throws -> Any {
        try JSONSerialization.jsonObject(with: data(name))
    }

    static func bytes(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }

    /// One `shells.list` reply as the phone receives it: the Response
    /// envelope `{"result": …}` through the client's own reply decoder.
    static func listReply(_ reply: Any) throws -> ShellListReply {
        let body = try bytes(["result": reply])
        let result = try FedManagementClient.decodeReply(body: body, method: FedOperation.shellsList.rawValue)
        return try ShellsWire.decoder().decode(ShellListReply.self, from: result)
    }

    static func stopExchanges() throws -> [(taskID: String, request: NSDictionary, body: Data, reply: ShellStopReply)] {
        let file = try #require(try object("stop.json") as? [[String: Any]])
        return try file.map { exchange in
            #expect(exchange["method"] as? String == FedOperation.shellsStop.rawValue)
            let request = try #require(exchange["request"] as? NSDictionary)
            let envelope = try bytes(["result": try #require(exchange["reply"])])
            let body = try FedManagementClient.decodeReply(body: envelope, method: FedOperation.shellsStop.rawValue)
            return (try #require(request["task_id"] as? String), request, body, try ShellStopReply.read(body))
        }
    }

    /// One StreamData payload as a watch hands it on.
    static func notice(_ payload: Any, method: FedOperation) throws -> Data {
        FedManagementWatch.normalised(
            try bytes(payload), verbatim: FedManagementClient.verbatimReplyOperations.contains(method.rawValue))
    }

    static func watchNotices() throws -> [Data] {
        let file = try #require(try object("watch.json") as? [String: Any])
        let reply = try #require(file["reply"] as? [Any])
        return try reply.map { try notice($0, method: .shellsWatch) }
    }

    /// The StreamData payloads of one of the four `shells.output`
    /// subscriptions, as its watch hands them on.
    static func outputNotices(_ index: Int) throws -> [Data] {
        let file = try #require(try object("output.json") as? [[String: Any]])
        let reply = try #require(file[index]["reply"] as? [Any])
        return try reply.map { try notice($0, method: .shellsOutput) }
    }

    /// The four `shells.output` subscriptions: each request and its entries.
    static func outputs() throws -> [(request: [String: Any], entries: [ShellOutputEntry])] {
        let file = try #require(try object("output.json") as? [[String: Any]])
        return try file.map { subscription in
            let request = try #require(subscription["request"] as? [String: Any])
            let reply = try #require(subscription["reply"] as? [Any])
            let entries = try reply.map {
                try ShellsWire.decoder().decode(ShellOutputEntry.self, from: try notice($0, method: .shellsOutput))
            }
            return (request, entries)
        }
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The request bodies, exactly as the phone sends them: the client's own
/// wire conversion, with nothing of this device added.
enum ShellsWireBody {
    static func object(_ method: FedOperation, _ params: [String: any Sendable]) throws -> NSDictionary {
        let wire = try FedManagementClient.wireParams(
            params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method.rawValue)
        return try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? NSDictionary)
    }

    /// `method body`, with the body's keys sorted.
    static func line(_ method: FedOperation, _ params: [String: any Sendable]) throws -> String {
        let body = try JSONSerialization.data(withJSONObject: object(method, params), options: [.sortedKeys])
        return method.rawValue + " " + String(decoding: body, as: UTF8.self)
    }
}

/// A computer serving the Shells operations from canned replies, recording
/// each request's body as the client would send it. Watches are refused
/// unless one is scripted.
actor ShellsStubClient: ManagementClient {
    private let available: Set<String>
    private var listReplies: [Data]
    private var outputReplies: [Data]
    private let detailsReply: Data?
    private let stopReply: (@Sendable () async throws -> Data)?
    private var watches: [[ManagementWatchEvent]]
    /// Each request as `method body`, its body as JSON with sorted keys.
    private(set) var requests: [String] = []

    init(available: Set<String> = Set(FedOperation.allCases.map(\.rawValue)),
         listReplies: [Data] = [], outputReplies: [Data] = [], detailsReply: Data? = nil,
         stopReply: (@Sendable () async throws -> Data)? = nil,
         watches: [[ManagementWatchEvent]] = []) {
        self.available = available
        self.listReplies = listReplies
        self.outputReplies = outputReplies
        self.detailsReply = detailsReply
        self.stopReply = stopReply
        self.watches = watches
    }

    func isOperationAvailable(_ method: String) async -> Bool { available.contains(method) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let operation = try #require(FedOperation(rawValue: method))
        requests.append(try ShellsWireBody.line(operation, params))
        switch operation {
        case .shellsStop:
            if let stopReply { return try await stopReply() }
            throw ManagementCallError(message: "Stop is not scripted", code: "not_scripted")
        case .shellsList where !listReplies.isEmpty:
            return listReplies.count > 1 ? listReplies.removeFirst() : listReplies[0]
        case .shellsOutput where !outputReplies.isEmpty:
            return outputReplies.removeFirst()
        case .agentDetails:
            if let detailsReply { return detailsReply }
            throw ManagementCallError(message: "\(method) is not scripted", code: "not_scripted")
        default:
            throw ManagementCallError(message: "\(method) is not scripted", code: "not_scripted")
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        let operation = try #require(FedOperation(rawValue: method))
        requests.append(try ShellsWireBody.line(operation, params))
        guard !watches.isEmpty else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }
        return ShellsStubWatch(events: watches.removeFirst())
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        throw ManagementCallError(message: "no uploads")
    }

    func uploadPayloadLimit() async throws -> Int { 0 }
}

/// A computer whose catalog lists only `available`.
typealias ShellsCatalogClient = ShellsStubClient

/// A scripted watch: its events, then the stream finishes.
struct ShellsStubWatch: ManagementWatch {
    let events: AsyncStream<ManagementWatchEvent>

    init(events: [ManagementWatchEvent]) {
        self.events = AsyncStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    func cancel() async {}
}

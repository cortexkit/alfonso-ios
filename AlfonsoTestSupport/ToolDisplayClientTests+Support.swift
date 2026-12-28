import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum ToolDisplaySamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-tool-display-v12")
    static func data(_ file: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(file)) }
    static func reply(_ file: String, _ operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: data(file + ".json"), method: operation.rawValue)
    }
    /// The template digest the sample set's own `display.template` request
    /// asks for, so the cache tests follow the set rather than a copied hash.
    static func templateDigest() throws -> String {
        let request = try JSONSerialization.jsonObject(with: data("04-template.request.json")) as? [String: Any]
        let params = request?["params"] as? [String: Any]
        return try #require(params?["digest"] as? String)
    }
    static func calls() throws -> [AgentToolCall] {
        let data = try reply("01-page-with-call-keys", .sessionTranscriptPage)
        return AgentTranscriptDecoder.decode(try ToolDisplayWire.object(data)).messages.flatMap(\.toolCalls)
    }

    /// The edit and the held command are in the first read. The command
    /// finishes in a separate read that returns only that call.
    static func completedCalls() throws -> ToolCallRecordsReply {
        var cache = ToolDisplayCache()
        for sample in ["05-records", "13-records-after-completion"] {
            let response = try ToolDisplayWire.object(reply(sample, .recordedObjects))
            cache.mergeRecords(.decode(response), requested: ["ck_ls", "ck_edit"])
        }
        return cache.recordsReply
    }
}

actor ToolDisplayFake: ManagementClient {
    struct Request: Sendable {
        let operation: String
        let params: [String: any Sendable]
        let bytes: Data
    }
    /// Serves the chat itself. Its calls aren't among `requests`, which are
    /// the ones about tools.
    private let chat: ChatListComputer?
    var requests: [Request] = []
    var responses: [String: [Data]] = [:]
    var holdNextDetail = false
    var detailReadHeld = false
    private var heldDetailRead: CheckedContinuation<Void, Never>?

    init(chat: ChatListComputer? = nil) { self.chat = chat }

    private static let chatMethods = [FedOperation.sessionChatWatch.rawValue, FedOperation.sessionChatRead.rawValue]

    func holdDetail() { holdNextDetail = true }
    func releaseDetail() { heldDetailRead?.resume(); heldDetailRead = nil; detailReadHeld = false }

    func enqueue(_ file: String, for operation: FedOperation) throws {
        responses[operation.rawValue, default: []].append(try ToolDisplaySamples.data(file + ".json"))
    }

    func enqueueBody(_ body: String, for operation: FedOperation) {
        responses[operation.rawValue, default: []].append(Data(body.utf8))
    }

    func record(_ method: String, _ params: [String: any Sendable]) throws {
        let wire = try FedManagementClient.wireParams(params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method)
        let bytes = Data("{\"method\":\"\(method)\",\"params\":".utf8) + (try wire.jsonData()) + Data("}".utf8)
        requests.append(Request(operation: method, params: params, bytes: bytes))
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if let chat, Self.chatMethods.contains(method) { return try await chat.call(method: method, params: params) }
        try record(method, params)
        if var queue = responses[method], !queue.isEmpty {
            let data = queue.removeFirst()
            responses[method] = queue
            if method == FedOperation.sessionToolDetail.rawValue, holdNextDetail {
                holdNextDetail = false
                detailReadHeld = true
                await withCheckedContinuation { heldDetailRead = $0 }
            }
            return try FedManagementClient.decodeReply(body: data, method: method)
        }
        return Data("{}".utf8)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        if let chat, Self.chatMethods.contains(method) { return try await chat.watch(method: method, params: params) }
        throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)
    }

    func count(_ operation: FedOperation) -> Int { requests.filter { $0.operation == operation.rawValue }.count }
}

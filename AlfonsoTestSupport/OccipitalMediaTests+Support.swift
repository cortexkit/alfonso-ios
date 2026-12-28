import Foundation
import ImageIO
import SubcFed
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso

enum ReaderMediaSamples {
    static let root = TestFolders.fixtures.appendingPathComponent("phone-reader-files-v2")
    static func data(_ name: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(name + ".json")) }
    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }
    static func page() throws -> AgentTranscriptPage {
        let bytes = try FedManagementClient.decodeReply(body: data("01-files-newest-page"), method: FedOperation.sessionTranscriptPage.rawValue)
        let normalized = try #require(TranscriptJSONNormalizer.camelize(JSONSerialization.jsonObject(with: bytes)) as? [String: Any])
        let rows = try #require(normalized["messages"] as? [[String: Any]])
        let messages = try rows.map { row in try #require(AgentTranscriptDecoder.message(from: row)) }
        return AgentTranscriptPage(messages: messages, nextBeforeOrdinal: nil, nextBeforeCursor: nil)
    }
    static func digest(_ name: String) throws -> String {
        try #require((object(name + ".request")["params"] as? [String: Any])?["sha256"] as? String)
    }
    static func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    static func originalPNG() throws -> Data {
        let encoded = try #require((object("03-full")["result"] as? [String: Any])?["data"] as? String)
        return try #require(Data(base64Encoded: encoded))
    }
    @MainActor static func rotatedJPEG() throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4), format: format).image { context in
            UIColor.systemRed.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        }
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(image.cgImage), [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return output as Data
    }
    static func expect(_ request: MediaSampleClient.Request, sample: String) throws {
        let expected = try object(sample + ".request")
        #expect(request.module == "occipital")
        #expect(request.method == expected["method"] as? String)
        let actual = try #require(JSONSerialization.jsonObject(with: request.params) as? NSDictionary)
        #expect(actual == expected["params"] as? NSDictionary)
        #expect(!request.onMainThread)
    }
}

actor MediaSampleClient: ModuleRoutingClient {
    struct Request: Sendable { let module: String?; let method: String; let params: Data; let onMainThread: Bool }
    var requests: [Request] = []
    var responses: [Data]
    init(_ names: [String]) throws { responses = try names.map(ReaderMediaSamples.data) }
    init(body: Data) { responses = [body] }
    func call(method: String, params: [String: any Sendable]) async throws -> Data { try record(method, params: params, module: nil) }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data { try record(method, params: params, module: module) }
    private func record(_ method: String, params: [String: any Sendable], module: String?) throws -> Data {
        let wire = try FedManagementClient.wireParams(params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method)
        requests.append(.init(module: module, method: method, params: try wire.jsonData(), onMainThread: Thread.isMainThread))
        guard !responses.isEmpty else { throw CancellationError() }
        let response = responses.count == 1 ? responses[0] : responses.removeFirst()
        return try FedManagementClient.decodeReply(body: response, method: method)
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch { throw CancellationError() }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
}

actor MediaPieceClient: ModuleRoutingClient {
    let bytes: Data
    let mime: String
    let piece: Int
    var offsets: [Int] = []
    var hold = false
    private var waiter: CheckedContinuation<Void, Never>?
    init(bytes: Data, mime: String = "image/png", piece: Int = 1_048_576, hold: Bool = false) {
        self.bytes = bytes; self.mime = mime; self.piece = piece; self.hold = hold
    }
    func release() { hold = false; waiter?.resume(); waiter = nil }
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        guard method == "session.media" else {
            return try JSONSerialization.data(withJSONObject: ["messages": [], "emptyReason": "empty"])
        }
        #expect(method == "session.media" && module == "occipital")
        #expect(params["size"] as? String == "full")
        let offset = params["offset"] as? Int ?? 0
        offsets.append(offset)
        if hold { await withCheckedContinuation { waiter = $0 } }
        let end = min(offset + piece, bytes.count)
        guard offset < end else { throw CancellationError() }
        return try JSONSerialization.data(withJSONObject: ["mime": mime, "size": bytes.count, "offset": offset,
                                                          "data": bytes.subdata(in: offset..<end).base64EncodedString()])
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch { throw CancellationError() }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
}

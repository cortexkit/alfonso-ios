import Foundation
import Testing
import SubcFed
@testable import Alfonso

enum SharedRoomsSamples {
    private static func load(_ path: String) throws -> [String: Any] {
        let url = TestFolders.fixtures.appendingPathComponent("\(path).json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    static func reply(_ path: String) throws -> Data {
        let sample = try load(path)
        let reply = try #require(sample["reply"])
        let value = (reply as? [String: Any])?["result"] ?? reply
        return try JSONSerialization.data(withJSONObject: value)
    }

    static func lifecycle(_ name: String) throws -> Data { try reply("rooms-operator-v1/lifecycle/\(name)") }
    static func desktop(_ name: String) throws -> Data { try reply("desktop-operator-v1/\(name)") }
    static func repair(_ name: String) throws -> Data { try reply("room-repair-v1/\(name)") }

    /// A recorded refusal as the phone reads it: the recorded body goes through
    /// the same reply decoder a computer's answer does, so a refusal carrying a
    /// `detail` object arrives with its code and detail as the app sees them.
    /// Most samples record the refusal under `error`, as the computer's reply
    /// envelope; a recorded desktop error frame records it as the whole `reply`,
    /// a top-level code and message, which the decoder reads as well.
    static func error(_ path: String) throws -> ManagementCallError {
        let sample = try load(path)
        let request = try #require(sample["request"] as? [String: Any])
        let method = try #require(request["method"] as? String)
        let recorded = try refusal(in: sample)
        let code = try #require(recorded["code"] as? String)
        let body: [String: Any] = sample["error"] == nil ? recorded : ["error": recorded]
        do {
            _ = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: body), method: method)
        } catch let refusal as ManagementCallError {
            try #require(refusal.code == code, "\(path) was read with another code: \(String(describing: refusal.code))")
            return refusal
        }
        throw ManagementCallError(message: "\(path) was read as a reply, not a refusal")
    }

    /// The computer's own sentence in a recorded refusal, before the phone's
    /// reader prefixes it with the method and code.
    static func recordedMessage(_ path: String) throws -> String {
        try #require(try refusal(in: load(path))["message"] as? String)
    }

    private static func refusal(in sample: [String: Any]) throws -> [String: Any] {
        let recorded = try #require((sample["error"] ?? sample["reply"]) as? [String: Any])
        _ = try #require(recorded["message"] as? String)
        return recorded
    }

    static func params(_ path: String) throws -> [String: Any] {
        let sample = try load(path)
        let request = try #require(sample["request"] as? [String: Any])
        return try #require(request["params"] as? [String: Any])
    }

    static func notice(_ path: String) throws -> Data {
        let sample = try load(path)
        return try JSONSerialization.data(withJSONObject: try #require(sample["notice"]))
    }

    /// The ordinary room read with one rejected Leave in its pending writes, as
    /// another of the person's devices would leave it.
    static func readWithRejectedLeave(reason: String, sendId: String) throws -> Data {
        var body = try #require(try JSONSerialization.jsonObject(with: try lifecycle("read")) as? [String: Any])
        body["pending"] = [[
            "createdAt": 1_800_000_004_000, "eventId": "ev:leave-from-another-device", "kind": "leave",
            "reason": reason, "sendId": sendId, "state": "rejected",
        ]]
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func readWithNamelessInviteRefusal() throws -> Data {
        let sample = try lifecycle("read-lifecycle-rejected")
        var body = try #require(try JSONSerialization.jsonObject(with: sample) as? [String: Any])
        var rows = try #require(body["pending"] as? [[String: Any]])
        let invite = try #require(rows.firstIndex { $0["kind"] as? String == "invite" })
        rows[invite]["invitee"] = ["agentId": "unnamed-agent"]
        body["pending"] = rows
        return try JSONSerialization.data(withJSONObject: body)
    }
}

@MainActor
final class SharedRoomsClient: ManagementClient {
    struct Request {
        let operation: FedOperation
        let params: [String: any Sendable]
        let tracked: Bool
    }

    var replies: [FedOperation: Data] = [:]
    var failures: [FedOperation: [ManagementCallError]] = [:]
    private var requests: [Request] = []

    var untrackedWrites: [Request] {
        requests.filter { !$0.tracked && $0.operation != .roomsListForUser && $0.operation != .roomsReadForUser }
    }

    func calls(_ operation: FedOperation) -> [Request] { requests.filter { $0.operation == operation } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try serve(method, params: params, tracked: false)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        do {
            return ManagementTrackedReply(body: try serve(method, params: params, tracked: true), effect: nil)
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    private func serve(_ method: String, params: [String: any Sendable], tracked: Bool) throws -> Data {
        let operation = try #require(FedOperation(rawValue: method))
        requests.append(Request(operation: operation, params: params, tracked: tracked))
        if failures[operation]?.isEmpty == false, let failure = failures[operation]?.removeFirst() { throw failure }
        if let reply = replies[operation] { return reply }
        if operation == .roomsMarkRead {
            return try JSONSerialization.data(withJSONObject: ["roomId": params["roomId"] as? String ?? "room"])
        }
        if operation == .roomsAck { return Data("{}".utf8) }
        throw ManagementCallError(message: "No fixture for \(method)")
    }
}

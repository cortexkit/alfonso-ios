import Foundation
@testable import Alfonso

// Older recordings hold what was said and recorded about calls and wakes as
// replies of their own. The app has them from the chat's entries now, which
// carry the same objects, so the recordings still show what each one looks like.

extension FedOperation {
    /// Unwraps a recorded reply as the connection did: its keys stay as they are.
    static var recordedObjects: FedOperation { .sessionToolDetail }
}

extension ToolCallRecordsReply {
    static func decode(_ object: [String: Any]) -> Self {
        var calls: [String: ToolCallRecord] = [:]
        for (key, value) in object["calls"] as? [String: [String: Any]] ?? [:] {
            calls[key] = ToolCallRecord(value)
        }
        return Self(calls: calls)
    }
}

struct SessionNoticesReply: Equatable, Sendable {
    let calls: [String: [SessionNotice]]

    static func decode(_ data: Data) throws -> Self {
        let object = try ToolDisplayWire.object(data)
        let body = object["result"] as? [String: Any] ?? object
        guard let calls = body["calls"] as? [String: [[String: Any]]] else {
            throw ManagementCallError(message: "Invalid notices response")
        }
        return try Self(calls: calls.mapValues { values in
            try values.map { value in
                guard let notice = SessionNotice(value) else { throw ManagementCallError(message: "Invalid notice") }
                return notice
            }
        })
    }
}

struct SessionWakeRecordsReply: Decodable, Equatable, Sendable {
    let messages: [String: SessionWakeRecord]
    let notices: [String: NoticeRecord]

    private enum CodingKeys: String, CodingKey { case messages, notices }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        messages = try fields.decode([String: SessionWakeRecord].self, forKey: .messages)
        notices = ((try? fields.decode([String: OptionalNoticeRecord].self, forKey: .notices)) ?? [:])
            .compactMapValues(\.value)
    }

    private struct Envelope: Decodable { let result: SessionWakeRecordsReply }

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(Envelope.self, from: data) { return envelope.result }
        return try decoder.decode(Self.self, from: data)
    }
}

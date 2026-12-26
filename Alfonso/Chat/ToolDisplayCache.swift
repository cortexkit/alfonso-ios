import CryptoKit
import Foundation

struct ToolDisplayView: Codable, Equatable, Sendable {
    let json: String
    let revision: Int64

    var row: String? { (ToolCallJSON.decode(json) as? [String: Any])?["row"] as? String }
    var page: String? { (ToolCallJSON.decode(json) as? [String: Any])?["page"] as? String }
    var provider: String? { (ToolCallJSON.decode(json) as? [String: Any])?["provider"] as? String }
    var halfOf: ToolViewHalf? {
        let object = ToolCallJSON.decode(json) as? [String: Any]
        guard let half = object?["halfOf"] as? [String: Any], let kind = half["kind"] as? String else { return nil }
        switch kind {
        case "peer_message": return .peerMessage
        case "ask_answer": return .askAnswer
        case "notice": return .notice(family: half["family"] as? String)
        default: return .ordinary
        }
    }

    static func decode(_ object: [String: Any]) -> Self? {
        guard let json = ToolCallJSON.encode(object) else { return nil }
        let revision: Int64
        if let raw = object["templateRevision"] {
            guard let number = raw as? NSNumber, String(cString: number.objCType) != "c",
                  number.doubleValue == Double(number.int64Value) else { return nil }
            revision = number.int64Value
        } else { revision = 0 }
        guard revision >= 0 else { return nil }
        return Self(json: json, revision: revision)
    }
}

/// The transcript card a tool row accompanies. Unknown future kinds deliberately
/// remain ordinary rows instead of inheriting a tool name's visibility rule.
enum ToolViewHalf: Equatable, Hashable, Sendable {
    case peerMessage
    case askAnswer
    case notice(family: String?)
    case ordinary
}

/// What a chat has of its tools' views and its calls' records. Only answers are
/// kept: what is missing is asked for again.
struct ToolDisplayCache: Equatable, Sendable {
    var views: [String: ToolDisplayView] = [:]
    var templates: [String: String] = [:]
    var records: [String: String] = [:]
    var completions: [String: String] = [:]
    var detailsAvailable: Set<String> = []
    /// How long the row of a finished call waits for its record. The record comes
    /// with the call's entry in the chat, often a moment after the call's end.
    var loadingWindowMs: Int64 = 5_000
    var failedRowInputs: Set<String>?
    // Held bodies stay usable until a read against the newer view answers.
    var pendingRecordRefreshes: [String: Int64]?
    /// Start records of calls that have no record yet.
    var starts: [String: String] = [:]

    var recordsReply: ToolCallRecordsReply {
        let keys = Set(records.keys).union(completions.keys).union(detailsAvailable).union(starts.keys)
        return ToolCallRecordsReply(calls: Dictionary(uniqueKeysWithValues: keys.map {
            ($0, ToolCallRecord(record: records[$0], completion: completions[$0], hasDetail: detailsAvailable.contains($0),
                                start: starts[$0]))
        }))
    }

    func recordsReply(for key: String?) -> ToolCallRecordsReply {
        guard let key, records[key] != nil || completions[key] != nil || detailsAvailable.contains(key)
                || starts[key] != nil else {
            return ToolCallRecordsReply()
        }
        return ToolCallRecordsReply(calls: [key: ToolCallRecord(record: records[key], completion: completions[key],
                                     hasDetail: detailsAvailable.contains(key), start: starts[key])])
    }

    func recordsReply(for keys: Set<String>) -> ToolCallRecordsReply {
        var reply = ToolCallRecordsReply()
        for key in keys {
            let record = records[key]
            let completion = completions[key]
            let hasDetail = detailsAvailable.contains(key)
            let start = starts[key]
            if record != nil || completion != nil || hasDetail || start != nil {
                reply.calls[key] = ToolCallRecord(record: record, completion: completion, hasDetail: hasDetail, start: start)
            }
        }
        return reply
    }

    mutating func mergeViews(_ data: Data, requested: Set<String>) throws -> Set<String> {
        let object = try ToolDisplayWire.object(data)
        guard let answers = object["views"] as? [String: Any] else {
            throw ManagementCallError(message: "Invalid tool views response")
        }
        var unavailable = Set<String>()
        for pin in requested {
            // Held pins are omitted from the reply, not served a second time.
            if answers[pin] == nil, views[pin] != nil { continue }
            if let value = answers[pin] as? [String: Any], let view = ToolDisplayView.decode(value) {
                if view.revision >= (views[pin]?.revision ?? -1) { views[pin] = view }
            } else if let status = answers[pin] as? String, status == "held" {
                continue
            } else {
                unavailable.insert(pin)
            }
        }
        return unavailable
    }

    mutating func mergeRecords(_ reply: ToolCallRecordsReply, requested: Set<String>, replacing: Set<String> = []) {
        for (key, value) in reply.calls where requested.contains(key) {
            if let record = value.record, records[key] == nil || replacing.contains(key) { records[key] = record }
            if let completion = value.completion, completions[key] == nil || replacing.contains(key) { completions[key] = completion }
            if value.hasDetail { detailsAvailable.insert(key) }
            // A start record is shown only until the record arrives, and a
            // late one never replaces a record already held.
            if records[key] != nil {
                starts.removeValue(forKey: key)
            } else if let start = value.start {
                starts[key] = start
            }
        }
    }

    mutating func insertTemplate(_ data: Data, digest: String) throws {
        let object = try ToolDisplayWire.object(data)
        guard let template = object["template"] as? [String: Any],
              let json = ToolCallJSON.encode(template), Self.digest(json) == digest else {
            throw ManagementCallError(message: "Invalid tool template digest")
        }
        templates[digest] = json
    }

    private static let hex = Array("0123456789abcdef".utf8)

    static func digest(_ canonicalJSON: String) -> String {
        let hash = SHA256.hash(data: Data(canonicalJSON.utf8))
        var bytes = Array("sha256:".utf8)
        bytes.reserveCapacity(bytes.count + 2 * SHA256.Digest.byteCount)
        for byte in hash {
            bytes.append(hex[Int(byte >> 4)])
            bytes.append(hex[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func retaining(_ calls: [AgentToolCall]) -> Self {
        retaining(pins: Set(calls.compactMap(\.schemaPin)), keys: Set(calls.compactMap(\.callKey)))
    }

    func retaining(pins: Set<String>, keys: Set<String>) -> Self {
        var copy = self
        copy.views = views.filter { pins.contains($0.key) }
        let digests = Set(copy.views.values.flatMap { [$0.row, $0.page].compactMap { $0 } })
        copy.templates = templates.filter { digests.contains($0.key) }
        copy.records = records.filter { keys.contains($0.key) }
        copy.completions = completions.filter { keys.contains($0.key) }
        copy.detailsAvailable.formIntersection(keys)
        copy.pendingRecordRefreshes = pendingRecordRefreshes?.filter { keys.contains($0.key) }
        copy.starts = starts.filter { keys.contains($0.key) }
        return copy
    }
}


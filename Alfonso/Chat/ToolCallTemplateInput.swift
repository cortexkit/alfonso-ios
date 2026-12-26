import CoreFoundation
import Foundation

enum ToolCallPhase: String, Sendable {
    case running, answered, unanswered

    static func decode(_ raw: Any?, status: Any?) -> Self? {
        if let raw = raw as? String { return Self(rawValue: raw) }
        switch status as? String {
        case "completed": return .answered
        case "running": return .running
        case "unanswered": return .unanswered
        default: return nil
        }
    }
}

/// JSON text is the template engine's input format. Keep provider keys opaque:
/// normalizing them would change the data that the provider's template reads.
enum ToolCallJSON {
    static func encode(_ value: Any) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(_ text: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
    }
}

/// `start` is what the provider knew when the call started. It is served only
/// while the call has no record, is never stored on disk, and a record always
/// takes its place.
struct ToolCallRecord: Equatable, Sendable {
    var record: String?
    var completion: String?
    var hasDetail: Bool
    var start: String? = nil
}

extension ToolCallRecord {
    init(_ value: [String: Any]) {
        self.init(record: (value["record"] as? [String: Any]).flatMap(ToolCallJSON.encode),
                  completion: (value["completion"] as? [String: Any]).flatMap(ToolCallJSON.encode),
                  hasDetail: value["detail"] as? Bool ?? false,
                  start: (value["start"] as? [String: Any]).flatMap(ToolCallJSON.encode))
    }
}

/// A tool's byte counts, image dimensions and live write sequence numbers
/// are whole JSON numbers. Do not silently coerce a Boolean or round a fraction.
enum ToolUnsignedInteger {
    static func decode(_ raw: Any?) -> Int64? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let type = String(cString: number.objCType)
        guard type != "d", type != "f", number.doubleValue >= 0,
              number.doubleValue == Double(number.int64Value) else { return nil }
        return number.int64Value
    }
}

/// A file on the selected tool's result, not a file elsewhere in the message.
/// Templates receive the digest and metadata, never a path or the file bytes.
struct ToolResultFile: Hashable, Sendable {
    let id: String
    let mime: String
    let bytes: Int64?
    let width: Int64?
    let height: Int64?

    init?(_ raw: Any) {
        guard let file = raw as? [String: Any], file["type"] as? String == "file",
              let digest = file["sha256"] as? String, OccipitalMedia.isDigest(digest),
              let type = file["mime"] as? String, !type.isEmpty else { return nil }
        id = digest
        mime = type
        bytes = ToolUnsignedInteger.decode(file["byteCount"])
        width = ToolUnsignedInteger.decode(file["width"]).flatMap { $0 > 0 ? $0 : nil }
        height = ToolUnsignedInteger.decode(file["height"]).flatMap { $0 > 0 ? $0 : nil }
    }

    var templateValue: [String: Any] {
        var fields: [String: Any] = ["id": id, "mime": mime]
        fields["bytes"] = bytes
        fields["width"] = width
        fields["height"] = height
        return fields
    }
}

extension AgentToolCall {
    /// A template can name a digest, but only the selected call's exact
    /// result can supply a file. Never mix a keyed call and an unkeyed one.
    func files(for row: AgentToolCall) -> [ToolResultFile] {
        guard name == row.name, callKey == row.callKey else { return [] }
        if callKey == nil {
            guard let callID, let messageOrdinal,
                  callID == row.callID, messageOrdinal == row.messageOrdinal else { return [] }
        }
        return resultFiles
    }
}

/// What is recorded about calls. Its dictionary keys are call keys, never chip
/// indices or tool names; identical invocations can have different data.
struct ToolCallRecordsReply: Equatable, Sendable {
    var calls: [String: ToolCallRecord] = [:]
}

/// The detail response has no key of its own. Retain the requested key so a late
/// response cannot attach to a different call's page.
struct ToolCallDetailReply: Equatable, Sendable {
    var callKey: String
    var detail: String?

    static func decode(_ object: [String: Any], callKey: String) -> Self {
        Self(callKey: callKey, detail: (object["detail"] as? [String: Any]).flatMap(ToolCallJSON.encode))
    }
}

/// One evaluation's arguments. Building this value performs no reads and makes
/// no presentation decision; the transcript continues to draw ordinary chips.
struct ToolCallTemplateInput: Equatable, Sendable {
    var input: String
    var inputTruncatedFields: [String]
    var view: String
    var nowMs: UInt64
    var zone: String
    var notice = false

    static func row(
        for call: AgentToolCall, records: ToolCallRecordsReply = .init(),
        nowMs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000),
        zone: String = TimeZone.current.identifier
    ) -> Self? {
        guard call.schemaPin != nil, let input = call.input else { return nil }
        return make(call: call, input: input, truncatedFields: call.inputTruncatedFields,
                    records: records, page: false, detail: nil, output: nil, nowMs: nowMs, zone: zone)
    }

    /// A page needs matching whole arguments, normally from the exact transcript read.
    /// A running call can also supply a whole object the display stream held without cuts.
    static func page(
        for call: AgentToolCall, wholeCall: AgentToolCall, records: ToolCallRecordsReply = .init(),
        detail: ToolCallDetailReply? = nil,
        reads: [String: ToolPageReads.Value] = [:],
        nowMs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000),
        zone: String = TimeZone.current.identifier
    ) -> Self? {
        let matches: Bool
        if let key = call.callKey, wholeCall.callKey != nil {
            matches = wholeCall.callKey == key
        } else {
            matches = call.callID != nil && call.callID == wholeCall.callID
                && call.messageOrdinal != nil && call.messageOrdinal == wholeCall.messageOrdinal
        }
        guard call.schemaPin != nil, matches, !wholeCall.argumentsTruncated,
              let arguments = ToolCallJSON.decode(wholeCall.argumentsJSON) as? [String: Any],
              let input = ToolCallJSON.encode(arguments) else { return nil }
        var resolved = call
        resolved.phase = wholeCall.phase ?? call.phase
        resolved.startedAtMs = wholeCall.startedAtMs ?? call.startedAtMs
        resolved.finishedAtMs = wholeCall.finishedAtMs ?? call.finishedAtMs
        resolved.resultIsError = wholeCall.resultIsError ?? call.resultIsError
        resolved.outputBytes = wholeCall.outputBytes ?? call.outputBytes
        resolved.unanswered = wholeCall.unanswered ?? call.unanswered
        resolved.output = wholeCall.output ?? call.output
        resolved.outputWasTruncated = wholeCall.outputWasTruncated || call.outputWasTruncated
        resolved.resultFiles = wholeCall.files(for: call)
        let matching = detail?.callKey == call.callKey ? detail : nil
        return make(call: resolved, input: input, truncatedFields: [], records: records, page: true,
                    detail: matching?.detail, reads: reads, output: wholeCall.output, nowMs: nowMs, zone: zone)
    }

    private static func make(
        call: AgentToolCall, input: String, truncatedFields: [String], records: ToolCallRecordsReply,
        page: Bool, detail: String?, reads: [String: ToolPageReads.Value] = [:],
        output: String?, nowMs: UInt64, zone: String
    ) -> Self? {
        let held = call.callKey.flatMap { records.calls[$0] }
        let null = NSNull()
        var view: [String: Any] = [
            "call": [
                "phase": phase(for: call).rawValue,
                "startedAtMs": call.startedAtMs as Any? ?? null,
                "finishedAtMs": call.finishedAtMs as Any? ?? null,
                "isError": call.resultIsError as Any? ?? null,
                "outputBytes": call.outputBytes as Any? ?? null,
                "unanswered": call.unanswered as Any? ?? null,
            ],
            "record": held?.record.flatMap(ToolCallJSON.decode) ?? null,
            "completion": held?.completion.flatMap(ToolCallJSON.decode) ?? null,
            // A record replaces the start record, even when both are held.
            "start": (held?.record == nil ? held?.start.flatMap(ToolCallJSON.decode) : nil) ?? null,
        ]
        if page {
            view["detail"] = detail.flatMap(ToolCallJSON.decode) ?? null
            // The page templates of today's modules may name it, but no computer has ever sent one.
            view["live"] = null
            view["output"] = output as Any? ?? null
            view["reads"] = reads.isEmpty ? null : reads.mapValues(\.templateValue) as Any
            view["media"] = call.resultFiles.map(\.templateValue)
        }
        guard let viewJSON = ToolCallJSON.encode(view) else { return nil }
        return Self(input: input, inputTruncatedFields: truncatedFields, view: viewJSON, nowMs: nowMs, zone: zone)
    }

    private static func phase(for call: AgentToolCall) -> ToolCallPhase {
        if let explicit = call.phase { return explicit }
        if call.unanswered != nil { return .unanswered }
        // A stored result can exist without call timing, and a finish time alone carries no result.
        if call.outputBytes != nil || call.output != nil || call.outputWasTruncated { return .answered }
        return .running
    }
}

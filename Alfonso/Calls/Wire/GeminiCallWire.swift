import Foundation
import SubcFed

enum GeminiCallWire {
    static let liveProtocol = "gemini_live"
    static let argumentByteLimit = 65_536
    static let paramsByteLimit = 3_145_728
    static let reportByteLimit = 262_144
    static let endByteLimit = 1_048_576
    static let textByteLimit = 16_384

    enum RequestError: Error, Equatable {
        case invalidFields, unrepresentable, oversized
    }

    struct Pass: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        let token: String
        let tokenRef: String
        let interactionID: String
        let expiresAtMs: UInt64
        // The reply may omit this member, but the phone cannot post without it.
        let connectURL: URL?

        var description: String { "Gemini call pass (redacted)" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .struct) }
    }

    struct ToolResult: Sendable, Equatable {
        let text: String
        let isError: Bool
    }

    struct TranscriptLine: Sendable {
        enum Speaker: String, Sendable { case person, voice }
        let lineID: String
        let speaker: Speaker
        let text: String
    }

    struct Report: Sendable {
        let seq: UInt64
        let usage: [FedJSONObject]
        let transcript: [TranscriptLine]
        let said: [String]
    }

    enum WatchEvent: Sendable, Equatable {
        /// `told` is the computer's own reason, only to be said.
        case started, ended(cause: VoiceServiceCause?, told: RefusalReason? = nil), say(id: String, text: String), other
    }

    struct Refusal: Error, Equatable {
        enum RefusalClass: Equatable, Sendable {
            case transient, permanent, unknown(String)
        }

        let code: String
        let refusalClass: RefusalClass?
        let reason: String?
        let cardID: String?
        /// The computer's own reason, only to be said. What the app does goes by the code.
        var told: RefusalReason? = nil

        var serviceCause: VoiceServiceCause? {
            VoiceServiceCause.read(code: code, reason: reason, hasApprovalCard: cardID != nil)
        }

        var firstTokenMayHaveBoundCall: Bool {
            switch code {
            case "protocol_unsupported", "front_unavailable", "unknown_agent", "invalid_params",
                 "spend_limit_reached", "routing_refused", "call_id_reuse", VoiceRefusal.localOnlyCode: false
            default: true
            }
        }

        /// Whether the call goes on with the pass it has, and asks again.
        var canRetryRenewal: Bool {
            switch code {
            // Only the renewal was refused. The permission that the running
            // call already has stays valid until it runs out.
            case "routing_refused": true
            case "admission_lapsed", "spend_limit_reached", "protocol_unsupported", "front_unavailable", "call_id_reuse":
                false
            default:
                refusalClass == .transient
            }
        }
    }

    // The caller must prove the live catalog before sending this query. The
    // offer has no fallback protocol and is identical for a matching renewal.
    static func tokenParams(agentID: String, callID: String, decisionID: String,
                            model: String) throws -> [String: any Sendable] {
        let params: [String: any Sendable] = ["agent_id": agentID, "call_id": callID, "purpose": "voice_front",
            "decision_id": decisionID, "model": model, "protocols": [liveProtocol]]
        _ = try checkedParams(params, operation: .realtimeToken, limit: paramsByteLimit)
        return params
    }

    static func callStartedParams(callID: String, pass: Pass) throws -> [String: any Sendable] {
        let params = RealtimeWire.callStartedParams(callID: callID, tokenRef: pass.tokenRef,
                                                    vendorSessionID: pass.interactionID)
        _ = try checkedParams(params, operation: .realtimeCallStarted, limit: paramsByteLimit)
        return params
    }

    static func watchParams(callID: String) throws -> [String: any Sendable] {
        let params = RealtimeWire.callParams(callID: callID)
        _ = try checkedParams(params, operation: .realtimeWatch, limit: paramsByteLimit)
        return params
    }

    /// `asksForStoredResult` marks a repeat after the call's 15 seconds. The
    /// computer runs nothing for it: it gives the id's first result once more.
    static func toolCallParams(
        callID: String, toolCallID: String, name: String, arguments: FedJSONObject, elapsedMs: UInt64,
        asksForStoredResult: Bool = false
    ) throws -> [String: any Sendable] {
        guard (1...256).contains(toolCallID.utf8.count), !name.isEmpty, elapsedMs < 15_000 || asksForStoredResult else {
            throw RequestError.invalidFields
        }
        let members = arguments.dictionary.mapValues(sendable)
        let snapshot: FedJSONObject
        do { snapshot = try FedJSONObject.snapshot(members) }
        catch { throw RequestError.unrepresentable }
        guard snapshot == arguments else { throw RequestError.unrepresentable }
        guard try snapshot.jsonData().count <= argumentByteLimit else { throw RequestError.oversized }
        let params: [String: any Sendable] = ["call_id": callID, "tool_call_id": toolCallID, "name": name,
            "arguments": members, "elapsed_ms": elapsedMs]
        let encoded = try checkedParams(params, operation: .realtimeToolCall, limit: paramsByteLimit)
        guard encoded["arguments"] == .object(arguments) else { throw RequestError.unrepresentable }
        return params
    }

    static func callReportParams(callID: String, report: Report) throws -> [String: any Sendable] {
        let body = try reportBody(report)
        let params = try checkedReport(callID: callID, report: report, body: body)
        // A unit accepted into an ordinary report must remain representable
        // inside the deeper final envelope even if it is never acknowledged.
        _ = try checkedFinal(callID: callID, reports: [report], bodies: [body])
        return params
    }

    static func callEndedParams(callID: String, reports: [Report]? = nil) throws -> [String: any Sendable] {
        guard let reports else {
            let params = RealtimeWire.callParams(callID: callID)
            _ = try checkedParams(params, operation: .realtimeCallEnded, limit: endByteLimit)
            return params
        }
        guard reports.count <= 64 else { throw RequestError.invalidFields }
        let bodies = try reports.map(reportBody)
        for (report, body) in zip(reports, bodies) { _ = try checkedReport(callID: callID, report: report, body: body) }
        return try checkedFinal(callID: callID, reports: reports, bodies: bodies)
    }

    // MARK: Replies

    /// Validates a pass for the routed `model` against the attempt's projected
    /// epoch time. The caller derives that time from the original
    /// wall/monotonic anchor.
    static func token(_ data: Data, model: String, nowEpochMs: UInt64, interactionID: String? = nil) throws -> Pass {
        let object = try CallsStrictReply.object(data)
        guard object["protocol"] == .string(liveProtocol), object["provider"] == .string(GeminiRouteReader.provider),
              object["model"] == .string(model),
              case let .string(id)? = object["interaction_id"], !id.isEmpty,
              id.utf8.elementsEqual((interactionID ?? id).utf8),
              case let .integer(expiry)? = object["expires_at_ms"], UInt64(expiry) > nowEpochMs,
              case let .string(token)? = object["token"], !token.isEmpty,
              case let .string(tokenRef)? = object["token_ref"], !tokenRef.isEmpty else { throw CallsStrictReply.malformed }
        return Pass(token: token, tokenRef: tokenRef, interactionID: id, expiresAtMs: UInt64(expiry),
                    connectURL: try CallsStrictReply.connectURL(object["connect_url"]))
    }

    static func callStarted(_ data: Data, callID: String, interactionID: String) throws {
        let object = try CallsStrictReply.object(data)
        guard matches(object["call_id"], callID), matches(object["vendor_session_id"], interactionID) else {
            throw CallsStrictReply.malformed
        }
    }

    static func reportAck(_ data: Data, expectedSeq: UInt64) throws -> UInt64 {
        let object = try CallsStrictReply.object(data)
        guard case let .integer(seq)? = object["acked_seq"], seq > 0, UInt64(seq) == expectedSeq else {
            throw CallsStrictReply.malformed
        }
        return expectedSeq
    }

    static func toolResult(_ data: Data) throws -> ToolResult {
        let object = try CallsStrictReply.object(data)
        guard case let .string(text)? = object["result"], text.utf8.count <= textByteLimit,
              case let .boolean(isError)? = object["is_error"] else { throw CallsStrictReply.malformed }
        return ToolResult(text: text, isError: isError)
    }

    @discardableResult
    static func callEnded(_ data: Data, callID: String) throws -> VoiceRefusal? {
        let object = try CallsStrictReply.object(data)
        guard matches(object["call_id"], callID), object["status"] == .string("ended") else {
            throw CallsStrictReply.malformed
        }
        return terminalFailure(object)
    }

    static func watchEvent(_ data: Data, callID: String) throws -> WatchEvent {
        let object = try CallsStrictReply.object(data)
        guard matches(object["call_id"], callID), case let .string(type)? = object["type"],
              case .integer? = object["at_ms"] else { throw CallsStrictReply.malformed }
        switch type {
        case "started": return .started
        case "ended":
            let failure = terminalFailure(object)
            return .ended(cause: failure?.endingCause, told: failure?.told)
        case "say":
            guard case let .string(id)? = object["say_id"], validSayID(id),
                  case let .string(text)? = object["text"], text.utf8.count <= textByteLimit else {
                throw CallsStrictReply.malformed
            }
            return .say(id: id, text: text)
        default: return .other
        }
    }

    static func refusal(_ error: any Error) -> Refusal? {
        if let tracked = error as? ManagementTrackedCallError { return refusal(tracked.underlying) }
        let underlying = error.unwrappingUndispatched
        guard underlying.managementModuleSource?.moduleID == VoiceWire.mediaModule,
              case let .moduleError(code, _, _, detail)? = underlying.managementFedFailure else { return nil }
        let members: FedJSONObject? = if case let .object(object)? = detail { object } else { nil }
        let refusalClass: Refusal.RefusalClass? = switch string(members?["class"]) {
        case "transient": .transient
        case "permanent": .permanent
        case let value?: .unknown(value)
        case nil: nil
        }
        return Refusal(code: code, refusalClass: refusalClass, reason: string(members?["reason"]),
                       cardID: code == VoiceRefusal.spendingLimitCode ? string(members?["card_id"]) : nil,
                       told: RefusalReason(underlying, from: VoiceWire.mediaModule))
    }

    private static func terminalFailure(_ object: FedJSONObject) -> VoiceRefusal? {
        guard case let .object(failure)? = object["failure"], let code = string(failure["code"]) else { return nil }
        let reason: String? = if case let .object(detail)? = failure["detail"] { string(detail["reason"]) } else { nil }
        // An end has its causes beside the failure.
        let causes = Trouble.Causes(detail: .object(object), message: string(failure["message"]))
        return VoiceRefusal(code: code, reason: reason, told: causes.map { RefusalReason(causes: $0, module: VoiceWire.mediaModule) })
    }

    private static func string(_ value: FedJSONValue?) -> String? {
        if case let .string(text)? = value { return text }
        return nil
    }

    private static func matches(_ value: FedJSONValue?, _ expected: String) -> Bool {
        guard let text = string(value) else { return false }
        return text.utf8.elementsEqual(expected.utf8)
    }

    private static func validSayID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy { (0x21...0x7e).contains($0) }
    }

    // MARK: Validation at the real parameter encoder

    private static func reportBody(_ report: Report) throws -> [String: any Sendable] {
        guard report.seq > 0, report.usage.count <= 64, report.transcript.count <= 256,
              report.said.allSatisfy(validSayID), report.transcript.allSatisfy({
                  (1...128).contains($0.lineID.utf8.count) && $0.text.utf8.count <= textByteLimit
              }) else { throw RequestError.invalidFields }
        let usage = report.usage.map { $0.dictionary.mapValues(sendable) }
        let transcript = report.transcript.map { ["line_id": $0.lineID, "speaker": $0.speaker.rawValue, "text": $0.text] }
        return ["seq": report.seq, "usage": usage, "transcript": transcript, "said": report.said]
    }

    private static func checkedReport(
        callID: String, report: Report, body: [String: any Sendable]
    ) throws -> [String: any Sendable] {
        var params = body
        params["call_id"] = callID
        let encoded = try checkedParams(params, operation: .realtimeCallReport, limit: reportByteLimit)
        guard encoded["usage"] == .array(report.usage.map(FedJSONValue.object)) else {
            throw RequestError.unrepresentable
        }
        return params
    }

    private static func checkedFinal(
        callID: String, reports: [Report], bodies: [[String: any Sendable]]
    ) throws -> [String: any Sendable] {
        let final: [String: any Sendable] = ["reports": bodies]
        let params: [String: any Sendable] = ["call_id": callID, "final": final]
        let encoded = try checkedParams(params, operation: .realtimeCallEnded, limit: endByteLimit)
        guard case let .object(finalObject)? = encoded["final"],
              case let .array(entries)? = finalObject["reports"], entries.count == reports.count else {
            throw RequestError.unrepresentable
        }
        for (entry, report) in zip(entries, reports) {
            guard case let .object(members) = entry, members["usage"] == .array(report.usage.map(FedJSONValue.object)) else {
                throw RequestError.unrepresentable
            }
        }
        return params
    }

    private static func checkedParams(
        _ params: [String: any Sendable], operation: FedOperation, limit: Int
    ) throws -> FedJSONObject {
        let wire: FedJSONObject
        let count: Int
        do {
            wire = try FedManagementClient.wireParams(params, harness: "", sessionID: "", callerDirectory: "",
                                                       method: operation.rawValue)
            count = try wire.jsonData().count
        } catch { throw RequestError.unrepresentable }
        guard Set(wire.keys) == Set(params.keys) else { throw RequestError.unrepresentable }
        guard count <= limit else { throw RequestError.oversized }
        return wire
    }

    // Convert only a value already read by SubcFed's strict parser. There is
    // no Foundation number cast that can reinterpret zero or one as a Bool.
    private static func sendable(_ value: FedJSONValue) -> any Sendable {
        switch value {
        case .null: NSNull()
        case .boolean(let value): value
        case .string(let value): value
        case .integer(let value): value
        case .number(let value): value
        case .array(let values): values.map(sendable)
        case .object(let object): object.dictionary.mapValues(sendable)
        }
    }
}

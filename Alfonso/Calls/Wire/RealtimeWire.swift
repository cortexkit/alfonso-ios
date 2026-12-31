import Foundation
import SubcFed

/// What Gemini and GPT-Live calls share on the wire: the routing and token
/// methods, and the request bodies both kinds build alike.
enum RealtimeWire {
    enum Method {
        static let select = FedOperation.routeSelect.rawValue
        static let token = FedOperation.realtimeToken.rawValue
    }

    // MARK: Requests

    /// What Voice and Media provides from the version on that takes `languages` with a token request. An earlier one refuses the member.
    static let takesLanguage = "realtime-languages/v1"

    /// A token request that also says in which language the voice begins: the first one that the phone is set to, without its region. The
    /// voice follows the person into any other one.
    static func saying(language preferred: String? = Locale.preferredLanguages.first, in params: [String: any Sendable],
                       takesLanguage: Bool) -> [String: any Sendable] {
        guard takesLanguage, let code = preferred.flatMap({ Locale.Language(identifier: $0).languageCode?.identifier }) else { return params }
        return params.merging(["languages": [code]]) { $1 }
    }

    static func callStartedParams(callID: String, tokenRef: String, vendorSessionID: String) -> [String: any Sendable] {
        ["call_id": callID, "token_ref": tokenRef, "vendor_session_id": vendorSessionID]
    }

    /// The body of `realtime.call_ended` and `realtime.watch`.
    static func callParams(callID: String) -> [String: any Sendable] {
        ["call_id": callID]
    }
}

enum RealtimeWireError: Error, Equatable {
    case malformed
}

/// A refusal from colliculus or routing, as calls read it: the code and
/// the detail members they act on. Server message text is never kept.
struct RealtimeRefusal: Error, Equatable {
    let code: String
    var transient = false
    var retryAfterMs: Int?
    var routingCode: String?
    var reason: String?
    var cardID: String?
    /// The computer's own reason, only to be said. What the app does goes by the code.
    var told: RefusalReason?

    var serviceCause: VoiceServiceCause? {
        VoiceServiceCause.read(code: code, reason: reason, hasApprovalCard: cardID != nil)
    }

    /// The codes colliculus marks transient for a key.
    static let transientCodes: Set<String> = ["realtime_lane_full", "vendor_unavailable"]

    var isTransient: Bool { transient || Self.transientCodes.contains(code) }

    /// Decodes a refusal from a sample's or a reply's `{code, detail}` body.
    static func decode(_ object: [String: Any]) -> RealtimeRefusal? {
        guard let code = object["code"] as? String else { return nil }
        let detail = object["detail"] as? [String: Any] ?? [:]
        let retry = (detail["retry_after_ms"] ?? detail["retryAfterMs"]) as? NSNumber
        return RealtimeRefusal(
            code: code, transient: detail["class"] as? String == "transient", retryAfterMs: retry?.intValue,
            routingCode: detail["routing_code"] as? String, reason: detail["reason"] as? String,
            cardID: code == VoiceRefusal.spendingLimitCode ? detail["card_id"] as? String : nil, told: VoiceRefusal.told(in: object))
    }

    /// The computer's coded refusal inside a transport error, when there is one.
    static func from(_ error: any Error) -> RealtimeRefusal? {
        if let refusal = error as? RealtimeRefusal { return refusal }
        if let voice = error as? VoiceRefusal {
            return RealtimeRefusal(code: voice.code, routingCode: voice.routingCode, reason: voice.reason, cardID: voice.cardID,
                                   told: voice.told)
        }
        if let tracked = error as? ManagementTrackedCallError { return from(tracked.underlying) }
        guard let code = error.managementCode else { return nil }
        var refusal = RealtimeRefusal(code: code, told: RefusalReason(error, from: VoiceWire.mediaModule))
        if case let .object(detail)? = error.managementDetail {
            if case let .string(kind)? = detail["class"] { refusal.transient = kind == "transient" }
            for key in ["retry_after_ms", "retryAfterMs"] {
                switch detail[key] {
                case let .integer(value)?: refusal.retryAfterMs = Int(clamping: value)
                case let .number(value)?: refusal.retryAfterMs = Int(value)
                default: break
                }
            }
            if case let .string(routing)? = detail["routing_code"] { refusal.routingCode = routing }
            if case let .string(reason)? = detail["reason"] { refusal.reason = reason }
            if code == VoiceRefusal.spendingLimitCode, case let .string(cardID)? = detail["card_id"] {
                refusal.cardID = cardID
            }
        }
        return refusal
    }
}

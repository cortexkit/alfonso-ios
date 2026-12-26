import Foundation

/// A routing hint only. Empty inline kinds keep notification delivery enabled.
struct PhonePresenceReport: Equatable, Sendable {
    enum State: String, Sendable { case active, background, locked }

    // Add a kind only when the chat actually draws that kind inline.
    static let inlineKinds: [String] = []
    static let ttlMilliseconds = 120_000

    let state: State
    let focus: [String]?

    var params: [String: any Sendable] {
        var params: [String: any Sendable] = [
            "state": state.rawValue,
            "shows_inline": Self.inlineKinds,
            "ttl_ms": Self.ttlMilliseconds,
        ]
        if let focus { params["focus"] = focus }
        return params
    }
}

/// UI owners reduce visibility to these values; no UI or transport is read here.
struct PhonePresenceDecision: Equatable, Sendable {
    var sceneActive = false
    var locked = false
    var focusedAgentID: String?
    var chatPageOnScreen = false

    var report: PhonePresenceReport {
        if locked { return PhonePresenceReport(state: .locked, focus: nil) }
        guard sceneActive else { return PhonePresenceReport(state: .background, focus: nil) }
        return PhonePresenceReport(state: .active,
                                   focus: chatPageOnScreen ? focusedAgentID.map { [$0] } : nil)
    }
}

struct PhonePresenceReceipt: Decodable, Equatable {
    let deviceID: String
    let expiresAtMilliseconds: Int64

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case expiresAtMilliseconds = "expires_at_ms"
    }
}

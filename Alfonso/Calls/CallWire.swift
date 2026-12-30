import Foundation
import SubcFed
import UIKit

/// Requests shared by the live-call lifecycle and its sample replay tests.
enum CallWire {
    static let grant = FedOperation.headReaderGrant.rawValue
    static let endLease = FedOperation.headReaderEnd.rawValue
    static let list = FedOperation.headReaderList.rawValue

    static func selectParams() -> [String: any Sendable] {
        ["consumer": "colliculus.voice_front_token", "kind": "realtime",
         "privacy": VoicePrivacy.remoteAllowed.rawValue, "requirements": [String: any Sendable]()]
    }

    static func leaseParams(agentID: String, callID: String) -> [String: any Sendable] {
        ["agent_id": agentID, "call_id": callID, "purpose": "voice_front"]
    }

    static func lease(_ data: Data, agentID: String, callID: String) throws -> CallLease {
        let object = try VoiceWire.object(data)
        guard let lease = object["lease"] as? [String: Any],
              lease["agent_id"] as? String == agentID,
              lease["call_id"] as? String == callID,
              lease["purpose"] as? String == "voice_front",
              lease["ended_at"] is NSNull,
              let id = lease["lease_id"] as? NSNumber,
              let expires = lease["expires_at"] as? NSNumber
        else { throw RealtimeWireError.malformed }
        return CallLease(id: id.int64Value, expiresAt: expires.int64Value)
    }

    static func leaseEnd(_ data: Data) throws -> CallLeaseEnd {
        let object = try VoiceWire.object(data)
        if let ended = object["ended"] as? NSNumber { return .ended(ended.intValue) }
        if let outcome = object["outcome"] as? String { return .unchanged(outcome) }
        throw RealtimeWireError.malformed
    }

    static func leases(_ data: Data) throws -> [[String: Any]] {
        let object = try VoiceWire.object(data)
        guard let leases = object["leases"] as? [[String: Any]] else { throw RealtimeWireError.malformed }
        return leases
    }

    static func watchEvent(_ data: Data, callID: String) throws -> CallWatchEvent {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["call_id"] as? String == callID,
              let type = object["type"] as? String else { throw RealtimeWireError.malformed }
        switch type {
        case "started": return .started
        case "ended":
            let failure = VoiceRefusal.terminalFailure(in: object)
            return .ended(cause: failure?.endingCause, told: failure?.told)
        case "tool_call":
            switch object["tool"] as? String {
            case "ask": return .lookingUp
            case "hand_off": return .handedOff
            default: return .other
            }
        default: return .other
        }
    }
}

struct CallSelection: Sendable {
    enum Route: Sendable {
        case gemini, gptLive

        /// Whether the computer tells the provider during the call what is new in the chat and on the board.
        var sendsUpdates: Bool { self == .gptLive }
    }

    let decisionID: String
    let model: String
    let route: Route
    /// Who hears the call.
    let provider: VoiceProvider

    static func select(
        over transport: any RealtimeTransport,
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> CallSelection {
        let reply = try await CallsStrictReply.$inCalls.withValue(true) {
            try await RoutingRetry.run(sleep: sleep) {
                try await VoiceTranscriber.trackedCall(RealtimeWire.Method.select, CallWire.selectParams(), over: transport)
            }
        }
        return try GeminiRouteReader.selection(reply)
    }

    /// What the computer would choose for a call now, or nil when it doesn't say so soon.
    static func preview(over transport: any RealtimeTransport, within limit: Duration = .seconds(3)) async -> CallSelection? {
        let (answers, answer) = AsyncStream.makeStream(of: CallSelection?.self)
        // Nothing waits for this one after the limit: a question that left the phone can't be taken back.
        Task { answer.yield(try? await select(over: transport)) }
        let limit = Task {
            try? await Task.sleep(for: limit)
            answer.yield(nil)
        }
        defer { limit.cancel() }
        return await answers.first { _ in true } ?? nil
    }
}

struct CallLease: Equatable { let id: Int64; let expiresAt: Int64 }
enum CallLeaseEnd: Equatable { case ended(Int), unchanged(String) }
enum CallWatchEvent: Equatable {
    /// `told` is the computer's own reason, only to be said.
    case started, lookingUp, handedOff, ended(cause: VoiceServiceCause?, told: RefusalReason? = nil), other
}

enum CallAvailability {
    /// A chat's SessionRouteBinding.reader wraps the computer connection.
    /// `realtimeTransport` unwraps it only after the session route is resolved.
    @MainActor static func computerOffersToken(from client: any ManagementClient) async -> Bool {
        guard let transport = client.realtimeTransport else { return false }
        return await transport.voiceOperationAvailable(RealtimeWire.Method.token)
    }

    /// Emergency off switch. Calls still require a real iPhone and the
    /// computer's realtime.token operation when this is enabled.
    static let productionEnabled = true
    static let geminiEnabled = true
    /// Emergency off switch. While it is off, a call that routing sends to
    /// GPT-Live is unavailable and asks the computer for nothing.
    static let gptLiveEnabled = true

    /// Whether this is a build for a real device. A simulator has no
    /// microphone path WebRTC can use the way a phone does, and must never
    /// open a paid call, so it doesn't ask the computer for its offer either.
    static var builtForDevice: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    @MainActor static var realIPhone: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        UIDevice.current.userInterfaceIdiom == .phone
        #endif
    }

    static func offered(computerOffersToken: Bool, realIPhone: Bool, enabled: Bool) -> Bool {
        enabled && realIPhone && computerOffersToken
    }
}

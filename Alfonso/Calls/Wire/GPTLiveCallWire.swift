import Foundation
import SubcFed

enum GPTLiveCallWire {
    static let model = "gpt-live-1.2"
    /// The provider name routing gives this model.
    static let routeProvider = "openai-platform"
    static let liveProtocol = "openai_live"
    static let offerByteLimit = 65_536

    enum RequestError: Error, Equatable {
        case invalidFields, oversizedOffer, unrepresentableVideoDuration
    }

    struct TokenRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        static let method = FedOperation.realtimeToken.rawValue

        private let agentID: String
        private let callID: String
        private let decisionID: String
        private let offerSDP: String

        init(agentID: String, callID: String, decisionID: String, offerSDP: String) throws {
            guard !agentID.isEmpty, !callID.isEmpty, !decisionID.isEmpty, !offerSDP.isEmpty else {
                throw RequestError.invalidFields
            }
            // SDP comes from WebRTC. Preserve every byte and leave syntax validation to the service.
            guard offerSDP.utf8.count <= offerByteLimit else { throw RequestError.oversizedOffer }
            self.agentID = agentID
            self.callID = callID
            self.decisionID = decisionID
            self.offerSDP = offerSDP
        }

        var params: [String: any Sendable] {
            ["agent_id": agentID, "call_id": callID, "decision_id": decisionID, "purpose": "voice_front",
             "model": model, "protocols": [liveProtocol], "offer_sdp": offerSDP]
        }

        var description: String { "GPT-Live offer (redacted)" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .struct) }
    }

    struct Answer: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        let answerSDP: String
        let vendorSessionID: String
        let provider: String
        let expiresAtMs: UInt64

        /// Reads the result from the strict Calls reply decoder. The service has
        /// already attached this session; the answer is not a bearer token.
        init(_ data: Data) throws {
            let object = try CallsStrictReply.object(data)
            guard Set(object.keys) == ["model", "protocol", "answer_sdp", "vendor_session_id", "provider", "expires_at_ms"],
                  object["model"] == .string(model), object["protocol"] == .string(liveProtocol),
                  case let .string(sdp)? = object["answer_sdp"], !sdp.isEmpty,
                  case let .string(sessionID)? = object["vendor_session_id"], !sessionID.isEmpty,
                  case let .string(provider)? = object["provider"], !provider.isEmpty,
                  case let .integer(expiry)? = object["expires_at_ms"],
                  let expiresAtMs = UInt64(exactly: expiry) else { throw CallsStrictReply.malformed }
            self.answerSDP = sdp
            self.vendorSessionID = sessionID
            self.provider = provider
            self.expiresAtMs = expiresAtMs
        }

        var description: String { "GPT-Live answer (redacted)" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .struct) }
    }

    struct EndRequest: Sendable {
        static let method = FedOperation.realtimeCallEnded.rawValue
        private static let maximumVideoMs: UInt64 = 86_400_000

        private let callID: String
        private let videoMs: UInt64?

        init(callID: String, videoMs: UInt64?) throws {
            guard !callID.isEmpty else { throw RequestError.invalidFields }
            if let videoMs {
                guard videoMs <= Self.maximumVideoMs else { throw RequestError.invalidFields }
                // Reject durations the fed encoder cannot carry as an exact integer.
                guard let object = try? FedJSONObject.snapshot(["video_ms": videoMs]),
                      case let .integer(encoded)? = object["video_ms"],
                      UInt64(exactly: encoded) == videoMs else {
                    throw RequestError.unrepresentableVideoDuration
                }
            }
            self.callID = callID
            self.videoMs = videoMs
        }

        var params: [String: any Sendable] {
            var params = RealtimeWire.callParams(callID: callID)
            // Zero is a measurement; only nil means the duration is unknown.
            if let videoMs { params["video_ms"] = videoMs }
            return params
        }

        func checkReply(_ data: Data) throws {
            let object = try CallsStrictReply.object(data)
            guard case let .string(id)? = object["call_id"], id.utf8.elementsEqual(callID.utf8),
                  object["status"] == .string("ended") else { throw CallsStrictReply.malformed }
        }
    }
}

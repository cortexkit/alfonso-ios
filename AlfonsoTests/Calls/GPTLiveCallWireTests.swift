import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct GPTLiveCallWireTests {
    private typealias Wire = GPTLiveCallWire
    private static let folder = CallSamples.folder("phone-gpt-live-v1")
    private let callID = "example-gpt-live-call"

    enum Recording: String, CaseIterable, Sendable {
        case tokenOK = "token_ok"
        case tokenLanguages = "token_languages_ok"
        case tokenRepeat = "token_repeat_same_offer"
        case changedOffer = "token_offer_changed"
        case invalidOffer = "token_offer_invalid"
        case unsupportedProtocol = "token_protocol_unsupported"
        case refusedStart = "call_started_refused"
        case endWithVideo = "call_ended_with_video"
        case endWithoutVideo = "call_ended_no_video"
        case endOtherProtocol = "call_ended_video_other_protocol"
        case watchStarted = "watch_started"
        case watchAsk = "watch_tool_call_ask"
        case watchEnded = "watch_ended"
    }

    @Test func recordingInventoryIsComplete() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
        let expected = Set(Recording.allCases.map { $0.rawValue + ".json" } + ["README.md", "SHA256SUMS"])
        #expect(Set(files) == expected)
    }

    @Test(arguments: Recording.allCases)
    func replaysRecordedExchange(_ recording: Recording) throws {
        let exchange = try read(recording)
        #expect(exchange["tag"] == .string(recording.rawValue))
        let request = try object(exchange["request"])
        let params = try object(request["params"])
        let answer = try object(exchange["answer"])
        let method = try string(request["method"])
        let frame = try string(exchange["frame"])

        switch recording {
        case .tokenOK, .tokenLanguages, .tokenRepeat, .changedOffer, .invalidOffer, .unsupportedProtocol:
            #expect(method == Wire.TokenRequest.method)
            #expect(params["call_id"] == .string(callID))
            let offer = try string(params["offer_sdp"])
            let outgoing = try Wire.TokenRequest(agentID: string(params["agent_id"]), callID: callID,
                                                 decisionID: string(params["decision_id"]), offerSDP: offer)
            let encoded = try encode(RealtimeWire.saying(language: "tr-TR", in: outgoing.params, takesLanguage: recording == .tokenLanguages), method)
            let preservedOffer = try string(encoded["offer_sdp"]).utf8.elementsEqual(offer.utf8)
            #expect(preservedOffer)
            if recording == .unsupportedProtocol {
                #expect(params["protocols"] == .array([.string("gemini_live")]))
                var compatible = params.dictionary
                compatible["protocols"] = .array([.string("openai_live")])
                expectSame(encoded, FedJSONObject(compatible))
                #expect(frame == "error")
                try expectRefusal(answer, method: method, code: "protocol_unsupported")
                let detail = try object(answer["detail"])
                #expect(detail["protocol"] == .string("openai_live"))
                #expect(detail["model"] == .string("gpt-live-1.2"))
            } else {
                expectSame(encoded, params)
            }
            switch recording {
            case .tokenOK, .tokenLanguages, .tokenRepeat:
                #expect(frame == "response")
                let reply = try Wire.Answer(decode(answer, method))
                let answerSDP = try string(object(answer["result"])["answer_sdp"])
                let preservedAnswer = reply.answerSDP.utf8.elementsEqual(answerSDP.utf8)
                #expect(preservedAnswer)
                #expect(reply.vendorSessionID == "kit-live-session-1")
                #expect(reply.provider == "fixture")
                #expect(reply.expiresAtMs == 1_000)
                if recording == .tokenRepeat {
                    let original = try read(.tokenOK)
                    try expectSame(request, object(original["request"]))
                    try expectSame(answer, object(original["answer"]))
                }
                let offerRedacted = String(describing: outgoing) == "GPT-Live offer (redacted)"
                    && String(reflecting: outgoing) == "GPT-Live offer (redacted)"
                    && Mirror(reflecting: outgoing).children.isEmpty
                let answerRedacted = String(describing: reply) == "GPT-Live answer (redacted)"
                    && String(reflecting: reply) == "GPT-Live answer (redacted)"
                    && Mirror(reflecting: reply).children.isEmpty
                #expect(offerRedacted && answerRedacted)
            case .changedOffer, .invalidOffer:
                let original = try object(read(.tokenOK)["request"])
                let originalParams = try object(original["params"])
                let originalOffer = try string(originalParams["offer_sdp"])
                let changed = !offer.utf8.elementsEqual(originalOffer.utf8)
                #expect(changed)
                #expect(frame == "error")
                if recording == .invalidOffer {
                    try expectRefusal(answer, method: method, code: "invalid_params", field: "offer_sdp")
                } else {
                    try expectRefusal(answer, method: method, code: "call_id_reuse")
                }
            default: break
            }

        case .refusedStart:
            // This is a server-side refusal, not a GPT-Live request the phone can build.
            #expect(frame == "error")
            #expect(method == FedOperation.realtimeCallStarted.rawValue)
            #expect(params["call_id"] == .string(callID))
            #expect(params["token_ref"] != nil)
            try expectRefusal(answer, method: method, code: "token_call_mismatch")

        case .endWithVideo, .endWithoutVideo:
            #expect(method == Wire.EndRequest.method)
            #expect(frame == "response")
            let videoMs: UInt64? = recording == .endWithVideo ? 1_250 : nil
            let outgoing = try Wire.EndRequest(callID: callID, videoMs: videoMs)
            try expectSame(encode(outgoing.params, method), params)
            try outgoing.checkReply(decode(answer, method))

        case .endOtherProtocol:
            #expect(method == Wire.EndRequest.method)
            #expect(frame == "error")
            let otherCall = try string(params["call_id"])
            #expect(otherCall == "example-realtime-call")
            #expect(params["video_ms"] == .integer(1_000))
            try expectRefusal(answer, method: method, code: "invalid_params", field: "video_ms")
            let otherParams = try encode(RealtimeWire.callParams(callID: otherCall), method)
            let geminiParams = try encode(GeminiCallWire.callEndedParams(callID: otherCall), method)
            #expect(Set(otherParams.keys) == ["call_id"])
            #expect(Set(geminiParams.keys) == ["call_id"])

        case .watchStarted, .watchAsk, .watchEnded:
            #expect(method == FedOperation.realtimeWatch.rawValue)
            #expect(frame == "stream_data")
            try expectSame(encode(RealtimeWire.callParams(callID: callID), method), params)
            let expected: CallWatchEvent = switch recording {
            case .watchStarted: .started
            case .watchAsk: .lookingUp
            default: .ended(cause: nil)
            }
            #expect(try CallWire.watchEvent(answer.jsonData(), callID: callID) == expected)
        }
    }

    @Test func offerLimitCountsUTF8Bytes() throws {
        func request(_ offer: String) throws -> Wire.TokenRequest {
            try .init(agentID: "agent", callID: callID, decisionID: "decision", offerSDP: offer)
        }
        let boundary = String(repeating: "é", count: 32_768)
        let params = try encode(request(boundary).params, Wire.TokenRequest.method)
        let preserved = try string(params["offer_sdp"]).utf8.elementsEqual(boundary.utf8)
        #expect(preserved)
        #expect(throws: Wire.RequestError.oversizedOffer) { _ = try request(boundary + "x") }
        #expect(throws: Wire.RequestError.invalidFields) { _ = try request("") }
    }

    @Test func endDistinguishesZeroFromUnknown() throws {
        let method = Wire.EndRequest.method
        let measured = try encode(Wire.EndRequest(callID: callID, videoMs: 0).params, method)
        let unknown = try encode(Wire.EndRequest(callID: callID, videoMs: nil).params, method)
        #expect(Set(measured.keys) == ["call_id", "video_ms"])
        #expect(measured["video_ms"] == .integer(0))
        #expect(Set(unknown.keys) == ["call_id"])
    }

    @Test func endAcceptsMaximumVideoDurationAndRejectsLargerValues() throws {
        let atLimit = try Wire.EndRequest(callID: callID, videoMs: 86_400_000)
        let encoded = try encode(atLimit.params, Wire.EndRequest.method)
        #expect(encoded["video_ms"] == .integer(86_400_000))
        #expect(throws: Wire.RequestError.invalidFields) {
            _ = try Wire.EndRequest(callID: callID, videoMs: 86_400_001)
        }
        #expect(throws: Wire.RequestError.invalidFields) {
            _ = try Wire.EndRequest(callID: callID, videoMs: .max)
        }
    }

    @Test func answerRejectsWrongProtocolCredentialsAndInvalidFields() throws {
        let result = try object(object(read(.tokenOK)["answer"])["result"])
        for (key, value): (String, FedJSONValue?) in [
            ("protocol", .string("openai_realtime")), ("protocol", .string("gemini_live")),
            ("model", .string("gpt-realtime-2.1")), ("token", .null), ("token_ref", .string("invented")),
            ("answer_sdp", nil), ("answer_sdp", .string("")), ("answer_sdp", .boolean(true)),
            ("vendor_session_id", nil), ("vendor_session_id", .string("")), ("vendor_session_id", .integer(1)),
            ("expires_at_ms", .boolean(true)), ("expires_at_ms", .number(1.5)), ("provider", .string("")),
        ] {
            var changed = result.dictionary
            changed[key] = value
            let body = try FedJSONObject(changed).jsonData()
            #expect(throws: (any Error).self, "Malformed \(key) was accepted") { _ = try Wire.Answer(body) }
        }

        // Add an equal duplicate to the otherwise valid recorded result.
        var envelope = Data(#"{"result":{"protocol":"openai_live","#.utf8)
        envelope.append(contentsOf: try result.jsonData().dropFirst())
        envelope.append(UInt8(ascii: "}"))
        #expect(throws: (any Error).self) {
            _ = try CallsStrictReply.$inCalls.withValue(true) {
                try FedManagementClient.decodeReply(body: envelope, method: Wire.TokenRequest.method)
            }
        }
    }

    @Test func answerRefusesRawNegativeExpiry() throws {
        func reply(expiry: Int) -> Data {
            Data("""
                {"model":"gpt-live-1.2","protocol":"openai_live","answer_sdp":"synthetic-answer",
                 "vendor_session_id":"synthetic-session","provider":"fixture","expires_at_ms":\(expiry)}
                """.utf8)
        }
        #expect(try Wire.Answer(reply(expiry: 1)).expiresAtMs == 1)
        #expect(throws: ManagementCallError.self) { _ = try Wire.Answer(reply(expiry: -1)) }
    }

    @Test func endReplyMustMatchTheRequestedCallAndStatus() throws {
        let request = try Wire.EndRequest(callID: callID, videoMs: nil)
        for result in [#"{"call_id":"another-call","status":"ended"}"#,
                       #"{"call_id":"example-gpt-live-call","status":"started"}"#,
                       #"{"call_id":"example-gpt-live-call","status":true}"#] {
            #expect(throws: (any Error).self) { try request.checkReply(Data(result.utf8)) }
        }
    }

    private func read(_ recording: Recording) throws -> FedJSONObject {
        let file = Self.folder.appendingPathComponent(recording.rawValue + ".json")
        return try FedJSONObject(jsonData: Data(contentsOf: file))
    }

    private func object(_ value: FedJSONValue?) throws -> FedJSONObject {
        guard case let .object(object)? = value else { throw CallsStrictReply.malformed }
        return object
    }

    private func string(_ value: FedJSONValue?) throws -> String {
        guard case let .string(string)? = value else { throw CallsStrictReply.malformed }
        return string
    }

    private func encode(_ params: [String: any Sendable], _ method: String) throws -> FedJSONObject {
        try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused", callerDirectory: "/",
                                           method: method)
    }

    private func decode(_ envelope: FedJSONObject, _ method: String) throws -> Data {
        try CallsStrictReply.$inCalls.withValue(true) {
            try FedManagementClient.decodeReply(body: envelope.jsonData(), method: method)
        }
    }

    private func expectSame(_ lhs: FedJSONObject, _ rhs: FedJSONObject, sourceLocation: SourceLocation = #_sourceLocation) {
        // Give Swift Testing only the comparison result, never the objects containing SDP.
        let matches = lhs == rhs
        #expect(matches, sourceLocation: sourceLocation)
    }

    private func expectRefusal(_ answer: FedJSONObject, method: String, code: String, field: String? = nil) throws {
        let error = try FedManagementClient.moduleSource(for: method).attributing(FedFailure.moduleError(
            code: string(answer["code"]), message: string(answer["message"]), detail: answer["detail"]))
        let refusal = try #require(RealtimeRefusal.from(error))
        #expect(refusal.code == code)
        #expect(!refusal.isTransient)
        let detail = try object(answer["detail"])
        #expect(detail["class"] == .string("permanent"))
        #expect(detail["field"] == field.map(FedJSONValue.string))
    }
}

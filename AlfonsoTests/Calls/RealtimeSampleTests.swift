import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// colliculus's `phone-dictation-v1.1` exchanges, as the producer tagged them.
/// They name the `openai_realtime` protocol, which this phone doesn't speak, but
/// their refusals, watch events and call endings have the shapes every kind of
/// call gets.
enum RealtimeSamples {
    static let folder = VoiceSamples.fixtures.appendingPathComponent("phone-dictation-v1")

    static func exchange(_ name: String) throws -> [String: Any] {
        try VoiceSamples.object(Data(contentsOf: folder.appendingPathComponent("\(name).json")))
    }

    static func answer(_ name: String) throws -> [String: Any] {
        try #require(try exchange(name)["answer"] as? [String: Any])
    }

    /// A success body as the transport hands it over: the `result` member.
    static func result(_ name: String) throws -> Data {
        try VoiceSamples.json(try #require(try answer(name)["result"]))
    }

    static func params(_ name: String) throws -> [String: Any] {
        let request = try #require(try exchange(name)["request"] as? [String: Any])
        return try #require(request["params"] as? [String: Any])
    }

    /// A refusal as the transport throws it: the module's code and detail,
    /// with the sample's message kept so a test can prove it never shows.
    static func refusal(_ name: String) throws -> FedFailure {
        let answer = try answer(name)
        let code = try #require(answer["code"] as? String)
        let detail = try (answer["detail"] as? [String: Any]).map { FedJSONValue.object(try FedJSONObject.snapshot($0)) }
        return FedFailure.moduleError(code: code, message: answer["message"] as? String, detail: detail)
    }
}

struct RealtimeSampleTests {
    @Test func theHeldSamplesMatchTheirManifest() throws {
        let manifest = try String(contentsOf: RealtimeSamples.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        var listed: [String: String] = [:]
        for row in manifest.split(separator: "\n") {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            listed[String(parts[1])] = String(parts[0])
        }
        let names = try VoiceSamples.names(in: RealtimeSamples.folder)
        #expect(names.filter { $0.hasSuffix(".json") }.count == 13)
        #expect(Set(names) == Set(listed.keys).union(["SHA256SUMS"]))
        for (name, digest) in listed {
            let data = try Data(contentsOf: RealtimeSamples.folder.appendingPathComponent(name))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest, "\(name)")
        }
    }

    /// Every exchange goes through the decoder a call uses for its method. The
    /// recorded key is refused: it belongs to a protocol this phone doesn't speak.
    @Test func everyColliculusSampleDecodes() throws {
        var decoded = 0
        for name in try VoiceSamples.names(in: RealtimeSamples.folder) where name.hasSuffix(".json") {
            let tag = String(name.dropLast(5))
            let exchange = try RealtimeSamples.exchange(tag)
            #expect(exchange["tag"] as? String == tag)
            let request = try #require(exchange["request"] as? [String: Any])
            let method = try #require(request["method"] as? String)
            let params = try RealtimeSamples.params(tag)
            let callID = try #require(params["call_id"] as? String)
            switch exchange["frame"] as? String {
            case "error":
                let refusal = try #require(RealtimeRefusal.decode(try RealtimeSamples.answer(tag)))
                #expect(RealtimeRefusal.from(try RealtimeSamples.refusal(tag)) == refusal, "\(tag)")
            case "response":
                let data = try RealtimeSamples.result(tag)
                switch method {
                case RealtimeWire.Method.token:
                    let model = try #require(params["model"] as? String)
                    #expect(throws: (any Error).self) {
                        _ = try GeminiCallWire.token(data, model: model, nowEpochMs: 1)
                    }
                    #expect(throws: (any Error).self) { _ = try GPTLiveCallWire.Answer(data) }
                case FedOperation.realtimeCallStarted.rawValue:
                    try GeminiCallWire.callStarted(data, callID: callID, interactionID: "example-vendor-call")
                case FedOperation.realtimeCallEnded.rawValue:
                    try GeminiCallWire.callEnded(data, callID: callID)
                default:
                    Issue.record("\(tag) names an unexpected method \(method)")
                }
            case "stream_data":
                #expect(method == FedOperation.realtimeWatch.rawValue)
                // The watch's body is the event itself, delivered verbatim.
                let body = try VoiceSamples.json(try RealtimeSamples.answer(tag))
                let notice = FedManagementWatch.normalised(body, verbatim: true)
                let expected: [String: CallWatchEvent] = ["watch_started": .started, "watch_ended": .ended(cause: nil)]
                #expect(try CallWire.watchEvent(notice, callID: callID) == expected[tag])
            default:
                Issue.record("\(tag) has an unknown frame")
            }
            decoded += 1
        }
        #expect(decoded == 13)
    }

    @Test func theRefusalsDecodeToTheirValues() throws {
        let lane = try #require(RealtimeRefusal.decode(try RealtimeSamples.answer("token_realtime_lane_full")))
        #expect(lane == RealtimeRefusal(code: "realtime_lane_full", transient: true, retryAfterMs: 5000))
        let vendor = try #require(RealtimeRefusal.from(try RealtimeSamples.refusal("token_vendor_unavailable")))
        #expect(vendor.isTransient && vendor.retryAfterMs == 5000)
        #expect(try RealtimeSamples.refusal("call_started_call_id_reuse").managementCode == "call_id_reuse")
    }

    /// A refusal's server text never becomes part of what calls read.
    @Test(arguments: ["token_unknown_agent", "token_realtime_lane_full", "call_started_vendor_call_mismatch"])
    func aRefusalKeepsNoServerText(_ sample: String) throws {
        let message = try #require(try RealtimeSamples.answer(sample)["message"] as? String)
        let refusal = try #require(RealtimeRefusal.from(try RealtimeSamples.refusal(sample)))
        #expect(!message.isEmpty && !String(describing: refusal).contains(message))
    }

    /// The bodies the phone builds are the samples' bodies, member for member.
    @Test func theRequestBodiesAreTheSamples() throws {
        #expect(try VoiceSamples.sameJSON(
            RealtimeWire.callStartedParams(
                callID: "example-phone-dictation", tokenRef: "example-token-reference",
                vendorSessionID: "example-vendor-call"),
            RealtimeSamples.params("call_started_ok")))
        #expect(try VoiceSamples.sameJSON(
            RealtimeWire.callParams(callID: "example-phone-dictation"), RealtimeSamples.params("call_ended_ok")))
        #expect(try VoiceSamples.sameJSON(
            RealtimeWire.callParams(callID: "example-phone-dictation"), RealtimeSamples.params("watch_ended")))
    }

    /// The four calls go to colliculus with their bodies as built and their
    /// replies as served.
    @Test func theCallsGoToColliculusWithoutIdentity() throws {
        for method in [RealtimeWire.Method.token, FedOperation.realtimeCallStarted.rawValue,
                       FedOperation.realtimeCallEnded.rawValue, FedOperation.realtimeWatch.rawValue] {
            #expect(FedManagementClient.moduleOverrides[method] == "colliculus")
            #expect(FedManagementClient.identityFreeOperations.contains(method))
            #expect(FedManagementClient.verbatimReplyOperations.contains(method))
        }
        let params = RealtimeWire.callStartedParams(callID: "c", tokenRef: "r", vendorSessionID: "v")
        let wire = try FedManagementClient.wireParams(
            params, harness: "alfonso", sessionID: "ses", callerDirectory: "/", method: FedOperation.realtimeCallStarted.rawValue)
        #expect(Set(wire.keys) == Set(params.keys))
    }
}

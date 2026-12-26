import CallKit
import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum CallSamples {
    static func folder(_ name: String = "phone-voice-front-v1") -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
    }
    static func object(_ name: String, set: String = "phone-voice-front-v1") throws -> [String: Any] {
        try VoiceSamples.object(Data(contentsOf: folder(set).appendingPathComponent(name + ".json")))
    }
    static func body(_ name: String, set: String = "phone-voice-front-v1") throws -> Data {
        let exchange = try object(name, set: set)
        let answer = try #require((exchange["answer"] ?? exchange["reply"]) as? [String: Any])
        return try VoiceSamples.json(answer["result"] ?? answer)
    }
}

enum CatalogTrustSamples {
    static let directory = ProcessInfo.processInfo.environment["CATALOG_TRUST_PRIVATE_SAMPLES"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

    static func failure(_ reason: String, code: String = "engine_unavailable") -> [String: any Sendable] {
        ["code": code, "detail": ["reason": reason], "message": "Synthetic server text, not app copy"]
    }

    static func refusal(_ reason: String, method: String, code: String = "engine_unavailable") -> any Error {
        let detail = FedJSONObject(["reason": .string(reason),
            "class": .string(reason == "catalog_withdrawn" ? "permanent" : "transient"),
            "retry_after_ms": .integer(5_000)])
        return FedManagementClient.moduleSource(for: method).attributing(
            FedFailure.moduleError(code: code, message: "Synthetic server text, not app copy", detail: .object(detail)))
    }
}

struct CallSampleTests {

    @Test(.enabled(if: CatalogTrustSamples.directory != nil))
    func privateCatalogTrustExchangesUseProductionDecoders() throws {
        let directory = try #require(CatalogTrustSamples.directory)
        let callID = "invented-call"
        func exchange(_ name: String) throws -> [String: Any] {
            try VoiceSamples.object(Data(contentsOf: directory.appendingPathComponent(name + ".json")))
        }
        func body(_ exchange: [String: Any], _ member: String) throws -> Data {
            try VoiceSamples.json(try #require(exchange[member]))
        }

        for (suffix, cause) in [("withdrawn", VoiceServiceCause.catalogWithdrawn), ("unchecked", .catalogUnchecked)] {
            let key = try exchange("call-key-" + suffix)
            let answer = try #require(key["answer"] as? [String: Any])
            let refusal = try #require(RealtimeRefusal.decode(answer))
            #expect(refusal.serviceCause == cause)
            if cause == .catalogUnchecked { #expect(refusal.retryAfterMs == 5_000 && refusal.isTransient) }

            let message = try exchange("voice-message-" + suffix)
            let submit = try #require(message["answer"] as? [String: Any])
            #expect(VoiceRefusal.decode(submit)?.serviceCause == cause)
        }

        let openAI = try exchange("openai-call-ended")
        #expect(try CallWire.watchEvent(body(openAI, "event"), callID: callID) == .ended(cause: .catalogWithdrawn))
        #expect(try GeminiCallWire.callEnded(body(openAI, "ended_answer"), callID: callID)?.serviceCause == .catalogWithdrawn)
        let gptLive = try exchange("gpt-live-call-ended")
        #expect(try CallWire.watchEvent(body(gptLive, "event"), callID: callID) == .ended(cause: .catalogWithdrawn))
        #expect(try GeminiCallWire.callEnded(body(gptLive, "ended_answer"), callID: callID)?.serviceCause == .catalogWithdrawn)
        let gemini = try exchange("gemini-call-ended")
        #expect(try GeminiCallWire.watchEvent(body(gemini, "event"), callID: callID) == .ended(cause: .catalogWithdrawn))

        let phone = try exchange("phone-dictation-ended")
        #expect(try CallWire.watchEvent(body(phone, "event"), callID: callID) == .ended(cause: .catalogWithdrawn))
        #expect(try GeminiCallWire.callEnded(body(phone, "ended_answer"), callID: callID)?.serviceCause == .catalogWithdrawn)
        let computer = try exchange("computer-dictation-ended")
        let final = try #require(computer["answer"] as? [String: Any])
        #expect(VoiceRefusal.terminalFailure(in: final)?.serviceCause == .catalogWithdrawn)
        #expect((final["segments"] as? [[String: Any]])?.first?["text"] as? String == "a final")

        let failed = try exchange("voice-message-failed")
        #expect(try VoiceWire.jobStatus(body(failed, "answer")) == .failed(code: "engine_unavailable", reason: "catalog_withdrawn"))
    }

    /// The call is over on the computer whatever reason it gives.
    @Test(arguments: ["catalog_unchecked", "catalog_unavailable", "future_reason"])
    func anEndingWithoutAKnownReasonIsStillAnEnding(_ reason: String) throws {
        let event = try VoiceSamples.json(["type": "ended", "call_id": "invented-call", "at_ms": 1,
                                           "failure": CatalogTrustSamples.failure(reason)])
        #expect(try CallWire.watchEvent(event, callID: "invented-call") == .ended(cause: nil))
        #expect(try GeminiCallWire.watchEvent(event, callID: "invented-call") == .ended(cause: nil))
    }

    /// The spending limit's ending says the same on every kind of call, on the
    /// watch and in the reply to call_ended.
    @Test func theRecordedSpendingLimitEndingIsRead() throws {
        let sample = try MediaSpendingSamples.exchange("call-ended")
        let event = try VoiceSamples.json(try #require(sample["event"]))
        guard case .ended(.spendingLimit) = try CallWire.watchEvent(event, callID: "invented-call"),
              case .ended(.spendingLimit) = try GeminiCallWire.watchEvent(event, callID: "invented-call") else {
            Issue.record("the watch's ending lost its cause")
            return
        }
        let answer = try VoiceSamples.json(try #require(sample["ended_answer"]))
        let failure = try #require(try GeminiCallWire.callEnded(answer, callID: "invented-call"))
        guard case .spendingLimit = failure.serviceCause else {
            Issue.record("the end reply lost its cause")
            return
        }
    }

    @MainActor @Test func recentsUsesTheStableAgentIDAndShowsTheDisplayName() {
        #expect(CallCoordinator.providerConfiguration().includesCallsInRecents)
        let id = UUID()
        let action = CallCoordinator.startAction(id: id, agentID: "agt_ada")
        #expect(action.callUUID == id)
        #expect(action.handle.type == .generic)
        #expect(action.handle.value == "agt_ada")
        #expect(!action.isVideo)

        let update = CallCoordinator.outgoingUpdate(handle: action.handle, name: "Renamed Ada")
        #expect(update.remoteHandle?.value == "agt_ada")
        #expect(update.localizedCallerName == "Renamed Ada")
    }

    @Test func everyHeldByteMatchesTheProducerManifests() throws {
        for (set, count) in [("phone-voice-front-v1", 10), ("head-reader-v3", 8), ("phone-gemini-live-v1", 23)] {
            let folder = CallSamples.folder(set)
            let manifest = try String(contentsOf: folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
            var listed = Set<String>()
            for row in manifest.split(separator: "\n") {
                let pieces = row.split(separator: " ", omittingEmptySubsequences: true)
                let name = String(pieces[1])
                listed.insert(name)
                let bytes = try Data(contentsOf: folder.appendingPathComponent(name))
                #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == pieces[0])
            }
            let names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
            #expect(names == listed.union(["README.md", "SHA256SUMS"]))
            #expect(names.filter { $0.hasSuffix(".json") }.count == count)
        }
    }

    @Test func everyVoiceFrontExchangeUsesProductionDecoders() throws {
        for name in try VoiceSamples.names(in: CallSamples.folder()) where name.hasSuffix(".json") {
            let tag = String(name.dropLast(5))
            let exchange = try CallSamples.object(tag)
            let body = try CallSamples.body(tag)
            switch exchange["frame"] as? String {
            case "error":
                let refusal = try #require(RealtimeRefusal.decode(VoiceSamples.object(body)))
                #expect(refusal.code == "front_unavailable")
                #expect(["fork_unsupported", "fork_refused", "no_head"].contains(refusal.reason ?? ""))
            case "response":
                switch tag {
                case "token_ok":
                    // A key for the `openai_realtime` protocol, which this
                    // phone doesn't speak.
                    #expect(throws: (any Error).self) {
                        _ = try GeminiCallWire.token(body, model: "gpt-realtime-2.1", nowEpochMs: 1)
                    }
                    #expect(throws: (any Error).self) { _ = try GPTLiveCallWire.Answer(body) }
                case "call_started": try GeminiCallWire.callStarted(body, callID: "invented-call", interactionID: "invented-vendor-call")
                case "call_ended": try GeminiCallWire.callEnded(body, callID: "invented-call")
                default: Issue.record("Unexpected sample \(tag)")
                }
            case "stream_data":
                let expected: [String: CallWatchEvent] = ["watch_started": .started, "watch_ended": .ended(cause: nil),
                    "watch_tool_call_ask": .lookingUp, "watch_tool_call_hand_off": .handedOff]
                #expect(try CallWire.watchEvent(body, callID: "invented-call") == expected[tag])
            default: Issue.record("Unknown sample frame")
            }
        }
    }

    @Test func everyLeaseExchangeUsesProductionDecoders() throws {
        for name in try VoiceSamples.names(in: CallSamples.folder("head-reader-v3")) where name.hasSuffix(".json") {
            let tag = String(name.dropLast(5))
            let exchange = try CallSamples.object(tag, set: "head-reader-v3")
            let body = try CallSamples.body(tag, set: "head-reader-v3")
            let request = try #require(exchange["request"] as? [String: Any])
            let params = try #require(request["params"] as? [String: Any])
            if tag == "refused-call-renew" {
                let reply = try #require(exchange["reply"] as? [String: Any])
                let error = try #require(reply["error"] as? [String: Any])
                #expect(RealtimeRefusal.decode(error)?.code == "head_reader_call_ended")
            } else if tag == "call-list" {
                #expect(try CallWire.leases(body).count == 3)
            } else if (request["method"] as? String) == CallWire.grant {
                let callID = try #require(params["call_id"] as? String)
                #expect(try CallWire.lease(body, agentID: "head-reader-test", callID: callID).id > 0)
                #expect(try VoiceSamples.sameJSON(CallWire.leaseParams(agentID: "head-reader-test", callID: callID), params))
            } else {
                _ = try CallWire.leaseEnd(body)
            }
        }
    }

    @Test func theSelectionRequestUsesTheProductionBuilder() throws {
        let bytes = try JSONSerialization.data(
            withJSONObject: ["method": RealtimeWire.Method.select, "params": CallWire.selectParams()],
            options: [.sortedKeys, .withoutEscapingSlashes])
        #expect(bytes == (try VoiceSamples.routingRequest("voice-front-token-realtime")))
        let selection = CallWire.selectParams()
        #expect(selection["consumer"] as? String == "colliculus.voice_front_token")
        #expect(selection["kind"] as? String == "realtime")
        #expect(selection["privacy"] as? String == "remote_allowed")
        #expect((selection["requirements"] as? [String: String])?.isEmpty == true)
    }

    @Test func coreLeaseTransportPreservesClosedBodiesAndSnakeCaseReplies() throws {
        for method in [CallWire.grant, CallWire.endLease, CallWire.list] {
            #expect(FedManagementClient.identityFreeOperations.contains(method))
            #expect(FedManagementClient.verbatimReplyOperations.contains(method))
            #expect(FedManagementClient.moduleOverrides[method] == nil)
            let params = CallWire.leaseParams(agentID: "agent", callID: "call")
            let wire = try FedManagementClient.wireParams(params, harness: "alfonso", sessionID: "session",
                                                        callerDirectory: "/", method: method)
            #expect(Set(wire.keys) == ["agent_id", "call_id", "purpose"])
        }
    }

    @Test @MainActor func theButtonRequiresRealIPhoneAndTokenOfferWithRolloutEnabled() {
        for enabled in [false, true] {
            for device in [false, true] {
                for offered in [false, true] {
                    #expect(CallAvailability.offered(computerOffersToken: offered, realIPhone: device, enabled: enabled)
                            == (enabled && device && offered))
                }
            }
        }
        #expect(CallAvailability.productionEnabled)
        #expect(CallAvailability.geminiEnabled)
        #if targetEnvironment(simulator)
        #expect(!CallAvailability.realIPhone)
        #endif
    }
}

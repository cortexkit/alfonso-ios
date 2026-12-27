import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The producers' held samples for voice messages: colliculus's
/// `phone-voice-message-v3` exchanges and routing's
/// `route-select-media-v1.4` and `v1.5` request/reply pairs. Every selection is decoded, and
/// every request the phone builds is compared with the sample's body.
enum VoiceSamples {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
    static let media = fixtures.appendingPathComponent("phone-voice-message-v3")
    static let routing = fixtures.appendingPathComponent("route-select-media-v1.3")
    static let biasRouting = fixtures.appendingPathComponent("route-select-media-v1.5")

    static let selectionRefusals: [(String, String, String?)] = [
        ("unknown-consumer", "unknown_consumer", nil),
        ("caller-not-owner", "consumer_not_owned", nil),
        ("caller-direct", "consumer_not_owned", nil),
        ("invalid-request", "invalid_request", nil),
        ("kind-mismatch", "invalid_request", nil),
        ("invalid-requirements", "invalid_requirements", nil),
        ("flow-scope-not-supported", "flow_scope_not_supported", nil),
        ("store-error", "store_error", nil),
        ("no-route", "no_route", "no_available_model"),
        ("reachability-unavailable", "no_route", "no_available_model"),
        ("requirements-unmet", "no_route", "no_available_model"),
        ("no-engines", "no_route", "no_available_model"),
        ("missing-capability", "no_route", "missing_capability"),
    ]

    static func mediaExchange(_ name: String) throws -> [String: Any] {
        try object(Data(contentsOf: media.appendingPathComponent("\(name).json")))
    }

    static func routingPair(_ name: String) throws -> [String: Any] {
        try object(Data(contentsOf: routing.appendingPathComponent("\(name).json")))
    }

    /// A recorded request without the spoken language, which this phone never names.
    static func withoutLanguage(_ request: [String: Any]) throws -> [String: Any] {
        var request = request
        var params = try #require(request["params"] as? [String: Any])
        var requirements = try #require(params["requirements"] as? [String: Any])
        requirements["language"] = nil
        params["requirements"] = requirements
        request["params"] = params
        return request
    }

    static func routingRequest(_ name: String) throws -> Data {
        let pair = try Data(contentsOf: routing.appendingPathComponent("\(name).json"))
        let prefix = Data("{\"request\":".utf8)
        #expect(pair.starts(with: prefix))
        let boundary = try #require(pair.range(of: Data(",\"reply\":".utf8)))
        return pair.subdata(in: prefix.count..<boundary.lowerBound)
    }

    static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
    }

    /// A colliculus sample's success body, as the transport hands it over
    /// (the `result` member, unwrapped).
    static func mediaResult(_ name: String) throws -> Data {
        let answer = try #require(try mediaExchange(name)["answer"] as? [String: Any])
        return try json(try #require(answer["result"]))
    }

    static func mediaRefusal(_ name: String) throws -> VoiceRefusal {
        let answer = try #require(try mediaExchange(name)["answer"] as? [String: Any])
        return try #require(VoiceRefusal.decode(answer))
    }

    static func routingResult(_ name: String) throws -> Data {
        try routingReply(name)
    }

    /// The reply's original bytes, including its result envelope when present.
    /// The producer's compact pairs have a fixed boundary between the bodies.
    static func routingReply(_ name: String) throws -> Data {
        let pair = try Data(contentsOf: routing.appendingPathComponent("\(name).json"))
        let boundary = try #require(pair.range(of: Data(",\"reply\":".utf8)))
        #expect(pair.last == Character("}").asciiValue)
        return pair.subdata(in: boundary.upperBound..<pair.index(before: pair.endIndex))
    }

    static func routingRefusal(_ name: String) throws -> VoiceRefusal {
        try #require(VoiceRefusal.decode(VoiceWire.object(routingReply(name))))
    }

    /// Compares two JSON values exactly, after a round trip through
    /// JSONSerialization so number and string types match.
    static func sameJSON(_ lhs: Any, _ rhs: Any) throws -> Bool {
        let left = try JSONSerialization.jsonObject(with: json(lhs), options: .fragmentsAllowed)
        let right = try JSONSerialization.jsonObject(with: json(rhs), options: .fragmentsAllowed)
        return (left as AnyObject).isEqual(right)
    }

    static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }
}

enum MediaSpendingSamples {
    static func exchange(_ name: String) throws -> [String: Any] {
        let url = VoiceSamples.fixtures.appendingPathComponent("colliculus-spend-limit-v1/\(name).json")
        return try VoiceSamples.object(Data(contentsOf: url))
    }

    static func refusal(_ name: String, addingCard cardID: String? = nil) throws -> FedFailure {
        let sample = try exchange(name)
        #expect(sample["frame"] as? String == "error")
        let answer = try #require(sample["answer"] as? [String: Any])
        let code = try #require(answer["code"] as? String)
        var detail = try #require(answer["detail"] as? [String: Any])
        if let cardID { detail["card_id"] = cardID }
        return try .moduleError(code: code, message: answer["message"] as? String,
                                detail: .object(FedJSONObject.snapshot(detail)))
    }
}

struct VoiceSampleTests {
    // MARK: Held bytes

    /// Every held file is listed in its producer's manifest with the same
    /// digest, and the inventory is complete: 20 colliculus exchanges, 26
    /// original routing pairs and three bias pairs, beside their README and manifest.
    @Test(arguments: [("media", 20), ("routing", 26), ("biasRouting", 3)])
    func theHeldSamplesMatchTheirManifests(_ set: String, _ count: Int) throws {
        let folder = set == "media" ? VoiceSamples.media : (set == "routing" ? VoiceSamples.routing : VoiceSamples.biasRouting)
        let manifest = try String(contentsOf: folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        var listed: [String: String] = [:]
        for row in manifest.split(separator: "\n") {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            listed[String(parts[1])] = String(parts[0])
        }
        let names = try VoiceSamples.names(in: folder)
        #expect(names.filter { $0.hasSuffix(".json") }.count == count)
        #expect(Set(names) == Set(listed.keys).union(["README.md", "SHA256SUMS"]))
        for (name, digest) in listed {
            let data = try Data(contentsOf: folder.appendingPathComponent(name))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest, "\(name)")
        }
    }

    // MARK: colliculus

    /// Each voice-message exchange decodes through the phone's reader, and a
    /// refusal decodes to its code. The phone does not read usage records.
    @Test func everyMediaSampleDecodes() throws {
        for name in try VoiceSamples.names(in: VoiceSamples.media)
            where name.hasSuffix(".json") && name != "usage_read_with_caller.json" {
            let tag = String(name.dropLast(5))
            let exchange = try VoiceSamples.mediaExchange(tag)
            #expect(exchange["tag"] as? String == tag)
            let request = try #require(exchange["request"] as? [String: Any])
            let method = try #require((request["method"] as? String) ?? ((request["head"] as? [String: Any])?["method"] as? String))
            if exchange["frame"] as? String == "error" {
                let refusal = try VoiceSamples.mediaRefusal(tag)
                #expect(!refusal.code.isEmpty, "\(tag)")
                continue
            }
            let data = try VoiceSamples.mediaResult(tag)
            switch method {
            case VoiceWire.Method.contextForAgent: _ = try VoiceWire.contextReply(data)
            case VoiceWire.Method.uploadBegin: _ = try VoiceWire.uploadID(data)
            case VoiceWire.Method.uploadAppend, VoiceWire.Method.uploadStatus: _ = try VoiceWire.received(data)
            case VoiceWire.Method.uploadCommit: _ = try VoiceWire.committed(data)
            case VoiceWire.Method.submit: _ = try VoiceWire.jobID(data)
            case VoiceWire.Method.status: _ = try VoiceWire.jobStatus(data)
            case VoiceWire.Method.result: _ = try VoiceWire.transcript(data)
            default: Issue.record("\(tag) names an unexpected method \(method)")
            }
        }
    }

    @Test func theWordListAndItsVersionDecode() throws {
        guard case let .full(list) = try VoiceWire.contextReply(VoiceSamples.mediaResult("context_full")) else {
            Issue.record("context_full did not decode as a full list")
            return
        }
        #expect(list.version == "daa409851309dbf981c376fb808f3868ee941c4a146ed2f26d8de8696ea395a7")
        #expect(list.terms == [
            VoiceWordList.Term(text: "example-agent", weight: 1),
            VoiceWordList.Term(text: "example-colleague", weight: 0.4),
        ])
        #expect(list.privacy == .remoteAllowed && list.biasRemote)
        #expect(try VoiceWire.contextReply(VoiceSamples.mediaResult("context_unchanged"))
            == .unchanged(version: list.version))
    }

    @Test func theStatusesAndTheResultDecode() throws {
        #expect(try VoiceWire.jobStatus(VoiceSamples.mediaResult("status_queued")) == .queued)
        #expect(try VoiceWire.jobStatus(VoiceSamples.mediaResult("status_running")) == .running)
        #expect(try VoiceWire.jobStatus(VoiceSamples.mediaResult("status_done")) == .done)
        #expect(try VoiceWire.jobStatus(VoiceSamples.mediaResult("status_failed")) == .failed(code: "engine_empty_result"))
        #expect(try VoiceWire.transcript(VoiceSamples.mediaResult("result_done"))
            == VoiceTranscript(text: "Please open the example project.", noSpeech: false))
        #expect(try VoiceSamples.mediaRefusal("result_job_not_done").code == "job_not_done")
        #expect(try VoiceSamples.mediaRefusal("submit_routing_refused")
            == VoiceRefusal(code: "routing_refused", routingCode: "unknown_decision"))
        #expect(try VoiceSamples.mediaRefusal("submit_input_too_large").code == "input_too_large")
    }

    /// The bodies the phone builds are the samples' bodies, member for member.
    @Test func theMediaRequestBodiesAreTheSamples() throws {
        func params(_ tag: String) throws -> Any {
            let request = try #require(try VoiceSamples.mediaExchange(tag)["request"] as? [String: Any])
            return try #require(request["params"] ?? (request["head"] as? [String: Any])?["params"])
        }
        let audio = VoiceAudioFacts(
            mime: "audio/wav", bytes: 52,
            sha256: "0d9ba9d94bc0489c16cf911a06bae8aaad9c1e38ce184640af209ffd8d2feaf0")
        #expect(try VoiceSamples.sameJSON(
            VoiceWire.contextParams(agentID: "example-agent", ifVersion: nil), params("context_full")))
        #expect(try VoiceSamples.sameJSON(
            VoiceWire.contextParams(
                agentID: "example-agent",
                ifVersion: "daa409851309dbf981c376fb808f3868ee941c4a146ed2f26d8de8696ea395a7"),
            params("context_unchanged")))
        #expect(try VoiceSamples.sameJSON(VoiceWire.uploadBeginParams(audio), params("upload_begin")))
        #expect(try VoiceSamples.sameJSON(
            VoiceWire.uploadAppendParams(uploadID: "example-upload-voice", offset: 0), params("upload_append_framed")))
        #expect(try VoiceSamples.sameJSON(
            VoiceWire.uploadParams(uploadID: "example-upload-voice"), params("upload_commit")))
        #expect(try VoiceSamples.sameJSON(
            VoiceWire.uploadParams(uploadID: "example-upload-voice"), params("upload_status")))
        #expect(try VoiceSamples.sameJSON(VoiceWire.jobParams(jobID: "example-job-voice"), params("status_done")))
        #expect(try VoiceSamples.sameJSON(VoiceWire.jobParams(jobID: "example-job-unbiased"), params("result_done")))
        guard case let .full(list) = try VoiceWire.contextReply(VoiceSamples.mediaResult("context_full")) else {
            Issue.record("context_full did not decode as a full list")
            return
        }
        #expect(try VoiceSamples.sameJSON(
            VoiceWire.submitParams(
                clientJobID: "example-phone-message-1", model: "gpt-transcribe",
                decisionID: "example-decision-voice", objectID: "example-upload-voice", audio: audio,
                wordList: list),
            params("submit_accepted")))
        #expect(try VoiceSamples.sameJSON(
            VoiceWire.submitParams(
                clientJobID: "example-phone-message-agent", model: "gpt-transcribe",
                decisionID: "example-decision-voice", objectID: "example-upload-voice", audio: audio,
                wordList: list, agentID: "example-agent"),
            params("submit_ok_agent")))
        #expect(try VoiceSamples.sameJSON(
            VoiceWire.submitParams(
                clientJobID: "example-phone-message-2", model: "gpt-transcribe",
                decisionID: "example-unknown-decision", objectID: "example-upload-voice", audio: audio),
            params("submit_routing_refused")))
    }

    /// The framed append's payload is the 52-byte WAV whose digest the begin
    /// and the commit name.
    @Test func theFramedAppendCarriesTheRecordingsBytes() throws {
        let request = try #require(try VoiceSamples.mediaExchange("upload_append_framed")["request"] as? [String: Any])
        let encoded = try #require(request["payload_b64"] as? String)
        let payload = try #require(Data(base64Encoded: encoded))
        #expect(payload.count == 52)
        #expect(SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
            == "0d9ba9d94bc0489c16cf911a06bae8aaad9c1e38ce184640af209ffd8d2feaf0")
        let head = try #require(request["head"] as? [String: Any])
        #expect(head["method"] as? String == VoiceWire.Method.uploadAppend)
        #expect((head["params"] as? [String: Any])?["data"] == nil)
    }

    // MARK: Routing

    @Test(arguments: [
        ("voice-message-bias-caller-local", true),
        ("voice-message-no-bias-caller-local", false),
    ])
    func theWordListRoutingRequestsEqualTheSamples(_ name: String, _ hasTerms: Bool) throws {
        let list = VoiceWordList(
            version: "v1", terms: hasTerms ? [.init(text: "Fusiform", weight: 1)] : [],
            privacy: .remoteAllowed, biasRemote: true)
        let params = VoiceWire.selectParams(
            privacy: .remoteAllowed, durationMs: 30_000,
            phoneEngine: .init(languages: ["en-US"], maxDurationMs: VoiceRecorder.maximumDurationMs),
            wordList: list)
        let pair = try VoiceSamples.object(Data(contentsOf: VoiceSamples.biasRouting.appendingPathComponent("\(name).json")))
        let expected = try VoiceSamples.withoutLanguage(#require(pair["request"] as? [String: Any]))
        #expect(try VoiceSamples.sameJSON(["method": VoiceWire.Method.select, "params": params], expected))
        if !hasTerms { #expect(!containsBias(params)) }
    }

    @Test func theNewBiasRoutingRepliesDecode() throws {
        for name in ["voice-message-bias-caller-local", "voice-message-bias-remote", "voice-message-no-bias-caller-local"] {
            let pair = try VoiceSamples.object(Data(contentsOf: VoiceSamples.biasRouting.appendingPathComponent("\(name).json")))
            let choice = try VoiceWire.engineChoice(VoiceSamples.json(try #require(pair["reply"])))
            #expect(choice.callerLocal == (name != "voice-message-bias-remote"))
        }
    }

    @Test func anEmptyOrMissingPackSendsNoBias() throws {
        let empty = VoiceWordList(version: "empty", terms: [], privacy: .remoteAllowed, biasRemote: true)
        let lists: [VoiceWordList?] = [nil, empty]
        for list in lists {
            let selection = VoiceWire.selectParams(
                privacy: .remoteAllowed, durationMs: 30_000,
                phoneEngine: .init(languages: ["en-US"], maxDurationMs: 600_000), wordList: list)
            let submit = VoiceWire.submitParams(
                clientJobID: "job", model: "model", decisionID: "decision", objectID: "object",
                audio: .init(mime: "audio/wav", bytes: 52, sha256: "digest"), wordList: list)
            #expect(!containsBias(selection))
            #expect(!containsBias(submit))
            let engine = try #require((selection["caller_local"] as? [[String: Any]])?.first)
            #expect(try VoiceSamples.sameJSON(try #require(engine["bias_limit"]), ["unit": "phrases", "max": 100]))
        }
    }

    @Test func remoteBiasKeepsPackOrderWeightsAndTermsBeyondThePhoneLimit() throws {
        let terms: [VoiceWordList.Term] = [.init(text: " low ", weight: 0.1), .init(text: "high", weight: 1)]
            + (0..<101).map { .init(text: "repeated", weight: Double($0) / 100) }
        let list = VoiceWordList(version: "v1", terms: terms, privacy: .remoteAllowed, biasRemote: false)
        let params = VoiceWire.submitParams(
            clientJobID: "job", model: "model", decisionID: "decision", objectID: "object",
            audio: .init(mime: "audio/wav", bytes: 52, sha256: "digest"), wordList: list)
        let input = try #require(params["input"] as? [String: Any])
        #expect(input["language"] == nil)
        let bias = try #require(input["bias"] as? [String: Any])
        let sent = try #require(bias["terms"] as? [[String: Any]])
        #expect(sent.count == 103)
        #expect(sent[0]["text"] as? String == " low " && sent[0]["weight"] as? Double == 0.1)
        #expect(sent[1]["text"] as? String == "high" && sent[1]["weight"] as? Double == 1)
        #expect(sent.dropFirst(2).allSatisfy { $0["text"] as? String == "repeated" })
        #expect(sent.dropFirst(2).compactMap { $0["weight"] as? Double } == (0..<101).map { Double($0) / 100 })
    }

    private func containsBias(_ value: Any) -> Bool {
        if let object = value as? [String: Any] {
            return object["bias"] != nil || object.values.contains(where: containsBias)
        }
        if let array = value as? [Any] { return array.contains(where: containsBias) }
        return false
    }

    /// Replay the selection replies without reserializing their bodies. The
    /// three account pairs belong to colliculus, which redeems the decision
    /// when it runs the selected engine; the phone only selects.
    @Test func everyRoutingSampleDecodes() throws {
        var choices = 0
        var refusals = 0
        var redemptions: Set<String> = []
        for name in try VoiceSamples.names(in: VoiceSamples.routing) where name.hasSuffix(".json") {
            let tag = String(name.dropLast(5))
            let pair = try VoiceSamples.routingPair(tag)
            let request = try #require(pair["request"] as? [String: Any])
            if request["method"] as? String == "route.account_for" {
                redemptions.insert(tag)
                continue
            }
            #expect(request["method"] as? String == VoiceWire.Method.select)
            let bytes = try VoiceSamples.routingReply(tag)
            let reply = try VoiceWire.object(bytes)
            if reply["decision_id"] != nil {
                _ = try VoiceWire.engineChoice(bytes)
                choices += 1
            } else {
                #expect(VoiceRefusal.decode(reply) != nil, "\(name)")
                refusals += 1
            }
        }
        #expect(choices == 9 && refusals == 14)
        #expect(redemptions == ["decision-admitted", "decision-expired", "decision-caller-mismatch"])
    }

    /// An expired decision is refused as `unknown_decision` when colliculus
    /// redeems it; colliculus hands that code to the phone inside its
    /// `routing_refused`, which is the refusal the phone chooses again on.
    @Test func anExpiredDecisionIsRefusedAsUnknown() throws {
        let pair = try VoiceSamples.routingPair("decision-expired")
        let reply = try #require(pair["reply"] as? [String: Any])
        let refusal = try #require(VoiceRefusal.decode(reply))
        #expect(refusal.code == "unknown_decision")
        let params = try #require((pair["request"] as? [String: Any])?["params"] as? [String: Any])
        let chosen = try VoiceWire.engineChoice(VoiceSamples.routingResult("voice-message-transcribe"))
        #expect(params["decision_id"] as? String == chosen.decisionID)
        #expect(try VoiceSamples.mediaRefusal("submit_routing_refused").routingCode == refusal.code)
    }

    @Test func theRemoteAndThePhoneChoicesDecode() throws {
        let remote = try VoiceWire.engineChoice(VoiceSamples.routingResult("voice-message-transcribe"))
        #expect(remote == VoiceEngineChoice(
            decisionID: "dec_000000000000", model: "fixture-transcribe", provider: "media-vendor",
            module: "colliculus", callerLocal: false, callerLocalIndex: nil, expiresAtMs: 1_750_000_600_000))
        let phone = try VoiceWire.engineChoice(VoiceSamples.routingResult("voice-message-caller-local"))
        #expect(phone.callerLocal && phone.callerLocalIndex == 0 && phone.module == nil)
        #expect(phone.hasExpired(atMs: 1_750_000_600_000) && !phone.hasExpired(atMs: 1_750_000_599_999))
    }

    /// Routing's samples for its language filter. They name the language that is
    /// spoken, which the phone doesn't know and leaves out.
    @Test(arguments: [
        ("en-US", "voice-message-caller-local-en", true),
        ("fr-FR", "voice-message-caller-local-fr", false),
    ])
    func theLocaleAwareRequestsAndRepliesMatchTheSamples(_: String, _ name: String, _ callerLocal: Bool) throws {
        let englishOnly = OnDeviceSpeechRecognizer(locale: Locale(identifier: "en_US"))
        let params = VoiceWire.selectParams(
            privacy: .remoteAllowed, durationMs: 30_000,
            phoneEngine: .init(languages: englishOnly.languages, maxDurationMs: VoiceRecorder.maximumDurationMs))
        let request = try JSONSerialization.data(
            withJSONObject: ["method": VoiceWire.Method.select, "params": params],
            options: [.sortedKeys, .withoutEscapingSlashes])
        // These older locale pairs predate the phone's bias capability. Keep
        // their language checks and account for the capability added in v1.5.
        var expected = try VoiceSamples.object(VoiceSamples.routingRequest(name))
        var expectedParams = try #require(expected["params"] as? [String: Any])
        var expectedEngines = try #require(expectedParams["caller_local"] as? [[String: Any]])
        expectedEngines[0]["bias_limit"] = ["unit": "phrases", "max": 100]
        expectedParams["caller_local"] = expectedEngines
        expected["params"] = expectedParams
        #expect(try VoiceSamples.sameJSON(VoiceSamples.object(request), VoiceSamples.withoutLanguage(expected)))
        let engine = try #require((params["caller_local"] as? [[String: Any]])?.first)
        let format = try #require((params["requirements"] as? [String: Any])?["format"] as? String)
        #expect(engine["formats"] as? [String] == [format])
        #expect(engine["languages"] as? [String] == ["en-US"])

        let bytes = try VoiceSamples.routingReply(name)
        let choice = try VoiceWire.engineChoice(bytes)
        #expect(choice == VoiceEngineChoice(
            decisionID: callerLocal ? "dec_000000000008" : "dec_000000000009",
            model: callerLocal ? "phone-transcriber" : "fixture-transcribe",
            provider: callerLocal ? "apple" : "media-vendor",
            module: callerLocal ? nil : "colliculus", callerLocal: callerLocal, local: callerLocal,
            callerLocalIndex: callerLocal ? 0 : nil, expiresAtMs: 1_750_000_600_000))
        let reply = try VoiceWire.object(bytes)
        if callerLocal {
            #expect(reply["price"] == nil)
        } else {
            let price = try #require(reply["price"] as? [String: Any])
            #expect(price["basis"] as? String == "metered")
            #expect(price["estimated_task_usd"] as? Double == 0.00225)
        }
    }

    @Test func thePhoneOffersItsOwnLanguageAndAsksForNone() throws {
        let recognizer = OnDeviceSpeechRecognizer(locale: Locale(identifier: "fr_FR"))
        #expect(recognizer.language == "fr-FR")
        #expect(recognizer.languages == ["fr-FR"])
        let params = VoiceWire.selectParams(
            privacy: .remoteAllowed, durationMs: 30_000,
            phoneEngine: .init(languages: recognizer.languages, maxDurationMs: VoiceRecorder.maximumDurationMs))
        let requirements = try #require(params["requirements"] as? [String: Any])
        let engine = try #require((params["caller_local"] as? [[String: Any]])?.first)
        #expect(requirements["language"] == nil)
        #expect(engine["languages"] as? [String] == ["fr-FR"])
    }

    /// Selection is addressed to routing, with no ambient caller fields and
    /// no key conversion between its published reply and the voice decoder.
    @Test func theSelectionUsesStriatumAndKeepsItsWireShape() throws {
        let method = VoiceWire.Method.select
        #expect(method == "route.select")
        #expect(FedManagementClient.moduleOverrides[method] == "striatum")
        #expect(FedManagementClient.identityFreeOperations.contains(method))
        #expect(FedManagementClient.verbatimReplyOperations.contains(method))
        let params = VoiceWire.selectParams(privacy: .remoteAllowed, durationMs: 30_000, phoneEngine: nil)
        let wire = try FedManagementClient.wireParams(
            params, harness: "alfonso", sessionID: "ses", callerDirectory: "/", method: method)
        #expect(Set(wire.keys) == Set(params.keys))
        let body = try VoiceSamples.routingReply("voice-message-caller-local")
        let reply = try FedManagementClient.decodeReply(body: body, method: method)
        let object = try VoiceWire.object(reply)
        #expect(object["decision_id"] as? String == "dec_000000000004")
        #expect(object["expires_at_ms"] != nil && object["decisionId"] == nil)
        #expect((object["engine"] as? [String: Any])?["caller_local"] as? Bool == true)
        #expect(try VoiceWire.engineChoice(reply).callerLocal)
    }
}

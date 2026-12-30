import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct VoiceSampleTests {
    // MARK: Held bytes

    /// Every held file is listed in its producer's manifest with the same
    /// digest, and the inventory is complete: 20 colliculus exchanges, 26
    /// original routing pairs and three bias pairs, beside their README and manifest.
    @Test(arguments: [("media", 21), ("routing", 26), ("biasRouting", 3)])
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
        #expect(list.version == "8878ea1ef29f899e89a12430ecf1a849518e72d70e895b325fb97bff755c1492")
        // The names that everybody's recordings can have come first, then those of this computer.
        #expect(list.terms == ["Fonso", "Fonsos", "Alfonso", "CortexKit", "Claude"].map { VoiceWordList.Term(text: $0, weight: 1) } + [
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
        guard case .failed("engine_empty_result", nil, nil, let told?) = try VoiceWire.jobStatus(VoiceSamples.mediaResult("status_failed")) else {
            Issue.record("status_failed isn't a failure with a reason")
            return
        }
        #expect(told.trouble(on: nil)?.first.code == "no_words_found")
        #expect(try VoiceWire.transcript(VoiceSamples.mediaResult("result_done"))
            == VoiceTranscript(text: "Please open the example project.", noSpeech: false))
        #expect(try VoiceSamples.mediaRefusal("result_job_not_done").code == "job_not_done")
        var refused = try VoiceSamples.mediaRefusal("submit_routing_refused")
        #expect(refused.told?.trouble(on: nil)?.first.code == "no_model_available")
        refused.told = nil
        #expect(refused == VoiceRefusal(code: "routing_refused", routingCode: "unknown_decision"))
        #expect(try VoiceSamples.mediaRefusal("submit_privacy_local_only").serviceCause == .localOnly)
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
                ifVersion: "8878ea1ef29f899e89a12430ecf1a849518e72d70e895b325fb97bff755c1492"),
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

    /// The person reads "Cingulate" and says it. The recognizer takes the first words, and a word in a sentence that isn't on the list stays off it.
    @Test func whatThePersonReadsComesFirstAndLeavesNoOtherTrace() throws {
        let terms: [VoiceWordList.Term] = [.init(text: "Prefrontal", weight: 1), .init(text: "Cingulate", weight: 0.2), .init(text: "Entorhinal", weight: 0.6)]
        let list = VoiceWordList(version: "v1", terms: terms, privacy: .localOnly, biasRemote: false)
        #expect(list.contextualStrings(limit: 2) == ["Prefrontal", "Entorhinal"])
        #expect(list.spelled(from: [], languages: ["en"]) == list)

        let read = list.spelled(from: ["Does Cingulate ask Harbour House?"], languages: ["en"])
        #expect(read.contextualStrings(limit: 1) == ["Cingulate"])
        #expect(Set(read.contextualStrings()) == Set(terms.map(\.text)))
        #expect(read.terms.first { $0.text == "Cingulate" }?.weight == 0.2)
        #expect(read.privacy == .localOnly && read.version == "v1" && !read.biasRemote)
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

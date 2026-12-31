import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct GeminiCallWireTests {
    private typealias Wire = GeminiCallWire
    private let callID = "example-gemini-call"
    private let interactionID = "example-gemini-interaction"

    private func sample(_ tag: String) throws -> FedJSONObject {
        try FedJSONObject(jsonData: Data(contentsOf: CallSamples.folder("phone-gemini-live-v1")
            .appendingPathComponent(tag + ".json")))
    }

    private func object(_ value: FedJSONValue?) throws -> FedJSONObject {
        guard case let .object(object)? = value else { throw CallsStrictReply.malformed }
        return object
    }

    private func string(_ value: FedJSONValue?) throws -> String {
        guard case let .string(string)? = value else { throw CallsStrictReply.malformed }
        return string
    }

    private func integer(_ value: FedJSONValue?) throws -> UInt64 {
        guard case let .integer(integer)? = value else { throw CallsStrictReply.malformed }
        return UInt64(integer)
    }

    private func array(_ value: FedJSONValue?) throws -> [FedJSONValue] {
        guard case let .array(array)? = value else { throw CallsStrictReply.malformed }
        return array
    }

    private func report(_ params: FedJSONObject) throws -> Wire.Report {
        let transcript = try array(params["transcript"]).map { value -> Wire.TranscriptLine in
            let line = try object(value)
            let speaker = try string(line["speaker"])
            return Wire.TranscriptLine(lineID: try string(line["line_id"]),
                speaker: try #require(Wire.TranscriptLine.Speaker(rawValue: speaker)),
                text: try string(line["text"]))
        }
        return Wire.Report(seq: try integer(params["seq"]), usage: try array(params["usage"]).map(object),
                           transcript: transcript, said: try array(params["said"]).map(string))
    }

    private func decode(_ body: Data, _ method: String) throws -> Data {
        try CallsStrictReply.$inCalls.withValue(true) {
            try FedManagementClient.decodeReply(body: body, method: method,
                source: FedManagementClient.moduleSource(for: method))
        }
    }

    private func encode(_ params: [String: any Sendable], _ method: String) throws -> FedJSONObject {
        try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused", callerDirectory: "/",
                                           method: method)
    }

    @Test func recordedRequestsAndRepliesUseTheProductionWire() throws {
        let token = try sample("token_ok")
        let pass = try Wire.token(decode(object(token["answer"]).jsonData(), RealtimeWire.Method.token),
                                  model: "gemini-live-1", nowEpochMs: 1)
        let tools: [String: Wire.ToolResult] = [
            "tool_call_ask_answered": .init(text: "The release is ready.", isError: false),
            "tool_call_ask_timeout": .init(text: "Lookup timed out. Offer to look into it properly instead.", isError: true),
            "tool_call_hand_off_delivery_failed": .init(text: "Delivery failed.", isError: true),
            "tool_call_hand_off_empty": .init(text: "Nothing new to pass on.", isError: false),
            "tool_call_hand_off_passed": .init(text: "Passed on. The answer will be read out on this call when it comes.", isError: false),
            "tool_call_hand_off_timeout": .init(text: "Delivery not confirmed.", isError: true),
            "tool_call_unknown": .init(text: "could not do that", isError: true),
            "duplex_tool_call_hand_off_passed": .init(
                text: "Passed on. The person can ask for the answer at any time, and it will also be in the chat.", isError: false),
            "duplex_tool_call_check_replies_no_answer": .init(text: "No answer yet.", isError: false),
            "duplex_tool_call_check_replies_answered": .init(text: """
                [your full self answered the request you passed on; the person didn't say this and hasn't heard it: tell them now]
                The release is ready.
                """, isError: false),
        ]
        let watches: [String: Wire.WatchEvent] = ["watch_say": .say(id: "say-1", text: """
                [your full self answered the request you passed on; the person didn't say this and hasn't heard it: tell them now]
                The release is ready.
                """),
            "watch_ended": .ended(cause: nil)]
        var frames: [String: Int] = [:]
        var negativeRequestsWritten = 0
        for name in try VoiceSamples.names(in: CallSamples.folder("phone-gemini-live-v1")) where name.hasSuffix(".json") {
            let tag = String(name.dropLast(5))
            let exchange = try sample(tag)
            #expect(exchange["tag"] == .string(tag))
            let request = try object(exchange["request"])
            let method = try string(request["method"])
            let params = try object(request["params"])
            let answer = try object(exchange["answer"])
            let frame = try string(exchange["frame"])
            frames[frame, default: 0] += 1
            let outgoing: [String: any Sendable]
            switch method {
            case RealtimeWire.Method.token:
                let model = try string(params["model"])
                #expect(model == (tag.hasPrefix("duplex_") ? "gemini-live-duplex-1" : "gemini-live-1"))
                let plain = try Wire.tokenParams(agentID: string(params["agent_id"]), callID: callID,
                                                 decisionID: string(params["decision_id"]), model: model)
                outgoing = RealtimeWire.saying(language: "tr-TR", in: plain, takesLanguage: tag == "token_languages_ok")
                if frame == "error" {
                    let refusal = try #require(Wire.refusal(recordedError(answer, method: method)))
                    if tag == "token_admission_lapsed" {
                        // The call has ended at the computer, so this id is never good again.
                        #expect(refusal.code == "call_id_reuse")
                        #expect(refusal.refusalClass == .permanent)
                        #expect(!refusal.firstTokenMayHaveBoundCall)
                        #expect(!refusal.canRetryRenewal)
                    } else {
                        #expect(refusal.code == "protocol_unsupported")
                        #expect(refusal.refusalClass == .permanent)
                        #expect(!refusal.firstTokenMayHaveBoundCall)
                        if try encode(outgoing, method) == params { negativeRequestsWritten += 1 }
                        continue
                    }
                } else {
                    let pass = try Wire.token(decode(answer.jsonData(), method), model: model, nowEpochMs: 1)
                    #expect(pass.interactionID == interactionID)
                    #expect(pass.expiresAtMs == 60_000)
                    #expect(pass.connectURL?.absoluteString == "https://example.invalid/gemini-live/connect")
                    #expect(!String(reflecting: pass).contains(pass.token))
                    #expect(!String(reflecting: pass).contains("example.invalid"))
                }
            case FedOperation.realtimeCallStarted.rawValue:
                outgoing = try Wire.callStartedParams(callID: callID, pass: pass)
                try Wire.callStarted(decode(answer.jsonData(), method), callID: callID, interactionID: interactionID)
            case FedOperation.realtimeCallReport.rawValue:
                outgoing = try Wire.callReportParams(callID: callID, report: report(params))
                #expect(try Wire.reportAck(decode(answer.jsonData(), method), expectedSeq: 1) == 1)
            case FedOperation.realtimeToolCall.rawValue:
                let expected = try #require(tools[tag])
                let result = try Wire.toolResult(decode(answer.jsonData(), method))
                #expect(result.text.utf8.elementsEqual(expected.text.utf8))
                #expect(result.isError == expected.isError)
                let id = try string(params["tool_call_id"])
                let name = try string(params["name"])
                let args = try object(params["arguments"])
                let elapsed = try integer(params["elapsed_ms"])
                if ["tool_call_ask_timeout", "tool_call_hand_off_timeout"].contains(tag) {
                    // The computer recordings exercise a timeout at exactly 15 s.
                    // A phone at that deadline must answer locally, not send it.
                    #expect(elapsed == 15_000)
                    #expect(throws: Wire.RequestError.invalidFields) {
                        _ = try Wire.toolCallParams(callID: callID, toolCallID: id, name: name, arguments: args, elapsedMs: elapsed)
                    }
                    continue
                }
                outgoing = try Wire.toolCallParams(callID: callID, toolCallID: id, name: name, arguments: args, elapsedMs: elapsed)
            case FedOperation.realtimeWatch.rawValue:
                outgoing = try Wire.watchParams(callID: callID)
                let event = try Wire.watchEvent(answer.jsonData(), callID: callID)
                if tag == "watch_ended_spend_limit_reached" {
                    guard case let .ended(cause, told) = event else { Issue.record("\(tag) isn't an end"); continue }
                    #expect(cause == .spendingLimit() && told?.trouble(on: nil)?.first.code == "spending_approval_open")
                } else {
                    #expect(event == watches[tag])
                }
            case FedOperation.realtimeCallEnded.rawValue:
                let reports = try array(object(params["final"])["reports"]).map { try report(object($0)) }
                outgoing = try Wire.callEndedParams(callID: callID, reports: reports)
                #expect(try Wire.callEnded(decode(answer.jsonData(), method), callID: callID) == nil)
            default:
                Issue.record("Unhandled recording \(tag)")
                continue
            }
            #expect(try encode(outgoing, method) == params, "\(tag)")
        }
        #expect(frames == ["response": 18, "error": 3, "stream_data": 3])
        #expect(negativeRequestsWritten == 0)
    }

    private func recordedError(_ answer: FedJSONObject, method: String, module: String? = nil) throws -> any Error {
        try FedManagementClient.moduleSource(for: method, module: module).attributing(FedFailure.moduleError(
            code: string(answer["code"]), message: string(answer["message"]), detail: answer["detail"]))
    }

    @Test func realtimeRegistrationPreservesIdentityFreeTrackedMutations() throws {
        for operation in [FedOperation.realtimeToolCall, .realtimeCallReport] {
            #expect(operation.isMutation)
            #expect(!operation.schedulesAsRead)
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == "colliculus")
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation.rawValue))
            #expect(try encode(["call_id": callID], operation.rawValue).keys.count == 1)
        }
        #expect(try encode(Wire.callEndedParams(callID: callID), FedOperation.realtimeCallEnded.rawValue)
            == FedJSONObject.snapshot(RealtimeWire.callParams(callID: callID)))
        #expect(try encode(Wire.callEndedParams(callID: callID, reports: []), FedOperation.realtimeCallEnded.rawValue)["final"] != nil)
    }

    @Test func tokenRenewalUsesTheSameSelectionEvenAfterTheRoutingDecisionExpires() throws {
        let route = try GeminiRouteReader.selection(decode(routeReply(engine: googleEngine), RealtimeWire.Method.select))
        let original = try Wire.tokenParams(agentID: "example-agent", callID: callID, decisionID: route.decisionID,
                                            model: route.model)
        let method = RealtimeWire.Method.token
        let answer = try object(sample("token_ok")["answer"])
        let first = try Wire.token(decode(answer.jsonData(), method), model: route.model, nowEpochMs: 1)
        // Synthetic renewal at t=50,000, after route expiry at t=42. The first
        // pass still permits renewal, and the same decision is sent unchanged.
        for expiry in [52_000, 60_000, 90_000] {
            let renewal = try tokenReply(answer, replacing: ["expires_at_ms": .integer(UInt64(expiry)),
                "connect_url": .string("https://example.invalid/replacement?pass=synthetic%2Fpass")])
            let pass = try Wire.token(decode(renewal, method), model: route.model, nowEpochMs: 50_000,
                                      interactionID: first.interactionID)
            #expect(pass.interactionID == first.interactionID)
            #expect(pass.expiresAtMs == UInt64(expiry))
            #expect(pass.connectURL?.absoluteString == "https://example.invalid/replacement?pass=synthetic%2Fpass")
            #expect(try encode(Wire.tokenParams(agentID: "example-agent", callID: callID, decisionID: route.decisionID,
                                                model: route.model), method)
                == encode(original, method))
        }
    }

    /// Both models speak one protocol, but a pass for the other model is
    /// refused like a pass for any unknown one.
    @Test(arguments: [("token_ok", "gemini-live-1", "gemini-live-duplex-1"),
                      ("duplex_token_ok", "gemini-live-duplex-1", "gemini-live-1")])
    func tokenBindsProtocolProviderModelExpiryAndInteraction(_ tag: String, _ model: String, _ other: String) throws {
        let answer = try object(sample(tag)["answer"])
        let method = RealtimeWire.Method.token
        for key in ["provider", "model", "protocol", "interaction_id", "expires_at_ms", "token_ref"] {
            let raw = try tokenReply(answer, removing: key)
            try expectMalformed { _ = try Wire.token(decode(raw, method), model: model, nowEpochMs: 1) }
        }
        let changes: [[String: FedJSONValue]] = [["provider": .string("openai")], ["model": .string(other)], ["model": .string("gemini-live-2")],
            ["protocol": .string("openai_realtime")], ["interaction_id": .string("")], ["expires_at_ms": .integer(1)]]
        for change in changes {
            let raw = try tokenReply(answer, replacing: change)
            try expectMalformed { _ = try Wire.token(decode(raw, method), model: model, nowEpochMs: 1) }
        }
        try expectMalformed {
            _ = try Wire.token(decode(answer.jsonData(), method), model: model, nowEpochMs: 1, interactionID: "other")
        }
        let surplus = Data(#"{"result":{"protocol":"gemini_live","interaction_id":"synthetic","expires_at_ms":1.0},"surplus":true}"#.utf8)
        try expectMalformed { _ = try decode(surplus, method) }
        let noURL = try Wire.token(decode(tokenReply(answer, removing: "connect_url"), method), model: model, nowEpochMs: 1)
        #expect(noURL.connectURL == nil)
    }

    @Test func theConnectAddressMustBeAPlainHTTPSOne() throws {
        let gemini = try object(sample("token_ok")["answer"])
        let method = RealtimeWire.Method.token
        let prefix = "https://example.invalid/"
        let atLimit = prefix + String(repeating: "a", count: 2048 - prefix.utf8.count)
        for url in ["http://example.invalid", "https:example.invalid", "https:///path", "https://@example.invalid",
            "https://name:pass@example.invalid", "https://example.invalid/#", "https://example.invalid/a b", atLimit + "a"] {
            let geminiRaw = try tokenReply(gemini, replacing: ["connect_url": .string(url)])
            try expectMalformed { _ = try Wire.token(decode(geminiRaw, method), model: "gemini-live-1", nowEpochMs: 1) }
        }
        #expect(try Wire.token(decode(tokenReply(gemini, replacing: ["connect_url": .string(atLimit)]), method),
                               model: "gemini-live-1", nowEpochMs: 1).connectURL?.absoluteString == atLimit)
    }

    private func tokenReply(_ answer: FedJSONObject, removing key: String? = nil,
                            replacing changes: [String: FedJSONValue] = [:]) throws -> Data {
        var result = try object(answer["result"]).dictionary
        if let key { result[key] = nil }
        result.merge(changes) { _, value in value }
        return try FedJSONObject(["result": .object(FedJSONObject(result))]).jsonData()
    }

    @Test func refusalsKeepTheirClassAndReasonWithoutInferringDelivery() throws {
        let method = RealtimeWire.Method.token
        // Synthetic permanent counterpart to the transient recording.
        let permanent = Data(#"{"code":"admission_lapsed","detail":{"class":"permanent"},"message":"synthetic refusal"}"#.utf8)
        let lapsed = try #require(Wire.refusal(recordedError(FedJSONObject(jsonData: permanent), method: method)))
        #expect(lapsed.refusalClass == .permanent)
        #expect(lapsed.firstTokenMayHaveBoundCall)
        #expect(!lapsed.canRetryRenewal)

        let front = Data(#"{"code":"front_unavailable","detail":{"class":"future-class","reason":"future-reason"},"message":"private text"}"#.utf8)
        let answer = try FedJSONObject(jsonData: front)
        let refusal = try #require(Wire.refusal(recordedError(answer, method: method)))
        #expect(refusal.reason == "future-reason")
        #expect(refusal.refusalClass == .unknown("future-class"))
        #expect(!refusal.firstTokenMayHaveBoundCall)
        #expect(!refusal.canRetryRenewal)
        #expect(!String(reflecting: refusal).contains("private text"))
        #expect(try Wire.refusal(recordedError(answer, method: method, module: "unrelated")) == nil)

        let oversize = FedFailure.moduleError(code: "invalid_params", detail: .object(try FedJSONObject.snapshot([
            "class": "permanent", "field": "size",
        ])))
        let sized = FedManagementClient.moduleSource(for: FedOperation.realtimeCallReport.rawValue).attributing(oversize)
        guard case .refused(let error) = SettledMutation(failure: sized) else {
            Issue.record("A size refusal is not an acknowledgement")
            return
        }
        #expect(Wire.refusal(error)?.refusalClass == .permanent)
    }

    @Test func strictReplyChecksAreScopedAndRejectInvalidAckAndExpiry() throws {
        let report = FedOperation.realtimeCallReport.rawValue
        let token = RealtimeWire.Method.token
        for invalid in ["true", "1.0", "-1", "9007199254740992", "0.5"] {
            let ack = Data(#"{"result":{"acked_seq":\#(invalid)}}"#.utf8)
            let expires = Data(#"{"result":{"expires_at_ms":\#(invalid)}}"#.utf8)
            try expectMalformed { _ = try FedManagementClient.decodeReply(body: ack, method: report) }
            try expectMalformed { _ = try decode(expires, token) }
        }
        let good = Data(#"{"result":{"acked_seq":1,"additive_field":{"fraction":0.5}}}"#.utf8)
        #expect(try Wire.reportAck(FedManagementClient.decodeReply(body: good, method: report), expectedSeq: 1) == 1)
        try expectMalformed { _ = try Wire.reportAck(decode(good, report), expectedSeq: 2) }
        for invalid in [#"{"result":{},"extra":"do not quote me"}"#, #"{"result":{},"\u0072esult":{}}"#,
                        #"{"result":{"é":1,"e\u0301":2}}"#, #"{"result":[]}"#] {
            let body = Data(invalid.utf8)
            for operation in [token, FedOperation.realtimeCallStarted.rawValue, FedOperation.realtimeCallEnded.rawValue,
                              report, FedOperation.realtimeToolCall.rawValue] {
                try expectMalformed { _ = try decode(body, operation) }
            }
        }
        for operation in [token, FedOperation.realtimeCallStarted.rawValue, FedOperation.realtimeCallEnded.rawValue] {
            let body = Data(#"{"result":{"expires_at_ms":1.0},"extension":"unrelated"}"#.utf8)
            #expect(try FedManagementClient.decodeReply(body: body, method: operation).count > 0)
        }
        let notString = Data(#"{"result":{"result":{"text":"not a string answer"},"is_error":false}}"#.utf8)
        try expectMalformed { _ = try Wire.toolResult(decode(notString, FedOperation.realtimeToolCall.rawValue)) }
    }

    @Test func retainedMalformedSuccessIsIndeterminateAndAValidToolAnswerIsReadable() async throws {
        let method = FedOperation.realtimeToolCall.rawValue
        let malformed = Data(#"{"result":{"result":"private tool text","is_error":false},"extra":1}"#.utf8)
        let unreadable = RawCallsTransport(settledReply: malformed)
        do {
            _ = try await VoiceTranscriber.trackedCall(method, [:], over: unreadable)
            Issue.record("Surplus envelope member survived retained-reply decode")
        } catch {
            guard case .indeterminate = SettledMutation(failure: error) else {
                Issue.record("Malformed retained reply was not indeterminate")
                return
            }
            #expect(!String(reflecting: error).contains("private tool text"))
        }
        #expect(await unreadable.methods == [method, "settled"])

        let valid = RawCallsTransport(settledReply: Data(#"{"result":{"result":"synthetic", "is_error":false}}"#.utf8))
        let result = try await VoiceTranscriber.trackedCall(method, [:], over: valid)
        #expect(try Wire.toolResult(result) == .init(text: "synthetic", isError: false))
    }

    private func expectMalformed(_ work: () throws -> Void) throws {
        do {
            try work()
            Issue.record("Expected malformedReply")
        } catch let error as ManagementCallError {
            #expect(error.malformedReply)
            #expect(error.managementCode == nil)
            #expect(error.message == "Unreadable call reply")
        }
    }

    private var googleEngine: String {
        #""provider":"google","module":"colliculus","model":"gemini-live-1","local":false,"caller_local":false"#
    }

    private func routeReply(engine: String, extraResultMember: String = "") -> Data {
        Data(#"{"result":{"decision_id":"synthetic-route","expires_at_ms":42,\#(extraResultMember)"engine":{\#(engine)}}}"#.utf8)
    }

    /// Right after its computer woke up, routing doesn't know its AI keys yet.
    @Test func aCallAsksRoutingAgainWhenItIsNotReady() async throws {
        let waking = RealtimeComputer()
        waking.answer(RealtimeWire.Method.select, [
            .failure(FedFailure.moduleError(code: "routing_not_ready", detail: .object(["retry_after_ms": .integer(1_000)]))),
            .reply(GeminiSessionRig.route("gemini-live-1")),
        ])
        let selection = try await CallSelection.select(over: waking) { wait in #expect(wait == .seconds(1)) }
        #expect(selection.route == .gemini)
        #expect(waking.methods.count == 2)
    }

    /// Both Gemini models are taken by their exact names, on their exact route.
    @Test(arguments: ["gemini-live-1", "gemini-live-duplex-1"])
    func selectionOnlyAdmitsExactGoogleRoutes(_ model: String) async throws {
        let exact = googleEngine.replacingOccurrences(of: "gemini-live-1", with: model)
        let supported = RawCallsTransport(trackedReply: routeReply(engine: exact))
        let selection = try await CallSelection.select(over: supported)
        #expect(selection.route == .gemini)
        #expect(selection.model == model && selection.decisionID == "synthetic-route")

        for pair in [(#""provider":"google","#, ""), (#""provider":"google""#, #""provider":"openai""#),
            (#""module":"colliculus","#, ""), (#""module":"colliculus""#, #""module":"routing""#),
            (model, "gemini-live-2"), (model, "gemini-live-duplex-2"), (model, "gemini-live-duplex"),
            (model, "gemini-live"), (model, model.uppercased()), (model, model + "-preview"), (model, "gpt-realtime-2.1"),
            (#""local":false,"#, ""), (#","caller_local":false"#, ""),
            (#""local":false"#, #""local":true"#), (#""caller_local":false"#, #""caller_local":true"#),
            (#""local":false"#, #""local":0"#), (#""caller_local":false"#, #""caller_local":"false""#)] {
            let engine = exact.replacingOccurrences(of: pair.0, with: pair.1)
            try await expectUnsupported(routeReply(engine: engine))
        }
    }

    /// The recorded route to an OpenAI model that isn't GPT-Live.
    @Test func anOrdinaryOpenAIRouteIsUnsupported() async throws {
        try await expectUnsupported(VoiceSamples.routingReply("voice-front-token-realtime"))
    }

    private func expectUnsupported(_ reply: Data) async throws {
        let transport = RawCallsTransport(trackedReply: reply)
        await #expect(throws: CallSelectionError.unsupported) { _ = try await CallSelection.select(over: transport) }
        #expect(await transport.methods == [RealtimeWire.Method.select])
    }

    @Test func routeContextSurvivesLiveAndTrackedRecoveryWithoutLeakingToConcurrentSelections() async throws {
        let (entered, enteredSignal) = AsyncStream<Void>.makeStream()
        let (resume, resumeSignal) = AsyncStream<Void>.makeStream()
        let unrelated = routeReply(engine: googleEngine, extraResultMember: #""price_extension":1.0,"#)
        let suspended = RawCallsTransport(trackedReply: unrelated, beforeTracked: {
            enteredSignal.yield()
            for await _ in resume { break }
        })
        let calls = Task { try await CallSelection.select(over: suspended) }
        for await _ in entered { break }
        defer { resumeSignal.finish() }
        let other = RawCallsTransport(trackedReply: unrelated)
        #expect(try await VoiceTranscriber.trackedCall(RealtimeWire.Method.select, CallWire.selectParams(), over: other).count > 0)
        resumeSignal.yield()
        await #expect(throws: ManagementCallError.self) { _ = try await calls.value }
        #expect(await suspended.contexts == [true])
        #expect(await other.contexts == [false])

        let valid = RawCallsTransport(settledReply: routeReply(engine: googleEngine))
        #expect(try await CallSelection.select(over: valid).route == .gemini)
        #expect(await valid.contexts == [true, true])

        for flags in [#""local":true,"\u006cocal":false"#, #""local":false,"\u006cocal":true"#] {
            let raw = routeReply(engine: googleEngine.replacingOccurrences(of: #""local":false"#, with: flags))
            for settled in [false, true] {
                let transport = settled ? RawCallsTransport(settledReply: raw) : RawCallsTransport(trackedReply: raw)
                do {
                    let selection = try await CallSelection.select(over: transport)
                    Issue.record("An ambiguous route was read as \(selection.model)")
                } catch let error as ManagementCallError {
                    #expect(error.malformedReply)
                }
                #expect(await transport.methods == (settled ? [RealtimeWire.Method.select, "settled"] : [RealtimeWire.Method.select]))
                #expect(await transport.contexts == (settled ? [true, true] : [true]))
            }
        }
    }

    @Test func rawVendorArgumentsAndUsagePreserveTypesAndRejectLossyInput() throws {
        let tool = FedOperation.realtimeToolCall.rawValue
        let report = FedOperation.realtimeCallReport.rawValue
        let end = FedOperation.realtimeCallEnded.rawValue
        let values: [(String, FedJSONValue)] = [("true", .boolean(true)), ("0", .integer(0)), ("0.5", .number(0.5)),
            ("9007199254740991", .integer(9_007_199_254_740_991)), ("null", .null)]
        for (raw, expected) in values {
            let args = try FedJSONObject(jsonData: Data(#"{"nested":["é\"\\",{"v":\#(raw)}]}"#.utf8))
            let usage = try FedJSONObject(jsonData: Data(#"{"event_type":"usage_update","usage":{"v":\#(raw)}}"#.utf8))
            let built = try encode(Wire.toolCallParams(callID: callID, toolCallID: "tool", name: "ask",
                                                        arguments: args, elapsedMs: 1), tool)
            #expect(built["arguments"] == .object(args))
            let nested = try array(object(built["arguments"])["nested"])
            #expect(nested.first == .string("é\"\\"))
            #expect(try object(nested[1])["v"] == expected)
            let batch = Wire.Report(seq: 1, usage: [usage], transcript: [], said: [])
            #expect(try encode(Wire.callReportParams(callID: callID, report: batch), report)["usage"] == .array([.object(usage)]))
            let final = try object(encode(Wire.callEndedParams(callID: callID, reports: [batch]), end)["final"])
            let stored = try object(array(final["reports"]).first)
            #expect(stored["usage"] == .array([.object(usage)]))
            #expect(try object(usage["usage"])["v"] == expected)
        }
        for members in [#""v":1.0"#, #""v":-1"#, #""v":9007199254740992"#, #""v":1e999"#,
                        #""v":1,"\u0076":2"#, #""é":1,"e\u0301":2"#] {
            let args = Data("{\(members)}".utf8)
            let usage = Data(#"{"event_type":"usage_update","usage":{\#(members)}}"#.utf8)
            var admitted = 0
            #expect(throws: (any Error).self) {
                _ = try Wire.toolCallParams(callID: callID, toolCallID: "tool", name: "ask",
                                            arguments: FedJSONObject(jsonData: args), elapsedMs: 1)
                admitted += 1
            }
            #expect(throws: (any Error).self) {
                let batch = try Wire.Report(seq: 1, usage: [FedJSONObject(jsonData: usage)], transcript: [], said: [])
                _ = try Wire.callReportParams(callID: callID, report: batch)
                admitted += 1
            }
            #expect(admitted == 0)
        }
    }

    @Test func usageAdmittedByAnOrdinaryEncoderMustAlsoFitTheDeeperFinalEnvelope() throws {
        let reportMethod = FedOperation.realtimeCallReport.rawValue
        let endMethod = FedOperation.realtimeCallEnded.rawValue
        var crossed = false
        var fitBoth = false
        for depth in 119...128 {
            let tree = String(repeating: "{\"a\":", count: depth) + "0" + String(repeating: "}", count: depth)
            let data = Data(#"{"event_type":"usage_update","usage":\#(tree)}"#.utf8)
            guard let usage = try? FedJSONObject(jsonData: data) else { continue }
            var nested: any Sendable = 0
            for _ in 0..<depth { nested = ["a": nested] }
            let value: [String: any Sendable] = ["event_type": "usage_update", "usage": nested]
            let report: [String: any Sendable] = ["seq": 1, "usage": [value], "transcript": [String](), "said": [String]()]
            var ordinary = report
            ordinary["call_id"] = callID
            guard (try? encode(ordinary, reportMethod)) != nil else { continue }
            let final: [String: any Sendable] = ["call_id": callID, "final": ["reports": [report]]]
            let typed = Wire.Report(seq: 1, usage: [usage], transcript: [], said: [])
            if (try? encode(final, endMethod)) == nil {
                crossed = true
                #expect(throws: Wire.RequestError.unrepresentable) { _ = try Wire.callReportParams(callID: callID, report: typed) }
            } else {
                _ = try Wire.callReportParams(callID: callID, report: typed)
                fitBoth = true
            }
        }
        #expect(crossed)
        #expect(fitBoth)
    }

    @Test func toolArgumentsAndWholeParamsEnforceIndependentEncodedBoundaries() throws {
        let method = FedOperation.realtimeToolCall.rawValue
        let empty = try FedJSONObject(jsonData: Data(#"{"blob":""}"#.utf8))
        let argBase = try empty.jsonData().count
        let toolBase = try encode(Wire.toolCallParams(callID: callID, toolCallID: "t", name: "n", arguments: empty, elapsedMs: 0), method)
            .jsonData().count - 1
        var argumentSizes: [Int] = []
        var requestSizes: [Int] = []
        for delta in [-1, 0, 1] {
            let args = try FedJSONObject(jsonData: Data(#"{"blob":"\#(String(repeating: "a", count: 65_536 + delta - argBase))"}"#.utf8))
            #expect(try args.jsonData().count == 65_536 + delta)
            let name = String(repeating: "n", count: 3_145_728 + delta - toolBase)
            if delta > 0 {
                #expect(throws: Wire.RequestError.oversized) {
                    _ = try Wire.toolCallParams(callID: callID, toolCallID: "t", name: "n", arguments: args, elapsedMs: 0)
                }
                #expect(throws: Wire.RequestError.oversized) {
                    _ = try Wire.toolCallParams(callID: callID, toolCallID: "t", name: name, arguments: empty, elapsedMs: 0)
                }
            } else {
                let tool = try encode(Wire.toolCallParams(callID: callID, toolCallID: "t", name: "n", arguments: args, elapsedMs: 0), method)
                argumentSizes.append(try object(tool["arguments"]).jsonData().count)
                let whole = try encode(Wire.toolCallParams(callID: callID, toolCallID: "t", name: name, arguments: empty, elapsedMs: 0), method)
                requestSizes.append(try whole.jsonData().count)
            }
        }
        #expect(argumentSizes == [65_535, 65_536])
        #expect(requestSizes == [3_145_727, 3_145_728])
    }

    @Test func ordinaryReportAndFinalEnforceIndependentEncodedBoundaries() throws {
        let report = FedOperation.realtimeCallReport.rawValue
        let end = FedOperation.realtimeCallEnded.rawValue
        func batch(seq: UInt64, bytes: Int) throws -> Wire.Report {
            let value = try FedJSONObject.snapshot(["blob": String(repeating: "a", count: bytes)])
            return Wire.Report(seq: seq, usage: [value], transcript: [], said: [])
        }
        let reportBase = try encode(Wire.callReportParams(callID: callID, report: batch(seq: 1, bytes: 0)), report).jsonData().count
        let prefix = try (1...4).map { try batch(seq: UInt64($0), bytes: 240_000) }
        let finalBase = try encode(Wire.callEndedParams(callID: callID, reports: prefix + [batch(seq: 5, bytes: 0)]), end).jsonData().count
        var reportSizes: [Int] = []
        var endSizes: [Int] = []
        for delta in [-1, 0, 1] {
            let ordinary = try batch(seq: 1, bytes: 262_144 + delta - reportBase)
            let reports = try prefix + [batch(seq: 5, bytes: 1_048_576 + delta - finalBase)]
            if delta > 0 {
                #expect(throws: Wire.RequestError.oversized) { _ = try Wire.callReportParams(callID: callID, report: ordinary) }
                #expect(throws: Wire.RequestError.oversized) { _ = try Wire.callEndedParams(callID: callID, reports: reports) }
            } else {
                reportSizes.append(try encode(Wire.callReportParams(callID: callID, report: ordinary), report).jsonData().count)
                endSizes.append(try encode(Wire.callEndedParams(callID: callID, reports: reports), end).jsonData().count)
            }
        }
        #expect(reportSizes == [262_143, 262_144])
        #expect(endSizes == [1_048_575, 1_048_576])
    }

    @Test func sayReaderEnforcesVisibleASCIIAndTextByteBounds() throws {
        func say(id: String?, text: String, call: String, type: String = "say") throws -> Data {
            var fields: [String: any Sendable] = ["type": type, "call_id": call, "at_ms": 1, "text": text]
            fields["say_id"] = id
            return try FedJSONObject.snapshot(fields).jsonData()
        }
        let text = String(repeating: "😀", count: 4096)
        for id in ["!", String(repeating: "~", count: 128)] {
            #expect(try Wire.watchEvent(say(id: id, text: text, call: callID), callID: callID) == .say(id: id, text: text))
        }
        for id in [nil, "", "has space", "nonascii-é", String(repeating: "~", count: 129)] {
            try expectMalformed { _ = try Wire.watchEvent(say(id: id, text: text, call: callID), callID: callID) }
        }
        try expectMalformed { _ = try Wire.watchEvent(say(id: "a", text: text + "é", call: callID), callID: callID) }
        try expectMalformed { _ = try Wire.watchEvent(say(id: "a", text: text, call: "wrong-call"), callID: callID) }
        #expect(try Wire.watchEvent(say(id: "a", text: text, call: callID, type: "tool_call"), callID: callID) == .other)
    }
}

/// Delivers original reply bytes through the production decoder and records
/// whether its live and outcome-lookup entries inherit the caller's context.
private actor RawCallsTransport: RealtimeTransport {
    private let trackedReply: Data?
    private let settledReply: Data?
    private let beforeTracked: @Sendable () async -> Void
    private(set) var methods: [String] = []
    private(set) var contexts: [Bool] = []

    init(trackedReply: Data? = nil, settledReply: Data? = nil,
         beforeTracked: @escaping @Sendable () async -> Void = {}) {
        self.trackedReply = trackedReply
        self.settledReply = settledReply
        self.beforeTracked = beforeTracked
    }

    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }

    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        methods.append(method)
        contexts.append(CallsStrictReply.inCalls)
        await beforeTracked()
        guard let trackedReply else {
            throw ManagementTrackedCallError(effect: "synthetic-effect", underlying: URLError(.networkConnectionLost))
        }
        return try ManagementTrackedReply(body: FedManagementClient.decodeReply(body: trackedReply, method: method),
                                          effect: "synthetic-effect")
    }

    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        methods.append("settled")
        contexts.append(CallsStrictReply.inCalls)
        guard let settledReply else { throw CancellationError() }
        return try FedManagementClient.decodeReply(body: settledReply, method: method,
                                                   source: FedManagementClient.moduleSource(for: method))
    }

    func voiceAppendPayloadLimit() async throws -> Int { throw CancellationError() }
    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data { throw CancellationError() }
    func voiceOperationAvailable(_ method: String) async -> Bool { false }
}

import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Gemini Live Duplex 1 calls on `CallSession`, with the computer's recorded
/// answers, and the function names Google sends on either model.
@MainActor
@Suite(.serialized)
struct GeminiDuplexCallTests {
    private static let callID = "example-gemini-call"
    private static let interactionID = "example-gemini-interaction"
    private static let duplex = "gemini-live-duplex-1"

    private struct Exchange {
        let params: FedJSONObject
        let result: FedJSONObject
    }

    private func member(_ value: FedJSONValue?) throws -> FedJSONObject {
        guard case let .object(object)? = value else { throw CallsStrictReply.malformed }
        return object
    }

    private func recorded(_ tag: String) throws -> Exchange {
        let exchange = try FedJSONObject(jsonData: Data(contentsOf: CallSamples.folder("phone-gemini-live-v1")
            .appendingPathComponent(tag + ".json")))
        return Exchange(params: try member(member(exchange["request"])["params"]),
                        result: try member(member(exchange["answer"])["result"]))
    }

    /// The usage events in the reports of a call_ended's final.
    private func usage(inFinal params: FedJSONObject) throws -> [FedJSONValue] {
        guard case let .array(reports)? = try member(params["final"])["reports"] else { throw CallsStrictReply.malformed }
        return try reports.flatMap { try usage(inReport: member($0)) }
    }

    private func usage(inReport report: FedJSONObject) throws -> [FedJSONValue] {
        guard case let .array(usage)? = report["usage"] else { throw CallsStrictReply.malformed }
        #expect(report["said"] == .array([]))
        return usage
    }

    private func start(_ rig: GeminiSessionRig, model: String) async throws -> CallSession {
        try rig.grants([Self.callID])
        rig.computer.answer(RealtimeWire.Method.select, [.reply(GeminiSessionRig.route(model))])
        rig.harness.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(
            expiresAtMs: rig.harness.epoch(600), interactionID: Self.interactionID, model: model))])
        let session = rig.session(callID: Self.callID, routed: true)
        session.start(agentID: "synthetic-agent")
        try #require(await realtimeEventually { session.phase == .live })
        session.markAudioStarted()
        return session
    }

    private func results(_ peer: FakeGeminiPeer) throws -> [SentFunctionResult] {
        try peer.sentEvents().filter { $0["event_type"] == .string("function_result") }.map(SentFunctionResult.init)
    }

    private func text(_ value: FedJSONValue?) throws -> String {
        guard case let .string(text)? = value else { throw CallsStrictReply.malformed }
        return text
    }

    /// The recorded call from its token to its end: a request passed on, a
    /// check before the answer and one after it. No `say` comes, and the call
    /// ends without waiting for one.
    @Test func aDuplexCallMakesTheRecordedRequestsAndPassesEachAnswerOnUnchanged() async throws {
        let rig = try await GeminiSessionRig.make()
        let tools = try ["duplex_tool_call_hand_off_passed", "duplex_tool_call_check_replies_no_answer",
                         "duplex_tool_call_check_replies_answered"].map(recorded)
        rig.harness.computer.script(.realtimeToolCall, try tools.map { .reply(try $0.result.jsonData()) })
        let session = try await start(rig, model: Self.duplex)
        let peer = try #require(rig.harness.peers.first)

        let token = try #require(rig.harness.computer.sent(.realtimeToken).first)
        let recordedToken = try recorded("duplex_token_ok").params
        #expect(Set(token.keys) == Set(recordedToken.keys))
        for key in ["call_id", "model", "protocols", "purpose"] { #expect(token[key] == recordedToken[key], "\(key)") }

        for (index, tool) in tools.enumerated() {
            let (id, name) = (try text(tool.params["tool_call_id"]), try text(tool.params["name"]))
            try peer.deliver(GeminiCallHarness.functionCall(id, name: name))
            try #require(await realtimeEventually { (try? self.results(peer).count) == index + 1 })
            #expect(rig.harness.computer.sent(.realtimeToolCall).last == tool.params)
            let answer = try text(tool.result["result"])
            #expect(try results(peer).last == SentFunctionResult(callID: id, name: name, isError: false, text: answer))
        }
        #expect(CallScreenState(phase: session.phase, status: session.status, gemini: session.isGemini)
            .statusLine(agent: "ALE") == "", "a check for answers shows no status")

        // Google's last event carries the usage, seconds included.
        let expected = try usage(inFinal: recorded("duplex_call_ended_final").params)
        guard case let .object(completed)? = expected.first, expected.count == 1 else { throw CallsStrictReply.malformed }
        let counted = try member(completed["usage"])
        #expect(counted["total_audio_seconds"] == .integer(19) && counted["total_audio_video_seconds"] == .integer(69))
        peer.deliver(bytes: try completed.jsonData())
        try #require(await realtimeEventually { session.phase == .ended })
        rig.harness.advance(to: 3)
        try #require(await realtimeEventually { session.companion?.finalOwnerForTesting.isDone == true })
        let reported = try rig.harness.computer.sent(.realtimeCallReport).flatMap(usage(inReport:))
            + rig.harness.finals.flatMap(usage(inFinal:))
        #expect(!reported.isEmpty && reported.allSatisfy { $0 == expected[0] })
        #expect(rig.harness.finals.count == 1 && rig.harness.bareEnds.isEmpty)
        #expect(try !peer.sentTypes().contains("input"), "nothing is spoken into a Duplex call")
        await session.cleanup?.value
        await rig.tearDown()
    }

    /// The answers in a lost result count as given out, so only a repeat under
    /// the same id gets them.
    @Test func aCheckForRepliesWithALostAnswerIsAskedAgainUnderItsOwnID() async throws {
        let rig = try await GeminiSessionRig.make()
        let check = try recorded("duplex_tool_call_check_replies_answered")
        rig.harness.computer.script(.realtimeToolCall, [.lost, .reply(try check.result.jsonData())])
        let session = try await start(rig, model: Self.duplex)
        let peer = try #require(rig.harness.peers.first)
        try peer.deliver(GeminiCallHarness.functionCall("check-replies-2", name: "check_replies"))
        // The outcome is looked up once the phone knows that the reply is lost.
        try #require(await realtimeEventually { rig.harness.computer.readBacks.count == 1 })
        #expect(try results(peer).isEmpty)

        rig.harness.computer.replaceSession()
        rig.harness.computer.setConnected(true)
        try #require(await realtimeEventually { (try? self.results(peer).count) == 1 })
        #expect(rig.harness.computer.sent(.realtimeToolCall) == [check.params, check.params])
        #expect(try results(peer) == [SentFunctionResult(callID: "check-replies-2", name: "check_replies", isError: false,
                                                         text: try text(check.result["result"]))])
        session.end(agentID: "synthetic-agent")
        await session.cleanup?.value
        await rig.tearDown()
    }

    /// Google was seen putting `thinker:` in front of a function's name on
    /// 24 December 2026 (`thinker:hand_off`, on gemini-live-1), and it closes a
    /// call whose function_result carries that prefix. No recording exists yet,
    /// so these bodies are written by hand.
    @Test(arguments: ["gemini-live-1", "gemini-live-duplex-1"],
          [("thinker:hand_off", "hand_off"), ("thinker:check_replies", "check_replies"),
           ("hand_off", "hand_off"), ("check_replies", "check_replies")])
    func aFunctionKeepsItsPlainNameTowardsTheComputerAndGoogle(_ model: String, _ function: (String, String)) async throws {
        let (sent, plain) = function
        let rig = try await GeminiSessionRig.make()
        let session = try await start(rig, model: model)
        let peer = try #require(rig.harness.peers.first)
        try peer.deliver(GeminiCallHarness.functionCall("synthetic-function-call", name: sent))
        try #require(await realtimeEventually { (try? self.results(peer).count) == 1 })
        let requests = rig.harness.computer.sent(.realtimeToolCall)
        #expect(requests.count == 1)
        #expect(requests.first?["name"] == .string(plain))
        #expect(requests.first?["tool_call_id"] == .string("synthetic-function-call"))
        #expect(try results(peer) == [SentFunctionResult(callID: "synthetic-function-call", name: plain, isError: false,
                                                         text: "Synthetic result")])
        session.end(agentID: "synthetic-agent")
        await session.cleanup?.value
        await rig.tearDown()
    }
}

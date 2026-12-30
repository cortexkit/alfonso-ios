import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Forwards to the scripted computer, but can hold the next
/// tracked call of a method until the test releases it, as a slow lease
/// renewal or surrender would wait.
final class HoldingTransport: RealtimeTransport, @unchecked Sendable {
    let base: RealtimeComputer
    private let lock = NSLock()
    private var toHold: [String: Int] = [:]
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]

    init(base: RealtimeComputer) { self.base = base }

    func holdNext(_ method: String) { lock.withLock { toHold[method, default: 0] += 1 } }

    func isHolding(_ method: String) -> Bool { lock.withLock { !(held[method] ?? []).isEmpty } }

    func release(_ method: String) {
        let next = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard var waiting = held[method], !waiting.isEmpty else { return nil }
            let first = waiting.removeFirst()
            held[method] = waiting
            return first
        }
        next?.resume()
    }

    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        let hold = lock.withLock { () -> Bool in
            guard let count = toHold[method], count > 0 else { return false }
            toHold[method] = count - 1
            return true
        }
        if hold {
            await withCheckedContinuation { continuation in
                lock.withLock { held[method, default: []].append(continuation) }
            }
        }
        return try await base.voiceCallTracked(method, params: params)
    }

    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data {
        try await base.voiceCall(method, params: params)
    }

    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try await base.voiceSettledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }

    func voiceAppendPayloadLimit() async throws -> Int { 0 }
    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data { Data() }
    func voiceOperationAvailable(_ method: String) async -> Bool { true }
}

/// Gemini calls on CallSession with the head-reader lease on a scripted
/// voice computer and the Gemini half on the scripted Gemini computer.
@MainActor
final class GeminiSessionRig {
    final class Time { var value: TimeInterval = 100 }

    let harness: GeminiCallHarness
    let computer: RealtimeComputer
    let transport: HoldingTransport
    let sleeps = CallSleeps()
    let time = Time()

    static func make() async throws -> GeminiSessionRig {
        try GeminiSessionRig(harness: await GeminiCallHarness.make())
    }

    private init(harness: GeminiCallHarness) throws {
        self.harness = harness
        computer = RealtimeComputer()
        transport = HoldingTransport(base: computer)
        computer.answer(CallWire.endLease, [.reply(try CallSamples.body("call-module-end-current", set: "head-reader-v3"))])
    }

    /// A head-reader grant for `callID`, as the computer answers it.
    nonisolated static func grant(callID: String) throws -> Data {
        var lease = try VoiceSamples.object(CallSamples.body("call-grant", set: "head-reader-v3"))
        var row = try #require(lease["lease"] as? [String: Any])
        row["agent_id"] = "synthetic-agent"
        row["call_id"] = callID
        lease["lease"] = row
        return try VoiceSamples.json(lease)
    }

    /// Answers the grants of the calls with these ids, in this order.
    func grants(_ callIDs: [String]) throws {
        computer.answer(CallWire.grant, try callIDs.map { .reply(try Self.grant(callID: $0)) })
    }

    /// Without `routed` the call skips routing and has the Gemini Live 1 route.
    /// With it, the session asks `computer` for the route itself.
    func session(callID: String, routed: Bool = false, microphone: Bool = true) -> CallSession {
        let time = time
        let harness = harness
        let live1: @Sendable () async throws -> CallSelection = {
            CallSelection(decisionID: "synthetic-decision", model: "gemini-live-1", route: .gemini, provider: .init(route: "google"))
        }
        return CallSession(
            transport: transport, select: routed ? nil : live1,
            sleep: sleeps.sleep, now: { time.value }, microphone: { microphone }, newID: { callID },
            gemini: harness.computer, geminiEnvironment: { harness.environment }, gptLive: harness.computer)
    }

    /// Routing's reply that names the Google model `model`.
    nonisolated static func route(_ model: String) -> Data {
        Data(#"""
            {"decision_id":"synthetic-decision","expires_at_ms":4102444800000,"engine":{"provider":"google","module":"colliculus","model":"\#(model)","local":false,"caller_local":false}}
            """#.utf8)
    }

    var grantedCallIDs: [String] {
        computer.params(of: CallWire.grant).compactMap { $0["call_id"] as? String }
    }

    func tearDown() async { await harness.tearDown() }
}

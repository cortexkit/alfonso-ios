import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A computer for a voice call's lease and routing requests: answers each method
/// from a script and records every call, with its body as sent.
final class RealtimeComputer: RealtimeTransport, @unchecked Sendable {
    enum Answer {
        case reply(Data)
        case delayedReply(Data, @MainActor @Sendable () -> Void)
        case failure(any Error)
        /// A tracked call whose reply was lost on the way back.
        case lost
        /// Never answers until the test is over.
        case hang
    }

    private let lock = NSLock()
    private var script: [String: [Answer]] = [:]
    private var log: [(method: String, params: [String: Any])] = []

    func answer(_ method: String, _ answers: [Answer]) { lock.withLock { script[method] = answers } }

    var methods: [String] { lock.withLock { log.map(\.method) } }
    func params(of method: String) -> [[String: Any]] { lock.withLock { log.filter { $0.method == method }.map(\.params) } }

    private func next(_ method: String, _ params: [String: any Sendable]) -> Answer {
        lock.withLock {
            log.append((method, params))
            var answers = script[method] ?? []
            guard !answers.isEmpty else { return .failure(FedFailure.moduleError(code: "unscripted")) }
            let answer = answers.count > 1 ? answers.removeFirst() : answers[0]
            script[method] = answers
            return answer
        }
    }

    private func hang() async throws -> Never {
        try await Task.sleep(for: .seconds(3600))
        throw CancellationError()
    }

    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data {
        switch next(method, params) {
        case let .reply(data): return data
        case let .delayedReply(data, advance): await advance(); return data
        case let .failure(error): throw error
        case .lost: throw URLError(.networkConnectionLost)
        case .hang: try await hang()
        }
    }

    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        switch next(method, params) {
        case let .reply(data): return ManagementTrackedReply(body: data, effect: "effect-\(method)")
        case let .delayedReply(data, advance):
            await advance()
            return ManagementTrackedReply(body: data, effect: "effect-\(method)")
        case let .failure(error):
            // Scripted tracked errors already carry the transport's effect.
            if let tracked = error as? ManagementTrackedCallError { throw tracked }
            throw ManagementTrackedCallError(effect: "effect-\(method)", underlying: error)
        case .lost:
            throw ManagementTrackedCallError(effect: "effect-\(method)", underlying: URLError(.networkConnectionLost))
        case .hang: try await hang()
        }
    }

    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lock.withLock { log.append(("settle:\(method)", ["effect": effect])) }
        throw FedFailure.indeterminateMutation
    }

    func voiceAppendPayloadLimit() async throws -> Int { 0 }
    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data { Data() }
    func voiceOperationAvailable(_ method: String) async -> Bool { true }
}

@MainActor
func realtimeEventually(_ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(15)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

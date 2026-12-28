import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A computer that installs programs. It keeps one installation for each program whoever asks for it, as the
/// real one does, and records what it was sent.
actor ProgramComputer: ManagementClient {
    enum Answer: Sendable {
        /// The row, as the computer has it once the request has arrived.
        case row
        case refused(String, reason: String? = nil)
        /// The request arrives and its answer doesn't.
        case lost
        /// The request never arrives.
        case notSent
    }

    nonisolated let computerID: String?
    private(set) var statusReads = 0
    private(set) var installs: [String] = []
    private(set) var isAway = false
    private var rows: [String: [String: any Sendable]]
    private var answer = Answer.row
    private var settled: Result<Data, any Error> = .failure(FedSettledOutcomeError.unknownEffect)
    private var offered: Set<String>
    private var others: [String: Data] = [:]
    private var statusRefusal: String?
    private var statusGate: ConnectionLatch?
    private var installGate: ConnectionLatch?

    init(computerID: String? = nil, offered: Set<String> = HarnessInstallWire.operations) {
        self.computerID = computerID
        self.offered = offered
        rows = Dictionary(uniqueKeysWithValues: [("claude-code", "oauth:anthropic"), ("antigravity", "antigravity:google"),
                                                 ("opencode", "apikey:opencode-zen")].map { name, signIn in
            (name, ["harness": name, "state": "not_installed", "can_install": true, "sign_ins": [signIn], "download_bytes": 231_000_000])
        })
    }

    func set(_ members: [String: any Sendable]) { set(.claudeCode, members) }
    func set(_ program: HarnessProgram, _ members: [String: any Sendable]) {
        rows[program.rawValue, default: [:]].merge(members) { $1 }
    }

    func answer(with answer: Answer) { self.answer = answer }
    func settle(_ result: Result<Data, any Error>) { settled = result }
    /// Answers another read, such as the vault's list, always with `body`.
    func serve(_ operation: FedOperation, _ body: Data) { others[operation.rawValue] = body }
    func go(away: Bool) { isAway = away }
    func refuseStatus(_ code: String?) { statusRefusal = code }
    func holdNextStatus(_ gate: ConnectionLatch) { statusGate = gate }
    func holdInstalls(_ gate: ConnectionLatch) { installGate = gate }
    func body(of program: HarnessProgram) throws -> Data { try JSONSerialization.data(withJSONObject: rows[program.rawValue] ?? [:]) }

    func isOperationAvailable(_ method: String) async -> Bool { offered.contains(method) || others[method] != nil }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if let body = others[method] { return body }
        guard method == FedOperation.harnessStatus.rawValue else { throw ManagementCallError(message: "no reply for \(method)") }
        statusReads += 1
        if isAway { throw FedFailure.disconnected }
        if let statusRefusal { throw FedFailure.moduleError(code: statusRefusal, message: "words that decide nothing") }
        let body = try JSONSerialization.data(withJSONObject: ["harnesses": Array(rows.values)])
        if let gate = statusGate {
            statusGate = nil
            await gate.wait()
        }
        return body
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard method == FedOperation.harnessInstall.rawValue, let program = params["harness"] as? String, params.count == 1 else {
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(message: "no reply for \(method)"))
        }
        installs.append(program)
        await installGate?.wait()
        func start() { if rows[program]?["state"] as? String != "installing" { rows[program]?["state"] = "installing" } }
        switch answer {
        case .row:
            start()
            return ManagementTrackedReply(body: try JSONSerialization.data(withJSONObject: rows[program] ?? [:]), effect: "effect")
        case .refused(let code, let reason):
            throw ManagementTrackedCallError(effect: "effect", underlying: FedFailure.moduleError(
                code: code, message: "words", detail: reason.map { .object(FedJSONObject(["reason": .string($0)])) }))
        case .lost:
            throw ManagementTrackedCallError(effect: "effect", underlying: FedFailure.disconnected)
        case .notSent:
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(FedFailure.disconnected))
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data { try settled.get() }
}

/// A second that passes when the test says so.
@MainActor
final class SecondHand {
    private var waiting: [UUID: CheckedContinuation<Void, any Error>] = [:]
    var isWaiting: Bool { !waiting.isEmpty }
    var waiters: Int { waiting.count }

    nonisolated init() {}

    func sleep() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) } else { self.waiting[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
    }

    func tick() {
        let all = waiting
        waiting = [:]
        for continuation in all.values { continuation.resume() }
    }
}

import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Cingulate's temporary preview samples (`transient-preview-v1`), read from
/// their folder in the source tree. Each file is one JSON object of named
/// steps; a step is `{route, method, params, reply}`, and `reply` is the
/// framed reply exactly as the transport receives it.
enum TransientPreviewSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("transient-preview-v1", isDirectory: true)

    /// The routes that stand for a device answering cards. `requester` is the
    /// filer, which the phone never is.
    static let deviceRoutes: Set<String> = ["phone", "second_phone", "paired_desktop", "local_desktop"]

    static func file(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func step(_ name: String, _ step: String) throws -> [String: Any] {
        try #require(try file(name)[step] as? [String: Any], "\(name).json has no step \(step)")
    }

    /// The step's reply as framed bytes, for `FedManagementClient.decodeReply`.
    static func framed(_ name: String, _ step: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: try #require(try Self.step(name, step)["reply"]))
    }

    static func params(_ name: String, _ step: String) throws -> NSDictionary {
        try #require(try Self.step(name, step)["params"] as? NSDictionary)
    }

    static func answerParams(_ name: String, _ step: String) throws -> NSDictionary {
        try ConsentFixture.answerParams(#require(Self.step(name, step)["params"] as? [String: Any])) as NSDictionary
    }

    static func result(_ name: String, _ step: String) throws -> [String: Any] {
        try #require((try Self.step(name, step)["reply"] as? [String: Any])?["result"] as? [String: Any])
    }

    /// The text filed with the card in `name` (its `file` step).
    static func filedText(_ name: String) throws -> String {
        let filed = try #require(try params(name, "file")["transient_preview"] as? [String: Any])
        return try #require(filed["text"] as? String)
    }

    /// A framed `consent.get` reply carrying `record`.
    static func framedGet(_ record: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["result": record])
    }

    /// The pending card from `name`'s `get` step, with changes applied.
    static func pendingCard(_ name: String = "phone", id: String = "el_1",
                            _ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
        var record = try result(name, "get")
        record[ElicitationWireKeys.elicitationID] = id
        change(&record)
        return record
    }
}

/// A computer that answers each Cingulate call from a script, sending every
/// reply through the production decoders. Replies are queued per operation;
/// an operation with an empty queue repeats its `always` reply.
actor TransientPreviewTestClient: ManagementClient {
    enum Reply: Sendable {
        /// A recorded reply, framed as the transport receives it.
        case framed(Data)
        /// The call failed before the computer answered.
        case failure
        /// A tracked call reached the computer but its reply was lost.
        case lost(effect: String)
    }

    enum Settled: Sendable {
        case reply(Data)
        /// The transport can only say the answer may have arrived.
        case indeterminate
        /// The lookup timed out, so the outcome is still unknown.
        case timedOut
    }

    private var queued: [String: [(reply: Reply, gate: SecretTestGate?)]] = [:]
    private var standing: [String: Reply] = [:]
    private var settled: [Settled] = []
    private var calls: [(method: String, params: Data)] = []
    private(set) var settledLookups = 0
    private var beforeDispatch: (@Sendable () async -> Void)?
    private(set) var dispatchChecks = 0

    func beforeWrite(_ action: @escaping @Sendable () async -> Void) {
        beforeDispatch = action
    }

    func script(_ operation: FedOperation, _ reply: Reply, gate: SecretTestGate? = nil) {
        queued[operation.rawValue, default: []].append((reply, gate))
    }

    func always(_ operation: FedOperation, _ reply: Reply) {
        standing[operation.rawValue] = reply
    }

    func settle(_ outcome: Settled) { settled.append(outcome) }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try record(method, params)
        return try await reply(to: method, tracked: false).body
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        if let action = beforeDispatch {
            beforeDispatch = nil
            await action()
        }
        dispatchChecks += 1
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        try record(method, params)
        return try await reply(to: method, tracked: true)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settledLookups += 1
        switch settled.isEmpty ? .timedOut : settled.removeFirst() {
        case let .reply(body): return body
        case .indeterminate: throw FedFailure.indeterminateMutation
        case .timedOut: throw FedSettledOutcomeError.timedOut
        }
    }

    /// The parameters of every call to `operation`, in order, as JSON objects.
    func sent(_ operation: FedOperation) -> [Data] {
        calls.filter { $0.method == operation.rawValue }.map(\.params)
    }

    private func record(_ method: String, _ params: [String: any Sendable]) throws {
        calls.append((method, try JSONSerialization.data(withJSONObject: params, options: .sortedKeys)))
    }

    private func reply(to method: String, tracked: Bool) async throws -> ManagementTrackedReply {
        let next: (reply: Reply, gate: SecretTestGate?)
        if var queue = queued[method], !queue.isEmpty {
            next = queue.removeFirst()
            queued[method] = queue
        } else if let reply = standing[method] {
            next = (reply, nil)
        } else {
            throw ManagementCallError(message: "Unexpected call: \(method)")
        }
        if let gate = next.gate { await gate.wait() }
        switch next.reply {
        case let .framed(data):
            return ManagementTrackedReply(body: try FedManagementClient.decodeReply(body: data, method: method), effect: nil)
        case .failure:
            throw ManagementCallError(message: "Connection lost")
        case let .lost(effect):
            guard tracked else { throw ManagementCallError(message: "Connection lost") }
            throw ManagementTrackedCallError(effect: effect, underlying: ManagementCallError(message: "Lost reply"))
        }
    }
}

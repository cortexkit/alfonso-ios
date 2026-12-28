import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A computer's prefrontal as the sender key sync sees it: scripted replies to
/// `push.sender_keys`, an acknowledgement handler, and every call recorded.
/// Replies are prefrontal's own samples, decoded as `FedManagementClient.call`
/// returns them.
actor SenderKeyCore: ManagementClient {
    typealias Acknowledge = @Sendable ([String]) throws -> Data

    private var reads: [Result<Data, any Error>]
    private let acknowledge: Acknowledge
    /// What the vault answers, and whether the connection is quantum-safe.
    private let secrets: Result<Data, any Error>?
    private let link: Bool
    /// Held open by `holdNextRead()` until `releaseRead()`.
    private var heldRead: CheckedContinuation<Void, Never>?
    private var holdingNextRead = false
    private var readStarted: [CheckedContinuation<Void, Never>] = []

    private(set) var readCount = 0
    private(set) var acknowledged: [[String]] = []
    /// Every call's method and params, in order.
    private(set) var calls: [(method: String, params: [String: any Sendable])] = []

    /// `reads` are answered in order, the last one again once they run out.
    /// Without an `acknowledge` handler, an acknowledgement is answered with
    /// `{sealWith}` naming its first id.
    /// Without `secrets`, the computer's vault doesn't serve them.
    init(reads: [Result<Data, any Error>], secrets: Result<Data, any Error>? = nil, quantumSafe: Bool = true,
         acknowledge: Acknowledge? = nil) {
        self.reads = reads
        self.secrets = secrets
        link = quantumSafe
        self.acknowledge = acknowledge ?? { ids in
            try JSONSerialization.data(withJSONObject: ["sealWith": ids.first ?? ""])
        }
    }

    nonisolated var computerID: String? { nil }

    func hasQuantumSafeLink() async -> Bool { link }
    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.pushSecretsRead.rawValue || secrets != nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append((method, params))
        switch method {
        case FedOperation.pushSenderKeys.rawValue:
            readCount += 1
            for waiter in readStarted { waiter.resume() }
            readStarted = []
            if holdingNextRead {
                holdingNextRead = false
                await withCheckedContinuation { heldRead = $0 }
            }
            let reply = reads.count > 1 ? reads.removeFirst() : try #require(reads.first)
            return try reply.get()
        case FedOperation.pushSecretsRead.rawValue where secrets != nil:
            return try #require(secrets).get()
        case FedOperation.pushSenderKeyAck.rawValue:
            let ids = try #require(params["keyIds"] as? [String])
            acknowledged.append(ids)
            return try acknowledge(ids)
        default:
            throw ManagementCallError(message: "\(method) is not served here")
        }
    }

    /// The next read waits for `releaseRead()` before answering.
    func holdNextRead() { holdingNextRead = true }

    func releaseRead() {
        heldRead?.resume()
        heldRead = nil
    }

    /// Returns once a read has started (immediately if one already has).
    func waitForRead() async {
        if readCount > 0 { return }
        await withCheckedContinuation { readStarted.append($0) }
    }
}

import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// A computer for the New plan sheet: scripted `runner_head.pending_changes`
/// and `runner_head.flush` answers, a flush that can be held before its
/// frame would be written, a recorded outcome for a lost flush, and a record
/// of every flush that reached the wire.
final class NextPlanFakeClient: ManagementClient, @unchecked Sendable {
    enum Flush {
        case reply(Data)
        case refused(any Error)
        /// The reply was lost after the flush went out under `effect`.
        case lost(effect: String)
    }

    private let lock = NSLock()
    private var _pending: [Data] = []
    private var _pendingReads = 0
    private var _flush: Flush = .refused(ManagementCallError(message: "unscripted", code: "unscripted"))
    private var _flushes: [[String: any Sendable]] = []
    private var _vetoed = 0
    private var _settled: Result<Data, any Error> = .failure(FedSettledOutcomeError.unknownEffect)
    private var _settledEffects: [String] = []
    private var _available: Set<String> = [FedOperation.runnerHeadPendingChanges.rawValue, FedOperation.runnerHeadFlush.rawValue]
    private var _holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    /// Each read answers with the next body; the last one repeats. No body
    /// fails the read.
    var pending: [Data] {
        get { lock.withLock { _pending } }
        set { lock.withLock { _pending = newValue } }
    }
    var flush: Flush {
        get { lock.withLock { _flush } }
        set { lock.withLock { _flush = newValue } }
    }
    var settled: Result<Data, any Error> {
        get { lock.withLock { _settled } }
        set { lock.withLock { _settled = newValue } }
    }
    var available: Set<String> {
        get { lock.withLock { _available } }
        set { lock.withLock { _available = newValue } }
    }
    var holding: Bool {
        get { lock.withLock { _holding } }
        set { lock.withLock { _holding = newValue } }
    }
    var pendingReads: Int { lock.withLock { _pendingReads } }
    /// The flushes whose frame was written, in order.
    var flushes: [[String: any Sendable]] { lock.withLock { _flushes } }
    var vetoed: Int { lock.withLock { _vetoed } }
    var settledEffects: [String] { lock.withLock { _settledEffects } }
    var heldCount: Int { lock.withLock { held.count } }

    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            _holding = false
            defer { held = [] }
            return held
        }
        waiting.forEach { $0.resume() }
    }

    func isOperationAvailable(_ method: String) async -> Bool { available.contains(method) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.runnerHeadPendingChanges.rawValue else {
            throw ManagementCallError(message: "\(method) isn't scripted")
        }
        return try lock.withLock {
            _pendingReads += 1
            guard !_pending.isEmpty else { throw ManagementCallError(message: "dropped") }
            return _pending.count > 1 ? _pending.removeFirst() : _pending[0]
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard method == FedOperation.runnerHeadFlush.rawValue else {
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(message: "unscripted"))
        }
        if holding {
            await withCheckedContinuation { continuation in
                lock.withLock { held.append(continuation) }
            }
        }
        // The transport's last check before writing the frame.
        guard dispatchAllowed?() != false else {
            lock.withLock { _vetoed += 1 }
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        lock.withLock { _flushes.append(params) }
        switch flush {
        case let .reply(body):
            return ManagementTrackedReply(body: body, effect: "effect")
        case let .refused(error):
            // A call that never left the phone was given no effect id.
            throw ManagementTrackedCallError(effect: error.provedNotSent ? nil : "effect", underlying: error)
        case let .lost(effect):
            throw ManagementTrackedCallError(
                effect: effect, underlying: ManagementCallError(message: "the session closed before the reply arrived"))
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lock.withLock { _settledEffects.append(effect) }
        return try settled.get()
    }
}

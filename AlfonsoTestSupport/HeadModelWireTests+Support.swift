import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// A computer for the panel's model: scripted `agent.details`,
/// `route.head_choices` and `runner_head.set_model` answers, a recorded
/// outcome for a lost change, and a count of every call.
final class HeadModelFakeClient: ManagementClient, @unchecked Sendable {
    enum SetModel {
        case reply(Data)
        case refused(any Error)
        /// The reply was lost after the change went out under `effect`.
        case lost(effect: String)
    }

    private let lock = NSLock()
    private var _details: Data?
    private var _choices: Data?
    private var _setModel: SetModel = .refused(ManagementCallError(message: "unscripted", code: "unscripted"))
    private var _settled: Result<Data, any Error> = .failure(FedSettledOutcomeError.unknownEffect)
    private var _detailsReads = 0
    private var _setModelCalls = 0
    private var _settledEffects: [String] = []
    private var _choicesParams: [String: any Sendable]?
    private var _choicesReads = 0
    private var _costs: (@Sendable () async throws -> Data)?
    private var _sent: [[String: any Sendable]] = []
    /// What another model costs. Nil on a computer that doesn't offer the reading.
    var costs: (@Sendable () async throws -> Data)? {
        get { lock.withLock { _costs } }
        set { lock.withLock { _costs = newValue } }
    }
    /// The parameters of every change that went out.
    var sent: [[String: any Sendable]] { lock.withLock { _sent } }
    var choicesReads: Int { lock.withLock { _choicesReads } }

    var details: Data? {
        get { lock.withLock { _details } }
        set { lock.withLock { _details = newValue } }
    }
    var choices: Data? {
        get { lock.withLock { _choices } }
        set { lock.withLock { _choices = newValue } }
    }
    var setModel: SetModel {
        get { lock.withLock { _setModel } }
        set { lock.withLock { _setModel = newValue } }
    }
    var settled: Result<Data, any Error> {
        get { lock.withLock { _settled } }
        set { lock.withLock { _settled = newValue } }
    }
    var detailsReads: Int { lock.withLock { _detailsReads } }
    var setModelCalls: Int { lock.withLock { _setModelCalls } }
    var settledEffects: [String] { lock.withLock { _settledEffects } }
    var choicesParams: [String: any Sendable]? { lock.withLock { _choicesParams } }

    func isOperationAvailable(_ method: String) async -> Bool { true }
    func listsOperation(_ method: String) async -> Bool? {
        method == FedOperation.runnerHeadModelChangeCosts.rawValue ? costs != nil : nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentDetails.rawValue:
            lock.withLock { _detailsReads += 1 }
            guard let details else { throw ManagementCallError(message: "unscripted") }
            return details
        case FedOperation.routeHeadChoices.rawValue:
            lock.withLock { _choicesParams = params; _choicesReads += 1 }
            guard let choices else { throw ManagementCallError(message: "dropped") }
            return choices
        case FedOperation.runnerHeadModelChangeCosts.rawValue:
            guard let costs else { throw ManagementCallError(message: "unscripted") }
            return try await costs()
        default:
            throw ManagementCallError(message: "\(method) isn't scripted")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        guard method == FedOperation.runnerHeadSetModel.rawValue else {
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(message: "unscripted"))
        }
        lock.withLock { _setModelCalls += 1; _sent.append(params) }
        switch setModel {
        case let .reply(body):
            return ManagementTrackedReply(body: body, effect: "effect")
        case let .refused(error):
            throw ManagementTrackedCallError(effect: "effect", underlying: error)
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

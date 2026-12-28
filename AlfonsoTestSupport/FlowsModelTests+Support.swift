import Foundation
import Testing
@testable import Alfonso

/// Serves basal's flow operations from scripted replies, records each call,
/// and can fail a read, hold calls, or not offer operations at all.
actor FlowComputer: ManagementClient {
    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }

    private(set) var calls: [Call] = []
    private var overviewReply = FlowComputer.overview([])
    private var overviewFailure: (any Error)?
    private var uninstallAnswer: Result<Data, any Error> = .failure(ManagementCallError(message: "unscripted"))
    private var offered: Set<String> = [
        FedOperation.flowOverview.rawValue, FedOperation.flowDetails.rawValue,
        FedOperation.flowDisable.rawValue, FedOperation.flowEnable.rawValue, FedOperation.flowUninstall.rawValue,
    ]
    private var watches: [Result<ScriptedWatch, ManagementWatchEnd>] = []
    private(set) var watchCalls: [[String: any Sendable]] = []
    /// Keys of a request that this computer doesn't know, as an older basal.
    private var unknownKeys: Set<String> = []
    private var switchAnswers: [String: Result<Data, any Error>] = [:]
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    var overviewCalls: [[String: any Sendable]] {
        calls.filter { $0.method == FedOperation.flowOverview.rawValue }.map(\.params)
    }

    /// The pauses and resumes that were sent.
    var switchCalls: [Call] {
        calls.filter { $0.method == FedOperation.flowDisable.rawValue || $0.method == FedOperation.flowEnable.rawValue }
    }

    var uninstallCalls: [[String: any Sendable]] {
        calls.filter { $0.method == FedOperation.flowUninstall.rawValue }.map(\.params)
    }

    func serve(_ reply: Data) {
        overviewReply = reply
        overviewFailure = nil
    }

    func fail(with error: any Error) { overviewFailure = error }
    func answerUninstall(with answer: Result<Data, any Error>) { uninstallAnswer = answer }
    func open(_ watches: Result<ScriptedWatch, ManagementWatchEnd>...) { self.watches += watches }
    func refuseKeys(_ keys: Set<String>) { unknownKeys = keys }
    func setOffered(_ offered: Set<String>) { self.offered = offered }
    func answer(_ operation: FedOperation, with answer: Result<Data, any Error>) { switchAnswers[operation.rawValue] = answer }
    func hold() { holding = true }
    /// Later calls go through, while those already held stay held.
    func holdNoMore() { holding = false }

    func release() {
        holding = false
        let waiting = held
        held.removeAll()
        for continuation in waiting { continuation.resume() }
    }

    func isOperationAvailable(_ method: String) async -> Bool { offered.contains(method) }

    /// Without a scripted watch, this computer offers none.
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.flowOverviewWatch.rawValue, !watches.isEmpty else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
        }
        watchCalls.append(params)
        return try watches.removeFirst().get()
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        // The answer is fixed when the call arrives, so a held call answers
        // with what the computer served then.
        let answer: Result<Data, any Error>
        switch method {
        case FedOperation.flowOverview.rawValue where !unknownKeys.isDisjoint(with: params.keys):
            answer = .failure(ManagementCallError(message: "unknown field", code: "invalid_params"))
        case FedOperation.flowOverview.rawValue:
            answer = overviewFailure.map { .failure($0) } ?? .success(overviewReply)
        case FedOperation.flowDetails.rawValue:
            answer = Result { try FlowSamples.data("details.json") }
        case FedOperation.flowUninstall.rawValue:
            answer = uninstallAnswer
        case FedOperation.flowDisable.rawValue, FedOperation.flowEnable.rawValue:
            answer = switchAnswers[method] ?? .failure(ManagementCallError(message: "unscripted"))
        default:
            answer = .failure(ManagementCallError(message: "not served: \(method)"))
        }
        if holding { await withCheckedContinuation { held.append($0) } }
        return try answer.get()
    }

    static func overview(_ flows: [[String: Any]], membership: String? = nil) -> Data {
        var body: [String: Any] = ["as_of_ms": 1_000, "flows": flows]
        if let membership { body["workspace_membership"] = membership }
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    static func flow(_ id: String, title: String? = nil, state: String = FlowState.enabled,
                     audience: [String: Any]? = nil, owner: String? = nil) -> [String: Any] {
        ["flow_id": id, "title": title ?? id, "purpose": NSNull(), "version": 1,
         "owner": owner ?? NSNull(), "audience": audience ?? NSNull(), "state": state,
         "disabled": NSNull(), "trigger": NSNull(), "last_run": NSNull()]
    }
}

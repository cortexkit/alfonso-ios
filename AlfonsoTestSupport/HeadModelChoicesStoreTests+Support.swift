import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Replies can be held independently so tests prove the UI does not wait for either read.
actor PickerCacheClient: ManagementClient {
    nonisolated let computerID: String?
    private var choices: Data?
    private var refusal: (any Error)?
    private var holding = false
    private var holdingNames = false
    private var held: [String: [CheckedContinuation<Data, any Error>]] = [:]
    private(set) var choicesCalls = 0
    private(set) var namesCalls = 0
    private(set) var trackedPicks = 0
    private(set) var lastHarness: String?
    var heldMethods: Set<String> { Set(held.keys) }

    init(computerID: String? = nil) { self.computerID = computerID }

    func answerChoices(_ data: Data?) { choices = data }
    func refuseChoicesOnce(_ error: any Error) { refusal = error }
    func hold() { holding = true }
    func holdNames() { holdingNames = true }
    func isOperationAvailable(_ method: String) async -> Bool { true }

    func waitForHeldCalls(_ count: Int) async {
        for _ in 0..<1000 {
            if held.values.reduce(0, { $0 + $1.count }) >= count { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("expected \(count) held reads")
    }

    func release(_ method: String, _ result: Result<Data, any Error>) {
        let waiting = held.removeValue(forKey: method) ?? []
        for read in waiting { read.resume(with: result) }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.routeHeadChoices.rawValue {
            choicesCalls += 1
            lastHarness = params["harness"] as? String
            if let refusal { self.refusal = nil; throw refusal }
        }
        if method == FedOperation.displayModelNames.rawValue {
            namesCalls += 1
            if holdingNames {
                return try await withCheckedThrowingContinuation { held[method, default: []].append($0) }
            }
            let ids = params["ids"] as? [String] ?? []
            return try JSONSerialization.data(withJSONObject: ["models": Dictionary(uniqueKeysWithValues:
                ids.map { ($0, ["name": "Catalog name"]) })])
        }
        if holding, method == FedOperation.agentDetails.rawValue || method == FedOperation.routeHeadChoices.rawValue {
            return try await withCheckedThrowingContinuation { held[method, default: []].append($0) }
        }
        if method == FedOperation.agentDetails.rawValue {
            return try await HeadModelWireTestsHelpers.detailsBody("details-runner-head")
        }
        if let choices, method == FedOperation.routeHeadChoices.rawValue { return choices }
        throw ManagementCallError(message: "scripted read failed")
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        trackedPicks += 1
        return try await ManagementTrackedReply(body: HeadModelWireTestsHelpers.setModelBody("unchanged"), effect: "effect")
    }
}

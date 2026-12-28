import Foundation
import SubcFed
import Testing
@testable import Alfonso

actor QuietTestClient: ManagementClient {
    private let tracked: Result<Data, any Error>
    private let fleet: Data?
    private(set) var operations: [FedOperation] = []

    init(tracked: Result<Data, any Error> = .failure(URLError(.unsupportedURL)), fleet: Data? = nil) {
        self.tracked = tracked
        self.fleet = fleet
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if let operation = FedOperation(rawValue: method) { operations.append(operation) }
        if method == FedOperation.fleetStatus.rawValue, let fleet { return fleet }
        throw URLError(.unsupportedURL)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        if let operation = FedOperation(rawValue: method) { operations.append(operation) }
        do { return .init(body: try tracked.get(), effect: "effect") }
        catch { throw ManagementTrackedCallError(effect: "effect", underlying: error) }
    }
}

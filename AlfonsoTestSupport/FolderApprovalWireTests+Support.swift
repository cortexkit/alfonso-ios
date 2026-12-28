import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum FolderApprovalSampleError: Error {
    case malformedRecord
}

actor FolderApprovalTestClient: ManagementClient {
    struct Call: Sendable {
        let method: String
        let parameterKeys: Set<String>
    }

    private let inventory: Data?
    private let optimisticOffers: Set<String>
    private(set) var calls: [Call] = []
    private(set) var writes: [Call] = []
    private(set) var availabilityProbes: [String] = []

    init(inventory: Data?, optimisticOffers: Set<String> = []) {
        self.inventory = inventory
        self.optimisticOffers = optimisticOffers
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, parameterKeys: Set(params.keys)))
        guard method == FedOperation.userScopeInventory.rawValue, let inventory else {
            throw ManagementCallError(message: "Unexpected or unavailable read")
        }
        return inventory
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        writes.append(Call(method: method, parameterKeys: Set(params.keys)))
        throw ManagementCallError(message: "Unexpected write")
    }

    func callTracked(
        method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?
    ) async throws -> ManagementTrackedReply {
        writes.append(Call(method: method, parameterKeys: Set(params.keys)))
        throw ManagementCallError(message: "Unexpected write")
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        availabilityProbes.append(method)
        return optimisticOffers.contains(method)
    }
}

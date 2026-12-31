import Foundation
import SubcFed

struct GeminiCatalogProof: Equatable, Sendable {
    let serial: UInt64
    let stamp: FedCatalogStamp
    let pairingGeneration: UUID
    /// Whether `realtime.token` takes the language that the voice begins in.
    var takesLanguage = false
}

enum GeminiOperationKind: Equatable, Sendable {
    case query, mutation, watch
}

/// A call keeps this capability, not a way to resolve another client or pairing.
protocol GeminiCallCapability: Sendable {
    var computerID: String? { get }
    var pairingLifetime: PushPairingLifetime { get }
    var accountDeletionGate: AccountDeletionGate { get }
    func checkAccount() throws
    func presenceSessionSerial() -> UInt64?
    func proveGeminiCatalog() async -> GeminiCatalogProof?
    func installedGeminiOperation(method: String, proof: GeminiCatalogProof) async -> GeminiOperationKind?
    func callTracked(
        method: String, installedSerial: UInt64, requireCatalog: FedCatalogStamp,
        dispatchAllowed: @escaping @Sendable () -> Bool,
        makeParams: @escaping @Sendable () throws -> [String: any Sendable]
    ) async throws -> ManagementTrackedReply
    func installedSettledMutation(effect: String, method: String, timeout: Duration,
                                  installedSerial: UInt64) async -> SettledMutation
    func openGeminiWatch(params: [String: any Sendable], installedSerial: UInt64,
                         requireCatalog: FedCatalogStamp,
                         dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> any ManagementWatch
    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void>
    func retryGeminiConnection() async
}

extension GeminiCallCapability {
    func isCurrentPairingGeneration(_ generation: UUID) -> Bool {
        pairingLifetime.generation == generation && pairingLifetime.isCurrent
    }
}

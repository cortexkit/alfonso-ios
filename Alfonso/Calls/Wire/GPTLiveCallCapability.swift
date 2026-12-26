import Foundation
import SubcFed

/// What a GPT-Live call has to find in the computer's catalog.
enum GPTLiveCatalogNeed: Sendable {
    /// To start a call and follow it, including the means to end it.
    case start
    /// To report that a call has ended.
    case end

    var operations: [FedOperation] {
        switch self {
        case .start: [.realtimeToken, .realtimeWatch, .realtimeCallEnded]
        case .end: [.realtimeCallEnded]
        }
    }
}

/// A paired computer that can carry GPT-Live calls. It adds proofs of only
/// the operations those calls use; `callTracked` already admits just the one
/// method it sends. The Gemini members keep their own requirements.
protocol GPTLiveCallCapability: GeminiCallCapability {
    func proveGPTLiveCatalog(for need: GPTLiveCatalogNeed) async -> GeminiCatalogProof?
    func openGPTLiveWatch(params: [String: any Sendable], installedSerial: UInt64, requireCatalog: FedCatalogStamp,
                          dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> any ManagementWatch
    /// Reads back what became of a call_ended whose reply was lost.
    func settledGPTLiveEnd(effect: String, timeout: Duration, installedSerial: UInt64) async -> SettledMutation
}

enum GPTLiveCallCapabilityFactory {
    static func production(for transport: any RealtimeTransport) -> (any GPTLiveCallCapability)? {
        guard CallAvailability.gptLiveEnabled else { return nil }
        return transport as? FedManagementClient
    }
}

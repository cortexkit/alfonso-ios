import Foundation
import SubcFed

/// The client of one paired computer: `ManagementClient`, and what the app
/// needs to know about the connection behind it. The app holds one of these
/// for each computer (`AppEnvironment.ComputerClient`).
///
/// `FedManagementClient` is the one that reaches a real computer. A screen
/// never asks which one it has; it asks what the computer offers.
protocol PairedComputerClient: AnyObject, ManagementCatalogSource, ConfigConsentSessions {
    // MARK: Whether it is connected

    nonisolated var reachabilitySnapshot: FedManagementClient.Reachability { get }

    /// Reads the installed session only. Never dials.
    func connectionSnapshot() async -> ComputerConnectionSnapshot

    /// The live session's number, or nil without one. Callable from any
    /// thread, so a write can check it in the moment before it is sent.
    nonisolated func presenceSessionSerial() -> UInt64?

    /// What Diagnostics shows about this connection.
    func diagnosticsReading() async -> DiagnosticsComputerReading

    // MARK: What the computer serves beside its management operations

    func presenceWatchAvailability() async -> OperatorPresenceWatchAvailability
    func openPresenceWatch() async throws -> OperatorPresenceSubscription

    /// The computer's offers to pair other computers, which travel on the
    /// installed session. Nil without one. `name` says which computer
    /// confirms an offer.
    func pairingBatchSession(confirmer name: String) async -> PairingBatchSession?

    /// The devices on this phone's account.
    func accountDevices() async throws -> [RdvRegistryRow]

    /// Whether the computer's own list names `method` for this phone. Unlike
    /// `isOperationAvailable`, a lookup that fails counts as no.
    func offersProfileOperation(_ method: String) async -> Bool

    // MARK: What the share sheet needs to reach it by itself

    nonisolated var shareFactsChanged: AsyncStream<Void> { get }
    func shareFacts() async -> ShareDirectoryPublisher.Facts
    func installedSessionUploadPayloadLimit(module: String) async -> Int?

    // MARK: When the phone's side changes

    /// Names the pairing this client belongs to. A new pairing of the same
    /// computer has another.
    nonisolated var pushPairingGeneration: UUID { get }

    func disconnect(initiator: ConnectionLog.Initiator, cause: ConnectionLog.Cause) async
    func disconnectForAccountDeletion() async
    func networkPathDidChange() async
    func acknowledgeReenrollment(enrollmentID: String) async
}

extension PairedComputerClient {
    func reachabilityChanges(includeSessionReplacements: Bool = false) async -> AsyncStream<Void> {
        await reachabilityChanges(includeSessionReplacements: includeSessionReplacements, includeCatalogChanges: false)
    }
}

extension FedManagementClient: PairedComputerClient {}

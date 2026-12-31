import Foundation
import SubcFed

enum GeminiCallCapabilityFactory {
    static func production(for transport: any RealtimeTransport) -> (any GeminiCallCapability)? {
        guard CallAvailability.geminiEnabled else { return nil }
        return transport as? FedManagementClient
    }
}

struct GeminiTrackedPreparation: Sendable {
    typealias Submit = @Sendable (
        SubcFedClient, FedManagementTarget, String, FedJSONObject, FedCatalogStamp, (@Sendable () -> Bool)?
    ) async throws -> FedTrackedCallResult

    // Tests can pause at the SDK boundary without adding an app-side wait after
    // the parameter builder, or bypassing the actual selected-session path.
    @TaskLocal static var submissionForTesting: Submit?

    static let submitToSDK: Submit = { client, target, method, params, stamp, veto in
        try await client.callManagementTracked(target: target, method: method, params: params,
                                               preSendCheck: veto, requireCatalog: stamp)
    }

    let serial: UInt64
    let stamp: FedCatalogStamp
    let makeParams: @Sendable () throws -> [String: any Sendable]
    let submit: Submit
}

extension FedManagementClient: GeminiCallCapability {
    nonisolated var accountDeletionGate: AccountDeletionGate { link.deletionGate }

    nonisolated func geminiSessionIsCurrent(_ serial: UInt64) -> Bool {
        presenceSessionSerial() == serial && pairingLifetime.isCurrent && (try? checkAccount()) != nil
    }

    func geminiCatalog(on client: SubcFedClient, serial: UInt64) async throws -> FedAppliedCatalog {
        guard geminiSessionIsCurrent(serial) else { throw ManagementDispatchVeto() }
        let catalog = try await client.appliedCatalog()
        try Task.checkCancellation()
        guard geminiSessionIsCurrent(serial) else { throw ManagementDispatchVeto() }
        return catalog
    }

    func proveGeminiCatalog() async -> GeminiCatalogProof? {
        guard let serial = presenceSessionSerial(),
              let (_, snapshot) = try? await provedGeminiSession(serial: serial),
              geminiSessionIsCurrent(serial) else { return nil }
        return GeminiCatalogProof(serial: serial, stamp: snapshot.stamp, pairingGeneration: pushPairingGeneration,
                                  takesLanguage: snapshot.provides(moduleID: VoiceWire.mediaModule).contains(RealtimeWire.takesLanguage))
    }

    func installedGeminiOperation(method: String, proof: GeminiCatalogProof) async -> GeminiOperationKind? {
        guard isCurrentPairingGeneration(proof.pairingGeneration),
              let client = try? await installedGeminiClient(serial: proof.serial),
              let snapshot = try? await geminiCatalog(on: client, serial: proof.serial),
              snapshot.stamp == proof.stamp else { return nil }
        return try? GeminiOperationKind.admitted(method: method, in: snapshot)
    }

    private func provedGeminiSession(serial: UInt64, requiring operations: [FedOperation] = GeminiOperationKind.prerequisites)
        async throws -> (SubcFedClient, FedAppliedCatalog) {
        let client = try await installedGeminiClient(serial: serial)
        let catalog = try await geminiCatalog(on: client, serial: serial)
        for operation in operations {
            do {
                _ = try GeminiOperationKind.admitted(method: operation.rawValue, in: catalog)
            } catch {
                logNotOffered(operation)
                throw error
            }
        }
        return (client, catalog)
    }

    func callTracked(
        method: String, installedSerial: UInt64, requireCatalog: FedCatalogStamp,
        dispatchAllowed: @escaping @Sendable () -> Bool,
        makeParams: @escaping @Sendable () throws -> [String: any Sendable]
    ) async throws -> ManagementTrackedReply {
        try await CallsStrictReply.$inCalls.withValue(true) {
            try await installedTrackedCall(method: method, dispatchAllowed: {
                self.geminiSessionIsCurrent(installedSerial) && dispatchAllowed()
            }, preparation: .init(serial: installedSerial, stamp: requireCatalog, makeParams: makeParams,
                                  submit: GeminiTrackedPreparation.submissionForTesting ?? GeminiTrackedPreparation.submitToSDK))
        }
    }

    func installedSettledMutation(effect: String, method: String, timeout: Duration,
                                  installedSerial: UInt64) async -> SettledMutation {
        await settledMutation(effect: effect, method: method, timeout: timeout, installedSerial: installedSerial,
                              requiring: GeminiOperationKind.prerequisites)
    }

    private func settledMutation(effect: String, method: String, timeout: Duration, installedSerial: UInt64,
                                 requiring operations: [FedOperation]) async -> SettledMutation {
        await CallsStrictReply.$inCalls.withValue(true) {
            let source = Self.moduleSource(for: method)
            do {
                let (client, catalog) = try await provedGeminiSession(serial: installedSerial, requiring: operations)
                guard geminiSessionIsCurrent(installedSerial),
                      try GeminiOperationKind.admitted(method: method, in: catalog) == .mutation else {
                    throw ManagementDispatchVeto()
                }
                let body = try await client.settledOutcome(ofPersistentString: effect, timeout: timeout)
                guard geminiSessionIsCurrent(installedSerial) else { throw ManagementDispatchVeto() }
                return .reply(try Self.decodeReply(body: body, method: method))
            } catch {
                return SettledMutation(failure: source.attributing(error))
            }
        }
    }

    func openGeminiWatch(params: [String: any Sendable], installedSerial: UInt64,
                         requireCatalog: FedCatalogStamp,
                         dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> any ManagementWatch {
        try await openCallWatch(params: params, installedSerial: installedSerial, requireCatalog: requireCatalog,
                                requiring: GeminiOperationKind.prerequisites, dispatchAllowed: dispatchAllowed)
    }

    private func openCallWatch(params: [String: any Sendable], installedSerial: UInt64,
                               requireCatalog: FedCatalogStamp, requiring operations: [FedOperation],
                               dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> any ManagementWatch {
        let method = FedOperation.realtimeWatch.rawValue
        let current: @Sendable () -> Bool = { self.geminiSessionIsCurrent(installedSerial) && dispatchAllowed() }
        guard current(), let (client, catalog) = try? await provedGeminiSession(serial: installedSerial, requiring: operations),
              current(), catalog.stamp == requireCatalog else { throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost) }
        let watch: any ManagementWatch
        do {
            watch = try await openWatch(on: client, method: method, params: params, routedTo: nil,
                                        dispatchAllowed: current)
        } catch let failure as FedSubscriptionFailure {
            throw ManagementWatchEnd(reason: failure.reason.rawValue)
        }
        guard (try? await geminiCatalog(on: client, serial: installedSerial))?.stamp == requireCatalog, current() else {
            await watch.cancel()
            throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
        }
        return watch
    }

    func retryGeminiConnection() async {
        guard pairingLifetime.isCurrent, (try? checkAccount()) != nil else { return }
        await retryConnection()
    }
}

/// GPT-Live calls prove only the operations they use. Everything else, from
/// the selected session to the catalog stamp checked as a request is written,
/// is what a Gemini call gets.
extension FedManagementClient: GPTLiveCallCapability {
    func proveGPTLiveCatalog(for need: GPTLiveCatalogNeed) async -> GeminiCatalogProof? {
        guard let serial = presenceSessionSerial(),
              let (_, snapshot) = try? await provedGeminiSession(serial: serial, requiring: need.operations),
              geminiSessionIsCurrent(serial) else { return nil }
        return GeminiCatalogProof(serial: serial, stamp: snapshot.stamp, pairingGeneration: pushPairingGeneration,
                                  takesLanguage: snapshot.provides(moduleID: VoiceWire.mediaModule).contains(RealtimeWire.takesLanguage))
    }

    func openGPTLiveWatch(params: [String: any Sendable], installedSerial: UInt64, requireCatalog: FedCatalogStamp,
                          dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> any ManagementWatch {
        try await openCallWatch(params: params, installedSerial: installedSerial, requireCatalog: requireCatalog,
                                requiring: GPTLiveCatalogNeed.start.operations, dispatchAllowed: dispatchAllowed)
    }

    func settledGPTLiveEnd(effect: String, timeout: Duration, installedSerial: UInt64) async -> SettledMutation {
        await settledMutation(effect: effect, method: FedOperation.realtimeCallEnded.rawValue, timeout: timeout,
                              installedSerial: installedSerial, requiring: GPTLiveCatalogNeed.end.operations)
    }
}

extension GeminiOperationKind {
    static let prerequisites: [FedOperation] = [
        .realtimeToken, .realtimeCallStarted, .realtimeCallEnded, .realtimeToolCall, .realtimeCallReport, .realtimeWatch,
    ]

    static func admitted(method: String, in catalog: FedAppliedCatalog) throws -> Self {
        let entry = try catalog.lookupOperation(moduleID: VoiceWire.mediaModule, method: method)
        guard !entry.confirm else { throw OperatorAuthorizationError.required }
        switch FedOperation(rawValue: method) {
        case .realtimeToken where entry.kind == "query" && entry.delivery == nil: return .query
        case .realtimeCallStarted, .realtimeCallEnded, .realtimeToolCall, .realtimeCallReport:
            if entry.kind == "mutate", entry.delivery == nil { return .mutation }
        case .realtimeWatch where entry.kind == "query" && entry.delivery == .watch: return .watch
        default: break
        }
        throw FedFailure.catalogTargetUnavailable
    }
}

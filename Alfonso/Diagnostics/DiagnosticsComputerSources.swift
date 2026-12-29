import Foundation
import SubcFed

/// Identifies the ready session for comparison. Pages never receive this value.
struct DiagnosticsReadySession: Equatable, Sendable {
    private let serial: UInt64
    private let transport: ObjectIdentifier
    private let readyID: String

    init(serial: UInt64, transport: ObjectIdentifier, readyID: String) {
        self.serial = serial
        self.transport = transport
        self.readyID = readyID
    }
}

struct DiagnosticsComputerReading: Sendable {
    let snapshot: ComputerConnectionSnapshot
    let readySession: DiagnosticsReadySession?
    let timings: DiagnosticsConnectionTimings
}

struct DiagnosticsComputerSource: Sendable {
    let key: String
    let name: String?
    let identity: ObjectIdentifier
    let read: @Sendable () async -> DiagnosticsComputerReading
    let changes: @Sendable () async -> AsyncStream<Void>
    let check: @Sendable () async -> DiagnosticsConnectionAttempt.Outcome

    static func live(_ entry: AppEnvironment.ComputerClient) -> Self {
        let client = entry.client
        return Self(key: entry.computer.id, name: entry.computer.name, identity: ObjectIdentifier(client), read: {
            await client.diagnosticsReading()
        }, changes: {
            await client.reachabilityChanges(includeSessionReplacements: true)
        }, check: {
            await checkConnection(on: client)
        })
    }

    static func checkConnection(on client: any ManagementClient) async -> DiagnosticsConnectionAttempt.Outcome {
        do {
            try Task.checkCancellation()
            let reply = try await client.call(method: FedOperation.fleetStatus.rawValue, params: [:])
            try Task.checkCancellation()
            _ = try JSONDecoder().decode(HiringWire.Fleet.self, from: reply)
            return .answered
        } catch {
            guard !Task.isCancelled, !(error is UndispatchedCallError) else { return .status(.couldntCheck) }
            if case .moduleError? = error.managementFedFailure { return .status(.refused) }
            if let refusal = error as? ManagementCallError, refusal.moduleSource != nil, refusal.code != nil {
                return .status(.refused)
            }
            return .status(.couldntCheck)
        }
    }
}

extension FedManagementClient {
    // Not on the actor: a session that is replaced between two of these reads
    // has to show up as a different one.
    nonisolated func diagnosticsReading() async -> DiagnosticsComputerReading {
        let before = await diagnosticsReadySession()
        let snapshot = await connectionSnapshot()
        let trace = await lastDialTrace
        let slowCalls = await slowCalls
        let setup = await lastSessionSetup
        let calls = await lastCallTimings()
        let after = await diagnosticsReadySession()
        let stable = before != nil && before == after && snapshot.isReady
        return DiagnosticsComputerReading(snapshot: stable ? snapshot : .disconnected,
            readySession: stable ? after : nil, timings: DiagnosticsConnectionTimings(
                trace: trace, slowCalls: slowCalls, setup: setup,
                read: stable ? calls.read : nil, change: stable ? calls.change : nil))
    }

    private func diagnosticsReadySession() async -> DiagnosticsReadySession? {
        guard let serial = presenceSessionSerial(), let session = await installedPairingSession(),
              serial == presenceSessionSerial() else { return nil }
        return DiagnosticsReadySession(serial: serial, transport: ObjectIdentifier(session.fed), readyID: session.id)
    }
}

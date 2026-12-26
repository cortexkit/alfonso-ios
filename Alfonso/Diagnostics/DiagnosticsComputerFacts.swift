import Foundation
import SubcFed

struct DiagnosticsComputerFacts: Equatable, Identifiable {
    enum LiveConnection: Equatable {
        case path(FedManagementClient.ConnectionPath, localNetworkUnavailable: Bool)
        case status(DiagnosticsStatus)
    }

    let key: String
    let name: String?
    let liveConnection: LiveConnection
    let connectionSnapshot: ComputerConnectionSnapshot?
    let timings: DiagnosticsConnectionTimings?
    let canCheckDirectConnection: Bool
    let lastAttempt: DiagnosticsConnectionAttempt?

    var id: String { key }
    var checkStatus: DiagnosticsStatus? { lastAttempt == nil ? .notChecked : lastAttempt?.outcome.status }
}

struct DiagnosticsConnectionAttempt: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case connection, directConnection }
    enum Outcome: Equatable, Sendable {
        case answered
        case status(DiagnosticsStatus)

        var status: DiagnosticsStatus? {
            if case let .status(status) = self { return status }
            return nil
        }
    }

    let kind: Kind
    let outcome: Outcome
    let time: Date
    let isCurrentDirectConnection: Bool
}

struct DiagnosticsConnectionTimings: Equatable, Sendable {
    let lastDialTrace: DiagnosticsMeasurement<DiagnosticsDialTiming>
    let slowCalls: [DiagnosticsSlowCall]
    let setup: DiagnosticsMeasurement<SessionSetupTimings>
    let lastRead: DiagnosticsMeasurement<DiagnosticsCallTiming>
    let lastChange: DiagnosticsMeasurement<DiagnosticsCallTiming>

    init(trace: DialTrace?, slowCalls: [SlowCall], setup: SessionSetupTimings?,
         read: FedCallTimings?, change: FedCallTimings?) {
        lastDialTrace = .init(trace.map(DiagnosticsDialTiming.init))
        self.slowCalls = slowCalls.map(DiagnosticsSlowCall.init)
        self.setup = .init(setup)
        lastRead = .init(read.map(DiagnosticsCallTiming.init))
        lastChange = .init(change.map(DiagnosticsCallTiming.init))
    }
}

struct DiagnosticsSlowCall: Equatable, Sendable {
    let operation: FedOperation?
    let milliseconds: Int
    let finishedAt: Date

    init(_ call: SlowCall) {
        operation = FedOperation(rawValue: call.method)
        milliseconds = call.milliseconds
        finishedAt = call.finishedAt
    }
}

struct DiagnosticsCallTiming: Equatable, Sendable {
    let operation: FedOperation?
    let totalMilliseconds: Int
    let admissionMilliseconds: Int
    let roundTripMilliseconds: Int
    let queuedMilliseconds: Int
    let handlingMilliseconds: Int

    init(_ timing: FedCallTimings) {
        operation = FedOperation(rawValue: timing.method)
        totalMilliseconds = Int(clamping: timing.totalMs)
        admissionMilliseconds = Int(clamping: timing.admitMs)
        roundTripMilliseconds = Int(clamping: timing.roundTripMs)
        queuedMilliseconds = Int(clamping: timing.queuedMs)
        handlingMilliseconds = Int(clamping: timing.terminalMs)
    }
}

struct DiagnosticsDialTiming: Equatable, Sendable {
    struct Phase: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case learnedAddressRace, localDiscovery, discoveredAddressRace, publicAddressProbe
            case dialAndHandshake, deviceKeys, rendezvous, candidateMirror, relayGrant, other

            init(_ name: String) {
                self = switch name {
                case "learned address race": .learnedAddressRace
                case "local discovery": .localDiscovery
                case "discovered address race": .discoveredAddressRace
                case "public address probe": .publicAddressProbe
                case "dial + handshake": .dialAndHandshake
                case "device keys": .deviceKeys
                case "rendezvous connect", "rendezvous (reused socket)", "rendezvous connect (new socket)": .rendezvous
                case "candidate mirror": .candidateMirror
                case "relay grant": .relayGrant
                default: .other
                }
            }
        }

        let kind: Kind
        let milliseconds: Int
        let failed: Bool
    }

    let startedAt: Date
    let phases: [Phase]
    let wasSuspended: Bool

    init(_ trace: DialTrace) {
        startedAt = trace.startedAt
        phases = trace.phases.map {
            Phase(kind: .init($0.name), milliseconds: $0.milliseconds, failed: $0.failure != nil)
        }
        wasSuspended = trace.wasSuspended
    }
}

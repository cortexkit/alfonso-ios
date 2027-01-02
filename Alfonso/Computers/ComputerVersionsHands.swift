import Foundation
import SignedKit
import SubcFed

protocol ComputerVersionsConnection: AnyObject, ManagementCatalogSource {
    nonisolated func presenceSessionSerial() -> UInt64?
    func computerVersionOffers() async -> ComputerVersionOffers?
    func readComputerVersion(_ request: ComputerVersionRequest, session: UInt64,
                             whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerVersionReply
    func sendComputerUpdate(_ step: ComputerUpdateStep, session: UInt64,
                            whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerUpdateReply
    /// The fingerprint of the account's main computer. Nil if this one can't say.
    func mainComputer() async -> String?
}

struct ComputerVersionOffers: Equatable, Sendable {
    let session: UInt64
    let hasOtherOperation: Bool
    let hasReadFeature: Bool
    let read: Bool
    let notes: Bool
    /// Whether the person can update that computer from this phone.
    var updates = AllComputers.FromHere.notKnown

    var reach: AllComputers.Reach {
        if read { return .connected }
        return hasReadFeature || !hasOtherOperation ? .refused : .tooOld
    }
}

enum ComputerVersionRequest: Equatable, Sendable {
    case read, notes(part: String)

    var operation: FedOperation {
        switch self {
        case .read: .computerRead
        case .notes: .computerNotes
        }
    }

    var params: [String: any Sendable] {
        switch self {
        case .read: [:]
        case .notes(let part): ["part": part]
        }
    }
}

enum ComputerVersionReply: Sendable {
    case answer(Data), tooOld, refused, noUpdate, noAnswer

    init(refusedWith code: String) {
        self = switch code {
        case "service_too_old": .tooOld
        case "no_update": .noUpdate
        case "fed_not_exposed", "fed_unknown_module": .refused
        // `not_ready` and everything unknown: asked again with the next minute.
        default: .noAnswer
        }
    }
}

/// One step of a round of updates. Each may go out again after a lost answer, because the computer answers the same step the same way.
enum ComputerUpdateStep: Equatable, Sendable {
    /// What the person has signed, for a plan. Nothing begins yet.
    case accept(plan: String, statement: String, signature: String)
    case start(plan: String)

    var operation: FedOperation {
        switch self {
        case .accept: .computerUpdateAccept
        case .start: .computerUpdateStart
        }
    }

    var params: [String: any Sendable] {
        switch self {
        case let .accept(plan, statement, signature):
            ["plan_digest": plan, "approval": ["statement": statement, "signature": signature] as [String: any Sendable]]
        case let .start(plan): ["plan_digest": plan]
        }
    }
}

enum ComputerUpdateReply: Equatable, Sendable {
    case done
    case refused(code: String)
    /// Nothing ran, or nobody knows.
    case noAnswer

    init(_ end: CallEnd) {
        self = switch end {
        case .answered, .leftOut: .done
        // It's starting or being updated itself, and takes the same step in a moment.
        case .refused("not_ready", _, _): .noAnswer
        case .refused(let code, _, _): .refused(code: code)
        case .didNotRun, .unknown: .noAnswer
        }
    }
}

extension FedManagementClient: ComputerVersionsConnection {
    func mainComputer() async -> String? {
        struct Page: Decodable {
            struct Main: Decodable { let fingerprint: String }
            let main: Main?
        }
        let method = FedOperation.computerPageRead.rawValue
        guard await isOperationAvailable(method), let body = try? await call(method: method, params: [:]) else { return nil }
        return (try? JSONDecoder().decode(Page.self, from: body))?.main?.fingerprint
    }

    func sendComputerUpdate(_ step: ComputerUpdateStep, session: UInt64,
                            whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerUpdateReply {
        let method = step.operation.rawValue
        do {
            _ = try await callTracked(method: method, params: step.params, dispatchAllowed: { [weak self] in
                self?.presenceSessionSerial() == session && self?.pairingLifetime.isCurrent == true && whileCurrent()
            })
            return .done
        } catch {
            let end = CallEnd(error)
            guard end == .unknown, let effect = (error as? ManagementTrackedCallError)?.effect else { return .init(end) }
            switch await settledMutation(effect: effect, method: method) {
            case .reply: return .done
            case .refused(let error): return .init(CallEnd(error))
            case .notSent, .indeterminate, .unknown: return .noAnswer
            }
        }
    }

    func computerVersionOffers() async -> ComputerVersionOffers? {
        guard let serial = presenceSessionSerial(), let installed = await installedPairingSession(),
              let catalog = try? await installed.fed.appliedCatalog(), presenceSessionSerial() == serial else { return nil }
        let module = Self.moduleSource(for: FedOperation.computerRead.rawValue).moduleID
        func offered(_ operation: FedOperation) -> Bool {
            (try? catalog.lookupOperation(moduleID: module, method: operation.rawValue)) != nil
        }
        func readOnly(_ operation: FedOperation) -> Bool {
            guard let entry = try? catalog.lookupOperation(moduleID: module, method: operation.rawValue) else { return false }
            return !entry.confirm && !entry.isMutation
        }
        // When no known Callosum operation is offered to the phone, it has no access to Connected Devices, regardless of version.
        let other = Self.moduleOverrides.contains { method, target in
            guard target == module, let operation = FedOperation(rawValue: method), operation != .computerRead else { return false }
            return offered(operation)
        }
        let features = catalog.provides(moduleID: module)
        let updates: AllComputers.FromHere = if features.contains("computer-update/v1") {
            // If one of the two calls is missing although that computer knows them, the person has switched updates off there for this phone.
            offered(.computerUpdateAccept) && offered(.computerUpdateStart) ? .offered : .switchedOff
        } else { other ? .tooOld : .notKnown }
        return .init(session: serial, hasOtherOperation: other, hasReadFeature: features.contains("computer-read/v1"),
                     read: readOnly(.computerRead), notes: readOnly(.computerNotes), updates: updates)
    }

    func readComputerVersion(_ request: ComputerVersionRequest, session: UInt64,
                             whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerVersionReply {
        let current: @Sendable () -> Bool = { [weak self] in
            self?.presenceSessionSerial() == session && self?.pairingLifetime.isCurrent == true && whileCurrent()
        }
        guard current(), let installed = await installedPairingSession(), current() else { return .noAnswer }
        let method = request.operation.rawValue
        let module = Self.moduleSource(for: method).moduleID
        do {
            let catalog = try await installed.fed.appliedCatalog()
            let entry = try catalog.lookupOperation(moduleID: module, method: method)
            guard !entry.confirm, !entry.isMutation, current(), !Task.isCancelled else { return .noAnswer }
            let target = try FedManagementTarget(moduleID: module)
            let fields = try FedJSONObject.snapshot(request.params)
            // AllComputers reads the keys as served. Neither the body nor any refusal prose goes to the connection log.
            let reply = try await installed.fed.callManagement(target: target, method: method, params: fields, preSendCheck: current)
            return .answer(reply)
        } catch FedFailure.catalogTargetUnavailable { return .refused }
        catch FedFailure.moduleError(let code, _, _, _) { return .init(refusedWith: code) }
        catch { return .noAnswer }
    }
}

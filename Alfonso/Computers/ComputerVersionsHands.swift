import Foundation
import SignedKit
import SubcFed

protocol ComputerVersionsConnection: AnyObject, ManagementCatalogSource {
    nonisolated func presenceSessionSerial() -> UInt64?
    func computerVersionOffers() async -> ComputerVersionOffers?
    func readComputerVersion(_ request: ComputerVersionRequest, session: UInt64,
                             whileCurrent: @escaping @Sendable () -> Bool) async -> ComputerVersionReply
}

struct ComputerVersionOffers: Equatable, Sendable {
    let session: UInt64
    let hasOtherOperation: Bool
    let hasReadFeature: Bool
    let read: Bool
    let notes: Bool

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

extension FedManagementClient: ComputerVersionsConnection {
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
        return .init(session: serial, hasOtherOperation: other,
                     hasReadFeature: catalog.provides(moduleID: module).contains("computer-read/v1"),
                     read: readOnly(.computerRead), notes: readOnly(.computerNotes))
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

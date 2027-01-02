import Foundation

/// One version of a synced key, as a change names it to the vault.
struct SignInVersion: Hashable, Sendable {
    let itemID: String
    let version: Int

    /// The versions as a request lists them. A row has them by age, but a vault
    /// refuses every order except the ascending one of their ids.
    static func params(_ versions: [SignInVersion]) -> [[String: any Sendable]] {
        versions.sorted { $0.itemID.utf8.lexicographicallyPrecedes($1.itemID.utf8) }
            .map { ["item_id": $0.itemID, "version": $0.version] }
    }
}

/// One change the phone can ask a computer's vault to make, with the exact
/// request body the vault's phone route takes.
enum SignInChange: Equatable, Sendable {
    case signOut(id: String, incarnation: String)
    case remove(id: String, incarnation: String, items: [SignInVersion]?)
    case turnBackOn(id: String, incarnation: String)
    /// A nil tier clears the plan the person set, so the vault finds it again.
    case setPlan(id: String, incarnation: String, tier: String?, items: [SignInVersion]?)
    /// A nil basis is "Use the default": the person's choice, and any
    /// allowance with it, is dropped, and the vault works the basis out again.
    case setChargeBasis(id: String, incarnation: String, basis: String?, allowance: SignInAllowance?, items: [SignInVersion]?)
    case clearCondition(id: String, incarnation: String)
    case removeAccess(grantID: String)
    case keepVersion(id: String, keep: String, candidates: [SignInVersion])
    /// Keeps the key on this one computer, or shares it with the others again.
    case setThisComputerOnly(id: String, incarnation: String, only: Bool, items: [SignInVersion]?)

    var operation: FedOperation {
        switch self {
        case .signOut: .manageLogout
        case .remove: .manageRemove
        case .turnBackOn: .manageReactivate
        case .setPlan: .manageSetPlan
        case .setChargeBasis: .manageSetChargeBasis
        case .clearCondition: .manageClearCondition
        case .removeAccess: .manageRevokeGrant
        case .keepVersion: .manageSyncResolve
        case .setThisComputerOnly: .manageSetThisComputerOnly
        }
    }

    /// True to keep the key on one computer, false to share it, and nil for
    /// every other change.
    var sharingOnly: Bool? {
        if case let .setThisComputerOnly(_, _, only, _) = self { only } else { nil }
    }

    /// The operation's name as sent. Spelled out per change so each call site
    /// names its operation, which the routing scan in ModuleRoutingTests reads.
    var method: String {
        switch self {
        case .signOut: FedOperation.manageLogout.rawValue
        case .remove: FedOperation.manageRemove.rawValue
        case .turnBackOn: FedOperation.manageReactivate.rawValue
        case .setPlan: FedOperation.manageSetPlan.rawValue
        case .setChargeBasis: FedOperation.manageSetChargeBasis.rawValue
        case .clearCondition: FedOperation.manageClearCondition.rawValue
        case .removeAccess: FedOperation.manageRevokeGrant.rawValue
        case .keepVersion: FedOperation.manageSyncResolve.rawValue
        case .setThisComputerOnly: FedOperation.manageSetThisComputerOnly.rawValue
        }
    }

    /// The request body. Sign out, delete and turn back on name the row as
    /// `id`; the plan, cost and problem changes name it as `credential_id`;
    /// the version choice names the key as `credential:<row id>`. Each is as
    /// the vault's samples record it.
    var params: [String: any Sendable] {
        func row(_ key: String, _ id: String, _ incarnation: String, _ items: [SignInVersion]?) -> [String: any Sendable] {
            var params: [String: any Sendable] = [key: id, "incarnation": incarnation]
            if let items { params["items"] = SignInVersion.params(items) }
            return params
        }
        switch self {
        case let .signOut(id, incarnation), let .turnBackOn(id, incarnation):
            return row("id", id, incarnation, nil)
        case let .remove(id, incarnation, items):
            return row("id", id, incarnation, items)
        case let .setPlan(id, incarnation, tier, items):
            var params = row("credential_id", id, incarnation, items)
            // Null asks the vault to find the plan itself. Without the member
            // it refuses the change.
            params["plan_tier"] = tier.map { $0 as any Sendable } ?? NSNull()
            return params
        case let .setChargeBasis(id, incarnation, basis, allowance, items):
            var params = row("credential_id", id, incarnation, items)
            params["charge_basis"] = basis.map { $0 as any Sendable } ?? NSNull()
            if let allowance { params["allowance"] = allowance.param }
            return params
        case let .clearCondition(id, incarnation):
            return row("credential_id", id, incarnation, nil)
        case let .removeAccess(grantID):
            return ["grant_id": grantID]
        case let .keepVersion(id, keep, candidates):
            return ["id": "credential:\(id)", "keep": keep, "candidates": SignInVersion.params(candidates)]
        case let .setThisComputerOnly(id, incarnation, only, items):
            var params = row("credential_id", id, incarnation, items)
            params["this_computer_only"] = only
            return params
        }
    }
}

extension SignInRow {
    /// The versions a change to this key must name, or nil when it names none.
    ///
    /// The vault's rule: a change that can apply on every computer (delete,
    /// set a plan, set how the key is charged) names the versions the person
    /// saw exactly when the row carries a `sync` member, copied from
    /// `sync.items`. Leaving them out on a synced key, or sending them for a
    /// key sync doesn't share, is refused as `invalid_params`. A conflict or
    /// the number of versions doesn't change that.
    var reviewedVersions: [SignInVersion]? {
        sync.map { $0.map { SignInVersion(itemID: $0.itemID, version: $0.version) } }
    }

    var signOut: SignInChange { .signOut(id: id, incarnation: incarnation) }
    var remove: SignInChange { .remove(id: id, incarnation: incarnation, items: reviewedVersions) }
    var turnBackOn: SignInChange { .turnBackOn(id: id, incarnation: incarnation) }
    var clearCondition: SignInChange { .clearCondition(id: id, incarnation: incarnation) }

    func setPlan(tier: String?) -> SignInChange {
        .setPlan(id: id, incarnation: incarnation, tier: tier, items: reviewedVersions)
    }

    /// Sets how the key is charged; nil is "Use the default". An allowance
    /// goes only with pay per use.
    func setChargeBasis(_ basis: SignInChargeBasis?, allowance: SignInAllowance? = nil) -> SignInChange {
        .setChargeBasis(id: id, incarnation: incarnation, basis: basis?.wire, allowance: allowance, items: reviewedVersions)
    }

    /// Keeps the key on its one computer, or shares it again when it's kept
    /// already; nil when neither may be offered.
    ///
    /// A sign-in made in a browser is never shared, a copy is changed on the
    /// computer that keeps it, and with different values the person chooses
    /// one first. A key that the computer can't read is left alone as well: to
    /// keep it there would delete the good copies on the other computers.
    var changeComputers: SignInChange? {
        guard kindValue == .apiKey, !isCopy, conflict == nil else { return nil }
        switch stateValue {
        case .damaged, .other: return nil
        case .ok, .needsSignIn, .keyRefused, .signedOut: break
        }
        if isKeptOnOneComputer { return .setThisComputerOnly(id: id, incarnation: incarnation, only: false, items: nil) }
        // A synced key whose versions didn't come can't be named to the vault.
        guard sync?.isEmpty != true else { return nil }
        return .setThisComputerOnly(id: id, incarnation: incarnation, only: true, items: reviewedVersions)
    }

    /// The vault marks only the rows that are kept on one computer.
    var isKeptOnOneComputer: Bool { thisComputerOnly == true }

    var keptCopy: KeptOnOneComputer.Copy { .init(incarnation: incarnation, versions: reviewedVersions) }

    /// Keeps `itemID` and replaces every other version the conflict lists.
    func keepVersion(_ itemID: String) -> SignInChange? {
        guard let conflict, conflict.contains(where: { $0.itemID == itemID }) else { return nil }
        return .keepVersion(id: id, keep: itemID,
                            candidates: conflict.map { SignInVersion(itemID: $0.itemID, version: $0.version) })
    }
}

/// What became of one change.
enum SignInChangeResult: Equatable, Sendable {
    case done
    case refused(SignInRefusal)
    case stale
    case notSent(SignInReadProblem)
    /// The call failed without the vault's code: it may or may not have
    /// arrived. The reason is the app's own sentence.
    case failed(SignInReadProblem)
}

/// Why the list couldn't be read, or a change got no answer, in Desktop's
/// three sentences for the vault.
enum SignInReadProblem: Equatable, Sendable {
    case notRunning, noAnswer, unreachable

    init(_ error: any Error) {
        let unwrapped = error.unwrappingUndispatched
        if let code = unwrapped.managementCode, ["fed_target_unavailable", "fed_unknown_module"].contains(code) {
            self = .notRunning
        } else if (unwrapped as? URLError)?.code == .timedOut || unwrapped is OperatorCallTimedOut {
            self = .noAnswer
        } else {
            self = .unreachable
        }
    }
}

/// The Sign-ins & keys calls to one computer's vault. Built over that
/// computer's own client, so every read and change goes to it and nowhere
/// else.
struct SignInsClient: Sendable {
    let client: any ManagementClient
    typealias TrackedWrite = @Sendable (String, [String: any Sendable]) async throws -> ManagementTrackedReply

    func list() async throws -> SignInList {
        let data = try await client.call(method: FedOperation.connectorsList.rawValue, params: [:])
        if let refusal = SignInRefusal(reply: data) { throw refusal }
        return try SignInList.decode(data)
    }

    /// The changes this computer's catalog offers the phone. A computer that
    /// offers none shows its list read-only.
    func offeredChanges() async -> Set<FedOperation> {
        var offered: Set<FedOperation> = []
        for operation in SignInsWire.changes {
            if await client.isOperationAvailable(operation.rawValue) { offered.insert(operation) }
        }
        // An older vault doesn't know this change, and a failed lookup must not
        // pass for an offer of something that deletes the key on other computers.
        if await client.listsOperation(FedOperation.manageSetThisComputerOnly.rawValue) == true {
            offered.insert(.manageSetThisComputerOnly)
        }
        return offered
    }

    /// Sends one change. When the vault asks the phone to confirm, the
    /// phone's confirmation sheet opens by itself while this call waits.
    func send(_ change: SignInChange, dispatchAllowed: @escaping @Sendable () -> Bool) async -> SignInChangeResult {
        await send(change.operation, method: change.method, params: change.params, sharingOnly: change.sharingOnly,
                   dispatchAllowed: dispatchAllowed)
    }

    func send(_ change: SignInChange, dispatchAllowed: @escaping @Sendable () -> Bool,
              checkedWrite: @escaping TrackedWrite) async -> SignInChangeResult {
        await send(change.operation, method: change.method, params: change.params, sharingOnly: change.sharingOnly,
                   dispatchAllowed: dispatchAllowed, checkedWrite: checkedWrite)
    }

    /// Keeps a Fonso's secret on this one computer, or shares it again.
    func send(_ change: SecretSharingChange) async -> SignInChangeResult {
        await send(.manageSecretSetThisComputerOnly, method: FedOperation.manageSecretSetThisComputerOnly.rawValue,
                   params: change.params, sharingOnly: change.only, dispatchAllowed: { true })
    }

    /// `sharingOnly` is what a change between one and all computers asked for.
    /// A reply that says the other value leaves the outcome to the list.
    private func send(_ operation: FedOperation, method: String, params: [String: any Sendable], sharingOnly: Bool?,
                      dispatchAllowed: @escaping @Sendable () -> Bool, checkedWrite: TrackedWrite? = nil) async -> SignInChangeResult {
        let body: Data
        guard dispatchAllowed() else { return .stale }
        do {
            if let checkedWrite {
                body = try await checkedWrite(method, params).body
            } else {
                body = try await client.callTracked(method: method, params: params, dispatchAllowed: dispatchAllowed).body
            }
        } catch {
            let failure = (error as? ManagementTrackedCallError)?.underlying ?? error
            if failure.unwrappingUndispatched is ManagementDispatchVeto { return .stale }
            if let refusal = SignInRefusal(error: failure) { return .refused(refusal) }
            if failure is UndispatchedCallError { return .notSent(SignInReadProblem(failure)) }
            return .failed(SignInReadProblem(failure))
        }
        let result = Self.result(body, for: operation)
        if result == .done, let sharingOnly,
           (try? JSONDecoder().decode(SignInReplies.SetThisComputerOnly.self, from: body))?.thisComputerOnly != sharingOnly {
            return .failed(.noAnswer)
        }
        return result
    }

    /// Reads a change's reply: the vault's refusal, its result, or a body
    /// this build can't read, which leaves the outcome unknown.
    static func result(_ body: Data, for operation: FedOperation) -> SignInChangeResult {
        if let refusal = SignInRefusal(reply: body) { return .refused(refusal) }
        do {
            try SignInReplies.check(body, for: operation)
            return .done
        } catch {
            return .failed(.noAnswer)
        }
    }
}

/// The client of a key no paired computer has. It sends nothing, so a page
/// opened for such a key can never reach another computer instead; every
/// read fails as unreachable and no change is offered.
struct UnpairedSignInsClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw UndispatchedCallError(ManagementCallError(message: "No paired computer has this key."))
    }

    func isOperationAvailable(_ method: String) async -> Bool { false }
}

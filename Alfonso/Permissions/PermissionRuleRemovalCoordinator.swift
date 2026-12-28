import Foundation
import Observation
import os

/// Permissions and Connections share the rule-id lock. Other connection writes use a separate lock.
/// Permissions also removes email rules through it. Rule ids are local to one provider module, so the lock is
/// held per computer, module and id.
@MainActor
@Observable
final class PermissionRuleRemovalCoordinator {
    fileprivate struct Key: Hashable {
        let computerID: String
        let module: String
        let ruleID: String
    }

    struct Receipt {
        fileprivate let key: Key
        fileprivate let generation: UUID
    }

    enum Removal {
        case unverifiable
        case changed
        case alreadyPending
        case attempt(PermissionRevokeAttempt, Receipt)
    }

    private enum Feedback {
        case checking, pending(PermissionPendingAnswer), unconfirmed

        func note(for grant: PermissionGrant, on computer: String) -> TroubleNote {
            switch self {
            case .checking: TroubleNote(String(localized: .Permissions.permRuleChecking))
            case .pending(let answer): answer.note(for: grant, on: computer)
            case .unconfirmed: TroubleNote(String(localized: .Permissions.permRuleUnconfirmed))
            }
        }
    }

    private enum Phase {
        case preflight, sending
        case outstanding(effect: String)
        case terminal(Feedback)
        case listedPending(PermissionPendingAnswer)

        var feedback: Feedback? {
            switch self {
            case .preflight, .sending, .outstanding: .checking
            case .terminal(let feedback): feedback
            case .listedPending(let answer): .pending(answer)
            }
        }

        var canReadBack: Bool {
            switch self {
            case .preflight, .sending: false
            case .outstanding, .terminal, .listedPending: true
            }
        }
    }

    private struct Pending {
        let generation: UUID
        let grant: PermissionGrant
        let computerName: String
        var phase: Phase = .preflight
        var latestRead: UUID?
        var isStandalone = false
        var isLookingUp = false

        var note: TroubleNote? { phase.feedback?.note(for: grant, on: computerName) }
    }

    private var pending: [Key: Pending] = [:]
    private let active = OSAllocatedUnfairLock(initialState: true)
    private(set) var isRetired = false

    func retire() {
        guard !isRetired else { return }
        active.withLock { $0 = false }
        isRetired = true
        pending.removeAll()
    }

    /// Whether a Plexus rule removal holds the lock, as Service Connections asks.
    func isPending(computerID: String, ruleID: String) -> Bool {
        isPending(computerID: computerID, module: "plexus", ruleID: ruleID)
    }

    func isPending(computerID: String, module: String, ruleID: String) -> Bool {
        let key = Key(computerID: computerID, module: module, ruleID: ruleID)
        if case .listedPending? = pending[key]?.phase { return false }
        return pending[key] != nil
    }

    func statusLine(for grant: PermissionGrant, computerID: String) -> TroubleNote? {
        guard !isRetired, grant.isPlexusRule, grant.grantsAccess || grant.effect == "deny" else { return nil }
        if grant.revokePending { return pendingNote(for: grant, computerID: computerID) ?? TroubleNote(PermissionRuleRemovalCopy.pending(for: grant)) }
        guard grant.isRecognizedPlexusRule else { return nil }
        let entry = pending[Key(computerID: computerID, module: grant.module, ruleID: grant.id)]
        return entry.flatMap { entry in entry.phase.feedback?.note(for: grant, on: entry.computerName) }
    }

    /// Nil if the answer to a removal said nothing about why it waits.
    func pendingAnswer(for grant: PermissionGrant, computerID: String) -> PermissionPendingAnswer? {
        let key = Key(computerID: computerID, module: grant.module, ruleID: grant.id)
        guard case .pending(let answer)? = pending[key]?.phase.feedback, !answer.isEmpty else { return nil }
        return answer
    }

    func pendingNote(for grant: PermissionGrant, computerID: String) -> TroubleNote? {
        let key = Key(computerID: computerID, module: grant.module, ruleID: grant.id)
        return pendingAnswer(for: grant, computerID: computerID)?.note(for: grant, on: pending[key]?.computerName)
    }

    /// Keeps the result visible when the provider could not list the row it belongs to. Only Plexus rules have these
    /// lines; an email removal reports through the page's revoke notice.
    func standaloneStatusLines(computerID: String, excludingRuleIDs: Set<String>) -> [TroubleNote] {
        guard !isRetired else { return [] }
        return pending.filter { $0.key.computerID == computerID && $0.value.isStandalone && $0.value.grant.isPlexusRule
            && !excludingRuleIDs.contains($0.key.ruleID) }.values
            .sorted { $0.grant.id < $1.grant.id }
            .compactMap(\.note)
    }

    /// Removes a recognized Plexus rule or an email rule. The fresh read before sending asks for email scope only for
    /// an email rule, and must list the reviewed row unchanged, once, in a complete reading of its own module.
    /// `includeLastRead` also accepts the rows Approvals read last from a module that is off.
    /// `canSign` is as in `permissionsListAll`: both reads have to ask for the same form of a row. `scope` is as in `sendPermissionRevoke`.
    func remove(_ reviewed: PermissionGrant, on computer: PermissionsComputer, includeLastRead: Bool = false, canSign: Bool = false,
                scope: PermissionRevokeScope? = nil, dispatchAllowed: (@Sendable () -> Bool)? = nil) async -> Removal {
        guard !isRetired, reviewed.isRecognizedPlexusRule || reviewed.isEmailRule,
              computer.isCurrentRuleSource else { return .unverifiable }
        guard !reviewed.revokePending else { return .alreadyPending }
        let key = Key(computerID: computer.id, module: reviewed.module, ruleID: reviewed.id)
        guard pending[key] == nil else { return .alreadyPending }
        let generation = UUID()
        pending[key] = Pending(generation: generation, grant: reviewed, computerName: computer.name)
        defer { if pending[key]?.phase.canReadBack == false { pending.removeValue(forKey: key) } }

        let mayDispatch: @Sendable () -> Bool = { [active] in
            computer.isCurrentRuleSource && (dispatchAllowed?() ?? true) && active.withLock { $0 }
        }
        guard mayDispatch() else { return .changed }
        guard await computer.client.isOperationAvailable(FedOperation.permissionsRevoke.rawValue),
              mayDispatch(), !Task.isCancelled,
              case let .inventory(_, modules, _)? = try? await readInventory(on: computer, includeEmailScope: reviewed.isEmailRule,
                                                                      includeLastRead: includeLastRead, canSign: canSign),
              let grants = Self.completeGrants(in: modules, module: reviewed.module) else { return .unverifiable }
        guard let current = grants.first(where: { $0.id == reviewed.id }) else { return .changed }
        guard !current.revokePending else { return .alreadyPending }
        guard current.id.utf8.elementsEqual(reviewed.id.utf8), current.terms == reviewed.terms,
              mayDispatch(), !Task.isCancelled else { return .changed }

        pending[key]?.phase = .sending
        let attempt = await computer.client.sendPermissionRevoke(module: reviewed.module, id: reviewed.id, scope: scope,
                                                                dispatchAllowed: mayDispatch)
        guard !isRetired else { return .unverifiable }
        if case let .failure(error) = attempt.result, error.unwrappingUndispatched is ManagementDispatchVeto { return .changed }
        switch attempt.result {
        case .success(let outcome): recordOutcome(outcome, attempt.causes, for: key)
        case .failure(let error) where SendFailureDisposition(error) == .notEnqueued:
            pending.removeValue(forKey: key)
        case .failure:
            pending[key]?.phase = attempt.effect.map { .outstanding(effect: $0) } ?? .terminal(.unconfirmed)
        }
        return .attempt(attempt, Receipt(key: key, generation: generation))
    }

    /// Applies transport evidence for this attempt only. An unknown effect can still be in flight.
    func recordSettlement(_ settlement: SettledMutation, for receipt: Receipt) {
        let key = receipt.key
        guard let entry = pending[key], entry.generation == receipt.generation else { return }
        switch settlement {
        case .refused, .notSent:
            pending.removeValue(forKey: key)
        case let .reply(body):
            let outcome = try? PermissionsReplyParser.revokeOutcome(from: body)
            if case .outstanding = entry.phase { recordOutcome(outcome, PermissionsReplyParser.revokeCauses(from: body), for: key) }
            else if case .refused = outcome { pending.removeValue(forKey: key) }
        case .indeterminate:
            if case .outstanding = entry.phase { markTerminal(.unconfirmed, for: key) }
        case .unknown: break
        }
    }

    private func recordOutcome(_ outcome: PermissionRevokeOutcome?, _ causes: Trouble.Causes?, for key: Key) {
        switch outcome {
        case .refused: pending.removeValue(forKey: key)
        case .pending(let message): markTerminal(.pending(.init(message: message, causes: causes)), for: key)
        case .revoked, .stopping, .revokedMore, .alreadyGone: markTerminal(.checking, for: key)
        case .moduleUnreachable, .unknown, nil: markTerminal(.unconfirmed, for: key)
        }
    }

    private func markTerminal(_ feedback: Feedback, for key: Key) {
        pending[key]?.phase = .terminal(feedback)
        // A read already underway did not see the inventory after settlement.
        pending[key]?.latestRead = nil
    }

    /// Permissions owns the lookup for removals it starts. Connections supplies its verdict via recordSettlement.
    func reconcileStandaloneRemoval(_ receipt: Receipt, on computer: PermissionsComputer) async {
        guard receipt.key.computerID == computer.id, pending[receipt.key]?.generation == receipt.generation else { return }
        pending[receipt.key]?.isStandalone = true
        // Right after the send, Approvals may still be waiting for the device check.
        await checkSettlement(for: receipt, on: computer, timeout: PermissionRevokeAttempt.replyAllowance)
    }

    func recheckStandaloneRemovals(on computer: PermissionsComputer) async {
        let receipts = pending.compactMap { key, entry -> Receipt? in
            guard key.computerID == computer.id, entry.isStandalone, case .outstanding = entry.phase else { return nil }
            return Receipt(key: key, generation: entry.generation)
        }
        for receipt in receipts { await checkSettlement(for: receipt, on: computer) }
    }

    /// A page reload keeps the short lookup, so a refresh never waits minutes for an old removal.
    private func checkSettlement(for receipt: Receipt, on computer: PermissionsComputer,
                                 timeout: Duration = SettledMutation.lookupTimeout) async {
        let key = receipt.key
        guard !isRetired, computer.isCurrentRuleSource, !Task.isCancelled, let entry = pending[key],
              entry.generation == receipt.generation, !entry.isLookingUp,
              case .outstanding(let effect) = entry.phase else { return }
        pending[key]?.isLookingUp = true
        let settlement = await computer.client.settledPermissionRevoke(effect: effect, timeout: timeout)
        guard pending[key]?.generation == receipt.generation else { return }
        pending[key]?.isLookingUp = false
        guard computer.isCurrentRuleSource else { return }
        recordSettlement(settlement, for: receipt)
    }

    private func checkActive() throws {
        guard !isRetired else { throw ManagementCallError(message: "Permission rule removal is retired") }
    }

    /// Reads the exact source. Only the newest eligible read can settle an attempt. A read without email scope
    /// leaves email removals alone: it is no evidence about their rows.
    func readInventory(on computer: PermissionsComputer, sinceVersion: String? = nil,
                       includeEmailScope: Bool = false, includeLastRead: Bool = false,
                       canSign: Bool = false, includeWentBack: Bool = false) async throws -> PermissionsListReply {
        try checkActive()
        let keys = pending.keys.filter {
            guard $0.computerID == computer.id, let entry = pending[$0], entry.phase.canReadBack else { return false }
            return includeEmailScope || !entry.grant.isEmailRule
        }
        let readID = UUID()
        let currentSource = !keys.isEmpty && computer.isCurrentRuleSource
        if currentSource {
            for key in keys { pending[key]?.latestRead = readID }
        }
        let since = keys.isEmpty ? sinceVersion : nil
        let reply = try await computer.client.permissionsListAll(sinceVersion: since, includeEmailScope: includeEmailScope,
                                                                  includeLastRead: includeLastRead, canSign: canSign,
                                                                  includeWentBack: includeWentBack)
        try checkActive()
        if case .unchanged = reply, since == nil {
            throw ManagementCallError(message: "unchanged without a requested permissions version")
        }
        guard !keys.isEmpty, currentSource, computer.isCurrentRuleSource, !Task.isCancelled,
              case let .inventory(_, modules, _) = reply else { return reply }
        for key in keys {
            // Each removal settles only from a complete reading of its own module.
            guard let entry = pending[key], entry.latestRead == readID,
                  let grants = Self.completeGrants(in: modules, module: key.module) else { continue }
            let isLastRead = modules.contains { $0.module == key.module && $0.lastReadAt != nil }
            if let grant = grants.first(where: { $0.id == key.ruleID }) {
                guard grant.id.utf8.elementsEqual(key.ruleID.utf8) else { continue }
                // A listed pending row doesn't say why it waits. Keep what the reply said until the row settles.
                if grant.revokePending, case .pending(let answer)? = entry.phase.feedback, !answer.isEmpty {
                    pending[key]?.phase = .listedPending(answer)
                    continue
                }
                // A still-present rule only settles the attempt once the transport will send nothing more.
                if !grant.revokePending, case .outstanding = entry.phase { continue }
                // Neither does a row that Approvals remembers from before the removal.
                if !grant.revokePending, isLastRead { continue }
            } else if modules.contains(where: { $0.module == key.module && $0.mayMissRows }) {
                // The module may still hold the row without being able to list it, so only its own answer counts.
                guard case .terminal(.checking) = entry.phase else { continue }
            }
            // Approvals drops a remembered row only once its module confirmed the removal.
            pending.removeValue(forKey: key)
        }
        return reply
    }

    static func completePlexusGrants(in modules: [PermissionModuleReading]) -> [PermissionGrant]? {
        completeGrants(in: modules, module: "plexus")
    }

    /// The module's rows when it was listed exactly once, with every row readable and every id unique. For a caller
    /// that asked for them, these can be the rows Approvals read last from a module that is off.
    static func completeGrants(in modules: [PermissionModuleReading], module: String) -> [PermissionGrant]? {
        let readings = modules.filter { $0.module == module }
        guard readings.count == 1, readings[0].isComplete, case let grants = readings[0].grants,
              grants.allSatisfy({ $0.module == module }),
              Set(grants.map(\.id)).count == grants.count else { return nil }
        return grants
    }
}

enum PermissionRuleRemovalCopy {
    static let unverifiable = String(localized: .Permissions.permRuleUnverifiable)
    static let changed = String(localized: .Permissions.permRuleChanged)

    static func title(for grant: PermissionGrant, subject: String? = nil) -> String {
        grant.effect == "deny" ? String(localized: .Permissions.permRefusalRemoveTitle) : String(localized: .Permissions.permRevokeTitle(permission: subject ?? grant.subjectLabel))
    }

    static func message(for grant: PermissionGrant, computerName: String) -> String {
        if grant.effect == "deny" {
            return String(localized: .Permissions.permRuleRefusalRemoveText(computer: computerName))
        }
        return String(localized: .Permissions.permRuleRevokeText(computer: computerName))
    }

    static func button(for grant: PermissionGrant) -> String { grant.effect == "deny" ? String(localized: .Permissions.permRemove) : String(localized: .Permissions.permRevokeAction) }

    static func pending(for grant: PermissionGrant) -> String {
        grant.effect == "deny" ? String(localized: .Permissions.permRefusalRemovalPending) : String(localized: .Permissions.permRemovalPending)
    }
}

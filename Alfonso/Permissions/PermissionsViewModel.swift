import Foundation
import Observation
import os

/// Resolves agent ids to the display names the fleet reports. Ids it cannot
/// name are simply absent from the result.
typealias PermissionsAgentNameResolver = @MainActor (Set<String>) async -> [String: String]

/// One section of grants on the page, grouped by agent or holder kind.
struct PermissionSection: Equatable, Identifiable {
    enum Holder: Hashable {
        case agent(String)
        /// A Fonso's grants that its workers may also use, listed right before
        /// the Fonso's own as "<Fonso> and its workers".
        case agentAndWorkers(String)
        case anyAlfonso
        case project(root: String, computerID: String?)
        case flows
        case modules
        case enrolled
        /// A holder kind this build can't name, such as one added later.
        case other
        case operatorHeld

    }

    let holder: Holder
    /// An agent's display name or a heading for one holder kind. Never a raw id.
    let title: String
    /// Broad grants first, then by subject.
    let grants: [PermissionGrant]

    var id: Holder { holder }
}

/// A module whose grants could not be shown, as one line at the end of the page.
struct UnreadablePermissionModule: Equatable, Identifiable {
    let module: String
    let note: TroubleNote
    var text: String { note.text }
    var id: String { module }
}

/// The permissions page: every standing grant the agents hold across the computer's
/// modules, and the way to revoke one.
///
/// Revoking never removes a row on its own. Whatever cingulate answers, the
/// page reloads, and a row leaves only when a fresh list no longer contains it.
/// A revoke whose result is uncertain is never sent again automatically: the
/// reload shows whether it landed.
@MainActor
@Observable
final class PermissionsViewModel {
    enum Availability: Equatable {
        /// Not yet checked.
        case unknown
        /// This connection may not read the inventory at all.
        case listUnavailable
        /// The inventory can be read; `canRevoke` is false on connections
        /// (simulators) that carry query operations only.
        case available(canRevoke: Bool)
    }

    nonisolated static let staleRefreshNotice = String(localized: .Permissions.secretsOld)
    nonisolated static let unconfirmedRevokeNotice = String(localized: .Permissions.permRevokeUnconfirmedNoComputer)
    nonisolated static let stoppingNotice = String(localized: .Permissions.permRevokeStoppingNoComputer)
    nonisolated static let serviceUnavailableNotice = String(localized: .Permissions.permServiceUnreachableNoComputer)
    nonisolated static let notSentNotice = String(localized: .Permissions.permRevokeNotSentTheComputer)
    /// Approvals answers a declined or failed device check with the same code, and nothing was removed.
    nonisolated static let deviceCheckIncompleteNotice = String(localized: .Permissions.permRemoveNotVerified)

    private(set) var availability: Availability = .unknown
    /// The last inventory read, or nil before the first one succeeds.
    private(set) var modules: [PermissionModuleReading]?
    private(set) var version: String?
    private(set) var checkedAt: Date?
    /// True when the latest refresh failed while an older list is on screen.
    private(set) var isShowingStaleList = false
    /// Why the first read failed, when no list has ever loaded.
    private(set) var loadFailure: String?
    /// The computer's own reasons for ``loadFailure``.
    private(set) var loadCauses: Trouble.Causes?
    private(set) var isLoading = false
    /// Grants whose revoke has been sent and whose follow-up reload has not
    /// finished yet.
    private(set) var revoking: Set<PermissionGrantKey> = []
    private struct RevokeNotice {
        let note: TroubleNote
        let isRule: Bool
        let pending: PermissionGrantKey?
        var sawPendingRow = false
    }
    private var latestRevokeNotice: RevokeNotice?
    private(set) var agentNames: [String: String] = [:]

    enum WentBackEnd: Equatable { case offered, underWay, failed }
    private var latestWentBack: PermissionsWentBack?
    /// The newest note that this phone has ended. A list read before that may still bring it.
    private var endedWentBack: Int64 = -1
    /// Set while the permissions are from an older day and nobody has dismissed that yet.
    var wentBack: PermissionsWentBack? { latestWentBack.flatMap { $0.noticedAtMs > endedWentBack ? $0 : nil } }
    /// Nil on a connection that can't end the note.
    private(set) var wentBackEnd: WentBackEnd?

    private var hasRead = false
    /// Whether the rows are from the computer itself, by the latest read, and not from an earlier time.
    var isLive: Bool { hasRead && !isShowingStaleList }

    /// The computer can prepare what this phone signs for "Confirm…" and "Allow again…". Without that its rows stay as they are.
    private(set) var offersSigning = false

    let client: any ManagementClient
    /// Whether this build has a key that asks the person and that a computer can know.
    private let canSign: Bool
    private let computerName: String?
    private let includeComputerName: Bool
    private let resolveAgentNames: PermissionsAgentNameResolver
    private let computerID: String?
    private let cache: PermissionsCache?
    private let ruleRemoval: PermissionRuleRemovalCoordinator
    let currentDate: () -> Date
    private var completeRuleInventory: [String: PermissionGrant]?
    @ObservationIgnored private var loadInFlight: Task<Void, Never>?
    @ObservationIgnored private var finishedReads = 0
    /// What a signature is about, while it's on its way out.
    @ObservationIgnored private var signingReview: (still: ([PermissionModuleReading]) -> Bool, fence: OSAllocatedUnfairLock<Bool>)?
    @ObservationIgnored private var removalReviews: [PermissionGrantKey: (PermissionGrant, OSAllocatedUnfairLock<Bool>)] = [:]

    init(client: any ManagementClient, computerName: String? = nil, includeComputerName: Bool = false,
         computerID: String? = nil, cache: PermissionsCache? = nil, canSign: Bool = false, now: @escaping () -> Date = Date.init,
         ruleRemoval: PermissionRuleRemovalCoordinator = PermissionRuleRemovalCoordinator(),
         resolveAgentNames: @escaping PermissionsAgentNameResolver) {
        self.client = client
        self.canSign = canSign
        self.computerName = computerName
        self.includeComputerName = includeComputerName
        self.resolveAgentNames = resolveAgentNames
        self.computerID = computerID
        self.cache = cache
        self.ruleRemoval = ruleRemoval
        currentDate = now
    }

    private var presentedComputerName: String? { includeComputerName ? computerName : nil }

    var canRevoke: Bool { !ruleRemoval.isRetired && availability == .available(canRevoke: true) && checkedAt != nil && !isShowingStaleList }

    var revokeNotice: TroubleNote? { revokeNotices.first }

    var revokeNotices: [TroubleNote] {
        var notices: [TroubleNote] = []
        if let latestRevokeNotice, !latestRevokeNotice.isRule || !ruleRemoval.isRetired {
            notices.append(latestRevokeNotice.note)
        }
        if let ruleSource {
            let visibleRuleIDs = Set((modules ?? []).flatMap(\.grants).filter(\.isRecognizedPlexusRule).map(\.id))
            notices.append(contentsOf: ruleRemoval.standaloneStatusLines(computerID: ruleSource.id,
                                                                         excludingRuleIDs: visibleRuleIDs))
        }
        return notices
    }

    func restore() async {
        guard !ruleRemoval.isRetired, modules == nil, let computerID,
              let saved = await cache?.read(computerID: computerID), !ruleRemoval.isRetired, modules == nil else { return }
        checkedAt = saved.checkedAt
        version = saved.requiresFullRead == true ? nil : saved.version
        agentNames = saved.agentNames
        latestWentBack = saved.wentBack
        adoptModules(saved.modules)
    }

    private func adoptModules(_ modules: [PermissionModuleReading]) {
        self.modules = modules
        completeRuleInventory = PermissionRuleRemovalCoordinator.completePlexusGrants(in: modules).map {
            Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0) })
        }
    }

    /// Reads the inventory again. Loads are serialized: a reload requested
    /// while one is running waits for it and then reads afresh, so a reload
    /// that follows a revoke never settles for a list read before the revoke.
    func reload() async { await reload(recheckRuleEffects: true) }

    /// Reads the inventory again, and says whether that worked.
    func readAgain() async -> Bool {
        let before = finishedReads
        await reload(recheckRuleEffects: false)
        return finishedReads > before && !isShowingStaleList
    }

    /// The result turns false for good as soon as a list no longer says what was signed. The transport asks it right before it
    /// writes.
    func watchSigning(_ still: @escaping ([PermissionModuleReading]) -> Bool) -> @Sendable () -> Bool {
        let fence = OSAllocatedUnfairLock(initialState: true)
        signingReview = (still, fence)
        invalidateChangedRemovalReviews()
        return { fence.withLock { $0 } }
    }

    func endSigningWatch() { signingReview = nil }

    private func reload(recheckRuleEffects: Bool) async {
        guard !ruleRemoval.isRetired else { return }
        let previous = loadInFlight
        let task = Task { [weak self] in
            await previous?.value
            await self?.performLoad(recheckRuleEffects: recheckRuleEffects)
        }
        loadInFlight = task
        await task.value
    }

    private func performLoad(recheckRuleEffects: Bool) async {
        guard !ruleRemoval.isRetired else { return }
        isLoading = true
        defer { isLoading = false }
        defer { invalidateChangedRemovalReviews() }

        let listAvailable = await client.isOperationAvailable(FedOperation.permissionsListAll.rawValue)
        guard !ruleRemoval.isRetired else { return }
        guard listAvailable else {
            availability = .listUnavailable
            isShowingStaleList = modules != nil
            return
        }
        let revokeAvailable = await client.isOperationAvailable(FedOperation.permissionsRevoke.rawValue)
        guard !ruleRemoval.isRetired else { return }
        let endAvailable = await client.isOperationAvailable(FedOperation.permissionsWentBackSeen.rawValue)
        guard !ruleRemoval.isRetired else { return }
        if endAvailable != (wentBackEnd != nil) { wentBackEnd = endAvailable ? .offered : nil }
        let signingAvailable = canSign ? await client.isOperationAvailable(FedOperation.permissionsPrepare.rawValue) : false
        guard !ruleRemoval.isRetired else { return }
        if offersSigning != signingAvailable { offersSigning = signingAvailable }

        // The version is only sent while the list it describes is held: an
        // `unchanged` answer is meaningless without something to keep.
        let incompletePlexus = modules?.contains { $0.module == "plexus" && $0.unreadableRows > 0 } == true
        // A queued removal can finish without changing the rule. Its version
        // then matches the pre-revoke list. Read the actual rows until we have
        // seen the pending mark or learned that the request is no longer pending.
        let pending = latestRevokeNotice?.pending
        let needsProof = pending != nil && latestRevokeNotice?.sawPendingRow != true
        let since = incompletePlexus || needsProof ? nil : version
        do {
            let reply: PermissionsListReply
            if let ruleSource {
                if recheckRuleEffects { await ruleRemoval.recheckStandaloneRemovals(on: ruleSource) }
                reply = try await ruleRemoval.readInventory(on: ruleSource, sinceVersion: since, includeEmailScope: true,
                                                              includeLastRead: true, canSign: canSign, includeWentBack: true)
            } else {
                reply = try await client.permissionsListAll(sinceVersion: since, includeEmailScope: true, includeLastRead: true,
                                                            canSign: canSign, includeWentBack: true)
            }
            guard !ruleRemoval.isRetired else { return }
            switch reply {
            case let .unchanged(version):
                // Only possible when a list is held, since the version is sent
                // only then; a producer answering it anyway has given us
                // nothing to show.
                guard since != nil, modules != nil else {
                    throw ManagementCallError(message: "unchanged without a held list")
                }
                self.version = version
            case let .inventory(version, modules, wentBack):
                self.version = version
                if latestWentBack != wentBack { latestWentBack = wentBack }
                adoptModules(modules)
                if let pending, latestRevokeNotice?.pending == pending {
                    reconcilePendingNotice(pending, in: modules)
                }
            }
            checkedAt = currentDate()
            availability = .available(canRevoke: revokeAvailable)
            isShowingStaleList = false
            finishedReads += 1
            if !hasRead { hasRead = true }
            loadFailure = nil
            loadCauses = nil
        } catch {
            guard !ruleRemoval.isRetired else { return }
            if modules != nil {
                isShowingStaleList = true
            } else {
                loadFailure = Self.loadFailureText(for: error)
                loadCauses = Trouble.Causes(refusal: error)
            }
            return
        }
        invalidateChangedRemovalReviews()
        await save()
        await resolveMissingNames()
    }

    private func resolveMissingNames() async {
        guard !ruleRemoval.isRetired else { return }
        let named = Set((modules ?? []).flatMap(\.grants).compactMap(\.owningAgentID))
        let missing = named.subtracting(agentNames.keys)
        guard !missing.isEmpty else { return }
        let resolved = await resolveAgentNames(missing)
        guard !ruleRemoval.isRetired else { return }
        for (agentID, name) in resolved where !name.isEmpty {
            agentNames[agentID] = name
        }
        if !resolved.isEmpty { await save() }
    }

    private func save() async {
        guard let cache, let computerID, let version, let modules, let checkedAt else { return }
        await cache.write(SavedPermissionsInventory(version: version, modules: modules, checkedAt: checkedAt,
            agentNames: agentNames, wentBack: wentBack), computerID: computerID)
    }

    /// Ends the note on every device. After a failure the note stays, and the next list says whether it was ended after all.
    func dismissWentBack() async {
        guard let note = wentBack, let end = wentBackEnd, end != .underWay else { return }
        wentBackEnd = .underWay
        do {
            try await client.permissionsWentBackSeen(note)
            endedWentBack = max(endedWentBack, note.noticedAtMs)
            wentBackEnd = .offered
            await save()
        } catch {
            wentBackEnd = .failed
        }
        await reload()
    }

    /// Revokes one grant, then reloads. The row stays on screen, marked as
    /// revoking, until a reload no longer lists it. `reach` is for a permission that counts on several computers. Whatever the answer, only
    /// a later list says what became of it on the others.
    func revoke(_ grant: PermissionGrant, reach: PermissionRevokeScope.Reach? = nil) async {
        guard !grant.keptRemoval.isKept else { return }
        let scope = reach.flatMap { PermissionRevokeScope($0, of: grant) }
        guard scope != nil || reach == nil else { return }
        if grant.isPlexusRule {
            await removeRule(grant, scope)
            return
        }
        guard canRevoke, !revoking.contains(grant.key) else { return }
        if grant.isEmailRule {
            await removeEmailRule(grant, scope)
            return
        }
        guard canRevokeGrant(grant) else {
            if scope != nil { setRevokeNotice(PermissionRevokeWords.changed) }
            return
        }
        let fence = OSAllocatedUnfairLock(initialState: true)
        removalReviews[grant.key] = (grant, fence)
        revoking.insert(grant.key)
        latestRevokeNotice = nil
        defer { revoking.remove(grant.key) }

        var causes: Trouble.Causes?
        do {
            let attempt = await client.sendPermissionRevoke(module: grant.module, id: grant.id, scope: scope,
                dispatchAllowed: { fence.withLock { $0 } })
            causes = attempt.causes
            let outcome = try attempt.result.get()
            setRevokeNotice(note(for: outcome, attempt.causes, module: grant.module), pending: outcome.isPending ? grant.key : nil)
        } catch where scope != nil && error.unwrappingUndispatched is ManagementDispatchVeto {
            setRevokeNotice(PermissionRevokeWords.changed)
        } catch {
            setRevokeNotice(note(failed: error, causes))
        }
        removalReviews.removeValue(forKey: grant.key)
        // After a revoke, reload once whatever the outcome, and never send the
        // revoke again: a lost or unclear reply may mean the revoke already
        // happened, so only a fresh read can settle it.
        await reload()
    }

    private var ruleSource: PermissionsComputer? {
        guard let id = computerID ?? client.computerID else { return nil }
        return PermissionsComputer(id: id, name: computerName ?? "the computer", client: client)
    }

    func isRuleRemovalPending(_ grant: PermissionGrant) -> Bool {
        guard let ruleSource else { return false }
        return ruleRemoval.isPending(computerID: ruleSource.id, module: grant.module, ruleID: grant.id)
    }

    func ruleRemovalStatusLine(for grant: PermissionGrant) -> TroubleNote? {
        guard let ruleSource else { return nil }
        return ruleRemoval.statusLine(for: grant, computerID: ruleSource.id)
    }

    private var removableRuleInventory: [String: PermissionGrant]? {
        !ruleRemoval.isRetired && canRevoke && ruleSource != nil ? completeRuleInventory : nil
    }

    func canRemoveRule(_ grant: PermissionGrant) -> Bool {
        grant.isRecognizedPlexusRule && !grant.revokePending && !isRuleRemovalPending(grant)
            && !grant.isSharedRefusal && removableRuleInventory?[grant.id]?.terms == grant.terms
    }

    func canRevokeGrant(_ reviewed: PermissionGrant) -> Bool {
        guard canRevoke, !reviewed.keptRemoval.isKept, !reviewed.revokePending, !reviewed.isSharedRefusal, let modules else { return false }
        let matches = modules.lazy.filter { $0.module.utf8.elementsEqual(reviewed.module.utf8) }
            .flatMap(\.grants).filter { $0.id.utf8.elementsEqual(reviewed.id.utf8) }
        return Array(matches.map(\.terms)) == [reviewed.terms]
    }

    private func invalidateChangedRemovalReviews() {
        if let signingReview, isShowingStaleList || !signingReview.still(modules ?? []) { signingReview.fence.withLock { $0 = false } }
        guard !removalReviews.isEmpty else { return }
        let grants = removableRuleInventory
        for (reviewed, fence) in removalReviews.values {
            let unchanged: Bool
            if reviewed.isPlexusRule {
                unchanged = grants?[reviewed.id]?.terms == reviewed.terms
            } else if reviewed.isEmailRule {
                unchanged = isCurrentEmailRule(reviewed)
            } else {
                unchanged = canRevokeGrant(reviewed)
            }
            // Once closed, the fence stays closed even if a later list shows the reviewed row again.
            if !unchanged { fence.withLock { $0 = false } }
        }
    }

    /// The page's current list still shows the reviewed email row: once, unchanged in every term, not pending, in a
    /// complete reading of its module from a fresh list of the same computer.
    private func isCurrentEmailRule(_ reviewed: PermissionGrant) -> Bool {
        guard !ruleRemoval.isRetired, canRevoke, ruleSource?.isCurrentRuleSource == true, let modules,
              let rows = PermissionRuleRemovalCoordinator.completeGrants(in: modules, module: reviewed.module)
        else { return false }
        let matches = rows.filter { $0.id.utf8.elementsEqual(reviewed.id.utf8) }
        return matches.map(\.terms) == [reviewed.terms] && !reviewed.revokePending
    }

    private func removeRule(_ grant: PermissionGrant, _ scope: PermissionRevokeScope?) async {
        guard !ruleRemoval.isRetired, !grant.revokePending, !isRuleRemovalPending(grant) else { return }
        guard let ruleSource, let current = removableRuleInventory, grant.isRecognizedPlexusRule else {
            setRevokeNotice(PermissionRuleRemovalCopy.unverifiable, isRule: true)
            return
        }
        guard current[grant.id]?.terms == grant.terms else {
            setRevokeNotice(scope == nil ? PermissionRuleRemovalCopy.changed : PermissionRevokeWords.changed, isRule: true)
            return
        }
        // The list can refresh again while the transport waits to write the frame.
        let fence = OSAllocatedUnfairLock(initialState: true)
        removalReviews[grant.key] = (grant, fence)
        latestRevokeNotice = nil
        let removal = await ruleRemoval.remove(grant, on: ruleSource, includeLastRead: true, canSign: canSign, scope: scope,
                                               dispatchAllowed: { fence.withLock { $0 } })
        removalReviews.removeValue(forKey: grant.key)
        guard !ruleRemoval.isRetired else { return }
        switch removal {
        case .unverifiable:
            setRevokeNotice(PermissionRuleRemovalCopy.unverifiable, isRule: true)
        case .changed:
            setRevokeNotice(scope == nil ? PermissionRuleRemovalCopy.changed : PermissionRevokeWords.changed, isRule: true)
        case .alreadyPending:
            await reload(recheckRuleEffects: false)
        case let .attempt(attempt, receipt):
            switch attempt.result {
            case .success(.refused(let code)):
                setRevokeNotice(note(for: .refused(code: code), attempt.causes), isRule: true)
            case let .failure(error) where SendFailureDisposition(error) == .notEnqueued:
                setRevokeNotice(note(failed: error, attempt.causes), isRule: true)
            default: break
            }
            await ruleRemoval.reconcileStandaloneRemoval(receipt, on: ruleSource)
            await reload(recheckRuleEffects: false)
        }
    }

    /// Removes one email rule through the shared coordinator. It reads the computer again with email scope before
    /// sending. When the answer is lost on the way back it keeps the request's effect id, so the transport's record of
    /// the outcome can be looked up instead of sending the revoke again. Outcomes use the same notices as other grants.
    private func removeEmailRule(_ grant: PermissionGrant, _ scope: PermissionRevokeScope?) async {
        // The confirmation may have stayed open through a refresh. Don't
        // remove a different sender's rule or a newly pending removal.
        let current = (modules ?? []).flatMap(\.grants).filter { $0.key == grant.key }
        guard current.map(\.terms) == [grant.terms], current.first?.id.utf8.elementsEqual(grant.id.utf8) == true,
              !grant.revokePending, let ruleSource, ruleSource.isCurrentRuleSource else {
            setRevokeNotice(scope == nil ? PermissionRuleRemovalCopy.changed : PermissionRevokeWords.changed)
            return
        }
        // Armed before the first suspension: a refresh that shows any difference closes it for good.
        let fence = OSAllocatedUnfairLock(initialState: true)
        removalReviews[grant.key] = (grant, fence)
        revoking.insert(grant.key)
        latestRevokeNotice = nil
        defer { revoking.remove(grant.key) }
        let removal = await ruleRemoval.remove(grant, on: ruleSource, includeLastRead: true, canSign: canSign, scope: scope,
                                               dispatchAllowed: { fence.withLock { $0 } })
        removalReviews.removeValue(forKey: grant.key)
        guard !ruleRemoval.isRetired else { return }
        switch removal {
        case .unverifiable:
            setRevokeNotice(PermissionRuleRemovalCopy.unverifiable)
        case .changed:
            setRevokeNotice(scope == nil ? PermissionRuleRemovalCopy.changed : PermissionRevokeWords.changed)
        case .alreadyPending:
            // An earlier attempt may still apply: look up its recorded outcome again instead of sending a second revoke.
            await reload(recheckRuleEffects: true)
        case let .attempt(attempt, receipt):
            switch attempt.result {
            case let .success(outcome):
                setRevokeNotice(note(for: outcome, attempt.causes, module: grant.module),
                                pending: outcome.isPending ? grant.key : nil)
            case let .failure(error):
                setRevokeNotice(note(failed: error, attempt.causes))
            }
            await ruleRemoval.reconcileStandaloneRemoval(receipt, on: ruleSource)
            if case .failure = attempt.result, let note = ruleRemoval.pendingNote(for: grant, computerID: ruleSource.id) {
                setRevokeNotice(note, pending: grant.key)
            }
            await reload(recheckRuleEffects: false)
        }
    }

    private func note(for outcome: PermissionRevokeOutcome, _ causes: Trouble.Causes?, module: String? = nil) -> TroubleNote? {
        PermissionNotes.removal(outcome, causes, module: module, named: presentedComputerName, on: computerName)
    }

    private func note(failed error: any Error, _ causes: Trouble.Causes?) -> TroubleNote {
        PermissionNotes.removal(failed: error, causes, named: presentedComputerName, on: computerName)
    }

    private func setRevokeNotice(_ note: TroubleNote?, isRule: Bool = false, pending: PermissionGrantKey? = nil) {
        latestRevokeNotice = note.map { RevokeNotice(note: $0, isRule: isRule, pending: pending) }
    }

    private func setRevokeNotice(_ text: String, isRule: Bool = false) { setRevokeNotice(TroubleNote(text), isRule: isRule) }

    private func reconcilePendingNotice(_ key: PermissionGrantKey, in modules: [PermissionModuleReading]) {
        let provider = modules.filter { $0.module == key.module }
        guard provider.count == 1, provider[0].isComplete else { return }
        if provider[0].grants.contains(where: { $0.id.utf8.elementsEqual(key.id.utf8) && $0.revokePending }) {
            latestRevokeNotice?.sawPendingRow = true
        } else if provider[0].lastReadAt == nil, !provider[0].mayMissRows {
            // A list read before the module went off, or one that may miss the row, can't show that the removal took effect.
            latestRevokeNotice = nil
        }
    }

    // MARK: Presentation

    /// A grant with an owning agent goes under that agent, agents by name; one
    /// the agent shares with its workers goes in a section of its own right
    /// before the agent's.
    /// Any Alfonso follows individual agents, then projects and the remaining holders.
    /// Only an operator holder is shown as held by the reader.
    var sections: [PermissionSection] {
        let grants = (modules ?? []).flatMap(\.grants)
        var byHolder: [PermissionSection.Holder: [PermissionGrant]] = [:]
        for grant in grants {
            byHolder[Self.holder(of: grant, computerID: computerID), default: []].append(grant)
        }
        let sections = byHolder.map { holder, grants in
            PermissionSection(holder: holder, title: title(for: holder, grants: grants), grants: Self.ordered(grants))
        }
        return sections.sorted { lhs, rhs in
            Self.sortKey(lhs, names: agentNames) < Self.sortKey(rhs, names: agentNames)
        }
    }

    /// One line per module that could not be read, in module order.
    var unreadableModules: [UnreadablePermissionModule] {
        (modules ?? []).compactMap { reading in
            switch reading.state {
            case let .unreadable(reason):
                let text = Self.text(for: reason, module: reading.module, computerName: presentedComputerName)
                return UnreadablePermissionModule(module: reading.module, note: PermissionNotes.note(
                    text, reading.causes, after: PermissionNotes.lead(presentedComputerName), on: computerName))
            case .listed where !reading.isComplete, .lastRead where !reading.isComplete:
                let name = ModuleNames.name(for: reading.module)
                // A saved list with no usable version omits sensitive rows by
                // design. Only a fresh read can tell us what failed to decode.
                if version == nil {
                    return UnreadablePermissionModule(module: reading.module,
                        note: TroubleNote(String(localized: .Permissions.permSavedIncomplete(module: name, computer: presentedComputerName))))
                }
                return UnreadablePermissionModule(
                    module: reading.module,
                    note: TroubleNote(String(localized: .Permissions.permRowsUnread(module: name, computer: presentedComputerName))))
            case .listed, .lastRead:
                guard reading.mayMissRows else { return nil }
                let text = String(localized: .Permissions.permModuleIncomplete(module: ModuleNames.name(for: reading.module), computer: presentedComputerName))
                // The reason of a module that is off stands beside its last read rows.
                let causes = reading.lastReadAt == nil ? reading.causes : nil
                return UnreadablePermissionModule(module: reading.module, note: PermissionNotes.note(
                    text, causes, after: text + " ", on: computerName))
            }
        }
    }

    /// When the rows of `module` were read, for a module that is off now.
    func lastReadAt(_ module: String) -> Date? {
        modules?.first { $0.module == module }?.lastReadAt
    }

    /// One note per module that is off and whose last read rows are shown,
    /// for all of them or for those in `shown`.
    func lastReadNotes(for shown: Set<String>? = nil) -> [TroubleNote] {
        (modules ?? []).compactMap { reading in
            guard let date = reading.lastReadAt, shown?.contains(reading.module) ?? true else { return nil }
            let hadNone = reading.grants.isEmpty && reading.isComplete
            let off = String(localized: .Permissions.permModuleOff(module: ModuleNames.name(for: reading.module), computer: presentedComputerName))
            let text = [off, PermissionsPresentation.lastRead(date, hadNone: hadNone, now: currentDate()),
                        canRevoke && !hadNone ? String(localized: .Permissions.permOffRevoke) : nil].compactMap(\.self).joined(separator: " ")
            // What the rows are and what a removal does now stays true beside any reason.
            return PermissionNotes.note(text, reading.causes, after: text + " ", on: computerName)
        }
    }

    /// The line shown when there is no grant to list. It names the modules
    /// read in full rather than saying the computer holds none: the reply has
    /// one entry per module that serves the list, so a module that doesn't
    /// serve it yet, such as one holding browser approvals, isn't covered.
    /// Nil while grants are listed, and when no module was read in full,
    /// since each module that couldn't be read has its own line saying why.
    var emptyLine: String? {
        guard let modules, sections.isEmpty else { return nil }
        guard !modules.isEmpty else { return String(localized: .Permissions.permNoLists(computer: computerName)) }
        let readInFull = modules.compactMap { reading -> String? in
            if case .listed(_, 0) = reading.state, !reading.mayMissRows { return ModuleNames.name(for: reading.module) }
            return nil
        }
        guard !readInFull.isEmpty else { return nil }
        return String(localized: .Permissions.permNoneStanding(modules: Self.phrase(readInFull, joinedBy: "or"), computer: presentedComputerName))
    }

    /// A last line under the listed grants naming the modules they were read
    /// from, so the list doesn't read as everything the computer holds.
    var coverageLine: String? {
        guard let modules, modules.contains(where: { $0.grants.contains { !$0.keptRemoval.isKept } }) else { return nil }
        let answered = modules.compactMap { reading -> String? in
            if case let .listed(rows, _) = reading.state,
               rows.isEmpty || rows.contains(where: { !$0.keptRemoval.isKept }) {
                return ModuleNames.name(for: reading.module)
            }
            return nil
        }
        guard !answered.isEmpty else { return nil }
        return String(localized: .Permissions.permCheckedModules(computer: presentedComputerName, modules: answered.joined(separator: ", ")))
    }

    /// Names in a sentence: "a", "a or b", "a, b or c".
    nonisolated static func phrase(_ names: [String], joinedBy word: String) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " \(word) " + last
    }

    /// The section a grant belongs in.
    nonisolated static func holder(of grant: PermissionGrant, computerID: String? = nil) -> PermissionSection.Holder {
        if grant.isAnyAlfonsoRule || (grant.isSharedRefusal && grant.holderKind == "every_agent") { return .anyAlfonso }
        if let agentID = grant.owningAgentID {
            return grant.isForFonsoAndWorkers ? .agentAndWorkers(agentID) : .agent(agentID)
        }
        switch grant.holderKind {
        case "operator": return .operatorHeld
        case "project":
            guard let root = grant.holderProjectRoot, ComputerPath(root).isAbsolute else { return .other }
            return .project(root: root, computerID: computerID)
        case "flow": return .flows
        case "module" where grant.programHolderID != nil: return .modules
        case "installed_module" where grant.programHolderID != nil: return .modules
        case "enrolled" where grant.programHolderID != nil: return .enrolled
        default: return .other
        }
    }

    /// The name the revoke confirmation uses for whoever will have to ask again.
    func holderPhrase(for grant: PermissionGrant) -> String { askingHolder(for: grant).title }

    func askingHolder(for grant: PermissionGrant) -> PermissionAskingHolder {
        switch Self.holder(of: grant) {
        case let .agent(agentID): return agentNames[agentID].map(PermissionAskingHolder.named) ?? .fonso
        case let .agentAndWorkers(agentID): return .withWorkers(agentNames[agentID])
        case .anyAlfonso: return .anyFonso
        case .flows: return .flow
        case .modules: return grant.installedModuleName.map(PermissionAskingHolder.installedModule) ?? .named(grant.programHolderTitle ?? "")
        case .enrolled: return .named(grant.holderLabel ?? grant.holderName ?? "")
        case .other where grant.holderKind == "federated": return grant.holderLabel.map(PermissionAskingHolder.named) ?? .unknown
        case .project, .other: return .unknown
        case .operatorHeld: return .you
        }
    }

    private func title(for holder: PermissionSection.Holder, grants: [PermissionGrant]) -> String {
        if let agentID = holder.fonsoID, let name = agentNames[agentID] { return holder.fonsoTitle(name) }
        if case .project = holder, let label = grants.compactMap(\.holderLabel).min() {
            return String(localized: .Permissions.permEveryoneIn(project: label))
        }
        return holder.listTitle
    }

    static func sortKey(
        _ section: PermissionSection, names: [String: String]
    ) -> (Int, String, String, String) {
        // A Fonso's shared entry sorts right before its own: same name and id,
        // "0" before "1" in the last place.
        switch section.holder {
        case let .agent(agentID), let .agentAndWorkers(agentID):
            let pair = section.holder == .agent(agentID) ? "1" : "0"
            // Named agents first, alphabetically; unnamed ones after them, in a
            // stable order that is never shown.
            if let name = names[agentID] { return (0, name.lowercased(), agentID, pair) }
            return (1, "", agentID, pair)
        case .anyAlfonso: return (2, "", "", "")
        case let .project(root, computerID):
            return (3, section.title.localizedLowercase, root, computerID ?? "")
        case .flows:
            return (4, "", "", "")
        case .other:
            return (7, "", "", "")
        case .modules:
            return (5, "", "", "")
        case .enrolled:
            return (6, "", "", "")
        case .operatorHeld:
            return (8, "", "", "")
        }
    }

    nonisolated static func ordered(_ grants: [PermissionGrant]) -> [PermissionGrant] {
        grants.sorted { lhs, rhs in
            if lhs.isBroad != rhs.isBroad { return lhs.isBroad }
            let left = lhs.subjectLabel.localizedLowercase
            let right = rhs.subjectLabel.localizedLowercase
            if left != right { return left < right }
            if lhs.module != rhs.module { return lhs.module < rhs.module }
            return lhs.id < rhs.id
        }
    }

    // MARK: Messages shown on the page

    nonisolated static func text(for reason: PermissionModuleReading.Unreadable, module: String,
                                 computerName: String? = nil) -> String {
        let name = ModuleNames.name(for: module)
        return switch reason {
        case .unreachable: String(localized: .Permissions.permModuleUnreachable(module: name, computer: computerName))
        case .unsupported: String(localized: .Permissions.permModuleUnsupported(module: name, computer: computerName))
        case .unreadableReply: String(localized: .Permissions.permModuleUnread(module: name, computer: computerName))
        }
    }

    /// `module` is the grant's module, named when the revoke is pending: a
    /// module that is off may not be listed at all, and then this line is the
    /// only thing on the page that says the revoke was saved.
    nonisolated static func notice(for outcome: PermissionRevokeOutcome, module: String? = nil,
                                   computerName: String? = nil) -> String? {
        switch outcome {
        case .revoked, .alreadyGone:
            // The reload removes the row; that is the confirmation.
            return nil
        case .stopping:
            return String(localized: .Permissions.permRevokeStopping(computer: computerName))
        case .revokedMore(let message): return message
        case .pending(let message):
            if let message { return message }
            return [String(localized: .Permissions.permRevokePendingOn(computer: computerName)),
                    String(localized: .Permissions.permRevokePendingWhen(module: module.map(ModuleNames.name(for:))))].joined(separator: " ")
        case .moduleUnreachable, .unknown:
            return String(localized: .Permissions.permRevokeUnconfirmed(computer: computerName))
        case .refused(code: "operator_confirmation_declined"?):
            return deviceCheckIncompleteNotice
        case let .refused(code):
            return refused(code, on: computerName)
        }
    }

    nonisolated static func notice(forRevokeError error: Error, computerName: String? = nil,
                                   includeComputerName: Bool = false) -> String {
        let presentedName = includeComputerName ? computerName : nil
        if let code = error.managementCode {
            // A coded error frame means cingulate refused the whole request.
            // With `permissions_unavailable` it called no provider, so trying
            // again is safe.
            if code == "permissions_unavailable" {
                return String(localized: .Permissions.permServiceUnreachable(computer: presentedName))
            }
            return refused(code, on: presentedName)
        }
        switch SendFailureDisposition(error) {
        case .notEnqueued:
            return String(localized: .Permissions.permRevokeNotSent(computer: computerName))
        case .unknown:
            return notice(for: .unknown(nil), computerName: presentedName) ?? unconfirmedRevokeNotice
        }
    }

    private nonisolated static func refused(_ code: String?, on computerName: String?) -> String {
        switch code {
        case "not_a_provider":
            return String(localized: .Permissions.permRevokeFailedNotProvider(computer: computerName))
        case "permissions_operator_required":
            return String(localized: .Permissions.permRevokeFailedNotAllowed(computer: computerName))
        default:
            return String(localized: .Permissions.permRevokeFailedRefused(computer: computerName))
        }
    }

    nonisolated static func loadFailureText(for error: Error) -> String {
        switch error.managementCode {
        case "permissions_operator_required":
            return String(localized: .Permissions.permViewNotAllowedNoComputer)
        case "permissions_unavailable":
            return String(localized: .Permissions.permServiceUnreachablePullNoComputer)
        default:
            return String(localized: .Permissions.permLoadFailed)
        }
    }

    /// "granted 3d ago · expires in 20m" style details for one row.
    nonisolated static func timing(for grant: PermissionGrant, now: Date) -> (granted: String, expiry: String) {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let age = nowMs - grant.grantedAtMs
        let granted = grant.grantedAtBound == "at_or_before"
            ? String(localized: .Permissions.permGrantedBefore(date: grantDate(grant.grantedAtMs, now: now)))
            : age < 60_000 ? String(localized: .Permissions.permGrantedNow) : String(localized: .Permissions.permGrantedAgo(time: compactDuration(age)))
        let left = grant.expiresAtMs.map { $0 - nowMs }
        if let left, left <= 0 { return (granted, String(localized: .Permissions.permExpiryOver)) }
        let time = left.map(compactDuration)
        // The holder names who the permission belongs to, not what ends: for one program run it's the Fonso
        // that started it.
        let expiry: String = switch (grant.endsWithHolder == true, time) {
        case let (true, time?) where grant.isThroughWorker: String(localized: .Permissions.permUntilWorkerOr(time: time))
        case let (true, time?): String(localized: .Permissions.permByItselfOr(time: time))
        case (true, nil): grant.isThroughWorker ? String(localized: .Permissions.permUntilWorker) : String(localized: .Permissions.permByItself)
        case let (false, time?): String(localized: .Permissions.permExpiresIn(time: time))
        case (false, nil): grant.isHeldByFlow ? String(localized: .Permissions.permExpiryFlow) : String(localized: .Permissions.permExpiryNone)
        }
        return (granted, expiry)
    }

    /// A bounded grant time names a day, adding the year only outside the current year.
    nonisolated static func grantDate(_ epochMs: Int64, now: Date,
                                     calendar: Calendar = .current, locale: Locale = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(epochMs) / 1_000)
        var format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .day().month(.abbreviated)
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { format = format.year() }
        return date.formatted(format)
    }

    /// The largest whole unit of a span, as "45s", "20m", "3h" or "3d".
    nonisolated static func compactDuration(_ milliseconds: Int64) -> String {
        let seconds = max(0, milliseconds / 1000)
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86_400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86_400)d"
    }
}

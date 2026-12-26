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
    let text: String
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

    nonisolated static let staleRefreshNotice = "Couldn't refresh. Showing the last list."
    nonisolated static let unconfirmedRevokeNotice = "Couldn't confirm the revoke. Checking again."
    nonisolated static let stoppingNotice = "Revoked. Stopping work that was using it."
    nonisolated static let serviceUnavailableNotice = "Couldn't reach the permissions service. Try again."
    nonisolated static let notSentNotice = "Couldn't reach the computer, so nothing was revoked. Try again."
    /// Approvals answers a declined or failed device check with the same code, and nothing was removed.
    nonisolated static let deviceCheckIncompleteNotice = "Not removed. Verifying it’s you didn’t complete."

    private(set) var availability: Availability = .unknown
    /// The last inventory read, or nil before the first one succeeds.
    private(set) var modules: [PermissionModuleReading]?
    private(set) var version: String?
    private(set) var checkedAt: Date?
    /// True when the latest refresh failed while an older list is on screen.
    private(set) var isShowingStaleList = false
    /// Why the first read failed, when no list has ever loaded.
    private(set) var loadFailure: String?
    private(set) var isLoading = false
    /// Grants whose revoke has been sent and whose follow-up reload has not
    /// finished yet.
    private(set) var revoking: Set<PermissionGrantKey> = []
    private struct RevokeNotice {
        let text: String
        let isRule: Bool
        let pending: PermissionGrantKey?
        var sawPendingRow = false
    }
    private var latestRevokeNotice: RevokeNotice?
    private(set) var agentNames: [String: String] = [:]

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

    var revokeNotice: String? { revokeNotices.first }

    var revokeNotices: [String] {
        var notices: [String] = []
        if let latestRevokeNotice, !latestRevokeNotice.isRule || !ruleRemoval.isRetired {
            notices.append(latestRevokeNotice.text)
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
                                                              includeLastRead: true, canSign: canSign)
            } else {
                reply = try await client.permissionsListAll(sinceVersion: since, includeEmailScope: true, includeLastRead: true,
                                                            canSign: canSign)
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
            case let .inventory(version, modules):
                self.version = version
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
        } catch {
            guard !ruleRemoval.isRetired else { return }
            if modules != nil {
                isShowingStaleList = true
            } else {
                loadFailure = Self.loadFailureText(for: error)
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
            agentNames: agentNames), computerID: computerID)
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

        do {
            let attempt = await client.sendPermissionRevoke(module: grant.module, id: grant.id, scope: scope,
                dispatchAllowed: { fence.withLock { $0 } })
            let outcome = try attempt.result.get()
            setRevokeNotice(notice(for: outcome, module: grant.module), pending: outcome.isPending ? grant.key : nil)
        } catch where scope != nil && error.unwrappingUndispatched is ManagementDispatchVeto {
            setRevokeNotice(PermissionRevokeWords.changed)
        } catch {
            setRevokeNotice(Self.notice(forRevokeError: error, computerName: computerName,
                                        includeComputerName: includeComputerName))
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

    func ruleRemovalStatusLine(for grant: PermissionGrant) -> String? {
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
                setRevokeNotice(notice(for: .refused(code: code)), isRule: true)
            case let .failure(error) where SendFailureDisposition(error) == .notEnqueued:
                setRevokeNotice(Self.notice(forRevokeError: error, computerName: computerName,
                                            includeComputerName: includeComputerName), isRule: true)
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
                setRevokeNotice(notice(for: outcome, module: grant.module),
                                pending: outcome.isPending ? grant.key : nil)
            case let .failure(error):
                setRevokeNotice(Self.notice(forRevokeError: error, computerName: computerName,
                                            includeComputerName: includeComputerName))
            }
            await ruleRemoval.reconcileStandaloneRemoval(receipt, on: ruleSource)
            if case .failure = attempt.result, let message = ruleRemoval.pendingMessage(for: grant, computerID: ruleSource.id) {
                setRevokeNotice(message, pending: grant.key)
            }
            await reload(recheckRuleEffects: false)
        }
    }

    private func notice(for outcome: PermissionRevokeOutcome, module: String? = nil) -> String? {
        if case let .refused(code) = outcome, let line = PermissionRevokeWords.refusal(code, on: computerName ?? "The computer") { return line }
        return Self.notice(for: outcome, module: module, computerName: presentedComputerName)
    }

    private func setRevokeNotice(_ text: String?, isRule: Bool = false, pending: PermissionGrantKey? = nil) {
        latestRevokeNotice = text.map { RevokeNotice(text: $0, isRule: isRule, pending: pending) }
    }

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
                return UnreadablePermissionModule(
                    module: reading.module, text: Self.text(for: reason, module: reading.module,
                                                          computerName: presentedComputerName))
            case .listed where !reading.isComplete, .lastRead where !reading.isComplete:
                let name = ModuleNames.name(for: reading.module)
                // A saved list with no usable version omits sensitive rows by
                // design. Only a fresh read can tell us what failed to decode.
                if version == nil {
                    let location = presentedComputerName.map { " on \($0)" } ?? ""
                    return UnreadablePermissionModule(module: reading.module,
                        text: "The saved list doesn't include all permissions for \(name)\(location).")
                }
                return UnreadablePermissionModule(
                    module: reading.module,
                    text: presentedComputerName.map {
                        "Couldn't read some of \(name)'s permissions on \($0)."
                    } ?? "Couldn't read some of \(name)'s permissions")
            case .listed, .lastRead:
                guard reading.mayMissRows else { return nil }
                let location = presentedComputerName.map { " on \($0)" } ?? ""
                return UnreadablePermissionModule(module: reading.module,
                    text: "Some permissions of \(ModuleNames.name(for: reading.module))\(location) couldn't be read. "
                        + "They don't apply until they can be.")
            }
        }
    }

    /// When the rows of `module` were read, for a module that is off now.
    func lastReadAt(_ module: String) -> Date? {
        modules?.first { $0.module == module }?.lastReadAt
    }

    /// One note per module that is off and whose last read rows are shown,
    /// for all of them or for those in `shown`.
    func lastReadNotes(for shown: Set<String>? = nil) -> [String] {
        (modules ?? []).compactMap { reading in
            guard let date = reading.lastReadAt, shown?.contains(reading.module) ?? true else { return nil }
            let location = presentedComputerName.map { " on \($0)" } ?? ""
            let read = PermissionsPresentation.moment(date, now: currentDate())
            let off = "\(ModuleNames.name(for: reading.module)) can't be reached\(location) right now."
            guard !reading.grants.isEmpty || !reading.isComplete else {
                return "\(off) It had no permissions when it was read \(read)."
            }
            return "\(off) These are its permissions as read \(read)."
                + (canRevoke ? " What you revoke now takes effect when it's back." : "")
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
        guard !modules.isEmpty else { return "No module on \(computerName ?? "the computer") lists its permissions yet." }
        let readInFull = modules.compactMap { reading -> String? in
            if case .listed(_, 0) = reading.state, !reading.mayMissRows { return ModuleNames.name(for: reading.module) }
            return nil
        }
        guard !readInFull.isEmpty else { return nil }
        let location = presentedComputerName.map { " on \($0)" } ?? ""
        return "No standing permissions from \(Self.phrase(readInFull, joinedBy: "or"))\(location)."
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
        let location = presentedComputerName.map { " on \($0)" } ?? ""
        return "Checked\(location): \(answered.joined(separator: ", "))."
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
    func holderPhrase(for grant: PermissionGrant) -> String {
        switch Self.holder(of: grant) {
        case let .agent(agentID): return agentNames[agentID] ?? "The Fonso"
        case let .agentAndWorkers(agentID): return PermissionSection.Holder.workersTitle(agentNames[agentID] ?? "The Fonso")
        case .anyAlfonso: return "Any Fonso"
        case .flows: return "The flow"
        case .modules: return grant.programHolderTitle ?? ""
        case .enrolled: return grant.holderLabel ?? grant.holderName ?? ""
        case .other where grant.holderKind == "federated": return grant.holderLabel ?? "Its holder"
        case .project: return "Its holder"
        case .other: return "Its holder"
        case .operatorHeld: return "You"
        }
    }

    private func title(for holder: PermissionSection.Holder, grants: [PermissionGrant]) -> String {
        if let agentID = holder.fonsoID, let name = agentNames[agentID] { return holder.fonsoTitle(name) }
        if case .project = holder, let label = grants.compactMap(\.holderLabel).min() {
            return "Everyone in \(label)"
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
        if let computerName {
            switch reason {
            case .unreachable: return "Couldn't check \(name) on \(computerName)."
            case .unsupported: return "\(name) on \(computerName) doesn't list its permissions yet."
            case .unreadableReply: return "Couldn't read \(name)'s answer on \(computerName)."
            }
        }
        switch reason {
        case .unreachable: return "Couldn't check \(name): not reachable"
        case .unsupported: return "\(name) doesn't list its permissions yet"
        case .unreadableReply: return "Couldn't check \(name): its answer couldn't be read"
        }
    }

    /// `module` is the grant's module, named when the revoke is pending: a
    /// module that is off may not be listed at all, and then this line is the
    /// only thing on the page that says the revoke was saved.
    nonisolated static func notice(for outcome: PermissionRevokeOutcome, module: String? = nil,
                                   computerName: String? = nil) -> String? {
        let location = computerName.map { " on \($0)" } ?? ""
        switch outcome {
        case .revoked, .alreadyGone:
            // The reload removes the row; that is the confirmation.
            return nil
        case .stopping:
            return computerName == nil ? stoppingNotice : "Revoked\(location). Stopping work that was using it."
        case .revokedMore(let message): return message
        case .pending(let message):
            if let message { return message }
            let name = module.map(ModuleNames.name(for:)) ?? "The module"
            return "Revoke pending\(location). \(name) applies it as soon as it can."
        case .moduleUnreachable, .unknown:
            return computerName == nil ? unconfirmedRevokeNotice : "Couldn't confirm the revoke\(location). Checking again."
        case .refused(code: "operator_confirmation_declined"?):
            return deviceCheckIncompleteNotice
        case let .refused(code):
            return "Couldn't revoke\(location) (\(refusalReason(code)))" + (computerName == nil ? "" : ".")
        }
    }

    nonisolated static func notice(forRevokeError error: Error, computerName: String? = nil,
                                   includeComputerName: Bool = false) -> String {
        let presentedName = includeComputerName ? computerName : nil
        let location = presentedName.map { " on \($0)" } ?? ""
        if let code = error.managementCode {
            // A coded error frame means cingulate refused the whole request.
            // With `permissions_unavailable` it called no provider, so trying
            // again is safe.
            if code == "permissions_unavailable" {
                return presentedName == nil ? serviceUnavailableNotice : "Couldn't reach the permissions service\(location). Try again."
            }
            return "Couldn't revoke\(location) (\(refusalReason(code)))" + (presentedName == nil ? "" : ".")
        }
        switch SendFailureDisposition(error) {
        case .notEnqueued:
            return computerName.map { "Couldn't reach \($0), so nothing was revoked. Try again." } ?? notSentNotice
        case .unknown:
            return notice(for: .unknown(nil), computerName: presentedName) ?? unconfirmedRevokeNotice
        }
    }

    nonisolated static func refusalReason(_ code: String?) -> String {
        switch code {
        case "not_a_provider":
            return "that module no longer manages permissions"
        case "permissions_operator_required":
            return "this connection isn't allowed to change permissions"
        default:
            return "the module refused the request"
        }
    }

    nonisolated static func loadFailureText(for error: Error) -> String {
        switch error.managementCode {
        case "permissions_operator_required":
            return "This connection isn't allowed to view permissions."
        case "permissions_unavailable":
            return "Couldn't reach the permissions service. Pull to try again."
        default:
            return "Couldn't load permissions. Pull to try again."
        }
    }

    /// "granted 3d ago · expires in 20m" style details for one row.
    nonisolated static func timing(for grant: PermissionGrant, now: Date) -> (granted: String, expiry: String) {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let age = nowMs - grant.grantedAtMs
        let granted = grant.grantedAtBound == "at_or_before"
            ? "granted before \(grantDate(grant.grantedAtMs, now: now))"
            : age < 60_000 ? "granted just now" : "granted \(compactDuration(age)) ago"
        var expiry: String
        if let expiresAtMs = grant.expiresAtMs {
            expiry = expiresAtMs > nowMs
                ? "expires in \(compactDuration(expiresAtMs - nowMs))" : "expired"
        } else if grant.isHeldByFlow {
            expiry = "while this flow version is installed"
        } else {
            expiry = "no expiry"
        }
        if grant.endsWithHolder == true, grant.expiresAtMs.map({ $0 > nowMs }) ?? true {
            // The holder names who the permission belongs to, not what ends: for one program run it's the Fonso
            // that started it.
            let holderEnd = grant.isThroughWorker ? "Until this worker ends" : "Ends by itself"
            expiry = grant.expiresAtMs == nil ? holderEnd : "\(holderEnd), or \(expiry)"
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

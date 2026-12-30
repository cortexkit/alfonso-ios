import Foundation
import Observation
import SignedKit

/// The Secrets page: the one computer that keeps this account's agent secrets,
/// and the secrets it holds with their grants, revoking a grant and deleting a
/// secret.
///
/// Like the Permissions page, a row leaves only when a fresh list no longer
/// has it, and nothing that might have landed is sent again by itself: a lost
/// revoke or delete answer is settled by reading the list.
///
/// Which computer that is comes from `home` (`SecretHome`), and every read and
/// change goes through its session. While no home is known no secret-list or
/// change call is sent. A call refused with `secret_home_elsewhere` is not
/// resent. The home is checked during recovery, or during reload after a
/// signed delete returns a refusal.
@MainActor
@Observable
final class SecretsViewModel {
    enum Phase: Equatable {
        /// The first look at the computers, or the first read of the home,
        /// hasn't finished.
        case loading
        /// This phone can't store or approve secrets on the home; the sentence
        /// says why and what clears it.
        case cannot(String)
        /// The first read failed; nothing to show yet.
        case failed(TroubleNote)
        /// The home notice explains why the person must start the next read.
        case needsRetry
        /// A list is on screen.
        case loaded([SecretListEntry])
    }

    nonisolated static let staleNotice = String(localized: .Secrets.secretsOld)
    var emptyLine: String { String(localized: .Secrets.secretsNoneOn(computer: computerLabel)) }

    /// Another screen can resolve a different vault while this list or a
    /// confirmation is visible. Its first read is never a refresh of our list.
    private var listOwner: SecretVaultSession?
    private var listPhase: Phase = .loading
    private(set) var phase: Phase {
        get {
            if let session, listOwner !== session { return .loading }
            return listPhase
        }
        set { listPhase = newValue }
    }
    private var listedKeys: [SecretSSHKeySummary] = []
    private var unreadableKeys = 0
    private var listedFleet: SecretFleetListing?
    var sshKeys: [SecretSSHKeySummary] { session === listOwner ? listedKeys : [] }
    var unreadableSSHKeyCount: Int { session === listOwner ? unreadableKeys : 0 }
    /// What a fleet vault adds to the list; nil for one that forwards to a
    /// home. It belongs to the list it came with, so it is nil while another
    /// vault is current.
    var fleet: SecretFleetListing? { session === listOwner ? listedFleet : nil }
    private var listedPrograms: [SecretProgramElsewhere] = []
    /// The passwords for programs of other computers, as this vault lists them.
    var programsElsewhere: [SecretProgramElsewhere] { session === listOwner ? listedPrograms : [] }
    private var listDeletesElsewhere = false
    /// The password as a deletion names it. Nil unless the vault that listed
    /// it can delete it and its versions could be read.
    func deletable(_ program: SecretProgramElsewhere) -> SecretPasswordElsewhere? {
        session === listOwner && listDeletesElsewhere ? SecretPasswordElsewhere(program) : nil
    }
    private var listTakesRulePorts = false
    /// Whether the listed vault would save a key for a port or an IP address.
    var takesRulePorts: Bool { session === listOwner && listTakesRulePorts }
    /// True when the latest refresh failed while an older list is on screen.
    private(set) var isShowingStale = false
    /// The result of the latest revoke or delete, when it needs words.
    private(set) var notice: TroubleNote?
    /// Grants whose revoke has been sent and whose reload hasn't finished.
    private(set) var revoking: Set<String> = []
    /// The other computers' permissions that were revoked here and that their
    /// computers may still use.
    private(set) var revokedElsewhere: Set<String> = []
    /// The same for permissions that other computers report, by the ids of their references.
    private(set) var revokedReports: Set<String> = []
    /// The secret whose delete is under way.
    private(set) var deleting: SecretDeleteTarget.ID?
    /// The secret whose delete statement is being asked for. The confirmation
    /// sheet shows only once the statement is read, because what it says
    /// depends on whether the name is synced to every computer.
    private(set) var checkingDelete: SecretDeleteTarget.ID?

    /// The paired computers, and which one keeps the secrets.
    let home: SecretsHomeModel
    @ObservationIgnored private var loadInFlight: Task<Void, Never>?
    /// Counts the lists that were read, so that somebody who asked for one can
    /// tell whether it came.
    private(set) var listsRead = 0
    /// Runs after each list that was read.
    @ObservationIgnored var onListRead: (() -> Void)?
    typealias EditReadEnd = @MainActor (KeyEditListReading) -> Void
    @ObservationIgnored var editReadListeners: [UUID: (SecretVaultSession) -> EditReadEnd?] = [:]
    private var listedEditCards: [String: KeyEditRules.Card] = [:]
    private var listedEditChanges: KeyEditRules.Changes = .unsupported

    func editCard(for entry: SecretListEntry) -> KeyEditRules.Card? {
        guard session === listOwner else { return nil }
        return listedEditCards[entry.id]
    }

    func editChanges(on owner: SecretVaultSession, computerKey: String) -> KeyEditRules.Changes {
        if let block = home.keyEditHomeBlocks[computerKey] { return block }
        if let home = home.home, home.computerKey != computerKey { return .elsewhere }
        return session === owner && listOwner === owner && home.home != nil ? listedEditChanges : .readOnly
    }
    /// The secrets that are kept on one computer, on this one or another.
    @ObservationIgnored private(set) lazy var oneComputer = SecretsOnOneComputer(page: self, kept: kept)
    @ObservationIgnored private let kept: KeptOnOneComputer

    let ownerCheck: DeviceOwnerCheck

    init(home: SecretsHomeModel, ownerCheck: DeviceOwnerCheck = .current(), kept: KeptOnOneComputer = .shared) {
        self.kept = kept
        self.home = home
        self.ownerCheck = ownerCheck
    }

    #if DEBUG
    convenience init(fixtureHome: SecretsHomeModel, entries: [SecretListEntry]) {
        self.init(home: fixtureHome, ownerCheck: .passcode)
        listOwner = fixtureHome.session
        phase = .loaded(entries)
    }
    #endif

    /// The home's vault session, once the home is known.
    var session: SecretVaultSession? { home.session }

    /// The computer as copy names it, for the page's sentences: the home's
    /// name, or "the computer" while this phone has none for it.
    var computerLabel: String { home.homeName ?? HiringWords.unnamedComputer }

    /// Whether the page can offer changes: a home is known and a list is on
    /// screen.
    var canChange: Bool {
        if case .loaded = phase, home.home != nil, home.session != nil { return true }
        return false
    }

    var entries: [SecretListEntry] {
        if case let .loaded(entries) = phase { return entries }
        return []
    }

    /// A fleet vault's listing arranged for the page, with each other
    /// computer named from this phone's pairings; nil for a forwarding vault.
    var fleetPage: SecretFleetPage? {
        guard let fleet else { return nil }
        let pairings = home.computers.map { (key: $0.key, name: $0.name) }
        return SecretFleetPage(listing: fleet, heldNames: Set(entries.map(\.name))) {
            SecretFleetPresentation.computerName($0, pairings: pairings)
        }
    }

    private var listedReports: [SecretReportedGrant] {
        guard let fleet, fleet.catchUpComplete else { return [] }
        return fleet.reported
    }

    /// Whether a revoke of a reported permission may still wait for the other computer without a mark on its row.
    var hasUnknownRevokes: Bool { fleet?.hasUnknownRevokes == true }

    /// Whether other computers report something that this app can't read.
    var hasUnreadReports: Bool { fleet.map { $0.catchUpComplete && $0.unreadReports > 0 } ?? false }

    /// Whether the newest list proves that a reported permission is over. A
    /// list that is still catching up, that couldn't be read whole, or that was
    /// read before the revoke proves nothing.
    private func isOver(_ report: SecretReportedGrant) -> Bool {
        guard case .loaded = phase, !isShowingStale, let fleet, fleet.catchUpComplete, fleet.unreadReports == 0 else { return false }
        return fleet.reported.first { $0.id == report.id }?.grant.isBeingRemoved ?? true
    }

    /// What other computers report, arranged for the page, without what the
    /// page shows from those computers themselves.
    var reports: [SecretReport] {
        guard !listedReports.isEmpty else { return [] }
        let known = oneComputer.keptGrants
        let pairings = home.computers.map { (key: $0.key, name: $0.name) }
        return SecretReport.arrange(listedReports.filter { known[$0.reference.memberID]?.contains($0.reference.grantID) != true }) {
            SecretFleetPresentation.computerName($0, pairings: pairings)
        }
    }

    /// Reads the home's list as soon as it answers, while the check continues.
    /// Returning still waits for the final check, including any late disagreement.
    /// Reads are serialized, so a reload after a revoke never settles for a
    /// list read before it.
    func reload() async {
        var read: Task<Void, Never>?
        await home.check { [weak self] _ in
            guard let self else { return }
            read = enqueue { model in await model.performLoad() }
        }
        await read?.value
    }

    /// With a home session, reads its list without rechecking the computers,
    /// avoiding a `secret.home` query to each computer that offers it.
    /// Without a session, checks where the secrets are before reading.
    func refresh() async {
        guard home.session != nil else {
            await reload()
            return
        }
        let task = enqueue { model in await model.performLoad() }
        await task.value
    }

    /// Budgets also resolves the vault. If it found one while this page was
    /// visible, read it unless a queued page refresh already did so.
    func readIfMissing(on owner: SecretVaultSession) async {
        guard !Task.isCancelled, session === owner, listOwner !== owner, !recoveringHome else { return }
        let task = enqueue { model in
            guard model.session === owner, model.listOwner !== owner, !model.recoveringHome else { return }
            await model.performLoad()
        }
        await task.value
    }

    private func enqueue(_ work: @escaping @MainActor (SecretsViewModel) async -> Void) -> Task<Void, Never> {
        let previous = loadInFlight
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
        }
        loadInFlight = task
        return task
    }

    /// Asks this list's vault once, never a new vault that took over while the edit was open.
    func readForKeyEdit(on owner: SecretVaultSession) async -> KeyEditListReading {
        var result = KeyEditListReading.unavailable
        let task = enqueue { model in
            guard model.session === owner else { return }
            result = await model.performLoad()
        }
        await task.value
        return result
    }

    @discardableResult
    private func performLoad() async -> KeyEditListReading {
        // A read never clears the notice a change just left: a lost revoke or
        // delete settles by reading again, and the person is still told what
        // happened to the change they asked for.
        guard let found = home.home, let session = home.session else {
            phase = .failed(TroubleNote(SecretHome.noHomeLine))
            return .unavailable
        }
        var reading = KeyEditListReading.unavailable
        let editEnds = editReadListeners.values.compactMap { $0(session) }
        defer { for end in editEnds { end(reading) } }
        if listOwner !== session { resetList(for: session) }
        let readiness = await session.prepare()
        // A late answer can revoke the resolved home while registration waits.
        // Never follow that registration with a list read from the discarded session.
        guard home.session === session, home.home == found else { return .unavailable }
        switch readiness {
        case .ready:
            break
        case .keyConflict:
            phase = .cannot(Self.conflictLine(computer: computerLabel))
            return .unavailable
        case let .cannotHoldKeys(state):
            phase = .cannot(state.sentence)
            return .unavailable
        case let .notRegistered(failure):
            failRead(failure)
            return .unavailable
        }
        do {
            let inventory = try await session.inventory()
            let deletesElsewhere = inventory.programsElsewhere.isEmpty ? false : await session.deletesPasswordsElsewhere()
            let offersEdit = inventory.secrets.contains { !$0.isForAProgram } ? await session.keyEditChanges() : .unsupported
            guard home.session === session, home.home == found else { return .unavailable }
            phase = .loaded(inventory.secrets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
            listedKeys = inventory.sshKeys
            unreadableKeys = inventory.unreadableSSHKeyCount
            listedFleet = inventory.fleet
            listedPrograms = inventory.programsElsewhere
            listDeletesElsewhere = deletesElsewhere
            listTakesRulePorts = inventory.takesRulePorts
            listedEditChanges = offersEdit
            listedEditCards = [:]
            let languages = Bundle.main.preferredLocalizations
            for entry in inventory.secrets where !entry.isForAProgram {
                guard let row = entry.vaultRow else { continue }
                listedEditCards[entry.id] = try? KeyEditRules.card(row: row, memberID: found.memberID,
                    computer: found.computerName, changes: offersEdit, languages: languages)
            }
            revokedElsewhere.formIntersection(copies.filter { $0.state != .removed }.map(\.grantID))
            // Until the vault has caught up, its list says nothing about them.
            if inventory.fleet?.catchUpComplete == true { revokedReports.formIntersection(listedReports.map(\.id)) }
            isShowingStale = false
            listsRead += 1
            reading = .listed(inventory.secrets, rulePorts: inventory.takesRulePorts)
            onListRead?()
        } catch {
            guard home.session === session, home.home == found else { return .unavailable }
            if case let .refused(refusal) = error, refusal.known == .phoneKeyConflict {
                phase = .cannot(Self.conflictLine(computer: computerLabel))
                return .unavailable
            }
            if await handleWrongVault(error) { return .unavailable }
            failRead(error)
        }
        return reading
    }

    private func resetList(for session: SecretVaultSession?) {
        phase = .loading
        listedKeys = []
        unreadableKeys = 0
        listedFleet = nil
        listedPrograms = []
        listDeletesElsewhere = false
        listTakesRulePorts = false
        listedEditCards = [:]
        listedEditChanges = .unsupported
        revokedElsewhere = []
        revokedReports = []
        isShowingStale = false
        notice = nil
        listOwner = session
    }

    private func failRead(_ failure: SecretCallFailure) {
        if case .loaded = phase {
            isShowingStale = true
        } else {
            let line = Self.readFailureLine(failure, computer: computerLabel)
            phase = .failed(failure.refusal?.note(line, changes: false, on: home.homeName) ?? TroubleNote(line))
        }
    }

    @ObservationIgnored private var recoveringHome = false

    /// A call the vault refused because the secrets live elsewhere: nothing
    /// ran, so the page asks the computers where the secrets are now, says so
    /// in one sentence, and stops there. True when the failure was this one.
    private func handleWrongVault(_ failure: SecretCallFailure) async -> Bool {
        guard case let .refused(refusal) = failure, refusal.known == .secretHomeElsewhere else {
            return false
        }
        recoveringHome = true
        defer { recoveringHome = false }
        phase = .loading
        isShowingStale = false
        await home.recoverFromWrongVault()
        // Recovery only locates the vault. Leave an explicit retry instead of
        // a spinner or an automatic repeat of the refused operation.
        resetList(for: session)
        phase = .needsRetry
        return true
    }

    /// A refresh may update usage while the confirmation sheet is open.
    /// Check the identity and terms, not the last time the key was used.
    private func stillLists(_ grant: SecretGrantSummary) -> Bool {
        func matches(_ row: SecretGrantSummary) -> Bool {
            row.grantID == grant.grantID && row.scope == grant.scope && row.agentID == grant.agentID
                && row.coverage == grant.coverage && row.duration == grant.duration
                && row.expiresAtMillis == grant.expiresAtMillis && row.localUse == grant.localUse
        }
        // A fleet vault's own permissions and its copies of other computers'
        // permissions are revoked through the same grant row, so they count
        // as listed too.
        func matchesFleet(_ row: SecretFleetGrant) -> Bool { row.agentSummary.map(matches) ?? false }
        return entries.contains { $0.grants.contains(where: matches) || $0.fleetGrants.contains(where: matchesFleet) }
            || sshKeys.contains { $0.grants.contains(where: matches) || $0.fleetGrants.contains(where: matchesFleet) }
            || copies.contains(where: matchesFleet)
    }

    private var copies: [SecretFleetGrant] { fleet?.otherComputers.flatMap(\.secrets).flatMap(\.grants) ?? [] }

    private func stillLists(_ target: SecretDeleteTarget) -> Bool {
        switch target {
        case let .own(entry):
            entries.contains { $0.name == entry.name && $0.kind == entry.kind && $0.incarnation == entry.incarnation }
        case let .elsewhere(password):
            programsElsewhere.contains { deletable($0) == password }
        }
    }

    // MARK: Revoke

    /// Revokes one grant, unsigned, then reloads. Sent once: a lost answer is
    /// settled by the reload, never by sending again.
    func revoke(_ grant: SecretGrantSummary, on reviewed: SecretVaultSession?) async {
        if case .checking = home.phase { await home.waitForCheck() }
        guard !Task.isCancelled, canChange, let session, session === reviewed, !revoking.contains(grant.grantID), stillLists(grant) else { return }
        revoking.insert(grant.grantID)
        notice = nil
        defer { revoking.remove(grant.grantID) }
        do {
            let outcome = try await session.revoke(grantID: grant.grantID)
            guard self.session === session else { return }
            switch outcome {
            case .revoked:
                Haptics.play(.success)
                if copies.contains(where: { $0.grantID == grant.grantID }) {
                    revokedElsewhere.insert(grant.grantID) // its row says the rest
                } else {
                    notice = TroubleNote(String(localized: .Secrets.secretRevoked))
                }
            case .alreadyGone: notice = TroubleNote(String(localized: .Secrets.secretGrantEnded))
            }
        } catch {
            guard self.session === session else { return }
            Haptics.play(.error)
            // Refused elsewhere, so the revoke never ran. The page asks the
            // computers again and names the home when it finds one; the
            // person pulls to refresh to read it. The refused revoke is never
            // sent again.
            if await handleWrongVault(error) { return }
            notice = revokeFailureNote(error, mayHaveRevoked: error.mayHaveRevoked)
        }
        await reload()
    }

    /// Asks for the end of a permission that another computer reports, once.
    /// The vault can only start it, so the row stays and says so until the
    /// other computer answers or the list leaves it out.
    func revoke(_ report: SecretReportedGrant, on reviewed: SecretVaultSession?) async {
        if case .checking = home.phase { await home.waitForCheck() }
        guard !Task.isCancelled, canChange, let session, session === reviewed, !revoking.contains(report.id),
              !revokedReports.contains(report.id), listedReports.contains(where: { $0.id == report.id && $0.canRevoke }) else { return }
        revoking.insert(report.id)
        notice = nil
        defer { revoking.remove(report.id) }
        let notRevoked = String(localized: .Secrets.secretNotRevoked)
        var started = false
        do {
            started = try await session.revoke(report.reference)
            guard self.session === session else { return }
            Haptics.play(started ? .success : .error)
            if started { revokedReports.insert(report.id) }
        } catch {
            guard self.session === session else { return }
            Haptics.play(.error)
            if await handleWrongVault(error) { return }
            notice = revokeFailureNote(error, mayHaveRevoked: error.mayHaveRevokedReported)
            await reload()
            return
        }
        await reload()
        // Once the permission is gone, it doesn't matter which computer has ended it.
        guard !started, self.session === session, notice == nil, !isOver(report) else { return }
        notice = TroubleNote(notRevoked)
    }

    // MARK: Delete

    /// A delete statement the home issued and the phone checked, waiting on
    /// the person's answer to the confirmation sheet. It keeps the session
    /// that asked, so a confirm after the home changed signs nothing.
    struct DeleteReview: Sendable {
        let proposal: SecretDeleteProposal
        fileprivate let session: SecretVaultSession
    }

    /// The refusal of a delete statement request for a synced name whose
    /// computers hold different values and none has been chosen. No statement
    /// is issued, so there is nothing to sign.
    nonisolated static let syncConflictCode = "sync_conflict_unresolved"

    /// Deletes a secret without asking the person in between: asks for the
    /// statement, then signs it and sends it once. The page itself always
    /// shows the statement on the confirmation sheet first
    /// (`reviewDelete`, then `confirmDelete`).
    func delete(_ target: SecretDeleteTarget, on reviewed: SecretVaultSession?) async {
        guard let review = await reviewDelete(target, on: reviewed) else { return }
        await confirmDelete(review)
    }

    /// Step one: asks the home for the delete statement and checks it names
    /// this target. Nil when there is nothing to confirm; the notice then says
    /// why. Only the request for the statement is sent: an issued statement
    /// the person never confirms simply expires at the vault.
    ///
    /// `reviewed` is the session whose list showed the target. Nothing is asked
    /// for when another vault is current, or when that list no longer has
    /// the target.
    func reviewDelete(_ target: SecretDeleteTarget, on reviewed: SecretVaultSession?) async -> DeleteReview? {
        if case .checking = home.phase { await home.waitForCheck() }
        guard !Task.isCancelled, canChange, let session, session === reviewed, session === listOwner,
              deleting == nil, checkingDelete == nil, stillLists(target) else { return nil }
        checkingDelete = target.id
        notice = nil
        defer { checkingDelete = nil }
        do {
            let proposal = try await session.proposeDelete(of: target)
            guard self.session === session else { return nil }
            return DeleteReview(proposal: proposal, session: session)
        } catch {
            guard self.session === session else { return nil }
            // As for a refused revoke: ask again, name the home when one is
            // found, and leave the retry to the person.
            if await handleWrongVault(error) { return nil }
            if case let .refused(refusal) = error, refusal.code == Self.syncConflictCode {
                notice = TroubleNote(Self.syncConflictLine(name: target.name))
                return nil
            }
            if case .elsewhere = target, case let .refused(refusal) = error, refusal.known == .notFound {
                // The vault has other versions than the ones on screen.
                notice = TroubleNote(Self.changedElsewhereLine)
                await reload()
                return nil
            }
            notice = changeFailureNote(error, action: "delete", after: notDeleted(target.name))
            return nil
        }
    }

    /// Step two, once the person confirms the sheet: signs the reviewed
    /// statement with Face ID, sends it once and reads the list again.
    /// Nothing is signed unless the session that issued the statement is
    /// still current, its list is the one on screen, and that list still
    /// has the target, even when reading another vault's list failed.
    func confirmDelete(_ review: DeleteReview) async {
        if case .checking = home.phase { await home.waitForCheck() }
        let target = review.proposal.target
        guard !Task.isCancelled, canChange, let session, session === review.session, session === listOwner,
              deleting == nil, checkingDelete == nil, stillLists(target) else { return }
        deleting = target.id
        notice = nil
        defer { deleting = nil }
        let outcome = await session.confirmDelete(review.proposal)
        guard self.session === session else { return }
        if outcome == .deleted { Haptics.play(.success) }
        let line = Self.deleteLine(outcome, of: review.proposal, computer: computerLabel)
        if case let .refused(refusal) = outcome, Self.takesReason(refusal) {
            notice = refusal.note(line, after: notDeleted(target.name), changes: true, on: home.homeName)
        } else {
            notice = TroubleNote(line)
        }
        await reload()
    }

    // MARK: Copy

    private func notDeleted(_ name: String) -> String {
        String(localized: .Secrets.secretDeletionRefused(computer: Self.capitalized(computerLabel), name: name))
    }

    private func revokeFailureNote(_ failure: SecretCallFailure, mayHaveRevoked: Bool) -> TroubleNote {
        if mayHaveRevoked { return TroubleNote(String(localized: .Secrets.secretRevokeUnsure)) }
        return changeFailureNote(failure, action: "revoke", after: String(localized: .Secrets.secretNotRevoked))
    }

    /// `outcome` says that nothing was changed. It stays before the vault's reason.
    private func changeFailureNote(_ failure: SecretCallFailure, action: String, after outcome: String) -> TroubleNote {
        let line = Self.changeFailureLine(failure, action: action, computer: computerLabel)
        return failure.refusal?.note(line, after: outcome, changes: true, on: home.homeName) ?? TroubleNote(line)
    }

    /// Whether the vault's reason may follow a deletion that it refused. For these two codes the app's own sentence says what the
    /// person has to do: another computer has changed the secret since it was shown here.
    nonisolated private static func takesReason(_ refusal: SecretRefusal) -> Bool {
        refusal.known != .notFound && refusal.code != statementOutdatedCode
    }

    static func conflictLine(computer: String) -> String {
        String(localized: .Secrets.secretsOtherKeys(computer: computer))
    }

    static func readFailureLine(_ failure: SecretCallFailure, computer: String) -> String {
        switch failure {
        case .transport, .unreadable:
            String(localized: .Secrets.secretsNoAnswer(computer: computer))
        case .refused, .local:
            failure.sentence(computer: computer)
        }
    }

    static func changeFailureLine(_ failure: SecretCallFailure, action: String, computer: String) -> String {
        switch failure {
        case .transport, .unreadable:
            String(localized: .Secrets.secretWhyNotReached(computer: computer))
        case .refused, .local:
            failure.sentence(computer: computer)
        }
    }

    /// The notice for a delete statement refused because the computers hold
    /// different values of a synced name.
    static func syncConflictLine(name: String) -> String {
        String(localized: .Secrets.secretVersionsDiffer(name: name))
    }

    /// The notice for a synced delete refused with `not_found`: another
    /// computer published a new version after the statement was issued, so
    /// the reviewed versions are stale and nothing was deleted.
    static func syncedChangedLine(name: String) -> String {
        String(localized: .Secrets.secretNotDeletedChanged(name: name))
    }

    /// The notice for a password of another computer that the vault refused to
    /// delete with `not_found`: its versions are no longer the listed ones.
    nonisolated static let changedElsewhereLine = String(localized: .Secrets.secretChangedNotDeleted)

    static func deleteLine(_ outcome: SecretDeleteOutcome, of proposal: SecretDeleteProposal, computer: String) -> String {
        switch proposal.subject {
        case let .own(entry, statement):
            return deleteLine(outcome, name: entry.name, computer: computer, synced: statement.syncedItems != nil)
        case let .elsewhere(password):
            if case let .refused(refusal) = outcome, refusal.known == .notFound { return changedElsewhereLine }
            return deleteLine(outcome, name: password.name, computer: computer)
        }
    }

    /// The refusal of a signed delete whose statement no longer describes the
    /// name: it was drawn up before the name was synced, so the person reviews
    /// it again, exactly as for a stale set of versions.
    nonisolated static let statementOutdatedCode = "statement_outdated"

    /// `synced` is true when the signed statement was the synced `v2`, whose
    /// `not_found` means the reviewed versions went stale rather than that
    /// the secret is gone.
    static func deleteLine(
        _ outcome: SecretDeleteOutcome, name: String, computer: String,
        synced: Bool = false
    ) -> String {
        switch outcome {
        case .deleted:
            String(localized: .Secrets.secretDeleted(name: name))
        case .cancelled:
            String(localized: .Secrets.secretNotVerified)
        case let .cannotSign(state):
            state.sentence
        case let .refused(refusal) where synced && refusal.known == .notFound:
            syncedChangedLine(name: name)
        case let .refused(refusal) where refusal.code == statementOutdatedCode:
            syncedChangedLine(name: name)
        case let .refused(refusal):
            String(localized: .Secrets.secretNotDeleted(computer: capitalized(computer), name: name, refusal: refusal.sentence(computer: computer)))
        case .stillThere:
            String(localized: .Secrets.secretStillThere(computer: capitalized(computer), name: name))
        case .unknown:
            String(localized: .Secrets.secretDeleteUnsure(name: name))
        }
    }

    /// `the computer` as the first words of a sentence.
    static func capitalized(_ computer: String) -> String {
        computer.asSentenceStart
    }
}

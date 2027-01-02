import Foundation
import Observation

/// A paired computer as the Sign-ins & keys pages name it.
struct SignInsComputer: Equatable, Sendable {
    /// The computer's key, as the phone pairs it (`PairedComputer.id`).
    let key: String
    let name: String
    /// The member id its vault goes by (`fed-computer:<32 hex>`): the first
    /// 16 bytes of the SHA-256 of its static key. The vault names a copy's
    /// home computer by this id.
    let memberID: String?

    init(key: String, name: String, memberID: String? = nil) {
        self.key = key
        self.name = name
        self.memberID = memberID ?? ComputerFingerprint.vaultMember(computerID: key)
    }
}

/// A refusal or failed change, shown as one sentence under the card whose
/// control sent it.
struct SignInNote: Equatable, Sendable {
    enum Place: Equatable, Sendable {
        /// Under the card of facts: the plan, the cost or the versions.
        case facts
        /// Under the card of risky actions.
        case actions
        /// Under the access page's card, for the permission with this id.
        case access(String)
    }

    let rowID: String?
    let place: Place
    let line: String
    /// Why the computer refused the change. It stands in the place of ``line``.
    var reason: TroubleNote.Reason? = nil
    var words: TroubleNote { TroubleNote(line, reason) }
    /// The paired computer that keeps a copy, offered as "Open on {computer}".
    var openOn: SignInsComputer? = nil
    /// Whether "Choose a version…" follows the sentence.
    var offersChooser = false
}

/// A new vault listing supersedes the rows used to prepare a pending change,
/// and new plan prices supersede the ones a plan was chosen from.
/// The transport reads this fence off the main actor, including on retry.
final class SignInReadLease: Sendable {
    private let live = LockedValue(true)
    var isLive: Bool { live.withLock { $0 } }
    func revoke() { live.withLock { $0 = false } }
}

/// One computer's Sign-ins & keys list and the changes sent to it. Every read
/// and change goes to `computer`, the computer whose list the person is
/// looking at; a refusal naming another computer is never forwarded there.
@MainActor
@Observable
final class SignInsModel {
    let computer: SignInsComputer
    /// Every paired computer, to name a copy's home computer by its key.
    let paired: [SignInsComputer]
    let binding: UnifiedSignInsModel.RowBinding?
    @ObservationIgnored private let sourceIsCurrent: () -> Bool
    @ObservationIgnored private let dispatchAllowed: @Sendable () -> Bool
    @ObservationIgnored private let client: SignInsClient
    private(set) var list: SignInList?
    /// Why the list couldn't be read, when the last read failed.
    private(set) var problem: TroubleNote?
    private(set) var offered: Set<FedOperation> = []
    private(set) var offersChecked = false
    /// Whether the computer's catalog offers Model Catalog's plans.
    private(set) var offersPlans = false
    /// The computer's plans and whether its model list was withdrawn.
    let prices: PlanPriceBook
    /// Providers whose plans Model Catalog refused for good. An open page asks
    /// again every minute, so without this it would repeat a read that can't
    /// succeed. Only this model remembers it: a page opened later asks once more.
    @ObservationIgnored private var refusedProviders: Set<String> = []
    /// Why Model Catalog refused the last read of the plans, if it did.
    @ObservationIgnored private var priceCauses: Trouble.Causes?
    /// The change waiting for the vault's answer, while one is.
    private(set) var sending: SignInChange?
    private var changeNote: SignInNote?
    private var receipt: SignInNote?
    private(set) var actionWarning: SignInNote?
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var readLease = SignInReadLease()
    @ObservationIgnored private let kept: KeptOnOneComputer
    /// "Keep only on …" or "Share with all your computers" whose answer was
    /// lost. The list says whether it was made, so it's read before the same
    /// request goes out again: while the vault's question may still be open,
    /// a second request would ask the person twice.
    @ObservationIgnored private var unanswered: SignInChange?
    private(set) var reading = false

    init(computer: SignInsComputer, paired: [SignInsComputer], client: any ManagementClient,
         binding: UnifiedSignInsModel.RowBinding? = nil, isCurrent: @escaping () -> Bool = { true },
         dispatchAllowed: @escaping @Sendable () -> Bool = { true }, kept: KeptOnOneComputer = .shared) {
        self.kept = kept
        self.computer = computer
        self.paired = paired
        self.binding = binding
        sourceIsCurrent = isCurrent
        self.dispatchAllowed = dispatchAllowed
        self.client = SignInsClient(client: client)
        prices = .shared(by: client)
    }

    var isCurrent: Bool { sourceIsCurrent() }
    var needsInitialRead: Bool { problem == nil && (list == nil || !offersChecked) }
    var canManage: Bool { isCurrent && !reading && problem == nil && offersChecked && dispatchAllowed() }
    var note: SignInNote? { changeNote ?? ((problem != nil || !isCurrent) ? receipt : nil) }

    private var hasCompleteList: Bool {
        isCurrent && !reading && problem == nil && list?.unreadable == 0
    }

    func provesRowIsGone(_ rowID: String) -> Bool {
        guard hasCompleteList, let list else { return false }
        return !list.rows.contains { $0.id.utf8.elementsEqual(rowID.utf8) }
    }

    func provesGrantIsGone(_ grantID: String, on rowID: String) -> Bool {
        if provesRowIsGone(rowID) { return true }
        guard hasCompleteList, let row = row(rowID), !row.isCopy else { return false }
        return !row.permissions.contains { $0.id.utf8.elementsEqual(grantID.utf8) }
    }

    /// A computer that offers none of the changes shows its list with no
    /// controls and one note.
    var isReadOnly: Bool { offersChecked && offered.isEmpty }

    func offers(_ operation: FedOperation) -> Bool { canManage && offered.contains(operation) }

    func row(_ id: String) -> SignInRow? {
        guard isCurrent, binding == nil || problem == nil, let list else { return nil }
        let matches = list.rows.filter { $0.id.utf8.elementsEqual(id.utf8) }
        guard matches.count == 1, let row = matches.first, binding?.row.matches(row) != false else { return nil }
        return row
    }

    func stillShows(_ row: SignInRow) -> Bool {
        guard !reading, problem == nil, let current = self.row(row.id), current == row else { return false }
        return UnifiedSignInsModel.RowIdentity(computerKey: computer.key, row: row).matches(current)
            && current.permissions.map { Data($0.id.utf8) } == row.permissions.map { Data($0.id.utf8) }
            && current.sync?.map { Data($0.itemID.utf8) } == row.sync?.map { Data($0.itemID.utf8) }
            && current.conflict?.map { Data($0.itemID.utf8) } == row.conflict?.map { Data($0.itemID.utf8) }
    }

    /// Whether another computer has just been asked to keep this key alone and
    /// this one still lists the copy from before.
    func isOldCopy(_ row: SignInRow) -> Bool {
        kept.isOldCopy(.key(row.id), on: computer.key, copy: row.keptCopy)
    }

    private func noteKept(_ list: SignInList) {
        for item in kept.items {
            guard case let .key(id) = item else { continue }
            kept.read(item, on: computer.key, copy: list.rows.first { $0.id.utf8.elementsEqual(id.utf8) }?.keptCopy)
        }
    }

    /// Ends the wait for a lost answer once a list shows that the change was
    /// made after all.
    private func settleUnanswered(_ list: SignInList) {
        guard let lost = unanswered, case let .setThisComputerOnly(id, _, only, _) = lost else { return }
        let rows = list.rows.filter { $0.id.utf8.elementsEqual(id.utf8) }
        guard rows.count == 1, rows[0].isKeptOnOneComputer == only else { return }
        unanswered = nil
        settleKept(lost)
        if changeNote?.rowID == id, changeNote?.line == SignInsWords.unconfirmedChange { changeNote = nil }
    }

    private func settleKept(_ change: SignInChange) {
        guard case let .setThisComputerOnly(id, _, only, items) = change else { return }
        if only { kept.kept(.key(id), on: computer.key, versions: items) } else { kept.shared(.key(id)) }
    }

    /// The paired computer the vault names by `memberID`, matched by its key.
    func paired(memberID: String?) -> SignInsComputer? {
        guard let memberID else { return nil }
        return paired.first { $0.memberID == memberID }
    }

    /// A version's computer, by the 32-hex owner sync records for it.
    func versionComputer(owner: String?) -> String? {
        guard let owner else { return nil }
        let memberID = "fed-computer:\(owner)"
        if memberID == list?.computer { return computer.name }
        return paired(memberID: memberID)?.name
    }

    /// Reads the list again, and which changes the computer offers.
    func load() async {
        guard isCurrent, !Task.isCancelled else { return }
        readLease.revoke()
        reads += 1
        let read = reads
        reading = true
        offersChecked = false
        defer { if read == reads { reading = false } }
        do {
            let list = try await client.list()
            guard read == reads, isCurrent, !Task.isCancelled else { return }
            self.list = list
            noteKept(list)
            problem = list.unreadable > 0 ? TroubleNote(SignInsWords.listUnreadable) : nil
            if list.unreadable == 0 { receipt = nil }
            settleUnanswered(list)
        } catch let refusal as SignInRefusal {
            guard read == reads, isCurrent, !Task.isCancelled else { return }
            problem = refusal.note(SignInsWords.refusal(refusal, name: nil, computer: computer.name, home: nil, reviewedSet: false),
                                   isChange: false, on: computer.name)
        } catch {
            guard read == reads, isCurrent, !Task.isCancelled, !error.isCancellation else { return }
            problem = TroubleNote(SignInsWords.problem(SignInReadProblem(error)))
        }
        guard problem == nil else { return }
        let offered = await client.offeredChanges()
        guard read == reads, isCurrent, !Task.isCancelled else { return }
        let offersPlans = await client.offersPlanPrices()
        guard read == reads, isCurrent, !Task.isCancelled else { return }
        self.offered = offered
        self.offersPlans = offersPlans
        readLease = SignInReadLease()
        offersChecked = true
    }

    /// Reads Model Catalog's plans for a row's provider. A failed read keeps
    /// the plans read before; with none, the plan shows as written, with no
    /// sheet, and the provider is named by the row. A provider that was refused
    /// for good isn't asked about again.
    func loadPlans(for row: SignInRow) async {
        guard isCurrent, problem == nil, offersChecked, !Task.isCancelled, offersPlans, let provider = row.providerID,
              !refusedProviders.contains(provider) else { return }
        await readPrices(provider)
    }

    private func readPrices(_ provider: String) async {
        let read = prices.begin()
        priceCauses = nil
        do {
            let reply = try await client.planPrices(providerID: provider)
            guard isCurrent, !Task.isCancelled else { return }
            // Another verified list may cover what this one didn't.
            if reply.trustID != prices.trustID { refusedProviders = [] }
            prices.accept(reply, for: provider, read: read)
            refusedProviders.remove(provider)
        } catch {
            guard isCurrent, let code = error.managementCode else { return }
            priceCauses = Trouble.Causes(refusal: error)
            // A withdrawal counts even after the page that asked has closed.
            if code == PlanPrices.withdrawnCode { prices.withdraw(read: read) }
            if PlanPrices.lastingRefusals.contains(code) { refusedProviders.insert(provider) }
        }
    }

    /// Reads the plans, and with them the provider's name, for every row
    /// whose problem line names its provider and isn't read yet. The first
    /// provider is always read, to learn whether the model list still holds.
    func loadProviderNames() async {
        let rows = list?.rows.filter { $0.condition != nil } ?? []
        var asked: Set<String> = []
        for row in rows {
            guard let provider = row.providerID, !refusedProviders.contains(provider),
                  asked.isEmpty || prices.plans[provider] == nil, asked.insert(provider).inserted else { continue }
            await loadPlans(for: row)
            if prices.isWithdrawn { return }
        }
    }

    /// The provider a problem line names, as Desktop's words.md has it: the
    /// provider card's name from Model Catalog for the row's
    /// `fusiform_provider_id` when the catalog serves one, otherwise the
    /// row's `name`, the name its page heading shows.
    func providerName(for row: SignInRow) -> String {
        row.providerID.flatMap { prices.providerNames[$0] } ?? row.name
    }

    /// The plans the sheet offers for `row`, or none when there is no sheet.
    func planChoices(for row: SignInRow) -> [PlanPrices.Plan] {
        guard offersPlans, let provider = row.providerID else { return [] }
        return prices.plans[provider] ?? []
    }

    /// The plans a sheet for `row` opens with, to save one of them later.
    func planDraft(for row: SignInRow) -> PlanPriceDraft? {
        guard offersPlans, let provider = row.providerID else { return nil }
        return prices.draft(for: provider)
    }

    /// Whether `row`'s provider comes from a model list that was withdrawn.
    func pricesWithdrawn(for row: SignInRow) -> Bool {
        offersPlans && prices.isWithdrawn && row.providerID != nil && !row.isCopy
    }

    /// Says why a plan sheet closed by itself. For a withdrawal the page
    /// already says so.
    func planSheetClosed(rowID: String) {
        guard !prices.isWithdrawn else { return }
        actionWarning = SignInNote(rowID: rowID, place: .facts, line: SignInsWords.pricesChanged)
    }

    /// Why the plan in `change` can't be saved from `draft`, or nil when a
    /// read sent just now returned the same plans under the same trust id.
    private func priceProblem(_ change: SignInChange, draft: PlanPriceDraft, row: SignInRow) async -> TroubleNote? {
        guard draft.providerID == row.providerID, case let .setPlan(_, _, tier?, _) = change,
              draft.plans.contains(where: { $0.tier == tier }), prices.holds(draft) else { return TroubleNote(SignInsWords.pricesChanged) }
        let sent = prices.started
        await readPrices(draft.providerID)
        guard prices.holds(draft) else { return TroubleNote(SignInsWords.pricesChanged) }
        guard !prices.wasRead(draft.providerID, after: sent) else { return nil }
        // The reason follows, because only the app knows that nothing was changed.
        return TroubleNote(SignInsWords.pricesUnchecked, priceCauses.map {
            .init(causes: $0, module: SignInsWire.catalogModuleID, computer: computer.name, lead: SignInsWords.pricesUnchecked + " ")
        })
    }

    /// Sends `change` to this computer, shows any refusal under `place`, and
    /// reads the list again whatever the answer. A plan chosen from Model
    /// Catalog's prices passes the `draft` it was chosen from: the prices are
    /// read again first, and nothing is sent unless they are the same.
    func perform(_ change: SignInChange, rowID: String?, place: SignInNote.Place, reviewed: SignInRow? = nil,
                 draft: PlanPriceDraft? = nil, botDeletion: BotLinksTokenDeletion? = nil,
                 stillKnowsBotComputers: () -> Bool = { true }) async {
        guard sending == nil else { return }
        let current = rowID.flatMap { row($0) }
        let name = reviewed?.name ?? current?.name
        func staleNote() -> SignInNote {
            if !isCurrent { return SignInNote(rowID: rowID, place: place, line: SignInsWords.noLongerAvailable) }
            return noteFor(.init(code: .rowChanged), change: change, name: name, hasConflict: false, rowID: rowID, place: place)
        }
        guard offers(change.operation), let current, change.addresses(current),
              (binding == nil && reviewed == nil) || (reviewed.map { !$0.isCopy && stillShows($0) } == true) else {
            if binding != nil || reviewed != nil { actionWarning = staleNote() }
            return
        }
        if isOldCopy(current), change.actsOnEveryComputer {
            actionWarning = staleNote()
            return
        }
        if case .setPlan(_, _, _?, _) = change, pricesWithdrawn(for: current) {
            actionWarning = nil
            return
        }
        let hasConflict = current.conflict != nil
        sending = change
        defer { sending = nil }
        changeNote = nil
        receipt = nil
        actionWarning = nil
        if let lost = unanswered, change.sharingOnly != nil, lost.sharingOnly == change.sharingOnly, lost.isFor(current) {
            await load()
            if unanswered == nil {
                receipt = SignInNote(rowID: rowID, place: place, line: SignInsWords.savedChange)
                return
            }
            guard problem == nil else {
                changeNote = SignInNote(rowID: rowID, place: place, line: SignInsWords.unconfirmedChange)
                return
            }
            guard offers(change.operation), row(current.id) == current else {
                changeNote = staleNote()
                return
            }
        }
        let lease = readLease
        if let draft {
            let problem = await priceProblem(change, draft: draft, row: current)
            guard lease.isLive, offers(change.operation), row(current.id) == current else {
                actionWarning = staleNote()
                return
            }
            if let problem {
                // The page already says when the list was withdrawn.
                actionWarning = prices.isWithdrawn ? nil : SignInNote(rowID: rowID, place: place, line: problem.text, reason: problem.reason)
                return
            }
        }
        let dispatchAllowed = dispatchAllowed
        let priceLease = draft?.lease
        let result: SignInChangeResult
        if let botDeletion {
            guard change == current.remove, let connection = client.client as? any BotLinksConnection,
                  stillKnowsBotComputers() else { actionWarning = staleNote(); return }
            let live: @Sendable () -> Bool = { lease.isLive && dispatchAllowed() && !Task.isCancelled }
            switch await botDeletion.removeBot(mayLeave: live) {
            case .notSent:
                actionWarning = live() ? SignInNote(rowID: rowID, place: place, line: SignInsWords.problem(.unreachable)) : staleNote()
                return
            case .keep(let sentences):
                guard live() else { return }
                let words = CauseText()
                let line = sentences.isEmpty ? SignInsWords.unconfirmedChange : sentences.map(words.string).joined(separator: "\n")
                changeNote = SignInNote(rowID: rowID, place: place, line: line)
                return
            case .proceed:
                guard live(), isCurrent, row(current.id) == current, stillKnowsBotComputers() else {
                    actionWarning = staleNote()
                    return
                }
                result = await AppBotLinksHands.removeShownKey(current, on: connection, mayLeave: live)
            }
        } else {
            result = await client.send(change) { lease.isLive && priceLease?.isLive != false && dispatchAllowed() }
        }
        switch result {
        case .done:
            settleKept(change)
            receipt = SignInNote(rowID: rowID, place: place, line: SignInsWords.savedChange)
        case let .refused(refusal):
            changeNote = noteFor(refusal, change: change, name: name, hasConflict: hasConflict, rowID: rowID, place: place)
        case .stale:
            if isCurrent, lease.isLive, let draft, !prices.holds(draft) {
                actionWarning = prices.isWithdrawn ? nil : SignInNote(rowID: rowID, place: place, line: SignInsWords.pricesChanged)
            } else {
                changeNote = staleNote()
            }
        case let .notSent(problem):
            changeNote = SignInNote(rowID: rowID, place: place, line: SignInsWords.problem(problem))
        case .failed:
            changeNote = SignInNote(rowID: rowID, place: place, line: SignInsWords.unconfirmedChange)
        }
        if change.sharingOnly != nil {
            if case .failed = result { unanswered = change } else { unanswered = nil }
        }
        await load()
    }

    func clearWarning() { actionWarning = nil }
    func clearNote() { changeNote = nil; receipt = nil; actionWarning = nil }

    func couldNotCheckBotDeletion(_ reviewed: SignInRow) {
        if !isCurrent {
            actionWarning = SignInNote(rowID: reviewed.id, place: .actions, line: SignInsWords.noLongerAvailable)
        } else {
            actionWarning = noteFor(.init(code: .rowChanged), change: reviewed.remove, name: reviewed.name,
                                    hasConflict: false, rowID: reviewed.id, place: .actions)
        }
    }

    private func noteFor(_ refusal: SignInRefusal, change: SignInChange, name: String?, hasConflict: Bool,
                         rowID: String?, place: SignInNote.Place) -> SignInNote {
        var home: SignInsComputer?
        if case let .homeElsewhere(memberID) = refusal.code { home = paired(memberID: memberID) }
        let line = change.sharingOnly == nil
            ? SignInsWords.refusal(refusal, name: name, computer: computer.name, home: home?.name, reviewedSet: change.namesVersions)
            : SignInsWords.oneComputerRefusal(refusal, name: name, computer: computer.name, home: home?.name)
        var note = SignInNote(rowID: rowID, place: place, line: line, reason: refusal.reason(isChange: true, on: computer.name))
        if let home, home.key != computer.key { note.openOn = home }
        note.offersChooser = refusal.code == .syncConflictUnresolved && hasConflict && offers(.manageSyncResolve)
        return note
    }
}

extension SignInChange {
    fileprivate func addresses(_ row: SignInRow) -> Bool {
        switch self {
        case let .signOut(id, incarnation), let .turnBackOn(id, incarnation), let .clearCondition(id, incarnation),
             let .remove(id, incarnation, _), let .setPlan(id, incarnation, _, _), let .setChargeBasis(id, incarnation, _, _, _),
             let .setThisComputerOnly(id, incarnation, _, _):
            return row.id.utf8.elementsEqual(id.utf8) && row.incarnation.utf8.elementsEqual(incarnation.utf8)
        case let .keepVersion(id, _, _):
            return row.id.utf8.elementsEqual(id.utf8)
        case let .removeAccess(grantID):
            let matches = row.permissions.filter { $0.id.utf8.elementsEqual(grantID.utf8) }
            return matches.count == 1 && matches.first?.label != nil
        }
    }

    /// Whether the change reaches the other computers' copies in a way that
    /// must wait until this computer has heard which one keeps the key.
    fileprivate var actsOnEveryComputer: Bool {
        if case .remove = self { return true }
        return sharingOnly != nil
    }

    fileprivate func isFor(_ row: SignInRow) -> Bool {
        if case let .setThisComputerOnly(id, _, _, _) = self { return row.id.utf8.elementsEqual(id.utf8) }
        return false
    }

    /// Whether the request named the versions of a synced key the person saw.
    var namesVersions: Bool {
        switch self {
        case let .remove(_, _, items), let .setPlan(_, _, _, items), let .setChargeBasis(_, _, _, _, items),
             let .setThisComputerOnly(_, _, _, items): items != nil
        case .keepVersion: true
        case .signOut, .turnBackOn, .clearCondition, .removeAccess: false
        }
    }
}

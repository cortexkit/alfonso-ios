import Foundation
import Observation

/// Shared with the transport's synchronous last-write check, so a flush the
/// person tapped is never written once the Alfonso has moved to another
/// computer: the move invalidates it on the main actor.
final class NextPlanWriteFence: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true

    func invalidate() { lock.withLock { valid = false } }
    func allowsWrite() -> Bool { lock.withLock { valid } }
}

/// One Alfonso's waiting plan, shared by the creature panel's New plan row,
/// the New plan row in Details → Setup, and the sheet both open.
///
/// The rows follow the live fleet's `plan` member. The open sheet can
/// confirm the new timing first. It reads `runner_head.pending_changes`
/// from the computer serving the Alfonso each time it opens, and keeps the
/// answer in memory only while it shows.
///
/// A flush is a tracked mutation, sent only for the exact plan the person
/// saw (the read's `generation`, which the flush names as
/// `pending_generation`) and only to the computer that served that plan. Its
/// success is never shown as the phone's own guess: the sheet reads
/// the plan back and shows what the computer then reports. A reply lost on
/// the way back is settled by the outcome the transport recorded, or by a
/// fresh read, never by sending the flush again.
@MainActor @Observable
final class NextPlanModel {
    enum Read: Equatable {
        case notRead
        case reading
        case failed
        case read(NextPlanChanges)
    }

    enum Write: Equatable {
        case idle
        /// A flush is on its way.
        case sending
        /// A flush's reply was lost and its outcome isn't confirmed yet.
        case checking
        /// Support for the requested timing changed while this plan was open.
        case cannotWait(generation: Int)
        /// The last flush didn't go through, in a plain sentence.
        case failed(String)
    }

    let agentID: String
    /// The waiting plan as the live fleet reports it; nil while none waits.
    private(set) var plan: AgentFleetPlan?
    /// Nil when the Fonso's name isn't known.
    private(set) var name: String?
    /// Whether the fleet says the head is in a turn.
    private(set) var busy = false
    private(set) var read = Read.notRead
    private(set) var write = Write.idle
    /// A read is in flight while an earlier answer still shows.
    private(set) var refreshing = false
    /// Whether the serving computer offers `runner_head.flush`.
    private(set) var flushOffered = false
    /// `run_in_progress` from the last flush this sheet sent and the computer accepted.
    private(set) var flushRunInProgress: Bool?
    /// Bumped when the model catalog names arrive, so the sheet redraws.
    private(set) var namesRevision = 0
    /// A lost flush settled because no plan waits any more, without proof
    /// that its plan was the one applied (`provesApplied(_:by:)`).
    private(set) var appliedUnproven = false

    /// When the sheet's read wins the race with the fleet watch, hide only
    /// that old shortcut. The next distinct summary decides for itself.
    private var supersededSummary: AgentFleetPlan?
    var rowValue: String? { plan == supersededSummary ? nil : NextPlanWords.rowValue(plan) }

    @ObservationIgnored private var client: any ManagementClient
    @ObservationIgnored private var names: ModelNamesStore
    /// Bumped whenever the Alfonso's computer changes, so an answer from the
    /// computer it left is never shown or acted on.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var readSerial = 0
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var fence: NextPlanWriteFence?
    @ObservationIgnored private var writing = false
    /// A flush whose reply was lost, kept only until a fresh read settles
    /// it (`settles(_:by:)`): the generation it named and the timing it asked
    /// for. Never the plan's contents, and never sent again.
    struct SentFlush: Equatable {
        let generation: Int
        let when: NextPlanWire.When
    }

    @ObservationIgnored private var unresolved: SentFlush?
    @ObservationIgnored private(set) var sheetOpen = false
    @ObservationIgnored var now: () -> Date = Date.init

    init(row: AgentFleetRow, client: any ManagementClient) {
        agentID = row.agentId
        name = row.displayName
        plan = row.plan
        busy = row.activity == "busy"
        self.client = client
        names = .shared(client: client)
    }

    /// Takes the fleet's latest row for this Alfonso and, when it moved, the
    /// client of the computer now serving it.
    func update(row: AgentFleetRow, client newClient: (any ManagementClient)?) {
        let nextName = row.displayName
        if name != nextName { name = nextName }
        let nextBusy = row.activity == "busy"
        if busy != nextBusy { busy = nextBusy }
        let planChanged = plan != row.plan
        if planChanged {
            supersededSummary = nil
            plan = row.plan
        }
        if let newClient, (client as AnyObject) !== (newClient as AnyObject) {
            moved(to: newClient)
            return
        }
        // A plan that changed while the sheet shows is read again, so a tap
        // never acts on a plan the computer has replaced.
        if planChanged, sheetOpen, !writing { refresh() }
    }

    private func moved(to newClient: any ManagementClient) {
        generation += 1
        supersededSummary = nil
        fence?.invalidate()
        fence = nil
        readTask?.cancel()
        readTask = nil
        client = newClient
        names = .shared(client: newClient)
        read = .notRead
        write = .idle
        // The new computer's read is the only truth about its plan.
        unresolved = nil
        appliedUnproven = false
        refreshing = false
        flushOffered = false
        flushRunInProgress = nil
        if sheetOpen { refresh() }
    }

    // MARK: - The sheet

    func sheetOpened() {
        sheetOpen = true
        // A flush whose reply was lost stays Checking until a fresh read
        // settles it, even across a reopening; anything else starts afresh.
        if !writing, write != .checking {
            write = .idle
            flushRunInProgress = nil
        }
        appliedUnproven = false
        read = .notRead
        refresh()
    }

    /// The sheet closed: its plan is dropped from memory. A flush already on
    /// its way finishes, but nothing is read for a closed sheet.
    func sheetClosed() {
        sheetOpen = false
        readTask?.cancel()
        readTask = nil
        readSerial += 1
        read = .notRead
        refreshing = false
    }

    /// Try again after a read that failed. Reads only; never sends a flush.
    func retry() {
        guard sheetOpen, case .failed = read, !refreshing else { return }
        refresh()
    }

    func content() -> NextPlanSheetContent {
        _ = namesRevision
        let names = names
        return NextPlanPresentation.content(.init(
            name: name, read: read, write: write, refreshing: refreshing, busy: busy,
            flushRunInProgress: flushRunInProgress, flushOffered: flushOffered, appliedUnproven: appliedUnproven,
            now: now(),
            modelName: { model in
                let id = ModelNames.id(model: model.model, provider: model.provider)
                return HeadModelPresentation.modelName(provider: model.provider, model: model.model,
                                                       answer: names.answer(for: id))
            }))
    }

    private func refresh() {
        readTask?.cancel()
        // A fleet notice can invalidate an on-screen button before the new
        // read gets its first turn on the main actor.
        if case .read = read { refreshing = true }
        readTask = Task { [weak self] in await self?.readNow() }
    }

    /// Reads the waiting plan from the computer serving the Alfonso. An
    /// answer that arrives after the Alfonso moved, after the sheet closed,
    /// or after a newer read started is dropped.
    private func readNow() async {
        readSerial += 1
        let serial = readSerial
        let token = generation
        switch read {
        case .read, .failed: refreshing = true
        case .notRead, .reading: read = .reading
        }
        let client = client
        let agentID = agentID
        async let readable = client.isOperationAvailable(FedOperation.runnerHeadPendingChanges.rawValue)
        async let writable = client.isOperationAvailable(FedOperation.runnerHeadFlush.rawValue)
        let (canRead, canWrite) = await (readable, writable)
        var result = Read.failed
        if canRead {
            do {
                let data = try await client.call(method: FedOperation.runnerHeadPendingChanges.rawValue,
                                                 params: NextPlanWire.pendingParams(agentID: agentID))
                result = .read(try NextPlanWire.pendingReply(data, agentID: agentID))
            } catch {
                if error.isCancellation { return }
            }
        }
        guard token == generation, serial == readSerial, sheetOpen else { return }
        if case let .read(changes) = result, changes.pending,
           let current = plan?.pendingGeneration, let received = changes.generation, current > received {
            // A delayed detail reply must not replace a newer fleet decision.
            result = .failed
        }
        read = result
        refreshing = false
        flushOffered = canWrite
        if write == .checking, let sent = unresolved, case let .read(changes) = result,
           Self.settles(sent, by: changes) {
            appliedUnproven = !Self.provesApplied(sent, by: changes)
            write = .idle
            unresolved = nil
        }
        if case let .read(changes) = result {
            let scheduled = NextPlanChanges.ApplyMode.startsWithNextMessage(changes.applyMode, applies: changes.applies)
            supersededSummary = (scheduled || !changes.pending) && write != .checking ? plan : nil
            await loadNames(changes, token: token)
        }
    }

    private func loadNames(_ changes: NextPlanChanges, token: Int) async {
        let ids = [changes.modelBefore, changes.modelAfter].compactMap { $0 }
            .map { ModelNames.id(model: $0.model, provider: $0.provider) }
        guard !ids.isEmpty else { return }
        await names.load(ids)
        if token == generation { namesRevision += 1 }
    }

    // MARK: - Flushing

    /// Sends the person's choice for `seen`, the plan the sheet showed when
    /// they tapped. Nothing is sent when that plan is no longer the one on
    /// screen, a read or another flush is still under way, or the choice
    /// isn't offered for it.
    func apply(_ when: NextPlanWire.When, seen: NextPlanChanges) async {
        guard sheetOpen, !writing, !refreshing, case let .read(current) = read, current == seen,
              let planGeneration = current.generation else { return }
        let offered = content()
        guard offered.actionsEnabled, offered.actions.contains(where: { $0.when == when }) else { return }
        writing = true
        defer { writing = false }
        let token = generation
        let client = client
        let fence = NextPlanWriteFence()
        self.fence = fence
        write = .sending
        unresolved = nil
        appliedUnproven = false
        flushRunInProgress = nil
        let sent = SentFlush(generation: planGeneration, when: when)
        let method = FedOperation.runnerHeadFlush.rawValue
        do {
            let reply = try await client.callTracked(
                method: method, params: NextPlanWire.flushParams(
                    agentID: agentID, when: when, pendingGeneration: planGeneration),
                dispatchAllowed: { fence.allowsWrite() })
            guard token == generation else { return }
            await answered(reply.body, sent: sent, token: token)
        } catch let tracked as ManagementTrackedCallError {
            guard token == generation else { return }
            if let effect = tracked.lostReplyEffect {
                await settle(effect: effect, method: method, sent: sent, token: token)
            } else {
                await failed(tracked.underlying, sent: sent, token: token)
            }
        } catch {
            guard token == generation else { return }
            await failed(error, sent: sent, token: token)
        }
    }

    /// The computer answered. Whatever it said, the sheet then shows a fresh
    /// read; an answer this build can't read counts as unconfirmed.
    private func answered(_ body: Data, sent: SentFlush, token: Int) async {
        if let reply = try? NextPlanWire.flushReply(body, agentID: agentID) {
            unresolved = nil
            write = .idle
            if reply.outcome == "accepted" || reply.outcome == "already_pending" {
                flushRunInProgress = reply.runInProgress
                // Close can beat the reply. Only an immediate choice with a
                // next-run receipt can retire the shortcut without a read.
                // Waiting for the next context reduction still leaves Apply now available.
                if sent.when == .now, reply.appliesFromNextRun == true, let accepted = reply.generation,
                   accepted >= sent.generation, (plan?.pendingGeneration ?? 0) <= accepted {
                    supersededSummary = plan
                }
            }
            await readBack(token: token)
        } else {
            await confirm(sent, token: token)
        }
    }

    /// The reply was lost: the outcome the transport recorded for the flush's
    /// effect id decides, and the flush is never sent again.
    private func settle(effect: String, method: String, sent: SentFlush, token: Int) async {
        write = .checking
        unresolved = sent
        let outcome = await client.settledMutation(effect: effect, method: method)
        guard token == generation else { return }
        switch outcome {
        case let .reply(body):
            await answered(body, sent: sent, token: token)
        case let .refused(error):
            unresolved = nil
            await refused(error, sent: sent, token: token)
        case .notSent:
            unresolved = nil
            write = .failed(NextPlanWords.notSent)
        case .indeterminate, .unknown:
            await confirm(sent, token: token)
        }
    }

    private func failed(_ error: any Error, sent: SentFlush, token: Int) async {
        if error.isCancellation {
            write = .idle
            return
        }
        if error.managementCode != nil {
            await refused(error, sent: sent, token: token)
            return
        }
        if error.provedNotSent {
            write = .failed(NextPlanWords.notSent)
            return
        }
        // Lost with no effect id to look up: only a fresh read can tell.
        await confirm(sent, token: token)
    }

    /// A refusal leaves the plan alone. Show the computer's current choices;
    /// only a new tap can ask for a different timing.
    private func refused(_ error: any Error, sent: SentFlush, token: Int) async {
        switch error.managementCode {
        case NextPlanWire.pendingChangedCode?: write = .idle
        case "next_view_unsupported"?: write = .cannotWait(generation: sent.generation)
        default: write = .failed(NextPlanWords.failure(error))
        }
        await readBack(token: token)
    }

    /// Shows Checking until a fresh read settles the flush (`settles(_:by:)`).
    private func confirm(_ sent: SentFlush, token: Int) async {
        write = .checking
        unresolved = sent
        await readBack(token: token)
    }

    private func readBack(token: Int) async {
        guard token == generation, sheetOpen else { return }
        readTask?.cancel()
        readTask = nil
        await readNow()
    }

    /// Whether a fresh read settles a flush whose reply was lost. An accepted
    /// flush can itself advance the plan's generation, so a larger number
    /// alone says neither that the flush took nor that it was refused.
    ///
    /// - Nothing waits: settled. The sheet says the latest plan is in use only
    ///   when the read proves the flush's plan applied (`provesApplied(_:by:)`),
    ///   and otherwise only that no change waits.
    /// - A waiting plan at or above the sent generation that now starts when
    ///   the person asked: settled, and that timing shows.
    /// - A strictly later plan in any recognized timing: the condition the
    ///   flush named can no longer apply, so Checking ends and that plan's own
    ///   timing and choices show, with no claim about the flush. Nothing is
    ///   sent for it.
    /// - Anything else, including an earlier or missing generation, the same
    ///   generation in another timing, or a timing this build doesn't know:
    ///   not settled.
    static func settles(_ sent: SentFlush, by changes: NextPlanChanges) -> Bool {
        guard changes.pending else { return true }
        guard let generation = changes.generation, generation >= sent.generation else { return false }
        if startsAsAsked(sent.when, changes) { return true }
        return generation > sent.generation && changes.applyMode != nil
    }

    /// Whether a read that settles a lost flush because nothing waits also
    /// proves the flush's plan applied: the runner reports applying that
    /// generation or a later one. A waiting plan needs no such proof; its own
    /// timing shows.
    static func provesApplied(_ sent: SentFlush, by changes: NextPlanChanges) -> Bool {
        guard !changes.pending else { return true }
        guard let applied = changes.appliedGeneration else { return false }
        return applied >= sent.generation
    }

    /// Whether a waiting plan's recognized `apply_mode` is the timing `when`
    /// asked for. A plan without one never counts: its timing isn't inferred.
    static func startsAsAsked(_ when: NextPlanWire.When, _ changes: NextPlanChanges) -> Bool {
        switch when {
        case .now:
            return changes.applyMode == .now
        case .nextView:
            return changes.applyMode == .nextView || changes.applyMode == .nextRun
        }
    }
}

import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// A computer for the New plan sheet: scripted `runner_head.pending_changes`
/// and `runner_head.flush` answers, a flush that can be held before its
/// frame would be written, a recorded outcome for a lost flush, and a record
/// of every flush that reached the wire.
final class NextPlanFakeClient: ManagementClient, @unchecked Sendable {
    enum Flush {
        case reply(Data)
        case refused(any Error)
        /// The reply was lost after the flush went out under `effect`.
        case lost(effect: String)
    }

    private let lock = NSLock()
    private var _pending: [Data] = []
    private var _pendingReads = 0
    private var _flush: Flush = .refused(ManagementCallError(message: "unscripted", code: "unscripted"))
    private var _flushes: [[String: any Sendable]] = []
    private var _vetoed = 0
    private var _settled: Result<Data, any Error> = .failure(FedSettledOutcomeError.unknownEffect)
    private var _settledEffects: [String] = []
    private var _available: Set<String> = [FedOperation.runnerHeadPendingChanges.rawValue, FedOperation.runnerHeadFlush.rawValue]
    private var _holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    /// Each read answers with the next body; the last one repeats. No body
    /// fails the read.
    var pending: [Data] {
        get { lock.withLock { _pending } }
        set { lock.withLock { _pending = newValue } }
    }
    var flush: Flush {
        get { lock.withLock { _flush } }
        set { lock.withLock { _flush = newValue } }
    }
    var settled: Result<Data, any Error> {
        get { lock.withLock { _settled } }
        set { lock.withLock { _settled = newValue } }
    }
    var available: Set<String> {
        get { lock.withLock { _available } }
        set { lock.withLock { _available = newValue } }
    }
    var holding: Bool {
        get { lock.withLock { _holding } }
        set { lock.withLock { _holding = newValue } }
    }
    var pendingReads: Int { lock.withLock { _pendingReads } }
    /// The flushes whose frame was written, in order.
    var flushes: [[String: any Sendable]] { lock.withLock { _flushes } }
    var vetoed: Int { lock.withLock { _vetoed } }
    var settledEffects: [String] { lock.withLock { _settledEffects } }
    var heldCount: Int { lock.withLock { held.count } }

    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            _holding = false
            defer { held = [] }
            return held
        }
        waiting.forEach { $0.resume() }
    }

    func isOperationAvailable(_ method: String) async -> Bool { available.contains(method) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.runnerHeadPendingChanges.rawValue else {
            throw ManagementCallError(message: "\(method) isn't scripted")
        }
        return try lock.withLock {
            _pendingReads += 1
            guard !_pending.isEmpty else { throw ManagementCallError(message: "dropped") }
            return _pending.count > 1 ? _pending.removeFirst() : _pending[0]
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard method == FedOperation.runnerHeadFlush.rawValue else {
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(message: "unscripted"))
        }
        if holding {
            await withCheckedContinuation { continuation in
                lock.withLock { held.append(continuation) }
            }
        }
        // The transport's last check before writing the frame.
        guard dispatchAllowed?() != false else {
            lock.withLock { _vetoed += 1 }
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        lock.withLock { _flushes.append(params) }
        switch flush {
        case let .reply(body):
            return ManagementTrackedReply(body: body, effect: "effect")
        case let .refused(error):
            // A call that never left the phone was given no effect id.
            throw ManagementTrackedCallError(effect: error.provedNotSent ? nil : "effect", underlying: error)
        case let .lost(effect):
            throw ManagementTrackedCallError(
                effect: effect, underlying: ManagementCallError(message: "the session closed before the reply arrived"))
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lock.withLock { _settledEffects.append(effect) }
        return try settled.get()
    }
}

@MainActor
@Suite(.serialized) struct NextPlanModelTests {
    static let agent = "agent_00000011"

    /// The fleet's row for the agent, with the plan from the fleet sample.
    static func row(busy: Bool = false, plan: Bool = true, replacing: [String: Any] = [:]) throws -> AgentFleetRow {
        var core: [String: Any] = ["agentId": agent, "residence": ["harness": "opencode2", "state": "active"],
                                   "activity": busy ? "busy" : "idle"]
        if plan {
            let fleet = try #require(try NextPlanSamples.view("fleet-status").replies.first?["agents"] as? [[String: Any]])
            let original = try #require(fleet.first?["plan"] as? [String: Any])
            core["plan"] = original.merging(replacing) { _, value in value }
        }
        let decoded = try JSONDecoder().decode(AgentFleetCoreRow.self, from: JSONSerialization.data(withJSONObject: core))
        let identity = AgentFleetIdentityRow(agentId: agent, displayName: "ALF", tag: "alf", labels: [],
                                             role: "assistant", avatar: nil, project: nil, workspace: nil)
        return AgentFleetRow(identity: identity, core: decoded)
    }

    static func flushBody(_ name: String) throws -> Data {
        try NextPlanSamples.body(try #require(try NextPlanSamples.view(name).replies.first), .runnerHeadFlush)
    }

    static func refusal(_ code: String) -> any Error {
        FedFailure.moduleError(code: code, message: "computer text", detail: nil)
    }

    static func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    static func opened(_ client: NextPlanFakeClient, row: AgentFleetRow? = nil) async throws -> NextPlanModel {
        let model = NextPlanModel(row: try row ?? Self.row(), client: client)
        model.sheetOpened()
        _ = await eventually {
            switch model.read {
            case .read, .failed: !model.refreshing
            case .notRead, .reading: false
            }
        }
        return model
    }

    static func shown(_ model: NextPlanModel) throws -> NextPlanChanges {
        guard case let .read(changes) = model.read else { throw NextPlanReplyError.malformed("not read") }
        return changes
    }

    // MARK: - Reads

    /// The rows follow the fleet alone; only an opened sheet reads the plan.
    @Test func onlyAnOpenedSheetReadsThePlan() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = NextPlanModel(row: try Self.row(), client: client)
        #expect(model.rowValue == "Waiting")
        try await Task.sleep(for: .milliseconds(20))
        #expect(client.pendingReads == 0)
        model.sheetOpened()
        #expect(await Self.eventually { if case .read = model.read { true } else { false } })
        #expect(client.pendingReads == 1)
        model.sheetClosed()
        #expect(model.read == .notRead, "the plan is dropped when the sheet closes")
        model.update(row: try Self.row(plan: false), client: nil)
        #expect(model.rowValue == nil)
    }

    @Test func aFailedReadOffersTryAgainWhichOnlyReads() async throws {
        let client = NextPlanFakeClient()
        client.available = [FedOperation.runnerHeadFlush.rawValue]
        let model = try await Self.opened(client)
        #expect(model.read == .failed)
        var content = model.content()
        #expect(content.state == .unreadable)
        #expect(content.intro == "Couldn’t load the new plan.")
        #expect(content.offersTryAgain && content.actions.isEmpty)
        client.available = [FedOperation.runnerHeadPendingChanges.rawValue, FedOperation.runnerHeadFlush.rawValue]
        client.pending = [try NextPlanSamples.pendingBody("pending-none")]
        model.retry()
        #expect(await Self.eventually { model.content().state == .latest })
        content = model.content()
        #expect(content.intro == "ALF is using the latest plan.")
        #expect(content.actions.isEmpty)
        #expect(client.flushes.isEmpty)
    }

    // MARK: - Flushing

    /// Apply now sends one flush for the exact plan shown, then shows the
    /// plan as the computer reads it back, not as the phone guessed.
    @Test func applyNowSendsTheShownGenerationAndReadsBack() async throws {
        let client = NextPlanFakeClient()
        client.pending = [
            try NextPlanSamples.pendingBody("pending-next-view"),
            try NextPlanSamples.pendingBody("pending-next-view", changing: ["apply_mode": "now", "applies": "next_run"]),
        ]
        let model = try await Self.opened(client)
        let seen = try Self.shown(model)
        #expect(model.content().actions.map(\.title) == ["Apply now"])
        #expect(model.content().selected == "ALF will use the new plan at the next context reduction.")
        client.flush = .reply(try Self.flushBody("flush-explicit-now"))
        await model.apply(.now, seen: seen)
        #expect(client.flushes.count == 1)
        let sent = try #require(client.flushes.first)
        #expect(sent["agent_id"] as? String == Self.agent)
        #expect(sent["when"] as? String == "now")
        #expect(sent["pending_generation"] as? Int == 1)
        #expect(Set(sent.keys) == ["agent_id", "when", "pending_generation"])
        #expect(client.pendingReads == 2, "read back after the flush")
        let content = model.content()
        #expect(content.intro == "ALF will finish this turn and use the new plan with the next message.",
                "the flush reply said a turn was running")
        #expect(content.actions.isEmpty)
        #expect(model.write == .idle)
    }

    @Test(arguments: [false, true])
    func idleApplyCannotBeRepeatedWhileTheNextMessageIsPending(_ includesMode: Bool) async throws {
        let client = NextPlanFakeClient()
        var after: [String: Any] = ["generation": 2, "pending_generation": 2, "applies": "next_run"]
        if includesMode { after["apply_mode"] = "now" } else { after["apply_mode"] = NSNull() }
        client.pending = [
            try NextPlanSamples.pendingBody("pending-next-view"),
            try NextPlanSamples.pendingBody("pending-next-view", changing: after),
        ]
        client.flush = .reply(try Self.flushBody("flush-idle"))
        let model = try await Self.opened(client)
        let first = try Self.shown(model)
        await model.apply(.now, seen: first)
        try #require(client.flushes.count == 1)
        let waiting = try Self.shown(model)
        #expect(waiting.pending && waiting.generation == 2 && waiting.appliedGeneration == 0)
        #expect(model.content().intro == "Applies with the next message to ALF.")
        #expect(model.content().actions.isEmpty)
        #expect(model.rowValue == nil, "the sheet read can arrive before the fleet notice")
        await model.apply(.now, seen: first)
        await model.apply(.now, seen: waiting)
        model.sheetClosed()
        model.update(row: try Self.row(), client: client)
        #expect(model.rowValue == nil, "the same fleet summary cannot bring the shortcut back")
        // A second presentation already in flight must not offer Apply either.
        model.sheetOpened()
        try #require(await Self.eventually { model.read == .read(waiting) && !model.refreshing })
        #expect(model.content().actions.isEmpty)
        await model.apply(.now, seen: waiting)
        #expect(client.flushes.count == 1)
        #expect(client.pendingReads == 3)
    }

    @Test func bothEntryPointsOnlyShowPlansWithAChoice() throws {
        let client = NextPlanFakeClient()
        let model = NextPlanModel(row: try Self.row(replacing: ["pending": 7]), client: client)
        #expect(model.rowValue == "Waiting")
        model.update(row: try Self.row(replacing: ["applies": "next_run", "apply_mode": NSNull(), "pending": 8]), client: client)
        #expect(model.rowValue == nil)
        model.update(row: try Self.row(replacing: ["applies": "next_run", "apply_mode": "now", "internal_only": true]), client: client)
        #expect(model.rowValue == nil)
        model.update(row: try Self.row(replacing: ["internal_only": true]), client: client)
        #expect(model.rowValue == "Internal changes")
        model.update(row: try Self.row(plan: false), client: client)
        #expect(model.rowValue == nil)
        model.update(row: try Self.row(), client: client)
        #expect(model.rowValue == "Waiting")
        #expect(client.pendingReads == 0 && client.flushes.isEmpty)
    }

    @Test func anotherDevicesTimingReplacesTheShortcutEvenAtTheSameVersionGap() throws {
        let client = NextPlanFakeClient()
        func summary(_ mode: String, _ generation: Int) throws -> AgentFleetRow {
            try Self.row(replacing: ["apply_mode": mode, "pending_generation": generation,
                                    "applies": mode == "now" ? "next_run" : "rebuild"])
        }
        let model = NextPlanModel(row: try summary("next_run", 8), client: client)
        #expect(model.rowValue == nil, "the automatic fallback still says rebuild")
        model.update(row: try summary("free_points", 9), client: client)
        #expect(model.rowValue == "Waiting")
        model.update(row: try summary("now", 10), client: client)
        #expect(model.rowValue == nil)
        model.update(row: try summary("next_view", 11), client: client)
        #expect(model.rowValue == "Waiting")
        #expect(client.pendingReads == 0 && client.flushes.isEmpty)
    }

    @Test func closingBeforeTheReceiptStillRetiresOnlyThatPlan() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        client.flush = .reply(try Self.flushBody("flush-idle"))
        client.holding = true
        let first = try Self.row(replacing: ["pending_generation": 1])
        let model = try await Self.opened(client, row: first)
        let seen = try Self.shown(model)
        let task = Task { await model.apply(.now, seen: seen) }
        defer { client.release() }
        try #require(await Self.eventually { client.heldCount == 1 })
        model.sheetClosed()
        client.release()
        await task.value
        #expect(model.rowValue == nil)
        model.update(row: first, client: client)
        #expect(model.rowValue == nil)
        model.update(row: try Self.row(replacing: ["pending_generation": 3]), client: client)
        #expect(model.rowValue == "Waiting")
        #expect(client.pendingReads == 1 && client.flushes.count == 1)
    }

    @Test func anOldDialogCannotReapplyAfterAFleetNotice() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = try await Self.opened(client)
        let seen = try Self.shown(model)
        model.update(row: try Self.row(replacing: ["pending_generation": 2, "apply_mode": "now", "applies": "next_run"]),
                     client: client)
        #expect(model.rowValue == nil)
        await model.apply(.now, seen: seen)
        try #require(await Self.eventually { client.pendingReads == 2 && !model.refreshing })
        #expect(model.content().actions.isEmpty, "the stale detail did not restore Apply")
        await model.apply(.now, seen: seen)
        #expect(client.flushes.isEmpty)
    }

    @Test func anImmediateRepeatAfterCloseDoesNotInviteAnotherApply() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        client.flush = .reply(try NextPlanSamples.body(NextPlanSamples.flush("already_pending").reply, .runnerHeadFlush))
        client.holding = true
        let model = try await Self.opened(client)
        let seen = try Self.shown(model)
        let task = Task { await model.apply(.now, seen: seen) }
        defer { client.release() }
        try #require(await Self.eventually { client.heldCount == 1 })
        model.sheetClosed()
        client.release()
        await task.value
        #expect(model.rowValue == nil)
        #expect(client.pendingReads == 1 && client.flushes.count == 1)
        model.update(row: try Self.row(replacing: ["pending_generation": 2]), client: client)
        #expect(model.rowValue == "Waiting")
    }

    @Test(arguments: [false, true])
    func aReductionReceiptKeepsApplyNowAvailable(_ repeated: Bool) async throws {
        let client = NextPlanFakeClient()
        client.pending = [
            try NextPlanSamples.pendingBody("pending-next-view", changing: ["apply_mode": "free_points"]),
            try NextPlanSamples.pendingBody("pending-next-view"),
        ]
        let sample = try NextPlanSamples.flush("already_pending_next_view")
        let receipt = repeated ? try NextPlanSamples.body(sample.reply, .runnerHeadFlush) : try Self.flushBody("flush-next-view")
        let decoded = try NextPlanWire.flushReply(receipt, agentID: Self.agent)
        #expect(decoded.appliesFromNextRun == false)
        client.flush = .reply(receipt)
        let model = try await Self.opened(client)
        let plan = try Self.shown(model)
        await model.apply(.nextView, seen: plan)
        try #require(client.flushes.count == 1 && client.pendingReads == 2)
        let params = try #require(sample.request["params"] as? NSDictionary)
        #expect(client.flushes[0] as NSDictionary == params)
        #expect(model.content().selected == "ALF will use the new plan at the next context reduction.")
        #expect(model.content().actions.map(\.when) == [.now])
        model.sheetClosed()
        #expect(model.rowValue == "Waiting")
    }

    @Test func reductionFallbackHidesTheOldShortcutButNotTheNextDecision() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view", changing: ["apply_mode": "next_run"])]
        let model = try await Self.opened(client)
        let waiting = try Self.shown(model)
        #expect(waiting.applies == "rebuild")
        #expect(model.content().actions.isEmpty)
        model.sheetClosed()
        #expect(model.rowValue == nil)
        model.update(row: try Self.row(replacing: ["pending": 2]), client: client)
        #expect(model.rowValue == "Waiting")
        #expect(client.pendingReads == 1 && client.flushes.isEmpty)
    }

    @Test func aTapOnAPlanNoLongerShownSendsNothing() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = try await Self.opened(client)
        // Internally consistent, but an older plan than the one on screen.
        let stale = try NextPlanWire.pendingReply(
            NextPlanSamples.pendingBody("pending-next-view", changing: ["generation": 0, "pending_generation": 0]),
            agentID: Self.agent)
        #expect(stale.generation == 0)
        client.flush = .reply(try Self.flushBody("flush-idle"))
        await model.apply(.now, seen: stale)
        #expect(client.flushes.isEmpty)
        // A choice the plan doesn't offer is never sent either.
        await model.apply(.nextView, seen: try Self.shown(model))
        #expect(client.flushes.isEmpty)
    }

    @Test func aSecondTapWhileTheFirstIsOnItsWaySendsNothing() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = try await Self.opened(client)
        let seen = try Self.shown(model)
        client.flush = .reply(try Self.flushBody("flush-idle"))
        client.holding = true
        let first = Task { await model.apply(.now, seen: seen) }
        #expect(await Self.eventually { client.heldCount == 1 })
        #expect(model.content().actionsEnabled == false)
        await model.apply(.now, seen: seen)
        client.release()
        await first.value
        #expect(client.flushes.count == 1)
    }

    /// The Alfonso moved to another computer after the tap: the flush is
    /// never written, and the sheet reads the plan from the new computer.
    @Test func aMoveStopsTheFlushAndReadsFromTheNewComputer() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = try await Self.opened(client)
        let seen = try Self.shown(model)
        client.flush = .reply(try Self.flushBody("flush-idle"))
        client.holding = true
        let tap = Task { await model.apply(.now, seen: seen) }
        #expect(await Self.eventually { client.heldCount == 1 })
        let other = NextPlanFakeClient()
        other.pending = [try NextPlanSamples.pendingBody("pending-none")]
        model.update(row: try Self.row(), client: other)
        client.release()
        await tap.value
        #expect(client.flushes.isEmpty, "the old computer never got the flush")
        #expect(client.vetoed == 1)
        #expect(other.flushes.isEmpty, "nor did the new one")
        #expect(await Self.eventually { model.content().state == .latest })
        #expect(other.pendingReads == 1)
    }

    @Test func aLostReplySettlesByItsRecordedOutcomeWithoutResending() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = try await Self.opened(client)
        client.flush = .lost(effect: "effect-1")
        client.settled = .success(try Self.flushBody("flush-idle"))
        await model.apply(.now, seen: try Self.shown(model))
        #expect(client.flushes.count == 1)
        #expect(client.settledEffects == ["effect-1"])
        #expect(model.write == .idle)
    }

    /// A lost reply that neither the transport nor a fresh read can confirm
    /// stays Checking, with no action to send it again.
    @Test func anUnconfirmedLostReplyStaysChecking() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = try await Self.opened(client)
        client.flush = .lost(effect: "effect-2")
        client.settled = .failure(FedSettledOutcomeError.timedOut)
        await model.apply(.now, seen: try Self.shown(model))
        #expect(model.write == .checking)
        let content = model.content()
        #expect(content.intro == "Checking when the plan will apply…")
        #expect(content.actions.isEmpty)
        #expect(client.flushes.count == 1)
        #expect(client.pendingReads == 2)
        // Reopening reads again and still offers nothing until a read
        // confirms the flush took.
        model.sheetClosed()
        model.sheetOpened()
        #expect(await NextPlanModelTests.eventually { if case .read = model.read { !model.refreshing } else { false } })
        #expect(model.write == .checking)
        #expect(model.content().actions.isEmpty)
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view", changing: ["apply_mode": "now"])]
        model.sheetClosed()
        model.sheetOpened()
        #expect(await NextPlanModelTests.eventually { model.write == .idle })
        #expect(model.content().intro == "Applies with the next message to ALF.")
        #expect(client.flushes.count == 1, "never sent again")
    }

    @Test func aLostReplyIsConfirmedByAFreshRead() async throws {
        let client = NextPlanFakeClient()
        client.pending = [
            try NextPlanSamples.pendingBody("pending-next-view"),
            try NextPlanSamples.pendingBody("pending-next-view", changing: ["apply_mode": "now"]),
        ]
        let model = try await Self.opened(client)
        client.flush = .lost(effect: "effect-3")
        client.settled = .failure(FedSettledOutcomeError.unknownEffect)
        await model.apply(.now, seen: try Self.shown(model))
        #expect(model.write == .idle)
        #expect(model.content().intro == "Applies with the next message to ALF.")
        #expect(client.flushes.count == 1)
    }

    /// Apply now for plan 1 lost its reply, and the fresh read shows plan 2
    /// waiting for a cache rebuild: another plan replaced the one sent.
    /// Checking ends with a fresh choice, nothing is sent by itself, and a
    /// new tap names plan 2.
    @Test func aLaterPlanWaitingForARebuildEndsChecking() async throws {
        let client = NextPlanFakeClient()
        client.pending = [
            try NextPlanSamples.pendingBody("pending-next-view"),
            try NextPlanSamples.pendingBody("pending-tool-schema"),
        ]
        let model = try await Self.opened(client)
        client.flush = .lost(effect: "effect-4")
        client.settled = .failure(FedSettledOutcomeError.timedOut)
        await model.apply(.now, seen: try Self.shown(model))
        #expect(model.write == .idle)
        let replaced = try Self.shown(model)
        #expect(replaced.generation == 2)
        #expect(model.content().actions.map(\.title) == ["Apply with next message"])
        #expect(client.flushes.count == 1, "nothing is sent for the new plan by itself")
        client.flush = .reply(try Self.flushBody("flush-idle"))
        await model.apply(.now, seen: replaced)
        #expect(client.flushes.map { $0["pending_generation"] as? Int } == [1, 2])
    }

    enum StaleSettlement: String, CaseIterable, Sendable {
        case earlierGeneration, missingGeneration

        /// The plan shown at generation 2 now reads as starting with the next
        /// message, but for an earlier plan, or a plan with no generation.
        var changing: [String: Any] {
            switch self {
            case .earlierGeneration: ["apply_mode": "now", "generation": 1, "pending_generation": 1]
            case .missingGeneration: ["apply_mode": "now", "generation": NSNull(), "pending_generation": NSNull()]
            }
        }
    }

    /// A read in the asked-for timing settles a lost flush only for the plan
    /// sent or a later one. Checking stays across reopening, and nothing is
    /// sent again.
    @Test(arguments: StaleSettlement.allCases)
    func anEarlierOrUnnamedPlanNeverSettlesChecking(_ stale: StaleSettlement) async throws {
        let client = NextPlanFakeClient()
        client.pending = [
            try NextPlanSamples.pendingBody("pending-tool-schema", changing: ["next_view_supported": true]),
            try NextPlanSamples.pendingBody("pending-tool-schema", changing: stale.changing),
        ]
        let model = try await Self.opened(client)
        client.flush = .lost(effect: "effect-5")
        client.settled = .failure(FedSettledOutcomeError.timedOut)
        await model.apply(.now, seen: try Self.shown(model))
        #expect(client.flushes.map { $0["pending_generation"] as? Int } == [2])
        #expect(model.write == .checking)
        #expect(model.content().intro == "Checking when the plan will apply…")
        #expect(model.content().actions.isEmpty)
        model.sheetClosed()
        model.sheetOpened()
        #expect(await Self.eventually { if case .read = model.read { !model.refreshing } else { false } })
        #expect(model.write == .checking)
        await model.apply(.now, seen: try Self.shown(model))
        #expect(client.flushes.count == 1)
    }

    /// Which fresh reads settle a lost Apply now for plan 2.
    @Test func whichReadsSettleALostFlush() throws {
        func read(_ changing: [String: Any]) throws -> NextPlanChanges {
            try NextPlanWire.pendingReply(NextPlanSamples.pendingBody("pending-tool-schema", changing: changing),
                                          agentID: Self.agent)
        }
        let now = NextPlanModel.SentFlush(generation: 2, when: .now)
        #expect(!NextPlanModel.settles(now, by: try read([:])), "the same plan still waits for a rebuild")
        #expect(NextPlanModel.settles(now, by: try read(["apply_mode": "now"])))
        #expect(NextPlanModel.settles(now, by: try read(["apply_mode": "now", "generation": 3, "pending_generation": 3])),
                "an accepted flush can advance the generation itself")
        #expect(NextPlanModel.settles(now, by: try read(["generation": 3, "pending_generation": 3])),
                "a later plan waiting for a rebuild replaced the one sent")
        #expect(NextPlanModel.settles(now, by: try read(["apply_mode": "next_view", "generation": 3, "pending_generation": 3])),
                "a later plan in another known timing: its own timing shows")
        #expect(NextPlanModel.settles(now, by: try read(["apply_mode": "next_run", "generation": 3, "pending_generation": 3])))
        #expect(!NextPlanModel.settles(now, by: try read(["apply_mode": "next_view"])),
                "the same plan in another timing proves nothing")
        #expect(!NextPlanModel.settles(now, by: try read(["apply_mode": "next_run"])))
        #expect(!NextPlanModel.settles(now, by: try read(["apply_mode": "someday", "generation": 3, "pending_generation": 3])),
                "an unknown timing is not inferred")
        #expect(!NextPlanModel.settles(now, by: try read(["apply_mode": NSNull(), "applies": "next_run"])),
                "a plan without a recognized timing never settles it")
        #expect(!NextPlanModel.settles(now, by: try read(["apply_mode": "now", "generation": 1, "pending_generation": 1])))
        #expect(!NextPlanModel.settles(now, by: try read([
            "apply_mode": "now", "generation": NSNull(), "pending_generation": NSNull()])))
        #expect(NextPlanModel.settles(now, by: try read(["pending": false])), "nothing waits: the latest plan is in use")
        let reduction = NextPlanModel.SentFlush(generation: 2, when: .nextView)
        #expect(NextPlanModel.settles(reduction, by: try read(["apply_mode": "next_view"])))
        #expect(NextPlanModel.settles(reduction, by: try read(["apply_mode": "next_run"])), "the runner's fallback")
        #expect(!NextPlanModel.settles(reduction, by: try read(["apply_mode": "now", "generation": 1, "pending_generation": 1])))
        #expect(!NextPlanModel.settles(reduction, by: try read(["apply_mode": "now"])),
                "the same plan in another timing proves nothing")
        #expect(NextPlanModel.settles(reduction, by: try read(["apply_mode": "now", "generation": 3, "pending_generation": 3])))
    }

    enum LaterPlan: String, CaseIterable, Sendable {
        case rebuild, reduction, fallback

        /// Plan 2, which replaced the plan 1 that a lost Apply now named.
        var body: (name: String, changing: [String: Any]) {
            switch self {
            case .rebuild: ("pending-tool-schema", [:])
            case .reduction: ("pending-next-view", ["generation": 2, "pending_generation": 2])
            case .fallback: ("pending-next-view", ["generation": 2, "pending_generation": 2, "apply_mode": "next_run"])
            }
        }

        var actions: [String] {
            switch self {
            case .rebuild: ["Apply with next message"]
            case .reduction: ["Apply now"]
            case .fallback: []
            }
        }
    }

    /// A strictly later plan in any known timing ends Checking and shows its
    /// own timing and choices. Nothing is sent by itself, even after the
    /// agent's fleet row reports a plan change and the sheet reads again.
    @Test(arguments: LaterPlan.allCases)
    func aLaterPlanInAnyKnownTimingEndsCheckingWithoutResending(_ later: LaterPlan) async throws {
        let client = NextPlanFakeClient()
        client.pending = [
            try NextPlanSamples.pendingBody("pending-next-view"),
            try NextPlanSamples.pendingBody(later.body.name, changing: later.body.changing),
        ]
        let model = try await Self.opened(client)
        client.flush = .lost(effect: "effect-8")
        client.settled = .failure(FedSettledOutcomeError.timedOut)
        await model.apply(.now, seen: try Self.shown(model))
        #expect(model.write == .idle)
        #expect(try Self.shown(model).generation == 2)
        let content = model.content()
        #expect(content.actions.map(\.title) == later.actions)
        #expect(content.failure == nil && content.intro != "Checking when the plan will apply…")
        model.update(row: try Self.row(plan: false), client: nil)
        #expect(await Self.eventually { client.pendingReads == 3 && !model.refreshing })
        #expect(client.flushes.map { $0["pending_generation"] as? Int } == [1], "zero automatic resends")
        #expect(client.settledEffects == ["effect-8"])
    }

    enum NothingWaits: String, CaseIterable, Sendable {
        case noProof, olderApplied, malformedApplied, sentApplied, laterApplied

        var changing: [String: Any] {
            switch self {
            case .noProof: ["applied_generation": NSNull()]
            case .olderApplied: ["applied_generation": 0]
            case .malformedApplied: ["applied_generation": "1"]
            case .sentApplied: ["applied_generation": 1]
            case .laterApplied: ["applied_generation": 2]
            }
        }

        var intro: String {
            switch self {
            case .noProof, .olderApplied, .malformedApplied: "No plan change is waiting."
            case .sentApplied, .laterApplied: "ALF is using the latest plan."
            }
        }
    }

    /// A lost Apply now for plan 1, then nothing waits. Only an applied
    /// generation at or above the one sent proves the tap's plan applied;
    /// otherwise the sheet says only that no change waits. A later ordinary
    /// read shows the usual latest-plan sentence.
    @Test(arguments: NothingWaits.allCases)
    func nothingWaitingAfterALostFlushClaimsOnlyWhatIsProven(_ nothing: NothingWaits) async throws {
        let client = NextPlanFakeClient()
        client.pending = [
            try NextPlanSamples.pendingBody("pending-next-view"),
            try NextPlanSamples.pendingBody("pending-none", changing: nothing.changing),
        ]
        let model = try await Self.opened(client)
        client.flush = .lost(effect: "effect-7")
        client.settled = .failure(FedSettledOutcomeError.timedOut)
        await model.apply(.now, seen: try Self.shown(model))
        #expect(model.write == .idle)
        #expect(model.content().state == .latest)
        #expect(model.content().intro == nothing.intro)
        #expect(model.content().actions.isEmpty)
        model.sheetClosed()
        client.pending = [try NextPlanSamples.pendingBody("pending-none")]
        model.sheetOpened()
        #expect(await Self.eventually { model.content().state == .latest && !model.refreshing })
        #expect(model.content().intro == "ALF is using the latest plan.")
        #expect(client.flushes.count == 1)
    }

    /// A move ends Checking: only the new computer's read speaks for its plan.
    @Test func aMoveEndsChecking() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = try await Self.opened(client)
        client.flush = .lost(effect: "effect-6")
        client.settled = .failure(FedSettledOutcomeError.timedOut)
        await model.apply(.now, seen: try Self.shown(model))
        #expect(model.write == .checking)
        let other = NextPlanFakeClient()
        other.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        model.update(row: try Self.row(), client: other)
        #expect(model.write == .idle)
        #expect(await Self.eventually { if case .read = model.read { !model.refreshing } else { false } })
        #expect(model.content().actions.map(\.title) == ["Apply now"])
        #expect(client.flushes.count == 1)
        #expect(other.flushes.isEmpty)
    }

    @Test(arguments: [false, true])
    func losingReductionSupportNeverSendsADifferentTiming(_ viaReadback: Bool) async throws {
        let client = NextPlanFakeClient()
        client.pending = [
            try NextPlanSamples.pendingBody("pending-tool-schema", changing: ["next_view_supported": true]),
            try NextPlanSamples.pendingBody("pending-tool-schema"),
        ]
        let model = try await Self.opened(client)
        let sample = try NextPlanSamples.view("flush-next-view-unsupported")
        let code = try #require(sample.replies.first?["code"] as? String)
        #expect(code == "next_view_unsupported")
        let refusal = Self.refusal(code)
        client.flush = viaReadback ? .lost(effect: "timing") : .refused(refusal)
        client.settled = .failure(refusal)
        await model.apply(.nextView, seen: try Self.shown(model))
        #expect(client.flushes.count == 1)
        #expect(client.flushes.first?["when"] as? String == "next_view")
        #expect(client.flushes.first?["pending_generation"] as? Int == 2)
        #expect(client.settledEffects == (viaReadback ? ["timing"] : []))
        #expect(client.pendingReads == 2)
        let content = model.content()
        #expect(content.failure == "This runner can’t wait for a context reduction right now. The plan is still waiting.")
        #expect(content.footnote == nil, "Don't repeat the reason beside the only available choice")
        #expect(content.actions.map(\.title) == ["Apply with next message"])
        #expect(model.rowValue == "Waiting")
    }

    @Test(arguments: [
        ("operator_required", "You don’t have permission to change when this plan starts."),
        ("invalid_params", "The computer didn’t accept the change."),
    ])
    func aRefusalIsWordedAndThePlanIsReadAgain(_ code: String, sentence: String) async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = try await Self.opened(client)
        client.flush = .refused(Self.refusal(code))
        await model.apply(.now, seen: try Self.shown(model))
        #expect(model.write == .failed(sentence))
        #expect(model.content().failure == sentence)
        #expect(client.pendingReads == 2)
        #expect(client.settledEffects.isEmpty, "a refusal is the answer, not a lost reply")
        #expect(client.flushes.count == 1)
    }

    /// The condition is the read's own `generation`; the optional echo is
    /// neither needed nor a substitute, and a plan without a generation, or
    /// no plan at all, is never flushed.
    enum GenerationCase: String, CaseIterable, Sendable {
        case generationOnly, echoOnly, neither, nothingWaits

        var changing: [String: Any] {
            switch self {
            case .generationOnly: ["pending_generation": NSNull()]
            case .echoOnly: ["generation": NSNull()]
            case .neither: ["generation": NSNull(), "pending_generation": NSNull()]
            case .nothingWaits: ["pending": false]
            }
        }

        var sent: [Int?] { self == .generationOnly ? [1] : [] }
    }

    @Test(arguments: GenerationCase.allCases)
    func onlyTheReadsGenerationIsSent(_ generationCase: GenerationCase) async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view", changing: generationCase.changing)]
        let model = try await Self.opened(client)
        client.flush = .reply(try Self.flushBody("flush-idle"))
        await model.apply(.now, seen: try Self.shown(model))
        #expect(client.flushes.map { $0["pending_generation"] as? Int } == generationCase.sent)
    }

    /// The plan changed since the person saw it: the new plan shows, nothing
    /// was applied, and nothing is sent again.
    @Test func aChangedPlanIsReadAgainAndNotApplied() async throws {
        let client = NextPlanFakeClient()
        client.pending = [
            try NextPlanSamples.pendingBody("pending-next-view"),
            try NextPlanSamples.pendingBody("pending-tool-schema"),
        ]
        let model = try await Self.opened(client)
        let sample = try #require(try NextPlanSamples.view("flush-pending-changed").replies.first)
        let data = try JSONSerialization.data(withJSONObject: sample)
        let refusal: any Error
        do {
            _ = try FedManagementClient.decodeReply(body: data, method: FedOperation.runnerHeadFlush.rawValue)
            Issue.record("The changed plan was not recognized as a refusal")
            return
        } catch { refusal = error }
        #expect(refusal.managementCode == "pending_changed")
        client.flush = .refused(refusal)
        let seen = try Self.shown(model)
        await model.apply(.now, seen: seen)
        #expect(model.write == .idle)
        #expect(try Self.shown(model).generation == 2)
        #expect(model.content().failure == nil)
        await model.apply(.now, seen: seen)
        #expect(client.flushes.first?["pending_generation"] as? Int == 1)
        #expect(client.pendingReads == 2)
        #expect(client.settledEffects.isEmpty)
        #expect(client.flushes.count == 1)
    }

    @Test func aFlushThatNeverLeftThePhoneSaysSo() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view")]
        let model = try await Self.opened(client)
        client.flush = .refused(UndispatchedCallError(ManagementCallError(message: "offline")))
        await model.apply(.now, seen: try Self.shown(model))
        #expect(model.write == .failed("The request didn’t reach the computer. Nothing changed."))
    }

    /// A fleet change while the sheet shows reads the plan again, so a tap
    /// acts on the plan the computer has now.
    @Test func aFleetChangeWhileTheSheetShowsReadsAgain() async throws {
        let client = NextPlanFakeClient()
        client.pending = [try NextPlanSamples.pendingBody("pending-next-view"), try NextPlanSamples.pendingBody("pending-none")]
        let model = try await Self.opened(client)
        model.update(row: try Self.row(plan: false), client: nil)
        #expect(await Self.eventually { model.content().state == .latest })
        #expect(client.pendingReads == 2)
    }
}

/// The sheet's words for each state, from the samples.
@MainActor
@Suite struct NextPlanPresentationTests {
    static func input(_ changes: NextPlanChanges, busy: Bool = false) -> NextPlanPresentation.Input {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return .init(name: "ALF", read: .read(changes), write: .idle, busy: busy,
                     now: Date(timeIntervalSince1970: 3600), calendar: calendar, locale: Locale(identifier: "en_GB"))
    }

    static func changes(_ name: String, _ changing: [String: Any] = [:]) throws -> NextPlanChanges {
        try NextPlanWire.pendingReply(NextPlanSamples.pendingBody(name, changing: changing), agentID: "agent_00000011")
    }

    /// A runner that can't wait for a context reduction gets one action, the
    /// immediate request, and the fallback sentence before the tap.
    @Test func anUnsupportedRunnerOffersOnlyApplyWithNextMessage() throws {
        let content = NextPlanPresentation.content(Self.input(try Self.changes("pending-tool-schema"), busy: true))
        #expect(content.intro == "ALF will use the new plan at the next cache rebuild. After 06:00, it can also start with the next message.")
        #expect(content.footnote == "This runner can’t wait for a context reduction.")
        #expect(content.actions == [.init(title: "Apply with next message", when: .now, primary: true)])
        #expect(!content.timing.contains { $0.contains("Apply now") })
        #expect(content.timing.last == "This turn will finish first.")
        #expect(content.timing.contains("ALF may lose earlier thinking. Your messages and replies stay in the chat."),
                "an Anthropic chat's tools changed")
        #expect(content.groups.map(\.title) == ["Tools"])
        #expect(content.groups.first?.rows.first?.expanded.count == 4, "both definitions: Before and After")
    }

    @Test func aSupportedRunnerOffersBothTimings() throws {
        let changes = try Self.changes("pending-tool-schema", ["next_view_supported": true])
        let content = NextPlanPresentation.content(Self.input(changes, busy: true))
        #expect(content.intro == "ALF will use the new plan at the next cache rebuild. After 06:00, it can also start at a context reduction.")
        #expect(content.actions.map(\.title) == ["Apply on next context reduction", "Apply now"])
        #expect(content.actions.map(\.when) == [.nextView, .now])
        #expect(content.footnote == nil)
        #expect(content.timing.first == "Applying now can rebuild the prompt cache and cost more. Waiting lets ALF reuse the cache.")
        #expect(content.timing.last == "Apply now takes effect after this turn, with the next message.")
        #expect(content.emphasizedTiming == content.timing.count - 1)
    }

    /// A new timing is offered only with a recognized mode and a known
    /// support flag, and nothing is offered without the shown generation.
    @Test func unknownTimingFactsOfferOnlyWhatIsKnown() throws {
        let noFlag = NextPlanPresentation.content(Self.input(try Self.changes(
            "pending-tool-schema", ["next_view_supported": NSNull()])))
        #expect(noFlag.actions.map(\.title) == ["Apply now"])
        #expect(noFlag.intro == "ALF will use the new plan at the next cache rebuild.")
        let unknownMode = NextPlanPresentation.content(Self.input(try Self.changes(
            "pending-tool-schema", ["apply_mode": "someday"])))
        #expect(unknownMode.actions.map(\.title) == ["Apply now"])
        let generationOnly = NextPlanPresentation.content(Self.input(try Self.changes(
            "pending-tool-schema", ["pending_generation": NSNull()])))
        #expect(generationOnly.actions.map(\.title) == ["Apply with next message"],
                "the plan's own generation is enough; the echo is optional")
        let echoOnly = NextPlanPresentation.content(Self.input(try Self.changes(
            "pending-tool-schema", ["generation": NSNull()])))
        #expect(echoOnly.actions.isEmpty, "the echo never stands in for the plan's generation")
        #expect(echoOnly.state == .plan, "the plan still shows")
        let neither = NextPlanPresentation.content(Self.input(try Self.changes(
            "pending-tool-schema", ["generation": NSNull(), "pending_generation": NSNull()])))
        #expect(neither.actions.isEmpty)
    }

    @Test func aChosenTimingShowsWithoutItsAction() throws {
        let scheduled = NextPlanPresentation.content(Self.input(try Self.changes("pending-next-view")))
        #expect(scheduled.intro == "ALF will use the new plan at the next context reduction.")
        #expect(scheduled.selected == scheduled.intro)
        #expect(scheduled.actions.map(\.title) == ["Apply now"])
        let fallback = NextPlanPresentation.content(Self.input(try Self.changes("pending-next-view", ["apply_mode": "next_run"])))
        #expect(fallback.intro == "This runner can’t wait for a context reduction. ALF will use the new plan with the next message.")
        #expect(fallback.actions.isEmpty)
        let now = NextPlanPresentation.content(Self.input(try Self.changes("pending-next-view", ["apply_mode": "now"])))
        #expect(now.intro == "Applies with the next message to ALF.")
        #expect(now.actions.isEmpty && now.timing.isEmpty)
    }

    @Test func groupsShowOnlyWhatChanges() throws {
        let templates = NextPlanPresentation.content(Self.input(try Self.changes("pending-templates-only")))
        #expect(templates.groups == [.init(title: nil, rows: [.init(id: "notices", title: "How notices are written",
                                                                     status: .changed)])])
        #expect(templates.currentModel == "Claude Sonnet 4.6")
        #expect(templates.currentNote == nil)
        let facts = NextPlanPresentation.content(Self.input(try Self.changes("pending-facts-only")))
        #expect(facts.groups == [.init(title: nil, rows: [], sentence: "Internal plan details changed.")])
        let model = NextPlanPresentation.content(Self.input(try Self.changes("pending-facts-only", [
            "model_after": ["provider": "anthropic", "model": "claude-opus-4-5", "service_tier": "standard"],
        ])))
        #expect(model.groups.first?.title == "Model")
        #expect(model.groups.first?.rows.first?.title.contains("Claude Sonnet 4.6 \u{2192} ") == true)
    }

    @Test func instructionsAndToolsUseDisplayNames() throws {
        let text = try NextPlanSamples.pending("pending-tools-and-text", from: NextPlanSamples.flushFolder)
        let content = NextPlanPresentation.content(Self.input(text))
        let tools = try #require(content.groups.first { $0.title == "Tools" })
        #expect(tools.rows.map(\.title) == ["new_tool", "old_tool"])
        #expect(tools.rows.map(\.statusWord) == ["Added", "Removed"])
        #expect(tools.rows.map(\.detail) == ["Tools provider", "Tools provider"])
        let instructions = try #require(content.groups.first { $0.title == "Instructions" })
        #expect(instructions.rows.first?.title == "Instructions for this Fonso")
        #expect(instructions.rows.first?.detail == "Agent Coordination")
        #expect(instructions.rows.first?.expanded == [.deletion("Old instruction."), .addition("New instruction.")])
        #expect(content.currentNote == "ALF is still using the previous tools and instructions.")

        let hashOnly = try NextPlanSamples.pending("pending-hash-only", from: NextPlanSamples.flushFolder)
        let missing = NextPlanPresentation.content(Self.input(hashOnly))
        #expect(missing.groups.first { $0.title == "Instructions" }?.rows.first?.expanded
                == [.note("The computer didn’t send the earlier version.")])
    }

    /// A diff cut at the computer's size cap ends with a note saying so.
    @Test func aTruncatedInstructionDiffSaysOnlyPartIsShown() throws {
        var reply = try NextPlanSamples.flush("pending-tools-and-text").reply
        var texts = try #require(reply["system_text"] as? [[String: Any]])
        texts[0]["truncated"] = true
        reply["system_text"] = texts
        let changes = try NextPlanWire.pendingReply(NextPlanSamples.body(reply, .runnerHeadPendingChanges),
                                                    agentID: "agent_00000011")
        let content = NextPlanPresentation.content(Self.input(changes))
        #expect(content.groups.first { $0.title == "Instructions" }?.rows.first?.expanded == [
            .deletion("Old instruction."), .addition("New instruction."), .note("Only part of this change is shown."),
        ])
        let whole = NextPlanPresentation.content(Self.input(
            try NextPlanSamples.pending("pending-tools-and-text", from: NextPlanSamples.flushFolder)))
        #expect(whole.groups.first { $0.title == "Instructions" }?.rows.first?.expanded
                == [.deletion("Old instruction."), .addition("New instruction.")])
    }

    @Test func theDeadlineNamesTheDayWhenNotToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        #expect(NextPlanPresentation.deadline(21_600_003, now: Date(timeIntervalSince1970: 0),
                                              calendar: calendar, locale: locale) == "06:00")
        #expect(NextPlanPresentation.deadline(21_600_003, now: Date(timeIntervalSince1970: -3600),
                                              calendar: calendar, locale: locale) == "Thu 06:00")
    }
}

/// The two ways in: the creature panel's row and the Runs on card's row.
@MainActor
@Suite struct NextPlanEntryTests {
    @Test func thePanelRowIsItsOwn44PointButtonBetweenModelAndContext() throws {
        let panel = CreaturePanelView(frame: CGRect(x: 0, y: 0, width: 361, height: 400))
        var content = CreaturePanelContent(
            topRow: .switchable(HeadModelPick(provider: "anthropic", model: "claude-sonnet-4-6")),
            pendingChange: true, context: .unmanaged)
        panel.configure(content)
        #expect(panel.nextPlanRow.isHidden)
        content.nextPlan = "Waiting"
        panel.configure(content)
        panel.layoutIfNeeded()
        #expect(!panel.nextPlanRow.isHidden)
        #expect(!panel.pendingLabel.isHidden, "the pending-model note stays its own line")
        #expect(panel.nextPlanRow.bounds.height == 44)
        #expect(panel.nextPlanRow.frame.minY >= panel.pendingLabel.frame.maxY)
        #expect(panel.nextPlanRow.shownValue == "Waiting")
        #expect(panel.nextPlanRow.accessibilityLabel == "New plan")
        #expect(panel.nextPlanRow.accessibilityValue == "Waiting")
        var opened = 0
        var picker = 0
        panel.onNextPlan = { opened += 1 }
        panel.onOpenPicker = { picker += 1 }
        panel.nextPlanRow.sendActions(for: .touchUpInside)
        #expect(opened == 1 && picker == 0)
    }

    @Test func theRunsOnCardEndsWithTheNewPlanRow() throws {
        let rows = DetailsTabRows(width: 353, category: .large, scale: 3)
        var opened = 0
        let content = HarnessMoveDetailsContent(harness: "OpenCode", model: "Claude Sonnet 4.6")
        let card = try #require(rows.setup(content, nextPlan: "Waiting", open: {}, openPlan: { opened += 1 }))
        let view = card.make()
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        let plan = all(view).compactMap { $0 as? UIControl }.filter {
            $0.accessibilityLabel == "New plan" && $0.accessibilityValue == "Waiting"
        }
        #expect(plan.count == 1)
        plan.first?.sendActions(for: .touchUpInside)
        #expect(opened == 1)
        let without = try #require(rows.setup(content, open: {}))
        #expect(all(without.make()).allSatisfy { $0.accessibilityLabel != "New plan" })
        #expect(card.size.height > without.size.height)
    }
}

import Foundation
import Observation
import SignedKit
import SubcFed
import Synchronization

/// Pausing, resuming and stopping one worker from its open card. What can be pressed and what an answer means is decided by the rules that
/// all Alfonso apps share (`WorkerRules`); this class tells them what happens and does what they order.
///
/// There's one for each time that a card is open. A change that has left the phone is followed to its end even if the card closes, but
/// nothing new starts then.
@MainActor
@Observable
final class WorkerControl {
    /// The time that the rules count in. It never jumps, unlike the time of day.
    struct Timing {
        /// Milliseconds since some moment.
        let now: @MainActor () -> Int64
        /// Comes back when `now` has reached this time, and throws if the task is cancelled before.
        let wait: @MainActor (_ until: Int64) async throws -> Void

        static var steady: Timing {
            let start = ContinuousClock.now
            return Timing(
                now: {
                    let since = (ContinuousClock.now - start).components
                    return since.seconds * 1_000 + since.attoseconds / 1_000_000_000_000_000
                },
                wait: { try await Task.sleep(until: start + .milliseconds($0), clock: .continuous) })
        }
    }

    /// What Agent Coordination says that it provides when it has both operations.
    static let capability = "worker-control/v1"

    private(set) var view = WorkerRules.View()
    /// Whether the computer has said what can be done with the work as its row stands now.
    private(set) var reading = Reading.none

    enum Reading { case none, asked, answered }

    @ObservationIgnored let client: any ManagementClient
    @ObservationIgnored let timing: Timing
    @ObservationIgnored private let readWork: @MainActor () async -> Void
    @ObservationIgnored private let rules = WorkerRules()
    @ObservationIgnored private var row: Row?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var link: Link?
    @ObservationIgnored private var hasAskedForLink = false
    @ObservationIgnored private var reads: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var changes: [UInt64: Permit] = [:]
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var timerAt: Int64?
    @ObservationIgnored private var isClosed = false

    /// `readWork` reads the Fonso's work again after a change.
    init(client: any ManagementClient, timing: Timing = .steady, readWork: @escaping @MainActor () async -> Void) {
        self.client = client
        self.timing = timing
        self.readWork = readWork
    }

    // MARK: What the card says

    /// The part of the work's row that decides about its buttons. When it changes, the computer is asked again.
    private struct Row: Equatable {
        let execution: String?
        let reserves: Bool
        let status: String?
        let isPaused: Bool
    }

    /// Hands over the work's row. Nil if the work is no longer listed.
    func show(_ entry: AgentWorkEntry?) {
        let isPaused = entry.map { AgentHistoryPresentation.activity(of: $0) == .paused } ?? false
        let execution = entry.flatMap(Self.execution)
        let isOpen = entry.map { AgentHistoryPresentation.isRunning($0) || $0.status == "paused" } ?? false
        let next = Row(execution: execution, reserves: execution != nil && isOpen, status: entry?.status, isPaused: isPaused)
        guard !isClosed, next != row else { return }
        row = next
        reading = .none
        take(.row(execution: next.execution, reserves: next.reserves))
    }

    /// The newest execution that can be named to the computer. Nil once the work is over by its own row. Only masons can be controlled.
    static func execution(of entry: AgentWorkEntry) -> String? {
        guard entry.kind == "mason", entry.endedAtMs == nil else { return nil }
        switch AgentHistoryPresentation.tone(of: entry) {
        case .succeeded, .failed, .stopped: return nil
        case .running, .paused, .other: break
        }
        return entry.executions?.last { $0.executionId?.isEmpty == false }?.executionId
    }

    /// Starts to follow the connection to the computer.
    func open() {
        guard following == nil, !isClosed else { return }
        following = Task { [weak self, client] in
            guard let source = client as? any ManagementCatalogSource else {
                await self?.checkLink()
                return
            }
            // The first one comes at once.
            for await _ in await source.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true) {
                guard !Task.isCancelled, let self else { return }
                await checkLink()
            }
        }
    }

    /// The card is gone. A change that is under way is still waited for.
    func close() {
        guard !isClosed else { return }
        dismissQuestion()
        isClosed = true
        following?.cancel()
        following = nil
        for read in reads.values { read.cancel() }
        reads = [:]
        stopTimerIfDone()
    }

    /// `mark` is that of the view in which the button was drawn, so that an old button can't act on a new execution.
    func press(_ action: WorkerRules.Action, drawnFor mark: UInt64) {
        guard !isClosed, mark == view.mark else { return }
        take(.press(action: action))
    }

    /// A yes to exactly the question that the person has read, not to a newer one.
    func confirm(_ shown: WorkerRules.Question) {
        guard !isClosed else { return }
        take(.confirm(mark: shown.mark, loss: shown.loss))
    }

    func dismissQuestion() {
        guard !isClosed, view.question != nil else { return }
        take(.dismiss)
    }

    // MARK: The connection

    private struct Link {
        /// Nil for a client without sessions.
        var session: UInt64?
        var capable: Bool
    }

    private func checkLink() async {
        let sessions = client as? any GrantBatchSessionSnapshot
        if let sessions, hasAskedForLink, sessions.presenceSessionSerial() == nil {
            // Don't connect only for these buttons; whatever connects next brings the next event.
            goOffline()
            return
        }
        hasAskedForLink = true
        let capable = await client.moduleProvides(Self.capability, module: FedManagementClient.moduleID)
        let mayChange = capable ? await client.listsOperation(FedOperation.workerControl.rawValue) : nil
        guard !isClosed, !Task.isCancelled else { return }
        let session = sessions?.presenceSessionSerial()
        guard sessions == nil || session != nil else {
            goOffline()
            return
        }
        let isNew = link == nil || link?.session != session
        link = Link(session: session, capable: capable)
        take(.link(capable: capable, online: true, newSession: isNew, onlyLooks: mayChange == false || isKnownToOnlyLook))
    }

    private func goOffline() {
        guard let link else { return }
        reading = .none
        take(.link(capable: link.capable, online: false, newSession: false, onlyLooks: false))
    }

    /// A computer that has refused one change because this phone may only look refuses all of them on the same connection, whichever card
    /// asks. Weak keys don't keep unused clients alive.
    private static let onlyLookingSessions = NSMapTable<AnyObject, NSNumber>.weakToStrongObjects()

    private var isKnownToOnlyLook: Bool {
        guard let session = link?.session else { return false }
        return Self.onlyLookingSessions.object(forKey: client as AnyObject)?.uint64Value == session
    }

    // MARK: The rules

    private func take(_ event: WorkerRules.Event, at time: Int64? = nil, isAnswerToChange: Bool = false) {
        let turn = rules.handle(event, now: time ?? timing.now())
        if turn.view != view { view = turn.view }
        if turn.view.notice == .onlyLooks, let session = link?.session {
            Self.onlyLookingSessions.setObject(NSNumber(value: session), forKey: client as AnyObject)
        }
        if turn.view.sending == nil {
            // The rules no longer wait for these. If one is still held up in the phone, it must not surprise the person later.
            for permit in changes.values { permit.revoke() }
        }
        for order in turn.orders { carryOut(order, isAnswerToChange: isAnswerToChange) }
        setTimer(turn.wakeAt)
    }

    private func carryOut(_ order: WorkerRules.Order, isAnswerToChange: Bool) {
        // Behind a closed card, only the list that the card was opened from is still worth a read.
        guard !isClosed || (isAnswerToChange && order == .readWork) else { return }
        switch order {
        case let .ask(number, execution):
            reading = .asked
            reads[number] = Task { [weak self, client] in
                let end = await Self.state(of: execution, from: client)
                guard !Task.isCancelled, let self, self.reads.removeValue(forKey: number) != nil else { return }
                // The order to ask again, if there is one, comes out of the answer and has the last word.
                reading = end == .lost ? .none : .answered
                take(.answered(number: number, end: end))
                // The computer was only busy. It's asked again by itself, so nothing is known yet.
                if reading == .answered, view.actions.isEmpty, view.notice == nil, timerAt != nil { reading = .none }
            }
        case let .forget(number):
            reads.removeValue(forKey: number)?.cancel()
            reading = .none
        case let .send(number, execution, action):
            let permit = Permit()
            changes[number] = permit
            // Holds on to this object, because the answer still counts when the card is gone.
            Task { [client] in
                let end = await Self.change(execution, action, on: client, permit: permit)
                changes[number] = nil
                take(.answered(number: number, end: end), isAnswerToChange: true)
                stopTimerIfDone()
            }
        case .readWork:
            Task { [readWork] in await readWork() }
        }
    }

    private func setTimer(_ time: Int64?) {
        guard time != timerAt else { return }
        timer?.cancel()
        timer = nil
        timerAt = time
        guard let time else { return }
        timer = Task { [weak self, timing] in
            do { try await timing.wait(time) } catch { return }
            guard !Task.isCancelled, let self else { return }
            timerAt = nil
            take(.tick, at: max(time, timing.now()))
        }
    }

    private func stopTimerIfDone() {
        if isClosed, changes.isEmpty { setTimer(nil) }
    }

    // MARK: The calls

    private static func state(of execution: String, from client: any ManagementClient) async -> WorkerRules.End {
        do {
            return .answer(body: try await client.call(method: FedOperation.workerControlState.rawValue, params: ["worker": execution]))
        } catch {
            return Self.end(of: error)
        }
    }

    /// Sends the change once. If its reply is lost, the connection's own record may still know how it ended; the change isn't sent again.
    private static func change(_ execution: String, _ action: WorkerRules.Action, on client: any ManagementClient,
                               permit: Permit) async -> WorkerRules.End {
        let method = FedOperation.workerControl.rawValue
        do {
            let reply = try await FollowedChange.run { maySend in
                try await client.callTracked(method: method, params: ["worker": execution, "action": action.rawValue],
                                             dispatchAllowed: { maySend() && permit.isValid })
            }
            return .answer(body: reply.body)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let cause = tracked?.underlying ?? error
            let end = Self.end(of: cause)
            guard end == .lost, !cause.provedNotSent, let effect = tracked?.lostReplyEffect else { return end }
            switch await client.settledMutation(effect: effect, method: method) {
            case .reply(let body): return .answer(body: body)
            case .refused(let refusal): return Self.end(of: refusal)
            case .notSent, .indeterminate, .unknown: return .lost
            }
        }
    }

    private static func end(of error: any Error) -> WorkerRules.End {
        if let code = error.managementCode {
            guard case let .object(detail)? = error.managementDetail else { return .refused(code: code, detail: nil) }
            return .refused(code: code, detail: try? detail.jsonData())
        }
        // The computer's list of operations for this phone doesn't have it.
        if case .catalogTargetUnavailable? = error.unwrappingUndispatched as? FedFailure {
            return .refused(code: "fed_not_exposed", detail: nil)
        }
        return .lost
    }

    /// Whether a change may still leave the phone. The connection asks just before it writes.
    private final class Permit: Sendable {
        private let valid = Mutex(true)
        var isValid: Bool { valid.withLock { $0 } }
        func revoke() { valid.withLock { $0 = false } }
    }
}

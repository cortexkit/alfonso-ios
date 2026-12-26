import Foundation
import QuartzCore

/// Keeps a turn's wait alive when its screen is replaced. It follows only
/// local sends, and retains no views or animation objects.
@MainActor
final class ThinkingSendTracker {
    struct Wait {
        let id: String
        var acceptedAt: TimeInterval?
    }
    private struct Tap {
        let at: TimeInterval
        let connection: String
        let receiptConnection: (@MainActor () async -> String?)?
        var knownToOutbox = false
    }
    private struct Observer {
        weak var owner: AnyObject?
        let event: (ThinkingState.Event) -> Void
    }
    private final class Connection {
        weak var outbox: MessageOutbox?
        var sessions: [String: ThinkingSendTracker] = [:]
        init(outbox: MessageOutbox) { self.outbox = outbox }
    }
    private static var connections: [ObjectIdentifier: Connection] = [:]
    static func session(_ session: String, computer: String?, outbox: MessageOutbox) -> ThinkingSendTracker {
        let key = "\(computer ?? "")/\(session)"
        let identity = ObjectIdentifier(outbox)
        connections = connections.filter { $0.value.outbox != nil }
        let connection = connections[identity] ?? Connection(outbox: outbox)
        connections[identity] = connection
        if let tracker = connection.sessions[key] { return tracker }
        let tracker = ThinkingSendTracker(session: session, outbox: outbox)
        connection.sessions[key] = tracker
        return tracker
    }

    private let latency = ThinkingLatencyStore.shared
    private var taps: [String: Tap] = [:]
    private var observers: [Observer] = []
    private var timeout: Task<Void, Never>?
    private(set) var wait: Wait?
    // During a short queue wait the thinking bubble stays up, but output
    // streamed by the turn that was already running is not this message's
    // reply, so it must not fold the bubble or take the space kept for it.
    var replyWait: Wait? { queueGrace == nil ? wait : nil }
    private var suspended: Wait?
    private weak var outbox: MessageOutbox?
    private var queuedIDs: Set<String> = []
    private var agentIsWorking = false
    private var queueGrace: (deadline: TimeInterval, task: Task<Void, Never>)?
    var queueNow: @MainActor () -> TimeInterval = { CACurrentMediaTime() }
    var waitForQueueGrace: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private init(session: String, outbox: MessageOutbox) {
        self.outbox = outbox
        outbox.observe(session: session, owner: self) { [weak self, weak outbox] event in
            guard let self else { return }
            switch event {
            case let .delivered(id, _):
                let now = CACurrentMediaTime()
                if let tap = self.taps.removeValue(forKey: id) {
                    let elapsed = now - tap.at
                    Task { [latency = self.latency] in
                        let connection = await tap.receiptConnection?() ?? tap.connection
                        latency.record(elapsed, connection: connection)
                    }
                }
                if self.wait?.id == id, self.wait?.acceptedAt == nil {
                    self.wait?.acceptedAt = now
                    self.emit(.accepted(id: id, at: now))
                    self.startTimeout(id: id, at: now)
                } else if self.suspended?.id == id {
                    self.suspended?.acceptedAt = now
                }
                self.reconcile()
            case .attachmentLimitsChanged:
                break
            case .changed, .failed, .replaced, .relocated:
                for (id, tap) in self.taps {
                    if outbox?.holds(recordID: id) == true { self.taps[id]?.knownToOutbox = true }
                    else if tap.knownToOutbox, outbox?.hasAcceptance(recordID: id) != true {
                        self.fail(id: id)
                    }
                }
                self.reconcile()
            }
        }
    }

    deinit { queueGrace?.task.cancel() }

    func observe(owner: AnyObject, event: @escaping (ThinkingState.Event) -> Void) {
        observers.removeAll { $0.owner == nil || $0.owner === owner }
        observers.append(Observer(owner: owner, event: event))
    }

    func expected(connection: String) -> Double { latency.expected(connection: connection) }

    /// A retained message is not a retained animation. Recheck the actual send
    /// state on redraw and return, even before its delayed alert becomes visible.
    func reconcile(queuedIDs: Set<String>? = nil, agentIsWorking: Bool? = nil) {
        if let queuedIDs { self.queuedIDs = queuedIDs }
        if let agentIsWorking { self.agentIsWorking = agentIsWorking }
        if let id = wait?.id ?? suspended?.id, outbox?.wasWithdrawn(recordID: id) == true {
            fail(id: id)
        }
        if let wait {
            let waitingForDispatch = wait.acceptedAt == nil && taps[wait.id]?.knownToOutbox == true
                && outbox?.isAwaitingAcceptance(recordID: wait.id) != true
                && outbox?.hasAcceptance(recordID: wait.id) != true
            let dispatchFailed = waitingForDispatch && outbox?.visibleProblem(for: wait.id)
                .map { $0.kind != .waiting } == true
            let queued = waitingForDispatch || self.queuedIDs.contains(wait.id)
            if dispatchFailed || (queued && queueGraceExpired()) {
                clearQueueGrace()
                suspended = wait
                self.wait = nil
                timeout?.cancel()
                emit(.failed(id: wait.id))
            } else if !queued {
                clearQueueGrace()
            }
        }
        if wait == nil, let candidate = suspended, let at = candidate.acceptedAt,
           self.agentIsWorking, !self.queuedIDs.contains(candidate.id) {
            suspended = nil
            wait = candidate
            emit(.resume(id: candidate.id, acceptedAt: at))
            startTimeout(id: candidate.id, at: at)
        }
    }

    private func queueGraceExpired() -> Bool {
        let now = queueNow()
        if let queueGrace { return now >= queueGrace.deadline }
        let deadline = now + 3
        queueGrace = (deadline, Task { [weak self, sleep = waitForQueueGrace] in
            while !Task.isCancelled {
                let remaining = deadline - (self?.queueNow() ?? deadline)
                if remaining <= 0 { break }
                do { try await sleep(.seconds(remaining)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.reconcile()
        })
        return false
    }

    private func clearQueueGrace() {
        queueGrace?.task.cancel()
        queueGrace = nil
    }

    private func startTimeout(id: String, at: TimeInterval) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            // The send effect's clock, so a stepped recording's frozen time
            // doesn't end the wait; outside one it is the media clock.
            do { try await SendMorph.sleep(seconds: max(0, at + 120 - SendMorph.FrameTicker.now)) } catch { return }
            guard let self, self.wait?.id == id else { return }
            self.clearQueueGrace()
            self.wait = nil
            self.emit(.timeout(at: SendMorph.FrameTicker.now))
        }
    }

    func tapped(id: String, at: TimeInterval, connection: String, busy: Bool,
                receiptConnection: (@MainActor () async -> String?)? = nil) {
        // A waiting attempt can later get a receipt under the same identity.
        // Keep its original tap time; only receipts enter the bounded history.
        taps[id] = Tap(at: at, connection: connection, receiptConnection: receiptConnection)
        guard !busy, wait == nil else { return }
        suspended = nil
        wait = Wait(id: id)
        emit(.send(id: id, busy: false))
    }

    func firstWords(id: String) {
        if suspended?.id == id { suspended = nil }
        guard wait?.id == id else { return }
        clearQueueGrace()
        wait = nil
        timeout?.cancel()
        emit(.firstWords(id: id))
    }

    func fail(id: String, keepTap: Bool = false) {
        if suspended?.id == id { suspended = nil }
        if !keepTap { taps[id] = nil }
        guard wait?.id == id else { return }
        clearQueueGrace()
        wait = nil
        timeout?.cancel()
        emit(.failed(id: id))
    }

    private func emit(_ event: ThinkingState.Event) {
        observers.removeAll { $0.owner == nil }
        for observer in observers { observer.event(event) }
    }
}

/// Service routing (prefrontal or Occipital) is independent of the connection that
/// carries it. Unwrap those services to identify the connection used.
@MainActor
enum ThinkingConnection {
    static func kind(of client: any ManagementClient) async -> String? {
        if let gated = client as? SessionRouteClient {
            guard gated.lifetime.isActive, let base = gated.base else { return nil }
            return await kind(of: base)
        }
        if let routed = client as? ModuleRoutedClient { return await kind(of: routed.base) }
        guard let live = client as? FedManagementClient else { return nil }
        return await live.connectionSnapshot().connectedVia?.rawValue
    }
}

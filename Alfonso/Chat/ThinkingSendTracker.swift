import Foundation
import QuartzCore
import SignedKit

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
    }
    /// How the outbox last had a message that was tapped or is waited for.
    private enum Stand { case onItsWay, waiting, stopped, taken, takenBack }
    private struct Observer {
        weak var owner: AnyObject?
        let event: (ThinkingState.Event) -> Void
    }
    private final class Connection {
        weak var outbox: OutboxDriver?
        var sessions: [String: ThinkingSendTracker] = [:]
        init(outbox: OutboxDriver) { self.outbox = outbox }
    }
    private static var connections: [ObjectIdentifier: Connection] = [:]
    static func session(_ session: String, computer: String?, outbox: OutboxDriver) -> ThinkingSendTracker {
        let key = "\(computer ?? "")/\(session)"
        let identity = ObjectIdentifier(outbox)
        connections = connections.filter { $0.value.outbox != nil }
        let connection = connections[identity] ?? Connection(outbox: outbox)
        connections[identity] = connection
        if let tracker = connection.sessions[key] { return tracker }
        let tracker = ThinkingSendTracker(outbox: outbox)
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
    private weak var outbox: OutboxDriver?
    private var listener: UUID?
    private var stands: [String: Stand] = [:]
    private var queuedIDs: Set<String> = []
    private var agentIsWorking = false
    private var queueGrace: (deadline: TimeInterval, task: Task<Void, Never>)?
    var queueNow: @MainActor () -> TimeInterval = { CACurrentMediaTime() }
    var waitForQueueGrace: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private init(outbox: OutboxDriver) {
        self.outbox = outbox
        listener = outbox.observe { [weak self] news in
            if news.isStart || !news.messages.isEmpty { self?.follow() }
        }
    }

    /// Looks how the outbox has the messages that count here. One that it has
    /// let go of while it was on its way has arrived.
    private func follow() {
        let ids = Set(taps.keys).union([wait?.id, suspended?.id].compactMap(\.self))
        guard let outbox, !ids.isEmpty else { return }
        let messages = outbox.messages()
        for id in ids {
            guard let message = messages.first(where: { $0.firstID == id || $0.id == id }) else {
                switch stands.removeValue(forKey: id) {
                case .onItsWay: accepted(id)
                case .waiting, .stopped, .takenBack: fail(id: id)
                case .taken, nil: break
                }
                continue
            }
            let stand: Stand = if message.takingBack != nil { .takenBack } else {
                switch message.state {
                case .onItsWay, .other: .onItsWay
                case .waiting: .waiting
                case .stopped: .stopped
                case .taken: .taken
                }
            }
            stands[id] = stand
            if stand == .taken { accepted(id) }
        }
        reconcile()
    }

    private func accepted(_ id: String) {
        let now = CACurrentMediaTime()
        if let tap = taps.removeValue(forKey: id) {
            let elapsed = now - tap.at
            Task { [latency] in latency.record(elapsed, connection: await tap.receiptConnection?() ?? tap.connection) }
        }
        if wait?.id == id, wait?.acceptedAt == nil {
            wait?.acceptedAt = now
            emit(.accepted(id: id, at: now))
            startTimeout(id: id, at: now)
        } else if suspended?.id == id, suspended?.acceptedAt == nil {
            suspended?.acceptedAt = now
        }
    }

    isolated deinit {
        queueGrace?.task.cancel()
        if let listener { outbox?.stopObserving(listener) }
    }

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
        if let wait {
            let stand = wait.acceptedAt == nil ? stands[wait.id] : nil
            // The outbox says that a message waits only once it has done so for six seconds, and then its row says so, too.
            let hasNotLeft = stand == .stopped || stand == .waiting
            let queued = self.queuedIDs.contains(wait.id)
            if hasNotLeft || (queued && queueGraceExpired()) {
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

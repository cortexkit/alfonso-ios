import Foundation

/// Rules for the wait between a turn-starting send and its first reply.
/// Message identity fences late receipts and timers from a subsequent turn.
///
/// The cloud folds at the reply's first words at every level; from then on
/// the chat's working line says the Alfonso works.
struct ThinkingState: Equatable {
    enum Phase: Equatable { case idle, sending, accepted, folding }
    enum Presentation: Equatable { case hidden, shotAndBud, formed, glow, fold }
    enum Event: Equatable {
        case send(id: String, busy: Bool)
        case accepted(id: String, at: TimeInterval)
        case resume(id: String, acceptedAt: TimeInterval?)
        case firstWords(id: String)
        case failed(id: String)
        case timeout(at: TimeInterval)
        case visibility(Bool)
        /// Whether the reader has scrolled away from the newest message.
        case away(Bool)
        case reduceMotion(Bool)
        case folded(id: String)
    }

    private(set) var phase = Phase.idle
    private(set) var messageID: String?
    private(set) var acceptedAt: TimeInterval?
    private(set) var visible = false
    /// The reader scrolled away from the newest message. The cloud floats over
    /// whatever the reader scrolled to, so it hides until they come back; the
    /// wait itself goes on.
    private(set) var away = false
    private(set) var reducesMotion = false
    private var resumed = false

    var presentation: Presentation {
        guard visible, !away, phase != .idle else { return .hidden }
        if phase == .folding { return .fold }
        if reducesMotion { return .glow }
        return phase == .accepted || resumed ? .formed : .shotAndBud
    }

    mutating func receive(_ event: Event) {
        switch event {
        case let .send(id, busy):
            guard !busy, phase == .idle || phase == .folding else { return }
            messageID = id
            acceptedAt = nil
            resumed = !visible
            phase = .sending
        case let .accepted(id, at):
            guard messageID == id, phase == .sending else { return }
            acceptedAt = at
            phase = .accepted
        case let .resume(id, at):
            guard phase == .idle || phase == .folding else { return }
            messageID = id
            acceptedAt = at
            resumed = true
            phase = at == nil ? .sending : .accepted
        case let .firstWords(id), let .failed(id):
            guard messageID == id, phase == .sending || phase == .accepted else { return }
            phase = .folding
        case let .timeout(at):
            guard phase == .accepted, let acceptedAt, at - acceptedAt >= 120 else { return }
            phase = .folding
        case let .visibility(value):
            if !visible, value, phase != .idle { resumed = true }
            visible = value
        case let .away(value):
            // Coming back never replays the send's shot.
            if away, !value, phase != .idle { resumed = true }
            away = value
        case let .reduceMotion(value):
            // Disabling the accessibility setting mid-wait must not replay Send.
            if reducesMotion, !value { resumed = true }
            reducesMotion = value
        case let .folded(id):
            guard messageID == id, phase == .folding else { return }
            phase = .idle
            messageID = nil
            acceptedAt = nil
            resumed = false
        }
    }
}

/// A bounded sample window, independent of clocks, transports and defaults.
struct ThinkingLatencyHistory: Codable, Equatable {
    private(set) var samples: [String: [TimeInterval]] = [:]

    mutating func record(_ seconds: TimeInterval, connection: String) {
        guard seconds.isFinite, seconds >= 0 else { return }
        samples[connection] = Array(((samples[connection] ?? []) + [seconds]).suffix(20))
    }

    func expected(connection: String) -> TimeInterval {
        let values = (samples[connection] ?? []).filter { $0.isFinite && $0 >= 0 }.suffix(20).sorted()
        guard !values.isEmpty else { return 0.6 }
        let middle = values.count / 2
        let median = values.count.isMultiple(of: 2)
            ? values[middle - 1] / 2 + values[middle] / 2 : values[middle]
        return min(3, max(0.25, median))
    }
}

/// Animation pacing is private to the app, not shared with extensions.
@MainActor
final class ThinkingLatencyStore {
    static var shared: ThinkingLatencyStore { AppStores.current.thinkingLatency }
    private let defaults: UserDefaults
    private static let key = "chat.thinking.receipt-latencies.v1"
    private(set) var history: ThinkingLatencyHistory

    init(defaults: UserDefaults = AppStores.current.settings) {
        self.defaults = defaults
        history = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode(ThinkingLatencyHistory.self, from: $0)
        } ?? ThinkingLatencyHistory()
    }

    func expected(connection: String) -> TimeInterval { history.expected(connection: connection) }

    func forgetAll() {
        history = ThinkingLatencyHistory()
        defaults.removeObject(forKey: Self.key)
    }

    func record(_ seconds: TimeInterval, connection: String) {
        history.record(seconds, connection: connection)
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Self.key) }
    }
}

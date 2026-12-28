import Foundation
import SubcChatAskSupport

/// Where a toast's View action goes: the ask the toast is about.
///
/// The home screen opens any ask by its id, pending or settled, and whether or
/// not its agent is on the fleet, so the ask is the whole route.
struct ToastRoute: Equatable {
    let ask: AskRoute

    static func forRecord(_ record: AskRequest) -> ToastRoute {
        ToastRoute(ask: AskRoute(requestID: record.requestID))
    }
}

/// The ask a toast is about: its question, what happened to it, and the
/// session or lead agent that asked, to find the agent by.
struct ToastSubject: Equatable {
    /// The ask the notice is about.
    var requestID: String
    /// What happened, in a word or two, such as "New ask" or "Withdrawn".
    var headline: String
    var question: String
    var askerSessionID: String?
    /// Set for a worker's ask: the agent the worker works for.
    var headAgentID: String?
    /// A short line under the question, such as that the reader's unsent
    /// note was kept.
    var note: String?

    init(_ record: AskRequest, headline: String) {
        requestID = record.requestID
        self.headline = headline
        question = record.question
        askerSessionID = record.askerSessionID
        headAgentID = record.headAgentId
    }
}

enum ToastTone: Equatable {
    /// Something waits on the reader: a new ask, or a follow-up on one.
    case needsYou
    /// News that asks nothing of the reader.
    case info
}

/// One transient notice, shown above whatever is on screen.
struct ToastMessage: Identifiable, Equatable {
    enum Placement { case top, bottom }

    let id: UUID
    /// The whole notice as one sentence, which is also what VoiceOver reads.
    let text: String
    /// Where the optional action goes. Absent means the toast only informs —
    /// a change the reader is looking at, or one whose route cannot be built.
    let route: ToastRoute?
    var subject: ToastSubject? = nil
    var tone: ToastTone = .info
    var placement: Placement = .top

    /// The ask the notice is about, when it names one: the one it opens, or
    /// the one it tells of.
    var requestID: String? { route?.ask.requestID ?? subject?.requestID }
}

/// The one place toasts are shown from.
///
/// Reachable from the event pipeline rather than from any one screen, so a
/// change can announce itself no matter which surface is on show.
@MainActor
@Observable
final class ToastCenter {
    private(set) var current: ToastMessage?
    /// While true the toast on screen isn't drawn: the home screen's menu or
    /// filter is open, and a notice laid over a drawer reads as part of it.
    /// The toast still leaves at its time, and shows again if it is still
    /// current when the drawer closes.
    private(set) var isHeld = false
    /// How many times genuinely NEW content has been shown. Repeating the toast
    /// already on screen does not count: the same change arriving twice — push
    /// and poll both saw it — must present once, not flash twice.
    private(set) var presentations = 0
    private var expiry: Task<Void, Never>?
    /// Each repeat gets the full interval, even when it reuses the same toast ID.
    let lifetime: Duration
    private let sleep: @MainActor (Duration) async throws -> Void

    init(lifetime: Duration = .seconds(6),
         sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.lifetime = lifetime
        self.sleep = sleep
    }

    /// Shows one toast, REPLACING whichever is up.
    ///
    /// Replace rather than queue: two asks changing close together is normal,
    /// and a queue would keep delivering stale news long after it stopped being
    /// news — bounded behaviour is that the newest truth is the one on screen.
    /// Repeating the content already showing is a no-op but for the expiry,
    /// which restarts: the same change arriving from a second source must not
    /// double-present.
    @discardableResult
    func show(
        _ text: String, route: ToastRoute? = nil, subject: ToastSubject? = nil, tone: ToastTone = .info,
        placement: ToastMessage.Placement = .top
    ) -> UUID {
        if let current, current.text == text, current.route == route, current.placement == placement {
            scheduleExpiry(for: current.id)
            return current.id
        }
        let message = ToastMessage(id: UUID(), text: text, route: route, subject: subject, tone: tone, placement: placement)
        current = message
        presentations += 1
        scheduleExpiry(for: message.id)
        return message.id
    }

    func setHeld(_ held: Bool) {
        guard isHeld != held else { return }
        isHeld = held
    }

    /// Removes the toast on screen, if any: the reader swiped it away, or
    /// opened something it would cover. The expiry removes it otherwise.
    func dismiss() {
        expiry?.cancel()
        expiry = nil
        current = nil
    }

    /// Removes a notice about this ask without disturbing a different notice.
    func dismiss(aboutAsk requestID: String) {
        guard current?.requestID == requestID else { return }
        dismiss()
    }

    private func scheduleExpiry(for id: UUID) {
        expiry?.cancel()
        expiry = Task { [weak self, lifetime, sleep] in
            try? await sleep(lifetime)
            guard !Task.isCancelled else { return }
            // A toast replaced since this expiry started has its own timer;
            // only the one this timer was cut for may leave.
            guard let self, self.current?.id == id else { return }
            self.current = nil
        }
    }
}

extension AgentCreatureDirectory {
    /// The agent a notice is about: a worker's ask belongs to the lead agent
    /// it names, any other ask to the agent whose session asked.
    func entry(for subject: ToastSubject) -> Entry? {
        if let head = subject.headAgentID, !head.isEmpty { return entry(agentID: head) }
        return entry(session: subject.askerSessionID)
    }
}

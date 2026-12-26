import Foundation

/// What was on screen in the app since it started: the newest post of each
/// room, and the messages Fonsos sent in their chats. An alert about one of
/// them has nothing left to say, so it goes from the lock screen.
@MainActor
final class SeenInApp {
    struct Seen: Equatable, Sendable {
        /// The newest post seen of each room, which covers the ones before it.
        var posts: [String: UInt64] = [:]
        /// The call keys of the messages seen.
        var messages: Set<String> = []

        func covers(post seq: UInt64, ofRoom roomID: String) -> Bool { posts[roomID].map { seq <= $0 } ?? false }

        func covers(_ notification: DeliveredNotification) -> Bool {
            if let post = notification.roomPost { return covers(post: post.seq, ofRoom: post.roomID) }
            return notification.agentMessage?.callKey.map(messages.contains) ?? false
        }

        /// The same for a push that has arrived but isn't shown yet.
        func covers(plaintext: Data) -> Bool {
            switch PushPayloadReader.subject(inPlaintext: plaintext) {
            case let .room(roomID, postSeq)?: covers(post: postSeq, ofRoom: roomID)
            case .agentMessage?: PushPayloadReader.agentMessage(inPlaintext: plaintext).map { messages.contains($0.callKey) } ?? false
            default: false
            }
        }
    }

    static var shared: SeenInApp { AppStores.current.seenInApp }

    private(set) var seen = Seen()
    private var clearing: Task<Void, Never>?
    private let pause: Duration
    private let clearAlerts: (Seen) async -> Void

    init(pause: Duration = .milliseconds(300), clearAlerts: @escaping (Seen) async -> Void) {
        self.pause = pause
        self.clearAlerts = clearAlerts
    }

    func forgetAll() {
        clearing?.cancel()
        clearing = nil
        seen = Seen()
    }

    func note(roomID: String, through seq: UInt64) {
        guard !seen.covers(post: seq, ofRoom: roomID) else { return }
        seen.posts[roomID] = seq
        clearSoon()
    }

    func note(messages: Set<String>) {
        guard !messages.isSubset(of: seen.messages) else { return }
        seen.messages.formUnion(messages)
        clearSoon()
    }

    /// Opening a chat shows several messages at once, so they share one look
    /// at the notification centre.
    private func clearSoon() {
        guard clearing == nil else { return }
        clearing = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            guard let self else { return }
            clearing = nil
            await clearAlerts(seen)
        }
    }
}

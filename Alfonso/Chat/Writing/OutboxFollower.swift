import Foundation
import SignedKit

/// What has to happen for a message whether or not its chat is open: how it looked is kept for its row in the chat, and somebody who looks at
/// something else hears that it has stopped.
@MainActor
final class OutboxFollower {
    typealias Rules = SendingRules

    private let outbox: OutboxDriver
    private let store: SentMessageStore
    private let stopped: (StoppedMessageAlerts.Chat) -> Void
    private var listener: UUID?
    private var leftFor: [String: Rules.Address] = [:]
    private var stoppedBefore: Set<String> = []

    init(outbox: OutboxDriver, store: SentMessageStore, stopped: @escaping (StoppedMessageAlerts.Chat) -> Void) {
        self.outbox = outbox
        self.store = store
        self.stopped = stopped
        listener = outbox.observe { [weak self] in self?.hear($0) }
    }

    isolated deinit { if let listener { outbox.stopObserving(listener) } }

    private func hear(_ news: OutboxDriver.News) {
        guard news.isStart || !news.messages.isEmpty else { return }
        for message in outbox.messages() where news.messages.contains(message.id) {
            // Once it has left, it can be in the chat at any moment.
            if let chat = message.wentTo, leftFor[message.id] != chat {
                leftFor[message.id] = chat
                keep(message, for: chat)
            }
            guard case let .stopped(why, _, _) = message.state else {
                stoppedBefore.remove(message.id)
                continue
            }
            // One that has stopped in an earlier run of the app was told of then.
            guard stoppedBefore.insert(message.id).inserted, !news.isStart, why.isWorthAnAlert, let chat = chat(of: message) else { continue }
            stopped(chat)
        }
    }

    private func keep(_ message: Rules.Message, for chat: Rules.Address) {
        let look = outbox.about(message.id).flatMap { try? JSONDecoder().decode(SentLook.self, from: $0) } ?? SentLook()
        // Without a file and without a recording, the row in the chat looks the same from the list alone.
        guard !look.attachments.isEmpty || look.fromRecording else { return }
        let sent = SentMessage(id: message.id, photosID: message.firstID, text: message.text,
                               sentAt: Date(timeIntervalSince1970: Double(message.written) / 1000),
                               attachments: look.attachments, fromRecording: look.fromRecording)
        Task { [store] in await store.keep(sent, forSession: chat.session) }
    }

    private func chat(of message: Rules.Message) -> StoppedMessageAlerts.Chat? {
        let place = outbox.draft(of: message.to)
        switch message.to {
        case let .fonso(fonso, _): return .init(agentID: fonso, session: place?.id ?? "", computer: place?.computer)
        case .chat: return place.map { .init(agentID: nil, session: $0.id, computer: $0.computer) }
        case .room, .other: return nil
        }
    }
}

private extension SendingRules.Why {
    /// Not for what the person did themselves, nor for a message that may have arrived: "couldn't be sent" could be wrong.
    var isWorthAnAlert: Bool {
        switch self {
        case .takenBack, .mayHaveArrived: false
        default: true
        }
    }
}

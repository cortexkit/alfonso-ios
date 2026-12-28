import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// A sleep the test ends by hand. Like `Task.sleep`, it also ends when the
/// task waiting on it is cancelled, which is how the outbox cuts a wait short.
actor HeldSleep {
    private var waiters: [UUID: (duration: Duration, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var endedEarly: Set<UUID> = []
    private(set) var requested: [Duration] = []

    func sleep(_ duration: Duration) async {
        requested.append(duration)
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if endedEarly.remove(id) != nil {
                    continuation.resume()
                } else {
                    waiters[id] = (duration, continuation)
                }
            }
        } onCancel: {
            Task { await self.end(id) }
        }
    }

    private func end(_ id: UUID) {
        if let waiter = waiters.removeValue(forKey: id) {
            waiter.continuation.resume()
        } else {
            endedEarly.insert(id)
        }
    }

    /// How many sleeps of `duration` are under way.
    func waiting(for duration: Duration) -> Int {
        waiters.values.filter { $0.duration == duration }.count
    }

    /// Ends every sleep of `duration`.
    func end(_ duration: Duration) {
        for (id, waiter) in waiters where waiter.duration == duration {
            waiters[id] = nil
            waiter.continuation.resume()
        }
    }
}

/// Holds the first attempt until the test has delivered a wake to the outbox.
actor GatedOutboxSender: AlfonChatSender {
    private let sender: ScriptedSender
    private var firstAttempt: CheckedContinuation<Void, Never>?
    private(set) var clientMessageIDs: [String] = []

    init(_ script: [ScriptedSender.Answer]) { sender = ScriptedSender(script) }

    var isHeld: Bool { firstAttempt != nil }
    nonisolated func availability() async -> AlfonChatAvailability { .available }

    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID: String
    ) async throws -> EnqueueMessageOutcome {
        clientMessageIDs.append(clientMessageID)
        if clientMessageIDs.count == 1 {
            await withCheckedContinuation { firstAttempt = $0 }
        }
        return try await sender.send(message, attachments, clientMessageID: clientMessageID)
    }

    func releaseFirstAttempt() {
        firstAttempt?.resume()
        firstAttempt = nil
    }
}

/// Answers each send from a script, then delivers everything after it.
actor ScriptedSender: AlfonChatSender {
    enum Answer: Sendable {
        case outcome(EnqueueMessageOutcome)
        case failure(any Error)
    }

    private var script: [Answer]
    private(set) var sent: [String] = []
    /// The message id each attempt carried, in order.
    private(set) var clientMessageIDs: [String] = []

    init(_ script: [Answer]) {
        self.script = script
    }

    nonisolated func availability() async -> AlfonChatAvailability { .available }

    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID: String
    ) async throws -> EnqueueMessageOutcome {
        sent.append(message)
        clientMessageIDs.append(clientMessageID)
        guard !script.isEmpty else { return .delivered }
        switch script.removeFirst() {
        case let .outcome(outcome): return outcome
        case let .failure(error): throw error
        }
    }
}

@MainActor
final class OutboxTestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
final class OutboxEventLog {
    var events: [MessageOutbox.Event] = []
}

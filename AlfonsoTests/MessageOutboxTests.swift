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
private actor GatedOutboxSender: AlfonChatSender {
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

/// The outbox keeps a message the reader sent until the computer has it.
/// After a failed attempt, what it does depends on whether the failure shows
/// that nothing reached the computer, that the computer refused the message,
/// or that the message may have arrived.
@MainActor
@Suite(.serialized)
struct MessageOutboxTests: AsyncPredicateTestWaits, OutboxTestScheduling {
    private let session = "ses_outbox"
    private let retry = Duration.seconds(5)
    private let connectionFailure = UndispatchedCallError(
        ManagementCallError(message: "no dialable candidates"))
    private let refusal = ManagementCallError(
        message: "session.enqueue_user_message: invalid_request: bad part", code: "invalid_request")

    @Test func deletionHoldsQueuedTextAcrossFleetReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sleep = HeldSleep()
        let disk = OutboxPersistence(directory: root)
        let outbox = makeOutbox(sleep, OutboxTestClock(), persistence: disk)
        let old = ScriptedSender([.failure(connectionFailure)])
        let replacement = ScriptedSender([])
        let record = await send("keep this locally", on: outbox, sender: old, store: temporaryStore())
        try #require(await eventually { await sleep.waiting(for: retry) == 1 })
        try await outbox.refuseDeletedAccount()
        outbox.conversation(session, runsOn: "replacement")
        outbox.register(sender: replacement, session: session, computer: "replacement", route: .occipital)
        outbox.retryAllNow()
        #expect(outbox.visibleProblem(for: record.id)?.isAccountDeleted == true)
        #expect(!outbox.allowsSendingAgain(recordID: record.id))
        #expect(await replacement.sent.isEmpty)
        #expect(SendProblem.forError(UndispatchedCallError(FedFailure.accountDeleted), phoneIsOnline: true,
                                     at: Date()).isAccountDeleted)
    }

    /// An outbox with its own, empty `MessageDedupeEvidence` (the record of
    /// which conversations' dropped messages may be resent), unless `evidence`
    /// is given, so no test shares another's.
    private func makeOutbox(
        _ sleep: HeldSleep, _ clock: OutboxTestClock, persistence: OutboxPersistence? = nil,
        evidence: MessageDedupeEvidence = MessageDedupeEvidenceTests.fresh(),
        messageStopped: @escaping @MainActor (StoppedMessageAlerts.Chat) -> Void = { _ in }
    ) -> MessageOutbox {
        MessageOutbox(
            persistence: persistence, dedupeEvidence: evidence, messageStopped: messageStopped, retryInterval: retry,
            sleep: { await sleep.sleep($0) }, now: { clock.now })
    }

    /// `MessageDedupeEvidence` that marks this test's conversation as one
    /// whose dropped messages may be resent, as a receipt with a `duplicate`
    /// field would.
    private func evidenceOfRepeats() async -> MessageDedupeEvidence {
        let evidence = MessageDedupeEvidenceTests.fresh()
        await evidence.note(receiptShowsRepeats: true, session: session, computer: nil)
        return evidence
    }

    private func temporaryStore() -> SentMessageStore {
        SentMessageStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("outbox-records-\(UUID().uuidString)"))
    }

    @discardableResult
    private func send(
        _ text: String, on outbox: MessageOutbox, sender: ScriptedSender,
        store: SentMessageStore, attachments: [MessageAttachment] = []
    ) async -> SentMessage {
        let record = SentMessage(text: text)
        await store.append(record, forSession: session)
        outbox.enqueue(
            record: record, session: session, computer: nil, attachments: attachments,
            sender: sender, store: store, route: .occipital)
        return record
    }


    @Test func aWakeDuringAnAttemptRetriesWithoutSleeping() async {
        await checkWakeDuringAttempt(enqueueAnotherMessage: false)
    }

    @Test func enqueueDuringAnAttemptRetriesWithoutSleeping() async {
        await checkWakeDuringAttempt(enqueueAnotherMessage: true)
    }

    private func checkWakeDuringAttempt(enqueueAnotherMessage: Bool) async {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = GatedOutboxSender([.failure(connectionFailure)])
        let store = temporaryStore()
        let record = SentMessage(text: "first")
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: nil, attachments: [], sender: sender, store: store)
        #expect(await eventually { await sender.isHeld })

        if enqueueAnotherMessage {
            let next = SentMessage(text: "next")
            await store.append(next, forSession: session)
            outbox.enqueue(record: next, session: session, computer: nil, attachments: [], sender: sender, store: store)
        } else {
            outbox.retryAllNow()
        }
        await sender.releaseFirstAttempt()

        // The retry sleep is never released, so only a remembered wake can retry.
        #expect(await eventually { await sender.clientMessageIDs.count >= 2 },
                "The wake during the first attempt was lost before its retry wait")
    }

    @Test func aWakeDuringATransientRunnerRefusalIsConsumedWithoutShorteningEitherWait() async {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = MessageOutbox(persistence: nil, dedupeEvidence: MessageDedupeEvidenceTests.fresh(),
                                  retryInterval: .seconds(1), sleep: { await sleep.sleep($0) }, now: { clock.now })
        defer { outbox.stop() }
        let busy = FedManagementClient.moduleSource(for: FedOperation.sessionEnqueueUserMessage.rawValue,
            module: ChatRouting.readerModule).attributing(FedFailure.moduleError(code: "runner_refused",
                detail: .object(["class": .string("transient"), "retryAfterMs": .integer(30_000)])))
        let sender = GatedOutboxSender([.failure(busy), .failure(connectionFailure)])
        let store = temporaryStore()
        let record = SentMessage(text: "hello")
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: nil, attachments: [], sender: sender, store: store)
        #expect(await eventually { await sender.isHeld })
        outbox.retryAllNow()
        await sender.releaseFirstAttempt()

        #expect(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        outbox.retryAllNow()
        await drain()
        #expect(await sender.clientMessageIDs == [record.id])
        await sleep.end(.seconds(30))
        #expect(await eventually { await sleep.waiting(for: .seconds(1)) == 1 })
        #expect(await sender.clientMessageIDs == [record.id, record.id])
        await sleep.end(.seconds(1))
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await sender.clientMessageIDs == [record.id, record.id, record.id])
    }

    /// Every attempt to send a message carries the same id, the message
    /// record's, so the computer that receives it can tell a repeated attempt
    /// from a new message.
    @Test func everyAttemptCarriesTheMessagesOwnID() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(connectionFailure)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })
        await sleep.end(retry)
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await sender.clientMessageIDs == [record.id, record.id])
    }

    /// A message whose connection dropped mid-send is tried again under the
    /// same id when its conversation's computer is known to keep message ids.
    /// Its alert says the agent won't get the message twice.
    @Test func aDroppedSendIsTriedAgainWhenItsComputerRecognisesRepeats() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock, evidence: await evidenceOfRepeats())
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(FedFailure.disconnected)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())

        #expect(await eventually { await sleep.waiting(for: retry) == 1 },
                "a dropped send was not set to be tried again")
        #expect(outbox.standing(for: record.id)?.provablyUnsent == false,
                "a message that may have arrived was taken as never sent")
        clock.now = clock.now.addingTimeInterval(SendProblem.alertDelay)
        #expect(outbox.visibleProblem(for: record.id)?.title == "Connection dropped")

        await sleep.end(retry)
        #expect(await eventually { !outbox.holds(recordID: record.id) },
                "the next try never sent the dropped message")
        #expect(await sender.clientMessageIDs == [record.id, record.id])
    }

    /// The computer keeps a message's id for at least 48 hours. A dropped
    /// message older than `resendWindow` could be past that, so the outbox
    /// doesn't resend it by itself; it holds it for the reader instead.
    @Test func aDroppedSendOlderThanTheResendWindowIsHeld() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock, evidence: await evidenceOfRepeats())
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(connectionFailure), .failure(FedFailure.disconnected)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })

        clock.now = clock.now.addingTimeInterval(MessageOutbox.resendWindow)
        await sleep.end(retry)
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .uncertain },
                "a dropped send past the window was not held")
        await drain()
        #expect(await sender.sent.count == 2, "a dropped send past the window was sent again")
    }

    /// A message is provably unsent when every attempt failed before reaching
    /// the computer, even before its alert icon is due. A message with an
    /// attempt under way is not, because that attempt may reach the computer.
    @Test func aMessageIsProvablyUnsentOnlyWhileNoTryCouldHaveReachedTheComputer() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(connectionFailure)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })

        let standing = try #require(outbox.standing(for: record.id))
        #expect(standing.problem == nil, "the mark showed before it was due")
        #expect(standing.provablyUnsent, "a message that never left was not provably unsent")
    }

    @Test func aMessageThatCannotReachTheComputerIsKeptAndSentOnTheNextTry() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let log = OutboxEventLog()
        outbox.observe(session: session, owner: log) { log.events.append($0) }
        let sender = ScriptedSender([.failure(connectionFailure)])
        let store = temporaryStore()
        let record = await send("hello", on: outbox, sender: sender, store: store)

        #expect(await eventually { await sleep.waiting(for: retry) == 1 },
                "the failed message was not set to wait for its next try")
        #expect(await sender.sent == ["hello"])
        #expect(outbox.holds(recordID: record.id), "a message that never left was dropped")
        #expect(log.events.contains(.failed(.waiting)))
        #expect(await store.messages(forSession: session).first?.deliveredAt == nil)

        await sleep.end(retry)
        #expect(await eventually { !outbox.holds(recordID: record.id) },
                "the next try never sent the message")
        #expect(await sender.sent == ["hello", "hello"])
        #expect(await store.messages(forSession: session).first?.deliveredAt != nil,
                "the delivered message was not marked delivered")
        #expect(log.events.contains { event in
            if case .delivered(record.id, _) = event { return true }
            return false
        })
    }

    @Test func aRefusedMessageIsHeldAndNotTriedAgain() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(refusal)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())

        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .refused },
                "a refusal was not marked at once")
        await drain()
        #expect(await sender.sent == ["hello"], "a refused message was sent again")
        #expect(await sleep.waiting(for: retry) == 0, "a refused message waited for another try")
        #expect(outbox.holds(recordID: record.id))
    }

    @Test func aMessageThatMayHaveArrivedIsHeldUntilTheConversationShowsIt() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(FedFailure.disconnected)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())

        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .uncertain })
        await drain()
        #expect(await sender.sent == ["hello"], "a message that may have arrived was sent again")
        #expect(await sleep.waiting(for: retry) == 0)

        outbox.conversationShows(recordIDs: [record.id], in: session)
        #expect(!outbox.holds(recordID: record.id),
                "a message the conversation shows arrived was still held")
    }

    /// Messages to one agent go out in the order they were sent. A message
    /// that can't get through holds the ones behind it, which show its problem.
    @Test func laterMessagesWaitBehindOneThatCannotGetThrough() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        // Fails twice: once when first sent, and once more on the try the
        // second message's arrival starts.
        let sender = ScriptedSender([.failure(connectionFailure), .failure(connectionFailure)])
        let store = temporaryStore()
        let first = await send("first", on: outbox, sender: sender, store: store)
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })
        let second = await send("second", on: outbox, sender: sender, store: store)

        #expect(await eventually {
            let tries = await sender.sent.count
            let waits = await sleep.waiting(for: retry)
            return tries == 2 && waits == 1
        })
        #expect(await sender.sent == ["first", "first"], "a later message went out before an earlier one")

        clock.now = clock.now.addingTimeInterval(SendProblem.alertDelay)
        #expect(outbox.visibleProblem(for: second.id)?.title
                    == outbox.visibleProblem(for: first.id)?.title,
                "a message held behind a stuck one did not show why")

        outbox.conversationShows(recordIDs: [first.id], in: session)
        #expect(outbox.holds(recordID: first.id),
                "a message that never left was let go because a turn looked like it")

        await sleep.end(retry)
        #expect(await eventually { !outbox.holds(recordID: second.id) })
        #expect(await sender.sent == ["first", "first", "first", "second"])
    }

    /// A waiting message shows its mark `SendProblem.alertDelay` after it
    /// started waiting, when the alert timer wakes the screens. A timer that
    /// woke before then found nothing to show yet and set no further wake: its
    /// sleep was the time left cut to whole milliseconds, so the message never
    /// showed its mark.
    @Test func anAlertTimerThatWakesEarlyWakesTheScreensOnceTheMarkIsDue() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let log = OutboxEventLog()
        outbox.observe(session: session, owner: log) { log.events.append($0) }
        func changes() -> Int { log.events.filter { if case .changed = $0 { true } else { false } }.count }
        let sender = ScriptedSender([.failure(connectionFailure)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())
        let alert = Duration.seconds(SendProblem.alertDelay)
        #expect(await eventually { await sleep.waiting(for: alert) == 1 })
        let due = clock.now.addingTimeInterval(SendProblem.alertDelay)
        let before = changes()

        clock.now = due.addingTimeInterval(-0.0005)
        await sleep.end(alert)
        #expect(await eventually { await sleep.waiting(for: .milliseconds(1)) == 1 },
                "a timer that woke before the mark was due set no further wake")
        #expect(outbox.visibleProblem(for: record.id) == nil)

        clock.now = due
        await sleep.end(.milliseconds(1))
        #expect(await eventually { changes() > before }, "the screens were not woken once the mark was due")
        #expect(outbox.visibleProblem(for: record.id) != nil)
    }

    @Test func aRefusedMessageLetsTheNextOneGo() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(refusal)])
        let store = temporaryStore()
        let first = await send("first", on: outbox, sender: sender, store: store)
        let second = await send("second", on: outbox, sender: sender, store: store)

        #expect(await eventually { !outbox.holds(recordID: second.id) })
        #expect(await sender.sent == ["first", "second"])
        #expect(outbox.visibleProblem(for: first.id)?.kind == .refused)
    }

    @Test func aWaitingMessageIsMarkedOnlyAfterSixSeconds() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(connectionFailure)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })

        #expect(outbox.visibleProblem(for: record.id) == nil,
                "a message was marked the moment its first try failed")
        clock.now = clock.now.addingTimeInterval(SendProblem.alertDelay - 0.1)
        #expect(outbox.visibleProblem(for: record.id) == nil)
        clock.now = clock.now.addingTimeInterval(0.1)
        #expect(outbox.visibleProblem(for: record.id)?.kind == .waiting,
                "a message that couldn't get through for six seconds was not marked")
    }

    /// After a restart, a message that was waiting is sent, and one whose try
    /// was under way when the app closed is held: it may have arrived.
    @Test func aRestartSendsWhatWasWaitingAndHoldsWhatWasCutOff() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("outbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = OutboxPersistence(directory: directory)
        let sleep = HeldSleep()
        let clock = OutboxTestClock()

        let firstRun = makeOutbox(sleep, clock, persistence: persistence)
        let waiting = await send(
            "waiting", on: firstRun,
            sender: ScriptedSender([.failure(connectionFailure)]), store: temporaryStore())
        // Waits for the first run to be parked between attempts, not just for
        // the disk to say waiting: the save made at send time says waiting
        // too. Stopping before the failed attempt is saved would leave the
        // message on disk as mid-attempt, and the restart would hold it.
        #expect(await eventually {
            let parked = await sleep.waiting(for: retry) == 1
            let saved = await persistence.loadAll()
                .first { $0.message.recordID == waiting.id }?.message.phase
            return parked && saved == .pending
        }, "a waiting message was not kept on disk as waiting")
        firstRun.stop()

        await persistence.save(
            OutboxPersistence.Stored(
                recordID: "rec_cut_off", session: session, text: "cut off",
                createdAt: clock.now, attachments: [], phase: .dispatching, problem: nil,
                mayHaveArrived: nil, route: .occipital, lastAttemptRoute: .occipital),
            attachments: [])

        let sender = ScriptedSender([])
        let secondRun = makeOutbox(sleep, clock)
        defer { secondRun.stop() }
        await secondRun.start(persistence: persistence) { _, _ in sender }

        #expect(await eventually { await sender.sent == ["waiting"] },
                "a message left waiting was not sent after the restart")
        #expect(secondRun.visibleProblem(for: "rec_cut_off")?.kind == .uncertain,
                "a message cut off mid-send was not held after the restart")
        await drain()
        #expect(await !sender.sent.contains("cut off"), "a message cut off mid-send was sent again")
        #expect(await eventually {
            await persistence.loadAll().first { $0.message.recordID == waiting.id }?.message.phase == .accepted
        }, "a delivered message was not kept as accepted")
        secondRun.stop()
        let thirdSender = ScriptedSender([])
        let thirdRun = makeOutbox(HeldSleep(), clock)
        defer { thirdRun.stop() }
        await thirdRun.start(persistence: persistence) { _, _ in thirdSender }
        await drain()
        #expect(await thirdSender.sent.isEmpty, "an accepted or cut-off message was sent again after another restart")
        #expect(thirdRun.visibleProblem(for: "rec_cut_off")?.kind == .uncertain)
    }

    /// After a restart, a message whose attempt was under way when the app
    /// closed is sent again under its id, when its conversation's computer is
    /// known to keep message ids.
    @Test func aRestartSendsWhatWasCutOffWhenItsComputerRecognisesRepeats() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("outbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = OutboxPersistence(directory: directory)
        let clock = OutboxTestClock()
        await persistence.save(
            OutboxPersistence.Stored(
                recordID: "rec_cut_off", session: session, text: "cut off",
                createdAt: clock.now, attachments: [], phase: .dispatching, problem: nil,
                mayHaveArrived: nil, route: .occipital, lastAttemptRoute: .occipital),
            attachments: [])

        let sender = ScriptedSender([])
        let outbox = makeOutbox(HeldSleep(), clock, evidence: await evidenceOfRepeats())
        defer { outbox.stop() }
        await outbox.start(persistence: persistence) { _, _ in sender }

        #expect(await eventually { await sender.clientMessageIDs == ["rec_cut_off"] },
                "a message cut off mid-send was not sent again under its id")
        #expect(await eventually { !outbox.holds(recordID: "rec_cut_off") })
    }

    @Test func deletingAWaitingMessageStopsItsTries() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(connectionFailure)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })

        await outbox.delete(recordID: record.id)
        await sleep.end(retry)
        await drain()
        #expect(await sender.sent == ["hello"], "a deleted message was sent")
        #expect(!outbox.holds(recordID: record.id))
    }

    @Test func editingARefusedMessageGivesBackItsWordsAndAttachments() async throws {
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let attachment = MessageAttachment(mime: "image/png", filename: "a.png", data: Data([1, 2, 3]))
        let record = await send(
            "hello", on: outbox, sender: ScriptedSender([.failure(refusal)]),
            store: temporaryStore(), attachments: [attachment])
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .refused })

        let content = try #require(await outbox.takeForEditing(recordID: record.id))
        #expect(content.text == "hello")
        #expect(content.attachments.map(\.data) == [Data([1, 2, 3])])
        #expect(!outbox.holds(recordID: record.id))
    }

    // MARK: Editing a message that still waits

    private func words(_ result: MessageOutbox.WaitingForEditing) -> String? {
        if case let .taken(text, _) = result { text } else { nil }
    }

    private func stay(_ result: MessageOutbox.WaitingForEditing) -> ChatTakeBack.Stay? {
        if case let .stays(stay) = result { stay } else { nil }
    }

    @Test func aWaitingMessageComesBackAndTheOneBehindItGoesOut() async {
        let sleep = HeldSleep(), outbox = makeOutbox(sleep, OutboxTestClock())
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(connectionFailure)])
        let store = temporaryStore()
        let first = await send("first", on: outbox, sender: sender, store: store)
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })
        let second = await send("second", on: outbox, sender: sender, store: store)
        #expect(await eventually { await sender.sent == ["first", "first"] || outbox.canEditWaiting(recordID: first.id) })

        #expect(outbox.canEditWaiting(recordID: first.id) && outbox.canEditWaiting(recordID: second.id))
        #expect(words(await outbox.takeWaitingForEditing(recordID: first.id)) == "first")
        #expect(!outbox.holds(recordID: first.id))
        #expect(await eventually { await sender.sent.last == "second" })
        #expect(await sender.sent.filter { $0 == "first" }.count == 1, "the message was sent after it was taken back")
    }

    /// Only the end of a try says whether the computer has the message.
    @Test(arguments: [false, true])
    func aTryUnderWayDecidesFirst(arrives: Bool) async {
        let sleep = HeldSleep(), outbox = makeOutbox(sleep, OutboxTestClock())
        defer { outbox.stop() }
        let sender = GatedOutboxSender(arrives ? [] : [.failure(connectionFailure)])
        let record = SentMessage(text: "hello"), store = temporaryStore()
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: nil, attachments: [], sender: sender, store: store)
        #expect(await eventually { await sender.isHeld })

        let taking = Task { await outbox.takeWaitingForEditing(recordID: record.id) }
        #expect(await eventually { await sleep.waiting(for: .seconds(10)) == 1 })
        #expect(outbox.holds(recordID: record.id), "the message left before its try had ended")
        await sender.releaseFirstAttempt()
        let result = await taking.value
        if arrives {
            #expect(stay(result) == .delivered)
        } else {
            #expect(words(result) == "hello")
            #expect(!outbox.holds(recordID: record.id))
        }
        await drain()
        #expect(await sender.clientMessageIDs.count == 1)
    }

    @Test func aTryWithoutAnEndKeepsItsMessage() async {
        let sleep = HeldSleep(), outbox = makeOutbox(sleep, OutboxTestClock())
        defer { outbox.stop() }
        let sender = GatedOutboxSender([.failure(connectionFailure)])
        let record = SentMessage(text: "hello"), store = temporaryStore()
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: nil, attachments: [], sender: sender, store: store)
        #expect(await eventually { await sender.isHeld })

        let taking = Task { await outbox.takeWaitingForEditing(recordID: record.id) }
        #expect(await eventually { await sleep.waiting(for: .seconds(10)) == 1 })
        await sleep.end(.seconds(10))
        #expect(stay(await taking.value) == .unavailable)
        #expect(outbox.holds(recordID: record.id))
        await sender.releaseFirstAttempt()
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })
        await sleep.end(retry)
        #expect(await eventually { !outbox.holds(recordID: record.id) }, "the message doesn't go out any more")
    }

    /// Editing it could say the same thing twice.
    @Test func aMessageThatMayHaveArrivedIsNotOfferedForEditing() async {
        let sleep = HeldSleep(), outbox = makeOutbox(sleep, OutboxTestClock(), evidence: await evidenceOfRepeats())
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(FedFailure.indeterminateMutation)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })
        #expect(outbox.standing(for: record.id)?.provablyUnsent == false)
        #expect(!outbox.canEditWaiting(recordID: record.id))
        #expect(stay(await outbox.takeWaitingForEditing(recordID: record.id)) == .unavailable)
        #expect(outbox.holds(recordID: record.id))
        #expect(SendProblemCard.ActionKind.offered(for: .waiting, sendingAgainAllowed: false, canEditWaiting: true)
            == [.tryNow, .edit, .delete])
        #expect(SendProblemCard.ActionKind.offered(for: .waiting, sendingAgainAllowed: false) == [.tryNow, .delete])
    }

    // MARK: Telling the person that a message stopped

    @Test func onlyAMessageThatStoppedForGoodIsTold() async {
        var told: [StoppedMessageAlerts.Chat] = []
        func outcome(_ answers: [ScriptedSender.Answer], until: @escaping (MessageOutbox, SentMessage) -> Bool) async {
            told = []
            let outbox = makeOutbox(HeldSleep(), OutboxTestClock()) { told.append($0) }
            defer { outbox.stop() }
            let record = await send("hello", on: outbox, sender: ScriptedSender(answers), store: temporaryStore())
            #expect(await eventually { until(outbox, record) })
        }
        await outcome([.failure(refusal)]) { $0.visibleProblem(for: $1.id)?.kind == .refused }
        #expect(told == [.init(agentID: nil, session: session, computer: nil)])
        await outcome([.failure(FedFailure.indeterminateMutation)]) { $0.visibleProblem(for: $1.id)?.kind == .uncertain }
        #expect(told.isEmpty, "nobody knows whether it arrived")
        await outcome([.failure(connectionFailure)]) { $0.standing(for: $1.id)?.provablyUnsent == true }
        #expect(told.isEmpty, "it still goes out by itself")
        await outcome([]) { !$0.holds(recordID: $1.id) }
        #expect(told.isEmpty)
    }

    @Test func aMessageSentAgainAndRefusedAgainIsToldAgain() async {
        var told = 0
        let outbox = makeOutbox(HeldSleep(), OutboxTestClock()) { _ in told += 1 }
        defer { outbox.stop() }
        let sender = ScriptedSender([.failure(refusal), .failure(refusal)])
        let record = await send("hello", on: outbox, sender: sender, store: temporaryStore())
        #expect(await eventually { told == 1 })
        outbox.sendAgain(recordID: record.id)
        #expect(await eventually { told == 2 })
        await drain()
        #expect(await sender.sent.count == 2 && told == 2)
    }
}

/// What the reader is told about a message that hasn't got through, and what
/// the outbox does next, follow from what the failure proves.
struct SendProblemTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aSendProblemNamesItsComputer() {
        let failure = UndispatchedCallError(URLError(.notConnectedToInternet))
        let problem = SendProblem.forError(failure, phoneIsOnline: true, at: now, computerName: "home-server")
        #expect(problem.title == "Can't reach home-server")
        #expect(problem.explanation == "Your phone can't connect to home-server right now. It keeps trying, and the message sends when it gets through.")
        #expect(SendProblem.forOutcome(.notAuthorized, at: now, computerName: "work-server")?.explanation
            == "This Fonso's runner refused the message.")
        #expect(SendProblem.forError(ManagementCallError(message: "refused", code: "carrier_op_not_permitted"),
            phoneIsOnline: true, at: now, computerName: "work-server").explanation
            == "work-server isn't set up to take messages from this phone.")
        #expect(SendProblem.forError(AttachmentUploadError.rejected("attachment_type_refused"),
            phoneIsOnline: true, at: now, computerName: "work-server").explanation
            == "work-server refused the file (attachment_type_refused).")
    }

    @Test func whatAFailureProvesDecidesWhatHappensNext() {
        let cases: [(any Error, SendProblem.Kind)] = [
            (UndispatchedCallError(ManagementCallError(message: "no dialable candidates")), .waiting),
            (UndispatchedCallError(FedFailure.disconnected), .waiting),
            (HandshakePacingError(nanosUntilNextToken: 1), .waiting),
            (ManagementCallError(message: "warming", code: "fed_target_unavailable"), .waiting),
            (FedFailure.mutationNotSent(code: "fed_busy", message: "busy"), .waiting),
            (AttachmentUploadError.expired, .waiting),
            (AttachmentUploadError.rejected("attachment_digest_mismatch"), .waiting),
            (ManagementCallError(message: "bad part", code: "invalid_request"), .refused),
            (AttachmentUploadError.tooLarge(size: 30_000_000, maximum: 20_000_000), .refused),
            (AttachmentUploadError.rejected("attachment_type_refused"), .refused),
            (FedFailure.disconnected, .uncertain),
            (ManagementCallError(message: "reply could not be read"), .uncertain),
        ]
        for (error, kind) in cases {
            #expect(SendProblem.forError(error, phoneIsOnline: true, at: now).kind == kind,
                    "\(error) was not \(kind)")
        }
    }

    @Test func aChatWhoseFolderIsGoneSaysWhichOne() {
        func problem(_ more: [String: FedJSONValue]) -> SendProblem {
            let detail: FedJSONObject = [
                "class": .string("final"), "runnerCode": .string("invalid_params"), "cause": more["cause"] ?? .string("workdir_missing"),
                "path": more["path"] ?? .null,
            ]
            return SendProblem.forError(ManagementCallError(message: "no such folder", code: "runner_refused", detail: .object(detail)),
                                        phoneIsOnline: true, at: now, computerName: "Studio").namingAgent("Cedar")
        }
        let named = problem(["path": .string("/work/harbor")])
        #expect(named.kind == .triesEnded && named.title == "The chat's folder is gone")
        #expect(named.explanation == "This chat works in /work/harbor on Studio, and that folder isn't there any more. "
            + "Put it back, then send again. Your message stays here.")
        #expect(problem([:]).explanation.hasPrefix("This chat works in a folder on Studio"))
        #expect(problem(["cause": .string("else")]).title == "Couldn't be sent")

        // The computer had kept the message itself, and its list names only the reason.
        let kept = TranscriptQueuedSends.decode(["queuedSends": [[
            "clientMessageId": "c-1", "acceptedAtMs": 1, "state": "unsent", "reason": "runner_refused",
            "runnerCode": "invalid_params", "cause": "workdir_missing",
        ]]]).presentation(for: "c-1", agentName: "Cedar", computerName: "Studio", storedIDs: [], retried: [])
        #expect(kept?.text == "Didn't reach Cedar\nThis chat's folder on Studio isn't there any more. Put it back, then send again.")
        #expect(kept?.canSendAgain == true)
    }

    @Test func aTooLongMessageSaysSoAndByHowMuch() {
        func problem(_ detail: FedJSONValue?, text: String = "Hello") -> SendProblem {
            SendProblem.forError(ManagementCallError(message: "request exceeds 64 KiB", code: "invalid_request", detail: detail),
                                 phoneIsOnline: true, at: now, computerName: "Studio", text: text)
        }
        func tooLarge(_ bytes: Int, _ limit: Int) -> FedJSONValue {
            .object(["reason": .string("request_too_large"), "bytes": .integer(UInt64(bytes)), "maxBytes": .integer(UInt64(limit))])
        }
        let named = problem(tooLarge(1_200_000, 1_048_576))
        #expect(named.kind == .refused && named.title == "Too long")
        #expect(named.explanation == "This message has 1.2 MB, and Studio takes up to 1 MB. Put the text into a file and attach it.")
        #expect(problem(tooLarge(65_600, 65_536)).explanation
            == "This message has 65 KB, and Studio takes up to 64 KB. Put the text into a file and attach it.")
        // An older Chat Views gives the reason only in words, which the app doesn't read.
        let pasted = String(repeating: "error: \"no such file\"\n", count: 3_400)
        #expect(problem(nil, text: pasted).explanation
            == "This message has 84 KB, and Studio takes up to 64 KB. Put the text into a file and attach it.")
        // Any other reason keeps its own words.
        for other in [problem(nil), problem(.object(["reason": .string("bad_part")]), text: pasted), problem(tooLarge(10, 100))] {
            #expect(other.title == "Couldn't be sent")
        }
    }

    @Test func whatTheComputerAnsweredDecidesWhatHappensNext() {
        #expect(SendProblem.forOutcome(.delivered, at: now) == nil)
        #expect(SendProblem.forOutcome(.notSent, at: now)?.kind == .waiting)
        #expect(SendProblem.forOutcome(.notAuthorized, at: now)?.kind == .refused)
        #expect(SendProblem.forOutcome(
            .terminalFailure(code: "invalid_request", message: nil), at: now)?.kind == .refused)
        #expect(SendProblem.forOutcome(
            .terminalFailure(code: "unreadable_reply", message: nil), at: now)?.kind == .uncertain,
            "a reply the phone couldn't read was taken as a refusal")
    }

    @Test func anOfflinePhoneIsToldItIsOffline() {
        let failure = UndispatchedCallError(ManagementCallError(message: "no dialable candidates"))
        #expect(SendProblem.forError(failure, phoneIsOnline: false, at: now).title
                    == "No internet connection")
        #expect(SendProblem.forError(failure, phoneIsOnline: true, at: now).title
                    == "Can't reach the computer")
        #expect(SendProblem.forError(failure, phoneIsOnline: nil, at: now).title
                    == "Can't reach the computer")
    }

    /// The transport's own wording is kept for Details and never reaches the
    /// title or explanation.
    @Test func theTechnicalWordingStaysUnderDetails() {
        let raw = "no dialable candidates (relay: rendezvous connect failed: "
            + "upgradeFailed(urlErrorCode: Optional(-1009)) in phase connecting)"
        let errors: [any Error] = [
            UndispatchedCallError(ManagementCallError(message: raw)),
            ManagementCallError(message: raw),
            ManagementCallError(message: raw, code: "invalid_request"),
            FedFailure.disconnected,
        ]
        for error in errors {
            for online in [true, false] {
                let problem = SendProblem.forError(error, phoneIsOnline: online, at: now)
                let shown = problem.title + " " + problem.explanation
                for jargon in ["candidates", "Optional", "-1009", "invalid_request", "(", "_"] {
                    #expect(!shown.contains(jargon), "\(shown) shows \(jargon)")
                }
            }
        }
        let problem = SendProblem.forError(
            UndispatchedCallError(ManagementCallError(message: raw)), phoneIsOnline: false, at: now)
        #expect(problem.detail?.contains("-1009") == true, "Details lost the transport's wording")
    }

    @Test func refusalsShowOnlyAppWordingAndTheRefusalCode() throws {
        let sentence = "This conversation is sealed."
        let codes = ["conversation_sealed", "not_authorized", "enqueue_not_authorized", "invalid_request",
                     "client_message_id_conflict", "upload_too_large", "disk_floor", "destination_unsafe",
                     "upload_not_yours", "attachment_rejected"]
        for code in codes {
            let message = "session.enqueue_user_message: \(code): \(sentence)"
            let outcome = try #require(SendProblem.forOutcome(.terminalFailure(code: code, message: message), at: now))
            let error = SendProblem.forError(ManagementCallError(message: message, code: code), phoneIsOnline: true, at: now)
            for problem in [outcome, error] {
                #expect(problem.kind == .refused, "\(code)")
                #expect(!problem.title.contains(sentence), "\(code)")
                #expect(!problem.explanation.contains(sentence), "\(code)")
                #expect(problem.detail == code, "\(code)")
                if code == "conversation_sealed" {
                    #expect(problem.explanation == "The computer refused this message.")
                }
            }
        }
        for (code, permanent) in [("too_many_files", false), ("forbidden", true)] {
            let problem = SendProblem.forError(ManagementCallError(message: sentence, isPermanent: permanent, code: code),
                                               phoneIsOnline: true, at: now)
            #expect(problem.kind == .refused, "\(code)")
            #expect(!problem.title.contains(sentence), "\(code)")
            #expect(!problem.explanation.contains(sentence), "\(code)")
            #expect(problem.detail == code, "\(code)")
        }
        let released = SendProblem.forError(ManagementCallError(message: sentence, code: "session_released"),
                                            phoneIsOnline: true, at: now)
        let host = try #require(SendProblem.forOutcome(.hostRefused(cause: sentence), at: now))
        for problem in [released, host] {
            #expect(problem.kind == .refused)
            #expect(!problem.title.contains(sentence))
            #expect(!problem.explanation.contains(sentence))
            #expect(problem.detail == nil)
        }
    }

    @Test func aPermanentRunnerRefusalUsesThePhonesWording() {
        let error = FedFailure.moduleError(code: "runner_refused", message: "The session has ended.",
                                           detail: .object(["class": .string("final")]))
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: now, route: .occipital)
        #expect(problem.kind == .refused)
        #expect(problem.explanation == "This Fonso's runner refused the message.")
        #expect(problem.detail == "runner_refused")
    }

    /// A message whose id the computer already holds for different content is
    /// refused with words that tell the reader how to send it, not with the
    /// computer's own error text, which names the wire field.
    @Test func aConflictingIDIsRefusedInPlainWords() {
        let conflict = SendProblem.forError(
            ManagementCallError(
                message: "clientMessageId was already used for different text or attachments",
                code: "client_message_id_conflict"),
            phoneIsOnline: true, at: now)
        #expect(conflict.kind == .refused)
        #expect(!conflict.explanation.contains("clientMessageId"))
        #expect(conflict.explanation.contains("Edit it"))
    }
}

/// Tests of when the chat's screen draws a message this phone sent beside
/// the messages the computer holds.
@MainActor
struct MarkedRecordTimelineTests: AsyncPredicateTestWaits {
    /// A message the outbox still holds stays in view even when it is older than
    /// what is stored and even beside a stored message with the same words and
    /// another id. The list's own message under its id replaces it in one row.
    @Test func aHeldMessageStaysInViewUntilTheListHasItByItsID() async throws {
        let session = "held-rows-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("held-rows-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SentMessageStore(directory: root.appendingPathComponent("sent"))
        let persistence = OutboxPersistence(directory: root.appendingPathComponent("outbox"))
        let sleep = HeldSleep()
        let outbox = MessageOutbox(persistence: persistence, retryInterval: .seconds(60), sleep: { await sleep.sleep($0) })
        defer { outbox.stop() }
        let held = SentMessage(id: "phone-held-1", text: "still mine", sentAt: Date(timeIntervalSince1970: 100))
        let unheld = SentMessage(id: "phone-unheld-old", text: "long ago", sentAt: Date(timeIntervalSince1970: 50))
        await store.append(held, forSession: session)
        await store.append(unheld, forSession: session)
        let offline = UndispatchedCallError(ManagementCallError(message: "no dialable candidates"))
        outbox.enqueue(record: held, session: session, computer: nil, attachments: [],
            sender: ScriptedSender([.failure(offline)]), store: store, route: .occipital)
        try #require(await eventually { await sleep.waiting(for: .seconds(60)) == 1 && outbox.holds(recordID: held.id) })

        let computer = ChatListComputer([
            .person("still mine", message: 1, id: "other-phone-message"), .chat(isWorking: false),
        ])
        let screen = try ChatScreenSupport.makeScreen(client: computer, session: session, store: store, outbox: outbox)
        let chat = screen.controller
        defer {
            chat.invalidateSessionRoute()
            screen.window.isHidden = true
            screen.window.rootViewController = nil
        }
        await chat.sentReadTask?.value
        let heldRowID = AlfonChatEntry.sentID(held.id)
        let otherRowID = AlfonChatEntry.sentID("other-phone-message")
        try #require(await ChatScreenSupport.eventually {
            chat.list.hasAnswered && !chat.isPreparingRows
                && chat.drawnRows.contains { $0.id == otherRowID }
                && chat.drawnRows.contains { $0.sentRecord?.id == held.id }
        })
        #expect(chat.drawnRows.compactMap { $0.sentRecord?.id } == [held.id])
        #expect(chat.drawnRows.filter { $0.id == heldRowID }.count == 1)
        let otherIndex = try #require(chat.drawnRows.firstIndex { $0.id == otherRowID })
        let heldIndex = try #require(chat.drawnRows.firstIndex { $0.id == heldRowID })
        #expect(otherIndex < heldIndex)

        computer.put(.person(held.text, message: 2, id: held.id))
        try #require(await ChatScreenSupport.eventually {
            chat.drawnRows.contains { entry in
                if case .turn = entry { return entry.id == heldRowID }
                return false
            }
        })
        #expect(chat.drawnRows.filter { $0.id == heldRowID }.count == 1)
        #expect(chat.drawnRows.filter { $0.id == otherRowID }.count == 1)
        #expect(chat.drawnRows.allSatisfy { $0.sentRecord == nil })
    }
}

/// What the phone learns from receipts about whether a conversation's computer
/// recognises a repeated message.
struct MessageDedupeEvidenceTests {
    /// A record kept in a UserDefaults suite of its own, so each test starts
    /// empty.
    static func fresh() -> MessageDedupeEvidence {
        let suite = "MessageDedupeEvidenceTests.\(UUID().uuidString)"
        return MessageDedupeEvidence(defaults: UserDefaults(suiteName: suite)!)
    }

    /// Only a receipt carrying `duplicate`, true or false, shows repeats.
    @Test func onlyAReceiptCarryingDuplicateShowsRepeats() {
        #expect(MessageDedupeEvidence.showsRepeats(["ok": true, "duplicate": false]))
        #expect(MessageDedupeEvidence.showsRepeats(["ok": true, "duplicate": true]))
        #expect(!MessageDedupeEvidence.showsRepeats(["ok": true, "effectId": "eff_1"]))
        #expect(!MessageDedupeEvidence.showsRepeats(["ok": true, "duplicate": "false"]))
    }

    @Test func aReceiptShowingRepeatsConfirmsItsConversation() async {
        let evidence = Self.fresh()
        await evidence.note(receiptShowsRepeats: true, session: "ses_a", computer: "studio")
        #expect(await evidence.confirms(session: "ses_a", computer: "studio"))
        let otherConversation = await evidence.confirms(session: "ses_b", computer: "studio")
        #expect(!otherConversation, "one conversation's receipt confirmed another")
    }

    /// A receipt without `duplicate`, as from a computer moved back to a
    /// version that ignores message ids, withdraws the conversation's record.
    @Test func aReceiptWithoutDuplicateWithdrawsIt() async {
        let evidence = Self.fresh()
        await evidence.note(receiptShowsRepeats: true, session: "ses_a", computer: "studio")
        await evidence.note(receiptShowsRepeats: false, session: "ses_a", computer: "studio")
        let stillConfirmed = await evidence.confirms(session: "ses_a", computer: "studio")
        #expect(!stillConfirmed)
    }

    /// The record is kept on disk, so a dropped first message after a
    /// relaunch is still resent.
    @Test func evidenceOutlivesTheApp() async throws {
        // Two handles on one defaults domain, as two launches would have.
        let suite = "MessageDedupeEvidenceTests.\(UUID().uuidString)"
        await MessageDedupeEvidence(defaults: try #require(UserDefaults(suiteName: suite)))
            .note(receiptShowsRepeats: true, session: "ses_a", computer: "studio")
        let relaunched = MessageDedupeEvidence(defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(await relaunched.confirms(session: "ses_a", computer: "studio"))
    }
}

@MainActor
struct MessageOutboxRouteTests: AsyncPredicateTestWaits, OutboxTestScheduling {
    @Test func oldReaderEvidenceCannotAuthorizeAnUncertainOccipitalResend() async throws {
        let name = "old-reader-evidence-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        defaults.set(["computer\u{1}same\u{1}thalamus": Date().timeIntervalSince1970], forKey: "messageDedupeEvidenceByComputer")
        let evidence = MessageDedupeEvidence(defaults: defaults)
        #expect(await evidence.confirms(session: "same", computer: "computer", route: .occipital) == false)
        let script = ScriptedSender([.failure(FedFailure.disconnected)])
        let outbox = MessageOutbox(dedupeEvidence: evidence)
        defer { outbox.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("old-reader-outbox-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = SentMessage(text: "uncertain send")
        outbox.enqueue(record: record, session: "same", computer: "computer", attachments: [],
                       sender: RouteScriptSender(route: .occipital, base: script),
                       store: SentMessageStore(directory: directory), route: .occipital)
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .uncertain })
        #expect(await script.clientMessageIDs == [record.id])
        await evidence.note(receiptShowsRepeats: true, session: "same", computer: "computer", route: .occipital)
        #expect(await evidence.confirms(session: "same", computer: "computer", route: .occipital))
    }

    @Test func thePrivateWorkerPinsItsAttemptRouteBeforePersistingAndDispatching() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Chat/MessageOutbox.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func run(_ lane: Lane) async"))
        let end = try #require(source.range(of: "private func nextInLine(", range: start.upperBound..<source.endIndex))
        let worker = String(source[start.lowerBound..<end.lowerBound])
        let stamped = try #require(worker.range(of: "entry.lastAttemptRoute = resolved.route"))
        let persisted = try #require(worker.range(of: "await persist(entry, as: .dispatching).value"))
        let dispatched = try #require(worker.range(of: "try await resolved.sender.send("))
        #expect(stamped.lowerBound < persisted.lowerBound && persisted.lowerBound < dispatched.lowerBound)
        #expect(worker.contains("entry.mayHaveArrived, entry.lastAttemptRoute != resolved.route"))
        #expect(source.contains("dedupeEvidence.confirms(session: entry.session, computer: entry.computer, route: entry.route)"))
    }

    @Test func thePinnedNoRunnerModuleErrorAlsoWaitsOnTheLiveFedErrorPath() async throws {
        struct Refusal: Decodable { let code: String; let message: String; let detail: FedJSONValue }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-reader-no-runner-v1/04-head-send.refusal.json")
        let refusal = try JSONDecoder().decode(Refusal.self, from: Data(contentsOf: file))
        let error = FedFailure.moduleError(code: refusal.code, message: "Changed wording must not decide retry", detail: refusal.detail)
        #expect(error.managementRouteHint == .runner(nil))
        let sleep = HeldSleep()
        let script = ScriptedSender([.failure(error)])
        let sender = SessionRouteSender(base: RouteScriptSender(route: .occipital, base: script), route: .occipital, lifetime: SessionRouteLifetime())
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh(), retryInterval: .seconds(5), sleep: { await sleep.sleep($0) })
        defer { outbox.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-live-refusal-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = SentMessage(text: "still waiting")
        outbox.enqueue(record: record, session: "moving", computer: nil, attachments: [], sender: sender, store: SentMessageStore(directory: directory), route: .occipital)
        #expect(await eventually { await sleep.waiting(for: .seconds(5)) == 1 })
        #expect(outbox.routeNeeds.first?.waiting == true)
        #expect(outbox.standing(for: record.id)?.provablyUnsent == true)
        #expect(await script.clientMessageIDs == [record.id])
    }



    @Test func legacyRepeatEvidenceIsDiscarded() async {
        let name = "legacy-route-evidence-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        defaults.set(["computer\u{1}session": Date().timeIntervalSince1970], forKey: "messageDedupeEvidenceByComputer")
        let evidence = MessageDedupeEvidence(defaults: defaults)
        #expect(await evidence.confirms(session: "session", computer: "computer", route: nil) == false)
        #expect(await evidence.confirms(session: "session", computer: "computer", route: .occipital) == false)
    }

    @Test func aProvablyUnsentEntryFollowsTheNewRouteUnderItsOriginalId() async throws {
        let sleep = HeldSleep()
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh(), retryInterval: .seconds(5), sleep: { await sleep.sleep($0) })
        defer { outbox.stop() }
        let core = ScriptedSender([.failure(UndispatchedCallError(SessionRoutePending()))])
        let occipital = ScriptedSender([])
        let record = SentMessage(text: "not delivered yet")
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("outbox-unsent-route-\(UUID())"))
        outbox.enqueue(record: record, session: "moving", computer: nil, attachments: [], sender: core, store: store)
        #expect(await eventually { await sleep.waiting(for: .seconds(5)) == 1 })
        outbox.register(sender: RouteScriptSender(route: .occipital, base: occipital), session: "moving", computer: nil, route: .occipital)
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await occipital.clientMessageIDs == [record.id])
    }
}

private struct RouteScriptSender: AlfonChatSender {
    let route: SessionRoute
    let base: ScriptedSender
    func routed(to route: SessionRoute, harness: String?) -> (any AlfonChatSender)? { route == self.route ? self : nil }
    func resolvedSender() async -> ResolvedChatSender? { ResolvedChatSender(route: route, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        try await base.send(text, attachments, clientMessageID: clientMessageID)
    }
}

private struct RouteReceiptClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        Data(#"{"ok":true,"duplicate":true}"#.utf8)
    }
}

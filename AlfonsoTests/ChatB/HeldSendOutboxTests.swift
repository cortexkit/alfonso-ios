import Foundation
import QuartzCore
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

private actor HeldPayloadSender: AlfonChatSender {
    struct Attempt: Sendable {
        let id: String
        let text: String
        let attachments: [MessageAttachment]
    }
    private(set) var attempts: [Attempt] = []
    private let fails: Bool
    init(fails: Bool = false) { self.fails = fails }
    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    nonisolated func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        attempts.append(.init(id: clientMessageID, text: text, attachments: attachments))
        if fails { throw UndispatchedCallError(ManagementCallError(message: "disconnected")) }
        return .delivered
    }
}

@MainActor
struct HeldSendOutboxTests: AsyncPredicateTestWaits {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("held-outbox-\(UUID().uuidString)")
    }
    private let attachment = MessageAttachment(mime: "application/pdf", filename: "note.pdf", data: Data("original PDF bytes".utf8))

    private func record() -> SentMessage {
        SentMessage(text: "Please read the attachment", attachments: [
            SentAttachment(filename: "note.pdf", mime: "application/pdf", encodedByteCount: attachment.data.count, thumbnail: nil)
        ])
    }

    @Test func receiptArchiveSurvivesRelaunchAndNeverDispatchesItself() async throws {
        let persistence = OutboxPersistence(directory: directory())
        let store = SentMessageStore(directory: directory())
        let sender = HeldPayloadSender()
        let first = MessageOutbox(persistence: persistence)
        defer { first.stop() }
        let record = record()
        _ = await store.append(record, forSession: "s")
        first.enqueue(record: record, session: "s", computer: nil, attachments: [attachment],
            sender: sender, store: store, route: .occipital)
        #expect(await eventually { await persistence.loadAll().contains { $0.message.phase == .accepted } })
        #expect(await sender.attempts.count == 1)
        first.retryAllNow()
        let restored = MessageOutbox(persistence: persistence)
        defer { restored.stop() }
        await restored.start(persistence: persistence, makeSender: { _, _ in sender })
        restored.retryAllNow()
        #expect(restored.canSendHeldAgain(record))
        #expect(await sender.attempts.count == 1)
        let saved = try #require(await persistence.loadAll().first)
        #expect(saved.attachments?.first?.data == attachment.data)
    }

    @Test func explicitSendAgainMintsNewIdCopiesAllPayloadAndConsumesOldAction() async throws {
        let persistence = OutboxPersistence(directory: directory())
        let store = SentMessageStore(directory: directory())
        let sender = HeldPayloadSender()
        let clock = OutboxTestClock()
        let record = record()
        await store.append(record, forSession: "s")
        await persistence.save(.init(recordID: record.id, session: "s", text: record.text, createdAt: clock.now,
            attachments: [.init(filename: attachment.filename, mime: attachment.mime)], phase: .accepted,
            problem: nil, mayHaveArrived: false, route: .occipital, seenHeld: true), attachments: [attachment])
        let outbox = MessageOutbox(persistence: persistence, now: { clock.now })
        defer { outbox.stop() }
        await outbox.start(persistence: persistence, makeSender: { _, _ in sender })
        #expect(await sender.attempts.isEmpty)
        let records = try #require(await outbox.sendHeldAgain(record: record, session: "s", computer: nil, sender: sender, store: store))
        let replacement = try #require(records.last)
        #expect(replacement.id != record.id)
        #expect(replacement.text == record.text && replacement.attachments == record.attachments)
        #expect(await eventually { await sender.attempts.count == 1 })
        let attempt = try #require(await sender.attempts.first)
        #expect(attempt.id == replacement.id && attempt.text == record.text)
        #expect(attempt.attachments.count == 1)
        #expect(attempt.attachments.first?.data == attachment.data)
        #expect(attempt.attachments.first?.filename == attachment.filename)
        #expect(attempt.attachments.first?.mime == attachment.mime)
        #expect(!outbox.canSendHeldAgain(record))
        #expect(await outbox.sendHeldAgain(record: record, session: "s", computer: nil, sender: sender, store: store) == nil)
        #expect(await eventually {
            await persistence.loadAll().contains { $0.message.recordID == record.id && $0.attachments?.isEmpty == true && $0.message.resendUsed == true }
        })
        let relaunched = MessageOutbox(persistence: persistence, now: { clock.now })
        defer { relaunched.stop() }
        await relaunched.start(persistence: persistence, makeSender: { _, _ in sender })
        #expect(!relaunched.canSendHeldAgain(record))
        #expect(relaunched.heldSendRetries.contains(record.id))
        #expect(await sender.attempts.count == 1)
    }

    @Test(arguments: ["stored-row", "left-list", "48-hour-cap", "truncated"])
    func archiveHasExplicitEndsButTruncationIsNotAnEnd(_ end: String) async throws {
        let persistence = OutboxPersistence(directory: directory())
        let clock = OutboxTestClock()
        let record = record()
        let sender = HeldPayloadSender()
        await persistence.save(.init(recordID: record.id, session: "s", text: record.text, createdAt: clock.now,
            attachments: [.init(filename: attachment.filename, mime: attachment.mime)], phase: .accepted,
            problem: nil, mayHaveArrived: false, route: .occipital, seenHeld: true), attachments: [attachment])
        let outbox = MessageOutbox(persistence: persistence, now: { clock.now })
        defer { outbox.stop() }
        await outbox.start(persistence: persistence, makeSender: { _, _ in sender })
        if end == "48-hour-cap" { clock.now += 48 * 60 * 60 }
        let held = TranscriptQueuedSends(entries: end == "48-hour-cap" ? [
            .init(clientMessageId: record.id, acceptedAtMs: 0, state: "unsent")
        ] : [], truncated: end == "truncated")
        outbox.reconcileAcceptedPayloads(session: "s", held: held, storedIDs: end == "stored-row" ? [record.id] : [])
        if end == "truncated" {
            #expect(outbox.canSendHeldAgain(record))
            #expect(await persistence.loadAll().count == 1)
        } else {
            #expect(await eventually { await persistence.loadAll().isEmpty })
            #expect(!outbox.canSendHeldAgain(record))
        }
        #expect(await sender.attempts.isEmpty)
    }

    @Test func unavailableAttachmentsNeverOfferAPartialSend() async {
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let sender = HeldPayloadSender()
        #expect(!outbox.canSendHeldAgain(record()))
        #expect(await outbox.sendHeldAgain(record: record(), session: "s", computer: nil,
            sender: sender, store: SentMessageStore(directory: directory())) == nil)
        #expect(await sender.attempts.isEmpty)
    }

    @Test func liveAcceptanceStopsOrdinaryRetriesWhenTheSendReceiptWasLost() async throws {
        let persistence = OutboxPersistence(directory: directory())
        let record = record()
        let sleep = HeldSleep()
        let sender = HeldPayloadSender(fails: true)
        let outbox = MessageOutbox(persistence: persistence, sleep: { await sleep.sleep($0) })
        defer { outbox.stop() }
        outbox.enqueue(record: record, session: "s", computer: nil, attachments: [attachment], sender: sender,
            store: SentMessageStore(directory: directory()), route: .occipital)
        #expect(await eventually { await sender.attempts.count == 1 })
        outbox.reconcileAcceptedPayloads(session: "s", held: .init(entries: [
            .init(clientMessageId: record.id, acceptedAtMs: 1, state: "unsent")
        ]), storedIDs: [])
        outbox.retryAllNow()
        #expect(!outbox.holds(recordID: record.id))
        #expect(outbox.canSendHeldAgain(record))
        #expect(await eventually { await persistence.loadAll().contains { $0.message.phase == .accepted } })
        #expect(await sender.attempts.count == 1)
    }
}

private actor HeldAcceptanceReceiptSender: AlfonChatSender {
    private var receipt: CheckedContinuation<EnqueueMessageOutcome, Never>?
    private(set) var sentIDs: [String] = []

    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        sentIDs.append(clientMessageID)
        if sentIDs.count == 1 { return await withCheckedContinuation { receipt = $0 } }
        return .delivered
    }
    func releaseReceipt() {
        receipt?.resume(returning: .delivered)
        receipt = nil
    }
}

extension HeldSendOutboxTests {
    @Test func queuedListBeforeReceiptAcceptsTheTrackerExactlyOnce() async throws {
        try await assertAcceptanceRace(transcriptFirst: true, stored: false)
    }

    @Test func receiptBeforeQueuedListAcceptsTheTrackerExactlyOnce() async throws {
        try await assertAcceptanceRace(transcriptFirst: false, stored: false)
    }

    @Test func storedUserRowBeforeReceiptAcceptsTheTrackerExactlyOnce() async throws {
        try await assertAcceptanceRace(transcriptFirst: true, stored: true)
    }

    private func assertAcceptanceRace(transcriptFirst: Bool, stored: Bool) async throws {
        let session = "acceptance-race-\(UUID())"
        let store = SentMessageStore(directory: directory())
        let sender = HeldAcceptanceReceiptSender()
        let outbox = MessageOutbox()
        defer {
            outbox.stop()
            Task { await sender.releaseReceipt() }
        }
        let record = record()
        _ = await store.append(record, forSession: session)
        let tracker = ThinkingSendTracker.session(session, computer: nil, outbox: outbox)
        let log = OutboxEventLog()
        var trackerAcceptances: [String] = []
        tracker.observe(owner: log) { event in
            if case let .accepted(id, _) = event { trackerAcceptances.append(id) }
        }
        outbox.observe(session: session, owner: log) { log.events.append($0) }
        tracker.tapped(id: record.id, at: CACurrentMediaTime(), connection: "test-thalamus", busy: false)
        outbox.enqueue(record: record, session: session, computer: nil, attachments: [attachment],
                       sender: sender, store: store, route: .occipital)
        try #require(await eventually { await sender.sentIDs == [record.id] })
        let held = TranscriptQueuedSends(entries: stored ? [] : [
            .init(clientMessageId: record.id, acceptedAtMs: 1, state: "queued")
        ])
        let storedIDs: Set<String> = stored ? [record.id] : []
        if transcriptFirst {
            outbox.reconcileAcceptedPayloads(session: session, held: held, storedIDs: storedIDs)
        } else {
            await sender.releaseReceipt()
        }
        try #require(await eventually { trackerAcceptances == [record.id] },
                     "the first acceptance proof never reached the thinking tracker")
        let firstDelivery = try #require(log.events.compactMap { event -> SentMessage? in
            guard case let .delivered(id, records) = event, id == record.id else { return nil }
            return records.first { $0.id == id }
        }.first)
        #expect(firstDelivery.deliveredAt != nil)
        #expect(!outbox.holds(recordID: record.id))
        if !stored {
            #expect(held.presentation(for: record.id, agentName: "Canary Head", storedIDs: [], retried: []) == nil)
            #expect(outbox.canSendHeldAgain(firstDelivery))
        } else {
            #expect(!outbox.canSendHeldAgain(firstDelivery))
        }

        // The next send is a barrier: it can finish only after the first
        // receipt has returned through the real outbox's serial worker.
        let barrier = SentMessage(text: "After the accepted message")
        _ = await store.append(barrier, forSession: session)
        outbox.enqueue(record: barrier, session: session, computer: nil, attachments: [],
                       sender: sender, store: store, route: .occipital)
        if transcriptFirst { await sender.releaseReceipt() }
        else { outbox.reconcileAcceptedPayloads(session: session, held: held, storedIDs: storedIDs) }
        try #require(await eventually {
            log.events.contains { if case .delivered(barrier.id, _) = $0 { return true }; return false }
        })
        #expect(trackerAcceptances == [record.id])
        #expect(log.events.filter { if case .delivered(record.id, _) = $0 { return true }; return false }.count == 1)
        #expect(await store.messages(forSession: session).first { $0.id == record.id }?.deliveredAt == firstDelivery.deliveredAt)
        #expect(tracker.wait?.id == record.id && tracker.wait?.acceptedAt != nil)
        tracker.firstWords(id: record.id)
    }
}

@MainActor
extension HeldSendOutboxTests: OutboxTestScheduling {
    @Test func stoppedRunReceiptsStayManualThroughTheListEntries() async throws {
        for (sample, code) in [("03-unsent-output-limit", "output_limit"), ("04-unsent-tool-loop", "tool_loop")] {
            let data = try RunStoppedSamples.data(sample)
            let raw = try RunStoppedSamples.result(data)
            let held = ChatTranscriptFixture.queuedSends(from: raw)
            #expect(held.entries == TranscriptQueuedSends.decode(raw).entries)
            #expect(held.entries.count == 1)
            let receipt = try #require(held.entries.first)
            #expect(receipt.state == "unsent" && receipt.reason == "error")
            #expect(receipt.runnerCode == code)
            #expect(receipt.retryAfterMs == nil)
            #expect(receipt.accountRetryAt() == nil)

            let original = SentMessage(id: receipt.clientMessageId, text: "Please send the summary.")
            let store = SentMessageStore(directory: directory())
            await store.append(original, forSession: "s")
            let sender = HeldPayloadSender()
            let sleep = HeldSleep()
            let ended = Date(timeIntervalSince1970: Double(try #require(receipt.endedAtMs)) / 1000)
            let clock = OutboxTestClock()
            clock.now = ended
            let outbox = MessageOutbox(sleep: { await sleep.sleep($0) }, now: { clock.now })
            defer { outbox.stop() }
            outbox.reconcileAccountWaits(session: "s", held: held, records: [original], storedIDs: [],
                computer: nil, sender: sender, store: store)
            await drain()

            let waiting = ChatTranscriptFixture.waitingSamples(from: raw, text: original.text)
            let drawn = try await ChatScreenSupport.drawnRows(
                waiting, sent: [original], outbox: outbox, session: "s",
                until: { chat in chat.drawnRows.contains { entry in
                if case .heldSend = entry { return true }
                return false
            } })
            #expect(drawn.filter { $0.sentRecord != nil } == [
                .heldSend(original, .init(text: "Didn't reach Sable", canSendAgain: true, isUnsent: true)),
            ])
            // A later check, after any account wait could have ended, still never sends it.
            clock.now = ended.addingTimeInterval(60 * 60)
            await drain()
            #expect(await sleep.requested.isEmpty)
            #expect(await sender.attempts.isEmpty)
            #expect(await store.messages(forSession: "s") == [original])
        }
    }

    @Test func queuedCapacityWaitShowsResendTimeWithoutSendAgain() throws {
        let data = try CapacityWaitSamples.data("04-queued-unsent.json")
        let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let held = ChatTranscriptFixture.queuedSends(from: raw)
        let receipt = try #require(held.entries.first)
        let ended = Date(timeIntervalSince1970: 1_767_225_605)
        let due = ended.addingTimeInterval(60)
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        let time = formatter.string(from: due)
        let explanation = "The Fonso's account is busy with other replies. This message goes out at \(time) if this chat is open then, or when you open it later."

        let presentation = try #require(held.presentation(for: "q1", agentName: "Ada", storedIDs: [], retried: []))
        #expect(presentation.text == "Waiting for an account\n" + explanation)
        #expect(!presentation.canSendAgain && !presentation.isUnsent)
        #expect(receipt.accountRetryAt() == due)
        #expect(presentation.problem?.kind == .waiting)
        #expect(presentation.problem?.since == ended)
    }

    @Test(arguments: ["05-queued-limit.json", "06-queued-selection.json", "04-queued-unsent.json"])
    func queuedAccountWaitResendsOnceWithNewIdAndSurvivesRereads(_ sample: String) async throws {
        let isCapacityWait = sample == "04-queued-unsent.json"
        let data = try isCapacityWait ? CapacityWaitSamples.data(sample) : AccountWaitSamples.data(sample)
        let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let held = ChatTranscriptFixture.queuedSends(from: raw)
        let receipt = try #require(held.entries.first)
        let seconds: TimeInterval = switch sample {
        case "05-queued-limit.json": 120
        case "04-queued-unsent.json": 60
        default: 30
        }
        let ended = Date(timeIntervalSince1970: 1_767_225_605)
        let due = ended.addingTimeInterval(seconds)
        let clock = OutboxTestClock()
        clock.now = ended
        let sleep = HeldSleep()
        let persistence = OutboxPersistence(directory: directory())
        let storeRoot = directory()
        let store = SentMessageStore(directory: storeRoot)
        var original = SentMessage(id: receipt.clientMessageId, text: "The same words")
        original.attachments = record().attachments
        await store.append(original, forSession: "s")
        await persistence.save(.init(recordID: original.id, session: "s", text: original.text,
            createdAt: ended, attachments: [.init(filename: attachment.filename, mime: attachment.mime)],
            phase: .accepted, problem: nil, mayHaveArrived: false, route: .occipital, seenHeld: true),
            attachments: [attachment])
        let sender = HeldPayloadSender()
        let outbox = MessageOutbox(persistence: persistence, sleep: { await sleep.sleep($0) }, now: { clock.now })
        defer { outbox.stop() }
        await outbox.start(persistence: persistence, makeSender: { _, _ in sender })
        let presentation = try #require(held.presentation(for: original, agentName: "Ada", storedIDs: [], retried: []))
        let problem = try #require(presentation.problem)
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        let time = formatter.string(from: due)
        let explanation = switch sample {
        case "05-queued-limit.json": "The Fonso's account is at its usage limit. This message goes out at \(time) if this chat is open then, or when you open it later."
        case "04-queued-unsent.json": "The Fonso's account is busy with other replies. This message goes out at \(time) if this chat is open then, or when you open it later."
        default: "No account is free yet. This message goes out at \(time) if this chat is open then, or when you open it later."
        }
        #expect(problem.title == "Waiting for an account")
        #expect(problem.explanation == explanation)
        #expect(problem.since == ended)
        #expect(presentation.text == "Waiting for an account\n" + explanation)
        #expect(!presentation.canSendAgain && !presentation.isUnsent)
        #expect(receipt.accountRetryAt() == due)
        outbox.reconcileAccountWaits(session: "s", held: held, records: [original], storedIDs: [],
            computer: nil, sender: sender, store: store)
        #expect(await eventually { await sleep.waiting(for: .seconds(seconds)) == 1 })
        clock.now = due.addingTimeInterval(-1)
        outbox.retryAllNow()
        outbox.reconcileAccountWaits(session: "s", held: held, records: [original], storedIDs: [],
            computer: nil, sender: sender, store: store)
        #expect(await sender.attempts.isEmpty)
        #expect(await sleep.waiting(for: .seconds(seconds)) == 1)
        clock.now = due
        await sleep.end(.seconds(seconds))
        #expect(await eventually { await sender.attempts.count == 1 })
        #expect(await eventually { await store.messages(forSession: "s").last?.deliveredAt != nil })
        let attempt = try #require(await sender.attempts.first)
        #expect(attempt.id != original.id && attempt.text == original.text)
        #expect(attempt.attachments.first?.data == attachment.data)
        let saved = await store.messages(forSession: "s")
        #expect(saved.count == 2 && saved.first?.resentAsMessageID == attempt.id)
        #expect(saved.last?.id == attempt.id)
        #expect(await eventually { await persistence.loadAll().allSatisfy { $0.message.phase == .accepted } })
        outbox.stop()
        let relaunchedStore = SentMessageStore(directory: storeRoot)
        let relaunched = MessageOutbox(persistence: persistence, sleep: { await sleep.sleep($0) }, now: { clock.now })
        defer { relaunched.stop() }
        await relaunched.start(persistence: persistence, makeSender: { _, _ in sender })
        let restored = await relaunchedStore.messages(forSession: "s")
        for _ in 0..<2 {
            relaunched.reconcileAccountWaits(session: "s", held: held, records: restored, storedIDs: [],
                computer: nil, sender: sender, store: relaunchedStore)
        }
        // Even a stale pre-resend snapshot cannot claim the original a second time.
        #expect(await relaunched.sendHeldAgain(record: original, session: "s", computer: nil,
            sender: sender, store: relaunchedStore) == nil)
        #expect(await sender.attempts.count == 1)
    }

    @Test(arguments: ["edited", "deleted", "manual", "stored"])
    func changedQueuedAccountWaitNeverAutosends(_ change: String) async throws {
        let clock = OutboxTestClock()
        let sleep = HeldSleep()
        let sender = HeldPayloadSender()
        let store = SentMessageStore(directory: directory())
        let outbox = MessageOutbox(sleep: { await sleep.sleep($0) }, now: { clock.now })
        defer { outbox.stop() }
        let original = SentMessage(text: "Before editing")
        await store.append(original, forSession: "s")
        let receipt = TranscriptQueuedSend(clientMessageId: original.id, acceptedAtMs: 1,
            state: "unsent", endedAtMs: Int64(clock.now.timeIntervalSince1970 * 1000),
            runnerCode: "account_selection_refused", retryAfterMs: 30_000)
        let held = TranscriptQueuedSends(entries: [receipt])
        outbox.reconcileAccountWaits(session: "s", held: held, records: [original], storedIDs: [],
            computer: nil, sender: sender, store: store)
        #expect(await eventually { await sleep.waiting(for: .seconds(30)) == 1 })
        if change == "manual" {
            _ = await outbox.sendHeldAgain(record: original, session: "s", computer: nil, sender: sender, store: store)
            #expect(await eventually { await sender.attempts.count == 1 })
        } else if change == "stored" {
            outbox.reconcileAccountWaits(session: "s", held: held, records: [original], storedIDs: [original.id],
                computer: nil, sender: sender, store: store)
        } else {
            await store.remove(id: original.id, forSession: "s")
            if change == "edited" {
                await store.append(SentMessage(id: original.id, text: "After editing"), forSession: "s")
            }
        }
        clock.now += 30
        await sleep.end(.seconds(30))
        await drain()
        if change != "stored" {
            #expect(await store.replaceHeldSend(original, with: SentMessage(text: original.text), forSession: "s") == nil)
        }
        #expect(await sender.attempts.count == (change == "manual" ? 1 : 0))
    }
}

@MainActor
extension HeldSendOutboxTests {
    @Test func queuedWaitWithoutHintDoublesFromEachEndAndCapsAtFifteenMinutes() async throws {
        let clock = OutboxTestClock()
        let sleep = HeldSleep()
        let store = SentMessageStore(directory: directory())
        let sender = HeldPayloadSender()
        let outbox = MessageOutbox(sleep: { await sleep.sleep($0) }, now: { clock.now })
        defer { outbox.stop() }
        var current = SentMessage(text: "Try when an account is ready")
        await store.append(current, forSession: "s")
        for seconds in [60, 120, 240, 480, 900, 900] {
            let ended = clock.now
            let endedMs = Int64(ended.timeIntervalSince1970 * 1000)
            let receipt = TranscriptQueuedSend(clientMessageId: current.id, acceptedAtMs: 1,
                state: "unsent", endedAtMs: endedMs, runnerCode: "account_limit_exhausted")
            let facts: [String: Any] = [
                "acceptedAtMs": 1, "state": "unsent", "endedAtMs": endedMs, "runnerCode": "account_limit_exhausted",
            ]
            let listed = ChatListSample.read([
                .waiting(current.text, id: current.id, sentAtMs: 1, state: "refused", facts),
            ]).compactMap(\.queued)
            #expect(listed == [receipt])
            let held = TranscriptQueuedSends(entries: listed)
            let records = await store.messages(forSession: "s")
            let presentation = try #require(held.presentation(
                for: current, agentName: "Ada", storedIDs: [], retried: [],
                attempt: MessageOutbox.heldAttempt(for: current.id, records: records)))
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            let time = formatter.string(from: ended.addingTimeInterval(Double(seconds)))
            #expect(presentation.problem?.explanation == "The Fonso's account is at its usage limit. This message goes out at \(time) if this chat is open then, or when you open it later.")
            outbox.reconcileAccountWaits(session: "s", held: held, records: records, storedIDs: [],
                computer: nil, sender: sender, store: store)
            #expect(await eventually { await sleep.waiting(for: .seconds(seconds)) == 1 })
            let count = await sender.attempts.count
            clock.now += Double(seconds)
            await sleep.end(.seconds(seconds))
            #expect(await eventually { await sender.attempts.count == count + 1 })
            #expect(await eventually { await store.messages(forSession: "s").last?.deliveredAt != nil })
            current = try #require(await store.messages(forSession: "s").last)
        }
        #expect(await sender.attempts.count == 6)
    }

    @Test func finalUnknownAndMissingQueuedCodesKeepManualSendAgain() async throws {
        let raw = try #require(JSONSerialization.jsonObject(with: AccountWaitSamples.data("07-queued-final.json")) as? [String: Any])
        var receipt = try #require(ChatTranscriptFixture.queuedSends(from: raw).entries.first)
        for code in [receipt.runnerCode, "future_code", nil] {
            receipt.runnerCode = code
            let held = TranscriptQueuedSends(entries: [receipt])
            #expect(receipt.accountRetryAt() == nil)
            #expect(held.presentation(for: receipt.clientMessageId, agentName: "Ada", storedIDs: [], retried: [])
                == .init(text: "Didn't reach Ada", canSendAgain: true, isUnsent: true))
        }
    }

    /// A runner that names a wait of zero, or a few seconds, must not turn each
    /// refusal into an immediate new send: the floor matches the direct account wait.
    @Test func aQueuedAccountWaitNeverResendsSoonerThanThirtySeconds() throws {
        let raw = try #require(JSONSerialization.jsonObject(with: AccountWaitSamples.data("05-queued-limit.json")) as? [String: Any])
        var receipt = try #require(ChatTranscriptFixture.queuedSends(from: raw).entries.first)
        let ended = Date(timeIntervalSince1970: Double(try #require(receipt.endedAtMs)) / 1000)
        for wait: Int64 in [0, 5_000, 29_999] {
            receipt.retryAfterMs = wait
            #expect(receipt.accountRetryAt() == ended.addingTimeInterval(30))
        }
        receipt.retryAfterMs = 120_000
        #expect(receipt.accountRetryAt() == ended.addingTimeInterval(120))
    }

    @Test func failedResendMarkerWriteSendsNothingAndCanRetryOnNextCheck() async throws {
        let root = directory()
        let store = SentMessageStore(directory: root)
        let record = SentMessage(text: "Keep waiting if storage is unavailable")
        await store.append(record, forSession: "s")
        try FileManager.default.removeItem(at: root)
        try Data("not a directory".utf8).write(to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let sender = HeldPayloadSender()
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        #expect(await outbox.sendHeldAgain(record: record, session: "s", computer: nil, sender: sender, store: store) == nil)
        #expect(await sender.attempts.isEmpty)
        #expect(await store.messages(forSession: "s").first?.resentAsMessageID == nil)
        #expect(outbox.canSendHeldAgain(record))
        try FileManager.default.removeItem(at: root)
        #expect(await outbox.sendHeldAgain(record: record, session: "s", computer: nil, sender: sender, store: store) != nil)
        #expect(await eventually { await sender.attempts.count == 1 })
    }
}

@MainActor
extension HeldSendOutboxTests {
    @Test func sentStoreMarkerAlonePreventsResendAfterPayloadArchiveIsGone() async throws {
        let root = directory()
        let store = SentMessageStore(directory: root)
        let original = SentMessage(text: "Only one replacement")
        await store.append(original, forSession: "s")
        let sender = HeldPayloadSender()
        let first = MessageOutbox()
        defer { first.stop() }
        let records = try #require(await first.sendHeldAgain(record: original, session: "s", computer: nil,
            sender: sender, store: store))
        #expect(await eventually { await sender.attempts.count == 1 })
        first.stop()
        // No accepted-payload archive or in-memory resend flag survives this restart.
        let relaunched = MessageOutbox()
        defer { relaunched.stop() }
        let disk = SentMessageStore(directory: root)
        #expect(await disk.messages(forSession: "s").first?.resentAsMessageID == records.last?.id)
        #expect(await relaunched.sendHeldAgain(record: original, session: "s", computer: nil,
            sender: sender, store: disk) == nil)
        let receipt = TranscriptQueuedSend(clientMessageId: original.id, acceptedAtMs: 1,
            state: "unsent", endedAtMs: 1, runnerCode: "account_limit_exhausted", retryAfterMs: 1)
        relaunched.reconcileAccountWaits(session: "s", held: .init(entries: [receipt]), records: [original],
            storedIDs: [], computer: nil, sender: sender, store: disk)
        await drain()
        #expect(await sender.attempts.count == 1)
        #expect(await disk.messages(forSession: "s").count == 2)
    }
}

@MainActor
extension HeldSendOutboxTests {
    @Test func relaunchRecoversTheReplacementAfterTerminationBetweenStoreAndOutboxWrites() async throws {
        let clock = OutboxTestClock()
        let storeRoot = directory()
        let store = SentMessageStore(directory: storeRoot)
        let persistence = OutboxPersistence(directory: directory())
        let sender = HeldPayloadSender()
        let original = record()
        await store.append(original, forSession: "s")
        await persistence.save(.init(recordID: original.id, session: "s", text: original.text,
            createdAt: clock.now, attachments: [.init(filename: attachment.filename, mime: attachment.mime)],
            phase: .accepted, problem: nil, mayHaveArrived: false, route: .occipital, seenHeld: true),
            attachments: [attachment])
        let first = MessageOutbox(persistence: persistence, now: { clock.now })
        defer { first.stop() }
        await first.start(persistence: persistence, makeSender: { _, _ in sender })
        first.stopAfterSavingHeldReplacement = { true }
        let saved = try #require(await first.sendHeldAgain(record: original, session: "s", computer: nil,
            sender: sender, store: store))
        let replacement = try #require(saved.last)
        #expect(replacement.id != original.id)
        #expect(saved.first?.resentAsMessageID == replacement.id)
        #expect(await sender.attempts.isEmpty)
        #expect(await persistence.loadAll().map(\.message.recordID) == [original.id])
        first.stop()
        let disk = SentMessageStore(directory: storeRoot)
        let relaunched = MessageOutbox(persistence: persistence, now: { clock.now })
        defer { relaunched.stop() }
        await relaunched.start(persistence: persistence, makeSender: { _, _ in sender })
        let records = await disk.messages(forSession: "s")
        let oldReceipt = TranscriptQueuedSend(clientMessageId: original.id, acceptedAtMs: 1,
            state: "unsent", endedAtMs: 1, runnerCode: "account_limit_exhausted", retryAfterMs: 1)
        let held = TranscriptQueuedSends(entries: [oldReceipt])
        for _ in 0..<3 {
            relaunched.reconcileAccountWaits(session: "s", held: held, records: records, storedIDs: [],
                computer: nil, sender: sender, store: disk)
        }
        #expect(await eventually { await sender.attempts.count == 1 })
        #expect(await eventually { await disk.messages(forSession: "s").last?.deliveredAt != nil })
        let attempt = try #require(await sender.attempts.first)
        #expect(attempt.id == replacement.id && attempt.id != original.id)
        #expect(attempt.text == original.text)
        #expect(attempt.attachments.first?.data == attachment.data)
        relaunched.reconcileAccountWaits(session: "s", held: held, records: records, storedIDs: [],
            computer: nil, sender: sender, store: disk)
        await drain()
        #expect(await sender.attempts.count == 1)
    }
}

@MainActor
extension HeldSendOutboxTests {
    @Test func deletedReplacementIsNotRecoveredWhileItsStoreRemovalIsPending() async throws {
        let store = SentMessageStore(directory: directory())
        let original = SentMessage(text: "Withdrawn before dispatch")
        await store.append(original, forSession: "s")
        let sender = HeldPayloadSender()
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        outbox.stopAfterSavingHeldReplacement = { true }
        let stale = try #require(await outbox.sendHeldAgain(record: original, session: "s", computer: nil,
            sender: sender, store: store))
        let replacement = try #require(stale.last)
        await outbox.delete(recordID: replacement.id)
        let oldReceipt = TranscriptQueuedSend(clientMessageId: original.id, acceptedAtMs: 1,
            state: "unsent", endedAtMs: 1, runnerCode: "account_limit_exhausted", retryAfterMs: 1)
        outbox.reconcileAccountWaits(session: "s", held: .init(entries: [oldReceipt]), records: stale,
            storedIDs: [], computer: nil, sender: sender, store: store)
        await drain()
        #expect(await sender.attempts.isEmpty)
        await store.remove(id: replacement.id, forSession: "s")
        let reread = await store.messages(forSession: "s")
        outbox.reconcileAccountWaits(session: "s", held: .init(entries: [oldReceipt]), records: reread,
            storedIDs: [], computer: nil, sender: sender, store: store)
        await drain()
        #expect(await sender.attempts.isEmpty)
    }
}

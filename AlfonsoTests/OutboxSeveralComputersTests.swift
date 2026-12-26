import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Messages to the agents of several paired computers. Each message is sent to
/// the computer it was queued for. One that never reached that computer
/// follows its conversation to the computer now running it; one that may have
/// arrived stays with its computer, which is the only one that could recognise
/// it as a repeat.
@MainActor
@Suite(.serialized)
struct OutboxSeveralComputersTests: AsyncPredicateTestWaits, OutboxTestScheduling {
    private let session = "ses_moving"
    private let retry = Duration.seconds(5)
    private let unreachable = UndispatchedCallError(ManagementCallError(message: "no dialable candidates"))

    private func makeOutbox(
        _ sleep: HeldSleep, _ clock: OutboxTestClock,
        evidence: MessageDedupeEvidence = MessageDedupeEvidenceTests.fresh()
    ) -> MessageOutbox {
        MessageOutbox(
            dedupeEvidence: evidence, retryInterval: retry,
            sleep: { await sleep.sleep($0) }, now: { clock.now })
    }

    private func temporaryStore() -> SentMessageStore {
        SentMessageStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("outbox-computers-records-\(UUID().uuidString)"))
    }

    private func temporaryPersistence() -> (OutboxPersistence, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("outbox-computers-\(UUID().uuidString)")
        return (OutboxPersistence(directory: directory), directory)
    }



    @discardableResult
    private func send(
        _ text: String, to computer: String?, on outbox: MessageOutbox, sender: ScriptedSender,
        store: SentMessageStore
    ) async -> SentMessage {
        let record = SentMessage(text: text)
        await store.append(record, forSession: session)
        outbox.enqueue(
            record: record, session: session, computer: computer, attachments: [],
            sender: sender, store: store)
        return record
    }

    private func stored(_ recordID: String, computer: String?, at date: Date) -> OutboxPersistence.Stored {
        OutboxPersistence.Stored(
            recordID: recordID, session: session, text: recordID, createdAt: date, attachments: [],
            phase: .pending, problem: nil, mayHaveArrived: nil, computer: computer)
    }

    /// A message left unsent by an earlier run is sent to the computer it was
    /// queued for, and one saved before messages recorded their computer goes
    /// to the first paired computer.
    @Test func aRestoredMessageIsSentToItsComputer() async throws {
        let (persistence, directory) = temporaryPersistence()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = OutboxTestClock()
        await persistence.save(stored("rec_vm", computer: "vm", at: clock.now), attachments: [])
        await persistence.save(
            stored("rec_older", computer: nil, at: clock.now.addingTimeInterval(1)), attachments: [])

        let asked = SenderRequests()
        let outbox = makeOutbox(HeldSleep(), clock)
        defer { outbox.stop() }
        await outbox.start(persistence: persistence) { session, computer in
            asked.record(session: session, computer: computer)
            return ScriptedSender([])
        }

        #expect(await eventually { !outbox.holds(recordID: "rec_vm") && !outbox.holds(recordID: "rec_older") })
        #expect(asked.computers == ["vm", nil], "a restored message wasn't sent to its own computer")
    }

    /// A message for a computer no longer paired can't be sent, so it is held
    /// for the reader to edit or delete, with a problem that says why.
    @Test func aMessageForAComputerNoLongerPairedIsHeld() async throws {
        let (persistence, directory) = temporaryPersistence()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = OutboxTestClock()
        await persistence.save(stored("rec_gone", computer: "gone", at: clock.now), attachments: [])

        let outbox = makeOutbox(HeldSleep(), clock)
        defer { outbox.stop() }
        await outbox.start(persistence: persistence) { _, _ in nil }

        #expect(await eventually { outbox.visibleProblem(for: "rec_gone")?.kind == .refused })
        #expect(outbox.visibleProblem(for: "rec_gone")?.title == SendProblem.computerNotPaired(since: clock.now).title)
        #expect(outbox.holds(recordID: "rec_gone"), "the message was dropped")
    }

    /// A message that never reached its computer follows its conversation to
    /// the computer now running it, which sends it.
    @Test func aMessageThatNeverArrivedFollowsItsConversation() async throws {
        let (persistence, directory) = temporaryPersistence()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let asked = SenderRequests()
        let outbox = makeOutbox(sleep, clock)
        defer { outbox.stop() }
        let moved = ScriptedSender([])
        await outbox.start(persistence: persistence, computerName: { computer in
            computer == "studio" ? "Studio" : "Test VM"
        }) { session, computer in
            asked.record(session: session, computer: computer)
            return moved
        }
        let studio = ScriptedSender([.failure(unreachable), .failure(unreachable)])
        let record = await send("hello", to: "studio", on: outbox, sender: studio, store: temporaryStore())
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })
        clock.now += SendProblem.alertDelay
        #expect(outbox.visibleProblem(for: record.id)?.title == "Can't reach Studio")

        outbox.conversation(session, runsOn: "vm")
        #expect(await eventually { !outbox.holds(recordID: record.id) }, "the moved message wasn't sent")
        #expect(await moved.sent == ["hello"])
        #expect(asked.computers == ["vm"])
        #expect(await studio.sent.count == 1, "the message was tried on its old computer again")
    }

    /// A message that may have arrived stays with its computer: only that
    /// computer can tell a repeat from a new message. Here the studio
    /// recognises repeats, so the dropped message waits in line to be sent
    /// again; the conversation moving to the virtual machine doesn't take it
    /// along, and its next try goes to the studio.
    @Test func aWaitingMessageThatMayHaveArrivedStaysWithItsComputer() async throws {
        let (persistence, directory) = temporaryPersistence()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sleep = HeldSleep()
        let clock = OutboxTestClock()
        let evidence = MessageDedupeEvidenceTests.fresh()
        await evidence.note(receiptShowsRepeats: true, session: session, computer: "studio")
        let asked = SenderRequests()
        let outbox = makeOutbox(sleep, clock, evidence: evidence)
        defer { outbox.stop() }
        await outbox.start(persistence: persistence) { session, computer in
            asked.record(session: session, computer: computer)
            return ScriptedSender([])
        }
        let studio = ScriptedSender([.failure(FedFailure.disconnected)])
        let record = await send("hello", to: "studio", on: outbox, sender: studio, store: temporaryStore())
        #expect(await eventually { await sleep.waiting(for: retry) == 1 },
                "the dropped message didn't wait to be sent again")

        outbox.conversation(session, runsOn: "vm")
        await sleep.end(retry)
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await studio.sent == ["hello", "hello"], "the next try didn't go to the message's own computer")
        #expect(asked.computers.isEmpty, "a message that may have arrived was sent to another computer")
    }

    /// A held message that may have arrived stays with its computer too:
    /// sending it again goes there, not to the computer now running the
    /// conversation.
    @Test func aHeldMessageThatMayHaveArrivedStaysWithItsComputer() async throws {
        let (persistence, directory) = temporaryPersistence()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = OutboxTestClock()
        let asked = SenderRequests()
        let outbox = makeOutbox(HeldSleep(), clock)
        defer { outbox.stop() }
        await outbox.start(persistence: persistence) { session, computer in
            asked.record(session: session, computer: computer)
            return ScriptedSender([])
        }
        let studio = ScriptedSender([.failure(FedFailure.disconnected)])
        let record = await send("hello", to: "studio", on: outbox, sender: studio, store: temporaryStore())
        #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .uncertain })

        outbox.conversation(session, runsOn: "vm")
        outbox.sendAgain(recordID: record.id)
        #expect(await eventually { !outbox.holds(recordID: record.id) })
        #expect(await studio.sent == ["hello", "hello"], "sending again didn't go to the message's own computer")
        #expect(asked.computers.isEmpty, "the message that may have arrived was sent to another computer")
    }

    /// Whether a computer recognises repeated messages is known per computer
    /// and conversation, since paired computers can run different versions.
    @Test func repeatEvidenceIsKeptPerComputer() async {
        let evidence = MessageDedupeEvidenceTests.fresh()
        await evidence.note(receiptShowsRepeats: true, session: session, computer: "studio")
        #expect(await evidence.confirms(session: session, computer: "studio"))
        let otherComputer = await evidence.confirms(session: session, computer: "vm")
        #expect(!otherComputer, "one computer's receipt vouched for another")
    }

    /// The chat screen queues each message with the key of the computer its
    /// client reaches. The queueing happens in a live chat screen's send path,
    /// which this suite doesn't build, so the test reads the screen's source
    /// and looks for the `enqueue` call that passes `client.computerID`. To
    /// show the check tells the two apart, it first runs on a sample with that
    /// call, which must match, and on one passing `nil`, which must not.
    @Test func theChatScreenQueuesForItsClientsComputer() throws {
        func queuesForItsComputer(_ source: String) -> Bool {
            source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .contains("outbox.enqueue( record: optimistic, session: session, computer: client.computerID,")
        }
        #expect(queuesForItsComputer("""
            outbox.enqueue(
                record: optimistic, session: session, computer: client.computerID,
            """))
        #expect(!queuesForItsComputer("""
            outbox.enqueue(
                record: optimistic, session: session, computer: nil,
            """))
        let source = try AlfonChatSource.read()
        #expect(queuesForItsComputer(source), "the chat screen doesn't queue messages for its computer")
    }
}

/// The computer named in each request the outbox made for a sender (the
/// `makeSender` closure given to `MessageOutbox.start`), in order.
@MainActor
private final class SenderRequests {
    private(set) var computers: [String?] = []
    func record(session: String, computer: String?) { computers.append(computer) }
}

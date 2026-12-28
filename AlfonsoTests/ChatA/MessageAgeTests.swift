import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a message says about how long it has waited on this phone.
@MainActor
struct MessageAgeTests: AsyncPredicateTestWaits {
    private let session = "ses_age"
    private let retry = Duration.seconds(5)
    private let noConnection = UndispatchedCallError(ManagementCallError(message: "no dialable candidates"))

    @Test func aMessageThatWaitedSaysForHowLongAndOneSentAtOnceDoesNot() async throws {
        let clock = OutboxTestClock(), sleep = HeldSleep()
        let outbox = outbox(clock, sleep)
        defer { outbox.stop() }
        let sender = AgeSender([.failure(noConnection), .failure(noConnection)])
        try await send("Good night", on: outbox, sender: sender)
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })
        clock.now += 7200
        await sleep.end(retry)
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })
        clock.now += 5
        await sleep.end(retry)
        #expect(await eventually { await sender.ages.count == 3 })
        #expect(await sender.ages == [nil, 7_200_000, 7_205_000])
    }

    /// "Send again" counts as writing the message anew, also after the app was closed.
    @Test func sendAgainCountsAsWritingItAnew() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("age-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = OutboxPersistence(directory: root)
        let clock = OutboxTestClock(), sleep = HeldSleep()
        let first = outbox(clock, sleep, disk)
        let refusal = ManagementCallError(message: "invalid_request", code: "invalid_request")
        let sender = AgeSender([.failure(refusal), .failure(noConnection)])
        let record = try await send("Hello", on: first, sender: sender)
        #expect(await eventually { first.visibleProblem(for: record.id) != nil })
        clock.now += 3600
        first.sendAgain(recordID: record.id)
        #expect(await eventually { await sender.ages.count == 2 })
        #expect(await sender.ages.last == .some(nil))
        #expect(await eventually { await sleep.waiting(for: retry) == 1 })
        await first.flushPersistenceForTesting()
        first.stop()

        clock.now += 60
        let second = outbox(clock, HeldSleep(), disk)
        defer { second.stop() }
        let later = AgeSender([])
        await second.start(persistence: disk) { _, _ in later }
        #expect(await eventually { await later.ages.count == 1 })
        #expect(await later.ages == [60_000])
    }

    @Test(arguments: [false, true])
    func theAgeGoesOutWithTheMessage(_ waited: Bool) async throws {
        let client = AgeClient()
        try await MessageAge.$milliseconds.withValue(waited ? 7_200_000 : nil) {
            _ = try? await occipitalTestSender(client).enqueueUserMessage(session: session, text: "Hello", harness: "broca")
        }
        #expect(await client.age == (waited ? 7_200_000 : nil))
        #expect(await client.namedAge == waited)
    }

    private func outbox(_ clock: OutboxTestClock, _ sleep: HeldSleep, _ disk: OutboxPersistence? = nil) -> MessageOutbox {
        MessageOutbox(persistence: disk, retryInterval: retry, sleep: { await sleep.sleep($0) }, now: { clock.now })
    }

    @discardableResult
    private func send(_ text: String, on outbox: MessageOutbox, sender: AgeSender) async throws -> SentMessage {
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("age-records-\(UUID().uuidString)"))
        let record = SentMessage(text: text)
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: nil, attachments: [], sender: sender, store: store,
                       route: .occipital)
        return record
    }
}

private actor AgeSender: AlfonChatSender {
    private var script: [Result<EnqueueMessageOutcome, any Error>]
    private(set) var ages: [Int?] = []

    init(_ script: [Result<EnqueueMessageOutcome, any Error>]) { self.script = script }

    nonisolated func availability() async -> AlfonChatAvailability { .available }

    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        ages.append(MessageAge.milliseconds)
        return script.isEmpty ? .delivered : try script.removeFirst().get()
    }
}

private actor AgeClient: ManagementClient {
    private(set) var age: Int?
    private(set) var namedAge = false

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        age = params["ageMs"] as? Int
        namedAge = params.keys.contains("ageMs")
        throw URLError(.networkConnectionLost)
    }
}

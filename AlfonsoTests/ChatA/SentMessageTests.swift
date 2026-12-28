import Foundation
import CryptoKit
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Messages this device sent, held until the session returns them.
///
/// An enqueued message becomes a user turn in the alfonso's session and arrives
/// on a later transcript read, so this record covers the window in between,
/// without it, a message that provably landed leaves no trace on the screen that
/// sent it.
struct SentMessageStoreTests {

    private func temporaryStore() -> (SentMessageStore, URL) {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sent-\(UUID().uuidString)", isDirectory: true)
        return (SentMessageStore(directory: directory), directory)
    }


    /// The record must survive leaving the screen, which is the whole point: a
    /// message held only in view state vanishes the moment the view does.
    @Test func aSentMessageSurvivesANewStoreOverTheSameDirectory() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.append(SentMessage(text: "ship it"), forSession: "ses_a")

        // A separate store instance stands in for a later launch: same directory,
        // no shared in-memory state.
        let reopened = SentMessageStore(directory: directory)
        let recovered = await reopened.messages(forSession: "ses_a")
        #expect(recovered.count == 1)
        #expect(recovered.first?.text == "ship it")
    }

    /// The file name must be derived from the session by a digest that does not
    /// change between launches.
    ///
    /// Swift's `Hasher` is seeded randomly PER PROCESS, so a name derived from
    /// it would be written under one launch's name and looked up under a
    /// different one on the next: the store would appear to work while
    /// persisting nothing, and only a relaunch would reveal it.
    ///
    /// Asserted against a name computed OUTSIDE this process rather than by
    /// comparing two stores here. Two instances in one process share the same
    /// random seed, so they agree even when the derivation is unstable. A
    /// same-process comparison passes against exactly the bug it appears to
    /// rule out.
    @Test func theStoredFileNameMatchesAnIndependentlyComputedDigest() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.append(SentMessage(text: "one"), forSession: "ses_stable")

        // SHA-256 of "ses_stable", first 16 bytes, computed with `shasum` and
        // pinned here: a value this process cannot influence.
        let written = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(written == ["ac221f3683ab7722bd207490ccd975ab.json"],
                "the file name must be a stable digest of the session, found \(written)")
    }

    /// A second store over the same directory appends rather than replacing.
    @Test func aLaterWriteAppendsToTheSameFile() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.append(SentMessage(text: "one"), forSession: "ses_stable")
        let second = SentMessageStore(directory: directory)
        await second.append(SentMessage(text: "two"), forSession: "ses_stable")

        let all = await second.messages(forSession: "ses_stable")
        #expect(all.map(\.text) == ["one", "two"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 1)
    }

    /// Messages are kept per alfonso: one conversation must never show another's.
    @Test func sessionsDoNotShareMessages() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.append(SentMessage(text: "for a"), forSession: "ses_a")
        await store.append(SentMessage(text: "for b"), forSession: "ses_b")

        #expect(await store.messages(forSession: "ses_a").map(\.text) == ["for a"])
        #expect(await store.messages(forSession: "ses_b").map(\.text) == ["for b"])
    }

    /// Shape-preserving delivery changes still move the store's cache version.
    @Test func everySentRecordMutationMovesTheSessionRevision() async {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = "ses_revision"
        let message = SentMessage(text: "revision")

        #expect(await store.revision(forSession: session) == 0)
        await store.append(message, forSession: session)
        #expect(await store.revision(forSession: session) == 1)
        await store.markDelivered(id: message.id, forSession: session)
        #expect(await store.revision(forSession: session) == 2)
        await store.remove(id: message.id, forSession: session)
        #expect(await store.revision(forSession: session) == 3)
    }

    /// An unknown session reads as empty rather than failing.
    @Test func anUnknownSessionHasNoMessages() async {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(await store.messages(forSession: "never-written").isEmpty)
    }

    /// The file name the store uses for "ses_stable", pinned by the digest test
    /// above, so a test can place bytes exactly where the store will look.
    private static let stableSessionFile = "ac221f3683ab7722bd207490ccd975ab.json"

    private func seed(_ json: String, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(Self.stableSessionFile)
        try Data(json.utf8).write(to: file)
        return file
    }

    /// A record written before attachments and delivery were recorded is still
    /// read, and survives the next message sent to that conversation.
    ///
    /// These records are the only copy of what this device sent. The list was
    /// decoded whole, so a record missing a later field failed the entire list,
    /// and the next send wrote the empty result back over every one of them.
    @Test func anOlderRecordSurvivesTheNextSend() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try seed(#"""
            [{"id":"old-1","text":"sent by an older build","sentAt":"2026-01-01T00:00:00Z"}]
            """#, in: directory)

        #expect(await store.messages(forSession: "ses_stable").map(\.text)
                == ["sent by an older build"])

        await store.append(SentMessage(text: "new"), forSession: "ses_stable")

        let reopened = SentMessageStore(directory: directory)
        let all = await reopened.messages(forSession: "ses_stable")
        #expect(all.map(\.text) == ["sent by an older build", "new"])
        #expect(all.first?.attachments.isEmpty == true)
        #expect(all.first?.deliveredAt == nil)
    }

    /// One record that cannot be read costs only that record, and is kept on
    /// disk for a build that can read it.
    @Test func oneUnreadableRecordCostsOnlyItself() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try seed(#"""
            [{"id":"good","text":"readable","sentAt":"2026-01-01T00:00:00Z"},
             {"id":"bad","text":42,"sentAt":"2026-01-01T00:00:00Z"}]
            """#, in: directory)

        #expect(await store.messages(forSession: "ses_stable").map(\.text) == ["readable"])

        let added = SentMessage(text: "new")
        await store.append(added, forSession: "ses_stable")
        await store.markDelivered(id: added.id, forSession: "ses_stable")

        #expect(await store.messages(forSession: "ses_stable").map(\.text)
                == ["readable", "new"])
        let onDisk = try JSONSerialization.jsonObject(
            with: Data(contentsOf: file)) as? [[String: Any]]
        #expect(onDisk?.contains { $0["id"] as? String == "bad" } == true, """
            the record this build could not read was deleted by the next write
            """)
    }

    /// A file that is not a list of records at all is never written over.
    @Test func anUnparseableFileIsKeptWhenTheNextMessageIsSent() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let garbage = "{not json at all"
        _ = try seed(garbage, in: directory)

        #expect(await store.messages(forSession: "ses_stable").isEmpty)
        await store.append(SentMessage(text: "new"), forSession: "ses_stable")

        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .map { try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8) }
        #expect(kept.contains(garbage), "the unreadable bytes were overwritten")
        #expect(await store.messages(forSession: "ses_stable").map(\.text) == ["new"])
    }
}

/// How a sent message states its time.
@MainActor
struct SentMessageLabelTests {

    private let calendar = Calendar(identifier: .gregorian)

    /// Today shows a clock time, which is what "when did I send this" means
    /// within a day.
    @Test func todayShowsTheTime() {
        let now = Date()
        let label = TranscriptRowView.sentLabel(for: now, now: now, calendar: calendar)
        #expect(label.hasPrefix("Sent "))
        #expect(label.contains(SentenceValues().time(now)))
    }

    /// Older messages must NOT show a bare clock time: "Sent 09:41" on a
    /// three-day-old message reads as this morning, which is the exact
    /// misreading a timestamp is meant to prevent.
    @Test func anOlderMessageIsNotMistakableForToday() throws {
        let now = Date()
        let threeDaysAgo = try #require(calendar.date(byAdding: .day, value: -3, to: now))
        let weeksAgo = try #require(calendar.date(byAdding: .day, value: -20, to: now))

        let recent = TranscriptRowView.sentLabel(for: threeDaysAgo, now: now, calendar: calendar)
        let old = TranscriptRowView.sentLabel(for: weeksAgo, now: now, calendar: calendar)
        let todayLabel = TranscriptRowView.sentLabel(for: now, now: now, calendar: calendar)

        #expect(recent != todayLabel, "a three-day-old message must not read like today")
        #expect(old != todayLabel, "a weeks-old message must not read like today")
        #expect(recent != old, "within-the-week and older must be distinguishable")
    }
}

/// Fails every send before anything leaves the phone, so the outbox keeps
/// holding the message and does not try again for an hour.
private actor SentWindowOfflineSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
    ) async throws -> EnqueueMessageOutcome {
        throw UndispatchedCallError(ManagementCallError(message: "offline"))
    }
}

/// When the chat's screen draws a message from this phone's own record.
@MainActor
struct SentMessageWindowTests {
    private static let base: Int64 = 1_800_000_000_000

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    /// Opens a chat holding `entries` on a phone that still has `records` in
    /// its outbox and in its sent-message store.
    private func screen(
        entries: [ChatListSample], records: [SentMessage], session: String
    ) async throws -> (ChatScreenSupport.Screen, MessageOutbox) {
        let store = SentMessageStore(directory: folder())
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        let sender = SentWindowOfflineSender()
        for record in records {
            await store.append(record, forSession: session)
            outbox.enqueue(
                record: record, session: session, computer: nil, attachments: [],
                sender: sender, store: store, route: .occipital)
        }
        let screen = try ChatScreenSupport.makeScreen(
            client: ChatListComputer(entries + [.chat(isWorking: false)]), session: session,
            sender: sender, store: store, outbox: outbox)
        return (screen, outbox)
    }

    /// A record that nothing is sending any more, for a message the computer's
    /// list does not have, must not sit at the bottom of the chat as pending.
    @Test func anUnheldOldRecordDoesNotRenderAsPending() async throws {
        let session = UUID().uuidString
        var old = SentMessage(
            text: "Are you still blocked?",
            sentAt: Date(timeIntervalSince1970: Double(Self.base) / 1000 - 172_800))
        old.deliveredAt = old.sentAt
        let store = SentMessageStore(directory: folder())
        await store.append(old, forSession: session)
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        let screen = try ChatScreenSupport.makeScreen(
            client: ChatListComputer([.passage("recent reply", message: 900), .chat(isWorking: false)]),
            session: session, store: store, outbox: outbox)
        let chat = screen.controller
        defer {
            chat.invalidateSessionRoute()
            screen.window.isHidden = true
            screen.window.rootViewController = nil
            outbox.stop()
        }

        await chat.sentReadTask?.value
        try #require(await ChatScreenSupport.eventually {
            chat.list.hasAnswered && chat.sentMessages.count == 1 && !chat.isPreparingRows
                && chat.drawnRows.contains { $0.replyTurn?.text == "recent reply" }
        })
        chat.refreshScreen()
        #expect(chat.drawnRows.allSatisfy { $0.sentRecord == nil }, "an old unheld record drew as a pending send")
        #expect(chat.drawnRows.contains { $0.replyTurn?.text == "recent reply" })
    }

    /// A message the outbox still holds stays on screen below the stored rows
    /// until the computer's list carries it.
    @Test func anOutboxHeldMessageStillShowsBelowTheList() async throws {
        let session = UUID().uuidString
        let held = SentMessage(
            text: "just sent this",
            sentAt: Date(timeIntervalSince1970: Double(Self.base) / 1000 + 30))
        let (fixture, outbox) = try await screen(
            entries: [.passage("earlier reply", message: 1)], records: [held], session: session)
        let chat = fixture.controller
        defer {
            chat.invalidateSessionRoute()
            fixture.window.isHidden = true
            fixture.window.rootViewController = nil
            outbox.stop()
        }

        await chat.sentReadTask?.value
        try #require(await ChatScreenSupport.eventually {
            chat.list.hasAnswered && !chat.isPreparingRows
                && chat.drawnRows.last(where: { $0.id != "now" })?.sentRecord?.id == held.id
        })
        let rows = chat.drawnRows.filter { $0.id != "now" }
        #expect(rows.count == 2)
        #expect(rows.first?.replyTurn?.text == "earlier reply")
        #expect(rows.last?.sentRecord?.text == "just sent this")
    }

    /// A record's photo goes only to the entry carrying its id, never to an
    /// entry with the same words that was sent somewhere else.
    @Test func aRecordGivesItsPhotoOnlyToTheTurnWithItsOwnID() async throws {
        let preview = Data(repeating: 0xAB, count: 64)
        let sentAt = Date(timeIntervalSince1970: Double(Self.base) / 1000 + 10)
        var record = SentMessage(
            text: "here is the shot", sentAt: sentAt,
            attachments: [SentAttachment(
                MessageAttachment(mime: "image/png", filename: "shot.png", data: Data(count: 10)),
                thumbnail: preview)])
        record.deliveredAt = sentAt
        let rows = try await ChatScreenSupport.drawnRows([
            .person("here is the shot", message: 1, id: record.id),
            .person("here is the shot", message: 2, id: "another-phone"),
        ], sent: [record])

        #expect(rows.count == 2)
        #expect(rows.map(\.id) == ["s:\(record.id)", "s:another-phone"])
        guard case .turn(let own)? = rows.first, case .turn(let other)? = rows.last else {
            Issue.record("both stored messages should draw as turns")
            return
        }
        #expect(own.localPreviews == [preview])
        #expect(own.localPhotoKeys == [SentPhotoKey(message: record.id, index: 0)])
        #expect(other.localPreviews.isEmpty)
        #expect(other.localPhotoKeys.isEmpty)
    }

    /// When the computer's list has nothing to draw, the messages the outbox
    /// still holds all show, in the order they were written.
    @Test func withAnEmptyListEveryOutboxHeldMessageShows() async throws {
        let session = UUID().uuidString
        let first = SentMessage(text: "old", sentAt: Date(timeIntervalSince1970: 1_000))
        let second = SentMessage(text: "new", sentAt: Date(timeIntervalSince1970: 2_000))
        let (fixture, outbox) = try await screen(entries: [], records: [first, second], session: session)
        let chat = fixture.controller
        defer {
            chat.invalidateSessionRoute()
            fixture.window.isHidden = true
            fixture.window.rootViewController = nil
            outbox.stop()
        }

        await chat.sentReadTask?.value
        try #require(await ChatScreenSupport.eventually {
            chat.list.hasAnswered && chat.sentMessages.count == 2 && !chat.isPreparingRows
                && chat.drawnRows.compactMap(\.sentRecord).count == 2
        })
        #expect(chat.drawnRows.compactMap(\.sentRecord).map(\.id) == [first.id, second.id])
    }
}

/// A sent message remembers the files that went with it.
@MainActor
struct SentAttachmentRecordTests {


    /// Attachments survive a round trip.
    @Test func attachmentsRoundTrip() throws {
        let message = SentMessage(
            text: "look at this",
            attachments: [SentAttachment(MessageAttachment(
                mime: "image/png", filename: "shot.png", data: Data(count: 300)))])

        let data = try JSONEncoder().encode([message])
        let recovered = try JSONDecoder().decode([SentMessage].self, from: data)

        let attachment = try #require(recovered.first?.attachments.first)
        #expect(attachment.filename == "shot.png")
        #expect(attachment.mime == "image/png")
        // The size as it TRAVELLED, since that is the number the daemon's limit
        // applies to: 300 raw bytes encode to 400.
        #expect(attachment.encodedByteCount == 400)
    }

    /// The bytes are deliberately not kept.
    ///
    /// The store holds up to 200 messages per session across two dozen sessions, and
    /// an attachment may be 8 MB, so keeping the images would put gigabytes on the
    /// phone to redraw something the reader already saw when they picked it.
    @Test func theImageBytesAreNotStored() throws {
        let big = MessageAttachment(
            mime: "image/png", filename: "big.png", data: Data(count: 200_000))
        let message = SentMessage(text: "x", attachments: [SentAttachment(big)])

        let data = try JSONEncoder().encode([message])
        #expect(data.count < 1_000, """
            the encoded record is \(data.count) bytes, so the image bytes are being \
            written to disk with every sent message
            """)
    }
}

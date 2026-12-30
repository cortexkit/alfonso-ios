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

        await store.keep(SentMessage(text: "ship it"), forSession: "ses_a")

        // A separate store instance stands in for a later launch: same directory,
        // no shared in-memory state.
        let reopened = SentMessageStore(directory: directory)
        let recovered = await reopened.messages(forSession: "ses_a")
        #expect(recovered.count == 1)
        #expect(recovered.first?.text == "ship it")
    }

    /// Messages are kept per alfonso: one conversation must never show another's.
    @Test func sessionsDoNotShareMessages() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.keep(SentMessage(text: "for a"), forSession: "ses_a")
        await store.keep(SentMessage(text: "for b"), forSession: "ses_b")

        #expect(await store.messages(forSession: "ses_a").map(\.text) == ["for a"])
        #expect(await store.messages(forSession: "ses_b").map(\.text) == ["for b"])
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

        await store.keep(SentMessage(text: "new"), forSession: "ses_stable")

        let reopened = SentMessageStore(directory: directory)
        let all = await reopened.messages(forSession: "ses_stable")
        #expect(all.map(\.text) == ["sent by an older build", "new"])
        #expect(all.first?.attachments.isEmpty == true)
        #expect(all.first?.standing == nil)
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

@MainActor
struct SentMessageWindowTests {
    private static let base: Int64 = 1_760_000_000_000

    @Test func anUnheldOldRecordDoesNotRenderAsPending() async throws {
        let rows = try await ChatScreenSupport.drawnRows([
            .passage("Recent reply", message: 900), .chat(isWorking: false),
        ], sent: [SentMessage(id: "old-unheld", text: "Old question", sentAt: Date(timeIntervalSince1970: 100))])
        #expect(rows.contains { $0.replyTurn?.text == "Recent reply" })
        #expect(rows.allSatisfy { $0.sentRecord == nil })
    }

    /// A record's photo goes only to the entry carrying its id, never to an
    /// entry with the same words that was sent somewhere else.
    @Test func aRecordGivesItsPhotoOnlyToTheTurnWithItsOwnID() async throws {
        let preview = Data(repeating: 0xAB, count: 64)
        let sentAt = Date(timeIntervalSince1970: Double(Self.base) / 1000 + 10)
        let record = SentMessage(
            text: "here is the shot", sentAt: sentAt,
            attachments: [SentAttachment(
                MessageAttachment(mime: "image/png", filename: "shot.png", data: Data(count: 10)),
                thumbnail: preview)])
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

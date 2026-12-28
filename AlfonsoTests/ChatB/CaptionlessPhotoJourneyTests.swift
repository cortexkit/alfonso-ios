import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Fails every send before anything leaves the phone, so the outbox holds the
/// photo on the phone and leaves the computer's list without it.
private actor CaptionlessOfflineSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
    ) async throws -> EnqueueMessageOutcome {
        throw UndispatchedCallError(ManagementCallError(message: "offline"))
    }
}

/// A photo sent with no caption, followed through the stages it passes on this
/// phone and on a chat's screen: allowed by the composer, waiting on the phone,
/// listed by the computer, shown at a level that hides work, and sent from
/// another device.
@MainActor
struct CaptionlessPhotoJourneyTests {
    private static let sentAtMs: Int64 = 1_770_000_000_000
    private static var photoFile: [String: Any] {
        ["mime": "image/png", "filename": "shot.png", "byteCount": 4096]
    }

    private var sentAt: Date { Date(timeIntervalSince1970: Double(Self.sentAtMs) / 1000) }

    private func record(preview: Data) -> SentMessage {
        SentMessage(
            text: "", sentAt: sentAt,
            attachments: [
                SentAttachment(
                    filename: "shot.png", mime: "image/png", encodedByteCount: 4096,
                    thumbnail: preview)
            ])
    }

    private typealias UnlandedPhotoScreen = (
        screen: ChatScreenSupport.Screen, computer: ChatListComputer, outbox: MessageOutbox, id: String
    )

    /// Opens a screen where the outbox holds a captionless photo of ours that
    /// the computer's list does not have yet.
    private func screenWithUnlandedPhoto(preview: Data) async throws -> UnlandedPhotoScreen {
        let session = UUID().uuidString
        let sent = record(preview: preview)
        let store = SentMessageStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        await store.append(sent, forSession: session)
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        let sender = CaptionlessOfflineSender()
        outbox.enqueue(
            record: sent, session: session, computer: nil, attachments: [],
            sender: sender, store: store, route: .occipital)
        let computer = ChatListComputer([.passage("on it", message: 1), .chat(isWorking: false)])
        let screen = try ChatScreenSupport.makeScreen(
            client: computer, session: session, sender: sender, store: store, outbox: outbox)
        return (screen, computer, outbox, sent.id)
    }

    private func close(_ fixture: UnlandedPhotoScreen) {
        fixture.screen.controller.invalidateSessionRoute()
        fixture.screen.window.isHidden = true
        fixture.screen.window.rootViewController = nil
        fixture.outbox.stop()
    }

    /// The composer permits a message that has a photo and no words.
    @Test func aCaptionlessPhotoMayBeSent() {
        #expect(AlfonChatViewController.maySend(
            availability: .available, isSending: false, draft: "", attachmentCount: 1), """
            a photo with no caption cannot be sent at all, so nothing downstream matters
            """)
    }

    /// While the outbox still holds the photo and the computer's list does not
    /// have it, its own bubble carries the picture.
    @Test func aPhotoOnItsWayIsVisibleBeforeTheListHasIt() async throws {
        let preview = Data("PREVIEW".utf8)
        let fixture = try await screenWithUnlandedPhoto(preview: preview)
        defer { close(fixture) }
        let chat = fixture.screen.controller

        await chat.sentReadTask?.value
        try #require(await ChatScreenSupport.eventually {
            chat.list.hasAnswered && chat.sentMessages.count == 1 && !chat.isPreparingRows
                && chat.drawnRows.compactMap(\.sentRecord).map(\.id) == [fixture.id]
        })
        let rows = chat.drawnRows.filter { $0.id != "now" }
        try #require(rows.count == 2)
        #expect(rows.first?.replyTurn?.text == "on it")
        guard case .sent(let pending) = rows[1] else {
            Issue.record("the photo on its way was not drawn as a sent bubble")
            return
        }
        #expect(pending.id == fixture.id)
        #expect(pending.attachments.first?.thumbnail == preview)
    }

    /// From the phone's own bubble into the computer's list: once the computer
    /// serves the message under the id it was sent with, one row stands between
    /// the surrounding messages and it still shows the picture.
    @Test func aCaptionlessPhotoLandsInItsPlaceOnceWithItsPicture() async throws {
        let preview = Data("PREVIEW".utf8)
        let fixture = try await screenWithUnlandedPhoto(preview: preview)
        defer { close(fixture) }
        let chat = fixture.screen.controller
        await chat.sentReadTask?.value
        try #require(await ChatScreenSupport.eventually {
            chat.list.hasAnswered && chat.drawnRows.compactMap(\.sentRecord).map(\.id) == [fixture.id]
        })

        fixture.computer.put(
            .person("", message: 2, id: fixture.id, files: [Self.photoFile]),
            .passage("got it", message: 3))

        try #require(await ChatScreenSupport.eventually {
            !chat.isPreparingRows && chat.drawnRows.contains { entry in
                guard case .turn(let turn) = entry else { return false }
                return turn.localPreviews == [preview] && turn.clientMessageID == fixture.id
            }
        })
        let rows = chat.drawnRows.filter { $0.id != "now" }
        try #require(rows.count == 3, "the photo drew \(rows.count) rows among the stored messages")
        #expect(rows[0].replyTurn?.text == "on it")
        #expect(rows[2].replyTurn?.text == "got it")
        guard case .turn(let turn) = rows[1] else {
            Issue.record("the stored photo did not draw as a turn in its place")
            return
        }
        #expect(turn.clientMessageID == fixture.id)
        #expect(turn.localPreviews == [preview])
        #expect(rows.allSatisfy { $0.sentRecord == nil }, "a second copy of the photo stayed beside its stored row")
    }

    /// At a level that shows only messages, a captionless photo still draws as
    /// a row with its picture rather than vanishing with the work.
    @Test func aCaptionlessPhotoSurvivesTheMessagesLevel() async throws {
        let session = UUID().uuidString
        let preview = Data("PREVIEW".utf8)
        let sent = record(preview: preview)
        let store = SentMessageStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        await store.append(sent, forSession: session)
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        let computer = ChatListComputer([
            .person("", message: 11, id: sent.id, files: [Self.photoFile]), .chat(isWorking: false),
        ])
        let fixture = try ChatScreenSupport.makeScreen(
            client: computer, session: session, values: ChatTranscriptFixture.messagesOnly,
            store: store, outbox: outbox)
        let chat = fixture.controller
        defer {
            chat.invalidateSessionRoute()
            fixture.window.isHidden = true
            fixture.window.rootViewController = nil
            outbox.stop()
        }

        await chat.sentReadTask?.value
        try #require(await ChatScreenSupport.eventually {
            chat.list.hasAnswered && chat.sentMessages.count == 1 && !chat.isPreparingRows
                && chat.drawnRows.contains { entry in
                    if case .turn(let turn) = entry { return turn.localPreviews == [preview] }
                    return false
                }
        })
        let matching = chat.drawnRows.filter { $0.id == "s:\(sent.id)" }
        #expect(matching.count == 1)
        guard case .turn(let turn)? = matching.first else {
            Issue.record("the stored photo did not draw as a turn at the messages level")
            return
        }
        #expect(turn.localPreviews == [preview])
        #expect(chat.drawnRows.allSatisfy { $0.sentRecord == nil })
    }

    /// A photo sent from another device has no preview on this phone. Its
    /// file's name and kind stand in for it.
    @Test func aPhotoFromAnotherDeviceIsStillDescribed() throws {
        let stored = AgentTranscriptMessage(
            ordinal: 11, role: "user", text: "", blockSummaries: [],
            files: [AgentMessageFile(mime: "image/png", filename: "shot.png", byteCount: 4096)],
            createdAtMs: Self.sentAtMs)
        let rows = ChatTranscriptFixture.foldedRows(of: [stored], values: ChatTranscriptFixture.messagesOnly)

        guard case .turn(let turn)? = try #require(rows.first), rows.count == 1 else {
            Issue.record("a photo from another device produced no single turn row")
            return
        }
        #expect(turn.localPreviews.isEmpty)
        let file = try #require(turn.files.first)
        #expect(TranscriptRowView.fileLabel(for: file).contains("shot.png"))
    }

    /// When a message comes back with neither words nor file descriptions, it
    /// still draws a row rather than disappearing.
    @Test func aMessageWithNoDescribedFilesStillDrawsARow() async throws {
        let rows = try await ChatScreenSupport.drawnRows(
            [.person("", message: 11, id: "no-descriptions")], sent: [])

        #expect(rows.count == 1)
        guard case .turn(let turn) = try #require(rows.first) else {
            Issue.record("a captionless message with no described files drew no turn")
            return
        }
        #expect(turn.text.isEmpty && turn.files.isEmpty)
    }
}

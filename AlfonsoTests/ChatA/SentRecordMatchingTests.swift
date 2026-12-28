import Foundation
import UIKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Fixed turns and records for tests of messages and their photos, shared with
/// outbox and recorded-send suites.
@MainActor
struct SentRecordMatchingTests {
    static let base: TimeInterval = 1_800_000_000

    static func at(_ seconds: Double) -> Int64 { Int64((base + seconds) * 1000) }

    static let injected = "<system-reminder>\nWake digest\n</system-reminder>"
    static let captioned = "2 problems: the transcript choices"

    static func user(_ ordinal: Int64, _ seconds: Double, _ text: String, file: Bool) -> AgentTranscriptMessage {
        var turn = AgentTranscriptMessage(
            ordinal: ordinal, role: "user", messageID: "msg_u\(ordinal)", text: text, blockSummaries: [])
        turn.createdAtMs = at(seconds)
        if file { turn.files = [AgentMessageFile(mime: "image/png", filename: "image.png")] }
        return turn
    }

    static func reply(_ ordinal: Int64, _ seconds: Double) -> AgentTranscriptMessage {
        var turn = AgentTranscriptMessage(
            ordinal: ordinal, role: "assistant", messageID: "msg_a\(ordinal)",
            text: "reply \(ordinal)", blockSummaries: [])
        turn.createdAtMs = at(seconds)
        turn.completion = .completed(atMs: at(seconds))
        turn.replyMethod = "text"
        return turn
    }

    static func turns(through throughSeconds: Double = .infinity) -> [AgentTranscriptMessage] {
        let users: [(Double, String, Bool)] = [
            (1902.927, "While we wait", false),
            (3739.728, injected, false), (3922.312, injected, false),
            (4709.896, injected, false), (4730.713, injected, false),
            (5126.495, injected, false), (5192.341, injected, false),
            (5742.887, injected, false), (6004.755, injected, false),
            (6439.082, injected, false),
            (6531.829, captioned, true),
            (6544.641, "", true),
        ]
        var out: [AgentTranscriptMessage] = []
        var ordinal: Int64 = 1
        for (seconds, text, file) in users where seconds <= throughSeconds {
            var echoed = user(ordinal, seconds, text, file: file)
            if seconds >= 6531 { echoed.clientMessageID = "fixture-\(text)" }
            out.append(echoed); ordinal += 1
            out.append(reply(ordinal, seconds + 4)); ordinal += 1
        }
        return out
    }

    static func record(_ text: String, _ seconds: Double, delivered: Bool, preview: UInt8) -> SentMessage {
        var message = SentMessage(
            text: text, sentAt: Date(timeIntervalSince1970: base + seconds),
            attachments: [SentAttachment(filename: "image.png", mime: "image/png",
                                         encodedByteCount: 10, thumbnail: Data([preview]))])
        message.clientMessageID = "fixture-\(text)"
        if delivered { message.deliveredAt = Date(timeIntervalSince1970: base + seconds + 5) }
        return message
    }

    static func userTurns(_ entries: [AlfonChatEntry]) -> [AgentTranscriptMessage] {
        entries.compactMap { entry in
            if case let .turn(turn) = entry, turn.isFromUser { return turn }
            return nil
        }
    }

    static func localCopies(_ entries: [AlfonChatEntry]) -> [SentMessage] {
        entries.compactMap { entry in
            if case let .sent(message) = entry { return message }
            return nil
        }
    }

    /// Two messages sent back to back with photos, one with words and one
    /// without, each keep their own picture on their own row when the list
    /// holds them, with nothing left drawn beside them.
    @Test func twoBackToBackPhotosEachKeepTheirOwnPhoto() async throws {
        let firstPreview = Data("FIRST".utf8)
        let secondPreview = Data("SECOND".utf8)
        let file: [String: Any] = ["mime": "image/png", "filename": "image.png", "byteCount": 10]
        var captioned = SentMessage(
            id: "cap-shot", text: Self.captioned, sentAt: Date(timeIntervalSince1970: 1_800_006_511),
            attachments: [
                SentAttachment(filename: "image.png", mime: "image/png", encodedByteCount: 10, thumbnail: firstPreview),
            ])
        captioned.deliveredAt = captioned.sentAt
        var bare = SentMessage(
            id: "bare-shot", text: "", sentAt: Date(timeIntervalSince1970: 1_800_006_540),
            attachments: [
                SentAttachment(filename: "image.png", mime: "image/png", encodedByteCount: 10, thumbnail: secondPreview),
            ])
        bare.deliveredAt = bare.sentAt

        let rows = try await ChatScreenSupport.drawnRows([
            .person("While we wait", message: 1, id: "desktop-note"),
            .passage("On it.", message: 2),
            .person(Self.captioned, message: 3, id: captioned.id, files: [file]),
            .person("", message: 4, id: bare.id, files: [file]),
        ], sent: [captioned, bare])

        #expect(rows.allSatisfy { $0.sentRecord == nil }, "a sent message was drawn beside its stored row")
        let desktop = try #require(rows.firstIndex { $0.id == "s:desktop-note" })
        let capIndex = try #require(rows.firstIndex { $0.id == "s:cap-shot" })
        let bareIndex = try #require(rows.firstIndex { $0.id == "s:bare-shot" })
        #expect(desktop < capIndex && capIndex < bareIndex, "the stored messages lost their list order")
        #expect(rows.count == 4)

        guard case .turn(let capTurn) = rows[capIndex], case .turn(let bareTurn) = rows[bareIndex] else {
            Issue.record("the two stored photo messages did not draw as turns")
            return
        }
        #expect(capTurn.text == Self.captioned)
        #expect(capTurn.localPreviews == [firstPreview], "the captioned send's photo moved")
        #expect(bareTurn.localPreviews == [secondPreview], "the bare screenshot's photo moved")
        for (index, row) in rows.enumerated() where index != capIndex && index != bareIndex {
            if case .turn(let turn) = row {
                #expect(turn.localPreviews.isEmpty, "a photo landed on another message: \(turn.text)")
            }
        }
    }

    /// The computer can store a message under text of its own, such as a
    /// reminder block. The id still names this phone's photo, which goes on
    /// that row and nowhere else.
    @Test func aStoredEchoKeepsItsPhotoWhateverTextTheComputerStored() async throws {
        let preview = Data("PHOTO".utf8)
        var photo = SentMessage(id: "injected-echo", text: "", sentAt: Date(timeIntervalSince1970: 1))
        photo.deliveredAt = photo.sentAt
        photo.attachments = [
            SentAttachment(filename: "photo.png", mime: "image/png", encodedByteCount: 1, thumbnail: preview),
        ]
        let rows = try await ChatScreenSupport.drawnRows(
            [.person(Self.injected, message: 1, id: photo.id)], sent: [photo])

        #expect(rows.count == 1)
        guard case .turn(let turn)? = rows.first else {
            Issue.record("the stored message did not draw as a turn")
            return
        }
        #expect(turn.localPreviews == [preview])
        #expect(turn.localPhotoKeys == [SentPhotoKey(message: photo.id, index: 0)])
        #expect(rows.allSatisfy { $0.sentRecord == nil })
    }

    /// A message on this phone still waiting to go out does not give its words
    /// or its photo to an entry with the same words under another id, and its
    /// own row stays on screen.
    @Test func anUnmatchedRecordIsNeverPairedByWordsAndStaysVisible() async throws {
        let session = UUID().uuidString
        let preview = Data("OWN-PHOTO".utf8)
        let record = SentMessage(
            id: "unmatched-phone", text: "same words", sentAt: Date(timeIntervalSince1970: 100),
            attachments: [SentAttachment(filename: "photo.png", mime: "image/png", encodedByteCount: 1, thumbnail: preview)])
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        await store.append(record, forSession: session)
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        let sender = RecordMatchingOfflineSender()
        outbox.enqueue(record: record, session: session, computer: nil, attachments: [],
                       sender: sender, store: store, route: .occipital)
        let computer = ChatListComputer([.person("same words", message: 1, id: "other-phone"), .chat(isWorking: false)])
        let screen = try ChatScreenSupport.makeScreen(
            client: computer, session: session, sender: sender, store: store, outbox: outbox)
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
                && chat.drawnRows.contains { $0.id == "s:other-phone" }
                && chat.drawnRows.compactMap(\.sentRecord).count == 1
        })
        let rows = chat.drawnRows.filter { $0.id != "now" }
        try #require(rows.count == 2)
        let stored = try #require(rows.first { $0.id == "s:other-phone" })
        guard case .turn(let turn) = stored else {
            Issue.record("the other phone's message did not draw as a turn")
            return
        }
        #expect(turn.clientMessageID == "other-phone")
        #expect(turn.text == "same words")
        #expect(turn.localPreviews.isEmpty && turn.localPhotoKeys.isEmpty)
        let own = try #require(rows.first { $0.sentRecord != nil }?.sentRecord)
        #expect(own.id == record.id && own.text == "same words")
        #expect(own.attachments.first?.thumbnail == preview)
    }

    /// Pending rows stand in the order their records were written on the
    /// phone, even when the phone's clock went backwards between the two sends.
    @Test func pendingRecordsKeepSendOrderDespiteClockReversal() async throws {
        let session = UUID().uuidString
        let first = SentMessage(id: "first-send", text: "first send", sentAt: Date(timeIntervalSince1970: 200))
        let second = SentMessage(id: "second-send", text: "second send", sentAt: Date(timeIntervalSince1970: 100))
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        for record in [first, second] {
            await store.append(record, forSession: session)
        }
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        let sender = RecordMatchingOfflineSender()
        for record in [first, second] {
            outbox.enqueue(record: record, session: session, computer: nil, attachments: [],
                           sender: sender, store: store, route: .occipital)
        }
        let screen = try ChatScreenSupport.makeScreen(
            client: ChatListComputer([.passage("reply", message: 1), .chat(isWorking: false)]),
            session: session, sender: sender, store: store, outbox: outbox)
        let chat = screen.controller
        defer {
            chat.invalidateSessionRoute()
            screen.window.isHidden = true
            screen.window.rootViewController = nil
            outbox.stop()
        }

        await chat.sentReadTask?.value
        try #require(await ChatScreenSupport.eventually {
            chat.list.hasAnswered && chat.sentMessages.count == 2 && !chat.isPreparingRows
                && chat.drawnRows.compactMap(\.sentRecord).count == 2
        })
        let rows = chat.drawnRows.filter { $0.id != "now" }
        #expect(rows.compactMap(\.sentRecord).map(\.id) == [first.id, second.id])
        #expect(rows.first?.replyTurn?.text == "reply")
        #expect(rows.last?.sentRecord?.id == second.id)
    }

    /// The line explaining how the last run ended stands after what the
    /// computer has stored and above messages still waiting to be taken.
    @Test func aRunOutcomeStandsBelowStoredRowsAndAboveWaitingMessages() async throws {
        let drawing = await ChatListSample.drawing([
            .passage("reply", message: 1),
            .waiting("next", id: "wait-1"),
            .chat(isWorking: false, ["lastRun": ["runId": "latest", "state": "failed", "reason": "provider_failure"]]),
        ])
        let rows = drawing.rows.filter { $0.id != "now" }
        try #require(rows.count == 3)
        #expect(rows[0].replyTurn?.text == "reply")
        guard case .runOutcome(let run) = rows[1] else {
            Issue.record("the run outcome did not stand between stored and waiting rows")
            return
        }
        #expect(run.state == "failed" && run.reason == "provider_failure")
        #expect(rows[2].id == AlfonChatEntry.sentID("wait-1"))
    }
}

/// Fails each attempt before anything leaves the phone, so the outbox keeps
/// holding the record for an hour.
private actor RecordMatchingOfflineSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
    ) async throws -> EnqueueMessageOutcome {
        throw UndispatchedCallError(ManagementCallError(message: "offline"))
    }
}

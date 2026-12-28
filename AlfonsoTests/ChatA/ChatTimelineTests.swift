import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Fails each send before anything leaves the phone, so the outbox keeps
/// holding the message and does not try again for an hour.
private actor TimelineOfflineSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
    ) async throws -> EnqueueMessageOutcome {
        throw UndispatchedCallError(ManagementCallError(message: "offline"))
    }
}

/// How the chat's screen draws messages this phone sent alongside the entries
/// Chat Views serves.
@MainActor
struct ChatTimelineTests {
    private static let base: Int64 = 1_760_000_000_000

    private func turn(
        _ ordinal: Int64, _ role: String, _ text: String, atMs: Int64
    ) -> AgentTranscriptMessage {
        var row = AgentTranscriptMessage(
            ordinal: ordinal, role: role, clientMessageID: role == "user" ? "fixture-\(text)" : nil,
            text: text, blockSummaries: [], createdAtMs: atMs)
        if role == "assistant" { row.replyMethod = "text" }
        return row
    }

    /// Of two messages still held on the phone, the one the computer's list
    /// takes over is drawn once in its list place, and the other keeps its own
    /// row at the end while replies arrive around it.
    @Test func aListedSendReplacesOnlyItsOwnLocalRowWhileAnotherWaits() async throws {
        let session = UUID().uuidString
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let first = SentMessage(id: "send-1", text: "first", sentAt: Date(timeIntervalSince1970: 1_800_000_000))
        let second = SentMessage(id: "send-2", text: "second", sentAt: Date(timeIntervalSince1970: 1_800_000_001))
        for record in [first, second] { await store.append(record, forSession: session) }

        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        let sender = TimelineOfflineSender()
        for record in [first, second] {
            outbox.enqueue(record: record, session: session, computer: nil, attachments: [],
                           sender: sender, store: store, route: .occipital)
        }
        let computer = ChatListComputer([.passage("on it", message: 1), .chat(isWorking: false)])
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
            chat.list.hasAnswered && chat.sentMessages.count == 2 && !chat.isPreparingRows
                && chat.drawnRows.compactMap(\.sentRecord).map(\.id) == [first.id, second.id]
        })

        computer.put(.person("first", message: 2, id: first.id), .passage("working on first", message: 3))

        try #require(await ChatScreenSupport.eventually {
            let sent = chat.drawnRows.compactMap(\.sentRecord).map(\.id)
            return !chat.isPreparingRows && sent == [second.id] && chat.drawnRows.contains { entry in
                if case .turn(let turn) = entry { return turn.clientMessageID == first.id }
                return false
            }
        })

        let rows = chat.drawnRows.filter { $0.id != "now" }
        try #require(rows.count == 4)
        #expect(rows.filter { $0.id == "s:\(first.id)" }.count == 1, "the listed message appeared twice")
        #expect(rows.filter { $0.id == "s:\(second.id)" }.count == 1, "the waiting message appeared more than once")
        #expect(rows[0].replyTurn?.text == "on it")
        #expect(rows[2].replyTurn?.text == "working on first")
        guard case .turn(let landed) = rows[1] else {
            Issue.record("the listed message did not draw in its stored place")
            return
        }
        #expect(landed.clientMessageID == first.id && landed.text == "first")
        #expect(rows[3].sentRecord?.id == second.id && rows[3].sentRecord?.text == "second")
    }

    /// Without records of this phone's own, the list's messages stand as served.
    @Test func aTranscriptWithNoLocalSendsRendersUnchanged() {
        let rows = ChatTranscriptFixture.foldedRows(of: [
            turn(1, "assistant", "a", atMs: Self.base),
            turn(2, "user", "b", atMs: Self.base + 1_000),
        ])
        #expect(rows.count == 2)
        #expect(rows.compactMap(\.replyTurn).map(\.text) == ["a", "b"])
        #expect(rows.allSatisfy { $0.sentRecord == nil })
    }
}

/// How a person message that came back without its file descriptions is drawn.
struct DroppedContentTurnTests {
    /// The row names the file with a pill rather than drawing a bare timestamp.
    ///
    /// Once a file descriptor or a preview is drawn, or a part the computer
    /// could not show draws its own line, the generic label must give way to
    /// them. Both the drawn row and its measured height apply the same guard,
    /// which is why the scan finds each piece twice.
    @Test func aphotoOnlyTurnIsNamedNotBlank() throws {
        let source = try AlfonChatSource.read()
        #expect(source.contains("\"Sent a file\", systemImage: \"paperclip\", accent: true"), """
            a person message with no files and no words renders as a bare timestamp with nothing \
            above it, so the message the reader sent looks like an empty row
            """)
        #expect(source.contains("} else if message.isFromUser, message.blockSummaries.isEmpty,"), """
            the empty-message branch is not guarded to the person's own messages with no tool \
            activity, so an agent message mid-generation would be labelled as a file
            """)
        let guardLine = "message.files.isEmpty, message.localFiles.isEmpty, previewSlots.isEmpty, message.unreadableParts == 0,"
        #expect(source.components(separatedBy: guardLine).count - 1 == 2, """
            the placeholder is not suppressed when files or a preview are drawn, in both the drawn \
            row and its measured height, so a photo renders as both a picture and a placeholder
            """)
        #expect(source.components(separatedBy: "!message.hasOnlyHostParts {").count - 1 == 2)
    }

    /// An agent's empty message is never labelled as a file the person sent.
    @Test func anagentEmptyTurnIsNotLabelled() throws {
        let source = try AlfonChatSource.read()
        let beforeLabel = try #require(source.components(separatedBy: "\"Sent a file\"").first)
        let branch = try #require(beforeLabel.components(separatedBy: "} else if ").last?.prefix(80))
        #expect(branch.contains("message.isFromUser"), """
            the file label is reachable for an agent message, which would describe an \
            unfinished reply as a file the reader sent
            """)
    }
}

/// File descriptors on a message row, decoded and labelled for a row.
@MainActor
struct TranscriptFileDescriptorTests {
    /// A described file reaches the message.
    @Test func afileDescriptorIsDecoded() throws {
        let file = try #require(descriptorMessage([[
            "mime": "image/png", "filename": "shot.png",
            "byteCount": 381_579, "attachmentId": "att_a1b2",
        ]])?.files.first, "a described file did not reach the message")

        #expect(file.mime == "image/png")
        #expect(file.filename == "shot.png")
        #expect(file.byteCount == 381_579)
        #expect(file.attachmentID == "att_a1b2")
    }

    /// A file with no upload handle is still described, since a file attached
    /// on another device has none.
    @Test func afileWithoutAHandleIsStillDescribed() throws {
        let file = try #require(
            descriptorMessage([["mime": "image/jpeg", "filename": "desk.jpg", "byteCount": 90_000]])?.files.first)

        #expect(file.attachmentID == nil)
        #expect(TranscriptRowView.fileLabel(for: file).contains("desk.jpg"))
    }

    /// A file with no size is named without one, never with a fabricated zero.
    @Test func amissingSizeIsOmittedRatherThanShownAsZero() throws {
        let file = try #require(descriptorMessage([["mime": "image/png", "filename": "linked.png"]])?.files.first)

        // Asserted on the model as well as the label: the label leaves out a zero
        // as readily as an absent size, while byteCount is what later readers use
        // as a measurement.
        #expect(file.byteCount == nil, """
            an unmeasured size decoded as \(String(describing: file.byteCount)) rather than absent
            """)
        #expect(TranscriptRowView.fileLabel(for: file) == "linked.png")
    }

    /// A file with no name at all is described by kind rather than left blank.
    @Test func anunnamedFileIsDescribedByKind() throws {
        let file = try #require(descriptorMessage([["mime": "image/png", "byteCount": 2048]])?.files.first)

        #expect(TranscriptRowView.fileLabel(for: file).hasPrefix("Image"))
        #expect(TranscriptRowView.fileIcon(for: file) == "photo")
    }

    /// An omitted file list decodes to no files.
    @Test func amessageWithoutFilesDecodesToNone() {
        let message = AgentTranscriptDecoder.message(from: [
            "ordinal": 1, "role": "user", "text": "hello", "blockSummaries": [],
        ])
        #expect(message?.files.isEmpty == true)
    }
}

/// Descriptors produced by the computer's own descriptor builder, kept as they
/// arrived so a renamed or recased field fails on the phone's side.
@MainActor
struct ProducedDescriptorShapeTests {
    @Test func aproducedDescriptorDecodesWhole() throws {
        let file = try #require(
            descriptorMessage([["mime": "image/png", "filename": "image.png", "byteCount": 733_676]])?.files.first)

        #expect(file.mime == "image/png")
        #expect(file.filename == "image.png")
        #expect(file.byteCount == 733_676)
        #expect(TranscriptRowView.fileLabel(for: file) == "image.png · 734 KB")
    }

    /// A file attached on another device carries no upload handle, and that is
    /// the normal case.
    @Test func adesktopAttachedFileHasNoHandle() throws {
        let file = try #require(
            descriptorMessage([["mime": "image/png", "filename": "image.png", "byteCount": 103_521]])?.files.first)

        #expect(file.attachmentID == nil)
        #expect(TranscriptRowView.fileLabel(for: file).contains("image.png"),
                "a file without a handle must still be named")
        #expect(TranscriptRowView.fileIcon(for: file) == "photo")
    }

    /// Sizes run to hundreds of kilobytes and arrive as several numeric types.
    @Test func alargeSizeDecodesRegardlessOfNumericType() throws {
        for raw in [NSNumber(value: 733_676), NSNumber(value: Int64(733_676))] {
            let file = try #require(
                descriptorMessage([["mime": "image/png", "filename": "image.png", "byteCount": raw]])?.files.first)
            #expect(file.byteCount == 733_676, "a \(type(of: raw)) size was dropped")
        }
    }
}

/// Decodes one user message row carrying `files`, with no `parts` array, as
/// rows without file parts serve them.
private func descriptorMessage(_ files: [[String: Any]]) -> AgentTranscriptMessage? {
    AgentTranscriptDecoder.message(from: [
        "ordinal": 4, "role": "user", "text": "",
        "blockSummaries": [], "files": files,
    ])
}

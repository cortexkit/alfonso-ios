import Foundation
import Testing
import UIKit
@testable import Alfonso

private actor PromptPhotoLibrary: SentPhotoLibraryAccess {
    let reference: SentPhotoLibraryReference
    let bytes: Data
    var networkFlags: [Bool] = []
    init(reference: SentPhotoLibraryReference, bytes: Data) { self.reference = reference; self.bytes = bytes }
    func asset(for identifier: String) async -> SentPhotoLibraryReference? { identifier == reference.localIdentifier ? reference : nil }
    func imageData(for identifier: String, networkAccessAllowed: Bool) async -> Data? {
        networkFlags.append(networkAccessAllowed)
        return identifier == reference.localIdentifier ? bytes : nil
    }
}

@Suite(.serialized) @MainActor
struct PromptFileRenderingTests {
    private static var window: UIWindow?
    private var fixtureRoot: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-reader-files-v1") }

    private func recordedMessages() throws -> [AgentTranscriptMessage] {
        let data = try Data(contentsOf: fixtureRoot.appendingPathComponent("01-files-newest-page.json"))
        let body = try FedManagementClient.decodeReply(body: data, method: FedOperation.sessionTranscriptPage.rawValue)
        let object = try #require(TranscriptJSONNormalizer.camelize(JSONSerialization.jsonObject(with: body)) as? [String: Any])
        return try #require(object["messages"] as? [[String: Any]]).compactMap { AgentTranscriptDecoder.message(from: $0) }
    }

    @Test func recordedFilesAndPartialPartsDecodeThroughTheRealNormalizer() throws {
        let manifest = try String(contentsOf: fixtureRoot.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        #expect(manifest.split(separator: "\n").count == 2)
        for line in manifest.split(separator: "\n") {
            let fields = line.split(separator: " ")
            #expect(AttachmentUploadPlan.digestHex(of: try Data(contentsOf: fixtureRoot.appendingPathComponent(String(fields[1])))) == String(fields[0]))
        }
        let messages = try recordedMessages()
        try #require(messages.count == 2)
        #expect(messages.map(\.text) == ["S0_TAIL_KEEP", ""])
        #expect(messages.map { $0.files.count } == [1, 1])
        #expect(messages[1].files[0].partIndex == 0)
        let variants: [[String: Any]] = [["filename": "shot.jpg", "mime": "image/jpeg", "byte_count": 1_200_000],
                                       ["mime": "image/jpeg", "byte_count": 1_200_000], ["filename": "notes.txt"], [:]]
        for fields in variants {
            var part = fields
            part["type"] = "file"
            let object = try #require(TranscriptJSONNormalizer.camelize(["messages": [["ordinal": 1, "role": "user", "parts": [part]]]]) as? [String: Any])
            let decoded = AgentTranscriptDecoder.decode(object)
            let file = try #require(decoded.messages.first?.files.first)
            #expect(file.filename == fields["filename"] as? String)
            #expect(file.mime == fields["mime"] as? String)
            #expect(file.byteCount == fields["byte_count"] as? Int)
            #expect(file.isStoredPart)
            let entry = AlfonChatEntry.turn(decoded.messages[0])
            #expect(TranscriptRowView.height(entry: entry, width: 390)
                == ceil(TranscriptRowView.fileLineHeight + TranscriptRowView.outerVerticalPadding(for: entry) * 2))
        }
    }

    @Test func ownPhotoUsesLandedIdAndFileOrderWhileForeignFileStaysAChipWithExactHeights() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = SentPhotoStore(directory: root.appendingPathComponent("Photos"))
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).pngData { context in
            UIColor.systemIndigo.setFill(); context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            UIColor.systemYellow.setFill(); context.fill(CGRect(x: 110, y: 30, width: 100, height: 100))
        }
        await photos.keep(bytes, message: "landed-id", index: 1)
        var own = try #require(recordedMessages().last)
        own.clientMessageID = "landed-id"
        own.files.insert(AgentMessageFile(mime: "application/pdf", filename: "notes.pdf"), at: 0)
        let hydrated = await PromptStoredPhotos.messages([own], session: "s", photos: photos, sent: sent)[0]
        #expect(hydrated.files[0].thumbnail == nil)
        #expect(hydrated.files[1].thumbnail != nil)
        #expect(hydrated.files[1].localPhotoKey == SentPhotoKey(message: "landed-id", index: 1))
        #expect(TranscriptRowView.previewSlots(for: hydrated).count == 1)
        #expect(TranscriptRowView.describedFiles(for: hydrated).map(\.filename) == ["notes.pdf"])
        var ownPhoto = hydrated
        ownPhoto.files.removeFirst()
        var foreign = try #require(recordedMessages().last)
        foreign.clientMessageID = "foreign-id"
        let foreignHydrated = await PromptStoredPhotos.messages([foreign], session: "s", photos: photos, sent: sent)[0]
        #expect(TranscriptRowView.previewSlots(for: foreignHydrated).isEmpty)
        #expect(TranscriptRowView.fileLabel(for: foreignHydrated.files[0]) == "pixel.png · Photo · 69 bytes")
        #expect(TranscriptRowView.height(entry: .turn(foreignHydrated), width: 390)
            == ceil(TranscriptRowView.fileLineHeight + TranscriptRowView.outerVerticalPadding(for: .turn(foreignHydrated)) * 2))
        for style in [UIUserInterfaceStyle.light, .dark] {
            try render(ownPhoto, name: "own-photo", style: style)
            try render(foreignHydrated, name: "file-chip", style: style)
        }
        #expect(await photos.bytes(message: "landed-id", index: 1) == bytes)
    }

    private static func file(_ name: String, mime: String, byteCount: Int) -> [String: Any] {
        ["filename": name, "mime": mime, "byteCount": byteCount]
    }

    /// A message can go out again under another id than its record's. It stays
    /// one row with its photo, whether the chat's list says that it was refused
    /// or that it has its place in the chat.
    @Test func aMessageSentAgainUnderAnotherIdIsOneRowWithItsPhoto() async throws {
        var record = SentMessage(id: "original-phone-id", text: "Look", sentAt: Date(timeIntervalSince1970: 1))
        record.clientMessageID = "fallback-id"
        record.deliveredAt = record.sentAt
        record.attachments = [
            SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: 7, thumbnail: Data([7])),
        ]
        let stored = ChatListSample.person("Look", message: 1, id: "fallback-id",
                                           files: [Self.file("photo.jpg", mime: "image/jpeg", byteCount: 7)])
        let rows = try await ChatScreenSupport.drawnRows([stored], sent: [record])
        #expect(rows.count == 1)
        guard case .turn(let turn)? = rows.first else { Issue.record("Expected the stored message"); return }
        #expect(turn.localPreviews == [Data([7])])
        #expect(turn.localPhotoKeys == [SentPhotoKey(message: record.id, index: 0)])

        let refused = try await ChatScreenSupport.drawnRows(
            [.waiting("Look", id: "fallback-id", state: "refused")], sent: [record])
        #expect(refused.count == 1)
        guard case .heldSend(let shown, let status)? = refused.first else { Issue.record("Expected the refused message"); return }
        #expect(shown.id == record.id && shown.attachments == record.attachments)
        #expect(status.text == "Didn't reach Sable" && status.isUnsent)

        let receipts = TranscriptQueuedSends(entries: [
            .init(clientMessageId: "fallback-id", acceptedAtMs: 1_000, state: "unsent"),
        ])
        #expect(receipts.presentation(for: record, agentName: "Ada", storedIDs: [], retried: [])?.canSendAgain == true)
        #expect(receipts.presentation(for: record, agentName: "Ada", storedIDs: [], retried: [record.id])?.canSendAgain == false)
    }

    @Test func aLibraryReferenceHydratesAMimeLessFileWithoutDownloadingOrCopyingTheOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).pngData { context in
            UIColor.systemBlue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let reference = SentPhotoLibraryReference(localIdentifier: "photo-asset", modificationDate: Date(timeIntervalSince1970: 1))
        let library = PromptPhotoLibrary(reference: reference, bytes: bytes)
        let photos = SentPhotoStore(directory: root, libraryLoader: SentPhotoLibraryLoader(library: library))
        await photos.keep(bytes, message: "library-send", index: 0, libraryReference: reference)
        var turn = try #require(recordedMessages().last)
        turn.clientMessageID = "library-send"
        turn.files[0].mime = nil
        let hydrated = await PromptStoredPhotos.messages([turn], session: "s", photos: photos,
            sent: SentMessageStore(directory: root.appendingPathComponent("Sent")))[0]
        #expect(hydrated.files[0].thumbnail != nil)
        #expect(hydrated.files[0].localPhotoKey == SentPhotoKey(message: "library-send", index: 0))
        #expect(await library.networkFlags == [false])
        #expect((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("contents").path).count) == 0)
    }

    /// The first rows of a chat, before the screen has read what this phone
    /// sent in it. `ChatListDrawer`, which makes them, must have put the
    /// phone's own pictures and files into them already.
    private func firstRows(_ entries: [ChatListSample], session: String, photos: SentPhotoStore,
                           sent: SentMessageStore) async -> [AlfonChatEntry] {
        let drawer = ChatListDrawer(table: ChatLevelsTable.load(), pictures: { messages in
            await PromptStoredPhotos.messages(messages, session: session, photos: photos, sent: sent)
        })
        return await ChatListSample.drawing(entries, by: drawer).rows
    }

    /// A photo that comes a moment after its row would push the chat away
    /// under the reader's eyes.
    @Test func aPhotoThisPhoneSentIsInItsRowFromTheFirstDrawing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40)).pngData { context in
            UIColor.systemPurple.setFill(); context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        }
        let photos = SentPhotoStore(directory: root.appendingPathComponent("Photos"))
        await photos.keep(bytes, message: id, index: 0)
        let rows = await firstRows(
            [.person("", message: 1, id: id, files: [Self.file("pixel.png", mime: "image/png", byteCount: 69)])],
            session: "s", photos: photos, sent: SentMessageStore(directory: root.appendingPathComponent("Sent")))
        guard case .turn(let turn)? = rows.first else { Issue.record("Expected the photo's row"); return }
        #expect(turn.files.first?.thumbnail != nil)
        #expect(turn.files.first?.localPhotoKey == SentPhotoKey(message: id, index: 0))
        #expect(TranscriptRowView.previewSlots(for: turn).count == 1)
        #expect(TranscriptRowView.describedFiles(for: turn).isEmpty)
    }

    @Test func v2ThumbnailsFramesAndFileChipsRenderAtExactHeightsOnLightAndDarkPaper() async throws {
        let page = try ReaderMediaSamples.page()
        let cache = TranscriptAttachmentThumbnailCache()
        _ = cache.applying(to: page.messages)
        let base = try MediaSampleClient(["02-thumb"])
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        let digest = try ReaderMediaSamples.digest("02-thumb")
        #expect(await cache.fetch(.mediaDigest(digest), harness: "opencode2", session: "ses_head", client: client))
        var photo = cache.applying(to: page.messages)[2]
        photo.text = ""
        let layout = TranscriptMediaLayout()
        guard case .turn(let sized) = layout.applying(to: [.turn(photo)])[0] else { Issue.record("Expected photo row"); return }
        #expect(TranscriptRowView.previewSlots(for: sized).first?.size == CGSize(width: 4, height: 8))
        #expect(TranscriptRowView.thumbnailDemands(for: sized).isEmpty)
        var unknown = photo
        unknown.files[0].width = nil; unknown.files[0].height = nil
        guard case .turn(let fixed) = TranscriptMediaLayout().applying(to: [.turn(unknown)])[0] else { Issue.record("Expected fixed frame"); return }
        #expect(TranscriptRowView.previewSlots(for: fixed).first?.cropsToFill == true)
        var chip = page.messages[3]
        chip.text = ""
        #expect(TranscriptRowView.thumbnailDemands(for: chip).isEmpty)
        #expect(TranscriptRowView.previewSlots(for: chip).isEmpty)
        for style in [UIUserInterfaceStyle.light, .dark] {
            try render(sized, name: "occipital-thumb", style: style)
            try render(fixed, name: "occipital-size-less-frame", style: style)
            try render(chip, name: "occipital-file-chip", style: style)
        }
    }

    @Test func aSizeLessLandscapeFrameKeepsItsHeightUntilANewDrawAndUsesThePhoneCopyFirst() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 160), format: format).pngData { context in
            UIColor.systemOrange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 320, height: 160))
        }
        var message = AgentTranscriptMessage(ordinal: 1, role: "user", messageID: "late-size", text: "", blockSummaries: [], files: [
            AgentMessageFile(mime: "image/png", filename: "late.png", sha256: AttachmentUploadPlan.digestHex(of: bytes))])
        let draw = TranscriptMediaLayout()
        let first = draw.applying(to: [.turn(message)])[0]
        // A person's photo with a message's room above and below.
        let room = 2 * TranscriptRowView.outerVerticalPadding(for: first)
        let single = TranscriptRowView.singlePreviewMaxSide + room
        #expect(TranscriptRowView.height(entry: first, width: 390) == single)
        message.files[0].width = 320; message.files[0].height = 160
        message.files[0].thumbnail = bytes
        let later = draw.applying(to: [.turn(message)])[0]
        #expect(TranscriptRowView.height(entry: later, width: 390) == single)
        guard case .turn(let frozen) = later else { Issue.record("Expected frozen photo"); return }
        #expect(TranscriptRowView.previewSlots(for: frozen).first?.cropsToFill == true)
        #expect(TranscriptRowView.height(entry: TranscriptMediaLayout().applying(to: [.turn(message)])[0], width: 390)
            == TranscriptRowView.previewTileSide + room)
        message.files[0].thumbnail = nil
        message.localPreviews = [bytes]
        message.localPhotoKeys = [.init(message: "phone-id", index: 0)]
        #expect(TranscriptRowView.thumbnailDemands(for: message).isEmpty)
        #expect(TranscriptRowView.previewSlots(for: message).first?.image != nil)
        #expect(TranscriptRowView.previewSlots(for: message).first?.source?.keptPhotoKey == SentPhotoKey(message: "phone-id", index: 0))
    }

    @Test func aTextFileKeepsTheUserBubbleWidthAndMeasuredHeightBeforeAndAfterLanding() async throws {
        let text = "Tried to send via share sheet, didn't work"
        let filename = "alfonso-connection-log-2026-11-30T14-14-14Z.txt"
        let byteCount = 850_000
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SentMessageStore(directory: root)
        let record = SentMessage(text: text, attachments: [.init(
            filename: filename, mime: "text/plain", encodedByteCount: byteCount, thumbnail: nil)])
        _ = await store.append(record, forSession: "file-send")
        var sending = try #require(await store.messages(forSession: "file-send").first)
        let progress = AttachmentUploadProgress(uploadID: "file", acknowledgedBytes: 420_000, totalBytes: byteCount)
        sending.outboxStanding = OutboxStanding(problem: nil, provablyUnsent: false, uploadProgress: [0: progress])
        let pending = AlfonChatEntry.sent(sending)

        let landed = try await ChatScreenSupport.drawnRows(
            [.person(text, message: 1, id: record.id, files: [Self.file(filename, mime: "text/plain", byteCount: byteCount)])],
            sent: [record])
        #expect(landed.count == 1)
        let landedEntry = try #require(landed.first)
        guard case .turn(let turn) = landedEntry else {
            Issue.record("Expected the stored message in place of the phone's record")
            return
        }
        let file = try #require(turn.files.first)
        #expect(turn.text == text)
        #expect(file.filename == filename)

        let pendingText = SentMessage(text: text)
        var landedText = turn
        landedText.files = []
        landedText.orderedReplyRowID = "text-only"
        // The stored message has the row of the phone's record. This list shows both, before and after the send.
        var landedCopy = turn
        landedCopy.orderedReplyRowID = "landed"
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            try await checkFileRows(
                [(.sent(pendingText), nil), (pending, filename),
                 (.turn(landedText), nil), (.turn(landedCopy), TranscriptRowView.fileLabel(for: file))],
                category: category)
        }
    }

    // MARK: Files that went to the project folder

    private static let typedWords = "Tried to send via share sheet, didn't work"
    private static let logName = "alfonso-connection-log-2026-11-30T14-14-14Z.txt"
    private static let logPath = "/Users/reader/Work/project/.cortexkit/uploads/2026-11-30/" + logName

    /// The record the chat keeps for a message whose file went to the project
    /// folder, with the path the send appended to its words.
    private func folderSend(text: String = typedWords, attachments: [SentAttachment]? = nil,
                            paths: [String]? = [logPath]) -> SentMessage {
        var record = SentMessage(text: text, sentAt: Date(timeIntervalSince1970: 1_796_000_000), attachments: attachments ?? [
            .init(filename: Self.logName, mime: "text/plain", encodedByteCount: 850_000, thumbnail: nil)])
        record.deliveredAt = record.sentAt
        record.uploadedPaths = paths
        return record
    }

    /// The computer's stored copy of a phone send: one text part, no files.
    private func storedCopy(_ text: String, clientID: String?, message: Int = 11) -> ChatListSample {
        .person(text, message: message, id: clientID)
    }

    private func landedTurn(_ stored: ChatListSample, sent: [SentMessage]) async throws -> AgentTranscriptMessage {
        let rows = try await ChatScreenSupport.drawnRows([stored], sent: sent)
        #expect(rows.count == 1, "one message drew \(rows.count) rows")
        guard case let .turn(turn) = try #require(rows.first) else {
            Issue.record("the stored copy did not replace the phone's record")
            throw CancellationError()
        }
        return turn
    }

    private func shownWords(_ turn: AgentTranscriptMessage) -> [String] {
        turn.userContent.map { content in
            switch content {
            case let .words(text): text
            case let .notice(_, _, text): text
            }
        }
    }

    private func pillLabels(_ turn: AgentTranscriptMessage) -> [String] {
        TranscriptRowView.describedFiles(for: turn).map(TranscriptRowView.fileLabel(for:))
    }

    private static let logLabel = "\(logName) · \(ByteCountFormatter.string(fromByteCount: 850_000, countStyle: .file))"

    /// The send from 30 November: a log file with a few words. Its stored copy
    /// is the words plus one `Uploaded file:` line and no file descriptor, so
    /// the landed row used to lose the file and show the raw path instead.
    @Test func aFolderUploadKeepsItsPillAndHidesTheLineThePhoneAppendedWhenItLands() async throws {
        let record = folderSend()
        let sentText = ShareUploadText.messageText(Self.typedWords, uploadedPaths: [Self.logPath])
        #expect(sentText == Self.typedWords + "\n\nUploaded file: " + Self.logPath)
        let landed = try await landedTurn(storedCopy(sentText, clientID: record.id), sent: [record])
        #expect(shownWords(landed) == [Self.typedWords])
        #expect(!landed.text.contains("Uploaded file:"))
        #expect(pillLabels(landed) == [Self.logLabel])

        let plain = try await landedTurn(storedCopy(Self.typedWords, clientID: nil, message: 10), sent: [])
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            try await checkFileRows([(.turn(plain), nil), (.turn(landed), Self.logLabel)],
                                    category: category, renders: "folder-upload-landed")
        }
    }

    /// A chat that is opened again can draw its rows before the screen has read
    /// what this phone sent. The row must show the pill and the typed words
    /// already then, at the height it had before the chat was closed.
    @Test func aChatOpenedAgainDrawsTheSameFolderUploadRowFromTheFirstDrawing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = "folder-upload-relaunch"
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        var record = folderSend()
        record.uploadedPaths = nil
        _ = await sent.append(record, forSession: session)
        await sent.noteUploadedPaths([Self.logPath], id: record.id, forSession: session)
        let stored = storedCopy(ShareUploadText.messageText(Self.typedWords, uploadedPaths: [Self.logPath]), clientID: record.id)
        var inMemory = record
        inMemory.uploadedPaths = [Self.logPath]
        let beforeClosing = try await landedTurn(stored, sent: [inMemory])

        // A fresh store reads the records back from disk, as after a relaunch.
        let reopened = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let records = await reopened.messages(forSession: session)
        #expect(records.first?.uploadedPaths == [Self.logPath])
        let afterReading = try await landedTurn(stored, sent: records)
        let first = await firstRows([stored], session: session,
                                    photos: SentPhotoStore(directory: root.appendingPathComponent("Photos")), sent: reopened)
        guard case .turn(let unread)? = first.first else { Issue.record("Expected the message's row"); return }
        let firstPaint = unread.showingTypedWords()
        for (moment, turn) in [("after the records were read", afterReading), ("in the first drawing", firstPaint)] {
            #expect(shownWords(turn) == [Self.typedWords], "\(moment)")
            #expect(pillLabels(turn) == [Self.logLabel], "\(moment)")
            #expect(TranscriptRowView.height(entry: .turn(turn), width: 402)
                    == TranscriptRowView.height(entry: .turn(beforeClosing), width: 402), "\(moment)")
        }
        let plain = try await landedTurn(storedCopy(Self.typedWords, clientID: nil, message: 10), sent: [])
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            try await checkFileRows([(.turn(plain), nil), (.turn(afterReading), Self.logLabel)],
                                    category: category, renders: "folder-upload-relaunch")
        }
    }

    /// A stored copy that isn't exactly what the phone sent keeps every word as
    /// stored, since the phone can't tell its own lines from a host's wrapping.
    /// The file still shows, because the echoed id says this phone sent it.
    @Test func aWrappedStoredCopyKeepsItsTextAndStillShowsThePill() async throws {
        let record = folderSend()
        let wrapped = "Message from the phone:\n" + ShareUploadText.messageText(Self.typedWords, uploadedPaths: [Self.logPath])
        let landed = try await landedTurn(storedCopy(wrapped, clientID: record.id), sent: [record])
        #expect(shownWords(landed) == [wrapped])
        #expect(pillLabels(landed) == [Self.logLabel])
        // A record written before paths were kept can't vouch for the lines either.
        let unknownPaths = folderSend(paths: nil)
        let sentText = ShareUploadText.messageText(Self.typedWords, uploadedPaths: [Self.logPath])
        let older = try await landedTurn(storedCopy(sentText, clientID: unknownPaths.id), sent: [unknownPaths])
        #expect(shownWords(older) == [sentText])
        #expect(pillLabels(older) == [Self.logLabel])

        let plain = try await landedTurn(storedCopy(wrapped, clientID: nil, message: 10), sent: [])
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            try await checkFileRows([(.turn(plain), nil), (.turn(landed), Self.logLabel)],
                                    category: category, renders: "folder-upload-wrapped", height: 900)
        }
    }

    /// Without this phone's record the text is someone else's: shown as
    /// stored, `Uploaded file:` lines included, and no pill is invented.
    @Test func aStoredCopyWithNoLocalRecordIsShownAsStored() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sentText = ShareUploadText.messageText(Self.typedWords, uploadedPaths: [Self.logPath])
        let stored = storedCopy(sentText, clientID: "another-device")
        let foreign = try #require(ChatListSample.read([stored]).first).message
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        _ = await sent.append(folderSend(), forSession: "s")
        let hydrated = await PromptStoredPhotos.messages(
            [foreign], session: "s", photos: SentPhotoStore(directory: root.appendingPathComponent("Photos")), sent: sent)
        #expect(hydrated == [foreign])
        let landed = try await landedTurn(stored, sent: [])
        #expect(shownWords(landed) == [sentText])
        #expect(pillLabels(landed).isEmpty)
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            try await checkFileRows([(.turn(landed), nil)],
                                    category: category, renders: "folder-upload-no-record", height: 900)
        }
    }

    /// A photo keeps its preview and a file sent beside it keeps its pill.
    @Test func aPhotoAndAFileSentTogetherBothCarryOver() async throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 120), format: format).pngData { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        }
        let record = folderSend(attachments: [
            .init(filename: "IMG_0001.jpg", mime: "image/jpeg", encodedByteCount: 40_000, thumbnail: thumbnail),
            .init(filename: Self.logName, mime: "text/plain", encodedByteCount: 850_000, thumbnail: nil)])
        let stored = storedCopy(ShareUploadText.messageText(Self.typedWords, uploadedPaths: [Self.logPath]), clientID: record.id)
        let landed = try await landedTurn(stored, sent: [record])
        #expect(landed.localPreviews == [thumbnail])
        #expect(TranscriptRowView.previewSlots(for: landed).count == 1)
        #expect(pillLabels(landed) == [Self.logLabel])
        #expect(shownWords(landed) == [Self.typedWords])

        let plain = try await landedTurn(storedCopy(Self.typedWords, clientID: nil, message: 10), sent: [])
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            try await checkFileRows([(.turn(plain), nil), (.turn(landed), Self.logLabel)],
                                    category: category, renders: "folder-upload-photo-and-file", height: 900)
        }
    }

    private func checkFileRows(
        _ entries: [(AlfonChatEntry, String?)], category: UIContentSizeCategory,
        renders: String = "file-bubble-renders", height: CGFloat = 400
    ) async throws {
        let width: CGFloat = 402
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = category
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        let layout = TranscriptExactFlowLayout()
        layout.estimatedItemSize = .zero
        layout.minimumLineSpacing = 12
        let collection = TranscriptCollectionView(frame: frame, collectionViewLayout: layout)
        collection.backgroundColor = AgentPagePalette.UIColors.paper
        collection.contentInsetAdjustmentBehavior = .never
        collection.sticksToBottom = false
        host.view.addSubview(collection)
        let controller = TranscriptCollectionController()
        collection.delegate = controller
        controller.install(on: collection)
        collection.prepareHeightsForWidth = { [weak controller] in controller?.prepareHeights(for: $0) }
        controller.update(entries: entries.map(\.0), version: ChatDrawVersion(number: 2001),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        for _ in 0..<3 { await Task.yield() }
        collection.layoutIfNeeded()
        try assertFileRows(entries, in: collection, category: category)
        try exportFileRows(collection, category: category, state: "fresh", renders: renders)

        // An existing cell must expand again after its available width changes.
        collection.frame.size.width = 155
        collection.layoutIfNeeded()
        collection.frame.size.width = width
        collection.layoutIfNeeded()
        try assertFileRows(entries, in: collection, category: category)
        try exportFileRows(collection, category: category, state: "resized", renders: renders)
    }

    private func assertFileRows(
        _ entries: [(AlfonChatEntry, String?)], in collection: TranscriptCollectionView,
        category: UIContentSizeCategory
    ) throws {
        let width = collection.bounds.width
        var plainWidth: CGFloat = 0
        for (index, pair) in entries.enumerated() {
            let (entry, filename) = pair
            let height = TranscriptRowView.height(entry: entry, width: width)
            let indexPath = IndexPath(item: index, section: 0)
            let cell = try #require(collection.cellForItem(at: indexPath) as? TranscriptRowCell)
            cell.layoutIfNeeded()
            #expect(cell.bounds.height == height)

            let bubble = try #require(descendants(of: cell, as: UserMessageBubbleView.self).first)
            let words = try #require(descendants(of: bubble, as: UITextView.self).first)
            #expect(bubble.traitCollection.preferredContentSizeCategory == category)
            let capsule = bubble.capsule.bounds.size
            let expectedWidth = UserMessageBubbleView.bubbleWidth(
                for: bubble.text, width: width - 2 * TranscriptRowView.horizontalPadding)
            #expect(abs(capsule.width - expectedWidth) <= 0.5,
                    "row \(index) drew a \(capsule.width)pt bubble instead of \(expectedWidth)pt")
            if let filename {
                let candidates = descendants(of: cell, as: UIView.self).filter {
                    $0.accessibilityLabel == filename || ($0 as? UILabel)?.attributedText?.string.hasSuffix(filename) == true
                }
                #expect(candidates.contains { !$0.isHidden && $0.bounds.width > 0 && $0.bounds.height > 0 },
                        "row \(index) did not show \(filename) at \(category.rawValue)")
                // A name too long for its pill is cut in the middle, as on the
                // desktop, so its kind and size stay readable.
                #expect(candidates.compactMap { $0 as? UILabel }.allSatisfy { $0.lineBreakMode == .byTruncatingMiddle })
                #expect(abs(capsule.width - plainWidth) <= 0.5,
                        "row \(index) drew a \(capsule.width)pt bubble vs \(plainWidth)pt without a file at \(category.rawValue)")
            } else {
                plainWidth = capsule.width
            }
            let fitted = cell.contentView.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(fitted - height) <= 0.5, "row \(index) measured \(height)pt but fits at \(fitted)pt")
            let needed = words.sizeThatFits(CGSize(width: words.bounds.width, height: .greatestFiniteMagnitude)).height
            #expect(needed <= words.bounds.height + 0.5,
                    "row \(index) drew \(words.bounds.width)pt-wide words that need \(needed)pt but have \(words.bounds.height)pt")
        }
    }

    private func exportFileRows(
        _ collection: TranscriptCollectionView, category: UIContentSizeCategory, state: String,
        renders: String
    ) throws {
        if let folder = try TestRenders.folder(renders) {
            let size = category == .large ? "large" : "axxxl"
            let name = "file-bubbles-\(state)-402-\(size).png"
            try UIGraphicsImageRenderer(size: collection.bounds.size).pngData { context in
                collection.layer.render(in: context.cgContext)
            }.write(to: folder.appendingPathComponent(name))
        }
    }

    private func descendants<T: UIView>(of view: UIView, as type: T.Type) -> [T] {
        view.subviews.flatMap { child in
            ((child as? T).map { [$0] } ?? []) + descendants(of: child, as: type)
        }
    }

    private func render(_ message: AgentTranscriptMessage, name: String, style: UIUserInterfaceStyle) throws {
        let width: CGFloat = 390
        let height = TranscriptRowView.height(entry: .turn(message), width: width)
        let cell = TranscriptRowCell(frame: CGRect(x: 0, y: 0, width: width, height: height))
        cell.overrideUserInterfaceStyle = style
        let paper = AgentPagePalette.UIColors.paper.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        cell.backgroundColor = paper
        cell.contentView.backgroundColor = paper
        cell.render(entry: .turn(message)) { _ in }
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 600)
        let controller = UIViewController()
        controller.view.addSubview(cell)
        window.rootViewController = controller
        window.overrideUserInterfaceStyle = style
        window.isHidden = false
        Self.window = window
        cell.layoutIfNeeded()
        cell.layoutIfNeeded()
        let fitted = cell.contentView.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(fitted - height) <= 0.5)
        let data = UIGraphicsImageRenderer(bounds: cell.bounds).pngData { context in
            paper.setFill()
            context.fill(cell.bounds)
            cell.drawHierarchy(in: cell.bounds, afterScreenUpdates: true)
        }
        if let root = try TestRenders.folder("prompt-uploads-renders") {
            let stem = name + (style == .dark ? "-dark" : "-light")
            try data.write(to: root.appendingPathComponent(stem + ".png"))
            try JSONSerialization.data(withJSONObject: ["height": height, "fittedHeight": fitted, "width": width])
                .write(to: root.appendingPathComponent(stem + ".json"))
        }
    }
}

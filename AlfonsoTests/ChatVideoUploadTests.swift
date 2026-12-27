import AVFoundation
import CryptoKit
import PhotosUI
import Testing
import UIKit
@testable import Alfonso

private enum VideoSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-uploads-video-v2")
    static let movie = root.appendingPathComponent("IMG_0042.MOV")

    static func json(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(name + ".json"))
    }

    static func params(_ request: String) throws -> [String: Any] {
        let envelope = try #require(JSONSerialization.jsonObject(with: json(request + ".request")) as? [String: Any])
        return try #require(envelope["params"] as? [String: Any])
    }

    static func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

private actor VideoSampleHost: ManagementClient {
    let begin: String
    let documentSize: Int?
    private(set) var beginParams: Data?
    private(set) var bytes = Data()
    private var pieces: [Int: Data] = [:]

    init(begin: String, documentSize: Int? = nil) {
        self.begin = begin
        self.documentSize = documentSize
    }

    func uploadPayloadLimit() async throws -> Int { ChatUpload.pieceBytes }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await uploadCall(method: method, params: params, payload: nil, dispatchAllowed: nil)
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        switch method {
        case "upload.begin":
            beginParams = try JSONSerialization.data(withJSONObject: params)
            return try VideoSamples.json(begin)
        case "upload.status" where documentSize != nil:
            return try JSONSerialization.data(withJSONObject: ["result": ["committed": bytes.count]])
        case "upload.status" where bytes.isEmpty:
            return Data(#"{"result":{"committed":0}}"#.utf8)
        case "upload.status": return try VideoSamples.json("02-status")
        case "upload.chunk":
            let offset = try #require(params["offset"] as? Int)
            pieces[offset] = try #require(payload)
            while let piece = pieces.removeValue(forKey: bytes.count) { bytes.append(piece) }
            return try JSONSerialization.data(withJSONObject: ["result": ["committed": bytes.count]])
        case "upload.finish" where documentSize != nil:
            #expect(bytes.count == documentSize)
            return try JSONSerialization.data(withJSONObject: ["result": ["size": bytes.count, "path": "/project/image.png"]])
        case "upload.finish": return try VideoSamples.json("03-finish")
        default: throw CocoaError(.featureUnsupported)
        }
    }
}

private actor ProgressHost: ManagementClient {
    private var upload = 0
    private var committed = 0
    private var allowFirstAck = false
    private var expired = false

    func acknowledgeFirstPiece() { allowFirstAck = true }
    func expireFirstUpload() { expired = true }
    func uploadPayloadLimit() async throws -> Int { 4 }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await uploadCall(method: method, params: params, payload: nil, dispatchAllowed: nil)
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        let reply: [String: any Sendable]
        switch method {
        case "upload.begin":
            upload += 1
            committed = 0
            reply = ["upload_id": "attempt-\(upload)", "chunk_bytes": 4, "destination": "folder",
                     "expires_at": Date().addingTimeInterval(600).timeIntervalSince1970 * 1000]
        case "upload.status":
            if upload == 1, committed > 0 {
                while !expired { try await Task.sleep(for: .milliseconds(5)) }
                throw ChatUploadRefusal(code: "upload_expired")
            }
            reply = ["committed": committed]
        case "upload.chunk":
            guard params["offset"] as? Int == 0 else { throw ChatUploadRefusal(code: "offset_gap") }
            while !allowFirstAck || upload > 1 { try await Task.sleep(for: .milliseconds(5)) }
            committed = payload?.count ?? 0
            reply = ["committed": committed]
        default: throw CocoaError(.featureUnsupported)
        }
        return try JSONSerialization.data(withJSONObject: ["result": reply])
    }
}

private struct ProgressSender: AlfonChatSender {
    let host: ProgressHost
    let store: ChatUploadStore

    func availability() async -> AlfonChatAvailability { .available }

    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        try await PromptUploadSend(client: host, store: store)
            .send(session: "s", harness: "broca", text: message, attachments: attachments, messageID: clientMessageID)
    }
}

private actor ChunkGateHost: ManagementClient {
    let firstReply: AsyncStream<Void>
    let observerHeld: AsyncStream<Void>
    let nextChunk: AsyncStream<Void>.Continuation
    private var committed = 0

    init(firstReply: AsyncStream<Void>, observerHeld: AsyncStream<Void>, nextChunk: AsyncStream<Void>.Continuation) {
        self.firstReply = firstReply
        self.observerHeld = observerHeld
        self.nextChunk = nextChunk
    }

    func uploadPayloadLimit() async throws -> Int {
        if committed == 4 {
            // Let the second chunk proceed only once the observer is suspended.
            var held = observerHeld.makeAsyncIterator()
            _ = await held.next()
        }
        return 4
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await uploadCall(method: method, params: params, payload: nil, dispatchAllowed: nil)
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        let result: [String: any Sendable]
        switch method {
        case "upload.begin":
            result = ["upload_id": "gated-upload", "chunk_bytes": 4, "destination": "folder",
                      "expires_at": Date().addingTimeInterval(600).timeIntervalSince1970 * 1000]
        case "upload.chunk":
            let offset = try #require(params["offset"] as? Int)
            try #require(offset == committed)
            if offset == 0 {
                var reply = firstReply.makeAsyncIterator()
                _ = await reply.next()
            } else if offset == 4 {
                nextChunk.yield(())
            }
            committed += try #require(payload?.count)
            result = ["committed": committed]
        case "upload.finish":
            result = ["size": committed, "path": "/project/photo.jpg"]
        default: throw CocoaError(.featureUnsupported)
        }
        return try JSONSerialization.data(withJSONObject: ["result": result])
    }
}

private struct ChunkGateSender: AlfonChatSender {
    let host: ChunkGateHost
    let store: ChatUploadStore

    func availability() async -> AlfonChatAvailability { .available }

    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        _ = try await ChatUpload(client: host, store: store).prepare(try #require(attachments.first),
            session: "s", harness: "broca", messageID: clientMessageID, index: 0, prompt: false)
        return .delivered
    }
}

@MainActor
@Suite(.serialized)
struct ChatVideoUploadTests: AsyncPredicateTestWaits {
    @Test func systemPickerOffersPhotosAndOriginalVideos() {
        let configuration = AlfonChatViewController.attachmentPickerConfiguration(selectionLimit: 8)
        #expect(configuration.filter == .any(of: [.images, .videos]))
        #expect(configuration.preferredAssetRepresentationMode == .current)
    }

    @Test func libraryVideoStreamsOriginalBytesAndDecodesFolderStatusAndFinish() async throws {
        let folder = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = VideoSampleHost(begin: "01-begin-video")
        let file = try ChatAttachmentFile.measure(VideoSamples.movie)
        let attachment = MessageAttachment(mime: "video/quicktime", filename: "IMG_0042.MOV", file: file)
        let uploader = ChatUpload(client: host, store: ChatUploadStore(root: folder))
        let result = try await uploader.prepare(attachment, session: "s", harness: "broca", messageID: "m", index: 0,
                                               prompt: attachment.requestsPrompt)
        try await expectBegin(host, sample: "01-begin-video")
        #expect(await host.bytes == (try Data(contentsOf: VideoSamples.movie)))
        #expect(result.destination == "folder")
        #expect(result.attachmentID == nil)
        #expect(result.path == "/path/to/project/.cortexkit/uploads/2026-01-01/IMG_0042.MOV")
        #expect(ChatUpload.messageText("Watch this", uploadedPaths: [try #require(result.path)]).contains("IMG_0042.MOV"))
    }

    @Test func aLargeVideoStillRequestsPromptAndFollowsFolderReply() async throws {
        let host = VideoSampleHost(begin: "04-begin-video-over-prompt-size")
        let reply = try await ChatUpload(client: host).begin(
            session: "s", harness: "broca", name: "IMG_0043.MOV", mime: "video/quicktime", size: 48 * 1_048_576,
            sha256: String(repeating: "ab", count: 32), prompt: true)
        try await expectBegin(host, sample: "04-begin-video-over-prompt-size")
        #expect(reply["destination"] as? String == "folder")
        #expect(reply["chunk_bytes"] as? Int == 1_048_576)
    }

    @Test func imageDocumentsAskForPromptThrough20MiBAndBecomeFilesAboveThat() async throws {
        let root = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        for (size, requestsPrompt) in [(20 * 1_048_576 - 1, true), (20 * 1_048_576, true), (20 * 1_048_576 + 1, false)] {
            // Generate a file of the exact size rather than checking in a large fixture.
            let url = root.appendingPathComponent("image.png")
            try Data(count: size).write(to: url)
            let file = try ChatAttachmentFile.measure(url)
            let attachment = MessageAttachment.pickedDocument(mime: "image/png", filename: "image.png", file: file)
            let host = VideoSampleHost(begin: "01-begin-video", documentSize: size)
            let uploader = ChatUpload(client: host, store: ChatUploadStore(root: root))
            let result = try await uploader.prepare(attachment, session: "s", harness: "broca", messageID: UUID().uuidString,
                                                   index: 0, prompt: attachment.requestsPrompt)
            let params = try #require(await host.beginParams)
            let actual = try #require(JSONSerialization.jsonObject(with: params) as? [String: Any])
            #expect(actual["mime"] as? String == "image/png")
            #expect(actual["name"] as? String == "image.png")
            #expect(actual["prompt"] as? Bool == (requestsPrompt ? true : nil))
            #expect(actual["size"] as? Int == size)
            #expect(result.path == "/project/image.png")
            #expect(StagedComposerAttachment(attachment: attachment).isPhoto == requestsPrompt)
            #expect(AttachmentPolicy.refusal(for: attachment, capability: .projectUploads) == nil)
        }
    }

    private func expectBegin(_ host: VideoSampleHost, sample: String) async throws {
        let actualBytes = try #require(await host.beginParams)
        let actual = try #require(JSONSerialization.jsonObject(with: actualBytes) as? NSDictionary)
        var expected = try VideoSamples.params(sample)
        expected["harness"] = "broca"
        #expect(actual == NSDictionary(dictionary: expected))
    }

    @Test func legacyOutboxBytesMigrateOnlyWhenTheNewRecordCanBeWritten() async throws {
        let root = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = "old"
        let name = SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let record = directory.appendingPathComponent("entry.json")
        let file = directory.appendingPathComponent("0.bin")
        let original = Data(#"{"recordID":"old","session":"s","text":"Do not lose this","createdAt":"2026-09-01T00:00:00Z","attachments":[{"filename":"clip.mov","mime":"video/quicktime"}],"phase":"pending"}"#.utf8)
        try original.write(to: record)
        try FileManager.default.copyItem(at: VideoSamples.movie, to: file)

        let readOnly = OutboxPersistence(directory: root, writeRecord: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        let deferred = try #require(await readOnly.loadAll().first)
        #expect(deferred.migrationPending)
        #expect(deferred.message.text == "Do not lose this")
        #expect(deferred.attachments == nil)
        #expect(try Data(contentsOf: record) == original)
        #expect(try Data(contentsOf: file) == Data(contentsOf: VideoSamples.movie))

        let migrated = try #require(await OutboxPersistence(directory: root).loadAll().first)
        let attachment = try #require(migrated.attachments?.first)
        #expect(!migrated.migrationPending)
        #expect(attachment.file?.url == file)
        #expect(attachment.file?.byteCount == 1846)
        #expect(attachment.file?.sha256 == "61811e37a8ec94a1e83d1ef024c902cd7d1ae1538e74848207ff9d76b1e8367c")
        #expect(attachment.requestsPrompt == false)
        #expect(try Data(contentsOf: record) != original)
        #expect(await readOnly.loadAll().first?.attachments?.first?.file?.sha256 == attachment.file?.sha256,
                "a migrated entry must not need another metadata write")
    }

    @Test func outboxTracksOnlyAcknowledgedBytesAndResetsForANewUploadID() async throws {
        let root = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = ProgressHost()
        let journal = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let box = MessageOutbox(persistence: OutboxPersistence(directory: root.appendingPathComponent("Outbox")),
                                uploadStore: journal, retryInterval: .seconds(20))
        defer { box.stop() }
        let record = SentMessage(text: "Progress")
        let sender = ProgressSender(host: host, store: journal)
        box.enqueue(record: record, session: "s", computer: nil,
                    attachments: [MessageAttachment(mime: "application/pdf", filename: "file.pdf", data: Data(repeating: 27, count: 10))],
                    sender: sender, store: SentMessageStore(directory: root.appendingPathComponent("Sent")), route: .occipital)
        func progress() -> AttachmentUploadProgress? { box.standing(for: record.id)?.uploadProgress[0] }
        try #require(await eventually { progress()?.fraction == 0 })
        await host.acknowledgeFirstPiece()
        try #require(await eventually { progress()?.fraction == 0.4 })
        #expect(progress()?.accessibilityValue == "Uploading, 40 percent")
        await host.expireFirstUpload()
        try #require(await eventually { box.standing(for: record.id)?.provablyUnsent == true })
        #expect(progress()?.fraction == 0.4)
        box.tryNow(recordID: record.id)
        try #require(await eventually { progress()?.uploadID == "attempt-2" && progress()?.fraction == 0 })
    }

    @Test func acknowledgedChunkUpdatesOnlyItsVisibleBubble() async throws {
        let root = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = ProgressHost()
        let journal = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let box = MessageOutbox(persistence: OutboxPersistence(directory: root.appendingPathComponent("Outbox")),
                                uploadStore: journal)
        defer { box.stop() }
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let sender = ProgressSender(host: host, store: journal)
        let screen = AlfonChatViewController(agentLabel: "Progress fixture", session: "s", sender: sender,
            client: occipitalTestReader(host), harness: "broca", levelWiring: .fixture(), store: sent, outbox: box,
            copies: ChatListCopies(directory: root.appendingPathComponent("Transcript")),
            isForeground: { false })
        screen.loadViewIfNeeded()
        await screen.sentReadTask?.value
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = screen
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).jpegData(withCompressionQuality: 0.8) {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        }
        let record = SentMessage(text: "Progress", attachments: [
            SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: 10, thumbnail: thumbnail),
        ])
        let attachment = MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: Data(repeating: 27, count: 10))
        screen.hasShownOptimisticSend = true
        screen.adoptStoredSent(await sent.append(record, forSession: "s"))
        box.enqueue(record: record, session: "s", computer: nil, attachments: [attachment],
                    sender: sender, store: sent, route: .occipital)

        func findProgress(in view: UIView) -> UIView? {
            if view.accessibilityValue?.hasPrefix("Uploading,") == true { return view }
            return view.subviews.lazy.compactMap { findProgress(in: $0) }.first
        }
        func visibleProgress() -> UIView? {
            screen.collectionView.visibleCells.lazy.compactMap { findProgress(in: $0) }.first
        }
        try #require(await eventually { visibleProgress()?.accessibilityValue == "Uploading, 0 percent" })
        let original = try #require(visibleProgress())
        let drawing = screen.list.drawing.number
        let version = screen.drawnVersion
        let revision = screen.sentStoreRevision
        var snapshots = 0
        screen.collectionController.didApplySnapshotForTesting = { _ in snapshots += 1 }
        defer { screen.collectionController.didApplySnapshotForTesting = nil }

        await host.acknowledgeFirstPiece()
        try #require(await eventually { visibleProgress()?.accessibilityValue == "Uploading, 40 percent" })
        #expect(visibleProgress() === original)
        #expect(screen.sentStoreRevision == revision)
        #expect(screen.list.drawing.number == drawing)
        #expect(screen.drawnVersion == version)
        #expect(snapshots == 0)
    }

    @Test func heldProgressDrainDoesNotBlockNextChunkOrRegressDeliveredBubble() async throws {
        let root = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (firstReply, allowFirstReply) = AsyncStream<Void>.makeStream()
        let (observerHeld, markObserverHeld) = AsyncStream<Void>.makeStream()
        let (nextChunk, markNextChunk) = AsyncStream<Void>.makeStream()
        let (releaseObserver, allowObserver) = AsyncStream<Void>.makeStream()
        let (started, markStarted) = AsyncStream<Void>.makeStream()
        let (delivered, markDelivered) = AsyncStream<Void>.makeStream()
        let (drained, markDrained) = AsyncStream<Void>.makeStream()
        defer {
            allowFirstReply.finish()
            markObserverHeld.finish()
            allowObserver.finish()
        }
        let journal = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let box = MessageOutbox(persistence: OutboxPersistence(directory: root.appendingPathComponent("Outbox")),
                                uploadStore: journal)
        defer { box.stop() }
        let host = ChunkGateHost(firstReply: firstReply, observerHeld: observerHeld, nextChunk: markNextChunk)
        let sender = ChunkGateSender(host: host, store: journal)
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let owner = NSObject()
        defer { withExtendedLifetime(owner) {} }
        var held = false
        box.observeUploadProgress(session: "s", owner: owner) { [weak box] id in
            guard box?.uploadProgress(for: id)[0]?.acknowledgedBytes == 4 else { return }
            held = true
            markObserverHeld.yield(())
            var release = releaseObserver.makeAsyncIterator()
            _ = await release.next()
        }

        let screen = AlfonChatViewController(agentLabel: "Progress fixture", session: "s", sender: sender,
            client: occipitalTestReader(host), harness: "broca", levelWiring: .fixture(), store: sent, outbox: box,
            copies: ChatListCopies(directory: root.appendingPathComponent("Transcript")),
            isForeground: { false })
        screen.loadViewIfNeeded()
        await screen.sentReadTask?.value
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = screen
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        var lateApply = false
        box.observeUploadProgress(session: "s", owner: owner) { _ in
            if held { lateApply = true }
            else { markStarted.yield(()) }
        }
        box.didDrainUploadProgressForTesting = { if held { markDrained.yield(()) } }
        box.observe(session: "s", owner: owner) { event in
            if case .delivered = event { markDelivered.yield(()) }
        }

        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).jpegData(withCompressionQuality: 0.8) {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        }
        let record = SentMessage(text: "Progress", attachments: [
            SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: 10, thumbnail: thumbnail),
        ])
        let attachment = MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: Data(repeating: 27, count: 10))
        let (visible, markVisible) = AsyncStream<Void>.makeStream()
        screen.collectionController.waitForVisibleSentEntry(id: AlfonChatEntry.sentID(record.id)) { markVisible.yield(()) }
        screen.hasShownOptimisticSend = true
        screen.adoptStoredSent(await sent.append(record, forSession: "s"))
        box.enqueue(record: record, session: "s", computer: nil, attachments: [attachment],
                    sender: sender, store: sent, route: .occipital)

        func photo(in view: UIView) -> UIView? {
            if view.accessibilityIdentifier == "message-attachment-preview" { return view }
            return view.subviews.lazy.compactMap { photo(in: $0) }.first
        }
        func visiblePhoto() -> UIView? {
            screen.collectionView.visibleCells.lazy.compactMap { photo(in: $0) }.first
        }
        var initial = started.makeAsyncIterator()
        var bubble = visible.makeAsyncIterator()
        try #require(await initial.next() != nil)
        try #require(await bubble.next() != nil)
        #expect(visiblePhoto()?.accessibilityValue == "Uploading, 0 percent")
        allowFirstReply.yield(())

        var chunk = nextChunk.makeAsyncIterator()
        try #require(await chunk.next() != nil)
        #expect(held)
        #expect(!lateApply)
        var terminal = delivered.makeAsyncIterator()
        try #require(await terminal.next() != nil)
        screen.collectionView.layoutIfNeeded()
        let deliveredPhoto = try #require(visiblePhoto())
        #expect(await ChatScreenSupport.eventually { deliveredPhoto.accessibilityValue == nil })

        allowObserver.yield(())
        var finished = drained.makeAsyncIterator()
        try #require(await finished.next() != nil)
        #expect(!lateApply, "A progress observer must not run after the message was delivered")
        #expect(visiblePhoto() === deliveredPhoto)
        #expect(deliveredPhoto.accessibilityValue == nil)
    }
}

@MainActor
@Suite(.serialized)
struct ChatVideoUploadRenderTests {
    private let width: CGFloat = 402
    private let progress = AttachmentUploadProgress(uploadID: "upload", acknowledgedBytes: 3_200_000, totalBytes: 7_100_000)

    @Test func videoKeepsPhotoGeometryAndProgressDoesNotChangeRowHeight() async throws {
        let folder = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = try await writeMovie(in: folder)
        let poster = await ChatLibraryVideo.poster(at: movie, assetIdentifier: nil)
        #expect(poster.video.durationLabel == "0:02")
        #expect(poster.image.flatMap(UIImage.init(data:))?.size == CGSize(width: 640, height: 360))
        let video = videoRecord(poster)
        let photo = SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: 0, thumbnail: poster.image)
        let file = SentAttachment(filename: "Architecture review.pdf", mime: "application/pdf", encodedByteCount: 0, thumbnail: nil)

        let tray = AttachmentTrayView()
        tray.configure(attachments: [try trayVideo(poster, movie: movie)])
        let videoHeight = tray.height(for: width)
        #expect(tray.chips.first?.showsImageThumbnail == true)
        tray.configure(attachments: [StagedComposerAttachment(preview: poster.image)])
        #expect(videoHeight == tray.height(for: width))

        #expect(height(message(video)) == height(message(photo)))
        for attachment in [video, photo, file] {
            var record = message(attachment)
            let measured = height(record)
            let row = sentRow(record)
            record.outboxStanding = OutboxStanding(problem: nil, provablyUnsent: false, uploadProgress: [0: progress])
            #expect(height(record) == measured)
            row.render(entry: .sent(record), onSelectCall: { _ in })
            row.layoutIfNeeded()
            let accessible = try #require(subviews(row).first { $0.accessibilityValue == "Uploading, 45 percent" })
            #expect(row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height == measured)
            record.outboxStanding = nil
            row.render(entry: .sent(record), onSelectCall: { _ in })
            #expect(subviews(row).contains { $0 === accessible }, "Finishing should fade the existing overlay, not rebuild the row")
            #expect(accessible.accessibilityValue == nil)
        }

        var missing = video
        missing.libraryVideoAvailable = false
        let missingRow = sentRow(message(missing))
        #expect(subviews(missingRow).contains { $0 is SentAttachmentFileLine })
        #expect(!subviews(missingRow).contains { $0.accessibilityIdentifier == "message-attachment-preview" })
    }

    @Test func undecodableMovieKeepsItsDurationAndAnOpenableTile() async throws {
        let poster = await ChatLibraryVideo.poster(at: VideoSamples.movie, assetIdentifier: nil)
        #expect(poster.video.durationLabel == "0:01")
        #expect(poster.image == nil, "the simulator cannot render this original Motion JPEG frame")
        let trayChip = AttachmentTrayChip(attachment: try trayVideo(poster, movie: VideoSamples.movie))
        #expect(trayChip.isPhotoTile)
        #expect(!trayChip.showsImageThumbnail)
        let row = sentRow(message(videoRecord(poster)))
        let button = try #require(subviews(row).compactMap { $0 as? UIControl }.first {
            $0.accessibilityIdentifier == "message-attachment-preview"
        })
        #expect(button.isEnabled)
        #expect(button.accessibilityLabel?.contains("0:01") == true)
    }

    @Test func aTrayVideoOpensInTheSharedFullScreenReader() async throws {
        let folder = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = ProgressHost()
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let chat = AlfonChatViewController(agentLabel: "Review", session: "video-review-\(UUID())",
            sender: ProgressSender(host: host, store: ChatUploadStore(root: folder)), client: host,
            harness: "broca", levelWiring: .fixture(), store: SentMessageStore(directory: folder.appendingPathComponent("Sent")),
            outbox: outbox, copies: ChatListCopies(directory: folder.appendingPathComponent("Conversations")),
            sessionRoute: .occipital)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = chat
        window.makeKeyAndVisible()
        defer {
            chat.dismiss(animated: false)
            window.isHidden = true
            previous?.makeKey()
        }
        let poster = await ChatLibraryVideo.poster(at: VideoSamples.movie, assetIdentifier: nil)
        chat.presentComposerPhoto(try trayVideo(poster, movie: VideoSamples.movie))
        let reader = try #require(chat.presentedViewController as? ChatDocumentReaderController)
        #expect(reader.modalPresentationStyle == .fullScreen)
        guard case let .video(title, mime, _, model) = reader.content else {
            Issue.record("The shared reader did not open a video.")
            return
        }
        #expect(title == "IMG_0042.MOV")
        #expect(mime == "video/quicktime")
        #expect(model.address == nil)
    }

    @Test func attachmentsAtPhoneWidthInLightAndDark() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let destination = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let scratch = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let movie = try await writeMovie(in: scratch)
        let poster = await ChatLibraryVideo.poster(at: movie, assetIdentifier: nil)
        try #require(poster.image != nil)
        let file = SentAttachment(filename: "Architecture review — delivery notes and appendices.pdf",
                                  mime: "application/pdf", encodedByteCount: 7_100_000, thumbnail: nil)
        let photo = SentAttachment(filename: "Ridge.jpg", mime: "image/jpeg", encodedByteCount: 7_100_000,
                                   thumbnail: landscape().jpegData(compressionQuality: 0.9))
        let video = videoRecord(poster)

        for style in [UIUserInterfaceStyle.light, .dark] {
            let tray = AttachmentTrayView()
            tray.configure(attachments: [try trayVideo(poster, movie: movie)])
            tray.frame = CGRect(x: 16, y: 16, width: width - 32, height: tray.height(for: width))
            try capture(tray, name: "video-tray", style: style, at: destination)

            for (name, attachment, active) in [("video-uploading", video, true), ("video-done", video, false),
                                                 ("file-uploading", file, true), ("photo-uploading", photo, true)] {
                var record = message(attachment)
                if active { record.outboxStanding = .init(problem: nil, provablyUnsent: false, uploadProgress: [0: progress]) }
                let row = sentRow(record)
                row.frame.origin.y = 16
                try capture(row, name: name, style: style, at: destination)
            }
        }
    }

    private func trayVideo(_ poster: (video: ChatLibraryVideo, image: Data?), movie: URL) throws -> StagedComposerAttachment {
        var attachment = MessageAttachment(mime: "video/quicktime", filename: "IMG_0042.MOV",
                                           file: try ChatAttachmentFile.measure(movie))
        attachment.libraryVideo = poster.video
        return StagedComposerAttachment(attachment: attachment, preview: poster.image)
    }

    private func videoRecord(_ poster: (video: ChatLibraryVideo, image: Data?)) -> SentAttachment {
        var video = SentAttachment(filename: "IMG_0042.MOV", mime: "video/quicktime", encodedByteCount: 7_100_000,
                                   thumbnail: poster.image)
        video.libraryVideo = poster.video
        video.libraryVideoAvailable = true
        return video
    }

    private func message(_ attachment: SentAttachment) -> SentMessage {
        SentMessage(text: "For the review", attachments: [attachment])
    }

    private func height(_ message: SentMessage) -> CGFloat {
        TranscriptRowView.height(entry: .sent(message), width: width)
    }

    private func sentRow(_ message: SentMessage) -> TranscriptRowView {
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height(message)))
        row.render(entry: .sent(message), onSelectCall: { _ in })
        row.layoutIfNeeded()
        return row
    }

    private func subviews(_ view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + subviews($0) } }

    private func writeMovie(in directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent("poster.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let size = CGSize(width: 640, height: 360)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<4 {
            var pixels: CVPixelBuffer?
            try #require(CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height),
                         kCVPixelFormatType_32ARGB, nil, &pixels) == kCVReturnSuccess)
            let frame = try #require(pixels)
            CVPixelBufferLockBaseAddress(frame, [])
            let canvas = CGContext(data: CVPixelBufferGetBaseAddress(frame), width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(frame),
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
            if let image = landscape().cgImage {
                let height = size.width * CGFloat(image.height) / CGFloat(image.width)
                canvas?.draw(image, in: CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height))
            }
            canvas?.setFillColor(UIColor(red: 0.95, green: 0.81, blue: 0.53, alpha: 1).cgColor)
            canvas?.fill(CGRect(x: 74 + 24 * index, y: 32, width: 24, height: 5))
            CVPixelBufferUnlockBaseAddress(frame, [])
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while !input.isReadyForMoreMediaData, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try #require(input.isReadyForMoreMediaData)
            try #require(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 2)))
        }
        writer.endSession(atSourceTime: CMTime(seconds: 2, preferredTimescale: 2))
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed, "\(String(describing: writer.error))")
        return url
    }

    private func capture(_ view: UIView, name: String, style: UIUserInterfaceStyle, at directory: URL) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let size = CGSize(width: width, height: view.frame.maxY + 16)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        let host = UIViewController()
        window.rootViewController = host
        host.view.backgroundColor = AgentPagePalette.UIColors.paper
        host.view.addSubview(view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        window.layoutIfNeeded()
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let bounds = CGRect(origin: .zero, size: size)
        let png = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let theme = style == .dark ? "dark" : "light"
        try png.write(to: directory.appendingPathComponent("\(name)-\(theme).png"), options: .atomic)
    }

    // A deterministic landscape keeps the progress scrim legible without
    // depending on the simulator's photo library or on a network image.
    private func landscape() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 420, height: 300)).image { renderer in
            let context = renderer.cgContext
            let tones = [UIColor(red: 0.22, green: 0.42, blue: 0.56, alpha: 1),
                         UIColor(red: 0.94, green: 0.79, blue: 0.57, alpha: 1)]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: tones.map(\.cgColor) as CFArray, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 240), options: [.drawsAfterEndLocation])
            }
            for (offset, tone) in [UIColor(red: 0.30, green: 0.36, blue: 0.33, alpha: 1),
                                   UIColor(red: 0.17, green: 0.27, blue: 0.25, alpha: 1)].enumerated() {
                let y = CGFloat(20 * offset)
                context.move(to: CGPoint(x: 0, y: 195 + y))
                context.addLines(between: [CGPoint(x: 88, y: 176 + y), CGPoint(x: 161, y: 133 + y),
                    CGPoint(x: 226, y: 185 + y), CGPoint(x: 310, y: 151 + y), CGPoint(x: 420, y: 217 + y),
                    CGPoint(x: 420, y: 300), CGPoint(x: 0, y: 300)])
                context.closePath()
                context.setFillColor(tone.cgColor)
                context.fillPath()
            }
        }
    }
}

import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The phone keeps a full-size copy of each photo it sends, so it shows its
/// own photos without downloading them back from the computer.
@MainActor
struct SentPhotoStoreTests {
    /// A store in a folder of its own, removed by the caller.
    private func temporaryStore(
        limit: Int = SentPhotoStore.defaultByteLimit,
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> (SentPhotoStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sent-photos-\(UUID().uuidString)", isDirectory: true)
        return (SentPhotoStore(directory: directory, byteLimit: limit, now: now), directory)
    }

    private func photo(_ color: UIColor, size: CGSize = CGSize(width: 1200, height: 900)) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) {
            context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // Varied pixels, so photos of the same colour still differ in bytes.
            UIColor.white.setFill()
            context.fill(CGRect(x: CGFloat.random(in: 0..<size.width / 2), y: 10, width: 40, height: 40))
        }
    }

    /// One copy, found by the message it was sent with and by the attachment
    /// id its upload received.
    @Test func aPhotoIsFoundByItsMessageAndByItsAttachmentID() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = photo(.systemRed)

        await store.keep(bytes, message: "rec_1", index: 0)
        await store.keep(bytes, attachmentID: "att_1")

        #expect(await store.bytes(message: "rec_1", index: 0) == bytes)
        #expect(await store.bytes(attachmentID: "att_1") == bytes)
        #expect(await store.bytes(message: "rec_1", index: 1) == nil)
        #expect(await store.bytes(attachmentID: "att_other") == nil)
        let contents = try FileManager.default.contentsOfDirectory(
            atPath: directory.appendingPathComponent("contents").path)
        #expect(contents.count == 1, "the same photo was stored twice")
    }

    /// Reading a photo cannot keep it forever at the expense of newer sends.
    @Test func trimmingRemovesTheOldestCopyEvenAfterItWasRead() async throws {
        let first = photo(.systemRed)
        let second = photo(.systemGreen)
        let third = photo(.systemBlue)
        let clock = Clock()
        // Room for two of the three.
        let limit = first.count + second.count + third.count - min(first.count, second.count, third.count) / 2
        let (store, directory) = temporaryStore(limit: limit, now: { clock.tick() })
        defer { try? FileManager.default.removeItem(at: directory) }

        await store.keep(first, attachmentID: "a")
        await store.keep(second, attachmentID: "b")
        #expect(await store.bytes(attachmentID: "a") == first)
        await store.keep(third, attachmentID: "c")

        #expect(await store.bytes(attachmentID: "a") == nil, "the oldest copy was kept after a read")
        #expect(await store.bytes(attachmentID: "b") == second, "a newer copy was evicted first")
        #expect(await store.bytes(attachmentID: "c") == third)
    }

    /// A copy iOS cleared from Caches reads as missing, never as a stale name.
    @Test func aClearedCopyReadsAsMissing() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        await store.keep(photo(.systemOrange), attachmentID: "att_cleared")
        try FileManager.default.removeItem(at: directory.appendingPathComponent("contents"))
        #expect(await store.bytes(attachmentID: "att_cleared") == nil)
        #expect(await store.thumbnail(attachmentID: "att_cleared", maxPixelSize: 512) == nil)
    }

    /// A row's thumbnail is no longer than the pixel size asked for on its
    /// long edge: the 512 pixels the paired computer's thumbnails are bounded to.
    @Test func aThumbnailIsBoundedLikeTheComputers() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        await store.keep(photo(.systemPurple, size: CGSize(width: 2000, height: 1500)), attachmentID: "att_big")
        let thumbnail = try #require(await store.thumbnail(attachmentID: "att_big", maxPixelSize: 512))
        #expect(max(thumbnail.width, thumbnail.height) == 512)
        #expect(thumbnail.mime == "image/jpeg")
        #expect(UIImage(data: thumbnail.bytes) != nil)
    }

    /// An Occipital prompt upload links its attachment id to the kept original.
    @Test func anUploadedPhotoIsKeptUnderItsAttachmentID() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Small enough to upload in one chunk, which is all this stand-in
        // reports as landed.
        let bytes = photo(.systemTeal, size: CGSize(width: 120, height: 90))
        let client = StagingClient()
        _ = try await occipitalTestSender(client).enqueueUserMessage(
            session: "ses_photo", text: "",
            attachments: [MessageAttachment(mime: "image/jpeg", filename: "a.jpg", data: bytes)],
            photoStore: store, harness: "broca")
        #expect(await eventually { await store.bytes(attachmentID: StagingClient.attachmentID) == bytes },
                "the uploaded photo was not kept under its attachment id")
    }

    /// A photo this phone sent opens full size from its own copy, and the
    /// computer is not asked for it.
    @Test func aPhotoThisPhoneSentOpensFromItsOwnCopy() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let full = photo(.systemIndigo, size: CGSize(width: 2000, height: 1500))
        await store.keep(full, message: "mine", index: 0)
        let client = FullImageClient(full: photo(.systemGray, size: CGSize(width: 1600, height: 1200)))
        let controller = makeController(client: client, store: store)

        let deliveries = await deliveries(from: controller, attachmentID: "att_mine", keptPhotoKey: .init(message: "mine", index: 0))
        #expect(deliveries.map(\.bytes) == [full], "the phone's own copy was not what opened")
        #expect(await client.fullReads == 0, "the computer was asked for a photo this phone holds")
    }

    /// A photo the phone has no copy of still opens full size from the computer.
    @Test func aPhotoWithoutACopyOpensFromTheComputer() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fromComputer = photo(.systemGray, size: CGSize(width: 1600, height: 1200))
        let client = FullImageClient(full: fromComputer)
        let controller = makeController(client: client, store: store)

        let deliveries = await deliveries(from: controller, attachmentID: AttachmentUploadPlan.digestHex(of: fromComputer))
        #expect(deliveries.map(\.bytes) == [fromComputer])
        #expect(await client.fullReads == 1)
    }

    // MARK: Fixtures

    private func makeController(client: FullImageClient, store: SentPhotoStore) -> AlfonChatViewController {
        let controller = AlfonChatViewController(
            agentLabel: "Photo fixture", session: "ses_photo_\(UUID().uuidString)",
            sender: QuietSender(), client: client, harness: ConversationHarness.chat, levelWiring: .fixture())
        controller.photoStore = store
        return controller
    }

    /// Everything the viewer would receive after its first picture, which is
    /// the row's small thumbnail.
    private func deliveries(
        from controller: AlfonChatViewController, attachmentID: String, keptPhotoKey: SentPhotoKey? = nil
    ) async -> [TranscriptImageDelivery] {
        guard let source = TranscriptImageSource(
            identity: .attachment(.mediaDigest(attachmentID)),
            bytes: photo(.systemGray, size: CGSize(width: 200, height: 150)), keptPhotoKey: keptPhotoKey)
        else { return [] }
        var received: [TranscriptImageDelivery] = []
        for await delivery in controller.imageSourceForViewer(source).subsequentDeliveries() {
            received.append(delivery)
        }
        return received
    }

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }
}

/// Hands out times one second apart, so which copy was used longest ago
/// doesn't depend on how fast the test runs.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    func tick() -> Date {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(1)
        return current
    }
}

private actor QuietSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID _: String) async throws -> EnqueueMessageOutcome {
        .delivered
    }
}

/// Answers `session.media` with one photo, and counts the reads.
private actor FullImageClient: ManagementClient {
    private(set) var fullReads = 0
    private let full: Data

    init(full: Data) { self.full = full }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.sessionMedia.rawValue else {
            throw ManagementCallError(message: "\(method) is not served by this fixture")
        }
        fullReads += 1
        let size = UIImage(data: full)?.size ?? .zero
        return try JSONSerialization.data(withJSONObject: [
            "data": full.base64EncodedString(), "size": full.count, "offset": 0, "mime": "image/png",
            "width": Int(size.width), "height": Int(size.height),
        ])
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }
}

/// Serves Occipital prompt uploads and the final enqueue.
private actor StagingClient: ManagementClient {
    static let attachmentID = "att_kept_by_upload"
    private var prefix = 0
    func uploadPayloadLimit() async throws -> Int { 1_048_576 }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        guard dispatchAllowed?() ?? true else { throw UndispatchedCallError(SessionRoutePending()) }
        if method == "upload.chunk" { prefix += payload?.count ?? 0 }
        return try await call(method: method, params: params)
    }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let reply: [String: Any]
        switch method {
        case "upload.begin":
            prefix = 0
            reply = ["upload_id": "photo-upload", "chunk_bytes": 47_613, "destination": "prompt", "media_only": true,
                     "expires_at": Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000]
        case "upload.status", "upload.chunk": reply = ["committed": prefix]
        case "upload.finish": reply = ["attachment_id": Self.attachmentID, "size": prefix]
        case "upload.abort": reply = ["aborted": true]
        default: reply = ["ok": true]
        }
        return try JSONSerialization.data(withJSONObject: reply)
    }
    func isOperationAvailable(_ method: String) async -> Bool { true }
}

extension SentPhotoStoreTests {
    @Test func migrationRetriesEvenWhenTheDurableRootAlreadyExists() async throws {
        let (legacy, oldDirectory) = temporaryStore()
        let newDirectory = oldDirectory.appendingPathExtension("durable")
        defer {
            try? FileManager.default.removeItem(at: oldDirectory)
            try? FileManager.default.removeItem(at: newDirectory)
        }
        let full = photo(.systemBlue)
        await legacy.keep(full, attachmentID: "migrated")
        try FileManager.default.createDirectory(at: newDirectory, withIntermediateDirectories: true)
        let durable = SentPhotoStore(directory: newDirectory, legacyDirectory: oldDirectory)
        #expect(await durable.bytes(attachmentID: "migrated") == full)
        #expect(!FileManager.default.fileExists(atPath: oldDirectory.path))
    }

    @Test func sentPhotoWithOnlyALocalPreviewStillFindsItsFullCopy() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let full = photo(.systemIndigo, size: CGSize(width: 2000, height: 1500))
        await store.keep(full, message: "msg_local_only", index: 0)
        var message = AgentTranscriptMessage(
            ordinal: 7, role: "user", messageID: "msg_local_only", text: "",
            blockSummaries: [], files: [AgentMessageFile(
                mime: "image/jpeg", filename: "a.jpg", byteCount: full.count,
                attachmentID: "att_local_only", width: 2000, height: 1500)])
        message.localPreviews = [photo(.systemGray, size: CGSize(width: 200, height: 150))]
        message.localPhotoKeys = [.init(message: "msg_local_only", index: 0)]
        let source = try #require(TranscriptRowView.previewSlots(for: message).first?.source)
        let client = FullImageClient(full: photo(.systemRed))
        let controller = makeController(client: client, store: store)
        var received: [Data] = []
        for await delivery in controller.imageSourceForViewer(source).subsequentDeliveries() {
            received.append(delivery.bytes)
        }
        #expect(received == [full], "a local preview must not lose the uploaded photo's full-size identity")
        #expect(await client.fullReads == 0)
    }
}

@MainActor
struct SentPhotoLibraryTests {
    private let reference = SentPhotoLibraryReference(
        localIdentifier: "library-photo", modificationDate: Date(timeIntervalSince1970: 100))

    @Test func libraryOriginalUsesPhotosWithNetworkAccessAndKeepsNoDuplicateBytes() async throws {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).pngData {
            UIColor.systemBlue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
        }
        let library = ViewerPhotoLibrary(reference: reference, bytes: bytes)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentPhotoStore(directory: directory, libraryLoader: SentPhotoLibraryLoader(library: library))
        await store.keep(bytes, message: "sent", index: 1)
        await store.keep(bytes, message: "sent", index: 1, libraryReference: reference)
        // A restored outbox payload uses its durable sent-record alias, not
        // in-memory metadata or a guess among byte-identical Photos assets.
        #expect(await store.link(message: "sent", index: 1, attachmentID: "uploaded"))
        #expect(await store.thumbnail(attachmentID: "uploaded", maxPixelSize: 512) == nil)
        #expect(await library.networkRequests.isEmpty)
        #expect(await store.bytes(message: "sent", index: 1) == bytes)
        #expect(await store.bytes(attachmentID: "uploaded") == bytes)
        #expect(await library.networkRequests == [true, true])
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("contents").path)
        #expect(files.isEmpty, "library-backed sends must remove an older duplicate copy")
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test(arguments: [ViewerPhotoLibrary.Failure.deleted, .modified, .narrowed, .editedDuringRead])
    fileprivate func unavailableOrDifferentAssetFallsBackToTheComputer(_ failure: ViewerPhotoLibrary.Failure) async throws {
        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 80)).pngData {
            UIColor.gray.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 100, height: 80))
        }
        let full = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 800)).pngData {
            UIColor.blue.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 1000, height: 800))
        }
        let library = ViewerPhotoLibrary(reference: reference, bytes: full, failure: failure)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentPhotoStore(directory: directory, libraryLoader: SentPhotoLibraryLoader(library: library))
        await store.keep(full, message: "asset-message", index: 0, libraryReference: reference)
        let client = FullImageClient(full: full)
        let controller = AlfonChatViewController(agentLabel: "Photos", session: "s", sender: QuietSender(),
                                                client: client, harness: ConversationHarness.chat, levelWiring: .fixture())
        controller.photoStore = store
        let initial = try #require(TranscriptImageSource(identity: .attachment(.mediaDigest(AttachmentUploadPlan.digestHex(of: full))), bytes: thumbnail,
            keptPhotoKey: .init(message: "asset-message", index: 0)))
        let source = controller.imageSourceForViewer(initial)
        var deliveries: [Data] = []
        for await delivery in source.subsequentDeliveries() { deliveries.append(delivery.bytes) }
        #expect(deliveries == [full])
        #expect(!source.fullImageUnavailable)
        #expect(await client.fullReads == 1)
        if failure != .editedDuringRead { #expect(await library.networkRequests.isEmpty) }
    }

    @Test func missingOriginalIsExplainedInsteadOfSilentlyDisplayingAPreview() async throws {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 80)).pngData {
            UIColor.gray.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 100, height: 80))
        }
        let initial = try #require(TranscriptImageSource(identity: .localSent(messageID: "gone", attachmentIndex: 0), bytes: bytes))
        let source = TranscriptKeptPhotoSource(source: initial, kept: { nil }, fallback: nil)
        let viewer = try #require(TranscriptImageViewerViewController(selection:
            TranscriptImageSelection(source: source, sourceView: { nil })))
        viewer.loadViewIfNeeded()
        for _ in 0..<20 where viewer.previewNotice.isHidden { await Task.yield() }
        #expect(viewer.imageView.image != nil)
        #expect(!viewer.previewNotice.isHidden)
        #expect(viewer.previewNotice.text == "Showing a preview. The full photo isn't available.")
    }
}

private actor ViewerPhotoLibrary: SentPhotoLibraryAccess {
    enum Failure: Sendable { case deleted, modified, narrowed, editedDuringRead }
    let reference: SentPhotoLibraryReference
    let bytes: Data
    let failure: Failure?
    var networkRequests: [Bool] = []
    init(reference: SentPhotoLibraryReference, bytes: Data, failure: Failure? = nil) {
        self.reference = reference; self.bytes = bytes; self.failure = failure
    }
    func asset(for identifier: String) async -> SentPhotoLibraryReference? {
        switch failure {
        case .deleted, .narrowed: return nil
        case .modified: return SentPhotoLibraryReference(localIdentifier: identifier, modificationDate: .distantFuture)
        case .editedDuringRead where !networkRequests.isEmpty:
            return SentPhotoLibraryReference(localIdentifier: identifier, modificationDate: .distantFuture)
        default: return reference
        }
    }
    func imageData(for identifier: String, networkAccessAllowed: Bool) async -> Data? {
        networkRequests.append(networkAccessAllowed)
        return bytes
    }
}

extension SentPhotoStoreTests {
    @Test func anAlreadyOpenOptimisticPhotoWaitsForItsOriginalRegistration() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let full = photo(.systemBlue)
        let client = FullImageClient(full: photo(.systemRed))
        let controller = makeController(client: client, store: store)
        let readiness = SentPhotoReadiness()
        controller.sentPhotoReadiness["pending"] = readiness
        let initial = try #require(TranscriptImageSource(
            identity: .localSent(messageID: "pending", attachmentIndex: 0),
            bytes: photo(.gray, size: CGSize(width: 100, height: 80))))
        let source = controller.imageSourceForViewer(initial)
        let result = Task { @MainActor in
            var received: [Data] = []
            for await delivery in source.subsequentDeliveries() { received.append(delivery.bytes) }
            return received
        }
        await Task.yield()
        await store.keep(full, message: "pending", index: 0)
        readiness.resolve()
        #expect(await result.value == [full])
        #expect(!source.fullImageUnavailable)
        #expect(await client.fullReads == 0)
    }
}

extension SentPhotoLibraryTests {
    @Test func uploadedLibraryPhotoRegistersOnlyItsAssetVersion() async throws {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 90)).jpegData(withCompressionQuality: 0.9) {
            UIColor.systemBlue.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
        }
        let library = ViewerPhotoLibrary(reference: reference, bytes: bytes)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentPhotoStore(directory: directory, libraryLoader: SentPhotoLibraryLoader(library: library))
        _ = try await occipitalTestSender(StagingClient()).enqueueUserMessage(session: "library", text: "", attachments: [
            MessageAttachment(mime: "image/jpeg", filename: "a.jpg", data: bytes, libraryReference: reference)
        ], photoStore: store, harness: "broca")
        let reopened = SentPhotoStore(directory: directory, libraryLoader: SentPhotoLibraryLoader(library: library))
        #expect(await reopened.bytes(attachmentID: StagingClient.attachmentID) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("contents").path).isEmpty)
    }
}

extension SentPhotoStoreTests {
    @Test(arguments: [false, true])
    func landedPreviewKeepsTheSentRecordKeyAndMixedAttachmentIndex(_ hasDescriptor: Bool) async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let full = photo(.systemBlue)
        let preview = photo(.gray, size: CGSize(width: 100, height: 80))
        let record = SentMessage(text: "", attachments: [
            SentAttachment(filename: "a.pdf", mime: "application/pdf", encodedByteCount: 10, thumbnail: nil),
            SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: full.count, thumbnail: preview)
        ])
        await store.keep(full, message: record.id, index: 1)
        // The PDF comes first among the files and has no preview, so the photo is
        // still attachment index 1 even though it is the only preview on the row.
        let files: [[String: Any]] = hasDescriptor ? [
            ["mime": "application/pdf", "filename": "a.pdf", "byteCount": 10],
            ["mime": "image/jpeg", "filename": "photo.jpg", "byteCount": full.count, "partIndex": 4],
        ] : []
        let stored = ChatListSample.person("", message: 7, id: record.id, files: files)
        let entries = try await ChatScreenSupport.drawnRows([stored], sent: [record])
        #expect(entries.count == 1)
        guard case .turn(let inherited) = try #require(entries.first) else {
            Issue.record("the stored message was not drawn as a turn")
            return
        }
        let source = try #require(TranscriptRowView.previewSlots(for: inherited).first?.source)
        #expect(source.keptPhotoKey == SentPhotoKey(message: record.id, index: 1))
        let client = FullImageClient(full: photo(.systemRed))
        let controller = makeController(client: client, store: store)
        var received: [Data] = []
        for await delivery in controller.imageSourceForViewer(source).subsequentDeliveries() { received.append(delivery.bytes) }
        #expect(received == [full])
        #expect(await client.fullReads == 0)
    }
}

extension SentPhotoLibraryTests {
    @Test func byteIdenticalLibraryPicksKeepTheirOwnAssetReferences() async throws {
        let second = SentPhotoLibraryReference(localIdentifier: "second-asset", modificationDate: reference.modificationDate)
        let library = TwoViewerPhotos(first: reference, second: second)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentPhotoStore(directory: directory, libraryLoader: SentPhotoLibraryLoader(library: library))
        let prepared = Data([1, 2, 3])
        await store.keep(prepared, attachmentID: "first-send", libraryReference: reference)
        await store.keep(prepared, attachmentID: "second-send", libraryReference: second)
        #expect(await store.bytes(attachmentID: "first-send") == Data(reference.localIdentifier.utf8))
        #expect(await store.bytes(attachmentID: "second-send") == Data(second.localIdentifier.utf8))
    }
}

private struct TwoViewerPhotos: SentPhotoLibraryAccess {
    let first: SentPhotoLibraryReference
    let second: SentPhotoLibraryReference
    func asset(for identifier: String) async -> SentPhotoLibraryReference? {
        identifier == first.localIdentifier ? first : second
    }
    func imageData(for identifier: String, networkAccessAllowed: Bool) async -> Data? { Data(identifier.utf8) }
}

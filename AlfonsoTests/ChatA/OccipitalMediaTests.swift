import Foundation
import ImageIO
import SubcFed
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized) @MainActor
struct OccipitalMediaTests {
    @Test func taggedFilesDecodeDigestsAndDrawnExifDimensionsThroughTheRealNormalizer() throws {
        let manifest = try String(contentsOf: ReaderMediaSamples.root.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = manifest.split(separator: "\n")
        #expect(lines.count == 10)
        for line in lines {
            let fields = line.split(separator: " ")
            #expect(AttachmentUploadPlan.digestHex(of: try Data(contentsOf: ReaderMediaSamples.root.appendingPathComponent(String(fields[1])))) == String(fields[0]))
        }
        let page = try ReaderMediaSamples.page()
        #expect(page.messages.map(\.messageID) == ["msg_text_and_file", "msg_file_alone", "msg_photo", "msg_pdf"])
        let photo = page.messages[2].files[0]
        #expect(photo.sha256 == "d23fb9ff8ae52d72404ce3e36d0f1624939ee1691c64274b24e79b1e8036add3")
        #expect(photo.width == 4 && photo.height == 8)
        #expect(page.messages[2].thumbnailReference(forFileAt: 0) == .mediaDigest(photo.sha256!))
        #expect(page.messages[3].files[0].sha256 != nil && page.messages[3].files[0].declaredPixelSize == nil)
        #expect(!page.messages[3].files[0].isMediaImage)
    }

    @Test func thumbnailAndFullRequestsMatchTheTaggedWireAndDecodeTheirExactBytes() async throws {
        let root = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try MediaSampleClient(["02-thumb", "03-full"])
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        let reply = try await OccipitalMedia.thumbnail(client: client, harness: "opencode2", session: "ses_head",
            sha256: ReaderMediaSamples.digest("02-thumb"), cache: OccipitalThumbnailStore(directory: root))
        guard case .available(let thumb) = reply else { Issue.record("Expected the tagged thumbnail"); return }
        #expect(thumb.width == 4 && thumb.height == 8 && thumb.mime == "image/jpeg")
        #expect(UIImage(data: thumb.bytes)?.imageOrientation == .up)
        let expectedThumb = try #require((ReaderMediaSamples.object("02-thumb")["result"] as? [String: Any])?["data"] as? String)
        #expect(thumb.bytes.base64EncodedString() == expectedThumb)
        let full = try await client.agentAttachmentFull(harness: "opencode2", session: "ses_head", reference: .mediaDigest(ReaderMediaSamples.digest("03-full")))
        guard case .available(let image) = full else { Issue.record("Expected the tagged original"); return }
        #expect(image.bytes == (try ReaderMediaSamples.originalPNG()))
        #expect(image.width == 1 && image.height == 1 && image.mime == "image/png")
        let requests = await base.requests
        try #require(requests.count == 2)
        try ReaderMediaSamples.expect(requests[0], sample: "02-thumb")
        try ReaderMediaSamples.expect(requests[1], sample: "03-full")
    }

    @Test func fullPiecesReassembleTheTaggedOriginalWithExactOffsets() async throws {
        let bytes = try ReaderMediaSamples.originalPNG()
        let base = MediaPieceClient(bytes: bytes, piece: 23)
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        let reply = try await client.agentAttachmentFull(harness: "opencode2", session: "ses_head", reference: .mediaDigest(ReaderMediaSamples.digest("03-full")))
        guard case .available(let original) = reply else { Issue.record("Expected three original pieces"); return }
        #expect(original.bytes == bytes)
        #expect(await base.offsets == [0, 23, 46])
        #expect(AttachmentUploadPlan.digestHex(of: original.bytes) == "b1ff9c8ea3a780bad09b346c423d2d0e46815926879b18e841d928376a946640")
    }

    @Test(arguments: ["unknown_media", "media_not_image", "media_too_large_to_thumb", "unsupported"])
    func everyRefusalKeepsTheChipAndRetriesOnlyAfterTheMessageChanges(_ code: String) async throws {
        let sample = ["unknown_media", "media_not_image"].contains(code) ? "refusal-" + code : nil
        let body = try sample.map(ReaderMediaSamples.data) ?? JSONSerialization.data(withJSONObject: ["code": code, "message": "unrelated words"])
        let digest = try sample.map(ReaderMediaSamples.digest) ?? String(repeating: "4", count: 64)
        let base = MediaSampleClient(body: body)
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        let reference = TranscriptAttachmentThumbnailReference.mediaDigest(digest)
        var message = AgentTranscriptMessage(ordinal: 1, role: "user", messageID: "refused", text: "", blockSummaries: [], files: [
            AgentMessageFile(mime: "image/jpeg", filename: "photo.jpg", byteCount: 677, width: 4, height: 8, sha256: digest)])
        let cache = TranscriptAttachmentThumbnailCache()
        _ = cache.applying(to: [message])
        #expect(await cache.fetch(reference, harness: "opencode2", session: "ses_head", client: client))
        let refused = cache.applying(to: [message])[0]
        #expect(refused.files[0].mediaUnavailable)
        #expect(TranscriptRowView.previewSlots(for: refused).isEmpty)
        #expect(TranscriptRowView.describedFiles(for: refused).count == 1)
        #expect(TranscriptRowView.thumbnailDemands(for: refused).isEmpty)
        // The file chip, with a person's message padding above and below it.
        #expect(TranscriptRowView.height(entry: .turn(refused), width: 390)
                == 31 + 2 * TranscriptRowView.outerVerticalPadding(for: .turn(refused)))
        #expect(!(await cache.fetch(reference, harness: "opencode2", session: "ses_head", client: client)))
        #expect(await base.requests.count == 1)
        if let sample { try ReaderMediaSamples.expect(#require(await base.requests.first), sample: sample) }
        message.text = "A changed message"
        #expect(!cache.applying(to: [message])[0].files[0].mediaUnavailable)
        #expect(await cache.fetch(reference, harness: "opencode2", session: "ses_head", client: client))
        #expect(await base.requests.count == 2)
    }

    /// The chat applies its messages one by one, on every redraw. Another message must not make a refused picture be asked for
    /// again.
    @Test func anotherMessageDoesNotBringARefusedPictureBack() async throws {
        let digest = String(repeating: "4", count: 64)
        let base = MediaSampleClient(body: Data(#"{"code":"unknown_media","message":"gone"}"#.utf8))
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        func message(_ id: String, _ digest: String) -> AgentTranscriptMessage {
            AgentTranscriptMessage(ordinal: 1, role: "user", messageID: id, text: "", blockSummaries: [], files: [
                AgentMessageFile(mime: "image/jpeg", filename: "photo.jpg", byteCount: 677, width: 4, height: 8, sha256: digest)])
        }
        let refused = message("refused", digest), other = message("other", String(repeating: "5", count: 64))
        let cache = TranscriptAttachmentThumbnailCache()
        for message in [refused, other] { _ = cache.applying(to: [message]) }
        #expect(await cache.fetch(.mediaDigest(digest), harness: "opencode2", session: "ses_head", client: client))
        for message in [other, refused, other] { _ = cache.applying(to: [message]) }
        #expect(cache.applying(to: [refused])[0].files[0].mediaUnavailable)
        #expect(!(await cache.fetch(.mediaDigest(digest), harness: "opencode2", session: "ses_head", client: client)))
        #expect(await base.requests.count == 1)
    }

    @Test func anOriginalWithExifRotationReplacesAnEqualSizedThumbnailWithoutChangingItsBytes() async throws {
        let bytes = try ReaderMediaSamples.rotatedJPEG()
        let digest = AttachmentUploadPlan.digestHex(of: bytes)
        let base = MediaPieceClient(bytes: bytes, mime: "image/jpeg", piece: 100)
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        let thumbReply = try #require(ReaderMediaSamples.object("02-thumb")["result"] as? [String: Any])
        let encoded = try #require(thumbReply["data"] as? String)
        let thumb = try #require(Data(base64Encoded: encoded))
        let source = try #require(TranscriptImageSource(identity: .attachment(.mediaDigest(digest)), bytes: thumb, pixelSize: CGSize(width: 4, height: 8)))
        let fullSource = TranscriptAttachmentFullImageSource(source: source, harness: "opencode2", session: "ses_head",
            reference: .mediaDigest(digest), client: client, recordRefusal: { Issue.record("Original refused") })
        var deliveries: [TranscriptImageDelivery] = []
        for await delivery in fullSource.subsequentDeliveries() { deliveries.append(delivery) }
        try #require(deliveries.count == 1)
        #expect(deliveries[0].bytes == bytes)
        #expect(deliveries[0].pixelSize == CGSize(width: 4, height: 8))
        #expect(UIImage(data: deliveries[0].bytes)?.imageOrientation == .right)
        #expect(!fullSource.fullImageUnavailable)
        #expect(TranscriptImageDelivery(bytes: bytes)?.pixelSize == CGSize(width: 4, height: 8))
    }

    @Test func diskCacheReusesTheDigestAcrossOwnersAndEvictsOldestWithoutTouchingReads() async throws {
        let root = try ReaderMediaSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = try MediaSampleClient(["02-thumb"])
        let client = try #require(ModuleRoutedClient.sessionReader(over: base))
        let digest = try ReaderMediaSamples.digest("02-thumb")
        let first = try await OccipitalMedia.thumbnail(client: client, harness: "opencode2", session: "ses_head", sha256: digest,
                                                       cache: OccipitalThumbnailStore(directory: root))
        let second = try await OccipitalMedia.thumbnail(client: client, harness: "opencode2", session: "ses_head", sha256: digest,
                                                        cache: OccipitalThumbnailStore(directory: root))
        #expect(first == second)
        #expect(await base.requests.count == 1)
        guard case .available(let thumb) = first else { Issue.record("Missing cached thumbnail"); return }
        let file = root.appendingPathComponent(digest + ".json")
        let oneSize = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let store = OccipitalThumbnailStore(directory: root, byteLimit: oneSize * 2 + 8)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        let two = String(repeating: "2", count: 64)
        await store.keep(thumb, sha256: two)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 2)], ofItemAtPath: root.appendingPathComponent(two + ".json").path)
        #expect(await store.thumbnail(sha256: digest) != nil)
        await store.keep(thumb, sha256: String(repeating: "3", count: 64))
        #expect(await store.thumbnail(sha256: digest) == nil)
        #expect(await store.thumbnail(sha256: two) != nil)
    }
}

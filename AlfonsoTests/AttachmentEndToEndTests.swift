import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The whole client upload path, composed: plan, driver and wire layer together,
/// against a stand-in daemon that behaves as the contract describes.
///
/// Each layer is proved separately elsewhere, and separate proofs cannot catch a
/// mismatch BETWEEN them — a field written under one name and read under another, or
/// a unit that differs across the boundary, passes both halves and fails only when
/// they meet. The stand-in verifies the declared digest at commit exactly as the
/// daemon does, so a chunk placed at the wrong offset fails here rather than on a
/// phone.
struct AttachmentEndToEndTests {

    /// A photograph-sized attachment crosses intact.
    @Test func aphotoSizedAttachmentArrivesIntact() async throws {
        // A realistic, non-round attachment size: the final chunk is short and the
        // count is not a power of two, which a round number would hide.
        let data = Data((0..<381_579).map { UInt8($0 % 253) })
        let daemon = DaemonDouble()
        let uploader = AttachmentUploader(staging: AttachmentStagingClient(client: daemon))

        let id = try await uploader.upload(data, mime: "image/jpeg")

        #expect(await daemon.committedBytes(id) == data, """
            the bytes the daemon assembled differ from the source, so the file arrives \
            corrupt while every layer reported success
            """)
        #expect(await daemon.digestVerified, """
            the upload committed without the daemon verifying the declared digest, so \
            this run proves nothing about placement
            """)
    }

    /// Interruption resumes across the real wire layer.
    ///
    /// Proved in chunks not re-sent: a resume that re-sent everything would still
    /// produce the right file, so correctness alone cannot tell the two apart.
    @Test func aninterruptedUploadResumesAcrossTheWire() async throws {
        let data = Data((0..<600_000).map { UInt8($0 % 199) })
        let daemon = DaemonDouble()
        await daemon.failAppendsAfter(5)
        let uploader = AttachmentUploader(staging: AttachmentStagingClient(client: daemon))

        await #expect(throws: (any Error).self) {
            _ = try await uploader.upload(data, mime: "image/png")
        }
        let landedFirst = await daemon.landedCount
        #expect(landedFirst > 0, "nothing landed, so there is no resume being tested")

        await daemon.clearFailure()
        let before = await daemon.appendCalls
        let id = try await uploader.upload(data, mime: "image/png")
        let resent = await daemon.appendCalls - before

        let expected = AttachmentUploadPlan(totalBytes: data.count, chunkBytes: 49_152)
            .allOffsets.count - landedFirst
        #expect(resent == expected, """
            the resume sent \(resent) chunks where \(expected) were missing, so it is \
            re-sending work the daemon already held
            """)
        #expect(await daemon.committedBytes(id) == data)
    }

    /// A chunk placed at the wrong offset is caught by the digest, not by luck.
    ///
    /// The negative control for the whole suite: if a misplaced chunk still committed,
    /// every passing test above would be passing for the wrong reason.
    @Test func amisplacedChunkFailsTheDigest() async throws {
        let data = Data((0..<300_000).map { UInt8($0 % 241) })
        let daemon = DaemonDouble()
        await daemon.corruptOneChunk()
        let uploader = AttachmentUploader(staging: AttachmentStagingClient(client: daemon))

        await #expect(throws: (any Error).self) {
            _ = try await uploader.upload(data, mime: "image/jpeg")
        }
    }

    /// Reclaimed staging surfaces as expiry through both layers.
    @Test func expiryTravelsThroughBothLayers() async throws {
        let daemon = DaemonDouble()
        await daemon.expireStaging()
        let uploader = AttachmentUploader(staging: AttachmentStagingClient(client: daemon))

        await #expect(throws: AttachmentUploadError.expired) {
            _ = try await uploader.upload(Data(repeating: 4, count: 120_000), mime: "image/png")
        }
    }

    @Test func recordedExpiredStatusStopsBeforeAppending() async throws {
        // The recorded attachment.status result reports expiry without throwing a refusal.
        // Keep this sample separate from pinned vectors while the export is untagged.
        // Source: an export of Agent Coordination from before its tag,
        // attachment-upload-v1/expired-status.json, SHA-256:
        // 1a5fdf845637266da9bde4edb635343885eb89a1200fff6a6746015bc96cf65a
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/attachment-upload-expiry-pretag/expired-status.json")
        let recording = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let reply = try #require(recording["reply"])
        // The recording holds the dispatch result. Wrap it as a successful
        // transport reply so the production decoder normalizes its wire keys.
        let body = try JSONSerialization.data(withJSONObject: ["result": reply])
        let statusReply = try FedManagementClient.decodeReply(body: body, method: FedOperation.attachmentStatus.rawValue)
        let daemon = DaemonDouble(statusReply: statusReply)
        let uploader = AttachmentUploader(staging: AttachmentStagingClient(client: daemon))

        await #expect(throws: AttachmentUploadError.expired) {
            _ = try await uploader.upload(Data("later".utf8), mime: "text/plain")
        }
        #expect(await daemon.appendCalls == 0, "appends must not target reclaimed staging")
    }

    /// The daemon's ceiling is honoured through the wire layer.
    @Test func thedaemonCeilingIsHonoured() async throws {
        let daemon = DaemonDouble(maximumBytes: 200_000)
        let uploader = AttachmentUploader(staging: AttachmentStagingClient(client: daemon))

        await #expect(throws: AttachmentUploadError.tooLarge(size: 500_000, maximum: 200_000)) {
            _ = try await uploader.upload(Data(repeating: 2, count: 500_000), mime: "image/png")
        }
        #expect(await daemon.appendCalls == 0, "chunks were sent for an attachment the daemon refuses")
    }
}

/// A stand-in daemon speaking the staging contract over the management surface.
///
/// Reads the field names the DAEMON expects, not the ones the client happens to send.
/// A double that mirrors the client agrees with it however wrong both are, which is
/// how a casing mismatch survived every test here until a live call rejected it.
///
/// Stores chunks by the offset it was SENT, and verifies the declared digest against
/// the assembled bytes at commit — so a client that addresses a chunk wrongly fails
/// here the way it would on a real host, rather than being quietly reassembled in
/// send order.
private actor DaemonDouble: ManagementClient {
    private(set) var appendCalls = 0
    private(set) var digestVerified = false

    private var chunks: [Int: Data] = [:]
    private var declaredDigest = ""
    private var committed: [String: Data] = [:]
    private let maximumBytes: Int
    private let statusReply: Data?
    private var failAfter: Int?
    private var expired = false
    private var corruptNext = false

    init(maximumBytes: Int = 20 * 1_048_576, statusReply: Data? = nil) {
        self.maximumBytes = maximumBytes
        self.statusReply = statusReply
    }

    var landedCount: Int { chunks.count }
    func committedBytes(_ id: String) -> Data? { committed[id] }
    func failAppendsAfter(_ count: Int) { failAfter = count }
    func clearFailure() { failAfter = nil }
    func expireStaging() { expired = true }
    func corruptOneChunk() { corruptNext = true }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "attachment.begin":
            declaredDigest = params["sha256"] as? String ?? ""
            return try reply([
                "attachmentId": "att_e2e",
                "chunkBytes": 49_152,
                "maxBytes": maximumBytes,
                // Epoch milliseconds, per the contract.
                "expiresAt": Date().addingTimeInterval(86_400).timeIntervalSince1970 * 1000,
            ])

        case "attachment.append":
            if expired {
                throw ManagementCallError(message: "gone", code: AttachmentStagingClient.expiredCode)
            }
            if let failAfter, appendCalls >= failAfter {
                throw ManagementCallError(message: "connection lost")
            }
            appendCalls += 1
            guard let offset = params["offset"] as? Int,
                  let encoded = params["bytes_b64"] as? String,
                  var bytes = Data(base64Encoded: encoded)
            else { throw ManagementCallError(message: "malformed append") }
            if corruptNext {
                corruptNext = false
                // One byte, so only the digest can catch it — a length change would be
                // caught by reassembly and would not exercise verification.
                bytes[bytes.startIndex] = bytes[bytes.startIndex] &+ 1
            }
            chunks[offset] = bytes
            return try reply(["landedOffset": offset, "landedCount": chunks.count])

        case "attachment.status":
            if expired {
                throw ManagementCallError(message: "gone", code: AttachmentStagingClient.expiredCode)
            }
            if let statusReply { return statusReply }
            return try reply(["state": "staging", "landedOffsets": chunks.keys.sorted()])

        case "attachment.commit":
            let assembled = chunks.keys.sorted().reduce(into: Data()) {
                $0.append(chunks[$1] ?? Data())
            }
            let actual = SHA256.hash(data: assembled).map { String(format: "%02x", $0) }.joined()
            digestVerified = true
            guard actual == declaredDigest else {
                throw ManagementCallError(
                    message: "digest mismatch",
                    code: AttachmentStagingClient.digestMismatchCode)
            }
            committed["att_e2e"] = assembled
            return try reply(["committed": true])

        default:
            throw ManagementCallError(message: "unexpected method \(method)")
        }
    }

    private func reply(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }
}

/// A commit refused for gaps is recovered by re-sending exactly what it named.
///
/// The refusal already carries the missing offsets, so filling them needs no further
/// question. Composed rather than mocked at one layer: the reply is produced by the
/// daemon double, read by the wire layer, and acted on by the driver.
struct AttachmentGapRecoveryTests {

    @Test func namedGapsAreFilledWithoutAnotherQuery() async throws {
        let data = Data((0..<250_000).map { UInt8($0 % 233) })
        let daemon = GapDaemon()
        let uploader = AttachmentUploader(staging: AttachmentStagingClient(client: daemon))

        let id = try await uploader.upload(data, mime: "image/jpeg")

        #expect(await daemon.committedBytes(id) == data, """
            the recovered upload does not reassemble to the source, so the gap was \
            filled with the wrong bytes
            """)
        #expect(await daemon.swallowedOffset != nil, "no chunk was dropped, so no gap was tested")
        // One status read before sending, one after; filling the named gap must not
        // add a third.
        let statusCalls = await daemon.statusCalls
        #expect(statusCalls <= 2, """
            the driver queried status \(statusCalls) times, so it is asking which chunks \
            are missing when the refusal already said
            """)
    }
}

/// A daemon double that silently drops one chunk, then refuses the commit naming it.
private actor GapDaemon: ManagementClient {
    private(set) var statusCalls = 0
    private(set) var swallowedOffset: Int?

    private var chunks: [Int: Data] = [:]
    private var declaredDigest = ""
    private var committed: [String: Data] = [:]
    private var hasSwallowed = false

    func committedBytes(_ id: String) -> Data? { committed[id] }
    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "attachment.begin":
            declaredDigest = params["sha256"] as? String ?? ""
            return try reply([
                "attachmentId": "att_gap", "chunkBytes": 49_152, "maxBytes": 20_971_520,
                "expiresAt": Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000,
            ])

        case "attachment.append":
            guard let offset = params["offset"] as? Int,
                  let encoded = params["bytes_b64"] as? String,
                  let bytes = Data(base64Encoded: encoded)
            else { throw ManagementCallError(message: "malformed") }
            // Drop the second chunk once, acknowledging it as though it landed: this
            // is the case the commit-time gap check exists for.
            if !hasSwallowed, offset == 49_152 {
                hasSwallowed = true
                swallowedOffset = offset
                return try reply(["landedOffset": offset, "landedCount": chunks.count])
            }
            chunks[offset] = bytes
            return try reply(["landedOffset": offset, "landedCount": chunks.count])

        case "attachment.status":
            statusCalls += 1
            // Reports the swallowed chunk as landed, which is what makes this the
            // COMMIT-time case: a gap status admits is filled by the driver's
            // pre-commit re-verify, and commit would never be asked to refuse.
            var visible = Set(chunks.keys)
            if let swallowed = swallowedOffset { visible.insert(swallowed) }
            return try reply(["landedOffsets": visible.sorted()])

        case "attachment.commit":
            if let missing = swallowedOffset, chunks[missing] == nil {
                return try reply([
                    "committed": false, "code": "attachment_incomplete",
                    "missingOffsets": [missing], "nextOffset": missing,
                ])
            }
            let assembled = chunks.keys.sorted().reduce(into: Data()) {
                $0.append(chunks[$1] ?? Data())
            }
            let actual = SHA256.hash(data: assembled).map { String(format: "%02x", $0) }.joined()
            guard actual == declaredDigest else {
                throw ManagementCallError(
                    message: "digest", code: AttachmentStagingClient.digestMismatchCode)
            }
            committed["att_gap"] = assembled
            return try reply(["committed": true])

        default:
            throw ManagementCallError(message: "unexpected \(method)")
        }
    }

    private func reply(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }
}

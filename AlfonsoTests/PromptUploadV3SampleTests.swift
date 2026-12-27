import CryptoKit
import Foundation
import ImageIO
import SubcFed
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso

private enum PromptV3Samples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-uploads-prompt-v4")
    static let filesNeedText = root.deletingLastPathComponent().appendingPathComponent("phone-uploads-files-need-text-v2")
    static func data(_ name: String, in directory: URL = root) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
    static func object(_ name: String, in directory: URL = root) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(name, in: directory)) as? [String: Any])
    }
    static func params(_ name: String, in directory: URL = root) throws -> [String: Any] {
        try #require(object(name + ".request", in: directory)["params"] as? [String: Any])
    }
    static func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    static func expect(_ call: PromptV3Host.Call, sample: String, wireID: String? = nil, in directory: URL = root) throws {
        var expected = try params(sample, in: directory)
        let method = try object(sample + ".request", in: directory)["method"] as? String
        #expect(call.method == method)
        // Assert the target harness and enqueue's ambient phone identity too,
        // rather than hiding the transport's additional fields in a projection.
        if ["upload.begin", "session.enqueue_user_message"].contains(call.method) { expected["harness"] = "broca" }
        if call.method == "session.enqueue_user_message" {
            // The upload recordings predate the phone's explicit steer mode.
            expected["mode"] = "steer"
            expected["sessionId"] = "ambient"; expected["callerDirectory"] = "/ambient"
        }
        if let wireID { expected["clientMessageId"] = wireID }
        let actual = try #require(JSONSerialization.jsonObject(with: call.params) as? NSDictionary)
        #expect(actual == NSDictionary(dictionary: expected))
    }

    // The producer uses synthetic bytes for wire recordings, not raster files.
    // A separate real-photo test exercises the negotiated JPEG encoder.
    static let screenshot = Data("a screenshot, as a phone would send its bytes\n".utf8)
    static let alone = Data("a second photo\n".utf8)
    static let large = Data("a photo above the limit\n".utf8)

    static func file(_ sample: String, bytes: Data) throws -> MessageAttachment {
        let params = try self.params(sample)
        #expect(params["size"] as? Int == bytes.count)
        #expect(params["sha256"] as? String == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        return MessageAttachment(mime: try #require(params["mime"] as? String), filename: try #require(params["name"] as? String), data: bytes)
    }
}

private actor PromptV3Host: ManagementClient {
    nonisolated let computerID: String? = "prompt-v3"
    struct Call: Sendable { let method: String; let params: Data }
    enum ChunkReply: CaseIterable, Sendable { case offsetGap, missingCommitted, shortPrefix }
    private struct Upload {
        let name: String
        let size: Int
        let digest: String
        var pieces: [Int: Data] = [:]
        var bytes = Data()
    }
    var calls: [Call] = []
    private var uploads: [String: Upload] = [:]
    private var beginCount = 0
    private var refusal: String?
    private var firstSendReply: Data?
    private let beginSample: String
    private let firstID: Int?
    private let legacy: Bool
    private let beginReply: Data?
    private let mediaOnly: Bool?
    private var chunkReply: ChunkReply?
    init(beginSample: String = "01-begin-photo", firstID: Int? = nil, refusal: String? = nil, legacy: Bool = false,
         beginReply: Data? = nil, firstSendReply: Data? = nil, mediaOnly: Bool? = nil) {
        self.beginSample = beginSample; self.firstID = firstID; self.refusal = refusal; self.legacy = legacy
        self.firstSendReply = firstSendReply
        self.beginReply = beginReply; self.mediaOnly = mediaOnly
    }
    func finishedBytes() -> Data { uploads.values.max { $0.bytes.count < $1.bytes.count }?.bytes ?? Data() }
    private var chunkLimit = 1_048_576
    func simulateChunkReply(_ reply: ChunkReply) {
        chunkReply = reply
        chunkLimit = reply == .offsetGap ? 2 : 4
    }
    func uploadPayloadLimit() async throws -> Int { chunkLimit }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await uploadCall(method: method, params: params, payload: nil, dispatchAllowed: nil)
    }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        let wire = try FedManagementClient.wireParams(params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method)
        calls.append(.init(method: method, params: try wire.jsonData()))
        let id = params["upload_id"] as? String ?? ""
        var result: [String: Any]
        switch method {
        case "upload.begin":
            let data: Data
            if let beginReply { data = beginReply }
            else if legacy {
                data = try PromptV3Samples.data("01-begin-photo", in: PromptV3Samples.root.deletingLastPathComponent()
                    .appendingPathComponent("phone-uploads-prompt-v1"))
            } else { data = try PromptV3Samples.data(beginSample) }
            result = try #require((JSONSerialization.jsonObject(with: data) as? [String: Any])?["result"] as? [String: Any])
            if let mediaOnly { result["media_only"] = mediaOnly }
            let base = firstID ?? (beginSample == "10-begin-photo-alone" ? 5 : 1)
            let next = String(format: "%032d", base + beginCount)
            beginCount += 1
            result["upload_id"] = next
            uploads[next] = Upload(name: params["name"] as? String ?? "file", size: params["size"] as? Int ?? 0, digest: params["sha256"] as? String ?? "")
        case "upload.status": result = ["committed": uploads[id]?.bytes.count ?? 0]
        case "upload.chunk":
            guard var upload = uploads[id], let offset = params["offset"] as? Int, let payload else { throw CancellationError() }
            let simulated = offset == (chunkReply == .offsetGap ? 2 : 0) ? chunkReply : nil
            if simulated != nil { chunkReply = nil }
            if simulated == .offsetGap { throw ChatUploadRefusal(code: "offset_gap") }
            upload.pieces[offset] = payload
            while let piece = upload.pieces.removeValue(forKey: upload.bytes.count) { upload.bytes.append(piece) }
            uploads[id] = upload
            switch simulated {
            case .missingCommitted: result = [:]
            case .shortPrefix: result = ["committed": upload.bytes.count - 1]
            default: result = ["committed": upload.bytes.count]
            }
        case "upload.abort": uploads[id] = nil; result = ["aborted": true]
        case "upload.finish":
            let upload = try #require(uploads[id])
            #expect(upload.bytes.count == upload.size)
            #expect(SHA256.hash(data: upload.bytes).map { String(format: "%02x", $0) }.joined() == upload.digest)
            result = ["attachment_id": id, "size": upload.size]
            if !legacy {
                let sample = try PromptV3Samples.object("02-finish-photo")
                result["expires_at"] = (sample["result"] as? [String: Any])?["expires_at"]
            }
        case "upload.place":
            let upload = try #require(uploads[id])
            result = ["path": "/path/to/project/.cortexkit/uploads/2026-01-01/" + upload.name, "size": upload.size]
        case "session.enqueue_user_message":
            if let firstSendReply {
                self.firstSendReply = nil
                return try FedManagementClient.decodeReply(body: firstSendReply, method: method)
            }
            if let refusal {
                self.refusal = nil
                return try FedManagementClient.decodeReply(body: PromptV3Samples.data(refusal), method: method)
            }
            if params["text"] as? String == "", beginSample == "10-begin-photo-alone" {
                return try FedManagementClient.decodeReply(body: PromptV3Samples.data("11-send-photo-alone"), method: method)
            }
            result = ["ok": true, "duplicate": false, "clientMessageId": params["clientMessageId"] as? String ?? ""]
        default: throw CancellationError()
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
}

private struct PromptV3Sender: AlfonChatSender {
    let send: PromptUploadSend
    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        try await send.send(session: "s", harness: "broca", text: text, attachments: attachments, messageID: clientMessageID)
    }
}

@Suite(.serialized) @MainActor
struct PromptUploadV3SampleTests {
    private static var noisySource: Data?

    @Test(arguments: [false, true], [false, true])
    func descriptionOutageRepeatsOnlyIfTheComputerRefusedTheSend(_ withPhoto: Bool, _ heldByComputer: Bool) async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let sample = PromptV3Samples.root.deletingLastPathComponent()
            .appendingPathComponent("phone-reader-recovery-v2/03-prompt-description-unavailable.json")
        let reply = heldByComputer ? try Data(contentsOf: sample)
            : Data(#"{"code":"provider_unavailable","message":"this session's runner can't describe itself now"}"#.utf8)
        let host = PromptV3Host(firstSendReply: reply)
        let journal = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let store = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let sender: any AlfonChatSender
        let attachments: [MessageAttachment]
        if withPhoto {
            sender = PromptV3Sender(send: .init(client: host, store: journal,
                photoStore: SentPhotoStore(directory: root.appendingPathComponent("Photos")), sentStore: store))
            attachments = [try PromptV3Samples.file("01-begin-photo", bytes: PromptV3Samples.screenshot)]
        } else {
            sender = liveOccipitalTestSender(client: host, session: "s", harness: "broca")
            attachments = []
        }
        let sleeper = HeldSleep()
        let clock = OutboxTestClock()
        let outbox = MessageOutbox(uploadStore: journal, sleep: { await sleeper.sleep($0) }, now: { clock.now })
        defer { outbox.stop() }
        let cadence = Duration.seconds(5)
        #expect(outbox.retryInterval == cadence)
        var record = SentMessage(id: "two", text: "look")
        record.attachments = attachments.map { SentAttachment($0) }
        await store.append(record, forSession: "s")
        outbox.enqueue(record: record, session: "s", computer: host.computerID,
            attachments: attachments, sender: sender, store: store, route: .occipital)

        if !heldByComputer {
            try #require(await WatchTestSupport.eventually { await sleeper.waiting(for: cadence) == 1 })
            #expect(outbox.visibleProblem(for: record.id) == nil)
        } else {
            try #require(await WatchTestSupport.eventually { await store.messages(forSession: "s").first?.deliveredAt != nil })
        }
        clock.now.addTimeInterval(SendProblem.alertDelay)
        #expect(await host.calls.filter { $0.method == "session.enqueue_user_message" }.count == 1)
        if heldByComputer {
            #expect(!outbox.holds(recordID: record.id))
            outbox.retryAllNow()
        } else {
            let waiting = try #require(outbox.visibleProblem(for: record.id))
            #expect(waiting.kind == .waiting)
            #expect(SendProblemCard.ActionKind.offered(for: waiting.kind, sendingAgainAllowed: true) == [.tryNow, .delete])
            await sleeper.end(cadence)
            try #require(await WatchTestSupport.eventually { await store.messages(forSession: "s").first?.deliveredAt != nil })
        }
        let calls = await host.calls
        var enqueues = try calls.filter { $0.method == "session.enqueue_user_message" }.map {
            try #require(JSONSerialization.jsonObject(with: $0.params) as? [String: Any])
        }
        try #require(enqueues.count == (heldByComputer ? 1 : 2))
        // Only a message that has waited says for how long.
        let ages = enqueues.indices.map { enqueues[$0].removeValue(forKey: "ageMs") != nil }
        #expect(ages == (heldByComputer ? [false] : [false, true]))
        if !heldByComputer { #expect(enqueues[0] as NSDictionary == enqueues[1] as NSDictionary) }
        #expect(enqueues[0]["clientMessageId"] as? String == "two")
        #expect((enqueues[0]["parts"] != nil) == withPhoto)
        #expect(calls.filter { $0.method == "upload.begin" }.count == (withPhoto ? 1 : 0))
        #expect(calls.allSatisfy { $0.method != "upload.place" })
        #expect(outbox.visibleProblem(for: record.id) == nil)
    }

    private static func noisyPhoto() throws -> Data {
        if let noisySource { return noisySource }
        let width = 3500, height = 2500
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var random: UInt32 = 0x12345678
        for index in stride(from: 0, to: pixels.count, by: 4) {
            random ^= random << 13; random ^= random >> 17; random ^= random << 5
            pixels[index] = UInt8(truncatingIfNeeded: random)
            pixels[index + 1] = UInt8(truncatingIfNeeded: random >> 8)
            pixels[index + 2] = UInt8(truncatingIfNeeded: random >> 16)
            pixels[index + 3] = 255
        }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        let data = output as Data
        noisySource = data
        return data
    }
    private func enqueue(_ host: PromptV3Host, root: URL, record: SentMessage, attachments: [MessageAttachment]) async
        -> (outbox: MessageOutbox, store: SentMessageStore, journal: ChatUploadStore, sender: PromptV3Sender) {
        let journal = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let store = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let sender = PromptV3Sender(send: .init(client: host, store: journal, photoStore: SentPhotoStore(directory: root.appendingPathComponent("Photos")), sentStore: store))
        let outbox = MessageOutbox(uploadStore: journal)
        var pending = record
        pending.attachments = attachments.map { SentAttachment($0) }
        await store.append(pending, forSession: "s")
        outbox.enqueue(record: pending, session: "s", computer: host.computerID, attachments: attachments, sender: sender, store: store, route: .occipital)
        return (outbox, store, journal, sender)
    }

    private func sent(_ host: PromptV3Host, root: URL, record: SentMessage, attachments: [MessageAttachment]) async throws -> (SentMessage, ChatUploadStore) {
        let (outbox, store, journal, _) = await enqueue(host, root: root, record: record, attachments: attachments)
        defer { outbox.stop() }
        for _ in 0..<200 {
            if await store.messages(forSession: "s").first?.deliveredAt != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let records = await store.messages(forSession: "s")
        try #require(records.count == 1)
        let landed = try #require(records.first)
        #expect(landed.deliveredAt != nil)
        #expect(outbox.visibleProblem(for: record.id) == nil)
        #expect(landed.id == record.id)
        #expect(landed.attachments.count == attachments.count)
        return (landed, journal)
    }
    @Test func taggedLimitsAndMediaOnlyBeginRequestsMatchTheRealWireBuilder() async throws {
        let manifest = try String(contentsOf: PromptV3Samples.root.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        #expect(manifest.split(separator: "\n").count == 30)
        for line in manifest.split(separator: "\n") {
            let fields = line.split(separator: " ")
            #expect(AttachmentUploadPlan.digestHex(of: try Data(contentsOf: PromptV3Samples.root.appendingPathComponent(String(fields[1])))) == String(fields[0]))
        }
        for sample in ["01-begin-photo", "10-begin-photo-alone"] {
            let host = PromptV3Host(beginSample: sample)
            let p = try PromptV3Samples.params(sample)
            let result = try await ChatUpload(client: host).begin(session: "s", harness: "broca", name: #require(p["name"] as? String),
                mime: #require(p["mime"] as? String), size: #require(p["size"] as? Int), sha256: #require(p["sha256"] as? String), prompt: true)
            #expect(result["media_only"] as? Bool == (sample == "10-begin-photo-alone"))
            #expect(result["max_image_bytes"] as? Int == 5_242_880)
            #expect(result["max_image_dimension"] as? Int == 8000)
            try PromptV3Samples.expect(#require(await host.calls.last), sample: sample)
        }
    }

    @Test func theTaggedMediaOnlyReplySendsThePhotoAloneThroughTheOutboxAndExactWire() async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptV3Host(beginSample: "10-begin-photo-alone")
        let params = try PromptV3Samples.params("11-send-photo-alone")
        let record = SentMessage(id: try #require(params["clientMessageId"] as? String), text: "")
        let file = try PromptV3Samples.file("10-begin-photo-alone", bytes: PromptV3Samples.alone)
        let (landed, journal) = try await sent(host, root: root, record: record, attachments: [file])
        let calls = await host.calls
        let begin = try #require(calls.first { $0.method == "upload.begin" })
        let send = try #require(calls.first { $0.method == "session.enqueue_user_message" })
        try PromptV3Samples.expect(begin, sample: "10-begin-photo-alone")
        try PromptV3Samples.expect(send, sample: "11-send-photo-alone")
        #expect(calls.filter { $0.method == "upload.begin" }.count == 1)
        #expect(calls.filter { $0.method == "session.enqueue_user_message" }.count == 1)
        #expect(calls.filter { $0.method == "upload.place" }.isEmpty)
        #expect(landed.clientMessageID == record.id)
        let key = try ChatUpload(client: host, store: journal).key(file, session: "s", harness: "broca", messageID: record.id, index: 0)
        let entry = try #require(try await journal.entry(key, now: Date()))
        #expect(entry.mediaOnly == true && entry.attachmentID == "00000000000000000000000000000005" && entry.path == nil)
    }

    @Test func theTaggedMediaTooLargeRefusalPlacesAndResendsUnderANewIdInTheSameBubble() async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptV3Host(firstID: 4, refusal: "09-send-media_too_large")
        let params = try PromptV3Samples.params("09-send-media_too_large")
        let record = SentMessage(id: try #require(params["clientMessageId"] as? String), text: "This one is big")
        let file = MessageAttachment(mime: "image/jpeg", filename: "large.jpg", data: PromptV3Samples.large)
        let (landed, journal) = try await sent(host, root: root, record: record, attachments: [file])
        #expect(try (PromptV3Samples.object("09-send-media_too_large")["detail"] as? [String: Any])?["max_image_bytes"] as? Int == 5_242_880)
        let calls = await host.calls
        let sends = calls.filter { $0.method == "session.enqueue_user_message" }
        try #require(sends.count == 2)
        try PromptV3Samples.expect(sends[0], sample: "09-send-media_too_large")
        #expect(calls.filter { $0.method == "upload.begin" }.count == 1)
        let placements = calls.filter { $0.method == "upload.place" }
        try #require(placements.count == 1)
        let placedParams = try #require(JSONSerialization.jsonObject(with: placements[0].params) as? [String: Any])
        #expect(NSDictionary(dictionary: placedParams) == NSDictionary(dictionary: ["upload_id": "00000000000000000000000000000004"]))
        let resent = try #require(JSONSerialization.jsonObject(with: sends[1].params) as? [String: Any])
        let newID = try #require(resent["clientMessageId"] as? String)
        #expect(newID != record.id && landed.clientMessageID == newID)
        #expect(resent["text"] as? String == "This one is big\n\nUploaded file: /path/to/project/.cortexkit/uploads/2026-01-01/large.jpg")
        #expect(resent["parts"] == nil && sends[0].params != sends[1].params)
        let key = try ChatUpload(client: host, store: journal).key(file, session: "s", harness: "broca", messageID: record.id, index: 0)
        let entry = try #require(try await journal.entry(key, now: Date()))
        #expect(entry.placed == true && entry.path?.hasSuffix("/large.jpg") == true)
    }

    @Test func theTaggedMediaOnlyFalseReplyPlacesBeforeAnyCaptionlessSend() async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptV3Host()
        let record = SentMessage(text: "")
        let file = try PromptV3Samples.file("01-begin-photo", bytes: PromptV3Samples.screenshot)
        _ = try await sent(host, root: root, record: record, attachments: [file])
        let calls = await host.calls
        try PromptV3Samples.expect(#require(calls.first { $0.method == "upload.begin" }), sample: "01-begin-photo")
        let place = try #require(calls.firstIndex { $0.method == "upload.place" })
        let send = try #require(calls.firstIndex { $0.method == "session.enqueue_user_message" })
        #expect(place < send)
        #expect(calls.filter { $0.method == "session.enqueue_user_message" }.count == 1)
        let params = try #require(JSONSerialization.jsonObject(with: calls[send].params) as? [String: Any])
        #expect(params["parts"] == nil)
        #expect(params["clientMessageId"] as? String == record.id)
        #expect(params["text"] as? String == "Uploaded file: /path/to/project/.cortexkit/uploads/2026-01-01/screenshot.png")
    }

    @Test func unknownMediaOnlyTriesThePromptBeforePlacingAfterFilesNeedText() async throws {
        let directory = PromptV3Samples.filesNeedText
        let begin = "01-begin-media_only-unknown"
        let refusal = "02-send-no-text-refused"
        let host = PromptV3Host(beginReply: try PromptV3Samples.data(begin, in: directory),
                                firstSendReply: try PromptV3Samples.data(refusal, in: directory))
        let request = try PromptV3Samples.params(begin, in: directory)
        // The recordings omit transfer chunks. Use synthetic bytes of the recorded size.
        let file = MessageAttachment(mime: try #require(request["mime"] as? String),
            filename: try #require(request["name"] as? String), data: Data(repeating: 0x70, count: try #require(request["size"] as? Int)))
        try await expectFilesNeedTextFallback(host, file: file, sample: refusal, in: directory)
    }

    @Test func taggedFilesAloneRefusalPlacesTheSameUploadAndSendsItsPath() async throws {
        let sample = "refusal-files_need_text-files-alone"
        // The model's support can change after begin. Let the initial prompt
        // through so the tagged reply, not the begin flag, drives placement.
        let host = PromptV3Host(refusal: sample, mediaOnly: true)
        let file = try PromptV3Samples.file("01-begin-photo", bytes: PromptV3Samples.screenshot)
        try await expectFilesNeedTextFallback(host, file: file, sample: sample, in: PromptV3Samples.root)
    }

    private func expectFilesNeedTextFallback(_ host: PromptV3Host, file: MessageAttachment, sample: String, in directory: URL) async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let expected = try PromptV3Samples.params(sample, in: directory)
        let record = SentMessage(id: try #require(expected["clientMessageId"] as? String), text: "")
        let (landed, _) = try await sent(host, root: root, record: record, attachments: [file])
        let calls = await host.calls
        try #require(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish",
                                           "session.enqueue_user_message", "upload.place", "session.enqueue_user_message"])
        try PromptV3Samples.expect(calls[3], sample: sample, in: directory)
        let expectedParts = try #require(expected["parts"] as? [[String: String]])
        let uploadID = try #require(expectedParts.first?["attachment_id"])
        let placed = try #require(JSONSerialization.jsonObject(with: calls[4].params) as? NSDictionary)
        #expect(placed == NSDictionary(dictionary: ["upload_id": uploadID]))
        let resent = try #require(JSONSerialization.jsonObject(with: calls[5].params) as? [String: Any])
        let newID = try #require(resent["clientMessageId"] as? String)
        #expect(newID != record.id && landed.clientMessageID == newID)
        #expect(resent["parts"] == nil)
        #expect(resent["text"] as? String == "Uploaded file: /path/to/project/.cortexkit/uploads/2026-01-01/\(file.filename)")
    }

    @Test func heldFilesNeedTextBecomesNotDeliveredWithoutResendingOrPlacing() async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = PromptV3Samples.filesNeedText
        let held = "03-send-no-text-held"
        let request = try PromptV3Samples.params(held, in: directory)
        let part = try #require((request["parts"] as? [[String: String]])?.first)
        let record = SentMessage(id: try #require(request["clientMessageId"] as? String), text: "")
        let file = MessageAttachment(mime: try #require(part["mime"]), filename: try #require(part["filename"]),
                                     data: Data("Synthetic second photo".utf8))
        let host = PromptV3Host(firstID: 2, beginReply: try PromptV3Samples.data("01-begin-media_only-unknown", in: directory),
                                firstSendReply: try PromptV3Samples.data(held, in: directory))
        let (outbox, store, _, sender) = await enqueue(host, root: root, record: record, attachments: [file])
        defer { outbox.stop() }
        try #require(await WatchTestSupport.eventually { await store.messages(forSession: "s").first?.deliveredAt != nil })
        let accepted = try #require(await store.messages(forSession: "s").first)
        let details = try FedManagementClient.decodeReply(body: PromptV3Samples.data("04-details-unsent", in: directory), method: "session.details")
        let queued = TranscriptQueuedSends.decode(try #require(JSONSerialization.jsonObject(with: details) as? [String: Any]))
        #expect(queued.entries.first?.reason == "files_need_text")
        outbox.reconcileAcceptedPayloads(session: "s", held: queued, storedIDs: [])
        outbox.reconcileAccountWaits(session: "s", held: queued, records: [accepted], storedIDs: [],
                                     computer: host.computerID, sender: sender, store: store)
        #expect(queued.presentation(for: accepted, agentName: "Broca", storedIDs: [], retried: outbox.heldSendRetries)
            == HeldSendPresentation(text: "Didn't reach Broca", canSendAgain: true, isUnsent: true))
        #expect(outbox.canSendHeldAgain(accepted))
        #expect(!outbox.holds(recordID: record.id))
        outbox.retryAllNow()
        let calls = await host.calls
        try #require(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish", "session.enqueue_user_message"])
        try PromptV3Samples.expect(calls[3], sample: held, in: directory)
    }

    @Test func malformedPartRefusalKeepsTheMessageRefusedAndNeverPlaces() async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = PromptV3Samples.filesNeedText
        let sample = "05-send-malformed-control"
        let request = try PromptV3Samples.params(sample, in: directory)
        let record = SentMessage(id: try #require(request["clientMessageId"] as? String), text: try #require(request["text"] as? String))
        // Replay the refusal against the real sender, which always builds a complete part.
        let host = PromptV3Host(firstSendReply: try PromptV3Samples.data(sample, in: directory))
        let file = try PromptV3Samples.file("01-begin-photo", bytes: PromptV3Samples.screenshot)
        let (outbox, store, _, _) = await enqueue(host, root: root, record: record, attachments: [file])
        defer { outbox.stop() }
        try #require(await WatchTestSupport.eventually { outbox.visibleProblem(for: record.id)?.kind == .refused })
        #expect(outbox.visibleProblem(for: record.id)?.detail == "invalid_request")
        #expect(await store.messages(forSession: "s").first?.deliveredAt == nil)
        #expect(await host.calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish", "session.enqueue_user_message"])
    }

    @Test func aFittingPromptPhotoBeginsOnceAndUploadsTheOriginalBytes() async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptV3Host()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 80, height: 40)
        let bytes = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(origin: .zero, size: size))
        }
        let file = MessageAttachment(mime: "image/png", filename: "screenshot.png", data: bytes)
        let uploader = ChatUpload(client: host, store: ChatUploadStore(root: root))
        let entry = try await uploader.prepare(file, session: "s", harness: "broca", messageID: UUID().uuidString, index: 0, prompt: true)
        let methods = await host.calls.map(\.method)
        #expect(methods == ["upload.begin", "upload.chunk", "upload.finish"])
        #expect(await host.finishedBytes() == bytes)
        #expect(entry.mime == file.mime && entry.filename == file.filename)
    }

    @Test(arguments: PromptV3Host.ChunkReply.allCases)
    fileprivate func anUnconfirmedChunkReadsStatusBeforeAdvancing(_ reply: PromptV3Host.ChunkReply) async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptV3Host()
        await host.simulateChunkReply(reply)
        let bytes = Data([1, 2, 3, 4])
        let file = MessageAttachment(mime: "application/octet-stream", filename: "two.bin", data: bytes)
        let sample = try PromptV3Samples.object("01-begin-photo")
        let expiresAt = try #require((sample["result"] as? [String: Any])?["expires_at"] as? Double)
        let beforeExpiry = Date(timeIntervalSince1970: expiresAt / 1_000 - 60)
        let uploader = ChatUpload(client: host, store: ChatUploadStore(root: root), now: { beforeExpiry })
        let messageID = UUID().uuidString
        if reply == .offsetGap {
            await #expect(throws: ChatUploadRefusal(code: "offset_gap")) {
                _ = try await uploader.prepare(file, session: "s", harness: "broca", messageID: messageID, index: 0, prompt: false)
            }
            #expect(await host.calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.chunk", "upload.status"])
            _ = try await uploader.prepare(file, session: "s", harness: "broca", messageID: messageID, index: 0, prompt: false)
            let calls = await host.calls
            #expect(calls.suffix(3).map(\.method) == ["upload.status", "upload.chunk", "upload.finish"])
            let offsets = try calls.filter { $0.method == "upload.chunk" }.map { call in
                try #require((JSONSerialization.jsonObject(with: call.params) as? [String: Any])?["offset"] as? Int)
            }
            #expect(offsets == [0, 2, 2])
        } else {
            _ = try await uploader.prepare(file, session: "s", harness: "broca", messageID: messageID, index: 0, prompt: false)
            #expect(await host.calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.status", "upload.finish"])
        }
        #expect(await host.finishedBytes() == bytes)
    }

    @Test(arguments: [true, false])
    func actualUploadedJpegsUseTheTaggedLimitsOrTheLegacyDefaults(_ reportsLimits: Bool) async throws {
        let root = try PromptV3Samples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptV3Host(legacy: !reportsLimits)
        let file = MessageAttachment(mime: "image/png", filename: "noise.png", data: try Self.noisyPhoto())
        #expect(file.data.count < 32 * 1_024 * 1_024)
        let uploader = ChatUpload(client: host, store: ChatUploadStore(root: root))
        let entry = try await uploader.prepare(file, session: "s", harness: "broca", messageID: UUID().uuidString, index: 0, prompt: true)
        let uploaded = await host.finishedBytes()
        let image = try #require(UIImage(data: uploaded)?.cgImage)
        #expect(entry.mime == "image/jpeg" && entry.filename == "noise.jpg")
        if reportsLimits {
            // This noisy raster needs more than the default byte budget. Both
            // its retained edge and byte count distinguish the reported limits.
            #expect(image.width == 3500 && image.height == 2500)
            #expect(uploaded.count > 3_750_000 && uploaded.count < 5_242_880)
        } else {
            #expect(max(image.width, image.height) == 2048)
            #expect(uploaded.count < 3_750_000)
        }
        let calls = await host.calls
        #expect(calls.map(\.method).filter { $0 == "upload.begin" || $0 == "upload.abort" } == ["upload.begin", "upload.abort", "upload.begin"])
        let encodedBegin = try #require(calls.last { $0.method == "upload.begin" })
        let params = try #require(JSONSerialization.jsonObject(with: encodedBegin.params) as? [String: Any])
        #expect(params["mime"] as? String == "image/jpeg" && params["name"] as? String == "noise.jpg")
        #expect(params["size"] as? Int == uploaded.count)
    }
}

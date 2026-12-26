import Foundation
import ImageIO
import SubcFed
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso

private enum PromptSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-uploads-prompt-v1")
    static func data(_ name: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(name + ".json")) }
    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }
    static func params(_ name: String) throws -> [String: Any] { try #require(object(name + ".request")["params"] as? [String: Any]) }
    static func sendable(_ value: Any) throws -> any Sendable {
        if let fields = value as? [String: Any] { return try fields.mapValues(sendable) }
        if let values = value as? [Any] { return try values.map(sendable) }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number }
        throw CocoaError(.coderInvalidValue)
    }
    static func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    static func assertWire(_ data: Data, sample: String, id: String? = nil, text: String? = nil) throws {
        var expected = try params(sample)
        // Upload and enqueue samples omit the target harness. The phone must
        // address that harness, never substitute its ambient ck-app identity.
        if ["upload.begin", "session.enqueue_user_message"].contains(try object(sample + ".request")["method"] as? String ?? "") {
            expected["harness"] = "broca"
        }
        if try object(sample + ".request")["method"] as? String == "session.enqueue_user_message" {
            // The upload recordings predate the phone's explicit steer mode.
            expected["mode"] = "steer"
            expected["sessionId"] = "ambient"
            expected["callerDirectory"] = "/ambient"
        }
        if let id { expected["clientMessageId"] = id }
        if let text { expected["text"] = text }
        let actual = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(NSDictionary(dictionary: actual) == NSDictionary(dictionary: expected))
    }
}

private actor PromptHost: ManagementClient {
    nonisolated let computerID: String? = "prompt-host"
    struct Call: Sendable { let method: String; let params: Data }
    var calls: [Call] = []
    var uploads: [String: (size: Int, prompt: Bool, name: String)] = [:]
    var committed: [String: Int] = [:]
    var refusal: String?
    var placeRefusal: String?
    var receipts: Set<String> = []
    var support: Bool
    var mediaOnly: Bool
    var enqueueCount = 0
    var disconnected = false
    init(refusal: String? = nil, support: Bool = true, mediaOnly: Bool = false, initialUploads: Int = 0, placeRefusal: String? = nil) {
        self.refusal = refusal; self.support = support; self.mediaOnly = mediaOnly
        self.placeRefusal = placeRefusal
        for index in 0..<initialUploads { uploads["prior-\(index)"] = (0, false, "prior") }
    }
    func disconnectOnce() { disconnected = true }
    func expireUploads() { uploads.removeAll(); committed.removeAll() }
    func uploadPayloadLimit() async throws -> Int { 1_048_576 }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await uploadCall(method: method, params: params, payload: nil, dispatchAllowed: nil)
    }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        let wire = try FedManagementClient.wireParams(params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method)
        calls.append(.init(method: method, params: try wire.jsonData()))
        let id = params["upload_id"] as? String ?? ""
        var result: [String: Any] = [:]
        switch method {
        case "upload.begin":
            let id = String(format: "%032d", uploads.count + 1)
            let prompt = support && params["prompt"] as? Bool == true && !(params["mime"] as? String ?? "").hasPrefix("video/")
            uploads[id] = (params["size"] as? Int ?? 0, prompt, params["name"] as? String ?? "photo.jpg")
            committed[id] = 0
            result = ["upload_id": id, "expires_at": Date().addingTimeInterval(86400).timeIntervalSince1970 * 1000, "chunk_bytes": 1_048_576]
            if support { result["destination"] = prompt ? "prompt" : "folder"; result["media_only"] = mediaOnly }
        case "upload.status": result = ["committed": committed[id] ?? 0]
        case "upload.chunk": committed[id] = max(committed[id] ?? 0, (params["offset"] as? Int ?? 0) + (payload?.count ?? 0))
        case "upload.finish":
            let upload = try #require(uploads[id])
            result = ["size": upload.size]
            if upload.prompt { result["attachment_id"] = id }
            else { result["path"] = "/path/to/project/.cortexkit/uploads/2026-01-01/" + upload.name }
        case "upload.place":
            if let placeRefusal {
                self.placeRefusal = nil
                return try FedManagementClient.decodeReply(body: PromptSamples.data("refusal-" + placeRefusal), method: method)
            }
            let upload = try #require(uploads[id])
            result = ["path": "/path/to/project/.cortexkit/uploads/2026-01-01/" + upload.name, "size": upload.size]
        case "upload.abort": result = ["aborted": true]
        case "session.enqueue_user_message":
            enqueueCount += 1
            let messageID = params["clientMessageId"] as? String ?? ""
            if receipts.contains(messageID) { return try PromptSamples.data("05-send-repeat") }
            if disconnected { disconnected = false; throw FedFailure.disconnected }
            if params["parts"] != nil, (params["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !mediaOnly {
                return try FedManagementClient.decodeReply(body: PromptSamples.data("refusal-invalid_request-files-alone"), method: method)
            }
            if let refusal {
                self.refusal = nil
                if ["media_unsupported", "upload_expired", "upload_not_finished"].contains(refusal) {
                    let name = refusal == "media_unsupported" ? "06-send-media_unsupported" : "refusal-" + refusal
                    return try FedManagementClient.decodeReply(body: PromptSamples.data(name), method: method)
                }
                return try JSONSerialization.data(withJSONObject: ["code": refusal, "message": "arbitrary words, never inspected"])
            }
            receipts.insert(messageID)
            result = ["ok": true, "duplicate": false]
        default: Issue.record("Unexpected call: \(method)")
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
}

private struct PromptSender: AlfonChatSender {
    let send: PromptUploadSend
    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        try await send.send(session: "s", harness: "broca", text: text, attachments: attachments, messageID: clientMessageID)
    }
}

@Suite(.serialized) @MainActor
struct PromptUploadTests {
    @Test func textUploadAndAgentShareSendsCarryThePinnedSteerMode() async throws {
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-send-modes-v1/01-steer.request.json")
        let request = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sample)) as? [String: Any])
        let method = try #require(request["method"] as? String)
        let recorded = try #require(request["params"] as? [String: Any])
        let session = try #require(recorded["session"] as? String)
        let text = try #require(recorded["text"] as? String)
        let id = try #require(recorded["clientMessageId"] as? String)
        #expect(recorded["mode"] as? String == "steer")
        var expected = recorded
        expected["harness"] = "broca"
        expected["sessionId"] = "ambient"
        expected["callerDirectory"] = "/ambient"

        let textHost = PromptHost()
        #expect(try await occipitalTestSender(textHost).enqueueUserMessage(
            session: session, text: text, clientMessageID: id, harness: "broca") == .delivered)
        let textCall = try #require(await textHost.calls.first)
        #expect(textCall.method == method)
        let textParams = try #require(JSONSerialization.jsonObject(with: textCall.params) as? NSDictionary)
        #expect(textParams == NSDictionary(dictionary: expected))

        let root = try PromptSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let uploadHost = PromptHost()
        let upload = PromptUploadSend(client: uploadHost, store: ChatUploadStore(root: root),
            photoStore: SentPhotoStore(directory: root.appendingPathComponent("Photos")),
            sentStore: SentMessageStore(directory: root.appendingPathComponent("Sent")))
        #expect(try await upload.send(session: session, harness: "broca", text: text,
            attachments: [.init(mime: "image/jpeg", filename: "photo.jpg", data: Data([1]))],
            messageID: id) == .delivered)
        let uploadCall = try #require(await uploadHost.calls.first { $0.method == method })
        let uploadParams = try #require(JSONSerialization.jsonObject(with: uploadCall.params) as? NSDictionary)
        var uploadExpected = expected
        // The steer recording is text-only; a photo adds its uploaded file part.
        uploadExpected["parts"] = [["type": "file", "attachment_id": "00000000000000000000000000000001",
                                    "mime": "image/jpeg", "filename": "photo.jpg"]]
        #expect(uploadParams == NSDictionary(dictionary: uploadExpected))

        let share = ShareInboxItem(id: id, createdAt: Date(),
            target: .agent(agentId: "a1", session: session, harness: "broca", computer: "prompt-host"),
            text: text, state: .notSent, route: .init(module: "occipital", harness: "broca"))
        let body = try ShareCall.body(for: share, caller: .init(
            harness: "ck-app", sessionId: "ambient", callerDirectory: "/ambient"))
        let shareRequest = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(shareRequest["method"] as? String == method)
        let shareParams = try #require(shareRequest["params"] as? NSDictionary)
        #expect(shareParams == NSDictionary(dictionary: expected))
    }

    private func eventually(_ predicate: @MainActor () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
    @Test func everyRequestUsesTheRealWireParamsAndPinnedFields() async throws {
        let host = PromptHost()
        let root = try PromptSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let uploader = ChatUpload(client: host, store: ChatUploadStore(root: root))
        for sample in ["01-begin-photo", "03-begin-video"] {
            let p = try PromptSamples.params(sample)
            _ = try await uploader.begin(session: "s", harness: "broca", name: #require(p["name"] as? String),
                mime: #require(p["mime"] as? String), size: #require(p["size"] as? Int), sha256: #require(p["sha256"] as? String), prompt: true)
            try PromptSamples.assertWire(#require(await host.calls.last).params, sample: sample)
        }
        _ = try await uploader.request(.uploadFinish, params: ["upload_id": "00000000000000000000000000000001"])
        try PromptSamples.assertWire(#require(await host.calls.last).params, sample: "02-finish-photo")
        for sample in ["04-send", "05-send-repeat", "06-send-media_unsupported", "07-place", "08-resend-with-path",
                       "refusal-invalid_request-files-alone", "refusal-upload_sent", "refusal-upload_not_finished", "refusal-upload_expired"] {
            let object = try PromptSamples.object(sample + ".request")
            let method = try #require(object["method"] as? String)
            var params = try PromptSamples.params(sample)
            if method == "session.enqueue_user_message" { params["mode"] = "steer" }
            if method == "session.enqueue_user_message" { params["harness"] = "broca" }
            // Assert enqueue's ambient session and directory too, rather than
            // hiding extra keys in a projection of the transport conversion.
            let wire = try FedManagementClient.wireParams(try params.mapValues(PromptSamples.sendable),
                harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method)
            try PromptSamples.assertWire(wire.jsonData(), sample: sample)
        }
    }

    @Test(arguments: ["media_unsupported", "media_too_large", "upload_sent", "upload_not_finished", "upload_not_for_prompt", "upload_not_yours", "upload_gone", "upload_expired"])
    func definiteRefusalsRecoverAutomaticallyWithoutRepeatingTheRefusedCall(_ code: String) async throws {
        let root = try PromptSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptHost(refusal: code, initialUploads: 2)
        let journal = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let photos = SentPhotoStore(directory: root.appendingPathComponent("Photos"))
        let sender = PromptSender(send: .init(client: host, store: journal, photoStore: photos, sentStore: sent))
        let outbox = MessageOutbox(uploadStore: journal)
        defer { outbox.stop() }
        let record = SentMessage(id: try #require(PromptSamples.params("06-send-media_unsupported")["clientMessageId"] as? String), text: "And this one?")
        await sent.append(record, forSession: "s")
        outbox.enqueue(record: record, session: "s", computer: host.computerID,
                       attachments: [.init(mime: "image/jpeg", filename: "photo.jpg", data: Data(repeating: 1, count: 15))],
                       sender: sender, store: sent, route: .occipital)
        #expect(await eventually { await sent.messages(forSession: "s").first?.deliveredAt != nil })
        let calls = await host.calls
        let enqueues = try calls.filter { $0.method == "session.enqueue_user_message" }.map {
            try #require(JSONSerialization.jsonObject(with: $0.params) as? [String: Any])
        }
        try #require(enqueues.count == 2)
        #expect(enqueues[0]["clientMessageId"] as? String == record.id)
        let landedID = try #require(enqueues[1]["clientMessageId"] as? String)
        #expect(landedID != record.id)
        #expect(NSDictionary(dictionary: enqueues[0]) != NSDictionary(dictionary: enqueues[1]))
        if code == "media_unsupported" || code == "media_too_large" {
            try PromptSamples.assertWire(calls.first { $0.method == "session.enqueue_user_message" }!.params, sample: "06-send-media_unsupported")
            try PromptSamples.assertWire(calls.first { $0.method == "upload.place" }!.params, sample: "07-place")
            #expect(calls.filter { $0.method == "upload.place" }.count == 1)
            #expect(calls.filter { $0.method == "upload.begin" }.count == 1)
            let text = "And this one?\n\nUploaded file: /path/to/project/.cortexkit/uploads/2026-01-01/photo.jpg"
            #expect(enqueues[1]["text"] as? String == text)
            // The producer's sample uses one newline. Phone path sends retain
            // their established blank line between prose and uploaded paths.
            #expect(try PromptSamples.params("08-resend-with-path")["text"] as? String == text.replacingOccurrences(of: "\n\n", with: "\n"))
            try PromptSamples.assertWire(calls.last!.params, sample: "08-resend-with-path", id: landedID, text: text)
        } else {
            #expect(calls.filter { $0.method == "upload.begin" }.count == 2)
            #expect(calls.filter { $0.method == "upload.place" }.isEmpty)
            #expect((enqueues[1]["parts"] != nil) == (code == "upload_expired"))
        }
        let records = await sent.messages(forSession: "s")
        #expect(records.count == 1 && records.first?.id == record.id && records.first?.clientMessageID == landedID)
        #expect(outbox.visibleProblem(for: record.id) == nil)
    }
}

extension PromptUploadTests {
    @Test func aPlaceRefusedUploadSentUsesAFreshFolderUploadWithoutRepeatingPlace() async throws {
        let root = try PromptSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptHost(refusal: "media_unsupported", placeRefusal: "upload_sent")
        let sender = PromptUploadSend(client: host, store: ChatUploadStore(root: root))
        #expect(try await sender.send(session: "s", harness: "broca", text: "Look", attachments: [
            .init(mime: "image/jpeg", filename: "photo.jpg", data: Data([1]))], messageID: UUID().uuidString) == .delivered)
        let calls = await host.calls
        #expect(calls.filter { $0.method == "upload.place" }.count == 1)
        #expect(calls.filter { $0.method == "upload.begin" }.count == 2)
        let enqueues = calls.filter { $0.method == "session.enqueue_user_message" }
        #expect(enqueues.count == 2 && enqueues[0].params != enqueues[1].params)
    }

    @Test(arguments: [false, true]) func uncertainPromptSendRetriesOnlyWithRepeatEvidenceAndTheSameId(_ supportsRepeats: Bool) async throws {
        let root = try PromptSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptHost()
        let evidence = MessageDedupeEvidenceTests.fresh()
        if supportsRepeats { await evidence.note(receiptShowsRepeats: true, session: "s", computer: host.computerID, route: .occipital) }
        let journal = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let sent = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let sender = PromptSender(send: .init(client: host, store: journal, sentStore: sent, dedupeEvidence: evidence))
        let sleeper = HeldSleep()
        let outbox = MessageOutbox(uploadStore: journal, dedupeEvidence: evidence, retryInterval: .seconds(60), sleep: { await sleeper.sleep($0) })
        defer { outbox.stop() }
        let record = SentMessage(text: "Look")
        await sent.append(record, forSession: "s")
        await host.disconnectOnce()
        outbox.enqueue(record: record, session: "s", computer: host.computerID,
            attachments: [.init(mime: "image/jpeg", filename: "photo.jpg", data: Data([1]))], sender: sender, store: sent, route: .occipital)
        if supportsRepeats {
            #expect(await eventually { await sleeper.waiting(for: .seconds(60)) == 1 })
            #expect(outbox.routeNeeds.first?.waiting == true)
        } else {
            #expect(await eventually { outbox.visibleProblem(for: record.id)?.kind == .uncertain })
        }
        outbox.retryAllNow()
        if supportsRepeats { #expect(await eventually { await sent.messages(forSession: "s").first?.deliveredAt != nil }) }
        let enqueues = await host.calls.filter { $0.method == "session.enqueue_user_message" }
        #expect(enqueues.count == (supportsRepeats ? 2 : 1))
        #expect(enqueues.allSatisfy { $0.params == enqueues[0].params })
    }

    @Test func promptSendAndRepeatMatchSamplesAndRelaunchNeverUploadsFinishedFiles() async throws {
        let root = try PromptSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptHost()
        let file = MessageAttachment(mime: "image/png", filename: "screenshot.png", data: Data(repeating: 1, count: 46))
        let id = try #require(PromptSamples.params("04-send")["clientMessageId"] as? String)
        let store = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let uploader = ChatUpload(client: host, store: store)
        let finished = try await uploader.prepare(file, session: "s", harness: "broca", messageID: id, index: 0, prompt: true)
        #expect(finished.destination == "prompt" && finished.attachmentID == "00000000000000000000000000000001")
        let firstCount = await host.calls.count
        let relaunched = PromptUploadSend(client: host, store: ChatUploadStore(root: root.appendingPathComponent("Uploads")),
            photoStore: SentPhotoStore(directory: root.appendingPathComponent("Photos")), sentStore: SentMessageStore(directory: root.appendingPathComponent("Sent")))
        #expect(try await relaunched.send(session: "s", harness: "broca", text: "What's wrong in this screenshot?", attachments: [file], messageID: id) == .delivered)
        await host.expireUploads()
        #expect(try await relaunched.send(session: "s", harness: "broca", text: "What's wrong in this screenshot?", attachments: [file], messageID: id) == .delivered)
        let calls = await host.calls
        #expect(calls.count == firstCount + 2)
        try PromptSamples.assertWire(calls[calls.count - 2].params, sample: "04-send")
        try PromptSamples.assertWire(calls.last!.params, sample: "05-send-repeat")
        #expect(calls[calls.count - 2].params == calls.last!.params)
    }

    @Test(arguments: [false, true]) func emptyTextPhotoPlacesUnlessMediaOnlyIsOffered(_ mediaOnly: Bool) async throws {
        let root = try PromptSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptHost(mediaOnly: mediaOnly)
        let sender = PromptUploadSend(client: host, store: ChatUploadStore(root: root))
        #expect(try await sender.send(session: "s", harness: "broca", text: "", attachments: [
            .init(mime: "image/jpeg", filename: "photo.jpg", data: Data([1]))], messageID: UUID().uuidString) == .delivered)
        let calls = await host.calls
        #expect(calls.filter { $0.method == "upload.place" }.count == (mediaOnly ? 0 : 1))
        let params = try #require(JSONSerialization.jsonObject(with: calls.last!.params) as? [String: Any])
        #expect((params["parts"] != nil) == mediaOnly)
        #expect(params["text"] as? String == (mediaOnly ? "" : "Uploaded file: /path/to/project/.cortexkit/uploads/2026-01-01/photo.jpg"))
        #expect(calls.filter { $0.method == "session.enqueue_user_message" }.count == 1)
    }

    @Test func noDestinationPreservesTheExactFolderTextAndOlderEntriesDecodeFolderOnly() async throws {
        let root = try PromptSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = PromptHost(support: false)
        let sender = PromptUploadSend(client: host, store: ChatUploadStore(root: root))
        let file = MessageAttachment(mime: "image/png", filename: "photo.png", data: Data([1, 2, 3]))
        #expect(try await sender.send(session: "s", harness: "broca", text: "Look", attachments: [file], messageID: UUID().uuidString) == .delivered)
        let calls = await host.calls
        let params = try #require(JSONSerialization.jsonObject(with: calls.last!.params) as? [String: Any])
        #expect(params["text"] as? String == "Look\n\nUploaded file: /path/to/project/.cortexkit/uploads/2026-01-01/photo.png")
        #expect(params["parts"] == nil)
        #expect(calls.filter { $0.method == "upload.begin" }.count == 1)
        let disk = OutboxPersistence(directory: root.appendingPathComponent("Outbox"))
        let old = OutboxPersistence.Stored(recordID: "old", session: "s", text: "", createdAt: Date(), attachments: [
            .init(filename: "photo.png", mime: "image/png")], phase: .pending, problem: nil, mayHaveArrived: false)
        await disk.save(old, attachments: [file])
        let restored = try #require(await disk.loadAll().first?.attachments?.first)
        #expect(!restored.requestsPrompt)
        _ = try await sender.send(session: "s", harness: "broca", text: "old", attachments: [restored], messageID: "old")
        let begin = try #require(await host.calls.last { $0.method == "upload.begin" })
        let oldParams = try #require(JSONSerialization.jsonObject(with: begin.params) as? [String: Any])
        #expect(oldParams["prompt"] == nil)
    }

    @Test func promptImageEncoderReusesOnlyFittingUprightLocationFreeJPEGsAndPNGs() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 160, height: 80)
        let raster = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemOrange.setFill(); context.fill(CGRect(x: 13, y: 7, width: 91, height: 41))
        }
        let image = try #require(raster.cgImage)

        func imageData(_ type: UTType, properties: [CFString: Any] = [:]) throws -> Data {
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            try #require(CGImageDestinationFinalize(destination))
            return data as Data
        }

        func properties(of bytes: Data, type: UTType) throws -> [CFString: Any] {
            let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
            #expect(CGImageSourceGetType(source) as String? == type.identifier)
            return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }

        func expectReencoded(_ input: Data, maxBytes: Int = 1_000_000, maxDimension: Int = 160,
                             dimensions: CGSize? = nil) throws {
            let output = try PromptImageEncoder.encode(input, maxBytes: maxBytes, maxDimension: maxDimension)
            #expect(output != input)
            #expect(output.count <= maxBytes)
            let info = try properties(of: output, type: .jpeg)
            let width = try #require(info[kCGImagePropertyPixelWidth] as? Int)
            let height = try #require(info[kCGImagePropertyPixelHeight] as? Int)
            #expect(max(width, height) <= maxDimension)
            #expect(info[kCGImagePropertyOrientation] == nil || info[kCGImagePropertyOrientation] as? Int == 1)
            #expect(info[kCGImagePropertyGPSDictionary] == nil)
            if let dimensions { #expect(CGSize(width: width, height: height) == dimensions) }
        }

        let jpeg = try imageData(.jpeg, properties: [kCGImagePropertyOrientation: 1, kCGImageDestinationLossyCompressionQuality: 0.4])
        let png = try imageData(.png)
        for input in [jpeg, png] {
            #expect(try PromptImageEncoder.encode(input, maxBytes: input.count, maxDimension: 160) == input)
        }

        try expectReencoded(jpeg, maxDimension: 80, dimensions: CGSize(width: 80, height: 40))
        try expectReencoded(jpeg, maxBytes: jpeg.count - 1)

        let rotated = try imageData(.jpeg, properties: [kCGImagePropertyOrientation: 6])
        #expect(try properties(of: rotated, type: .jpeg)[kCGImagePropertyOrientation] as? Int == 6)
        try expectReencoded(rotated, dimensions: CGSize(width: 80, height: 160))

        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 34.5, kCGImagePropertyGPSLongitudeRef: "E",
        ]
        let located = try imageData(.jpeg, properties: [kCGImagePropertyGPSDictionary: gps])
        #expect(try properties(of: located, type: .jpeg)[kCGImagePropertyGPSDictionary] != nil)
        try expectReencoded(located)

        let heic = try imageData(.heic)
        _ = try properties(of: heic, type: .heic)
        try expectReencoded(heic)
    }

    @Test func promptPhotosRespectDefaultAndNegotiatedLimitsWithoutChangingFolderBytes() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2800, height: 2400)).image { context in
            UIColor.systemOrange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2800, height: 2400))
        }
        let attachment = MessageAttachment(mime: "image/png", filename: "large.png", data: try #require(image.pngData()))
        for (bytes, edge) in [(3_750_000, 2048), (24_000, 320)] {
            let encoded = try PromptPhotoEncoding.encode(attachment, maxBytes: bytes, maxDimension: edge)
            #expect(encoded.mime == "image/jpeg" && encoded.filename == "large.jpg")
            #expect(encoded.data.count < bytes)
            let decoded = try #require(UIImage(data: encoded.data)?.cgImage)
            #expect(max(decoded.width, decoded.height) <= edge)
        }
    }
}

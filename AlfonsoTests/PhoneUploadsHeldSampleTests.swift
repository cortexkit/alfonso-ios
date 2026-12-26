import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct PhoneUploadsHeldSampleTests {
    @Test func beginWithoutHeldFactsKeepsPromptAndUsesTheModelsImageLimits() async throws {
        let photoBegin = try HeldUploadSamples.fixture("01-begin-nothing-held")
        let notesBegin = try HeldUploadSamples.fixture("07-begin-notes-nothing-held")
        let root = HeldUploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let beforeExpiry = Date(timeIntervalSince1970: 1_767_225_600)

        let photoHost = HeldUploadHost([photoBegin, try HeldUploadSamples.fixture("02-finish")])
        let photoStub = MessageAttachment(mime: "image/png", filename: "screenshot.png", data: Data(repeating: 0x61, count: 41))
        let finished = try await ChatUpload(client: photoHost, store: .init(root: root), now: { beforeExpiry })
            .prepare(photoStub, session: "s", harness: "broca", messageID: "recorded-finish", index: 0, prompt: true)
        #expect(finished.placementChecksFolder == true)
        #expect(finished.attachmentID == "00000000000000000000000000000001")
        #expect(finished.expiresAt == Date(timeIntervalSince1970: 1_767_312_000))

        let notesHost = HeldUploadHost([notesBegin])
        let notes = MessageAttachment(mime: "text/plain", filename: "notes.txt", data: Data("Synthetic notes".utf8))
        let notesEntry = try await ChatUpload(client: notesHost, store: .init(root: root), now: { beforeExpiry })
            .prepare(notes, session: "s", harness: "broca", messageID: "notes", index: 0, prompt: true)
        #expect(notesEntry.destination == "prompt" && notesEntry.mediaOnly == nil && notesEntry.path == nil)
        #expect(notesEntry.attachmentID == "00000000000000000000000000000003")

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 80), format: format).pngData { context in
            var noise: UInt32 = 0x12345678
            for y in stride(from: 0, to: 80, by: 2) {
                for x in stride(from: 0, to: 160, by: 2) {
                    noise = noise &* 1_664_525 &+ 1_013_904_223
                    UIColor(red: CGFloat(noise >> 24) / 255, green: CGFloat((noise >> 16) & 255) / 255,
                            blue: CGFloat((noise >> 8) & 255) / 255, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 2, height: 2))
                }
            }
        }
        try #require(photo.count > 4_000)
        // Isolate each bound: the dimension case fits its byte budget unmodified,
        // and the byte case already fits its dimension bound.
        for byBytes in [false, true] {
            let budget = byBytes ? photo.count / 2 : 100_000
            let edge = byBytes ? 160 : 96
            let host = HeldUploadHost([photoBegin, .init(method: "upload.abort", body: Data(#"{"aborted":true}"#.utf8)), photoBegin])
            await ChatAttachmentLimitsStore.shared.set(.init(maxImages: 1, maxFiles: 1, imageBytes: budget, imageLongEdgePx: edge),
                computer: host.computerID, session: "s", harness: "broca")
            let attachment = MessageAttachment(mime: "image/png", filename: "photo.png", data: photo)
            let entry = try await ChatUpload(client: host, store: .init(root: root), now: { beforeExpiry })
                .prepare(attachment, session: "s", harness: "broca", messageID: "photo", index: 0, prompt: true)
            #expect(entry.destination == "prompt" && entry.mediaOnly == nil && entry.path == nil)
            #expect(entry.attachmentID == "00000000000000000000000000000001")
            let uploaded = try #require(await host.uploaded[entry.id])
            let image = try #require(UIImage(data: uploaded)?.cgImage)
            #expect(uploaded.count <= budget)
            #expect(max(image.width, image.height) <= edge)
        }
    }

    @Test func acceptedHeldReceiptAndDetailsPresentSending() throws {
        let reply = try HeldUploadSamples.result("04-send-held")
        #expect(EnqueueMessageOutcome(reply: reply) == .delivered)
        let id = try #require(reply["clientMessageId"] as? String)
        let queued = TranscriptQueuedSends.decode(try HeldUploadSamples.result("05-details-held"))
        let receipt = try #require(queued.entries.first)
        #expect(receipt.clientMessageId == id && receipt.state == "queued")
        #expect(receipt.held?.sinceMs == 1_767_225_600_000 && receipt.held?.untilMs == 1_767_226_200_000)
        #expect(queued.presentation(for: id, agentName: "Broca", storedIDs: [], retried: []) == .sending)
    }

    @Test func repeatedReceiptIsDeliveredAndConfirmsDedupeForTheConversation() async throws {
        let replay = try HeldUploadSamples.fixture("06-send-repeat")
        let request = try HeldUploadSamples.params("06-send-repeat")
        let host = HeldUploadHost([replay])
        let evidence = MessageDedupeEvidenceTests.fresh()
        let session = try #require(request["session"] as? String)
        #expect(!(await evidence.confirms(session: session, computer: host.computerID)))
        let outcome = try await occipitalTestSender(host).enqueueUserMessage(
            session: session, text: #require(request["text"] as? String),
            clientMessageID: #require(request["clientMessageId"] as? String), dedupeEvidence: evidence,
            harness: #require(request["harness"] as? String))
        #expect(outcome == .delivered)
        #expect(await evidence.confirms(session: session, computer: host.computerID))
    }

    @Test func unsentMediaOffersSendAgainButAQueuedReceiptWithoutAHoldShowsNothing() throws {
        let queued = TranscriptQueuedSends.decode(try HeldUploadSamples.result("09-details-unsent"))
        let original = try HeldUploadSamples.params("08-send-mixed-held")
        let id = try #require(original["clientMessageId"] as? String)
        let unsent = try #require(queued.entries.first { $0.clientMessageId == id })
        #expect(unsent.state == "unsent" && unsent.reason == "media_unsupported")
        let presentation = queued.presentation(for: id, agentName: "Broca", storedIDs: [], retried: [])
        #expect(presentation == HeldSendPresentation(text: "Didn't reach Broca", canSendAgain: true, isUnsent: true))

        let otherID = try #require(try HeldUploadSamples.result("04-send-held")["clientMessageId"] as? String)
        let other = try #require(queued.entries.first { $0.clientMessageId == otherID })
        #expect(other.state == "queued" && other.held == nil)
        #expect(queued.presentation(for: otherID, agentName: "Broca", storedIDs: [], retried: []) == nil)
    }

    @Test func sendAgainCarriesBothFilesUnderANewIDAndPlacesThemOnlyAfterARefusal() async throws {
        let originalSample = "08-send-mixed-held"
        let original = try HeldUploadSamples.params(originalSample)
        let id = try #require(original["clientMessageId"] as? String)
        let text = try #require(original["text"] as? String)
        let session = try #require(original["session"] as? String)
        let harness = try #require(original["harness"] as? String)
        let originalParts = try #require(original["parts"] as? [[String: String]])
        try #require(originalParts.count == 2)
        // The recordings omit transfer chunks. Use distinct synthetic bytes with
        // lengths that match the placement replies.
        let files = try zip(originalParts, [Data(repeating: 0x6E, count: 23), Data(repeating: 0x70, count: 15)]).map { part, bytes in
            try MessageAttachment(mime: #require(part["mime"]), filename: #require(part["filename"]), data: bytes)
        }
        var firstUploadIDs: [String: String] = [:]
        for part in originalParts {
            let filename = try #require(part["filename"])
            let uploadID = try #require(part["attachment_id"])
            firstUploadIDs[filename] = uploadID
        }
        let placementSamples = ["10-place-notes", "11-place-photo"]
        let replay = [originalSample, "13-send-refused-at-once"] + placementSamples + ["12-send-paths"]
        let host = HeldUploadHost(try replay.map(HeldUploadSamples.fixture), firstUploadIDs: firstUploadIDs)
        let root = HeldUploadSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let store = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let evidence = MessageDedupeEvidenceTests.fresh()
        let sender = HeldUploadSender(upload: .init(client: host, store: journal,
            photoStore: .init(directory: root.appendingPathComponent("Photos")), sentStore: store, dedupeEvidence: evidence),
            session: session, harness: harness)
        let outbox = MessageOutbox(uploadStore: journal, dedupeEvidence: evidence)
        defer { outbox.stop() }
        var record = SentMessage(id: id, text: text)
        record.attachments = files.map { SentAttachment($0) }
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: host.computerID,
            attachments: files, sender: sender, store: store, route: .occipital)
        try #require(await WatchTestSupport.eventually { await store.messages(forSession: session).first?.deliveredAt != nil })

        let queued = TranscriptQueuedSends.decode(try HeldUploadSamples.result("09-details-unsent"))
        outbox.reconcileAcceptedPayloads(session: session, held: queued, storedIDs: [])
        let accepted = try #require(await store.messages(forSession: session).first)
        outbox.reconcileAccountWaits(session: session, held: queued, records: [accepted], storedIDs: [],
            computer: host.computerID, sender: sender, store: store)
        #expect(queued.presentation(for: accepted, agentName: "Broca", storedIDs: [], retried: [])?.canSendAgain == true)
        #expect(!outbox.holds(recordID: id))
        outbox.retryAllNow()
        let beforeRetry = await host.admissions
        try #require(beforeRetry.count == 1, "An unsent held receipt must not trigger an automatic enqueue or placement")
        try HeldUploadSamples.expect(beforeRetry[0], matches: originalSample)

        let records = try #require(await outbox.sendHeldAgain(record: accepted, session: session, computer: host.computerID,
            sender: sender, store: store))
        let replacementID = try #require(records.first { $0.id == id }?.resentAsMessageID)
        #expect(replacementID != id)
        try #require(await WatchTestSupport.eventually {
            await store.messages(forSession: session).contains { $0.id == replacementID && $0.deliveredAt != nil }
        })
        let calls = await host.admissions
        try #require(calls.map(\.method) == ["session.enqueue_user_message", "session.enqueue_user_message",
                                           "upload.place", "upload.place", "session.enqueue_user_message"])

        let retry = try HeldUploadSamples.object(calls[1].params)
        #expect(retry["clientMessageId"] as? String == replacementID)
        let retryParts = try #require(retry["parts"] as? [[String: String]])
        try #require(retryParts.count == files.count)
        let retryUploadIDs = try retryParts.map { try #require($0["attachment_id"]) }
        try HeldUploadSamples.expect(calls[1], matches: originalSample, messageID: replacementID, attachmentIDs: retryUploadIDs)
        let uploaded = await host.uploaded
        for index in files.indices {
            #expect(uploaded[retryUploadIDs[index]] == files[index].data)
            try HeldUploadSamples.expect(calls[index + 2], matches: placementSamples[index], uploadID: retryUploadIDs[index])
        }

        let byPath = try HeldUploadSamples.object(calls[4].params)
        let pathMessageID = try #require(byPath["clientMessageId"] as? String)
        #expect(pathMessageID != id && pathMessageID != replacementID)
        try HeldUploadSamples.expect(calls[4], matches: "12-send-paths", messageID: pathMessageID)
        let landed = try #require(await store.messages(forSession: session).first { $0.id == replacementID })
        #expect(landed.clientMessageID == pathMessageID)
    }
}

private enum HeldUploadSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-uploads-held-v2")

    static func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("held-upload-\(UUID())")
    }

    static func params(_ name: String) throws -> [String: Any] {
        try #require(try request(name)["params"] as? [String: Any])
    }

    static func fixture(_ name: String) throws -> HeldUploadHost.Reply {
        let method = try #require(try request(name)["method"] as? String)
        return .init(method: method, body: try Data(contentsOf: root.appendingPathComponent(name + ".json")))
    }

    static func result(_ name: String) throws -> [String: Any] {
        let reply = try fixture(name)
        return try object(FedManagementClient.decodeReply(body: reply.body, method: reply.method))
    }

    static func object(_ body: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    static func expect(_ call: HeldUploadHost.Call, matches sample: String, messageID: String? = nil,
                       attachmentIDs: [String]? = nil, uploadID: String? = nil) throws {
        #expect(call.method == (try request(sample)["method"] as? String))
        var expected = try params(sample)
        // The sample requests omit the phone's explicit steer mode.
        if call.method == "session.enqueue_user_message" { expected["mode"] = "steer" }
        if let messageID { expected["clientMessageId"] = messageID }
        if let attachmentIDs {
            var parts = try #require(expected["parts"] as? [[String: String]])
            try #require(parts.count == attachmentIDs.count)
            for index in parts.indices { parts[index]["attachment_id"] = attachmentIDs[index] }
            expected["parts"] = parts
        }
        if let uploadID { expected["upload_id"] = uploadID }
        let actual = try object(call.params)
        #expect(NSDictionary(dictionary: actual) == NSDictionary(dictionary: expected), "Request for \(sample)")
    }

    private static func request(_ name: String) throws -> [String: Any] {
        try object(Data(contentsOf: root.appendingPathComponent(name + ".request.json")))
    }
}

private struct HeldUploadSender: AlfonChatSender {
    let upload: PromptUploadSend
    let session: String
    let harness: String

    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }

    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        try await upload.send(session: session, harness: harness, text: text, attachments: attachments, messageID: clientMessageID)
    }
}

private actor HeldUploadHost: ManagementClient {
    struct Reply: Sendable { let method: String; let body: Data }
    struct Call: Sendable { let method: String; let params: Data }

    nonisolated let computerID: String? = "held-upload-\(UUID())"
    private var replies: [Reply]
    private var firstUploadIDs: [String: String]
    private let simulatesBegin: Bool
    private(set) var admissions: [Call] = []
    private(set) var uploaded: [String: Data] = [:]

    init(_ replies: [Reply], firstUploadIDs: [String: String] = [:]) {
        self.replies = replies
        self.firstUploadIDs = firstUploadIDs
        simulatesBegin = !firstUploadIDs.isEmpty
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await uploadCall(method: method, params: params, payload: nil, dispatchAllowed: nil)
    }

    func uploadPayloadLimit() async throws -> Int { 1_048_576 }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        switch method {
        case "upload.begin" where simulatesBegin:
            let filename = try #require(params["name"] as? String)
            let id = firstUploadIDs.removeValue(forKey: filename) ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            return try JSONSerialization.data(withJSONObject: ["destination": "prompt", "upload_id": id,
                "expires_at": Date().addingTimeInterval(3_600).timeIntervalSince1970 * 1000, "chunk_bytes": 1_048_576])
        case "upload.chunk":
            let id = try #require(params["upload_id"] as? String)
            let bytes = try #require(payload)
            var data = uploaded[id] ?? Data()
            try #require(params["offset"] as? Int == data.count)
            data.append(bytes)
            uploaded[id] = data
            return try JSONSerialization.data(withJSONObject: ["committed": data.count])
        case "upload.finish" where replies.first?.method != method:
            let id = try #require(params["upload_id"] as? String)
            let bytes = try #require(uploaded[id])
            return try JSONSerialization.data(withJSONObject: ["attachment_id": id, "size": bytes.count])
        case "session.enqueue_user_message", "upload.place":
            admissions.append(.init(method: method, params: try JSONSerialization.data(withJSONObject: params)))
        default: break
        }
        let reply = try #require(replies.first, "Unexpected request: \(method)")
        try #require(method == reply.method, "Unexpected request; expected \(reply.method), got \(method)")
        replies.removeFirst()
        // Let ChatUpload unwrap upload replies without camelizing their protocol fields.
        if ModuleRoutedClient.uploadOperations.contains(method) { return reply.body }
        return try FedManagementClient.decodeReply(body: reply.body, method: method)
    }
}

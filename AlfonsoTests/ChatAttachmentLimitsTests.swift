import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
import SubcFed
@testable import Alfonso

@Suite(.serialized) @MainActor
struct ChatAttachmentLimitsTests {
    private func attachment(_ mime: String) -> MessageAttachment {
        MessageAttachment(mime: mime, filename: "sample", data: Data([1]))
    }

    @Test func independentAllowances() {
        let limits = ChatAttachmentLimits(maxImages: 600, maxFiles: 4)
        let images = (0..<600).map { _ in attachment("image/jpeg") }
        let files = (0..<4).map { _ in attachment("application/pdf") }
        #expect(limits.capacity(for: "image/png", staged: images) == 0)
        #expect(limits.capacity(for: "application/pdf", staged: images) == 4)
        #expect(limits.capacity(for: "image/jpeg", staged: files) == 600)
        #expect(limits.capacity(for: "application/pdf", staged: files) == 0)
        #expect(limits.fullMessage(for: "image/jpeg") == "This message already has 600 photos.")
        #expect(limits.fullMessage(for: "application/pdf") == "This message already has 4 files.")
    }

    @Test func fallbackKeepsIndependentAllowances() {
        let images = (0..<4).map { _ in attachment("image/jpeg") }
        let files = (0..<4).map { _ in attachment("text/plain") }
        #expect(ChatAttachmentLimits.fallback.capacity(for: "image/jpeg", staged: []) == 4)
        #expect(ChatAttachmentLimits.fallback.capacity(for: "text/plain", staged: []) == 4)
        #expect(ChatAttachmentLimits.fallback.capacity(for: "text/plain", staged: images) == 4)
        #expect(ChatAttachmentLimits.fallback.capacity(for: "image/jpeg", staged: files) == 4)
    }
}

private enum AttachmentSamples {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-attachments-v2")
    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(name + ".json"))
    }
    static func body(_ name: String, method: String = "session.details") throws -> Data {
        try FedManagementClient.decodeReply(body: data(name), method: method)
    }
    static func params(_ name: String) throws -> [String: Any] {
        let request = try #require(JSONSerialization.jsonObject(with: data(name + ".request")) as? [String: Any])
        return try #require(request["params"] as? [String: Any])
    }
    static func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private actor AttachmentLimitsHost: ManagementClient {
    nonisolated let computerID: String? = UUID().uuidString
    var details: Data
    var detailReads = 0
    var sends = 0
    var enqueueParams: Data?
    var enqueueReply: Data
    private var uploads: [String: Data] = [:]
    private var nextUpload = 0
    private(set) var finishedImage: Data?

    init(details: Data, enqueueReply: Data) {
        self.details = details
        self.enqueueReply = enqueueReply
    }
    func setDetails(_ data: Data) { details = data }
    func setEnqueueReply(_ data: Data) { enqueueReply = data }
    func uploadPayloadLimit() async throws -> Int { 1_048_576 }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "session.details":
            detailReads += 1
            return try FedManagementClient.decodeReply(body: details, method: method)
        case "session.enqueue_user_message":
            sends += 1
            enqueueParams = try FedManagementClient.wireParams(
                params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method).jsonData()
            return try FedManagementClient.decodeReply(body: enqueueReply, method: method)
        default: throw CancellationError()
        }
    }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        let id = params["upload_id"] as? String ?? ""
        let result: [String: Any]
        switch method {
        case "upload.begin":
            nextUpload += 1
            let next = String(format: "%032d", nextUpload)
            uploads[next] = Data()
            result = ["upload_id": next, "destination": "prompt", "media_only": true,
                      "expires_at": Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000,
                      "chunk_bytes": 1_048_576, "max_image_bytes": 5_242_880, "max_image_dimension": 8000]
        case "upload.abort": uploads[id] = nil; result = ["aborted": true]
        case "upload.status": result = ["committed": uploads[id]?.count ?? 0]
        case "upload.chunk":
            let offset = try #require(params["offset"] as? Int)
            #expect(offset == uploads[id]?.count)
            uploads[id, default: Data()].append(try #require(payload))
            result = ["committed": uploads[id]?.count ?? 0]
        case "upload.finish":
            finishedImage = uploads[id]
            result = ["attachment_id": id, "size": uploads[id]?.count ?? 0]
        default: throw CancellationError()
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
}

private enum FileBudgetSamples {
    static let root = AttachmentSamples.root.deletingLastPathComponent().appendingPathComponent("phone-attachments-v3")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(name + ".json"))
    }

    static func document(_ name: String, bytes: UInt64, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name + ".pdf")
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: bytes)
        return url
    }
}

private struct AttachmentLimitsSender: AlfonChatSender {
    let host: AttachmentLimitsHost
    func resolvedSender() async -> ResolvedChatSender? { .init(route: .occipital, sender: self) }
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        let data = try await host.call(method: "session.enqueue_user_message", params: [
            "session": "s", "text": text, "clientMessageId": clientMessageID])
        return EnqueueMessageOutcome(reply: try JSONSerialization.jsonObject(with: data))
    }
}

extension ChatAttachmentLimitsTests {
    private func wait(_ predicate: () async -> Bool) async throws {
        for _ in 0..<300 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Attachment state did not settle")
    }

    @Test func detailsSamplesAndRequestBytes() throws {
        for (name, images, edge) in [("01-details", 600, 3000), ("03-details-without-catalog-limits", 4, 8000)] {
            let details = try JSONDecoder().decode(SessionStop.Details.self, from: AttachmentSamples.body(name))
            #expect(details.attachments?.maxImages == images)
            #expect(details.attachments?.maxFiles == 4)
            #expect(details.attachments?.imageBytes == 5_242_880)
            #expect(details.attachments?.imageLongEdgePx == edge)
            let caller = SessionStop.detailsParams(session: "s", harness: "broca")
            let recordedRequest = try #require(JSONSerialization.jsonObject(
                with: AttachmentSamples.data(name + ".request")) as? [String: Any])
            #expect(recordedRequest["method"] as? String == FedOperation.sessionDetails.rawValue)
            let callerObject = try #require(JSONSerialization.jsonObject(
                with: FedJSONObject.snapshot(caller).jsonData()) as? [String: Any])
            let sample = try AttachmentSamples.params(name)
            // The chat's details request also asks for the session's command
            // subject (`UserCommandSubject`) and its message tool (`messageTool`,
            // which decides whether the Simple view is offered); every recorded
            // member is kept.
            var withChatOptions = sample
            withChatOptions["commandSubject"] = true
            withChatOptions["messageTool"] = true
            #expect(NSDictionary(dictionary: callerObject) == NSDictionary(dictionary: withChatOptions))

            // The chat names the target. The phone's local session and folder
            // must not be added when the request goes on the wire.
            let wire = try FedManagementClient.wireParams(
                caller, harness: "ck-app", sessionID: "ambient",
                callerDirectory: "/ambient", method: FedOperation.sessionDetails.rawValue)
            let wireObject = try #require(JSONSerialization.jsonObject(with: wire.jsonData()) as? NSDictionary)
            #expect(wireObject == NSDictionary(dictionary: withChatOptions))
        }
        let old = try JSONDecoder().decode(SessionStop.Details.self, from: Data("{}".utf8))
        #expect(old.attachments == nil)
    }

    @Test func twelvePhotoSendTraversesProductionUploadAdmissionAndReceiptDecoder() async throws {
        let root = try AttachmentSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = AttachmentLimitsHost(details: try AttachmentSamples.data("01-details"),
                                        enqueueReply: try AttachmentSamples.data("02-send-twelve-photos"))
        let params = try AttachmentSamples.params("02-send-twelve-photos")
        let id = try #require(params["clientMessageId"] as? String)
        let store = ChatUploadStore(root: root.appendingPathComponent("Uploads"))
        let uploader = ChatUpload(client: host, store: store)
        let parts = try #require(params["parts"] as? [[String: Any]])
        var attachments: [MessageAttachment] = []
        for (index, part) in parts.enumerated() {
            let attachment = MessageAttachment(mime: try #require(part["mime"] as? String),
                filename: try #require(part["filename"] as? String), data: Data([UInt8(index)]))
            attachments.append(attachment)
            let key = try uploader.key(attachment, session: "s", harness: "broca", messageID: id, index: index)
            var entry = ChatUploadStore.Entry(id: "finished-\(index)", expiresAt: Date().addingTimeInterval(3600))
            entry.destination = "prompt"
            entry.attachmentID = try #require(part["attachment_id"] as? String)
            try await store.save(entry, key: key)
        }
        let sender = PromptUploadSend(client: host, store: store,
            photoStore: SentPhotoStore(directory: root.appendingPathComponent("Photos")),
            sentStore: SentMessageStore(directory: root.appendingPathComponent("Sent")))
        #expect(try await sender.send(session: "s", harness: "broca", text: "All twelve from the walk",
                                     attachments: attachments, messageID: id) == .delivered)
        var expected = params
        // The attachment recording predates the phone's explicit steer mode.
        expected["mode"] = "steer"
        expected["sessionId"] = "ambient"
        expected["callerDirectory"] = "/ambient"
        let actual = try #require(await host.enqueueParams)
        #expect(try JSONSerialization.jsonObject(with: actual) as? NSDictionary == NSDictionary(dictionary: expected))
        #expect(await host.sends == 1)
    }
}

extension ChatAttachmentLimitsTests {
    @Test(arguments: ["refusal-too_many_files-images", "refusal-too_many_files-files"])
    func refusalSamplesRetainStructuredCountsAndPlainCopy(_ name: String) throws {
        do {
            _ = try AttachmentSamples.body(name, method: "session.enqueue_user_message")
            Issue.record("The refused sample was accepted")
        } catch {
            #expect(error.managementCode == "too_many_files")
            #expect(SendFailureDisposition(error) == .notEnqueued)
            let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), route: .occipital)
            #expect(problem.kind == .refused)
            let noun = name.hasSuffix("images") ? "photos" : "files"
            #expect(problem.explanation == "Too many \(noun) for this model: it takes up to 4 in one message.")
            #expect(error.attachmentCountRefusal?.files == (noun == "files" ? 5 : 0))
        }
        let raw = try #require(JSONSerialization.jsonObject(with: AttachmentSamples.data(name)) as? [String: Any])
        let detail = try JSONDecoder().decode(FedJSONValue.self, from: JSONSerialization.data(withJSONObject: try #require(raw["detail"])))
        let fed = FedFailure.moduleError(code: "too_many_files", message: "Different prose", detail: detail)
        #expect(SendProblem.forError(fed, phoneIsOnline: true, at: Date()).kind == .refused)
        #expect(fed.attachmentCountRefusal != nil)
    }

    @Test func refusalHoldsEveryPhotoNeverRetriesAndRefreshesTheComposerDetails() async throws {
        let root = try AttachmentSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = "attachment-refusal-\(UUID().uuidString)"
        let host = AttachmentLimitsHost(details: try AttachmentSamples.data("01-details"),
            enqueueReply: try AttachmentSamples.data("refusal-too_many_files-images"))
        let sender = AttachmentLimitsSender(host: host)
        let sleep = HeldSleep()
        let outbox = MessageOutbox(sleep: { await sleep.sleep($0) })
        defer { outbox.stop() }
        let store = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let screen = AlfonChatViewController(agentLabel: "A", session: session, sender: sender, client: host,
            harness: "broca", levelWiring: .fixture(), store: store, outbox: outbox, isForeground: { false }, sessionRoute: .occipital)
        screen.loadViewIfNeeded()
        try await wait { screen.composerAttachmentLimits.maxImages == 600 }
        #expect(await host.detailReads == 1)
        await host.setDetails(try AttachmentSamples.data("03-details-without-catalog-limits"))
        let photos = (0..<5).map { _ in attachment("image/jpeg") }
        let record = SentMessage(text: "Keep these photos")
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: host.computerID, attachments: photos,
                       sender: sender, store: store, route: .occipital)
        try await wait { outbox.standing(for: record.id)?.problem?.kind == .refused
            && screen.composerAttachmentLimits.maxImages == 4 }
        #expect(await host.detailReads == 2)
        #expect(await host.sends == 1)
        #expect(outbox.holds(recordID: record.id))
        #expect(outbox.standing(for: record.id)?.problem?.explanation
            == "Too many photos for this model: it takes up to 4 in one message.")
        await host.setEnqueueReply(try AttachmentSamples.data("02-send-twelve-photos"))
        outbox.retryAllNow()
        outbox.networkPathChanged(satisfied: true)
        let following = SentMessage(text: "A later message")
        await store.append(following, forSession: session)
        outbox.enqueue(record: following, session: session, computer: host.computerID, attachments: [],
                       sender: sender, store: store, route: .occipital)
        try await wait { !outbox.holds(recordID: following.id) }
        #expect(await host.sends == 2)
        let restored = try #require(await outbox.takeForEditing(recordID: record.id))
        #expect(restored.text == "Keep these photos")
        #expect(restored.attachments == photos)
    }

    @Test func promptEncoderUsesDetailsBoundsRatherThanOnlyTheUploadRunnerBounds() async throws {
        let root = try AttachmentSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = AttachmentLimitsHost(details: Data("{\"result\":{\"attachments\":{\"maxImages\":600,\"maxFiles\":4,\"imageBytes\":24000,\"imageLongEdgePx\":320}}}".utf8),
                                        enqueueReply: try AttachmentSamples.data("02-send-twelve-photos"))
        let details = SessionStop(client: host, route: .occipital, session: "encoder", harness: "broca")
        details.open()
        defer { details.cancel() }
        try await wait { details.attachmentLimits.imageLongEdgePx == 320 }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2800, height: 2400)).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2800, height: 2400))
        }
        let file = MessageAttachment(mime: "image/png", filename: "photo.png", data: try #require(image.pngData()))
        let uploader = ChatUpload(client: host, store: ChatUploadStore(root: root.appendingPathComponent("Uploads")))
        _ = try await uploader.prepare(file, session: "encoder", harness: "broca", messageID: "image", index: 0, prompt: true)
        let bytes = try #require(await host.finishedImage)
        #expect(bytes.count < 24_000)
        let decoded = try #require(UIImage(data: bytes)?.cgImage)
        #expect(max(decoded.width, decoded.height) == 320)
        await host.setDetails(Data("{\"result\":{\"attachments\":{\"maxImages\":600,\"maxFiles\":4,\"imageBytes\":1000,\"imageLongEdgePx\":320}}}".utf8))
        details.refreshDetails()
        try await wait { details.attachmentLimits.imageBytes == 1000 }
        _ = try await uploader.prepare(file, session: "encoder", harness: "broca", messageID: "smaller-image", index: 0, prompt: true)
        #expect(try #require(await host.finishedImage).count < 1000)
    }

    @Test func photoGridUsesTheModelAllowanceInSelectionAndFullCopy() {
        var selection = PhotoGridSelection(capacity: 600, maximumPhotos: 600)
        for index in 0..<600 { #expect(selection.toggle("\(index)") == .selected(index + 1)) }
        #expect(selection.toggle("one more") == .refused)
        #expect(selection.refusalText == "A message can carry up to 600 photos.")
        #expect(PhotoGridSelection(capacity: 0, maximumPhotos: 600).refusalText == "This message already has 600 photos.")
        #expect(PhotoGridSelection(capacity: 1, maximumPhotos: 600).refusalText == "There is room for 1 more photo.")
    }

    @Test func composerStagesTwelvePhotosAndKeepsFileCapacityIndependent() async throws {
        let root = try AttachmentSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = "attachment-composer-\(UUID().uuidString)"
        let host = AttachmentLimitsHost(details: try AttachmentSamples.data("01-details"),
                                        enqueueReply: try AttachmentSamples.data("02-send-twelve-photos"))
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let screen = AlfonChatViewController(agentLabel: "A", session: session, sender: AttachmentLimitsSender(host: host),
            client: host, harness: "broca", levelWiring: .fixture(), outbox: outbox,
            photoPreparation: { data, name, _ in MessageAttachment(mime: "image/jpeg", filename: name, data: data) },
            isForeground: { false }, sessionRoute: .occipital)
        screen.loadViewIfNeeded()
        try await wait { screen.composerAttachmentLimits.maxImages == 600 }
        for index in 0..<12 { #expect(screen.stagePickedPhotoData(Data([1]), filename: "photo-\(index).jpg") == nil) }
        try await wait { ChatCompositionCache.shared.composition(for: session, on: host.computerID).attachments.count == 12 }
        let pdf = root.appendingPathComponent("document.pdf")
        try Data([1, 2, 3]).write(to: pdf)
        screen.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes: [.item]), didPickDocumentsAt: [pdf])
        try await wait { ChatCompositionCache.shared.composition(for: session, on: host.computerID).attachments.count == 13 }
        let staged = ChatCompositionCache.shared.composition(for: session, on: host.computerID).attachments
        #expect(staged.filter { $0.mime.hasPrefix("image/") }.count == 12)
        #expect(staged.filter { !$0.mime.hasPrefix("image/") }.count == 1)
        screen.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes: [.item]),
                              didPickDocumentsAt: [pdf, pdf, pdf, pdf])
        try await wait { ChatCompositionCache.shared.composition(for: session, on: host.computerID).attachments.count == 16 }
        #expect(ChatCompositionCache.shared.composition(for: session, on: host.computerID).attachments.filter { !$0.mime.hasPrefix("image/") }.count == 4)
        #expect(screen.stagePickedPhotoData(Data([1]), filename: "another-photo.jpg") == nil)
        try await wait { ChatCompositionCache.shared.composition(for: session, on: host.computerID).attachments.count == 17 }
    }
}

extension ChatAttachmentLimitsTests {
    @Test func olderReadersFallBackToFourOfEach() async throws {
        let host = AttachmentLimitsHost(details: Data("{\"result\":{}}".utf8),
                                        enqueueReply: try AttachmentSamples.data("02-send-twelve-photos"))
        let sender = AttachmentLimitsSender(host: host)
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        #expect(await host.detailReads == 0)
        let routed = AlfonChatViewController(agentLabel: "A", session: UUID().uuidString, sender: sender,
            client: host, harness: "broca", levelWiring: .fixture(), outbox: outbox, isForeground: { false }, sessionRoute: .occipital)
        #expect(routed.composerAttachmentLimits == .fallback)
        routed.loadViewIfNeeded()
        try await wait { await host.detailReads == 1 }
        #expect(routed.composerAttachmentLimits == .fallback)
        let images = (0..<4).map { _ in attachment("image/png") }
        let pdf = attachment("application/pdf")
        #expect(AttachmentPolicy.refusal(for: pdf, capability: .projectUploads, staged: images, limits: .fallback) == nil)
    }
}

extension ChatAttachmentLimitsTests {
    @Test func fileBudgetSamplesDecodeKnownAndUnknownLimitsAndAcceptedSends() throws {
        for (detailsName, limit, sendName) in [
            ("01-details-with-budget", 50_000_000 as Int?, "02-send-within-budget"),
            ("03-details-without-budget", nil, "04-send-without-budget"),
        ] {
            let body = try FedManagementClient.decodeReply(body: FileBudgetSamples.data(detailsName), method: "session.details")
            let details = try JSONDecoder().decode(SessionStop.Details.self, from: body)
            let limits = try #require(details.attachments)
            #expect(limits.maxFiles == 4)
            #expect(limits.filesBytes == limit)
            let reply = try FedManagementClient.decodeReply(
                body: FileBudgetSamples.data(sendName), method: "session.enqueue_user_message")
            #expect(EnqueueMessageOutcome(reply: try JSONSerialization.jsonObject(with: reply)) == .delivered)
        }
    }

    @Test func composerChecksFileCountThenCombinedBytesWithoutCountingPhotos() async throws {
        let root = try AttachmentSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = "file-budget-\(UUID().uuidString)"
        let host = AttachmentLimitsHost(details: try FileBudgetSamples.data("01-details-with-budget"),
                                        enqueueReply: try FileBudgetSamples.data("02-send-within-budget"))
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let screen = AlfonChatViewController(agentLabel: "A", session: session, sender: AttachmentLimitsSender(host: host),
            client: host, harness: "broca", levelWiring: .fixture(), outbox: outbox,
            photoPreparation: { data, name, _ in MessageAttachment(mime: "image/jpeg", filename: name, data: data) },
            isForeground: { false }, sessionRoute: .occipital)
        screen.loadViewIfNeeded()
        try await wait { screen.composerAttachmentLimits.filesBytes == 50_000_000 }

        let choices = HeadModelChoicesStore(client: host)
        let agent = UUID().uuidString
        choices.remember(RunnerHeadDetails(
            runnerHeadModel: RunnerHeadModel(provider: "openai", model: "gpt-6.2-sol", variant: "medium", serviceTier: nil),
            runnerModule: nil, runnerHarness: nil, pendingPlanChanges: nil, pendingPlanChangesSince: nil), agent: agent)
        screen.creaturePanelModel = CreaturePanelModel(client: host, agentID: agent, harness: "broca", session: session,
            runner: { nil }, modelNames: nil, choicesStore: choices)

        #expect(screen.stagePickedPhotoData(Data([1, 2, 3, 4]), filename: "photo.jpg") == nil)
        try await wait { screen.stagedAttachments.first?.preparedAttachment != nil }
        let first = try FileBudgetSamples.document("first", bytes: 24_999_999, in: root)
        let second = try FileBudgetSamples.document("second", bytes: 24_999_998, in: root)
        let refused = try FileBudgetSamples.document("refused", bytes: 13_000_003, in: root)
        await screen.stageFiles([first, second, refused])
        #expect(screen.stagedAttachments.map(\.filename) == ["photo.jpg", "first.pdf", "second.pdf"])
        let size = ByteCountFormatter.string(fromByteCount: 63_000_000, countStyle: .file)
        #expect(screen.sendError == "These files are more than GPT-6.2 Sol can take in one message (\(size) together). Send them in separate messages.")

        let third = try FileBudgetSamples.document("third", bytes: 1, in: root)
        let fourth = try FileBudgetSamples.document("fourth", bytes: 2, in: root)
        await screen.stageFiles([third, fourth, refused])
        #expect(screen.stagedAttachments.map(\.filename) == ["photo.jpg", "first.pdf", "second.pdf", "third.pdf", "fourth.pdf"])
        #expect(screen.sendError == "This message already has 4 files.")

        screen.removeStagedAttachment(id: try #require(screen.stagedAttachments.last?.id))
        await host.setDetails(try FileBudgetSamples.data("03-details-without-budget"))
        screen.sessionStop.refreshDetails()
        try await wait { screen.composerAttachmentLimits.filesBytes == nil }
        await screen.stageFiles([refused])
        #expect(screen.stagedAttachments.map(\.filename) == ["photo.jpg", "first.pdf", "second.pdf", "third.pdf", "refused.pdf"])
    }

    @Test(arguments: [true, false])
    func fileBudgetRefusalHoldsTheMessageWithOrWithoutADisplayedModel(_ hasModelName: Bool) async throws {
        let root = try AttachmentSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = "file-budget-refusal-\(UUID().uuidString)"
        let host = AttachmentLimitsHost(details: try FileBudgetSamples.data("01-details-with-budget"),
                                        enqueueReply: try FileBudgetSamples.data("refusal-files_too_large"))
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let store = SentMessageStore(directory: root.appendingPathComponent("Sent"))
        let record = SentMessage(text: "Keep these files")
        let attachments = [attachment("application/pdf"), attachment("application/pdf"), attachment("image/jpeg")]
        await store.append(record, forSession: session)
        outbox.enqueue(record: record, session: session, computer: host.computerID, attachments: attachments,
                       sender: AttachmentLimitsSender(host: host), store: store, route: .occipital,
                       modelName: hasModelName ? "GPT-6.2 Sol" : nil)
        try await wait { outbox.standing(for: record.id)?.problem?.kind == .refused }
        let problem = try #require(outbox.standing(for: record.id)?.problem)
        let model = hasModelName ? "GPT-6.2 Sol" : "this model"
        let size = ByteCountFormatter.string(fromByteCount: 50_000_002, countStyle: .file)
        #expect(problem.title == "Files too large")
        #expect(problem.explanation == "These files are more than \(model) can take in one message (\(size) together). Send them in separate messages.")
        #expect(problem.detail == "files_too_large")
        #expect(await host.sends == 1)
        #expect(outbox.holds(recordID: record.id))
        let restored = try #require(await outbox.takeForEditing(recordID: record.id))
        #expect(restored.text == "Keep these files")
        #expect(restored.attachments == attachments)
    }

    @Test func fileBudgetRefusalFormatsTheAttemptedTotalNotTheLimit() {
        let error = FedFailure.moduleError(code: "files_too_large", message: "Don't show these words", detail: .object([
            "filesBytes": .integer(50_000_000), "bytes": .integer(63_000_000),
        ]))
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date())
        let size = ByteCountFormatter.string(fromByteCount: 63_000_000, countStyle: .file)
        #expect(problem.explanation == "These files are more than this model can take in one message (\(size) together). Send them in separate messages.")
        #expect(problem.detail == "files_too_large")
    }
}

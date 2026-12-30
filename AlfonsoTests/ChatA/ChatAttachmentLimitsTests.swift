import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
import SubcFed
@testable import Alfonso
@testable import AlfonsoTestSupport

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
    static let root = TestFolders.fixtures
        .appendingPathComponent("phone-attachments-v2")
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

private actor AttachmentLimitsHost: ModuleRoutingClient, SendingComputer {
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
    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        AsyncStream { notices in notices.yield(()); notices.finish() }
    }
    func sendingSession() async -> SendingSession? { .init(serial: 1, pieceBytes: 1_048_576) }
    func reach() async {}
    func isOperationAvailable(_ method: String, module: String) async -> Bool { module == "occipital" }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        #expect(module == "occipital")
        return try await call(method: method, params: params)
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        throw CancellationError()
    }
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
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        #expect(module == "occipital")
        guard dispatchAllowed?() != false else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        let id = params["upload_id"] as? String ?? ""
        let result: [String: Any]
        switch method {
        case "upload.begin":
            nextUpload += 1
            let next = String(format: "%032x", nextUpload)
            uploads[next] = Data()
            result = ["upload_id": next, "destination": "prompt", "media_only": true,
                      "expires_at": TurnedClock.begin + 3_600_000,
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
            result = ["attachment_id": id, "size": uploads[id]?.count ?? 0, "expires_at": TurnedClock.begin + 3_600_000]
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

    @Test func twelvePhotosGoThroughTheSharedOutboxInTheRecordedOrder() async throws {
        let host = AttachmentLimitsHost(details: try AttachmentSamples.data("01-details"),
                                        enqueueReply: try AttachmentSamples.data("02-send-twelve-photos"))
        let rig = SendingRig()
        rig.computers.follow([host])
        let computer = try #require(host.computerID)
        let address = SendingRig.Rules.Address(computer: computer, harness: "broca", session: "s")
        var expected = try AttachmentSamples.params("02-send-twelve-photos")
        let id = try #require(expected["clientMessageId"] as? String)
        let parts = try #require(expected["parts"] as? [[String: Any]])
        let photos = try parts.enumerated().map { index, part in
            MessageAttachment(mime: "image/jpeg", filename: try #require(part["filename"] as? String), data: Data([UInt8(index)]))
        }
        let files = await MessageAttachment.toStore(photos)
        let rawDetails = try await host.call(method: "session.details", params: SessionStop.detailsParams(session: "s", harness: "broca"))
        let details = try JSONDecoder().decode(SessionStop.Details.self, from: rawDetails)
        let limits = try #require(details.attachments)
        await rig.driver.start()
        rig.driver.tell(.takes(chat: address, limits: .init(limits)))
        let letter = SendingRig.Rules.Letter(id: id, to: .chat(chat: address, mode: .steer), text: "All twelve from the walk",
            files: files.map(\.rules), written: TurnedClock.begin)
        #expect(await rig.driver.send(letter, from: .init(files: files.map(\.new))) == .done(id: id))
        try #require(await rig.eventually { if case .taken? = rig.driver.message(id)?.state { true } else { false } })
        let seen = try #require(await host.enqueueParams)
        expected["mode"] = "steer"
        expected["sessionId"] = "ambient"
        expected["callerDirectory"] = "/ambient"
        #expect(try JSONSerialization.jsonObject(with: seen) as? NSDictionary == NSDictionary(dictionary: expected))
        #expect(await host.sends == 1)
    }

    /// The model was changed at the computer, so the open chat still offers what the one before took.
    @Test func aRefusalForItsPhotosReadsWhatTheComputerTakesNow() async throws {
        let host = AttachmentLimitsHost(details: try AttachmentSamples.data("01-details"),
                                        enqueueReply: try AttachmentSamples.data("refusal-too_many_files-images"))
        let rig = SendingRig()
        rig.computers.follow([host])
        let session = "attachment-refusal-\(UUID().uuidString)", computer = try #require(host.computerID)
        let screen = AlfonChatViewController(agentLabel: "A", session: session, client: host, harness: "broca", levelWiring: .fixture(),
            store: .scratch(), outbox: rig.driver, isForeground: { false }, sessionRoute: .occipital)
        screen.loadViewIfNeeded()
        try await wait { screen.composerAttachmentLimits.maxImages == 600 }
        await host.setDetails(try AttachmentSamples.data("03-details-without-catalog-limits"))
        let files = await MessageAttachment.toStore((0..<5).map {
            MessageAttachment(mime: "image/jpeg", filename: "walk-\($0).jpg", data: Data([UInt8($0)]))
        })
        let id = OutboxDriver.newID(), chat = SendingRig.Rules.Address(computer: computer, harness: "broca", session: session)

        #expect(await rig.driver.send(.init(id: id, to: .chat(chat: chat, mode: .steer), text: "All five from the walk", files: files.map(\.rules),
                                            written: TurnedClock.begin), from: .init(files: files.map(\.new))) == .done(id: id))

        try await wait { screen.composerAttachmentLimits.maxImages == 4 }
        #expect(await host.detailReads == 2)
        #expect(await host.sends == 1)
        let message = try #require(rig.driver.message(id))
        #expect(message.hasStopped && message.files.count == 5)
    }
}

extension ChatAttachmentLimitsTests {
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
        let outbox = OutboxDriver.scratch()
        let compositions = ChatCompositionCache()
        let screen = AlfonChatViewController(agentLabel: "A", session: session,
            client: host, harness: "broca", levelWiring: .fixture(), store: .scratch(), outbox: outbox, compositions: compositions,
            photoPreparation: { data, name, _ in MessageAttachment(mime: "image/jpeg", filename: name, data: data) },
            isForeground: { false }, sessionRoute: .occipital)
        screen.loadViewIfNeeded()
        try await wait { screen.composerAttachmentLimits.maxImages == 600 }
        for index in 0..<12 { #expect(screen.stagePickedPhotoData(Data([1]), filename: "photo-\(index).jpg") == nil) }
        try await wait { compositions.composition(for: session, on: host.computerID).attachments.count == 12 }
        let pdf = root.appendingPathComponent("document.pdf")
        try Data([1, 2, 3]).write(to: pdf)
        screen.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes: [.item]), didPickDocumentsAt: [pdf])
        try await wait { compositions.composition(for: session, on: host.computerID).attachments.count == 13 }
        let staged = compositions.composition(for: session, on: host.computerID).attachments
        #expect(staged.filter { $0.mime.hasPrefix("image/") }.count == 12)
        #expect(staged.filter { !$0.mime.hasPrefix("image/") }.count == 1)
        screen.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes: [.item]),
                              didPickDocumentsAt: [pdf, pdf, pdf, pdf])
        try await wait { compositions.composition(for: session, on: host.computerID).attachments.count == 16 }
        #expect(compositions.composition(for: session, on: host.computerID).attachments.filter { !$0.mime.hasPrefix("image/") }.count == 4)
        #expect(screen.stagePickedPhotoData(Data([1]), filename: "another-photo.jpg") == nil)
        try await wait { compositions.composition(for: session, on: host.computerID).attachments.count == 17 }
    }
}

extension ChatAttachmentLimitsTests {
    @Test func olderReadersFallBackToFourOfEach() async throws {
        let host = AttachmentLimitsHost(details: Data("{\"result\":{}}".utf8),
                                        enqueueReply: try AttachmentSamples.data("02-send-twelve-photos"))
        let outbox = OutboxDriver.scratch()
        let compositions = ChatCompositionCache()
        #expect(await host.detailReads == 0)
        let routed = AlfonChatViewController(agentLabel: "A", session: UUID().uuidString,
            client: host, harness: "broca", levelWiring: .fixture(), store: .scratch(), outbox: outbox, compositions: compositions, isForeground: { false }, sessionRoute: .occipital)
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
            let receipt = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            #expect(receipt["ok"] as? Bool == true)
        }
    }

    @Test func composerChecksFileCountThenCombinedBytesWithoutCountingPhotos() async throws {
        let root = try AttachmentSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = "file-budget-\(UUID().uuidString)"
        let host = AttachmentLimitsHost(details: try FileBudgetSamples.data("01-details-with-budget"),
                                        enqueueReply: try FileBudgetSamples.data("02-send-within-budget"))
        let outbox = OutboxDriver.scratch()
        let compositions = ChatCompositionCache()
        let screen = AlfonChatViewController(agentLabel: "A", session: session,
            client: host, harness: "broca", levelWiring: .fixture(), store: .scratch(), outbox: outbox, compositions: compositions,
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
        screen.sessionStop.observe(.init(runID: "next-run", state: "active", reason: nil, error: nil))
        try await wait { screen.composerAttachmentLimits.filesBytes == nil }
        await screen.stageFiles([refused])
        #expect(screen.stagedAttachments.map(\.filename) == ["photo.jpg", "first.pdf", "second.pdf", "third.pdf", "refused.pdf"])
    }

}

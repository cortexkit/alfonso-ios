import CryptoKit
import Foundation
import Network
@testable import SubcFed
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Alfonso

@Suite(.serialized)
struct SharePhotoUploadTests {
    static let route = ShareTargets.Route(module: ModuleRoutedClient.sessionReaderModule, harness: "opencode")
    static let computer = Data(repeating: 0xa1, count: 32)
    static var computerID: String { HexEncoding.encode(computer) }

    struct Fixture: Sendable {
        let root: URL
        let ledger: FedShareLedger
        let directory: FedShareDirectory
        let keys: FedMemoryPrivateKeyStore

        fileprivate func sender(_ peer: PhotoSharePeer, observedNetwork: FedObservedNetworkSnapshot? = nil,
                                afterAbort: @escaping @Sendable () async throws -> Void = {}) throws -> ShareSender {
            let network = try observedNetwork ?? FedObservedNetworkSnapshot(subnets: [
                FedObservedPrivateSubnet(ipv4: #require(IPv4Address("192.168.1.0")), prefixLength: 24),
            ])
            let client = FedShareClient(keyStore: keys, ledger: ledger,
                helloPolicy: try FedHelloPolicy(deviceName: "Phone"),
                observedNetwork: { network }, dial: { _, _, _ in try await peer.dial() })
            return ShareSender(root: root, ledger: ledger, directory: directory,
                session: { requests, computer in
                    for request in requests {
                        let body = try JSONSerialization.jsonObject(with: request.body) as? [String: Any]
                        #expect(body?["method"] as? String == "upload.abort")
                    }
                    let answers = try await client.send(requests, to: computer).calls.map(ShareCallAnswer.init)
                    try await afterAbort()
                    return answers
                },
                uploadSession: { try await client.sendUpload(id: $0, to: $1, member: $2) })
        }
    }

    static func fixture(limit: Int = 1_048_576, direct: Bool = true) async throws -> Fixture {
        let root = ShareCallTests.folder("photo-share")
        let keys = try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 9, count: 32))
        let own = try await keys.staticPublicKey()
        let store = FedMemoryStateStore()
        _ = try await store.open(localPublicKey: own)
        let directory = FedShareDirectory(directoryURL: root)
        try await directory.update(computers: [FedShareComputer(publicKey: computer,
            lanCandidates: direct ? [try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.2", port: 9)] : [],
            advertisedShareV1: true,
            payloadDeclarations: [try FedSharePayloadDeclaration(module: route.module, method: "upload.chunk", maxBytes: limit)])],
            ownPublicKey: own, stateStore: store)
        return Fixture(root: root, ledger: FedShareLedger(directoryURL: root), directory: directory, keys: keys)
    }

    static func item(root: URL, sizes: [Int] = [7], id: String? = nil) throws -> ShareInboxItem {
        var item = ShareCallTests.agentShare(computer: computerID)
        if let id { item.id = id }
        item.route = route
        item.photos = try sizes.enumerated().map { index, count in
            let photo = SharePhoto(file: item.id + "-\(index).jpg")
            try ShareFolder.writeDurably(Data(repeating: UInt8(index + 1), count: count), to: photo.url(in: root))
            return photo
        }
        return item
    }

    @MainActor @Test func publishesOnlyConfirmedLiveRunnerRoutesWithModuleAndHarness() throws {
        let root = ShareCallTests.folder("share-route")
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = SessionRouteRegistry(proofFile: root.appendingPathComponent("proofs.json"))
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: .occipital, confirmedThisLaunch: false)
        registry.publish(binding, computerID: Self.computerID)
        #expect(registry.shareRoute(computerID: Self.computerID, session: "s", harness: "opencode") == nil)
        registry.publish(binding.refreshed(with: .resolved(.occipital)), computerID: Self.computerID)
        let route = try #require(registry.shareRoute(computerID: Self.computerID, session: "s", harness: "opencode"))
        #expect(route == Self.route)
        #expect(registry.shareRoute(computerID: "another", session: "s", harness: "opencode") == nil)
        #expect(registry.shareRoute(computerID: Self.computerID, session: "s", harness: "pi") == nil)
        let publisher = ShareTargetsPublisher(root: root)
        publisher.publishAgents([ShareTargets.Agent(agentId: "a", name: "WERNI", computer: Self.computerID,
            computerName: "Computer", session: "s", harness: "opencode", route: route)], namesComputers: false)
        #expect(ShareTargets.load(from: root)?.agents.first?.route == route)
        let relaunched = SessionRouteRegistry(proofFile: root.appendingPathComponent("proofs.json"))
        relaunched.publish(relaunched.binding(computer: 0, computerID: Self.computerID, harness: "opencode", session: "s"), computerID: Self.computerID)
        #expect(relaunched.shareRoute(computerID: Self.computerID, session: "s", harness: "opencode") == nil)
        binding.lifetime.invalidate()
        #expect(registry.shareRoute(computerID: Self.computerID, session: "s", harness: "opencode") == nil)
        registry.publish(SessionRouteBinding(computer: 0, harness: "opencode", session: "s", route: nil), computerID: Self.computerID)
        #expect(registry.shareRoute(computerID: Self.computerID, session: "s", harness: "opencode") == nil)
    }

    @Test func routedTextMatchesTheAppsActualRequestBuilding() async throws {
        var item = ShareCallTests.agentShare(computer: Self.computerID)
        item.route = Self.route
        let capture = PhotoShareAppCapture(caller: ShareCallTests.caller)
        let session: String
        if case let .agent(_, value, _, _) = item.target { session = value } else { throw CocoaError(.fileReadCorruptFile) }
        let actual = LiveAlfonChatSender(client: try #require(ModuleRoutedClient.sessionSender(over: capture)), session: session,
            route: .occipital, harness: Self.route.harness)
        _ = try await actual.send(item.text, [], clientMessageID: item.id)
        let request = try ShareCall.request(for: item, caller: ShareCallTests.caller)
        #expect(request.module == ModuleRoutedClient.sessionReaderModule)
        #expect(request.module == (await capture.module))
        #expect(request.body == (await capture.body))
        let object = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        let params = try #require(object["params"] as? [String: Any])
        #expect(params["harness"] as? String == "opencode")
        #expect(params["sessionId"] as? String == ShareCallTests.caller.sessionId)
        #expect(params["callerDirectory"] as? String == ShareCallTests.caller.callerDirectory)
    }

    @Test func coreUnconfirmedAndRelayOnlyPhotosHandOffWithoutUploading() async throws {
        for mode in 0..<3 {
            let fixture = try await Self.fixture(direct: mode != 2)
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            var item = try Self.item(root: fixture.root)
            if mode != 2 { item.route = nil }
            let peer = PhotoSharePeer()
            let sender = try fixture.sender(peer)
            let pending = try sender.record([item], caller: ShareCallTests.caller)
            try #require(pending.count == 1)
            #expect(pending[0].upload == nil)
            #expect(await sender.send(pending)[item.id] == .willSend)
            #expect(ShareInboxItem.loadAll(from: fixture.root).map(\.id) == [item.id])
            #expect(await peer.frames.isEmpty)
        }
    }

    @Test func cellularDoesNotDialLANAndHandsThePhotoToTheApp() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let peer = PhotoSharePeer()
        let sender = try fixture.sender(peer, observedNetwork: .init())
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        let uploadID = try #require(pending.first?.upload?.id)

        #expect(await sender.send(pending)[item.id] == .willSend)
        #expect(await peer.dialCount == 0)
        let inbox = ShareInboxItem.loadAll(from: fixture.root)
        #expect(inbox.map(\.id) == [item.id])
        let photo = try #require(inbox.first?.photos?.first)
        #expect(try photo.read(in: fixture.root) == Data(repeating: 1, count: 7))
        let upload = try #require(try await fixture.ledger.upload(id: uploadID))
        #expect(!upload.visibleSent)
        #expect(ShareDeliveredPhotos.load(from: fixture.root).isEmpty)
    }

    @Test func photosBuildOrderedMembersAndTheSharedVisibleText() async throws {
        let fixture = try await Self.fixture(limit: 4)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root, sizes: [7, 3], id: "0192f3a4-5b6c-7d8e-9f01-23456789abcd")
        let peer = PhotoSharePeer()
        let sender = try fixture.sender(peer)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        try #require(pending.count == 1)
        let upload = try #require(pending[0].upload)
        #expect(upload.chunkBytes == 4)
        #expect(upload.memberCount == 8)
        #expect(await sender.send(pending)[item.id] == .sent)
        let calls = try await peer.calls()
        #expect(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.chunk", "upload.finish", "upload.begin", "upload.chunk", "upload.finish", "session.enqueue_user_message"])
        #expect(calls.map(\.payload.count) == [0, 4, 3, 0, 0, 3, 0, 0])
        #expect(calls.allSatisfy { $0.module == Self.route.module })
        try #require(calls.count == 8)
        #expect(calls[0].params["name"] as? String == "Shared photo 6789abcd-1.jpg")
        #expect(calls[4].params["name"] as? String == "Shared photo 6789abcd-2.jpg")
        for call in calls where call.method == "upload.begin" {
            let name = try #require(call.params["name"] as? String)
            #expect(name.range(of: #"^Shared photo [0-9a-f]{8}-[1-4]\.jpg$"#, options: .regularExpression) != nil)
        }
        #expect(calls[1].payload == Data(repeating: 1, count: 4))
        #expect(calls[2].payload == Data(repeating: 1, count: 3))
        #expect(calls[5].payload == Data(repeating: 2, count: 3))
        let visible = try #require(calls.last)
        #expect(visible.params["clientMessageId"] as? String == item.id)
        #expect(visible.params["text"] as? String == item.text + "\n\nUploaded file: /uploads/1/photo.jpg\nUploaded file: /uploads/2/photo.jpg")
        var expected = item
        expected.text = ShareUploadText.messageText(item.text, uploadedPaths: ["/uploads/1/photo.jpg", "/uploads/2/photo.jpg"])
        #expect(visible.head == (try ShareCall.body(for: expected, caller: ShareCallTests.caller)))
        #expect(ShareInboxItem.loadAll(from: fixture.root).isEmpty)
        #expect(SharePending.loadAll(from: fixture.root).isEmpty)
        #expect(ShareDeliveredPhotos.load(from: fixture.root).isEmpty)
        let record = try #require(try await fixture.ledger.upload(id: upload.id))
        #expect(record.visibleSent)
        #expect(!record.members.contains { $0.shareID == item.id })
        for slot in record.members {
            let memberID = try #require(slot.shareID)
            #expect(try fixture.ledger.withLedgerLock { try !$0.mayMoveToOutbox(memberID, claim: nil) })
        }
    }
}

@MainActor
extension SharePhotoUploadTests {
    private static let logBytes = Data("opened\n".utf8)
    private static let uploadedLog = "/project/.cortexkit/uploads/connection-log.txt"

    private func publishFileTargets(in root: URL) throws {
        try ShareTargets(agents: [.init(agentId: "a1", name: "WERNI", computer: Self.computerID,
                                       computerName: "Studio", session: "ses_chat", harness: "opencode", route: Self.route)],
                         rooms: [.init(roomId: "r1", title: "Notes", computer: Self.computerID, computerName: "Studio")],
                         namesComputers: false, caller: ShareCallTests.caller).save(to: root)
    }

    private func loadProviders(_ providers: [NSItemProvider], in root: URL) async -> SharedContent {
        let item = NSExtensionItem()
        item.attachments = providers
        return await SharedContent.load(from: [item], root: root)
    }

    private func logProvider(in root: URL) throws -> (URL, NSItemProvider) {
        let url = root.appendingPathComponent("connection-log.txt")
        try ShareFolder.write(Self.logBytes, to: url)
        // Some providers vend a file URL from their plain-text representation.
        return (url, NSItemProvider(item: url as NSURL, typeIdentifier: UTType.plainText.identifier))
    }

    private func logModel(in root: URL, extraProviders: [NSItemProvider] = []) async throws -> ShareSheetModel {
        try publishFileTargets(in: root)
        let (url, provider) = try logProvider(in: root)
        let content = await loadProviders(extraProviders + [provider], in: root)
        try FileManager.default.removeItem(at: url)
        let model = ShareSheetModel(content: content, root: root)
        model.note = "Log"
        model.toggle("a1")
        return model
    }

    @Test func aConnectionLogURLWithANoteUploadsTheOriginalFileAndNamesItsPath() async throws {
        let fixture = try await Self.fixture(limit: 4)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = try await logModel(in: fixture.root)
        #expect(model.canSend)
        let plan = try #require(await model.plannedSharesOffMain().first)
        let peer = PhotoSharePeer(promptSupport: true, filePath: Self.uploadedLog)
        let sender = try fixture.sender(peer)
        let pending = try sender.record([plan.item], caller: model.caller)

        #expect(await sender.send(pending)[plan.item.id] == .sent)
        let calls = try await peer.calls()
        try #require(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.chunk", "upload.finish", "session.enqueue_user_message"])
        #expect(calls[0].params["name"] as? String == "connection-log.txt")
        #expect(calls[0].params["mime"] as? String == "text/plain")
        #expect(calls[0].params["size"] as? Int == Self.logBytes.count)
        #expect(calls[0].params["sha256"] as? String == SHA256.hash(data: Self.logBytes).map { String(format: "%02x", $0) }.joined())
        #expect(calls[0].params["prompt"] == nil)
        #expect(calls[1].payload + calls[2].payload == Self.logBytes)
        #expect(calls[4].params["text"] as? String == "Log\n\nUploaded file: \(Self.uploadedLog)")
        #expect(calls[4].params["parts"] == nil)
        let file = try #require(plan.item.files?.first)
        #expect(!FileManager.default.fileExists(atPath: try file.url(in: fixture.root).path))
    }

    @Test func aDirectFileShareLandsAsWordsAndPillsAlsoAfterARelaunch() async throws {
        let fixture = try await Self.fixture()
        let root = fixture.root
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = root.appendingPathComponent("notes.txt")
        let notesBytes = Data("Second document\n".utf8)
        try ShareFolder.write(notesBytes, to: notes)
        let provider = NSItemProvider(item: notes as NSURL, typeIdentifier: UTType.plainText.identifier)
        let model = try await logModel(in: root, extraProviders: [provider])
        let item = try #require(await model.plannedSharesOffMain().first?.item)
        let peer = PhotoSharePeer()
        let sender = try fixture.sender(peer)
        #expect(await sender.send(try sender.record([item], caller: model.caller))[item.id] == .sent)

        let enqueue = try #require(try await peer.calls().last)
        #expect(enqueue.method == "session.enqueue_user_message")
        let id = try #require(enqueue.params["clientMessageId"] as? String)
        let text = try #require(enqueue.params["text"] as? String)
        #expect(text == "Log\n\nUploaded file: /uploads/1/photo.jpg\nUploaded file: /uploads/2/photo.jpg")
        let receipt = try #require(ShareDeliveredPhotos.load(from: root).first)
        #expect(receipt.clientMessageID == id)
        #expect(receipt.item.text == "Log")
        let prefix = "Uploaded file: "
        let wirePaths = text.components(separatedBy: "\n").filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
        #expect(receipt.uploadedPaths == wirePaths)
        #expect(receipt.item.files == nil)
        #expect(receipt.files == [
            .init(name: "notes.txt", mime: "text/plain", byteCount: notesBytes.count),
            .init(name: "connection-log.txt", mime: "text/plain", byteCount: Self.logBytes.count),
        ])
        for file in try #require(item.files) {
            #expect(!FileManager.default.fileExists(atPath: try file.url(in: root).path))
        }

        let sentDirectory = root.appendingPathComponent("Sent")
        let store = SentMessageStore(directory: sentDirectory)
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh())
        defer { outbox.stop() }
        let importer = ShareInboxImporter(root: root, outbox: outbox, store: store,
            client: { _ in Issue.record("A settled share went to the outbox"); return nil },
            onShareRefused: { Issue.record(Comment(rawValue: $0)) })
        await importer.drain()
        #expect(ShareDeliveredPhotos.load(from: root).isEmpty)
        let session = "ses_chat"
        let records = await store.messages(forSession: session)
        let record = try #require(records.first)
        #expect(record.clientMessageID == id)
        #expect(record.deliveredAt != nil)
        #expect(record.uploadedPaths == wirePaths)
        #expect(record.attachments.allSatisfy { $0.thumbnail == nil })

        // A fresh store reads the records back from disk, as after a relaunch.
        let reopened = await SentMessageStore(directory: sentDirectory).messages(forSession: session)
        for sent in [records, reopened] {
            let entries = try await ChatScreenSupport.drawnRows([.person(text, message: 1, id: id)], sent: sent)
            #expect(entries.count == 1)
            guard case let .turn(turn) = try #require(entries.first) else {
                Issue.record("The stored share did not replace the local send")
                return
            }
            #expect(turn.text == "Log")
            let content: [String] = turn.userContent.compactMap { if case let .words(words) = $0 { words } else { nil } }
            #expect(content == ["Log"])
            let pills = TranscriptRowView.describedFiles(for: turn)
            #expect(pills.map(\.filename) == ["notes.txt", "connection-log.txt"])
        }
    }

    @Test func aCorruptReceiptIsDiscardedWithoutLosingOtherReceipts() throws {
        let root = ShareCallTests.folder("corrupt-receipt")
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try Self.item(root: root)
        try ShareDeliveredPhotos(item: item, clientMessageID: item.id, confirmed: true).save(to: root)
        let folder = ShareDeliveredPhotos.folder(root)
        let corrupt = folder.appendingPathComponent("corrupt.json")
        let writing = folder.appendingPathComponent(".writing.tmp")
        try ShareFolder.write(Data("{".utf8), to: corrupt)
        try ShareFolder.write(Data("{".utf8), to: writing)

        let receipts = ShareDeliveredPhotos.load(from: root)
        #expect(receipts.map(\.clientMessageID) == [item.id])
        #expect(receipts.first?.item.photos == item.photos)
        #expect(receipts.first?.uploadedPaths == nil)
        #expect(!FileManager.default.fileExists(atPath: corrupt.path))
        #expect(FileManager.default.fileExists(atPath: writing.path))
    }

    @Test func plainTextIsAMessageAndAnImageURLGoesThroughThePhotoPath() async throws {
        let root = ShareCallTests.folder("share-provider-types")
        defer { try? FileManager.default.removeItem(at: root) }
        try publishFileTargets(in: root)
        let plainText = NSItemProvider(item: "Plain text" as NSString, typeIdentifier: UTType.plainText.identifier)
        let text = await loadProviders([plainText], in: root)
        let model = ShareSheetModel(content: text, root: root)
        model.toggle("a1")
        let share = try #require(model.plannedShares().first?.item)
        #expect(share.text == "Plain text")
        #expect(share.attachmentCount == 0)

        let provider = try imageProvider(in: root)
        let image = await loadProviders([provider], in: root)
        let photo = try #require(image.photos.first)
        #expect(image.files.isEmpty)
        #expect(image.text == nil)
        #expect(Array(try photo.read(in: root).prefix(2)) == [0xff, 0xd8])
    }

    private func imageProvider(in root: URL) throws -> NSItemProvider {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 32)).image { context in
            UIColor.cyan.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 32))
        }
        let url = root.appendingPathComponent("screenshot.png")
        try ShareFolder.write(#require(image.pngData()), to: url)
        return NSItemProvider(item: url as NSURL, typeIdentifier: UTType.fileURL.identifier)
    }

    @Test(arguments: ["application/pdf", "text/plain", "application/octet-stream"])
    func aFileRepresentationKeepsTheProvidersNameAndType(mime: String) async throws {
        let root = ShareCallTests.folder("share-file-representation")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("provider-temp")
        let bytes = Data("Document contents\n".utf8)
        let type: UTType = switch mime {
        case "application/pdf": .pdf
        case "text/plain": .plainText
        default: .data
        }
        let name = mime == "application/octet-stream" ? "Document" : "Meeting notes.\(type.preferredFilenameExtension ?? "txt")"
        try ShareFolder.write(bytes, to: url)
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
            completion(url, false, nil)
            return nil
        }
        let content = await loadProviders([provider], in: root)
        let file = try #require(content.files.first?.source)
        #expect(file.name == name)
        #expect(file.mime == mime)
        #expect(try Data(contentsOf: file.url(in: root)) == bytes)
    }

    @Test func aMixedShareSendsAPromptPhotoAndAProjectFile() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = try await logModel(in: fixture.root, extraProviders: [imageProvider(in: fixture.root)])
        #expect(model.content.attachmentSummary == "1 photo and 1 file")
        #expect(model.sendingLine == "Sending 1 photo and 1 file to WERNI…")
        let plan = try #require(await model.plannedSharesOffMain().first)
        let peer = PhotoSharePeer(promptSupport: true, filePath: Self.uploadedLog)
        let sender = try fixture.sender(peer)
        let pending = try sender.record([plan.item], caller: model.caller)
        #expect(await sender.send(pending)[plan.item.id] == .sent)

        let calls = try await peer.calls()
        let begins = calls.filter { $0.method == "upload.begin" }
        try #require(begins.count == 2)
        #expect(begins[0].params["mime"] as? String == "image/jpeg")
        #expect(begins[0].params["prompt"] as? Bool == true)
        #expect(begins[1].params["mime"] as? String == "text/plain")
        #expect(begins[1].params["prompt"] == nil)
        let visible = try #require(calls.last)
        #expect(visible.params["text"] as? String == "Log\n\nUploaded file: \(Self.uploadedLog)")
        let parts = try #require(visible.params["parts"] as? [[String: String]])
        #expect(parts.map { $0["mime"] } == ["image/jpeg"])
    }

    @Test func anOversizedFileKeepsItsPreviewButCannotSend() async throws {
        let root = ShareCallTests.folder("share-over-limit")
        defer { try? FileManager.default.removeItem(at: root) }
        try publishFileTargets(in: root)
        let size = ChatAttachmentFile.maximumBytes + 1
        let url = root.appendingPathComponent("Archive.zip")
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
        let provider = NSItemProvider(item: url as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let content = await loadProviders([provider], in: root)
        #expect(content.files == [.init(name: "Archive.zip", byteCount: size, source: nil)])
        let model = ShareSheetModel(content: content, root: root)
        model.note = "Archive"
        model.toggle("a1")
        #expect(model.attachmentError == AttachmentRefusal.tooLarge(limitBytes: ChatAttachmentFile.maximumBytes).message)
        #expect(!model.canSend)
        #expect(await model.plannedSharesOffMain().isEmpty)
    }

    @Test func aFileShareDisablesRoomDestinations() async throws {
        let root = ShareCallTests.folder("share-room-restriction")
        defer { try? FileManager.default.removeItem(at: root) }
        try publishFileTargets(in: root)
        let (_, provider) = try logProvider(in: root)
        let model = ShareSheetModel(content: await loadProviders([provider], in: root), root: root)
        model.note = "Log"
        let room = try #require(model.rooms.first)
        #expect(model.roomRestriction == "Files can be shared to Fonsos. Rooms accept text only.")
        #expect(!model.canPick(room.id))
        model.toggle(room.id)
        #expect(!model.canSend)
        #expect(await model.plannedSharesOffMain().isEmpty)
    }

    @Test func photosAndFilesShareOneCountLimit() async throws {
        let root = ShareCallTests.folder("share-count")
        defer { try? FileManager.default.removeItem(at: root) }
        try publishFileTargets(in: root)
        let (_, log) = try logProvider(in: root)
        let image = try imageProvider(in: root)
        let content = await loadProviders([image, image, image, image, log], in: root)
        #expect(content.attachmentCount == 4)
        let model = ShareSheetModel(content: content, root: root)
        model.toggle("a1")
        #expect(model.attachmentError == "A share can carry up to four items.")
        #expect(!model.canSend)
        #expect(await model.plannedSharesOffMain().isEmpty)
    }

    @Test func theAppResumesTheFileUploadWithTheSameVisibleMessage() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = try await logModel(in: fixture.root)
        let plan = try #require(await model.plannedSharesOffMain().first)
        let dropped = PhotoSharePeer(drop: "upload.chunk", filePath: Self.uploadedLog)
        let sender = try fixture.sender(dropped)
        let pending = try sender.record([plan.item], caller: model.caller)
        let uploadID = try #require(pending.first?.upload?.id)
        #expect(await sender.send(pending)[plan.item.id] == .willSend)
        let original = try #require(await dropped.frames.last)
        try #require(SharePending.loadAll(from: fixture.root).first?.upload?.id == uploadID)

        let resumed = PhotoSharePeer(filePath: Self.uploadedLog)
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh())
        defer { outbox.stop() }
        let importer = ShareInboxImporter(root: fixture.root, outbox: outbox,
            store: SentMessageStore(directory: fixture.root.appendingPathComponent("Sent")),
            client: { _ in Issue.record("Pending upload went to the outbox"); return nil },
            onShareRefused: { Issue.record(Comment(rawValue: $0)) }, uploadSender: try fixture.sender(resumed))
        await importer.drain()

        #expect(await resumed.frames.first == original)
        let visible = try #require(try await resumed.calls().last)
        #expect(visible.method == "session.enqueue_user_message")
        #expect(visible.params["clientMessageId"] as? String == plan.item.id)
        #expect(visible.params["text"] as? String == "Log\n\nUploaded file: \(Self.uploadedLog)")
        #expect(try await fixture.ledger.upload(id: uploadID)?.visibleSent == true)
        #expect(SharePending.loadAll(from: fixture.root).isEmpty)
    }

    @Test func aBuild453PendingPhotoStillDecodesAndResumes() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let photo = try #require(item.photos?.first)
        let digest = SHA256.hash(data: try photo.read(in: fixture.root)).map { String(format: "%02x", $0) }.joined()
        let uploadID = try fixture.ledger.withLedgerLock { try $0.createUpload(memberCount: 4).id }
        // Keep the photo-only JSON shape independent of the current encoder.
        let old = """
        {
          "item": {
            "id": "\(item.id)", "createdAt": "2026-11-30T20:00:00Z", "state": "notSent", "text": "Look",
            "target": {"agent": {"agentId": "a1", "session": "ses_chat", "harness": "opencode", "computer": "\(Self.computerID)"}},
            "photos": [{"file": "\(photo.file)"}],
            "route": {"module": "\(Self.route.module)", "harness": "opencode"}
          },
          "state": "sending",
          "upload": {
            "id": "\(uploadID)", "route": {"module": "\(Self.route.module)", "harness": "opencode"},
            "caller": {"harness": "ck-app", "sessionId": "ckios-test", "callerDirectory": "/var/mobile/Alfonso"},
            "chunkBytes": 1048576, "requestsPrompt": true,
            "photos": [{"source": {"file": "\(photo.file)"}, "size": 7, "digest": "\(digest)", "begin": 0, "chunks": 1}]
          }
        }
        """
        try ShareFolder.write(Data(old.utf8), to: SharePending.file(id: item.id, in: fixture.root))
        let decoded = try #require(SharePending.loadAll(from: fixture.root).first)
        #expect(decoded.item.files == nil)
        #expect(decoded.upload?.photos.first?.source == photo)
        let peer = PhotoSharePeer()
        let sender = try fixture.sender(peer)
        #expect(try await sender.resumeUpload(decoded) == .sent)
        let calls = try await peer.calls()
        try #require(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish", "session.enqueue_user_message"])
        #expect(calls[0].params["prompt"] as? Bool == true)
        #expect(calls[3].params["clientMessageId"] as? String == item.id)
        #expect(calls[3].params["text"] as? String == "Look\n\nUploaded file: /uploads/1/photo.jpg")
    }
}

extension SharePhotoUploadTests {
    @MainActor @Test func absentUploadEvidenceListsTheShareWithoutResumingIt() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let peer = PhotoSharePeer()
        let sender = try fixture.sender(peer)
        var pending = try #require(try sender.record([item], caller: ShareCallTests.caller).first)
        pending.upload?.id = FedShareCodec.mintShareID()
        try pending.save(to: fixture.root)
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh())
        defer { outbox.stop() }
        let store = SentMessageStore(directory: fixture.root.appendingPathComponent("Sent"))
        let importer = ShareInboxImporter(root: fixture.root, outbox: outbox, store: store,
            client: { _ in Issue.record("An uncertain share went to an ordinary client"); return nil },
            onShareRefused: { Issue.record(Comment(rawValue: $0)) }, uploadSender: sender)

        await importer.drain()
        #expect(SharePending.loadAll(from: fixture.root).isEmpty)
        #expect(ShareInboxItem.loadAll(from: fixture.root).isEmpty)
        #expect(await store.messages(forSession: "ses_chat").map(\.id) == [item.id])
        #expect(await peer.frames.isEmpty)
    }

    @MainActor @Test func killedExtensionResumesTheSameUploadAndNeverUsesTheOutbox() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let dropped = PhotoSharePeer(drop: "upload.chunk")
        let sender = try fixture.sender(dropped)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        try #require(pending.count == 1)
        #expect(await sender.send(pending)[item.id] == .willSend)
        let uploadID = try #require(pending[0].upload?.id)
        let before = try #require(try await fixture.ledger.upload(id: uploadID))
        try #require(before.members.count > 1)
        let markedChunk = try #require(before.members[1].shareID)
        let originalFrames = await dropped.frames
        #expect(originalFrames.count == 2)
        let next = PhotoSharePeer()
        let appSender = try fixture.sender(next)
        let outbox = MessageOutbox(dedupeEvidence: MessageDedupeEvidenceTests.fresh())
        defer { outbox.stop() }
        let store = SentMessageStore(directory: fixture.root.appendingPathComponent("Sent"))
        let importer = ShareInboxImporter(root: fixture.root, outbox: outbox, store: store,
            client: { _ in Issue.record("Upload recovery used an ordinary app client"); return nil },
            onShareRefused: { Issue.record(Comment(rawValue: $0)) }, uploadSender: appSender)
        await importer.drain()
        let replayed = await next.frames
        #expect(replayed.first == originalFrames.last)
        #expect(replayed.first?.header["share_id"] == .string(markedChunk))
        #expect(try await fixture.ledger.upload(id: uploadID)?.visibleSent == true)
        #expect(SharePending.loadAll(from: fixture.root).isEmpty)
        #expect(ShareInboxItem.loadAll(from: fixture.root).isEmpty)
        #expect(!outbox.holds(recordID: item.id))
        #expect(await store.messages(forSession: "ses_chat").isEmpty)
    }

    @Test func payloadRefusalAbandonsMembersBeforeOriginalShareHandsOff() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let sender = try fixture.sender(PhotoSharePeer(refuse: "upload.chunk"))
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        try #require(pending.count == 1)
        #expect(await sender.send(pending)[item.id] == .willSend)
        let uploadID = try #require(pending[0].upload?.id)
        let upload = try #require(try await fixture.ledger.upload(id: uploadID))
        #expect(upload.abandoned)
        #expect(upload.members.last?.shareID == nil)
        #expect(ShareInboxItem.loadAll(from: fixture.root).map(\.id) == [item.id])
        #expect(try fixture.ledger.entry(shareID: item.id)?.moved == true)
        for slot in upload.members {
            if let member = slot.shareID {
                #expect(throws: (any Error).self) { try fixture.ledger.claim(member) }
                #expect(try fixture.ledger.withLedgerLock { try !$0.mayMoveToOutbox(member, claim: nil) })
            }
        }
    }

    @Test(arguments: ["session_unknown", "fed_target_unavailable"])
    func routeRefusalBeforeVisibilityAbandonsThenHandsOff(code: String) async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let peer = PhotoSharePeer(refuse: "upload.begin", code: code, neverRan: code.hasPrefix("fed_"))
        let sender = try fixture.sender(peer)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        try #require(pending.count == 1)
        #expect(await sender.send(pending)[item.id] == .willSend)
        let uploadID = try #require(pending[0].upload?.id)
        #expect(try await fixture.ledger.upload(id: uploadID)?.abandoned == true)
        #expect(ShareInboxItem.loadAll(from: fixture.root).map(\.id) == [item.id])
        #expect(try await peer.calls().map(\.method) == ["upload.begin"])
    }

    @Test func unknownVisibleIsSentAndNeverRestarted() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let peer = PhotoSharePeer(drop: "session.enqueue_user_message")
        let sender = try fixture.sender(peer)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        try #require(pending.count == 1)
        #expect(await sender.send(pending)[item.id] == .sent)
        let uploadID = try #require(pending[0].upload?.id)
        let upload = try #require(try await fixture.ledger.upload(id: uploadID))
        #expect(upload.visibleSent)
        #expect(upload.members.last?.outcome?.disposition == .unknown)
        let count = await peer.frames.count
        #expect(try await sender.resumeUpload(pending[0]) == .sent)
        #expect(await peer.frames.count == count)
        #expect(ShareInboxItem.loadAll(from: fixture.root).isEmpty)
        #expect(throws: (any Error).self) { try fixture.ledger.withLedgerLock { try $0.abandonUpload(id: upload.id) } }
    }

    @Test func aFinalUploadRefusalDoesNotSendAnEmptyVisibleMessage() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let peer = PhotoSharePeer(refuse: "upload.begin", code: "permission_denied", neverRan: false)
        let sender = try fixture.sender(peer)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        #expect(await sender.send(pending)[item.id] == .refused)
        #expect(ShareInboxItem.loadAll(from: fixture.root).isEmpty)
        #expect(try await peer.calls().map(\.method) == ["upload.begin"])
    }

    @Test func photoNamesDistinguishNearbySharesAndContainNoPathCharacters() throws {
        let first = "0192f3a4-5b6c-7d8e-9f01-23456789abcd"
        let next = "0192f3a4-5b6d-7d8e-9f01-234511112222"
        #expect(try SharePhotoUpload.filename(shareID: first, index: 0) == "Shared photo 6789abcd-1.jpg")
        #expect(try SharePhotoUpload.filename(shareID: next, index: 0) == "Shared photo 11112222-1.jpg")
        for index in 0..<SharePhoto.maximumCount {
            let name = try SharePhotoUpload.filename(shareID: first, index: index)
            #expect(name.range(of: #"^Shared photo [0-9a-f]{8}-[1-4]\.jpg$"#, options: .regularExpression) != nil)
        }
        for id in ["short", "../photo", "1234/abc", "1234.abf"] {
            #expect(throws: (any Error).self) { try SharePhotoUpload.filename(shareID: id, index: 0) }
        }
        #expect(throws: (any Error).self) { try SharePhotoUpload.filename(shareID: first, index: 4) }
    }

    @Test func photoChunksAreCappedAtOneMiBEvenWithALargerCatalogLimit() async throws {
        let fixture = try await Self.fixture(limit: 8_388_608)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root, sizes: [1_048_577])
        let peer = PhotoSharePeer()
        let sender = try fixture.sender(peer)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        #expect(await sender.send(pending)[item.id] == .sent)
        let calls = try await peer.calls()
        #expect(calls.filter { $0.method == "upload.chunk" }.map(\.payload.count) == [1_048_576, 1])
    }

    @MainActor @Test func authenticatedPayloadDeclarationsReachTheShareDirectory() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = FedMemoryStateStore()
        let own = try await fixture.keys.staticPublicKey()
        _ = try await store.open(localPublicKey: own)
        let publisher = ShareDirectoryPublisher(update: {
            try await fixture.directory.update(computers: $0, ownPublicKey: own, stateStore: store)
        })
        await publisher.paired([Self.computerID])
        let declaration = try FedSharePayloadDeclaration(module: Self.route.module, method: "upload.chunk", maxBytes: 17)
        await publisher.learned(.init(advertisedShareV1: true, payloadDeclarations: [declaration]), forComputer: Self.computerID)
        #expect(try fixture.directory.entry(forComputerKey: Self.computer)?.payloadDeclarations == [declaration])
        await publisher.learned(.init(payloadDeclarations: []), forComputer: Self.computerID)
        #expect(try fixture.directory.entry(forComputerKey: Self.computer)?.payloadDeclarations == [])
    }

    @Test func shareV2BodyBytesAndHeaderFieldsMatchThePinnedProducer() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/share-v2-vectors-v1.1")
        let admission = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("admission.json"))) as? [String: Any])
        let framed = ShareV1Vectors.hex(admission["framed_body_hex"])
        let body = try FedManagementCallBody.encode(method: "messages.send", workerParams: [:])
        let call = try FedShareUploadCall(module: "example-module", head: FedJSONObject(jsonData: body), payload: Data([0, 255]) + Data("photo".utf8))
        let encoded = try FedFramedBodyCodec.encode(head: FedJSONObject(jsonData: call.head), payload: #require(call.payload))
        #expect(encoded == framed)
        let manifest = try Data(contentsOf: root.appendingPathComponent("SHA256SUMS"))
        #expect(SHA256.hash(data: manifest).map { String(format: "%02x", $0) }.joined() == "b30f6054d0d0772d84b3e283f2b9c3b633603ecb74330082382eb5f514bf109b")
        let wire = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("wire.json"))) as? [String: Any])
        let request = try FedShareRequest(shareID: "0192f3a4-5b6c-7d8e-9f01-23456789abcd", module: "example-module", body: framed, framed: true)
        let expectedHeader = ShareV1Vectors.hex(wire["framed_share_call_header_hex"])
        // SubcFed sorts header keys; the producer's header lists type first.
        // Header order is not a wire field, while the framed body is exact above.
        #expect(request.frame.header == (try FedJSONObject(jsonData: expectedHeader)))
    }

    @Test func uploadChunkAndFinishHeadsMatchPinnedOccipitalRequests() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root, sizes: [69])
        let sender = try fixture.sender(PhotoSharePeer())
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        let upload = try #require(pending[0].upload)
        var record = try #require(try await fixture.ledger.upload(id: upload.id))
        let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-uploads-v1")
        record.members[0].outcomeBody = try Data(contentsOf: samples.appendingPathComponent("01-small-begin.json"))
        for (slot, name, method) in [(1, "02-small-chunk", "upload.chunk"), (2, "03-small-finish", "upload.finish")] {
            let call = try upload.member(slot, record: record, item: item, root: fixture.root)
            let params = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: samples.appendingPathComponent(name + ".request.json"))) as? [String: Any])
            #expect(call.head == (try FedManagementCallBody.encode(method: method, workerParams: params)))
        }
    }

    @Test func sheetDeadlineLeavesTheOriginalUploadForTheApp() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let peer = PhotoSharePeer()
        var sender = try fixture.sender(peer)
        let real = try #require(sender.uploadSession)
        sender.uploadSession = { id, computer, builder in
            try await Task.sleep(for: .seconds(10))
            return try await real(id, computer, builder)
        }
        sender.timeLimit = .milliseconds(5)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        try #require(pending.count == 1)
        let start = ContinuousClock.now
        #expect(await sender.send(pending)[item.id] == .willSend)
        #expect(start.duration(to: .now) < .seconds(1))
        let held = try #require(SharePending.loadAll(from: fixture.root).first)
        #expect(held.upload?.id == pending[0].upload?.id)
        #expect(ShareInboxItem.loadAll(from: fixture.root).isEmpty)
        #expect(await peer.frames.isEmpty)
        #expect(try await fixture.sender(peer).resumeUpload(held) == .sent)
    }

    @Test func uploadPastThePayloadHorizonAbandonsBeforeHandingOffItsPhotoCopies() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let peer = PhotoSharePeer(drop: "upload.chunk")
        var sender = try fixture.sender(peer)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        try #require(pending.count == 1)
        #expect(await sender.send(pending)[item.id] == .willSend)
        let uploadID = try #require(pending[0].upload?.id)
        let record = try #require(try await fixture.ledger.upload(id: uploadID))
        let created = try #require(record.createdAtMs)
        sender.now = { Date(timeIntervalSince1970: Double(created) / 1_000 + 86_401) }
        #expect(try await sender.resumeUpload(pending[0]) == .willSend)
        #expect(try await fixture.ledger.upload(id: uploadID)?.abandoned == true)
        #expect(await peer.frames.count == 2)
        let handed = try #require(ShareInboxItem.loadAll(from: fixture.root).first)
        #expect(handed.id == item.id)
        #expect(try handed.photos?.first?.read(in: fixture.root) == Data(repeating: 1, count: 7))
    }

    @MainActor @Test func sheetShowsPhotoProgressThenItsExistingConfirmation() throws {
        let fixtureRoot = ShareCallTests.folder("photo-progress")
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }
        try ShareTargets(agents: [.init(agentId: "a", name: "WERNI", computer: Self.computerID,
            computerName: "Computer", session: "s", harness: "opencode", route: Self.route)],
            rooms: [], namesComputers: false).save(to: fixtureRoot)
        let model = ShareSheetModel(content: SharedContent(photos: [SharePhoto(file: "draft1.jpg"), SharePhoto(file: "draft2.jpg")]), root: fixtureRoot)
        model.toggle("a")
        model.sendingStarted()
        #expect(model.sendingLine == "Sending 2 photos to WERNI…")
        #expect(model.isSending)
        #expect(!model.canSend)
        model.finish([(target: "a", item: ShareCallTests.agentShare("photo-test"))], results: ["photo-test": .sent])
        #expect(model.showsSuccess)
        #expect(model.successLine == "Sent to WERNI")
        #expect(ShareSheetModel.confirmationHold == .milliseconds(3_500))
    }
}

private actor PhotoShareAppCapture: ModuleRoutingClient {
    let caller: ShareCaller
    var module: String?
    var body: Data?
    init(caller: ShareCaller) { self.caller = caller }
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw FedFailure.disconnected }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        self.module = module
        let wire = try FedManagementClient.wireParams(params, harness: caller.harness,
            sessionID: caller.sessionId, callerDirectory: caller.callerDirectory, method: method)
        body = try FedManagementCallBody.encode(method: method, params: wire)
        return Data(#"{"ok":true}"#.utf8)
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch { throw FedFailure.disconnected }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
}

private actor PhotoSharePeer: FedSessionByteTransport {
    struct Call: Sendable {
        var method: String
        var module: String
        var head: Data
        var payload: Data
        var params: [String: Any] {
            ((try? JSONSerialization.jsonObject(with: head)) as? [String: Any])?["params"] as? [String: Any] ?? [:]
        }
    }
    var queue: [Data] = []
    var frames: [FedFrame] = []
    private(set) var dialCount = 0
    var dropMethod: String?
    var refuseMethod: String?
    var refusalCode: String
    var neverRan: Bool
    var photo = 0
    var size = 0
    var promptSupport: Bool
    var prompt = false
    var refuseOnce: Bool
    var maxDimension: Int?
    let filePath: String?
    let mediaOnly: Bool?
    init(drop: String? = nil, refuse: String? = nil, code: String = "fed_payload_not_accepted", neverRan: Bool = true,
         promptSupport: Bool = false, refuseOnce: Bool = false, maxDimension: Int? = nil, filePath: String? = nil,
         mediaOnly: Bool? = nil) {
        dropMethod = drop; refuseMethod = refuse; refusalCode = code; self.neverRan = neverRan
        self.promptSupport = promptSupport; self.refuseOnce = refuseOnce
        self.maxDimension = maxDimension
        self.filePath = filePath
        self.mediaOnly = mediaOnly
    }
    /// A computer sends its hello before it hears from the phone.
    func dial() throws -> PhotoSharePeer {
        dialCount += 1
        try enqueue(FedHelloCodec.buildLocalHello(policy: try FedHelloPolicy(features: ["share-v1", "share-v2"]),
            incarnation: "11111111-1111-4111-8111-111111111111", ledgerEpoch: "computer-epoch", connectionAttemptID: nil))
        return self
    }

    func calls() throws -> [Call] {
        try frames.map { frame in
            let head: Data
            let payload: Data
            if frame.header["framed"] == .boolean(true) {
                let decoded = try FedFramedBodyCodec.decode(frame.body)
                head = try decoded.head.jsonData(); payload = decoded.payload
            } else { head = frame.body; payload = Data() }
            let object = try #require(JSONSerialization.jsonObject(with: head) as? [String: Any])
            guard case let .string(module) = frame.header["module"] else { throw FedFailure.disconnected }
            return Call(method: try #require(object["method"] as? String), module: module, head: head, payload: payload)
        }
    }
    func enqueue(_ frame: FedFrame) throws {
        queue.append(try FedFrameCodec.encode(frame, negotiatedFeatures: ["share-v1", "share-v2"]))
    }
    func send(_ bytes: Data) async throws {
        let frame = try FedFrameCodec.decode(bytes, negotiationComplete: true, negotiatedFeatures: ["share-v1", "share-v2"])
        switch frame.typeName {
        case "hello":
            try enqueue(FedFrame(type: "share_ready"))
        case "share_call":
            frames.append(frame)
            let call = try #require(calls().last)
            if call.method == dropMethod { queue.append(Data()); return }
            var fields: [String: FedJSONValue] = ["share_id": try #require(frame.header["share_id"]), "k": .string("response")]
            let body: Data
            if call.method == refuseMethod {
                if refuseOnce { refuseMethod = nil }
                fields["k"] = .string("error")
                if neverRan { fields["never_ran"] = .boolean(true) }
                body = try JSONSerialization.data(withJSONObject: ["code": refusalCode, "message": refusalCode])
            } else {
                var result: [String: Any]
                switch call.method {
                case "upload.begin":
                    photo += 1; size = call.params["size"] as? Int ?? 0
                    prompt = promptSupport && call.params["prompt"] as? Bool == true
                    result = ["upload_id": "upload-\(photo)", "chunk_bytes": 1_048_576, "expires_at": 4_000_000_000_000]
                    if promptSupport { result["destination"] = prompt ? "prompt" : "folder" }
                    if prompt, let maxDimension { result["max_image_dimension"] = maxDimension }
                    if prompt, let mediaOnly { result["media_only"] = mediaOnly }
                case "upload.chunk":
                    size = max(size, (call.params["offset"] as? Int ?? 0) + call.payload.count)
                    result = ["committed": size]
                case "upload.finish": result = prompt ? ["attachment_id": "upload-\(photo)", "size": size]
                    : ["path": filePath ?? "/uploads/\(photo)/photo.jpg", "size": size]
                case "upload.abort": result = ["aborted": true]
                case "upload.place": result = ["path": "/uploads/\(photo)/photo.jpg", "size": size]
                default: result = ["ok": true]
                }
                body = try JSONSerialization.data(withJSONObject: ["result": result])
            }
            try enqueue(FedFrame(type: "share_result", fields: fields, body: body))
        default: break
        }
    }
    func receive() async throws -> Data {
        guard !queue.isEmpty else { throw FedFailure.disconnected }
        return queue.removeFirst()
    }
    func close() {}
}

extension SharePhotoUploadTests {
    @Test func recordedMediaOnlyBeginAllowsTheShareLedgersCaptionlessPart() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var item = try Self.item(root: fixture.root, sizes: [15])
        item.text = ""
        let sender = try fixture.sender(PhotoSharePeer())
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        let upload = try #require(pending[0].upload)
        var record = try #require(try await fixture.ledger.upload(id: upload.id))
        let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-uploads-prompt-v4")
        record.members[0].outcomeBody = try Data(contentsOf: samples.appendingPathComponent("10-begin-photo-alone.json"))
        record.members[upload.photos[0].finish].outcomeBody = try JSONSerialization.data(withJSONObject: ["result": [
            "attachment_id": "00000000000000000000000000000005", "size": 15]])
        let visible = try upload.member(record.visibleMember, record: record, item: item, root: fixture.root)
        let actual = try #require((JSONSerialization.jsonObject(with: visible.head) as? [String: Any])?["params"] as? [String: Any])
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: samples.appendingPathComponent("11-send-photo-alone.request.json"))) as? [String: Any])
        #expect(try (JSONSerialization.jsonObject(with: visible.head) as? [String: Any])?["method"] as? String == sample["method"] as? String)
        var expected = try #require(sample["params"] as? [String: Any])
        // The share sheet supplies a JPEG with a generated filename. The share
        // item and current caller supply identities instead of the sample's values.
        guard case let .agent(_, session, _, _) = item.target else { Issue.record("Expected an agent"); return }
        expected["session"] = session; expected["harness"] = Self.route.harness
        expected["clientMessageId"] = item.id
        expected["sessionId"] = ShareCallTests.caller.sessionId
        expected["callerDirectory"] = ShareCallTests.caller.callerDirectory
        expected["parts"] = [["type": "file", "attachment_id": "00000000000000000000000000000005",
                               "mime": "image/jpeg", "filename": try SharePhotoUpload.filename(shareID: item.id, index: 0)]]
        // The media-only recording predates the phone's explicit steer mode.
        expected["mode"] = "steer"
        #expect(NSDictionary(dictionary: actual) == NSDictionary(dictionary: expected))
    }

    @MainActor @Test(arguments: ["success", "refused", "disconnected", "throws", "stalled"])
    func aPromptShareReplansOnlyAfterBeginAndEncodesToTheNegotiatedLimit(_ abortOutcome: String) async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1600), format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1600))
        }
        try ShareFolder.writeDurably(bytes, to: #require(item.photos?.first).url(in: fixture.root))
        let peer = PhotoSharePeer(drop: abortOutcome == "disconnected" ? "upload.abort" : nil,
                                  refuse: abortOutcome == "refused" ? "upload.abort" : nil,
                                  promptSupport: true, maxDimension: 320)
        let sender = try fixture.sender(peer) {
            if abortOutcome == "throws" { throw FedFailure.disconnected }
            if abortOutcome == "stalled" { try await Task.sleep(for: .seconds(60)) }
        }
        #expect(await sender.send(try sender.record([item], caller: ShareCallTests.caller))[item.id] == .sent)
        let calls = try await peer.calls()
        #expect(calls.filter { $0.method == "upload.begin" }.count == 2)
        #expect(calls.map(\.method) == ["upload.begin", "upload.abort", "upload.begin", "upload.chunk", "upload.finish", "session.enqueue_user_message"])
        #expect(await peer.dialCount == 3)
        let aborts = calls.filter { $0.method == "upload.abort" }
        #expect(aborts.count == 1)
        #expect(aborts.first?.module == Self.route.module)
        #expect(aborts.first?.params["upload_id"] as? String == "upload-1")
        #expect(calls.first { $0.method == "upload.finish" }?.params["upload_id"] as? String == "upload-2")
        let sent = try #require(calls.last?.params["parts"] as? [[String: Any]])
        #expect(sent.first?["attachment_id"] as? String == "upload-2")
        let uploaded = calls.filter { $0.method == "upload.chunk" }.reduce(into: Data()) { $0.append($1.payload) }
        let image = try #require(UIImage(data: uploaded)?.cgImage)
        #expect(max(image.width, image.height) <= 320)
        #expect(uploaded.count < 3_750_000)
        let delivered = try #require(ShareDeliveredPhotos.load(from: fixture.root).first)
        #expect(try delivered.item.photos?.first?.read(in: fixture.root) == bytes)
        #expect(calls.filter { $0.method == "session.enqueue_user_message" }.count == 1)
    }

    @MainActor @Test func aFittingPromptShareUsesTheOriginalPlanAndBytes() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 80, height: 40)
        let bytes = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(origin: .zero, size: size))
        }
        try ShareFolder.writeDurably(bytes, to: #require(item.photos?.first).url(in: fixture.root))
        let peer = PhotoSharePeer(promptSupport: true, maxDimension: 80)
        let sender = try fixture.sender(peer)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        let uploadID = try #require(pending.first?.upload?.id)
        #expect(await sender.send(pending)[item.id] == .sent)
        let calls = try await peer.calls()
        #expect(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish", "session.enqueue_user_message"])
        #expect(calls.first { $0.method == "upload.chunk" }?.payload == bytes)
        #expect(await peer.dialCount == 1)
        #expect(try await fixture.ledger.upload(id: uploadID)?.visibleSent == true)
    }

    @MainActor @Test func aFolderPhotoBeginsOnceAndNeverAborts() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        try ShareFolder.writeDurably(bytes, to: #require(item.photos?.first).url(in: fixture.root))
        let peer = PhotoSharePeer()
        let sender = try fixture.sender(peer)
        #expect(await sender.send(try sender.record([item], caller: ShareCallTests.caller))[item.id] == .sent)
        let calls = try await peer.calls()
        #expect(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish", "session.enqueue_user_message"])
        #expect(calls.filter { $0.method == "upload.chunk" }.reduce(into: Data()) { $0.append($1.payload) } == bytes)
        #expect(calls.first { $0.method == "upload.finish" }?.params["upload_id"] as? String == "upload-1")
    }

    @MainActor @Test func reencodingOnePhotoDoesNotAbortACompletedPhotoRetainedInTheMessage() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root, sizes: [7, 7])
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 1600)).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1600))
        }
        try ShareFolder.writeDurably(bytes, to: #require(item.photos?.last).url(in: fixture.root))
        let peer = PhotoSharePeer(promptSupport: true, maxDimension: 320)
        let sender = try fixture.sender(peer)
        #expect(await sender.send(try sender.record([item], caller: ShareCallTests.caller))[item.id] == .sent)
        let calls = try await peer.calls()
        #expect(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish", "upload.begin", "upload.abort", "upload.begin", "upload.chunk", "upload.finish", "session.enqueue_user_message"])
        #expect(calls.filter { $0.method == "upload.abort" }.map { $0.params["upload_id"] as? String } == ["upload-2"])
        #expect(calls.filter { $0.method == "upload.finish" }.map { $0.params["upload_id"] as? String } == ["upload-1", "upload-3"])
        let parts = try #require(calls.last?.params["parts"] as? [[String: Any]])
        #expect(parts.compactMap { $0["attachment_id"] as? String } == ["upload-1", "upload-3"])
    }

    @Test(arguments: ["media_unsupported", "media_too_large", "upload_expired", "upload_sent", "upload_not_finished", "upload_not_for_prompt", "upload_not_yours", "upload_gone"])
    func promptShareRecoversAdmissionRefusalsWithANewId(_ code: String) async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let item = try Self.item(root: fixture.root)
        let peer = PhotoSharePeer(refuse: "session.enqueue_user_message", code: code, neverRan: false, promptSupport: true, refuseOnce: true)
        let sender = try fixture.sender(peer)
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        #expect(await sender.send(pending)[item.id] == .sent)
        let calls = try await peer.calls()
        let enqueues = calls.filter { $0.method == "session.enqueue_user_message" }
        try #require(enqueues.count == 2)
        #expect(enqueues[0].params["clientMessageId"] as? String == item.id)
        #expect(enqueues[1].params["clientMessageId"] as? String != item.id)
        #expect(enqueues[0].head != enqueues[1].head)
        #expect((enqueues[0].params["parts"] as? [[String: Any]])?.first?["attachment_id"] as? String == "upload-1")
        let places = calls.filter { $0.method == "upload.place" }
        if code == "media_unsupported" || code == "media_too_large" {
            try #require(places.count == 1)
            #expect(places[0].params["upload_id"] as? String == "upload-1")
            #expect(enqueues[1].params["text"] as? String == item.text + "\n\nUploaded file: /uploads/1/photo.jpg")
            #expect(calls.filter { $0.method == "upload.begin" }.count == 1)
        } else {
            #expect(places.isEmpty)
            #expect(calls.filter { $0.method == "upload.begin" }.count == 2)
            #expect((enqueues[1].params["parts"] != nil) == (code == "upload_expired"))
        }
        #expect(SharePending.loadAll(from: fixture.root).isEmpty)
        #expect(ShareDeliveredPhotos.load(from: fixture.root).count == 1)
        #expect((try? item.photos?.first?.read(in: fixture.root)) != nil)
    }

    @Test func captionlessShareWithUnknownMediaOnlyTriesThePromptBeforePlacing() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var item = try Self.item(root: fixture.root)
        item.text = ""
        let peer = PhotoSharePeer(refuse: "session.enqueue_user_message", code: "files_need_text", neverRan: false,
                                  promptSupport: true, refuseOnce: true)
        let sender = try fixture.sender(peer)
        #expect(await sender.send(try sender.record([item], caller: ShareCallTests.caller))[item.id] == .sent)
        let calls = try await peer.calls()
        try #require(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish",
                                           "session.enqueue_user_message", "upload.place", "session.enqueue_user_message"])
        #expect(calls[0].params["prompt"] as? Bool == true)
        #expect(calls[3].params["text"] as? String == "")
        #expect(calls[3].params["clientMessageId"] as? String == item.id)
        let parts = try #require(calls[3].params["parts"] as? [[String: String]])
        let filename = try SharePhotoUpload.filename(shareID: item.id, index: 0)
        #expect(parts == [["type": "file", "attachment_id": "upload-1", "mime": "image/jpeg",
                           "filename": filename]])
        #expect(calls[4].params["upload_id"] as? String == "upload-1")
        #expect(calls[5].params["text"] as? String == "Uploaded file: /uploads/1/photo.jpg")
        #expect(calls[5].params["parts"] == nil)
        let wireID = try #require(calls[5].params["clientMessageId"] as? String)
        #expect(wireID != item.id)
        #expect(ShareDeliveredPhotos.load(from: fixture.root).first?.clientMessageID == wireID)
    }

    @MainActor @Test func captionlessPromptSharePlacesAndAppKeepsThePhotoBeforeDeletingTheShareCopy() async throws {
        let fixture = try await Self.fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var item = try Self.item(root: fixture.root)
        item.text = ""
        let peer = PhotoSharePeer(promptSupport: true, mediaOnly: false)
        let sender = try fixture.sender(peer)
        #expect(await sender.send(try sender.record([item], caller: ShareCallTests.caller))[item.id] == .sent)
        let calls = try await peer.calls()
        #expect(calls.map(\.method) == ["upload.begin", "upload.chunk", "upload.finish", "upload.place", "session.enqueue_user_message"])
        #expect(calls.first?.params["prompt"] as? Bool == true)
        #expect(calls.last?.params["text"] as? String == "Uploaded file: /uploads/1/photo.jpg")
        #expect(calls.last?.params["parts"] == nil)
        #expect(ShareDeliveredPhotos.load(from: fixture.root).count == 1)
        let store = SentMessageStore(directory: fixture.root.appendingPathComponent("Sent"))
        let outbox = MessageOutbox()
        defer { outbox.stop() }
        let importer = ShareInboxImporter(root: fixture.root, outbox: outbox, store: store, client: { _ in nil },
            onShareRefused: { Issue.record("Unexpected share refusal: \($0)") })
        await importer.drain()
        #expect(ShareDeliveredPhotos.load(from: fixture.root).isEmpty)
        guard case .agent(_, let session, _, _) = item.target else { Issue.record("Expected an agent"); return }
        let record = try #require(await store.messages(forSession: session).first)
        #expect(record.id == item.id && record.deliveredAt != nil)
        #expect(record.attachments.count == 1)
        #expect(record.uploadedPaths == nil)
        #expect(await SentPhotoStore.shared.bytes(message: item.id, index: 0) == Data(repeating: 1, count: 7))
    }
}

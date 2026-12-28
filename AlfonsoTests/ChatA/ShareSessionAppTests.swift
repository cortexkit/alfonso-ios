import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The app's side of share sessions: what the Send to page shows after Send,
/// the shares the app lists because they may have arrived, the recovery of
/// a hand-off the share sheet didn't finish, and the share directory's
/// refreshes.
@MainActor
@Suite(.serialized)
struct ShareSessionAppTests: AsyncPredicateTestWaits {
    private static let session = "ses_chat"

    private func outbox(persistence: OutboxPersistence? = nil) -> MessageOutbox {
        MessageOutbox(persistence: persistence,
                      retryInterval: .seconds(60))
    }

    private func importer(
        root: URL, outbox: MessageOutbox, store: SentMessageStore, rooms: UnknownRoomShares,
        client: ShareRoomsClient = ShareRoomsClient(), sender: ScriptedSender, now: Date = Date()
    ) -> ShareInboxImporter {
        ShareInboxImporter(
            root: root, outbox: outbox, store: store, unknownRooms: rooms,
            client: { $0 == "k1" ? client : nil },
            makeSender: { _, _ in sender },
            onShareRefused: { _ in },
            now: { now })
    }

    private func rooms() -> UnknownRoomShares {
        UnknownRoomShares(file: ShareCallTestsHelpers.folder("unknown-rooms").appendingPathComponent("list.json"))
    }


    // MARK: The Send to page

    @Test func afterSendEachTargetShowsOneLine() throws {
        let root = ShareCallTestsHelpers.folder("share-page")
        defer { try? FileManager.default.removeItem(at: root) }
        try ShareTargets(
            agents: [
                .init(agentId: "a1", name: "CORAL", computer: "k1", computerName: "home", session: "s1", harness: nil),
                .init(agentId: "a2", name: "ALE", computer: "k1", computerName: "home", session: "s2", harness: nil),
            ],
            rooms: [.init(roomId: "r1", title: "notices", computer: "k1", computerName: "home")],
            namesComputers: false
        ).save(to: root)
        let sheet = ShareSheetModel(content: SharedContent(link: nil, title: nil, text: "Hello"), root: root)
        let room = ShareTargets.Room(roomId: "r1", title: "notices", computer: "k1", computerName: "home").id
        for id in ["a1", "a2", room] { sheet.toggle(id) }
        let shares = sheet.plannedShares()
        #expect(shares.allSatisfy { FedShareCodec.isCanonicalShareID($0.item.id) })
        #expect(sheet.resultLine(for: "a1") == nil)

        sheet.sendingStarted()
        #expect(sheet.sendTitle == "Send")
        #expect(!sheet.canSend)
        sheet.finish(shares, results: [shares[0].item.id: .sent, shares[1].item.id: .willSend])

        #expect(sheet.resultLine(for: "a1") == "Sent")
        #expect(sheet.resultLine(for: "a2") == "Sends when you open Alfonso")
        // No settled answer: the page can't say it didn't arrive.
        #expect(sheet.resultLine(for: room) == "May have arrived; check in Alfonso")
        #expect(sheet.sendTitle == "Done")
        #expect(!sheet.canPick("a1"))
        sheet.toggle("a1")
        #expect(sheet.isPicked("a1"), "a target changed after Send")
    }

    @Test func theResultLinesAreWordedForThePerson() {
        #expect(ShareSendResult.sent.line == "Sent")
        #expect(ShareSendResult.willSend.line == "Alfonso will send it")
        #expect(ShareSendResult.mayHaveArrived.line == "May have arrived; check in Alfonso")
    }

    // MARK: Shares that may have arrived

    @Test func anAgentShareThatMayHaveArrivedIsHeldWithEditAndDeleteAndNeverSent() async throws {
        let root = ShareCallTestsHelpers.folder("share-unknown-agent")
        defer { try? FileManager.default.removeItem(at: root) }
        let item = ShareCallTestsHelpers.agentShare()
        try SharePending(item: item, request: nil, state: .mayHaveArrived).save(to: root)
        let sender = ScriptedSender([])
        let store = SentMessageStore(directory: ShareCallTestsHelpers.folder("share-records"))
        let box = outbox()
        await importer(root: root, outbox: box, store: store, rooms: rooms(), sender: sender).drain()

        #expect(SharePending.loadAll(from: root).isEmpty)
        let problem = try #require(box.visibleProblem(for: item.id))
        #expect(problem.kind == .uncertain)
        #expect(problem.title == "May have arrived")
        #expect(!problem.explanation.contains("Mac"))
        #expect(!box.allowsSendingAgain(recordID: item.id))
        #expect(SendProblemCard.ActionKind.offered(for: problem.kind, sendingAgainAllowed: false) == [.edit, .delete])
        #expect(await store.messages(forSession: "ses_chat").map(\.id) == [item.id])

        box.sendAgain(recordID: item.id)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await sender.sent.isEmpty, "a share that may have arrived was sent again")
        // Edit takes the words out for a new message.
        #expect(await box.takeForEditing(recordID: item.id)?.text == item.text)
        #expect(!box.holds(recordID: item.id))
        withExtendedLifetime(box) {}
    }

    @Test func anOrdinaryMessageThatMayHaveArrivedStillOffersSendAgain() {
        #expect(SendProblemCard.ActionKind.offered(for: .uncertain, sendingAgainAllowed: true) == [.sendAgain, .delete])
        #expect(SendProblemCard.ActionKind.offered(for: .refused, sendingAgainAllowed: false) == [.edit, .delete])
        #expect(SendProblemCard.ActionKind.offered(for: .waiting, sendingAgainAllowed: false) == [.tryNow, .delete])
    }

    @Test func aHeldShareStaysUnsendableAfterARelaunch() async throws {
        let folder = ShareCallTestsHelpers.folder("share-outbox-disk")
        defer { try? FileManager.default.removeItem(at: folder) }
        let persistence = OutboxPersistence(directory: folder)
        let store = SentMessageStore(directory: ShareCallTestsHelpers.folder("share-records"))
        let record = SentMessage(id: FedShareCodec.mintShareID(), text: "Shared", sentAt: Date())
        await outbox(persistence: persistence).adoptUnknownShare(
            record: record, session: Self.session, computer: "k1", store: store)

        let sender = ScriptedSender([])
        let relaunched = outbox()
        await relaunched.start(persistence: persistence) { _, _ in sender }
        #expect(relaunched.visibleProblem(for: record.id)?.kind == .uncertain)
        #expect(!relaunched.allowsSendingAgain(recordID: record.id))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await sender.sent.isEmpty)
        relaunched.stop()
    }

    @Test func aShareConfirmedByTheTranscriptDoesNotReappearAfterRelaunch() async throws {
        let folder = ShareCallTestsHelpers.folder("share-confirmed-transcript")
        defer { try? FileManager.default.removeItem(at: folder) }
        let persistence = OutboxPersistence(directory: folder.appendingPathComponent("outbox"))
        let store = SentMessageStore(directory: folder.appendingPathComponent("records"))
        let item = ShareCallTestsHelpers.agentShare()
        let record = SentMessage(id: item.id, text: item.text, sentAt: item.createdAt)
        let first = outbox(persistence: persistence)
        defer { first.stop() }
        try #require(await first.adoptUnknownShare(record: record, session: Self.session, computer: "k1", store: store))
        #expect(first.visibleProblem(for: item.id)?.kind == .uncertain)

        first.conversationShows(recordIDs: [item.id], in: Self.session)
        await first.flushPersistenceForTesting()
        #expect(!first.holds(recordID: item.id))
        let stored = try #require(await persistence.loadAll().first?.message)
        #expect(stored.phase == .consumed)
        #expect(stored.text.isEmpty)
        #expect(stored.attachments.isEmpty)

        let sender = ScriptedSender([])
        let relaunched = outbox()
        defer { relaunched.stop() }
        await relaunched.start(persistence: persistence, store: store) { _, _ in sender }
        #expect(relaunched.visibleProblem(for: item.id) == nil)
        #expect(!relaunched.holds(recordID: item.id))
        #expect(relaunched.shareAlreadyAdopted(item.id))

        try item.save(to: folder)
        await importer(root: folder, outbox: relaunched, store: store, rooms: rooms(), sender: sender).drain()
        #expect(ShareInboxItem.loadAll(from: folder).isEmpty)
        #expect(!relaunched.holds(recordID: item.id))
        #expect(await sender.sent.isEmpty)
        #expect(await store.messages(forSession: Self.session).map(\.id) == [item.id])
    }

    @Test func anEmptyInboxClearsCompletedShareTombstoneFolders() async throws {
        let root = ShareCallTestsHelpers.folder("share-tombstone-prune")
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = root.appendingPathComponent("outbox")
        let persistence = OutboxPersistence(directory: disk)
        let store = SentMessageStore(directory: root.appendingPathComponent("records"))
        let sender = ScriptedSender([])
        let box = outbox(persistence: persistence)
        defer { box.stop() }
        let record = SentMessage(id: FedShareCodec.mintShareID(), text: "Withdrawn")
        try #require(await box.adoptUnknownShare(record: record, session: Self.session, computer: "k1", store: store))
        try #require(await box.delete(recordID: record.id))
        let consumed = OutboxPersistence.Stored(recordID: FedShareCodec.mintShareID(), session: Self.session, text: "",
            createdAt: Date(), attachments: [], phase: .consumed, problem: nil, mayHaveArrived: nil, importedShare: true)
        try #require(await persistence.save(consumed, attachments: []) != nil)
        let before = try FileManager.default.contentsOfDirectory(atPath: disk.path)
        #expect(before.count == 2)

        await importer(root: root, outbox: box, store: store, rooms: rooms(), sender: sender).drain()
        #expect(try FileManager.default.contentsOfDirectory(atPath: disk.path).isEmpty)
        #expect(await store.messages(forSession: Self.session).isEmpty)
    }

    @Test func cleanupPreservesTheTombstoneWhileAnInboxFileStillExists() async throws {
        let root = ShareCallTestsHelpers.folder("share-unreadable-inbox")
        defer { try? FileManager.default.removeItem(at: root) }
        let persistence = OutboxPersistence(directory: root.appendingPathComponent("outbox"))
        let store = SentMessageStore(directory: root.appendingPathComponent("records"))
        let id = FedShareCodec.mintShareID()
        let consumed = OutboxPersistence.Stored(recordID: id, session: Self.session, text: "", createdAt: Date(),
            attachments: [], phase: .consumed, problem: nil, mayHaveArrived: nil, importedShare: true)
        try #require(await persistence.save(consumed, attachments: []) != nil)
        try ShareFolder.write(Data("unreadable".utf8), to: ShareInboxItem.file(id: id, in: root))
        let box = outbox(persistence: persistence)
        defer { box.stop() }
        let pass = importer(root: root, outbox: box, store: store, rooms: rooms(), sender: ScriptedSender([]))

        await pass.drain()
        #expect(await persistence.loadAll().map(\.message.recordID) == [id])
        ShareInboxItem.remove(id: id, from: root)
        await pass.drain()
        #expect(await persistence.loadAll().isEmpty)
    }

    @Test func cleanupKeepsAWithdrawalUntilTheEchoCanBeRemoved() async throws {
        let root = ShareCallTestsHelpers.folder("share-incomplete-withdrawal")
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = root.appendingPathComponent("outbox")
        let records = root.appendingPathComponent("records")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: records)
        let persistence = OutboxPersistence(directory: disk)
        let id = FedShareCodec.mintShareID()
        let withdrawn = OutboxPersistence.Stored(recordID: id, session: Self.session, text: "", createdAt: Date(),
            attachments: [], phase: .withdrawn, problem: nil, mayHaveArrived: nil, importedShare: true)
        try #require(await persistence.save(withdrawn, attachments: []) != nil)
        let sender = ScriptedSender([])
        let brokenStore = SentMessageStore(directory: records)
        let first = outbox()
        defer { first.stop() }
        await first.start(persistence: persistence, store: brokenStore) { _, _ in sender }
        await importer(root: root, outbox: first, store: brokenStore, rooms: rooms(), sender: sender).drain()
        #expect(await persistence.loadAll().first?.message.phase == .withdrawn)
        #expect(!first.holds(recordID: id))

        try FileManager.default.removeItem(at: records)
        let fixedStore = SentMessageStore(directory: records)
        let reopened = outbox()
        defer { reopened.stop() }
        await reopened.start(persistence: persistence, store: fixedStore) { _, _ in sender }
        await importer(root: root, outbox: reopened, store: fixedStore, rooms: rooms(), sender: sender).drain()
        #expect(try FileManager.default.contentsOfDirectory(atPath: disk.path).isEmpty)
        #expect(!reopened.holds(recordID: id))
    }

    @Test func aRoomShareThatMayHaveArrivedIsListedForItsRoomAndNeverPosted() async throws {
        let root = ShareCallTestsHelpers.folder("share-unknown-room")
        defer { try? FileManager.default.removeItem(at: root) }
        let item = ShareCallTestsHelpers.roomShare()
        try SharePending(item: item, request: nil, state: .mayHaveArrived).save(to: root)
        let client = ShareRoomsClient()
        let list = rooms()
        await importer(root: root, outbox: outbox(), store: SentMessageStore(directory: ShareCallTestsHelpers.folder("r")),
                       rooms: list, client: client, sender: ScriptedSender([])).drain()
        #expect(client.posts.isEmpty, "a room share that may have arrived was posted again")
        let listed = list.shares(inRoom: "room_1", computer: "k1")
        #expect(listed.map(\.shareId) == [item.id])
        #expect(listed.map(\.sendId) == [item.id])
        #expect(listed.first?.problem.kind == .uncertain)
        #expect(SharePending.loadAll(from: root).isEmpty)
    }

    @Test func theUnknownRoomShareListIsKeptOnDiskAndEditedOrDeleted() throws {
        let file = ShareCallTestsHelpers.folder("unknown-rooms").appendingPathComponent("list.json")
        let list = UnknownRoomShares(file: file)
        func share(_ id: String, room: String) -> UnknownRoomShares.Share {
            UnknownRoomShares.Share(shareId: id, roomId: room, computer: "k1", text: "words \(id)", sendId: id,
                                    sharedAt: Date(), problem: .shareMayHaveArrived(since: Date()))
        }
        try list.add(share("s1", room: "r1"))
        try list.add(share("s1", room: "r1"))
        try list.add(share("s2", room: "r1"))
        try list.add(share("s3", room: "r2"))
        #expect(list.shares(inRoom: "r1", computer: "k1").map(\.shareId) == ["s1", "s2"])
        #expect(list.shares(inRoom: "r1", computer: "k2").isEmpty)

        let reopened = UnknownRoomShares(file: file)
        #expect(reopened.all.map(\.shareId) == ["s1", "s2", "s3"])
        #expect(reopened.takeForEditing(shareId: "s1") == "words s1")
        #expect(reopened.takeForEditing(shareId: "s1") == nil)
        reopened.delete(shareId: "s3")
        #expect(UnknownRoomShares(file: file).all.map(\.shareId) == ["s2"])
    }

    /// An inbox share from an earlier share sheet that couldn't confirm it is
    /// listed like any share that may have arrived, even when the computer
    /// recognises repeated message ids: it is never sent again.
    @Test func anOlderUncertainInboxShareIsListedNotSent() async throws {
        let root = ShareCallTestsHelpers.folder("share-uncertain")
        defer { try? FileManager.default.removeItem(at: root) }
        var item = ShareCallTestsHelpers.agentShare(UUID().uuidString)
        item.state = .uncertain
        try item.save(to: root)
        let sender = ScriptedSender([])
        let box = outbox()
        await importer(root: root, outbox: box, store: SentMessageStore(directory: ShareCallTestsHelpers.folder("r")),
                       rooms: rooms(), sender: sender).drain()
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(!box.allowsSendingAgain(recordID: item.id))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await sender.sent.isEmpty)
        withExtendedLifetime(box) {}
    }

    // MARK: Recovering the hand-off

    @Test func aReplayedInboxItemAfterAcceptanceDoesNotSendOrAppendAgain() async throws {
        let root = ShareCallTestsHelpers.folder("share-replay-after-acceptance")
        defer { try? FileManager.default.removeItem(at: root) }
        var item = ShareCallTestsHelpers.agentShare()
        item.waitsForAgentMove = true
        try item.save(to: root)
        let persistence = OutboxPersistence(directory: root.appendingPathComponent("outbox"))
        let store = SentMessageStore(directory: root.appendingPathComponent("records"))
        let sender = ScriptedSender([])
        let first = outbox(persistence: persistence)
        defer { first.stop() }
        first.followAgentChats(resolve: { _, _ in .init(session: "destination", computer: "k2", sender: sender) },
                               refreshLocation: { _ in })
        await importer(root: root, outbox: first, store: store, rooms: rooms(), sender: sender).drain()
        try #require(await eventually {
            let phase = await persistence.loadAll().first?.message.phase
            return phase == .accepted || phase == .consumed
        })
        first.stop()
        try item.save(to: root)
        let reopened = outbox()
        defer { reopened.stop() }
        await reopened.start(persistence: persistence, store: store) { _, _ in sender }
        reopened.followAgentChats(resolve: { _, _ in
            Issue.record("An accepted share should never follow a later head")
            return .init(session: "unexpected", computer: "k2", sender: sender)
        }, refreshLocation: { _ in })
        await importer(root: root, outbox: reopened, store: store, rooms: rooms(), sender: sender).drain()
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(await sender.clientMessageIDs == [item.id])
        #expect(await store.messages(forSession: Self.session).isEmpty)
        #expect(await store.messages(forSession: "destination").map(\.id) == [item.id])
    }

    @Test func anOutboxWriteFailureLeavesTheShareInTheInbox() async throws {
        let root = ShareCallTestsHelpers.folder("share-before-durable-write")
        defer { try? FileManager.default.removeItem(at: root) }
        var item = ShareCallTestsHelpers.agentShare()
        item.waitsForAgentMove = true
        try item.save(to: root)
        let persistence = OutboxPersistence(directory: root.appendingPathComponent("outbox"), writeRecord: { _, _ in
            throw CocoaError(.fileWriteUnknown)
        })
        let store = SentMessageStore(directory: root.appendingPathComponent("records"))
        let sender = ScriptedSender([])
        let box = outbox(persistence: persistence)
        defer { box.stop() }
        await importer(root: root, outbox: box, store: store, rooms: rooms(), sender: sender).drain()
        #expect(ShareInboxItem.loadAll(from: root).map(\.id) == [item.id])
        #expect(await sender.clientMessageIDs.isEmpty)
        #expect(await store.messages(forSession: Self.session).isEmpty)
    }

    @Test func aShareRefusedWhileMovingWaitsInTheAppOutboxAndFollowsTheAgent() async throws {
        let root = ShareCallTestsHelpers.folder("share-moving-agent")
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = FedShareDirectory(directoryURL: root)
        let ledger = FedShareLedger(directoryURL: root)
        let extensionSender = ShareSender(root: root, ledger: ledger, directory: directory, session: { _, _ in [] })
        let item = ShareCallTestsHelpers.agentShare()
        let pending = try #require(extensionSender.record([item], caller: ShareCallTestsHelpers.caller).first)
        #expect(pending.request?.module == ChatRouting.readerModule)
        let refusalURL = TestFolders.fixtures
            .appendingPathComponent("phone-reader-send-moved-v2/01-send-moving.json")
        let reply = try FedShareCodec.outcome(FedFrame(type: "share_result",
            fields: ["share_id": .string(item.id), "k": .string("error")], body: Data(contentsOf: refusalURL)))
        let claim = try ShareHandOffTestsHelpers.attempt(item.id, ledger: ledger, answer: reply)
        #expect(extensionSender.settle(pending, answer: .init(shareID: item.id, claim: claim, outcome: reply)) == .willSend)
        #expect(ShareInboxItem.loadAll(from: root).first?.waitsForAgentMove == true)
        #expect(try ledger.entry(shareID: item.id)?.moved == true)

        let sender = ScriptedSender([])
        let box = outbox(persistence: OutboxPersistence(directory: root.appendingPathComponent("outbox")))
        defer { box.stop() }
        let store = SentMessageStore(directory: root.appendingPathComponent("records"))
        await importer(root: root, outbox: box, store: store, rooms: rooms(), sender: sender).drain()
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(box.visibleProblem(for: item.id)?.kind == .waitingForAgentMove)
        #expect(await sender.sent.isEmpty)
        let destination = ScriptedSender([])
        box.followAgentChats(resolve: { _, waiting in
            #expect(waiting)
            return .init(session: "new-chat", computer: "k2", sender: destination)
        }, refreshLocation: { _ in })
        try #require(await eventually { !box.holds(recordID: item.id) })
        #expect(await destination.clientMessageIDs == [item.id])
        #expect(await store.messages(forSession: Self.session).isEmpty)
        #expect(await store.messages(forSession: "new-chat").map(\.id) == [item.id])
    }

    /// The share sheet wrote the inbox file and stopped before marking the
    /// ledger: the app finishes the move and sends the share.
    @Test func anInterruptedMoveIsFinishedAndSent() async throws {
        let root = ShareCallTestsHelpers.folder("share-interrupted")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let unwritten = ShareCallTestsHelpers.agentShare()
        let refused = ShareCallTestsHelpers.agentShare()
        try ShareHandOffTestsHelpers.attempt(refused.id, ledger: ledger, answer: ShareHandOffTestsHelpers.neverRan)
        try unwritten.save(to: root)
        try refused.save(to: root)
        let sender = ScriptedSender([])
        let box = outbox()
        await importer(root: root, outbox: box, store: SentMessageStore(directory: ShareCallTestsHelpers.folder("r")),
                       rooms: rooms(), sender: sender).drain()
        #expect(await eventually { Set(await sender.clientMessageIDs) == [unwritten.id, refused.id] })
        #expect(try ledger.entry(shareID: unwritten.id)?.moved == true)
        #expect(try ledger.entry(shareID: refused.id)?.moved == true)
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        withExtendedLifetime(box) {}
    }

    /// An inbox share the ledger can't clear (it may have run, or it's older
    /// than the ledger keeps records) is listed and never sent.
    @Test func anInboxShareTheLedgerCantClearIsListedNotSent() async throws {
        let root = ShareCallTestsHelpers.folder("share-uncleared")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let unknown = ShareCallTestsHelpers.agentShare()
        try ShareHandOffTestsHelpers.attempt(unknown.id, ledger: ledger, answer: FedShareOutcome(.unknown))
        let old = ShareCallTestsHelpers.agentShare(FedShareCodec.mintShareID(now: Date().addingTimeInterval(-31 * 86_400)))
        try unknown.save(to: root)
        try old.save(to: root)
        let sender = ScriptedSender([])
        let box = outbox()
        await importer(root: root, outbox: box, store: SentMessageStore(directory: ShareCallTestsHelpers.folder("r")),
                       rooms: rooms(), sender: sender).drain()
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(box.visibleProblem(for: unknown.id)?.kind == .uncertain)
        #expect(box.visibleProblem(for: old.id)?.kind == .uncertain)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await sender.sent.isEmpty, "a share the ledger couldn't clear was sent")
        withExtendedLifetime(box) {}
    }

    /// A record the share sheet left `sending` long ago is settled from the
    /// ledger; a young one may still be sending and is left alone.
    @Test func anAbandonedRecordIsSettledFromTheLedger() async throws {
        let root = ShareCallTestsHelpers.folder("share-abandoned")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let then = Date().addingTimeInterval(-20 * 60)
        func share(at date: Date) -> ShareInboxItem {
            ShareInboxItem(id: FedShareCodec.mintShareID(now: date), createdAt: date,
                           target: .agent(agentId: "a1", session: Self.session, harness: nil, computer: "k1"),
                           text: "Shared", state: .notSent)
        }
        let unwritten = share(at: then)
        let marked = share(at: then)
        let young = share(at: Date())
        let markedClaim = try ledger.claim(marked.id)
        try ledger.markIfAbsent(marked.id, mark: ShareHandOffTestsHelpers.mark(marked.id))
        _ = markedClaim
        for item in [unwritten, marked, young] {
            try SharePending(item: item, request: nil, state: .sending).save(to: root)
        }
        let sender = ScriptedSender([])
        let box = outbox()
        await importer(root: root, outbox: box, store: SentMessageStore(directory: ShareCallTestsHelpers.folder("r")),
                       rooms: rooms(), sender: sender).drain()
        #expect(await eventually { await sender.clientMessageIDs == [unwritten.id] })
        #expect(box.visibleProblem(for: marked.id)?.kind == .uncertain)
        #expect(!box.holds(recordID: young.id))
        #expect(SharePending.loadAll(from: root).map(\.id) == [young.id])
        withExtendedLifetime(box) {}
    }

    // MARK: The share directory

    final class Writes: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[FedShareComputer]] = []
        var all: [[FedShareComputer]] { lock.withLock { stored } }
        func record(_ computers: [FedShareComputer]) { lock.withLock { stored.append(computers) } }
    }

    @Test func theDirectoryIsRewrittenWhenPairingOrLearnedFactsChange() async throws {
        let writes = Writes()
        let publisher = ShareDirectoryPublisher(update: { writes.record($0) })
        let a = HexEncoding.encode(ShareHandOffTestsHelpers.computerA)
        let b = HexEncoding.encode(ShareHandOffTestsHelpers.computerB)

        await publisher.paired([a, b])
        #expect(writes.all.count == 1)
        #expect(writes.all.last?.map(\.advertisedShareV1) == [false, false])

        let lan = try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.2", port: 9)
        await publisher.learned(.init(lan: [lan], advertisedShareV1: true), forComputer: a)
        #expect(writes.all.count == 2, "a new session's facts didn't refresh the directory")
        #expect(writes.all.last?.first { $0.publicKey == ShareHandOffTestsHelpers.computerA }?.advertisedShareV1 == true)
        #expect(writes.all.last?.first { $0.publicKey == ShareHandOffTestsHelpers.computerA }?.lanCandidates == [lan])

        // Nothing changed: nothing written.
        await publisher.learned(.init(lan: [lan], advertisedShareV1: true), forComputer: a)
        // A fact not learned this time keeps its value.
        await publisher.learned(.init(), forComputer: a)
        #expect(writes.all.count == 2)

        let wan = try FedPublicDirectCandidate(candidateID: "wan", host: "8.8.8.8", port: 10)
        await publisher.learned(.init(publicCandidates: [wan]), forComputer: a)
        #expect(writes.all.count == 3, "new candidates didn't refresh the directory")

        await publisher.paired([a])
        #expect(writes.all.count == 4)
        #expect(writes.all.last?.map(\.publicKey) == [ShareHandOffTestsHelpers.computerA], "an unpaired computer stayed")
    }

    /// The facts a publisher hands SubcFed make a snapshot the share sheet
    /// reads back, with the app's store's origin values.
    @Test func thePublishedSnapshotIsWhatTheShareSheetReads() async throws {
        let root = ShareCallTestsHelpers.folder("share-directory")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FedMemoryStateStore()
        _ = try await store.open(localPublicKey: ShareHandOffTestsHelpers.own)
        let directory = FedShareDirectory(directoryURL: root)
        let publisher = ShareDirectoryPublisher(update: {
            try await directory.update(computers: $0, ownPublicKey: ShareHandOffTestsHelpers.own, stateStore: store)
        })
        let a = HexEncoding.encode(ShareHandOffTestsHelpers.computerA)
        await publisher.paired([a])
        await publisher.learned(.init(advertisedShareV1: true), forComputer: a)
        let entry = try #require(try directory.entry(forComputerKey: ShareHandOffTestsHelpers.computerA))
        #expect(entry.advertisedShareV1)
        #expect(entry.ownPublicKey == ShareHandOffTestsHelpers.own)
    }

    /// Each session a computer's client installs tells the app to refresh
    /// that computer's share facts. A session that isn't ready lists no
    /// features from the computer, so it reads as no share support.
    @Test func anInstalledSessionAnnouncesNewShareFacts() async throws {
        let manager = try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: "", name: "home-mac"), account: FedSettings(),
            dialOverride: { try DisconnectDuringDialTestsHelpers.makeSession() })
        #expect(await manager.shareFacts().advertisedShareV1 == nil)
        _ = try await manager.ensureClientForTesting()
        var iterator = manager.shareFactsChanged.makeAsyncIterator()
        #expect(await iterator.next() != nil)
        #expect(await manager.shareFacts().advertisedShareV1 == false)
    }

    /// The share flag follows the features the computer's own hello lists
    /// (SubcFed's `peerAdvertisedFeatures`): true for Callosum's hello that
    /// lists share-v1, false for one that doesn't, false once the session is
    /// gone; and the directory snapshot the share sheet reads says the same.
    @Test func theShareFlagFollowsWhatTheComputersHelloLists() async throws {
        let hellos = try ShareV1Vectors.rows("hellos.json", "cases")
        func features(_ id: String) throws -> [String] {
            let row = try #require(hellos.first { $0["id"] as? String == id })
            return try #require((row["header"] as? [String: Any])?["features"] as? [String])
        }
        let serving = try features("computer_hello_advertising_share_v1")
        let ordinary = try features("ordinary_hello_without_session_kind")
        #expect(FedManagementClient.shareV1Advertised(inPeerFeatures: serving))
        #expect(!FedManagementClient.shareV1Advertised(inPeerFeatures: ordinary))
        #expect(!FedManagementClient.shareV1Advertised(inPeerFeatures: []))

        // A real session that has ended lists nothing.
        let ended = try DisconnectDuringDialTestsHelpers.makeSession()
        await ended.disconnect()
        #expect(await !FedManagementClient.shareV1Advertised(by: ended))

        let root = ShareCallTestsHelpers.folder("share-flag")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FedMemoryStateStore()
        _ = try await store.open(localPublicKey: ShareHandOffTestsHelpers.own)
        let directory = FedShareDirectory(directoryURL: root)
        let publisher = ShareDirectoryPublisher(update: {
            try await directory.update(computers: $0, ownPublicKey: ShareHandOffTestsHelpers.own, stateStore: store)
        })
        let a = HexEncoding.encode(ShareHandOffTestsHelpers.computerA)
        await publisher.paired([a])
        for (listed, expected) in [(serving, true), (ordinary, false), (serving, true), ([], false)] {
            await publisher.learned(
                .init(advertisedShareV1: FedManagementClient.shareV1Advertised(inPeerFeatures: listed)),
                forComputer: a)
            #expect(try directory.entry(forComputerKey: ShareHandOffTestsHelpers.computerA)?.advertisedShareV1 == expected)
        }
    }

    /// Both places the app replaces its computers' clients follow their
    /// share facts, so a pairing change and every later session refresh the
    /// directory.
    @Test func everyTransportTheAppBuildsFeedsTheShareDirectory() throws {
        let file = TestFolders.repository
            .appendingPathComponent("Alfonso/AppEnvironment.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.components(separatedBy: "followShareFacts(of: transport.computers)").count - 1 == 2)
        #expect(text.contains("for await _ in client.shareFactsChanged {"))
    }
}

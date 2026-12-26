import Foundation
import SubcFed
import UIKit

/// Takes what the share sheet left for the app in the App Group: shares to
/// send through the app's own session (the inbox), and shares that may have
/// arrived through the share sheet's own share session (`SharePending`).
///
/// A share in the inbox is sent under the id it was given there. A message
/// to an agent joins the outbox, which shows it in the agent's chat and sends
/// it in order with that conversation's other messages. A room post is sent
/// here: the computer recognises a repeat of its `sendId` for as long as the
/// room exists, so a post this session may have delivered is simply sent
/// again, and one that fails for a passing reason is tried again at the next
/// signal or activation. A share leaves the inbox only once the outbox has it
/// on disk or the computer has answered for the post.
///
/// Before any of that, the share ledger must agree the share is the app's to
/// send: its move from the share session finished, or can be finished now
/// (the share sheet stopped between writing the inbox file and marking the
/// ledger). A share the ledger can't prove never ran, or one older than the
/// ledger keeps its records, is never sent; like every share that may have
/// arrived, it is listed for the person to edit or delete: in the agent's
/// conversation through the outbox, or for a room in `UnknownRoomShares`.
@MainActor
final class ShareInboxImporter {
    /// The client of a paired computer, by its id; nil once it's unpaired.
    typealias ClientLookup = @MainActor (String) -> (any ManagementClient)?

    private let root: URL?
    private let outbox: MessageOutbox
    private let store: SentMessageStore
    private let unknownRooms: UnknownRoomShares
    /// The stores this importer was made with. An import takes a while, so its
    /// photos must go where it began.
    private let stores = AppStores.current
    private let ledger: FedShareLedger?
    private let client: ClientLookup
    private let computerName: @MainActor (String) -> String?
    private let makeSender: @MainActor (any ManagementClient, String) -> any AlfonChatSender
    /// Says a share couldn't be sent and won't be tried again.
    private let onShareRefused: @MainActor (String) -> Void
    private let now: @MainActor () -> Date
    private let uploadSender: ShareSender?
    private var uploadRetry: Task<Void, Never>?
    private var draining = false
    private var drainAgain = false
    private var importTask: Task<Void, Never>?
    private var activationObserver: NSObjectProtocol?
    private var signalObserving = false
    var deletionGate: AccountDeletionGate?

    func refuseDeletedAccount() async throws {
        guard let root else { return }
        uploadRetry?.cancel()
        await importTask?.value
        for var item in ShareInboxItem.loadAll(from: root) where item.state != .accountDeleted {
            item.state = .accountDeleted
            try item.save(to: root)
        }
        for var pending in SharePending.loadAll(from: root) where pending.item.state != .accountDeleted {
            pending.item.state = .accountDeleted
            pending.state = .refused
            try pending.save(to: root)
        }
    }

    init(
        root: URL?, outbox: MessageOutbox = .shared, store: SentMessageStore = .shared,
        unknownRooms: UnknownRoomShares = .shared,
        client: @escaping ClientLookup,
        computerName: @escaping @MainActor (String) -> String? = { _ in nil },
        makeSender: @escaping @MainActor (any ManagementClient, String) -> any AlfonChatSender = {
            LiveAlfonChatSender(client: $0, session: $1)
        },
        onShareRefused: @escaping @MainActor (String) -> Void,
        now: @escaping @MainActor () -> Date = { Date() },
        uploadSender: ShareSender? = nil
    ) {
        self.root = root
        self.outbox = outbox
        self.store = store
        self.unknownRooms = unknownRooms
        // The same library-owned file, in the same folder, the share sheet uses.
        self.ledger = root.map { FedShareLedger(directoryURL: $0) }
        self.client = client
        self.computerName = computerName
        self.makeSender = makeSender
        self.onShareRefused = onShareRefused
        self.now = now
        self.uploadSender = uploadSender ?? root.flatMap { ShareSender.live(root: $0, keyStore: AppStores.current.keychain.phoneKeys()) }
    }

    /// Takes the shares waiting now, then follows the share sheet's signal and
    /// every return to the foreground. Called once, after the outbox has
    /// started.
    func start() {
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.importNow() }
            }
        }
        if !signalObserving {
            signalObserving = true
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                { _, observer, _, _, _ in
                    guard let observer else { return }
                    let importer = Unmanaged<ShareInboxImporter>.fromOpaque(observer).takeUnretainedValue()
                    Task { @MainActor in importer.importNow() }
                },
                ShareInboxSignal.name as CFString, nil, .deliverImmediately)
        }
        importNow()
    }

    /// Sends what the inbox holds. A call while a pass runs makes one more
    /// pass after it, so a share left meanwhile is never missed.
    func importNow() {
        guard deletionGate?.isDeleted != true else { return }
        guard !draining else {
            drainAgain = true
            return
        }
        draining = true
        // The share ledger's lock is a file lock in the App Group: iOS ends a
        // suspended app that holds one, so the pass holds background time.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Take shares")
        importTask = Task { @MainActor in
            await drain()
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            draining = false
            importTask = nil
            if drainAgain {
                drainAgain = false
                importNow()
            }
        }
    }

    /// One pass: first what the share sheet's own session left, then the
    /// inbox, oldest share first. For tests, which await it.
    func drain() async {
        guard let root, deletionGate?.isDeleted != true else { return }
        let held = (ShareInboxItem.loadAll(from: root) + SharePending.loadAll(from: root).map(\.item))
            .filter { $0.state == .accountDeleted || deletionGate?.refusesShare(createdAt: $0.createdAt) == true }
        SharePhoto.prune(root: root, now: now(), preserving: Set(held.flatMap { ($0.photos ?? []).map(\.file) }))
        ShareFile.prune(root: root, now: now(), preserving: Set(held.flatMap {
            ($0.files ?? []).compactMap { try? $0.url(in: root).lastPathComponent }
        }))
        await takePending(from: root)
        await takeDeliveredPhotos(from: root)
        if let ledger, held.isEmpty { try? await ledger.pruneUploadPayloads() }
        uploadRetry?.cancel()
        if SharePending.loadAll(from: root).contains(where: { $0.upload != nil && $0.state == .sending }) {
            uploadRetry = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(40)) } catch { return }
                guard UIApplication.shared.applicationState == .active else { return }
                self?.importNow()
            }
        }
        for item in ShareInboxItem.loadAll(from: root) where item.state != .accountDeleted {
            guard deletionGate?.isDeleted != true else { return }
            if deletionGate?.refusesShare(createdAt: item.createdAt) == true {
                var refused = item
                refused.state = .accountDeleted
                if (try? refused.save(to: root)) != nil { onShareRefused(ShareSendResult.refused.line) }
                continue
            }
            switch await handOff(of: item) {
            case .ours:
                await send(item, root: root)
            case .mayHaveArrived:
                if await listMayHaveArrived(item) { ShareInboxItem.remove(id: item.id, from: root) }
            case .undecided:
                // The ledger couldn't be read: neither sent nor listed, so it
                // is decided at the next pass.
                continue
            }
        }
        if let remaining = shareHandoffIDs(in: root) {
            await outbox.finishShareImport(keeping: remaining)
        }
    }

    private func shareHandoffIDs(in root: URL) -> Set<String>? {
        var ids: Set<String> = []
        for folder in [ShareInboxItem.folder(in: root), SharePending.folder(in: root), ShareDeliveredPhotos.folder(root)] {
            do {
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                // An unreadable share still owns its ID until its file disappears.
                for file in files where file.pathExtension == "json" {
                    ids.insert(file.deletingPathExtension().lastPathComponent)
                }
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                continue
            } catch {
                return nil
            }
        }
        return ids
    }

    /// Whether an inbox share is the app's to send.
    private enum HandOff: Sendable {
        case ours, mayHaveArrived, undecided
    }

    private func handOff(of item: ShareInboxItem) async -> HandOff {
        // Written by an earlier share sheet for a share it couldn't confirm.
        if item.state == .uncertain { return .mayHaveArrived }
        // An id that isn't a share-session id was written by a share sheet
        // that had no share session, so it never travelled as a share.
        guard FedShareCodec.isCanonicalShareID(item.id) else { return .ours }
        guard let ledger else { return .undecided }
        do {
            return try await ShareStoreWork.runThrowing {
                try ledger.withLedgerLock { transaction -> HandOff in
                    let entry = try transaction.entry(shareID: item.id)
                    if entry?.moved == true { return .ours }
                    // The inbox file exists but the ledger wasn't marked: the share
                    // sheet stopped inside the move. The file was written only
                    // after the ledger allowed the move under its newest claim, and
                    // no other attempt reuses a share's id, so the same check
                    // finishes the move now. An expired share fails it.
                    let claim = entry?.claim
                    guard try transaction.mayMoveToOutbox(item.id, claim: claim) else { return .mayHaveArrived }
                    try transaction.markMoved(item.id, claim: claim)
                    return .ours
                }
            }
        } catch {
            return .undecided
        }
    }

    /// Settles the share sheet's records: lists each share that may have
    /// arrived, and settles a record the share sheet abandoned mid-send from
    /// the ledger. A record still young may be one the share sheet is
    /// sending now, so it is left alone.
    private func takePending(from root: URL) async {
        for pending in SharePending.loadAll(from: root) {
            guard deletionGate?.isDeleted != true else { return }
            if pending.item.state == .accountDeleted { continue }
            if deletionGate?.refusesShare(createdAt: pending.item.createdAt) == true {
                var refused = pending
                refused.item.state = .accountDeleted
                refused.state = .refused
                if (try? refused.save(to: root)) != nil { onShareRefused(ShareSendResult.refused.line) }
                continue
            }
            if pending.upload != nil, pending.state == .sending {
                if let uploadSender {
                    let result = await uploadSender.send([pending])[pending.id]
                    if result == .refused { onShareRefused(ShareSendResult.refused.line) }
                    if result == .mayHaveArrived {
                        var uncertain = pending
                        uncertain.state = .mayHaveArrived
                        try? uncertain.save(to: root)
                        if await listMayHaveArrived(uncertain.item) { SharePending.remove(id: uncertain.id, from: root) }
                    }
                }
                continue
            }
            switch pending.state {
            case .refused:
                continue
            case .mayHaveArrived:
                if await listMayHaveArrived(pending.item) { SharePending.remove(id: pending.id, from: root) }
            case .sending:
                guard now().timeIntervalSince(pending.item.createdAt) > ShareSender.abandonedAfter,
                      let ledger
                else { continue }
                // No answer is in hand, so only a share never claimed or
                // marked by a share session moves to the inbox, where this
                // pass then sends it.
                do {
                    let moved = try await ShareStoreWork.runThrowing {
                        try ShareHandOff.moveToInbox(pending.item, claim: nil, ledger: ledger, root: root)
                    }
                    if moved {
                        SharePending.remove(id: pending.id, from: root)
                    } else if await listMayHaveArrived(pending.item) {
                        SharePending.remove(id: pending.id, from: root)
                    }
                } catch {
                    // The ledger couldn't be read; decided at the next pass.
                    continue
                }
            }
        }
    }

    private func takeDeliveredPhotos(from root: URL) async {
        for delivered in ShareDeliveredPhotos.load(from: root) {
            guard case let .agent(_, session, _, computer) = delivered.item.target else { continue }
            var record = SentMessage(id: delivered.item.id, text: delivered.item.text, sentAt: delivered.item.createdAt)
            record.clientMessageID = delivered.clientMessageID
            record.uploadedPaths = delivered.uploadedPaths
            do {
                for (index, photo) in (delivered.item.photos ?? []).enumerated() {
                    let bytes = try photo.read(in: root)
                    await stores.sentPhotos.keep(bytes, message: delivered.clientMessageID, index: index)
                    await stores.sentPhotos.keep(bytes, message: delivered.item.id, index: index)
                    record.attachments.append(SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: bytes.count,
                        thumbnail: AttachmentPreparer.thumbnail(for: bytes, mime: "image/jpeg")))
                }
            } catch { continue }
            record.attachments += delivered.files?.map {
                Self.fileSummary(name: $0.name, mime: $0.mime, byteCount: $0.byteCount)
            } ?? (delivered.item.files ?? []).map(Self.fileSummary)
            if delivered.confirmed {
                await store.upsertShareEcho(record, forSession: session)
                await store.markDelivered(id: record.id, forSession: session)
            } else if !(await outbox.adoptUnknownShare(record: record, session: session, computer: computer, store: store)) {
                continue
            }
            delivered.remove(from: root)
            SharePhoto.remove(share: record.id, root: root)
        }
    }

    /// Lists a share that may have arrived, for the person to edit or
    /// delete. It is never sent. Returns whether it is listed on disk, so the
    /// share sheet's copy can go.
    private func listMayHaveArrived(_ item: ShareInboxItem) async -> Bool {
        switch item.target {
        case let .agent(_, session, _, computer):
            var record = SentMessage(id: item.id, text: item.text, sentAt: item.createdAt)
            if let root {
                for (index, photo) in (item.photos ?? []).enumerated() {
                    if let data = try? photo.read(in: root) {
                        await stores.sentPhotos.keep(data, message: item.id, index: index)
                        let attachment = MessageAttachment(mime: "image/jpeg", filename: photo.file, data: data)
                        record.attachments.append(SentAttachment(attachment, thumbnail: AttachmentPreparer.thumbnail(
                            for: data, mime: attachment.mime)))
                    }
                }
            }
            record.attachments += (item.files ?? []).map(Self.fileSummary)
            return await outbox.adoptUnknownShare(record: record, session: session, computer: computer, store: store)
        case let .room(roomId, computer):
            let share = UnknownRoomShares.Share(
                shareId: item.id, roomId: roomId, computer: computer, text: item.text, sendId: item.id,
                sharedAt: item.createdAt, problem: .shareMayHaveArrived(since: now()))
            return (try? unknownRooms.add(share)) != nil
        }
    }

    private func removeAdoptedShare(_ id: String, from root: URL) {
        ShareInboxItem.remove(id: id, from: root)
        SharePhoto.remove(share: id, root: root)
        ShareFile.remove(share: id, root: root)
    }

    private func send(_ item: ShareInboxItem, root: URL) async {
        guard deletionGate?.refusesShare(createdAt: item.createdAt) != true, item.state != .accountDeleted else { return }
        if case .agent = item.target, outbox.shareAlreadyAdopted(item.id) {
            removeAdoptedShare(item.id, from: root)
            return
        }
        let photos: [MessageAttachment]
        do {
            guard item.attachmentCount <= SharePhoto.maximumCount else { throw CocoaError(.fileReadCorruptFile) }
            photos = try (item.photos ?? []).map {
                MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: try $0.read(in: root))
            }
        } catch {
            // Leave the item visible to the next import, rather than turning a
            // photo-only share into an apparently successful empty message.
            onShareRefused("A shared photo couldn't be read. Open the share again to send it.")
            return
        }
        switch item.target {
        case let .agent(agentID, session, _, computer):
            let client = client(computer)
            guard client != nil || item.waitsForAgentMove == true else {
                // Its computer is no longer paired: nothing can deliver it.
                ShareInboxItem.remove(id: item.id, from: root)
                SharePhoto.remove(share: item.id, root: root)
                ShareFile.remove(share: item.id, root: root)
                onShareRefused("A share couldn't be sent: its computer is no longer paired.")
                return
            }
            let files: [MessageAttachment]
            do {
                let sources = item.files ?? []
                let urls = try sources.map { try $0.checkedURL(in: root) }
                files = zip(sources, urls).map { source, url in
                    let file = ChatAttachmentFile(url: url, byteCount: source.byteCount, sha256: source.sha256)
                    return MessageAttachment(mime: source.mime, filename: source.name, file: file, requestsPrompt: false)
                }
            } catch {
                onShareRefused("A shared file couldn't be read. Open the share again to send it.")
                return
            }
            var record = SentMessage(id: item.id, text: item.text, sentAt: item.createdAt)
            record.attachments = photos.map { SentAttachment($0, thumbnail: AttachmentPreparer.thumbnail(for: $0.data, mime: $0.mime)) }
                + (item.files ?? []).map(Self.fileSummary)
            guard await outbox.adoptShare(
                record: record, session: session, computer: computer,
                sender: client.map { makeSender($0, session) }, store: store, attachments: photos + files,
                agentID: agentID, waitsForMove: item.waitsForAgentMove == true,
                moveRefusedAt: item.moveRefusedAt) else { return }
            removeAdoptedShare(item.id, from: root)
        case let .room(roomId, computer):
            if let restriction = ShareAttachmentRoomRestriction.message(hasPhotos: !photos.isEmpty,
                                                                        hasFiles: !(item.files ?? []).isEmpty) {
                onShareRefused(restriction)
                return
            }
            guard let client = client(computer) else {
                ShareInboxItem.remove(id: item.id, from: root)
                onShareRefused("A share couldn't be posted: its computer is no longer paired.")
                return
            }
            do {
                _ = try await client.roomsPost(roomId: roomId, text: item.text, sendId: item.id)
                ShareInboxItem.remove(id: item.id, from: root)
            } catch {
                // Keep a queued room post if Prefrontal committed nothing. The
                // next drain uses the same send ID, just as for a lost reply.
                if error.storeBusyRetryDelay != nil { return }
                let problem = SendProblem.forError(error, phoneIsOnline: nil, at: now(), computerName: computerName(computer))
                // A refusal won't change on a retry. Anything else, including
                // a post this session may have delivered, is sent again later
                // under the same id, which the computer recognises.
                guard problem.kind == .refused else { return }
                ShareInboxItem.remove(id: item.id, from: root)
                onShareRefused("A share couldn't be posted in the room. \(problem.explanation)")
            }
        }
    }

    private nonisolated static func fileSummary(_ file: ShareFile) -> SentAttachment {
        fileSummary(name: file.name, mime: file.mime, byteCount: file.byteCount)
    }

    private nonisolated static func fileSummary(name: String, mime: String, byteCount: Int) -> SentAttachment {
        SentAttachment(filename: name, mime: mime, encodedByteCount: (byteCount + 2) / 3 * 4, thumbnail: nil)
    }
}

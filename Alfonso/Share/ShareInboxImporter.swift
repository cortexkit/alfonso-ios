import Foundation
import SignedKit
import SubcFed
import UIKit

/// Takes what the share sheet left for the app in the App Group, and hands it
/// to the outbox (`OutboxDriver`), which sends it or finds out whether it has
/// arrived already.
///
/// Every share keeps the id it was given in the share sheet, so nothing of it
/// can arrive twice. It leaves the App Group only once the outbox has stored
/// it, and one that is handed over twice is known there by its id.
///
/// The share ledger says which of them never left: those go like any other
/// message. One that it can't say that of may have arrived, and is handed over
/// as such, with the very bytes that the share sheet has sent.
@MainActor
final class ShareInboxImporter {
    private typealias Rules = SendingRules

    private let root: URL?
    private let outbox: OutboxDriver
    private let store: SentMessageStore
    /// The stores this importer was made with. An import takes a while, so its
    /// photos must go where it began.
    private let stores = AppStores.current
    private let ledger: FedShareLedger?
    private let isPaired: @MainActor (_ computer: String) -> Bool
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
        root: URL?, outbox: OutboxDriver, store: SentMessageStore = .shared,
        isPaired: @escaping @MainActor (_ computer: String) -> Bool,
        onShareRefused: @escaping @MainActor (String) -> Void,
        now: @escaping @MainActor () -> Date = { Date() },
        uploadSender: ShareSender? = nil
    ) {
        self.root = root
        self.outbox = outbox
        self.store = store
        // The same library-owned file, in the same folder, the share sheet uses.
        self.ledger = root.map { FedShareLedger(directoryURL: $0) }
        self.isPaired = isPaired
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
        SharePhoto.prune(root: root, now: now())
        ShareFile.prune(root: root, now: now())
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
                if await handOver(item, root: root) { remove(item.id, from: root) }
            case .mayHaveArrived:
                if await handOverUncertain(SharePending(item: item, state: .mayHaveArrived), root: root) { remove(item.id, from: root) }
            case .undecided:
                // The ledger couldn't be read, so it's decided at the next pass.
                continue
            }
        }
    }

    private func remove(_ id: String, from root: URL) {
        ShareInboxItem.remove(id: id, from: root)
        SharePending.remove(id: id, from: root)
        SharePhoto.remove(share: id, root: root)
        ShareFile.remove(share: id, root: root)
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

    /// Settles the share sheet's records: hands over each share that may have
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
                guard let uploadSender else { continue }
                let result = await uploadSender.send([pending])[pending.id]
                if result == .refused { onShareRefused(ShareSendResult.refused.line) }
                guard var left = SharePending.loadAll(from: root).first(where: { $0.id == pending.id }) else { continue }
                if result == .mayHaveArrived {
                    left.state = .mayHaveArrived
                    try? left.save(to: root)
                }
                if left.state == .mayHaveArrived, await handOverUncertain(left, root: root) { remove(left.id, from: root) }
                continue
            }
            switch pending.state {
            case .refused:
                continue
            case .mayHaveArrived:
                if await handOverUncertain(pending, root: root) { remove(pending.id, from: root) }
            case .sending:
                guard now().timeIntervalSince(pending.item.createdAt) > ShareSender.abandonedAfter,
                      let ledger
                else { continue }
                // No answer is in hand, so only a share never claimed or
                // marked by a share session moves to the inbox, where this
                // pass then hands it over.
                do {
                    let moved = try await ShareStoreWork.runThrowing {
                        try ShareHandOff.moveToInbox(pending.item, claim: nil, ledger: ledger, root: root)
                    }
                    if moved {
                        SharePending.remove(id: pending.id, from: root)
                    } else if await handOverUncertain(pending, root: root) {
                        remove(pending.id, from: root)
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
            guard case let .agent(_, session, _, _) = delivered.item.target else { continue }
            if delivered.confirmed == false {
                let uncertain = SharePending(item: delivered.item, state: .mayHaveArrived)
                guard await handOverUncertain(uncertain, root: root, id: delivered.clientMessageID) else { continue }
            } else {
                var record = SentMessage(id: delivered.clientMessageID, text: delivered.item.text, sentAt: delivered.item.createdAt)
                do {
                    for (index, photo) in (delivered.item.photos ?? []).enumerated() {
                        let bytes = try photo.read(in: root)
                        await stores.sentPhotos.keep(bytes, message: record.id, index: index)
                        record.attachments.append(Self.photoSummary(bytes))
                    }
                } catch { continue }
                record.attachments += (delivered.files ?? []).map { Self.fileSummary(name: $0.name, mime: $0.mime, byteCount: $0.byteCount) }
                await store.keep(record, forSession: session)
            }
            delivered.remove(from: root)
            SharePhoto.remove(share: delivered.item.id, root: root)
        }
    }

    // MARK: Into the outbox

    /// The files of a share that are on the disk.
    private struct Found {
        var files: [MessageAttachment] = []
        /// Some are gone or damaged, and won't come back.
        var isIncomplete = false
    }

    /// Nil for a file that is gone or damaged. Throws when it's there and can't be read just now: the share waits for a later pass then,
    /// because without the file it would be another message.
    private static func whole(_ url: URL?, _ read: () throws -> MessageAttachment) throws -> MessageAttachment? {
        do { return try read() } catch {
            // What `SharePhoto` and `ShareFile` say of one whose size isn't right.
            if (error as? CocoaError)?.code == .fileReadCorruptFile { return nil }
            guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
            throw error
        }
    }

    private static func find(_ item: ShareInboxItem, in root: URL) throws -> Found {
        let photos = try (item.photos ?? []).map { photo in
            try whole(try? photo.url(in: root)) { MessageAttachment(mime: "image/jpeg", filename: "photo.jpg", data: try photo.read(in: root)) }
        }
        let files = photos + (try (item.files ?? []).map { file in try whole(try? file.url(in: root)) { try attachment(file, in: root) } })
        return Found(files: files.compactMap(\.self), isIncomplete: files.contains { $0 == nil })
    }

    /// A share that surely never left. False leaves it for a later pass.
    private func handOver(_ item: ShareInboxItem, root: URL) async -> Bool {
        guard let found = try? Self.find(item, in: root) else { return false }
        let home = item.target.computer
        // The outbox takes the share in any case. It finds the computer that a Fonso is on now, and if the share can't be sent, it says so
        // in the chat.
        if item.target.isRoom, !isPaired(home) { onShareRefused(String(localized: .Share.shareRoomUnpaired)) }
        let written = Self.milliseconds(item.createdAt)
        if item.target.isRoom, let restriction = ShareAttachmentRoomRestriction.message(
            hasPhotos: item.photos?.isEmpty == false, hasFiles: item.files?.isEmpty == false) {
            onShareRefused(restriction)
            // A room takes no files, and the person still has the originals. The words stand in the room with a way to edit them.
            guard !item.text.isEmpty else { return true }
            return await take(item, id: item.id, files: [], was: .stopped(why: .invalid, code: nil, since: written, again: .no, left: nil))
        }
        guard !found.isIncomplete, item.attachmentCount <= SharePhoto.maximumCount else {
            // Without them it's another message than the person has sent. It stands in the chat with what is left, and says that a file is gone.
            return await take(item, id: item.id, files: found.files,
                              was: .stopped(why: .file(.lost), code: nil, since: written, again: .no, left: nil))
        }
        return await take(item, id: item.id, files: found.files, was: .neverLeft(home: home, refused: nil))
    }

    /// A share that may have arrived. It's repeated only with the very bytes
    /// and words that the share sheet has sent; without them it stops, and the
    /// person sees it beside its Fonso or in its room.
    private func handOverUncertain(_ share: SharePending, root: URL, id: String? = nil) async -> Bool {
        let item = share.item, id = id ?? share.upload?.wireMessageID(for: item) ?? item.id
        let written = Self.milliseconds(item.createdAt), door = Self.door(of: item.target, route: item.route)
        guard let found = try? Self.find(item, in: root) else { return false }
        func stopped() async -> Bool {
            await take(item, id: id, files: item.target.isRoom ? [] : found.files,
                       was: .stopped(why: .mayHaveArrived, code: nil, since: written, again: .no, left: door))
        }
        guard let door else { return await stopped() }
        guard let upload = share.upload else {
            guard item.attachmentCount == 0 else { return await stopped() }
            return await take(item, id: id, files: [], was: .mayHaveLeft(door: door, firstAt: written, given: []))
        }
        guard let given = share.given, given.count == upload.photos.count else { return await stopped() }
        guard let files = try? upload.photos.enumerated().map({ index, file in
            try Self.whole(try? file.url(in: root)) { try Self.sent(file, at: index, of: item, in: root) }
        }) else { return false }
        let sent = files.compactMap(\.self)
        guard sent.count == files.count else { return await stopped() }
        let parts = zip(given, sent).compactMap { reference, file -> Rules.Part? in
            if let path = reference.path { return .path(path) }
            return reference.attachmentID.map { .attachment(id: $0, name: file.filename, mime: file.mime) }
        }
        guard parts.count == sent.count else { return await stopped() }
        return await take(item, id: id, files: sent, was: .mayHaveLeft(door: door, firstAt: written, given: parts))
    }

    /// Whether the outbox has it now, or had it already.
    private func take(_ item: ShareInboxItem, id: String, files: [MessageAttachment], was: Rules.Was) async -> Bool {
        let to: Rules.To = switch item.target {
        case let .agent(agentID, _, _, _): .fonso(fonso: agentID, mode: .steer)
        case let .room(room, computer): .room(room: .init(computer: computer, room: room), urgent: false, answers: nil)
        }
        let look = SentLook(attachments: files.map {
            $0.file == nil ? Self.photoSummary($0.data) : Self.fileSummary(name: $0.filename, mime: $0.mime, byteCount: $0.byteCount)
        })
        for (index, file) in files.enumerated() where file.file == nil {
            await stores.sentPhotos.keep(file.data, message: id, index: index)
        }
        let stored = await MessageAttachment.toStore(files)
        let answer = await outbox.takeIn(
            .init(id: id, firstID: nil, to: to, text: item.text, files: stored.map(\.rules), written: Self.milliseconds(item.createdAt), was: was),
            from: .init(files: stored.map(\.new), about: files.isEmpty ? nil : try? JSONEncoder().encode(look)))
        switch answer {
        case .done, .hasArrived: return true
        default: return false
        }
    }

    private static func attachment(_ file: ShareFile, in root: URL) throws -> MessageAttachment {
        MessageAttachment(mime: file.mime, filename: file.name, file: ChatAttachmentFile(
            url: try file.checkedURL(in: root), byteCount: file.byteCount, sha256: file.sha256), requestsPrompt: false)
    }

    /// A file as the share sheet has sent it: a photo that it had to make
    /// smaller is the smaller one.
    private static func sent(_ file: SharePhotoUpload.Attachment, at index: Int, of item: ShareInboxItem, in root: URL) throws -> MessageAttachment {
        if let file = file.file { return try attachment(file, in: root) }
        guard let source = file.source else { throw CocoaError(.fileReadCorruptFile) }
        return MessageAttachment(mime: "image/jpeg", filename: try SharePhotoUpload.filename(shareID: item.id, index: index),
                                 data: try source.read(in: root))
    }

    private static func door(of target: ShareInboxItem.Target, route: ShareTargets.Route?) -> Rules.Door? {
        switch target {
        case let .agent(_, session, harness, computer):
            (route?.harness ?? harness).map { .chat(.init(computer: computer, harness: $0, session: session)) }
        case let .room(room, computer): .room(.init(computer: computer, room: room))
        }
    }

    private static func milliseconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    private static func photoSummary(_ bytes: Data) -> SentAttachment {
        SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: bytes.count,
                       thumbnail: AttachmentPreparer.thumbnail(for: bytes, mime: "image/jpeg"))
    }

    private static func fileSummary(name: String, mime: String, byteCount: Int) -> SentAttachment {
        SentAttachment(filename: name, mime: mime, encodedByteCount: (byteCount + 2) / 3 * 4, thumbnail: nil)
    }
}

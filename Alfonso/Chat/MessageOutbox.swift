import CryptoKit
import Foundation
import Synchronization
import UIKit

/// Sends the messages typed on this phone, and keeps trying the ones that
/// haven't got through.
///
/// A message belongs to the outbox from the moment the reader taps Send, not
/// to the screen it was typed on: it is sent even if the reader leaves the
/// conversation, and a message still unsent when the app closes is sent when
/// the app next starts. Each conversation's messages go out one at a time, in
/// the order they were sent.
///
/// Every attempt carries a stable `clientMessageId`. Chat Views answers a
/// repeated message with its first receipt instead of delivering it again.
///
/// What happens after a failed attempt depends on what the failure shows
/// (`SendProblem`):
/// - Nothing reached the computer: the message waits, and is tried again every
///   `retryInterval`, and at once when the phone's network comes back or the
///   app returns to the foreground. Later messages wait behind it.
/// - The runner refused it for now: it is tried again less often, and for 10
///   minutes (`RunnerRefusalWait`). Then it is held until the reader sends it
///   again or deletes it, and the messages behind it go on. For a locked
///   vault, a chat on its way back from the backup and a paused reply there
///   is no such end.
/// - The computer refused it: it is held, with an alert icon, until the reader
///   edits or deletes it. The messages behind it go on.
/// - The connection dropped mid-send, so the computer may already have it: it
///   is tried again like a message that never left, if it still uses the
///   same known route and the message is younger than
///   `resendWindow`. Otherwise it is held, with an alert icon, and sent again
///   only if the reader asks. It is let go once the conversation shows a turn
///   for it, and the messages behind it go on.
///
/// Each message is for one paired computer: the one running its conversation
/// when it was queued. If the conversation's agent moves to another computer,
/// a message that never reached its computer follows it
/// (`conversation(_:runsOn:)`); one that may have arrived stays, since only
/// its computer could recognise it as a repeat. A message for a computer this
/// phone is no longer paired with is held, for the reader to edit or delete.
@MainActor
final class MessageOutbox {
    /// The outbox every conversation screen uses. It keeps messages on disk
    /// once `start` is called at launch.
    static var shared: MessageOutbox { AppStores.current.messageOutbox }

    /// What changed in one conversation.
    enum Event: Equatable {
        /// A message was handed over, marked, edited or deleted, or a waiting
        /// message has now waited long enough to be marked.
        case changed
        /// The computer took a message. Carries the conversation's local
        /// records after the message was marked delivered.
        case delivered(recordID: String, records: [SentMessage])
        /// A message got a new problem: its first failure, or a different one.
        case failed(SendProblem.Kind)
        /// The model refused the attachment count; its details need a fresh read.
        case attachmentLimitsChanged
        /// A finished queued send was replaced by a new local message.
        case replaced(records: [SentMessage])
        /// A local message joined or left this conversation before dispatch.
        case relocated(records: [SentMessage])
    }

    private enum Phase {
        /// In line to be sent, or waiting for its next try.
        case pending
        case sending
        /// Out of line: refused, or possibly delivered already.
        case held
    }

    private struct Entry {
        let recordID: String
        var session: String
        let text: String
        var attachments: [MessageAttachment]
        let createdAt: Date
        /// When the person wrote it, where that isn't `createdAt`: a share is written before it's taken in here, and "Send again"
        /// counts as writing it anew.
        var writtenAt: Date? = nil
        /// The local record store the conversation reads.
        let store: SentMessageStore
        /// The paired computer the message is for (`PairedComputer.id`), or nil
        /// for one queued through a client that names no computer, or saved
        /// before messages recorded their computer.
        var computer: String?
        var route: SessionRoute?
        var clientMessageID: String? = nil
        var lastAttemptRoute: SessionRoute?
        var phase: Phase = .pending
        /// For a pending message, why its last try failed; for a held one, why
        /// it is held.
        var problem: SendProblem?
        var placementRetry: ChatUpload.PlacementRetry? = nil
        /// Whether an attempt may have reached the computer: one whose
        /// connection dropped mid-send, or one the app closed during.
        var mayHaveArrived = false
        /// A share the share sheet's own session may have delivered. The
        /// share session's record of it is separate from this computer's
        /// record of message ids, so no try here could be recognised as a
        /// repeat: it is only ever edited into a new message or deleted.
        var neverResend = false
        var resendUsed = false
        var seenHeld = false
        /// The person wants this waiting message back to edit it. Kept on disk
        /// before the computer is asked, so its words are still here if the app
        /// closes before they're in the message field.
        var wantedBack = false
        var uploadProgress = UploadProgressMailbox()
        var diskWriteFailed = false
        var migrationPending = false
        var agentID: String? = nil
        var modelName: String? = nil
        var position = 0
        var legacyPosition = false
        var followsMove = false
        var moveSince: Date? = nil
        /// The previous record file until a session change is copied to disk.
        var recordSourceSession: String? = nil
        /// A held message's bubble may move without changing its dispatch address.
        var recordSession: String? = nil
        var previousRecordSessions: Set<String> = []
        var refusedHolder: String? = nil
        var refreshedRefusal = false
        var needsMoveHead = false
        var importedShare = false
        var attemptedQuietWake = false
        /// Set while the runner refuses the message for now. Nil for a message
        /// that may have arrived: its tries have no end, because the outbox
        /// can't say that it didn't reach the agent.
        var refusalWait: RunnerRefusalWait? = nil

        var lane: Lane { session }
        var waitingForMove: Bool { problem?.kind == .waitingForAgentMove }
        var inMoveCohort: Bool { followsMove && !mayHaveArrived && phase != .held }
        var visibleSession: String { recordSession ?? session }
        var recordSessions: Set<String> {
            previousRecordSessions.union([visibleSession, recordSourceSession ?? visibleSession])
        }
    }

    private typealias Lane = String

    /// How long after a message was sent the outbox may still send it again
    /// by itself when it may have arrived. The computer keeps a message's id
    /// for at least 48 hours; the hour less leaves room for the phone's and
    /// the computer's clocks to disagree.
    static let resendWindow: TimeInterval = 47 * 60 * 60
    /// How long a message waits for a move that a chat's refusal names and that the Fonso's own row doesn't show.
    private static let moveWaitLimit: TimeInterval = 30 * 60

    private struct Observer {
        weak var owner: AnyObject?
        let handler: @MainActor (Event) -> Void
    }

    private struct UploadProgressObserver {
        weak var owner: AnyObject?
        let handler: @MainActor (String) async -> Void
    }

    let retryInterval: Duration
    private let holdsBackgroundTime: Bool
    private let requiresDurableShareHandoff: Bool
    /// Told each time a message stops for good (`SendProblem.isStopped`).
    private let messageStopped: @MainActor (StoppedMessageAlerts.Chat) -> Void
    private let sleep: @Sendable (Duration) async -> Void
    private let now: @MainActor () -> Date
    private var persistence: OutboxPersistence?
    private let sharePhotoRoot: URL?
    private let uploadStore: ChatUploadStore
    /// Builds a sender for one conversation on one paired computer, given the
    /// conversation's session id and the computer's key (`PairedComputer.id`,
    /// nil when the message names no computer). Used when no open chat screen
    /// has supplied a sender for that pair, which is always so for a message
    /// restored after a launch or moved to another computer. Returns nil when
    /// no paired computer has that key.
    private var makeSender: (@MainActor (String, String?) -> (any AlfonChatSender)?)?
    /// Resolves display copy against the current paired list, so a moved agent's
    /// next attempt names the destination computer rather than its former host.
    private var computerName: @MainActor (String?) -> String? = { _ in nil }
    struct AgentDestination {
        let session: String
        let computer: String?
        let sender: any AlfonChatSender
    }

    private var resolveAgent: (@MainActor (String, Bool) async -> AgentDestination?)?
    private var refreshAgentLocation: (@MainActor (String) async -> Void)?
    private var refreshAgentHead: (@MainActor (String) async -> Void)?
    /// Wakes a sleeping Fonso before anything the person sends it, whether
    /// typed, a photo alone or something shared from another app.
    /// Gets the Fonso's id and, for a message that has waited here, when it was written.
    var wakeBeforeSend: (@MainActor (String, Date?) async -> Void)?
    /// The Fonsos with an open move, to another program or another computer. Nothing is sent to them, and their messages wait as long
    /// as the move does.
    private var movingAgents: Set<String> = []
    private var knowsOpenMoves = false
    private var agentCannotBeReached: @MainActor (String, String?) -> Bool = { _, _ in false }

    private var entries: [String: Entry] = [:] {
        didSet {
            revision &+= 1
            for id in Array(tryEnds.keys) where entries[id]?.phase != .sending { endTryWait(for: id) }
        }
    }
    /// Messages the person wants back while they wait here. No new try starts.
    private var wantedForEditing: Set<String> = []
    /// Who waits for the end of a message's try, by the message's record id.
    private var tryEnds: [String: CheckedContinuation<Void, Never>] = [:]
    /// Moves whenever any message's state here changes, including changes no
    /// event reports, such as an attempt starting. A conversation screen folds
    /// its timeline from this state and caches the fold, so it keys the cache
    /// on this too.
    private(set) var revision = 0
    /// Each conversation's record ids, oldest first.
    private var order: [String: [String]] = [:]
    private var nextPosition = 0
    private var restoring = false
    private var waitingForRestore: [CheckedContinuation<Void, Never>] = []
    private var admittingShares: Set<String> = []
    private var consumedShares: Set<String> = []
    private var withdrawing: Set<String> = []
    private var recordMoves: [String: Task<Void, Never>] = [:]
    private var workers: [Lane: Task<Void, Never>] = [:]
    private var retryWaits: [Lane: Task<Void, Never>] = [:]
    /// A wait after a refusal belongs to the refused message. It ends early
    /// when that message leaves the line, so the next one doesn't sit it out,
    /// or when the reader taps Try now and the refusal named no time.
    private struct RefusalWait {
        let recordID: String
        let namesTime: Bool
        let task: Task<Void, Never>
    }

    private var refusalWaits: [Lane: RefusalWait] = [:]
    /// The model each conversation's next message uses, as last seen.
    private var nextModels: [String: SessionNextSendModel] = [:]
    /// Wakes received before a running worker installs its next retry wait.
    private var wakePending: Set<Lane> = []
    private var alertTimers: [String: Task<Void, Never>] = [:]
    /// Open chats register senders by conversation, computer and route, even
    /// before a new message is composed. Enqueue also registers its sender.
    private var senders: [SenderKey: any AlfonChatSender] = [:]

    private struct SenderKey: Hashable {
        let session: String
        let computer: String?
        let route: SessionRoute?
    }
    private var observers: [String: [Observer]] = [:]
    private var uploadProgressObservers: [String: [UploadProgressObserver]] = [:]
    /// The last disk write queued. Each write waits for the one before it, so
    /// a later state of a message is never overwritten by an earlier one.
    private var persistenceTail: Task<Void, Never>?
    private var activationObserver: NSObjectProtocol?
    /// Whether the phone had a network at the last report, or nil before the
    /// first report.
    private(set) var networkIsSatisfied: Bool?

    init(
        persistence: OutboxPersistence? = nil,
        sharePhotoRoot: URL? = ShareFolder.root(),
        uploadStore: ChatUploadStore = .shared,
        holdsBackgroundTime: Bool = false,
        requiresDurableShareHandoff: Bool = false,
        messageStopped: @escaping @MainActor (StoppedMessageAlerts.Chat) -> Void = { _ in },
        retryInterval: Duration = .seconds(5),
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.persistence = persistence
        self.sharePhotoRoot = sharePhotoRoot
        self.uploadStore = uploadStore
        self.holdsBackgroundTime = holdsBackgroundTime
        self.requiresDurableShareHandoff = requiresDurableShareHandoff
        self.messageStopped = messageStopped
        self.retryInterval = retryInterval
        self.sleep = sleep
        self.now = now
    }

    /// Keeps messages on disk from now on, and sends the ones a previous run
    /// left behind. Called once at launch.
    func start(
        persistence: OutboxPersistence,
        computerName: @escaping @MainActor (String?) -> String? = { _ in nil },
        store: SentMessageStore = .shared,
        makeSender: @escaping @MainActor (String, String?) -> (any AlfonChatSender)?
    ) async {
        restoring = true
        self.persistence = persistence
        self.makeSender = makeSender
        self.computerName = computerName
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.retryAllNow() }
            }
        }
        await restore(from: persistence, store: store)
        restoring = false
        for waiting in waitingForRestore { waiting.resume() }
        waitingForRestore = []
        for session in order.keys { startWorkers(in: session) }
    }

    func followAgentChats(
        resolve: @escaping @MainActor (String, Bool) async -> AgentDestination?,
        refreshLocation: @escaping @MainActor (String) async -> Void,
        cannotReach: @escaping @MainActor (String, String?) -> Bool = { _, _ in false },
        refreshHead: (@MainActor (String) async -> Void)? = nil
    ) {
        resolveAgent = resolve
        refreshAgentLocation = refreshLocation
        agentCannotBeReached = cannotReach
        refreshAgentHead = refreshHead
        for id in Set(entries.values.compactMap(\.agentID)) { agentChatChanged(id) }
    }

    func agentChatChanged(_ agentID: String) {
        for session in Set(entries.values.filter { $0.agentID == agentID && $0.inMoveCohort }.map(\.session)) {
            if let id = firstInConversation(session)?.recordID, entries[id]?.inMoveCohort == true {
                startWorker(session, wake: true)
                endRefusalWaitIfMoved(id, agentID: agentID, in: session)
            }
        }
    }

    /// A time that a refusal named belongs to the model it was given for, such
    /// as the reset of that model's usage limit. With another model the message
    /// is tried at once, and its tries get a new end.
    func nextModel(is model: SessionNextSendModel, in session: String) {
        let previous = nextModels.updateValue(model, forKey: session)
        guard let previous, (previous.provider, previous.model) != (model.provider, model.model) else { return }
        for wait in refusalWaits.values where wait.namesTime && entries[wait.recordID]?.session == session {
            entries[wait.recordID]?.refusalWait = nil
            wait.task.cancel()
        }
    }

    /// The worker looks up where the agent is only before a try, and a time
    /// the old chat named can put that hours away. A changed place ends that
    /// wait; an unchanged one keeps it, so the news can't speed up the tries.
    private func endRefusalWaitIfMoved(_ id: String, agentID: String, in session: String) {
        guard refusalWaits[session]?.recordID == id else { return }
        Task { [weak self] in
            guard let target = await self?.resolveAgent?(agentID, true), let self, let entry = entries[id],
                  target.session != session || target.computer != entry.computer else { return }
            endRefusalWait(of: id, in: session)
        }
    }

    /// Only a row that still names the Alfonso can confirm the end of a move.
    /// If that row disappears, the original wait limit still applies.
    func noteFleetMoves(visibleAgents: Set<String>, openMoves: Set<String>) {
        knowsOpenMoves = true
        let previous = movingAgents
        guard previous != openMoves else { return }
        movingAgents = openMoves
        let ended = previous.subtracting(openMoves).intersection(visibleAgents)
        let endedAt = now()
        for id in Array(entries.keys) {
            guard var entry = entries[id], let agent = entry.agentID, ended.contains(agent),
                  entry.inMoveCohort, entry.phase == .pending else { continue }
            entry.moveSince = endedAt
            entry.needsMoveHead = true
            entries[id] = entry
            persist(entry, as: .pending)
        }
        for id in previous.subtracting(openMoves) { agentChatChanged(id) }
    }

    func agentFleetPolled() {
        for entry in entries.values where entry.inMoveCohort {
            if let id = entry.agentID, agentCannotBeReached(id, entry.refusedHolder) {
                agentChatChanged(id)
            }
        }
    }

    // MARK: Sending

    /// Accepted payloads are never in the dispatch queue. Keep their original bytes
    /// briefly so a person can make a new send if Occipital later reports unsent.
    private var acceptedPayloads: [String: Entry] = [:]
    /// The sent store records a successful replacement. Keep that claim here
    /// too, so an older bubble cannot offer Send again after its payload expires.
    private var claimedHeldSendIDs: Set<String> = []
    private var accountWaits: [String: Task<Void, Never>] = [:]
    private var accountReceipts: [String: TranscriptQueuedSend] = [:]
    private var accountWaitSessions: [String: String] = [:]
    /// Suppresses stale live snapshots while an edit or deletion reaches the store.
    private var withdrawnRecords: Set<String> = []
    #if DEBUG
    /// Models termination after the durable claim but before an outbox copy exists.
    var stopAfterSavingHeldReplacement: (() -> Bool)?
    #endif

    /// Receipts are live facts, not dispatchable outbox entries. Only a due,
    /// still-owned local record may claim a fresh send through the normal outbox.
    func reconcileAccountWaits(
        session: String, held: TranscriptQueuedSends, records: [SentMessage], storedIDs: Set<String>,
        computer: String?, sender: any AlfonChatSender, store: SentMessageStore, agentID: String? = nil
    ) {
        for original in records {
            guard let replacementID = original.resentAsMessageID,
                  let replacement = records.first(where: { $0.id == replacementID }),
                  replacement.deliveredAt == nil, replacement.resentAsMessageID == nil,
                  !withdrawnRecords.contains(original.id), !withdrawnRecords.contains(replacementID),
                  entries[replacementID] == nil, acceptedPayloads[replacementID] == nil,
                  !storedIDs.contains(replacement.clientMessageID ?? replacementID) else { continue }
            let attachments = (acceptedPayloads[original.id] ?? entries[original.id])?.attachments ?? []
            guard replacement.attachments.count == attachments.count else { continue }
            // The claim may have reached disk just before termination, without
            // its outbox copy. Recover that same replacement id, never the old id.
            enqueue(record: replacement, session: session, computer: computer, attachments: attachments,
                     sender: sender, store: store, route: .occipital, agentID: agentID)
        }
        for record in records {
            let id = record.id
            let wireID = record.clientMessageID ?? id
            let receipt = held.entries.first { $0.clientMessageId == wireID }
            if let receipt, receipt.hostRefusal != nil, !storedIDs.contains(wireID) {
                accountWaits.removeValue(forKey: id)?.cancel()
                accountReceipts[id] = receipt
                continue
            }
            let attempt = Self.heldAttempt(for: id, records: records)
            guard let receipt, let due = receipt.accountRetryAt(attempt: attempt),
                  !storedIDs.contains(wireID), canSendHeldAgain(record) else {
                accountWaits.removeValue(forKey: id)?.cancel()
                accountReceipts[id] = nil
                continue
            }
            if accountReceipts[id] == receipt, accountWaits[id] != nil { continue }
            accountWaits.removeValue(forKey: id)?.cancel()
            accountReceipts[id] = receipt
            accountWaitSessions[id] = session
            let sleep = sleep
            let delay = Duration.seconds(max(0, due.timeIntervalSince(now())))
            accountWaits[id] = Task { [weak self] in
                if delay > .zero { await sleep(delay) }
                guard !Task.isCancelled, let self, self.accountReceipts[id] == receipt else { return }
                // The store rechecks ownership after the wait and claims the
                // replacement atomically, before any network request can start.
                _ = await self.sendHeldAgain(record: record, session: session, computer: computer,
                                             sender: sender, store: store, agentID: agentID)
                self.accountWaits[id] = nil
            }
        }
        let owned = Set(records.map(\.id))
        for id in Array(accountWaits.keys) where accountWaitSessions[id] == session && !owned.contains(id) {
            accountWaits.removeValue(forKey: id)?.cancel()
            accountReceipts[id] = nil
        }
    }

    nonisolated static func heldAttempt(for id: String, records: [SentMessage]) -> Int {
        var current = id
        var seen: Set<String> = []
        while let parent = records.first(where: { $0.resentAsMessageID == current }), seen.insert(parent.id).inserted {
            current = parent.id
        }
        return seen.count
    }

    var heldSendRetries: Set<String> {
        claimedHeldSendIDs.union(acceptedPayloads.values.lazy.filter(\.resendUsed).map(\.recordID))
    }

    func canSendHeldAgain(_ record: SentMessage) -> Bool {
        guard record.resentAsMessageID == nil, !withdrawnRecords.contains(record.id),
              !heldSendRetries.contains(record.id) else { return false }
        let source = acceptedPayloads[record.id] ?? entries[record.id]
        guard source?.waitingForMove != true, source?.problem?.prohibitsResending != true,
              accountReceipts[record.id]?.hostRefusal == nil else { return false }
        return record.attachments.isEmpty || source?.attachments.count == record.attachments.count
    }

    /// Whether a waiting message can be edited here: its words and all its
    /// files are still on this phone.
    func canWantBack(_ record: SentMessage) -> Bool {
        acceptedPayloads[record.id].map { $0.attachments.count == record.attachments.count } ?? false
    }

    /// Notes on disk that the person wants a waiting message back to edit it.
    /// False when it couldn't be noted.
    func wantBack(recordID: String) async -> Bool {
        guard var entry = acceptedPayloads[recordID] else { return false }
        entry.wantedBack = true
        acceptedPayloads[recordID] = entry
        return await persist(entry, as: .accepted).value
    }

    /// The message stays with the computer after all.
    func stopWantingBack(recordID: String) {
        guard var entry = acceptedPayloads[recordID], entry.wantedBack else { return }
        entry.wantedBack = false
        acceptedPayloads[recordID] = entry
        persist(entry, as: .accepted)
    }

    /// `asked` are the messages whose taking back is still being answered. Their
    /// words stay until then, whatever the list says meanwhile.
    func reconcileAcceptedPayloads(
        session: String, held: TranscriptQueuedSends, storedIDs: Set<String>, asked: Set<String> = []
    ) {
        let listed = Set(held.entries.map(\.clientMessageId))
        // A queued receipt or stored user row proves acceptance even before the
        // send's own receipt returns. Both proofs use the same delivery signal.
        let proven = listed.union(storedIDs)
        for entry in entries.values.filter({ $0.session == session && $0.route == .occipital && $0.problem?.prohibitsResending != true && proven.contains($0.clientMessageID ?? $0.recordID) }) {
            accept(entry.recordID, in: session, seenHeld: listed.contains(entry.clientMessageID ?? entry.recordID))
        }
        for (id, var entry) in acceptedPayloads where entry.session == session {
            let wireID = entry.clientMessageID ?? id
            if let problem = held.entries.first(where: { $0.clientMessageId == wireID })?.hostRefusal,
               !storedIDs.contains(wireID), entry.problem != problem {
                let stoppedBefore = entry.problem?.isStopped == true
                entry.problem = problem
                if !stoppedBefore { noteStop(of: entry) }
                acceptedPayloads[id] = entry
                persist(entry, as: .accepted)
                revision &+= 1
            }
            if asked.contains(wireID), !storedIDs.contains(wireID) { continue }
            let expired = now().timeIntervalSince(entry.createdAt) >= 48 * 60 * 60
            if entry.wantedBack, entry.seenHeld, !held.truncated, !listed.contains(wireID), !storedIDs.contains(wireID) {
                acceptedPayloads[id] = nil
                entry.problem = .takenBack(since: now())
                entry.phase = .held
                entries[id] = entry
                revision &+= 1
                persist(entry, as: .held)
                notify(entry.visibleSession, .changed)
            } else if storedIDs.contains(wireID) || expired || (entry.seenHeld && !held.truncated && !listed.contains(wireID)) {
                acceptedPayloads[id] = nil
                revision &+= 1
                persistRemoval(of: id)
            } else if listed.contains(wireID), !entry.seenHeld {
                entry.seenHeld = true
                acceptedPayloads[id] = entry
                persist(entry, as: .accepted)
            }
        }
    }

    /// A computer keeps a message that never arrived in the Fonso's chat when
    /// the Fonso changes its harness, and that chat has another name. `names`
    /// are such messages there that `session` has no record of. What this phone
    /// kept of its own ones follows them, so they can be sent again with their
    /// files.
    func bringOwnMessages(named names: Set<String>, to session: String, agentID: String?, computer: String?) async {
        if restoring { await withCheckedContinuation { waitingForRestore.append($0) } }
        func isMeant(_ entry: Entry, _ id: String) -> Bool {
            // Another computer can't call up what was written to a Fonso elsewhere.
            names.contains(entry.clientMessageID ?? id) && entry.visibleSession != session && !withdrawing.contains(id)
                && ((agentID != nil && entry.agentID == agentID) || (computer != nil && entry.computer == computer))
        }
        for (id, entry) in acceptedPayloads where isMeant(entry, id) {
            let old = entry.visibleSession
            var fallback = SentMessage(id: id, text: entry.text, sentAt: entry.createdAt)
            fallback.attachments = entry.attachments.map { SentAttachment($0) }
            guard await entry.store.move(fallback, from: old, to: session) != nil, var moved = acceptedPayloads[id] else { continue }
            moved.session = session
            moved.recordSession = nil
            moved.previousRecordSessions.insert(old)
            acceptedPayloads[id] = moved
            persist(moved, as: .accepted)
            await publishRecords(in: [old, session], store: entry.store)
        }
        for (id, entry) in entries where entry.phase == .held && entry.recordSourceSession == nil && isMeant(entry, id) {
            var moved = entry
            beginRecordMove(&moved, to: session)
            order[moved.session]?.removeAll { $0 == id }
            order[session, default: []].append(id)
            moved.session = session
            entries[id] = moved
            await finishRecordMove(id)
        }
    }

    /// Used by Send again and a due account wait. A fresh record is a new
    /// message, not a retry of the old receipt or a send proven not delivered.
    func sendHeldAgain(
        record: SentMessage, session: String, computer: String?, sender: any AlfonChatSender,
        store: SentMessageStore, agentID: String? = nil
    ) async -> [SentMessage]? {
        guard canSendHeldAgain(record) else { return nil }
        claimedHeldSendIDs.insert(record.id)
        var source = acceptedPayloads[record.id] ?? entries[record.id] ?? Entry(
            recordID: record.id, session: session, text: record.text, attachments: [],
            createdAt: now(), store: store, computer: computer, route: .occipital)
        let attachments = source.attachments
        var replacement = SentMessage(text: record.text, attachments: record.attachments)
        replacement.deliveredAt = nil
        source.resendUsed = true
        source.seenHeld = true
        // Remove the old bytes only after the replacement has its durable copy.
        acceptedPayloads[record.id] = source
        guard let records = await store.replaceHeldSend(record, with: replacement, forSession: session) else {
            claimedHeldSendIDs.remove(record.id)
            source.resendUsed = false
            acceptedPayloads[record.id] = source
            return nil
        }
        entries[record.id] = nil
        order[source.session]?.removeAll { $0 == record.id }
        #if DEBUG
        if stopAfterSavingHeldReplacement?() == true { return records }
        #endif
        notify(session, .replaced(records: records))
        enqueue(record: replacement, session: session, computer: computer, attachments: attachments,
                 sender: sender, store: store, route: .occipital, agentID: agentID ?? source.agentID)
        await persistenceTail?.value
        source = Entry(recordID: source.recordID, session: source.session, text: source.text,
                       attachments: [], createdAt: now(), store: source.store,
                        computer: source.computer, route: .occipital, resendUsed: true, seenHeld: true,
                        agentID: source.agentID, followsMove: source.followsMove, recordSession: source.recordSession,
                        previousRecordSessions: source.previousRecordSessions, importedShare: source.importedShare)
        acceptedPayloads[record.id] = source
        persistRemoval(of: record.id)
        persist(source, as: .accepted)
        notify(session, .changed)
        return records
    }

    /// Takes a message the reader just sent, and sends it after any earlier
    /// messages to the same conversation. `computer` is the paired computer
    /// `sender` reaches (`ManagementClient.computerID`). The answer says
    /// whether the message reached the disk.
    @discardableResult
    func enqueue(
        record: SentMessage, session: String, computer: String?, attachments: [MessageAttachment],
        sender: any AlfonChatSender, store: SentMessageStore, route: SessionRoute? = nil,
        agentID: String? = nil, modelName: String? = nil
    ) -> Task<Bool, Never> {
        register(sender: sender, session: session, computer: computer, route: route)
        guard entries[record.id] == nil else { return Task { false } }
        var entry = Entry(
            recordID: record.id, session: session, text: record.text,
            attachments: attachments, createdAt: now(), store: store, computer: computer, route: route,
            agentID: agentID, modelName: modelName)
        entry.position = allocatePosition()
        joinWaitingCohort(&entry)
        entries[record.id] = entry
        order[session, default: []].append(record.id)
        let written = persist(entry, as: .pending)
        notify(session, .changed)
        startWorker(entry.lane, wake: agentID == nil)
        // Without a folder to write to, the write above answers true.
        return persistence == nil ? Task { false } : written
    }

    /// Takes a share the share sheet proved it never sent, and returns once
    /// the message is on disk, so the share sheet's copy can be removed. It
    /// is sent like any message typed here, under the share's id. A share
    /// already held is left as it is.
    @discardableResult
    func adoptShare(
        record: SentMessage, session: String, computer: String,
        sender: (any AlfonChatSender)?, store: SentMessageStore,
        attachments: [MessageAttachment] = [], agentID: String? = nil, waitsForMove: Bool = false,
        moveRefusedAt: Date? = nil
    ) async -> Bool {
        guard !requiresDurableShareHandoff || persistence != nil else { return false }
        if shareAlreadyAdopted(record.id) { return true }
        guard !restoring, admittingShares.insert(record.id).inserted else { return false }
        defer { admittingShares.remove(record.id) }
        senders[SenderKey(session: session, computer: computer, route: nil)] = sender
        var entry = Entry(
            recordID: record.id, session: session, text: record.text,
            attachments: attachments, createdAt: now(), store: store, computer: computer,
            agentID: agentID)
        entry.writtenAt = record.sentAt
        entry.position = allocatePosition()
        entry.importedShare = true
        if waitsForMove, agentID != nil {
            markForMove(&entry, since: moveRefusedAt ?? now())
            entry.needsMoveHead = true
        }
        else { joinWaitingCohort(&entry) }
        entries[record.id] = entry
        order[session, default: []].append(record.id)
        guard await persist(entry, as: .pending).value else {
            entries[record.id] = nil
            order[session]?.removeAll { $0 == record.id }
            startWorkers(in: session)
            return false
        }
        await store.upsertShareEcho(record, forSession: session)
        notify(session, .changed)
        startWorker(entry.lane, wake: agentID == nil)
        return true
    }

    func shareAlreadyAdopted(_ id: String) -> Bool {
        !restoring && !admittingShares.contains(id) && (entries[id] != nil || acceptedPayloads[id] != nil
            || consumedShares.contains(id) || withdrawnRecords.contains(id))
    }

    /// Takes a share that may have reached its computer through the share
    /// sheet's own session, and holds it for the reader with Edit and Delete.
    /// It is never sent: not by the outbox, and not at the reader's asking.
    /// Returns once it is on disk. A message already held is left as it is.
    @discardableResult
    func adoptUnknownShare(
        record: SentMessage, session: String, computer: String, store: SentMessageStore
    ) async -> Bool {
        guard !requiresDurableShareHandoff || persistence != nil else { return false }
        if shareAlreadyAdopted(record.id) { return true }
        guard !restoring, admittingShares.insert(record.id).inserted else { return false }
        defer { admittingShares.remove(record.id) }
        var entry = Entry(
            recordID: record.id, session: session, text: record.text,
            attachments: [], createdAt: record.sentAt, store: store, computer: computer)
        entry.mayHaveArrived = true
        entry.neverResend = true
        entry.importedShare = true
        entry.phase = .held
        entry.problem = .shareMayHaveArrived(since: now(), computerName: computerName(computer))
        entries[record.id] = entry
        order[session, default: []].append(record.id)
        guard await persist(entry, as: .held).value else {
            entries[record.id] = nil
            order[session]?.removeAll { $0 == record.id }
            return false
        }
        await store.upsertShareEcho(record, forSession: session)
        notify(session, .changed)
        scheduleAlert(in: session)
        return true
    }

    /// Ends every conversation's wait for its next try. Called when the phone's
    /// network comes back and when the app returns to the foreground.
    func retryAllNow() {
        for session in workers.keys where retryWaits[session] == nil {
            wakePending.insert(session)
        }
        for wait in retryWaits.values { wait.cancel() }
    }

    /// Records whether the phone has a network at all. Coming back online
    /// tries every waiting message at once.
    func networkPathChanged(satisfied: Bool) {
        networkIsSatisfied = satisfied
        if satisfied { retryAllNow() }
    }

    private func startWorker(_ lane: Lane, wake: Bool = false) {
        guard !restoring, !accountDeleted() else { return }
        guard workers[lane] == nil else {
            guard wake else { return }
            if retryWaits[lane] == nil { wakePending.insert(lane) }
            retryWaits[lane]?.cancel()
            return
        }
        workers[lane] = Task { [weak self] in
            await self?.run(lane)
        }
    }

    var accountDeleted: @MainActor () -> Bool = { false }

    /// Marks all unsent work on disk before a replacement account can send.
    func refuseDeletedAccount() async throws {
        for task in workers.values { task.cancel() }
        senders.removeAll()
        var writes: [Task<Bool, Never>] = []
        for id in Array(entries.keys) {
            guard var entry = entries[id], !withdrawing.contains(id) else { continue }
            entry.uploadProgress.close()
            entry.phase = .held
            entry.problem = .accountDeleted(since: now())
            entry.neverResend = true
            entry.followsMove = false
            entry.moveSince = nil
            entries[id] = entry
            writes.append(persist(entry, as: .held))
            notify(entry.session, .failed(.refused))
        }
        for write in writes where await !write.value { throw CocoaError(.fileWriteUnknown) }
    }

    /// A message this phone still holds, as far as leaving the account asks.
    struct Unsent {
        let recordID: String
        let session: String
        let agentID: String?
        let text: String
        let files: Int
        /// The computer may have it already.
        let mayHaveArrived: Bool
    }

    /// Every message no computer has confirmed, oldest first.
    var unsent: [Unsent] {
        entries.values.sorted { ($0.createdAt, $0.position) < ($1.createdAt, $1.position) }.map { entry in
            Unsent(recordID: entry.recordID, session: entry.session, agentID: entry.agentID, text: entry.text,
                   files: entry.attachments.count,
                   mayHaveArrived: entry.mayHaveArrived || entry.phase == .sending || entry.problem?.kind == .uncertain)
        }
    }

    /// Forgets every message, in memory and on disk, because this phone was
    /// removed from its account. What is still being written is waited for, so
    /// that it can't bring a message back.
    func forgetAccount() async {
        for entry in entries.values { entry.uploadProgress.close() }
        let tasks = Array(workers.values) + Array(retryWaits.values) + refusalWaits.values.map(\.task)
            + Array(alertTimers.values) + Array(accountWaits.values) + Array(recordMoves.values)
        for task in tasks { task.cancel() }
        workers = [:]
        retryWaits = [:]
        refusalWaits = [:]
        nextModels = [:]
        alertTimers = [:]
        accountWaits = [:]
        recordMoves = [:]
        entries = [:]
        order = [:]
        nextPosition = 0
        wantedForEditing = []
        admittingShares = []
        consumedShares = []
        withdrawing = []
        wakePending = []
        senders = [:]
        acceptedPayloads = [:]
        claimedHeldSendIDs = []
        accountReceipts = [:]
        accountWaitSessions = [:]
        withdrawnRecords = []
        movingAgents = []
        knowsOpenMoves = false
        await persistenceTail?.value
        await persistence?.deleteAll()
    }

    private func startWorkers(in session: String, wake: Bool = false) {
        guard let id = nextInLine(session), let entry = entries[id] else { return }
        startWorker(session, wake: wake && !entry.waitingForMove)
    }

    private func startConversations(unblockedBy agentID: String?) {
        guard let agentID else { return }
        for session in Set(entries.values.filter { $0.agentID == agentID && $0.phase == .pending }.map(\.session)) {
            startWorkers(in: session)
        }
    }

    private func joinWaitingCohort(_ entry: inout Entry) {
        guard let agentID = entry.agentID, let first = order[entry.session]?.lazy.compactMap({ self.entries[$0] })
            .first(where: { $0.agentID == agentID && $0.phase == .pending && $0.inMoveCohort }),
              let since = first.moveSince else { return }
        markForMove(&entry, since: since)
    }

    private func markForMove(_ entry: inout Entry, since: Date) {
        entry.followsMove = true
        entry.moveSince = entry.moveSince ?? since
        entry.problem = .waitingForMove(since: entry.moveSince ?? since)
    }

    private func allocatePosition() -> Int {
        nextPosition += 1
        return nextPosition
    }

    /// Registers the current route even if no new message is composed. A retry
    /// that may have reached another service must not follow the conversation.
    func register(sender: any AlfonChatSender, session: String, computer: String?, route: SessionRoute?) {
        guard !accountDeleted() else { return }
        senders[SenderKey(session: session, computer: computer, route: route)] = sender
        for id in order[session] ?? [] {
            guard var entry = entries[id], entry.computer == computer, entry.route != route,
                   entry.problem?.isSessionReleased != true, entry.problem?.isAccountDeleted != true else { continue }
            entry.route = route
            entries[id] = entry
            if entry.phase != .sending, entry.mayHaveArrived, entry.lastAttemptRoute != route {
                hold(id, in: session, with: routeChangedProblem())
            } else {
                persist(entry, as: entry.phase == .sending ? .dispatching : entry.phase == .held ? .held : .pending)
            }
        }
        startWorkers(in: session, wake: true)
    }

    private func routeChangedProblem() -> SendProblem {
        SendProblem(kind: .uncertain, title: String(localized: .Chat.stopUncertain),
                    explanation: String(localized: .Chat.stopUncertainText),
                    detail: nil, since: now())
    }

    /// Only this worker claims sends for its conversation, including messages
    /// that joined the queue while the worker was resolving a sender.
    private func run(_ lane: Lane) async {
        while !Task.isCancelled, !accountDeleted(), let id = nextInLine(lane), var entry = entries[id] {
            var destination: AgentDestination?
            if entry.recordSourceSession != nil {
                await finishRecordMove(id)
                guard nextInLine(lane) == id, let current = entries[id] else { continue }
                entry = current
            }
            if endTriesIfDue(id, in: lane) { continue }
            if let agentID = entry.agentID, entry.inMoveCohort {
                if movingAgents.contains(agentID) {
                    await waitForRetry(in: lane)
                    continue
                }
                if moveWaitEnded(entry, agentID: agentID) {
                    hold(id, in: lane, with: .endedMoveWait(since: now()))
                    continue
                }
                let askedForHead = entry.needsMoveHead && refreshAgentHead != nil
                if askedForHead { await refreshAgentHead?(agentID) }
                guard nextInLine(lane) == id, entries[id]?.position == entry.position, !Task.isCancelled else { continue }
                if askedForHead { entries[id]?.needsMoveHead = false }
                destination = await resolveAgent?(agentID, true)
                guard nextInLine(lane) == id, let current = entries[id], current.position == entry.position,
                      current.computer == entry.computer, !Task.isCancelled else { continue }
                entry = current
                if destination == nil, !askedForHead, let refreshAgentLocation {
                    await refreshAgentLocation(agentID)
                    guard nextInLine(lane) == id, !Task.isCancelled else { continue }
                    // Finding the current open chat can make a destination
                    // ready even when its verified route hasn't changed.
                    destination = await resolveAgent?(agentID, true)
                    guard nextInLine(lane) == id, let refreshed = entries[id], refreshed.position == entry.position,
                          refreshed.computer == entry.computer, !Task.isCancelled else { continue }
                    entry = refreshed
                }
                guard let target = destination else {
                    await waitForRetry(in: lane)
                    continue
                }
                entry.needsMoveHead = false
                entries[id] = entry
                if target.session != lane || target.computer != entry.computer {
                    await relocate(id, to: target)
                    guard nextInLine(lane) == id, let relocated = entries[id] else { continue }
                    entry = relocated
                }
            }
            let session = entry.session
            let sender: any AlfonChatSender
            if let destination {
                sender = destination.sender
            } else if let handed = senders[SenderKey(session: session, computer: entry.computer, route: entry.route)] {
                sender = handed
            } else if let makeSender {
                guard let made = makeSender(session, entry.computer) else {
                    // No paired computer has the message's key, so no try
                    // can reach it.
                    hold(id, in: session, with: .computerNotPaired(since: now()))
                    continue
                }
                sender = made
            } else {
                entries[id]?.phase = .pending
                break
            }
            let resolved = await sender.resolvedSender()
            guard nextInLine(lane) == id, let current = entries[id], current.session == session,
                  current.computer == entry.computer, current.position == entry.position,
                  current.route == entry.route, !Task.isCancelled else { continue }
            entry = current
            if entry.inMoveCohort, let agentID = entry.agentID, movingAgents.contains(agentID) {
                await waitForRetry(in: lane)
                continue
            }
            if entry.inMoveCohort, let agentID = entry.agentID, moveWaitEnded(entry, agentID: agentID) {
                hold(id, in: lane, with: .endedMoveWait(since: now()))
                continue
            }
            if endTriesIfDue(id, in: lane) { continue }
            guard let resolved else {
                await settle(id, in: session, with: .failure(UndispatchedCallError(SessionRoutePending())))
                continue
            }
            if entry.placementRetry != nil, entry.route != .occipital || resolved.route != .occipital {
                holdPlacementWithoutRetry(id, in: session)
                continue
            }
            if entry.mayHaveArrived, entry.lastAttemptRoute != resolved.route {
                entry.route = resolved.route
                entries[id] = entry
                hold(id, in: session, with: routeChangedProblem())
                continue
            }
            // A route-less registration still owns retries after discovery.
            // Keep its resolver, while letting a newer explicit registration win.
            let resolvedKey = SenderKey(session: session, computer: entry.computer, route: resolved.route)
            if senders[resolvedKey] == nil { senders[resolvedKey] = sender }
            entry.route = resolved.route
            entry.lastAttemptRoute = resolved.route
            entry.phase = .sending
            let progress = UploadProgressMailbox(entry.uploadProgress.latest)
            entry.uploadProgress = progress
            entries[id] = entry
            // Save the destination before dispatch: after a restart, an attempt
            // cut off here may be repeated only through this same service.
            _ = await persist(entry, as: .dispatching).value
            guard let current = entries[id], current.phase == .sending, !withdrawing.contains(id), !Task.isCancelled,
                  !accountDeleted() else { continue }
            if current.route != resolved.route {
                entries[id]?.phase = .pending
                continue
            }
            if current.diskWriteFailed {
                await settle(id, in: session, with: .failure(UndispatchedCallError(
                    CocoaError(.fileWriteUnknown))))
                continue
            }
            let background = BackgroundWork.begin(if: holdsBackgroundTime)
            if let wakeBeforeSend, let agentID = current.agentID, !current.mayHaveArrived,
               !current.attemptedQuietWake {
                entries[id]?.attemptedQuietWake = true
                let written = current.writtenAt ?? current.createdAt
                await wakeBeforeSend(agentID, MessageAge.waited(since: written, until: now()) == nil ? nil : written)
                guard let latest = entries[id], latest.phase == .sending, latest.route == resolved.route,
                      !withdrawing.contains(id), !Task.isCancelled, !accountDeleted() else {
                    progress.close()
                    background?.end()
                    continue
                }
            }
            let result: Result<EnqueueMessageOutcome, any Error>
            do {
                result = .success(try await ChatUpload.$reportProgress.withValue(
                    progressReporter(for: progress, recordID: id, session: session)
                ) {
                    try await ChatUpload.$placementRetry.withValue(current.placementRetry) {
                        try await MessageAge.$milliseconds.withValue(
                            MessageAge.waited(since: current.writtenAt ?? current.createdAt, until: now())
                        ) {
                            try await resolved.sender.send(current.text, current.attachments, clientMessageID: attemptID(for: current))
                        }
                    }
                })
            } catch {
                result = .failure(error)
            }
            progress.close()
            background?.end()
            await settle(id, in: session, with: result)
        }
        workers[lane] = nil
        wakePending.remove(lane)
    }

    private func attemptID(for entry: Entry) -> String {
        entry.recordID
    }

    private func moveWaitEnded(_ entry: Entry, agentID: String) -> Bool {
        // A restored wait may belong to a move the phone hasn't seen yet.
        guard knowsOpenMoves, !movingAgents.contains(agentID) else { return false }
        return now().timeIntervalSince(entry.moveSince ?? entry.createdAt) >= Self.moveWaitLimit
            || agentCannotBeReached(agentID, entry.refusedHolder)
    }

    private func nextInLine(_ lane: Lane) -> String? {
        guard let candidate = firstInConversation(lane), candidate.phase == .pending,
              !withdrawing.contains(candidate.recordID), !wantedForEditing.contains(candidate.recordID), !admittingShares.contains(candidate.recordID),
              !(order[lane] ?? []).contains(where: { entries[$0]?.phase == .sending }) else { return nil }
        if let agentID = candidate.agentID, entries.values.contains(where: {
            $0.agentID == agentID && $0.session != lane && $0.position < candidate.position && $0.inMoveCohort
        }) { return nil }
        return candidate.recordID
    }

    private func firstInConversation(_ session: String) -> Entry? {
        order[session]?.lazy.compactMap { self.entries[$0] }.first { $0.phase != .held }
    }

    private func relocate(_ id: String, to destination: AgentDestination) async {
        guard var entry = entries[id], entry.phase == .pending, !withdrawing.contains(id) else { return }
        let old = entry.session
        var movedHeld: [String] = []
        if old != destination.session {
            beginRecordMove(&entry, to: destination.session)
            entry.session = destination.session
            order[old]?.removeAll { $0 == id }
            let index = order[entry.session]?.firstIndex { (entries[$0]?.position ?? 0) > entry.position }
            if let index { order[entry.session]?.insert(id, at: index) }
            else { order[entry.session, default: []].append(id) }
            for recordID in Array(entries.keys) where !withdrawing.contains(recordID) {
                guard var held = entries[recordID], held.phase == .held, held.agentID == entry.agentID,
                      held.visibleSession == old, held.recordSourceSession == nil else { continue }
                beginRecordMove(&held, to: destination.session)
                entries[recordID] = held
                movedHeld.append(recordID)
            }
        }
        entry.computer = destination.computer
        entry.refusedHolder = nil
        entry.refreshedRefusal = false
        entry.route = nil
        entry.lastAttemptRoute = nil
        entries[id] = entry
        if old != entry.session {
            await finishRecordMove(id)
            for recordID in movedHeld { await finishRecordMove(recordID) }
            startWorkers(in: entry.session, wake: true)
        }
    }

    private func beginRecordMove(_ entry: inout Entry, to session: String) {
        entry.recordSourceSession = entry.visibleSession
        entry.previousRecordSessions.insert(entry.visibleSession)
        entry.recordSession = session
    }

    private func finishRecordMove(_ id: String) async {
        if let moving = recordMoves[id] { await moving.value; return }
        guard let entry = entries[id], let old = entry.recordSourceSession, !withdrawing.contains(id) else { return }
        let task = Task { @MainActor in
            defer { recordMoves[id] = nil }
            let journaled = await persist(entry, as: entry.phase == .held ? .held : .pending).value
            guard !withdrawing.contains(id), let current = entries[id] else { return }
            let destination = entry.visibleSession
            var fallback = SentMessage(id: id, text: entry.text, sentAt: entry.createdAt)
            fallback.attachments = current.attachments.map { SentAttachment($0) }
            if journaled { _ = await entry.store.move(fallback, from: old, to: destination) }
            guard !withdrawing.contains(id), var updated = entries[id] else { return }
            updated.recordSourceSession = nil
            entries[id] = updated
            persist(updated, as: updated.phase == .held ? .held : .pending)
            await publishRecords(in: [old, destination], store: entry.store)
        }
        recordMoves[id] = task
        await task.value
    }

    private func publishRecords(in sessions: Set<String>, store: SentMessageStore) async {
        for session in sessions {
            let records = await store.messages(forSession: session)
            notify(session, .relocated(records: records))
        }
    }

    /// Takes a message out of line with a problem that no further try can
    /// clear by itself.
    private func hold(_ id: String, in session: String, with problem: SendProblem) {
        guard var entry = entries[id] else { return }
        entry.uploadProgress.close()
        let stoppedBefore = entry.phase == .held
        entry.phase = .held
        entry.problem = problem
        entry.refusalWait = nil
        entries[id] = entry
        persist(entry, as: .held)
        notify(session, .failed(problem.kind))
        if !stoppedBefore { noteStop(of: entry) }
        scheduleAlert(in: session)
        endRefusalWait(of: id, in: session)
        startWorkers(in: session)
        startConversations(unblockedBy: entry.agentID)
    }

    private func noteStop(of entry: Entry) {
        guard entry.problem?.isStopped == true else { return }
        messageStopped(.init(agentID: entry.agentID, session: entry.visibleSession, computer: entry.computer))
    }

    /// Holds a message the runner went on refusing until its tries ended, and
    /// says whether it did. The message was never taken, so the reader can
    /// send it again under the same id.
    private func endTriesIfDue(_ id: String, in session: String) -> Bool {
        guard let entry = entries[id], !entry.mayHaveArrived, let wait = entry.refusalWait, !wait.suspended,
              let end = wait.end, now() >= end else { return false }
        hold(id, in: session, with: .triesEnded(wait, since: now(), computerName: computerName(entry.computer)))
        return true
    }

    /// Records the result of one send attempt: the message was delivered, or
    /// it has the problem the failure shows (`SendProblem`).
    private func settle(
        _ id: String, in session: String, with result: Result<EnqueueMessageOutcome, any Error>
    ) async {
        // A transcript proof may have accepted the message already, or the
        // reader deleted it while the request was away.
        guard let tried = entries[id], !withdrawing.contains(id) else { return }
        if tried.route == .occipital,
           let state = try? await uploadStore.sendState(computer: tried.computer, session: session, message: id) {
            entries[id]?.clientMessageID = state.id
            await tried.store.noteClientMessageID(state.id, id: id, forSession: session)
        }
        var found: SendProblem?
        var outcome: EnqueueMessageOutcome?
        var refusal: RunnerRefusal?
        // A message that may have arrived is tried without an end. For any
        // other, only a refusal that arrives now lets its end count.
        var refusalWait = tried.mayHaveArrived ? nil : tried.refusalWait
        refusalWait?.suspended = true
        let answeredAt = now()
        switch result {
        case let .success(reply):
            outcome = reply
            found = SendProblem.forOutcome(reply, at: now(), computerName: computerName(tried.computer))
        case let .failure(error):
            if error.managementCode == "too_many_files" {
                notify(session, .attachmentLimitsChanged)
            }
            outcome = EnqueueMessageOutcome.moveRefusal(error)
            if let outcome {
                found = SendProblem.forOutcome(outcome, at: now(), computerName: computerName(tried.computer))
            } else {
                refusal = error.transientRunnerRefusal(on: tried.lastAttemptRoute ?? tried.route)
                if let refusal, !tried.mayHaveArrived {
                    if refusalWait == nil { refusalWait = RunnerRefusalWait(refusal, at: answeredAt) }
                    else { refusalWait?.note(refusal, at: answeredAt) }
                }
                found = SendProblem.forError(
                    error, phoneIsOnline: networkIsSatisfied, at: answeredAt, computerName: computerName(tried.computer),
                    route: tried.lastAttemptRoute ?? tried.route, modelName: tried.modelName,
                    triesEnd: refusal == nil ? nil : refusalWait?.end, text: tried.text)
            }
        }
        // The upload and record stores can suspend. Use the current entry in
        // case it was accepted, withdrawn, deleted, held or rerouted meanwhile.
        guard var entry = entries[id], !withdrawing.contains(id) else { return }
        guard entry.phase != .held else { return }
        if case .terminalFailure("taken_back", _, _)? = outcome {
            // The person took it back, here or on another device, while a try
            // was under way.
            let records = await tried.store.remove(id: id, forSession: entry.visibleSession)
            if await delete(recordID: id) { notify(entry.visibleSession, .relocated(records: records)) }
            return
        }
        entry.refusalWait = refusalWait
        if let agentID = entry.agentID, entry.placementRetry == nil, outcome?.isMoveRefusal == true {
            // A refusal of a repeat does not settle a previous dropped attempt.
            if entry.mayHaveArrived {
                hold(id, in: session, with: routeChangedProblem())
                return
            }
            switch outcome {
            case .agentMoving?, .agentHeldElsewhere?, .agentMoved?:
                let previous = entry.problem
                let since = entry.moveSince ?? now()
                markForMove(&entry, since: since)
                entry.phase = .pending
                let hasLocationRefusal = outcome != .agentMoving
                let holder: String? = if case let .agentHeldElsewhere(holder)? = outcome { holder } else { nil }
                let refreshNow = hasLocationRefusal && (!entry.refreshedRefusal || entry.refusedHolder != holder)
                if hasLocationRefusal {
                    entry.refreshedRefusal = true
                    entry.refusedHolder = holder
                }
                entry.needsMoveHead = !hasLocationRefusal
                entries[id] = entry
                persist(entry, as: .pending)
                for followerID in order[session] ?? [] {
                    guard var follower = entries[followerID], follower.agentID == agentID, follower.position > entry.position,
                          follower.phase == .pending, follower.placementRetry == nil,
                          !follower.mayHaveArrived, !withdrawing.contains(followerID) else { continue }
                    markForMove(&follower, since: since)
                    entries[followerID] = follower
                    persist(follower, as: .pending)
                }
                if previous?.kind != .waitingForAgentMove { notify(session, .failed(.waitingForAgentMove)) }
                if moveWaitEnded(entry, agentID: agentID) {
                    hold(id, in: session, with: .endedMoveWait(since: now()))
                    return
                }
                if hasLocationRefusal {
                    await refreshAgentLocation?(agentID)
                }
                if !refreshNow, nextInLine(session) == id { await waitForRetry(in: session) }
                return
            default: break
            }
        }
        if entry.route != entry.lastAttemptRoute, entry.phase == .sending,
           found?.kind.isMoveRefusal != true, found?.isSessionReleased != true {
            entry.mayHaveArrived = true
            entries[id] = entry
            hold(id, in: session, with: routeChangedProblem())
            return
        }
        if let dropped = found, dropped.kind == .uncertain {
            entry.mayHaveArrived = true
            entry.refusalWait = nil
            if resendIsSafe(entry) {
                found = .droppedWhileSending(detail: dropped.detail, since: dropped.since)
            }
        }
        guard let found else {
            await accept(id, in: session)?.value
            return
        }
        entries[id] = entry
        if endTriesIfDue(id, in: session) { return }
        let previous = entry.problem
        // While attempts keep failing with a waiting problem, the problem
        // keeps the time the first one failed, because the mark appears
        // `SendProblem.alertDelay` after that time.
        let problem = if entry.waitingForMove, !entry.mayHaveArrived, found.kind == .waiting, let previous {
            previous
        } else if previous?.kind == .waiting && found.kind == .waiting {
            found.dated(previous?.since ?? found.since)
        } else {
            found
        }
        let isNew = previous?.kind != problem.kind || previous?.title != problem.title
        entry.problem = problem
        switch problem.kind {
        case .waiting, .waitingForAgentMove:
            entry.phase = .pending
            entries[id] = entry
            persist(entry, as: .pending)
            if isNew {
                notify(session, .failed(.waiting))
                scheduleAlert(in: session)
            }
            if let refusal {
                await waitAfterRefusal(refusal, of: id, in: entry.lane, until: entry.refusalWait?.end)
            } else {
                await waitForRetry(in: entry.lane)
            }
        case .refused, .uncertain, .notDelivered, .triesEnded, .agentMoving, .agentMoved:
            if problem.kind.sendsAgainAsNewMessage { entry.mayHaveArrived = false }
            entry.phase = .held
            entry.refusalWait = nil
            entries[id] = entry
            persist(entry, as: .held)
            notify(session, .failed(problem.kind))
            noteStop(of: entry)
            scheduleAlert(in: session)
            startWorkers(in: session)
            startConversations(unblockedBy: entry.agentID)
        }
    }

    /// Claims acceptance before any disk work can suspend. Removing the dispatch
    /// entry makes later proofs no-ops, even while the local record is being saved.
    /// Accepted means the computer took the message; the live queued-send list
    /// still decides whether it has reached the agent.
    @discardableResult
    private func accept(_ id: String, in session: String, seenHeld: Bool = false) -> Task<Void, Never>? {
        guard var entry = entries[id], entry.session == session, !withdrawing.contains(id) else { return nil }
        entries[id] = nil
        order[session]?.removeAll { $0 == id }
        endRefusalWait(of: id, in: session)
        startWorkers(in: session)
        startConversations(unblockedBy: entry.agentID)
        let visibleSession = entry.visibleSession
        if entry.importedShare { consumedShares.insert(id) }
        if entry.route == .occipital {
            entry = Entry(recordID: entry.recordID, session: entry.session, text: entry.text,
                          attachments: entry.attachments, createdAt: now(), store: entry.store,
                          computer: entry.computer, route: entry.route, clientMessageID: entry.clientMessageID,
                          agentID: entry.agentID, followsMove: entry.followsMove, recordSession: entry.recordSession,
                          previousRecordSessions: entry.previousRecordSessions, importedShare: entry.importedShare)
            entry.seenHeld = seenHeld
            if seenHeld { entry.phase = .held }
            acceptedPayloads[id] = entry
            persist(entry, as: .accepted)
            // The kept copy holds the attachment bytes itself, so delivery
            // can remove a shared photo's file from the share folder without
            // losing the attachment.
            SharePhoto.remove(share: id, root: sharePhotoRoot)
        } else if entry.importedShare {
            var consumed = entry
            consumed.attachments = []
            persist(consumed, as: .consumed)
        } else {
            persistRemoval(of: id)
        }
        return Task {
            let records = await entry.store.markDelivered(id: id, forSession: visibleSession)
            notify(visibleSession, .delivered(recordID: id, records: records))
            scheduleAlert(in: session)
        }
    }

    /// Only the original Chat Views route can recognise a repeat, and only
    /// while it still keeps the message id.
    private func resendIsSafe(_ entry: Entry) -> Bool {
        now().timeIntervalSince(entry.createdAt) < Self.resendWindow
            && entry.route != nil && entry.route == entry.lastAttemptRoute
    }

    private func waitForRetry(in lane: Lane) async {
        if wakePending.remove(lane) != nil { return }
        let interval = retryInterval
        let sleep = sleep
        let wait = Task { await sleep(interval) }
        retryWaits[lane] = wait
        await withTaskCancellationHandler {
            await wait.value
        } onCancel: {
            wait.cancel()
        }
        retryWaits[lane] = nil
        wakePending.remove(lane)
    }

    /// Waits for the next try of a message refused for now, or for the end of
    /// its tries when that comes first.
    private func waitAfterRefusal(_ refusal: RunnerRefusal, of id: String, in lane: Lane, until end: Date?) async {
        var delay = refusal.retryDelay
        var waitsForEnd = false
        if let end {
            let left = Duration.seconds(max(0, end.timeIntervalSince(now())))
            if left <= delay {
                delay = left
                waitsForEnd = true
            }
        }
        let sleep = sleep
        while true {
            let interval = delay
            let wait = Task { await sleep(interval) }
            // A network or foreground wake must not turn a refusal into a
            // faster series of tries, so `retryAllNow` never sees this wait.
            refusalWaits[lane] = RefusalWait(recordID: id, namesTime: refusal.namedWait != nil, task: wait)
            await withTaskCancellationHandler {
                await wait.value
            } onCancel: {
                wait.cancel()
            }
            refusalWaits[lane] = nil
            // The sleep can end just before the clock reaches the end. Trying
            // then would make one more try where the message should be held.
            guard waitsForEnd, let end, entries[id] != nil, !wait.isCancelled, !Task.isCancelled else { break }
            let left = end.timeIntervalSince(now())
            guard left > 0 else { break }
            delay = .seconds(left)
        }
        // Wakes received during a protected wait must not carry into the next attempt.
        wakePending.remove(lane)
    }

    /// Ends the conversation's wait when it belongs to `recordID`, which has
    /// just left the line. Another message leaving changes nothing.
    private func endRefusalWait(of recordID: String, in lane: Lane) {
        guard let wait = refusalWaits[lane], wait.recordID == recordID else { return }
        wait.task.cancel()
    }

    // MARK: What the conversation shows

    /// The problem to mark a message with now, or nil when it has none, or
    /// when it is waiting and hasn't waited `SendProblem.alertDelay` yet.
    func visibleProblem(for recordID: String) -> SendProblem? {
        guard let problem = entries[recordID].flatMap({ effectiveProblem(of: $0) })
            ?? acceptedPayloads[recordID]?.problem else {
            return nil
        }
        guard problem.kind == .waiting else { return problem }
        return now().timeIntervalSince(problem.since) >= SendProblem.alertDelay ? problem : nil
    }

    /// Whether the outbox still holds a message, for any reason.
    func holds(recordID: String) -> Bool { entries[recordID] != nil }

    /// Thinking follows dispatch, not the delayed alert beside a waiting message.
    /// The head of a fresh queue still belongs to the local submission while its
    /// sender is being resolved; a message behind another attempt does not.
    func isAwaitingAcceptance(recordID: String) -> Bool {
        guard let entry = entries[recordID] else { return false }
        if entry.phase == .sending { return true }
        return entry.phase == .pending && effectiveProblem(of: entry) == nil
            && nextInLine(entry.lane) == recordID
            && !entries.values.contains { $0.session == entry.session && $0.phase == .sending }
    }

    func hasAcceptance(recordID: String) -> Bool { acceptedPayloads[recordID] != nil }

    func wasWithdrawn(recordID: String) -> Bool { withdrawnRecords.contains(recordID) }

    struct RouteNeed {
        let session: String
        let computer: String?
        let waiting: Bool
    }

    /// A read-only view for route discovery; retry state remains owned here.
    var routeNeeds: [RouteNeed] {
        entries.values.map {
            RouteNeed(session: $0.session, computer: $0.computer,
                      waiting: $0.phase == .pending && $0.problem?.kind == .waiting)
        }
    }

    func holdsMovedSend(in session: String) -> Bool {
        entries.values.contains { $0.session == session && $0.problem?.kind == .agentMoved && $0.problem?.isArchivedMove != true }
    }

    func waitsForMove(in session: String) -> Bool {
        entries.values.contains { $0.session == session && $0.inMoveCohort }
    }

    /// The outbox's state for a message: the alert to show beside it, and
    /// whether it provably never reached the computer. Nil when the outbox no
    /// longer holds the message.
    func standing(for recordID: String) -> OutboxStanding? {
        guard let entry = entries[recordID] else { return nil }
        return OutboxStanding(
            problem: visibleProblem(for: recordID),
            provablyUnsent: entry.phase != .sending && !entry.mayHaveArrived,
            uploadProgress: entry.uploadProgress.latest)
    }

    func uploadProgress(for recordID: String) -> [Int: AttachmentUploadProgress] {
        entries[recordID]?.uploadProgress.latest ?? [:]
    }

    private nonisolated func progressReporter(
        for mailbox: UploadProgressMailbox, recordID: String, session: String
    ) -> @Sendable (Int, AttachmentUploadProgress?) async -> Void {
        { [weak self] index, progress in
            guard mailbox.record(progress, at: index) else { return }
            Task { @MainActor in
                await self?.drainUploadProgress(mailbox, recordID: recordID, session: session)
            }
        }
    }

    /// A message's own problem, or for one in line behind a message that
    /// can't get through, that message's problem, dated from when this one
    /// was sent.
    private func effectiveProblem(of entry: Entry) -> SendProblem? {
        if let problem = entry.problem { return problem }
        guard entry.phase != .held else { return nil }
        guard let first = firstInConversation(entry.session),
              first.recordID != entry.recordID,
              let blocking = first.problem, blocking.kind == .waiting
        else { return nil }
        return blocking.dated(max(blocking.since, entry.createdAt))
    }

    /// Wakes the conversation's screens when the next waiting message reaches
    /// `SendProblem.alertDelay`, so its mark appears on time.
    ///
    /// `after` skips the moments already handled, so a timer that fires
    /// before the clock has moved on (as in tests) doesn't fire again at once.
    private func scheduleAlert(in session: String, after handled: Date? = nil) {
        alertTimers[session]?.cancel()
        alertTimers[session] = nil
        let now = now()
        let floor = max(now, handled ?? .distantPast)
        let due = (order[session] ?? [])
            .compactMap { entries[$0] }
            .compactMap { entry -> Date? in
                guard let problem = effectiveProblem(of: entry), problem.kind == .waiting else {
                    return nil
                }
                return problem.since.addingTimeInterval(SendProblem.alertDelay)
            }
            .filter { $0 > floor }
            .min()
        guard let due else { return }
        let sleep = sleep
        // Rounded up to whole milliseconds, so the timer doesn't wake before
        // the mark is due.
        let delay = Duration.milliseconds(Int((max(0, due.timeIntervalSince(now)) * 1000).rounded(.up)))
        alertTimers[session] = Task { [weak self] in
            await sleep(delay)
            guard !Task.isCancelled, let self else { return }
            alertTimers[session] = nil
            // Woken before the mark is due (the clock was set back, or the
            // sleep ended short), the screens would find nothing to show yet,
            // and nothing else wakes them for it: wait for the rest.
            guard self.now() >= due else {
                scheduleAlert(in: session, after: handled)
                return
            }
            notify(session, .changed)
            scheduleAlert(in: session, after: due)
        }
    }

    // MARK: The reader's actions

    /// Removes a message the reader deleted, wherever it is in line. A try
    /// already under way finishes, and its answer is ignored.
    @discardableResult
    func delete(recordID: String) async -> Bool {
        guard !withdrawing.contains(recordID) else { return false }
        let payload = entries[recordID] ?? acceptedPayloads[recordID]
        if let payload, payload.followsMove || payload.recordSession != nil || payload.importedShare {
            withdrawing.insert(recordID)
            var tombstone = payload
            tombstone.attachments = []
            guard await persist(tombstone, as: .withdrawn).value else {
                withdrawing.remove(recordID)
                startWorker(payload.lane, wake: true)
                return false
            }
            await recordMoves[recordID]?.value
            let cleared = await removeRecords(recordID, from: payload.recordSessions, store: payload.store)
            withdrawing.remove(recordID)
            if cleared { persistRemoval(of: recordID, afterCleaningRecords: true) }
            if payload.importedShare { consumedShares.insert(recordID) }
        } else {
            persistRemoval(of: recordID)
        }
        withdrawnRecords.insert(recordID)
        accountWaits.removeValue(forKey: recordID)?.cancel()
        accountReceipts[recordID] = nil
        if let accepted = acceptedPayloads.removeValue(forKey: recordID) {
            notify(accepted.visibleSession, .changed)
        }
        guard let entry = entries[recordID] else { return true }
        let wasNext = nextInLine(entry.lane) == recordID
        entries[recordID] = nil
        order[entry.session]?.removeAll { $0 == recordID }
        notify(entry.visibleSession, .changed)
        scheduleAlert(in: entry.session)
        // The message behind it may be next in line.
        if wasNext { retryWaits[entry.lane]?.cancel() }
        endRefusalWait(of: recordID, in: entry.lane)
        startWorkers(in: entry.session)
        startConversations(unblockedBy: entry.agentID)
        return true
    }

    /// Removes a held message and returns what it said, for the reader to
    /// change and send again.
    func takeForEditing(recordID: String) async -> (text: String, attachments: [MessageAttachment])? {
        if let entry = acceptedPayloads[recordID],
           entry.wantedBack || entry.problem?.isHostRefused == true || accountReceipts[recordID]?.hostRefusal != nil
            || accountReceipts[recordID]?.accountRetryAt() != nil {
            return await withdrawForEditing(entry)
        }
        guard let entry = entries[recordID],
              entry.phase == .held || (entry.phase == .pending && effectiveProblem(of: entry)?.kind == .waitingForAgentMove)
        else { return nil }
        return await withdrawForEditing(entry)
    }

    enum WaitingForEditing {
        case taken(text: String, attachments: [MessageAttachment])
        /// It stays where it is, for this reason. `.unknown` means that it may
        /// have arrived, which the problem mark beside the message says.
        case stays(ChatTakeBack.Stay)
    }

    /// Whether a message still waits here and certainly hasn't reached its
    /// computer, so editing it can't say the same thing twice. A try may be
    /// under way: `takeWaitingForEditing` waits for its end.
    func canEditWaiting(recordID: String) -> Bool {
        guard let entry = entries[recordID] else { return false }
        return entry.phase != .held && !entry.mayHaveArrived && !entry.neverResend && !entry.migrationPending
            && !withdrawing.contains(recordID)
    }

    /// Takes a waiting message out of the line and returns what it said.
    ///
    /// A try that's under way may still reach the computer, so only its end
    /// says whether the message can be edited. One that takes longer than
    /// `limit` keeps its message, and the person can ask again.
    func takeWaitingForEditing(recordID: String, within limit: Duration = .seconds(10)) async -> WaitingForEditing {
        guard canEditWaiting(recordID: recordID), let session = entries[recordID]?.session,
              wantedForEditing.insert(recordID).inserted else { return .stays(.unavailable) }
        if entries[recordID]?.phase == .sending { await endOfTry(recordID, within: limit) }
        wantedForEditing.remove(recordID)
        defer { startWorkers(in: entries[recordID]?.session ?? session) }
        guard let entry = entries[recordID] else {
            return .stays(wasWithdrawn(recordID: recordID) ? .unknown : .delivered)
        }
        guard entry.phase != .sending else { return .stays(.unavailable) }
        guard !entry.mayHaveArrived else { return .stays(.unknown) }
        guard let content = await withdrawForEditing(entry) else { return .stays(.unavailable) }
        return .taken(text: content.text, attachments: content.attachments)
    }

    private func endOfTry(_ id: String, within limit: Duration) async {
        let sleep = sleep
        let timer = Task { [weak self] in
            await sleep(limit)
            guard !Task.isCancelled else { return }
            self?.endTryWait(for: id)
        }
        await withCheckedContinuation { tryEnds[id] = $0 }
        timer.cancel()
    }

    private func endTryWait(for id: String) { tryEnds.removeValue(forKey: id)?.resume() }

    func hasPayloadForEditing(recordID: String) -> Bool {
        entries[recordID] != nil || acceptedPayloads[recordID] != nil
    }

    private func withdrawForEditing(_ entry: Entry) async -> (text: String, attachments: [MessageAttachment])? {
        guard !entry.migrationPending,
              let draft = try? entry.attachments.map({ attachment in
                  guard let file = attachment.file else { return attachment }
                  return attachment.backed(by: try file.draftLink())
              }) else { return nil }
        guard await delete(recordID: entry.recordID) else { return nil }
        return (entry.text, draft)
    }

    private func removeRecords(_ id: String, from sessions: Set<String>, store: SentMessageStore) async -> Bool {
        var saved = true
        for session in sessions {
            let removed = await store.removePersisted(id: id, forSession: session)
            saved = saved && removed
        }
        await publishRecords(in: sessions, store: store)
        return saved
    }

    /// Puts a held message back in line, at the end of its conversation's line.
    /// Does nothing for a message that must never be sent again.
    func sendAgain(recordID: String) {
        guard var entry = entries[recordID], allowsSendingAgain(recordID: recordID) else { return }
        entry.phase = .pending
        entry.writtenAt = now()
        entry.placementRetry = entry.problem?.placementRetry ?? entry.placementRetry
        entry.problem = nil
        entry.followsMove = false
        entry.moveSince = nil
        entry.refusedHolder = nil
        entry.refreshedRefusal = false
        entry.position = allocatePosition()
        entry.legacyPosition = false
        entries[recordID] = entry
        order[entry.session]?.removeAll { $0 == recordID }
        order[entry.session, default: []].append(recordID)
        persist(entry, as: .pending)
        notify(entry.session, .changed)
        startWorker(entry.lane, wake: true)
    }

    /// Whether the reader may send a held message again. False for a share
    /// that may have arrived through the share sheet's own session.
    func allowsSendingAgain(recordID: String) -> Bool {
        guard let entry = entries[recordID] else { return false }
        if entry.problem?.detail == "destination_unsafe" {
            guard let retry = entry.problem?.placementRetry, retry.expiresAt > now(),
                  entry.route == .occipital, entry.lastAttemptRoute == .occipital else { return false }
        }
        return entry.phase == .held && !entry.neverResend && !entry.migrationPending && entry.problem?.kind.sendsAgainAsNewMessage != true
            && entry.problem?.prohibitsResending != true
            && (!entry.mayHaveArrived || entry.lastAttemptRoute != nil && entry.route == entry.lastAttemptRoute)
    }

    /// Tries the conversation's first waiting message now, unless a refusal
    /// named the time of its next try. The end of its tries stays the same.
    func tryNow(recordID: String) {
        guard let entry = entries[recordID] else { return }
        retryWaits[entry.lane]?.cancel()
        if let wait = refusalWaits[entry.lane], !wait.namesTime { wait.task.cancel() }
    }

    /// Points a conversation's messages that never reached their computer at
    /// `computer` (`PairedComputer.id`), the computer now running the
    /// conversation, and tries them now. Called with every fleet poll, so a
    /// conversation whose agent moved, during this run or before it, takes its
    /// waiting messages along. A message that may have arrived stays with its
    /// computer, which is the only one that could recognise it as a repeat;
    /// so does one being sent, or held after its computer refused it.
    func conversation(_ session: String, runsOn computer: String) {
        var moved = false
        for id in order[session] ?? [] {
            guard var entry = entries[id], entry.computer != computer, !withdrawing.contains(id) else { continue }
            if (entry.phase == .pending && entry.placementRetry != nil)
                || (entry.phase == .held && entry.problem?.placementRetry != nil) {
                holdPlacementWithoutRetry(id, in: session)
                continue
            }
            guard entry.phase == .pending, !entry.followsMove, !entry.mayHaveArrived
            else { continue }
            entry.computer = computer
            entries[id] = entry
            persist(entry, as: .pending)
            // The refusal, and any time it named, came from the other computer.
            endRefusalWait(of: id, in: session)
            moved = true
        }
        if moved { startWorker(session, wake: true) }
    }

    private func holdPlacementWithoutRetry(_ id: String, in session: String) {
        let problem = SendProblem.forError(ChatUploadRefusal.folderPermissionRefusal, phoneIsOnline: nil,
            at: now(), computerName: computerName(entries[id]?.computer))
        hold(id, in: session, with: problem)
    }

    /// Drops the messages among `recordIDs` that were held because they may
    /// have arrived, now that the conversation shows their turns. Messages
    /// that provably never arrived are kept, whatever the conversation shows.
    func conversationShows(recordIDs: [String], in session: String) {
        var dropped = false
        for id in recordIDs {
            guard let entry = entries[id], entry.session == session, entry.phase == .held,
                  entry.problem?.kind == .uncertain
            else { continue }
            if entry.importedShare { consumedShares.insert(id) }
            entries[id] = nil
            order[session]?.removeAll { $0 == id }
            persistRemoval(of: id)
            dropped = true
        }
        if dropped { notify(session, .changed) }
    }

    // MARK: Observing

    /// Calls `handler` with each change to a conversation's messages, for as
    /// long as `owner` is alive.
    func observe(
        session: String, owner: AnyObject, _ handler: @escaping @MainActor (Event) -> Void
    ) {
        observers[session, default: []].append(Observer(owner: owner, handler: handler))
    }

    /// Progress is a hint to read the latest value for the record, not a row change.
    func observeUploadProgress(
        session: String, owner: AnyObject, _ handler: @escaping @MainActor (String) async -> Void
    ) {
        uploadProgressObservers[session, default: []].append(UploadProgressObserver(owner: owner, handler: handler))
    }

    private func drainUploadProgress(_ mailbox: UploadProgressMailbox, recordID: String, session: String) async {
        #if DEBUG
        defer { didDrainUploadProgressForTesting?() }
        #endif
        while let revision = mailbox.pendingRevision {
            let live = (uploadProgressObservers[session] ?? []).filter { $0.owner != nil }
            uploadProgressObservers[session] = live
            for observer in live where observer.owner != nil {
                // A suspended observer must not let an older attempt publish
                // after delivery, a hold, or a route change.
                guard mailbox.pendingRevision != nil, let entry = entries[recordID],
                      entry.uploadProgress === mailbox, entry.phase == .sending,
                      entry.route == entry.lastAttemptRoute else { break }
                await observer.handler(recordID)
            }
            guard mailbox.needsAnotherPass(after: revision) else { return }
        }
    }

    private func notify(_ session: String, _ event: Event) {
        let live = (observers[session] ?? []).filter { $0.owner != nil }
        observers[session] = live
        for observer in live { observer.handler(event) }
    }

    // MARK: Disk

    @discardableResult
    private func persist(_ entry: Entry, as phase: OutboxPersistence.Phase) -> Task<Bool, Never> {
        guard !entry.migrationPending, !withdrawing.contains(entry.recordID) || phase == .withdrawn else {
            return Task { false }
        }
        let stored = OutboxPersistence.Stored(
             recordID: entry.recordID, session: entry.session,
             text: phase == .withdrawn || phase == .consumed ? "" : entry.text,
            createdAt: entry.createdAt,
            attachments: entry.attachments.map {
                OutboxPersistence.StoredAttachment(filename: $0.filename, mime: $0.mime, requestsPrompt: $0.requestsPrompt)
            },
            phase: phase, problem: phase == .held || entry.problem?.isHostRefused == true
                || (phase == .pending && entry.waitingForMove) ? entry.problem : nil,
            mayHaveArrived: entry.mayHaveArrived, computer: entry.computer,
            neverResend: entry.neverResend ? true : nil,
            route: entry.route, lastAttemptRoute: entry.lastAttemptRoute,
            resendUsed: entry.resendUsed, seenHeld: entry.seenHeld, wantedBack: entry.wantedBack ? true : nil, clientMessageID: entry.clientMessageID,
             agentID: entry.agentID, position: entry.position, recordSourceSession: entry.recordSourceSession,
             legacyPosition: entry.legacyPosition,
             followsMove: entry.followsMove, moveSince: entry.moveSince, recordSession: entry.recordSession,
             previousRecordSessions: Array(entry.previousRecordSessions).sorted(), refusedHolder: entry.refusedHolder,
             refreshedRefusal: entry.refreshedRefusal, importedShare: entry.importedShare,
             placementRetry: entry.placementRetry, refusalWait: entry.refusalWait, writtenAt: entry.writtenAt)
        return enqueueCheckedDiskWork { [weak self] disk in
            let attachments = await disk.save(stored, attachments: entry.attachments)
            if phase != .withdrawn && phase != .consumed {
                await self?.noteDiskWrite(attachments, recordID: entry.recordID, phase: phase)
            }
            return attachments != nil
        }
    }

    private func noteDiskWrite(_ attachments: [MessageAttachment]?, recordID: String, phase: OutboxPersistence.Phase) {
        if phase == .accepted {
            if let attachments, acceptedPayloads[recordID]?.attachments.count == attachments.count {
                acceptedPayloads[recordID]?.attachments = attachments
            }
            return
        }
        guard var current = entries[recordID] else { return }
        let failed = attachments == nil
        let moved = attachments.map { !current.attachments.elementsEqual($0, by: { $0.file?.url == $1.file?.url }) } ?? false
        guard current.diskWriteFailed != failed || moved else { return }
        current.diskWriteFailed = failed
        if let attachments { current.attachments = attachments }
        entries[recordID] = current
    }

    private func persistRemoval(of recordID: String, afterCleaningRecords: Bool = false) {
        SharePhoto.remove(share: recordID, root: sharePhotoRoot)
        enqueueDiskWork { await $0.remove(recordID: recordID, afterCleaningRecords: afterCleaningRecords) }
    }

    func finishShareImport(keeping ids: Set<String>) async {
        await enqueueDiskWork { await $0.pruneConsumedShareTombstones(keeping: ids) }.value
    }

    @discardableResult
    private func enqueueDiskWork(
        _ work: @escaping @Sendable (OutboxPersistence) async -> Void
    ) -> Task<Void, Never> {
        guard let persistence else { return Task {} }
        let previous = persistenceTail
        let task = Task {
            await previous?.value
            await work(persistence)
        }
        persistenceTail = task
        return task
    }

    private func enqueueCheckedDiskWork(
        _ work: @escaping @Sendable (OutboxPersistence) async -> Bool
    ) -> Task<Bool, Never> {
        guard let persistence else { return Task { true } }
        let previous = persistenceTail
        let task = Task {
            await previous?.value
            return await work(persistence)
        }
        persistenceTail = Task { _ = await task.value }
        return task
    }

    private func restore(from persistence: OutboxPersistence, store: SentMessageStore) async {
        let restored = await persistence.loadAll()
        let now = now()
        let admitted = entries.values.sorted { $0.position < $1.position }
        let needsPositions = restored.contains {
            let phase = $0.message.phase
            return (phase == .pending || phase == .dispatching || phase == .held) && ($0.message.position ?? 0) <= 0
        }
        nextPosition = needsPositions ? restored.count : restored.compactMap { $0.message.position }.max() ?? 0
        for var entry in admitted {
            entry.position = allocatePosition()
            entries[entry.recordID] = entry
            persist(entry, as: entry.phase == .held ? .held : .pending)
        }
        var sessions: [String] = []
        for (index, item) in restored.sorted(by: {
            let first = $0.message, second = $1.message
            let firstLegacy = first.legacyPosition == true || (first.position ?? 0) <= 0
            let secondLegacy = second.legacyPosition == true || (second.position ?? 0) <= 0
            return (firstLegacy ? 0 : first.position ?? 0, first.createdAt, first.recordID)
                < (secondLegacy ? 0 : second.position ?? 0, second.createdAt, second.recordID)
        }).enumerated() {
            let stored = item.message
            guard entries[stored.recordID] == nil else { continue }
            var entry = Entry(
                recordID: stored.recordID, session: stored.session, text: stored.text,
                attachments: item.attachments ?? [], createdAt: stored.createdAt, store: store,
                computer: stored.computer, route: stored.route,
                lastAttemptRoute: stored.lastAttemptRoute, agentID: stored.agentID,
                position: needsPositions ? index + 1 : stored.position ?? index + 1,
                legacyPosition: stored.legacyPosition == true || (stored.position ?? 0) <= 0,
                followsMove: stored.followsMove ?? (stored.problem?.kind == .waitingForAgentMove && stored.agentID != nil),
                moveSince: stored.moveSince ?? (stored.problem?.kind == .waitingForAgentMove ? stored.problem?.since : nil),
                recordSourceSession: stored.recordSourceSession, recordSession: stored.recordSession,
                previousRecordSessions: Set(stored.previousRecordSessions ?? []), refusedHolder: stored.refusedHolder,
                 refreshedRefusal: stored.refreshedRefusal ?? false, importedShare: stored.importedShare ?? false)
            entry.placementRetry = stored.placementRetry
            entry.refusalWait = stored.refusalWait
            entry.writtenAt = stored.writtenAt
            entry.needsMoveHead = entry.inMoveCohort
            if stored.phase == .withdrawn || stored.phase == .consumed {
                if entry.importedShare { consumedShares.insert(entry.recordID) }
                if stored.phase == .withdrawn {
                    withdrawnRecords.insert(entry.recordID)
                    let cleared = await removeRecords(entry.recordID, from: entry.recordSessions, store: store)
                    if cleared { persistRemoval(of: entry.recordID, afterCleaningRecords: true) }
                }
                continue
            }
            entry.mayHaveArrived = stored.mayHaveArrived ?? false
            entry.clientMessageID = stored.clientMessageID
            entry.neverResend = stored.neverResend ?? false
            entry.migrationPending = item.migrationPending
            // Held with a reason and known not to have arrived, such as for a computer that isn't paired any more: it never left.
            let neverLeft = stored.mayHaveArrived == false && stored.problem != nil && !entry.neverResend
            if stored.route == nil, !neverLeft,
               stored.problem?.kind.isMoveRefusal != true,
               stored.phase == .dispatching || stored.phase == .held
                 || stored.problem?.kind == .uncertain || entry.neverResend {
                entry.mayHaveArrived = true
            }
            if stored.phase == .accepted {
                if entry.importedShare { consumedShares.insert(entry.recordID) }
                entry.problem = stored.problem
                guard now.timeIntervalSince(stored.createdAt) < 48 * 60 * 60 else {
                    persistRemoval(of: stored.recordID)
                    continue
                }
                entry.resendUsed = stored.resendUsed ?? false
                entry.seenHeld = stored.seenHeld ?? false
                entry.wantedBack = stored.wantedBack ?? false
                if item.attachments == nil { entry.resendUsed = true }
                acceptedPayloads[entry.recordID] = entry
                continue
            }
            switch (stored.phase, item.attachments) {
            case _ where entry.neverResend:
                // Whatever its stored phase, a share that may have arrived is
                // never put back in line.
                entry.phase = .held
                entry.problem = stored.problem ?? .shareMayHaveArrived(since: now, computerName: computerName(entry.computer))
            case _ where item.migrationPending:
                // The existing files and record are intact. Do not let an
                // in-memory phase change rewrite them before the next load.
                entry.phase = .held
                entry.problem = stored.problem ?? SendProblem.forError(
                    UndispatchedCallError(CocoaError(.fileWriteUnknown)), phoneIsOnline: nil, at: now)
            case (.held, _) where stored.problem?.isSessionReleased == true:
                entry.phase = .held
                entry.problem = stored.problem
            case (_, nil):
                // An attachment's bytes never reached the disk, so the message
                // can't be sent as written.
                entry.phase = .held
                entry.problem = SendProblem(
                    kind: .refused, title: String(localized: .Chat.stopFileGone),
                    explanation: String(localized: .Chat.stopFileNotSaved),
                    detail: nil, since: now)
                persist(entry, as: .held)
            case _ where stored.route == nil && (entry.mayHaveArrived || stored.phase == .dispatching):
                // Without the saved route, the outbox cannot tell whether
                // Chat Views handled the original attempt.
                entry.mayHaveArrived = true
                entry.phase = .held
                entry.problem = stored.problem?.kind != .waiting ? stored.problem
                    : .interruptedByClosing(since: now, computerName: computerName(entry.computer))
                if entry.problem == nil {
                    entry.problem = .interruptedByClosing(since: now, computerName: computerName(entry.computer))
                }
                persist(entry, as: .held)
            case (.dispatching, _):
                if entry.lastAttemptRoute == .occipital, !entry.mayHaveArrived, !entry.attachments.isEmpty,
                   (try? await uploadStore.isPreparing(computer: entry.computer, session: entry.session,
                                                       message: entry.recordID, now: now)) == true {
                    entry.mayHaveArrived = false
                    entry.phase = .pending
                    persist(entry, as: .pending)
                    break
                }
                // The app closed during a try, which may have reached the computer.
                entry.mayHaveArrived = true
                entry.refusalWait = nil
                if resendIsSafe(entry) {
                    entry.phase = .pending
                } else {
                    entry.phase = .held
                    entry.problem = .interruptedByClosing(since: now, computerName: computerName(entry.computer))
                    persist(entry, as: .held)
                }
            case (.held, _) where stored.problem != nil:
                entry.phase = .held
                entry.problem = stored.problem
            case (.pending, _), (.held, _):
                entry.phase = .pending
                if stored.problem?.kind == .waitingForAgentMove, entry.agentID != nil {
                    entry.problem = stored.problem
                }
            case (.accepted, _), (.withdrawn, _), (.consumed, _):
                continue
            }
            entries[entry.recordID] = entry
            order[entry.session, default: []].append(entry.recordID)
            if needsPositions { persist(entry, as: entry.phase == .held ? .held : .pending) }
            if entry.importedShare, entry.recordSourceSession == nil {
                var echo = SentMessage(id: entry.recordID, text: entry.text, sentAt: entry.createdAt)
                echo.attachments = entry.attachments.map { SentAttachment($0) }
                await store.upsertShareEcho(echo, forSession: entry.visibleSession)
            }
            if entry.phase == .held, entry.recordSourceSession != nil { await finishRecordMove(entry.recordID) }
            if !sessions.contains(entry.session) { sessions.append(entry.session) }
        }
        for session in sessions {
            order[session]?.sort { (entries[$0]?.position ?? 0) < (entries[$1]?.position ?? 0) }
            var waitingSince: [String: Date] = [:]
            for id in order[session] ?? [] {
                guard var entry = entries[id], entry.phase == .pending, entry.placementRetry == nil,
                      !entry.mayHaveArrived, let agentID = entry.agentID else { continue }
                if entry.followsMove, let since = entry.moveSince { waitingSince[agentID] = since }
                else if let since = waitingSince[agentID] {
                    // Recover followers if the app closed after saving the refusal
                    // but before saving every change to the queue behind it.
                    markForMove(&entry, since: since)
                    entries[id] = entry
                    persist(entry, as: .pending)
                }
            }
            notify(session, .changed)
            startWorkers(in: session)
            scheduleAlert(in: session)
        }
    }

    // MARK: Tests

    #if DEBUG
    var didDrainUploadProgressForTesting: (() -> Void)?
    func flushPersistenceForTesting() async { await persistenceTail?.value }
    #endif

    /// Stops every worker and timer, once a demo or a test is finished with
    /// this outbox.
    func stop() {
        for entry in entries.values { entry.uploadProgress.close() }
        for task in accountWaits.values { task.cancel() }
        accountWaits.removeAll()
        accountReceipts.removeAll()
        accountWaitSessions.removeAll()
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        for task in workers.values { task.cancel() }
        for task in retryWaits.values { task.cancel() }
        for task in alertTimers.values { task.cancel() }
        for id in Array(tryEnds.keys) { endTryWait(for: id) }
        workers = [:]
        retryWaits = [:]
        refusalWaits = [:]
        wakePending = []
        alertTimers = [:]
    }
}

/// The upload commits bytes on its own executor. The main actor reads snapshots
/// of those bytes; no observer ever runs while the mutex is held.
private final class UploadProgressMailbox: Sendable {
    private struct State {
        var values: [Int: AttachmentUploadProgress]
        var revision = 0
        var drainPending = false
        var closed = false
    }

    private let state: Synchronization.Mutex<State>

    init(_ initial: [Int: AttachmentUploadProgress] = [:]) {
        state = .init(State(values: initial))
    }

    var latest: [Int: AttachmentUploadProgress] { state.withLock { $0.values } }
    var pendingRevision: Int? { state.withLock { $0.closed ? nil : $0.revision } }

    /// Returns true only when the caller needs to schedule a drain.
    func record(_ progress: AttachmentUploadProgress?, at index: Int) -> Bool {
        state.withLock { state in
            let previous = state.values[index]
            guard !state.closed, progress != previous else { return false }
            if let previous, let progress, previous.uploadID == progress.uploadID,
               progress.acknowledgedBytes < previous.acknowledgedBytes { return false }
            state.values[index] = progress
            state.revision &+= 1
            guard !state.drainPending else { return false }
            state.drainPending = true
            return true
        }
    }

    func needsAnotherPass(after revision: Int) -> Bool {
        state.withLock { state in
            if !state.closed, state.revision != revision { return true }
            state.drainPending = false
            return false
        }
    }

    func close() { state.withLock { $0.closed = true } }
}

/// The outbox's state for a message it still holds, which the conversation
/// screen uses to draw the message and to match it to the transcript.
struct OutboxStanding: Equatable, Sendable {
    /// The problem to show as an alert icon beside the message, or nil while
    /// none is due yet: a waiting message shows one only after
    /// `SendProblem.alertDelay`.
    var problem: SendProblem?
    /// Whether every attempt so far failed before reaching the computer, with
    /// none under way. The transcript can't contain such a message, so the
    /// conversation never pairs it with a user turn by timestamp; only a turn
    /// carrying the message's own id can be it.
    var provablyUnsent: Bool
    var uploadProgress: [Int: AttachmentUploadProgress] = [:]
}

/// Asks iOS for time to finish a try if the app leaves the foreground during
/// it, so a message sent just before the reader switches away still goes.
@MainActor
final class BackgroundWork {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    static func begin(if enabled: Bool, named name: String = "Send a message") -> BackgroundWork? {
        enabled ? BackgroundWork(name) : nil
    }

    private init(_ name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
            [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

/// Where the outbox keeps the messages it holds, so they survive the app
/// closing. One folder per message: its description and each attachment's
/// bytes. A folder is removed when its message is delivered or deleted.
///
/// Under Application Support rather than Caches, because iOS may clear Caches
/// and these are messages the reader wrote that haven't been sent. Excluded
/// from backups: a restored backup must not send them again.
actor OutboxPersistence {
    enum Phase: String, Codable, Sendable {
        case accepted
        case pending
        /// A try was under way when this was written.
        case dispatching
        case held
        case withdrawn
        case consumed
    }

    struct StoredAttachment: Codable, Sendable {
        let filename: String
        let mime: String
        var requestsPrompt: Bool? = nil
        var byteCount: Int? = nil
        var sha256: String? = nil
        var libraryReference: SentPhotoLibraryReference? = nil
        var libraryVideo: ChatLibraryVideo? = nil
    }

    struct Stored: Codable, Sendable {
        let recordID: String
        let session: String
        let text: String
        let createdAt: Date
        var attachments: [StoredAttachment]
        let phase: Phase
        /// Why a held message is held.
        let problem: SendProblem?
        /// Whether an attempt may have reached the computer. Missing from
        /// entries written before this field existed, and read as false then:
        /// an entry whose attempt was cut off is stored as `dispatching`,
        /// which counts as may-have-arrived whatever this says.
        let mayHaveArrived: Bool?
        /// The paired computer the message is for. Missing from entries
        /// written before messages recorded their computer: those go to the
        /// first paired computer, which was the only one then.
        var computer: String? = nil
        /// Whether the message must never be sent again, by the outbox or at
        /// the reader's asking: a share whose share session may have run it.
        /// Missing from entries written before this field existed, and read as
        /// false then.
        var neverResend: Bool? = nil
        var route: SessionRoute? = nil
        /// Missing on older entries, whose attempts could only have used prefrontal.
        var lastAttemptRoute: SessionRoute? = nil
        var resendUsed: Bool? = nil
        var seenHeld: Bool? = nil
        var wantedBack: Bool? = nil
        var clientMessageID: String? = nil
        var agentID: String? = nil
        var position: Int? = nil
        var recordSourceSession: String? = nil
        var legacyPosition: Bool? = nil
        var followsMove: Bool? = nil
        var moveSince: Date? = nil
        var recordSession: String? = nil
        var previousRecordSessions: [String]? = nil
        var refusedHolder: String? = nil
        var refreshedRefusal: Bool? = nil
        var importedShare: Bool? = nil
        var placementRetry: ChatUpload.PlacementRetry? = nil
        /// Missing on entries written before tries had an end. Their time
        /// counts from the next refusal.
        var refusalWait: RunnerRefusalWait? = nil
        var writtenAt: Date? = nil
    }

    struct Restored: Sendable {
        let message: Stored
        /// Nil when an attachment's bytes are missing.
        let attachments: [MessageAttachment]?
        var migrationPending = false
    }

    static var standardDirectory: URL { AppStores.current.places.outbox }

    static var standard: OutboxPersistence { AppStores.current.outboxPersistence }

    private let directory: URL
    private let writeRecord: @Sendable (Data, URL) throws -> Void
    private var consumedShareTombstones: Set<String>?

    init(directory: URL, writeRecord: @escaping @Sendable (Data, URL) throws -> Void = {
        try $0.write(to: $1, options: .atomic)
    }) {
        self.directory = directory
        self.writeRecord = writeRecord
    }

    @discardableResult
    func save(_ stored: Stored, attachments: [MessageAttachment]) -> [MessageAttachment]? {
        guard stored.attachments.count == attachments.count else { return nil }
        let manager = FileManager.default
        let folder = folder(for: stored.recordID)
        let record = folder.appendingPathComponent("entry.json")
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            excludeFromBackup()
            var saved = stored
            let existing = readRecord(record)
            var backed: [MessageAttachment] = []
            for (index, attachment) in attachments.enumerated() {
                let url = folder.appendingPathComponent("\(index).bin")
                let file: ChatAttachmentFile
                if let source = attachment.file {
                    if source.url != url, !manager.fileExists(atPath: url.path) {
                        try manager.linkItem(at: source.url, to: url)
                    }
                    file = ChatAttachmentFile(url: url, byteCount: source.byteCount, sha256: source.sha256)
                } else if let existing, existing.attachments.indices.contains(index),
                          let measured = fileReference(existing.attachments[index], url: url) {
                    file = measured
                } else {
                    try ChatAttachmentFile.checkSpace(for: attachment.byteCount, in: folder)
                    try attachment.data.write(to: url, options: .atomic)
                    file = try ChatAttachmentFile.measure(url)
                }
                saved.attachments[index].byteCount = file.byteCount
                saved.attachments[index].sha256 = file.sha256
                saved.attachments[index].libraryReference = attachment.libraryReference
                saved.attachments[index].libraryVideo = attachment.libraryVideo
                backed.append(attachment.backed(by: file))
            }
            try saveRecord(saved, to: record)
            if stored.phase == .consumed, stored.importedShare == true {
                consumedShareTombstones?.insert(stored.recordID)
            } else {
                consumedShareTombstones?.remove(stored.recordID)
            }
            if stored.phase == .withdrawn || stored.phase == .consumed {
                for file in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                    where file.pathExtension == "bin" {
                    try? manager.removeItem(at: file)
                }
            }
            return backed
        } catch {
            return nil
        }
    }

    private func saveRecord(_ stored: Stored, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try writeRecord(encoder.encode(stored), url)
    }

    private func readRecord(_ url: URL) -> Stored? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(Stored.self, from: data)
    }

    private func fileReference(_ described: StoredAttachment, url: URL) -> ChatAttachmentFile? {
        guard let size = described.byteCount, let digest = described.sha256 else { return nil }
        return ChatAttachmentFile(url: url, byteCount: size, sha256: digest)
    }

    /// The picker grants temporary access. Keep our own bytes before returning
    /// from that grant, and release the draft file when its last chip goes away.
    nonisolated func copyDraft(from source: URL) throws -> ChatAttachmentFile {
        let size = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard size.isRegularFile == true, let count = size.fileSize else { throw CocoaError(.fileReadUnknown) }
        guard count <= ChatAttachmentFile.maximumBytes else {
            throw ChatAttachmentFile.Refusal.tooLarge(ChatAttachmentFile.maximumBytes)
        }
        let draft = try ChatAttachmentFile.draftURL(in: directory)
        let url = source.pathExtension.isEmpty ? draft : draft.appendingPathExtension(source.pathExtension)
        do {
            try ChatAttachmentFile.checkSpace(for: count, in: url.deletingLastPathComponent())
            try FileManager.default.copyItem(at: source, to: url)
            return try ChatAttachmentFile.measure(url, removeOnRelease: true)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func storeDraft(_ attachment: MessageAttachment) throws -> MessageAttachment {
        if attachment.file != nil { return attachment }
        let url = try ChatAttachmentFile.draftURL(in: directory)
        do {
            try ChatAttachmentFile.checkSpace(for: attachment.byteCount, in: url.deletingLastPathComponent())
            try attachment.data.write(to: url, options: .atomic)
            return attachment.backed(by: try ChatAttachmentFile.measure(url, removeOnRelease: true))
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func remove(recordID: String, afterCleaningRecords: Bool = false) {
        let folder = folder(for: recordID)
        let url = folder.appendingPathComponent("entry.json")
        if let stored = readRecord(url), stored.importedShare == true {
            // A withdrawn message may still have local records to remove on the next launch.
            guard stored.phase != .consumed, stored.phase != .withdrawn || afterCleaningRecords else { return }
            let consumed = Stored(recordID: stored.recordID, session: stored.session, text: "", createdAt: stored.createdAt,
                attachments: [], phase: .consumed, problem: nil, mayHaveArrived: nil, importedShare: true)
            save(consumed, attachments: [])
            return
        }
        try? FileManager.default.removeItem(at: folder)
    }

    func deleteAll() {
        consumedShareTombstones = nil
        try? FileManager.default.removeItem(at: directory)
    }

    /// Once the importer has cleared a share from its inbox, the deduplication
    /// record no longer needs to survive a restart.
    func pruneConsumedShareTombstones(keeping ids: Set<String>) {
        if consumedShareTombstones == nil {
            guard let folders = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            else { return }
            consumedShareTombstones = Set(folders.compactMap { folder in
                guard let stored = readRecord(folder.appendingPathComponent("entry.json")),
                      stored.phase == .consumed, stored.importedShare == true else { return nil }
                return stored.recordID
            })
        }
        for id in consumedShareTombstones?.subtracting(ids) ?? [] {
            do {
                try FileManager.default.removeItem(at: folder(for: id))
                consumedShareTombstones?.remove(id)
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                consumedShareTombstones?.remove(id)
            } catch {
                // Retry a failed deletion on the next import pass.
            }
        }
    }

    /// Every message on disk. A folder whose description can't be read is
    /// left where it is rather than deleted: it may be a message a later
    /// build can read.
    func loadAll() -> [Restored] {
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        return folders.compactMap { folder in
            let record = folder.appendingPathComponent("entry.json")
            guard let original = readRecord(record) else { return nil }
            var stored = original
            var attachments: [MessageAttachment] = []
            for (index, described) in stored.attachments.enumerated() {
                let url = folder.appendingPathComponent("\(index).bin")
                guard FileManager.default.fileExists(atPath: url.path) else {
                    return Restored(message: original, attachments: nil)
                }
                guard let file = try? fileReference(described, url: url) ?? ChatAttachmentFile.measure(url) else {
                    return Restored(message: original, attachments: nil, migrationPending: true)
                }
                stored.attachments[index].byteCount = file.byteCount
                stored.attachments[index].sha256 = file.sha256
                var attachment = MessageAttachment(mime: described.mime, filename: described.filename,
                                                   file: file, requestsPrompt: described.requestsPrompt ?? false)
                attachment.libraryReference = described.libraryReference
                attachment.libraryVideo = described.libraryVideo
                attachments.append(attachment)
            }
            if original.attachments.contains(where: { $0.sha256 == nil || $0.byteCount == nil }) {
                do { try saveRecord(stored, to: record) }
                catch { return Restored(message: original, attachments: nil, migrationPending: true) }
            }
            return Restored(message: stored, attachments: attachments)
        }
    }

    /// Named by a digest: record ids are this app's own, but a folder name
    /// built from one should not depend on that.
    private func folder(for recordID: String) -> URL {
        let digest = SHA256.hash(data: Data(recordID.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name, isDirectory: true)
    }

    private func excludeFromBackup() {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = directory
        try? root.setResourceValues(values)
    }
}

// Legacy route spellings are hints, not a reason to drop a person's message.
// Unknown or removed routes wait for the directory; delivery safety is restored
// separately from the saved phase and mayHaveArrived fields.
extension OutboxPersistence.Stored {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        recordID = try values.decode(String.self, forKey: .recordID)
        session = try values.decode(String.self, forKey: .session)
        text = try values.decode(String.self, forKey: .text)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        attachments = try values.decode([OutboxPersistence.StoredAttachment].self, forKey: .attachments)
        phase = try values.decode(OutboxPersistence.Phase.self, forKey: .phase)
        problem = try values.decodeIfPresent(SendProblem.self, forKey: .problem)
        mayHaveArrived = try values.decodeIfPresent(Bool.self, forKey: .mayHaveArrived)
        computer = try values.decodeIfPresent(String.self, forKey: .computer)
        neverResend = try values.decodeIfPresent(Bool.self, forKey: .neverResend)
        route = try values.decodeIfPresent(String.self, forKey: .route).flatMap(SessionRoute.init(rawValue:))
        lastAttemptRoute = try values.decodeIfPresent(String.self, forKey: .lastAttemptRoute).flatMap(SessionRoute.init(rawValue:))
        resendUsed = try values.decodeIfPresent(Bool.self, forKey: .resendUsed)
        wantedBack = try values.decodeIfPresent(Bool.self, forKey: .wantedBack)
        seenHeld = try values.decodeIfPresent(Bool.self, forKey: .seenHeld)
        clientMessageID = try values.decodeIfPresent(String.self, forKey: .clientMessageID)
        agentID = try values.decodeIfPresent(String.self, forKey: .agentID)
        position = try values.decodeIfPresent(Int.self, forKey: .position)
        recordSourceSession = try values.decodeIfPresent(String.self, forKey: .recordSourceSession)
        legacyPosition = try values.decodeIfPresent(Bool.self, forKey: .legacyPosition)
        followsMove = try values.decodeIfPresent(Bool.self, forKey: .followsMove)
        moveSince = try values.decodeIfPresent(Date.self, forKey: .moveSince)
        recordSession = try values.decodeIfPresent(String.self, forKey: .recordSession)
        previousRecordSessions = try values.decodeIfPresent([String].self, forKey: .previousRecordSessions)
        refusedHolder = try values.decodeIfPresent(String.self, forKey: .refusedHolder)
        refreshedRefusal = try values.decodeIfPresent(Bool.self, forKey: .refreshedRefusal)
        importedShare = try values.decodeIfPresent(Bool.self, forKey: .importedShare)
        placementRetry = try values.decodeIfPresent(ChatUpload.PlacementRetry.self, forKey: .placementRetry)
        refusalWait = try values.decodeIfPresent(RunnerRefusalWait.self, forKey: .refusalWait)
        writtenAt = try values.decodeIfPresent(Date.self, forKey: .writtenAt)
    }
}

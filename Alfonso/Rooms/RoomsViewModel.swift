import Foundation
import Observation
import SignedKit

/// Drives the Rooms surface: a rooms list plus one open room's transcript.
/// The list is read from every paired computer, and each room is read and
/// written through the computer that listed it.
///
/// Polled rather than pushed, because the daemon offers no way to subscribe to a
/// room: while the surface is visible the open room is re-read every tick and
/// the list every fourth, so a transcript stays close to live without the list
/// costing a round trip it rarely needs.
///
/// A failed post stays with the transcript in the outbox. Other failed room
/// actions don't disturb the rendered transcript either.
@MainActor
@Observable
final class RoomsViewModel {
    enum Status: Equatable {
        case idle
        case live
        case failed(String)

        var message: String? {
            if case let .failed(message) = self { return message }
            return nil
        }
    }

    private(set) var rooms: [RoomsListRow] = []
    private(set) var status: Status = .idle
    let lifecycle: RoomLifecycleActions
    private let sharedActivity = SharedRoomActivity()
    let outbox: OutboxDriver
    /// The posts that the outbox has for each room, oldest first.
    private var outboxPosts: [String: [SendingRules.Message]] = [:]
    @ObservationIgnored private var outboxListener: UUID?
    private(set) var waitingForCreate = false
    private var createWaitGeneration: UUID?
    private(set) var canRepair = false
    private(set) var repairingRoom = false
    private(set) var repairNotice: String?
    private var rebuildingRoom = false
    private(set) var canLeave = false
    private(set) var canAdjourn = false
    private(set) var leftRooms: Set<String> = []

    // Open-room state.
    private(set) var activeRoomId: String?
    @ObservationIgnored private var openGeneration = UUID()
    private struct OpenRoom {
        let roomId: String
        let computer: Int
        let generation: UUID
    }

    private var openRoomScope: OpenRoom? {
        guard let roomId = activeRoomId else { return nil }
        return OpenRoom(roomId: roomId, computer: computer(for: roomId), generation: openGeneration)
    }

    private func isCurrent(_ scope: OpenRoom) -> Bool {
        activeRoomId == scope.roomId && openGeneration == scope.generation
            && computer(for: scope.roomId) == scope.computer
    }
    @ObservationIgnored private let mentionDisplay = AppStores.current.mentionDisplay
    private(set) var snapshot: RoomSnapshot? {
        didSet {
            if let name = snapshot?.members?.first(where: { $0.identity.harness == Self.operatorHarness })?.displayName,
               !name.isEmpty { mentionDisplay.personName = name }
        }
    }
    private(set) var events: [RoomEvent] = []
    private struct RoomDraft {
        var text = ""
        var urgent = false
    }
    private var drafts: [String: RoomDraft] = [:]
    /// Where the words of `drafts` are kept between launches.
    @ObservationIgnored private let savedDrafts: UnsentDraftStore?
    @ObservationIgnored private var restoredDrafts: Set<String> = []
    var composerText: String {
        get { activeRoomId.flatMap { drafts[$0]?.text } ?? "" }
        set { updateDraft(text: newValue) }
    }
    /// Urgency belongs to the draft, not to the reader's next room.
    var composerUrgent: Bool {
        get { activeRoomId.flatMap { drafts[$0]?.urgent } ?? false }
        set { updateDraft(urgent: newValue) }
    }
    private(set) var isSending = false

    private func updateDraft(text: String? = nil, urgent: Bool? = nil) {
        guard let roomId = activeRoomId else { return }
        restoreDraft(in: roomId)
        let previous = drafts[roomId] ?? RoomDraft()
        let nextText = text ?? previous.text
        let nextUrgent = urgent ?? previous.urgent
        guard nextText != previous.text || nextUrgent != previous.urgent else { return }
        drafts[roomId] = nextText.isEmpty && !nextUrgent ? nil : RoomDraft(text: nextText, urgent: nextUrgent)
        saveDraft(in: roomId)
    }

    /// Only its words are saved, not whether it is urgent. A copy under
    /// another computer would come back later, after the words were posted.
    private func saveDraft(in roomId: String) {
        guard let key = savedDraftKey(roomId) else { return }
        savedDrafts?.setText(drafts[roomId]?.text ?? "", for: key)
        for other in otherDraftKeys(than: key) { savedDrafts?.setText("", for: other) }
    }

    /// Puts back the words an earlier run of the app saved for a room, once
    /// its computer is known. Words typed before that win over saved ones. A
    /// shared room can come from another computer than the last time; its
    /// words then move there.
    private func restoreDraft(in roomId: String) {
        guard !restoredDrafts.contains(roomId), let key = savedDraftKey(roomId) else { return }
        restoredDrafts.insert(roomId)
        // From now on this room has its draft in memory. So the words of a post that couldn't be sent have to come here as well, and not
        // only into the storage.
        for key in [key] + otherDraftKeys(than: key) {
            savedDrafts?.open(key, on: self) { [weak self] in self?.putBack($0.text, in: roomId) }
        }
        guard drafts[roomId] == nil else { return saveDraft(in: roomId) }
        guard let savedDrafts else { return }
        if savedDrafts.text(for: key).isEmpty,
           let other = otherDraftKeys(than: key).first(where: { !savedDrafts.text(for: $0).isEmpty }) {
            _ = savedDrafts.move(from: other, to: key)
        }
        let text = savedDrafts.text(for: key)
        if !text.isEmpty { drafts[roomId] = RoomDraft(text: text) }
    }

    private func otherDraftKeys(than key: UnsentDraftStore.Key) -> [UnsentDraftStore.Key] {
        computerKeys.filter { $0 != key.computer }
            .map { .init(computer: $0, place: key.place, id: key.id) }
    }

    /// Nil until a computer is known to hold the room: a draft must not be
    /// saved under the first computer only because no other is known yet.
    private func savedDraftKey(_ roomId: String) -> UnsentDraftStore.Key? {
        guard savedDrafts != nil,
              let index = sharedActivity.pinnedComputers[roomId] ?? roomComputers[roomId] ?? (clients.count == 1 ? 0 : nil),
              computerKeys.indices.contains(index) else { return nil }
        return UnsentDraftStore.Key(computer: computerKeys[index], place: .room, id: roomId)
    }

    /// Whom `text` addresses in the open room: everyone, its named members,
    /// or no one.
    func addressing(of text: String) -> RoomAddressing {
        RoomMentions.addressing(of: text, memberHandles: mentionableMembers.map(\.name))
    }

    /// Whether a post in the open room can be urgent: only in a channel. In a
    /// meeting the prefrontal service ignores urgency from anyone but the chair,
    /// and then only under a room policy the phone doesn't read, while "@all"
    /// already wakes every member; a room whose mode isn't known offers
    /// nothing, so the switch never promises a wake that won't happen.
    var offersUrgency: Bool { snapshot?.room.mode == "channel" }

    /// Every paired computer's client, in the saved order. Each computer's
    /// prefrontal keeps its own rooms; with one computer, every call goes to it.
    private let clients: [any ManagementClient]
    /// The paired computers' names, in the same order, for the note naming a
    /// computer that can't be reached. Empty when the names aren't known.
    private let computerNames: [String]
    /// The computer that listed each room, as an index into `clients`. A
    /// room's reads, posts, signals and read marks go there.
    private var roomComputers: [String: Int] = [:] {
        didSet { if let activeRoomId { restoreDraft(in: activeRoomId) } }
    }
    /// Each computer's last rooms list that was read, so a computer that
    /// can't be read keeps its rooms listed.
    private var lastLists: [[RoomsListRow]?]
    /// Makes one list of them, and says which computer serves a room that several list.
    @ObservationIgnored private let joined: JoinedLists
    @ObservationIgnored private var isHandingIn = false
    private var listHubs: [Int: RoomHubAvailability] = [:]
    private var openRoomHub: RoomHubAvailability?
    /// The computers whose latest list read failed, as indexes into the
    /// clients the model was built with.
    var unreachableComputers: Set<Int> { listReads.unreachable }
    /// Those of `unreachableComputers` that do answer, but don't offer their
    /// rooms because they haven't confirmed this app.
    var unconfirmedComputers: Set<Int> {
        unreachableComputers.filter { index in
            listReads.failures[index].map { clients[index].hasNotConfirmedApp(after: $0) } ?? false
        }
    }
    var computerStates: [Int: ComputerReadState] { listReads.states }
    @ObservationIgnored private let listReads: ComputerReadBatch<RoomsListResult>
    /// The Rooms list's watches (`rooms.watch_for_user`), one per computer,
    /// while the Rooms page runs them. The list's poll skips a computer whose
    /// watch is open, since that watch's notices start its reads.
    @ObservationIgnored private let listWatches = ComputerWatchLoops()
    /// Paces the list reads that list notices start (`NoticeReadPacer`), so
    /// the watch never reads a computer's rooms more often than the list's
    /// regular ten-second poll.
    @ObservationIgnored private let listNoticeReads: NoticeReadPacer
    /// How many room screens follow each room now (`followRoom`). The poll
    /// loop leaves a followed room to its screen, which reads it itself.
    @ObservationIgnored private var roomFollowers: [String: Int] = [:]
    /// The rooms whose posts watch (`rooms.posts_watch`) is open now, counted
    /// because a newer screen's watch can open before an older one's closes.
    @ObservationIgnored private var openPostsWatches: [String: Int] = [:]
    @ObservationIgnored private var postsCoverage = WatchReadCoverage<String>()
    /// The posts watch loop for the room a screen follows. A room read that
    /// its computer answers shows the session is back, so a loop that had no
    /// usable session tries again.
    @ObservationIgnored private var postsLoop: (roomId: String, loop: WatchLoop)?
    /// Whether a read started by a posts notice is running, and whether
    /// another notice arrived while it ran, so one more read follows it.
    @ObservationIgnored private var postsReadRunning = false
    @ObservationIgnored private var postsReadOwed = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let listRefresh = ModelOwnedRefresh()
    private let sleep: @MainActor (Duration) async -> Void
    /// Highest transcript sequence seen; the next incremental read starts here.
    private var lastSeq: UInt64 = 0
    /// Sequence already acked to the server; avoids re-acking an unchanged tail.
    private var lastAckedSeq: UInt64 = 0
    /// The newest post already reported with `rooms.mark_read`. A newer post
    /// showing on screen sends once; the same or an older one never resends.
    /// If the send fails, the previous value is restored, so the next
    /// on-screen event tries again instead of skipping that post.
    private var markReadSentSeq: UInt64 = 0
    private let seenInApp: SeenInApp?
    /// Whether this device may post to a room, per the daemon's catalog.
    ///
    /// Offering a composer that cannot deliver is worse than offering none: the
    /// message is typed, sent, and lost, and the failure arrives as a transport
    /// error that reads like a temporary problem. Resolved from the catalog when
    /// a room opens, so a grant added later takes effect without a new build.
    private var postGrant: RoomActionAvailability = .unknown
    /// Whether this device may send a room signal (the Agree button). Separate
    /// from posting because they are separate grants and one may be held
    /// without the other.
    private var signalGrant: RoomActionAvailability = .unknown
    /// Whether the open room's computer lets this device add members
    /// (`rooms.invite`), per its catalog. Asked with the post and signal
    /// grants. The members list offers Add only when this is true and the
    /// room takes members; the computer may still refuse an invite, such as
    /// one to a full room.
    private(set) var canInvite = false
    private var inviting: [String: Set<String>] = [:]
    var isInviting: Bool { activeRoomId.flatMap { inviting[$0] }?.isEmpty == false }

    func isInviting(_ agentID: String) -> Bool { activeRoomId.flatMap { inviting[$0] }?.contains(agentID) == true }
    /// Whether the open room's computer lets this device remove members
    /// (`rooms.remove`), per its catalog, asked with `canInvite`.
    private(set) var canRemove = false
    /// Whether a removal waits for the computer's answer, so the members list
    /// sends one at a time.
    private(set) var isRemoving = false
    /// What became of an add or a removal that was only on its way when the
    /// computer answered, for the line above the members list.
    private(set) var memberNews: String?
    @ObservationIgnored private var removalCheck: Task<Void, Never>?
    /// The invites this phone sent that the room hasn't shown yet, so the read
    /// that shows one can say that the Fonso was added.
    private struct InviteOnItsWay {
        let origin: SharedRoomOrigin
        let eventId: String
        let sendId: String?
        let invitee: PendingRoomWrite.Invitee
    }
    @ObservationIgnored private var invitesOnTheirWay: [InviteOnItsWay] = []
    /// The `sendId` of each signal the computer hasn't answered yet, keyed by
    /// the exact request so a repeat uses the same id.
    private var unansweredSends: [String: String] = [:]

    /// The `sendId` for `request`: the one an unanswered earlier try of the
    /// same request used, or a new one.
    private func sendId(for request: String) -> String {
        let id = unansweredSends[request] ?? UUID().uuidString
        unansweredSends[request] = id
        return id
    }

    /// Settles a signal's `sendId`. After success or a refusal the
    /// request is answered, so the next try is new. Without an answer it may
    /// have arrived, so the id is kept for a repeat.
    private func settleSend(_ request: String, error: Error?) {
        if error?.storeBusyRetryDelay != nil { return }
        if error == nil || error?.managementCode != nil { unansweredSends[request] = nil }
    }
    /// What the computer said about the open room in its last read: whether
    /// the reader may post there, which also decides the Agree signal, and
    /// whether they may mark its posts read. Nil when the read didn't say,
    /// which leaves the catalog to decide.
    private var roomTakesPosts: Bool?
    private var roomTakesAcks: Bool?

    /// Whether the reader may post in the open room: the catalog's answer for
    /// this device, narrowed by the computer's answer for the room.
    var postAvailability: RoomActionAvailability {
        .combined(catalog: postGrant, roomTakesPosts: hubFault == nil ? roomTakesPosts : false)
    }
    /// Whether the reader may send the open room a signal. The computer decides
    /// signals with the same rule as posts.
    var signalAvailability: RoomActionAvailability {
        .combined(catalog: signalGrant, roomTakesPosts: roomTakesPosts)
    }

    /// How many of a room's newest events it opens on. Older events load a
    /// page at a time when the reader asks. A busy channel holds thousands of
    /// events: reading them all from the first on every open cost megabytes,
    /// and the transcript scrolled past for twenty seconds as pages arrived.
    static let pageSize: UInt64 = 150
    /// Whether the phone holds the open room's first event, so there is
    /// nothing earlier to load.
    private(set) var reachedStart = true
    private(set) var isLoadingEarlier = false

    /// The room whose read was permanently refused, if any.
    ///
    /// A refusal decided by this device's grants or its room membership does not
    /// change while the screen stays open, so re-reading produces the identical
    /// refusal every tick. Scoped to the room rather than a bare flag so opening
    /// a different room is unaffected, and cleared on every room change.
    private var refusedRoomId: String?

    /// Where the rooms list and each opened room are kept between launches.
    /// Nil keeps nothing.
    @ObservationIgnored private let cache: RoomCacheStore?
    /// Each computer's public key, in the order of `clients`, naming the
    /// computer a stored room came from.
    private let computerKeys: [String]
    @ObservationIgnored private let machineIDs: () -> [String: String]
    /// Where the rooms the person can post in are listed for the share
    /// sheet. Nil lists them nowhere, as in tests and fixtures.
    @ObservationIgnored private let shareTargets: ShareTargetsPublisher?
    /// Whether the rooms shown came from a read of the list, at this launch
    /// or an earlier one. Until then an empty list says nothing about the
    /// rooms, so the page mustn't call it empty.
    private(set) var listRead = false

    /// What the phone knows of the open room's posts, so a room with none on
    /// screen can say why: they are still being read, a read found none, or
    /// the last read failed.
    enum TranscriptState: Equatable {
        case notRead
        case read
        case failed
    }

    private(set) var transcriptState: TranscriptState = .notRead

    /// Whether a read of the open room has come back since it opened.
    private var readSinceOpening = false

    /// Whether the open room's posting answer is known: the catalog has been
    /// asked for the room's computer, and the room itself has answered, in a
    /// read since it opened or in the answer stored with its posts. Posting
    /// counts as allowed until then, so a message bar offered sooner could
    /// show in a room that takes no posts and then be taken away.
    var postingAnswerKnown: Bool {
        postGrant != .unknown && (readSinceOpening || roomTakesPosts != nil)
    }

    /// What was last stored of the open room, so a poll that changed nothing
    /// isn't stored again. Nil until the room's first read is stored.
    private struct StoredMark: Equatable {
        var roomId: String
        var lastSeq: UInt64
        var count: Int
        var canPost: Bool?
        var canAck: Bool?
        var hubFault: RoomHubFault?
    }

    private var storedMark: StoredMark?

    /// The agents the home screen knows, by the harness and session they run
    /// in, with each one's name and avatar creature. A room names the author
    /// of a post only by harness and session, so this is how the room shows
    /// the author's name and creature instead.
    @ObservationIgnored let creatures: AgentCreatureDirectory

    /// The paired computer with that machine ID, or nil where none has it or
    /// more than one.
    func computer(machine: String) -> (client: any ManagementClient, name: String?)? {
        let names = Dictionary(uniqueKeysWithValues: computerKeys.indices.map {
            (computerKeys[$0], computerNames.indices.contains($0) ? computerNames[$0] : "")
        })
        guard case let .paired(key) = ComputerDisplayNames(names: names, machineIDs: machineIDs()).match(machineID: machine),
              let index = computerKeys.firstIndex(of: key) else { return nil }
        return (clients[index], names[key].flatMap { $0.isEmpty ? nil : $0 })
    }

    convenience init(client: any ManagementClient,
                     cache: RoomCacheStore? = nil,
                     creatures: AgentCreatureDirectory = .shared,
                     outbox: OutboxDriver? = nil,
                     sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.init(clients: [client], cache: cache, creatures: creatures, sleep: sleep, outbox: outbox)
    }

    /// `clients` holds every paired computer's client, and at least one;
    /// `computerNames` their names and `computerKeys` their public keys, in
    /// the same order. Without keys, each computer is known by its client's
    /// `computerID`, or by its place in `clients` when that has none. With a `cache`, the model opens on the rooms list it
    /// stored last.
    init(clients: [any ManagementClient],
         joined: JoinedLists? = nil,
         computerNames: [String] = [],
         computerKeys: [String] = [],
         machineIDs: @escaping () -> [String: String] = { ComputerMachineIDs.load() },
         cache: RoomCacheStore? = nil,
         creatures: AgentCreatureDirectory = .shared,
          sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
          now: @escaping @Sendable () -> Date = { Date() },
          readSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
           listNoticeReadGap: Duration = .seconds(10),
           lifecycleActions: RoomLifecycleActions? = nil,
           shareTargets: ShareTargetsPublisher? = nil,
           outbox: OutboxDriver? = nil,
           savedDrafts: UnsentDraftStore? = nil,
           seenInApp: SeenInApp? = nil) {
        precondition(!clients.isEmpty, "the rooms model needs a computer to read")
        self.shareTargets = shareTargets
        self.seenInApp = seenInApp
        self.savedDrafts = savedDrafts
        listNoticeReads = NoticeReadPacer(gap: listNoticeReadGap)
        self.clients = clients
        self.joined = joined ?? JoinedLists(clients: clients)
        self.computerNames = computerNames
        self.computerKeys = computerKeys.count == clients.count
            ? computerKeys : clients.enumerated().map { $1.computerID ?? "computer \($0)" }
        self.machineIDs = machineIDs
        self.cache = cache
        lifecycle = lifecycleActions ?? RoomLifecycleActions(storageURL: cache == nil ? nil : RoomLifecycleActions.defaultURL)
        self.lastLists = Array(repeating: nil, count: clients.count)
        listReads = ComputerReadBatch(count: clients.count, now: now, sleep: readSleep)
        self.creatures = creatures
        self.sleep = sleep
        self.outbox = outbox ?? AppStores.current.outbox
        // The list can change without a rooms list being read: when the fleet's reads find a computer silent, its shared rooms go to one
        // that answers.
        self.joined.observe { [weak self] news in
            guard let self, news.rooms != nil, self.listRead, !self.isHandingIn else { return }
            self.joinRooms()
        }
        restoreList()
        cache?.pruneStale()
        outboxListener = self.outbox.observe { [weak self] news in
            if news.isStart || !news.messages.isEmpty { self?.readOutboxPosts() }
        }
        readOutboxPosts()
        // The app starts the outbox by itself, and this finds it running.
        Task { [outbox = self.outbox] in await outbox.start() }
    }

    /// Shows the rooms list stored at the last launch, each row with the
    /// computer that served it. A room from a computer that is no longer
    /// paired is left out. Each computer's rows also stand in for its list
    /// until it is read, so one that can't be reached keeps its rooms listed.
    private func restoreList() {
        guard let stored = cache?.loadList() else { return }
        var lists = lastLists
        for entry in stored.rows {
            guard let computer = computerKeys.firstIndex(of: entry.computer) else { continue }
            if lists[computer] == nil { lists[computer] = [] }
            lists[computer]?.append(entry.row)
        }
        lastLists = lists
        joinRooms(read: Array(lists.indices))
        listRead = true
    }

    /// Makes the one list of every computer's, after the lists of `read` have come.
    private func joinRooms(read: [Int] = []) {
        isHandingIn = true
        joined.hears(read.compactMap { index in
            lastLists[index].map { rows in
                (index, .rooms(rows.map {
                    .init(id: $0.id, headSeq: $0.headSeq ?? 0, active: $0.lastActivityAt.flatMap { Int64(exactly: $0.rounded()) })
                }))
            }
        })
        isHandingIn = false
        let read = lastLists.map { Dictionary(($0 ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        var served: [String: Int] = [:]
        rooms = joined.rooms.compactMap { room in
            guard let index = joined.index(of: room.computer), let row = read[index][room.room] else { return nil }
            served[room.room] = index
            return row
        }
        // A room that nobody lists any more can still be open, and a tapped notification can have named one that isn't listed yet.
        roomComputers.merge(served) { _, listed in listed }
        publishShareRooms()
    }

    /// Lists the channels the person is a member of, open now, for the share
    /// sheet: the rooms a share can be posted in.
    private func publishShareRooms() {
        guard let shareTargets else { return }
        shareTargets.publishRooms(rooms.compactMap { row in
            guard row.room.mode == "channel", row.member != nil,
                  ["active", "convened"].contains(row.room.state.lowercased()),
                  let index = roomComputers[row.id], computerKeys.indices.contains(index)
            else { return nil }
            return ShareTargets.Room(
                roomId: row.id, title: row.room.title ?? row.id,
                computer: computerKeys[index].trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                computerName: computerNames.indices.contains(index) ? computerNames[index] : "")
        })
    }

    /// The paired computer that listed a room, by `PairedComputer.id`, as the
    /// share sheet records it; nil for fixtures, which name no computer.
    func computerID(ofRoom roomId: String) -> String? {
        client(for: roomId).computerID
    }

    func voiceTransport(forRoom roomId: String) -> (any VoiceMediaTransport)? {
        client(for: roomId).voiceTransport
    }

    /// The client of the computer that listed a room; the first computer's
    /// for a room no computer has listed, or when no room is named. Every
    /// room call goes through here, so it reaches the room's own computer.
    private func client(for roomId: String?) -> any ManagementClient {
        clients[roomId.map { computer(for: $0) } ?? 0]
    }

    private func computer(for roomId: String) -> Int {
        sharedActivity.pinnedComputers[roomId] ?? roomComputers[roomId] ?? 0
    }

    /// Records that a tapped notification from `computer`, an index into the
    /// paired computers' saved order, named the room. A computer that has
    /// listed the room still comes first only when it agrees: the tap names
    /// the computer whose key verified the push, and the room is read from
    /// there, like an ask whose notification named its computer first. An
    /// index outside the paired computers is ignored.
    func notePushOrigin(roomID: String, computer: Int) {
        guard clients.indices.contains(computer) else { return }
        roomComputers[roomID] = computer
    }

    deinit {
        pollTask?.cancel()
        removalCheck?.cancel()
    }

    // MARK: Polling

    /// Starts the foreground poll loop.
    ///
    /// The open room refreshes every tick and the list every fourth (about ten
    /// seconds at the default interval), because a transcript being read wants
    /// to stay close to live while the list behind it rarely changes and costs a
    /// round trip each time. Screen owners await `makePollingLoop` directly;
    /// this task-returning entry point is for owners with an explicit stop.
    @discardableResult
    func startPolling(interval: Duration = .milliseconds(2_500)) -> Task<Void, Never> {
        pollTask?.cancel()
        let run = makePollingLoop(interval: interval)
        let task = Task { await run() }
        pollTask = task
        return task
    }

    /// The caller owns cancellation; the loop does not retain the model asleep.
    func makePollingLoop(
        interval: Duration = .milliseconds(2_500),
        initialReadID: UUID? = nil
    ) -> @MainActor () async -> Void {
        let cancelledAtStart = Task.isCancelled
        let sleep = sleep
        return { [weak self] in
            guard !cancelledAtStart else { return }
            guard !Task.isCancelled else { return }
            var tick = 0
            while !Task.isCancelled {
                guard self != nil else { return }
                await ManagementReadPriority.withBackground(if: tick != 0) {
                    await self?.pollTick(refreshList: tick % 4 == 0, initialReadID: tick == 0 ? initialReadID : nil)
                }
                tick &+= 1
                guard !Task.isCancelled else { return }
                await sleep(interval)
            }
        }
    }

    /// A replacement rooms screen can appear while the previous screen's list
    /// read is still pending. Reserving that read's ID before the new screen's
    /// async loop gets a turn makes the loop join it, not send a second read.
    /// With no read pending this returns nil and the loop starts its own.
    func reserveInitialListRead(_ id: UUID) -> (@MainActor @Sendable () -> Void)? {
        listRefresh.reserve(id)
    }

    #if DEBUG
    var listReadInFlightForTesting: Bool { listRefresh.hasReadInFlight }
    #endif

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func pollTick(refreshList: Bool, initialReadID: UUID? = nil) async {
        guard !Task.isCancelled else { return }
        if refreshList { await pollRefreshRooms(initialReadID: initialReadID) }
        guard !Task.isCancelled else { return }
        // A room its screen follows is read by that screen (`followRoom`).
        if let roomId = activeRoomId, roomFollowers[roomId, default: 0] == 0 { await refreshOpenRoom() }
    }

    /// Whether any paired computer lets this phone make a room. A computer that
    /// can't be asked right now counts as one that does.
    func offersRoomCreation() async -> Bool {
        for client in clients where await client.isOperationAvailable(FedOperation.roomsCreate.rawValue) { return true }
        return false
    }

    /// Re-reads whether posting and signalling are offered to this device.
    ///
    /// A local catalog lookup rather than a round trip, so it costs nothing to
    /// repeat on every room open — which is what lets a grant added on the computer
    /// take effect without reinstalling the app.
    func refreshActionAvailability() async {
        guard let scope = openRoomScope else { return }
        let client = clients[scope.computer]
        let post = await client.isOperationAvailable(FedOperation.roomsPost.rawValue)
        let signal = await client.isOperationAvailable(FedOperation.roomsSignal.rawValue)
        let invite = await client.isOperationAvailable(FedOperation.roomsInvite.rawValue)
        let remove = await client.isOperationAvailable(FedOperation.roomsRemove.rawValue)
        let leave = await client.isOperationAvailable(FedOperation.roomsLeave.rawValue)
        let adjourn = await client.isOperationAvailable(FedOperation.roomsAdjourn.rawValue)
        let repair = await client.isOperationAvailable(FedOperation.roomsRepair.rawValue)
        // The reply belongs to the room and computer that made the lookup.
        guard isCurrent(scope), !Task.isCancelled else { return }
        postGrant = post ? .permitted : .notPermitted
        signalGrant = signal ? .permitted : .notPermitted
        canInvite = invite
        canRemove = remove
        canLeave = leave
        canAdjourn = adjourn
        canRepair = repair
    }

    // MARK: List

    /// A deliberate refresh must read changes made before this call, not reuse
    /// an older poll reply that happens to still be in flight.
    func refreshRooms() async {
        await listRefresh.fresh { [weak self] in await self?.readRooms(fresh: true) }
    }

    /// To name the room mentioned by a card in chat, read only that computer's list.
    /// The Rooms page and the chat share any read already underway.
    func requestWakeRoomListIfNeeded(computerID: String?) {
        guard computerID != nil || clients.count == 1,
              let computer = clients.firstIndex(where: { $0.computerID == computerID }),
              listReads.states[computer] != .answered,
              !listReads.isInFlight(computer) else { return }
        ManagementReadPriority.withBackground { startListReads(fresh: false, computers: [computer]) }
    }

    private func pollRefreshRooms(initialReadID: UUID?) async {
        await listRefresh.join(initialReadID: initialReadID) { [weak self] in await self?.readRooms() }
    }

    /// Every answer updates the merged list immediately. Pending computers
    /// retain their previous rows and do not gate the poll's bounded wait.
    ///
    /// After the watch reports a change, keep polling until a list read
    /// started after that report succeeds. A deliberate refresh reads every computer.
    private func readRooms(fresh: Bool = false) async {
        startListReads(fresh: fresh, computers: fresh ? Array(clients.indices) : clients.indices.filter {
            !listWatches.isOpen($0) || (listWatches.coverage.needsRead($0) && !listNoticeReads.isWaiting($0))
        })
        await listReads.wait(untilStuck: !fresh)
    }

    private func startListReads(fresh: Bool, computers: [Int]) {
        let readClients = self.clients
        let coverage = listWatches.coverage
        listReads.start(fresh: fresh, computers: computers, read: { index in
            try await readClients[index].roomsListResult()
        }, receive: { [weak self] index, reply in
            guard let self else { return }
            switch reply {
            case let .success(result):
                self.lastLists[index] = result.rooms
                self.listHubs[index] = result.hub
                self.sharedActivity.readCreates[index] = result.pending
                self.lifecycle.reconcileCreates(computer: self.computerKeys[index], rooms: result.rooms, creates: result.pending)
                self.listWatches.coverage.answered(index, through: coverage.pendingHint(index))
                // The computer answered, so a list watch that found no usable
                // session may open now.
                self.listWatches.computerAnswered(index)
            case let .failure(error):
                if self.listReads.failures.count == readClients.count {
                    if let message = self.unconfirmedList.map({ $0.title + "." })
                        ?? Self.readFailureText(error, computer: self.lifecycleComputerName(index)) {
                        self.status = .failed(message)
                    }
                    return
                }
            }
            self.publishRooms(read: [index])
        })
    }

    private func publishRooms(read: [Int] = []) {
        joinRooms(read: read)
        listRead = true
        if case .failed = status { status = .live }
        if status == .idle { status = .live }
        if let cache {
            let keys = computerKeys
            cache.saveList(RoomCacheStore.StoredList(rows: rooms.map { .init(row: $0, computer: keys[roomComputers[$0.id] ?? 0]) }))
        }
    }

    /// What the rooms list says about computers whose rooms couldn't be
    /// refreshed while others still answer: a title naming them, worded as
    /// the home screen words a computer it can't reach, and a line saying
    /// their rooms stay as last read.
    struct UnreachableNote: Equatable {
        let title: String
        let detail: String
        var symbol = "wifi.exclamationmark"
    }

    /// What the list says when no computer serves its rooms because none has
    /// confirmed this app. Nil while a computer answers with its rooms, or
    /// can't be read for another reason.
    var unconfirmedList: UnreachableNote? {
        guard listReads.failures.count == clients.count,
              clients.indices.allSatisfy({ index in
                  listReads.failures[index].map { clients[index].hasNotConfirmedApp(after: $0) } ?? false
              }) else { return nil }
        let names = clients.indices.map(shownName)
        return UnreachableNote(title: UnconfirmedAppWords.title(names),
                               detail: String(localized: .Rooms.roomsComeLater(count: names.count)),
                               symbol: "exclamationmark.triangle")
    }

    /// One note for each computer that hasn't confirmed this app, while
    /// another computer's rooms can be read.
    var unconfirmedNotes: [UnreachableNote] {
        guard unreachableComputers.count < clients.count else { return [] }
        return unconfirmedComputers.sorted().map {
            UnreachableNote(title: UnconfirmedAppWords.title(shownName($0)),
                            detail: String(localized: .Rooms.roomsLastSeen),
                            symbol: "exclamationmark.triangle")
        }
    }

    private func shownName(_ index: Int) -> String? {
        guard computerNames.indices.contains(index) else { return nil }
        let name = computerNames[index].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// The note shown above the list while some computers' rooms can't be
    /// refreshed. Nil when every computer answered, and when none did, since
    /// the list's failure says that instead.
    var unreachableNote: UnreachableNote? {
        guard unreachableComputers.count < clients.count else { return nil }
        return Self.unreachableNote(names: unreachableComputers.subtracting(unconfirmedComputers).sorted().map {
            $0 < computerNames.count ? computerNames[$0] : ""
        })
    }

    /// The note for computers with `names`; a computer without a name is
    /// "the computer".
    static func unreachableNote(names: [String]) -> UnreachableNote? {
        guard !names.isEmpty else { return nil }
        let named = names.map { name -> String? in
            let shown = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return shown.isEmpty ? nil : shown
        }
        let computers = named.count == 1 ? named[0]
            : named.map { $0 ?? String(localized: .Rooms.theComputer) }.formatted(.list(type: .or).locale(SentenceValues().numbers))
        return UnreachableNote(
            title: String(localized: .Rooms.cantReach(computer: computers)),
            detail: named.count == 1
                ? String(localized: .Rooms.roomsLastSeen)
                : String(localized: .Rooms.roomsLastSeenSeveral))
    }

    // MARK: Watches

    /// Keeps each computer's Rooms list watch (`rooms.watch_for_user`) open
    /// while the calling task (the Rooms page's, while it shows and the app is
    /// in the foreground) runs, and cancels them when it ends.
    ///
    /// A notice is a hint, never data: it starts one fresh read of that
    /// computer's list, which supersedes any read still in flight. Those reads
    /// are paced to the list's regular ten-second poll (`NoticeReadPacer`). The
    /// watch opens without a cursor, so its first notice is a `resync` that
    /// asks for that read.
    func runWatches() async {
        let computers = clients
        await listWatches.run(Array(computers.indices)) { index, openChanged in
            makeListWatchLoop(index, client: computers[index], openChanged: openChanged)
        }
        listNoticeReads.cancel()
    }

    private func makeListWatchLoop(
        _ index: Int, client: any ManagementClient, openChanged: @escaping WatchLoop.OpenChanged
    ) -> WatchLoop {
        WatchLoop(client: client, request: {
            (FedOperation.roomsWatchForUser.rawValue, [:])
        }, apply: { [weak self] body in
            let notice = try JSONDecoder().decode(CoreListWatchNotice.self, from: body)
            guard notice.isKnown else {
                throw ManagementCallError(message: "rooms list watch sent a \(notice.kind) notice")
            }
            guard let self else { return }
            listWatches.coverage.noticed(index)
            listNoticeReads.noticed(index) { [weak self] in
                guard let self, listWatches.coverage.pendingHint(index) != nil else { return }
                startListReads(fresh: true, computers: [index])
            }
        }, openChanged: openChanged)
    }

    /// Keeps the open room current while the calling task (its screen's,
    /// while it shows and the app is in the foreground) runs.
    ///
    /// Once the room has been read, its posts watch (`rooms.posts_watch`)
    /// opens on the room's computer, from the newest post held. Each notice
    /// starts one read of the posts after the newest held: a notice is a hint,
    /// never data. While the watch isn't open, the room is read every
    /// `interval` instead. While a screen follows the room, `pollTick` doesn't
    /// read it, so it is never read twice. Following ends once another room
    /// opens or the room closes.
    func followRoom(_ roomId: String, interval: Duration = .milliseconds(2_500)) async {
        roomFollowers[roomId, default: 0] += 1
        defer {
            let count = roomFollowers[roomId, default: 1] - 1
            roomFollowers[roomId] = count > 0 ? count : nil
        }
        let loop = makePostsWatchLoop(roomId)
        let sleep = sleep
        await withDiscardingTaskGroup { group in
            var watching = false
            while !Task.isCancelled, activeRoomId == roomId {
                // The watch asks for the posts after the newest one the phone
                // holds, so it opens only once the room has been read. Before
                // that, the newest held post can come from a stored copy far
                // behind the room, and the watch would send everything since.
                if !watching, readSinceOpening {
                    watching = true
                    postsLoop = (roomId, loop)
                    group.addTask { await loop.run() }
                }
                await sleep(interval)
                guard !Task.isCancelled, activeRoomId == roomId else { break }
                if !postsReadRunning,
                    openPostsWatches[roomId, default: 0] == 0 || postsCoverage.needsRead(roomId) || needsSharedRoomRead {
                    await ManagementReadPriority.withBackground { await refreshOpenRoom() }
                }
            }
            group.cancelAll()
        }
        if postsLoop?.loop === loop { postsLoop = nil }
    }

    private func makePostsWatchLoop(_ roomId: String) -> WatchLoop {
        WatchLoop(client: client(for: roomId), request: { [weak self] in
            (FedOperation.roomsPostsWatch.rawValue,
             ["roomId": roomId, "sinceSeq": self?.postsResumePoint(for: roomId) ?? 0])
        }, apply: { [weak self] body in
            let notice = try JSONDecoder().decode(CoreListWatchNotice.self, from: body)
            guard notice.isKnown else {
                throw ManagementCallError(message: "room posts watch sent a \(notice.kind) notice")
            }
            self?.postsChanged(in: roomId)
        }, openChanged: { [weak self] open in
            guard let self else { return }
            let count = openPostsWatches[roomId, default: 0] + (open ? 1 : -1)
            openPostsWatches[roomId] = count > 0 ? count : nil
        })
    }

    /// Where the posts watch of `roomId` resumes: after the newest post held
    /// while it is the open room. A watch that reopens just as its room closes
    /// resumes after the room's head as the list last gave it, so it never
    /// asks for posts the room already showed.
    private func postsResumePoint(for roomId: String) -> UInt64 {
        if activeRoomId == roomId { return lastSeq }
        return rooms.first { $0.room.roomId == roomId }?.headSeq ?? lastSeq
    }

    /// A posts notice: one read of the posts after the newest held. A notice
    /// that arrives during that read is owed one more read after it, so the
    /// last read always starts after the last change a notice reported.
    private func postsChanged(in roomId: String) {
        guard activeRoomId == roomId else { return }
        postsCoverage.noticed(roomId)
        guard !postsReadRunning else {
            postsReadOwed = true
            return
        }
        postsReadRunning = true
        Task { [weak self] in
            repeat {
                self?.postsReadOwed = false
                await self?.refreshOpenRoom()
            } while self?.postsReadOwed == true
            self?.postsReadRunning = false
        }
    }

    // MARK: Open room

    /// Opens a room and reads what is new in it. Called when the room's
    /// screen appears.
    func openRoom(_ roomId: String) async {
        prepareRoom(roomId)
        guard let scope = openRoomScope else { return }
        await refreshActionAvailability()
        guard isCurrent(scope), !Task.isCancelled else { return }
        await readRoom(initial: true)
    }

    /// Makes `roomId` the open room without reading it from the paired
    /// computer, and shows the posts the phone stored for it, so the room's
    /// screen can draw them in its first frame. Nothing changes if the room
    /// is open already.
    func prepareRoom(_ roomId: String) {
        guard activeRoomId != roomId else { return }
        if let activeRoomId { postsCoverage.forget(activeRoomId) }
        openGeneration = UUID()
        createWaitGeneration = nil
        activeRoomId = roomId
        openRoomHub = nil
        snapshot = nil
        events = []
        lastSeq = 0
        lastAckedSeq = 0
        markReadSentSeq = 0
        // Opening a room is a deliberate act, so it earns one fresh attempt
        // even at a room refused earlier: the grant may have been added, or
        // the session rebuilt, since. What must not happen is the LOOP
        // re-asking on its own.
        refusedRoomId = nil
        // What the computer said about the last room isn't about this one,
        // and the catalog answer may be another computer's.
        roomTakesPosts = nil
        roomTakesAcks = nil
        postGrant = .unknown
        signalGrant = .unknown
        canInvite = false
        canRemove = false
        canLeave = false
        canAdjourn = false
        canRepair = false
        repairNotice = nil
        memberNews = nil
        rebuildingRoom = false
        waitingForCreate = false
        reachedStart = true
        isLoadingEarlier = false
        transcriptState = .notRead
        readSinceOpening = false
        storedMark = nil
        restoreRoom(roomId)
        restoreDraft(in: roomId)
    }

    /// Shows the posts stored for a room. They are left out when the room is
    /// listed by another computer now, or the computer they came from is no
    /// longer paired: the room's posts would then be numbered in another
    /// computer's log, so the next read couldn't continue from them.
    private func restoreRoom(_ roomId: String) {
        guard let stored = cache?.loadRoom(roomId),
              let computer = computerKeys.firstIndex(of: stored.computer)
        else { return }
        if let listed = roomComputers[roomId], listed != computer { return }
        roomComputers[roomId] = computer
        snapshot = stored.snapshot
        events = stored.events
        tellOutbox(of: [], stored.events, in: .init(computer: computerKeys[computer], room: roomId))
        lastSeq = stored.lastSeq
        reachedStart = stored.reachedStart
        roomTakesPosts = stored.canPost
        roomTakesAcks = stored.canAck
        transcriptState = .read
    }

    /// Incremental read of the open room from `lastSeq`; safe to call on every poll
    /// tick. A read failure keeps the existing transcript and reports the status.
    func refreshOpenRoom() async {
        guard activeRoomId != nil else { return }
        await readRoom(initial: false)
    }

    /// Releases a detail that no longer displays this transcript. The matching-id
    /// guard preserves a newly opened room when SwiftUI starts it before the
    /// departing detail disappears.
    func closeRoom(_ roomId: String) {
        guard activeRoomId == roomId else { return }
        postsCoverage.forget(roomId)
        activeRoomId = nil
    }

    /// What a read of the open room asks for: the events after `since`, at
    /// most `limit` of them, and whether they replace the posts held rather
    /// than add to them.
    struct ReadPlan: Equatable {
        var since: UInt64
        var limit: Int
        var replaces: Bool
    }

    /// The read that opens a room, or that a poll makes, given the newest
    /// event the phone holds of the room (0 for none) and the room's head as
    /// the rooms list last gave it.
    ///
    /// A poll, or a room opened on posts the phone already holds, continues
    /// from the newest of them. A room opens on its newest page of events:
    /// the list gives each room's head, the sequence number of its newest
    /// event, and a read returns the events numbered after `since`, so
    /// reading from one page below the head returns exactly the newest page.
    /// The newest page also replaces held posts that are more than a page
    /// behind the head, rather than reading every event in between, and held
    /// posts numbered beyond the head, which can't come from the log that
    /// serves the room now. A room the list doesn't have is read one page at
    /// a time, and `readRoom` replaces that page with the newest one when the
    /// reply shows more beyond it.
    static func readPlan(initial: Bool, heldSeq: UInt64, listedHead: UInt64?) -> ReadPlan {
        if !initial { return ReadPlan(since: heldSeq, limit: 500, replaces: false) }
        guard let listedHead else {
            return ReadPlan(since: heldSeq, limit: Int(pageSize), replaces: heldSeq == 0)
        }
        if heldSeq > 0, listedHead >= heldSeq, listedHead - heldSeq <= pageSize {
            return ReadPlan(since: heldSeq, limit: 500, replaces: false)
        }
        return newestPage(head: listedHead)
    }

    /// The read of a room's newest page of events, which replaces any posts
    /// the phone holds of the room.
    private static func newestPage(head: UInt64) -> ReadPlan {
        ReadPlan(since: head > pageSize ? head - pageSize : 0, limit: 500, replaces: true)
    }

    private func readRoom(initial: Bool) async {
        guard let scope = openRoomScope else { return }
        let roomId = scope.roomId
        // A permanent refusal is an answer, not an outage: asking again cannot
        // change it, and the banner already carries the reason. Without this the
        // loop re-asks every tick for as long as the screen is open.
        guard refusedRoomId != roomId, createWaitGeneration != scope.generation else { return }
        let hint = postsCoverage.pendingHint(roomId)
        let listedHead = initial ? rooms.first(where: { $0.room.roomId == roomId })?.headSeq : nil
        var plan = Self.readPlan(initial: initial, heldSeq: lastSeq, listedHead: listedHead)
        let client = clients[scope.computer]
        do {
            var result = try await readWithCreateWait(client: client, scope: scope, plan: plan)
            // The user may have switched rooms while the read was in flight; drop a
            // stale reply rather than painting it over the now-active room.
            guard isCurrent(scope), !Task.isCancelled else { return }
            // Without the list's head, the head in the reply tells whether
            // the page read reached the newest event. When it didn't, or the
            // room's log ends before the posts held, the newest page replaces
            // them.
            if initial, listedHead == nil, let head = result.snapshot?.headSeq {
                let served = result.servedSeq ?? result.events.map(\.seq).max() ?? plan.since
                if head > served || head < plan.since {
                    plan = Self.newestPage(head: head)
                    result = try await readWithCreateWait(client: client, scope: scope, plan: plan)
                    guard isCurrent(scope), !Task.isCancelled else { return }
                }
            }
            if plan.replaces {
                events = []
                lastSeq = 0
                lastAckedSeq = 0
                markReadSentSeq = 0
                reachedStart = plan.since == 0
            }
            if let snapshot = result.snapshot { self.snapshot = snapshot }
            if rebuildingRoom, let snapshot = result.snapshot, snapshot.room.hubFault == nil {
                rebuildingRoom = false
                repairNotice = nil
            }
            roomTakesPosts = result.canPost
            roomTakesAcks = result.canAck
            openRoomHub = result.hub
            merge(result.events)
            reconcileSharedWrites(result.pending, scope: scope)
            tellOutbox(of: result.pending, result.events, in: .init(computer: computerKeys[scope.computer], room: scope.roomId))
            settleRemovals(in: scope)
            // Only a read moves the cursor, because only a read returns everything
            // up to the point it served. A reply without that point falls back to
            // the newest beat it did return, which it returned as part of reading.
            if let served = result.servedSeq ?? result.events.map(\.seq).max() {
                lastSeq = max(lastSeq, served)
            }
            transcriptState = .read
            readSinceOpening = true
            postsCoverage.answered(roomId, through: hint)
            status = .live
            // The room's computer answered, so a posts watch that found no
            // usable session may open now.
            if postsLoop?.roomId == roomId { postsLoop?.loop.retryAfterReconnect() }
            maybeAck(scope)
            storeOpenRoom()
        } catch {
            // The user may have switched rooms while this read was in flight;
            // neither the banner nor the refusal belongs to the new room.
            guard isCurrent(scope), !Task.isCancelled else { return }
            if error is RoomCreateWaitExpired {
                status = .failed(SharedRoomWording.creatingTimeout)
                transcriptState = .failed
                refusedRoomId = roomId
                return
            }
            // A rebuilding copy can disappear briefly while its history is replayed.
            if rebuildingRoom, error.managementCode == "not_found" { return }
            if error.managementCode == "not_found" {
                refusedRoomId = roomId
                transcriptState = .failed
                status = .failed(SharedRoomWording.reason("not_found", for: .other, computer: computerName(scope.computer)))
                return
            }
            if ManagementCallError.isPermanentRefusal(error) { refusedRoomId = roomId }
            transcriptState = .failed
            if let message = Self.readFailureText(error, computer: lifecycleComputerName(scope.computer)) {
                status = .failed(message)
            }
        }
    }

    private struct RoomCreateWaitExpired: Error {}

    private func readWithCreateWait(client: any ManagementClient, scope: OpenRoom, plan: ReadPlan) async throws -> RoomsReadResult {
        let deadline = ContinuousClock.now + .seconds(30)
        var delay = Duration.milliseconds(500)
        var waited = Duration.zero
        var ownsWait = false
        defer {
            if ownsWait, createWaitGeneration == scope.generation {
                createWaitGeneration = nil
                if isCurrent(scope) { waitingForCreate = false }
            }
        }
        while true {
            guard isCurrent(scope), !Task.isCancelled else { throw CancellationError() }
            if ownsWait, waited >= .seconds(30) || ContinuousClock.now >= deadline { throw RoomCreateWaitExpired() }
            do {
                return try await client.roomsRead(roomId: scope.roomId, sinceSeq: plan.since, limit: plan.limit)
            } catch where error.managementCode == "room_create_pending"
                || (error.managementCode == "not_found" && isCreatingOnList(scope)) {
                guard isCurrent(scope), !Task.isCancelled else { throw CancellationError() }
                guard waited < .seconds(30), ContinuousClock.now < deadline else { throw RoomCreateWaitExpired() }
                guard ownsWait || createWaitGeneration == nil else { throw CancellationError() }
                ownsWait = true
                createWaitGeneration = scope.generation
                waitingForCreate = true
                let pause = min(delay, .seconds(30) - waited, deadline - ContinuousClock.now)
                if pause <= .zero { throw RoomCreateWaitExpired() }
                await sleep(pause)
                waited += pause
                delay = min(delay * 2, .seconds(3))
            }
        }
    }

    private func isCreatingOnList(_ scope: OpenRoom) -> Bool {
        // A list entry distinguishes a create that hasn't reached the room log
        // from a missing room, even when older computers answer both alike.
        sharedActivity.readCreates[scope.computer]?.contains {
            $0.roomId == scope.roomId && $0.state == .sending
        } == true
    }

    /// Stores the open room's newest page of posts, unless nothing changed
    /// since it was last stored. Only one page is kept: the room opens on it
    /// and reads anything earlier from the computer when asked.
    private func storeOpenRoom() {
        guard let cache, let roomId = activeRoomId else { return }
        let mark = StoredMark(
            roomId: roomId, lastSeq: lastSeq, count: events.count,
            canPost: roomTakesPosts, canAck: roomTakesAcks, hubFault: hubFault)
        guard mark != storedMark else { return }
        storedMark = mark
        let kept = Array(events.suffix(Int(Self.pageSize)))
        cache.saveRoom(RoomCacheStore.StoredRoom(
            roomId: roomId, computer: computerKeys[computer(for: roomId)],
            snapshot: snapshot, events: kept, lastSeq: lastSeq,
            reachedStart: reachedStart && kept.count == events.count,
            canPost: roomTakesPosts, canAck: roomTakesAcks))
    }

    /// Reads the page of events before the oldest the phone holds, for the
    /// "Show earlier posts" button at the top of a room.
    func loadEarlier() async {
        guard let scope = openRoomScope, !reachedStart, !isLoadingEarlier,
              let first = events.first?.seq
        else { return }
        guard first > 1 else {
            reachedStart = true
            return
        }
        isLoadingEarlier = true
        defer { if isCurrent(scope) { isLoadingEarlier = false } }
        let since = first > Self.pageSize + 1 ? first - 1 - Self.pageSize : 0
        do {
            let result = try await clients[scope.computer].roomsRead(
                roomId: scope.roomId, sinceSeq: since, limit: Int(first - 1 - since))
            guard isCurrent(scope), !Task.isCancelled else { return }
            merge(result.events.filter { $0.seq < first })
            tellOutbox(of: result.pending, result.events, in: .init(computer: computerKeys[scope.computer], room: scope.roomId))
            if since == 0 { reachedStart = true }
        } catch {
            guard isCurrent(scope), !Task.isCancelled else { return }
            if let message = Self.readFailureText(error, computer: lifecycleComputerName(scope.computer)) {
                status = .failed(message)
            }
        }
    }

    // MARK: Mutations

    var roomComputerChoices: [String] {
        clients.indices.map { computerNames.indices.contains($0) ? computerNames[$0] : String(localized: .Rooms.computerNumber(number: $0 + 1)) }
    }

    func pendingCreation(computer: Int) -> NewRoomDraft? {
        lifecycle.pendingAction(computer: computerKeys[computer])?.draft
    }

    func hasPendingCreation(_ draft: NewRoomDraft, computer: Int) -> Bool {
        lifecycle.pendingActions(computer: computerKeys[computer]).contains { $0.draft == draft }
    }

    /// Whether this draft's create was refused because the computer's hub
    /// link isn't ready yet, and the delay it named hasn't passed.
    func isCreateWaiting(_ draft: NewRoomDraft, computer: Int) -> Bool {
        lifecycle.pendingActions(computer: computerKeys[computer]).contains { $0.draft == draft && lifecycle.isWaiting($0) }
    }

    /// Whether the computer's last answer to this draft's create was that its
    /// hub link isn't ready, so the room is known not to exist yet.
    func isCreateHubNotReady(_ draft: NewRoomDraft, computer: Int) -> Bool {
        lifecycle.pendingActions(computer: computerKeys[computer]).contains { $0.draft == draft && $0.isHubNotReady }
    }

    var creationCandidates: [InviteCandidate] {
        var seen = Set<String>()
        return creatures.entries.values.filter { seen.insert($0.agentID).inserted }.map { entry in
            InviteCandidate(agentID: entry.agentID, name: entry.name,
                author: RoomAuthor(name: entry.name, creature: entry.creature, tint: entry.tint, isSelf: false))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func createRoom(_ draft: NewRoomDraft, computer: Int) async throws -> String {
        guard clients.indices.contains(computer), draft.titleRefusal == nil else { throw RoomLifecycleUnresolved() }
        let reply = try await lifecycle.perform(.init(kind: .create, draft: draft),
            computer: computerKeys[computer], client: clients[computer])
        guard case let .mutation(result) = reply else { throw RoomLifecycleUnresolved() }
        let roomId = result.receipt.roomId
        roomComputers[roomId] = computer
        startListReads(fresh: true, computers: [computer])
        return roomId
    }

    var offersAdjourn: Bool {
        canAdjourn && snapshot?.room.mode == "channel" && snapshot?.room.state == "active"
    }

    var pendingRoomAction: RoomLifecycleActions.Action? {
        pendingRoomActions.first
    }

    var pendingRoomActions: [RoomLifecycleActions.Action] {
        guard let scope = openRoomScope else { return [] }
        return lifecycle.pendingActions(computer: computerKeys[scope.computer], roomId: scope.roomId)
    }

    var unansweredInvite: InviteCandidate? {
        unansweredInvites.first
    }

    var unansweredInvites: [InviteCandidate] {
        pendingRoomActions.compactMap { action in
            guard action.kind == .invite, let agentID = action.agentID else { return nil }
            let name = action.agent ?? creatures.entry(agentID: agentID)?.name ?? String(localized: .Rooms.thisFonso)
            return InviteCandidate(agentID: agentID, name: name,
                author: RoomAuthor(name: name, creature: nil, tint: RoomStyle.tint(for: name), isSelf: false))
        }
    }

    func finishRoom(_ kind: RoomLifecycleActions.Action.Kind) async throws -> String {
        guard let roomId = activeRoomId, kind == .leave || kind == .adjourn else { throw RoomLifecycleUnresolved() }
        let computer = computer(for: roomId)
        let notice: String
        do {
            let reply = try await lifecycle.perform(.init(kind: kind, roomId: roomId),
                computer: computerKeys[computer], client: clients[computer])
            guard case let .mutation(result) = reply else { throw RoomLifecycleUnresolved() }
            let receipt = result.receipt
            // The hub answers a Leave from someone who is already out of the room
            // with a rejected receipt whose reason is unknown_member. For the
            // Leave this phone sent (perform stamps the sendId it used), that
            // answer means the same as a committed leave.
            let alreadyLeft = kind == .leave && receipt.state == .rejected
                && receipt.reason == "unknown_member" && result.requestSendId != nil
            if kind == .leave {
                let origin = SharedRoomOrigin(computer: computer, roomId: roomId)
                if receipt.state == .committed || alreadyLeft
                    || (sharedOrigin == origin && committedEventIds.contains(receipt.eventId)) {
                    leftRooms.insert(roomId)
                }
                recordReceipt(receipt, kind: "leave", sendId: result.requestSendId, origin: origin)
            }
            if alreadyLeft {
                notice = noLongerInRoomNotice(computer: computer)
            } else if receipt.state == .rejected {
                throw RoomWriteRejected(reason: receipt.reason)
            } else {
                notice = kind == .leave ? String(localized: .Rooms.memberYouLeft) : String(localized: .Rooms.memberHasEnded)
            }
        } catch where kind == .leave && error.managementCode == "unknown_member" {
            leftRooms.insert(roomId)
            notice = noLongerInRoomNotice(computer: computer)
        }
        startListReads(fresh: true, computers: [computer])
        if activeRoomId == roomId { postsChanged(in: roomId) }
        return notice
    }

    private func noLongerInRoomNotice(computer: Int) -> String {
        SharedRoomWording.reason("unknown_member", for: .leave(meeting: snapshot?.room.mode == "meeting"),
            computer: computerName(computer))
    }

    func isFinishingRoom(_ kind: RoomLifecycleActions.Action.Kind) -> Bool {
        guard let scope = openRoomScope else { return false }
        return lifecycle.isRunning(.init(kind: kind, roomId: scope.roomId), computer: computerKeys[scope.computer])
    }

    func adjournRefusal(_ error: RoomWriteRejected) -> String {
        RoomLifecycleWording.refusal(error.reason, computer: lifecycleComputerName(openRoomScope?.computer))
            + "\n" + SharedRoomWording.reason(error.reason,
            for: .other, computer: computerName(openRoomScope?.computer ?? 0))
    }

    /// Hands the draft to the outbox. The room draws the post at once, and the
    /// words are in the field again when they couldn't be stored.
    func post(onAccepted: () -> Void = {}) async {
        guard let roomId = activeRoomId, let draft = drafts[roomId], !isSending else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Enforced HERE rather than only by the disabled button: a view modifier
        // expresses the rule but does not enforce it, and no unit test can
        // evaluate a view body. Nothing is sent, so the composer keeps the text.
        if let refusal = postAvailability.postRefusal {
            status = .failed(refusal)
            return
        }
        let urgent = draft.urgent && offersUrgency && addressing(of: text) != .nobody
        let computer = computer(for: roomId), key = savedDraftKey(roomId)
        let letter = SendingRules.Letter(
            id: OutboxDriver.newID(), to: .room(room: .init(computer: computerKeys[computer], room: roomId), urgent: urgent, answers: nil),
            text: text, files: [], written: Int64(Date().timeIntervalSince1970 * 1000))
        if let key { savedDrafts?.holdSending(text, id: letter.id, for: key) }
        drafts[roomId] = nil
        saveDraft(in: roomId)
        status = .live
        onAccepted()
        guard case .done = await outbox.send(letter, from: .init()) else {
            savedDrafts?.finishSending(letter.id)
            putBack(text, urgent: draft.urgent, in: roomId)
            status = .failed(Self.postSaveFailure)
            return
        }
        // Until the room shows it, the room is read from the computer that has it.
        sharedActivity.pinnedComputers[roomId] = computer
    }

    /// The words of a post are in its room's field again, before any that are there already.
    private func putBack(_ words: String, urgent: Bool = false, in roomId: String) {
        let now = drafts[roomId]
        drafts[roomId] = RoomDraft(text: [words, now?.text ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n"),
                                   urgent: urgent || now?.urgent == true)
        saveDraft(in: roomId)
    }

    private func readOutboxPosts() {
        var posts: [String: [SendingRules.Message]] = [:]
        for message in outbox.messages() {
            guard case let .room(room, _, _) = message.to else { continue }
            posts[room.room, default: []].append(message)
        }
        if posts != outboxPosts { outboxPosts = posts }
    }

    /// What a computer has shown of a room says which posts have arrived. A
    /// shared room has the same posts on each of its computers.
    private func tellOutbox(of writes: [PendingRoomWrite], _ shown: [RoomEvent], in room: SendingRules.Room) {
        guard outboxPosts[room.room]?.isEmpty == false else { return }
        let pending = writes.map { write in
            ["kind": write.isPost ? "post" : write.kind ?? "", "state": write.state.rawValue, "eventId": write.eventId, "sendId": write.sendId,
             "reason": write.reason, "waiting": write.waiting?.rawValue].compactMapValues { $0 }
        }
        let answer = (try? JSONEncoder().encode(["pending": pending])).map { String(decoding: $0, as: UTF8.self) }
        outbox.tell(.roomShows(room: room, events: shown.compactMap(\.eventId),
                               posts: shown.filter { $0.beat == .post }.compactMap { $0.body?.sendId },
                               oldest: events.compactMap(\.createdAt).min().map { Int64($0) }, answer: answer))
    }

    private static let postSaveFailure = String(localized: .Rooms.roomPostNotSaved)

    /// The sentence for a failed signal. A refusal because this device
    /// isn't a member of the room is said plainly. Other refusals use the app's
    /// wording too: the computer's own error text can name internal identities and IDs.
    private static func mutationFailureText(_ error: Error, notMemberText: String, computer: String?) -> String? {
        if error.storeBusyRetryDelay != nil || error.isCancellation { return nil }
        if error.managementCode == RoomActionAvailability.notMemberCode { return notMemberText }
        return RoomLifecycleWording.failure(error, computer: computer)
    }

    private static func readFailureText(_ error: Error, computer: String?) -> String? {
        if error.storeBusyRetryDelay != nil || error.isCancellation { return nil }
        return RoomLifecycleWording.refusal(error.managementCode, computer: computer)
    }

    /// Sends a participation signal (e.g. ACK_AGREE). Failure degrades like a failed
    /// post: the transcript stays rendered and the status carries the error.
    func signal(_ kind: String, seq: UInt64? = nil) async {
        guard let roomId = activeRoomId, !isSending else { return }
        if let refusal = signalAvailability.signalRefusal {
            status = .failed(refusal)
            return
        }
        isSending = true
        defer { isSending = false }
        let request = ["signal", roomId, kind, seq.map(String.init) ?? ""].joined(separator: "\u{1}")
        let computer = lifecycleComputerName(computer(for: roomId))
        do {
            let result = try await client(for: roomId).roomsSignal(
                roomId: roomId, kind: kind, seq: seq, sendId: sendId(for: request))
            settleSend(request, error: nil)
            if result.receipt.state == .rejected { throw RoomWriteRejected(reason: result.receipt.reason) }
            if activeRoomId == roomId { postsChanged(in: roomId) }
            status = .live
        } catch {
            settleSend(request, error: error)
            if let message = Self.mutationFailureText(
                error, notMemberText: RoomActionAvailability.signalNotMemberText, computer: computer) {
                status = .failed(message)
            }
        }
    }

    /// Whether the agree signal is offered: the room is live enough for agreement to
    /// mean something (active or convened). Adjourned/cancelled rooms hide it.
    var showsAgreeSignal: Bool {
        guard let state = snapshot?.room.state else { return false }
        return state == "active" || state == "convened"
    }

    /// Merges incoming room events by sequence, dropping duplicates and keeping the
    /// transcript ordered oldest→newest.
    ///
    /// Display only: the read cursor is the caller's decision, because beats
    /// arrive here from replies that do and do not cover everything before them.
    private func merge(_ incoming: [RoomEvent]) {
        guard !incoming.isEmpty else { return }
        var known = Set(events.map(\.seq))
        for event in incoming where known.insert(event.seq).inserted {
            events.append(event)
        }
        events.sort { $0.seq < $1.seq }
    }

    /// Advances the server read cursor to the tail we've rendered, keeping unread
    /// counts honest while the room is open.
    ///
    /// Skipped entirely when the daemon does not offer the operation to this
    /// device. A device that only observes rooms is not a member of them, so it
    /// may hold no read cursor to advance — and calling anyway produced a
    /// failure on every open that nothing recorded, because the outcome was
    /// discarded. An operation this device cannot perform should not be
    /// attempted rather than attempted and ignored. It is skipped, too, when
    /// the computer said the reader can't mark this room's posts read: a room
    /// of another kind that they aren't a member of.
    ///
    /// The local cursor advances only once the call succeeds. Advancing first
    /// meant a transient failure was never retried: the guard above compares
    /// against a cursor that had already moved past the failure.
    private func maybeAck(_ scope: OpenRoom) {
        guard lastSeq > lastAckedSeq, roomTakesAcks != false else { return }
        let ackSeq = lastSeq
        let client = clients[scope.computer]
        Task { [weak self] in
            guard await client.isOperationAvailable(FedOperation.roomsAck.rawValue),
                  self?.isCurrent(scope) == true else { return }
            do {
                try await client.roomsAck(roomId: scope.roomId, ackSeq: ackSeq)
                guard let self, isCurrent(scope) else { return }
                lastAckedSeq = max(lastAckedSeq, ackSeq)
            } catch {
                // Left unadvanced on purpose: the next poll retries from the
                // same point rather than skipping the range that failed.
            }
        }
    }

    /// Reports the room's newest post as read once it shows on screen.
    ///
    /// The reader's position, not the delivery cursor `rooms.ack` keeps: the
    /// request names the newest post shown (`throughSeq`), and the reply's
    /// unread and mention counts update the list at once. Sent once per newer
    /// sequence: showing the same post again, or an older one, sends nothing.
    /// Nothing is sent while the app is in the background, where an on-screen
    /// post is not being read. A computer that doesn't offer the operation is
    /// skipped quietly, and a failed send is left to the next on-screen event
    /// rather than retried in a loop.
    func didShowNewestPost(roomId: String, seq: UInt64, isForeground: Bool) {
        guard isForeground, seq > 0, activeRoomId == roomId else { return }
        seenInApp?.note(roomID: roomId, through: seq)
        guard seq > markReadSentSeq else { return }
        let previous = markReadSentSeq
        markReadSentSeq = seq
        let client = self.client(for: roomId)
        Task { [weak self] in
            guard await client.isOperationAvailable(FedOperation.roomsMarkRead.rawValue) else { return }
            do {
                let result = try await client.roomsMarkRead(roomId: roomId, throughSeq: seq)
                self?.applyMarkRead(result, fallbackRoomId: roomId)
            } catch {
                // Left to the next on-screen event: it names the same
                // position again, rather than looping here.
                if self?.markReadSentSeq == seq { self?.markReadSentSeq = previous }
            }
        }
    }

    /// Applies a mark-read reply's counts to the list. A room with no row in
    /// the cached lists leaves those lists unchanged until a later room-list
    /// read supplies the row.
    private func applyMarkRead(_ result: RoomsMarkReadResult, fallbackRoomId: String) {
        let target = result.roomId.isEmpty ? fallbackRoomId : result.roomId
        var changed = false
        for index in lastLists.indices {
            guard var rows = lastLists[index] else { continue }
            for row in rows.indices where rows[row].id == target {
                rows[row].unreadCount = result.unreadCount
                rows[row].mentionCount = result.mentionCount
                changed = true
            }
            lastLists[index] = rows
        }
        guard changed else { return }
        publishRooms()
    }

    // MARK: Display helpers

    /// True when the reader wrote the post. The user's agent computer posts
    /// everything the user writes in a room, from this phone or from a
    /// desktop app, as one member, the operator, whose author harness is
    /// `operatorHarness`.
    func isSelf(_ author: EventAuthor?) -> Bool {
        author?.harness == Self.operatorHarness
    }

    /// The author harness of posts the user wrote. A room identifies each
    /// author by a harness, such as "opencode" for an agent, and a session.
    nonisolated static let operatorHarness = "ck-operator"

    /// Quotes name the person rather than the agent who cited them. The room
    /// supplies the stored name; the colour matches the person's own posts.
    var verifiedWordsAuthor: RoomAuthor {
        let name = snapshot?.members?.first { $0.identity.harness == Self.operatorHarness }?.displayName
        let known = name.flatMap { $0.isEmpty ? nil : $0 }
        return RoomAuthor(name: known ?? String(localized: .Rooms.talkYou),
            creature: nil, tint: .neutral, isSelf: true, isCalledYou: known == nil)
    }

    /// A beat's stored label and agent ID outlast the session that wrote it.
    /// Older beats use their stored address to look up a name instead.
    func author(_ author: EventAuthor?, label: String? = nil) -> RoomAuthor {
        guard let author, author.kind == "member" else {
            return RoomAuthor(name: String(localized: .Rooms.roomAuthor), creature: nil, tint: .neutral, isSelf: false)
        }
        if isSelf(author) {
            return RoomAuthor(name: String(localized: .Rooms.talkYou), creature: nil, tint: .neutral, isSelf: true, isCalledYou: true)
        }
        let agent = author.agentId == nil
            ? creatures.entry(harness: author.harness, session: author.sessionId)
            : creatures.entry(agentID: author.agentId)
        let name = label ?? agent?.name
            ?? (author.agentId == nil
                ? memberName(harness: author.harness, session: author.sessionId)
                : memberName(agentId: author.agentId))
            ?? author.harness ?? String(localized: .Rooms.roomAuthorUnnamed)
        return RoomAuthor(
            name: name, creature: agent?.creature,
            tint: agent?.tint ?? RoomStyle.tint(for: author.sessionId ?? name), isSelf: false)
    }

    /// The name of whoever an invitation or a floor grant names.
    func targetName(_ target: RoomTargetIdentity?, label: String?, fallback: String?) -> String? {
        // The reader is "you" even when the beat carries a label for them.
        if target?.harness == Self.operatorHarness { return String(localized: .Rooms.youActedOn) }
        if let label { return label }
        guard let target else { return fallback }
        if let agentId = target.agentId {
            return creatures.entry(agentID: agentId)?.name ?? memberName(agentId: agentId) ?? fallback
        }
        return creatures.entry(harness: target.harness, session: target.sessionId)?.name
            ?? memberName(harness: target.harness, session: target.sessionId)
            ?? fallback
    }

    /// The names a post's author may have put in front of the post: the
    /// fleet's name for them and the room's.
    func names(of author: EventAuthor?) -> [String] {
        guard let author else { return [] }
        return [
            creatures.entry(harness: author.harness, session: author.sessionId)?.name,
            memberName(harness: author.harness, session: author.sessionId),
        ].compactMap { $0 }
    }

    private func memberName(agentId: String?) -> String? {
        guard let agentId,
              let name = snapshot?.members?.first(where: { $0.agentId == agentId })?.displayName,
              !name.isEmpty else { return nil }
        return name
    }

    /// The name the open room gives a member, if it gives one.
    private func memberName(harness: String?, session: String?) -> String? {
        guard let harness, let session,
              let member = snapshot?.members?.first(where: {
                  $0.identity.harness == harness && $0.identity.sessionId == session
              }),
              let name = member.displayName, !name.isEmpty
        else { return nil }
        return name
    }

    /// The members of the open room as authors, the reader left out, for the
    /// row of faces at the top of the room.
    var memberAuthors: [RoomAuthor] {
        (snapshot?.members ?? []).compactMap { member in
            let author = EventAuthor(
                kind: "member", harness: member.identity.harness,
                sessionId: member.identity.sessionId)
            return isSelf(author) ? nil : self.author(author)
        }
    }

    /// The open room's members the reader can mention, each with the name a
    /// mention of them is written with. An agent goes by its registry name,
    /// exactly as the fleet lists it: the prefrontal service resolves a room
    /// mention against the members' registry names, the same names the
    /// desktop app writes. The name the room gives a member is not used for
    /// an agent, because some older memberships keep a stale one (such as
    /// "SUKIYAKI" for SUKI) that would reach no one. A member the fleet
    /// doesn't list, such as a person, goes by the name the room gives them
    /// when it is one word, since a mention ends at the first space. The
    /// reader is left out: a post never needs to wake its own author.
    var mentionableMembers: [MentionTarget] {
        (snapshot?.members ?? []).compactMap { member in
            let author = EventAuthor(
                kind: "member", harness: member.identity.harness,
                sessionId: member.identity.sessionId)
            guard !isSelf(author) else { return nil }
            if let agent = creatures.entry(harness: member.identity.harness, session: member.identity.sessionId) {
                return .agent(agent.name, detail: MentionWording.member, creature: agent.creature, tint: agent.tint)
            }
            guard let name = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  MentionName.isOneWord(name)
            else { return nil }
            return .person(name, detail: MentionWording.member)
        }
    }

    /// Displayed mentions include the reader, unlike the draft's wake list.
    var displayedMentions: MentionDisplaySnapshot {
        let members = (snapshot?.members ?? []).compactMap { member -> MentionTarget? in
            if let agent = creatures.entry(harness: member.identity.harness, session: member.identity.sessionId) {
                return .agent(agent.name, detail: "", creature: agent.creature, tint: agent.tint)
            }
            guard member.identity.harness == Self.operatorHarness,
                  let name = member.displayName, MentionName.isOneWord(name) else { return nil }
            return .person(name, detail: "")
        }
        return .room(members: members, agents: .fleet(directory: creatures))
    }

    /// The names the message bar offers after an "@" followed by `prefix`:
    /// the room's members, then everyone, then the fleet's other agents,
    /// greyed, since a post doesn't wake them (`MentionSuggestions.room`).
    /// Those are written by their registry names too, so a mention of an
    /// agent outside the room still names the right agent.
    func mentionSuggestions(prefix: String) -> [MentionSuggestionItem] {
        let memberAgents = Set((snapshot?.members ?? []).compactMap {
            creatures.entry(harness: $0.identity.harness, session: $0.identity.sessionId)?.agentID
        })
        let outsiders = creatures.entries.values
            .filter { !memberAgents.contains($0.agentID) }
            .map { MentionTarget.agent($0.name, detail: MentionWording.outsider, creature: $0.creature, tint: $0.tint) }
        return MentionSuggestions.room(members: mentionableMembers, outsiders: outsiders, prefix: prefix)
    }

    /// One member of the open room, as its members list shows them.
    struct MemberRow: Identifiable {
        /// The member's harness and session, which a room keys members by.
        let id: String
        let author: RoomAuthor
        /// Whether the member chairs the room.
        let isChair: Bool
        /// Where the member's invitation stands when it isn't accepted:
        /// "Invited" while they haven't answered, "Declined" when they declined.
        let invitation: String?
        /// The agent's registry name, for the question and the sentences about
        /// its removal. Nil for a member that can't be removed from the app: a
        /// chair, or a member whose session the app knows no agent for, which
        /// takes in the reader and anyone else who is a person rather than an
        /// agent.
        let removableName: String?
        /// The agent's registry id, which a removal names it by, so the one
        /// the person confirmed is removed even if its name has changed hands.
        let agentID: String?
        /// "Removing Cedar…" while a removal is on its way, which can still be
        /// rejected. Another one isn't offered meanwhile.
        let removalStatus: String?
    }

    /// The open room's members: chairs first, then everyone else by name, and
    /// the reader last, as "You".
    var memberRows: [MemberRow] {
        let underWay = (openRoomScope.map { removals(in: $0) } ?? []).filter { $0.removalReceipt != nil }
        let rows = (snapshot?.members ?? []).map { member in
            let author = author(EventAuthor(
                kind: "member", harness: member.identity.harness,
                sessionId: member.identity.sessionId))
            let agentID = agentID(of: member)
            let name = removableName(member)
            let removal = name.flatMap { name in
                underWay.first { $0.agentID == nil ? $0.agent == name : $0.agentID == agentID }
            }
            return MemberRow(
                id: member.identity.harness + "\u{1}" + member.identity.sessionId,
                author: author,
                isChair: member.role == "chair",
                invitation: Self.invitationWording(member.rsvp),
                removableName: name,
                agentID: agentID,
                removalStatus: removal.map { _ in String(localized: .Rooms.memberBeingRemoved(name: author.name)) })
        }
        return rows.sorted { lhs, rhs in
            if lhs.author.isSelf != rhs.author.isSelf { return rhs.author.isSelf }
            if lhs.isChair != rhs.isChair { return lhs.isChair }
            return lhs.author.name.localizedCaseInsensitiveCompare(rhs.author.name) == .orderedAscending
        }
    }

    /// The registry id of a member's agent: the room's own record of it, or
    /// else the agent the fleet runs in the member's session.
    private func agentID(of member: RoomMember) -> String? {
        [member.agentId, creatures.entry(harness: member.identity.harness, session: member.identity.sessionId)?.agentID]
            .compactMap { $0 }.first { !$0.isEmpty }
    }

    /// The registry name of the agent a removal would remove, or nil when the
    /// computer would refuse to remove it, or the app can't name it. Only the
    /// fleet's agent sessions have a name here, so the reader and any other
    /// person never do.
    private func removableName(_ member: RoomMember) -> String? {
        guard member.role != "chair" else { return nil }
        return creatures.entry(harness: member.identity.harness, session: member.identity.sessionId)?.name
    }

    /// One agent the members list offers to add to the open room.
    struct InviteCandidate: Identifiable {
        /// The agent's registry id, which the invite names it by.
        let agentID: String
        /// Its registry name, for the question and the sentences about it.
        let name: String
        let author: RoomAuthor
        var id: String { agentID }
    }

    /// Whether the open room still takes members: it is active, or a meeting
    /// that has convened. An adjourned or cancelled room takes none.
    var takesMembers: Bool {
        guard let state = snapshot?.room.state else { return false }
        return state == "active" || state == "convened"
    }

    /// The fleet's agents that aren't in the open room yet, by name. An agent
    /// counts as a member when one of its sessions is one, or when a member
    /// has its name in the room.
    var inviteCandidates: [InviteCandidate] {
        let members = snapshot?.members ?? []
        let memberAgents = Set(members.compactMap { agentID(of: $0) })
        let memberNames = Set(members.compactMap { $0.displayName?.lowercased() })
        let sending = invitingMembers
        var seen = Set<String>()
        return creatures.entries.values
            .filter { !memberAgents.contains($0.agentID) && !memberNames.contains($0.name.lowercased())
                && !Self.isInvited($0.agentID, name: $0.name, among: sending) }
            .filter { seen.insert($0.agentID).inserted }
            .map { entry in
                InviteCandidate(
                    agentID: entry.agentID, name: entry.name,
                    author: RoomAuthor(name: entry.name, creature: entry.creature, tint: entry.tint, isSelf: false))
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// What the invite list says when it offers nobody: either every Fonso is a
    /// member, or the phone knows none.
    var nobodyToInvite: String {
        creatures.entries.isEmpty ? String(localized: .Rooms.newRoomNoFonsos) : String(localized: .Rooms.membersAllIn)
    }

    /// What adding a member came to, in the words the person sees: an added
    /// member's line shows above the members list, a failure on the Add list.
    /// While the invite is on its way, `invitingMembers` says so, and
    /// `memberNews` once the room has the member.
    enum InviteOutcome: Equatable {
        case added(String)
        case onItsWay
        case failed(String)
    }

    /// Adds `candidate` to the open room on the computer that serves it. The
    /// receipt tracks the invite until the room's next read confirms it.
    func invite(_ candidate: InviteCandidate) async -> InviteOutcome? {
        guard let roomId = activeRoomId, !isInviting(candidate.agentID),
              !Self.isInvited(candidate.agentID, name: candidate.name, among: invitingMembers) else { return nil }
        inviting[roomId, default: []].insert(candidate.agentID)
        defer { inviting[roomId]?.remove(candidate.agentID) }
        memberNews = nil
        let isMeeting = snapshot?.room.mode == "meeting"
        let computerName = lifecycleComputerName(computer(for: roomId))
        do {
            let computer = computer(for: roomId)
            lifecycle.forgetInvitesNeedingNewChoice(computer: computerKeys[computer], roomId: roomId) { $0.agent == candidate.name }
            let reply = try await lifecycle.perform(
                .init(kind: .invite, roomId: roomId, agent: candidate.name, agentID: candidate.agentID),
                computer: computerKeys[computer], client: client(for: roomId))
            guard case let .invite(result) = reply else { throw RoomLifecycleUnresolved() }
            let origin = SharedRoomOrigin(computer: computer, roomId: roomId)
            let invitee = PendingRoomWrite.Invitee(agentId: candidate.agentID, displayName: candidate.name)
            recordReceipt(result.receipt, kind: "invite", sendId: result.requestSendId, origin: origin, invitee: invitee)
            if result.receipt.state == .rejected { return nil }
            // A shared room can still reject the invite. A read may have shown
            // its event before this answer came.
            guard result.receipt.state == .committed
                    || (sharedOrigin == origin && committedEventIds.contains(result.receipt.eventId)) else {
                invitesOnTheirWay.append(.init(origin: origin, eventId: result.receipt.eventId,
                                               sendId: result.requestSendId, invitee: invitee))
                return .onItsWay
            }
            return .added(Self.addedText(candidate.name, isMeeting: isMeeting))
        } catch {
            if error.managementCode == "already_exists" { return .added(String(localized: .Rooms.memberIsIn(name: candidate.name))) }
            if error.managementCode != nil && error.storeBusyRetryDelay == nil {
                return .failed(Self.inviteFailureText(error, name: candidate.name, computer: computerName))
            }
            return .failed(RoomLifecycleWording.failure(error, computer: computerName))
        }
    }

    /// The sentence for an invite the computer refused outright. Refusal codes
    /// this screen knows get their own sentence; any other code gets the room
    /// actions' general wording, never the computer's own text.
    static func inviteFailureText(_ error: Error, name: String, computer: String? = nil) -> String {
        switch error.managementCode {
        case "name_unknown", "agent_unknown": return String(localized: .Rooms.inviteNotRegistered(name: name))
        case "forbidden": return String(localized: .Rooms.inviteRefused(name: name))
        case "unknown_member": return String(localized: .Rooms.memberNotAdded(name: name))
        case "remote_invite_unavailable": return String(localized: .Rooms.inviteNotNow(name: name))
        case "remote_invite_requires_shared_room": return String(localized: .Rooms.memberNeedsShared)
        default: return RoomLifecycleWording.failure(error, computer: computer)
        }
    }

    private static func addedText(_ name: String, isMeeting: Bool) -> String {
        isMeeting ? String(localized: .Rooms.memberWasInvited(name: name)) : String(localized: .Rooms.memberWasAdded(name: name))
    }

    /// What removing a member came to, in the words the person sees above
    /// the members list. While the removal is on its way, the member's row
    /// says so, and `memberNews` once the member is gone.
    enum RemoveOutcome: Equatable {
        case removed(String)
        case onItsWay
        case failed(String)
    }

    /// Removes `row`'s agent from the open room on the computer that serves
    /// it. After an accepted receipt, the room reads again rather than assuming
    /// the member has already disappeared from its snapshot.
    ///
    /// `lifecycle` keeps the request until the computer refuses it or the
    /// room's log decides it, so a repeat after a lost reply or a relaunch goes
    /// out under the same `sendId`.
    func remove(_ row: MemberRow) async -> RemoveOutcome? {
        guard let scope = openRoomScope, let name = row.removableName, !isRemoving,
              memberRows.first(where: { $0.id == row.id })?.removalStatus == nil else { return nil }
        isRemoving = true
        defer { isRemoving = false }
        memberNews = nil
        return await send(.removal(roomId: scope.roomId, name: name, agentID: row.agentID), name: name, scope: scope)
    }

    private func send(_ removal: RoomLifecycleActions.Action, name: String?, scope: OpenRoom) async -> RemoveOutcome {
        let roomId = scope.roomId
        do {
            let reply = try await lifecycle.perform(removal, computer: computerKeys[scope.computer], client: clients[scope.computer])
            guard case let .mutation(result) = reply else { throw RoomLifecycleUnresolved() }
            if result.receipt.state == .rejected {
                return .failed(String(localized: .Rooms.memberNotRemoved(name: name)) + "\n" + SharedRoomWording.reason(result.receipt.reason,
                    for: .other, computer: computerName(scope.computer)))
            }
            // Until the room has decided it, read the room on the computer that has the request.
            if result.receipt.state != .committed { sharedActivity.pinnedComputers[roomId] = scope.computer }
            if activeRoomId == roomId { postsChanged(in: roomId) }
            return result.receipt.state == .committed ? .removed(Self.removedText(name)) : .onItsWay
        } catch {
            if error.managementCode == "unknown_member" {
                if activeRoomId == roomId { postsChanged(in: roomId) }
                return .removed(String(localized: .Rooms.memberIsOut(name: name)))
            }
            return .failed(Self.removeFailureText(error, name: name))
        }
    }

    /// The sentence for a removal the computer refused, or that didn't reach it.
    static func removeFailureText(_ error: Error, name: String?) -> String {
        switch error.managementCode {
        case "forbidden": return String(localized: .Rooms.memberRemoveRefused(name: name))
        default: return String(localized: .Rooms.memberNotRemoved(name: name))
        }
    }

    /// How a member's answer to their invitation reads in the members list. An
    /// accepted invitation, or none recorded, needs no word.
    nonisolated static func invitationWording(_ rsvp: String?) -> String? {
        switch rsvp {
        case nil, "accepted": return nil
        case "declined": return String(localized: .Rooms.memberDeclined)
        default: return String(localized: .Rooms.memberInvited)
        }
    }

    /// The line for a run of room events, such as "ALE, SUKI and 6 others
    /// joined".
    func systemLine(_ line: RoomSystemLine) -> String {
        let events = line.seqs.compactMap { seq in self.events.first { $0.seq == seq } }
        let authors = events.compactMap { event -> RoomAuthor? in
            guard event.author?.kind == "member" else { return nil }
            return author(event.author, label: event.authorLabel)
        }
        // Only events that act on somebody are in this list, so it can be shorter than `events`.
        let readerIsTarget = events.compactMap { event -> Bool? in
            guard targetName(event.body?.target, label: event.targetLabel, fallback: event.body?.displayName) != nil else { return nil }
            return event.body?.target?.harness == Self.operatorHarness
        }
        let targets = events.compactMap { targetName($0.body?.target, label: $0.targetLabel, fallback: $0.body?.displayName) }
        return RoomWording.systemLine(
            kind: line.kind, authors: authors.map(\.name), targets: targets,
            reasons: events.map { $0.body?.reason ?? "" },
            rsvps: events.compactMap { $0.body?.rsvp },
            byReader: !authors.isEmpty && authors.allSatisfy { $0.isCalledYou },
            toReader: !readerIsTarget.isEmpty && readerIsTarget.allSatisfy { $0 })
    }
}

extension RoomsViewModel {
    private var sharedOrigin: SharedRoomOrigin? {
        openRoomScope.map { SharedRoomOrigin(computer: $0.computer, roomId: $0.roomId) }
    }

    private var committedEventIds: Set<String> { Set(events.compactMap(\.eventId)) }

    var hubFault: RoomHubFault? {
        guard let scope = openRoomScope else { return nil }
        if readSinceOpening || snapshot != nil { return snapshot?.room.hubFault }
        return lastLists[scope.computer]?.first(where: { $0.id == scope.roomId })?.hubFault
    }

    /// Nil for a computer without a name.
    private func computerName(_ index: Int) -> String? {
        guard computerNames.indices.contains(index), !computerNames[index].isEmpty else { return nil }
        return computerNames[index]
    }

    var activeLifecycleComputerName: String? { lifecycleComputerName(openRoomScope?.computer) }

    /// Nil for a computer without a name, or when no computer is known.
    func lifecycleComputerName(_ index: Int?) -> String? {
        index.flatMap(computerName)
    }

    var listHubLines: [(computer: Int, text: String)] {
        clients.indices.compactMap { index in
            listHubs[index].map { (index, SharedRoomWording.hubLine($0, computer: computerName(index))) }
        }
    }

    var roomHubLine: String? {
        guard let scope = openRoomScope, let hub = openRoomHub else { return nil }
        return SharedRoomWording.hubLine(hub, computer: computerName(scope.computer))
    }

    var roomCreationStatus: String? {
        guard waitingForCreate, let scope = openRoomScope else { return nil }
        let waiting = sharedActivity.readCreates[scope.computer]?.first {
            $0.roomId == scope.roomId && $0.state == .sending
        }?.waiting
        return SharedRoomWording.pendingLine(waiting: waiting, otherwise: SharedRoomWording.creatingRoom)
    }

    var repairConfirmation: String {
        SharedRoomWording.repairConfirmation(computer: computerName(openRoomScope?.computer ?? 0))
    }

    var offersRepair: Bool { hubFault != nil && canRepair && !repairingRoom && !rebuildingRoom }

    func repairRoom() async {
        guard let scope = openRoomScope, offersRepair else { return }
        repairingRoom = true
        defer { repairingRoom = false }
        do {
            let result = try await clients[scope.computer].roomsRepair(roomId: scope.roomId)
            guard isCurrent(scope) else { return }
            repairNotice = SharedRoomWording.repairResult(result.outcome, computer: computerName(scope.computer))
            rebuildingRoom = result.outcome == .rebuilding
            await refreshOpenRoom()
            startListReads(fresh: true, computers: [scope.computer])
        } catch {
            guard isCurrent(scope) else { return }
            repairNotice = SharedRoomWording.repairRefusal(error.managementCode)
                ?? RoomLifecycleWording.failure(error, computer: lifecycleComputerName(scope.computer))
            if error.managementCode == "room_repair_in_progress" { rebuildingRoom = true }
            if error.managementCode == "room_not_damaged" { await refreshOpenRoom() }
        }
    }

    var pendingCreations: [RoomPendingCreation] {
        let listed = Set(rooms.map(\.id))
        var shown: Set<String> = []
        return clients.indices.flatMap { computer in
            let reads = sharedActivity.readCreates[computer] ?? []
            let saved = lifecycle.savedCreates(computer: computerKeys[computer])
            return (reads + saved).compactMap { create -> RoomPendingCreation? in
                let origin = SharedRoomOrigin(computer: computer, roomId: create.roomId)
                guard !listed.contains(create.roomId), !sharedActivity.isHidden(create.eventId, origin: origin),
                      shown.insert(create.eventId).inserted else { return nil }
                return RoomPendingCreation(create: create, computer: computer,
                    reasonLine: create.state == .rejected
                        ? SharedRoomWording.reason(create.reason, for: .create, computer: computerName(computer)) : nil,
                    removalFailure: sharedActivity.removalFailure(create.eventId, origin: origin))
            }
        }
    }

    func dismissCreation(_ row: RoomPendingCreation) async {
        let origin = SharedRoomOrigin(computer: row.computer, roomId: row.create.roomId)
        guard let id = row.create.sendId,
              await dismissWrite(row.id, sendId: id, origin: origin) else { return }
        lifecycle.dismissCreate(computer: computerKeys[row.computer], sendId: id)
        sharedActivity.readCreates[row.computer]?.removeAll { $0.eventId == row.id }
    }

    private var pendingRoomWrites: [PendingRoomWrite] {
        guard let origin = sharedOrigin else { return [] }
        return sharedActivity.writes(origin: origin, committed: committedEventIds)
    }

    var pendingLeaveStatus: String? {
        guard let roomId = activeRoomId, !leftRooms.contains(roomId),
              let leave = pendingRoomWrites.first(where: { $0.kind == "leave" && $0.state == .sending }) else { return nil }
        return SharedRoomWording.pendingLine(waiting: leave.waiting)
    }

    private var needsSharedRoomRead: Bool {
        guard let roomId = activeRoomId else { return false }
        return hubFault != nil || pendingRoomWrites.contains { $0.state != .rejected }
            || outboxPosts[roomId]?.contains { !$0.hasStopped } == true
            // A removal that got no answer waits for the person's next tap.
            || pendingRoomActions.contains { $0.kind != .remove || $0.removalReceipt != nil }
    }

    var pendingPosts: [RoomPendingPost] {
        guard let origin = sharedOrigin else { return [] }
        let own = Set((outboxPosts[origin.roomId] ?? []).map(\.id))
        let server = pendingRoomWrites.filter { $0.isPost && $0.text != nil && $0.sendId.map(own.contains) != true }.map { write in
            RoomPendingPost(write: write, trouble: write.state == .rejected ? refusal(of: write, computer: origin.computer) : nil)
        }
        let known = Set(server.compactMap(\.write.sendId))
        let local = (outboxPosts[origin.roomId] ?? []).filter { !known.contains($0.id) }.map { message in
            let write = PendingRoomWrite(eventId: message.id, kind: "post", state: message.hasStopped ? .rejected : .sending,
                                         sendId: message.id, text: message.text, createdAt: Double(message.written))
            let trouble = message.trouble()
            // The room's hub has it, and the line below the post says what it waits for.
            guard case .taken = message.state else { return RoomPendingPost(write: write, trouble: trouble, local: true) }
            return RoomPendingPost(write: write, line: trouble?.title, local: true)
        }
        return server + local
    }

    struct InvitingMember: Identifiable {
        var agentID: String?
        var author: RoomAuthor
        var isMeeting: Bool
        var waiting: RoomHubState?
        var id: String { agentID ?? author.name }
        /// A channel seats a Fonso at once; a meeting asks it to come.
        var status: String {
            let name = author.name
            if isMeeting {
                return String(localized: waiting == nil ? .Rooms.memberBeingAsked(name: name) : .Rooms.memberBeingAskedWaits(name: name))
            }
            return String(localized: waiting == nil ? .Rooms.memberOnTheWay(name: name) : .Rooms.memberOnTheWayWaits(name: name))
        }
    }

    /// Compared by id where the invite has one: another Fonso can have the
    /// name of the one that is being invited.
    private static func isInvited(_ agentID: String, name: String, among members: [InvitingMember]) -> Bool {
        members.contains {
            $0.agentID.map { $0 == agentID } ?? ($0.author.name.caseInsensitiveCompare(name) == .orderedSame)
        }
    }

    var invitingMembers: [InvitingMember] {
        let members = currentInviteMembers
        let isMeeting = snapshot?.room.mode == "meeting"
        var seen: Set<String> = []
        return pendingRoomWrites.compactMap { write -> InvitingMember? in
            guard write.kind == "invite", write.state != .rejected, let invitee = write.invitee,
                  !Self.matchesInviteMember(invitee, members: members),
                  let name = invitee.displayName, seen.insert(invitee.agentId ?? name).inserted else { return nil }
            let agent: AgentCreatureDirectory.Entry? = if let agentID = invitee.agentId {
                creatures.entry(agentID: agentID)
            } else {
                creatures.entries.values.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            }
            return InvitingMember(agentID: invitee.agentId, author: RoomAuthor(name: name, creature: agent?.creature,
                tint: agent?.tint ?? RoomStyle.tint(for: name), isSelf: false), isMeeting: isMeeting, waiting: write.waiting)
        }.sorted { $0.author.name < $1.author.name }
    }

    var invitingNames: [String] { invitingMembers.map(\.author.name) }

    private var currentInviteMembers: [PendingRoomWrite.Invitee] {
        (snapshot?.members ?? []).map { .init(agentId: agentID(of: $0), displayName: $0.displayName) }
    }

    /// Whether the invited Fonso is a member. Only a member or an invite
    /// without an id is compared by name, which two Fonsos can share in turn.
    private static func matchesInviteMember(_ invitee: PendingRoomWrite.Invitee?, members: [PendingRoomWrite.Invitee]) -> Bool {
        guard let invitee else { return false }
        return members.contains { member in
            if let id = invitee.agentId, let other = member.agentId { return id == other }
            guard let name = invitee.displayName, let other = member.displayName else { return false }
            return name.lowercased() == other.lowercased()
        }
    }

    private func removals(in scope: OpenRoom) -> [RoomLifecycleActions.Action] {
        lifecycle.removals(computer: computerKeys[scope.computer], roomId: scope.roomId)
    }

    /// Whether a removed Fonso may still be a member. A member whose id the
    /// app doesn't know can be the one, unless it chairs the room or is a
    /// person, because neither can be removed.
    private func mayStillBeMember(_ removal: RoomLifecycleActions.Action) -> Bool {
        guard let members = snapshot?.members else { return true }
        return members.contains { member in
            guard member.role != "chair", member.identity.harness != Self.operatorHarness else { return false }
            guard let removed = removal.agentID else { return removableName(member).map { $0 == removal.agent } ?? true }
            return agentID(of: member).map { $0 == removed } ?? true
        }
    }

    /// Says that a member was removed once a read of the room shows it: the
    /// removal is in its log, or the member is gone. Reads don't list a removal
    /// that is still on its way or was rejected, so for the others the computer
    /// is asked again, after a pause.
    private func settleRemovals(in scope: OpenRoom) {
        let committed = committedEventIds
        for removal in removals(in: scope) {
            let isInLog = removal.removalReceipt.map { committed.contains($0.eventId) } ?? false
            guard isInLog || !mayStillBeMember(removal) else { continue }
            lifecycle.forgetRemoval(computer: computerKeys[scope.computer], sendId: removal.sendId)
            memberNews = Self.removedText(removal.agent)
        }
        guard removalCheck == nil, removals(in: scope).contains(where: { $0.removalReceipt != nil }) else { return }
        removalCheck = Task { [weak self, sleep] in
            await sleep(.seconds(5))
            await self?.checkRemovals(in: scope)
            self?.removalCheck = nil
        }
    }

    /// Repeats each removal that is on its way under its own `sendId`. The
    /// computer answers with what became of the first one and removes nobody
    /// twice.
    private func checkRemovals(in scope: OpenRoom) async {
        for removal in removals(in: scope) where removal.removalReceipt != nil {
            guard isCurrent(scope) else { return }
            let outcome = await send(removal, name: removal.agent, scope: scope)
            guard isCurrent(scope) else { return }
            switch outcome {
            case let .removed(text): memberNews = text
            case let .failed(text):
                // Without an answer it is still on its way.
                if !removals(in: scope).contains(where: { $0.sendId == removal.sendId }) { memberNews = text }
            case .onItsWay: break
            }
        }
    }

    private static func removedText(_ name: String?) -> String { String(localized: .Rooms.memberWasRemoved(name: name)) }

    /// The members page was closed, so what it said has been read.
    func forgetMemberNews() { memberNews = nil }

    var pendingLifecycleRefusals: [RoomPendingRefusal] {
        guard let origin = sharedOrigin else { return [] }
        let computer = computerKeys[origin.computer]
        // These were never sent again, so the computer has nothing to list.
        let unnamed = lifecycle.invitesNeedingNewChoice(computer: computer, roomId: origin.roomId).map { action in
            RoomPendingRefusal(write: PendingRoomWrite(eventId: action.sendId, kind: "invite", state: .rejected, sendId: action.sendId),
                status: String(localized: .Rooms.memberNotAdded(name: action.agent)), reasonLine: RoomLifecycleWording.chooseFonsoAgain)
        }
        return unnamed + pendingRoomWrites.compactMap { write -> RoomPendingRefusal? in
            guard write.state == .rejected else { return nil }
            let status: String?
            let action: SharedRoomWording.Action
            switch write.kind {
            case "invite":
                if let name = write.invitee?.displayName, !name.isEmpty {
                    status = String(localized: .Rooms.memberNotAdded(name: name))
                } else {
                    status = String(localized: .Rooms.memberNotAddedTheFonso)
                }
                action = .invite
            case "leave":
                // A Leave refused as unknown_member means the person is already
                // out of the room, from whichever of their devices sent it. The
                // reason line says so on its own; a "Couldn't leave" headline
                // above it would contradict it.
                status = write.reason == "unknown_member" ? nil : String(localized: .Rooms.memberLeaveFailed)
                action = .leave(meeting: snapshot?.room.mode == "meeting")
            default: return nil
            }
            return RoomPendingRefusal(write: write, status: status,
                reasonLine: SharedRoomWording.reason(write.reason, for: action, computer: computerName(origin.computer)),
                removalFailure: sharedActivity.removalFailure(write.eventId, origin: origin))
        }
    }

    /// A refused post of another device: the person can take its words over, or let it go everywhere.
    private func refusal(of write: PendingRoomWrite, computer: Int) -> MessageTrouble {
        let reason = SharedRoomWording.reason(write.reason, for: .post(reply: write.replyToSeq != nil), computer: computerName(computer))
        let failure = sharedOrigin.flatMap { sharedActivity.removalFailure(write.eventId, origin: $0) }
        return MessageTrouble(title: SharedRoomWording.refusedPost, text: [reason, failure].compactMap(\.self).joined(separator: "\n\n"),
                              detail: write.reason, buttons: write.sendId == nil ? [] : [
                                  .init(command: .edit, title: String(localized: .Rooms.postEdit)),
                                  .init(command: .delete, title: String(localized: .Rooms.postDelete)),
                              ], isStopped: true)
    }

    func carryOut(_ command: SendingRules.Command, on row: RoomPendingPost) async {
        guard let origin = sharedOrigin, let id = row.write.sendId, pendingPosts.contains(where: { $0.id == row.id }) else { return }
        if row.local {
            let message = outbox.message(id)
            let answer: SendingRules.Answer = switch command {
            case .tryNow: await outbox.tryNow(id)
            case .sendAgain: await outbox.sendAgain(id)
            case .edit: await outbox.edit(id)
            case .delete: await outbox.delete(id)
            case .agree: await outbox.agree(id)
            case .send, .takeIn, .other: .notNow
            }
            if command == .edit, case .done = answer, case .room(_, urgent: true, _)? = message?.to { drafts[origin.roomId]?.urgent = true }
            return
        }
        guard row.write.state == .rejected, command == .edit || command == .delete else { return }
        if command == .edit, let text = row.write.text { putBack(text, in: origin.roomId) }
        _ = await dismissWrite(row.id, sendId: id, origin: origin)
    }

    func dismissLifecycleRefusal(_ row: RoomPendingRefusal) async {
        guard let origin = sharedOrigin, let id = row.write.sendId,
              pendingLifecycleRefusals.contains(where: { $0.id == row.id }) else { return }
        let computer = computerKeys[origin.computer]
        if lifecycle.invitesNeedingNewChoice(computer: computer, roomId: origin.roomId).contains(where: { $0.sendId == id }) {
            lifecycle.forgetInvitesNeedingNewChoice(computer: computer, roomId: origin.roomId) { $0.sendId == id }
            return
        }
        _ = await dismissWrite(row.id, sendId: id, origin: origin)
    }

    private func dismissWrite(_ eventId: String, sendId: String, origin: SharedRoomOrigin) async -> Bool {
        guard sharedActivity.beginDismissal(eventId, origin: origin) else { return false }
        do {
            _ = try await clients[origin.computer].roomsDismissRejected(roomId: origin.roomId, sendId: sendId)
            sharedActivity.endDismissal(eventId, origin: origin, failure: nil)
            return true
        } catch {
            sharedActivity.endDismissal(eventId, origin: origin,
                failure: String(localized: .Rooms.refusalNotCleared) + " " + RoomLifecycleWording.failure(error, computer: lifecycleComputerName(origin.computer)))
            return false
        }
    }

    private func recordReceipt(_ receipt: RoomWriteReceipt, kind: String, sendId: String?, origin: SharedRoomOrigin,
                               text: String? = nil, invitee: PendingRoomWrite.Invitee? = nil, createdAt: Date = Date()) {
        let write = PendingRoomWrite(eventId: receipt.eventId, kind: kind, state: receipt.state,
            reason: receipt.reason, sendId: sendId, text: text, createdAt: createdAt.timeIntervalSince1970 * 1_000,
            invitee: invitee)
        if sharedOrigin == origin, committedEventIds.contains(write.eventId) { return }
        sharedActivity.pinnedComputers[origin.roomId] = origin.computer
        sharedActivity.add(write, origin: origin)
    }

    private func reconcileSharedWrites(_ writes: [PendingRoomWrite], scope: OpenRoom) {
        let origin = SharedRoomOrigin(computer: scope.computer, roomId: scope.roomId)
        let committed = committedEventIds
        let receiptWrites = sharedActivity.writes(origin: origin, committed: [])
        if receiptWrites.contains(where: { $0.kind == "leave" && committed.contains($0.eventId) }) {
            leftRooms.insert(scope.roomId)
        }
        let postIds = Set(events.lazy.filter { $0.beat == .post }.compactMap { $0.body?.sendId })
        func alreadyInTranscript(_ write: PendingRoomWrite) -> Bool {
            guard write.isPost, let id = write.sendId else { return false }
            return postIds.contains(id)
        }
        sharedActivity.received(writes.filter { !alreadyInTranscript($0) }, origin: origin, committed: committed)
        let members = currentInviteMembers
        settleInvites(writes, origin: origin, committed: committed, members: members)
        sharedActivity.retireOptimisticWrites(origin: origin) { write in
            alreadyInTranscript(write)
                || (write.kind == "invite" && write.state != .rejected && Self.matchesInviteMember(write.invitee, members: members))
        }
        lifecycle.reconcileWrites(computer: computerKeys[scope.computer], roomId: scope.roomId, writes: writes)
    }

    /// Says that a Fonso was added once a read of the room shows it: the invite
    /// is in its log, or the Fonso is a member.
    private func settleInvites(_ writes: [PendingRoomWrite], origin: SharedRoomOrigin, committed: Set<String>,
                               members: [PendingRoomWrite.Invitee]) {
        let key = computerKeys[origin.computer]
        // The reply to an invite was lost, and the room's list shows that it arrived.
        for action in lifecycle.pendingActions(computer: key, roomId: origin.roomId) where action.kind == .invite {
            guard let write = writes.first(where: { $0.sendId == action.sendId && $0.state != .rejected }) else { continue }
            invitesOnTheirWay.append(.init(origin: origin, eventId: write.eventId, sendId: action.sendId,
                                           invitee: .init(agentId: action.agentID, displayName: action.agent)))
        }
        // A saved invite without an id isn't sent again, but it did arrive if
        // the room has a member of that name.
        lifecycle.forgetInvitesNeedingNewChoice(computer: key, roomId: origin.roomId) { action in
            members.contains { $0.displayName != nil && $0.displayName == action.agent }
        }
        let isMeeting = snapshot?.room.mode == "meeting"
        var waiting: [InviteOnItsWay] = []
        for invite in invitesOnTheirWay {
            if invite.origin != origin {
                waiting.append(invite)
            } else if committed.contains(invite.eventId) || Self.matchesInviteMember(invite.invitee, members: members) {
                if let name = invite.invitee.displayName { memberNews = Self.addedText(name, isMeeting: isMeeting) }
            } else if !writes.contains(where: {
                $0.state == .rejected && ($0.eventId == invite.eventId || ($0.sendId != nil && $0.sendId == invite.sendId))
            }) {
                waiting.append(invite)
            }
        }
        invitesOnTheirWay = waiting
    }
}

/// A model owns each read while screen tasks own only cancellable waits.
/// Polls join the latest generation; deliberate refreshes issue a newer one
/// immediately. Transport sequencing belongs to the per-computer read batch.
@MainActor final class ModelOwnedRefresh {
    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var initialReadIDs: Set<UUID>
    }
    private var flights: [UUID: Flight] = [:]
    private var latest: UUID?
    private var completedInitialReads: Set<UUID> = []
    private enum Reservation {
        case inFlight(UUID), finished
    }
    private var reservations: [UUID: Reservation] = [:]
    private var waits: [UUID: (flight: UUID, continuation: CheckedContinuation<Void, Never>)] = [:]

    func reserve(_ initialReadID: UUID) -> (@MainActor @Sendable () -> Void)? {
        guard let latest, flights[latest] != nil else { return nil }
        reservations[initialReadID] = .inFlight(latest)
        return { [weak self] in self?.reservations.removeValue(forKey: initialReadID) }
    }

    #if DEBUG
    var hasReadInFlight: Bool { latest != nil }
    #endif

    func join(initialReadID: UUID? = nil, read: @escaping @MainActor () async -> Void) async {
        await run(initialReadID: initialReadID, fresh: false, read: read)
    }

    func fresh(read: @escaping @MainActor () async -> Void) async {
        await run(initialReadID: nil, fresh: true, read: read)
    }

    private func run(initialReadID: UUID?, fresh: Bool, read: @escaping @MainActor () async -> Void) async {
        guard !Task.isCancelled else { return }
        if let initialReadID, let reservation = reservations.removeValue(forKey: initialReadID) {
            if case let .inFlight(flight) = reservation { await wait(for: flight) }
            return
        }
        if let initialReadID, completedInitialReads.contains(initialReadID) { return }
        let id: UUID
        if !fresh, let latest, flights[latest] != nil {
            id = latest
            if let initialReadID { flights[id]?.initialReadIDs.insert(initialReadID) }
        } else {
            id = UUID()
            let task = Task { [weak self] in
                await read()
                self?.finish(id)
            }
            flights[id] = Flight(id: id, task: task, initialReadIDs: initialReadID.map { [$0] } ?? [])
            latest = id
        }
        await wait(for: id)
    }

    private func wait(for flightID: UUID) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, flights[flightID] != nil else {
                    continuation.resume()
                    return
                }
                waits[id] = (flightID, continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishWait(id) }
        }
    }

    private func finishWait(_ id: UUID) {
        // Cancelling a waiter removes only its continuation, never the read.
        waits.removeValue(forKey: id)?.continuation.resume()
    }

    private func finish(_ id: UUID) {
        guard let completed = flights.removeValue(forKey: id) else { return }
        completedInitialReads.formUnion(completed.initialReadIDs)
        for (key, value) in reservations {
            if case let .inFlight(flight) = value, flight == id { reservations[key] = .finished }
        }
        if latest == id { latest = nil }
        for (waitID, _) in waits.filter({ $0.value.flight == id }) { finishWait(waitID) }
    }
}

/// An identity for the initial read of one foreground visibility period, not a
/// poll position. Every replacement loop still starts at tick zero and awaits
/// that read immediately, whether it is pending or has already applied its data.
@MainActor final class PollActivation {
    private var model: ObjectIdentifier?
    private var id: UUID?

    func initialReadID(model: ObjectIdentifier) -> UUID {
        if self.model != model || id == nil {
            self.model = model
            id = UUID()
        }
        return id!
    }

    func reset() { id = nil }
}

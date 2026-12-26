import Foundation
import Observation
import SubcChatAskSupport

/// Reads an agent's board.
/// A discovery summary tells the reader which live session to expect in the
/// reply. The board read itself is always addressed to the agent.
@MainActor
@Observable
final class BoardDetailViewModel {
    enum Status: Equatable {
        case idle
        case live
        case missing
        case failed(String)

        var message: String? {
            if case let .failed(message) = self { return message }
            return nil
        }
    }

    let summary: BoardSummary?
    let agentID: String
    private(set) var board: BoardStatePresentation?
    private(set) var status: Status = .idle

    /// The client of the computer this board is read from.
    let client: any ManagementClient
    /// Where the last board read is kept on the phone, or nil for a screen
    /// that only shows what it reads live.
    private let snapshots: BoardSnapshotStore?
    /// Whether this model has stored a read yet. The first read is stored even
    /// when it matches the stored copy, so a board that never changes still
    /// counts as in use and isn't pruned.
    @ObservationIgnored private var hasStored = false
    /// The revision the computer served the shown board at. Reads usually
    /// name its version so an unchanged board costs only a few bytes. Set
    /// only while a board is shown, because `unchanged` keeps that board.
    @ObservationIgnored private(set) var heldRevision: BoardRevision?
    var heldVersion: String? { heldRevision?.version }
    /// Test-only observation seam for board publications. Production callers leave
    /// this nil; tests count publications instead of comparing equal snapshots.
    private let didPublishBoard: (@MainActor () -> Void)?
    private var pollTask: Task<Void, Never>?
    /// Screens currently wanting this board polled, by stable name.
    private var pollOwners: Set<String> = []
    /// Whether the board's computer has a board versions watch open now. While
    /// it does, the home screen refreshes this board whenever the watch says
    /// it changed, so the poll reads only once, when it starts. Nil, or false,
    /// polls on the interval.
    @ObservationIgnored var leavesPollToWatch: (@MainActor () -> Bool)?
    /// The version the board's computer serves, as its board versions watch
    /// vouches for it, or nil when the watch can't vouch. When it is the
    /// version of the board shown, the poll skips its first read.
    @ObservationIgnored var watchVouchedRevision: (@MainActor () -> BoardRevision?)?
    /// Whether a read is running, and whether another was asked for while it
    /// ran. Reads run one at a time, so an older answer can't land after a
    /// newer one.
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var readAgain = false
    @ObservationIgnored private var pendingCheckedRevision: BoardRevision?
    @ObservationIgnored private var lastReadSucceeded = false
    @ObservationIgnored private var lastReadFailed = false
    /// How many reads this model has started itself. The home screen's
    /// background read hands its answer over only when this model started no
    /// read while that one ran (`adopt(_:reply:version:ifNoReadSince:)`).
    @ObservationIgnored private(set) var readsStarted = 0

    init(
        agentID: String,
        summary: BoardSummary?,
        client: any ManagementClient,
        snapshots: BoardSnapshotStore? = nil,
        didPublishBoard: (@MainActor () -> Void)? = nil
    ) {
        self.agentID = agentID
        self.summary = summary
        self.client = client
        self.snapshots = snapshots
        self.didPublishBoard = didPublishBoard
        // The board as it was last read, shown until the first live read lands.
        if let snapshots,
           let stored = snapshots.load(agentID: agentID),
           let kept = try? BoardStateDecoding.presentation(from: stored),
           summary == nil || kept.sessionID == nil || kept.sessionID == summary?.session {
            board = kept
            // A sessionless page can show any cached board for the agent, but
            // must read it in full if the copy came from a live session.
            if summary != nil || kept.sessionID == nil || kept.sessionID == agentID {
                heldRevision = BoardStateDecoding.revision(from: stored)
            }
        }
    }

    // MARK: Polling

    /// How often a page on screen reads its board when no board versions
    /// watch covers it.
    nonisolated static let pollInterval: Duration = .seconds(3)

    /// Boards move faster than the fleet list, so the detail polls on a tighter
    /// cadence while visible.
    ///
    /// Polling is OWNED BY NAME because several screens share one model — the
    /// Board and Chat sub-surfaces are both views onto the same board. SwiftUI
    /// runs an arriving view's `task` BEFORE the departing view's `onDisappear`,
    /// so an unowned start/stop pair means switching between two such screens
    /// stops the poll the incoming screen just started, and the surface silently
    /// freezes until something else restarts it.
    ///
    /// Registering by owner makes the calls order-independent: polling runs while
    /// at least one screen wants it, and a repeated start from the same screen
    /// (a scene-phase change while visible) is idempotent rather than a leaked
    /// count that keeps it running forever.
    func startPolling(owner: String, interval: Duration = BoardDetailViewModel.pollInterval,
                      activity: UserActivityMonitor? = nil) {
        let wasIdle = pollOwners.isEmpty
        pollOwners.insert(owner)
        guard wasIdle || pollTask == nil else { return }
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            // The first read runs unless the board's watch vouches for the
            // board shown: the board may be a copy kept from earlier, and the
            // watch reports only changes made after it opened. A dock flicked
            // past many agents brings each board into view for a moment, and
            // without this each one would be read.
            if self?.watchVouchesForShownBoard != true { await self?.refresh() }
            // Without a live session, nothing is writing to the board. Read
            // when the page comes into view, not on the recurring poll.
            guard self?.summary != nil else { return }
            while !Task.isCancelled {
                if let activity {
                    await ProjectsViewModel.waitForNextPoll(idleSeconds: { activity.idleSeconds }, sleep: {
                        await activity.waitForPoll($0)
                    })
                } else {
                    try? await Task.sleep(for: interval)
                }
                guard !Task.isCancelled else { return }
                if let self, leavesPollToWatch?() != true || lastReadFailed ||
                    (!lastReadSucceeded && !watchVouchesForShownBoard) {
                    await ManagementReadPriority.withBackground { await refresh() }
                }
            }
        }
    }

    func stopPolling(owner: String) {
        pollOwners.remove(owner)
        guard pollOwners.isEmpty else { return }
        pollTask?.cancel()
        pollTask = nil
    }

    /// Whether a poll loop is currently running, for tests to assert against.
    var isPolling: Bool { pollTask != nil }

    /// Whether the board shown is current: the home screen's board versions
    /// watch confirms the revision its computer serves, and the board shown
    /// is at that revision.
    private var watchVouchesForShownBoard: Bool {
        guard let held = heldRevision, let vouched = watchVouchedRevision?() else { return false }
        return held == vouched
    }

    /// Reads the board, naming the version shown so an unchanged board costs a
    /// few bytes. A call made while a read runs returns at once, and one more
    /// read follows the running one, since that read may have left before the
    /// change the caller knows of.
    func refresh(checkedRevision: BoardRevision? = nil) async {
        if let checkedRevision { pendingCheckedRevision = checkedRevision }
        guard !reading else {
            readAgain = true
            return
        }
        reading = true
        defer {
            reading = false
            pendingCheckedRevision = nil
        }
        repeat {
            readAgain = false
            let checked = pendingCheckedRevision ?? watchVouchedRevision?()
            pendingCheckedRevision = nil
            await readOnce(checkedRevision: checked)
        } while readAgain && !Task.isCancelled
    }

    /// Naming a matching version would get `unchanged` and miss a change in
    /// the compatibility session, including when the computer stops sending it.
    func needsFullRead(for checkedRevision: BoardRevision) -> Bool {
        guard let heldRevision else { return false }
        return checkedRevision.version == heldRevision.version && checkedRevision.session != heldRevision.session
    }

    private func readOnce(checkedRevision: BoardRevision?) async {
        readsStarted += 1
        do {
            let requiresFullRead = checkedRevision.map { needsFullRead(for: $0) } == true
            let read = try await client.boardStateRead(
                agentID: agentID,
                ifVersion: board == nil || requiresFullRead ? nil : heldVersion)
            switch read {
            case let .board(state, reply, version):
                // A board drawn while a scroll view follows a finger or
                // decelerates takes a frame from it, as when the dock flips
                // boards under a scrubbing finger, so it is shown once the
                // scroll stops (`ScrollQuiet`).
                await ScrollQuiet.wait()
                adopt(state, reply: reply, version: version)
            case .unchanged:
                keepShownBoard()
            }
            lastReadSucceeded = true
            lastReadFailed = false
        } catch where error.managementCode == "not_found" {
            await ScrollQuiet.wait()
            markMissing()
        } catch {
            if !error.isCancellation { lastReadFailed = true }
            // A failed read doesn't prove the board is gone. Keep the last
            // good snapshot and surface the error beside the summary.
            if let message = readerFacingError(error) {
                status = .failed(message)
            }
        }
    }

    private func markMissing() {
        if status != .missing {
            board = nil
            heldRevision = nil
            hasStored = false
            snapshots?.remove(agentID: agentID)
            status = .missing
        }
        lastReadSucceeded = true
        lastReadFailed = false
    }

    /// Takes a board the home screen's background refresh read, unless this
    /// model started a read of its own since `readsBefore` (its
    /// `readsStarted` when that read began) or is reading now: that read may
    /// be newer. Says whether the board was taken.
    @discardableResult
    func adopt(_ state: BoardStatePresentation, reply: Data, version: String?,
               ifNoReadSince readsBefore: Int) -> Bool {
        guard readsStarted == readsBefore, !reading else { return false }
        adopt(state, reply: reply, version: version)
        return true
    }

    /// Shows a board just read from the computer, and saves its reply in the
    /// copy kept on the phone (`snapshots`) when the board changed or this
    /// model hasn't saved one yet.
    private func adopt(_ state: BoardStatePresentation, reply: Data, version: String?) {
        let revision = version.map { BoardRevision(session: state.sessionID, version: $0) }
        let changed = board != state
        if changed {
            board = state
            didPublishBoard?()
        }
        if changed || heldRevision != revision || !hasStored {
            snapshots?.save(reply, agentID: agentID)
            hasStored = true
        }
        heldRevision = revision
        if status != .live {
            status = .live
        }
    }

    /// The computer says the shown board is still current. The first such
    /// answer marks the stored copy as in use, as a first full read stores
    /// it again, so a board that never changes isn't pruned.
    private func keepShownBoard() {
        if !hasStored {
            snapshots?.markInUse(agentID: agentID)
            hasStored = true
        }
        if status != .live {
            status = .live
        }
    }
}

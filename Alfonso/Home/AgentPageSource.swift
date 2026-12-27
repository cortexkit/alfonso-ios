import Foundation
import UIKit
import Observation
import SubcChatAskSupport

/// Everything one agent's page draws, kept current by the home shell's poll.
///
/// The fleet row, asks and consent cards arrive with the shell's five-second
/// fleet poll for every agent at once, so a page the dock lands on already
/// holds its header and needs-you block. The board is the agent's own
/// `BoardDetailViewModel`, the same read the old Board page made, polled only
/// while the page is on screen. A failed read on either side keeps the last
/// content: the shell keeps its previous lists, and the board model keeps its
/// last snapshot beside the error.
@MainActor
@Observable
final class AgentPageSource {
    static let pollOwner = "agent-page"

    let agentID: String
    private(set) var row: AgentFleetRow {
        didSet {
            if row.quiet.sleep == nil {
                fellAsleepAt = nil
            } else if oldValue.quiet.sleep == nil {
                fellAsleepAt = Date()
            }
        }
    }
    /// When this phone saw the Fonso's Sleep begin. Nil for one that was there already when the page's content was first made.
    @ObservationIgnored private(set) var fellAsleepAt: Date?
    private(set) var teamQuietMarks: [String: QuietMark]?

    func setTeamQuietMarks(_ marks: [String: QuietMark]) {
        if teamQuietMarks != marks { teamQuietMarks = marks }
    }
    private(set) var quietNotices: [AgentQuiet.Kind: String] = [:]
    @ObservationIgnored var writeQuiet: ((AgentQuietChange) async throws -> [AgentQuietLayer])?
    @ObservationIgnored private var quietChange: Task<Void, Never>?
    var quietChangeInFlight: Bool { quietChange != nil }

    func changeQuiet(_ change: AgentQuietChange) async {
        if let quietChange { await quietChange.value; return }
        let task = Task { [weak self] in
            guard let self else { return }
            quietNotices[change.kind] = nil
            do {
                guard let writeQuiet else { throw AgentQuietWriteProblem.noHolder }
                row.quietLayers = try await writeQuiet(change)
            } catch {
                quietNotices[change.kind] = AgentQuietWords.refusal(error, kind: change.kind, name: row.displayName)
            }
            quietChange = nil
        }
        quietChange = task
        await task.value
    }

    /// `written` is set for a message that has waited on this phone. One from before the Sleep doesn't end it.
    func wakeBeforeSending(messageFrom written: Date? = nil) async {
        if let quietChange { await quietChange.value }
        guard row.quiet.sleep != nil else { return }
        if let written, let fellAsleepAt, written < fellAsleepAt { return }
        await changeQuiet(.end(.sleep))
    }
    /// Nil when nothing waits on the reader; see `AgentPagePresentation.needsYou`.
    private(set) var needsYou: [AgentPagePresentation.NeedsYouItem]? = nil
    private(set) var parkedAsks: [String: AskParkMark] = [:]

    func updateParkedAsks(_ marks: [String: AskParkMark]) {
        if parkedAsks != marks { parkedAsks = marks }
    }
    /// Reads the board by agent ID, whether or not a host session is live.
    private(set) var board: BoardDetailViewModel? = nil
    /// The agent's history for its details page, read from the computer
    /// running the agent while that page shows.
    let details: AgentDetailsModel
    let harnessMove: HarnessMoveModel
    /// The agent's move to another computer, for Details → Setup.
    let computerMove: ComputerMoveModel
    /// Chat and Details → Setup open the same sheet for the agent's waiting plan.
    let nextPlan: NextPlanModel
    /// The files and artifacts under review with the agent, and those it
    /// made, for the page's Artifacts tab.
    let artifacts: AgentArtifactsModel
    /// The shell commands the agent, and its workers, run on its computer,
    /// for the details page's Shells tab.
    let shells: ShellsTabModel
    /// The agent's creature, and the colours it lends the page. The creature
    /// can arrive after the page is first drawn, so both are kept here until
    /// the home screen can hand over the next face and its tint together.
    private(set) var creature: UIImage?
    private var boardImage: UIImage?
    private var detailsImage: UIImage?
    /// Keep the dock's pixels until the page-sized drawing is ready. Only
    /// pixels change on arrival; the creature's layout and breathing stay put.
    var boardCreature: UIImage? { boardImage ?? creature }
    var detailsCreature: UIImage? { detailsImage ?? creature }

    func setPageCreatures(board: UIImage?, details: UIImage?, keepMissing: Bool = false) {
        if (!keepMissing || board != nil), boardImage !== board { boardImage = board }
        if (!keepMissing || details != nil), detailsImage !== details { detailsImage = details }
    }
    private(set) var tint = CreatureTint.neutral
    /// The name of the computer running the agent, which the page shows once
    /// two or more computers are paired. Nil with one computer, or when the
    /// computer running it isn't known or has no name.
    private(set) var computerName: String?
    /// The computer the fleet placed this agent on, even if it's the only
    /// paired computer or hasn't reported the agent's running status.
    /// Nil means the fleet didn't place this agent on a computer.
    private(set) var holderName: String?
    /// Whether the computer running the agent answers the phone. The header
    /// says so when it doesn't, since the page then shows what it last sent.
    private(set) var reach: AgentPagePresentation.ComputerReach = .answering
    /// Lanes the reader opened or folded by hand, by lane id. A lane with no
    /// entry follows `AgentPagePresentation.opensByDefault`. Held here rather
    /// than in view state so the choice survives the page being remounted as
    /// the dock moves away and back.
    var laneOverrides: [String: Bool] = [:]

    /// Checks the files and artifacts the board's links name by asking the
    /// computer running the agent (`ChatLinkScope`: `operator.file_status`
    /// for a file, `artifact.get` for an artifact). A board link opens only
    /// once that computer confirms what it names. `update` makes a new scope
    /// when the agent's computer changes, so links are then checked on the
    /// computer the agent moved to.
    private(set) var linkScope: ChatLinkScope
    /// Opens a confirmed file or artifact in the reader, from the tapped
    /// link's view, with the scope that confirmed it. The home screen sets
    /// it, since it presents the reader.
    @ObservationIgnored var openDocument: ((ChatDocument, ChatLinkScope, UIView?) -> Void)?

    /// The client of the computer running the agent, which its board is read
    /// from.
    private var client: any ManagementClient
    /// Keeps a copy of each board read on the phone, so the page can show its
    /// last board before the computer answers.
    private let snapshots: BoardSnapshotStore
    private let activity: UserActivityMonitor?
    @ObservationIgnored private var wantsPolling = false
    /// Whether the computer running this page's agent has a board watch
    /// keeping the page's live-session board current (`BoardDetailViewModel.leavesPollToWatch`).
    @ObservationIgnored var leavesBoardPollToWatch: (@MainActor () -> Bool)? {
        didSet { wireBoardWatch() }
    }
    /// The version of this page's board that its computer's board watch
    /// vouches for when the agent has a live session (`BoardDetailViewModel.watchVouchedRevision`).
    @ObservationIgnored var watchVouchedBoardRevision: (@MainActor () -> BoardRevision?)? {
        didSet { wireBoardWatch() }
    }

    private func wireBoardWatch() {
        // The dock's watch checks only boards with a live session.
        guard let board, board.summary != nil else { return }
        board.leavesPollToWatch = leavesBoardPollToWatch
        board.watchVouchedRevision = watchVouchedBoardRevision
    }

    init(row: AgentFleetRow, client: any ManagementClient, snapshots: BoardSnapshotStore = .shared,
         computerName: String? = nil, activity: UserActivityMonitor? = nil, computerMove: ComputerMoveModel? = nil) {
        self.agentID = row.agentId
        self.row = row
        self.client = client
        self.snapshots = snapshots
        self.activity = activity
        self.computerName = computerName
        self.board = Self.boardModel(for: row, client: client, snapshots: snapshots)
        self.details = AgentDetailsModel(agentID: row.agentId, client: client)
        self.harnessMove = HarnessMoveModel(row: row, client: client)
        self.computerMove = computerMove ?? ComputerMoveModel(agentID: row.agentId, name: row.displayName ?? row.agentId)
        self.nextPlan = NextPlanModel(row: row, client: client)
        self.artifacts = AgentArtifactsModel(agentID: row.agentId, client: client)
        self.shells = ShellsTabModel(agentID: row.agentId, client: client)
        self.linkScope = ChatLinkScope(client: client)
        wireLinkScope()
    }

    /// Sends the link scope's confirmed documents to `openDocument`, and names
    /// this agent as the one notes on a linked file go to.
    private func wireLinkScope() {
        let scope = linkScope
        scope.computerName = computerName
        scope.projectInformation = row.projectInformation
        scope.reviewTarget = ReviewTarget(agentID: agentID, agentName: row.displayName ?? agentID)
        scope.pageSession = PageSession(residence: row.residence)
        scope.openDocument = { [weak self, weak scope] document, link in
            guard let self, let scope else { return }
            self.openDocument?(document, scope, link)
        }
    }

    /// Takes one poll's worth of fleet data. Values are only assigned when
    /// they changed, so an unchanged poll does not redraw the page. `client`
    /// is the client of the computer now running the agent; nil keeps the
    /// current one.
    func update(row: AgentFleetRow, needsYou: [AgentPagePresentation.NeedsYouItem]?,
                creature: UIImage?, tint: CreatureTint? = nil, client: (any ManagementClient)? = nil) {
        if self.row != row { self.row = row }
        harnessMove.update(row: row, client: client)
        nextPlan.update(row: row, client: client)
        linkScope.projectInformation = row.projectInformation
        // An HTML page the board links to is bundled under the session the
        // agent runs in now.
        let session = PageSession(residence: row.residence)
        if linkScope.pageSession != session { linkScope.pageSession = session }
        if self.needsYou != needsYou { self.needsYou = needsYou }
        // A review the agent asked for shows with these asks, above the tabs,
        // so the Artifacts tab leaves it out while its ask waits.
        artifacts.setPendingAskIDs(Set((needsYou ?? []).compactMap { item -> String? in
            if case let .ask(requestID) = item.source { return requestID }
            return nil
        }))
        // When neither a creature nor a tint is supplied, keep both unchanged.
        if creature != nil || tint != nil {
            if self.creature !== creature { self.creature = creature }
            let nextTint = tint ?? .neutral
            if self.tint != nextTint { self.tint = nextTint }
        }
        if let client, (client as AnyObject) !== (self.client as AnyObject) {
            self.client = client
            // The board's links are checked on the computer the agent moved to,
            // and its history is read from there.
            linkScope = ChatLinkScope(client: client)
            wireLinkScope()
            details.setClient(client)
            artifacts.setClient(client)
            shells.setClient(client)
        }
        // A move changes where the board is read. The session or harness can
        // also change without changing the board version.
        let readsElsewhere = board.map { ($0.client as AnyObject) !== (self.client as AnyObject) } ?? false
        let sessionChanged = board?.summary?.session != row.residence?.session
            || (row.residence?.session != nil && board?.summary?.harness != row.residence?.harness)
        guard readsElsewhere || sessionChanged else { return }
        let outgoing = board
        board = Self.boardModel(for: row, client: self.client, snapshots: snapshots)
        wireBoardWatch()
        if wantsPolling {
            outgoing?.stopPolling(owner: Self.pollOwner)
            board?.startPolling(owner: Self.pollOwner, activity: activity)
        }
    }

    /// Shows `name` as the computer running the agent; nil shows none. Set
    /// only when it changed, so an unchanged poll doesn't redraw the page.
    func setComputerName(_ name: String?) {
        if computerName != name { computerName = name }
    }

    func setHolderName(_ name: String?) {
        if holderName != name { holderName = name }
    }

    func stateLine(now: Date) -> AgentPagePresentation.StateLine {
        AgentPagePresentation.stateLine(for: row, now: now, reach: reach, holderName: holderName)
    }

    /// The names on the card of a piece of the agent's work.
    var workerNames: WorkerControlWords.Names { .init(fonso: row.displayName, computer: computerName ?? holderName) }

    var emptyBoardText: String {
        AgentPagePresentation.emptyBoardText(for: row, holderName: holderName)
    }

    /// Records whether the agent's computer answers. Set only when it
    /// changed, so an unchanged poll doesn't redraw the page.
    func setReach(_ reach: AgentPagePresentation.ComputerReach) {
        if self.reach != reach { self.reach = reach }
    }

    /// Board reads run only while the page is visible and the app is active.
    /// The Artifacts tab's reads run under the same switch, whichever tab
    /// shows, so its count and new-reply dot are at most one refresh old
    /// (`AgentArtifactsModel.refreshInterval`) without the tab being opened.
    func setPolling(_ active: Bool) {
        guard wantsPolling != active else { return }
        wantsPolling = active
        artifacts.setInView(active)
        if active {
            board?.startPolling(owner: Self.pollOwner, activity: activity)
        } else {
            board?.stopPolling(owner: Self.pollOwner)
        }
    }

    /// Only a live session has a discovery summary; the board doesn't require one.
    static func boardSummary(for row: AgentFleetRow) -> BoardSummary? {
        guard let residence = row.residence, let session = residence.session else { return nil }
        var fields: [String: Any] = ["session": session, "harness": residence.harness]
        if let name = row.displayName { fields["displayName"] = name }
        // BoardSummary's memberwise initializer is internal to its package,
        // so it is built through its decoder.
        guard let bytes = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
        return try? JSONDecoder().decode(BoardSummary.self, from: bytes)
    }

    private static func boardModel(
        for row: AgentFleetRow, client: any ManagementClient, snapshots: BoardSnapshotStore
    ) -> BoardDetailViewModel? {
        // The board model keeps every read on the phone (`BoardSnapshotStore`),
        // so the page shows the last board at once, even just after the app
        // opens.
        return BoardDetailViewModel(agentID: row.agentId, summary: boardSummary(for: row),
                                    client: client, snapshots: snapshots)
    }
}

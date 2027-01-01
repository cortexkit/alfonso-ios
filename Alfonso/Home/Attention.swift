import Foundation
import Observation
import UIKit

/// Something wrong with a paired computer that the reader may want to act on.
/// The attention list behind the title row's bell shows each one at its top.
struct ComputerProblem: Equatable, Identifiable {
    enum Kind: String, Equatable {
        /// Neither the computer's agent list nor its agents' places could be
        /// read: the agents it runs show what it last sent.
        case notAnswering
        /// The computer answers, but hasn't confirmed that this phone runs the
        /// genuine Alfonso app, so it offers none of its lists.
        case unconfirmed
        /// The computer has ended the pairing with this phone, so it answers
        /// nothing until the two are paired again.
        case unpaired
        /// The computer answers, but its asks list has never been read, so
        /// none of its asks are on show.
        case asksUnread
        /// The computer's asks list was read before and now fails, so its
        /// asks on show are the last ones received.
        case asksStale
        /// The computer answers, but its approval-card list has never been
        /// read, so none of its cards are on show.
        case approvalsUnread
        /// The computer's approval-card list was read before and now fails,
        /// so its cards on show are the last ones received.
        case approvalsStale
    }

    /// The computer's key, `ManagementClient.computerID`.
    let computerKey: String
    /// The computer's name, or `unnamed` when it has none.
    let computerName: String
    let kind: Kind
    /// When the problem was first seen; it stays the same while the problem
    /// lasts, across polls.
    var since: Date
    /// Whether the phone still shows Fonsos of this computer, as it last sent them.
    var holdsFonsos = false

    var id: String { "\(computerKey):\(kind.rawValue)" }

    /// Marks a computer that has no name. The titles have whole sentences for
    /// it. Not "your computer": the reader can pair several, some of them cloud
    /// computers.
    static let unnamed = "a computer"
    private var name: String? { computerName == Self.unnamed ? nil : computerName }

    /// The key a computer's problems are filed under: its
    /// `ManagementClient.computerID`, or, while it has none, its place in the
    /// saved list, which stays the same between polls.
    static func key(_ computerID: String?, index: Int) -> String {
        computerID ?? "computer-\(index)"
    }

    var title: String {
        switch kind {
        case .notAnswering: String(localized: .Home.bellComputerSilent(computer: name))
        case .unconfirmed: UnconfirmedAppWords.title(name)
        case .unpaired: EndedPairingWords.title(name)
        case .asksUnread: String(localized: .Home.bellUnreadAsks(computer: name))
        case .asksStale: String(localized: .Home.bellOldAsks(computer: name))
        case .approvalsUnread: String(localized: .Home.bellUnreadApprovals(computer: name))
        case .approvalsStale: String(localized: .Home.bellOldApprovals(computer: name))
        }
    }

    /// Nil when the title says it all.
    var detail: String? {
        switch kind {
        case .notAnswering: String(localized: .Home.bellComputerShowsLast)
        case .unconfirmed, .unpaired: holdsFonsos ? String(localized: .Home.bellComputerShowsLast) : nil
        case .asksUnread: String(localized: .Home.bellNoAsksShown)
        case .approvalsUnread: String(localized: .Home.bellNoApprovalsShown)
        case .asksStale, .approvalsStale: String(localized: .Home.bellShowsOld)
        }
    }

    /// The problems one poll shows. A computer whose agent list can't be read
    /// is reported as not answering, as not having confirmed this app, or as
    /// having ended the pairing, which counts most. That
    /// also explains its out-of-date asks and approval cards, so neither is
    /// reported beside it. A problem seen in the previous poll keeps the time
    /// it was first seen.
    ///
    /// `computers` are the paired computers' keys and names, in their saved
    /// order. `unreachable`, `unconfirmed`, `unpaired` and the keys of `asksStale` and
    /// `approvalsStale` are indexes into them, and so are those in `awaitsContinue`: new computers that nobody has pressed “Continue” on
    /// yet, which is no problem of theirs. Each of those two maps a
    /// computer whose list keeps failing to whether that list was read before.
    /// `holders` maps each agent to the index of the computer running it.
    static func problems(
        computers: [(key: String?, name: String)], unreachable: Set<Int>, unconfirmed: Set<Int> = [], unpaired: Set<Int> = [],
        awaitsContinue: Set<Int> = [], asksStale: [Int: Bool],
        approvalsStale: [Int: Bool], holders: [String: Int] = [:], previous: [ComputerProblem], now: Date
    ) -> [ComputerProblem] {
        let earlier = Dictionary(previous.map { ($0.id, $0.since) }, uniquingKeysWith: { first, _ in first })
        func problem(_ index: Int, _ kind: Kind) -> ComputerProblem {
            let computer = computers.indices.contains(index) ? computers[index] : nil
            let name = computer?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var found = ComputerProblem(
                computerKey: key(computer?.key, index: index),
                computerName: name.isEmpty ? unnamed : name, kind: kind, since: now)
            if let first = earlier[found.id] { found.since = first }
            return found
        }
        var found = unreachable.subtracting(unpaired).subtracting(awaitsContinue).sorted().map { problem($0, .notAnswering) }
        for (kind, indexes) in [(Kind.unconfirmed, unconfirmed.subtracting(unpaired)), (Kind.unpaired, unpaired)] {
            for index in indexes.sorted() {
                var known = problem(index, kind)
                known.holdsFonsos = holders.values.contains(index)
                found.append(known)
            }
        }
        let explained = unreachable.union(unconfirmed).union(unpaired).union(awaitsContinue)
        for (index, readBefore) in asksStale.sorted(by: { $0.key < $1.key }) where !explained.contains(index) {
            found.append(problem(index, readBefore ? .asksStale : .asksUnread))
        }
        for (index, readBefore) in approvalsStale.sorted(by: { $0.key < $1.key }) where !explained.contains(index) {
            found.append(problem(index, readBefore ? .approvalsStale : .approvalsUnread))
        }
        return found
    }
}

/// What the title row's bell opens: everything waiting on the reader, in one
/// list, with the computers that need a look at its top.
///
/// The home screen's poll fills it. The bell shows while the list has
/// anything, and its number counts only approval cards and computer
/// problems, plus unread notices. Asks already show on their agents' badges
/// in the dock, so the bell excludes them even though All counts them.
@MainActor
@Observable
final class AttentionModel {
    @ObservationIgnored var rowPlanCache = AttentionListController.PlanCache()
    @ObservationIgnored var accountDeletion: AccountDeletionCenter?
    @ObservationIgnored var newComputers: AddComputers?
    var newComputerCards: [AddComputers.Card] { newComputers?.cards ?? [] }
    var notices: NoticeStore?
    /// As the computers count them. While all of them are being marked read, the number goes with the press and not only with the
    /// computers' next count.
    var unreadNoticeCount: Int {
        get { countBeforeReading != nil && notices?.remainingUnread.isEmpty != false ? 0 : countedNotices }
        set {
            countedNotices = newValue
            if newValue != countBeforeReading { countBeforeReading = nil }
        }
    }
    private var countedNotices = 0
    private var countBeforeReading: Int?

    func readAllNotices() {
        guard let notices, !notices.isReadingAll else { return }
        countBeforeReading = countedNotices
        Task { await notices.readAll() }
    }

    var noticeNames: [String: String] = [:]
    var noticeFaces: [String: UIImage] = [:]
    /// Looks up the notice's agent only on the computer that served the notice.
    @ObservationIgnored var noticeAttachmentAgent: ((LocatedNotice) -> AgentFleetRow?)?

    func noticeFileScope(for row: LocatedNotice) -> ChatLinkScope? {
        guard let scope = notices?.attachmentScope(for: row.id) else { return nil }
        if let agent = noticeAttachmentAgent?(row) {
            scope.projectInformation = agent.projectInformation
            scope.reviewTarget = ReviewTarget(agentID: agent.agentId, agentName: agent.displayName ?? agent.agentId)
            scope.pageSession = PageSession(residence: agent.residence)
        }
        return scope
    }

    var showsMutedNotices = false
    func showNoticeList() {
        tab = .notices
        notices?.opened = nil
        showsMutedNotices = false
    }
    var tab: AttentionTab {
        didSet { defaults.set(tab.rawValue, forKey: "attention.tab") }
    }
    var askCount: Int {
        askGroups.reduce(otherAsks.count(where: \.countsAsWaiting)) { count, group in
            count + group.items.count(where: \.countsAsWaiting)
        }
    }
    var hasAsks: Bool { askGroups.contains { !$0.items.isEmpty } || !otherAsks.isEmpty }
    var allCount: Int { approvals.count + askCount + visibleProblems.count + unreadNoticeCount + newComputerCards.count }
    func count(for tab: AttentionTab, accountCount: Int = 0) -> Int {
        switch tab {
        case .all: allCount + accountCount
        case .approvals: approvals.count
        case .asks: askCount
        case .notices: unreadNoticeCount
        }
    }
    /// Computer problems from the latest poll, before hiding and muting.
    private(set) var problems: [ComputerProblem] = []
    /// Every approval card, readable or not, each naming who it is from.
    var approvals: [AgentPagePresentation.NeedsYouItem] = []
    /// Each agent's asks, under the agent; approval cards are listed above.
    var askGroups: [AgentPagePresentation.NeedsYouGroup] = []
    /// Asks no agent's page shows.
    var otherAsks: [AgentPagePresentation.NeedsYouItem] = []
    /// Agents' creatures, by agent id, for the ask groups' headings.
    var faces: [String: UIImage] = [:]
    /// The order the list shows its notes in, which the reader picks with
    /// the list's order button. Kept across launches.
    var order: AgentPagePresentation.NeedsYouOrder {
        didSet { defaults.set(order.rawValue, forKey: Self.orderKey) }
    }
    /// Whether the list is open, or about to open. Set it to false to close
    /// the list; `open()` opens it.
    var isPresented = false
    /// Counts every request to open the list. The root answers each one, so a
    /// press on the bell still works if the list went away without the root
    /// hearing of it and `isPresented` stayed true.
    private(set) var openings = 0
    @ObservationIgnored var initialRoute: AttentionRoute?
    #if DEBUG
    @ObservationIgnored var openAskForTesting: ((String) -> Void)?
    @ObservationIgnored var closePageForTesting: (() -> Void)?
    #endif
    /// Reads every computer again, for a problem's Try again. The home
    /// screen sets it.
    @ObservationIgnored var onRetry: (@MainActor () -> Void)?
    /// Shows the agent's board, for a tap on the agent's heading. The home
    /// screen sets it.
    @ObservationIgnored var onOpenAgent: (@MainActor (String) -> Void)?
    /// Closes the list and opens the page of the computer with this key. The
    /// app's router sets it.
    @ObservationIgnored var onOpenComputer: (@MainActor (String) -> Void)?

    func open() {
        isPresented = true
        openings &+= 1
    }

    /// Computers the reader hid until they answer again. A computer leaves
    /// this set the first poll it shows no problem.
    private(set) var hiddenUntilBack: Set<String> = []
    /// Computers the reader asked never to be alerted about when they're
    /// offline. Kept across launches.
    private(set) var muted: Set<String>

    private let defaults: UserDefaults
    private static let mutedKey = "attention.mutedComputers"
    private static let orderKey = "attention.order"

    init(defaults: UserDefaults = AppStores.current.settings) {
        self.defaults = defaults
        tab = defaults.string(forKey: "attention.tab").flatMap(AttentionTab.init(rawValue:)) ?? .all
        muted = Set(defaults.stringArray(forKey: Self.mutedKey) ?? [])
        order = defaults.string(forKey: Self.orderKey)
            .flatMap(AgentPagePresentation.NeedsYouOrder.init(rawValue:)) ?? .oldestFirst
        AppStores.current.storesElsewhere.add(self)
    }

    /// The approval cards as the list shows them, in the reader's order.
    var shownApprovals: [AgentPagePresentation.NeedsYouItem] {
        AgentPagePresentation.ordered(approvals, order)
    }

    /// The agents' groups as the list shows them: each group's asks, and the
    /// groups themselves, in the reader's order.
    var shownAskGroups: [AgentPagePresentation.NeedsYouGroup] {
        AgentPagePresentation.ordered(askGroups, order)
    }

    func shownAskGroups(parked: Bool) -> [AgentPagePresentation.NeedsYouGroup] {
        let groups = askGroups.compactMap { group -> AgentPagePresentation.NeedsYouGroup? in
            let items = group.items.filter { ($0.parkMark != nil) == parked }
            guard !items.isEmpty else { return nil }
            return .init(agentID: group.agentID, name: group.name, items: items)
        }
        return AgentPagePresentation.ordered(groups, order)
    }

    /// The asks no agent's page shows, as the list shows them, in the
    /// reader's order.
    var shownOtherAsks: [AgentPagePresentation.NeedsYouItem] {
        AgentPagePresentation.ordered(otherAsks, order)
    }

    func shownOtherAsks(parked: Bool) -> [AgentPagePresentation.NeedsYouItem] {
        shownOtherAsks.filter { ($0.parkMark != nil) == parked }
    }

    /// The problems the list shows: those of computers the reader neither
    /// hid nor muted.
    var visibleProblems: [ComputerProblem] {
        problems.filter { !hiddenUntilBack.contains($0.computerKey) && !muted.contains($0.computerKey) }
    }

    /// The computers whose notices couldn't be read, except those whose own card, shown or put away, already says that nothing
    /// comes from them.
    var noticeReadFailures: [String] {
        let silent = problems.filter { [.notAnswering, .unconfirmed, .unpaired].contains($0.kind) }
        return notices?.readFailureSentences(besides: Set(silent.map(\.computerKey))) ?? []
    }

    /// The bell counts approvals, computer problems and unread notices. Asks
    /// already badge their agents in the dock, so unlike All they stay out.
    var badgeCount: Int {
        approvals.count + visibleProblems.count + unreadNoticeCount + newComputerCards.count + (accountDeletion?.pending == nil ? 0 : 1)
    }

    /// Whether the list has anything, which is when the bell shows.
    var hasAnything: Bool {
        !visibleProblems.isEmpty || !approvals.isEmpty || !askGroups.isEmpty || !otherAsks.isEmpty
            || unreadNoticeCount > 0 || notices?.notices.isEmpty == false
            || notices?.mutes.isEmpty == false
            || !noticeReadFailures.isEmpty
            || accountDeletion?.pending != nil || !newComputerCards.isEmpty
    }

    /// Takes one poll's problems. A computer hidden until it's back alerts
    /// again once a poll shows no problem for it, or finds that it's back but
    /// hasn't confirmed this app. One that has ended the pairing won't be back
    /// by itself, so hiding it doesn't silence that either.
    func update(problems: [ComputerProblem]) {
        let troubled = Set(problems.filter { $0.kind != .unconfirmed && $0.kind != .unpaired }.map(\.computerKey))
        hiddenUntilBack.formIntersection(troubled)
        self.problems = problems
    }

    func hideUntilBack(_ computerKey: String) {
        hiddenUntilBack.insert(computerKey)
    }

    /// The bell outlives the account it was opened under.
    func forgetAccount() {
        hiddenUntilBack = []
        muted = []
        defaults.removeObject(forKey: Self.mutedKey)
    }

    func setMuted(_ isMuted: Bool, computerKey: String) {
        if isMuted { muted.insert(computerKey) } else { muted.remove(computerKey) }
        defaults.set(muted.sorted(), forKey: Self.mutedKey)
    }
}

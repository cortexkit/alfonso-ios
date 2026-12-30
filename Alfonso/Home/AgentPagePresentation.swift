import SubcChatAskSupport
import SignedKit
import UIKit

/// The rules behind the agent page of the home screen (`Alfonso/Home/`), kept
/// apart from the views so they can be tested without rendering anything.
///
/// The reader moves between agents by dragging along the row of avatars at
/// the bottom of the screen and reads each agent's page at a glance. So every
/// agent shows the same blocks in the same order: header, what needs the
/// reader, the board's thread lanes, and delegated work. These functions
/// decide what each block says and which lanes come first. They never invent
/// a value that the agent's directory row (`AgentFleetRow`) or its board does
/// not carry.
enum AgentPagePresentation {

    /// Places each waiting request once, before any page, badge or bell group
    /// reads it. Session fallback can name several agents sharing a session.
    struct AttentionIndex {
        let fleetAgentIDs: Set<String>
        let parkedAsks: [String: AskParkMark]
        var asksByAgent: [String: [AskRequest]] = [:]
        var consentsByAgent: [String: [ElicitationRecord]] = [:]
        var unreadableAsksByAgent: [String: [(Int, UnreadableAskRow)]] = [:]
        var unreadableConsentsByAgent: [String: [(Int, UnreadableElicitationRow)]] = [:]
        var unplacedAsks: [AskRequest] = []
        var unplacedConsents: [ElicitationRecord] = []
        var unplacedUnreadableAsks: [UnreadableAskRow] = []
        var unplacedUnreadableConsents: [UnreadableElicitationRow] = []

        init(rows: [AgentFleetRow], asks: [AskRequest], consents: [ElicitationRecord],
             unreadableAsks: [UnreadableAskRow] = [],
             unreadableConsents: [UnreadableElicitationRow] = [],
             didVisitRequest: () -> Void = {}) {
            fleetAgentIDs = Set(rows.map(\.agentId))
            parkedAsks = Dictionary(asks.compactMap { ask in
                ask.appParkMark.map { (ask.requestID, $0) }
            }, uniquingKeysWith: { first, _ in first })
            var sessions: [String: Set<String>] = [:]
            for row in rows {
                if let session = row.residence?.session { sessions[session, default: []].insert(row.agentId) }
            }
            func owners(head: String?, session: String?) -> Set<String> {
                if let head, !head.isEmpty { return fleetAgentIDs.contains(head) ? [head] : [] }
                return session.flatMap { sessions[$0] } ?? []
            }
            for ask in asks {
                didVisitRequest()
                let placed: Set<String>
                if let asker = ask.askerAgentID, fleetAgentIDs.contains(asker) { placed = [asker] }
                else { placed = owners(head: ask.headAgentId, session: ask.askerSessionID) }
                if placed.isEmpty { unplacedAsks.append(ask) }
                for id in placed { asksByAgent[id, default: []].append(ask) }
            }
            for record in consents {
                didVisitRequest()
                guard record.isPending else { continue }
                let placed = owners(head: record.subject.headAgentID, session: nil)
                if placed.isEmpty { unplacedConsents.append(record) }
                for id in placed { consentsByAgent[id, default: []].append(record) }
            }
            for (offset, row) in unreadableAsks.enumerated() {
                didVisitRequest()
                let placed = owners(head: row.headAgentID, session: row.askerSessionID)
                if placed.isEmpty { unplacedUnreadableAsks.append(row) }
                for id in placed { unreadableAsksByAgent[id, default: []].append((offset, row)) }
            }
            for (offset, row) in unreadableConsents.enumerated() {
                didVisitRequest()
                let placed = owners(head: row.headAgentID, session: nil)
                if placed.isEmpty { unplacedUnreadableConsents.append(row) }
                for id in placed { unreadableConsentsByAgent[id, default: []].append((offset, row)) }
            }
        }

        /// `approvals` has the notes for all cards of the index, from `pageApprovals`.
        @MainActor
        func needsYou(agentID: String, approvals: [String: NeedsYouItem]) -> [NeedsYouItem]? {
            let items = (asksByAgent[agentID] ?? []).map { note(for: $0, mark: parkedAsks[$0.requestID]) }
                + (consentsByAgent[agentID] ?? []).compactMap { approvals[$0.id] }
                + (unreadableAsksByAgent[agentID] ?? []).map { note(forUnreadable: $0.1, at: $0.0) }
                + (unreadableConsentsByAgent[agentID] ?? []).compactMap { approvals[unreadableApprovalID($0.1, at: $0.0)] }
            return items.isEmpty ? nil : ordered(items)
        }
    }

    // MARK: Header

    /// Where the agent stands, in a few words, and how the dot beside them is
    /// drawn.
    struct StateLine: Equatable {
        enum Tone: Equatable {
            /// Generating or taking turns: the dot breathes in the agent's colour.
            case working
            /// Running but not working right now.
            case quiet
            /// Not running, not answering, not confirmed, unpaired, or status unknown.
            case away
            /// A chat start failed.
            case fault
        }

        let text: String
        let tone: Tone
    }

    /// What a computer that isn't answering says, on its agents' pages and on
    /// the Computers page: "Not answering", with when it last answered once
    /// that was ninety seconds ago or more. A shorter age reads as "now", and
    /// "last seen now" would only restate "not answering".
    static func notAnsweringText(lastAnswered: Date?, now: Date) -> String {
        guard let last = lastAnswered, now.timeIntervalSince(last) >= 90 else { return String(localized: .Home.computerNotAnswering) }
        let ms = Int64(last.timeIntervalSince1970 * 1_000)
        return String(localized: .Home.computerNotAnsweringSince(age: BoardTime.relative(ms, now: now)))
    }

    /// One line saying where the agent stands. The agent directory can place
    /// the agent on a computer even when that computer hasn't reported
    /// whether the agent is running.
    ///
    /// Prefrontal reports whether the agent's head is in a turn (`activity`) and
    /// when that began (`activityAtMs`). A busy agent reads "Working". An idle
    /// one reads "Idle", with how long ago its last turn ended. A turn that
    /// stands still, such as at its account's usage limit, reads "Paused".
    /// When prefrontal can't say, because it doesn't report
    /// activity or has restarted since the agent's last turn, the board's
    /// status words stand in with no time: the row's other time,
    /// `latestActivityMs`, is when the agent last asked or posted a status,
    /// not when it last worked.
    ///
    /// When the computer running the agent isn't answering, the row is only
    /// what that computer last sent, so the line says that instead, with when
    /// the computer last answered if it did since the app started. A computer
    /// that hasn't confirmed this app, or has ended the pairing, leaves the
    /// row just as old, and the line names that reason.
    static func stateLine(
        for row: AgentFleetRow, now: Date, reach: ComputerReach = .answering, holderName: String? = nil,
        showingChatStart: Bool = true
    ) -> StateLine {
        if case let .silent(lastAnswered) = reach {
            return StateLine(text: notAnsweringText(lastAnswered: lastAnswered, now: now), tone: .away)
        }
        if reach == .unconfirmed { return StateLine(text: UnconfirmedAppWords.state, tone: .away) }
        if reach == .unpaired { return StateLine(text: EndedPairingWords.state, tone: .away) }
        if let move = row.harnessMove {
            return StateLine(text: HarnessMoveWords.moving(to: move.to.harness), tone: .quiet)
        }
        if let move = row.computerMove { return StateLine(text: FonsoMoveWords.state(move), tone: .quiet) }
        if showingChatStart, let status = row.chatStartStatus {
            switch status.state {
            case .failed where status.admissionReason != nil: return StateLine(text: String(localized: .Home.standingNoMessages), tone: .fault)
            case .waiting where status.admissionReason != nil: return StateLine(text: String(localized: .Home.standingNoMessagesYet), tone: .quiet)
            case .failed: return StateLine(text: String(localized: .Home.standingChatFailed), tone: .fault)
            case .waiting:
                return StateLine(text: status.waitsForAPermission ? String(localized: .Home.standingChatPermission) : String(localized: .Home.standingChatStarting), tone: .quiet)
            }
        }
        switch row.state {
        case .unknown:
            if let holderName { return StateLine(text: String(localized: .Home.standingElsewhere(computer: holderName)), tone: .away) }
            return StateLine(text: String(localized: .Home.standingUnknown), tone: .away)
        case .notRunning:
            guard let release = row.releasedHere else {
                return StateLine(text: String(localized: .Home.standingNotRunning), tone: .away)
            }
            let age = BoardTime.relative(release.atMs, now: now)
            return StateLine(text: String(localized: release.hasMoved ? .Home.standingMoved(age: age) : .Home.standingNotRunningSince(age: age)), tone: .away)
        case .running:
            break
        }
        if row.saysStoppedByError { return StateLine(text: String(localized: .Home.standingStoppedByError), tone: .fault) }
        switch row.activityNow {
        case "paused":
            let next = row.paused?.nextTryMs.map { Date(timeIntervalSince1970: Double($0) / 1_000) }
            guard let next, next > now else { return StateLine(text: String(localized: .Home.standingPaused), tone: .quiet) }
            return StateLine(text: String(localized: .Home.standingPausedUntil(time: SentenceValues(now: now).moment(next))), tone: .quiet)
        case "busy":
            return StateLine(text: String(localized: .Home.standingWorking), tone: .working)
        case "idle":
            guard let ended = row.activityAtMs else { return StateLine(text: String(localized: .Home.standingIdle), tone: .quiet) }
            return StateLine(text: String(localized: .Home.standingIdleSince(age: BoardTime.relative(ended, now: now))), tone: .quiet)
        default:
            switch row.board?.statusState {
            case "working": return StateLine(text: String(localized: .Home.standingWorking), tone: .working)
            case "blocked": return StateLine(text: String(localized: .Home.standingBlocked), tone: .quiet)
            default: return StateLine(text: String(localized: .Home.standingIdle), tone: .quiet)
            }
        }
    }

    /// Whether the computer running an agent tells the phone about it.
    enum ComputerReach: Equatable {
        case answering
        /// Not answering. `lastAnswered` is when it last answered since the
        /// app started, nil when it hasn't.
        case silent(lastAnswered: Date?)
        /// Answers, but hasn't confirmed this app, so it tells the phone
        /// nothing about the agent.
        case unconfirmed
        /// Has ended the pairing with this phone, so it answers nothing.
        case unpaired
    }

    /// An age without its "ago": "now", "25m", "3h", "2d".
    static func compactAge(_ epochMs: Int64, now: Date) -> String {
        BoardTime.age(epochMs, now: now)
    }

    /// A wall-clock point in the shortest form that is still unambiguous: the
    /// time alone today, the weekday and time within the past week, and the
    /// date beyond that.
    static func clockText(
        _ epochMs: Int64, now: Date, calendar: Calendar, locale: Locale,
        formatters: ClockFormatters? = nil
    ) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(epochMs) / 1_000)
        let template: String
        let startOfToday = calendar.startOfDay(for: now)
        if date >= startOfToday {
            template = "jmm"
        } else if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday),
                  date >= weekAgo {
            template = "EEEjmm"
        } else {
            template = "dMMM"
        }
        return (formatters ?? clockFormatters).string(from: date, template: template, calendar: calendar, locale: locale)
    }

    private static let clockFormatters = ClockFormatters()

    /// Formatting is synchronous and can be requested off the main actor.
    /// The lock protects both the cache and each formatter's use.
    final class ClockFormatters: @unchecked Sendable {
        private struct Key: Hashable {
            let calendar: Calendar
            let locale: Locale
            let timeZone: TimeZone
            let template: String
        }
        private let lock = NSLock()
        private var held: [Key: DateFormatter] = [:]

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return held.count
        }

        func string(from date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
            lock.lock()
            defer { lock.unlock() }
            let key = Key(calendar: calendar, locale: locale, timeZone: calendar.timeZone, template: template)
            let formatter: DateFormatter
            if let cached = held[key] { formatter = cached }
            else {
                formatter = DateFormatter()
                formatter.locale = locale
                formatter.calendar = calendar
                formatter.timeZone = calendar.timeZone
                formatter.setLocalizedDateFormatFromTemplate(template)
                held[key] = formatter
            }
            return formatter.string(from: date)
        }
    }

    /// The project shown on the agent's page. A project with no display name
    /// falls back to the last component of its root folder. The full path says
    /// nothing useful to the reader and is long.
    static func projectName(for row: AgentFleetRow) -> String? {
        if let name = row.project?.name, !name.isEmpty { return name }
        guard let root = row.project?.canonicalRoot, !root.isEmpty else { return nil }
        let leaf = ComputerPath(root).parts.last.map(String.init)
        return leaf?.isEmpty == false ? leaf : nil
    }

    /// One part of where an agent works, as the details page's header shows
    /// it: a symbol and a name, with a label spoken in its place.
    struct PlaceItem: Equatable {
        let label: String
        let symbol: String
        let value: String
    }

    /// Where the agent works, as the details page's header shows it under the
    /// state line: its project, then the computer running it, each only when
    /// known. The shell gives a computer only once two or more are paired,
    /// since with one there is nothing to tell apart. Empty when neither is
    /// known.
    static func placeItems(project: String?, computer: String?) -> [PlaceItem] {
        var items: [PlaceItem] = []
        if let project { items.append(PlaceItem(label: String(localized: .Home.placeProject), symbol: "folder", value: project)) }
        if let computer {
            items.append(PlaceItem(label: String(localized: .Home.placeComputer), symbol: "desktopcomputer", value: computer))
        }
        return items
    }

    /// The board's status line in the agent's own words. The fleet row carries
    /// the newest one on every poll, so it is preferred; the board's own status
    /// block covers a fleet row that has none yet.
    static func statusText(row: AgentFleetRow, board: BoardStatePresentation?) -> String? {
        if let text = row.board?.statusText, !text.isEmpty { return text }
        guard let block = latestStatusBlock(board),
              case let .status(props) = block.props,
              let text = props.text, !text.isEmpty
        else { return nil }
        return text
    }

    static func emptyBoardText(for row: AgentFleetRow, holderName: String? = nil) -> String {
        // Unread is not empty: the quiet line under the bubble says why, so the
        // bubble itself only holds the place.
        if row.unavailableGroups.contains("board") { return String(localized: .Home.speechUnreadable) }
        if row.state == .unknown, let holderName { return String(localized: .Home.speechNotFrom(computer: holderName)) }
        return String(localized: .Home.speechNothing)
    }

    /// Combine failed groups so the page has one quiet note, not a warning for
    /// each group. Unknown future names do not make readable groups look failed.
    static func unavailableNote(
        for row: AgentFleetRow, computerName: String?, groups shown: [String] = ["board", "asks", "work"]
    ) -> String? {
        let groups = shown.filter { row.unavailableGroups.contains($0) }
        guard !groups.isEmpty else { return nil }
        let names = groups.map(partName)
        let parts = names.count == 1 ? names[0]
            : String(localized: .Home.listTwo(first: names.dropLast().joined(separator: ", "), second: names[names.count - 1]))
        let computer = computerName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(localized: .Home.notReadFrom(parts: parts, computer: computer.flatMap { $0.isEmpty ? nil : $0 }))
    }

    private static func partName(_ group: String) -> String {
        switch group {
        case "board": String(localized: .Home.partBoard)
        case "asks": String(localized: .Home.partAsks)
        case "work": String(localized: .Home.partWork)
        default: group
        }
    }

    /// What the agent says its current status is waiting on: the `waits` the
    /// agent attached to the newest status post on its board.
    static func statusWaits(board: BoardStatePresentation?) -> [BoardStatusWait] {
        guard let board, let block = latestStatusBlock(board) else { return [] }
        return board.waits(for: block)
    }

    /// The board posts blocks oldest first, so the last status block is the
    /// one the agent wrote most recently.
    private static func latestStatusBlock(_ board: BoardStatePresentation?) -> BoardBlock? {
        board?.blocks.last { block in
            if case .status = block.props { return true }
            return false
        }
    }

    // MARK: Asks and consent cards waiting on the reader

    /// One pending question for the reader: an ask or a consent card.
    struct NeedsYouItem: Equatable, Identifiable {
        enum Source: Equatable {
            case ask(requestID: String)
            /// A consent card, by the phone's key for it (`ElicitationRecord.id`),
            /// which tells apart two paired computers' cards that share an id.
            case consent(cardKey: String)
            /// An ask or a consent card this version of the app couldn't read.
            /// There is no record behind it to open, so its note says so and
            /// can't be tapped. `key` keeps it apart from the other notes.
            case unreadable(key: String)
        }

        let source: Source
        let question: String
        let options: [String]
        /// Whether the agent's call is paused until this is answered. Only a
        /// true value is drawn, as a "blocking" mark: labelling every other
        /// item "not blocking" would bury the one that matters.
        let isBlocking: Bool
        let isHardToUndo: Bool
        /// When it was raised, for ordering. Absent when the record has no time.
        let raisedAtMs: Int64?
        /// A line above the question naming who the item is from, such as
        /// "Basal asks", for the Needs you page, where notes from several
        /// agents and modules sit together. Nil on an agent's own page, whose
        /// notes are all that agent's. A bell approval uses its page's fallback.
        var byline: String? = nil
        var parkMark: AskParkMark? = nil
        /// What the Fonso did with the question's documents since the person last looked at them, such as "Ada answered your notes".
        var news: PermissionText? = nil
        /// The Fonso that a bell approval's line names, when this phone knows it.
        var creature: UIImage? = nil
        var approvalSymbol: String? = nil
        var approvalExpiry: Int64? = nil
        var approvalQuestion: ApprovalQuestion? = nil
        /// The label of a card's temporary preview, such as "Draft", shown as
        /// a tag. The note never carries the text or its size: the text is
        /// shown only on the card's own page while it is open.
        var previewLabel: String? = nil

        /// Whether it's an approval card. Its line is shown as it's written, because a name in it could look like a link.
        var isApproval: Bool {
            switch source {
            case .ask: false
            case .consent: true
            case let .unreadable(key): key.hasPrefix("consent:")
            }
        }

        var countsAsWaiting: Bool { parkMark == nil }
        var showsTag: Bool { !countsAsWaiting || isBlocking || isHardToUndo || previewLabel != nil }

        var id: String {
            switch source {
            case let .ask(requestID): return "ask:" + requestID
            case let .consent(cardKey): return "consent:" + cardKey
            case let .unreadable(key): return "unreadable:" + key
            }
        }

        /// Whether there is a record behind the note to open.
        var opens: Bool {
            if case .unreadable = source { return false }
            return true
        }
    }

    /// The note's words for an unreadable ask whose question couldn't be
    /// salvaged either.
    static let unreadableAskQuestion = String(localized: .Home.bellUnreadableAsk)
    /// The same for an unreadable consent card.
    static let unreadableConsentQuestion = String(localized: .Home.bellUnreadableApproval)
    /// What the reader can do about a note that can't be opened here.
    static let unreadableAdvice = String(localized: .Home.bellUnreadableDo)

    /// Whether an ask belongs to the agent `agentID`, whose session is
    /// `session` while it runs and nil while it doesn't.
    ///
    /// An ask's `askerAgentID` names its fleet agent even while that agent has
    /// no session. When that id is absent or unknown to the fleet, the older
    /// rule applies: a worker's `headAgentId` first, then the asking session.
    /// Pass the whole fleet's ids, before filtering, so an ask cannot also
    /// appear on another agent's page by session. With no fleet supplied,
    /// only the agent being checked is known. Placement confers no authority.
    static func ask(
        _ ask: AskRequest, belongsTo agentID: String, session: String?,
        fleetAgentIDs: Set<String> = []
    ) -> Bool {
        if let asker = ask.askerAgentID, asker == agentID || fleetAgentIDs.contains(asker) {
            return asker == agentID
        }
        if let head = ask.headAgentId, !head.isEmpty { return head == agentID }
        guard let session else { return false }
        return ask.askerSessionID == session
    }

    /// Whether a pending consent card belongs to an agent: cards name their
    /// agent directly.
    static func consent(_ record: ElicitationRecord, belongsTo agentID: String) -> Bool {
        record.isPending && record.subject.headAgentID == agentID
    }

    /// Whether an ask this app couldn't read belongs to an agent. It follows
    /// the rule for readable asks, using the fields that could still be read
    /// from it: an ask naming a lead agent belongs to that agent, and any
    /// other ask belongs to the agent whose running session asked it. An ask
    /// with neither field readable belongs to no agent; the Needs you page
    /// lists it.
    static func unreadableAsk(
        _ row: UnreadableAskRow, belongsTo agentID: String, session: String?
    ) -> Bool {
        if let head = row.headAgentID, !head.isEmpty { return head == agentID }
        guard let session, let asker = row.askerSessionID else { return false }
        return asker == session
    }

    /// Whether a consent card this app couldn't read belongs to an agent: the
    /// agent it names, when that could be salvaged. The card came from the
    /// pending list, so it is pending.
    static func unreadableConsent(_ row: UnreadableElicitationRow, belongsTo agentID: String) -> Bool {
        row.headAgentID == agentID
    }

    /// The unreadable asks and consent cards that no agent's page shows: an
    /// ask with neither a lead agent nor an asking session readable, a card
    /// with no agent readable, and any whose agent isn't in the dock. The
    /// Needs you page lists them, so each one is shown somewhere.
    static func unplacedUnreadable(
        rows: [AgentFleetRow], asks: [UnreadableAskRow], consents: [UnreadableElicitationRow]
    ) -> (asks: [UnreadableAskRow], consents: [UnreadableElicitationRow]) {
        let index = AttentionIndex(rows: rows, asks: [], consents: [],
                                   unreadableAsks: asks, unreadableConsents: consents)
        return (index.unplacedUnreadableAsks, index.unplacedUnreadableConsents)
    }

    /// The asks and consent cards waiting on the person using the app that
    /// no agent's page shows, found by the same rules the pages use: an ask
    /// whose lead agent isn't in the dock (the row of agents along the bottom
    /// of the home screen), an ask from a session no agent in the dock runs,
    /// and a pending card naming no agent in the dock, or none at all, such
    /// as a flow approval raised by a module on the paired computer. The
    /// menu's "Needs you" row lists these, so each one is shown somewhere.
    static func unplaced(
        rows: [AgentFleetRow], asks: [AskRequest], consents: [ElicitationRecord]
    ) -> (asks: [AskRequest], consents: [ElicitationRecord]) {
        let index = AttentionIndex(rows: rows, asks: asks, consents: consents)
        return (index.unplacedAsks, index.unplacedConsents)
    }

    /// The asks and consent cards this agent's page shows at its top, under
    /// "Needs you", or nil when there are none. Nil rather than an empty list
    /// so the page can't draw that heading over nothing: with nothing waiting,
    /// the block takes no space and the board's lanes move up.
    ///
    /// Asks belong by `ask(_:belongsTo:session:fleetAgentIDs:)`, the rule shared
    /// with the dock's badge; consent cards name their agent directly.
    /// Blocking items, which stop the agent until they are answered, come
    /// first, then the longest-waiting. Asks and cards this app couldn't read are listed too,
    /// last, because something still waits on the reader; their notes can't
    /// be opened.
    ///
    /// Main-actor bound because the rules for "blocking" and "hard to undo",
    /// shared with the ask detail screen, are declared on `AskDetailView`.
    @MainActor
    static func needsYou(
        agentID: String, session: String?,
        asks: [AskRequest], consents: [ElicitationRecord],
        unreadableAsks: [UnreadableAskRow] = [],
        unreadableConsents: [UnreadableElicitationRow] = [],
        fleetAgentIDs: Set<String> = []
    ) -> [NeedsYouItem]? {
        // An unreadable row is keyed by its position in the list the computer
        // returned, so its index is taken before the agent's rows are picked.
        let approvals = pageApprovals(consents: consents, unreadable: unreadableConsents)
        let items = asks.filter {
            Self.ask($0, belongsTo: agentID, session: session, fleetAgentIDs: fleetAgentIDs)
        }.map { note(for: $0, mark: $0.appParkMark) }
            + consents.filter { Self.consent($0, belongsTo: agentID) }.compactMap { approvals[$0.id] }
            + unreadableAsks.enumerated()
                .filter { Self.unreadableAsk($0.element, belongsTo: agentID, session: session) }
                .map { note(forUnreadable: $0.element, at: $0.offset) }
            + unreadableConsents.enumerated()
                .filter { Self.unreadableConsent($0.element, belongsTo: agentID) }
                .compactMap { approvals[unreadableApprovalID($0.element, at: $0.offset)] }
        guard !items.isEmpty else { return nil }
        return ordered(items)
    }

    /// One agent's notes on the Needs you page, under its creature and name.
    struct NeedsYouGroup: Equatable, Identifiable {
        let agentID: String
        let name: String
        /// The notes the agent's own page shows, in that page's order.
        let items: [NeedsYouItem]

        var id: String { agentID }
    }

    /// Every agent in `rows` with asks or approval cards waiting on the
    /// reader, each with the notes its own page shows, for the Needs you
    /// page. Agents with nothing waiting are left out, and an agent listed
    /// twice, as by two computers, is grouped once. A group whose first note
    /// is blocking, its agent's call paused until the reader answers it, comes
    /// first, then the group whose first note has waited longest, as notes are
    /// ordered on a page.
    @MainActor
    static func needsYouGroups(
        rows: [AgentFleetRow], asks: [AskRequest], consents: [ElicitationRecord],
        unreadableAsks: [UnreadableAskRow] = [],
        unreadableConsents: [UnreadableElicitationRow] = [],
        didVisitRequest: () -> Void = {}
    ) -> [NeedsYouGroup] {
        let index = AttentionIndex(rows: rows, asks: asks, consents: consents,
                                   unreadableAsks: unreadableAsks, unreadableConsents: unreadableConsents,
                                   didVisitRequest: didVisitRequest)
        let approvals = pageApprovals(consents: consents, unreadable: unreadableConsents)
        let groups = HomeFleetAssembler.uniqueByAgent(rows).compactMap { row -> NeedsYouGroup? in
            guard let items = index.needsYou(agentID: row.agentId, approvals: approvals)
            else { return nil }
            return NeedsYouGroup(agentID: row.agentId, name: row.displayName ?? String(localized: .Home.fonso), items: items)
        }
        return ordered(groups, .oldestFirst)
    }

    /// The approval cards for the attention list: every card, readable or
    /// not, each naming who it is from, since cards from every agent and
    /// module sit together there. Blocking cards first, then the longest
    /// waiting.
    @MainActor
    static func attentionApprovals(
        consents: [ElicitationRecord], unreadable: [UnreadableElicitationRow],
        directory: AgentCreatureDirectory = .shared, members: SecretVaultMembers = .init(memberIDs: []),
        computerNames: [String] = [], facts: [Int: ApprovalGlance.Facts]? = nil, cache: ApprovalGlanceCache = ApprovalGlanceCache()
    ) -> [NeedsYouItem] {
        ordered(approvalRows(consents: consents, unreadable: unreadable, directory: directory, members: members, computerNames: computerNames,
                             facts: facts, cache: cache, onFonsosPage: false))
    }

    /// The same cards for the pages of their Fonsos, by the key of their record. The page already says whose it is, and it doesn't show the time left.
    @MainActor
    static func pageApprovals(
        consents: [ElicitationRecord], unreadable: [UnreadableElicitationRow],
        directory: AgentCreatureDirectory = .shared, members: SecretVaultMembers = .init(memberIDs: []),
        computerNames: [String] = [], facts: [Int: ApprovalGlance.Facts]? = nil, cache: ApprovalGlanceCache = ApprovalGlanceCache()
    ) -> [String: NeedsYouItem] {
        let rows = approvalRows(consents: consents, unreadable: unreadable, directory: directory, members: members, computerNames: computerNames,
                                facts: facts, cache: cache, onFonsosPage: true)
        return Dictionary(rows.compactMap { row in
            switch row.source {
            case let .consent(key), let .unreadable(key): (key, row)
            case .ask: nil
            }
        }, uniquingKeysWith: { first, _ in first })
    }

    @MainActor
    private static func approvalRows(
        consents: [ElicitationRecord], unreadable: [UnreadableElicitationRow], directory: AgentCreatureDirectory, members: SecretVaultMembers,
        computerNames: [String], facts: [Int: ApprovalGlance.Facts]?, cache: ApprovalGlanceCache, onFonsosPage: Bool
    ) -> [NeedsYouItem] {
        let facts = facts ?? approvalFacts(members: members, computerNames: computerNames, directory: directory,
                                         sources: Set(consents.map(\.computer) + unreadable.map(\.computer)))
        cache.know(facts)
        let showsComputer = max(computerNames.count, facts.count) > 1
        let now = AppApprovalHands.moment()
        func summary(_ glance: ApprovalGlance?, expiry: Int64?)
            -> (asker: String?, title: String, question: ApprovalQuestion?, expiresAtMs: Int64?) {
            guard let glance else { return (nil, unreadableConsentQuestion, nil, expiry) }
            let summary = ElicitationScreen.attentionSummary(glance, outerExpiry: expiry, showsComputer: showsComputer, now: now)
            return (summary.asker, summary.title, summary.question, summary.expiresAtMs)
        }
        let readable = consents.map { record in
            let glance = cache.glance(id: record.id, computer: record.computer, card: record.served?.json)
            let summary = summary(glance, expiry: record.expiresAtMs)
            var item = note(for: record, question: summary.title, includesFiledDetail: glance?.protected == false)
            item.approvalQuestion = summary.question
            if onFonsosPage { return item }
            item.byline = summary.asker
            item.creature = glance.flatMap { ElicitationScreen.attentionCreature($0, directory: directory) }
            item.approvalExpiry = summary.expiresAtMs
            return item
        }
        let unopenable = unreadable.enumerated().map { index, row in
            let id = unreadableApprovalID(row, at: index)
            let glance = cache.glance(id: id, computer: row.computer, card: row.card)
            let summary = summary(glance, expiry: row.expiresAtMs)
            var item = NeedsYouItem(source: .unreadable(key: id), question: summary.title, options: [],
                                   isBlocking: false, isHardToUndo: false, raisedAtMs: nil)
            item.approvalQuestion = summary.question
            if onFonsosPage { return item }
            item.byline = summary.asker
            item.creature = glance.flatMap { ElicitationScreen.attentionCreature($0, directory: directory) }
            item.approvalExpiry = summary.expiresAtMs
            return item
        }
        cache.retain(Set(consents.map(\.id) + unreadable.enumerated().map { unreadableApprovalID($0.element, at: $0.offset) }))
        return readable + unopenable
    }

    @MainActor
    private static func approvalFacts(members: SecretVaultMembers, computerNames: [String], directory: AgentCreatureDirectory,
                                      sources: Set<Int>) -> [Int: ApprovalGlance.Facts] {
        guard !sources.isEmpty else { return [:] }
        let names = ApprovalDesk.Names(computers: Dictionary(uniqueKeysWithValues: computerNames.enumerated().map { (String($0.offset), $0.element) }),
                                       fonsos: directory.namesByAgentID)
        let vaultIDs = Dictionary(uniqueKeysWithValues: members.memberIDs.enumerated().compactMap { index, id in id.map { (String(index), $0) } })
        let keys = (0..<max(computerNames.count, members.memberIDs.count)).map(String.init)
        let app = ApprovalDesk.appWords(names, vaultIDs: vaultIDs, computerKeys: keys)
        return Dictionary(uniqueKeysWithValues: sources.map { index in
            let rules = ApprovalDesk.ruleNames(for: String(index), names: names, vaultIDs: vaultIDs, computerKeys: keys)
            return (index, ApprovalGlance.Facts(names: rules, app: app))
        })
    }

    /// The asks for the attention list's "Other requests": those no agent's
    /// page shows, readable or not. Their approval cards are in the list's
    /// approvals section instead.
    @MainActor
    static func otherAsks(asks: [AskRequest], unreadable: [UnreadableAskRow]) -> [NeedsYouItem] {
        ordered(asks.map { note(for: $0, mark: $0.appParkMark) }
            + unreadable.enumerated().map { note(forUnreadable: $0.element, at: $0.offset) })
    }

    @MainActor
    private static func note(for ask: AskRequest, mark: AskParkMark?) -> NeedsYouItem {
        NeedsYouItem(
            source: .ask(requestID: ask.requestID),
            question: ask.question,
            options: (ask.options ?? []).map(\.label),
            isBlocking: AskDetailView.isBlocking(ask),
            isHardToUndo: AskDetailView.isHardToUndo(ask),
            raisedAtMs: ask.askedAt, parkMark: mark, news: ReviewServices.shared.news.lines(for: ask).row)
    }

    /// `question` is worded from the signed parts of a card. The card's other text is unsigned, so a protected card shows none of it:
    /// `includesFiledDetail` is false for those.
    private static func note(for record: ElicitationRecord, question: String, includesFiledDetail: Bool) -> NeedsYouItem {
        if record.isRecoveryPasskeyPhone {
            let statement = record.recoveryPasskeyPhone
            return NeedsYouItem(source: .consent(cardKey: record.id), question: question,
                                options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: statement?.issuedAtMillis,
                                approvalSymbol: RecoveryPasskeyPhoneCard.symbol, approvalExpiry: statement?.expiresAtMillis)
        }
        return NeedsYouItem(
            source: .consent(cardKey: record.id),
            question: question,
            options: includesFiledDetail ? record.offeredLabels : [],
            // `blockUntilMs` is set only while the agent's tool call is still
            // paused waiting for this answer.
            isBlocking: record.blockUntilMs != nil,
            // Consent cards carry no reversibility score. Their producer marks
            // a request whose effect could do lasting harm with
            // `materialDamage`, so that flag stands in for "hard to undo".
            isHardToUndo: record.materialDamage == true,
            raisedAtMs: record.createdAtMs,
            byline: includesFiledDetail && record.isSandboxEscape ? record.askingSession ?? SandboxEscapeCard.agentLine(record.subject) : nil,
            previewLabel: includesFiledDetail ? record.transientPreview?.label : nil)
    }

    /// Unreadable asks and cards carry no time they were raised, so they sort
    /// after every readable item. One whose id couldn't be read is keyed by
    /// `index`, its position in its list, so two such rows never share a key.
    private static func note(forUnreadable row: UnreadableAskRow, at index: Int) -> NeedsYouItem {
        NeedsYouItem(
            source: .unreadable(key: "ask:" + (row.requestID ?? "#\(index)")),
            question: row.question ?? Self.unreadableAskQuestion,
            options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: nil)
    }

    private static func unreadableApprovalID(_ row: UnreadableElicitationRow, at index: Int) -> String {
        "consent:" + (row.elicitationID == nil ? "#\(index)" : row.id)
    }

    /// The order the bell's list shows its notes in, chosen by the reader.
    /// Either way, a note that stops its agent comes first and a note with no
    /// time comes last; the choice flips only the order by time. An agent's
    /// own page always shows the longest-waiting first.
    enum NeedsYouOrder: String, CaseIterable {
        case oldestFirst
        case newestFirst

        var title: String {
            switch self {
            case .oldestFirst: String(localized: .Home.bellOldestFirst)
            case .newestFirst: String(localized: .Home.bellNewestFirst)
            }
        }
    }

    /// Items that stop their agent first, then by when they were raised, the
    /// longest-waiting first unless `order` puts the newest first; items with
    /// no time keep their order after all the others.
    static func ordered(_ items: [NeedsYouItem], _ order: NeedsYouOrder = .oldestFirst) -> [NeedsYouItem] {
        items.enumerated().sorted { left, right in
            comesFirst(left.element, right.element, order) ?? (left.offset < right.offset)
        }.map(\.element)
    }

    /// Each group's notes in `order`, and the groups ranked by their first
    /// notes the same way, so the agent whose first note is most pressing
    /// comes first. A group with no notes goes last.
    static func ordered(_ groups: [NeedsYouGroup], _ order: NeedsYouOrder) -> [NeedsYouGroup] {
        let reordered = groups.map {
            NeedsYouGroup(agentID: $0.agentID, name: $0.name, items: ordered($0.items, order))
        }
        return reordered.enumerated().sorted { left, right in
            switch (left.element.items.first, right.element.items.first) {
            case let (first?, other?): return comesFirst(first, other, order) ?? (left.offset < right.offset)
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return left.offset < right.offset
            }
        }.map(\.element)
    }

    /// Whether `item` goes before `other` in `order`, or nil when the rule
    /// can't tell them apart and their places in the list decide.
    private static func comesFirst(_ item: NeedsYouItem, _ other: NeedsYouItem, _ order: NeedsYouOrder) -> Bool? {
        if item.countsAsWaiting != other.countsAsWaiting { return item.countsAsWaiting }
        if item.isBlocking != other.isBlocking { return item.isBlocking }
        switch (item.raisedAtMs, other.raisedAtMs) {
        case let (time?, otherTime?) where time != otherTime:
            return order == .oldestFirst ? time < otherTime : time > otherTime
        case (.some, nil): return true
        case (nil, .some): return false
        default: return nil
        }
    }

    // MARK: Lanes

    /// Whether any open item in the lane is past its expected finish.
    static func isOverdue(_ lane: BoardLaneBlock, now: Date) -> Bool {
        overdueCount(lane, now: now) > 0
    }

    static func overdueCount(_ lane: BoardLaneBlock, now: Date) -> Int {
        lane.items.filter {
            BoardLanePresentation.details(for: $0, now: now).eta?.tone == .warning
        }.count
    }

    /// A lane the reader should see without asking: one with an item still
    /// waiting on them, or one with an item past its expected finish.
    static func needsAttention(_ lane: BoardLaneBlock, now: Date, parked: Set<String> = []) -> Bool {
        BoardLanePresentation.waitsOnReader(lane, parked: parked) || isOverdue(lane, now: now)
    }

    /// Whether a folded lane starts out open.
    static func opensByDefault(_ lane: BoardLaneBlock, now: Date, parked: Set<String> = []) -> Bool {
        needsAttention(lane, now: now, parked: parked)
    }

    /// Lanes in reading order.
    ///
    /// The board's own rule stands: a lane waiting on the reader comes first,
    /// then the most recently touched. Overdue lanes are lifted in between, so
    /// every lane that opens by default sits above every lane that does not.
    static func orderedLanes(_ entries: [BoardLaneEntry], now: Date, parked: Set<String> = []) -> [BoardLaneBlock] {
        let base = BoardLanePresentation.ordered(entries, parked: parked)
        func tier(_ lane: BoardLaneBlock) -> Int {
            if BoardLanePresentation.waitsOnReader(lane, parked: parked) { return 0 }
            if isOverdue(lane, now: now) { return 1 }
            return 2
        }
        // Sorting the board's own order by tier alone, stably, keeps its
        // recency order within each tier.
        return base.enumerated().sorted { left, right in
            let leftTier = tier(left.element), rightTier = tier(right.element)
            if leftTier != rightTier { return leftTier < rightTier }
            return left.offset < right.offset
        }.map(\.element)
    }

    /// The count a folded lane shows on its right, such as "3 open · 1 overdue".
    /// A wait on the reader is not counted here; the lane row marks it with its
    /// own glyph.
    ///
    /// Anything not done counts as open, including a state this build cannot
    /// name: calling an unknown state finished would report work as done that
    /// may not be.
    static func foldedSummary(_ lane: BoardLaneBlock, now: Date) -> String {
        guard !lane.items.isEmpty else { return String(localized: .Home.laneNoItems) }
        let open = lane.items.filter { BoardLanePresentation.state(of: $0) != .done }.count
        var parts = [open == 0 ? String(localized: .Home.laneAllDone) : String(localized: .Home.laneOpen(count: open))]
        let overdue = overdueCount(lane, now: now)
        if overdue > 0 { parts.append(String(localized: .Home.laneOverdue(count: overdue))) }
        return parts.joined(separator: " · ")
    }

    /// How long ago the lane last changed, as a compact age ("24m").
    static func laneAge(_ lane: BoardLaneBlock, now: Date) -> String {
        compactAge(lane.updatedAtMs, now: now)
    }

    // MARK: Beads

    /// How one item is drawn on its lane's thread.
    enum Bead: Equatable {
        case done
        case active
        /// Blocked on the person reading: drawn in the needs-you colour.
        case waitingOnYou
        /// Blocked on another agent, on CI, or on something outside.
        case waitingElsewhere
        case pending
        /// Not done and past its expected finish.
        case overdue
        /// A state this build cannot name. Never drawn as done.
        case unknown
    }

    /// The bead for one item. A wait on the reader outranks lateness, because
    /// it is the one thing the reader can act on; lateness outranks the item's
    /// plain state. A wait on the reader that has ended (the ask was answered)
    /// is no longer the reader's, so the item takes its plain state's bead.
    static func bead(for item: BoardLaneItem, now: Date, parked: Set<String> = []) -> Bead {
        let state = BoardLanePresentation.state(of: item)
        if state == .done { return .done }
        if BoardLanePresentation.waitsOnReader(item, parked: parked) { return .waitingOnYou }
        if BoardLanePresentation.details(for: item, now: now).eta?.tone == .warning { return .overdue }
        switch state {
        case .active: return .active
        case .blocked: return .waitingElsewhere
        case .pending: return .pending
        case .done: return .done
        case nil: return .unknown
        }
    }

    /// A folded lane's row of beads: in the same order as the open lane's
    /// thread (finished items first, then open ones in board order), so the
    /// row and the thread never disagree about where an item sits.
    struct BeadRow: Equatable {
        /// Finished items left off the front of the row, shown as a count
        /// before the beads.
        var hiddenBefore = 0
        var beads: [Bead] = []
        /// Open items left off the end, when there are more open items than
        /// the row holds.
        var hiddenAfter = 0
    }

    /// The beads a folded lane shows, at most `maximum` of them. Room goes to
    /// open items first and what is left to finished ones, because a count of
    /// finished work loses nothing the reader acts on, while a hidden open
    /// bead could hide a wait on them. Finished items that don't fit are
    /// counted before the row; open items past `maximum` are counted after it.
    static func beadRow(for lane: BoardLaneBlock, now: Date, maximum: Int, parked: Set<String> = []) -> BeadRow {
        let finished = lane.items.filter { BoardLanePresentation.state(of: $0) == .done }
        let open = lane.items.filter { BoardLanePresentation.state(of: $0) != .done }
        let shownOpen = min(open.count, maximum)
        let shownFinished = min(finished.count, maximum - shownOpen)
        return BeadRow(
            hiddenBefore: finished.count - shownFinished,
            beads: Array(repeating: .done, count: shownFinished)
                + open.prefix(shownOpen).map { bead(for: $0, now: now, parked: parked) },
            hiddenAfter: open.count - shownOpen)
    }

    // MARK: One line under each item

    /// The single line under an open item: what it waits on, else when it is
    /// due, else how long ago it changed. One age, never three.
    enum ItemMeta: Equatable {
        /// Waiting on the user, the person using the app. `askID` is set when
        /// the wait names an ask, so the line can open it.
        case yourAnswer(askID: String?, waited: String?)
        /// Waiting on an ask the user parked for later.
        case parked(askID: String, text: String)
        /// Waiting on another agent (named, with its id for its creature), CI,
        /// or something outside.
        case waitingOn(label: String, agentID: String?, waited: String?)
        /// The item still names a wait, but what it waited on is done, such as
        /// an ask the reader answered; its agent hasn't cleared the wait yet.
        /// `ago` is how long since it finished, when the board says.
        case waitEnded(label: String, ago: String?)
        case eta(String, overdue: Bool)
        case updated(String)
        case none
    }

    static func meta(
        for item: BoardLaneItem, now: Date, parked: [String: AskParkMark] = [:],
        agentName: (String) -> String? = { _ in nil }
    ) -> ItemMeta {
        guard BoardLanePresentation.state(of: item) != .done else { return .none }
        if let wait = item.wait {
            if BoardLanePresentation.waitHasEnded(wait) {
                return .waitEnded(
                    label: endedWaitLabel(wait, agentName: agentName),
                    ago: wait.refTerminalAtMs.map { compactAge($0, now: now) })
            }
            let waited = compactAge(wait.sinceMs, now: now)
            if let outside = BoardLanePresentation.externalReference(wait) {
                return .waitingOn(label: outside, agentID: nil, waited: waited)
            }
            switch wait.on {
            case BoardLanePresentation.waitOnUser:
                let askID = BoardLanePresentation.askReference(wait)
                if let askID, let mark = parked[askID] { return .parked(askID: askID, text: mark.title(now: now)) }
                return .yourAnswer(askID: askID, waited: waited)
            case "ci":
                return .waitingOn(label: "CI", agentID: nil, waited: waited)
            case "external":
                return .waitingOn(label: waitingOutside, agentID: nil, waited: waited)
            default:
                let (label, agentID) = waitedAgent(wait, agentName: agentName)
                return .waitingOn(label: label, agentID: agentID, waited: waited)
            }
        }
        let details = BoardLanePresentation.details(for: item, now: now)
        if let eta = details.eta { return .eta(eta.text, overdue: eta.tone == .warning) }
        if let changed = item.changedAtMs {
            let age = compactAge(changed, now: now)
            return .updated(age == "now" ? String(localized: .Home.ageJustNow) : String(localized: .Home.ageAgo(age: age)))
        }
        return .none
    }

    /// The agent a wait names, for its line: the board's display name, else the
    /// fleet's name for its id, else "another Fonso" rather than a raw id that
    /// means nothing to the reader. The id comes back too, for the creature.
    private static func waitedAgent(
        _ wait: BoardLaneWait, agentName: (String) -> String?
    ) -> (label: String, agentID: String?) {
        let agentID = wait.agentId.flatMap { $0.isEmpty ? nil : $0 }
        let label = wait.displayName.flatMap { $0.isEmpty ? nil : $0 }
            ?? agentID.flatMap(agentName)
            ?? (BoardLanePresentation.isAgentID(wait.on) ? waitingOnNameless : wait.on)
        return (label, agentID)
    }

    /// The labels of a wait on somebody without a name. They're marks and never shown: `waitingLine` and
    /// `endedWaitLabel` have a whole sentence for each.
    static let waitingOnReader = "you", waitingOnNameless = "another Fonso", waitingOutside = "something outside"

    static func waitingLine(_ label: String) -> String {
        switch label {
        case waitingOnReader: String(localized: .Home.itemWaitingYou)
        case waitingOnNameless: String(localized: .Home.itemWaitingAnotherFonso)
        case waitingOutside: String(localized: .Home.itemWaitingSomethingOutside)
        default: String(localized: .Home.itemWaiting(what: label))
        }
    }

    /// What an item says once nothing is left to wait for.
    static func endedWaitLabel(_ wait: BoardLaneWait, agentName: (String) -> String?) -> String {
        switch wait.on {
        case BoardLanePresentation.waitOnUser:
            return String(localized: .Home.endedYou)
        case "ci":
            return String(localized: .Home.endedCi)
        case "external":
            return String(localized: .Home.endedOutside)
        default:
            let label = waitedAgent(wait, agentName: agentName).label
            // A part that its owner took off the board was never finished.
            let name: String? = label == waitingOnNameless ? nil : label.asSentenceStart
            return wait.refEnd == "removed" ? String(localized: .Home.endedFonsoRemoved(name: name)) : String(localized: .Home.endedFonso(name: name))
        }
    }

    // MARK: Work

    /// One compact line about the agent's delegated work, such as
    /// "3 workers running · 1 consult", read from the attachments its lanes
    /// carry. Only attachments the board has not marked finished count.
    ///
    /// Count the workloads attached to threads, rather than the fleet's totals
    /// for all delegated work: the summary describes the lanes shown here.
    static func workSummary(_ lanes: [BoardLaneBlock]) -> String {
        var counts: [String: Int] = [:]
        var kindOrder: [String] = []
        var seen = Set<String>()
        for lane in lanes {
            for attachment in lane.attached ?? [] where attachment.terminal != true {
                // One workload attached to two lanes is still one workload.
                guard seen.insert(attachment.kind + "\u{1}" + attachment.id).inserted else { continue }
                if counts[attachment.kind] == nil { kindOrder.append(attachment.kind) }
                counts[attachment.kind, default: 0] += 1
            }
        }
        guard !counts.isEmpty else { return String(localized: .Home.boardNoWork) }
        // Workers first, consults second, anything newer after them in the
        // order it was met.
        let ranked = kindOrder.enumerated().sorted { left, right in
            let leftRank = rank(left.element), rightRank = rank(right.element)
            if leftRank != rightRank { return leftRank < rightRank }
            return left.offset < right.offset
        }.map(\.element)
        return ranked.map { kind in
            let count = counts[kind] ?? 0
            switch kind {
            case "work": return String(localized: .Home.boardWorkers(count: count))
            case "consult": return String(localized: .Home.boardConsults(count: count))
            default: return "\(count) \(kind)"
            }
        }.joined(separator: " · ")
    }

    private static func rank(_ kind: String) -> Int {
        switch kind {
        case "work": return 0
        case "consult": return 1
        default: return 2
        }
    }
}

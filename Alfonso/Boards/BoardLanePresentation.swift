import Foundation
import SubcChatAskSupport

/// How a board's thread lanes read on the phone.
///
/// Lanes are where an agent keeps its open threads, so this is the part of a
/// board a reader scans first. Everything here is arithmetic over the served
/// lane. The board module adds to each wait what it found at the other end:
/// the state of the thing the wait refers to (`refState`, such as "terminal"
/// once it finished), and `rotten` when that thing finished but the item still
/// waits on it. The phone takes both as served (`waitHasEnded`).
enum BoardLanePresentation {

    /// Lanes in reading order: the ones waiting on the reader first, then the
    /// most recently touched.
    ///
    /// A lane that is blocked on this person is the only kind of lane they can
    /// act on, so it goes above lanes that are merely busy however recent those
    /// are. `parked` holds the asks this person parked for later.
    static func ordered(_ entries: [BoardLaneEntry], parked: Set<String> = []) -> [BoardLaneBlock] {
        entries
            .compactMap { entry in
                if case let .lane(lane) = entry { return lane }
                return nil
            }
            .sorted { left, right in
                let leftWaits = waitsOnReader(left, parked: parked), rightWaits = waitsOnReader(right, parked: parked)
                if leftWaits != rightWaits { return leftWaits }
                return left.updatedAtMs > right.updatedAtMs
            }
    }

    /// Lane entries this build could not read. They are counted rather than
    /// dropped silently: a lane the reader cannot see is a thread they would
    /// otherwise never learn exists.
    static func unreadableCount(_ entries: [BoardLaneEntry]) -> Int {
        entries.filter { if case .opaque = $0 { return true } else { return false } }.count
    }

    /// Says how many lanes couldn't be read, or nil when all could.
    static func unreadableLine(_ entries: [BoardLaneEntry]) -> String? {
        let count = unreadableCount(entries)
        return count == 0 ? nil : String(localized: .Boards.boardUnreadableLanes(count: count))
    }

    /// Only wait-derived dates can put a lane aside. A manual estimate, an
    /// unknown source or any other open state still needs space on the board.
    /// So does a question this person hasn't answered or parked, however far off
    /// the date by which it needs an answer: one an item waits on itself, or
    /// one at the far end of its chain of waits.
    /// Calculating this from the render's clock brings a lane back as it nears.
    static func laterDate(_ lane: BoardLaneBlock, now: Date, parked: Set<String> = []) -> Date? {
        let open = lane.items.filter { $0.state != "done" }
        let needsAnswer = open.contains { item in
            if waitsOnReader(item, parked: parked) { return true }
            guard case let .ask(id)? = item.wait?.appRoot?.target else { return false }
            return !parked.contains(id)
        }
        guard !needsAnswer else { return nil }
        let cutoffMs = (now.timeIntervalSince1970 + 86_400) * 1_000
        guard !open.isEmpty, open.allSatisfy({ item in
            item.state == "blocked" && item.etaSource == "wait"
                && item.etaMs.map { Double($0) > cutoffMs } == true
        }), let earliestMs = open.compactMap(\.etaMs).min() else { return nil }
        return Date(timeIntervalSince1970: Double(earliestMs) / 1_000)
    }

    static func laterDateLabel(
        _ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            ? "d MMM" : "d MMM yyyy"
        return formatter.string(from: date)
    }

    /// Whether any item in this lane still waits on the person reading it.
    static func waitsOnReader(_ lane: BoardLaneBlock, parked: Set<String> = []) -> Bool {
        lane.items.contains { waitsOnReader($0, parked: parked) }
    }

    static let waitOnUser = "user"

    /// Whether a wait's `on` is a Fonso's id, which means nothing to the reader.
    static func isAgentID(_ on: String) -> Bool {
        on.hasPrefix("agent_") || on.hasPrefix("ag_")
    }

    /// The states an item may be in. An unrecognised state is deliberately not
    /// mapped onto one of these: a future state drawn as `done` would report
    /// work as finished that is not.
    enum ItemState: String {
        case pending, active, done, blocked
    }

    enum CaptionTone: Equatable {
        case muted, warning
    }

    struct ETA: Equatable {
        let text: String
        let tone: CaptionTone
    }

    struct ItemDetails: Equatable {
        let eta: ETA?
        let freshness: String?
        let followUp: String?

        var hasCaption: Bool { eta != nil || freshness != nil }
    }

    static func state(of item: BoardLaneItem) -> ItemState? {
        ItemState(rawValue: item.state)
    }

    /// The extra lines under an item, kept together so their time-dependent text
    /// is calculated from one clock reading instead of drifting between rows.
    static func details(for item: BoardLaneItem, now: Date) -> ItemDetails {
        let isDone = state(of: item) == .done
        let freshness = isDone ? nil : item.changedAtMs.map {
            String(localized: .Boards.itemUpdated(time: BoardTime.relative($0, now: now)))
        }
        let eta: ETA?
        if !isDone, let etaMs = item.etaMs {
            let seconds = Double(etaMs) / 1_000 - now.timeIntervalSince1970
            if seconds == 0 {
                eta = ETA(text: String(localized: .Boards.itemDueNow), tone: .muted)
            } else if seconds > 0 {
                eta = ETA(text: String(localized: .Boards.itemDueIn(time: compactDuration(seconds))), tone: .muted)
            } else {
                eta = ETA(text: String(localized: .Boards.itemOverdue(time: compactDuration(-seconds))), tone: .warning)
            }
        } else {
            eta = nil
        }
        return ItemDetails(eta: eta, freshness: freshness, followUp: item.followUp)
    }

    /// `BoardTime` uses whole compact units for ages; nonzero deadlines use at
    /// least one minute so a deadline never reads as “due in now”.
    private static func compactDuration(_ seconds: Double) -> String {
        if seconds < 90 { return String(localized: .Boards.ageMinutes(count: 1)) }
        if seconds < 3_600 { return String(localized: .Boards.ageMinutes(count: Int(seconds / 60))) }
        if seconds < 86_400 { return String(localized: .Boards.ageHours(count: Int(seconds / 3_600))) }
        return String(localized: .Boards.ageDays(count: String(Int(seconds / 86_400))))
    }

    // MARK: Waits

    /// Whether a wait has ended: the board module found that the thing it
    /// waits on finished (`refState` "terminal"), or called the wait rotten.
    /// The item still says it waits until its agent clears the wait, but
    /// nothing is left to wait for. `refState` is part of the board's version,
    /// so a board the phone holds learns the change on its next read.
    static func waitHasEnded(_ wait: BoardLaneWait) -> Bool {
        wait.refState == "terminal" || wait.rotten == true
    }

    /// What a wait on something outside the fleet waits for, in the agent's
    /// own words, from its `external:<text>` reference, such as "CI run
    /// 10000000001 on cortexkit/prefrontal". Any `on` can carry one (CI, a
    /// person, a vendor), so the reference decides, never `on`. Nil when the
    /// text is blank.
    static func externalReference(_ wait: BoardLaneWait) -> String? {
        guard let ref = wait.ref, ref.hasPrefix("external:") else { return nil }
        let text = ref.dropFirst("external:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The ask a wait names, from its `ask:<id>` reference.
    static func askReference(_ wait: BoardLaneWait) -> String? {
        guard let ref = wait.ref, ref.hasPrefix("ask:") else { return nil }
        let id = String(ref.dropFirst("ask:".count))
        return id.isEmpty ? nil : id
    }

    /// Whether an item still waits on the person reading: it waits on the
    /// user, and that wait hasn't ended. An ask the reader answered keeps the
    /// item blocked until the agent clears it, but it no longer needs them. Nor
    /// does an ask they parked for later (`parked`).
    static func waitsOnReader(_ item: BoardLaneItem, parked: Set<String> = []) -> Bool {
        guard let wait = item.wait, wait.on == waitOnUser, !waitHasEnded(wait) else { return false }
        return askReference(wait).map { !parked.contains($0) } ?? true
    }
}

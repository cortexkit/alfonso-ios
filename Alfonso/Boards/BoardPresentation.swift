import Foundation
import SubcChatAskSupport

extension BoardSummary {
    /// A board is stale when its last update is far enough behind the poll
    /// cadence that the agent has likely moved on; the row dims and flags age.
    var isStale: Bool {
        let staleThresholdMs: Double = 30 * 60 * 1_000
        guard let updatedAtMs else { return true }
        let ageMs = Date().timeIntervalSince1970 * 1_000 - Double(updatedAtMs)
        return ageMs > staleThresholdMs
    }

    /// Row title: the agent display name when the rooms source provides one,
    /// otherwise the tail of the session id.
    var boardTitle: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return String(session.suffix(20))
    }
}

/// One open item an agent says is preventing progress on its current status.
/// Both values are display-only, agent-authored labels rather than identifiers.
struct BoardStatusWait: Equatable, Sendable {
    let label: String
    let on: String
}

struct BoardWaitChainRoot: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case ask(String)
        case peer(String)
    }

    let sinceMs: Int64
    let target: Target
}

extension BoardLaneWait {
    var appRoot: BoardWaitChainRoot? {
        guard refState == "pending", !BoardLanePresentation.waitHasEnded(self),
              let root, let rootRef = root.ref, rootRef != ref else { return nil }
        switch root.kind {
        case "ask":
            guard let id = root.ask?.id, !id.isEmpty else { return nil }
            return .init(sinceMs: root.sinceMs, target: .ask(id))
        case "peer":
            guard let id = root.agentId, !id.isEmpty else { return nil }
            return .init(sinceMs: root.sinceMs, target: .peer(id))
        default:
            return nil
        }
    }
}

/// A board snapshot paired with presentation data that the upstream wire model
/// does not yet expose. Keeping the waits beside the decoded snapshot means a
/// revision fold replaces status text and waits together instead of letting an
/// older wait survive under newer status text.
struct BoardStatePresentation: Equatable {
    private let state: BoardState
    let agentID: String?
    private let statusWaitsByBlockID: [String: [BoardStatusWait]]

    init(state: BoardState, agentID: String? = nil, statusWaitsByBlockID: [String: [BoardStatusWait]]) {
        self.state = state
        self.agentID = agentID
        self.statusWaitsByBlockID = statusWaitsByBlockID
    }

    var servedSeq: Int64 { state.servedSeq }
    /// The head session the board was served at. Nil from a computer that
    /// serves boards by agent alone, without naming a session.
    var sessionID: String? { state.sessionId }
    var blocks: [BoardBlock] { state.blocks }
    /// Board V3 thread lanes, empty on a producer that does not serve them.
    var laneBlocks: [BoardLaneEntry] { state.laneBlocks ?? [] }

    /// The section order for the blocks on this board.
    ///
    /// The served lane-name list is the order when the producer sends one. When
    /// it arrives empty while blocks are present, the sections come from the
    /// blocks themselves, in first-appearance order: a board with content must
    /// never draw as an empty board because a list beside the content was
    /// missing, which is what happened when the producer briefly reused the
    /// list's wire key for another structure.
    var lanes: [String] {
        if state.lanes.isEmpty == false { return state.lanes }
        var seen = Set<String>()
        return state.blocks.map(\.lane).filter { seen.insert($0).inserted }
    }

    func waits(for block: BoardBlock) -> [BoardStatusWait] {
        statusWaitsByBlockID[block.blockId] ?? []
    }

    func folded() -> BoardStatePresentation {
        BoardStatePresentation(
            state: state.folded(),
            agentID: agentID,
            statusWaitsByBlockID: statusWaitsByBlockID)
    }
}

enum BoardTime {
    /// Compact relative age for fleet glances ("now", "5m ago", "2h ago", "3d ago").
    static func relative(_ epochMs: Int64, now: Date = Date()) -> String {
        let delta = max(0, now.timeIntervalSince1970 - Double(epochMs) / 1_000)
        if delta < 90 { return String(localized: .Boards.ageNow) }
        if delta < 3_600 { return String(localized: .Boards.ageShortMinutesAgo(minutes: Int(delta / 60))) }
        if delta < 86_400 { return String(localized: .Boards.ageShortHoursAgo(hours: Int(delta / 3_600))) }
        return String(localized: .Boards.ageShortDaysAgo(days: String(Int(delta / 86_400))))
    }

    /// The age alone, for a place where "ago" goes without saying: "now", "25m", "3h", "2d".
    static func age(_ epochMs: Int64, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince1970 - Double(epochMs) / 1_000)
        if seconds < 90 { return String(localized: .Boards.ageNow) }
        if seconds < 3_600 { return String(localized: .Boards.ageMinutes(count: Int(seconds / 60))) }
        if seconds < 86_400 { return String(localized: .Boards.ageHours(count: Int(seconds / 3_600))) }
        return String(localized: .Boards.ageDays(count: String(Int(seconds / 86_400))))
    }
}

import Foundation

/// How urgently one Alfonso needs its human, and where it therefore stands in
/// the dock.
///
/// The dock is not a ranked list read left to right: the ACTIVE Alfonso keeps
/// the center, and everyone else radiates outward from it by need, alternating
/// sides. The cost of reaching an agent is swipe distance, so the arrangement
/// makes that cost proportional to how much the agent needs attention.
struct AttentionInput: Equatable {
    var agentID: String
    /// Asks that stop an agent until answered outrank everything else.
    var blockingAskCount: Int
    var pendingAskCount: Int
    var isBlocked: Bool
    var isWorking: Bool
    /// Newest generation or record activity, for tie-breaking only.
    var lastActivityMs: Int?
}

enum AttentionOrder {
    /// A comparable urgency score. Bands are spaced so that no amount of a
    /// weaker signal can cross into a stronger band: a hundred pending asks
    /// still matter less than one blocking ask.
    static func score(_ row: AttentionInput) -> Int {
        var score = 0
        if row.blockingAskCount > 0 {
            score += 1_000_000 + min(row.blockingAskCount, 99) * 10_000
        }
        score += min(row.pendingAskCount, 99) * 1_000
        if row.isBlocked { score += 100 }
        if row.isWorking { score += 10 }
        return score
    }

    /// Left-to-right dock order with the active agent centered.
    ///
    /// The neediest agents take the slots ADJACENT to the active one,
    /// alternating right first then left, so the two cheapest swipes always
    /// reach the two neediest agents. Ties break by recency, then by agent ID
    /// so the arrangement is deterministic for equal inputs.
    ///
    /// Re-ranking is the CALLER's decision, made at quiet moments (screen
    /// arrival, app foreground) rather than live: a dock that reshuffles under
    /// a thumb mid-swipe would trade a correct ordering for a lost user.
    static func arrange(activeID: String, rows: [AttentionInput]) -> (order: [AttentionInput], activeIndex: Int) {
        guard let active = rows.first(where: { $0.agentID == activeID }) else {
            let sorted = sortedByNeed(rows)
            return (sorted, sorted.isEmpty ? 0 : 0)
        }
        let others = sortedByNeed(rows.filter { $0.agentID != activeID })
        var left: [AttentionInput] = []
        var right: [AttentionInput] = []
        for (index, row) in others.enumerated() {
            if index % 2 == 0 { right.append(row) } else { left.append(row) }
        }
        // The left flank reads outward from the active agent, so its nearest
        // neighbour is its needest entry: reverse to lay out left-to-right.
        let order = left.reversed() + [active] + right
        return (Array(order), left.count)
    }

    private static func sortedByNeed(_ rows: [AttentionInput]) -> [AttentionInput] {
        rows.sorted { a, b in
            let sa = score(a), sb = score(b)
            if sa != sb { return sa > sb }
            let ra = a.lastActivityMs ?? 0, rb = b.lastActivityMs ?? 0
            if ra != rb { return ra > rb }
            return a.agentID < b.agentID
        }
    }
}

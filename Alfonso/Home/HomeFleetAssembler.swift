import UIKit

import SubcChatAskSupport


/// Folds one fleet snapshot into what the home shell draws: the dock's items,
/// in the order that `JoinedLists` keeps, and the filter's rows.
///
/// Pure except for the face lookup, which is injected so the assembler can be
/// exercised without a raster cache. An ask counts toward the agent it belongs
/// to by its registered asker, falling back to the worker's lead or the asking
/// session. `AgentPagePresentation.ask(_:belongsTo:session:fleetAgentIDs:)`
/// holds that rule for the agent pages too, so a badge and its page always
/// agree. An ask that belongs to no agent in the dock counts nowhere rather
/// than inventing an owner. Asks and consent cards this app couldn't read
/// count too, toward the owner salvaged from them, because each still waits
/// on the reader.
enum HomeFleetAssembler {

    struct Assembly {
        var dockItems: [DockItem]
        var filterRows: [FleetFilterRow]
        /// Whether a Fonso that the filter leaves out waits for the person. One that rests in the archive doesn't count.
        var hidesWaiting: Bool
    }

    /// Each agent's facts as the dock's filter reads them.
    static func filterRows(from rows: [AgentFleetRow]) -> [FleetFilterRow] {
        rows.map { row in
            FleetFilterRow(
                agentID: row.agentId,
                workspace: row.workspace?.name ?? row.workspace?.id,
                project: row.project?.name ?? projectLeaf(row.project?.canonicalRoot),
                harness: row.residence?.harness,
                device: nil,
                labels: row.labels)
        }
    }

    static func assemble(
        rows: [AgentFleetRow],
        pendingAsks: [AskRequest],
        elicitations: [ElicitationRecord] = [],
        unreadableAsks: [UnreadableAskRow] = [],
        unreadableConsents: [UnreadableElicitationRow] = [],
        attentionIndex: AgentPagePresentation.AttentionIndex? = nil,
        order: [String]?,
        filter: FleetFilter,
        isArchived: (String) -> Bool = { _ in false },
        face: (AgentFleetRow) -> UIImage?
    ) -> Assembly {
        let rows = uniqueByAgent(rows)
        let index = attentionIndex ?? AgentPagePresentation.AttentionIndex(
            rows: rows, asks: pendingAsks, consents: elicitations,
            unreadableAsks: unreadableAsks, unreadableConsents: unreadableConsents)
        let filterRows = Self.filterRows(from: rows)
        let surviving = Set(filter.apply(to: filterRows).map(\.agentID))
        let visibleRows = rows.filter { surviving.contains($0.agentId) }

        // Consent cards already name their agent by id, which is how the dock is
        // keyed, so they join directly. One counts as blocking while its asking
        // call is still waiting on the answer.
        var consentsByAgent: [String: Int] = [:]
        var blockingConsentsByAgent: [String: Int] = [:]
        for (head, records) in index.consentsByAgent {
            consentsByAgent[head] = records.count
            blockingConsentsByAgent[head] = records.filter { $0.blockUntilMs != nil }.count
        }

        func waiting(for row: AgentFleetRow) -> (count: Int, asks: [AskRequest]) {
            // When the pending-ask list holds none of this agent's
            // asks, readable or not, the count falls back to the fleet row's
            // `pendingAskCount`, so the badge still counts asks the list
            // hasn't loaded yet. That fallback already counts an unreadable
            // ask, which is why one in the list switches the fallback off
            // rather than adding to it. Whether an unreadable item blocks
            // can't be known, so none counts as blocking.
            let owned = index.asksByAgent[row.agentId] ?? []
            let waiting = owned.filter { index.parkedAsks[$0.requestID] == nil }
            let ownedUnreadable = index.unreadableAsksByAgent[row.agentId]?.count ?? 0
            let unreadableCards = index.unreadableConsentsByAgent[row.agentId]?.count ?? 0
            let asks = owned.isEmpty && ownedUnreadable == 0 ? (row.pendingAskCount ?? 0) : waiting.count + ownedUnreadable
            return (asks + (consentsByAgent[row.agentId] ?? 0) + unreadableCards, waiting)
        }

        // One that the rules leave out has no place on the strip and in the list, such as one that rests in the archive.
        let ordered: [AgentFleetRow]
        if let order {
            let places = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            ordered = visibleRows.compactMap { row in places[row.agentId].map { (place: $0, row: row) } }.sorted { $0.place < $1.place }.map(\.row)
        } else {
            ordered = visibleRows.sorted { ($0.displayName ?? "", $0.agentId) < ($1.displayName ?? "", $1.agentId) }
        }
        let items = ordered.map { row in
            let (count, asks) = waiting(for: row)
            return DockItem(
                agentID: row.agentId,
                displayName: row.displayName ?? String(localized: .Home.fonso),
                avatar: face(row),
                waitingCount: count,
                isBlocking: asks.contains { $0.blocking == true } || (blockingConsentsByAgent[row.agentId] ?? 0) > 0,
                quietMark: QuietMark(row.quiet))
        }
        let hidesWaiting = rows.contains { row in
            !surviving.contains(row.agentId) && waiting(for: row).count > 0 && !isArchived(row.agentId)
        }
        return Assembly(dockItems: items, filterRows: filterRows, hidesWaiting: hidesWaiting)
    }

    /// The fleet with each agent listed once, keeping its first row.
    ///
    /// The live join rejects duplicates before publication. Keep this assembler
    /// defensive for independently constructed presentation rows too: the dock
    /// is keyed by agent and must never draw a repeated key twice.
    static func uniqueByAgent(_ rows: [AgentFleetRow]) -> [AgentFleetRow] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.agentId).inserted }
    }

    /// A project with no display name falls back to its root's leaf directory
    /// rather than the full host path, which is machine-specific noise.
    private static func projectLeaf(_ canonicalRoot: String?) -> String? {
        guard let canonicalRoot, !canonicalRoot.isEmpty else { return nil }
        let leaf = ComputerPath(canonicalRoot).parts.last.map(String.init)
        return leaf?.isEmpty == false ? leaf : nil
    }
}

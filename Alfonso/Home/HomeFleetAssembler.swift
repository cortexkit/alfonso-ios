import UIKit

import SubcChatAskSupport


/// Folds one fleet snapshot into everything the home shell draws: dock items
/// in attention order, filter rows, and the attention inputs themselves.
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
        var focusedIndex: Int
        var filterRows: [FleetFilterRow]
        var inputs: [AttentionInput]
        /// Whether a Fonso that the filter leaves out waits for the person.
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
        activeID: String?,
        filter: FleetFilter,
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

        func input(for row: AgentFleetRow) -> AttentionInput {
            // Blocking asks and all asks are counted separately, because
            // `AttentionOrder.score` ranks one blocking ask above any number
            // of others. When the pending-ask list holds none of this agent's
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
            let asksWaiting = owned.isEmpty && ownedUnreadable == 0
                ? (row.pendingAskCount ?? 0) : waiting.count + ownedUnreadable
            return AttentionInput(
                agentID: row.agentId,
                blockingAskCount: waiting.filter { $0.blocking == true }.count
                    + (blockingConsentsByAgent[row.agentId] ?? 0),
                pendingAskCount: asksWaiting
                    + (consentsByAgent[row.agentId] ?? 0) + unreadableCards,
                isBlocked: row.board?.statusState == "blocked",
                isWorking: row.board?.statusState == "working",
                lastActivityMs: row.latestActivityMs.map(Int.init))
        }
        let inputs = visibleRows.map(input)
        let hidesWaiting = rows.contains { !surviving.contains($0.agentId) && input(for: $0).pendingAskCount > 0 }

        let fallbackActive = inputs.max { AttentionOrder.score($0) < AttentionOrder.score($1) }
        let active = activeID.flatMap { candidate in
            inputs.contains { $0.agentID == candidate } ? candidate : nil
        } ?? fallbackActive?.agentID ?? ""
        let (ordered, activeIndex) = AttentionOrder.arrange(activeID: active, rows: inputs)

        let rowsByID = Dictionary(rows.map { ($0.agentId, $0) }, uniquingKeysWith: { first, _ in first })
        let items = ordered.compactMap { input -> DockItem? in
            guard let row = rowsByID[input.agentID] else { return nil }
            return DockItem(
                agentID: row.agentId,
                displayName: row.displayName ?? String(localized: .Home.fonso),
                avatar: face(row),
                waitingCount: input.pendingAskCount,
                isBlocking: input.blockingAskCount > 0,
                quietMark: QuietMark(row.quiet))
        }
        return Assembly(
            dockItems: items, focusedIndex: activeIndex,
            filterRows: filterRows, inputs: ordered, hidesWaiting: hidesWaiting)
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

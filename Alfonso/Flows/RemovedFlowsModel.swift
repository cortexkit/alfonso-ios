import Foundation
import Observation

@MainActor @Observable
final class RemovedFlowsModel {
    static let pageSize = 50

    struct Section: Equatable, Identifiable {
        let id: String
        let name: String
        var total: Int
        var rows: [LocatedFlow] = []
        var cursor: String?
        var started = false
        var loading = false
        var failed = false
        /// Why it failed, if the computer has said it.
        var causes: Trouble.Causes?
        /// The removed flows on the pages read so far that this build can't read.
        var unreadable = 0

        var hasMore: Bool { started ? cursor != nil : total > 0 }
        var footer: String? { started && hasMore ? String(localized: .Flows.flowsRemovedShown(count: String(rows.count), total: String(total))) : nil }
    }

    private let computers: [FlowsModel.Computer]
    private(set) var sections: [Section]
    private let older: FlowOlderForms

    init(computers: [FlowsModel.Computer], counts: [String: Int], older: FlowOlderForms = FlowOlderForms()) {
        self.older = older
        self.computers = computers.filter { (counts[$0.id] ?? 0) > 0 }
        sections = self.computers.map { Section(id: $0.id, name: $0.name, total: counts[$0.id] ?? 0) }
    }

    func loadFirstPages() async {
        await withTaskGroup(of: Void.self) { group in
            for section in sections where !section.started {
                group.addTask { await self.loadPage(section.id) }
            }
        }
    }

    func loadPage(_ computerID: String) async {
        guard let computer = computers.first(where: { $0.id == computerID }),
              let index = sections.firstIndex(where: { $0.id == computerID }),
              !sections[index].loading, sections[index].hasMore else { return }
        let cursor = sections[index].cursor
        sections[index].loading = true
        sections[index].failed = false
        sections[index].causes = nil
        defer { sections[index].loading = false }
        do {
            let (result, onlyRemoved) = try await page(of: computer, after: cursor)
            guard !Task.isCancelled else { return }
            var seen = Set(sections[index].rows.map(\.id))
            for flow in result.flows where flow.state == FlowState.removed {
                let row = LocatedFlow(flow: flow, computerID: computerID, computerName: computer.name)
                if seen.insert(row.id).inserted { sections[index].rows.append(row) }
            }
            // The older form sends the live rows, too, and those aren't this page's to count.
            if onlyRemoved { sections[index].unreadable += result.unreadable }
            sections[index].started = true
            // A repeated cursor would cause the same page to be read forever.
            sections[index].cursor = result.removedNextCursor == cursor ? nil : result.removedNextCursor
            if let count = result.removedCount { sections[index].total = count }
        } catch {
            guard !Task.isCancelled else { return }
            sections[index].failed = true
            sections[index].causes = Trouble.Causes(refusal: error)
        }
    }

    /// Asks only for the removed flows. An older basal doesn't know that and
    /// sends every live row with each page.
    private func page(of computer: FlowsModel.Computer, after cursor: String?) async throws -> (FlowOverview, onlyRemoved: Bool) {
        if older.readsOnlyRemoved(computer.id) {
            do {
                return (try await computer.client.flowOverview(.init(
                    onlyRemoved: true, removedLimit: Self.pageSize, removedCursor: cursor)), true)
            } catch where FlowRefusal.isUnknownParameter(error) {
                older.refusedOnlyRemoved(computer.id)
            }
        }
        return (try await computer.client.flowOverview(.init(
            includeRemoved: true, removedLimit: Self.pageSize, removedCursor: cursor)), false)
    }
}

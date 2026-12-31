import Foundation
import Observation

@MainActor @Observable
final class FlowCatalog {
    enum Entry: Equatable {
        case available([FlowTemplate])
        /// The computer has none to offer.
        case unavailable
        /// They couldn't be read, now or before.
        case failed
    }

    /// Nothing about a computer that is still being asked for the first time.
    private(set) var entries: [String: Entry] = [:]
    /// Each says at its end whether it was left to finish.
    @ObservationIgnored private var reading: [String: Task<Bool, Never>] = [:]

    func refresh(_ computers: [FlowsModel.Computer]) async {
        await withTaskGroup(of: Void.self) { group in
            for computer in computers {
                group.addTask { await self.read(computer) }
            }
        }
    }

    private func read(_ computer: FlowsModel.Computer) async {
        // The page before this one may be asking already. When it goes away, its read ends without an answer, and this one asks itself.
        while let other = reading[computer.id] {
            if await other.value || Task.isCancelled { return }
        }
        let task = Task {
            defer { reading[computer.id] = nil }
            await ask(computer)
            return !Task.isCancelled
        }
        reading[computer.id] = task
        await withTaskCancellationHandler { _ = await task.value } onCancel: { task.cancel() }
    }

    private func ask(_ computer: FlowsModel.Computer) async {
        let client = computer.client
        guard await client.isOperationAvailable(FedOperation.flowTemplates.rawValue) else {
            if !Task.isCancelled { entries[computer.id] = .unavailable }
            return
        }
        do {
            let reply = try await client.flowTemplates()
            if !Task.isCancelled { entries[computer.id] = .available(reply.templates) }
        } catch {
            guard !Task.isCancelled else { return }
            if let error = error as? DecodingError {
                ConnectionLog.app.record(.unreadable(operation: FedOperation.flowTemplates.rawValue,
                                                     failure: ConnectionLog.unreadableFailure(error)))
                // What was read before still says more than nothing.
                if entries[computer.id] == nil { entries[computer.id] = .unavailable }
            } else if error.managementCode != nil {
                entries[computer.id] = .unavailable
            } else if entries[computer.id] == nil {
                entries[computer.id] = .failed
            }
        }
    }

    /// The computers with this entry. It matters only for one that has actually served a Flows overview.
    func names(_ entry: Entry?, computers: [FlowsModel.Computer], answered: Set<String>) -> [String] {
        computers.filter { answered.contains($0.id) && entries[$0.id] == entry }.map(\.name)
    }

    func index(computers: [FlowsModel.Computer]) -> FlowCatalogIndex {
        FlowCatalogIndex(computers: computers.compactMap { computer in
            guard case let .available(templates) = entries[computer.id] else { return nil }
            return (computer.id, computer.name, templates)
        })
    }
}

struct FlowCatalogIndex: Equatable {
    struct Listed: Equatable, Identifiable {
        let template: FlowTemplate
        var copies: Int
        var computers: [String: String]

        var id: String { template.name }
        var title: String { FlowPresentation.displayText(template.title) ?? id }
        var singleComputer: String? { computers.count == 1 ? computers.values.first : nil }
    }

    let listed: [Listed]
    private let byComputer: [String: [String: FlowTemplate]]
    private let byName: [String: FlowTemplate]

    init(computers: [(id: String, name: String, templates: [FlowTemplate])] = []) {
        var results: [Listed] = []
        var positions: [String: Int] = [:]
        var templatesByComputer: [String: [String: FlowTemplate]] = [:]
        var templatesByName: [String: FlowTemplate] = [:]
        for computer in computers {
            var local: [String: FlowTemplate] = [:]
            for template in computer.templates where local[template.name] == nil {
                local[template.name] = template
                if let index = positions[template.name] {
                    results[index].copies += template.copies
                    results[index].computers[computer.id] = computer.name
                } else {
                    positions[template.name] = results.count
                    templatesByName[template.name] = template
                    results.append(Listed(template: template, copies: template.copies,
                                          computers: [computer.id: computer.name]))
                }
            }
            templatesByComputer[computer.id] = local
        }
        listed = results
        byName = templatesByName
        byComputer = templatesByComputer
    }

    func template(_ id: String?, computerID: String) -> FlowTemplate? {
        guard let id else { return nil }
        return byComputer[computerID]?[id] ?? byName[id]
    }
}

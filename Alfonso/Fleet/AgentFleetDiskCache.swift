import Foundation

/// Only the merged directory is persisted. Asks and approval cards never enter
/// this cache, and process-local fleet tokens are deliberately not stored.
@MainActor final class AgentFleetDiskCache {
    static var standard: AgentFleetDiskCache { AppStores.current.agentFleet }

    struct Entry: Codable, Equatable {
        let row: AgentFleetRow
        let holdingComputer: String?
        let identitySource: String
    }

    let file: URL
    /// What the file holds, as far as this cache last read or wrote it. The
    /// fleet publishes on every computer's reply, several times a poll, and
    /// almost always with nothing changed; comparing here skips the encoding
    /// and the file read that would otherwise run on the main thread each time.
    private var lastEntries: [Entry]?
    nonisolated init(file: URL) { self.file = file }

    func save(_ snapshot: AgentFleetSnapshot, computerKeys: [String]) {
        let entries = snapshot.rows.compactMap { row -> Entry? in
            guard let source = snapshot.identitySources[row.agentId],
                  computerKeys.indices.contains(source), !computerKeys[source].isEmpty else { return nil }
            let holder = snapshot.holders[row.agentId].flatMap { index in
                computerKeys.indices.contains(index) ? computerKeys[index] : nil
            }
            return Entry(row: row, holdingComputer: holder, identitySource: computerKeys[source])
        }
        guard entries != lastEntries else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            lastEntries = entries
        } catch {
            // Ignore storage errors; atomic writes leave any existing cache intact.
        }
    }

    func clear() {
        lastEntries = nil
        try? FileManager.default.removeItem(at: file)
    }

    func load(computerKeys: [String]) -> AgentFleetSnapshot? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        lastEntries = entries
        var snapshot = AgentFleetSnapshot(rows: [], staleSources: [.identity, .residence, .location])
        var rows: [AgentFleetRow] = []
        for entry in entries {
            guard let source = computerKeys.firstIndex(of: entry.identitySource) else { continue }
            if let holder = entry.holdingComputer {
                guard let index = computerKeys.firstIndex(of: holder) else { continue }
                snapshot.holders[entry.row.agentId] = index
            }
            snapshot.identitySources[entry.row.agentId] = source
            rows.append(entry.row)
        }
        return AgentFleetSnapshot(rows: rows, staleSources: snapshot.staleSources,
                                  holders: snapshot.holders, identitySources: snapshot.identitySources)
    }
}

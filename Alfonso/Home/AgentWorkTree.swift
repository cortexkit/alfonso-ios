import Foundation

/// Work ids belong to a kind; unrelated kinds can use the same id.
struct AgentWorkKey: Hashable, Sendable {
    let kind: String
    let id: String
}

/// A presentation of the loaded rows, rebuilt after each page without changing
/// the stored page order or cursor. Only ancestors of a loaded row are included.
struct AgentWorkTree: Equatable, Sendable {
    struct Row: Equatable, Identifiable, Sendable {
        let entry: AgentWorkEntry
        let indent: Int
        let parentCaption: String?
        var id: AgentWorkKey { entry.key }
    }

    struct Branch: Equatable, Identifiable, Sendable {
        let rows: [Row]
        var id: AgentWorkKey { rows[0].id }
        var entry: AgentWorkEntry { rows[0].entry }
    }

    let branches: [Branch]
    var rows: [Row] { branches.flatMap(\.rows) }

    init(_ entries: [AgentWorkEntry], parents: [AgentWorkEntry] = [], running: Bool = false, paused: Bool = false) {
        let entries = Self.merging(entries, into: [])
        let sectionParents = paused ? parents.filter { $0.status == "paused" }
            : running ? parents.filter(AgentHistoryPresentation.isRunning) : parents
        let available = Self.merging(entries, into: sectionParents)
        let lookup = Dictionary(uniqueKeysWithValues: available.map { ($0.key, $0) })
        var needed = Set(entries.map(\.key))
        for entry in entries {
            var ancestor = entry.parent?.key
            var seen: Set<AgentWorkKey> = [entry.key]
            while let key = ancestor, let row = lookup[key], seen.insert(key).inserted {
                needed.insert(key)
                ancestor = row.parent?.key
            }
        }
        var children: [AgentWorkKey: [AgentWorkEntry]] = [:]
        for row in available where needed.contains(row.key) {
            if let parent = row.parent?.key, needed.contains(parent), parent != row.key {
                children[parent, default: []].append(row)
            }
        }
        var visited: Set<AgentWorkKey> = []
        var branches: [Branch] = []
        func append(_ entry: AgentWorkEntry, depth: Int, to rows: inout [Row]) {
            guard visited.insert(entry.key).inserted else { return }
            let caption = (running || paused) && entry.parent.map { lookup[$0.key] == nil } == true
                ? entry.parent?.title : nil
            rows.append(Row(entry: entry, indent: min(depth, 2), parentCaption: caption))
            for child in children[entry.key] ?? [] { append(child, depth: depth + 1, to: &rows) }
        }
        for entry in entries where !visited.contains(entry.key) {
            var root = entry
            var seen: Set<AgentWorkKey> = [entry.key]
            while let parent = root.parent?.key, let row = lookup[parent], seen.insert(parent).inserted {
                root = row
            }
            var rows: [Row] = []
            append(root, depth: 0, to: &rows)
            if !rows.isEmpty { branches.append(Branch(rows: rows)) }
        }
        self.branches = branches
    }

    /// Fresh rows replace matching kind/id pairs without adding supplementary
    /// ancestors to the paginated list. Unrelated kinds never overwrite one another.
    static func merging(_ fresh: [AgentWorkEntry], into held: [AgentWorkEntry]) -> [AgentWorkEntry] {
        var rows: [AgentWorkEntry] = []
        var indices: [AgentWorkKey: Int] = [:]
        for row in held + fresh {
            if let index = indices[row.key] { rows[index] = row } else {
                indices[row.key] = rows.count
                rows.append(row)
            }
        }
        return rows
    }
}

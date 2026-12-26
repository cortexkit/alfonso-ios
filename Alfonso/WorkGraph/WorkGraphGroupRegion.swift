import Foundation

/// A group's bounding box in layout units. If a rectangle would enclose
/// unrelated steps, separate contiguous runs keep those steps outside it.
struct WorkGraphGroupRegion: Equatable, Identifiable, Sendable {
    let groupID: String
    let title: String
    let members: [String]
    let minX: Double
    let maxX: Double
    let firstLayer: Int
    let lastLayer: Int
    var id: String { "\(groupID):\(members[0])" }

    static func regions(nodes: [WorkGraphNode], positions: [String: WorkGraphLayout.Position]) -> [Self] {
        let known = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var grouped: [String: [WorkGraphNode]] = [:]
        var order: [String] = []
        for node in nodes {
            guard let group = node.group, group != node.id, known[group] != nil else { continue }
            if grouped[group] == nil { order.append(group) }
            grouped[group, default: []].append(node)
        }
        func region(_ group: String, _ members: [WorkGraphNode]) -> Self {
            let places = members.compactMap { positions[$0.id] }
            return Self(groupID: group, title: known[group]!.label, members: members.map(\.id),
                        minX: places.map(\.x).min()!, maxX: places.map(\.x).max()!,
                        firstLayer: places.map(\.layer).min()!, lastLayer: places.map(\.layer).max()!)
        }
        var result: [Self] = []
        for group in order {
            let members = grouped[group]!
            let box = region(group, members)
            let memberIDs = Set(box.members)
            let overlapsOther = nodes.contains { node in
                guard !memberIDs.contains(node.id), let p = positions[node.id] else { return false }
                return (box.firstLayer...box.lastLayer).contains(p.layer) && p.x > box.minX - 1 && p.x < box.maxX + 1
            }
            if !overlapsOther { result.append(box); continue }
            let layers = Dictionary(grouping: members, by: { positions[$0.id]!.layer })
            for layer in layers.keys.sorted() {
                let row = nodes.filter { positions[$0.id]?.layer == layer }.sorted { positions[$0.id]!.x < positions[$1.id]!.x }
                var run: [WorkGraphNode] = []
                for node in row {
                    if memberIDs.contains(node.id) { run.append(node) } else if !run.isEmpty {
                        result.append(region(group, run))
                        run = []
                    }
                }
                if !run.isEmpty { result.append(region(group, run)) }
            }
        }
        return result
    }
}

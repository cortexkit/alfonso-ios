import Foundation

/// Where each step of a run sits on the chart: a pure function of the steps,
/// so the same steps always give the same chart. The chart reads like roots:
/// the first steps centred at the top, each later step under its parents.
///
/// - Layers come from the longest path from the roots, the steps with no
///   parent the reply names. A step sits one layer below its lowest parent.
/// - Across, a step aims at the middle of its direct parents (`x`, in card
///   widths plus a gap). Steps that share the same parents spread evenly
///   around that point. Among such siblings, those with steps below them
///   take the middle and those with nothing below sit to their right, so a
///   campaign's chain of slices runs straight down with each slice's mason
///   beside it. Roots spread around 0 in start order. Groups of siblings go
///   left to right by the middle of their parents, each kept together, which
///   keeps most links from crossing; parents that interleave can still cross. Within each group a retry (a label ending `· attempt N`
///   with the same parents as the step it retries) comes right after that
///   step.
/// - Steps in a layer then keep at least one card width apart, each moved as
///   little as the others allow (`spreadApart`), and the whole chart shifts
///   so its leftmost step sits at 0.
/// - A parent the step also reaches through another parent is implied, so it
///   is neither drawn nor counted (`withoutImpliedParents`).
/// - Parents the reply doesn't name (a truncated reply can point at steps it
///   left out) are skipped.
/// - A cycle, which prefrontal never sends, is broken by setting aside the edges
///   into the earliest step left waiting on one, so the layout always ends.
///
/// Takes time near-linear in the steps and edges (a heap picks the next
/// ready step), plus the work of moving retries beside their attempts.
struct WorkGraphLayout: Equatable, Sendable {
    struct Position: Equatable, Hashable, Sendable {
        /// 0 for the roots, growing downwards.
        let layer: Int
        /// The step's left edge, in card widths plus a gap: 0 for the
        /// leftmost step of the chart, growing rightwards. Steps in a layer
        /// are at least 1 apart; a value can be fractional, as when one step
        /// sits centred under two.
        let x: Double
    }

    struct Edge: Equatable, Hashable, Sendable {
        let parent: String
        let child: String
    }

    /// Every step's place, by step id.
    let positions: [String: Position]
    /// Each layer's step ids, left to right.
    let layers: [[String]]
    /// The x of the chart's rightmost step: the chart is this plus one card
    /// wide.
    let width: Double
    /// The middle of the top layer, where the chart opens centred.
    let topCentre: Double
    /// The edges to draw, ordered by child in start order and then by the
    /// child's own order of parents. An edge a longer path already implies
    /// is left out.
    let edges: [Edge]
    /// Edges set aside to break a cycle, in the same order. Empty for every
    /// graph prefrontal is documented to send.
    let brokenEdges: [Edge]
    /// Only explicit groups whose header node is present in this reply.
    let groups: [WorkGraphGroupRegion]

    init(nodes: [WorkGraphNode]) {
        let nodes = WorkGraph.deduplicated(nodes)
        let count = nodes.count
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(count)
        for (index, node) in nodes.enumerated() { indexByID[node.id] = index }

        // Parents the reply names, each once, without the step itself; an edge
        // from a step to itself is a cycle and is set aside as one.
        var parents: [[Int]] = Array(repeating: [], count: count)
        var children: [[Int]] = Array(repeating: [], count: count)
        var selfLoops: Set<Int> = []
        for (child, node) in nodes.enumerated() {
            var seen: Set<Int> = []
            for parentID in node.parents {
                guard let parent = indexByID[parentID], seen.insert(parent).inserted else { continue }
                if parent == child { selfLoops.insert(child); continue }
                parents[child].append(parent)
                children[parent].append(child)
            }
        }

        // Kahn's topological order, always taking the earliest ready step in
        // start order, which makes the order (and so any cycle break) fixed.
        var waitingOn = parents.map(\.count)
        var placed = Array(repeating: false, count: count)
        var layer = Array(repeating: 0, count: count)
        var broken: Set<Int64> = []
        var ready = MinHeap()
        for index in 0..<count where waitingOn[index] == 0 { ready.push(index) }
        var nextUnplaced = 0
        var placedCount = 0
        while placedCount < count {
            let step: Int
            if let next = ready.pop() {
                step = next
            } else {
                // Only steps on a cycle are left: set aside the edges into the
                // earliest one from steps not yet placed, and place it.
                while placed[nextUnplaced] { nextUnplaced += 1 }
                step = nextUnplaced
                for parent in parents[step] where !placed[parent] {
                    broken.insert(Self.key(parent: parent, child: step))
                }
            }
            if placed[step] { continue }
            placed[step] = true
            placedCount += 1
            var depth = 0
            for parent in parents[step] where placed[parent] && !broken.contains(Self.key(parent: parent, child: step)) {
                depth = max(depth, layer[parent] + 1)
            }
            layer[step] = depth
            for child in children[step] {
                waitingOn[child] -= 1
                if waitingOn[child] == 0 && !placed[child] { ready.push(child) }
            }
        }

        let keptParents: [[Int]] = parents.enumerated().map { child, list in
            list.filter { !broken.contains(Self.key(parent: $0, child: child)) }
        }
        let directParents = Self.withoutImpliedParents(keptParents, layer: layer)

        // Each layer in start order, then retries moved beside what they retry.
        let layerCount = (layer.max() ?? -1) + 1
        var members: [[Int]] = Array(repeating: [], count: layerCount)
        for index in 0..<count { members[layer[index]].append(index) }
        members = members.map { Self.placingRetries($0, nodes: nodes, parents: keptParents) }

        // Across, top layer first so each step's parents already have theirs.
        var x = Array(repeating: 0.0, count: count)
        for (index, row) in members.enumerated() {
            // Siblings: the steps of this layer with the same direct parents,
            // in the layer's order. Each group spreads around the middle of
            // its parents (around 0 for the roots).
            var groupOf: [[Int]: Int] = [:]
            var groups: [[Int]] = []
            for step in row {
                let key = directParents[step].sorted()
                if let group = groupOf[key] { groups[group].append(step) } else {
                    groupOf[key] = groups.count
                    groups.append([step])
                }
            }
            // Groups go left to right by the middle of their parents, each
            // kept together, which keeps most links from crossing.
            let centred = groups.enumerated().map { order, group in
                let parentsOfGroup = directParents[group[0]]
                let centre = parentsOfGroup.isEmpty
                    ? 0 : parentsOfGroup.reduce(0.0) { $0 + x[$1] } / Double(parentsOfGroup.count)
                return (group: group, centre: centre, order: order)
            }.sorted { ($0.centre, $0.order) < ($1.centre, $1.order) }
            var wanted: [(step: Int, x: Double)] = []
            for (group, centre, _) in centred {
                // Under shared parents, those that lead on take the middle and
                // the rest sit to their right. With only one kind, or for the
                // roots, which keep start order, all of them share the middle.
                let isRoots = directParents[group[0]].isEmpty
                let leadsOn = group.filter { !children[$0].isEmpty }
                let ends = group.filter { children[$0].isEmpty }
                let split = !isRoots && !leadsOn.isEmpty && !ends.isEmpty
                let middle = split ? leadsOn : group
                let right = split ? ends : []
                let first = centre - Double(middle.count - 1) / 2
                for (offset, step) in (middle + right).enumerated() {
                    wanted.append((step, first + Double(offset)))
                }
            }
            // Group membership changes only horizontal ordering, never layers
            // or dependencies. Missing group headers leave the old order intact.
            var buckets: [String: [(step: Int, x: Double)]] = [:]
            var order: [String] = []
            for item in wanted {
                let group = nodes[item.step].group.flatMap { indexByID[$0] != nil ? $0 : nil }
                let key = group.map { "group:\($0)" } ?? "node:\(item.step)"
                if buckets[key] == nil { order.append(key) }
                buckets[key, default: []].append(item)
            }
            wanted = order.flatMap { buckets[$0] ?? [] }
            let spread = Self.spreadApart(wanted.map(\.x))
            for (slot, entry) in wanted.enumerated() { x[entry.step] = spread[slot] }
            members[index] = wanted.map(\.step)
        }

        let left = x.min() ?? 0
        var positions: [String: Position] = [:]
        positions.reserveCapacity(count)
        for index in 0..<count {
            positions[nodes[index].id] = Position(layer: layer[index], x: x[index] - left)
        }
        self.positions = positions
        self.layers = members.map { $0.map { nodes[$0].id } }
        self.groups = WorkGraphGroupRegion.regions(nodes: nodes, positions: positions)
        self.width = (x.max() ?? 0) - left
        if let top = members.first, let leftmost = top.first, let rightmost = top.last {
            topCentre = (x[leftmost] + x[rightmost]) / 2 - left
        } else {
            topCentre = 0
        }

        var edges: [Edge] = []
        var brokenEdges: [Edge] = []
        for child in 0..<count {
            if selfLoops.contains(child) {
                brokenEdges.append(Edge(parent: nodes[child].id, child: nodes[child].id))
            }
            let direct = Set(directParents[child])
            for parent in parents[child] {
                let edge = Edge(parent: nodes[parent].id, child: nodes[child].id)
                if broken.contains(Self.key(parent: parent, child: child)) {
                    brokenEdges.append(edge)
                } else if direct.contains(parent) {
                    edges.append(edge)
                }
            }
        }
        self.edges = edges
        self.brokenEdges = brokenEdges
    }

    private static func key(parent: Int, child: Int) -> Int64 {
        Int64(parent) << 32 | Int64(child)
    }

    // MARK: Spreading a layer

    /// Places steps that want the positions `wanted`, in the order given, so
    /// that each is at least 1 right of the one before, moving them as little
    /// as possible in total (least squares). A run of steps that crowd
    /// each other moves as one block, centred on what its steps want, so a
    /// crowded layer stays under its parents instead of being pushed to one
    /// side.
    ///
    /// Subtracting each step's place in line turns "at least 1 apart" into
    /// "never decreasing"; pooling adjacent blocks whose means fall out of
    /// order gives the closest never-decreasing sequence; adding the places
    /// back gives the positions. Linear in the steps.
    static func spreadApart(_ wanted: [Double]) -> [Double] {
        var blocks: [(sum: Double, count: Int)] = []
        for (index, value) in wanted.enumerated() {
            blocks.append((value - Double(index), 1))
            while blocks.count > 1 {
                let last = blocks[blocks.count - 1], before = blocks[blocks.count - 2]
                guard before.sum / Double(before.count) > last.sum / Double(last.count) else { break }
                blocks.removeLast(2)
                blocks.append((before.sum + last.sum, before.count + last.count))
            }
        }
        var placed: [Double] = []
        placed.reserveCapacity(wanted.count)
        for block in blocks {
            let mean = block.sum / Double(block.count)
            for _ in 0..<block.count { placed.append(mean + Double(placed.count)) }
        }
        return placed
    }

    // MARK: Implied parents

    /// Each step's parents without those it already descends from through
    /// another parent. A campaign's slice names every earlier slice it waits
    /// on, though each earlier one is already behind the slice just before
    /// it. Drawing those links would fan a line from the first slice to every
    /// later one, and centring a slice under all of them would push the
    /// chart one column right per slice. The steps reached stay the same, and
    /// layers don't change, since a step sits below its deepest parent either
    /// way.
    ///
    /// Works in layer order, so each step's parents already have their
    /// ancestors, kept as one bit per step: about 125 KiB for 1,000 steps.
    static func withoutImpliedParents(_ parents: [[Int]], layer: [Int]) -> [[Int]] {
        let count = parents.count
        let words = (count + 63) / 64
        var ancestors = [UInt64](repeating: 0, count: count * words)
        let order = (0..<count).sorted { layer[$0] != layer[$1] ? layer[$0] < layer[$1] : $0 < $1 }
        for step in order {
            for parent in parents[step] {
                ancestors[step * words + parent / 64] |= 1 << UInt64(parent % 64)
                for word in 0..<words {
                    ancestors[step * words + word] |= ancestors[parent * words + word]
                }
            }
        }
        func descends(_ step: Int, from ancestor: Int) -> Bool {
            ancestors[step * words + ancestor / 64] & (1 << UInt64(ancestor % 64)) != 0
        }
        return parents.map { list in
            list.filter { parent in !list.contains { other in other != parent && descends(other, from: parent) } }
        }
    }

    // MARK: Retries

    /// A label's step and attempt: "Seat 3 · grok-4.7 · attempt 2" is
    /// attempt 2 of "Seat 3 · grok-4.7", and a label without the suffix is
    /// attempt 1.
    static func attempt(of label: String) -> (base: String, number: Int) {
        let marker = " · attempt "
        guard let range = label.range(of: marker, options: .backwards),
              let number = Int(label[range.upperBound...]), number >= 2
        else { return (label, 1) }
        return (String(label[..<range.lowerBound]), number)
    }

    /// One layer's steps with each retry moved to sit right after the step
    /// it retries: the step in the layer with the same parents and base label
    /// and the highest attempt below the retry's (the earliest such, if
    /// several). A retry with no such step stays in its start-order place.
    private static func placingRetries(_ row: [Int], nodes: [WorkGraphNode], parents: [[Int]]) -> [Int] {
        struct Family: Hashable {
            let base: String
            let parents: [Int]
        }
        var families: [Family: [(number: Int, step: Int)]] = [:]
        var retries: [(number: Int, step: Int, family: Family)] = []
        for step in row {
            let attempt = attempt(of: nodes[step].label)
            let family = Family(base: attempt.base, parents: parents[step].sorted())
            families[family, default: []].append((attempt.number, step))
            if attempt.number >= 2 { retries.append((attempt.number, step, family)) }
        }
        guard !retries.isEmpty else { return row }

        var order = row
        // Lower attempts first, so attempt 3 follows attempt 2 once that has
        // moved beside attempt 1.
        for retry in retries.sorted(by: { ($0.number, $0.step) < ($1.number, $1.step) }) {
            let earlier = families[retry.family, default: []].filter { $0.number < retry.number }
            guard let best = earlier.map(\.number).max(),
                  let target = earlier.filter({ $0.number == best }).map(\.step).min(),
                  let from = order.firstIndex(of: retry.step)
            else { continue }
            order.remove(at: from)
            guard let at = order.firstIndex(of: target) else { order.insert(retry.step, at: from); continue }
            order.insert(retry.step, at: at + 1)
        }
        return order
    }
}

/// The smallest-first queue of step indexes Kahn's order draws from.
private struct MinHeap {
    private var items: [Int] = []

    mutating func push(_ value: Int) {
        items.append(value)
        var child = items.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard items[child] < items[parent] else { break }
            items.swapAt(child, parent)
            child = parent
        }
    }

    mutating func pop() -> Int? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var parent = 0
            while true {
                let left = parent * 2 + 1
                let right = left + 1
                var smallest = parent
                if left < items.count && items[left] < items[smallest] { smallest = left }
                if right < items.count && items[right] < items[smallest] { smallest = right }
                if smallest == parent { break }
                items.swapAt(parent, smallest)
                parent = smallest
            }
        }
        return first
    }
}

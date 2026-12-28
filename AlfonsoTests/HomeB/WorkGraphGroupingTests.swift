import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct WorkGraphGroupingTests {
    private func withoutGroups(_ nodes: [WorkGraphNode]) -> [WorkGraphNode] {
        nodes.map {
            WorkGraphNode(id: $0.id, kind: $0.kind, label: $0.label, state: $0.state,
                          startedAtMs: $0.startedAtMs, endedAtMs: $0.endedAtMs, model: $0.model,
                          variant: $0.variant, session: $0.session, parents: $0.parents,
                          detail: $0.detail, replaced: $0.replaced)
        }
    }

    @Test func realRoundAndSliceGroupsDecodeIndependentlyOfDependencies() throws {
        let graph = try WorkGraphSamples.graph("grouped-rounds-and-retries")
        #expect(graph.nodes.first { $0.id == "ask:opaque-convergence-question" }?.group == "round:ct_wg_grouped:0")
        #expect(graph.nodes.first { $0.id == "execution:grouped-execution-retry" }?.group == "item:grouped-slice")
        let layout = WorkGraphLayout(nodes: graph.nodes)
        let old = WorkGraphLayout(nodes: withoutGroups(graph.nodes))
        #expect(layout.edges == old.edges)
        #expect(layout.brokenEdges == old.brokenEdges)
        #expect(layout.positions.mapValues(\.layer) == old.positions.mapValues(\.layer))
        #expect(Set(layout.groups.map(\.title)) == ["Round 1", "Round 2", "Slice 1: Draw the delegation tree"])
        let members = layout.groups.flatMap(\.members)
        #expect(Set(members) == Set(graph.nodes.filter { $0.group != nil }.map(\.id)))
        #expect(members.count == Set(members).count)
    }

    @Test func groupMembersAreContiguousWithinEachLayerAndRetriesStaySiblings() {
        let nodes = [
            WorkGraphNode(id: "round", kind: "round", label: "Round", state: .done),
            WorkGraphNode(id: "a", kind: "seat", label: "Seat", state: .failed, parents: ["round"], group: "round"),
            WorkGraphNode(id: "outside", kind: "step", label: "Outside", state: .done, parents: ["round"]),
            WorkGraphNode(id: "retry", kind: "seat", label: "Seat · attempt 2", state: .done, parents: ["round"], group: "round"),
        ]
        let layout = WorkGraphLayout(nodes: nodes)
        let row = layout.layers[1]
        #expect(row == ["a", "retry", "outside"])
        #expect(layout.positions["a"]?.layer == layout.positions["retry"]?.layer)
        #expect(layout.groups.count == 1)
        #expect(layout.groups.first?.members == ["a", "retry"])
    }

    @Test func aMissingGroupNodeStaysExactlyUngrouped() throws {
        let graph = try WorkGraphSamples.graph("truncated-round-group")
        #expect(graph.truncated && graph.nodes.count == 1000)
        let seat = try #require(graph.nodes.first { $0.group != nil })
        #expect(seat.kind == "seat")
        #expect(!graph.nodes.contains { $0.id == seat.group })
        let start = ContinuousClock.now
        let layout = WorkGraphLayout(nodes: graph.nodes)
        print("truncated-round-group: 1000-node layout took \(start.duration(to: .now)); \(layout.layers.first?.count ?? 0) nodes in the first layer")
        #expect(layout.groups.isEmpty)
        #expect(layout == WorkGraphLayout(nodes: withoutGroups(graph.nodes)))
    }

    @Test func groupBoxesNeverEncloseUnrelatedCardsAndHeadersHaveTheirOwnSpace() throws {
        for name in ["grouped-rounds-and-retries", "campaign-slices-masons", "multi-round-campaign"] {
            let graph = try WorkGraphSamples.graph(name)
            let layout = WorkGraphLayout(nodes: graph.nodes)
            let counts = Dictionary(grouping: layout.groups, by: \.groupID).mapValues(\.count)
            print("\(name) group regions: \(counts.sorted { $0.key < $1.key })")
            for group in layout.groups {
                let box = WorkGraphGeometry.frame(of: group, in: layout)
                for (id, position) in layout.positions {
                    let origin = WorkGraphGeometry.origin(of: position, in: layout)
                    let card = CGRect(origin: origin, size: CGSize(width: WorkGraphGeometry.cardWidth, height: WorkGraphGeometry.cardHeight))
                    if group.members.contains(id) {
                        #expect(box.contains(card))
                        #expect(card.minY >= box.minY + WorkGraphGeometry.groupHeaderHeight)
                    } else {
                        #expect(!box.intersects(card), "\(name): \(id) is inside \(group.groupID)")
                    }
                }
            }
        }
    }

    @Test func allTaggedGraphsUseTheProductionDecoderAndKeepUnknownGroupsOpen() throws {
        for name in WorkGraphSamples.graphSamples {
            let graph = try WorkGraphSamples.graph(name)
            #expect(!graph.nodes.isEmpty)
        }
        let json = Data(#"{"id":"n","kind":"future","label":"Unknown","state":"thinking","parents":[],"group":"future-round","future":true}"#.utf8)
        let node = try JSONDecoder().decode(WorkGraphNode.self, from: json)
        #expect(node.group == "future-round")
        #expect(node.state == .unknown("thinking"))
        #expect(WorkGraphLayout(nodes: [node]).groups.isEmpty)
    }
}

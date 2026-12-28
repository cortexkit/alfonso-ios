import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct WorkGraphLayoutTests {
    private typealias Position = WorkGraphLayout.Position

    private static func layout(_ sample: String) throws -> (WorkGraph, WorkGraphLayout) {
        let graph = try WorkGraphSamples.graph(sample)
        return (graph, WorkGraphLayout(nodes: graph.nodes))
    }

    /// Each layer's labels with their x, top to bottom.
    private static func rows(_ graph: WorkGraph, _ layout: WorkGraphLayout) -> [[String]] {
        let labels = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0.label) })
        return layout.layers.map { row in
            row.map { "\(labels[$0]!)@\(String(format: "%g", layout.positions[$0]!.x))" }
        }
    }

    private static func node(_ id: String, _ parents: [String] = [], label: String? = nil) -> WorkGraphNode {
        WorkGraphNode(id: id, kind: "step", label: label ?? id, state: .done, parents: parents)
    }

    @Test func theLiveConsultFansOutUnderItsGather() throws {
        let (graph, layout) = try Self.layout("live-consult")
        #expect(Self.rows(graph, layout) == [
            ["Classify@1.5"],
            ["Gather@1.5"],
            ["Seat 1@0", "Seat 2@1", "Seat 3@2",
             "Seat 3 · attempt 2@3"],
        ])
        // The first steps are centred over the seats that fan out below.
        #expect(layout.width == 3)
        #expect(layout.topCentre == 1.5)
        let gather = "attempt:ct_wg_live:gather:-1::1:0"
        #expect(layout.edges == [WorkGraphLayout.Edge(parent: "attempt:ct_wg_live:classify:-1::1:0", child: gather)]
                + graph.nodes.dropFirst(2).map { WorkGraphLayout.Edge(parent: gather, child: $0.id) })
        #expect(layout.brokenEdges.isEmpty)
    }

    /// Each part keeps its gather, seats and synthesis beneath it; the
    /// parent's synthesis, whose parents are the two parts, sits one layer
    /// below them, centred between them, pushing the two gathers apart.
    @Test func thePartitionedConsultKeepsEachPartBeneathIt() throws {
        let (graph, layout) = try Self.layout("partitioned-consult")
        #expect(Self.rows(graph, layout) == [
            ["Classify@1.5"],
            ["Part 1@1", "Part 2@2"],
            ["Gather@0.5", "Synthesis@1.5", "Gather@2.5"],
            ["Seat 1@0", "Seat 2@1",
             "Seat 1@2", "Seat 2@3"],
            ["Synthesis@0.5", "Synthesis@2.5"],
        ])
        #expect(layout.positions["attempt:ct_wg_split_p1:gather:-1::1:0"] == Position(layer: 2, x: 0.5))
        #expect(layout.positions["attempt:ct_wg_split_p2:gather:-1::1:0"] == Position(layer: 2, x: 2.5))
        #expect(layout.positions["attempt:ct_wg_split:synthesize:-1:aggregator:1:0"] == Position(layer: 2, x: 1.5))
        #expect(layout.positions["attempt:ct_wg_split_p1:synthesize:-1:aggregator:1:0"] == Position(layer: 4, x: 0.5))
        #expect(layout.positions["attempt:ct_wg_split_p2:synthesize:-1:aggregator:1:0"] == Position(layer: 4, x: 2.5))
        #expect(layout.edges.count == 14)
    }

    /// The reply lists a round's seats before the round and a slice's
    /// verifier before the slice; layers follow the edges, not the listing.
    @Test func theCampaignLaysOutByItsEdges() throws {
        let (graph, layout) = try Self.layout("campaign-slices-masons")
        #expect(Self.rows(graph, layout) == [
            ["Gather@0.5"],
            ["Clarifying question@0.5"],
            ["Round 1@0.5"],
            ["Seat 1@0", "Seat 2@1"],
            ["Aggregate@0.5"],
            ["Slice plan@0.5", "Convergence decision@1.5"],
            ["Mint@0.5"],
            ["Slice 1: Move the loader into routing-core@0.5"],
            ["Slice 2: Point the module at the shared loader@0.5", "Verify slice 1@1.5", "Mason@2.5"],
            ["Mason@0", "Mason · attempt 2@1"],
        ])
        // The chain from gather to the last slice runs straight down, with
        // each slice's verifier and mason to its right; the last slice's
        // mason and its retry spread under it.
        #expect(layout.positions["execution:x_wg_s2a"] == Position(layer: 9, x: 0))
        #expect(layout.positions["execution:x_wg_s2b"] == Position(layer: 9, x: 1))
        #expect(layout.edges.count == 15)
    }

    /// Only the successful gather continues to the seats; the failed
    /// attempts remain beside it without acquiring descendants.
    @Test func aRetriedGatherLaysOutItsAttemptsAndDescendants() throws {
        let (graph, layout) = try Self.layout("retried-gather-consult")
        let attempts = graph.nodes.filter { $0.kind == "gather" }
        let positions = try attempts.map { try #require(layout.positions[$0.id]) }
        #expect(positions.map(\.layer) == [1, 1, 1])
        let columns = positions.map(\.x).sorted()
        #expect(columns[1] - columns[0] == 1)
        #expect(columns[2] - columns[1] == 1)
        let seats = graph.nodes.filter { $0.kind == "seat" }
        for seat in seats {
            #expect(layout.positions[seat.id]?.layer == 2)
            #expect(layout.edges.contains(.init(parent: attempts[2].id, child: seat.id)))
        }
        #expect(layout.edges.count == 7)
    }

    /// Each layer's labels, in any order: the multi-round samples are about
    /// which step follows which, not where in a row a seat sits.
    private static func layers(_ graph: WorkGraph, _ layout: WorkGraphLayout) -> [[String]] {
        let labels = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0.label) })
        return layout.layers.map { row in row.map { labels[$0]! }.sorted() }
    }

    /// Between rounds, a sessionless evidence increment joins round 1's seats
    /// and the reader they asked for; round 2's seats hang from it alone, so
    /// no line crosses from every seat of one round to every seat of the next.
    @Test func aMultiRoundConsultPassesThroughItsIncrement() throws {
        let (graph, layout) = try Self.layout("multi-round-consult")
        #expect(Self.layers(graph, layout) == [
            ["Classify"],
            ["Gather"],
            ["Round 1 · Seat 1", "Round 1 · Seat 2"],
            ["Reader · interpret"],
            ["Evidence increment · round 2"],
            ["Round 2 · Seat 1", "Round 2 · Seat 2"],
            ["Synthesis"],
        ])
        // Prefrontal sends twelve parent links. A seat's link straight to the
        // increment is implied by its path through the reader, so the chart
        // draws ten.
        #expect(layout.edges.count == 10)
        #expect(layout.brokenEdges.isEmpty)
    }

    /// The step that applies the head's rulings runs before round 1's seats,
    /// and a targeted regather is round 2's seats' only parent.
    @Test func aMultiRoundCampaignRunsRulingsFirstAndRegathersBetweenRounds() throws {
        let (graph, layout) = try Self.layout("multi-round-campaign")
        #expect(Self.layers(graph, layout) == [
            ["Gather"],
            ["Round 1"],
            ["Ruling application"],
            ["Seat 1", "Seat 2"],
            ["Aggregate"],
            ["Regather", "Round 2"],
            ["Seat 1", "Seat 2"],
            ["Aggregate"],
        ])
        #expect(layout.edges.count == 12)
        #expect(layout.brokenEdges.isEmpty)
    }

    /// A retried gather feeds the seats only from the attempt that worked;
    /// the attempts it replaced end under Classify with nothing below them.
    @Test func aRetriedGatherFeedsTheSeatsOnlyFromItsLastAttempt() throws {
        let (graph, layout) = try Self.layout("retried-gather-consult")
        #expect(Self.layers(graph, layout) == [
            ["Classify"],
            ["Gather", "Gather · attempt 2", "Gather · attempt 3"],
            ["Seat 1", "Seat 2"],
            ["Synthesis"],
        ])
        #expect(layout.edges.count == 7)
        #expect(layout.brokenEdges.isEmpty)
    }

    /// A campaign capped at one round shows no second round; its decisions
    /// and slice plan hang from the last aggregate that ran.
    @Test func aCappedCampaignShowsNoRoundItNeverRan() throws {
        let (graph, layout) = try Self.layout("capped-campaign")
        #expect(Self.layers(graph, layout) == [
            ["Gather"],
            ["Round 1"],
            ["Seat 1", "Seat 2"],
            ["Aggregate"],
            ["Campaign slice dispatch", "Convergence decision", "Slice plan"],
        ])
        #expect(layout.edges.count == 8)
        #expect(layout.brokenEdges.isEmpty)
    }

    /// A truncated reply's steps can name parents it left out: those edges
    /// are skipped, and a step whose every parent was left out is a root.
    @Test func edgesToOmittedStepsAreSkipped() {
        let layout = WorkGraphLayout(nodes: [
            Self.node("a"),
            Self.node("b", ["a", "omitted-1"]),
            Self.node("c", ["omitted-2"]),
        ])
        #expect(layout.positions == [
            "a": Position(layer: 0, x: 0),
            "b": Position(layer: 1, x: 0),
            "c": Position(layer: 0, x: 1),
        ])
        #expect(layout.edges == [WorkGraphLayout.Edge(parent: "a", child: "b")])
        #expect(layout.brokenEdges.isEmpty)
        // Two roots: the chart opens centred between them, not on the first.
        #expect(layout.topCentre == 0.5)
    }

    /// A retry sits right after the attempt it retries, even when steps that
    /// started between them come first in start order. A retry's later
    /// attempt follows the earlier one; a label like a retry under other
    /// parents stays with its own parents' steps, so no link crosses into
    /// another group.
    @Test func retriesSitBesideTheAttemptTheyRetry() {
        let layout = WorkGraphLayout(nodes: [
            Self.node("p"),
            Self.node("q"),
            Self.node("a1", ["p"], label: "Seat 1"),
            Self.node("b", ["p"], label: "Seat 2"),
            Self.node("a3", ["p"], label: "Seat 1 · attempt 3"),
            Self.node("c", ["p"], label: "Seat 3"),
            Self.node("a2", ["p"], label: "Seat 1 · attempt 2"),
            Self.node("other", ["q"], label: "Seat 2 · attempt 2"),
            Self.node("d", ["p"], label: "Designer · session 2 · turn 1"),
        ])
        #expect(layout.layers == [["p", "q"], ["a1", "a2", "a3", "b", "c", "d", "other"]])
        let x = { (id: String) in layout.positions[id]!.x }
        #expect(x("a2") - x("a1") == 1)
        #expect(x("a3") - x("a2") == 1)
        #expect(x("other") - x("d") == 1)
    }

    /// An audit with an evidence gather between rounds reads straight down
    /// its middle: each gather and the synthesis centred under the seats
    /// that feed it, each round's seats spread under the gather before them.
    @Test func aMultiRoundAuditReadsDownItsMiddle() {
        let layout = WorkGraphLayout(nodes: [
            Self.node("classify"),
            Self.node("gather", ["classify"]),
            Self.node("r1s1", ["gather"]), Self.node("r1s2", ["gather"]),
            Self.node("gather2", ["r1s1", "r1s2"]),
            Self.node("r2s1", ["gather2"]), Self.node("r2s2", ["gather2"]),
            Self.node("synthesis", ["r2s1", "r2s2"]),
        ])
        #expect(layout.layers == [
            ["classify"], ["gather"], ["r1s1", "r1s2"], ["gather2"], ["r2s1", "r2s2"], ["synthesis"],
        ])
        for id in ["classify", "gather", "gather2", "synthesis"] { #expect(layout.positions[id]?.x == 0.5) }
        for id in ["r1s1", "r2s1"] { #expect(layout.positions[id]?.x == 0) }
        for id in ["r1s2", "r2s2"] { #expect(layout.positions[id]?.x == 1) }
        #expect(layout.edges.count == 9)
        #expect(layout.topCentre == 0.5)
    }

    /// A crowded layer moves as one block centred on where its steps aim,
    /// rather than being pushed to one side; steps already far enough apart
    /// stay put.
    @Test func aCrowdedLayerSpreadsAroundWhereItAims() {
        #expect(WorkGraphLayout.spreadApart([0, 0, 0]) == [-1, 0, 1])
        #expect(WorkGraphLayout.spreadApart([0, 5]) == [0, 5])
        #expect(WorkGraphLayout.spreadApart([0, 0.5]) == [-0.25, 0.75])
        #expect(WorkGraphLayout.spreadApart([-3, -2, -1, 0, 1, 2, 0.5]).enumerated().allSatisfy { index, value in
            index == 0 || value - WorkGraphLayout.spreadApart([-3, -2, -1, 0, 1, 2, 0.5])[index - 1] >= 1 - 1e-9
        })
        #expect(WorkGraphLayout.spreadApart([]) == [])
    }

    @Test func attemptLabelsParse() {
        func attempt(_ label: String) -> String {
            let parsed = WorkGraphLayout.attempt(of: label)
            return "\(parsed.base)#\(parsed.number)"
        }
        #expect(attempt("Mason · attempt 2") == "Mason#2")
        #expect(attempt("Seat 3 · attempt 12") == "Seat 3#12")
        #expect(attempt("Mason") == "Mason#1")
        #expect(attempt("Designer · session 2 · turn 1") == "Designer · session 2 · turn 1#1")
        #expect(attempt("Mason · attempt x") == "Mason · attempt x#1")
        #expect(attempt("Mason · attempt 1") == "Mason · attempt 1#1")
    }

    /// A child sits under the middle of its parents where its layer leaves
    /// room.
    @Test func aChildSitsUnderItsParents() {
        let layout = WorkGraphLayout(nodes: [
            Self.node("r1"), Self.node("r2"), Self.node("r3"), Self.node("r4"), Self.node("r5"),
            Self.node("under-r5", ["r5"]),
            Self.node("between", ["r2", "r4"]),
        ])
        // "under-r5" started first, but a step's start order never pushes a
        // later one off the place it wants: "between" still sits at 2, under
        // the middle of r2 and r4.
        #expect(layout.positions["under-r5"] == Position(layer: 1, x: 4))
        #expect(layout.positions["between"] == Position(layer: 1, x: 2))

        let ordered = WorkGraphLayout(nodes: [
            Self.node("r1"), Self.node("r2"), Self.node("r3"), Self.node("r4"), Self.node("r5"),
            Self.node("between", ["r2", "r4"]),
            Self.node("under-r5", ["r5"]),
        ])
        #expect(ordered.positions["between"] == Position(layer: 1, x: 2))
        #expect(ordered.positions["under-r5"] == Position(layer: 1, x: 4))
    }

    /// A step sits one layer below its lowest parent (the longest path).
    /// A spec campaign's slices each wait on every earlier slice. The links a
    /// longer path already implies are neither drawn nor counted, so each
    /// slice sits under the one before it and its mason beside it, rather
    /// than the chart stepping one card right per slice.
    @Test func impliedLinksAreLeftOut() {
        var nodes = [Self.node("mint")]
        var slices: [String] = []
        for index in 1...6 {
            let slice = "s\(index)"
            nodes.append(Self.node(slice, ["mint"] + slices))
            nodes.append(Self.node("m\(index)", [slice]))
            slices.append(slice)
        }
        let layout = WorkGraphLayout(nodes: nodes)
        #expect(layout.edges.count == 12, "each slice and each mason keeps one drawn link")
        #expect(!layout.edges.contains(WorkGraphLayout.Edge(parent: "s1", child: "s3")))
        #expect(layout.edges.contains(WorkGraphLayout.Edge(parent: "s2", child: "s3")))
        #expect(layout.edges.contains(WorkGraphLayout.Edge(parent: "mint", child: "s1")))
        #expect(!layout.edges.contains(WorkGraphLayout.Edge(parent: "mint", child: "s2")))
        #expect(layout.width <= 1, "the chart stepped right: \(layout.width) cards wide")
        for index in 2...6 {
            #expect(layout.positions["s\(index)"]?.layer == (layout.positions["s\(index - 1)"]?.layer ?? 0) + 1)
        }
    }

    /// Only links another path implies go: two parents that don't reach each
    /// other both stay.
    @Test func independentParentsBothStay() {
        let layout = WorkGraphLayout(nodes: [
            Self.node("a"), Self.node("b"), Self.node("c", ["a", "b"]), Self.node("d", ["a", "c"]),
        ])
        #expect(Set(layout.edges) == [
            .init(parent: "a", child: "c"), .init(parent: "b", child: "c"), .init(parent: "c", child: "d"),
        ])
    }

    @Test func layersFollowTheLongestPath() {
        let layout = WorkGraphLayout(nodes: [
            Self.node("root"), Self.node("mid", ["root"]), Self.node("late", ["mid"]),
            Self.node("join", ["root", "late"]),
        ])
        #expect(layout.positions["join"]?.layer == 3)
    }

    /// Prefrontal never sends a cycle; if one arrives, the edges into the earliest
    /// step waiting on it are set aside, and the layout still ends.
    @Test func aCycleIsBrokenDeterministically() {
        let nodes = [
            Self.node("r"),
            Self.node("a", ["r", "c"]),
            Self.node("b", ["a"]),
            Self.node("c", ["b"]),
            Self.node("x", ["y"]),
            Self.node("y", ["x"]),
            Self.node("self", ["self"]),
        ]
        let layout = WorkGraphLayout(nodes: nodes)
        #expect(layout.brokenEdges == [
            WorkGraphLayout.Edge(parent: "c", child: "a"),
            WorkGraphLayout.Edge(parent: "y", child: "x"),
            WorkGraphLayout.Edge(parent: "self", child: "self"),
        ])
        #expect(layout.positions["r"] == Position(layer: 0, x: 0))
        #expect(layout.positions["a"]?.layer == 1)
        #expect(layout.positions["b"]?.layer == 2)
        #expect(layout.positions["c"]?.layer == 3)
        #expect(layout.positions["x"]?.layer == 0)
        #expect(layout.positions["y"]?.layer == 1)
        #expect(layout.positions["self"]?.layer == 0)
        #expect(layout.positions.count == nodes.count)
        #expect(!layout.edges.contains(WorkGraphLayout.Edge(parent: "c", child: "a")))
        #expect(WorkGraphLayout(nodes: nodes) == layout)
    }

    /// A graph that is one big cycle still lays out, every step placed once.
    @Test func aLongCycleEnds() {
        let count = 500
        let nodes = (0..<count).map { Self.node("n\($0)", ["n\(($0 + count - 1) % count)"]) }
        let layout = WorkGraphLayout(nodes: nodes)
        #expect(layout.positions.count == count)
        #expect(layout.brokenEdges == [WorkGraphLayout.Edge(parent: "n\(count - 1)", child: "n0")])
        #expect(layout.positions["n\(count - 1)"]?.layer == count - 1)
    }

    @Test func theSameStepsAlwaysGiveTheSameLayout() throws {
        let nodes = Self.largeGraph(count: 1_000, seed: 7)
        let first = WorkGraphLayout(nodes: nodes)
        for _ in 0..<3 { #expect(WorkGraphLayout(nodes: nodes) == first) }
        for sample in WorkGraphSamples.graphSamples {
            let graph = try WorkGraphSamples.graph(sample)
            #expect(WorkGraphLayout(nodes: graph.nodes) == WorkGraphLayout(nodes: graph.nodes))
        }
    }

    @Test func aThousandStepsAllReceivePositions() {
        let nodes = Self.largeGraph(count: 1_000, seed: 11)
        let layout = WorkGraphLayout(nodes: nodes)
        #expect(layout.positions.count == 1_000)
    }

    /// A run-shaped graph: fan-outs under earlier steps, joins over several,
    /// retries beside their attempts, and parents left out as a truncated
    /// reply would.
    private static func largeGraph(count: Int, seed: UInt64) -> [WorkGraphNode] {
        var state = seed
        func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
        var nodes: [WorkGraphNode] = []
        for index in 0..<count {
            if index == 0 { nodes.append(node("n0")); continue }
            if index > 4, next(10) == 0 {
                // A retry of a recent step, with its parents.
                let retried = nodes[index - 1 - next(3)]
                nodes.append(node("n\(index)", retried.parents, label: "\(retried.label) · attempt 2"))
                continue
            }
            var parents: [String] = []
            for _ in 0..<(1 + next(3)) {
                let back = 1 + next(min(index, 20))
                parents.append("n\(index - back)")
            }
            if next(50) == 0 { parents.append("omitted-\(index)") }
            nodes.append(node("n\(index)", parents, label: "Step \(index)"))
        }
        return nodes
    }
}

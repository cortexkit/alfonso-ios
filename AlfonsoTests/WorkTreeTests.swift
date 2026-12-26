import Foundation
import Testing
@testable import Alfonso

@MainActor
struct WorkTreeTests {
    static func entry(_ id: String, kind: String = "mason", parent: AgentWorkEntry? = nil,
                      status: String = "done") -> AgentWorkEntry {
        var row = AgentWorkEntry(kind: kind, id: id, title: id, status: status, model: nil,
                                 startedAtMs: nil, endedAtMs: nil, score: nil, session: nil)
        row.parent = parent.map { .init(id: $0.id, kind: $0.kind, title: $0.title) }
        return row
    }

    @Test func childrenFollowTheirParentsInServedOrder() {
        let parent = Self.entry("campaign", kind: "spec_campaign")
        let a = Self.entry("slice-a", parent: parent)
        let b = Self.entry("slice-b", parent: parent)
        let independent = Self.entry("independent")
        let tree = AgentWorkTree([b, a, independent, parent])
        #expect(tree.rows.map(\.entry.id) == ["campaign", "slice-b", "slice-a", "independent"])
        #expect(tree.rows.map(\.indent) == [0, 1, 1, 0])
        #expect(tree.branches.count == 2)
    }

    @Test func offPageAncestorsNestButOrphansDoNotInventHeaders() {
        let grandparent = Self.entry("campaign", kind: "spec_campaign")
        let parent = Self.entry("slice", parent: grandparent)
        let child = Self.entry("research", kind: "sidekick", parent: parent)
        let missing = Self.entry("missing")
        let orphan = Self.entry("orphan", parent: missing)
        let tree = AgentWorkTree([child, orphan], parents: [parent, grandparent, Self.entry("unreferenced")])
        #expect(tree.rows.map(\.entry.id) == ["campaign", "slice", "research", "orphan"])
        #expect(tree.rows.map(\.indent) == [0, 1, 2, 0])
    }

    @Test func deeperAncestryKeepsTheSecondIndentAndCyclesTerminate() {
        let a = Self.entry("a")
        let b = Self.entry("b", parent: a)
        let c = Self.entry("c", parent: b)
        let d = Self.entry("d", parent: c)
        #expect(AgentWorkTree([d, c, b, a]).rows.map(\.indent) == [0, 1, 2, 2])
        var cycle = a
        cycle.parent = .init(id: b.id, kind: b.kind, title: b.title)
        #expect(Set(AgentWorkTree([cycle, b]).rows.map(\.entry.id)) == ["a", "b"])
    }

    @Test func runningChildrenNestOnlyUnderRunningParentsOtherwiseCaptionTheParent() {
        let parent = Self.entry("campaign", kind: "spec_campaign", status: "running")
        let child = Self.entry("slice", parent: parent, status: "running")
        let together = AgentWorkTree([child, parent], running: true)
        #expect(together.rows.map(\.entry.id) == ["campaign", "slice"])
        #expect(together.rows.map(\.indent) == [0, 1])
        #expect(together.rows.allSatisfy { $0.parentCaption == nil })
        #expect(AgentWorkTree([child], parents: [parent], running: true).rows.map(\.entry.id) == ["campaign", "slice"])
        let finishedParent = Self.entry("campaign", kind: "spec_campaign", status: "done")
        let alone = AgentWorkTree([child], parents: [finishedParent], running: true)
        #expect(alone.rows.count == 1)
        #expect(alone.rows.first?.indent == 0)
        #expect(alone.rows.first?.parentCaption == "campaign")
    }

    @Test func pausedChildrenKeepTheirTreeAndCaptionParentsInOtherSections() {
        let parent = Self.entry("campaign", kind: "spec_campaign", status: "paused")
        let child = Self.entry("slice", parent: parent, status: "paused")
        let nested = AgentWorkTree([child], parents: [parent], paused: true)
        #expect(nested.rows.map(\.entry.id) == ["campaign", "slice"])
        #expect(nested.rows.map(\.indent) == [0, 1])
        let runningParent = Self.entry("campaign", kind: "spec_campaign", status: "running")
        let captioned = AgentWorkTree([child], parents: [runningParent], paused: true)
        #expect(captioned.rows.map(\.entry.id) == ["slice"])
        #expect(captioned.rows.first?.parentCaption == "campaign")
    }

    @Test func secondPageRenestsAndSupplementaryRowsNeverAdvanceTheCursor() async throws {
        let parent = Self.entry("parent", kind: "spec_campaign")
        let first = Self.entry("first", parent: parent)
        let second = Self.entry("second", parent: parent)
        let client = WorkTreeSampleClient([
            try Self.reply(work: [first], parents: [parent], cursor: "next"),
            try Self.reply(work: [second, parent], parents: [], cursor: nil),
        ])
        let model = AgentDetailsModel(agentID: "agent", client: client)
        await model.refresh()
        #expect(model.work.map(\.id) == ["first"])
        #expect(model.parents.map(\.id) == ["parent"])
        #expect(model.workCursor == "next")
        #expect(model.entry(id: parent.id, kind: parent.kind) == parent)
        await model.loadMoreWork()
        #expect(model.work.map(\.id) == ["first", "second", "parent"])
        #expect(model.workCursor == nil)
        let tree = AgentWorkTree(model.work, parents: model.parents)
        #expect(tree.rows.map(\.entry.id) == ["parent", "first", "second"])
        #expect(tree.rows.map(\.indent) == [0, 1, 1])
    }

    @Test func parentsMergeByKindAndIDWithFreshStateAndDoNotBecomeWork() async throws {
        let a = Self.entry("shared", kind: "mason", status: "running")
        let b = Self.entry("shared", kind: "spec_campaign", status: "dispatch")
        let updated = Self.entry("shared", kind: "mason", status: "done")
        let client = WorkTreeSampleClient([
            try Self.reply(work: [], parents: [a, b], cursor: "cursor"),
            try Self.reply(work: [], parents: [updated], cursor: nil),
        ])
        let model = AgentDetailsModel(agentID: "agent", client: client)
        await model.refresh()
        await model.loadMoreWork()
        #expect(model.parents == [updated, b])
        #expect(model.work.isEmpty)
        #expect(model.workCursor == nil)
        #expect(model.entry(id: "shared", kind: "mason")?.status == "done")
        #expect(model.entry(id: "shared", kind: "spec_campaign")?.status == "dispatch")
    }

    @Test func everyUpdatedAgentSamplePassesThroughTheProductionDecoders() async throws {
        let samples = ["broca-work", "closed-asks-first", "closed-asks-next", "consult-work", "delegation-tree",
                       "no-session-work", "revived-running-work", "running-first-page", "running-masons-page",
                       "running-work", "sidekick-lane-executions", "slice-with-parent-off-page", "timeline-first", "timeline-next"]
        for name in samples {
            let data = try Self.agentReply(name)
            let client = WorkTreeSampleClient([data])
            let page = try await client.agentDetails(agentId: "fixture")
            #expect(page == (try JSONDecoder().decode(AgentDetailsPage.self, from: data)))
        }
        let tree = try JSONDecoder().decode(AgentDetailsPage.self, from: Self.agentReply("delegation-tree"))
        #expect(tree.work.first?.parent == .init(id: "ct_tree", kind: "spec_campaign", title: "Delegation tree"))
        #expect(tree.running?.first?.parent == tree.work.first?.parent)
        #expect(tree.work.first { $0.id == "tree-slice-a" }?.executions?.count == 2)
        let offPage = try JSONDecoder().decode(AgentDetailsPage.self, from: Self.agentReply("slice-with-parent-off-page"))
        #expect(offPage.work.count == 1)
        #expect(offPage.parents.count == 1)
        #expect(offPage.parents.first?.status == "dispatch")
        #expect(offPage.workCursor != nil)
        let lanes = try JSONDecoder().decode(AgentDetailsPage.self, from: Self.agentReply("sidekick-lane-executions"))
        #expect(lanes.work.contains { $0.executions?.contains { $0.session == nil && $0.label != nil } == true })
        let revived = try JSONDecoder().decode(AgentDetailsPage.self, from: Self.agentReply("revived-running-work"))
        #expect(revived.work.first?.executions?.count == 2)
    }

    @Test func unknownParentKindsAndStatusesStayOpen() throws {
        let data = Data(#"{"work":[{"id":"c","kind":"future","title":"Child","status":"thinking","parent":{"id":"p","kind":"oracle","title":"Parent","future":true}}],"parents":[{"id":"p","kind":"oracle","title":"Parent","status":"pondering"}],"timeline":{"events":[]}}"#.utf8)
        let page = try JSONDecoder().decode(AgentDetailsPage.self, from: data)
        #expect(page.work.first?.parent?.kind == "oracle")
        #expect(AgentWorkTree(page.work, parents: page.parents).rows.map(\.entry.status) == ["pondering", "thinking"])
    }

    static func agentReply(_ name: String) throws -> Data {
        let data = try Data(contentsOf: AgentDetailsSampleTests.directory.appendingPathComponent("\(name).json"))
        let sample = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let reply = try #require(sample["reply"] as? [String: Any])
        return try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply),
                                                   method: FedOperation.agentDetails.rawValue)
    }

    static func reply(work: [AgentWorkEntry], parents: [AgentWorkEntry], cursor: String?) throws -> Data {
        func object(_ entry: AgentWorkEntry) -> [String: Any] {
            var row: [String: Any] = ["id": entry.id, "kind": entry.kind, "title": entry.title, "status": entry.status]
            if let p = entry.parent { row["parent"] = ["id": p.id, "kind": p.kind, "title": p.title] }
            return row
        }
        var reply: [String: Any] = ["work": work.map(object), "parents": parents.map(object), "timeline": ["events": []]]
        if let cursor { reply["workCursor"] = cursor }
        return try JSONSerialization.data(withJSONObject: reply)
    }
}

actor WorkTreeSampleClient: ManagementClient {
    private var replies: [Data]
    init(_ replies: [Data]) { self.replies = replies }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if replies.count > 1 { return replies.removeFirst() }
        return replies[0]
    }
}

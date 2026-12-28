import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct WorkTreeTests {
@Test func childrenFollowTheirParentsInServedOrder() {
        let parent = WorkTreeTestsHelpers.entry("campaign", kind: "spec_campaign")
        let a = WorkTreeTestsHelpers.entry("slice-a", parent: parent)
        let b = WorkTreeTestsHelpers.entry("slice-b", parent: parent)
        let independent = WorkTreeTestsHelpers.entry("independent")
        let tree = AgentWorkTree([b, a, independent, parent])
        #expect(tree.rows.map(\.entry.id) == ["campaign", "slice-b", "slice-a", "independent"])
        #expect(tree.rows.map(\.indent) == [0, 1, 1, 0])
        #expect(tree.branches.count == 2)
    }

@Test func offPageAncestorsNestButOrphansDoNotInventHeaders() {
        let grandparent = WorkTreeTestsHelpers.entry("campaign", kind: "spec_campaign")
        let parent = WorkTreeTestsHelpers.entry("slice", parent: grandparent)
        let child = WorkTreeTestsHelpers.entry("research", kind: "sidekick", parent: parent)
        let missing = WorkTreeTestsHelpers.entry("missing")
        let orphan = WorkTreeTestsHelpers.entry("orphan", parent: missing)
        let tree = AgentWorkTree([child, orphan], parents: [parent, grandparent, WorkTreeTestsHelpers.entry("unreferenced")])
        #expect(tree.rows.map(\.entry.id) == ["campaign", "slice", "research", "orphan"])
        #expect(tree.rows.map(\.indent) == [0, 1, 2, 0])
    }

@Test func deeperAncestryKeepsTheSecondIndentAndCyclesTerminate() {
        let a = WorkTreeTestsHelpers.entry("a")
        let b = WorkTreeTestsHelpers.entry("b", parent: a)
        let c = WorkTreeTestsHelpers.entry("c", parent: b)
        let d = WorkTreeTestsHelpers.entry("d", parent: c)
        #expect(AgentWorkTree([d, c, b, a]).rows.map(\.indent) == [0, 1, 2, 2])
        var cycle = a
        cycle.parent = .init(id: b.id, kind: b.kind, title: b.title)
        #expect(Set(AgentWorkTree([cycle, b]).rows.map(\.entry.id)) == ["a", "b"])
    }

@Test func runningChildrenNestOnlyUnderRunningParentsOtherwiseCaptionTheParent() {
        let parent = WorkTreeTestsHelpers.entry("campaign", kind: "spec_campaign", status: "running")
        let child = WorkTreeTestsHelpers.entry("slice", parent: parent, status: "running")
        let together = AgentWorkTree([child, parent], running: true)
        #expect(together.rows.map(\.entry.id) == ["campaign", "slice"])
        #expect(together.rows.map(\.indent) == [0, 1])
        #expect(together.rows.allSatisfy { $0.parentCaption == nil })
        #expect(AgentWorkTree([child], parents: [parent], running: true).rows.map(\.entry.id) == ["campaign", "slice"])
        let finishedParent = WorkTreeTestsHelpers.entry("campaign", kind: "spec_campaign", status: "done")
        let alone = AgentWorkTree([child], parents: [finishedParent], running: true)
        #expect(alone.rows.count == 1)
        #expect(alone.rows.first?.indent == 0)
        #expect(alone.rows.first?.parentCaption == "campaign")
    }

@Test func pausedChildrenKeepTheirTreeAndCaptionParentsInOtherSections() {
        let parent = WorkTreeTestsHelpers.entry("campaign", kind: "spec_campaign", status: "paused")
        let child = WorkTreeTestsHelpers.entry("slice", parent: parent, status: "paused")
        let nested = AgentWorkTree([child], parents: [parent], paused: true)
        #expect(nested.rows.map(\.entry.id) == ["campaign", "slice"])
        #expect(nested.rows.map(\.indent) == [0, 1])
        let runningParent = WorkTreeTestsHelpers.entry("campaign", kind: "spec_campaign", status: "running")
        let captioned = AgentWorkTree([child], parents: [runningParent], paused: true)
        #expect(captioned.rows.map(\.entry.id) == ["slice"])
        #expect(captioned.rows.first?.parentCaption == "campaign")
    }

@Test func secondPageRenestsAndSupplementaryRowsNeverAdvanceTheCursor() async throws {
        let parent = WorkTreeTestsHelpers.entry("parent", kind: "spec_campaign")
        let first = WorkTreeTestsHelpers.entry("first", parent: parent)
        let second = WorkTreeTestsHelpers.entry("second", parent: parent)
        let client = WorkTreeSampleClient([
            try WorkTreeTestsHelpers.reply(work: [first], parents: [parent], cursor: "next"),
            try WorkTreeTestsHelpers.reply(work: [second, parent], parents: [], cursor: nil),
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
        let a = WorkTreeTestsHelpers.entry("shared", kind: "mason", status: "running")
        let b = WorkTreeTestsHelpers.entry("shared", kind: "spec_campaign", status: "dispatch")
        let updated = WorkTreeTestsHelpers.entry("shared", kind: "mason", status: "done")
        let client = WorkTreeSampleClient([
            try WorkTreeTestsHelpers.reply(work: [], parents: [a, b], cursor: "cursor"),
            try WorkTreeTestsHelpers.reply(work: [], parents: [updated], cursor: nil),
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
            let data = try WorkTreeTestsHelpers.agentReply(name)
            let client = WorkTreeSampleClient([data])
            let page = try await client.agentDetails(agentId: "fixture")
            #expect(page == (try JSONDecoder().decode(AgentDetailsPage.self, from: data)))
        }
        let tree = try JSONDecoder().decode(AgentDetailsPage.self, from: WorkTreeTestsHelpers.agentReply("delegation-tree"))
        #expect(tree.work.first?.parent == .init(id: "ct_tree", kind: "spec_campaign", title: "Delegation tree"))
        #expect(tree.running?.first?.parent == tree.work.first?.parent)
        #expect(tree.work.first { $0.id == "tree-slice-a" }?.executions?.count == 2)
        let offPage = try JSONDecoder().decode(AgentDetailsPage.self, from: WorkTreeTestsHelpers.agentReply("slice-with-parent-off-page"))
        #expect(offPage.work.count == 1)
        #expect(offPage.parents.count == 1)
        #expect(offPage.parents.first?.status == "dispatch")
        #expect(offPage.workCursor != nil)
        let lanes = try JSONDecoder().decode(AgentDetailsPage.self, from: WorkTreeTestsHelpers.agentReply("sidekick-lane-executions"))
        #expect(lanes.work.contains { $0.executions?.contains { $0.session == nil && $0.label != nil } == true })
        let revived = try JSONDecoder().decode(AgentDetailsPage.self, from: WorkTreeTestsHelpers.agentReply("revived-running-work"))
        #expect(revived.work.first?.executions?.count == 2)
    }

@Test func unknownParentKindsAndStatusesStayOpen() throws {
        let data = Data(#"{"work":[{"id":"c","kind":"future","title":"Child","status":"thinking","parent":{"id":"p","kind":"oracle","title":"Parent","future":true}}],"parents":[{"id":"p","kind":"oracle","title":"Parent","status":"pondering"}],"timeline":{"events":[]}}"#.utf8)
        let page = try JSONDecoder().decode(AgentDetailsPage.self, from: data)
        #expect(page.work.first?.parent?.kind == "oracle")
        #expect(AgentWorkTree(page.work, parents: page.parents).rows.map(\.entry.status) == ["pondering", "thinking"])
    }
}

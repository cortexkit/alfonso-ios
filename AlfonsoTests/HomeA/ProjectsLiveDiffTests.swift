import Foundation
import Testing
import SubcChatAskSupport
@testable import Alfonso
@testable import AlfonsoTestSupport

// The list poll as a pipeline SOURCE: its diff enters the same door a push
// uses, the first snapshot is a baseline rather than a change, and the
// reader's own actions never announce themselves.

@Suite @MainActor struct ProjectsLiveDiffTests {
    @Test func anUnchangedPageAfterReactivationBaselinesTheNextNewAsk() async {
        let rig = rig(pendingJSON: pendingList(["ask_a"]))
        await rig.model.refresh()
        rig.hub.setActive(false)
        rig.hub.setActive(true)
        await rig.model.refresh()
        #expect(rig.model.askPagesAppliedForTesting == 1)
        #expect(rig.toasts.presentations == 0)

        await rig.client.setRecord(
            LiveUpdateTestRecords.pending(id: "ask_b", session: "s"), forRequestID: "ask_b")
        await rig.client.setPendingList(pendingList(["ask_a", "ask_b"]))
        await rig.model.refresh()
        await rig.hub.waitForFetches("ask_b")
        #expect(rig.toasts.presentations == 1)
        #expect(rig.toasts.current?.subject?.requestID == "ask_b")
        await rig.model.refresh()
        await rig.hub.waitForFetches("ask_b")
        #expect(rig.toasts.presentations == 1)
    }

    private struct Rig {
        let client: LiveUpdateTestClient
        let toasts: ToastCenter
        let hub: LiveUpdateHub
        let model: ProjectsViewModel
    }

    private func rig(pendingJSON: String) -> Rig {
        let client = LiveUpdateTestClient(pendingJSON: pendingJSON)
        let toasts = ToastCenter(lifetime: .seconds(600))
        let hub = LiveUpdateHub(toasts: toasts)
        hub.setActive(true)
        let model = ProjectsViewModel(client: client, liveHub: hub)
        return Rig(client: client, toasts: toasts, hub: hub, model: model)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func theFirstSnapshotIsABaselineNotAChange() async {
        let rig = rig(pendingJSON: pendingList(["ask_a"]))

        await rig.model.refresh()
        await waitUntil { rig.toasts.current != nil }

        // Every existing ask announcing itself at launch would be noise the
        // size of the fleet; the baseline suppresses all of it.
        #expect(rig.toasts.current == nil)
    }

    @Test func aNewAskBetweenSnapshotsAnnouncesItself() async {
        let rig = rig(pendingJSON: pendingList(["ask_a"]))
        await rig.model.refresh()

        await rig.client.setRecord(
            LiveUpdateTestRecords.pending(id: "ask_b", session: "s"), forRequestID: "ask_b")
        await rig.client.setPendingList(pendingList(["ask_a", "ask_b"]))
        await rig.model.refresh()
        await waitUntil { rig.toasts.current != nil }

        #expect(rig.toasts.current?.text == "New ask waiting.")
    }

    @Test func anAskLeavingTheListAnnouncesTheSettle() async {
        let rig = rig(pendingJSON: pendingList(["ask_a"]))
        await rig.model.refresh()

        await rig.client.setRecord(
            LiveUpdateTestRecords.resolved(id: "ask_a", canceledAt: 9_000),
            forRequestID: "ask_a")
        await rig.client.setPendingList(pendingList([]))
        await rig.model.refresh()
        await waitUntil { rig.toasts.current != nil }

        // The diff saw the row leave; the pipeline refetched and the fetched
        // record — withdrawn — supplies the words.
        #expect(rig.toasts.current?.text == "An ask was withdrawn.")
    }

    @Test func anOffscreenAnswerFoundByListPollLeavesAnotherBannerInPlace() async throws {
        let rig = rig(pendingJSON: pendingList(["ask_a"]))
        await rig.model.refresh()

        await rig.client.setRecord(
            LiveUpdateTestRecords.pending(id: "ask_b", session: "s"), forRequestID: "ask_b")
        await rig.client.setPendingList(pendingList(["ask_a", "ask_b"]))
        await rig.model.refresh()
        await rig.hub.waitForFetches("ask_b")
        let otherBanner = try #require(rig.toasts.current)
        try #require(otherBanner.requestID == "ask_b")

        await rig.client.setRecord(
            LiveUpdateTestRecords.resolved(id: "ask_a", answeredAt: 9_000), forRequestID: "ask_a")
        await rig.client.setPendingList(pendingList(["ask_b"]))
        await rig.model.refresh()
        await rig.hub.waitForFetches("ask_a")

        #expect(rig.model.pendingAsks.map(\.requestID) == ["ask_b"])
        #expect(rig.model.askEngine.liveRecord(for: "ask_a")?.answer == "An answer.")
        #expect(rig.toasts.current?.id == otherBanner.id)
        #expect(rig.toasts.presentations == 1)
    }

    @Test func aClarificationLearnedByTheListFetchReachesAnOpenDetail() async throws {
        let rig = rig(pendingJSON: pendingList(["ask_a"]))
        await rig.model.refresh()
        let openedRow = try #require(rig.model.pendingAsks.first { $0.askerSessionID == "s" })
        let detail = AskDetailView(model: rig.model.askEngine, ask: openedRow)

        // A denied detail read makes the list row the only source carrying the
        // appended entry into the shared store.
        await rig.client.setFailGets(true)
        await rig.client.setPendingList(
            pendingList(["ask_a"], threads: ["ask_a": [2_000]]))
        await rig.model.refresh()

        #expect(detail.current.thread?.map(\.atMs) == [2_000])
    }

    @Test func theReadersOwnClarificationNeverAnnouncesItself() async {
        let rig = rig(pendingJSON: pendingList(["ask_a"]))
        await rig.model.refresh()
        await rig.model.askEngine.refreshClarificationAvailability()
        _ = await rig.model.askEngine.requestClarification(
            requestID: "ask_a", requestText: "Which service?", atMs: 2_000)
        #expect(rig.model.askEngine.hasLocalActivity("ask_a"))

        // The next snapshot shows the thread the reader's own question grew.
        let echo = """
        {"requestID":"ask_a","askerSessionID":"s","question":"A test ask.","askedAt":1000,
         "thread":[{"who":"user","text":"Which service?","atMs":2000}]}
        """
        await rig.client.setRecord(echo, forRequestID: "ask_a")
        await rig.client.setPendingList("{\"asks\":[\(echo)]}")
        await rig.model.refresh()
        await rig.hub.waitForFetches("ask_a")
        #expect(rig.model.pendingAsks.first?.thread?.first?.who == "user")

        #expect(rig.toasts.current == nil)
    }

    @Test func anAgentsReplyAfterALocalClarificationStillAnnounces() async {
        let rig = rig(pendingJSON: pendingList(["ask_a"]))
        await rig.model.refresh()
        await rig.model.askEngine.refreshClarificationAvailability()
        _ = await rig.model.askEngine.requestClarification(requestID: "ask_a", requestText: "Which service?", atMs: 2_000)
        #expect(rig.model.askEngine.hasLocalActivity("ask_a"))

        let reply = """
        {"requestID":"ask_a","askerSessionID":"s","question":"A test ask.","askedAt":1000,
         "thread":[{"who":"user","text":"Which service?","atMs":2000},
                   {"who":"agent","text":"The room service.","atMs":3000}]}
        """
        await rig.client.setRecord(reply, forRequestID: "ask_a")
        await rig.client.setPendingList("{\"asks\":[\(reply)]}")
        await rig.model.refresh()
        await rig.hub.waitForFetches("ask_a")
        #expect(rig.toasts.presentations == 1)
        #expect(rig.toasts.current?.text == "New follow-up on an ask.")
    }

    @Test func theFirstSnapshotAfterReactivationRebaselinesWithoutAnnouncingOldSettles() async {
        let rig = rig(pendingJSON: pendingList(["ask_a", "ask_b"]))
        await rig.model.refresh()

        rig.hub.setActive(false)
        rig.hub.setActive(true)
        // Withdrawals can still announce; using them distinguishes a fresh
        // baseline from a poll that handled the settle but stayed quiet.
        await rig.client.setRecord(
            LiveUpdateTestRecords.resolved(id: "ask_a", canceledAt: 9_000),
            forRequestID: "ask_a")
        await rig.client.setPendingList(pendingList(["ask_b"]))
        await rig.model.refresh()
        await rig.hub.waitForFetches("ask_a")

        #expect(rig.model.pendingAsks.map(\.requestID) == ["ask_b"])
        #expect(rig.toasts.presentations == 0)

        await rig.client.setRecord(
            LiveUpdateTestRecords.resolved(id: "ask_b", canceledAt: 10_000),
            forRequestID: "ask_b")
        await rig.client.setPendingList(pendingList([]))
        await rig.model.refresh()
        await rig.hub.waitForFetches("ask_b")

        #expect(rig.model.pendingAsks.isEmpty)
        #expect(rig.toasts.presentations == 1)
        #expect(rig.toasts.current?.subject?.requestID == "ask_b")
    }

    @Test func aComputersFirstListRebaselinesWithoutAnnouncingItsExistingAsks() async {
        let first = LiveUpdateTestClient(pendingJSON: pendingList(["ask_a"]))
        let second = LiveUpdateTestClient(pendingJSON: pendingList(["ask_b"]))
        await second.setFailLists(true)
        await second.setRecord(
            LiveUpdateTestRecords.pending(id: "ask_b", session: "s"), forRequestID: "ask_b")
        let toasts = ToastCenter(lifetime: .seconds(600))
        let hub = LiveUpdateHub(toasts: toasts)
        hub.setActive(true)
        let model = ProjectsViewModel(client: first, computerClients: [first, second], liveHub: hub)

        await model.refresh()
        #expect(model.pendingAsks.map(\.requestID) == ["ask_a"])

        await second.setFailLists(false)
        await model.refresh()
        await hub.waitForFetches("ask_b")
        #expect(Set(model.pendingAsks.map(\.requestID)) == ["ask_a", "ask_b"])
        #expect(toasts.presentations == 0)

        await first.setRecord(
            LiveUpdateTestRecords.pending(id: "ask_c", session: "s"), forRequestID: "ask_c")
        await first.setPendingList(pendingList(["ask_a", "ask_c"]))
        await model.refresh()
        await hub.waitForFetches("ask_c")

        #expect(Set(model.pendingAsks.map(\.requestID)) == ["ask_a", "ask_b", "ask_c"])
        #expect(toasts.presentations == 1)
        #expect(toasts.current?.subject?.requestID == "ask_c")
    }

    @Test func aMergedPageNamesOnlyComputersWhoseListsItIncludes() async throws {
        let first = LiveUpdateTestClient(pendingJSON: pendingList(["ask_a"]))
        let second = LiveUpdateTestClient(pendingJSON: pendingList(["ask_b"]))
        await second.setFailLists(true)
        let engine = AskListViewModel(clients: [first, second])

        let partial = try await engine.readPendingAsks(fresh: true).get()
        #expect(partial.coveredComputers == [0])
        #expect(partial.computerByAsk == ["ask_a": 0])

        await second.setFailLists(false)
        let complete = try await engine.readPendingAsks(fresh: true).get()
        #expect(complete.coveredComputers == [0, 1])
        #expect(complete.computerByAsk == ["ask_a": 0, "ask_b": 1])
        #expect(partial.coveredComputers == [0])
    }

    // MARK: JSON builders

    private func pendingList(_ ids: [String], threads: [String: [Int64]] = [:]) -> String {
        let records = ids.map { id in
            LiveUpdateTestRecords.pending(id: id, session: "s", thread: threads[id] ?? [])
        }
        return "{\"asks\":[" + records.joined(separator: ",") + "]}"
    }
}

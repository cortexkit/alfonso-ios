import Foundation
import Testing
import SubcChatAskSupport
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite @MainActor struct AskRevisionTests {
    private func json(revision: Int? = nil, updated: Int64? = nil, asked: Int64 = 1_000) -> String {
        var fields: [String: Any] = [
            "requestID": "ask_revision", "question": "Ready?", "askedAt": asked,
            "options": [["label": revision == 2 ? "I'm at the Mac, start" : "Window done, I'm at the Mac, start"]],
        ]
        if let revision { fields["revision"] = revision }
        if let updated { fields["updatedAtMs"] = updated }
        return String(data: try! JSONSerialization.data(withJSONObject: fields), encoding: .utf8)!
    }

    @Test(arguments: [nil, 7] as [Int?])
    func anOrdinaryAnswerNamesTheRevisionOnThePage(revision: Int?) async throws {
        let ask = LiveUpdateTestRecords.decode(json(revision: revision))
        let client = FormTestClient(record: try JSONEncoder().encode(ask), replies: [.transportFailure])
        let model = AskListViewModel(client: client)
        try #require(await model.refresh())
        _ = await model.submitConfirmedAnswer("Typed answer", requestID: ask.requestID)
        let sent = await client.sentParams
        try #require(sent.count == 1)
        #expect(sent[0]["expectedRevision"] as? Int == (revision ?? 1))
        #expect(sent[0]["requestID"] as? String == ask.requestID)
        #expect(sent[0]["answer"] as? String == "Typed answer")
    }

    @Test func aConfirmationQueuedBeforeAnEditCannotAnswerTheChangedQuestion() async throws {
        let ask = LiveUpdateTestRecords.decode(json())
        var changed = try #require(JSONSerialization.jsonObject(with: Data(json(revision: 2).utf8)) as? [String: Any])
        changed["question"] = "Ready to deploy to everyone?"
        changed["options"] = [["label": try #require(ask.options?.first?.label)]]
        let newer = try JSONSerialization.data(withJSONObject: changed)
        let updated = try JSONDecoder().decode(AskRequest.self, from: newer)
        let refusal = try JSONSerialization.data(withJSONObject: ["ok": false, "code": "ask_revised", "request": changed])
        let client = FormTestClient(record: newer, replies: [.json(refusal)])
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(ask)
        let page = AskDetailView(model: model, ask: ask, sceneState: .background)
        page.loadViewIfNeeded()
        let label = try #require(ask.options?.first?.label)
        func button() throws -> AskPageButton {
            try #require(MentionRenderTestsHelpers.descendants(page.view).compactMap { $0 as? AskPageButton }
                .first { $0.accessibilityLabel?.hasPrefix(label) == true })
        }
        try #require(try button().accessibilityActivate())
        try await readTestProgress { model.armedAnswer != nil }
        let confirm = try button()
        try #require(confirm.accessibilityLabel?.contains("Tap again") == true)
        // The tap queues a main-actor task. Change the question before that
        // task can run, leaving the choice's label exactly the same.
        try #require(confirm.accessibilityActivate())
        model.applyLiveRecord(updated)
        try await readTestProgress { model.actionNotice?.text == AskListViewModel.askRevisedText && !model.isSubmitting }
        #expect(await client.sentParams.isEmpty)
        #expect(model.armedAnswer == nil)
        #expect(page.current.revision == 2)
        #expect(model.canAnswer(updated))
        try #require(try button().accessibilityActivate())
        try await readTestProgress { model.armedAnswer != nil }
        #expect(await client.sentParams.isEmpty)
    }

    @Test func revisionWins() {
        let model = AskListViewModel(client: LiveUpdateTestClient())
        model.applyLiveRecord(LiveUpdateTestRecords.decode(json()))
        model.applyLiveRecord(LiveUpdateTestRecords.decode(json(revision: 2)))
        #expect(model.liveRecord(for: "ask_revision")?.revision == 2)
        model.applyLiveRecord(LiveUpdateTestRecords.decode(json(revision: 1, asked: 9_000)))
        #expect(model.liveRecord(for: "ask_revision")?.revision == 2)
    }

    @Test func updateStamp() {
        let record = LiveUpdateTestRecords.decode(json(revision: 2, updated: 5_000))
        #expect(LiveEventStamp.of(record) == 5_000)
    }

    @Test func revisionRepeat() {
        let model = AskListViewModel(client: LiveUpdateTestClient())
        let record = LiveUpdateTestRecords.decode(json(revision: 2, updated: 5_000))
        model.applyLiveRecord(record)
        let once = model.liveRecords
        model.applyLiveRecord(record)
        #expect(model.liveRecords == once)
    }

    @Test func pollUpdatesDetail() async {
        let old = json()
        let client = LiveUpdateTestClient(pendingJSON: "{\"asks\":[\(old)]}")
        let model = AskListViewModel(client: client)
        await model.refresh()
        let opened = LiveUpdateTestRecords.decode(old)
        let view = AskDetailView(model: model, ask: opened)
        #expect(view.current.options == opened.options)
        await client.setPendingList("{\"asks\":[\(json(revision: 2))]}")
        await model.refresh()
        #expect(view.current.options?.map(\.label) == ["I'm at the Mac, start"])
        #expect(model.asks.first?.revision == 2)
        await client.setPendingList("{\"asks\":[\(old)]}")
        await model.refresh()
        #expect(model.asks.first?.revision == 2)
    }

    @Test func detailReadDoesNotRegress() async {
        let client = LiveUpdateTestClient(recordJSON: json())
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(LiveUpdateTestRecords.decode(json(revision: 2)))
        let detail = await model.loadDetail(requestID: "ask_revision")
        #expect(detail?.revision == 2)
        let opened = LiveUpdateTestRecords.decode(json(revision: 2))
        #expect(model.currentRecord(opened: opened, detail: LiveUpdateTestRecords.decode(json())).revision == 2)
    }

    @Test func oldPushCannotRegress() async {
        let client = LiveUpdateTestClient(recordJSON: json(revision: 2, updated: 5_000))
        let model = AskListViewModel(client: client)
        let hub = LiveUpdateHub(toasts: ToastCenter())
        hub.attach(store: model)
        hub.focus("ask_revision")
        await hub.pollFocusedAsk("ask_revision")
        await client.setRecord(json())
        await hub.deliverAndWait(.askAppeared(requestID: "ask_revision", eventAtMs: 1_000))
        #expect(model.liveRecord(for: "ask_revision")?.revision == 2)
        #expect(await client.getCalls == 1)
        await hub.deliverAndWait(.askThreadAppended(requestID: "ask_revision", eventAtMs: 9_000))
        #expect(model.liveRecord(for: "ask_revision")?.revision == 2)
    }

    @Test func oldSettlementCannotClose() async {
        let old = json().replacingOccurrences(of: "\"askedAt\":1000", with: "\"answeredAt\":9000,\"askedAt\":1000")
        #expect(LiveUpdateTestRecords.decode(old).isPending == false)
        let client = LiveUpdateTestClient(recordJSON: old)
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(LiveUpdateTestRecords.decode(json(revision: 2)))
        let hub = LiveUpdateHub(toasts: ToastCenter())
        hub.attach(store: model)
        hub.focus("ask_revision")
        await hub.pollFocusedAsk("ask_revision")
        #expect(model.goneAsk == nil)
        #expect(model.isLocallyCompleted("ask_revision") == false)
        #expect(model.liveRecord(for: "ask_revision")?.revision == 2)
        model.applyLiveResolution(requestID: "ask_revision", record: LiveUpdateTestRecords.decode(old))
        #expect(model.isLocallyCompleted("ask_revision") == false)
    }

    @Test func removedOption() async {
        let old = LiveUpdateTestRecords.decode(json())
        let client = RemovedOptionClient(record: json(revision: 2, updated: 5_000))
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(old)
        let view = AskDetailView(model: model, ask: old)
        let result = await model.submitConfirmedAnswer(old.options![0].label, requestID: old.requestID)
        #expect(result?.revision == 2)
        #expect(view.current.options?.map(\.label) == ["I'm at the Mac, start"])
        #expect(model.status.message == "The Fonso changed this question. Pick from the current options.")
        #expect(model.status.message?.contains("option_removed") == false)
        #expect(model.isLocallyCompleted(old.requestID) == false)
        #expect(model.isSubmitting == false)
        #expect(model.actionNotice == nil)
        #expect(model.canAnswer(view.current))
        #expect(view.current.isPending)
        _ = await model.submitConfirmedAnswer("I'm at the Mac, start", requestID: old.requestID)
        #expect(await client.calls == 2)
    }
}

private actor RemovedOptionClient: ManagementClient {
    let record: String
    private(set) var calls = 0
    init(record: String) { self.record = record }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == "ask.persist_answer" else {
            throw ManagementCallError(message: "unexpected read: \(method)")
        }
        calls += 1
        return Data("{\"ok\":false,\"code\":\"option_removed\",\"option\":\"Window done, I'm at the Mac, start\",\"error\":\"option was removed; the ask is still open\",\"request\":\(record)}".utf8)
    }
}

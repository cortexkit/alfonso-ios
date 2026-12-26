import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct ChatApprovalTests {
    private let chat = AwaitedApprovals.Chat(harness: "opencode", session: "main-a")
    private let date = SpendingMediaCardTests.filedAt

    private func row(_ key: String, card: String, worker: Bool = false) -> AwaitedApprovals.Row {
        .init(job: .init(module: "colliculus", key: key), agentId: "example-agent", chat: chat,
              from: .init(kind: worker ? "worker" : "head", taskId: worker ? "task-a" : nil, workItemId: nil),
              openedAtMs: worker ? 9_000 : 3_000, cardId: card)
    }

    private func card(_ id: String, computer: Int = 1) throws -> ElicitationRecord {
        var wire = try SpendingMediaCardTests.served(.ruleAsk)
        wire["elicitationId"] = id
        var record = try ElicitationRecord(wire: wire)
        record.computer = computer
        return record
    }

    private func matches(_ rows: [AwaitedApprovals.Row], _ cards: [ElicitationRecord],
                         session: String = "main-a", harness: String = "opencode",
                         owner: String = "example-agent", at time: Date? = nil) -> [ChatApproval] {
        ChatApproval.matched(rows, pending: cards, computer: 1, computerID: "studio", agentID: owner, name: "CMO",
                             chat: .init(harness: harness, session: session), now: time ?? date)
    }

    @Test func aJobKeyOrAnotherComputersCardIsNeverEnough() throws {
        let job = row("example-rule", card: "el_1")
        let current = try card("el_1")
        let matchesHere = matches([job], [try card("el_1", computer: 0), current])
        try #require(matchesHere.count == 1)
        #expect(matchesHere.first?.computerID == "studio")
        #expect(matches([job], [try card("el_1", computer: 0)]).isEmpty)
        #expect(matches([job], [current], session: "worker").isEmpty)
        #expect(matches([job], [current], harness: "pi").isEmpty)
        #expect(matches([job], [current], owner: "other-agent").isEmpty)
        #expect(matches([job], [current], at: date.addingTimeInterval(86_400)).isEmpty)
        #expect(matches([row("example-rule", card: "example-card")], [current]).isEmpty)
        #expect(matches([row("example-rule", card: "el_2")], [current]).isEmpty)
        #expect(matches([job, row("other-job", card: "el_1")], [current]).isEmpty)
        #expect(matches([job, row("example-rule", card: "el_2")], [current, try card("el_2")]).isEmpty)
        #expect(matches([job], [current, current]).isEmpty)
        var answered = try SpendingMediaCardTests.served(.ruleAsk)
        answered["state"] = "answered"
        var closed = try ElicitationRecord(wire: answered)
        closed.computer = 1
        #expect(matches([job], [closed]).isEmpty)
    }

    /// Agent Coordination's recorded waiting rows (tag `awaited-work-approvals-v1.1`
    /// in prefrontal) and the Approvals card they name (tag `awaited-work-media-v1.1`
    /// in cingulate), held byte for byte and pinned in project.yml.
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    private static let waitingRows = fixtures.appendingPathComponent("awaited-work-approvals-v1.1")
    private static let waitingCard = fixtures.appendingPathComponent("awaited-work-media-v1.1")

    /// Only the job side comes from the lifecycle recording. Cingulate's
    /// independent example below exercises both the mismatch and a simulated
    /// match. The recorded card itself is joined in
    /// `recordedWaitingRowsLinkOnlyToTheRecordedCard`.
    @Test func recordedApprovalListAndNoticesAgainstASimulatedCard() async throws {
        let directory = Self.waitingRows
        let reader = SpendingMediaConsentClient()
        let wire = try SpendingMediaCardTests.served(.defaultAsk)
        @MainActor func links(_ list: AwaitedApprovals, _ raw: [String: Any], computer: Int = 1) throws -> [ChatApproval] {
            var record = try ElicitationRecord(wire: raw)
            record.computer = computer
            try #require(record.spendingMedia != nil)
            return matches(list.rows, [record], owner: "agent-a")
        }
        var sequences = [[UInt64]]()
        for (file, key, op) in [("read", "replies", FedOperation.awaitedApprovals), ("watch", "frames", .awaitedApprovalsWatch)] {
            let data = try Data(contentsOf: directory.appendingPathComponent("\(file).json"))
            let sample = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let request = try #require(sample["request"] as? [String: Any])
            #expect(request["method"] as? String == op.rawValue)
            #expect((request["params"] as? [String: Any])?.isEmpty == true)
            let frames = try #require(sample[key] as? [[String: Any]])
            var lists = [AwaitedApprovals]()
            for frame in frames {
                if op == .awaitedApprovals {
                    await reader.enqueue(op, try JSONSerialization.data(withJSONObject: ["result": frame]))
                    lists.append(try await reader.awaitedApprovals())
                } else {
                    lists.append(try JSONDecoder().decode(AwaitedApprovals.self, from: JSONSerialization.data(withJSONObject: frame)))
                }
            }
            sequences.append(lists.map(\.seq))
            try #require(lists.map { $0.rows.count } == [0, 1, 0])
            let job = lists[1].rows[0]
            #expect(job.job == .init(module: "media-a", key: "voice-media-job"))
            #expect(job.cardId == "el_sample_spending_01")
            #expect(try links(lists[1], wire).isEmpty)
            var card = wire
            card["elicitationId"] = job.cardId
            #expect(try links(lists[1], card).isEmpty)
            var scope = try #require(wire["scope"] as? [String: Any])
            scope["agent_id"] = "agent-a"
            card["scope"] = scope
            #expect(try links(lists[1], card, computer: 0).isEmpty)
            let buttons = try lists.map { try links($0, card) }
            #expect(buttons.map { $0.map(\.row.cardId) } == [[], ["el_sample_spending_01"], []])
        }
        #expect(sequences == [[1, 1, 1], [1, 2, 3]])
        let calls = await reader.calls
        #expect(calls.map(\.method) == Array(repeating: FedOperation.awaitedApprovals.rawValue, count: 3))
        #expect(calls.allSatisfy { $0.params.isEmpty })
    }

    /// The card the recorded waiting row names, read the way the phone reads it:
    /// from the pending list, from `consent.get`, and from a watch item. Only
    /// that card on the same computer, filed for this chat's agent, may link.
    @Test func recordedWaitingRowsLinkOnlyToTheRecordedCard() async throws {
        func sample(_ name: String) throws -> Data {
            try Data(contentsOf: Self.waitingCard.appendingPathComponent("\(name).json"))
        }
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { SpendingMediaCardTests.filedAt })
        var listed = try await SpendingMediaCardTests.pending(sample("phone-list-reply"), client: client, store: store)
        await client.enqueue(.consentGet, try sample("phone-get-reply"))
        var fetched = try #require(await client.elicitation(id: listed.elicitationID))
        let item = try sample("phone-watch")
        #expect(try JSONDecoder().decode(ConsentWatchNotice.self, from: item).type == ConsentWatchNotice.changed)
        let event = try #require(JSONSerialization.jsonObject(with: item) as? [String: Any])
        var watched = try ElicitationRecord(wire: #require(event["card"]))
        listed.computer = 1
        fetched.computer = 1
        watched.computer = 1
        #expect(listed == fetched)
        #expect(watched == fetched)
        #expect(fetched.elicitationID == "el_sample_spending_01")
        #expect(fetched.isPending)
        #expect(fetched.spendingMedia?.agentID == "agent-a")

        // The same card filed for another agent. Every place the card names
        // its agent changes together, so the phone still reads it as a media
        // card and only the owner differs.
        let reply = try #require(JSONSerialization.jsonObject(with: sample("phone-get-reply")) as? [String: Any])
        var wire = try #require(reply["result"] as? [String: Any])
        var scope = try #require(wire["scope"] as? [String: Any])
        var media = try #require(scope["media"] as? [String: Any])
        var rule = try #require(media["rule"] as? [String: Any])
        var allowances = try #require(media["allowances"] as? [[String: Any]])
        #expect(rule["scope"] as? String == "alfonso" && rule["id"] as? String == "agent-a")
        #expect(allowances.first?["scope"] as? String == "alfonso" && allowances.first?["id"] as? String == "agent-a")
        rule["id"] = "other-agent"
        allowances[0]["id"] = "other-agent"
        media["rule"] = rule
        media["allowances"] = allowances
        scope["media"] = media
        scope["agent_id"] = "other-agent"
        wire["scope"] = scope
        var otherAgent = try ElicitationRecord(wire: wire)
        otherAgent.computer = 1
        #expect(otherAgent.spendingMedia?.agentID == "other-agent")

        let reader = SpendingMediaConsentClient()
        var frames = [AwaitedApprovals]()
        for (file, key) in [("read", "replies"), ("watch", "frames")] {
            let data = try Data(contentsOf: Self.waitingRows.appendingPathComponent("\(file).json"))
            let recorded = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            for frame in try #require(recorded[key] as? [[String: Any]]) {
                if file == "read" {
                    await reader.enqueue(.awaitedApprovals, try JSONSerialization.data(withJSONObject: ["result": frame]))
                    frames.append(try await reader.awaitedApprovals())
                } else {
                    frames.append(try JSONDecoder().decode(AwaitedApprovals.self, from: JSONSerialization.data(withJSONObject: frame)))
                }
            }
        }
        try #require(frames.map(\.rows.count) == [0, 1, 0, 0, 1, 0])

        @MainActor func links(_ list: AwaitedApprovals, _ card: ElicitationRecord, computer: Int = 1) -> [String] {
            var card = card
            card.computer = computer
            return matches(list.rows, [card], owner: "agent-a").map(\.row.cardId)
        }
        let linked = ["el_sample_spending_01"]
        for card in [listed, fetched, watched] {
            #expect(frames.map { links($0, card) } == [[], linked, [], [], linked, []])
            for frame in frames where !frame.rows.isEmpty {
                #expect(links(frame, card, computer: 0).isEmpty)
            }
        }
        for frame in frames {
            #expect(links(frame, otherAgent).isEmpty)
        }

        // The recording phone declared no card features; this app always
        // sends its own list, so that one field is checked on its own.
        let calls = await client.calls
        #expect(calls.map(\.method) == [FedOperation.consentListPending.rawValue, FedOperation.consentGet.rawValue])
        for (call, name) in zip(calls, ["phone-list-request", "phone-get-request"]) {
            var params = call.params
            let features = params.removeValue(forKey: ElicitationWireKeys.paramClientFeatures) as? [String]
            #expect(features == CingulateClientFeatures.declared)
            let sent = Data("{\"method\":\"\(call.method)\",\"params\":".utf8)
                + (try FedJSONObject.snapshot(params).jsonData()) + Data("}".utf8)
            #expect(String(decoding: sent, as: UTF8.self) == String(decoding: try sample(name), as: UTF8.self))
        }
    }

    @Test func bothOperationsLeaveTheAmbientIdentityOut() throws {
        for operation in [FedOperation.awaitedApprovals, .awaitedApprovalsWatch] {
            let body = try FedManagementClient.wireParams([:], harness: "app", sessionID: "ambient",
                callerDirectory: "/ambient", method: operation.rawValue).jsonData()
            #expect(try JSONSerialization.jsonObject(with: body) as? NSDictionary == [:])
            #expect(!operation.isMutation)
        }
    }

    @Test func watchPayloadsOnlyStartReadsAndOldButtonsCannotFollowAReplacement() async throws {
        let computer = WaitingComputer()
        let feed = ChatApprovalFeed(client: computer, changed: {})
        defer { feed.stop() }
        feed.start()
        try #require(await WatchTestSupport.eventually { feed.rows.count == 1 })
        let button = try #require(matches(feed.rows, [try card("el_1")]).first)
        #expect(await feed.stillWaiting(button))
        await computer.setCard("el_2")
        #expect(await !feed.stillWaiting(button))
        try #require(await WatchTestSupport.eventually { feed.rows.first?.cardId == "el_2" })
        let replacement = try #require(matches(feed.rows, [try card("el_2")]).first)
        #expect(replacement.row.job == button.row.job)
        #expect(replacement != button)
        await computer.setCard("el_3")
        computer.stream.send(WatchTestSupport.notice(["seq": 1, "rows": []]))
        try #require(await WatchTestSupport.eventually(seconds: 5) { feed.rows.first?.cardId == "el_3" })
        #expect(await !feed.stillWaiting(replacement))
        computer.stream.send(WatchTestSupport.ended(ManagementWatchEnd.unsupported))
        try #require(await WatchTestSupport.eventually { feed.rows.isEmpty })
        #expect(await computer.badCalls == 0)
    }

    @Test(arguments: ["conversation", "activity", "work", "everything"])
    func requestsStayAfterTheWordsButBeforeTheActivityLine(level: String) async throws {
        let table = try #require(ChatLevelsTable.load())
        let values = try #require(table.levels.first { $0.id == level }).values
        var entries = await ChatListSample.drawing([.person("Start both.", message: 1), .chat(isWorking: true)],
                                                   values: values).rows
        let original = entries
        #expect(ChatApprovalSection.take([], from: &entries) == nil)
        #expect(entries == original)
        let requests = matches([row("a", card: "el_1"), row("b", card: "el_2", worker: true)],
                               [try card("el_1"), try card("el_2")])
        try #require(requests.count == 2)
        #expect(requests.map(\.row.cardId) == ["el_2", "el_1"])
        #expect(requests[0].detail.hasPrefix("CMO’s worker · "))
        #expect(requests[1].detail.hasPrefix("CMO · "))
        let section = try #require(ChatApprovalSection.take(requests, from: &entries))
        let activity = try #require(section.activity)
        #expect(!activity.isEmpty)
        #expect(entries + [ChatFoldApplier.nowLine(activity)] == original)
        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let layout = ChatApprovalSectionView.Layout(section, width: 320, category: size)
            var opened: [ChatApproval] = []
            let view = ChatApprovalSectionView(layout: layout) { opened.append($0) }
            let buttons = view.subviews.compactMap { $0 as? UIControl }
            try #require(buttons.count == 2)
            let last = try #require(view.subviews.last as? TranscriptRowView)
            #expect(layout.heading.maxY < buttons[0].frame.minY)
            #expect(buttons[0].frame.maxY < buttons[1].frame.minY)
            #expect(buttons[1].frame.maxY < last.frame.minY)
            #expect(layout.height == last.frame.maxY)
            for button in buttons {
                let labels = button.subviews.compactMap { $0 as? UILabel }
                try #require(labels.count == 2)
                for label in labels {
                    #expect(button.bounds.contains(label.frame))
                    #expect(label.sizeThatFits(CGSize(width: label.bounds.width, height: 10000)).height <= label.bounds.height + 1)
                }
                #expect(button.accessibilityTraits.contains(.button))
                button.sendActions(for: .touchUpInside)
            }
            #expect(opened == requests)
        }
    }
}

private actor WaitingComputer: ManagementClient {
    nonisolated let computerID: String? = "studio"
    nonisolated let stream = ScriptedWatch()
    private var card = "el_1"
    private(set) var badCalls = 0

    func setCard(_ id: String) { card = id }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.awaitedApprovals.rawValue, params.isEmpty else {
            badCalls += 1
            throw URLError(.badURL)
        }
        let job: [String: Any] = ["agentId": "example-agent", "cardId": card, "from": ["kind": "head"],
            "chat": ["harness": "opencode", "session": "main-a"], "job": ["module": "colliculus", "key": "image"],
            "openedAtMs": 5_000]
        let body = try JSONSerialization.data(withJSONObject: ["result": ["rows": [job], "seq": 1]])
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        if method != FedOperation.awaitedApprovalsWatch.rawValue || !params.isEmpty { badCalls += 1 }
        return stream
    }
}

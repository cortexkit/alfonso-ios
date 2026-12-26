import Foundation
import Testing
@testable import Alfonso

/// One recorded prefrontal reply from a `samples.json` corpus, served to the
/// phone's own readers. `result()` runs it through the live client's reply
/// decoding, so the readers see the keys exactly as they would on the phone.
private struct RecordedHireReply: ManagementClient {
    let method: String
    let body: Data

    static func sample(_ folder: String, _ key: String) throws -> Self {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(folder)/samples.json")
        let contents = try Data(contentsOf: file)
        let samples = try #require(JSONSerialization.jsonObject(with: contents) as? [String: Any])
        let row = try #require(samples[key] as? [String: Any])
        let request = try #require(row["request"] as? [String: Any])
        return Self(method: try #require(request["method"] as? String),
                    body: try JSONSerialization.data(withJSONObject: try #require(row["reply"])))
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == self.method)
        return try result()
    }

    func result() throws -> Data {
        try FedManagementClient.decodeReply(body: body, method: method)
    }

    func expectRefusal(_ code: String) throws {
        do {
            _ = try result()
            Issue.record("Expected refusal \(code)")
        } catch {
            #expect(error.managementCode == code)
        }
    }

    func expectAnswer(_ answer: String, requestID: String) throws {
        let outcome = try AskReplies.answerOutcome(result())
        let ask = try #require(outcome.request)
        #expect(ask.requestID == requestID)
        #expect(ask.answer == answer)
        #expect(!ask.isPending)
    }
}

/// Prefrontal's `hire-app-v1` samples: proposals to hire or retire an
/// Alfonso, carried as asks, and the agent details and fleet rows that follow.
/// The phone has no hiring screens yet, so these pin that the replies it
/// already reads still decode when an ask carries a proposal.
struct PrefrontalHireAppReplyTests {
    private func sample(_ key: String) throws -> RecordedHireReply { try .sample("hire-app-v1", key) }

    @Test(arguments: ["hire-partial", "hire-started", "retire", "retire-merged", "ordinary"])
    func askDetailsDecode(_ name: String) async throws {
        let requestID = "ask-\(name)"
        let key = name == "ordinary" ? "ask-ordinary-no-proposal" : "ask-answered-\(name)"
        let ask = try #require(try await sample(key).ask(requestID: requestID))
        #expect(ask.requestID == requestID)
        #expect(ask.isPending == (requestID == "ask-ordinary"))
    }

    @Test func openProposalsDecodeAsPendingAsks() async throws {
        let list = try await sample("ask-list-open-proposals").pendingAsks()
        #expect(list.unreadable.isEmpty, "\(list.unreadable.map(\.reason))")
        #expect(Set(list.asks.map(\.requestID)) == ["ask-hire-started", "ask-retire"])
    }

    @Test func proposalWatchDecodesAsAReadHint() throws {
        let reply = try sample("ask-watch-hire-proposal")
        let body = FedManagementWatch.normalised(reply.body,
            verbatim: FedManagementClient.verbatimReplyOperations.contains(reply.method))
        let hint = try JSONDecoder().decode(CoreListWatchNotice.self, from: body)
        #expect(hint.kind == "changes")
        #expect(hint.isKnown)
    }

    @Test func answerRepliesAndRefusalDecode() throws {
        // The shipping answer call cannot send the optional decline reply text.
        try sample("ask-decline-with-reply").expectAnswer("Decline", requestID: "ask-hire-declined-with-reply")
        try sample("ask-decline-without-reply").expectAnswer("Decline", requestID: "ask-hire-declined-without-reply")
        try sample("ask-approve-with-reply-refused").expectRefusal("invalid_request")
    }

    @MainActor
    @Test(arguments: ["details-purpose-cleared", "details-supervised-alfonso", "details-workspace-head"])
    func agentDetailsReachTheModel(_ key: String) async throws {
        let client = try sample(key)
        let agentID = key == "details-supervised-alfonso" ? "agent_00000004" : "agent_00000003"
        let page = try await client.agentDetails(agentId: agentID)
        #expect(page.runnerHead != nil)
        let model = AgentDetailsModel(agentID: agentID, client: client)
        #expect(await model.refreshResult())
        #expect(model.phase == .read)
        #expect(model.runnerHead != nil)
    }

    @Test func hiredAgentsDecodeAsFleetRows() throws {
        let reply = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: sample("fleet-hired-agents").result())
        #expect(!reply.unchanged)
        let agents = try #require(reply.agents)
        #expect(agents.count == 18)
        #expect(agents.contains { $0.agentId == "agent_00000003" && $0.residence != nil })
    }
}

/// Prefrontal's `hire-persona-v1` samples: a proposed persona arrives as an
/// ask with its Markdown attached, or as a catalog card with picks. Pins that
/// the phone's ask reader, attachment reader and answer replies still read them.
struct PrefrontalHirePersonaReplyTests {
    private func sample(_ key: String) throws -> RecordedHireReply { try .sample("hire-persona-v1", key) }

    @Test(arguments: ["phone-pending-compose", "desktop-pending-compose", "catalog-card-with-picks"])
    func pendingPersonaProposalsDecodeAsAsks(_ key: String) async throws {
        let list = try await sample(key).pendingAsks()
        #expect(list.unreadable.isEmpty, "\(list.unreadable.map(\.reason))")
        let expectedID = key == "catalog-card-with-picks" ? "ask-catalog-hire-sample" : "ask-persona-sample"
        #expect(list.asks.map(\.requestID) == [expectedID])
    }

    @Test func personaMarkdownDecodesAsAnAskAttachment() async throws {
        let list = try await sample("phone-pending-compose").pendingAsks()
        let ask = try #require(list.asks.first)
        let attachment = try #require(ask.attachments?.first)
        let ref = try #require(AskAttachmentRef(attachment))
        let payload = try await sample("read-persona-markdown").askAttachmentContent(requestID: ask.requestID, ref: ref)
        #expect(payload.requestID == ask.requestID)
        #expect(payload.artifactID == "art_0000000000000101")
        #expect(payload.mime == "text/markdown")
        #expect(payload.data?.count == 42)
        #expect(!payload.isPartial)
    }

    @Test func catalogAnswerRepliesAndRefusalsDecode() throws {
        // The shipping answer call cannot submit catalog selections.
        try sample("catalog-approve-with-picks").expectAnswer("Approve", requestID: "ask-catalog-hire-sample")
        try sample("catalog-approve-picks-required").expectRefusal("hire_catalog_pick_required")
        try sample("catalog-approve-pick-invalid").expectRefusal("hire_catalog_pick_invalid")
    }
}

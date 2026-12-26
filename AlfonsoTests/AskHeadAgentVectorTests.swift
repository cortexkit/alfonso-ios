import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// Tests where a worker's ask is shown, using asks as `ask.list_pending_for_user`
/// returns them.
///
/// The fixture is a byte-exact copy of that operation's output, published by
/// the prefrontal repository (the service that serves asks) under the git tag
/// `ask-head-agent-v1.3`. It holds a worker's ask, which names its lead agent in
/// `headAgentId`, and the lead agent's own ask from a session that has
/// stopped, which names no lead. Each test reads them through the app's own
/// reply handling and decoder.
@MainActor
struct AskHeadAgentVectorTests {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/ask-head-agent-v1")

    private static let leadAgent = "agent_head_vector"

    private enum Attribution {
        case served, omitted, unknown
    }

    private struct ReplyClient: ManagementClient {
        let reply: Data

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            reply
        }
    }

    /// The fixture's pending asks as the app reads them: wrapped in the
    /// `{"result": …}` envelope a live reply arrives in, passed through
    /// `FedManagementClient.decodeReply`, then decoded row by row.
    private func pendingAsks(attribution: Attribution = .served) async throws -> [AskRequest] {
        let records = try JSONSerialization.jsonObject(
            with: Data(contentsOf: Self.directory.appendingPathComponent("records.json")))
        var list = try #require((records as? [String: Any])?["list_pending_for_user"] as? [[String: Any]])
        for index in list.indices {
            switch attribution {
            case .served: break
            case .omitted: list[index].removeValue(forKey: "askerAgentID")
            case .unknown: list[index]["askerAgentID"] = "agent_not_in_fleet"
            }
        }
        let served = try JSONSerialization.data(withJSONObject: ["result": ["asks": list]])
        let reply = try FedManagementClient.decodeReply(
            body: served, method: FedOperation.askListPendingForUser.rawValue)
        let page = try await ReplyClient(reply: reply).pendingAsks()
        #expect(page.unreadable.isEmpty, "an ask in the fixture was unreadable on this build")
        return page.asks
    }

    /// A fleet row through the production decoder: running in `session`, or
    /// stopped when `session` is nil.
    private func agent(_ agentID: String, session: String?) throws -> AgentFleetRow {
        var json: [String: Any] = ["agentId": agentID, "displayName": "Lead"]
        json["residence"] = session.map { ["harness": "opencode", "state": "active", "session": $0] }
            ?? NSNull()
        return try JSONDecoder().decode(
            AgentFleetRow.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func theRecordsMatchThePinnedDigest() throws {
        let data = try Data(contentsOf: Self.directory.appendingPathComponent("records.json"))
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "16b109aef40ea523e71a4b73305c95467e2668c621db20c799a65533d31cac43")
    }

    @Test func aWorkersAskNamesItsLeadAndALeadsOwnAskNamesNone() async throws {
        let asks = try await pendingAsks()
        let worker = try #require(asks.first { $0.requestID == "ask_head_agent_worker_v1" })
        let lead = try #require(asks.first { $0.requestID == "ask_head_agent_head_v1" })
        #expect(worker.headAgentId == Self.leadAgent)
        #expect(lead.headAgentId == nil)
        #expect(worker.askerAgentID == Self.leadAgent)
        #expect(lead.askerAgentID == Self.leadAgent)
        #expect(worker.deliver == "phone")
        #expect(lead.deliver == "phone")
    }

    /// Both asks name the lead as their registered asker, so both show on
    /// its page. Neither is left for the menu's Needs you list.
    @Test func bothAsksShowOnTheRunningLeadsPage() async throws {
        let asks = try await pendingAsks()
        let lead = try agent(Self.leadAgent, session: "ses_parent")

        let onPage = try #require(AgentPagePresentation.needsYou(
            agentID: Self.leadAgent, session: "ses_parent", asks: asks, consents: []))
        #expect(Set(onPage.map(\.id)) == ["ask:ask_head_agent_worker_v1", "ask:ask_head_agent_head_v1"])
        #expect(AgentPagePresentation.unplaced(rows: [lead], asks: asks, consents: []).asks.isEmpty)
    }

    /// Older records without `askerAgentID` keep their placement: the worker
    /// stays with its lead, but the lead's own ask needs a matching session.
    @Test func aStoppedLeadKeepsItsWorkersAsk() async throws {
        let asks = try await pendingAsks(attribution: .omitted)
        let lead = try agent(Self.leadAgent, session: nil)

        let onPage = try #require(AgentPagePresentation.needsYou(
            agentID: Self.leadAgent, session: nil, asks: asks, consents: []))
        #expect(onPage.map(\.id) == ["ask:ask_head_agent_worker_v1"])
        #expect(AgentPagePresentation.unplaced(rows: [lead], asks: asks, consents: []).asks
            .map(\.requestID) == ["ask_head_agent_head_v1"])
    }

    /// A worker's ask whose lead is not on the dock goes to the menu's Needs
    /// you list. It never falls back to another agent's session.
    @Test func aWorkersAskWhoseLeadIsNotListedGoesToNeedsYou() async throws {
        let asks = try await pendingAsks()
        let other = try agent("agent_other", session: "ses_broca_child")

        let leftOver = AgentPagePresentation.unplaced(rows: [other], asks: asks, consents: [])
        #expect(leftOver.asks.map(\.requestID).contains("ask_head_agent_worker_v1"))
        #expect(AgentPagePresentation.needsYou(
            agentID: "agent_other", session: "ses_broca_child", asks: asks, consents: []) == nil)
    }

    /// Without registered attribution, the badge still counts the worker's
    /// ask by its lead, just as the page does.
    @Test func theLeadsBadgeCountsItsWorkersAsk() async throws {
        let asks = try await pendingAsks(attribution: .omitted)
        let assembly = HomeFleetAssembler.assemble(
            rows: [try agent(Self.leadAgent, session: nil)], pendingAsks: asks,
            activeID: Self.leadAgent, filter: FleetFilter(), face: { _ in nil })
        let item = try #require(assembly.dockItems.first { $0.agentID == Self.leadAgent })
        #expect(item.waitingCount == 1)
    }

    @Test func aStoppedLeadKeepsBothAsksAndTheirAttention() async throws {
        let asks = try await pendingAsks()
        let lead = try agent(Self.leadAgent, session: nil)
        #expect(lead.residence == nil)
        #expect(lead.pendingAskCount == nil, "the badge must count the asks, not a fleet-row fallback")

        let onPage = try #require(AgentPagePresentation.needsYou(
            agentID: lead.agentId, session: nil, asks: asks, consents: []))
        #expect(onPage.map(\.id) == ["ask:ask_head_agent_worker_v1", "ask:ask_head_agent_head_v1"])
        let groups = AgentPagePresentation.needsYouGroups(rows: [lead], asks: asks, consents: [])
        #expect(groups.map(\.agentID) == [Self.leadAgent])
        #expect(groups.first?.items == onPage)
        #expect(AgentPagePresentation.unplaced(rows: [lead], asks: asks, consents: []).asks.isEmpty)

        let assembly = HomeFleetAssembler.assemble(
            rows: [lead], pendingAsks: asks, activeID: lead.agentId,
            filter: FleetFilter(), face: { _ in nil })
        #expect(assembly.inputs.first?.pendingAskCount == 2)
        #expect(assembly.dockItems.first?.waitingCount == 2)
    }

    @Test func registeredAttributionWinsOverAnotherAgentsSession() async throws {
        let asks = try await pendingAsks()
        let lead = try agent(Self.leadAgent, session: nil)
        let other = try agent("agent_other", session: "ses_parent")
        let rows = [lead, other]
        let ids = Set(rows.map(\.agentId))

        #expect(AgentPagePresentation.needsYou(
            agentID: other.agentId, session: other.residence?.session,
            asks: asks, consents: [], fleetAgentIDs: ids) == nil)
        let groups = AgentPagePresentation.needsYouGroups(rows: rows, asks: asks, consents: [])
        #expect(groups.map(\.agentID) == [Self.leadAgent])
        #expect(groups.first?.items.count == 2)
        #expect(AgentPagePresentation.unplaced(rows: rows, asks: asks, consents: []).asks.isEmpty)

        let assembly = HomeFleetAssembler.assemble(
            rows: rows, pendingAsks: asks, activeID: lead.agentId,
            filter: FleetFilter(), face: { _ in nil })
        let counts = Dictionary(uniqueKeysWithValues: assembly.dockItems.map { ($0.agentID, $0.waitingCount) })
        #expect(counts == [Self.leadAgent: 2, other.agentId: 0])
    }

    @Test func absentOrUnknownAttributionKeepsHeadThenSessionMatching() async throws {
        for attribution in [Attribution.omitted, .unknown] {
            let asks = try await pendingAsks(attribution: attribution)
            let lead = try agent(Self.leadAgent, session: nil)
            let other = try agent("agent_other", session: "ses_parent")
            let rows = [lead, other]
            let groups = AgentPagePresentation.needsYouGroups(rows: rows, asks: asks, consents: [])
            #expect(groups.map(\.agentID) == [Self.leadAgent, other.agentId])
            #expect(groups.map { $0.items.map(\.id) } == [
                ["ask:ask_head_agent_worker_v1"], ["ask:ask_head_agent_head_v1"],
            ])
            #expect(AgentPagePresentation.unplaced(rows: rows, asks: asks, consents: []).asks.isEmpty)
            #expect(AgentPagePresentation.unplaced(rows: [lead], asks: asks, consents: []).asks
                .map(\.requestID) == ["ask_head_agent_head_v1"])

            let assembly = HomeFleetAssembler.assemble(
                rows: rows, pendingAsks: asks, activeID: lead.agentId,
                filter: FleetFilter(), face: { _ in nil })
            #expect(assembly.dockItems.count == 2, "an unknown id must not create a fleet agent")
            #expect(assembly.dockItems.allSatisfy { $0.waitingCount == 1 })

            let workerSession = try agent("agent_other", session: "ses_broca_child")
            #expect(AgentPagePresentation.unplaced(rows: [workerSession], asks: asks, consents: []).asks.count == 2,
                    "a worker's headAgentId still takes precedence over its asking session")
        }
    }

    @Test func getRecordsDecodeTheSameAttributionAsThePendingList() async throws {
        let records = try JSONSerialization.jsonObject(
            with: Data(contentsOf: Self.directory.appendingPathComponent("records.json")))
        let get = try #require((records as? [String: Any])?["get"] as? [String: Any])
        let pending = try await pendingAsks()
        for name in ["worker", "head_without_residence"] {
            let record = try #require(get[name])
            let served = try JSONSerialization.data(withJSONObject: ["result": record])
            let reply = try FedManagementClient.decodeReply(body: served, method: FedOperation.askGet.rawValue)
            let decoded = try await ReplyClient(reply: reply).ask(requestID: "unused-by-reply-client")
            let ask = try #require(decoded)
            #expect(ask == pending.first { $0.requestID == ask.requestID })
            #expect(ask.askerAgentID == Self.leadAgent)
            #expect(ask.deliver == "phone")
        }
    }

    /// The ask title names the filing agent even when the ask is routed to its supervisor.
    @Test func theAskPageNamesTheFilingHeadRatherThanItsSupervisor() async throws {
        let sample = try JSONSerialization.jsonObject(
            with: Data(contentsOf: Self.directory.appendingPathComponent("supervisor.json")))
        let supervisor = try #require(sample as? [String: Any])
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "agent_aaaaaaaa", name: "Hire", harness: "opencode", session: "ses_parent", creature: nil),
            .init(agentID: "agent_bbbbbbbb", name: "Supervisor", harness: "opencode", session: "ses_supervisor", creature: nil),
        ])
        let escalation = try #require(supervisor["escalate"] as? [String: Any])
        for record in [try #require(supervisor["recorded"]), try #require(escalation["request"])] {
            let served = try JSONSerialization.data(withJSONObject: ["result": record])
            let reply = try FedManagementClient.decodeReply(body: served, method: FedOperation.askGet.rawValue)
            let ask = try #require(try await ReplyClient(reply: reply).ask(requestID: "unused-by-reply-client"))
            #expect(ask.askerAgentID == "agent_aaaaaaaa")
            #expect(ask.headAgentId == nil)
            #expect(AskAsker.resolve(ask, in: directory).title == "Hire asks")
            #expect(AskAsker.resolve(ask, in: AgentCreatureDirectory()).title == "A Fonso asks")
        }
    }

    private func desktopReply(_ name: String, method: FedOperation) throws -> Data {
        let url = Self.directory.deletingLastPathComponent()
            .appendingPathComponent("desktop-operator-v1/\(name).json")
        let sample = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        let reply = try #require((sample as? [String: Any])?["reply"])
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: reply), method: method.rawValue)
    }

    @Test func desktopAskWithoutResidenceStaysOnItsRegisteredAgentsPage() async throws {
        let reply = try desktopReply("ask-list-without-residence", method: .askListPendingForUser)
        let page = try await ReplyClient(reply: reply).pendingAsks()
        #expect(page.unreadable.isEmpty)
        let ask = try #require(page.asks.first)
        #expect(page.asks.count == 1)
        #expect(ask.askerAgentID == "agent_desktop_unresident")
        #expect(ask.askerSessionID == "ses_desk_unresident")
        #expect(ask.headAgentId == nil)
        #expect(ask.deliver == "phone")

        let status = try desktopReply("fleet-status-with-pending-ask-without-residence", method: .fleetStatus)
        // The registry supplies the agent identity even when fleet status has no residence.
        let identity = Data(#"{"incarnation":"registry","generation":1,"token":"registry:1","unchanged":false,"agents":[{"agentId":"agent_desktop_unresident","displayName":"Lead","tag":"lead","labels":[],"role":"assistant"}]}"#.utf8)
        var cache = AgentFleetJoinCache()
        let fleet = try cache.update(identity: .success(identity), residence: .success(status))
        let row = try #require(fleet.rows.first)
        #expect(fleet.rows.count == 1)
        #expect(row.residence == nil)
        #expect(row.pendingAskCount == 1)

        let groups = AgentPagePresentation.needsYouGroups(rows: fleet.rows, asks: page.asks, consents: [])
        #expect(groups.map(\.agentID) == ["agent_desktop_unresident"])
        #expect(groups.first?.items.map(\.id) == ["ask:ask-desk-unresident"])
        #expect(AgentPagePresentation.unplaced(rows: fleet.rows, asks: page.asks, consents: []).asks.isEmpty)
        let assembly = HomeFleetAssembler.assemble(
            rows: fleet.rows, pendingAsks: page.asks, activeID: row.agentId,
            filter: FleetFilter(), face: { _ in nil })
        #expect(assembly.dockItems.first?.waitingCount == 1)
    }
}

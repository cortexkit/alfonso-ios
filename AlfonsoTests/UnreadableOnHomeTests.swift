import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// Asks and approval cards this app can't read, on the home screen.
///
/// Such an item still waits on the reader, and an agent can be stopped until
/// it is answered. So the home screen shows each one: as a note on the page
/// of the agent salvaged from it, or on the Needs you page when no agent in
/// the dock owns it. It counts on that agent's dock badge or the menu's.
/// Every row here goes through the phone's own reads, so each one is a row
/// the app can really end up holding.
@MainActor
struct UnreadableOnHomeTests {
    // MARK: Salvage

    /// A worker's ask names its lead agent, and the salvage keeps that name
    /// in either spelling, so the notice is placed as a readable worker ask
    /// would be.
    @Test func theSalvageKeepsTheLeadAgentAWorkersAskNames() async throws {
        let unreadable = try await Self.unreadableAsks([
            ["requestID": "ask_camel", "askerSessionID": "ses_w1", "headAgentId": "agt_a",
             "recipientKind": "user"],
            ["request_id": "ask_snake", "asker_session_id": "ses_w2", "head_agent_id": "agt_b",
             "recipientKind": "user"],
            ["requestID": "ask_own", "askerSessionID": "ses_a", "recipientKind": "user"],
        ])
        #expect(unreadable.map(\.headAgentID) == ["agt_a", "agt_b", nil])
    }

    // MARK: Placement

    /// Each unreadable item lands under the agent it belongs to, by the rules
    /// readable ones follow: a worker's ask under its lead, any other ask
    /// under the agent whose session asked it, a card under the agent it
    /// names. They come after the readable items, can't be opened, and carry
    /// the salvaged words or, without them, a sentence saying what they are.
    @Test func anUnreadableItemShowsUnderItsAgentAfterTheReadableOnes() async throws {
        let asks = try await Self.unreadableAsks([
            ["requestID": "ask_session", "askerSessionID": "ses_a", "recipientKind": "user",
             "question": "Ship it?", "askedAt": "not a time"],
            ["requestID": "ask_worker", "askerSessionID": "ses_worker", "headAgentId": "agt_a",
             "recipientKind": "user"],
            ["requestID": "ask_other", "askerSessionID": "ses_b", "recipientKind": "user"],
        ])
        let cards = try await Self.unreadableCards([
            Self.brokenCard(id: "eli_mine", head: "agt_a"),
            Self.brokenCard(id: "eli_theirs", head: "agt_b"),
        ])
        let readable = try Self.ask(id: "ask_fine", session: "ses_a")

        let items = try #require(AgentPagePresentation.needsYou(
            agentID: "agt_a", session: "ses_a", asks: [readable], consents: [],
            unreadableAsks: asks, unreadableConsents: cards))

        #expect(items.map(\.id) == [
            "ask:ask_fine",
            "unreadable:ask:ask_session", "unreadable:ask:ask_worker",
            "unreadable:consent:" + ElicitationRecord.key("eli_mine", computer: 0),
        ])
        #expect(items.map(\.opens) == [true, false, false, false])
        #expect(items[1].question == "Ship it?")
        #expect(items[2].question == AgentPagePresentation.unreadableAskQuestion)
        #expect(items[3].question.hasPrefix("PLEX wants"), "a card's salvaged prompt is its words")
    }

    /// An unreadable item alone still makes the agent's Needs you block
    /// appear.
    @Test func anUnreadableItemAloneStillShowsTheBlock() async throws {
        let cards = try await Self.unreadableCards([Self.brokenCard(id: "eli_only", head: "agt_a")])
        let items = AgentPagePresentation.needsYou(
            agentID: "agt_a", session: nil, asks: [], consents: [], unreadableConsents: cards)
        #expect(items?.map(\.id) == ["unreadable:consent:" + ElicitationRecord.key("eli_only", computer: 0)])
    }

    /// The Needs you page lists the unreadable items no agent's page shows:
    /// those whose owner couldn't be read from them, and those whose owner
    /// isn't in the dock. A card for a stopped agent stays on that agent's
    /// page.
    @Test func unreadableItemsNoPageShowsAreListedForTheMenu() async throws {
        let rows = [try Self.fleetRow(agentID: "agt_a", session: "ses_a"),
                    try Self.fleetRow(agentID: "agt_stopped", session: nil)]
        let asks = try await Self.unreadableAsks([
            ["requestID": "ask_placed", "askerSessionID": "ses_a", "recipientKind": "user"],
            ["requestID": "ask_gone", "askerSessionID": "ses_gone", "recipientKind": "user"],
            ["requestID": "ask_bare", "recipientKind": "user"],
            ["requestID": "ask_lead_gone", "askerSessionID": "ses_w", "headAgentId": "agt_gone",
             "recipientKind": "user"],
        ])
        let cards = try await Self.unreadableCards([
            Self.brokenCard(id: "eli_placed", head: "agt_a"),
            Self.brokenCard(id: "eli_stopped", head: "agt_stopped"),
            Self.brokenCard(id: "eli_gone", head: "agt_gone"),
            Self.brokenCard(id: "eli_nobody", head: nil),
        ])

        let leftOver = AgentPagePresentation.unplacedUnreadable(rows: rows, asks: asks, consents: cards)

        #expect(leftOver.asks.map(\.requestID) == ["ask_gone", "ask_bare", "ask_lead_gone"])
        #expect(leftOver.consents.map(\.elicitationID) == ["eli_gone", "eli_nobody"])
    }

    /// The bell's list shows unreadable items too, as notes that open
    /// nothing: an unreadable approval card with the approvals, counted on
    /// the bell like any card, and an unreadable ask no agent's page shows
    /// under "Other requests", which the bell doesn't count.
    @Test func theBellsListIncludesUnreadableItems() async throws {
        let asks = try await Self.unreadableAsks([["requestID": "ask_x", "recipientKind": "user"]])
        let cards = try await Self.unreadableCards([Self.brokenCard(id: "eli_x", head: nil)])
        let model = AttentionModel(
            defaults: try #require(UserDefaults(suiteName: "attention-\(UUID().uuidString)")))
        model.approvals = AgentPagePresentation.attentionApprovals(consents: [], unreadable: cards)
        model.otherAsks = AgentPagePresentation.otherAsks(asks: [], unreadable: asks)
        #expect(model.approvals.map(\.opens) == [false])
        #expect(model.otherAsks.map(\.opens) == [false])
        #expect(model.badgeCount == 1)
        #expect(model.hasAnything)
    }

    // MARK: Dock badges

    /// An agent's dock badge counts its unreadable items. The fleet row's own
    /// ask count is only a fallback for asks the list hasn't loaded, and it
    /// already includes an unreadable ask, so the two are never added: one
    /// unreadable ask counts once whether or not the row counted it.
    @Test func aDockBadgeCountsUnreadableItemsOnce() async throws {
        let rows = [
            try Self.fleetRow(agentID: "agt_counted", session: "ses_counted", pendingAskCount: 1),
            try Self.fleetRow(agentID: "agt_uncounted", session: "ses_uncounted"),
            try Self.fleetRow(agentID: "agt_card", session: "ses_card"),
            try Self.fleetRow(agentID: "agt_quiet", session: "ses_quiet"),
        ]
        let asks = try await Self.unreadableAsks([
            ["requestID": "ask_1", "askerSessionID": "ses_counted", "recipientKind": "user"],
            ["requestID": "ask_2", "askerSessionID": "ses_uncounted", "recipientKind": "user"],
        ])
        let cards = try await Self.unreadableCards([Self.brokenCard(id: "eli_1", head: "agt_card")])

        let assembly = HomeFleetAssembler.assemble(
            rows: rows, pendingAsks: [], unreadableAsks: asks, unreadableConsents: cards,
            activeID: nil, filter: FleetFilter(), face: { _ in nil })
        let waiting = Dictionary(uniqueKeysWithValues: assembly.dockItems.map { ($0.agentID, $0.waitingCount) })

        #expect(waiting["agt_counted"] == 1, "the row's count and the unreadable ask are the same ask")
        #expect(waiting["agt_uncounted"] == 1, "an unreadable ask counts even when the row's count is absent")
        #expect(waiting["agt_card"] == 1)
        #expect(waiting["agt_quiet"] == 0)
        #expect(assembly.dockItems.allSatisfy { !$0.isBlocking }, "nothing says an unreadable item blocks")
    }

    // MARK: Wiring

    /// The home screen passes the fleet model's unreadable lists to the board,
    /// dock and bell. Both note views then use the same readability guard.
    @Test func theHomeScreenIsWiredToShowUnreadableItems() throws {
        let opensOnlyReadable = "guard let item = content?.item, item.opens else { return }"
        func wired(host: String, note: String, page: String, list: String) -> Bool {
            host.contains("unreadable: { (projects.unreadableAsks, projects.elicitations.unreadable) }")
                && host.ranges(of: "unreadableAsks: latestUnreadableAsks").count >= 2
                // The approvals call may take more arguments after these two
                // (the recovery card's computer names), so no closing parenthesis.
                && host.contains("consents: latestElicitations, unreadable: latestUnreadableConsents")
                && host.contains("asks: attentionIndex.unplacedAsks, unreadable: attentionIndex.unplacedUnreadableAsks)")
                && note.contains(opensOnlyReadable)
                && page.contains("let noteView = self.noteView ?? NeedsYouNoteView()")
                && list.contains("NeedsYouNoteView(approvalStyle: approval)")
        }
        let goodHost = """
            unreadable: { (projects.unreadableAsks, projects.elicitations.unreadable) },
            attentionList.approvals = AgentPagePresentation.attentionApprovals(
                consents: latestElicitations, unreadable: latestUnreadableConsents)
            attentionList.otherAsks = AgentPagePresentation.otherAsks(
                asks: attentionIndex.unplacedAsks, unreadable: attentionIndex.unplacedUnreadableAsks)
            unreadableAsks: latestUnreadableAsks, unreadableConsents: latestUnreadableConsents
            unreadableAsks: latestUnreadableAsks,
            """
        let page = "let noteView = self.noteView ?? NeedsYouNoteView()"
        let list = "NeedsYouNoteView(approvalStyle: approval)"
        #expect(wired(host: goodHost, note: opensOnlyReadable, page: page, list: list))
        #expect(!wired(host: goodHost.replacingOccurrences(
            of: "unreadable: { (projects.unreadableAsks, projects.elicitations.unreadable) },", with: ""),
            note: opensOnlyReadable, page: page, list: list), "the check passes a home screen that never reads the lists")
        #expect(!wired(host: goodHost.replacingOccurrences(of: "unreadable: latestUnreadableConsents)", with: "unreadable: [])"),
            note: opensOnlyReadable, page: page, list: list), "the check passes a bell without unreadable approval cards")
        #expect(!wired(host: goodHost, note: "open(content.item)", page: page, list: list),
                "the check passes a card that opens whatever it holds")
        #expect(wired(host: try Self.source("Alfonso/Home/HomeShellLiveHost.swift"),
                      note: try Self.source("Alfonso/Home/NeedsYouNoteView.swift"),
                      page: try Self.source("Alfonso/Home/AgentBoardCell.swift"),
                      list: try Self.source("Alfonso/Home/AttentionListView.swift")))
    }

    // MARK: Helpers

    /// Ask rows decoded by `pendingAsks()`, the code the app reads its
    /// pending asks with; returns the rows it couldn't decode.
    private static func unreadableAsks(_ rows: [[String: Any]]) async throws -> [UnreadableAskRow] {
        let reply = try JSONSerialization.data(withJSONObject: ["asks": rows])
        return try await ReplyClient(reply: reply).pendingAsks().unreadable
    }

    /// Consent rows decoded by `pendingConsents()`, the code the app reads
    /// its pending approval cards with; returns the rows it couldn't decode.
    private static func unreadableCards(_ rows: [[String: Any]]) async throws -> [UnreadableElicitationRow] {
        let client = ScriptedConsentClient()
        await client.setList(ConsentFixture.list(rows))
        return try #require(try await client.pendingConsents().page).unreadable
    }

    /// A card no option of which has an id, so it can't be answered and this
    /// app can't read it.
    private static func brokenCard(id: String, head: String?) -> [String: Any] {
        var card = ConsentFixture.record(id: id, head: head)
        card[ElicitationWireKeys.options] = [[ElicitationWireKeys.optionLabel: "no id"]]
        return card
    }

    private static func ask(id: String, session: String) throws -> AskRequest {
        let data = try JSONSerialization.data(withJSONObject: [
            "requestID": id, "askerSessionID": session, "recipientKind": "user",
            "question": "Question \(id)?", "askedAt": 1_000,
        ])
        return try JSONDecoder().decode(AskRequest.self, from: data)
    }

    /// Decoded by the app's own fleet-row decoder. A nil session gives a null
    /// residence, which is how the computer marks an agent that isn't running.
    private static func fleetRow(
        agentID: String, session: String?, pendingAskCount: Int? = nil
    ) throws -> AgentFleetRow {
        var json: [String: Any] = ["agentId": agentID, "displayName": agentID]
        json["residence"] = session.map { ["harness": "opencode", "state": "active", "session": $0] } ?? NSNull()
        if let pendingAskCount { json["pendingAskCount"] = pendingAskCount }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(AgentFleetRow.self, from: data)
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path), encoding: .utf8)
    }
}

/// Answers every call with the same reply bytes.
private struct ReplyClient: ManagementClient {
    let reply: Data

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        reply
    }
}

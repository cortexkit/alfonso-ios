import Testing
import UIKit
@testable import Alfonso
import SubcChatAskSupport
@testable import AlfonsoTestSupport

@Suite("Home fleet assembly")
struct HomeFleetAssemblerTests {

    private func fleetRow(
        id: String, name: String? = nil, session: String,
        statusState: String? = nil, pendingAskCount: Int? = nil,
        project: String? = nil, harness: String = "opencode"
    ) throws -> AgentFleetRow {
        // Through the production decoder, not hand-built structs, so field
        // spellings stay honest against the wire shape.
        let json: [String: Any] = [
            "agentId": id,
            "displayName": name as Any,
            "residence": ["harness": harness, "state": "active", "session": session],
            "board": statusState.map { ["statusState": $0] } as Any,
            "pendingAskCount": pendingAskCount as Any,
            "project": project.map { ["id": "prj_\($0)", "name": $0] } as Any,
            "latestActivityMs": 1_000,
        ]
        let data = try JSONSerialization.data(
            withJSONObject: json.compactMapValues { $0 })
        return try JSONDecoder().decode(AgentFleetRow.self, from: data)
    }

    private func ask(session: String, blocking: Bool) throws -> AskRequest {
        let json: [String: Any] = [
            "requestID": "ask_\(session)_\(blocking)",
            "askerSessionID": session,
            "question": "q",
            "blocking": blocking,
            "askedAt": 1_700_000_000_000,
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(AskRequest.self, from: data)
    }

    @Test func asksAttributeBySessionAndMarkTheirAgent() throws {
        let rows = [
            try fleetRow(id: "calm", session: "ses_calm"),
            try fleetRow(id: "asked", session: "ses_asked"),
            try fleetRow(id: "stopped", session: "ses_stopped"),
        ]
        let asks = [
            try ask(session: "ses_asked", blocking: false),
            try ask(session: "ses_stopped", blocking: true),
        ]
        let items = HomeFleetAssembler.assemble(
            rows: rows, pendingAsks: asks, order: ["stopped", "calm", "asked"],
            filter: FleetFilter(), face: { _ in nil }).dockItems

        #expect(items.map(\.agentID) == ["stopped", "calm", "asked"])
        // Both agents with a waiting ask show a count badge, and the one whose
        // ask is blocking is marked as such; the agent with nothing waiting
        // has no badge.
        #expect(items.map(\.waitingCount) == [1, 0, 1])
        #expect(items.map(\.isBlocking) == [true, false, false])
        #expect(items.map(\.needsAttention) == [true, false, true])
    }

    /// The rules leave out one that rests in the archive.
    @Test func oneWithoutAPlaceInTheOrderIsNotThere() throws {
        let rows = try [("zoe", "Zoe"), ("ben", "Ben"), ("ada", "Ada"), ("kim", "Kim")].map { try fleetRow(id: $0.0, name: $0.1, session: $0.0) }
        let items = HomeFleetAssembler.assemble(
            rows: rows, pendingAsks: [], order: ["kim", "gone", "ada"], filter: FleetFilter(), face: { _ in nil }).dockItems
        #expect(items.map(\.agentID) == ["kim", "ada"])
        let unordered = HomeFleetAssembler.assemble(rows: rows, pendingAsks: [], order: nil, filter: FleetFilter(), face: { _ in nil }).dockItems
        #expect(unordered.map(\.agentID) == ["ada", "ben", "kim", "zoe"])
    }

    /// The dot on the filter's button is for those that the filter leaves out, not for those on the strip.
    @Test func onlyAHiddenFonsoThatWaitsIsWorthADot() throws {
        let rows = [try fleetRow(id: "ios", session: "s1", project: "alfonso-ios"), try fleetRow(id: "pf", session: "s2", project: "prefrontal")]
        func hides(_ sessions: String..., filter: FleetFilter = FleetFilter(projects: ["alfonso-ios"]), archived: String? = nil) throws -> Bool {
            HomeFleetAssembler.assemble(
                rows: rows, pendingAsks: try sessions.map { try ask(session: $0, blocking: false) }, order: nil, filter: filter,
                isArchived: { $0 == archived }, face: { _ in nil }).hidesWaiting
        }
        #expect(try !hides())
        #expect(try !hides("s1"), "the one that waits is on the strip")
        #expect(try hides("s2"))
        #expect(try hides("s1", "s2"))
        #expect(try !hides("s2", archived: "pf"))
        #expect(try !hides("s1", "s2", filter: FleetFilter()))
    }

    @Test func theFilterHidesAgentsButNotTheirRowsInTheDrawer() throws {
        let rows = [
            try fleetRow(id: "ios", session: "s1", project: "alfonso-ios"),
            try fleetRow(id: "pf", session: "s2", project: "prefrontal"),
        ]
        var filter = FleetFilter()
        filter.projects = ["prefrontal"]
        let assembly = HomeFleetAssembler.assemble(
            rows: rows, pendingAsks: [], order: ["ios", "pf"],
            filter: filter, face: { _ in nil })

        #expect(assembly.dockItems.map(\DockItem.agentID) == ["pf"])
        // Filter rows still describe the WHOLE fleet so the drawer's counts
        // read "1 of 2", not "1 of 1".
        #expect(assembly.filterRows.count == 2)
    }

    /// An agent listed twice by the daemon is drawn once, from its first row.
    ///
    /// The reply is not guaranteed to have unique agent ids, for example when one
    /// agent appears under two residences. Assembly used to key a dictionary on
    /// them with unique keys assumed, which crashes the process on a repeat.
    @Test func aRepeatedAgentIsDrawnOnceWithoutCrashing() throws {
        let rows = [
            try fleetRow(id: "dup", name: "First", session: "ses_first"),
            try fleetRow(id: "other", session: "ses_other"),
            try fleetRow(id: "dup", name: "Second", session: "ses_second"),
        ]
        let assembly = HomeFleetAssembler.assemble(
            rows: rows, pendingAsks: [], order: nil,
            filter: FleetFilter(), face: { _ in nil })

        let ids = assembly.dockItems.map(\DockItem.agentID)
        #expect(ids.sorted() == ["dup", "other"])
        #expect(assembly.dockItems.first { $0.agentID == "dup" }?.displayName == "First")
        #expect(assembly.filterRows.map(\.agentID).sorted() == ["dup", "other"])
    }

    @Test func missingDisplayDataFallsBackWithoutFabrication() throws {
        let row = try fleetRow(id: "bare", session: "ses_bare")
        let assembly = HomeFleetAssembler.assemble(
            rows: [row], pendingAsks: [], order: nil,
            filter: FleetFilter(), face: { _ in nil })
        #expect(assembly.dockItems.first?.displayName == "Fonso")
        #expect(assembly.filterRows.first?.project == nil)
        #expect(assembly.filterRows.first?.workspace == nil)
    }
}

import Foundation
import Testing
@testable import Alfonso

@Suite struct SignInsProjectionTests {
    private typealias Wire = ConnectionsWire
    private typealias Snapshot = SignInsProjection.Snapshot
    private let home = SignInsComputer(key: String(repeating: "11", count: 32), name: "Home")
    private let work = SignInsComputer(key: String(repeating: "22", count: 32), name: "Work")

    @Test func pinnedListingsKeepTheRecordedLinksAndPerComputerRows() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent("connections-app-v1/phone-overview.json"))
        let frame = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let reply = try #require(frame["reply"] as? [String: Any])
        let body = try ManageSamples.body(reply, method: FedOperation.connectionsOverview.rawValue)
        let overview = try JSONDecoder().decode(Wire.Overview.self, from: body)
        #expect(overview.search.map(\.credential) == ["apikey:exa", "apikey:brave:work", "apikey:kagi"])
        #expect(overview.search.map(\.connectionID) == ["exa", "brave", nil])
        #expect(overview.search.map(\.connected) == [true, true, false])
        #expect(!overview.hasUnreadableRows && !overview.hasUnreadableSearchRows)

        let recorded = try ManageSamples.list()
        let result = SignInsProjection([
            Snapshot(computer: home, signIns: recorded, overview: nil),
            Snapshot(computer: work, signIns: try listing([key("apikey:brave:work")]), overview: overview),
        ])
        let brave = try #require(result.entries.first { $0.sources.first?.row.id == "apikey:brave:work" })
        #expect(brave.services.map(\.source.connection.id) == ["brave"])
        #expect(brave.services.first?.source.connection.credential == .id("apikey:brave:work"))
        #expect(brave.services.first?.source.computer == work)
        #expect(result.standaloneServices.map(\.source.connection.id) == [
            "disabled-connection", "needs-key", "pending-connection", "plugin-ck__linear", "plugin-ck__mcp",
        ])
        #expect(result.standaloneServices.map(\.signIn) == [.undetermined, .missing, .undetermined, .notNeeded, .notNeeded])

        let repeated = SignInsProjection([
            Snapshot(computer: home, signIns: recorded, overview: nil),
            Snapshot(computer: work, signIns: recorded, overview: nil),
        ])
        func sourcesPerEntry(_ id: String) -> [Int] {
            repeated.entries.filter { $0.sources.first?.row.id == id }.map(\.sources.count)
        }
        #expect(sourcesPerEntry("apikey:openai:manage-fixture") == [1, 1])
        #expect(sourcesPerEntry("apikey:openai:manage-synced") == [2])
        #expect(sourcesPerEntry("apikey:sync-listing") == [1, 1])
        #expect(sourcesPerEntry("oauth:anthropic:manage-copy") == [2])
        #expect(sourcesPerEntry("antigravity:google:manage-condition") == [1, 1])
        #expect(recorded.rows.first { $0.id == "apikey:openai:manage-fixture" }?.thisComputerOnly == true)
        #expect(recorded.rows.first { $0.id == "apikey:openai:manage-synced" }?.thisComputerOnly == nil)
    }

    @Test func accountsJoinOnlyByOriginAndIDWhileServicesAndPermissionsKeepTheirSources() throws {
        let original = try #require(SecretVaultMembers.memberID(computerID: home.key))
        var first = account("oauth:first", incarnation: "at-home")
        first["permissions"] = ["grant-caf\u{e9}", "grant-cafe\u{301}"]
        first["permission_labels"] = [["id": "grant-cafe\u{301}", "label": "Work spelling"]]
        var copy = account("oauth:first", incarnation: "on-work", home: original)
        copy["permissions"] = ["work-grant"]
        copy["permission_labels"] = [["id": "work-grant", "label": "Work grant"]]
        let homeList = try listing([first, account("oauth:other"), account("oauth:collision")])
        let workList = try listing([copy, account("oauth:collision"), account("oauth:invalid-home", home: "Home")])
        let homeServices = try overview([
            service("shared-id", credential: "oauth:first"),
            service("other-service", credential: "oauth:other"),
            service("another-for-first", credential: "oauth:first", state: "pending"),
        ])
        let workServices = try overview([
            service("shared-id", credential: "oauth:collision"),
            service("work-first", credential: "oauth:first", state: "disabled"),
            service("wrong-computer", credential: "oauth:other"),
        ])
        let result = SignInsProjection([
            Snapshot(computer: home, signIns: homeList, overview: homeServices),
            Snapshot(computer: work, signIns: workList, overview: workServices),
        ])

        #expect(result.entries.map(\.sources.count) == [2, 1, 1, 1, 1])
        let grouped = try #require(result.entries.first)
        #expect(grouped.sources.map(\.computer) == [home, work])
        #expect(grouped.sources.map(\.row.incarnation) == ["at-home", "on-work"])
        #expect(grouped.sources.first?.row.permissions.map(\.label) == [nil, "Work spelling"])
        #expect(grouped.sources.last?.row.permissions == [.init(id: "work-grant", label: "Work grant")])
        #expect(grouped.services.map(\.source.connection.id) == ["shared-id", "another-for-first", "work-first"])
        #expect(grouped.services.map(\.source.connection.state) == [.active, .pending, .disabled])
        #expect(grouped.services.map(\.source.computer) == [home, home, work])
        #expect(result.entries[3].services.map(\.source.connection.id) == ["shared-id"])
        #expect(result.standaloneServices.map(\.source.connection.id) == ["wrong-computer"])
        #expect(result.standaloneServices.map(\.signIn) == [.undetermined])
    }

    @Test func accountProofDoesNotUseNamesOrNormalizeCredentialIDs() throws {
        let original = try #require(SecretVaultMembers.memberID(computerID: home.key))
        let canonical = account("oauth:caf\u{e9}")
        let differentBytes = account("oauth:cafe\u{301}", home: original)
        let duplicate = account("oauth:duplicate")
        let copyOfDuplicate = account("oauth:duplicate", home: original)
        let unknownComputer = SignInsComputer(key: "missing-paired-key", name: home.name)
        let result = SignInsProjection([
            Snapshot(computer: home, signIns: try listing([canonical, duplicate, duplicate]), overview: nil),
            Snapshot(computer: work, signIns: try listing([differentBytes, copyOfDuplicate]), overview: nil),
            Snapshot(computer: unknownComputer, signIns: try listing([canonical]), overview: nil),
        ])
        #expect(result.entries.map(\.sources.count) == [1, 1, 1, 1, 1, 1])
    }

    @Test func keyProofIgnoresOrderAndStatusButRequiresEveryExactVersion() throws {
        var first = key("apikey:shared", items: [("b", 2), ("a", 1)], state: "key_refused")
        first["this_computer_only"] = false
        let homeList = try listing([
            first, key("apikey:changed", items: [("a", 1)]), key("apikey:subset", items: [("a", 1)]),
            key("apikey:other-home", items: [("a", 1)]), key("apikey:unicode", items: [("caf\u{e9}", 1)]),
        ])
        let workList = try listing([
            key("apikey:shared", items: [("a", 1), ("b", 2)], state: "future_state"),
            key("apikey:changed", items: [("a", 2)]), key("apikey:subset", items: [("a", 1), ("b", 2)]),
            key("apikey:other-work", items: [("a", 1)]), key("apikey:unicode", items: [("cafe\u{301}", 1)]),
        ])
        let sharedService = try overview([service("service", credential: "apikey:shared")])
        let changedService = try overview([service("service", credential: "apikey:changed")])
        let result = SignInsProjection([
            Snapshot(computer: home, signIns: homeList, overview: sharedService),
            Snapshot(computer: work, signIns: workList, overview: changedService),
        ])
        #expect(result.entries.map(\.sources.count) == [2] + Array(repeating: 1, count: 8))
        let shared = result.entries[0]
        #expect(shared.sources.map(\.row.state) == ["key_refused", "future_state"])
        #expect(shared.sources.map(\.row.thisComputerOnly) == [false, nil])
        #expect(shared.services.map(\.source.computer) == [home])
        let changed = result.entries.filter { $0.sources.first?.row.id == "apikey:changed" }
        #expect(changed.map { $0.services.map(\.source.computer) } == [[], [work]])
    }

    @Test func localConflictedAndInvalidKeyProofsStaySeparateOnEveryComputer() throws {
        var local = key("apikey:local", items: [("a", 1)])
        local["this_computer_only"] = true
        var conflict = key("apikey:conflict", items: [("a", 1)])
        conflict["sync_conflict"] = ["candidates": []]
        let list = try listing([
            local, conflict, key("apikey:no-proof"), key("apikey:empty", items: []),
            key("apikey:blank", items: [(" \t", 1)]), key("apikey:zero", items: [("a", 0)]),
            key("apikey:duplicate", items: [("a", 1), ("a", 1)]),
            key("apikey:contradiction", items: [("a", 1), ("a", 2)]),
        ])
        let result = SignInsProjection([
            Snapshot(computer: home, signIns: list, overview: nil),
            Snapshot(computer: work, signIns: list, overview: nil),
        ])
        #expect(result.entries.map(\.sources.count) == Array(repeating: 1, count: 16))
        #expect(result.entries.flatMap(\.sources).map(\.row.id) == list.rows.map(\.id) + list.rows.map(\.id))
    }

    @Test func onlyAnOmittedCredentialMayUseOneConnectedExactSearchLink() throws {
        let first = "oauth:caf\u{e9}"
        let second = "oauth:cafe\u{301}"
        let padded = " oauth:literal "
        let list = try listing([account(first), account(second), account(padded), account("oauth:duplicate"),
                                key("oauth:duplicate"), account("oauth:literal")])
        let null = NSNull()
        let services = try overview([
            service("declared", credential: first, state: "future_state"), service("fallback"),
            service("padded", credential: padded), service("ambiguous-link"), service("no-connected-link"),
            service("ambiguous-credential", credential: "oauth:duplicate"), service("service-caf\u{e9}"),
            service("keyless", credential: null, state: "degraded"), service("missing", credential: null, state: "auth_required"),
            service("unknown", credential: null, state: "future_state"), service("unreadable", credential: 42),
            service("blank", credential: " "), service("unmatched", credential: "missing-id"),
        ], search: [
            link("declared", second), link("fallback", second), link("fallback", first, connected: false),
            link("ambiguous-link", first), link("ambiguous-link", second), link("no-connected-link", first, connected: false),
            link("service-cafe\u{301}", first), link("keyless", first), link("missing", first),
            link("unreadable", first), link("blank", first), link("unmatched", first), link("limit-only", first),
        ])
        let result = SignInsProjection([Snapshot(computer: home, signIns: list, overview: services)])
        #expect(result.entries.map { $0.services.map(\.source.connection.id) } == [["declared"], ["fallback"], ["padded"], [], [], []])
        #expect(result.entries[0].services.first?.source.connection.state == .unknown)
        let declared = try #require(result.entries[0].services.first)
        if case .connectionCredential = declared.link {} else { Issue.record("Expected the declared credential to win") }
        let fallback = try #require(result.entries[1].services.first)
        if case .search(let proof) = fallback.link {
            #expect(proof.credential.map { Data($0.utf8) } == Data(second.utf8))
            #expect(fallback.source.connection.credential == .omitted)
        } else {
            Issue.record("Expected the connected search link")
        }
        let paddedService = try #require(result.entries[2].services.first?.source.connection)
        #expect(paddedService.credential == .id(padded))
        #expect(result.standaloneServices.map(\.source.connection.id) == [
            "ambiguous-link", "no-connected-link", "ambiguous-credential", "service-caf\u{e9}",
            "keyless", "missing", "unknown", "unreadable", "blank", "unmatched",
        ])
        #expect(result.standaloneServices.map(\.signIn) == [
            .undetermined, .undetermined, .undetermined, .undetermined,
            .notNeeded, .missing, .undetermined, .undetermined, .undetermined, .undetermined,
        ])
        #expect(result.standaloneServices[4].source.connection.credential == .null)
        #expect(result.standaloneServices[7].source.connection.credential == .unreadable)
    }

    @Test func missingAndUnreadableListsDoNotSupplyAServiceMatch() throws {
        let present = try listing([account("oauth:account")])
        let partial = try overview([service("declared", credential: "oauth:account"), service("fallback"), [:]],
                                   search: [link("fallback", "oauth:account"), ["connected": "yes"]])
        let result = SignInsProjection([
            Snapshot(computer: home, signIns: present, overview: nil),
            Snapshot(computer: work, signIns: nil, overview: partial),
        ])
        #expect(result.snapshots[1].signIns == nil)
        #expect(result.snapshots[0].overview == nil)
        #expect(result.entries.first?.services.isEmpty == true)
        #expect(result.standaloneServices.map(\.source.connection.id) == ["declared", "fallback"])
        #expect(result.standaloneServices.map(\.signIn) == [.undetermined, .undetermined])

        let sameComputer = SignInsProjection([Snapshot(computer: home, signIns: present, overview: partial)])
        #expect(partial.hasUnreadableRows && partial.hasUnreadableSearchRows)
        #expect(partial.search.count == 1)
        #expect(sameComputer.entries.first?.services.map(\.source.connection.id) == ["declared"])
        #expect(sameComputer.standaloneServices.map(\.source.connection.id) == ["fallback"])
    }

    private func account(_ id: String, incarnation: String = "original", home: String? = nil) -> [String: Any] {
        var row: [String: Any] = ["id": id, "incarnation": incarnation, "kind": "account",
                                  "name": "Same provider", "label": "same@example.test", "status": ["state": "ok"]]
        if let home { row["home_computer"] = home }
        return row
    }

    private func key(_ id: String, items: [(String, Int)]? = nil, state: String = "ok") -> [String: Any] {
        var row = account(id)
        row["kind"] = "api_key"
        row["status"] = ["state": state]
        if let items {
            row["sync"] = ["items": items.map { ["item_id": $0.0, "version": $0.1] as [String: Any] }]
        }
        return row
    }

    private func listing(_ rows: [[String: Any]]) throws -> SignInList {
        try SignInList.decode(ManageSamples.json(["rows": rows]))
    }

    private func service(_ id: String, credential: Any? = nil, state: String = "active") -> [String: Any] {
        var row: [String: Any] = ["connection_id": id, "app_key": "same-app", "name": "Same provider",
                                  "account": "same@example.test", "owner": "direct", "state": state]
        row["credential"] = credential
        return row
    }

    private func overview(_ services: [[String: Any]], search: [[String: Any]]? = nil) throws -> Wire.Overview {
        var body: [String: Any] = ["connections": services]
        body["search"] = search
        return try JSONDecoder().decode(Wire.Overview.self, from: ManageSamples.json(body))
    }

    private func link(_ connection: String, _ credential: String, connected: Bool = true) -> [String: Any] {
        ["connection_id": connection, "credential": credential, "connected": connected]
    }
}

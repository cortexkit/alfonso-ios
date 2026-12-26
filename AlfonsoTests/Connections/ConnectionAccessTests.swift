import Testing
import UIKit
@testable import Alfonso

/// A plugin's page while its sign-in lacks something, on Service Connections' recorded lists.
@MainActor @Suite(.serialized)
struct ConnectionAccessTests {
    private static let cloudflare = ConnectionKey(computerID: "home", connectionID: "plugin-cortexkit__cloudflare")
    private static let gmail = ConnectionKey(computerID: "home", connectionID: "plugin-cortexkit__google_gmail")
    private static let question = "Waits for your answer: workers:write"
    private static let off = "Fonsos see only the tools that this sign-in allows."

    private static func recorded(_ path: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(path).json"))
    }

    private static func overview(_ name: String) throws -> ConnectionsFixtureClient.Reply {
        .body(try recorded("plugin-more-access-v1/\(name)"))
    }

    private struct Exchange {
        let reply: Data
        let params: NSDictionary

        @MainActor init() throws {
            let data = try ConnectionAccessTests.recorded("plugin-more-access-v1/ask-for-access-set")
            let saved = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
            let request = try #require(saved["request"] as? NSDictionary)
            #expect(request["method"] as? String == FedOperation.connectionsAskForAccessSet.rawValue)
            params = try #require(request["params"] as? NSDictionary)
            reply = try JSONSerialization.data(withJSONObject: #require(saved["reply"]))
        }
    }

    private struct Page {
        let client: ConnectionsFixtureClient
        let model: ConnectionsModel
        let page: ConnectionPage
        let host: ConnectionsPageHost
        let cards: Cards

        @MainActor func toggle() throws -> UISwitch { try host.control("connection-access-switch", as: UISwitch.self) }

        @MainActor func press() throws {
            let toggle = try toggle()
            try host.hit(toggle)
            #expect(toggle.isEnabled)
            toggle.setOn(!toggle.isOn, animated: false)
            toggle.sendActions(for: .valueChanged)
        }

        @MainActor func close() { host.close(); model.close() }
    }

    @MainActor private final class Cards { var opened: [String] = [] }

    private static func open(_ overview: ConnectionsFixtureClient.Reply, key: ConnectionKey = cloudflare) async throws -> Page {
        let client = ConnectionsFixtureClient()
        await client.respond(.connectionsOverview, overview)
        let model = ConnectionsModel(removals: PermissionRuleRemovalCoordinator())
        model.updateComputers([client.source], accountID: "signed-in")
        model.open()
        let cards = Cards()
        let page = ConnectionPage(model: model, key: key, openHistory: { _ in }, openEntry: { _, _ in },
                                  openCard: { cards.opened.append($0) }, close: {})
        let host = try ConnectionsPageHost(page)
        try await readTestProgress("the connection's reads did not finish") {
            model.presentation != nil && !model.isCheckingEditOperations && model.policies.value != nil
        }
        return Page(client: client, model: model, page: page, host: host, cards: cards)
    }

    private static func overviews(_ client: ConnectionsFixtureClient) async -> Int {
        await client.calls.count { $0.method == "connections.overview" }
    }

    @Test func anOpenQuestionLeadsToItsCard() async throws {
        let open = try await Self.open(Self.overview("overview-open-request"))
        defer { open.close() }
        #expect(try open.toggle().isOn)
        #expect(open.host.texts().contains(Self.question) && !open.host.texts().contains(Self.off))
        try open.host.tap("connection-access-card")
        #expect(open.cards.opened == ["el_1"])

        // Back from the card, the page reads whether the question is still open.
        await open.client.respond(.connectionsOverview, try Self.overview("overview-nothing-open"))
        open.page.viewWillAppear(false)
        try await readTestProgress { open.host.view("connection-access-card") == nil }
        #expect(try open.toggle().isOn)
        #expect(open.model.policies.value != nil, "The rest of the page stays as it is.")
        #expect(open.cards.opened == ["el_1"])
    }

    @Test func switchingOffAlsoTakesTheQuestionBack() async throws {
        let exchange = try Exchange()
        let open = try await Self.open(Self.overview("overview-open-request"))
        defer { open.close() }
        let read = await Self.overviews(open.client)
        await open.client.respond(.connectionsAskForAccessSet, .body(exchange.reply))
        let reply = ConnectionLatch()
        await open.client.holdReply(reply)
        try open.press()
        #expect(try !open.toggle().isOn && !open.toggle().isEnabled, "The press shows at once and can't be repeated yet.")
        await reply.release()
        try await readTestProgress { open.model.accessChanges.isEmpty }
        #expect(await open.client.writes.map { $0.params as NSDictionary } == [exchange.params])
        #expect(try !open.toggle().isOn && open.toggle().isEnabled)
        #expect(open.host.texts().contains(Self.off) && open.host.view("connection-access-card") == nil)
        #expect(await Self.overviews(open.client) == read)
    }

    @Test(arguments: [("caller_not_allowed", "This phone can't change settings on Home."), ("store_unavailable", "Not changed. Try again.")])
    func aRefusalPutsTheSwitchBack(_ code: String, _ line: String) async throws {
        let open = try await Self.open(Self.overview("overview-switched-off"))
        defer { open.close() }
        #expect(try !open.toggle().isOn && open.host.texts().contains(Self.off))
        await open.client.respond(.connectionsAskForAccessSet, .refused(code))
        try open.press()
        try await readTestProgress { open.model.accessChanges.values.contains { !$0.isUnderWay } }
        #expect(open.host.texts().contains(line))
        #expect(try !open.toggle().isOn && open.toggle().isEnabled)
    }

    @Test(arguments: ["overview-switched-off", "overview-open-request", nil])
    func afterALostAnswerTheListDecides(_ now: String?) async throws {
        let open = try await Self.open(Self.overview("overview-nothing-open"))
        defer { open.close() }
        await open.client.respond(.connectionsAskForAccessSet, .lost("effect"))
        await open.client.respond(.connectionsOverview, try now.map(Self.overview) ?? .offline)
        try open.press()
        try await readTestProgress { open.model.accessChanges.values.allSatisfy { !$0.isUnderWay } }
        #expect(await open.client.writes.count == 1)
        let texts = open.host.texts()
        #expect(try open.toggle().isOn == (now != "overview-switched-off"))
        #expect(texts.contains("Not changed. Try again.") == (now == "overview-open-request"))
        #expect(texts.contains { $0.hasPrefix("Couldn't confirm the change.") } == (now == nil))
    }

    @Test func aConnectionThatCannotAskHasNoSwitch() async throws {
        let open = try await Self.open(.body(ConnectionsFixture.overview()), key: ConnectionsFixture.key)
        defer { open.close() }
        #expect(open.host.view("connection-access-switch") == nil)
    }

    @Test func aSignInWithoutThePluginsPermissionsSaysWhatIsMissing() async throws {
        let recorded = try Self.recorded("connections-missing-scopes-v1/overview")
        let open = try await Self.open(.body(recorded), key: Self.gmail)
        defer { open.close() }
        let texts = open.host.texts()
        for text in ["Needs permission at Google", "This sign-in doesn't allow Gmail to:", "Read and change your email, and send email",
                     "See and change your email settings and filters", "Add the permissions in Alfonso on Home."] {
            #expect(texts.contains(text), "\(text)")
        }
        #expect(open.model.rows.map(\.connection.missingPermissionLine) == [nil, "Needs permission at Google"])

        let list = try ConnectionsPageHost(ConnectionsPage(model: open.model, open: { _ in }, close: {}))
        defer { list.close() }
        #expect(list.view("connection-overview-1")?.accessibilityValue == "Needs permission at Google")
        #expect(list.view("connection-overview-0")?.accessibilityValue == nil)
    }

    /// Another service's sign-in can't be given more, and a connection that
    /// doesn't work has something else to say first.
    @Test func onlyAWorkingGoogleOrSlackSignInIsSaidToLackPermissions() throws {
        let recorded = try Self.recorded("connections-missing-scopes-v1/overview")
        func line(_ change: (inout [String: Any]) -> Void) throws -> String? {
            var overview = try #require(JSONSerialization.jsonObject(with: recorded) as? [String: Any])
            var row = try #require((overview["connections"] as? [[String: Any]])?.last)
            change(&row)
            overview["connections"] = [row]
            let read = try JSONDecoder().decode(ConnectionsWire.Overview.self, from: JSONSerialization.data(withJSONObject: overview))
            return try #require(read.connections.first).missingPermissionLine
        }
        #expect(try line { $0["credential"] = "oauth:slack:team" } == "Needs permission at Slack")
        #expect(try line { $0["credential"] = "oauth:slacker" } == nil)
        #expect(try line { $0["credential"] = "oauth:mcp:mcp.example.test" } == nil)
        #expect(try line { $0["state"] = "auth_required" } == nil)
        #expect(try line { $0["missing_access"] = nil } == nil)
    }
}

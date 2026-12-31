import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ConnectionToolPageTests {
    private typealias Object = [String: Any]
    private static let id = "plugin-added__teamdocs"
    private static let key = ConnectionKey(computerID: "home", connectionID: id)
    private static let move = tool("move_page", "a", words: "Moves a page to another space.", label: "write")
    private static let comments = tool("list_comments", "b", words: "Reads the comments of a page.", label: "read")

    private static func tool(_ name: String, _ revision: String, words: String? = nil, label: String = "read",
                             changed: Bool = false) -> Object {
        ["name": name, "revision": "sha256:\(revision)", "title": name, "description": words as Any? ?? NSNull(), "label": label,
         "label_source": "server", "tags": [], "status": "held",
         "held_reason": changed ? "tool_changed_requires_approval" : "new_tool_requires_approval"]
    }

    private static func row(held: Int, state: String = "active", more: Object = [:]) -> Object {
        ["connection_id": id, "app_key": "added__teamdocs", "name": "Teamdocs", "owner": "direct", "state": state,
         "origin": "added", "plugin": "@local/plugin-teamdocs", "tools": ["held": held, "usable": 4]].merging(more) { _, new in new }
    }

    private static func overview(_ rows: [Object]) -> ConnectionsFixtureClient.Reply {
        .body(ConnectionsFixture.data(["connections": rows]))
    }

    private static func list(_ tools: [Object], listing: String = "listed") -> ConnectionsFixtureClient.Reply {
        .body(ConnectionsFixture.data(["listing": listing, "tools": tools]))
    }

    private static func approved(_ names: String...) -> ConnectionsFixtureClient.Reply {
        .body(ConnectionsFixture.data(["outcome": "approved", "tools": names]))
    }

    private static func client(_ tools: [Object], row: Object? = nil) async -> ConnectionsFixtureClient {
        let client = ConnectionsFixtureClient()
        await client.respond(.connectionsOverview, overview([row ?? Self.row(held: tools.count)]))
        await client.respond(.connectionsTools, list(tools))
        return client
    }

    /// The hosted page of the connection, once its tools and what its computer offers are known.
    private static func open(_ client: ConnectionsFixtureClient, category: UIContentSizeCategory = .large,
                             rearm: Duration = .zero) async throws -> (ConnectionsModel, ConnectionsPageHost) {
        let model = ConnectionsModel()
        model.toolRearmDelay = rearm
        model.updateComputers([client.source], accountID: "signed-in")
        model.open()
        let page = ConnectionPage(model: model, key: key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page, category: category)
        try await readTestProgress("the connection's reads did not finish") {
            model.presentation != nil && model.toolReadInProgress == nil && !model.isCheckingEditOperations && model.policies.value != nil
        }
        return (model, host)
    }

    private static func approveButton(_ host: ConnectionsPageHost) throws -> PaperButton {
        try host.control("connection-approve-tools", as: PaperButton.self)
    }

    private static func sent(_ client: ConnectionsFixtureClient) async -> [[[String: String]]] {
        await client.writes.filter { $0.method == "connections.tools.approve" }.compactMap { $0.params["tools"] as? [[String: String]] }
    }

    @Test func aConnectionsRowSaysHowManyToolsWait() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.connectionsOverview, Self.overview([
            Self.row(held: 2, more: ["connection_id": "two"]),
            Self.row(held: 1, state: "auth_required", more: ["connection_id": "one"]),
            Self.row(held: 3, more: ["connection_id": "catalog", "origin": NSNull(), "plugin": "@cortexkit/plugin-linear"]),
        ]))
        let model = ConnectionsModel()
        model.updateComputers([client.source], accountID: "signed-in")
        let host = try ConnectionsPageHost(ConnectionsPage(model: model, open: { _ in }, close: {}))
        defer { host.close(); model.close() }
        try await readTestProgress { model.rows.count == 3 }
        #expect(host.view("connection-overview-0")?.accessibilityValue == "2 new tools wait for your approval")
        #expect(host.view("connection-overview-1")?.accessibilityValue
                == "Needs sign-in again on Home, 1 new tool waits for your approval")
        #expect(host.view("connection-overview-2")?.accessibilityValue == nil)
        #expect(await !client.calls.contains { $0.method == "connections.tools" })
    }

    @Test func onePressApprovesTheListedToolsAtTheirRevisions() async throws {
        let client = await Self.client([Self.move, Self.comments, Self.tool("old_page", "c", label: "unclassified", changed: true)])
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        let texts = host.texts()
        for text in ["New tools", "No Fonso can use these tools before you approve them.", "move_page", "list_comments", "old_page",
                     "The server says:", "Moves a page to another space.", "Reads the comments of a page.",
                     "The server says nothing about it.", "This tool has changed."] {
            #expect(texts.contains(text), "\(text)")
        }
        #expect(texts.contains("Changes") && texts.contains("Reads"))

        await client.respond(.connectionsToolsApprove, Self.approved("move_page", "list_comments", "old_page"))
        await client.respond(.connectionsTools, Self.list([]))
        let answer = ConnectionLatch()
        await client.holdReply(answer)
        let button = try Self.approveButton(host)
        #expect(button.title == "Approve 3 tools")
        #expect(button.symbol == DeviceOwnerCheck.current().symbol)
        #expect(button.accessibilityLabel == "Approve 3 tools, then verify it’s you")
        #expect(!texts.contains(VerificationWords.title))
        try host.tap("connection-approve-tools")
        button.sendActions(for: .touchUpInside)
        try await readTestProgress { await client.writes.count == 1 }
        #expect(host.texts().contains("Approving…") && host.texts().contains("move_page"))
        #expect(try !Self.approveButton(host).isEnabled)
        await answer.release()
        try await readTestProgress { model.pending.isEmpty }
        #expect(model.feedback == .saved)
        #expect(!host.texts().contains("New tools") && host.view("connection-approve-tools") == nil)
        #expect(model.rows.map(\.connection.waitingTools) == [0])
        #expect(await Self.sent(client) == [[["name": "move_page", "revision": "sha256:a"], ["name": "list_comments", "revision": "sha256:b"],
                                             ["name": "old_page", "revision": "sha256:c"]]])
        #expect(await client.writes.first?.params["connection_id"] as? String == Self.id)
    }

    @Test func aChangedToolApprovesNothingAndTheNewListNeedsItsOwnPress() async throws {
        let client = await Self.client([Self.move])
        let (model, host) = try await Self.open(client, rearm: .seconds(3_600))
        defer { host.close(); model.close() }
        await client.respond(.connectionsToolsApprove, .refused("tool_revision_changed"))
        await client.respond(.connectionsTools, Self.list([Self.tool("move_page", "z", words: "Moves and deletes.", label: "write", changed: true)]))
        let button = try Self.approveButton(host)
        try host.tap("connection-approve-tools")
        try await readTestProgress { model.feedback == .toolsChanged && model.toolReadInProgress == nil }
        #expect(host.texts().contains("These tools changed while you were looking. Please check them again."))
        #expect(host.texts().contains("Moves and deletes.") && !host.texts().contains { $0.contains("not for display") })
        // A press meant for the earlier list does nothing, and neither does one right after the new list came.
        button.sendActions(for: .touchUpInside)
        let next = try Self.approveButton(host)
        #expect(!next.isEnabled)
        next.sendActions(for: .touchUpInside)
        #expect(model.pending.isEmpty)
        #expect(await Self.sent(client).count == 1)
    }

    @Test func theNewListCanBeApprovedAfterItWasShown() async throws {
        let client = await Self.client([Self.move])
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        await client.respond(.connectionsTools, Self.list([Self.move, Self.comments]))
        let button = try Self.approveButton(host)
        let read = ConnectionLatch()
        await client.enqueue(.connectionsTools, Self.list([Self.move, Self.comments]), gate: read)
        model.refresh()
        try await readTestProgress { model.toolReadInProgress != nil && !model.isCheckingEditOperations }
        #expect(host.texts().contains("move_page") && !host.texts().contains("list_comments"))
        await read.release()
        try await readTestProgress { model.toolReadInProgress == nil && model.toolReview.isArmed && !model.isCheckingEditOperations }
        button.sendActions(for: .touchUpInside)
        #expect(model.pending.isEmpty)
        await client.respond(.connectionsToolsApprove, Self.approved("move_page", "list_comments"))
        await client.respond(.connectionsTools, Self.list([]))
        #expect(try Self.approveButton(host).accessibilityLabel == "Approve 2 tools, then verify it’s you")
        try host.tap("connection-approve-tools")
        try await readTestProgress { model.feedback == .saved && model.pending.isEmpty }
        #expect(await Self.sent(client).map(\.count) == [2])
    }

    @Test(arguments: [true, false])
    func afterALostAnswerTheListDecides(_ arrived: Bool) async throws {
        let client = await Self.client([Self.move])
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        await client.respond(.connectionsToolsApprove, .lost("effect"))
        if arrived { await client.respond(.connectionsTools, Self.list([])) }
        try host.tap("connection-approve-tools")
        try await readTestProgress { await client.writes.count == 1 && model.pending.isEmpty }
        #expect(await client.lookups == 0)
        #expect(await client.writes.count == 1)
        if arrived {
            #expect(model.feedback == .saved && !host.texts().contains("New tools"))
        } else {
            #expect(host.texts().contains("No answer came, and the tools still wait. You can approve them again."))
            #expect(try Self.approveButton(host).isEnabled)
            await client.respond(.connectionsToolsApprove, Self.approved("move_page"))
            await client.respond(.connectionsTools, Self.list([]))
            try host.tap("connection-approve-tools")
            try await readTestProgress { model.feedback == .saved && model.pending.isEmpty }
            #expect(await client.writes.count == 2)
        }
    }

    @Test func aLostAnswerStaysOpenUntilTheListCanBeRead() async throws {
        let client = await Self.client([Self.move])
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        await client.respond(.connectionsToolsApprove, .lost(nil))
        await client.respond(.connectionsTools, .offline)
        try host.tap("connection-approve-tools")
        try await readTestProgress { model.feedback == .unconfirmed }
        #expect(host.texts().contains("Couldn't check whether the tools were approved.") && host.texts().contains("move_page"))
        #expect(try !Self.approveButton(host).isEnabled)
        await client.respond(.connectionsTools, Self.list([]))
        try host.tap("connection-tools-retry")
        try await readTestProgress { model.pending.isEmpty }
        #expect(model.feedback == .saved)
        #expect(await client.writes.count == 1)
    }

    @Test(arguments: ["approval", "list", "program"])
    func whatThisPhoneCannotApproveIsLeftToTheComputer(_ missing: String) async throws {
        let client = await Self.client([Self.move, Self.comments],
            row: missing == "program" ? Self.row(held: 2, state: "degraded", more: ["kind": "remote", "start_error": "server_changed"]) : nil)
        if missing != "program" { await client.deny(.connectionsToolsApprove) }
        if missing == "list" { await client.deny(.connectionsTools) }
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        let texts = host.texts()
        #expect(texts.contains("Approve them in Alfonso on Home."))
        #expect(host.view("connection-approve-tools") == nil)
        #expect(texts.contains(missing == "list" ? "2 new tools wait for your approval." : "move_page"))
    }

    @Test(arguments: [("caller_not_allowed", "Not approved. This phone can't approve tools on Home."),
                      ("local_server_needs_this_computer", "Not approved. The program behind this server has changed.")])
    func aRefusalThatOnlyTheComputerCanLiftTakesTheButtonAway(_ code: String, _ line: String) async throws {
        let client = await Self.client([Self.move])
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        await client.respond(.connectionsToolsApprove, .refused(code))
        try host.tap("connection-approve-tools")
        try await readTestProgress { model.pending.isEmpty }
        let texts = host.texts()
        #expect(texts.contains(line) && texts.contains("Approve them in Alfonso on Home.") && texts.contains("move_page"))
        #expect(!texts.contains { $0.contains("not for display") })
        #expect(host.view("connection-approve-tools") == nil)
    }

    @Test func aDeclinedCheckLeavesTheToolsWaiting() async throws {
        let client = await Self.client([Self.move])
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        await client.respond(.connectionsToolsApprove, .body(ConnectionsFixture.data(["outcome": "declined"])))
        try host.tap("connection-approve-tools")
        try await readTestProgress { model.feedback == .declined }
        #expect(host.texts().contains("Not approved. \(VerificationWords.incomplete)"))
        #expect(try Self.approveButton(host).isEnabled)
    }

    @Test func thePageSaysWhatItCannotShowAndApprovesOnlyWhatItShows() async throws {
        let long = Self.tool("long", "l", words: String(repeating: "a", count: ConnectionsWire.WaitingTool.wordsLimit + 1))
        let client = await Self.client([Self.move, long])
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        #expect(host.texts().contains(
            "1 tool can't be shown in full on this phone, so it can't be approved here. Approve it in Alfonso on Home."))
        #expect(try Self.approveButton(host).accessibilityLabel == "Approve 1 tool, then verify it’s you")
        await client.respond(.connectionsToolsApprove, Self.approved("move_page"))
        try host.tap("connection-approve-tools")
        try await readTestProgress { await client.writes.count == 1 }
        #expect(await Self.sent(client) == [[["name": "move_page", "revision": "sha256:a"]]])
    }

    @Test func moreThanOneApprovalHoldsAreApprovedInTurn() async throws {
        let client = await Self.client((0..<1_026).map { Self.tool("tool_\($0)", "\($0)") })
        let model = ConnectionsModel()
        defer { model.close() }
        model.updateComputers([client.source], accountID: "signed-in")
        model.open()
        model.show(Self.key)
        try await readTestProgress { model.toolReview.status == .loaded && !model.isCheckingEditOperations }
        let presentation = try #require(model.presentation)
        let decision = try #require(model.toolDecision(in: presentation))
        #expect(decision.tools.count == 1_024 && model.toolReview.later == 2)
        #expect(ConnectionPageCopy.laterTools(2) == "2 more tools are shown after you approve these.")
        try #require(model.submit(decision))
        #expect(!model.submit(decision))
        try await readTestProgress { await client.writes.count == 1 }
        #expect(await Self.sent(client).first?.count == 1_024)
    }

    @Test func aPluginFromTheCatalogHasNoSection() async throws {
        let client = await Self.client([Self.move], row: Self.row(held: 1, more: ["origin": NSNull(), "plugin": "@cortexkit/plugin-linear"]))
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        #expect(!host.texts().contains("New tools"))
        #expect(await !client.calls.contains { $0.method == "connections.tools" })
    }

    @Test func aListThatIsStillBeingMadeOrFailedSaysSo() async throws {
        let client = await Self.client([], row: Self.row(held: 1))
        await client.respond(.connectionsTools, Self.list([], listing: "pending"))
        let (model, host) = try await Self.open(client)
        defer { host.close(); model.close() }
        #expect(host.texts().contains("Checking for tools…") && host.view("connection-approve-tools") == nil)
        await client.respond(.connectionsTools, Self.list([], listing: "failed"))
        model.reloadTools(for: Self.key)
        try await readTestProgress { model.toolReview.status == .failed }
        #expect(host.texts().contains("Couldn't load the tools."))
        await client.respond(.connectionsTools, Self.list([Self.move]))
        try host.tap("connection-tools-retry")
        try await readTestProgress { model.toolReview.status == .loaded }
        #expect(host.texts().contains("move_page"))
    }

    @Test func theLargestTextSizeCutsNothingAndVoiceOverReadsEveryPart() async throws {
        let words = "Moves a page.\n" + String(repeating: "It also moves everything below the page. ", count: 12)
        let client = await Self.client([Self.tool("move_page_to_another_space_with_everything_below", "a", words: words, label: "write", changed: true)])
        let (model, host) = try await Self.open(client, category: .accessibilityExtraExtraExtraLarge)
        defer { host.close(); model.close() }
        let button = try Self.approveButton(host)
        try host.hit(button)
        #expect(button.isAccessibilityElement && button.bounds.height >= button.sizeThatFits(button.bounds.size).height - 1)
        let page = try #require(host.window.rootViewController as? ConnectionPage)
        page.scroll.setContentOffset(.zero, animated: false)
        host.window.layoutIfNeeded()
        let views = host.descendants(page.scroll)
        let text = try #require(views.compactMap { $0 as? ApprovalLiteralText }.first)
        #expect(text.accessibilityLabel == words && text.isAccessibilityElement)
        #expect(text.bounds.height >= text.sizeThatFits(CGSize(width: text.bounds.width, height: .greatestFiniteMagnitude)).height - 1)
        for line in ["move_page_to_another_space_with_everything_below", "Changes", "This tool has changed.", "The server says:"] {
            let label = try #require(views.compactMap { $0 as? UILabel }.first { $0.text == line }, "\(line)")
            #expect(label.isAccessibilityElement && label.numberOfLines == 0, "\(line)")
            let frame = label.convert(label.bounds, to: page.scroll)
            #expect(frame.minX >= 0 && frame.maxX <= page.scroll.bounds.width + 1, "\(line)")
            #expect(label.bounds.height >= label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height - 2, "\(line)")
        }
    }
}

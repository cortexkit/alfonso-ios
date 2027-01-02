import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ConnectionsPageTests {
    @Test func anInheritedAllowDoesNotOfferToSendMailWithoutAsking() async throws {
        typealias Object = [String: Any]
        let file = TestFolders.fixtures
            .appendingPathComponent("email-send-v1/calls.json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Object])
        let reply = try #require(cases["policies_list_inherited_allow"]?["reply"] as? Object)
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(ConnectionsFixture.data(reply)))
        let model = try await ConnectionsFixture.open(client)
        defer { model.close() }
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try await navigationHost(showing: page)
        defer { host.close() }
        let mail = try host.control("connection-setting-3", as: UIButton.self)
        let other = try host.control("connection-setting-4", as: UIButton.self)
        #expect(mail.accessibilityLabel == "Send email")
        #expect(mail.accessibilityValue == "Ask first")
        #expect(mail.menu?.children.map(\.title) == ["Ask first", "Block"])
        #expect(other.accessibilityLabel == "Other actions")
        #expect(other.accessibilityValue == "Allow")
        #expect(host.texts().contains("Manage email rules in Permissions."))
        #expect(await client.dispatchAttempts == 0)
        #expect(await client.writes.isEmpty)
    }

    @Test func unavailableSettingsOnlyOfferNarrowerChoicesAndRulesRemainRemovable() async throws {
        let client = ConnectionsFixtureClient()
        var deny = ConnectionsFixture.permissionRow(id: "plxr_fixture_unavailable_deny")
        deny["effect"] = "deny"
        deny["subject_label"] = "Navigate"
        deny["scope_label"] = "No Fonso may navigate to example.test"
        let inventory = ConnectionsFixture.permissionList([deny])
        await client.respond(.permissionsListAll, .body(inventory))
        await client.respond(.policiesList, .body(try ConnectionsFixture.unavailableAction("policies_list")))
        let driver = ConnectionsFixture.permissionDriver(client)
        let model = try await ConnectionsFixture.open(client, permissions: driver)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try await navigationHost(showing: page)
        defer { host.close(); model.close() }
        try await readTestProgress { driver.serviceRules(on: client.id).count == 1 && model.operations.contains(.permissionsRevoke) }
        let action = try host.control("connection-setting-1", as: UIButton.self)
        #expect(action.accessibilityLabel == "Send mail")
        #expect(action.accessibilityValue == "Unavailable · Saved setting: Allow")
        #expect(host.texts().contains("Unavailable · Saved setting: Allow"))
        #expect(action.menu?.children.map(\.title) == ["Ask first", "Block"])
        let wildcard = try host.control("connection-setting-2", as: UIButton.self)
        #expect(wildcard.accessibilityLabel == "Other actions")
        #expect(wildcard.menu?.children.map(\.title) == ["Ask first", "Allow", "Block"])
        let rule = try #require(host.view("connection-rule-0"))
        #expect(rule.accessibilityLabel?.contains("Unavailable") == true)
        #expect(rule.accessibilityCustomActions?.map(\.name) == ["Remove"])
        await client.respond(.policiesList, .body(try ConnectionsFixture.unavailableAction("policies_list_after_narrowing")))
        try host.choose("Ask first", on: "connection-setting-1")
        try await readTestProgress { model.feedback == .saved }
        #expect(host.view(label: "Send mail") == nil)
        #expect(host.view("connection-rule-0") != nil)
        #expect(await client.writes.count == 1)
    }

    @Test func aGenericRuleCannotRetryAnActionThatRequiresASendingAccount() async throws {
        typealias Object = [String: Any]
        let file = TestFolders.fixtures
            .appendingPathComponent("email-send-v1/calls.json")
        let cases = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        let refusals = try #require(cases["refusals"] as? [String: Object])
        let sample = try #require(refusals["email_rule_required"])
        let request = try #require(sample["request"] as? Object)
        let reply = try #require(sample["reply"] as? Object)
        let code = try #require(reply["code"] as? String)
        let rule = try ConnectionsWire.RuleAdd(connectionID: "gmail-work", action: "send_message",
                                               holder: .agent("agent-mail"), target: nil, effect: .allow)
        let generic = ConnectionsWire.Request.addRule(rule)
        #expect(generic.method == request["method"] as? String)
        let params = try #require(request["params"] as? Object)
        let encoded = try generic.checkedParams()
        #expect(NSDictionary(dictionary: params).isEqual(to: encoded))

        let client = ConnectionsFixtureClient()
        var other = ConnectionsFixture.policy(action: "read", targets: [])
        other["title"] = "Read mail"
        await client.respond(.policiesList, .body(ConnectionsFixture.policies([
            ConnectionsFixture.policy(action: rule.action), other,
        ])))
        await client.respond(.rulesAdd, .refused(code))
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        try host.tap("connection-add-rule")
        try await readTestProgress {
            page.presentedViewController?.viewIfLoaded?.window != nil && page.presentedViewController?.transitionCoordinator == nil
        }
        let id = try #require(model.draft?.id)
        try host.choose("Any Fonso", on: "connection-rule-who")
        let oldButton = try host.control("connection-rule-submit", as: PaperButton.self)
        try host.tap("connection-rule-submit")
        try await readTestProgress { model.feedback == .failed(code: "email_rule_required", field: nil) }
        #expect(host.texts().contains("Not added. This action needs a rule that names the sending account."))
        #expect(!host.texts().contains("Not added. Try again."))
        #expect(!(try host.control("connection-rule-submit", as: PaperButton.self)).isEnabled)
        #expect(model.ruleDecision(in: id) == nil)
        oldButton.sendActions(for: .touchUpInside)
        #expect(model.feedback == .failed(code: code, field: nil))
        try host.choose("Read mail", on: "connection-rule-what")
        #expect(model.ruleDecision(in: id) != nil)
        try host.choose("Send mail", on: "connection-rule-what")
        #expect(model.ruleDecision(in: id) == nil)
        #expect(await client.writes.count == 1)
    }

    @Test func anUnavailableActionDoesNotOfferARetry() throws {
        for (example, operation, status) in [("policies_set_unavailable", FedOperation.policiesSet, "Not changed."),
                                             ("rules_add_unavailable", .rulesAdd, "Not added.")] {
            do {
                _ = try ConnectionsFixture.unavailableAction(example, operation: operation)
                Issue.record("Expected a recorded refusal")
            } catch {
                let refusal = try #require(ConnectionWire.Refusal(error))
                #expect(refusal.code == "action_unavailable")
                let feedback = ConnectionPageCopy.feedback(.failed(code: refusal.code, field: refusal.field),
                                                           operation: operation, computer: "Home")
                #expect(feedback?.line == "\(status) This action is unavailable.")
            }
        }
    }

    /// With a damaged file a computer lists nothing. The page says why and what helps, and names the computer when there are several.
    @Test(arguments: [("database", "The database of Service Connections is damaged."),
                      ("list-of-removed-permissions", "Service Connections can’t start, because its list of revoked permissions is damaged")], [1, 2])
    func aDamagedServiceSaysWhyItListsNothing(_ damage: (String, String), computers: Int) async throws {
        let recorded = try JSONSerialization.jsonObject(with: Data(contentsOf: TestFolders.fixtures
            .appendingPathComponent("damaged-store-v1/\(damage.0).json")))
        let refusal = try ConnectionsFixture.data(#require((recorded as? [String: Any])?["refused_call"] as? [String: Any]))
        let home = ConnectionsFixtureClient(), test = ConnectionsFixtureClient("test")
        await home.respond(.connectionsOverview, .refusal(refusal))
        await test.respond(.connectionsOverview, .body(ConnectionsFixture.overview([])))
        let model = ConnectionsModel()
        model.updateComputers(computers == 1 ? [home.source] : [home.source, test.source], accountID: "test")
        let host = try await navigationHost(showing: ConnectionsPage(model: model, open: { _ in }, close: {}))
        defer { host.close(); model.close() }
        try await readTestProgress { model.overviews[home.id]?.causes != nil }
        let lead = computers == 1 ? "" : "Home · "
        #expect(host.texts().contains { $0.hasPrefix(lead + damage.1) }, "\(host.texts())")
        #expect(host.view(label: "Try again") != nil && !host.texts().contains { $0.contains("Couldn't read") })
    }

    @Test func overviewKeepsPartialAndOfflineSeparateFromEmpty() async throws {
        let home = ConnectionsFixtureClient()
        let test = ConnectionsFixtureClient("test")
        let row: [String: Any] = ConnectionsFixture.row(name: "Gmail", account: "work", state: "auth_required")
            .merging(["credential_id": "PRIVATE-OVERVIEW-CREDENTIAL", "url": "https://PRIVATE-OVERVIEW-URL.test/"])
            { first, _ in first }
        await home.respond(.connectionsOverview, .body(ConnectionsFixture.data(["connections": [row, ["bad": 0]]])))
        await test.respond(.connectionsOverview, .offline)
        let model = ConnectionsModel()
        model.updateComputers([home.source, test.source], accountID: "test")
        var opened: ConnectionKey?
        var closed = false
        let page = ConnectionsPage(model: model, open: { opened = $0 }, close: { closed = true })
        let host = try await navigationHost(showing: page)
        defer { host.close(); model.close() }
        try await readTestProgress { model.rows.count == 1 && model.overviews[test.id] == .offline }
        let texts = host.texts()
        #expect(texts.contains("Gmail · work"))
        #expect(texts.contains("Home"))
        #expect(texts.contains("Needs sign-in again on Home"))
        #expect(model.rows.first?.connection.overviewStateLine(computer: nil) == "Needs sign-in again")
        #expect(texts.contains("Couldn't read the connections on Home."))
        #expect(texts.contains("Test isn't answering. Its connections aren't shown."))
        #expect(!texts.contains { $0.contains("PRIVATE-") || $0.hasPrefix("No connections yet.") })
        try host.tap("connection-overview-0")
        #expect(opened == ConnectionsFixture.key)

        await home.respond(.connectionsOverview, .body(ConnectionsFixture.overview([])))
        await test.respond(.connectionsOverview, .body(ConnectionsFixture.overview([])))
        try host.tap("connections-retry")
        try await readTestProgress { model.isEmpty }
        #expect(host.texts().contains("No connections yet. Add one in Alfonso on the computer."))
        try host.tap(label: "Back")
        #expect(closed)
    }

    @Test func overviewDoesNotHideUnknownConnectionStates() async throws {
        let client = ConnectionsFixtureClient()
        let rows = [ConnectionsFixture.row(name: "Future service", state: "future_state"),
                    ConnectionsFixture.row(id: "off", name: "Switched-off service", state: "disabled")]
        await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview(rows)))
        let model = ConnectionsModel()
        model.updateComputers([client.source], accountID: "signed-in")
        let host = try await navigationHost(showing: ConnectionsPage(model: model, open: { _ in }, close: {}))
        defer { host.close(); model.close() }
        try await readTestProgress { model.rows.count == 2 }
        let texts = host.texts()
        #expect(texts.contains("Status unknown") && !texts.contains("future_state"))
        #expect(texts.contains("Switched off"))
    }

    /// Service Connections says what to do about a service it can't reach. A connection that fails for another reason, or works
    /// again, has no such sentence.
    @Test func aServiceThatCantBeReachedSaysWhatToDo() async throws {
        let sample = TestFolders.fixtures
            .appendingPathComponent("connections-app-v1/overview-problems.json")
        let served = try Data(contentsOf: sample)
        let client = ConnectionsFixtureClient()
        await client.respond(.connectionsOverview, .body(served))
        let model = ConnectionsModel()
        model.updateComputers([client.source], accountID: "signed-in")
        defer { model.close() }
        model.open()
        try await readTestProgress { model.rows.count == 6 }
        let problems = Dictionary(uniqueKeysWithValues: model.rows.compactMap { row in row.connection.problem.map { (row.id.connectionID, $0) } })
        #expect(problems.keys.sorted() == ["plugin-ck__linear", "plugin-ck__mcp"])
        #expect(problems["plugin-ck__linear"]?.hasPrefix("The proxy that this computer is set to use doesn't answer.") == true)

        let host = try await navigationHost(showing: ConnectionPage(
            model: model, key: .init(computerID: client.id, connectionID: "plugin-ck__linear"),
            openHistory: { _ in }, openEntry: { _, _ in }, close: {}))
        defer { host.close() }
        try await readTestProgress { model.presentation != nil }
        let texts = host.texts()
        #expect(texts.contains("Not working right now"))
        // The page says it in the words that every part of CortexKit has for it, with the computer's name.
        #expect(texts.contains("Your network’s proxy doesn’t answer, so there’s no connection."), "\(texts)")
        #expect(texts.contains("Check its address in the network settings of Home, or ask whoever runs your network."))
    }

    @Test func aLocalServerNobodyAddedDoesNotMakeTheOverviewLookUnreadable() async throws {
        let home = ConnectionsFixtureClient()
        let file = TestFolders.fixtures
            .appendingPathComponent("connections-local-mcp-v1/overview.json")
        await home.respond(.connectionsOverview, .body(try Data(contentsOf: file)))
        let model = ConnectionsModel()
        model.updateComputers([home.source], accountID: "signed-in")
        let host = try await navigationHost(showing: ConnectionsPage(model: model, open: { _ in }, close: {}))
        defer { host.close(); model.close() }
        try await readTestProgress { model.rows.count == 1 && model.overviews[home.id] != nil }
        let texts = host.texts()
        #expect(texts.contains { $0.hasPrefix("Files") })
        #expect(!texts.contains { $0.contains("Couldn't read the connections on") })
        #expect(host.view("connections-retry") == nil)
    }

    @Test func overviewExplainsWhenNoComputersArePaired() async throws {
        let model = ConnectionsModel()
        model.updateComputers([], accountID: "signed-in")
        let host = try await navigationHost(showing: ConnectionsPage(model: model, open: { _ in }, close: {}))
        defer { host.close(); model.close() }

        let texts = host.texts()
        #expect(texts.contains("No computers are paired."))
        #expect(!texts.contains { $0.hasPrefix("No connections yet.") })
        #expect(host.view("connections-retry") == nil)
    }

    @Test func unpairedDetailKeepsTheNameOfItsOwnComputer() async throws {
        let studio = ConnectionsFixtureClient("studio")
        let library = ConnectionsFixtureClient("library")
        let model = ConnectionsModel()
        model.updateComputers([studio.source, library.source], accountID: "signed-in")
        let key = ConnectionKey(computerID: studio.id, connectionID: "connection")
        let page = ConnectionPage(model: model, key: key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try await navigationHost(showing: page)
        defer { host.close(); model.close() }

        model.updateComputers([library.source], accountID: "signed-in")
        try await readTestProgress { host.texts().contains("Studio is no longer paired.") }
    }

    @Test func detailsKeepTheComputerAccountAndNonActiveStateOfTheSelectedRow() async throws {
        let home = ConnectionsFixtureClient()
        let test = ConnectionsFixtureClient("test")
        await home.respond(.connectionsOverview, .body(ConnectionsFixture.overview([ConnectionsFixture.row(state: "disabled")])))
        await test.respond(.connectionsOverview, .body(ConnectionsFixture.overview([ConnectionsFixture.row(state: "pending")])))
        let model = ConnectionsModel()
        model.updateComputers([home.source, test.source], accountID: "signed-in")
        let (nav, host) = try await navigationHost()
        defer { host.close(); model.close() }
        let overview = ConnectionsPage(model: model, open: { [weak nav] key in
            let detail = ConnectionPage(model: model, key: key, openHistory: { _ in }, openEntry: { _, _ in },
                                        close: { [weak nav] in nav?.popViewController(animated: true) })
            nav?.pushViewController(detail, animated: true)
        }, close: {})
        nav.pushViewController(overview, animated: true)
        try await waitForScreen(ConnectionsPage.self, on: nav)
        try await readTestProgress("expected one connection from each computer") { model.rows.count == 2 }
        try host.tap("connection-overview-1")
        try await waitForScreen(ConnectionPage.self, on: nav)
        try await readTestProgress("the Test account did not open") { model.presentation?.key.computerID == test.id }
        let pending = host.texts()
        #expect(pending.contains("Mail · account") && pending.contains("On Test"))
        #expect(pending.contains("Being set up") && !pending.contains("Off"))

        try host.tap(label: "Back")
        try await waitForScreen(ConnectionsPage.self, on: nav)
        #expect(nav.topViewController === overview)
        try host.tap("connection-overview-0")
        try await waitForScreen(ConnectionPage.self, on: nav)
        try await readTestProgress("the Home account did not open") { model.presentation?.key.computerID == home.id }
        let off = host.texts()
        #expect(off.contains("Mail · account") && off.contains("On Home"))
        #expect(off.contains("Off") && !off.contains("Being set up"))

        model.updateComputers([home.source], accountID: "signed-in")
        #expect(host.texts().contains("On Home"))
    }

    @Test func settingsMenuShowsOriginAndWaitsForWriteSettlement() async throws {
        let client = ConnectionsFixtureClient()
        let policies = ConnectionsFixture.policies([ConnectionsFixture.policy(action: "*", setting: "block", targets: []),
                                                     ConnectionsFixture.policy()])
        await client.respond(.policiesList, .body(policies))
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try await navigationHost(showing: page)
        defer { host.close(); model.close() }
        let presentation = try #require(model.presentation)
        try await readTestProgress { model.canSet("send", in: presentation) }
        #expect(host.texts().contains("Same as other actions"))
        let button = try host.control("connection-setting-0", as: UIButton.self)
        #expect(button.accessibilityLabel == "Send mail")
        #expect(try host.control("connection-setting-1", as: UIButton.self).accessibilityLabel == "Other actions")
        #expect(button.menu?.children.map(\.title) == ["Ask first", "Allow", "Block"])
        let allow = try #require(button.menu?.children[1] as? UIAction)
        #expect(allow.subtitle == nil)
        #expect(allow.accessibilityLabel == "Allow, then verify it’s you")
        #expect(allow.image != nil)

        let held = ConnectionLatch()
        await client.holdReply(held)
        await client.respond(.policiesSet, .body(ConnectionsFixture.data(["outcome": "declined"])))
        func frames() throws -> [CGRect] {
            try [0, 1].map { index in
                let setting = try host.control("connection-setting-\(index)", as: UIButton.self)
                return setting.convert(setting.bounds, to: nil)
            }
        }
        let before = try frames()
        try host.choose("Allow", on: "connection-setting-0")
        try await readTestProgress { await client.writes.count == 1 }
        #expect(try host.control("connection-setting-0", as: UIButton.self).accessibilityValue == "Saving…")
        #expect(host.texts().filter { $0 == "Saving…" }.count == 1, "only the button says so")
        #expect(try frames() == before, "a row moved")
        #expect(!((try host.control("connection-setting-1", as: UIButton.self)).isEnabled))
        #expect(!((try host.control("connection-add-rule", as: UIButton.self)).isEnabled))
        await held.release()
        try await readTestProgress { model.feedback == .declined }
        #expect(host.texts().contains("Not changed. Verifying it’s you didn’t complete."))
        #expect(try frames() == before, "a row moved")
        #expect(try host.control("connection-setting-0", as: UIButton.self).isEnabled)
    }

    @Test(arguments: ["navigate", "send"])
    func onlyMatchingInheritedSettingSaysSameAsOtherActions(action: String) async throws {
        let file = TestFolders.fixtures
            .appendingPathComponent("person-action-rules-v1/app-ops.json")
        let samples = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: Any]])
        let sample = try #require(samples["policies_list"])
        let request = try #require(sample["request"] as? [String: Any])
        #expect(request["method"] as? String == FedOperation.policiesList.rawValue)
        let reply = try #require(sample["reply"] as? [String: Any])
        #expect(reply["type"] as? String == "Response")
        var body = try #require(reply["body"] as? [String: Any])
        var rows = try #require(body["policies"] as? [[String: Any]])
        rows = rows.filter { row in
            guard let name = row["action"] as? String else { return false }
            return name == "inspect" || name == action || name == "*"
        }
        for index in rows.indices {
            let name = rows[index]["action"] as? String
            if name == "inspect" { rows[index]["in_force"] = "allow" }
            if name == action { rows[index]["in_force"] = "ask_first" }
            if name == "*" { rows[index]["setting"] = "allow" }
        }
        body["policies"] = rows
        let source = FedManagementClient.moduleSource(for: FedOperation.policiesList.rawValue)
        let decoded = try FedManagementClient.decodeReply(body: ConnectionsFixture.data(body),
                                                          method: FedOperation.policiesList.rawValue, source: source)
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(decoded))
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try await navigationHost(showing: page)
        defer { host.close(); model.close() }

        #expect(try host.control("connection-setting-0", as: UIButton.self).accessibilityValue == "Allow")
        let inherited = try host.control("connection-setting-1", as: UIButton.self)
        #expect(inherited.accessibilityLabel == (action == "send" ? "Send mail" : "Navigate"))
        #expect(inherited.accessibilityValue == "Ask first")
        #expect(try host.control("connection-setting-2", as: UIButton.self).accessibilityValue == "Allow")
        // Count drawn labels: `texts()` also lists each label's VoiceOver
        // label, which repeats its text, so every label appears there twice.
        _ = host.texts()
        let labels = host.descendants(host.window).compactMap { ($0 as? UILabel)?.text }
        #expect(labels.filter { $0 == "Same as other actions" }.count == 1, "labels: \(labels)")
    }

    @Test func inheritedOriginStaysWithTheVisibleSettingsDuringPendingReadback() async throws {
        let client = ConnectionsFixtureClient()
        let wildcard = ConnectionsFixture.policy(action: "*", setting: "block", targets: [])
        let before = ConnectionsFixture.policies([ConnectionsFixture.policy(), wildcard])
        await client.respond(.policiesList, .body(before))
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try await navigationHost(showing: page)
        defer { host.close(); model.close() }
        #expect(host.texts().contains("Same as other actions"))

        let reply = ConnectionLatch()
        defer { Task { await reply.release() } }
        let updatedWildcard = ConnectionsFixture.policy(action: "*", setting: "allow", targets: [])
        var inherited = ConnectionsFixture.policy()
        inherited["in_force"] = "allow"
        let after = ConnectionsFixture.policies([inherited, updatedWildcard])
        await client.enqueue(.policiesList, .body(after), gate: reply)
        try host.choose("Allow", on: "connection-setting-1")
        try await readTestProgress("the policy readback did not start") {
            model.pending[ConnectionsFixture.key]?.readbackID != nil && model.policies.value == nil
        }
        let during = host.texts()
        #expect(try host.control("connection-setting-0", as: UIButton.self).accessibilityValue == "Block")
        #expect(during.contains("Same as other actions") && !during.contains("Default"))

        await reply.release()
        try await readTestProgress { model.feedback == .saved }
        #expect(try host.control("connection-setting-0", as: UIButton.self).accessibilityValue == "Allow")
        #expect(host.texts().contains("Same as other actions"))
    }

    @Test(arguments: ["absent", "duplicate", "malformed", "unknown-setting"])
    func inheritedOriginOnlyUsesDefaultWhenTheWildcardIsKnown(scenario: String) async throws {
        let client = ConnectionsFixtureClient()
        let block = ConnectionsFixture.policy(action: "*", setting: "block", targets: [])
        let otherRows: [[String: Any]] = switch scenario {
        case "duplicate": [block, ConnectionsFixture.policy(action: "*", setting: "allow", targets: [])]
        case "malformed": [["action": "*"]]
        case "unknown-setting": [ConnectionsFixture.policy(action: "*", setting: "future", targets: [])]
        default: []
        }
        await client.respond(.policiesList, .body(ConnectionsFixture.policies([ConnectionsFixture.policy()] + otherRows)))
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try await navigationHost(showing: page)
        defer { host.close(); model.close() }

        let texts = host.texts()
        #expect(try host.control("connection-setting-0", as: UIButton.self).accessibilityValue == "Block")
        #expect(texts.contains("Default") == (scenario == "absent"))
        #expect(texts.contains("Unknown") == (scenario != "absent"))
        #expect(!texts.contains("Same as other actions"))
    }

    @Test func addSheetPreservesTypedTargetAndShowsTheStructuredDomainError() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(ConnectionsFixture.policies([
            ConnectionsFixture.policy(targets: ["email", "future.kind", "web.host"]),
            ConnectionsFixture.policy(action: "*", targets: []),
        ])))
        await client.respond(.rulesAdd, .refused("public_mail_domain"))
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page, category: .accessibilityExtraExtraExtraLarge)
        defer { host.close(); model.close() }
        try host.tap("connection-add-rule")
        try await readTestProgress("the rule sheet did not finish appearing") {
            page.presentedViewController?.viewIfLoaded?.window != nil && page.presentedViewController?.transitionCoordinator == nil
        }
        let sheet = try #require(page.presentedViewController as? ConnectionRuleSheet)
        let id = try #require(model.draft?.id)
        #expect(model.draft?.who == nil)
        #expect(host.texts().contains("Choose who this rule is for."))
        #expect(try host.control("connection-rule-what", as: UIButton.self).accessibilityValue == "Send mail")
        #expect(!((try host.control("connection-rule-submit", as: PaperButton.self)).isEnabled))
        #expect(!((try host.control("connection-rule-domain", as: UISwitch.self)).isEnabled))
        #expect(try host.control("connection-rule-kind", as: UIButton.self).menu?.children.map(\.title) == ["Address", "Site"])

        try host.tap("connection-rule-deny")
        try host.choose("Any Fonso", on: "connection-rule-who")
        let input = try host.control("connection-rule-input", as: UITextField.self)
        try host.hit(input)
        input.text = "gmail.com"
        input.sendActions(for: .editingChanged)
        try host.choose("Site", on: "connection-rule-kind")
        #expect(host.texts().contains("Clear the address first."))
        try host.choose("Every action", on: "connection-rule-what")
        #expect(model.draft?.input == "gmail.com" && model.draft?.kind == .email)
        #expect(model.draft?.action == "send")
        #expect(await client.writes.isEmpty)

        try host.setSwitch("connection-rule-domain", on: true)
        #expect(host.texts().contains("No Fonso may send mail to anyone at gmail.com."))
        try host.tap("connection-rule-allow")
        try host.tap("connection-rule-submit")
        try await readTestProgress { model.feedback == .failed(code: "public_mail_domain", field: nil) }
        #expect(host.texts().contains("Many people share gmail.com, so only an exact address can be allowed."))
        #expect(!host.texts().contains("public_mail_domain"))
        #expect(host.view("connection-rule-feedback-details") == nil)
        #expect(sheet.presentedViewController == nil)

        input.text = ""
        input.sendActions(for: .editingChanged)
        let toggle = try host.control("connection-rule-domain", as: UISwitch.self)
        #expect(!toggle.isEnabled && !toggle.isOn)
        try host.choose("Site", on: "connection-rule-kind")
        #expect(model.draft?.kind == .webHost)
        try host.choose("Every action", on: "connection-rule-what")
        #expect(model.rulePreview(for: id) == "Any Fonso may use every action on Mail.")
        try await host.cancelAndDiscard(from: page)
        try await readTestProgress { model.draft == nil }
        #expect(await client.writes.count == 1)
    }

    @Test func alreadyPresentRuleKeepsTheSheetOpenThroughASlowRefresh() async throws {
        let client = ConnectionsFixtureClient()
        let model = try await ConnectionsFixture.open(client)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        try host.tap("connection-add-rule")
        try await readTestProgress {
            page.presentedViewController?.viewIfLoaded?.window != nil && page.presentedViewController?.transitionCoordinator == nil
        }
        let sheet = try #require(page.presentedViewController as? ConnectionRuleSheet)
        try host.choose("Any Fonso", on: "connection-rule-who")
        try host.tap("connection-rule-deny")
        let hold = ConnectionLatch()
        await client.respond(.rulesAdd, .body(ConnectionsFixture.data(["outcome": "unchanged", "rule_id": "rule"])))
        await client.enqueue(.policiesList, .body(ConnectionsFixture.policies(rules: [ConnectionsFixture.rule(target: nil)])), gate: hold)
        try host.tap("connection-rule-submit")
        try await readTestProgress { model.pending[ConnectionsFixture.key]?.readbackID != nil }
        let reading = host.texts()
        #expect(!reading.contains("Saved. Couldn't refresh the list."))
        #expect(model.feedback == .saving)
        await hold.release()
        try await readTestProgress { model.feedback == .unchanged }
        #expect(page.presentedViewController === sheet && !sheet.isBeingDismissed)
        #expect(model.draft != nil)
        #expect(host.texts().contains("That rule is already there."))
        #expect(await client.writes.count == 1)
    }

    @Test func rulesOnlyRevealRemovalForACoherentJoinAndWrapAtAccessibilitySize() async throws {
        let client = ConnectionsFixtureClient()
        var deny = ConnectionsFixture.rule(target: "long-subdomain-for-this-connection.example.test")
        deny["target"] = ["kind": "web.host", "scope": "domain", "value": "long-subdomain-for-this-connection.example.test"]
        deny["card_ref"] = "from-card"
        var unknown = ConnectionsFixture.rule(holder: ["kind": "future", "holder_name": "PRIVATE-HOLDER-NAME"], target: nil)
        unknown["id"] = "neutral"
        unknown["target"] = ["kind": "web.host", "scope": "future", "value": "PRIVATE-MALFORMED-TARGET"]
        var whole = ConnectionsFixture.rule(effect: "allow", action: "*", target: nil)
        whole["id"] = "whole"
        var once = ConnectionsFixture.rule(effect: "allow", target: nil)
        once["id"] = "once"
        var grant = ConnectionsFixture.permissionRow()
        grant["effect"] = "deny"
        grant["card_ref"] = "from-card"
        grant["granted_at_ms"] = Int64(1_800_000_000_000)
        let inventory = ConnectionsFixture.permissionList([grant])
        await client.respond(.permissionsListAll, .body(inventory))
        await client.respond(.policiesList, .body(ConnectionsFixture.policies(rules: [deny, unknown, whole, once])))
        let driver = ConnectionsFixture.permissionDriver(client)
        let model = try await ConnectionsFixture.open(client, permissions: driver)
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        let host = try ConnectionsPageHost(page, category: .accessibilityExtraExtraExtraLarge)
        defer { host.close(); model.close() }
        try await readTestProgress { driver.serviceRules(on: client.id).count == 1 && model.operations.contains(.permissionsRevoke) }
        let subject = "long-subdomain-for-this-connection.example.test and its subdomains"
        let text = host.texts()
        #expect(text.contains(subject))
        #expect(text.contains("Every action") && text.contains("Every time"))
        #expect(text.contains("Any Fonso") && !text.contains("Any Fonso · Every action"))
        #expect(text.contains("Any Fonso · Send mail"))
        #expect(text.contains("Target unavailable") && text.contains("Unknown source · Send mail"))
        #expect(text.contains("Not allowed") && text.contains("Allowed"))
        #expect(text.contains { $0 == "From your answer to a card" })
        #expect(!text.contains { $0.contains("PRIVATE-") })
        let active = try #require(host.view("connection-rule-0"))
        #expect(active.accessibilityCustomActions?.map(\.name) == ["Remove"])
        #expect(host.view("connection-rule-1") == nil)
        #expect(host.view("connection-rule-2") == nil)
        let label = try #require(host.descendants(page.view).compactMap { $0 as? UILabel }.first { $0.text == subject })
        #expect(label.numberOfLines == 0)
        #expect(label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height <= label.bounds.height + 2)

        page.revealedRule = "rule"
        try host.tap("connection-rule-remove-0")
        try await readTestProgress("the confirmation did not finish appearing") {
            guard case .question? = driver.asking() else { return false }
            return page.presentedViewController?.viewIfLoaded?.window != nil && page.presentedViewController?.transitionCoordinator == nil
        }
        #expect(host.texts().contains("Allow this again?"))
        guard case let .question(question) = driver.asking() else { throw CancellationError() }
        let choice = try #require(question.choices.first)
        let button = try #require(host.view(label: PermissionSays(now: .now)(choice.button).text) as? UIControl)
        try host.hit(button)
        try host.tap(label: "Cancel")
        try await readTestProgress { page.presentedViewController == nil }
        #expect(await client.writes.isEmpty)
    }

    /// A history that is opened while the list of connections is read again comes after it.
    @Test func aHistoryOpenedDuringARefreshIsReadAfterwards() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.auditList, .body(Self.auditPage(entries: [Self.audit(1)], cursor: nil)))
        let model = try await ConnectionsFixture.open(client)
        defer { model.close() }
        try await readTestProgress { model.presentation != nil && model.recent.hasReadPage }
        let presentation = try #require(model.presentation), answer = ConnectionLatch()
        await client.enqueue(.connectionsOverview, .body(ConnectionsFixture.overview()), gate: answer)
        model.refresh()
        #expect(!model.accepts(presentation))
        model.showHistory(presentation)
        #expect(!model.history.hasReadPage)
        await answer.release()
        try await readTestProgress { model.history.hasReadPage }
        #expect(model.history.entries.map(\.id) == [1])
    }

    /// UIKit's word about a page that it's still bringing in isn't the last one.
    @Test func aHistoryThatIsToldItHasLeftWhileItComesInIsReadAllTheSame() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.auditList, .body(Self.auditPage(entries: [Self.audit(1)], cursor: nil)))
        let model = try await ConnectionsFixture.open(client)
        defer { model.close() }
        try await readTestProgress { model.presentation != nil && model.recent.hasReadPage }
        let page = ConnectionHistoryPage(model: model, presentation: try #require(model.presentation), openEntry: { _, _ in }, close: {})
        page.beginAppearanceTransition(true, animated: false)
        page.leave()
        page.endAppearanceTransition()
        try await readTestProgress { model.history.entries.map(\.id) == [1] }
    }

    @Test func historyPagesByFiftyAndOnlyShowsTypedFields() async throws {
        let client = ConnectionsFixtureClient()
        let recent = Self.auditPage(entries: (1...6).map { Self.audit($0) }, cursor: 9)
        await client.respond(.auditList, .body(recent))
        let first = Self.auditPage(entries: (1...50).map { Self.audit($0) }, cursor: 50)
        let firstReply = ConnectionLatch()
        defer { Task { await firstReply.release() } }
        // By what each read asks for: a page that begins anew on a slow computer mustn't take the reply of the next one.
        await client.respond(.auditList, .body(first), gate: firstReply, limit: 50)
        await client.enqueue(.auditList, .offline, limit: 50, cursor: 50)
        let second = Self.auditPage(entries: [Self.audit(51), ["malformed": true]], cursor: nil)
        await client.enqueue(.auditList, .body(second), limit: 50, cursor: 50)
        let model = try await ConnectionsFixture.open(client)
        var selectedEntry: ConnectionWire.AuditEntry?
        var history: ConnectionHistoryPage?
        var navigation: UINavigationController?
        let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { presentation in
            let full = ConnectionHistoryPage(model: model, presentation: presentation, openEntry: { _, entry in
                selectedEntry = entry
            }, close: { navigation?.popViewController(animated: true) })
            history = full
            navigation?.pushViewController(full, animated: true)
        }, openEntry: { _, entry in selectedEntry = entry }, close: {})
        let nav = RootNavigationController(rootViewController: page)
        nav.setNavigationBarHidden(true, animated: false)
        navigation = nav
        let host = try ConnectionsPageHost(nav)
        defer { navigation = nil; host.close(); model.close() }

        try await readTestProgress("the connection did not appear with recent history") {
            page.viewIfLoaded?.window != nil && nav.transitionCoordinator == nil && model.recent.hasReadPage
        }
        #expect(host.view("connection-recent-4") != nil && host.view("connection-recent-5") == nil)
        #expect(host.texts().contains("Send report · 2 targets"))
        #expect(!host.texts().contains { $0.contains("PRIVATE-") || $0 == "target_denied" })
        try host.tap("connection-recent-0")
        #expect(selectedEntry?.id == 1)
        try host.tap("connection-see-all")
        let full = try #require(history)
        try await readTestProgress("the history page did not appear") {
            full.viewIfLoaded?.window != nil && nav.transitionCoordinator == nil
        }
        try await readTestProgress("the history page did not request its first page") {
            await client.calls.contains {
                $0.method == FedOperation.auditList.rawValue && $0.params["limit"] as? UInt64 == 50
            }
        }
        await firstReply.release()
        try await readTestProgress("the first full history page did not load") { model.history.entries.count == 50 }
        full.refresh()
        // A slow computer lays the page out once more after the first scroll, so the end moves.
        try await readTestProgress("scrolling to the end did not reach the failed next-page read") {
            full.view.layoutIfNeeded()
            full.scroll.setContentOffset(CGPoint(x: 0, y: max(0, full.scroll.contentSize.height - full.scroll.bounds.height)), animated: false)
            return model.history.problem == .failed
        }
        #expect(host.texts().contains("Couldn't load more entries."))
        try host.tap("connection-history-retry")
        try await readTestProgress("retrying did not load the last page") { model.history.finished && model.history.entries.count == 51 }
        #expect(host.texts().contains("Some entries couldn't be read."))
        try host.tap("connection-history-50")
        #expect(selectedEntry?.id == 51)
        let calls = await client.calls.filter { $0.method == FedOperation.auditList.rawValue }
        #expect(Set(calls.compactMap { $0.params["limit"] as? UInt64 }) == [5, 50])
        #expect(calls.compactMap { $0.params["cursor"] as? UInt64 } == [50, 50])
        try host.tap(label: "Back")
        #expect(nav.topViewController === page)

        try await readTestProgress("the connection did not return after closing history") { model.presentation != nil }
        let presentation = try #require(model.presentation)
        let entry = try #require(selectedEntry)
        let detail = ConnectionEntryPage(model: model, presentation: presentation, entry: entry,
                                         close: { navigation?.popViewController(animated: false) })
        nav.pushViewController(detail, animated: true)
        try await readTestProgress("the refused entry did not appear") { detail.viewIfLoaded?.window != nil && nav.transitionCoordinator == nil }
        let detailText = host.texts()
        #expect(detailText.contains("Outcome") && detailText.contains("Failed"))
        #expect(detailText.contains("person@example.test · by a rule"))
        #expect(detailText.contains("example.test") && detailText.contains("Refusal code") && detailText.contains("target_denied"))
        #expect(detailText.contains("Another computer"))
        #expect(!detailText.contains { $0.contains("PRIVATE-") })
        try host.tap(label: "Back")
        try await readTestProgress { nav.topViewController === page && nav.transitionCoordinator == nil }

        let allowed = try JSONDecoder().decode(ConnectionWire.AuditEntry.self, from: ConnectionsFixture.data(Self.audit(52, verdict: "allowed")))
        let allowedDetails = ConnectionEntryPage(model: model, presentation: presentation, entry: allowed, close: {})
        nav.pushViewController(allowedDetails, animated: true)
        try await readTestProgress("the allowed entry did not appear") {
            allowedDetails.viewIfLoaded?.window != nil && nav.transitionCoordinator == nil
        }
        #expect(host.texts().contains("Failed"))
        #expect(!host.texts().contains("Refusal code") && !host.texts().contains("target_denied"))
    }

    /// A call that was let through can still have failed at the service. Then a tick would say that it worked.
    @Test(arguments: [("allowed", "completed", "checkmark", nil), ("allowed", "failed", "circle", "Allowed, but the service reported an error"),
                      ("allowed", "not_sent", "circle", "Allowed, but not sent"), ("allowed", nil, "circle", "Allowed"),
                      ("allowed", "later", "circle", "Allowed"), ("refused", "failed", "xmark", nil),
                      ("held", nil, "hourglass", nil)] as [(String, String?, String?, String?)])
    func onlyACallThatWorkedGetsATick(_ verdict: String, _ outcome: String?, _ sign: String?, _ end: String?) throws {
        var row = Self.audit(1, verdict: verdict)
        row["outcome_code"] = outcome as Any? ?? NSNull()
        let entry = try JSONDecoder().decode(ConnectionWire.AuditEntry.self, from: ConnectionsFixture.data(row))
        #expect(entry.verdictSymbol == sign && entry.openEnd == end)
    }

    @Test(arguments: ["offline", "unavailable", "unreadable"])
    func historyAndEntryExplainOverviewFailuresAndRetryTheSameVisit(scenario: String) async throws {
        let client = ConnectionsFixtureClient()
        let audit = Self.auditPage(entries: [Self.audit(7)], cursor: nil)
        await client.respond(.auditList, .body(audit))
        let model = try await ConnectionsFixture.open(client)
        let (nav, host) = try await navigationHost()
        defer { host.close(); model.close() }
        openAudit(model, on: nav)
        try await waitForScreen(ConnectionPage.self, on: nav)
        let presentation = try #require(model.presentation)
        try host.tap("connection-see-all")
        try await waitForScreen(ConnectionHistoryPage.self, on: nav)
        let history = try #require(nav.topViewController as? ConnectionHistoryPage)
        try await readTestProgress("the first history page did not load") { model.history.hasReadPage }
        try host.tap("connection-history-0")
        try await waitForScreen(ConnectionEntryPage.self, on: nav)
        let entry = try #require(nav.topViewController as? ConnectionEntryPage)
        #expect(host.texts().contains("person@example.test · by a rule"))

        let state: ConnectionDetailState
        let recoveryClient: ConnectionsFixtureClient
        switch scenario {
        case "offline":
            state = .offline
            await client.respond(.connectionsOverview, .offline)
            recoveryClient = client
        case "unavailable":
            state = .unavailable
            await client.deny(.connectionsOverview)
            recoveryClient = ConnectionsFixtureClient()
        default:
            state = .unreadable
            await client.respond(.connectionsOverview, .malformedOverview)
            recoveryClient = client
        }
        let message = scenario == "offline" ? "Home isn't answering. Its connections aren't shown."
            : "Couldn't read the connections on Home."
        model.refresh()
        try await readTestProgress("the overview did not report \(scenario)") { model.detailState == state }
        let failedEntry = host.texts()
        #expect(failedEntry.contains(message))
        #expect(!failedEntry.contains("This connection is no longer available."))
        #expect(!failedEntry.contains("Send report") && !failedEntry.contains("person@example.test · by a rule"))
        #expect(host.view(label: "Try again") != nil)

        if scenario != "offline" {
            try host.tap(label: "Back")
            try await waitForScreen(ConnectionHistoryPage.self, on: nav)
            #expect(nav.topViewController === history)
            let failedHistory = host.texts()
            #expect(failedHistory.contains(message))
            #expect(!failedHistory.contains("This connection is no longer available."))
            #expect(host.view("connection-history-0") == nil)
        }

        await recoveryClient.respond(.connectionsOverview, .body(ConnectionsFixture.overview()))
        await recoveryClient.respond(.auditList, .body(audit))
        if scenario == "unavailable" { model.updateComputers([recoveryClient.source], accountID: "signed-in") }
        try host.tap(label: "Try again")
        try await readTestProgress("retry did not restore the visit and its history") {
            model.presentation == presentation && model.history.entries.first?.id == 7
        }
        if scenario == "offline" {
            #expect(nav.topViewController === entry)
            #expect(host.texts().contains("person@example.test · by a rule"))
            try host.tap(label: "Back")
            try await waitForScreen(ConnectionHistoryPage.self, on: nav)
        }
        #expect(nav.topViewController === history)
        #expect(host.view("connection-history-0") != nil)
        #expect(!host.texts().contains(message))
    }

    @Test func openEntryUsesTheNewlyReadOutcomeForItsJournalIDAndHidesDataAfterAnAccountSwitch() async throws {
        let client = ConnectionsFixtureClient()
        var initial = Self.audit(7, verdict: "allowed")
        initial.removeValue(forKey: "outcome_code")
        await client.respond(.auditList, .body(Self.auditPage(entries: [initial], cursor: nil)))
        let model = try await ConnectionsFixture.open(client)
        let (nav, host) = try await navigationHost()
        defer { host.close(); model.close() }
        openAudit(model, on: nav)
        try await waitForScreen(ConnectionPage.self, on: nav)
        try await readTestProgress("recent history did not load") { model.recent.hasReadPage }
        let presentation = try #require(model.presentation)
        try host.tap("connection-see-all")
        try await waitForScreen(ConnectionHistoryPage.self, on: nav)
        try await readTestProgress("the first history page did not load") { model.history.hasReadPage }
        try host.tap("connection-history-0")
        try await waitForScreen(ConnectionEntryPage.self, on: nav)
        let entry = try #require(nav.topViewController as? ConnectionEntryPage)
        #expect(host.texts().contains("No outcome recorded"))

        var completed = initial
        completed["outcome_code"] = "completed"
        let unrelated = Self.audit(8, verdict: "allowed")
        await client.respond(.auditList, .body(Self.auditPage(entries: [unrelated, completed], cursor: nil)))
        model.retryRecentHistory(presentation)
        try await readTestProgress("the new journal outcome did not arrive") {
            model.recent.entries.contains { $0.id == 7 && $0.outcome == .completed }
        }
        #expect(nav.topViewController === entry)
        let updated = host.texts()
        #expect(updated.contains("Completed") && !updated.contains("No outcome recorded") && !updated.contains("Failed"))

        var replacement = unrelated
        replacement["journal_id"] = 7
        replacement["title"] = "Different account action"
        await client.respond(.auditList, .body(Self.auditPage(entries: [replacement], cursor: nil)))
        model.updateComputers([client.source], accountID: "different-account")
        try await readTestProgress("the replacement account did not load its history") {
            model.presentation != nil && model.presentation != presentation && model.recent.entries.first?.title == "Different account action"
        }
        let staleEntry = host.texts()
        #expect(!staleEntry.contains("Send report") && !staleEntry.contains("Different account action"))
        #expect(!staleEntry.contains("person@example.test · by a rule"))
        #expect(host.view(label: "Try again") == nil)
        try host.tap(label: "Back")
        try await waitForScreen(ConnectionHistoryPage.self, on: nav)
        #expect(nav.topViewController is ConnectionHistoryPage)
        #expect(host.view("connection-history-0") == nil)
        #expect(!host.texts().contains { $0.hasPrefix("Send report") || $0.hasPrefix("Different account action") })
    }

    // A window can have a top page before UIKit finishes showing the root.
    // Like a tap in the drawer, the first push must follow viewDidAppear.
    private func navigationHost() async throws -> (RootNavigationController, ConnectionsPageHost) {
        let root = AppearanceProbe()
        let nav = RootNavigationController(rootViewController: root)
        nav.setNavigationBarHidden(true, animated: false)
        let host = try ConnectionsPageHost(nav)
        do {
            try await readTestProgress("the navigation host never appeared") { root.hasAppeared }
            return (nav, host)
        } catch {
            host.close()
            throw error
        }
    }

    private func navigationHost<T: UIViewController>(showing page: T) async throws -> ConnectionsPageHost {
        let (nav, host) = try await navigationHost()
        nav.pushViewController(page, animated: true)
        do {
            try await waitForScreen(T.self, on: nav)
            return host
        } catch {
            host.close()
            throw error
        }
    }

    private func waitForScreen<T: UIViewController>(_ type: T.Type, on nav: RootNavigationController) async throws {
        try await readTestProgress("\(type) did not appear") {
            nav.topViewController is T && nav.topViewController?.viewIfLoaded?.window != nil && nav.transitionCoordinator == nil
        }
    }

    private func openAudit(_ model: ConnectionsModel, on nav: RootNavigationController) {
        let detail = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { [weak nav] presentation in
            let history = ConnectionHistoryPage(model: model, presentation: presentation, openEntry: { [weak nav] presentation, entry in
                nav?.pushViewController(ConnectionEntryPage(model: model, presentation: presentation, entry: entry,
                    close: { [weak nav] in nav?.popViewController(animated: true) }), animated: true)
            }, close: { [weak nav] in nav?.popViewController(animated: true) })
            nav?.pushViewController(history, animated: true)
        }, openEntry: { _, _ in }, close: {})
        nav.pushViewController(detail, animated: true)
    }

    private static func auditPage(entries: [[String: Any]], cursor: UInt64?) -> Data {
        ConnectionsFixture.data(["entries": entries, "next_cursor": cursor as Any? ?? NSNull()])
    }

    private static func audit(_ id: Int, verdict: String = "refused") -> [String: Any] {
        ["journal_id": id, "ts": 1_800_000_000_000, "title": "Send report", "outcome_code": "failed",
         "verdict_code": verdict, "reason_code": "target_denied", "reason": "PRIVATE-RAW-REASON",
         "message": "PRIVATE-MESSAGE", "preview": "PRIVATE-PREVIEW", "holder_name": "PRIVATE-HOLDER-NAME",
         "holder": ["kind": "paired", "label": "PRIVATE-AUDIT-HOLDER-LABEL"],
         "targets": [["kind": "email", "value": "person@example.test", "rule_id": "opaque-rule"],
                     ["kind": "web.host", "value": "example.test"]]]
    }
}

import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ConnectionsRemovalTests {
    private typealias Removable = PermissionRules.Removable
    private let fixture = ConnectionsFixture.self

    private func grant() -> [String: Any] {
        var grant = fixture.permissionRow()
        grant["effect"] = "deny"
        return grant
    }

    private func show(_ model: ConnectionsModel) -> ConnectionPage {
        ConnectionPage(model: model, key: fixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
    }

    @Test(arguments: [Removable.notOffered, .offered(asksThePerson: false), .offered(asksThePerson: true),
                      .underway, .pending, .removed, .other("future")])
    func theRowDrawsTheRemovalState(_ state: PermissionRules.Removable) async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(fixture.policies(rules: [fixture.rule()])))
        let model = try await fixture.open(client)
        defer { model.close() }
        let presentation = try #require(model.presentation)
        let rule = try #require(model.policies.value?.rules.first)
        let page = show(model)
        let layout = ConnectionPageLayout(width: 350, category: .large)
        let row = page.ruleRow(rule, index: 0, removal: state, layout: layout, in: presentation).make()
        func texts(_ view: UIView) -> [String] {
            ((view as? UILabel)?.text).map { [$0] } ?? view.subviews.flatMap(texts)
        }
        let contents = texts(row)
        switch state {
        case .notOffered, .other:
            #expect(row.accessibilityCustomActions?.isEmpty != false)
        case .offered:
            #expect(row.accessibilityCustomActions?.map(\.name) == ["Remove"])
        case .underway, .removed:
            #expect(row.accessibilityCustomActions?.isEmpty != false)
            #expect(contents.contains(String(localized: .Permissions.permRuleChecking)))
        case .pending:
            #expect(row.accessibilityCustomActions?.isEmpty != false)
            #expect(contents.contains(String(localized: .Permissions.permRefusalRemovalPending)))
        }
        #expect(contents.contains("Not allowed"))
        #expect(await client.writes.isEmpty)
    }

    @Test func removingARuleUsesTheSharedSheetAndReadsTheConnectionsRulesOnce() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(fixture.policies(rules: [fixture.rule()])))
        await client.respond(.permissionsListAll, .body(fixture.permissionList([grant()])))
        await client.respond(.permissionsRevoke, .body(fixture.data(["outcome": "revoked"])))
        let driver = fixture.permissionDriver(client)
        let model = try await fixture.open(client, permissions: driver)
        let page = show(model)
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        try await readTestProgress { if case .offered? = model.removals["rule"] { return true }; return false }
        page.revealedRule = "rule"
        try host.tap("connection-rule-remove-0")
        try await readTestProgress {
            guard case .question? = driver.asking(), let sheet = page.presentedViewController as? PermissionAskSheet else { return false }
            return sheet.viewIfLoaded?.window != nil && sheet.transitionCoordinator == nil
        }
        #expect(host.texts().contains("Allow this again?"))
        #expect(await client.writes.isEmpty)
        let count = await client.calls.filter { $0.method == FedOperation.policiesList.rawValue }.count
        await client.respond(.policiesList, .body(fixture.policies()))
        await client.respond(.permissionsListAll, .body(fixture.permissionList([], version: "after")))
        let held = ConnectionLatch()
        defer { Task { await held.release() } }
        await client.holdReply(held)
        guard case let .question(question) = driver.asking() else {
            Issue.record("The confirmation disappeared")
            return
        }
        let choice = try #require(question.choices.first)
        try host.tap(label: PermissionSays(now: .now)(choice.button).text)
        try await readTestProgress { model.removals["rule"] == .underway }
        await held.release()
        try await readTestProgress {
            model.policies.value?.rules.isEmpty == true && page.presentedViewController == nil
        }
        let writes = await client.writes
        #expect(writes.map(\.method) == [FedOperation.permissionsRevoke.rawValue])
        #expect(writes.first?.params as? [String: String] == ["module": "plexus", "id": "rule"])
        #expect(await client.calls.filter { $0.method == FedOperation.policiesList.rawValue }.count == count + 1)
    }

    @Test func changedRuleNoLongerOpensTheSheetFromAnOldButton() async throws {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesList, .body(fixture.policies(rules: [fixture.rule()])))
        await client.respond(.permissionsListAll, .body(fixture.permissionList([grant()])))
        let driver = fixture.permissionDriver(client)
        let model = try await fixture.open(client, permissions: driver)
        let page = show(model)
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        try await readTestProgress { if case .offered? = model.removals["rule"] { return true }; return false }
        page.revealedRule = "rule"
        let oldButton = try host.control("connection-rule-remove-0", as: UIControl.self)
        try host.hit(oldButton)
        let oldRule = try #require(model.policies.value?.rules.first)
        await client.respond(.policiesList, .body(fixture.policies(rules: [fixture.rule(target: "new@example.test")])))
        model.refresh()
        try await readTestProgress {
            guard let changed = model.policies.value?.rules.first else { return false }
            return changed.id == oldRule.id && changed != oldRule
        }
        oldButton.sendActions(for: .touchUpInside)
        #expect(page.presentedViewController == nil)
        #expect(driver.asking() == nil)
        #expect(await client.writes.isEmpty)
    }

    @Test func addingARuleMakesItRemovableOnTheSameVisit() async throws {
        let client = ConnectionsFixtureClient()
        let driver = fixture.permissionDriver(client)
        let model = try await fixture.open(client, permissions: driver)
        defer { model.close() }
        await driver.readForTest()
        #expect(model.removals.isEmpty)
        let page = try #require(model.presentation)
        let draft = try #require(model.openRuleDraft(page))
        model.chooseWho(.anyLocal, in: draft)
        model.chooseRuleEffect(.deny, in: draft)
        model.updateRuleInput("case@example.test", in: draft)
        let add = try #require(model.ruleDecision(in: draft))
        await client.respond(.policiesList, .body(fixture.policies(rules: [fixture.rule()])))
        await client.respond(.permissionsListAll, .body(fixture.permissionList([grant()], version: "added")))
        await client.respond(.rulesAdd, .body(fixture.data(["outcome": "added", "rule_id": "rule"])))
        try #require(model.submit(add))
        try await readTestProgress {
            guard case .offered? = model.removals["rule"] else { return false }
            return model.feedback == .saved
        }
        #expect(model.presentation == page)
        #expect(await client.writes.map(\.method) == [FedOperation.rulesAdd.rawValue])
    }
}
